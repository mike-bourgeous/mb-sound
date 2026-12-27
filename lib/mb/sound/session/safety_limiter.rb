module MB
  module Sound
    class Session
      # The live safety limiter (omnibus9, the maintainer's pick of
      # 2026-10-18): a realtime Session with no master chain or preset ends
      # what it writes to its output in a transparent limiter at
      # SAFETY_CEILING (-1 dBFS sample peak, about -1 dBTP), so a hot patch
      # tried in the console can't hit the speakers at full scale.  It is
      # bit-transparent below the ceiling (unity gain until a peak passes
      # it) and adds no latency (no lookahead: the gain drops on the
      # sample that would pass the ceiling and recovers over
      # SAFETY_RELEASE), so it can switch in and out with the master chain
      # without a time jump.
      #
      # There is one limiter for each place the sound goes, so a loud cue
      # never turns the room down: MAIN's sits where a master chain would
      # end, after the master gain (also a post-chain one,
      # Session#master_gain_post) and before the CUE split; the phones' (see
      # Cue) is the last thing on the phones mix, after :cue_mix and
      # :phones, whatever channels it plays on (its own ports, one side, or
      # both).  The monitor trim comes after them.  Like it, they reach
      # only the live output: renders (non-realtime Sessions), stems,
      # #record_audio files, taps, takes, and captures read the mix before
      # it.  Any master chain (`master { |mix| ... }`, a preset) turns
      # MAIN's off, including old chains still ringing out; `master nil`
      # (bypass) brings it back.  Session#master_info says when it is on.
      # The phones are on someone's ears: theirs stays on under a chain.
      # A third, on under a chain too, follows the sum of MAIN and what
      # `play` puts beside it, only while there is some (see Aside).
      module SafetyLimiter
        # The safety limiter's ceiling.
        SAFETY_CEILING = -1.db

        # How fast the safety limiter's gain recovers after a peak.
        SAFETY_RELEASE = 0.1

        # True if this Session limits its live output: MAIN when no master
        # chain is set, the phones always (by default when it applies the monitor trim, i.e. when
        # realtime; see SafetyLimiter).
        attr_accessor :safety_limiter

        # True if the safety limiter reaches MAIN now (on, and no master
        # chain).
        def safety_limiting?
          !!@safety_limiter && !master_active?
        end

        private

        def init_safety_limiter(on)
          @safety_limiter = on
          @main_limiter = nil
          @phones_limiter = nil
          @aside_limiter = nil
        end

        # The main mix to write: +mix+ through MAIN's limiter when it
        # applies, else +mix+ itself.  The limiter hears every buffer while
        # it is on (its gain stays current while a master chain plays).
        def safety_limited(mix)
          return mix unless @safety_limiter

          out = (@main_limiter ||= OutputLimiter.new(sample_rate)).limit(mix)
          master_active? ? mix : out
        end

        # The phones mix +phones+ through its own limiter (master chain or
        # not), in buffers reused by the next call.
        def phones_limited(phones)
          return phones unless @safety_limiter

          (@phones_limiter ||= OutputLimiter.new(sample_rate)).limit(phones)
        end

        # The output's channels +main+ (MAIN with what plays beside it: see
        # Aside) through a limiter of their own (master chain or not), in
        # buffers reused by the next call.
        def aside_limited(main)
          return main unless @safety_limiter

          (@aside_limiter ||= OutputLimiter.new(sample_rate)).limit(main)
        end

        # Makes #aside_limited's limiter if there is none yet.
        def warm_aside_limiter
          return if !@safety_limiter || @aside_limiter

          l = OutputLimiter.new(sample_rate)
          l.limit(Array.new(@channels) { Numo::SFloat.zeros(buffer_size) })
          @aside_limiter = l
        end

        # The limiter of one place the sound goes.
        class OutputLimiter
          def initialize(sample_rate)
            @sample_rate = sample_rate
            @source = @nodes = nil
            @in = [] # (reused Arrays: it runs every buffer of a live session)
            @out = []
          end

          # +bufs+ (channels), limited together, in reused buffers.
          def limit(bufs)
            if @source.nil? || @nodes.length != bufs.length
              @source = GraphNode::MixSource.new(channels: bufs.length, sample_rate: @sample_rate)
              # Linked across channels (one gain), so the image doesn't move
              @nodes = GraphNode::Channels.new(@source.outputs)
                .limit(ceiling: SAFETY_CEILING, lookahead: 0, true_peak: false, release: SAFETY_RELEASE).outputs
            end
            @in.clear
            bufs.each { |c| @in << Numo::SFloat.cast(c) }
            @source.write(@in)
            @out.clear
            n = bufs[0].length
            @nodes.each { |node| @out << node.sample(n) }
            @out
          end
        end
        private_constant :OutputLimiter
      end
    end
  end
end
