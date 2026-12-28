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
      # for each, made then), and read from there until they have been level for a
      # while.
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
        # nothing is kept, until it is read again.
        KEEP = 48_000

        # The same for one that nothing reads, as far as is known: enough for what a
        # reader that comes last in the first block lacks.  (And the room a channel's
        # buffer has at first.)
        ROOM = 4096

        # The reads in turn after which the channels are given the node's own buffers
        # again.  (Those are good until its next piece but one: a reader may hold one
        # while another channel is asked twice.)
        LEVEL = 64

        # The place of a piece once the node has ended.
        ENDED = [].freeze
        private_constant :ENDED

        # That of the node that +output+ is a channel of, or nil.
        def self.of(output) = output.instance_variable_get(:@channel_frames)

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
          @lost = [] # (who nothing is kept for)
          @apart = false # (true while they read from what is kept)
          @level = 0
          outputs.each { |o| add(o) }
        end

        # Adds a channel, which starts with the next piece.
        def add(output)
          output.instance_variable_set(:@channel_frames, self)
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
          return take_kept(index, count, &) if @apart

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

          index = @outputs.index { |o| o.equal?(output) }
          lag = nil
          @outputs.each_with_index { |o, i|
            next if i == index || (branches = readers(i)).nil?

            n = waiting(i) + branches.map(&:lag).min
            lag = n if lag.nil? || n < lag
          }
          @lost[index] = false
          return if lag.nil? || waiting(index) == lag

          part_ways unless @apart
          have = waiting(index)
          have > lag ? @kept[index].discard(have - lag) : keep(index, Numo::SFloat.zeros(lag - have))
        end

        private

        def piece_of(made) = made.nil? || made == :ended ? ENDED : made

        # True if every channel that is read has had the latest piece.
        def turn_over?
          i = -1
          while (i += 1) < @taken.length
            return false unless @taken[i] || @lost[i] || @piece[i].nil?
          end
          true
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
            keep(i, made[i]) while (i += 1) < made.length
            b = @kept[index]
            break if (b ? b.length : 0) == have # (ended)
          end
          have = b ? MB::M.min(b.length, count) : 0
          data = have > 0 ? b.read(have) : nil
          @apart = false if (@level += 1) > LEVEL && !kept?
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

        # True if something is kept for a channel.
        def kept?
          i = -1
          while (i += 1) < @kept.length
            b = @kept[i]
            return true if b && b.length > 0
          end
          false
        end

        def keep(index, data)
          return if data.nil? || data.empty? || @lost[index]

          b = @kept[index]
          have = b ? b.length : 0
          if have > 0 && have + data.length > (@read[index] || readers(index) ? KEEP : ROOM)
            @lost[index] = true
            @kept[index] = nil
            return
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
