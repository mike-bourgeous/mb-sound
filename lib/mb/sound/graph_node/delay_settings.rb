module MB
  module Sound
    module GraphNode
      # The live settings of an echo, GraphNode#delay with feedback:, mix:,
      # or an insert (:"lead/delay/feedback"; see BuilderSection).  Named as
      # a plain delay's are, which its Filter::Delay declares.
      module DelaySettings
        extend MB::Sound::Presettable

        param :delay, 0.3, range: 0.001..4.0, unit: 's', clamp: false, role: :time, place: 0, description: 'Delay time (glides there as smooth: says)'
        param :feedback, 0.5, range: 0.0..1.0, role: :tone, description: 'Repeat gain (at 1 the echoes never end; below 0 every other one flips)'
        param :dry, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
        param :wet, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the echoes'
        param :mix, 0.5, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade at equal power'
        param :interpolation, :sinc, range: %i[linear cubic sinc], tier: :switch, role: :tone, description: 'How delays between samples are read'
        param :smooth, 0.5, range: 0.01..10.0, tier: :switch, role: :time, description: 'How fast the time glides (seconds a second)'

        # The section of an echo (see EffectSection): its time answers to
        # `time` too.
        class Section < EffectSection
          def declared_aliases = { time: :delay }

          # Notes delay node +node+, one of the echo's lines, which its
          # switches reach, and marks it (EffectSection#mark).
          def line(node)
            return unless live?
            (@lines ||= []) << node.base_filter
            mark(node)
          end

          def lines = @lines || []
        end

        # [time, options] of `input.delay(time, **options)` with its
        # settings live in +cells+ (+insert+: it has an insert block).
        def self.live(cells, time, options, insert:)
          o = options.dup
          if time.is_a?(Sequence::Duration)
            longest = Sequence::TempoNode.max_seconds(time)
            o[:max_delay] = longest * 1.1 if o[:max_delay] == 1.0 && longest * 1.1 > 1
          end
          o[:compensate] = DelayMethods.compensation(time, cells.sample_rate) unless ChannelDispatch.per_channel?(time)
          time = cells.live_time(:delay, time.nil? ? 0 : time)

          fb = o[:feedback]
          if ChannelDispatch.per_channel?(fb) || insert && fb.is_a?(Numeric) && fb.real? || DelayMethods.feedback?(fb)
            o[:feedback] = cells.live(:feedback, fb)
          else
            cells.off(:feedback, 'without feedback: (or at 0) it builds no loop; write feedback: 0.3 to turn it')
          end

          if o[:mix].nil?
            cells.off(:mix, 'without mix: the levels are dry: and wet:')
            o[:dry] = cells.live(:dry, o[:dry].nil? ? 0 : o[:dry])
            o[:wet] = cells.live(:wet, o[:wet])
          else
            %i[dry wet].each { |n| cells.off(n, 'mix: sets the balance: turn that') }
            mix = o[:mix]
            o[:mix] = cells.live(:mix, mix.is_a?(Numeric) && mix.real? ? mix.to_f.clamp(0.0, 1.0) : mix)
          end

          cells.hand(:interpolation, o[:interpolation]) { |m| cells.lines.each { |f| f.interpolation = m } }
          rate = o[:smooth] == true ? Filter::Delay::DEFAULT_SMOOTHING_RATE : o[:smooth]
          if rate.is_a?(Numeric) then cells.hand(:smooth, rate) { |v| cells.lines.each { |f| f.smooth_rate = v } }
          else cells.off(:smooth, rate ? 'a filter smooths the time' : 'smooth: false jumps')
          end
          [time, o]
        end
      end

      # The live settings of GraphNode#ping_pong (:"lead/ping_pong/feedback").
      module PingPongSettings
        extend MB::Sound::Presettable

        param :time, 0.25, range: 0.001..4.0, unit: 's', clamp: false, role: :time, place: 0, description: 'Time between echoes (glides there as smooth: says)'
        param :feedback, 0.5, range: 0.0..1.0, role: :tone, description: 'Repeat gain (at 1 the echoes never end; below 0 every other one flips)'
        param :spread, 1.0, range: 0.0..1.0, role: :mix, description: "The echoes' width (1 hard left and right, 0 in the middle)"
        param :dry, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
        param :wet, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the echoes'
        param :mix, 0.5, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade at equal power'
        param :low_cut, nil, range: 20.0..2000.0, unit: 'Hz', role: :tone, description: 'Highpass in the loop (each echo thinner)'
        param :high_cut, nil, range: 200.0..20000.0, unit: 'Hz', role: :tone, description: 'Lowpass in the loop (each echo darker)'
        param :interpolation, :sinc, range: %i[linear cubic sinc], tier: :switch, role: :tone, description: 'How delays between samples are read'
        param :input, :mono, range: %i[mono stereo], tier: :swap, description: 'Where the input goes: into the left line, or each side into its own'
      end

      # The live settings of GraphNode#dual_delay (:"lead/dual_delay/left").
      module DualDelaySettings
        extend MB::Sound::Presettable

        param :left, 0.375, range: 0.001..4.0, unit: 's', clamp: false, role: :time, place: 0, description: 'Delay time of the left line'
        param :right, 0.625, range: 0.001..4.0, unit: 's', clamp: false, role: :time, place: 1, description: 'Delay time of the right line'
        param :feedback, 0.4, range: 0.0..1.0, role: :tone, description: 'Repeat gain of both lines (at 1 the echoes never end)'
        param :level, 1.0, range: 0.0..2.0, role: :level, description: 'Echo level of both lines'
        param :dry, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
        param :wet, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the echoes'
        param :mix, 0.5, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade, as mix_law: says'
        param :low_cut, nil, range: 20.0..2000.0, unit: 'Hz', role: :tone, description: 'Highpass in the loops (each echo thinner)'
        param :high_cut, nil, range: 200.0..20000.0, unit: 'Hz', role: :tone, description: 'Lowpass in the loops (each echo darker)'
        param :interpolation, :sinc, range: %i[linear cubic sinc], tier: :switch, role: :tone, description: 'How delays between samples are read'
        param :pan_law, :balance_0db, range: ChannelMixer::PanLaws::STEREO_LAWS, tier: :swap, description: 'How an echo is placed'
        param :mix_law, :power, range: BlendMethods::CURVES, tier: :swap, description: 'How mix: crossfades'
        param :input, :mono, range: %i[mono stereo], tier: :swap, description: 'Where the input goes: into both lines, or each side into its own'
      end

      # The live settings of GraphNode#multitap: each tap's time and gain
      # (:"lead/multitap/tap[1]/time"), and the loop's.
      module MultitapSettings
        extend MB::Sound::Presettable

        param :time, 0.25, range: 0.001..4.0, unit: 's', clamp: false, role: :time, each: :tap, description: "The tap's delay time"
        param :gain, 0.3, range: 0.0..1.0, role: :tone, each: :tap, description: 'How much of the tap comes back'
        param :feedback, 0.5, range: 0.0..1.0, role: :tone, description: 'How much of the taps together comes back'
        param :interpolation, :sinc, range: %i[linear cubic sinc], tier: :switch, role: :tone, description: 'How delays between samples are read'
      end

      # The live settings of GraphNode#convolve (:"lead/convolve/mix"); what
      # shapes its impulse makes another one.
      module ConvolveSettings
        extend MB::Sound::Presettable

        param :mix, 0.5, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade at equal power'
        param :wet, ConvolveMethods::DEFAULT_WET.to_f, range: 0.0..2.0, role: :level, description: 'Level of the convolved sound'
        param :dry, 0.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
        param :gain, 1.0, range: 0.0..2.0, tier: :swap, role: :level, description: 'Level of the impulse'
        param :predelay, 0.0, range: 0.0..0.5, unit: 's', tier: :swap, role: :time, description: 'Silence before the impulse'
        param :length, nil, range: 0.01..30.0, unit: 's', tier: :swap, role: :time, description: 'How much of the impulse is used'
        param :fade, nil, range: 0.0..5.0, unit: 's', tier: :swap, role: :time, description: 'Fade at the end of a shortened impulse'
        param :stretch, 1.0, range: 0.125..8.0, tier: :swap, role: :time, description: 'The impulse longer and lower, or shorter and higher'
        param :reverse, false, tier: :swap, description: 'The impulse backward'
        param :attack, 0.0, range: 0.0..5.0, unit: 's', tier: :swap, role: :time, description: "The impulse's fade-in"
        param :impulse_width, 1.0, range: 0.0..2.0, tier: :swap, role: :mix, description: "The impulse's stereo width"
      end

      # The live settings of GraphNode#haas (:"lead/haas/time").
      module HaasSettings
        extend MB::Sound::Presettable

        param :time, 0.015, range: 0.0005..0.05, unit: 's', clamp: false, role: :time, place: 0, description: 'Delay of the late side (1-35 ms fuse into one sound)'
        param :level, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the late side'
        param :side, :right, range: %i[left right], tier: :swap, description: 'The late side'
      end
    end
  end
end
