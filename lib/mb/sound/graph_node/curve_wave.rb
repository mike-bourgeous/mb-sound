module MB
  module Sound
    module GraphNode
      # What a drawn curve is to the tone it is the wave of (Tone#wavetable):
      # its points as settings that turn (Curve::Handles), and the table the tone
      # reads now.  While a point moves it makes a new cycle every FADE seconds
      # and fades to it: the tone reads a table of two cycles
      # (Wavetable::Cycle.between), with this node as its scan.
      #
      # At rest it is the number 0, read in C by a plan as any constant is, and
      # the table is the one its points would make written in the code.  Cycles
      # belong to the points, not to the tone, so a synth's voices share them.
      #
      # Beside the pitch while it fades: a cycle has levels for every pitch, and
      # only those around the tone's are made then; the rest one a block, once it
      # rests.
      class CurveWave < Constant
        # Seconds of a fade, and from one cycle to the next at least.
        FADE = 512 / 48_000.0

        # The points (Curve::Handles), and whether they are another tone's, which
        # has the knobs.
        attr_reader :handles, :shared

        # +curve+ as Tone#wavetable takes it (Curve::Points); +wide+: a Proc that
        # is true where the tone's pitch may go anywhere within a block (its #fm).
        def initialize(curve, sample_rate:, wide: nil, handles: nil)
          super(0.0, smoothing: false, sample_rate: sample_rate)
          @handles, @shared = handles ? [handles, true] : MB::Sound::Curve::Handles.for(curve, round: true, range: -1.0..1.0)
          @wide = wide
          @to = @from = cycle
          @seen = @handles.turns
          @table = @to.table
          @level = 0       # (the first level the fade's table has; nil: all)
          @left = 0        # (samples of the fade to come)
          @phase = :rest   # (:fade, then :fill until every level is made)
          @started = false
          @held = 0.0
          @handles.watch(self)
        end

        # Another one of the same points, for a copy of the tone.
        def copy = CurveWave.new(nil, sample_rate: @sample_rate, wide: @wide, handles: @handles)

        # Called when a point turned (Curve::Handles).
        def turned
          @param_state[0] = 0
        end

        # The table for a block that begins at +freq+ Hz: after its #sample.
        def table_at(freq)
          return @table if @phase == :rest
          want = @wide&.call ? nil : [@to.first_level(freq, @sample_rate), @from.first_level(freq, @sample_rate)].min
          if @table.nil? || want != @level
            @level = want
            @table = MB::Sound::Wavetable::Cycle.between(@from, @to, want)
          end
          @table
        end

        # The table read last.
        attr_reader :table

        # The table of the points as they are now, whole.
        def whole = cycle.table

        def held_value = @held

        # This block's number (0 at rest), or its samples while it fades.
        def plan_param(count)
          @started ||= start
          follow if @left <= 0 && (@phase != :rest || @seen != @handles.turns)
          if @left > 0
            scan = CurveWave.ramp(count, fade - @left, fade)
            @left -= count
            @held = nil
            return scan
          end
          @held = @constant
        end

        def sample(count)
          v = plan_param(count)
          v.is_a?(Numeric) ? steady_buffer(count) : v
        end

        def plan_snapshot = [@constant, @from, @to, @seen, @table, @level, @left, @phase, @started, @param_state[0]]

        def plan_restore(snapshot)
          @constant, @from, @to, @seen, @table, @level, @left, @phase, @started, state = snapshot
          @param_state[0] = @seen == @handles.turns ? state : 0
          @param_state[1] = @constant
        end

        # +count+ samples of a fade of +length+, +at+ of it over (frozen; the last
        # is kept, for a synth's other voices).
        def self.ramp(count, at, length)
          key, ramp = @ramp
          return ramp if key == [count, at, length]
          ramp = ((Numo::SFloat.new(count).seq + (at + 1)) / length).clip(0, 1).freeze
          @ramp = [[count, at, length], ramp].freeze
          ramp
        end

        private

        def fade = (FADE * @sample_rate).round

        def cycle = MB::Sound::Wavetable::Cycle.now(@handles)

        # A tone that hasn't played begins as its points are.
        def start
          rest(cycle) if @seen != @handles.turns
          true
        end

        # (between fades) The next cycle, if the points have moved, else the
        # levels that are missing, then the whole table.
        def follow
          @from = @to
          if @seen != @handles.turns
            @seen = @handles.turns
            to = cycle
            unless to.equal?(@to)
              @to = to
              @table = nil
              @level = :none
              @left = fade
              @phase = :fade
              @constant = 1.0 # (at the end of the fade)
              return
            end
          end
          return @phase = :fill if @phase == :fade
          rest(@to) if @to.fill
        end

        def rest(to)
          @seen = @handles.turns
          @from = @to = to
          @table = to.table
          @phase = :rest
          @constant = 0.0
          @param_state[1] = 0.0
          @param_state[0] = 1
        end
      end
    end
  end
end
