module MB
  module Sound
    module GraphNode
      # Sample and hold: outputs the value of its +source+ at each rising edge
      # of its +trigger+ (a sample > 0 after one <= 0, like Envelope
      # triggers), holding it until the next edge.  Without a source it holds
      # seeded random values instead (uniform over +range+, default -1..1),
      # the classic random "noise" LFO; the random numbers come from a Random
      # seeded with +seed+, or a sub-seed drawn from the root generator when
      # the node is made (see MB::Sound.seed), so renders repeat.
      #
      # Before the first edge the output is the source's first sample (or a
      # first random value).  The trigger is often a square LFO, whose
      # rising edges come once per cycle (see Notes#lfo's :noise shape).
      # Ends when the source or trigger ends.
      #
      #     play 110.hz.saw.filter(:lowpass, cutoff: (8.hz.lfo.square.sample_hold * 0.4 + 1) * 800, quality: 3)
      #     play 220.hz.sine.sample_hold(2000.hz.square)   # a rough decimator
      class SampleHold
        include GraphNode
        include SampleRateHelper
        # (random values are drawn at triggers)
        node_traits memory: :short, random: :events

        # Declared parameters (live knobs M5; GraphNode::Declared): the ends
        # of the random values, read at each draw.
        include Declared
        param :low, ->(node) { node.range_span }, role: :level, deliver: true, place: [0], description: 'One end of the random values',
          read: -> { @range.begin if @random }, write: ->(v) { @range = v..@range.end }
        param :high, ->(node) { node.range_span }, role: :level, deliver: true, place: [1], description: 'The other end of the random values',
          read: -> { @range.end if @random }, write: ->(v) { @range = @range.begin..v }
        exempt :seed, 'a new seed is a new take'
        exempt :trigger, 'a signal'

        # The range of the ends' knobs: past the larger one, either way.
        def range_span
          m = [@range.begin.abs, @range.end.abs].max
          m = 1.0 if m == 0
          (-m..m).at(0.0)
        end

        # Call +c+ with the range as it draws, for printing
        # (Session::Container).
        def print_setting_call(c, values)
          return nil unless @random && %i[sample_hold sah].include?(c.name)
          r = c.kwargs[:range] || (-1.0..1.0)
          c.dup.tap { |d| d.kwargs = c.kwargs.merge(range: (turned_value(values, :low) || r.begin)..(turned_value(values, :high) || r.end)) }
        end

        # The source (a sampler branch), or nil for random values.
        attr_reader :source

        # The trigger node (a sampler branch).
        attr_reader :trigger

        # The random range (random mode).
        attr_reader :range

        # The value held now (nil before the first buffer).
        def value_now = @held

        def initialize(source, trigger, range: -1.0..1.0, seed: nil, sample_rate: nil)
          raise ArgumentError, "Trigger must be a graph node (got #{trigger.inspect})" unless trigger.respond_to?(:sample)
          raise ArgumentError, "Source must be nil or a graph node (got #{source.inspect})" unless source.nil? || source.respond_to?(:sample)

          @source = source&.get_sampler
          @trigger = trigger.get_sampler
          @range = range.begin.to_f..range.end.to_f
          @random = source.nil? ? Random.new(seed.nil? ? MB::Sound.next_seed : Integer(seed)) : nil
          @sample_rate = (sample_rate || trigger.sample_rate).to_f
          @held = nil
          @prev = 0.0
          @buf = nil
          @node_type_name = source ? 'Sample & Hold' : 'Random Hold'
        end

        def sample(count)
          trig = @trigger.sample(count)
          return nil if trig.nil? || trig.empty?

          data = nil
          if @source
            data = @source.sample(count)
            return nil if data.nil? || data.empty?
            n = MB::M.min(trig.length, data.length)
          else
            n = trig.length
          end

          trig = trig[0...n] if trig.length != n
          process(trig, data, n)
        end

        # The output for trigger samples +trig+ (+n+ of them) and source
        # samples +data+ (nil in random mode), updating the held value and
        # the trigger's last sample; returns the output buffer (reused).
        # Also the Ruby mirror of the plan op (Plan::Op::SampleHold).
        def process(trig, data, n)
          # (like Shaper's clip: a clear error rather than Complex#to_f's
          # RangeError; fuzz-fixes-1)
          raise ArgumentError, "sample_hold can't process complex data (the source; take .real, .imag, or .abs first)" if complex_data?(data)
          raise ArgumentError, "sample_hold can't process complex data (the trigger; take .real, .imag, or .abs first)" if complex_data?(trig)

          @held ||= data ? data[0].to_f : draw_value

          # Rising edges: sample i > 0 after i - 1 <= 0.  Most buffers of a
          # slow trigger have no change (all high or all low).
          pos = trig.gt(0)
          high = pos.count_true
          if high == 0
            edges = []
          elsif high == n
            edges = @prev > 0 ? [] : [0]
          else
            prev = Numo::Bit.zeros(n)
            prev[0] = @prev > 0 ? 1 : 0
            prev[1..] = pos[0...(n - 1)] if n > 1
            edges = (pos & ~prev).where.to_a
          end
          @prev = trig[n - 1].to_f

          @buf = Numo::SFloat.zeros(n) if @buf.nil? || @buf.length != n
          start = 0
          edges.each do |i|
            @buf[start...i] = @held if i > start
            @held = data ? data[i].to_f : draw_value
            start = i
          end
          @buf[start...n] = @held

          @buf
        end

        def complex_data?(data)
          data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
        end
        private :complex_data?

        def sources
          @source ? { input: @source, trigger: @trigger } : { trigger: @trigger }
        end

        def to_s
          @source ? 'Sample & Hold' : "Random Hold #{MB::M.sigfigs(@range.begin, 3)}..#{MB::M.sigfigs(@range.end, 3)}"
        end

        # Plan layer (see MB::Sound::Plan and Plan::Op::SampleHold): the
        # edge detection and holding in C on this node's state, drawing
        # random values through #plan_draw.
        include Plan::Describable

        def plan_inputs
          [@trigger, @source].compact
        end

        def plan_describe(p)
          p.sample_hold(self, p[@trigger], @source && p[@source])
        end

        # For plans: the next random value (random mode).
        def plan_draw
          draw_value
        end

        def plan_snapshot
          [@held, @prev, @random && Marshal.dump(@random)]
        end

        def plan_restore(snapshot)
          @held, @prev, random = snapshot
          @random = Marshal.load(random) if random
        end

        private

        def draw_value
          @range.begin + (@range.end - @range.begin) * @random.rand
        end
      end
    end
  end
end
