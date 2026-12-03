module MB
  module Sound
    class DeviceOutput
      # How an output's queue answers dropouts (live-low-1, 2026-12-03).  A
      # DeviceOutput gives its rule every write's facts (#step: the time,
      # the underrun count, whether audio is being written, the writer's
      # load) and sets the queue limit the rule returns.  Two rules:
      #
      # - Grow (every profile but :low; audio-safety-2's adaptive queue):
      #   each dropout raises the queue by half, up to the :safe queue, and
      #   after SHRINK_AFTER seconds without dropouts it comes back down a
      #   third at a time; a dropout right after lowering doubles that wait.
      # - Hold (:low; the maintainer, 2026-12-03: ":low or :live should stay
      #   low unless there are frequent or unending dropouts"): a dropout
      #   is counted and the queue stays.  Only +dropouts+ within +within+
      #   seconds (frequent) raise it, a step of half at a time up to
      #   +ceiling+ times its size; a render that can't keep up for
      #   +overload+ seconds (the writer's load over 100 %, where no queue
      #   helps) takes it to the ceiling at once.  Past the ceiling it says
      #   it cannot hold the profile instead of growing.  After +recover+
      #   seconds without dropouts it is back at its size in one step.
      #
      # Both say each change of direction once (the status row shows the
      # queue, `latency` its state, `dropouts` every dropout); lines whose
      # text doesn't change are counted, not repeated, in the messages pane.
      class QueueRule
        # The queue's size for the profile (device frames), and the most it
        # may grow to.
        attr_reader :base, :max

        # :grow or :shrink (Grow) or the Hold state, and when the queue last
        # changed or met a dropout (MB::U.clock_now).
        attr_reader :last_adapt, :last_change

        # +base+ and +max+ in device frames at +rate+; +profile+ names the
        # profile in messages; +say+ is called with (text, severity) for each
        # message (:warn, or :note for dim lines that don't open the
        # messages pane).
        def initialize(base:, max:, rate:, profile:, say:, now: MB::U.clock_now)
          @base = base
          @max = max
          @rate = rate.to_f
          @profile = profile
          @say = say
          @last_change = now
          @last_adapt = nil
        end

        # Changes the queue's size for the profile (the server's period
        # changed); returns the queue limit to set if the queue was at the
        # old size, else nil.
        def rebase(base, limit, max: @max)
          was = @base
          @base = base
          @max = [max, base].max
          limit == was || limit < base ? base : nil
        end

        # Milliseconds for +frames+.
        def ms(frames)
          (frames * 1000.0 / @rate).round
        end

        def secs(s) = s >= 1 ? s.round.to_s : format('%g', s.round(2))

        # The rule's state for DeviceOutput#adapt_state.
        def state
          { last_adapt: @last_adapt, last_change: @last_change }
        end

        private

        def say(text, severity = :warn)
          @say.call(text, severity)
        end
      end

      # The adaptive queue of every profile without a +hold:+ rule (see
      # QueueRule).
      class QueueRule::Grow < QueueRule
        # Seconds without dropouts before the next lowering.
        attr_reader :shrink_wait

        def initialize(**kw)
          super
          @shrink_wait = DeviceOutput::SHRINK_AFTER
        end

        def reset(now)
          @shrink_wait = DeviceOutput::SHRINK_AFTER
          @last_adapt = nil
          @last_change = now
        end

        def state
          super.merge(rule: :grow, shrink_wait: @shrink_wait)
        end

        # One write's facts: +dropouts+ new underruns while +active+ (audio
        # written within the queue's length).  Returns the queue limit to
        # set, or nil to keep +limit+.
        def step(now:, dropouts:, active:, limit:, load: nil)
          if dropouts > 0 && active
            # A dropout after a shrink: the smaller queue wasn't enough, so
            # wait twice as long before trying it again (ux-notes-1: the
            # maintainer's queue went 50 <-> 75 ms nine times in a session)
            backoff = @last_adapt == :shrink && @shrink_wait < DeviceOutput::SHRINK_AFTER_MAX
            @shrink_wait = [@shrink_wait * 2, DeviceOutput::SHRINK_AFTER_MAX].min if backoff
            @last_change = now
            grown = [(limit * 1.5).ceil, @max].min
            return nil unless grown > limit

            # One line per change of direction (live-low-1: twelve queue
            # lines filled the maintainer's messages pane)
            say "Audio dropouts: raising the output queue above #{@profile.inspect}'s #{ms(@base)} ms, at most to #{ms(@max)} ms (the status row shows it; `latency` and `dropouts` explain)" unless @last_adapt == :grow
            @last_adapt = :grow
            grown
          elsif limit > @base && now - @last_change >= @shrink_wait
            # No dropouts for a while (e.g. after startup stalls): shrink back
            # by a third at a time, down to where the queue started
            say "No audio dropouts for #{secs(@shrink_wait)} s: lowering the output queue back toward #{@profile.inspect}'s #{ms(@base)} ms", :note unless @last_adapt == :shrink
            @last_change = now
            @last_adapt = :shrink
            [(limit / 1.5).floor, @base].max
          end
        end
      end

      # The queue of a profile that stays low (:low; see QueueRule).
      class QueueRule::Hold < QueueRule
        # The rule's settings, the defaults of a profile's +hold:+ Hash
        # (DeviceOutput::PROFILES; DeviceOutput.new(hold:) overrides them).
        # Chosen from measurements (design/notes/audio_io.md, "Holding :low"):
        # - dropouts/within: 3 dropouts within 10 s are frequent.  One stall
        #   (YJIT compiling a first scene, a console command, a GC) counts
        #   1-2 on :low's 11 ms queue, so an occasional stall never raises
        #   the queue, while a render near or over its budget counts several
        #   a second and raises it within a second or two.
        # - ceiling: twice the profile's queue (:low: 21 ms, still well under
        #   :default's 50 ms).
        # - overload: 2 s with the writer's load over 100 %.
        # - recover: 10 s without dropouts, then back to the profile's queue.
        # - burst: dropouts closer than this share one dim line.
        DEFAULTS = { dropouts: 3, within: 10.0, ceiling: 2.0, overload: 2.0, recover: 10.0, burst: 1.0 }.freeze

        # The states and what each event leads to (:frequent is
        # +dropouts+ within +within+ seconds; :full is :frequent at the
        # ceiling; :overload is the load over 100 % for +overload+ seconds;
        # :quiet is +recover+ seconds without dropouts).
        TRANSITIONS = {
          steady: { frequent: :raised, full: :capped, overload: :capped, quiet: :steady },
          raised: { frequent: :raised, full: :capped, overload: :capped, quiet: :steady },
          capped: { frequent: :capped, full: :capped, overload: :capped, quiet: :steady },
        }.freeze

        attr_reader :settings, :ceiling

        # :steady, :raised, or :capped (see TRANSITIONS).
        attr_reader :mode

        # The writer's load over the last window (render time over audio
        # time; nil before one).
        attr_reader :load

        def initialize(settings: {}, **kw)
          super(**kw)
          bad = settings.keys - DEFAULTS.keys
          raise ArgumentError, "Unknown hold: settings #{bad.map(&:inspect).join(', ')} (#{DEFAULTS.keys.map(&:inspect).join(', ')})" unless bad.empty?

          @settings = DEFAULTS.merge(settings).freeze
          n = @settings[:dropouts]
          raise ArgumentError, "hold: dropouts: must be a positive Integer (got #{n.inspect})" unless n.is_a?(Integer) && n > 0
          raise ArgumentError, "hold: ceiling: must be at least 1 (got #{@settings[:ceiling].inspect})" unless @settings[:ceiling].to_f >= 1

          @times = Array.new(n, -Float::INFINITY) # (the latest dropout times, a ring)
          @next = 0
          @mode = :steady
          @last_dropout = -Float::INFINITY
          @over_since = nil
          @overloaded = false
          @load = nil
          @ceiling = ceiling_for(@base)
        end

        def rebase(base, limit, max: @max)
          was_ceiling = @ceiling
          to = super
          @ceiling = ceiling_for(base)
          return to if to
          limit == was_ceiling || limit > @ceiling ? @ceiling : nil
        end

        def reset(now)
          @mode = :steady
          @last_adapt = nil
          @last_change = now
          @times.fill(-Float::INFINITY)
          @over_since = nil
          @overloaded = false
        end

        def state
          super.merge(rule: :hold, mode: @mode, ceiling: @ceiling, load: @load, shrink_wait: @settings[:recover], dropouts: @settings[:dropouts], within: @settings[:within])
        end

        # One write's facts (see Grow#step), plus the writer's +load+ (nil
        # while unknown).  Returns the queue limit to set, or nil.
        def step(now:, dropouts:, active:, limit:, load: nil)
          @load = load if load
          event = nil

          if load
            if load > 1.0
              @over_since ||= now
              event = :overload if !@overloaded && now - @over_since >= @settings[:overload]
            else
              @over_since = nil
            end
          end

          if dropouts > 0 && active
            burst = now - @last_dropout >= @settings[:burst]
            @last_dropout = now
            @last_change = now
            dropouts.clamp(0, @times.length).times do
              @times[@next] = now
              @next = (@next + 1) % @times.length
            end
            # (the oldest of the last N, the slot about to be overwritten)
            if event.nil? && now - @times[@next] <= @settings[:within]
              event = limit >= @ceiling ? :full : :frequent
            elsif event.nil? && burst && @mode == :steady
              say "Audio dropout on #{@profile.inspect}: the output queue stays at #{ms(@base)} ms unless dropouts come often (xruns on the status row; `dropouts` explains)", :note
            end
          elsif limit > @base && now - @last_change >= @settings[:recover] && !(@overloaded && @over_since)
            # (not while a declared overload goes on: no queue helps there)
            event = :quiet
          end

          event ? transition(event, now, limit) : nil
        end

        private

        def ceiling_for(base)
          [(base * @settings[:ceiling].to_f).round, @max].min.clamp(base, nil)
        end

        def transition(event, now, limit)
          from = @mode
          @mode = TRANSITIONS.fetch(from).fetch(event)
          @last_change = now
          @last_adapt = @mode

          case event
          when :frequent
            @times.fill(-Float::INFINITY) # (the next step needs another N)
            to = [(limit * 1.5).ceil, @ceiling].min
            if from == :steady
              say "Audio dropouts on #{@profile.inspect} are frequent (#{@settings[:dropouts]} in #{secs(@settings[:within])} s): " \
                "raising the output queue above #{ms(@base)} ms, at most to #{ms(@ceiling)} ms; " \
                "back at #{ms(@base)} ms after #{secs(@settings[:recover])} s without dropouts (or at `latency #{@profile.inspect}`)"
            end
            to
          when :full
            @times.fill(-Float::INFINITY)
            if from != :capped
              say "Cannot hold #{@profile.inspect}: #{@settings[:dropouts]} dropouts in #{secs(@settings[:within])} s even at #{ms(@ceiling)} ms" \
                "#{@load ? " (load #{(@load * 100).round} %)" : ''}; the queue stays at #{ms(@ceiling)} ms: " \
                'stop a part, use lighter patches, or `latency :default` (a 50 ms queue)'
            end
            @ceiling == limit ? nil : @ceiling
          when :overload
            @overloaded = true
            say "Cannot hold #{@profile.inspect}: the render takes #{(@load * 100).round} % of real time (for #{secs(now - @over_since)} s), " \
              "so no queue keeps up; the queue stays at #{ms(@ceiling)} ms: stop a part or use lighter patches " \
              '(`latency :default` renders in bigger blocks)'
            @ceiling == limit ? nil : @ceiling
          when :quiet
            @overloaded = false
            @times.fill(-Float::INFINITY)
            say "No audio dropouts for #{secs(@settings[:recover])} s: the output queue is back at #{@profile.inspect}'s #{ms(@base)} ms", :note
            @base
          end
        end
      end
    end
  end
end
