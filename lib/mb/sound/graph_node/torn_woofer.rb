module MB
  module Sound
    module GraphNode
      # A torn, blown woofer (the seed of the signal-events idea, in the
      # maintainer's words, 2026-12-04: "modeling the behavior of a damaged
      # woofer cone, with pieces of cone material flapping on the changes
      # in direction, and wind rushing through holes in the cone at the
      # midpoint of travel"), behind GraphNode#torn_woofer (alias
      # #blown_speaker).
      #
      # Inside is a GraphNode::SpeakerCone: a mass-spring cone in units of
      # its xmax, with a suspension that stiffens toward its limits, a
      # force factor that falls with excursion, a hard stop, and signal
      # event detectors on its displacement and velocity.  Each damage part
      # is a small voice of library nodes driven by one of the cone's
      # outputs:
      #
      # - +cone+: the cone's own sound, through the driver's breakup peak
      #   and top rolloff (with intermodulation: the bass's excursion moves
      #   the highs' level and, by Doppler, their phase);
      # - +flaps+: torn flaps slapping at the cone's turnarounds (each rings
      #   a short resonator and a band of noise);
      # - +cap+: a loose dust cap rattling at every turnaround;
      # - +wind+: air through the holes, loudest at mid-travel;
      # - +chuffs+: low bursts through a tear at the fastest moments;
      # - +port+: a port's tonal chuff: turbulence at the box tuning ringing
      #   the port pipe's resonances;
      # - +rub+: a misaligned voice coil scraping: stick-slip slips at a rate
      #   of the cone's speed over the winding pitch, through metallic modes
      #   (the coil former and the basket);
      # - +screech+: torn edges grinding: stick-slip at a rate of the cone's
      #   acceleration (so on every note), through inharmonic paper modes;
      # - +pops+: the surround popping at the end of every big swing (the
      #   cone's excursion peaks, not the input's);
      # - +stop+: thuds and clacks when the cone hits its stop.
      #
      # Every part's level is live: a linear gain, Decibels, a node, or a
      # knob (a knob name like :rattle, or a knob), multiplied by +damage+
      # (live too).  A number 0 leaves the part out.  The character settings
      # (sizes, tones, the driver) are read when the speaker builds.
      #
      # Presets are the :torn_woofer family of the library
      # (`L.fx.torn_woofer.torn_cone`); a driver (DRIVERS) gives the
      # resonance, Q, breakup, rolloff, and xmax.
      #
      #     bass.torn_woofer                          # :torn_cone on a 12" woofer
      #     b808.torn_woofer(:loose_dust_cap, driver: :woofer_15)
      #     riff.torn_woofer(:blown, driver: :guitar_12, drive: 3)
      #     sub.torn_woofer(:torn, rub: knob(:rub, 0.5), damage: 2.5)
      #     sub.torn_woofer(:wrecked, only: :screech)   # one part alone
      module TornWoofer
        extend MB::Sound::Presettable

        # Driver presets: +fs+ (resonance, Hz), +q+, +breakup+ ([Hz, dB,
        # bandwidth in octaves]), +rolloff+ (Hz, the top of the driver),
        # +xmax_mm+ (rated travel, for the Doppler shift).
        DRIVERS = {
          woofer_12: { fs: 45, q: 0.75, breakup: [2200, 5.0, 0.5], rolloff: 4500, xmax_mm: 8.0 },
          woofer_15: { fs: 36, q: 0.6, breakup: [1500, 4.0, 0.6], rolloff: 3200, xmax_mm: 10.0 },
          woofer_8: { fs: 62, q: 0.85, breakup: [3200, 5.0, 0.5], rolloff: 6500, xmax_mm: 5.0 },
          guitar_12: { fs: 85, q: 1.8, breakup: [2600, 8.0, 0.4], rolloff: 5000, xmax_mm: 3.0 },
          sub_18: { fs: 30, q: 0.5, breakup: [900, 3.0, 0.7], rolloff: 1800, xmax_mm: 15.0 },
        }.freeze

        # The parts (each one's level is a setting of the same name).
        PARTS = %i[cone flaps cap wind chuffs port rub screech pops stop].freeze

        # Level settings: the parts and +damage+ (live values).
        LEVELS = (PARTS + %i[damage]).freeze

        # The settings GraphNode#torn_woofer takes (besides a preset name).
        KEYS = (LEVELS + %i[
          driver fs q drive stiffen xmax bl doppler intermod breakup rolloff
          flap_count tear flap_tone hole misalign winding rub_tone screech_rate screech_tone
          pop_start pop_tone port_tone box latency impulses
        ]).freeze

        # Levels of the parts at level 1 (calibrated so each preset's parts
        # sit under the cone; see design/notes/signal_events.md).
        GAINS = {
          cone: 1.0, flaps: 1.6, cap: 1.6, wind: 3.0, chuffs: 1.5, port: 2.0, rub: 0.25, screech: 0.25, pops: 0.3, stop: 0.5,
        }.freeze

        # Where the cone hits its stop, in units of its rated xmax (scaled
        # by the +xmax+ setting: a sagging, damaged suspension reaches it
        # sooner).
        LIMIT = 1.4

        # The amplifier's push by default: xmax per full-scale input at low
        # frequencies (a -6 dBFS bass line swings the cone most of its xmax).
        DEFAULT_DRIVE = 1.8

        # The metallic modes a rubbing coil rings ([ratio, amplitude, decay
        # share]; a thin aluminum former and the basket: inharmonic, long).
        RUB_MODES = [[1.0, 1.0, 1.0], [1.47, 0.7, 0.8], [2.09, 0.55, 0.6], [2.83, 0.4, 0.5], [3.92, 0.3, 0.35], [5.4, 0.2, 0.25]].freeze

        # The inharmonic paper modes torn edges screech through (the
        # screech of prototype 2's :wrecked, which rang five ticks at
        # tone * (1 + 0.37 k)).
        SCREECH_MODES = [[1.0, 1.0, 1.0], [1.37, 0.6, 0.8], [1.74, 0.45, 0.7], [2.11, 0.3, 0.55], [2.48, 0.22, 0.45]].freeze

        preset_family :torn_woofer, kind: :effect, label: 'torn woofer preset', keys: KEYS,
          about: 'Torn woofers: a damaged speaker cone whose motion drives flaps, wind, rub, pops (sig.torn_woofer)',
          apply: ->(name, input, **options) { input.torn_woofer(name, **options) },
          code: ->(e) { "sig.torn_woofer(#{e.name.inspect})" }

        LEVEL_NOTE = '(a linear gain, dB, a node, or a knob: live)'

        param :cone, 1.0, range: 0.0..4.0, role: :level, description: "The speaker's own sound #{LEVEL_NOTE}"
        param :flaps, 0.0, range: 0.0..4.0, role: :level, description: "Torn flaps slapping at the turnarounds #{LEVEL_NOTE}"
        param :cap, 0.0, range: 0.0..4.0, role: :level, description: "A loose dust cap rattling at the turnarounds #{LEVEL_NOTE}"
        param :wind, 0.0, range: 0.0..4.0, role: :level, description: "Air through the holes at mid-travel #{LEVEL_NOTE}"
        param :chuffs, 0.0, range: 0.0..4.0, role: :level, description: "Low bursts through a tear at the fastest moments #{LEVEL_NOTE}"
        param :port, 0.0, range: 0.0..4.0, role: :level, description: "A port's tonal chuff #{LEVEL_NOTE}"
        param :rub, 0.0, range: 0.0..4.0, role: :level, description: "A voice coil scraping its gap, metallic stick-slip #{LEVEL_NOTE}"
        param :screech, 0.0, range: 0.0..4.0, role: :level, description: "Torn edges grinding, inharmonic, on every note #{LEVEL_NOTE}"
        param :pops, 0.0, range: 0.0..4.0, role: :level, description: "The surround popping at the end of every big swing #{LEVEL_NOTE}"
        param :stop, 0.6, range: 0.0..4.0, role: :level, description: "Thuds and clacks when the cone hits its stop #{LEVEL_NOTE}"
        param :damage, 1.0, range: 0.0..4.0, role: :level, description: "Scales every damage part (not the cone) #{LEVEL_NOTE}"
        param :driver, :woofer_12, range: DRIVERS.keys, description: 'The driver: resonance, Q, breakup, rolloff, xmax'
        param :fs, 45.0, range: 15.0..200.0, unit: 'Hz', description: 'Cone resonance (default: the driver\'s)'
        param :q, 0.75, range: 0.3..4.0, description: 'Resonance Q (default: the driver\'s)'
        param :drive, DEFAULT_DRIVE, range: 0.0..8.0, role: :tone, description: 'Amplifier push: xmax per full-scale input at low frequencies (a node moves it live)'
        param :stiffen, 0.4, range: 0.0..2.0, description: 'Suspension stiffening toward its limits (compression of big swings)'
        param :xmax, 1.0, range: 0.3..2.0, description: 'Travel left before the stop, relative (below 1: a sagging suspension)'
        param :bl, 0.15, range: 0.0..2.0, description: 'Force factor drop with excursion (intermodulation: the bass dips the highs)'
        param :intermod, 1.0, range: 0.0..4.0, description: 'Scales the force factor drop and the Doppler shift together'
        param :flap_count, 0, range: 0..8, description: 'How many torn flaps'
        param :tear, 0.0, range: 0.0..1.0, description: 'Tear size: lower, looser, louder flaps; chuffs start sooner'
        param :hole, 3000.0, range: 200.0..9000.0, unit: 'Hz', curve: :exp, role: :tone, description: 'Hole size as the wind\'s band: high hisses, low wheezes'
        param :misalign, 0.0, range: 0.0..1.0, description: 'How far off center the coil sits: rubbing starts sooner and rubs everywhere near 1'
        param :winding, 0.04, range: 0.005..0.2, description: 'Wire pitch of the coil winding in xmax units (stick-slip spacing: smaller is higher)'
        param :rub_tone, 2300.0, range: 300.0..9000.0, unit: 'Hz', description: 'The rubbing coil\'s lowest metallic mode'
        param :screech_rate, 900.0, range: 50.0..6000.0, unit: 'Hz', description: 'Screech slips per second at full acceleration'
        param :screech_tone, 1400.0, range: 300.0..9000.0, unit: 'Hz', description: 'The screech\'s lowest paper mode'
        param :pop_start, 0.3, range: 0.0..0.95, description: 'How far toward the stop a swing must go before the surround pops'
        param :pop_tone, 170.0, range: 40.0..2000.0, unit: 'Hz', description: 'The surround pop\'s thump'
        param :port_tone, 620.0, range: 100.0..4000.0, unit: 'Hz', description: 'The port pipe\'s resonance (its first mode)'
        param :box, 40.0, range: 15.0..200.0, unit: 'Hz', description: 'The box tuning, where the port\'s air moves most'

        preset :healthy, bl: 0.15, stop: 0.6,
          tags: %i[speaker clean], about: 'A healthy woofer: the cone\'s color, compression, and clacks only when it hits the stop'
        preset :loose_dust_cap, cap: 0.7, pops: 0.25, stop: 0.6, bl: 0.2, aliases: %i[dusty],
          tags: %i[speaker damage subtle], about: 'A loose dust cap buzzing on every turnaround'
        preset :pinholes, wind: 1.0, hole: 4500.0, pops: 0.2, stop: 0.6, bl: 0.2,
          tags: %i[speaker damage subtle], about: 'Pinholes in the cone: a hiss on the fast part of each swing'
        preset :loose, flap_count: 2, tear: 0.3, flaps: 0.8, wind: 0.4, hole: 2400.0, rub: 0.4, misalign: 0.3,
          pops: 0.4, stop: 0.6, bl: 0.25,
          tags: %i[speaker damage], about: 'A loose flap of cone paper: ticks at the turns, a little air'
        preset :torn, flap_count: 3, tear: 0.5, flap_tone: 1800.0, flaps: 1.0, wind: 0.8, hole: 1400.0, rub: 0.6, misalign: 0.4,
          pops: 0.6, stop: 0.5, bl: 0.3,
          tags: %i[speaker damage], about: 'A torn cone: flap clusters, air through the tear, rub on the biggest notes'
        preset :torn_cone, flap_count: 3, tear: 0.5, flaps: 1.0, wind: 0.2, hole: 4200.0, chuffs: 0.5, rub: 0.3, misalign: 0.2,
          pops: 0.7, stop: 0.7, bl: 0.3,
          tags: %i[speaker damage], about: 'A torn cone: a paper rattle locked to each cycle, the surround popping on big ones'
        preset :rubbing_coil, rub: 1.2, misalign: 0.8, cap: 0.3, xmax: 0.9, pops: 0.5, stop: 0.7, bl: 0.35,
          tags: %i[speaker damage metallic], about: 'A voice coil scraping its gap: metallic stick-slip on the swings'
        preset :blown, flap_count: 4, tear: 0.7, flaps: 1.0, wind: 0.5, hole: 2000.0, chuffs: 0.7, rub: 1.0, misalign: 0.5,
          cap: 0.4, pops: 1.0, stop: 0.9, xmax: 0.75, drive: 2.2, stiffen: 0.25, bl: 0.45,
          tags: %i[speaker damage heavy], about: 'A blown speaker: flaps, breath through holes, rub, a sagging suspension'
        preset :shredded, flap_count: 4, tear: 0.8, flap_tone: 1300.0, flaps: 0.9, wind: 1.2, hole: 800.0, chuffs: 1.0, rub: 0.9,
          misalign: 0.5, pops: 1.0, stop: 1.0, screech: 0.4, xmax: 0.7, drive: 2.2, bl: 0.5,
          tags: %i[speaker damage heavy], about: 'A shredded cone: loud flaps, chuffing holes, rub and clacks'
        preset :wrecked, flap_count: 5, tear: 1.0, flap_tone: 1000.0, flaps: 0.6, wind: 1.4, hole: 500.0, chuffs: 1.2, rub: 1.2,
          misalign: 0.7, pops: 1.2, stop: 1.2, screech: 1.0, screech_tone: 1000.0, xmax: 0.55, drive: 2.5, stiffen: 0.1, bl: 0.6,
          tags: %i[speaker damage heavy], about: 'A kicked-in cab: everything flaps, wheezes, scrapes, screeches, and bottoms out'
        preset :kicked_in, flap_count: 6, tear: 1.0, flaps: 0.6, wind: 0.9, hole: 720.0, chuffs: 1.0, rub: 1.0, misalign: 0.7,
          cap: 0.4, pops: 1.2, stop: 1.0, screech: 0.5, xmax: 0.55, drive: 2.5, stiffen: 0.1, bl: 0.6,
          tags: %i[speaker damage heavy], about: 'A kicked-in cabinet: six flaps, big holes, rub, screech, bottoming'

        # The default preset (GraphNode#torn_woofer without a preset name):
        # the maintainer's most picked woofer (2026-12-04 Bench: break, sub,
        # and mix).
        DEFAULT_PRESET = :torn_cone

        class << self
          # Builds the woofer on +input+ (one channel; GraphNode#torn_woofer
          # runs per channel).  See TornWoofer and GraphNode#torn_woofer.
          def build(input, preset = DEFAULT_PRESET, only: nil, seed: nil, **options)
            bad = options.keys - KEYS
            unless bad.empty?
              guess = DidYouMean::SpellChecker.new(dictionary: KEYS + %i[only seed]).correct(bad[0]).first
              raise ArgumentError, "torn_woofer: unknown setting#{'s' if bad.length > 1} #{bad.map(&:inspect).join(', ')}#{guess ? " (did you mean #{guess.inspect}?)" : ''}"
            end
            preset = DEFAULT_PRESET if preset.nil?
            if DRIVERS.key?(preset)
              raise ArgumentError, "torn_woofer: #{preset.inspect} is a driver; write torn_woofer(:healthy, driver: #{preset.inspect}) or give a damage preset (#{preset_names.map(&:inspect).join(', ')})"
            end
            unless preset.is_a?(Symbol)
              raise ArgumentError, "torn_woofer: give a preset name (#{preset_names.map(&:inspect).join(', ')}) or settings (got #{preset.inspect})"
            end

            defaults = preset_params.transform_values(&:default)
            s = defaults.merge(preset_settings(preset)).merge(options)
            driver = s[:driver]
            drv = DRIVERS.fetch(driver) {
              guess = driver.is_a?(Symbol) && DidYouMean::SpellChecker.new(dictionary: DRIVERS.keys).correct(driver).first
              raise ArgumentError, "torn_woofer: unknown driver #{driver.inspect}#{guess ? " (did you mean #{guess.inspect}?)" : ''}; drivers: #{DRIVERS.keys.map(&:inspect).join(', ')}"
            }
            %i[fs q breakup rolloff].each { |k| s[k] = drv[k] unless options.key?(k) }

            cells = BuilderSection.new(self, :torn_woofer, input)
            levels = level_settings(s, only, cells)
            seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
            dice = Generative::Dice.new(seed)
            sr = input.sample_rate
            num = ->(k) { GraphNode.build_setting(s[k]).to_f }

            tear = num.(:tear)
            count = Integer(GraphNode.build_setting(s[:flap_count]))
            raise ArgumentError, "torn_woofer flap_count: must be 0 or more (got #{count})" if count < 0
            tone = s[:flap_tone].nil? ? 2600.0 - 1800.0 * tear : num.(:flap_tone)
            use = ->(k) { !levels[k].nil? }
            flaps = use.(:flaps) ? Array.new(count) { |i| flap(dice[:flap, i], tear, tone, count) } : []
            flaps << cap_flap if use.(:cap)

            xmax = num.(:xmax)
            raise ArgumentError, "torn_woofer xmax: must be positive (got #{xmax})" unless xmax > 0
            limit = LIMIT * xmax
            misalign = num.(:misalign)
            intermod = num.(:intermod)
            doppler = options.key?(:doppler) ? num.(:doppler) : drv[:xmax_mm] / 1000.0 / 343.0 * sr
            drive = s[:drive]
            drive = GraphNode.build_setting(drive) unless drive.respond_to?(:sample)
            drive = MB::Sound.knob(drive) if drive.is_a?(Symbol)
            drive = cells.live(:drive, drive)
            s[:hole] = cells.live(:hole, s[:hole]) if use.(:wind)

            cone = SpeakerCone.new(
              input,
              fs: s[:fs], q: s[:q], drive: drive, stiffen: num.(:stiffen), limit: limit,
              bl: num.(:bl) * intermod, doppler: doppler * intermod,
              flaps: flaps.map { |f| f.slice(*SpeakerCone::FLAP_DEFAULTS.keys) },
              chuff_threshold: 0.6 - 0.35 * tear,
              pop_start: num.(:pop_start),
              rub_start: use.(:rub) ? limit * (0.9 - 0.6 * misalign) : nil,
              rub_floor: use.(:rub) ? MB::M.max(0.0, misalign - 0.5) * 0.6 : 0.0,
              winding: num.(:winding),
              screech_rate: use.(:screech) ? num.(:screech_rate) : 0.0,
              latency: s[:latency] || 0.002, impulses: s[:impulses] || :bandlimited,
              events: [(:turns if !flaps.empty? || use.(:pops)), (:speed if use.(:chuffs))].compact,
              seed: dice.int(0..(2**31), :cone), sample_rate: sr
            )

            parts = []
            if use.(:cone)
              bf, bdb, bw = s[:breakup]
              tone_node = cone.cone.peq(bf => [bdb.db, bw]).filter(:lowpass, cutoff: s[:rolloff], quality: 0.7)
              parts << scale(tone_node, levels[:cone])
            end

            unless flaps.empty?
              voices = cone.flaps.each_with_index.map { |train, i|
                f = flaps[i]
                body = train.ping(f[:freq], decay: f[:decay])
                env = train.ping(0, decay: f[:decay] * 0.6, phase: 0.25)
                slap = noise(dice, :flap_noise, i).filter(:bandpass, cutoff: f[:freq] * 1.6, quality: 0.8) * env
                [body * (f[:tonal] * f[:gain]) + slap * ((1.0 - f[:tonal]) * f[:gain]), f[:cap]]
              }
              flap_voices = voices.reject { |_, c| c }.map(&:first)
              parts << scale(sum(flap_voices), levels[:flaps]) unless flap_voices.empty?
              cap_voice = voices.find { |_, c| c }
              parts << scale(cap_voice[0], levels[:cap]) if cap_voice
            end

            if use.(:wind)
              parts << scale(noise(dice, :wind).filter(:bandpass, cutoff: s[:hole], quality: 0.7) * cone.wind, levels[:wind])
            end

            if use.(:chuffs)
              env = cone.chuffs.ping(0, decay: 0.04, phase: 0.25)
              parts << scale(noise(dice, :chuff).filter(:lowpass, cutoff: 1400 - 900 * tear, quality: 0.7) * env, levels[:chuffs])
            end

            parts << scale(port(cone, dice, s), levels[:port]) if use.(:port)

            if use.(:rub)
              slips = cone.rub
              rt = num.(:rub_tone)
              metal = slips.resonate(RUB_MODES, rt, decay: 0.05)
              scrape = slips.filter(:highpass, cutoff: rt * 1.5, quality: 0.7) * 0.25
              parts << scale(metal + scrape, levels[:rub])
            end

            if use.(:screech)
              st = num.(:screech_tone)
              spread = 0.85 + 0.3 * dice.rand(:screech_spread)
              parts << scale(cone.screech.resonate(SCREECH_MODES, st * spread, decay: 0.012), levels[:screech])
            end

            if use.(:pops)
              hit = cone.pops
              pt = num.(:pop_tone)
              thump = hit.ping(pt, decay: 0.03)
              snap = noise(dice, :pop).filter(:bandpass, cutoff: pt * 6, quality: 0.9) * hit.ping(0, decay: 0.008, phase: 0.25) * 0.7
              parts << scale(thump + snap, levels[:pops])
            end

            if use.(:stop)
              hit = cone.stop
              thud = hit.ping(95, decay: 0.09)
              clack = hit.ping(1750, decay: 0.012) * 0.5
              click = noise(dice, :stop).filter(:highpass, cutoff: 2000, quality: 0.7) * hit.ping(0, decay: 0.006, phase: 0.25) * 0.6
              parts << scale(thud + clack + click, levels[:stop])
            end

            # (nothing left: silence that ends with the input)
            cells.built(parts.empty? ? cone.cone * 0.0 : sum(parts))
          end

          # The parts' gains: nil for a part left out, else a number or a
          # node (the part's level times +damage+ times its GAINS entry).
          def level_settings(s, only, cells = BuilderSection.new(self, :torn_woofer, MB::Sound.silence))
            picked = only.nil? ? PARTS : Array(only)
            bad = picked - PARTS
            unless bad.empty?
              guess = DidYouMean::SpellChecker.new(dictionary: PARTS).correct(bad[0]).first
              raise ArgumentError, "torn_woofer only: names parts (#{PARTS.map(&:inspect).join(', ')}; got #{bad.map(&:inspect).join(', ')})#{guess ? "; did you mean #{guess.inspect}?" : ''}"
            end
            damage = level(s[:damage], :damage)
            none = damage.is_a?(Numeric) && damage == 0
            damage = none ? damage : cells.live(:damage, damage)
            cells.off(:damage, 'damage: 0 builds none of the parts') if none
            PARTS.to_h { |k|
              if !picked.include?(k)
                cells.off(k, 'only: leaves it out')
                next [k, nil]
              end
              lv = level(s[k], k)
              if lv.is_a?(Numeric) && lv == 0 || (none && k != :cone)
                cells.off(k, "#{none ? 'damage' : k}: 0 leaves the part out")
                next [k, nil]
              end
              lv = cells.live(k, lv)
              # (at rest the number the written ones give)
              if [lv, damage].any?(BuilderSection::Setting) && [lv, damage].all? { |v| v.is_a?(Numeric) || v.is_a?(BuilderSection::Setting) }
                of = k == :cone ? [lv] : [lv, damage]
                next [k, FromHeld.new(*of, sample_rate: of.grep(BuilderSection::Setting).first&.sample_rate || 48000) { |a, b| b.nil? ? a * GAINS[k] : a * GAINS[k] * b }]
              end
              g = product(lv, GAINS[k])
              g = product(g, damage) unless k == :cone
              [k, g]
            }
          end

          # A level setting as a number (linear gain) or a node (live).
          def level(v, name)
            v = MB::Sound.knob(v) if v.is_a?(Symbol)
            return v if v.respond_to?(:sample) # (nodes and knobs: live)
            v = GraphNode.build_setting(v)
            Decibels.gain_of(v, "torn_woofer #{name}", zero: true)
          end

          # +a+ times +b+ (numbers multiply; nodes make a product).
          def product(a, b)
            return a * b if a.is_a?(Numeric) && b.is_a?(Numeric)
            return b if a.is_a?(Numeric) && a == 1
            return a if b.is_a?(Numeric) && b == 1
            return b * a if a.is_a?(Numeric)
            a * b
          end

          private

          def scale(node, gain)
            return node if gain.is_a?(Numeric) && gain == 1
            node * gain
          end

          def sum(nodes)
            nodes.length == 1 ? nodes[0] : nodes.reduce(:+)
          end

          # The port's tonal chuff: the cone's air velocity at the box
          # tuning, past a threshold, squared (turbulence), opening noise
          # through the port pipe's first three modes.
          def port(cone, dice, s)
            air = cone.velocity.filter(:bandpass, cutoff: s[:box], quality: 1.5).abs
            turb = (air - 0.15).aclip(0, nil)
            turb = (turb * turb).smooth(0.004)
            pipe = GraphNode.build_setting(s[:port_tone]).to_f
            ring = noise(dice, :port).filter_bank([pipe, pipe * 2, pipe * 3], width: 18.0, gain: [1.0, 0.5, 0.25])
            ring * turb
          end

          # One torn flap of +count+: its stiffness drawn at random, its size
          # from +tear+, ringing near +tone+.
          def flap(d, tear, tone, count)
            stiff = d.rand(:stiffness)
            {
              slack: 0.02 + 0.2 * tear * d.rand(:slack),
              threshold: 0.03 + 0.3 * d.rand(:threshold),
              delay: (0.0002 + 0.0016 * (1.0 - stiff)) * (0.6 + tear),
              level: 1.0,
              jitter: 0.25,
              freq: tone * (0.6 + 0.8 * stiff),
              decay: 0.004 + 0.014 * (1.0 - stiff),
              tonal: 0.35,
              gain: (0.4 + tear) / Math.sqrt(count), # (more flaps: denser, not louder)
              cap: false,
            }
          end

          # A loose dust cap: light and quick, rattling at every turnaround.
          def cap_flap
            {
              slack: 0.01, threshold: 0.03, delay: 0.0003, level: 1.0, jitter: 0.15,
              freq: 2900.0, decay: 0.003, tonal: 0.6, gain: 1.0, cap: true,
            }
          end

          def noise(dice, *key)
            MB::Sound.noise(:white, seed: dice.int(0..(2**31), :noise, *key))
          end
        end
      end
    end
  end
end
