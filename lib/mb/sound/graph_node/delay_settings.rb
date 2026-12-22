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
        param :dry, 0.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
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
    end
  end
end
