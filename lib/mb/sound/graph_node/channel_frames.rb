module MB
  module Sound
    module GraphNode
      # What the channels of a node that makes several at once have been given
      # (ChannelMixer, Synth, Reverb, ...): each gets every frame once, in order,
      # whichever is asked first and for how many.
      #
      #     y = z * 0.5             # z in stereo
      #     y + y.oversample(2)     # asks its left side twice, then its right
      #
      # The node makes a piece of all its channels at a time.  While they take turns,
      # each is given its buffer of that piece as it is.  When one asks again before
      # the others have theirs, what those lack is kept for them (in a CircularBuffer
      # for each, made then).  They read from there as long as something above them
      # reads at sizes of its own, and until they have been level for a while.
      #
      #     @outputs = [Output.new(self, 0), Output.new(self, 1)]
      #     @channel_frames = ChannelFrames.new(@outputs)
      #
      #     # (for an Output's #sample)
      #     def sample_internal(count, index)
      #       @channel_frames.take(index, count) { |n| [left, right] }
      #     end
      class ChannelFrames
        # What is kept for a channel at most.  For one that falls further behind
        # only the latest piece is kept, until it is read again.
        KEEP = 48_000

        # The same for one that nothing reads, as far as is known: enough for what a
        # reader that comes last in the first block lacks.  (And the room a channel's
        # buffer has at first.)
        ROOM = 4096

        # The reads in turn after which the channels are given the node's own buffers
        # again, if nothing reads at sizes of its own.  (A node may use a buffer
        # again for its next piece, while a reader still holds it if another channel
        # was asked twice.)
        LEVEL = 64

        # The place of a piece once the node has ended.
        ENDED = [].freeze
        private_constant :ENDED

        # That of the node that +output+ is a channel of, or nil.  (A variable of the
        # output's own: a mono Synth has a @channel_frames too, and is one node.)
        def self.of(output) = output.instance_variable_get(:@channel_of)

        # The channels, in order.
        attr_reader :outputs

        # For the node of +outputs+, each a node of its own.
        def initialize(outputs = [])
          @outputs = []
          @taken = [] # (who has the latest piece, while they take turns)
          @piece = nil
          @asked = 0
          @kept = [] # (a CircularBuffer each, once needed)
          @read = [] # (who has been read)
          @lost = [] # (who only the latest piece is kept for)
          @apart = false # (true while they read from what is kept)
          @level = 0
          outputs.each { |o| add(o) }
        end

        # Adds a channel, which starts with the next piece.
        def add(output)
          output.instance_variable_set(:@channel_of, self)
          @outputs << output
          @taken << !@piece.nil?
          @kept << nil
          @read << false
          @lost << false
        end

        # The next +count+ frames of channel +index+ (fewer at the end, then nil).
        # The block makes the node's next piece, of the number of frames it is given:
        # an Array of a buffer for each channel (nil for one that has ended), or nil
        # or +:ended+.
        def take(index, count, &)
          @read[index] = true
          found(index) if @lost[index]
          return take_kept(index, count, &) if @apart && count > 0
          return Numo::SFloat[] if count == 0

          if @piece.nil? || @taken[index]
            return part(index, count, &) unless @piece.nil? || turn_over?

            @piece = nil
            @piece = piece_of(yield(count))
            @asked = count
            i = -1
            @taken[i] = false while (i += 1) < @taken.length
          elsif count != @asked
            return part(index, count, &)
          end

          @taken[index] = true
          @piece[index]
        end

        # Forgets what was made and not given: the node's state is another's now
        # (Session::Carry).
        def clear
          @piece = nil
          @kept.each { |b| b&.discard(b.length) }
        end

        # The frames made that channel +index+ hasn't had.
        def waiting(index)
          return @kept[index]&.length || 0 if @apart

          @piece.nil? || @taken[index] ? 0 : @piece[index]&.length || 0
        end

        # Something reads +output+ at sizes of its own (Tee.read_at): channels may
        # part from here on.
        def sizes_differ
          part_ways unless @apart
        end

        # A reader comes to +output+, which had none: it starts where the other
        # channels are heard, not with what was kept for nobody.
        def join(output)
          return if @piece.nil? && !@apart

          extra = behind(output, 0)
          return if extra == 0

          part_ways unless @apart
          b = @kept[index_of(output)]
          b.discard(MB::M.min(extra, b.length)) if b
        end

        # How many frames a reader of +output+ that has +unread+ of them in its Tee
        # is behind the furthest reader of another channel.  Between blocks, for
        # one whose graph rests or waits to start (Tee#catch_up): what plays has
        # read what it needs then.
        def behind(output, unread)
          return 0 if @piece.nil? && !@apart

          index = index_of(output)
          @lost[index] = false # (it isn't left behind, but looked after)
          lead = nil
          i = -1
          while (i += 1) < @outputs.length
            next if i == index || (list = readers(i)).nil?

            made = waiting(i)
            list.each { |b| lead = made + b.lag if lead.nil? || made + b.lag < lead }
          end
          lead.nil? ? 0 : MB::M.max(waiting(index) + unread - lead, 0)
        end

        # The Tee of each channel, made if nothing has read it yet.
        def tees = @outputs.map { |o| o.instance_variable_get(:@internal_tee) || o.instance_variable_set(:@internal_tee, Tee.new(o, 0)) }

        # Every Tee branch that reads a channel.
        def branches = @outputs.flat_map { |o| o.instance_variable_get(:@internal_tee)&.branches || [] }

        # A channel's Tee gained or lost a reader: the others' count it too, since
        # who keeps in step with whom depends on it (BranchWatch).
        def readers_changed(tee)
          @outputs.each { |o|
            t = o.instance_variable_get(:@internal_tee)
            t.channel_readers_changed unless t.nil? || t.equal?(tee)
          }
        end

        private

        def index_of(output) = @outputs.index { |o| o.equal?(output) }

        def piece_of(made) = made.nil? || made == :ended ? ENDED : made

        # True if every channel that is read has had the latest piece.
        def turn_over?
          i = -1
          while (i += 1) < @taken.length
            return false unless @taken[i] || @lost[i] || @piece[i].nil?
          end
          true
        end

        # The channels are level: they take turns again, unless they may part any
        # time (Tee::Branch#sized_by).
        def take_turns
          @level = 0
          return if @outputs.any? { |o| o.instance_variable_get(:@internal_tee)&.branches&.any?(&:sized_by) }

          @apart = false
          @kept.each_with_index { |b, i| b.discard(b.length) if b && @lost[i] }
        end

        # What the channels haven't had is kept for them, and what comes too.
        def part_ways
          i = -1
          while @piece && (i += 1) < @taken.length
            keep(i, @piece[i]) unless @taken[i]
          end
          @piece = nil
          @apart = true
          @level = 0
        end

        def part(index, count, &)
          part_ways
          take_kept(index, count, &)
        end

        def take_kept(index, count)
          b = @kept[index]
          while (have = b ? b.length : 0) < count
            @level = 0 if kept?
            made = piece_of(yield(count - have))
            i = -1
            keep(i, made[i], i == index ? count : 0) while (i += 1) < made.length
            b = @kept[index]
            break if (b ? b.length : 0) == have # (ended)
          end
          have = b ? MB::M.min(b.length, count) : 0
          data = have > 0 ? b.read(have) : nil
          take_turns if (@level += 1) > LEVEL && !kept?
          data
        end

        # Channel +index+ is read after all, with some of its frames gone.
        def found(index)
          @lost[index] = false
          Internal.warn_once_per_site(
            :channel_frames_lost,
            "#{@outputs[index]} is read long after the other channels of its node, and goes on from where they are: " \
            'something reads its channels one at a time (play, bounce, or mix the whole bundle)'
          )
        end

        # The Tee branches that read channel +index+, or nil.
        def readers(index)
          list = @outputs[index].instance_variable_get(:@internal_tee)&.branches
          list unless list.nil? || list.empty?
        end

        # True if something is kept for a channel that is read.
        def kept?
          i = -1
          while (i += 1) < @kept.length
            b = @kept[i]
            return true if b && b.length > 0 && !@lost[i]
          end
          false
        end

        # (+asked+: how many frames the channel is being read for, all of them kept)
        def keep(index, data, asked = 0)
          return if data.nil? || data.empty?

          b = @kept[index]
          have = b ? b.length : 0
          if have > 0 && (@lost[index] || have + data.length > MB::M.max(@read[index] || readers(index) ? KEEP : ROOM, asked))
            b.buffer_size > ROOM && !@lost[index] ? b = @kept[index] = nil : b.discard(have)
            @lost[index] = true
            have = 0
          end
          if b.nil?
            b = @kept[index] = CircularBuffer.new(buffer_size: MB::M.max(ROOM, data.length * 2))
          elsif have + data.length > b.buffer_size
            b = @kept[index] = b.dup((have + data.length) * 2)
          end
          b.write(data)
        end
      end
    end
  end
end
