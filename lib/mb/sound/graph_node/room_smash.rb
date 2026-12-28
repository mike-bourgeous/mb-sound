module MB
  module Sound
    module GraphNode
      # A drum room smash (room-smash-1, 2026-11-29): a kit through a fully
      # wet small room, a compressor with a very low threshold, makeup that
      # follows the threshold, and a softclip, blended against the dry kit.
      # The maintainer's live chain on an acoustic SoundFont kit
      # (2026-11-21) as one library effect:
      #
      #     master { it.reverb(:room, wet: -5.1.db).compress(threshold: -50.db, attack: 250.ms).*(30.db).softclip(0.7, 1) }
      #
      # is `master { it.room_smash(:slow_smash) }` (the same gains: the
      # compressor's reference-level auto makeup gives +24 dB at -50 dB, and
      # the drive the other +6 dB).  The default preset attacks in 5 ms, so
      # only the first milliseconds of each hit reach the softclip (his
      # Bench picks: "The clipping should generally only hit the attack",
      # then punch 5 ms with 6 dB of drive on every kit).
      #
      # Knobs (numbers, or nodes such as knobs, which turn without a
      # rebuild):
      # - +room+: the room reverb's level against the dry kit (a linear
      #   gain, or dB like -6.db; 1 is his 0 dB wet).  The room's lows are
      #   made mono below MONO_BELOW for stereo input, so the smash widens
      #   only above the kick and bass.
      # - +smash+: 0..1, how hard.  It moves the compressor's threshold
      #   from THRESHOLD_TOP (0) down by THRESHOLD_RANGE (1; 0.8 is -50 dB)
      #   and its makeup with it (the compressor's auto_makeup: the gain
      #   change at -18 dBFS given back), so harder doesn't mean quieter.
      # - +punch+: the compressor's attack (seconds, a Length such as
      #   5.ms, or a node; default 5 ms): longer lets more of each hit
      #   through, hot, before the smash clamps down, so more of it clips
      #   (0 clips nothing at the defaults).
      # - +drive+: gain into the clipper (dB like 6.db, or a linear gain;
      #   default 6.db).
      # - +clip+: the clipper's curve, a name in CLIPS: :firm (default,
      #   softclip(0.5, 0.75): attacks peak 2.5 dB under full scale), :soft
      #   (softclip(0.7, 1), round 2's), or :hard and :crush, which cap the
      #   attacks lower still.
      # - +blend+: 0..1, the smashed sound against the dry input (a linear
      #   crossfade as in #blend: 0.5 is "New York" parallel compression,
      #   1 the smashed sound alone).
      #
      # Presets are the :smash family of the library (`L.fx.room_smash`,
      # `L.fx.drums.room_smash`); use them with GraphNode#room_smash
      # (DynamicsMethods#room_smash).  Works as a track insert
      # (`fx :drums, :room_smash`), on a bus, or as a master chain.
      module RoomSmash
        extend MB::Sound::Presettable

        # The settings GraphNode#room_smash takes (besides a preset name).
        KEYS = %i[room smash punch drive blend clip].freeze

        # The compressor's fixed settings: ratio, soft knee width (dB), and
        # release (seconds), as #compress's defaults.
        RATIO = 4
        KNEE = 6
        RELEASE = 0.1

        # The smash knob's threshold range: THRESHOLD_TOP dB at smash 0,
        # THRESHOLD_TOP - THRESHOLD_RANGE at smash 1.
        THRESHOLD_TOP = -10.0
        THRESHOLD_RANGE = 50.0

        # The clipper curves after the drive, by name: [method, arguments]
        # (antialiased shapers, each with the same half sample of delay).
        # :soft lets attacks peak at full scale; the others cap them lower,
        # closer to the settled body (about 0.46 at the defaults on a kit's
        # track): :firm a softclip with a lower knee and ceiling, :hard a
        # hard clip at 0.6, :crush a softclip whose knee sits below the body,
        # saturating it too.  Measured on four kit loops (punch 5 ms, drive
        # 6 dB; design/notes/dynamics.md): peaks 0, -2.5, -4.4, -4.4 dBFS,
        # peak-to-loudness ratios 13.6-14.3, 11.7-12.7, 10.4-12.1, 9.8-11.7
        # dB.
        CLIPS = {
          soft: [:softclip, 0.7, 1.0],
          firm: [:softclip, 0.5, 0.75],
          hard: [:clip, -0.6, 0.6],
          crush: [:softclip, 0.35, 0.6],
        }.freeze

        # The room's lows are mono below this frequency (Hz) for stereo
        # input (#mono_below on the reverb's wet sound only).
        MONO_BELOW = 120.0

        preset_family :smash, kind: :effect, label: 'smash preset', keys: KEYS,
          about: 'Drum room smash: sig.room_smash',
          apply: ->(name, input, **options) { input.room_smash(name, **options) },
          code: ->(e) { "sig.room_smash(#{e.name.inspect})" }

        param :room, 1.0, range: 0.0..2.0, role: :level, description: 'Room reverb level against the dry sound (linear gain, or dB like -6.db)'
        param :smash, 0.8, range: 0.0..1.0, role: :tone, description: 'How hard: moves the threshold (-10 dB at 0, -60 dB at 1) and the makeup together'
        param :punch, 0.005, range: 0.0..0.5, unit: 's', role: :time, description: 'Compressor attack: longer lets more of each hit through (and clip)'
        param :drive, 6.db, range: -12.db..24.db, role: :level, description: 'Gain into the clipper (dB like 6.db, or a linear gain)'
        param :blend, 1.0, range: 0.0..1.0, role: :mix, description: 'Smashed against dry, a linear crossfade (0.5 parallel, 1 smashed alone)'
        param :clip, :firm, range: CLIPS.keys, description: 'Clipper curve: :firm, :soft (attacks to full scale), or :hard, :crush (attacks lower)'

        preset :room_smash, room: 1.0, smash: 0.8, punch: 0.005, drive: 6.db, blend: 1.0, clip: :firm,
          tags: %i[drums crushed compression], about: 'A kit through a fully wet room, smashed: -50 dB threshold, 5 ms attack, softclip on the attacks'
        preset :slow_smash, room: 1.0, smash: 0.8, punch: 0.25, drive: 6.db, blend: 1.0, clip: :soft,
          tags: %i[drums crushed compression], about: 'The 2026-11-21 live chain: 250 ms attack and 6 dB of drive, so whole hits clip'

        # The default preset (GraphNode#room_smash without a preset name).
        DEFAULT_PRESET = :room_smash

        # The compressor threshold in dB for a +smash+ number.
        def self.threshold_db(smash)
          THRESHOLD_TOP - THRESHOLD_RANGE * smash
        end

        # Builds a room smash of +input+ (a node or a bundle; see
        # DynamicsMethods#room_smash).  Returns a node for one channel, a
        # bundle otherwise.
        def self.build(input, preset = nil, **options)
          bad = options.keys - KEYS
          unless bad.empty?
            guess = DidYouMean::SpellChecker.new(dictionary: KEYS).correct(bad[0]).first
            raise ArgumentError, "room_smash: unknown option#{'s' if bad.length > 1} #{bad.map(&:inspect).join(', ')}#{guess ? " (did you mean #{guess.inspect}?)" : ''}"
          end
          unless preset.nil? || preset.is_a?(Symbol) || preset.is_a?(String)
            raise ArgumentError, "room_smash: give a preset name (#{preset_names.map(&:inspect).join(', ')}) or knobs (#{KEYS.map { |k| "#{k}:" }.join(', ')}; got #{preset.inspect})"
          end

          s = preset_settings(preset.nil? ? DEFAULT_PRESET : preset.to_sym).merge(options)
          room = gain(s[:room], 'room', zero: true)
          smash = s[:smash]
          unless smash.respond_to?(:sample) || (smash.is_a?(Numeric) && smash.real? && (0..1).cover?(smash))
            raise ArgumentError, "room_smash smash: is 0..1 (0 gentle, 1 crushed) or a node (got #{smash.inspect})"
          end
          punch = s[:punch]
          if punch.is_a?(Numeric) && !(punch.real? && punch >= 0)
            raise ArgumentError, "room_smash punch: is an attack time (seconds, 5.ms, or a node; got #{punch.inspect})"
          end
          drive = gain(s[:drive], 'drive')
          blend = s[:blend]
          blend = BlendMethods.amount(GraphNode.build_setting(blend))

          cells = EffectSection.new(self, :room_smash, input)
          cells.off(:clip, 'another curve is another clipper')
          room.is_a?(Numeric) && room == 0 ? cells.off(:room, 'room: 0 builds no room') : room = cells.live(:room, room)
          punch = cells.live_time(:punch, punch)
          drive = cells.live(:drive, drive)
          whole = blend.is_a?(Numeric) && blend == 1
          blend = cells.live(:blend, blend)

          channels = input.is_a?(Channels) ? input.channel_count : (input.respond_to?(:channel_count) ? input.channel_count : 1)
          roomed = room_of(input, room, channels)
          curve = CLIPS[s[:clip]]
          unless curve
            guess = DidYouMean::SpellChecker.new(dictionary: CLIPS.keys).correct(s[:clip].to_s).first if s[:clip].is_a?(Symbol)
            raise ArgumentError, "room_smash clip: is #{CLIPS.keys.map(&:inspect).join(', ')} (got #{s[:clip].inspect})#{guess ? "; did you mean #{guess.inspect}?" : ''}"
          end
          node = compressor(roomed, smash, punch)
          cells.hand(:smash, smash) { |v| node.turn(transfer: curve_of(v.to_f), max_gain: 0.0, auto_makeup: DynamicsMethods::AUTO_MAKEUP_REFERENCE) }
          smashed = clip(node.channel_count == 1 ? node.outputs[0] : node, drive, curve)
          return cells.built(smashed) if blend.is_a?(Numeric) && blend == 1

          dry_gain = cells.derive(blend) { |b| BlendMethods.gains(b, :linear)[0] }
          # (the smashed sound alone rings to its end, where a dry one at 0
          # would end it)
          cells.built(whole ? DelayMethods.ring_mix(smashed * blend, input * dry_gain) : input * dry_gain + smashed * blend)
        end

        # +value+ as a gain: nodes pass, Decibels and numbers through
        # Decibels.gain_of (bare numbers are linear gains).
        def self.gain(value, name, zero: false)
          return value if value.respond_to?(:sample)
          Decibels.gain_of(GraphNode.build_setting(value), "room_smash #{name}", zero: zero)
        end

        # +input+ plus its room at +room+ (the room's lows mono for stereo).
        def self.room_of(input, room, channels)
          return input if room.is_a?(Numeric) && room == 0

          wet = input.reverb(:room, dry: 0, wet: room, output_channels: channels, level: Reverb.own_level(:room, level: Reverb.classic_level(8, 4)))
          wet = wet.mono_below(MONO_BELOW) if channels == 2
          input + wet
        end

        # The compressor: +smash+ moves its threshold (a node shifts the
        # curve live), and the reference-level auto makeup follows it.
        def self.compressor(sig, smash, punch)
          live = smash.respond_to?(:sample)
          shift = live ? smash * -THRESHOLD_RANGE + THRESHOLD_TOP : 0
          Dynamics.new(
            sig,
            transfer: curve_of(live ? nil : smash.to_f), down: punch, up: RELEASE, hold: 0, hold_up: true,
            makeup: 0.0, max_gain: 0.0, shift: shift, auto_makeup: DynamicsMethods::AUTO_MAKEUP_REFERENCE,
          )
        end

        # The compressor's curve at +smash+ (nil: a node moves its threshold).
        def self.curve_of(smash)
          t = smash ? threshold_db(smash) : 0.0
          desc = "room smash #{smash ? "#{MB::M.sigfigs(t, 3)} dB" : 'live'} #{RATIO}:1"
          Dynamics::Transfer.corners(t, [[t, 1.0, 1.0 / RATIO]], knee: KNEE, description: desc)
        end

        # +sig+ times +drive+ into the clipper +curve+ (a CLIPS value).
        def self.clip(sig, drive, curve)
          sig = sig * drive unless drive.is_a?(Numeric) && drive == 1
          sig.public_send(*curve)
        end
      end
    end
  end
end
