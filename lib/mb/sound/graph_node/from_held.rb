require 'weakref'

module MB
  module Sound
    module GraphNode
      # A number a node works out from settings that turn (a bit depth's
      # step, 1 - mix, a glide's span in Hz), as a node its plan reads.
      # While every source rests it is the block's number for theirs, exactly
      # as worked out from written numbers (GraphNode::Held); while one
      # moves, the block on its samples; while a Setting passes a signal
      # through, the block's nodes.  (Nodes alone are a float32 step off at
      # rest: 1 - 0.6 in float32 isn't 0.4's.)
      #
      #     step = FromHeld.new(bits, sample_rate: rate) { |b| 0.5 ** (b - 1) }
      #
      # A builder makes one with BuilderSection#derive.  It holds for plans
      # as its knobs do: while all of them rest they read its number in C,
      # with no Ruby call a block (Mirror).
      #
      # +sources+ are knobs' readers (this node's alone: one reads each block
      # once), a builder's Settings (BuilderSection#live), or numbers.
      class FromHeld < Constant
        # What a Session's knob tells of its state each span
        # (Knob#add_state_mirror), passed to the node while it lives: a knob
        # outlives the graphs that read it.  One for each source.
        class Mirror
          attr_reader :knob

          def initialize(node, index, knob)
            @node = WeakRef.new(node)
            @index = index
            @knob = knob
          end

          def mirror(state)
            @node.__getobj__.knob_state(self, @index, state)
          rescue WeakRef::RefError
            @knob.remove_state_mirror(self)
          end

          # True once the node left with its graph.
          def gone? = !@node.weakref_alive?
        end

        def initialize(*sources, sample_rate:, &number)
          @from = sources.map { |s| FromHeld.number(s) }
          super(number.(*@from), smoothing: false, sample_rate: sample_rate)
          @inputs = sources
          @number = number
          @held = nil
          @readers = sources.map { |s| s if s.is_a?(Knob::Reader) } # (its own reader of a Setting's knob)
          @now = Array.new(sources.length)
          @nodes = nil
          @param_state[0] = 0 # (asked every block: #plan_param, unless every knob holds: #knob_state)
          @mirrors = Array.new(sources.length)
          @states = Array.new(sources.length) # (each source's number while it holds for the span, else nil)
          @state_from = nil                   # (the numbers @param_state[1] is worked out from)
          sources.each { |s| s.derives(self) if s.is_a?(BuilderSection::Setting) }
          source_changed
        end

        # What the block works out changed: it is asked again.
        def changed!
          @from = Array.new(@inputs.length)
          @state_from = nil
          hold_state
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
          mirror_knobs
          Plan.changed(self, structure: true) unless was.equal?(@nodes)
        end

        # Readers it is worked out from read by name from here
        # (Knob::Reader#by_name!), with states of their own.
        def readers_by_name! = mirror_knobs

        # Mirrors its knobs' states (see the class).
        def mirror_knobs
          @param_state[0] = 0
          @inputs.each_with_index do |s, i|
            k = s.is_a?(Knob::Reader) ? s.state_source : s.is_a?(BuilderSection::Setting) ? s.follow_state : nil
            k = nil if @nodes
            unless k.equal?(@mirrors[i]&.knob)
              @mirrors[i]&.then { |m| m.knob.remove_state_mirror(m) }
              @states[i] = nil
              @mirrors[i] = k && Mirror.new(self, i, k)
              k&.add_state_mirror(@mirrors[i])
            end
            # (a Setting no knob turns is asked every block: its number can be
            # set from outside)
            @states[i] = s if s.is_a?(Numeric)
          end
          hold_state
        end
        private :mirror_knobs

        # The state of the knob source +index+ reads: [1, number] while it
        # holds for the span, else 0 (Knob#plan_param_state).
        def knob_state(mirror, index, state)
          return unless mirror.equal?(@mirrors[index])
          @states[index] = state[0] == 1 ? state[1] : nil
          hold_state
        end

        # Works out what plans read in C, if every source holds.
        def hold_state
          i = 0
          same = !@state_from.nil?
          while i < @states.length
            return @param_state[0] = 0 if @nodes || (v = @states[i]).nil?
            same &&= v.eql?(@state_from[i])
            i += 1
          end
          unless same
            @state_from = @states.dup
            @param_state[1] = @number.(*@state_from).to_f
          end
          @param_state[0] = 1
        end
        private :hold_state

        def sources
          return { value: @nodes } if @nodes
          list = {}
          @inputs.each_with_index { |s, i| list[i == 0 ? :value : Traversable.port(:value, i + 1)] = s unless s.is_a?(Numeric) }
          list
        end

        def sample(count)
          v = plan_param(count)
          v.is_a?(Numeric) ? steady_buffer(count) : v
        end

        def held_value = @held

        # The readers of its knobs, and nothing for plans to read in C once one
        # reads ahead (Knob::Reader#read_ahead!).
        def knob_readers = @readers.compact
        def plan_param_state = @readers.any? { |r| r&.reads_ahead? } ? nil : super

        # The number it is worked out to now, as a turn left its sources, or
        # nil while a signal passes through.
        def held_number = @nodes ? nil : @number.(*@inputs.map { |s| FromHeld.number(s) }).to_f

        # What it is worked out from, where that is one thing (for panels:
        # Traversable.what_it_reads), or nil.
        def reads = @inputs.length == 1 ? @inputs[0] : nil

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

        # (it reads its settings' knobs through readers of its own: a plan
        # that counted it as a reader of the settings read them as inputs,
        # six Ruby calls each a block, where they rest as numbers in C)
        def plan_sources = @nodes ? { value: @nodes } : {}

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
