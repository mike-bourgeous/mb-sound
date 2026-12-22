module MB
  module Sound
    module GraphNode
      # Tape echoes (delay-fx-1): a delay whose repeats run through a tape
      # sim on every pass, one sample at a time in a feedback loop
      # (FeedbackLoop): wow and flutter wobble the delay time (a slow
      # random drift and a sine), and every pass runs through a highpass
      # and a lowpass for the tape's band (+low_cut:+, +tone:+) and
      # saturation (+drive:+).  The
      # loop's own delay absorbs the insert's latency, so the repeats stay
      # +time+ apart on average.
      #
      # Presets are the :delay family of the library (`L.fx.delay.dub`,
      # `find 'dark echo'`); use them with GraphNode#tape_echo
      # (StereoDelayMethods#tape_echo):
      #
      #     play keys.tape_echo(:dub)
      #     play keys.tape_echo(:tape, time: 1.n8.dotted, feedback: 0.6)
      #     play drums.tape_echo(:ping_pong, mix: 0.25)
      module TapeEcho
        extend MB::Sound::Presettable

        # The settings a tape echo takes (see StereoDelayMethods#tape_echo).
        KEYS = %i[time feedback mix tone low_cut drive wow flutter stereo spread].freeze

        # Stereo modes: :mono (one tape per channel), :ping_pong (repeats
        # alternate left and right; stereo out).
        STEREO = %i[mono ping_pong].freeze

        # The wow rate (Hz; a smooth random drift, GraphNode::Drift) and the
        # flutter rate (Hz; a sine).
        WOW_RATE = 0.7
        FLUTTER_RATE = 6.5

        # Latency compensation of the echo loops: the group delay at DC
        # (FeedbackLoop's compensate: :dc).  The :pitch mode measures the
        # loop's phase at 1 / time, a few Hz for an echo, where the tape's
        # highpass leads by up to 180 degrees: repeats landed up to half an
        # echo late (measured on master-ai 8c7c1c24: `delay(0.1, feedback:
        # 0.5) { |fb| fb.filter(200.hz.highpass(quality: 0.5)).filter(3000.hz.lowpass(quality: 0.5)) }`
        # put its first echo 2321 samples late; #delay's insert loops use
        # :echo since omnibus16, which lands the same echoes as :dc).  :dc
        # costs less than :echo while the wobbling delay time moves.
        COMPENSATE = :dc

        # Delay time smoothing: off; the wobble is smooth anyway.  (Chosen
        # when #delay's default smoothing started a node delay time at 0 and
        # glided it up, until omnibus16: a 0.375 s wobbled time read
        # 1200-1600 samples in the first buffers, so the tail ended before
        # the first echo.)
        SMOOTH = false

        preset_family :delay, kind: :effect, label: 'tape echo preset', keys: KEYS,
          about: 'Tape echoes: sig.tape_echo(:dub)',
          apply: ->(name, input, **options) { input.tape_echo(name, **options) },
          code: ->(e) { "sig.tape_echo(#{e.name.inspect})" }

        param :time, 0.375, range: 0.001..4.0, unit: 's', clamp: false, role: :time, description: 'Echo time (seconds or a musical length)'
        param :feedback, 0.5, range: 0.0..1.2, role: :tone, description: 'How much of each repeat comes back (above 1 the saturation holds it)'
        param :mix, 0.35, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade (0 dry, 1 wet)'
        param :tone, 3500.0, range: 300.0..16000.0, unit: 'Hz', role: :tone, description: 'Lowpass cutoff in the loop (darker repeats below)'
        param :low_cut, 150.0, range: 20.0..1000.0, unit: 'Hz', role: :tone, description: 'Highpass cutoff in the loop'
        param :drive, 1.5, range: 0.0..10.0, role: :tone, description: 'Saturation drive in the loop (0 clean)'
        param :wow, 0.3, range: 0.0..2.0, unit: 'ms', role: :mod, description: 'Slow random delay wobble depth in ms'
        param :flutter, 0.05, range: 0.0..0.5, unit: 'ms', role: :mod, description: 'Fast delay wobble depth in ms'

        preset :reel, time: 3.n16, feedback: 0.5, mix: 0.35, tone: 3500.0, low_cut: 150.0, drive: 1.5, wow: 0.3, flutter: 0.05,
          tags: %i[warm tape echo], about: 'A warm reel-to-reel echo on dotted eighths (3/16), darker every repeat'
        preset :slapback, time: 0.11, feedback: 0.12, mix: 0.3, tone: 5000.0, low_cut: 120.0, drive: 1.2, wow: 0.1, flutter: 0.03,
          tags: %i[short rockabilly vocal], about: 'One quick 110 ms tape slap (rockabilly vocals, guitars)'
        preset :ping_pong, time: 1.n8, feedback: 0.55, mix: 0.3, tone: 4000.0, low_cut: 200.0, drive: 1.2, wow: 0.15, flutter: 0.03,
          stereo: :ping_pong, spread: 1.0,
          tags: %i[stereo wide echo], about: 'Tape repeats bouncing left and right on eighths'
        preset :dub, time: 3.n8, feedback: 0.72, mix: 0.4, tone: 1800.0, low_cut: 300.0, drive: 2.5, wow: 0.5, flutter: 0.08,
          tags: %i[dark dub long saturated], about: 'Dark, saturated dub echo on dotted quarters, ringing on'

        # Builds a tape echo of +input+ (a node or a bundle) from preset
        # +name+ and +options+ (see StereoDelayMethods#tape_echo).
        def self.build(input, name, seed: nil, **options)
          bad = options.keys - KEYS
          unless bad.empty?
            guess = DidYouMean::SpellChecker.new(dictionary: KEYS + [:seed]).correct(bad[0]).first
            raise ArgumentError, "tape_echo: unknown option#{'s' if bad.length > 1} #{bad.map(&:inspect).join(', ')}#{guess ? " (did you mean #{guess.inspect}?)" : ''}"
          end

          s = { stereo: :mono, spread: 1.0 }.merge(preset_settings(name)).merge(options)
          unless STEREO.include?(s[:stereo])
            raise ArgumentError, "tape_echo stereo: is #{STEREO.map(&:inspect).join(' or ')} (got #{s[:stereo].inspect})"
          end
          seed ||= MB::Sound.next_seed

          cells = EffectSection.new(TapeEchoSettings, :tape_echo, input)
          s = live(cells, s) if cells.live?
          l, r = StereoDelayMethods.sides(input, 'tape_echo')
          out = if s[:stereo] == :ping_pong
            ping_pong(l.equal?(r) ? l : (l + r) * 0.5, l, r, s, seed)
          elsif l.equal?(r) && !input.is_a?(Channels)
            mono(l, s, seed)
          else
            Channels.new([mono(l, s, seed), mono(r, s, seed + 1)])
          end
          cells.built(out)
        end

        # The settings +s+ with those that can be live in +cells+, and under
        # :cells the section, under :drifts the wow's drifts it moves.
        def self.live(cells, s)
          s = s.merge(cells: cells, drifts: [])
          room = DelayMethods.room([s[:time]], 1.0)
          s[:room] = s[:stereo] == :ping_pong ? room * 2 : room
          s[:time] = cells.live_time(:time, s[:time])
          s[:feedback] = cells.live(:feedback, s[:feedback])
          s[:mix] = cells.live(:mix, s[:mix].is_a?(Numeric) && s[:mix].real? ? s[:mix].to_f.clamp(0.0, 1.0) : s[:mix])
          s[:least_drive] = s[:drive].is_a?(Numeric) ? s[:drive].to_f.clamp(MIN_LIVE_DRIVE, MIN_TURNED_DRIVE) : MIN_LIVE_DRIVE
          { tone: 'lowpass', low_cut: 'highpass', drive: 'saturation' }.each do |n, what|
            v = s[n]
            v.nil? || v == 0 ? cells.off(n, "at 0 there is no #{what} in the loop") : s[n] = cells.live(n, v)
          end
          if s[:wow].is_a?(Numeric) && s[:wow] > 0
            cells.hand(:wow, s[:wow]) { |ms| s[:drifts].each { |d| d.range = (-ms / 1000.0)..(ms / 1000.0) } }
          else
            s[:wow].respond_to?(:sample) ? s[:wow] = cells.live(:wow, s[:wow]) : cells.off(:wow, 'at 0 the tape runs steady')
          end
          s[:flutter] = cells.live(:flutter, s[:flutter]) if s[:flutter].respond_to?(:sample)
          cells.off(:flutter, "it is the level of the flutter's own sine")
          if s[:stereo] == :ping_pong then s[:spread] = cells.live(:spread, s[:spread])
          else cells.off(:spread, 'for stereo: :ping_pong')
          end
          s
        end

        # A tape's delay line on +sig+ for +time+.
        def self.line(sig, time, s)
          DelayMethods.build(sig, time, smooth: SMOOTH, max_delay: s[:room] || 1.0)
        end

        # One tape: dry and echoes of +sig+ mixed.
        def self.mono(sig, s, seed)
          g = s[:feedback]
          time = wobbled(s[:time], s, [seed])
          echoes = sig.feedback(sustain: false, compensate: COMPENSATE) { |fb, inp| color(line(inp + fb * g, time, s), s) }
          StereoDelayMethods.wet_dry([sig], [echoes], dry: 1, wet: 1, mix: s[:mix], cells: s[:cells]).outputs[0]
        end

        # Tape ping-pong: the right repeats are a loop of one 2 x +time+
        # delay through two tape passes (the left pass and the right pass,
        # their wobbles summed in the one delay's time, so latency
        # compensation keeps the repeats 2 x +time+ apart on average), and
        # the left repeats are the input plus the fed-back right repeats
        # through +time+ and a tape pass outside the loop (a loop's inner
        # nodes can't be read outside it).
        def self.ping_pong(mono_in, l, r, s, seed)
          g = s[:feedback]
          twice = s[:cells] ? s[:cells].derive(s[:time]) { |t| t * 2 } : s[:time] * 2
          long = wobbled(twice, s, [seed, seed + 1]) # (Durations, Lengths, numbers, and nodes double)
          right = mono_in.feedback(sustain: false, compensate: COMPENSATE) { |fb, inp|
            color(color(line(inp + fb * g, long, s), s), s) * g
          }
          left = color(line(DelayMethods.ring_sum(mono_in, right * g), wobbled(s[:time], s, [seed + 2]), s), s)

          echoes = Channels.new([left, right])
          spread = s[:spread]
          if spread.is_a?(BuilderSection::Setting) && spread.held_number == 1
            # (as the code's 1, which leaves the sides alone, each side's last
            # echo is heard: a width ends with the first of them)
            near, far = [1, -1].map { |k| s[:cells].derive(spread) { |v| (v * k + 1) * 0.5 } }
            echoes = Channels.new([[near, far], [far, near]].map { |a, b| DelayMethods.ring_sum(left * a, right * b) })
          elsif !(spread.is_a?(Numeric) && spread == 1)
            echoes = echoes.width(spread)
          end
          StereoDelayMethods.wet_dry([l, r], echoes.outputs, dry: 1, wet: 1, mix: s[:mix], cells: s[:cells])
        end

        # The delay time +time+ plus one wow and flutter wobble per seed in
        # +seeds+ (tape passes), in seconds (a Duration follows the tempo
        # through Sequence::TempoNode), or +time+ itself without wobble.
        # Depths are ms: numbers, or nodes (knobs) that move them live
        # (delays-2; a node depth always builds its wobble, scaling a
        # unit-depth drift or sine).
        def self.wobbled(time, s, seeds)
          wow = s[:wow]
          flutter = s[:flutter]
          live_wow = wow.respond_to?(:sample)
          live_flutter = flutter.respond_to?(:sample)
          wow = wow.to_f / 1000.0 unless live_wow
          flutter = flutter.to_f / 1000.0 unless live_flutter
          return time unless live_wow || live_flutter || wow > 0 || flutter > 0

          t = Sequence::TempoNode.seconds_source(time)
          seeds.each do |sd|
            if live_wow
              t = t + MB::Sound.drift(WOW_RATE, range: -1.0..1.0, seed: sd) * (wow * 0.001)
            elsif wow > 0
              drift = MB::Sound.drift(WOW_RATE, range: -wow..wow, seed: sd)
              s[:drifts]&.push(drift)
              t = t + drift
            end
            if live_flutter
              t = t + FLUTTER_RATE.hz.sine * (flutter * 0.001)
            elsif flutter > 0
              t = t + FLUTTER_RATE.hz.sine.at(flutter)
            end
          end
          t
        end

        # The smallest drive a live +:drive:+ node divides by: drive 0 then
        # reads as this nearly linear drive (softclip's small-signal gain is
        # 1), where a number 0 leaves the saturation out.
        MIN_LIVE_DRIVE = 1e-3

        # The least drive a turned setting reaches (unless the code's own is
        # lower).  The gain up and the gain down are half a sample apart
        # through the antialiased clipper, so on a ramp toward 0 they miss
        # each other by half its last step: 1e-3 left a sample of three times
        # the level.  The clipper is a straight line up to 0.25 / 0.1, so
        # below this drive changes nothing.
        MIN_TURNED_DRIVE = 0.1

        # The tape's color on +sig+ (one pass): a highpass and a lowpass
        # for its band, then saturation.  Numbers fix a setting when the
        # tape builds (0 or nil leaves that stage out); nodes (knobs) move
        # it live (delays-2): cutoffs into the filters, a drive node into
        # `(sig * drive).softclip / drive` (at least MIN_LIVE_DRIVE).
        def self.color(sig, s)
          lc = s[:low_cut]
          tone = s[:tone]
          sig = sig.filter(:highpass, cutoff: lc, quality: 0.5**0.5) if lc.respond_to?(:sample) || (lc && lc > 0)
          sig = sig.filter(:lowpass, cutoff: tone, quality: 0.5**0.5) if tone.respond_to?(:sample) || (tone && tone > 0)
          drive = s[:drive]
          if drive.is_a?(BuilderSection::Setting)
            # (a live drive that rests plays as its number, as below)
            floor = s[:least_drive]
            least = ->(d) {
              case d
              when Numeric then MB::M.max(d.to_f, floor)
              when Numo::NArray then d.clip(floor, Float::INFINITY)
              else d.aclip(floor, Float::INFINITY)
              end
            }
            up = s[:cells].derive(drive, &least)
            down = s[:cells].derive(drive) { |d| 1.0 / least.(d) }
            return (sig * up).softclip * down
          end
          if drive.respond_to?(:sample)
            d = drive.aclip(MIN_LIVE_DRIVE, Float::INFINITY)
            return (sig * d).softclip / d
          end
          drive = drive.to_f
          sig = (sig * drive).softclip * (1.0 / drive) if drive > 0
          sig
        end
      end
    end
  end
end
