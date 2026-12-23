module MB
  module Sound
    module Drums
      # A kit's settings as params (kit-tune-1, 2026-12-13; the maintainer:
      # "I want a kick drum or a drum kit on a track, and I want to tune the
      # kit or the kick on the line where I create it, in addition to having
      # knobs per drum type"): the whole kit's tune (TUNE, semitones; every
      # kit takes it as +tune:+) and each voice's own settings, named
      # :"voice/setting" (:"kick/decay").  A track playing a drum machine
      # entry (`track :drums, L.kit.tr909`) gets them as its knobs
      # (Arrangement::TrackKnobs: :"drums/tune", :"drums/kick/decay"), and
      # a kit entry given settings ahead (`L.kit.tr909.tune(-6)`,
      # `L.kit.tr909.(kick: { decay: 0.8 })`; Library::KitEntry) starts
      # them there.
      #
      #     Drums::KitSettings.params(:tr909).keys.first(4)  # => [:tune, :"kick/tune", :"kick/decay", :"kick/attack"]
      #     Drums::KitSettings.nest(tune: -6, "kick/decay": 0.8)  # => { tune: -6, kick: { decay: 0.8 } }
      module KitSettings
        # The whole kit's tune: every drum's pitch in semitones (fractions
        # are cents), on top of each voice's own tune.  Kits by kind pass it
        # to the sampler's +transpose:+ (Drums::InstalledKits), drum
        # machines to their voices' tonal layers (Machine#kit, TR808.kit).
        TUNE = Param.declare(:tune, 0.0, range: -24.0..24.0, unit: 'semitones',
                             description: 'Pitch of every drum in semitones (which drum each key plays stays)')

        # Settings that stay numbers on a track (not knobs), by design and
        # voice, with the reason: the 808's hats and cymbal share one metal
        # bank only while their tunes are equal numbers (a knob tune gives
        # each its own bank, whose phases differ: drums.md, kit-live-1), so
        # they follow the kit's tune only.
        FIXED = {
          tr808: { closed_hat: [:tune], open_hat: [:tune], cymbal: [:tune] },
        }.freeze

        module_function

        # { name => MB::Sound::Param } for kit design +design+ (a shipped
        # design's name, a library kit entry, or a Machine; see
        # Drums.design): :tune (TUNE), then each voice's numeric settings
        # in definition order as :"voice/setting", at the voice's default,
        # in the range the voice declared (`decay: (0.1..2.0).at(0.47)`),
        # else .range's.  The whole kit's accent, velocity curve, and flam
        # are no voice settings; settings that aren't numbers (the 909
        # crash's decay, nil: rings out) and FIXED ones are left out.
        def params(design)
          machine = Drums.design(design)
          fixed = FIXED.fetch(machine.name, {})
          out = { tune: TUNE }
          machine.voices.each_value do |spec|
            next if spec.silent
            # (level last: a voice's sound first, then its place in the mix)
            spec.defaults.sort_by.with_index { |(k, _), i| [k == :level ? 1 : 0, i] }.each do |setting, value|
              next if Array(fixed[spec.name]).include?(setting)
              declared = spec.params&.[](setting)
              next unless value.is_a?(Numeric)
              range = declared&.range || range(setting, value) or next
              range = numeric_range(range)
              name = Session::Name.join(spec.name, setting)
              # (what the voice declared of its unit, description, and
              # curve if not linear, else the setting's usual ones)
              bent = declared&.curve if declared && declared.curve != :linear
              out[name] = MB::Sound::Param.new(name: name, default: number(value, declared&.unit), range: range, curve: bent || curve(setting, value),
                                               unit: declared&.unit || unit(setting, value), description: declared&.description)
            end
          end
          out
        end

        # +value+ (a number) as a knob in +unit+ holds it: -3.db is -3 on a
        # knob in dB, else a Decibels is its gain.
        def number(value, unit)
          unit == 'dB' && value.is_a?(MB::Sound::Decibels) ? value.db_value : value.to_f
        end

        # A knob range for a kit voice's +setting+ at +value+ (a number),
        # or nil: amounts 0..1, levels 0..2, a tune in Hz (20..2000, or to
        # twice a higher tune: the 808's claves ring at 2500) or, for
        # small values, in semitones (-24..24: the 909's sampled hats and
        # cymbals), decays the Param names table's seconds.  Shared with
        # Arrangement::LiteralBinding.kit_range (bind's knobs).
        def range(setting, value)
          v = Param.magnitude(value).to_f rescue (return nil)
          case setting
          when :tone, :snappy, :punch, :drive, :attack, :sigh then 0.0..1.0
          when :level then 0.0..2.0
          when :tune then semitones?(setting, v) ? -24.0..24.0 : 20.0..[2000.0, 2 * v].max
          when :decay then Param.name_entry(:decay)&.dig(:range)
          end
        end

        # True if +setting+ at +value+ is a tune in semitones (a sampled
        # voice's; small numbers), not in Hz.
        def semitones?(setting, value)
          setting == :tune && value.abs < 30
        end

        # +range+ with numeric ends (Lengths and Pitches as their numbers).
        def numeric_range(range)
          Param.magnitude(range.begin).to_f..Param.magnitude(range.end).to_f
        end

        # The knob curve for +setting+: :exp for tunes in Hz and for decays
        # (even steps in pitch and in time), else linear.
        def curve(setting, value)
          return :exp if setting == :decay
          setting == :tune && !semitones?(setting, value) ? :exp : :linear
        end

        # The unit of +setting+ for listings, or nil.
        def unit(setting, value)
          case setting
          when :tune then semitones?(setting, value) ? 'semitones' : 'Hz'
          when :decay then 's'
          end
        end

        # +settings+ (keywords for a kit) with :"voice/setting" keys gathered
        # into voice Hashes (`"kick/decay": 0.8` -> `kick: { decay: 0.8 }`),
        # merged into any Hash given for the voice; other keys as they are.
        def nest(settings)
          settings.each_with_object({}) do |(k, v), out|
            nm = Session::Name[k] if k.is_a?(Symbol)
            if nm && nm.parts.length == 2
              voice = nm.owner
              out[voice] = (out[voice].is_a?(Hash) ? out[voice] : {}).merge(nm.leaf => v)
            elsif v.is_a?(Hash) && out[k].is_a?(Hash)
              out[k] = out[k].merge(v)
            else
              out[k] = v
            end
          end
        end

        # +settings+ with voice Hashes spread into :"voice/setting" keys (the
        # inverse of .nest): `kick: { decay: 0.8 }` -> `"kick/decay": 0.8`.
        def flatten(settings)
          settings.each_with_object({}) do |(k, v), out|
            if v.is_a?(Hash)
              v.each { |s, x| out[Session::Name.join(k, s)] = x }
            else
              out[k] = v
            end
          end
        end
      end
    end
  end
end
