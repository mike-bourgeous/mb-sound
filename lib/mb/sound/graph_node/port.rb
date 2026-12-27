module MB
  module Sound
    module GraphNode
      # What a container with a rate of its own (`.oversample`) reads from outside
      # itself: one Port for each source, whoever reads it inside.
      #
      #     $l = 2.hz.lfo
      #     bg :a, (110.hz.saw * $l).oversample(2)   # the saw runs twice as fast,
      #     bg :b, 220.hz.sine * $l                  # and reads $l through a port
      #
      # The nodes inside keep the Tee branches they were built with, which now read
      # the port (Tee::Branch#move_to); the port has their place at the source
      # (#branch), which keeps its rate whatever reads it.  A way out is a Port
      # too: what plays outside and reads a node that a container has taken
      # (Tee#container).
      #
      # The source says how it crosses, not its reader (Port.kind):
      #
      # - +:hold+: notes, knobs, LFOs, envelopes, numbers.  Each of the source's
      #   frames is held until its next (Steps), so a gate opens on its frame, and
      #   a number at rest is read as that number (#held_value).
      # - +:strike+: a trigger is one frame long at any rate.
      # - +:sound+: everything else goes through the resampler's filter, which reads
      #   ahead (#ahead), so nothing inside is late.
      #
      # The channels of one sound are read together (Together).
      class Port
        include GraphNode
        include NodeOutput
        node_traits memory: :none, wiring: true

        # The frames of a source at +from+ Hz for a reader at +to+ Hz, counted
        # exactly whatever sizes are read.
        class Steps
          attr_reader :from, :to

          def initialize(from, to)
            @from = from.to_f
            @to = to.to_f
            step = @from.to_r / @to.to_r
            step = step.rationalize(Rational(1, 10**9)) if step.denominator > 1_000_000
            @num = step.numerator
            @den = step.denominator
            restart
          end

          def between?(from, to) = @from == from && @to == to

          # How many of the source's frames the reader's next +count+ need.
          def need(count) = MB::M.max((@given + count - 1) * @num / @den + 1 - @taken, 0)

          # The source has gone on without the reader: its next frame is the one
          # it is at.
          def restart
            @given = @taken = 0
            @last = nil
          end

          # The source's last frame read.
          attr_reader :last

          # Goes on over +count+ of the reader's frames and +n+ of the source's,
          # all of them +value+.
          def pass(count, n, value)
            @given += count
            @taken += n
            @last = value
          end

          # The reader's +count+ frames, each the source's latest, from the
          # source's next, +data+ (#need of them, or fewer as it ends).
          def hold(data, count)
            count = MB::M.min(count, ((@taken + data.length) * @den - 1) / @num + 1 - @given)
            index = (Numo::Int64.new(count).seq(@given) * @num) / @den - @taken
            before = index.lt(0).count
            out = data.class.zeros(count)
            out[0...before] = @last || 0 if before > 0
            out[before..] = data[index[before..]] if before < count
            pass(count, data.length, data[-1])
            out
          end

          # As #hold, for impulses: each on one frame, the first at its time or
          # after.  (Where two fall on one, the larger.)
          def strike(data, count)
            out = data.class.zeros(count)
            data.ne(0).where.to_a.each { |i|
              at = -(-(@taken + i) * @den / @num) - @given
              out[at] = data[i] if at < count && data[i].abs > out[at].abs
            }
            pass(count, data.length, 0.0)
            out
          end
        end

        # The channels of one sound, read from the node that makes them all at
        # once: asked for one channel again before the others, it goes on to its
        # next frames, and the others miss some.  So each is read in the same
        # steps: first what one has made already, then the rest.
        class Together
          # What a channel that nobody asks for may keep.
          KEEP = 48_000

          def initialize(outputs, port)
            # (of the sound itself, also where a container took it)
            @branches = Internal.with_local(:mb_sound_port_bring, true) {
              outputs.map { |o| o.get_sampler.tap { |b| Tee.read_at(port, b) } }
            }
            @outputs = outputs
            @waiting = @branches.map { [] } # (each channel's buffers not asked for yet)
            @lengths = @branches.map { 0 }
          end

          # Puts +branch+, a port's own, in the place of the one made for its
          # channel.
          def take(branch)
            i = @outputs.index { |o| o.equal?(branch.owner_tee.sources[:input]) }
            @branches[i].destroy
            @branches[i] = branch
            i
          end

          def sample(i, count)
            read(count - @lengths[i]) if @lengths[i] < count
            list = @waiting[i]
            return nil if list.empty?
            return (@lengths[i] = 0) && list.shift if list.length == 1 && list[0].length <= count

            all = list.length == 1 ? list[0] : Numo::NArray.concatenate(list)
            n = MB::M.min(count, all.length)
            @lengths[i] = all.length - n
            @waiting[i] = n < all.length ? [all[n..].dup] : []
            all[0...n].dup
          end

          private

          def read(count)
            while count > 0
              made = @branches.filter_map { |b| (u = b.unread) > 0 ? u : nil }.min
              n = made ? MB::M.min(made, count) : count
              got = 0
              @branches.each_with_index { |b, i|
                d = b.sample(n)
                next if d.nil? || d.empty?

                got = MB::M.max(got, d.length)
                @waiting[i] << d.dup
                @lengths[i] += d.length
                @lengths[i] -= @waiting[i].shift.length while @lengths[i] > KEEP
              }
              return if got == 0

              count -= got
            end
          end
        end

        # The source side of a :sound port's resampler.
        class Feed
          def initialize(port) = @port = port
          def sample(count) = @port.read_real(count)
          def sample_rate = @port.branch.sample_rate
          def get_sampler = self
        end

        # And of the one for the imaginary part of a complex sound: what the first
        # left in +list+.
        class Imaginary < Feed
          def initialize(port, list)
            super(port)
            @list = list
          end

          def sample(_count) = @list.shift
        end

        class << self
          # How +node+ crosses a container's edge: :hold, :strike, or :sound.
          def kind(node)
            node = GraphNode.climb_tee_tree(node)
            return :strike if node.is_a?(MB::Sound::Notes::Node::Impulse)

            control?(node) ? :hold : :sound
          end

          # True for what is held, frame by frame, and never filtered.  (Not its
          # #port_type, which calls an LFO audio.)
          def control?(node, seen = {}.compare_by_identity)
            return seen[node] unless seen[node].nil?

            seen[node] = true
            node = GraphNode.climb_tee_tree(node)
            seen[node] =
              case node
              when MB::Sound::Tone then node.lfo?
              when Constant, Knob, Knob::Reader, MB::Sound::Envelope then true
              when MB::Sound::Notes::Node then !node.is_a?(MB::Sound::Notes::Node::Impulse)
              when MultiOutput then false
              else
                from = node.sources.values.flatten.select { |x| x.respond_to?(:sample) }
                !from.empty? && from.all? { |x| control?(x, seen) }
              end
          end

          # True for what no container takes, whoever reads it: `.oversample`
          # speeds up the sound, not its LFOs.
          def outside?(node) = node.is_a?(MB::Sound::Tone) && node.lfo?

          # True while #bring sets rates: from inside a container, which its nodes
          # follow (Tee::Branch#sample_rate=).
          def bringing? = !!Thread.current[:mb_sound_port_bring]

          # Brings +nodes+ (what a container reads for its output, or what a node in
          # one is given as it plays) to +rate+, with everything that only they
          # read: a node also read elsewhere, and an LFO, stays as it is, and is
          # read through a Port with a filter of +mode+.  With +container+ what it
          # took is noted as its own (Tee#container).
          def bring(nodes, rate, container: nil, mode: Resample::EDGE_MODE)
            inside, reached = reach(nodes)
            # (what another container has, read on its way out: from there, not
            # through one more port for each line typed again)
            inside.keys.select(&:way_out?).each { |tee|
              inside.delete(tee)
              source = tee.sources[:input].branch.owner_tee
              mine = tee.branches.dup
              mine.each { |b| reached.delete(b) }
              mine.each { |b| source.come_in(b) }
              source.port(mine, rate, mode: mode, container: container) unless source.sample_rate.to_f == rate.to_f
            }
            reached.each_key.group_by(&:owner_tee).each { |tee, branches|
              tee.port(branches, rate, mode: mode, container: container) unless inside[tee] || tee.sample_rate.to_f == rate.to_f
            }
            inside.each_key { |tee| tee.container = container } if container
            Internal.with_local(:mb_sound_port_bring, true) { nodes.each { |n| n.sample_rate = rate } }
          end

          # +node+ at +rate+, for a node there about to read it in a graph that plays
          # (a live change inside `.oversample`): see .bring.
          # +reader+ is the node that will read it, whose container's ports it gets.
          def at_rate(node, rate, reader)
            return node if !node.respond_to?(:sample_rate=) || node.sample_rate == rate

            bring([node], rate, container: reader.instance_variable_get(:@internal_tee)&.container)
            node
          end

          private

          # [{ Tee that only +nodes+ read => true }, { Tee branch reached => true }].
          def reach(nodes)
            seen = {}.compare_by_identity
            reached = {}.compare_by_identity
            inside = {}.compare_by_identity
            stack = nodes.dup
            loop do
              while (node = stack.pop)
                next if seen[node]

                seen[node] = true
                if node.is_a?(Tee::Branch)
                  reached[node] = true
                  next
                end
                next if node.is_a?(Resample) || !node.respond_to?(:sources) || !node.sources.respond_to?(:each_value)

                node.sources.each_value { |v| (v.is_a?(Array) ? v : [v]).each { |n| stack << n if n.respond_to?(:sample) || n.respond_to?(:outputs) } }
              end

              all = ->(tee) { tee.branches.all? { |b| reached[b] } }
              tees = reached.each_key.map(&:owner_tee).uniq.select { |tee|
                source = tee.sources[:input]
                next if inside[tee] || !all.(tee) || outside?(source)

                # (a node of several channels has one rate for them)
                (Tee.channels(source) || []).all? { |o| (t = o.instance_variable_get(:@internal_tee)).nil? || all.(t) }
              }
              break if tees.empty?

              tees.each { |tee|
                inside[tee] = true
                stack << tee.sources[:input]
              }
            end
            [inside, reached]
          end
        end

        # Its place at the source, and how that crosses (Port.kind).
        attr_reader :branch, :kind

        # The rate its readers have.
        attr_reader :sample_rate

        # Reads +branch+ for readers at +rate+.
        def initialize(branch, rate, mode: Resample::EDGE_MODE)
          @branch = branch
          @sample_rate = rate.to_f
          @mode = mode
          @kind = Port.kind(branch)
          @steps = @resampler = @resampler_from = nil
          @together = @channel = @container = nil
          @fed = @given = 0
          @imaginary = @other = nil # (of a complex sound)
          @held = nil
          @was = @was_generation = @steady = nil # (the source's buffer that held one value, and what was made of it)
          @node_type_name = 'Port'
          Tee.read_at(self, branch)
          branch.port = self
        end

        def sources = { input: @branch }

        # (what is behind it: a graph is read, printed, and drawn without it)
        def original_source = @branch.original_source

        # The Tee its readers have.
        def outlet = @internal_tee ||= Tee.new(self, 0)

        # Has the Port read with those of the source's other channels.
        def join(together)
          @together = together
          @channel = together.take(@branch)
        end

        def sample_rate=(rate)
          return if rate.to_f == @sample_rate

          @sample_rate = rate.to_f
          @steps = @resampler = nil
        end

        def at_rate(rate)
          self.sample_rate = rate
          self
        end

        def sample(count)
          return nil if count == 0

          from = @branch.sample_rate.to_f
          return sound(count, from) if @kind == :sound

          @steps = Steps.new(from, @sample_rate) unless @steps&.between?(from, @sample_rate)
          n = @steps.need(count)
          return still(count, 0, @held || @steps.last) if n == 0

          data = read(n)
          return @held = nil if data.nil? || data.empty?

          value = resting(data, n)
          return still(count, n, value) unless value.nil?

          @was = nil
          @kind == :strike ? @steps.strike(data, count) : @steps.hold(data, count)
        end

        # Moves on over +count+ of its readers' frames without reading them (a voice
        # that slept them), its branch by what it listens to (Tee::Branch#listen).
        def advance(count)
          from = @branch.sample_rate.to_f
          @steps = Steps.new(from, @sample_rate) unless @steps&.between?(from, @sample_rate)
          n = @steps.need(count)
          @branch.ear.advance(n) if n > 0
          @steps.pass(count, n, @steps.last)
        end

        # The number the source held for the whole of the last buffer read
        # (GraphNode::Held).
        def held_value = @held

        # The Oversampling it is of, or nil.
        attr_accessor :container

        # The source's frames taken and not heard yet: for its own filter, and for
        # its container's.
        def ahead
          waiting + (@container ? @container.ahead * @branch.sample_rate : 0).round
        end

        # Those taken and not given yet.
        def waiting = @resampler ? (@fed - @given * @resampler_from / @sample_rate).round : 0

        # The mode of its filter (Resample::MODES), which nobody gives it.
        attr_reader :mode
        def mode_given? = false

        # (GraphNode::ReadAhead: before it plays)
        def mode=(mode)
          return if mode == @mode
          raise "Cannot change the resampling mode after resampling has started (#{@mode})" if @fed > 0

          @mode = mode
          @resampler = nil
        end

        # How far past what it gives it reads, at any buffer size
        # (GraphNode::ReadAhead).
        def read_ahead = @kind == :sound ? resampler(@branch.sample_rate.to_f).read_ahead : 0

        # The source's next +count+ frames.
        def read(count)
          data = @together ? @together.sample(@channel, count) : @branch.sample(count)
          @fed += data.length if data
          data
        end

        # For Feed: the real part of the source's next +count+ frames, the other kept.
        def read_real(count)
          data = read(count)
          return data unless data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)

          (@imaginary ||= []) << data.imag
          data.real
        end

        def to_s = "Port (#{@kind}, #{@branch.sample_rate} to #{@sample_rate} Hz)"

        # (as a Tee branch: a node asked for something of its own)
        def method_missing(m, *a, **ka, &) = original_source.public_send(m, *a, **ka, &)

        private

        def sound(count, from)
          data = from == @sample_rate ? read(count) : resampler(from).sample(count)
          return data if data.nil?

          @given += data.length
          return data if @imaginary.nil?

          # (a resampler is real: its other half has one of its own)
          @other ||= Resample.new(upstream: Imaginary.new(self, @imaginary), sample_rate: @sample_rate, mode: @mode)
          data + @other.sample(count) * 1i
        end

        # The resampler from the source's rate +from+ (made again as that changes).
        def resampler(from)
          return @resampler if @resampler && @resampler_from == from

          @resampler_from = from
          @fed = @given = 0
          @imaginary = @other = nil
          @resampler = Resample.new(upstream: Feed.new(self), sample_rate: @sample_rate, mode: @mode)
        end

        # The one value of +data+, the +n+ frames read, or nil if it moves.
        def resting(data, n)
          @held = @branch.held_value
          return @held if @held
          return nil unless data.frozen? && data.length == n

          # (notes give one frozen buffer for as long as they hold)
          generation = FrozenView.generation(data)
          return @was_value if data.equal?(@was) && generation == @was_generation

          first = data[0]
          return nil unless first == data[-1] && data.eq(first).all?

          @was = data
          @was_generation = generation
          @was_value = first
        end

        # +count+ frames of +value+, the source's next +n+: one frozen buffer for as
        # long as it stays.
        def still(count, n, value)
          @steps.pass(count, n, value)
          return @steady if @steady && @steady.length == count && @steady_value.eql?(value)

          @steady_value = value
          @steady = (value.is_a?(Complex) ? Numo::SComplex : Numo::SFloat).new(count).fill(value).freeze
        end
      end
    end
  end
end
