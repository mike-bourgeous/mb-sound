module MB
  module Sound
    module GraphNode
      # A number a node works out from settings that turn (a bit depth's
      # step, 1 - mix, a glide's span in Hz), as a node its plan reads.
      # While every source rests it is the block's number for theirs, exactly
      # as worked out from written numbers (GraphNode::Held); while one
      # moves, the block on its samples; while a Setting passes a signal
      # through, the block's nodes.  (BuilderSection::Derived is this for one
      # Setting.)
      #
      #     step = FromHeld.new(bits, sample_rate: rate) { |b| 0.5 ** (b - 1) }
      #
      # +sources+ are knobs' readers (this node's alone: one reads each block
      # once), a builder's Settings (BuilderSection#live), or numbers.
      class FromHeld < Constant
        def initialize(*sources, sample_rate:, &number)
          @from = sources.map { |s| FromHeld.number(s) }
          super(number.(*@from), smoothing: false, sample_rate: sample_rate)
          @inputs = sources
          @number = number
          @held = nil
          @readers = sources.map { |s| s if s.is_a?(Knob::Reader) } # (its own reader of a Setting's knob)
          @now = Array.new(sources.length)
          @nodes = nil
          @param_state[0] = 0 # (asked every block: #plan_param)
          sources.each { |s| s.derives(self) if s.is_a?(BuilderSection::Setting) }
          source_changed
        end

        # What the block works out changed: it is asked again.
        def changed!
          @from = Array.new(@inputs.length)
        end

        def self.number(s)
          case s
          when Numeric then s
          when BuilderSection::Setting then s.held_number
          when Knob::Reader then s.knob.latest_value.to_f
          else raise ArgumentError, "FromHeld takes numbers, knobs' readers, and Settings (got #{s.class})"
          end
        end

        # A Setting started or stopped passing a signal through.
        def source_changed
          was = @nodes
          through = @inputs.any? { |s| s.is_a?(BuilderSection::Setting) && s.through? }
          @nodes = through ? (@nodes || Recipe.quietly { @number.(*@inputs) }.get_sampler) : nil
          @nodes.sample_rate = @sample_rate if @nodes && @nodes.sample_rate != @sample_rate
          Plan.changed(self, structure: true) unless was.equal?(@nodes)
        end

        def sources
          return { value: @nodes } if @nodes
          @inputs.each_with_index.filter_map { |s, i| [i == 0 ? :value : :"value_#{i + 1}", s] unless s.is_a?(Numeric) }.to_h
        end

        def sample(count)
          v = plan_param(count)
          v.is_a?(Numeric) ? steady_buffer(count) : v
        end

        def held_value = @held

        # This block's number while its sources rest, else its samples.
        def plan_param(count)
          if @nodes
            @held = nil
            return @nodes.sample(count)
          end

          same = true
          rest = true
          i = 0
          while i < @inputs.length
            v = @now[i] = read(i, count)
            rest = false unless v.is_a?(Numeric)
            same &&= v.eql?(@from[i])
            i += 1
          end
          unless rest
            @held = nil
            return @number.(*@now)
          end
          unless same
            @from = @now.dup
            @constant = @number.(*@from)
          end
          @held = @constant.to_f
        end

        def plan_describe(p) = @nodes ? p[@nodes] : super
        def plan_inputs = @nodes ? [@nodes] : super
        def plan_snapshot = [@constant, @from, @readers.map { |r| r&.plan_snapshot }]

        def plan_restore(snapshot)
          @constant, @from, readers = snapshot
          @readers.zip(readers) { |r, s| r&.plan_restore(s) if s }
        end

        def at_rate(rate)
          super
          @readers.each { |r| r.sample_rate = @sample_rate if r }
          @nodes.sample_rate = @sample_rate if @nodes
          self
        end
        alias sample_rate= at_rate

        private

        def read(i, count)
          s = @inputs[i]
          return s if s.is_a?(Numeric)
          r = @readers[i]
          if s.is_a?(BuilderSection::Setting)
            k = s.following or return s.constant
            r = @readers[i] = k.get_sampler.tap { |x| x.sample_rate = @sample_rate } unless r && r.knob.equal?(k)
          end
          r.plan_param(count)
        end
      end
    end
  end
end
