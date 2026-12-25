module MB
  module Sound
    module Library
      # Kit entries given settings ahead (kit-tune-1, 2026-12-13; the
      # maintainer: "I want a kick drum or a drum kit on a track, and I want
      # to tune the kit or the kick on the line where I create it"; his
      # guesses `L.kit.tr909.tune(-6)`, `L.kit.tr909.call(kick: { tune: 50
      # })`, `L.kit.fit909_kick.transpose(-4)`, `.call.tune(-4)`).  A kit
      # entry (L.kit: drum machines, fitted designs, kits by kind) takes:
      #
      # - `.tune(semitones)`: the whole kit's tune (Drums::KitSettings::TUNE:
      #   every drum's pitch; a number, fractions are cents, or an Interval);
      # - `.transpose(step)`: moves the notes coming in by +step+ keys, so
      #   each rhythm plays the drum that far away ("Transposing a kit is
      #   sometimes done intentionally to move rhythms to different drums";
      #   Clip#transpose, Sequence::Kit#transpose, MIDI::Stream#transpose);
      # - `.(kick: { decay: 0.8 }, shuffle: 2)` without a clip: settings for
      #   when it plays (partial application).
      #
      # Each returns the entry with those settings given (Entry#given), so
      # they chain in any order (`L.kit.tr909.tune(-6).transpose(2)`) and a
      # track plays it: `track :drums, L.kit.tr909.tune(-6)`.  Calling it
      # with a source builds the kit with the given settings first, then the
      # call's own (`L.kit.tr909.tune(-6).(clip, kick: { decay: 0.8 })`).
      # On a track, the given numbers are where the track's knobs start
      # (:"drums/tune", :"drums/kick/decay"; Entry#params,
      # Arrangement::TrackKnobs).
      module KitEntry
        # Settings a kit entry keeps as given that aren't the kit's own
        # keywords: :transpose (applied to the source; see .source_for).
        OWN = %i[transpose].freeze

        module_function

        # +entry+ with the whole kit's tune +semitones+ (see the module).
        def tune(entry, semitones = (no_value = true))
          if no_value
            raise ArgumentError, "#{text(entry)}.tune takes semitones: #{entry.head_path}.tune(-6) (fractions are cents; 35.cents works too)"
          end
          MB::Sound::Drums.kit_tune(semitones) # (checks it)
          v = semitones.is_a?(MB::Sound::Interval) ? semitones.semitones : semitones
          with(entry, tune: v)
        end

        # +entry+ with its source's notes moved by +step+ (added to any step
        # given before; see the module).
        def transpose(entry, step = (no_value = true))
          if no_value
            raise ArgumentError, "#{text(entry)}.transpose takes a step: #{entry.head_path}.transpose(2) " \
                                 '(moves each rhythm 2 keys up, onto another drum; .tune(2) pitches the drums instead)'
          end
          step = step.semitones if step.is_a?(MB::Sound::Interval)
          unless step.is_a?(Numeric) && step.real?
            raise ArgumentError, "#{text(entry)}.transpose takes a number of keys (got #{step.inspect}): #{entry.head_path}.transpose(2)"
          end
          before = entry.given[:transpose] || 0
          total = before + step
          total = total.to_i if total.is_a?(Float) && total == total.round && !step.is_a?(Float)
          with(entry, transpose: total)
        end

        # What Entry#call does for kit +entry+: without arguments (or with
        # settings only), the entry with those settings given; with a
        # source, the kit built with the given settings, then +kwargs+.
        def call(entry, args, kwargs, &block)
          return with(entry, kwargs) if args.empty? && block.nil?

          source, *rest = args
          # (each split before they merge: a track's knob for a hat's `tone`
          # would take the place of `tone: { ... }`, its oscillators')
          nested = [entry.given.except(*OWN), kwargs].map { |x| MB::Sound::Drums::KitSettings.nest(x) }
          nested[1] = held_numbers(entry, nested[1])
          parts = nested.map { |x| inner_paths(x) { |k, v| kit_word?(entry, k, v) } }
          merged = merge(parts[0][0], parts[1][0])
          inner = parts[0][1].merge(parts[1][1])
          unless inner.empty?
            c = MB::Sound::Session::Container.current
            unless c
              raise ArgumentError, "#{entry.head_path}.with(...) sets nodes inside its voices (#{inner.keys.join(', ')}), which a track holds for now: " \
                                   "track :name, clip, #{entry.head_path}.with(...)"
            end
            c.override(inner, kit_parts(entry))
          end
          [source_for(entry, source), *rest, merged]
        end

        # The first words of kit +entry+'s inner paths: its drums and what they
        # share, of which a build has those its clip plays.
        def kit_parts(entry)
          machine = (MB::Sound::Drums.design(entry) rescue nil)
          [*machine&.names, *MB::Sound::Drums::KIT_PARTS].map(&:to_s)
        end

        # [settings, inner] of nested kit +settings+: the voices' own
        # settings for the drum machine, and the values its voices' nodes
        # take by path ({ "kick/env/sustain" => 0.3 }: a voice's Hash
        # holding a Hash, or a cable's or level's leaf, `"resonator.level"`),
        # which a track's container places as cells
        # (Session::Container#override; K40, knobs fixes 3: a set saving a
        # kit track's edited inner cell as `with(kick: { env: { ... } })`
        # wouldn't load).  The block says which keys are the kit itself, not a
        # voice (#kit_word?), whose settings are all the track's.
        def inner_paths(settings)
          inner = {}
          out = settings.to_h { |k, v|
            next [k, v] unless v.is_a?(Hash)
            own = {}
            kit = block_given? && yield(k, v)
            v.each do |s, x|
              path = MB::Sound::Session::Name.join(k, s)
              if x.is_a?(Hash) then Variants.flatten(path, x, inner)
              elsif kit then inner[path] = x.is_a?(Symbol) ? x : Variants.number(x, nil)
              elsif inner_setting?(s, x) then inner[path] = Variants.number(x, nil)
              else own[s] = x
              end
            end
            [k, own]
          }
          [out.reject { |_, v| v.is_a?(Hash) && v.empty? }, inner.transform_keys(&:to_s)]
        end

        # True where +k+ => +v+ gives settings of kit +entry+ itself, by the
        # word its track names it with (`tr808: { accent: 9.db }`, as a set
        # saves a turned one): what Drums::Kit declares, under a key that is
        # no voice (one may have an accent of its own); or of a part its
        # voices share (`metal: { tone: { frequency: 210 } }`), which the
        # track checks as it builds.
        def kit_word?(entry, k, v)
          return false unless v.is_a?(Hash) && !v.empty?
          # (a sampled kit has no voices to set: what isn't a drum's name is a
          # node of it, `env: { velocity_low: 1 }`, as a set saves a turned one)
          return MB::Sound::Drums::TR808.voice_name(k).nil? if entry.family == :installed

          part = MB::Sound::Drums::KIT_PARTS.include?(k.to_sym)
          return false unless part || (v.keys.map(&:to_sym) - MB::Sound::Drums::Kit.declared.keys).empty?
          machine = MB::Sound::Drums.design(entry) rescue nil
          (machine || MB::Sound::Drums::TR808).voice_name(k).nil?
        end

        # True for a voice's setting +s+ (value +x+) that is a path into its
        # graph (see .inner_paths): a Hash, or a cable's or level's leaf.
        def inner_setting?(s, x)
          x.is_a?(Hash) || !MB::Sound::Session::Name.cable_leaf(s).last.nil?
        end

        # +source+ with +entry+'s given transpose applied (the notes go to
        # the drums that many keys away), else +source+.
        def source_for(entry, source)
          step = entry.given[:transpose]
          return source if step.nil? || step == 0 || source.nil?

          case source
          when Sequence::Kit
            # (unnamed rows, as a drum machine's shuffle leaves them: a swap
            # makes the transform again from the new kit's rows)
            Sequence::Kit.new(source.transposed_rows(step), row_names: false)
          when Sequence::Clip, MIDI::Stream then source.transpose(step)
          else
            stream = MIDI::Stream.for(source) rescue nil
            unless stream
              raise ArgumentError, "#{text(entry)} moves notes, and #{source.class.name.split('::').last} has none to move " \
                                   '(give a clip, a grid, or a MIDI source)'
            end
            stream.transpose(step)
          end
        end

        # +entry+ with +settings+ given on top of those it has (voice
        # Hashes merged setting by setting; voice aliases read as their
        # voices: `bd:` is the kick), checked against the kit's voices and
        # settings where the entry knows them.
        def with(entry, settings)
          return entry if settings.empty?

          settings = held_numbers(entry, normalize(entry, settings))
          check_ranges(entry, settings)
          entry.copy(given: Library.deep_freeze(merge(entry.given, settings)))
        end

        # The units typed value +x+ is read in (a setting declared in
        # another refuses it, as `turn` does), or nil for other values.
        def typed_units(x)
          case x
          when MB::Sound::Pitch then %w[Hz]
          when MB::Sound::Length, MB::Sound::Sequence::Duration then %w[s]
          when MB::Sound::Interval then %w[semitones st oct]
          end
        end

        # +settings+ (nested) with each typed value as the number its
        # setting's knob holds: `tune: 300.hz` is 300.0, `decay: 300.ms`
        # 0.3, and `weight: 3.db` 3.0 for a setting in dB.  A level's
        # Decibels stays the gain it is, an Interval the semitones it is, a
        # tempo length follows the tempo, and a setting without a unit gets
        # what was given (a level of 4.hz is a 4 Hz tremolo).  Raises
        # ArgumentError for a value in another unit (200.ms for a decay that
        # is a multiple).
        def held_numbers(entry, settings)
          typed = ->(x) { x.is_a?(MB::Sound::Decibels) || typed_units(x) }
          return settings unless settings.any? { |_, v| v.is_a?(Hash) && v.any? { |_, x| typed.(x) } }
          params = entry.copy(given: {}).params
          machine = MB::Sound::Drums.design(entry) rescue nil
          settings.to_h { |voice, v|
            next [voice, v] unless v.is_a?(Hash)
            [voice, v.to_h { |k, x|
              param = params[Session::Name.join(machine&.voice_name(voice) || voice, k)] if typed.(x)
              [k, param ? held_number(entry, param, x) : x]
            }]
          }
        end

        # Typed value +x+ as +param+'s number (see .held_numbers).
        def held_number(entry, param, x)
          units = typed_units(x)
          if units && param.unit && !units.include?(param.unit)
            voice, setting = MB::Sound::Session::Name[param.name].parts
            raise ArgumentError, "#{entry.head_path}.with(#{voice}: { #{setting}: #{RubyValue.text(x) || x.inspect} }): #{param.name} is " \
                                 "#{param.unit == 'x' ? 'a multiple' : "in #{param.unit}"}#{" (#{param.description})" if param.description}; give a number" \
                                 "#{" (tune: beside the voices pitches the whole kit in semitones)" if x.is_a?(MB::Sound::Interval) && param.unit == 'Hz'}"
          end
          case x
          when MB::Sound::Decibels then MB::Sound::Drums::KitSettings.number(x, param.unit).then { |n| param.unit == 'dB' ? n : x }
          when MB::Sound::Pitch then param.unit == 'Hz' ? x.frequency.to_f : x
          when MB::Sound::Sequence::Duration then x
          when MB::Sound::Length then param.unit == 's' && x.fixed? ? x.to_seconds.to_f : x
          else x
          end
        end

        # Raises ArgumentError for a numeric setting of +settings+ (nested,
        # normalized) outside its knob's range (see Variants.in_range).
        def check_ranges(entry, settings)
          flat = MB::Sound::Drums::KitSettings.flatten(settings.except(*OWN))
          return if flat.empty?
          params = entry.copy(given: {}).params
          flat.each do |name, v|
            prm = params[name] or next
            next unless (v.is_a?(Numeric) && v.real?) || v.is_a?(MB::Sound::Interval)
            Variants.in_range(entry, name, prm, v)
          end
        end

        # The entry's knob params with given numbers as their defaults (see
        # Entry#params): a given setting that isn't a number (a node, an
        # LFO) is no knob (it plays as given), and a range widens to hold a
        # given number outside it.
        def params(entry, params)
          given = MB::Sound::Drums::KitSettings.flatten(entry.given.except(*OWN))
          return params if given.empty?

          params.each_with_object({}) do |(name, prm), out|
            # (a Hash is for the node of that name: a hat's `tone` is its
            # setting and its oscillators, `tone: { amplitude: 0.2 }`)
            next out[name] = prm if !given.key?(name) || given[name].is_a?(Hash)

            v = given[name]
            v = v.semitones if v.is_a?(MB::Sound::Interval)
            next unless v.is_a?(Numeric) && v.real?

            r = prm.range
            if r && prm.bounded?
              lo = [MB::Sound::Param.magnitude(r.begin).to_f, v.to_f].min
              hi = [MB::Sound::Param.magnitude(r.end).to_f, v.to_f].max
              r = lo..hi
            end
            out[name] = MB::Sound::Param.new(name: name, default: v.to_f, range: r, curve: prm.curve, unit: prm.unit, description: prm.description)
          end
        end

        # Ruby for +entry+ with its given settings: `L.kit.tr909.tune(-6)`,
        # `L.kit.tr909.transpose(2).with(kick: { decay: 0.8 })`.
        def text(entry, given = entry.given)
          out = +entry.head_path
          out << ".tune(#{RubyValue.text(given[:tune])})" if given.key?(:tune)
          out << ".transpose(#{RubyValue.text(given[:transpose])})" if given.key?(:transpose)
          rest = given.except(:tune, :transpose)
          # (as typed: `.with(...)`; `.(...)` read as a call, playing it;
          # ux-test of live knobs M1b, friction 2)
          out << ".with(#{RubyValue.kwargs(rest) { |x| RubyValue.text(x) || x.inspect }})" unless rest.empty?
          out
        end

        # Ruby for +entry+ in a set document: the settings given that its
        # track's knobs don't hold (a transpose, a shuffle; the tune and the
        # voices' numeric settings are knobs, saved as knob lines), or nil
        # when the knobs hold them all.  Raises RubyValue::Unprintable for a
        # setting without Ruby (a node).
        def saved_text(entry)
          knobs = entry.copy(given: {}).params.keys
          left = MB::Sound::Drums::KitSettings.flatten(entry.given).reject { |k, v| knobs.include?(k) && v.is_a?(Numeric) }
          return nil if left.empty?
          left.each_value { |v| RubyValue.to_ruby(v) }
          text(entry, MB::Sound::Drums::KitSettings.nest(left))
        end

        # The settings given to kit +entry+ that its track's knobs don't
        # hold, nested ({ shuffle: 2 }), its transpose aside (#head_text
        # prints it): what a set document's `with` keeps beside the
        # knobs' values (Library::Variants.text).  Raises
        # RubyValue::Unprintable for a setting without Ruby (a node).
        def unheld(entry)
          knobs = entry.copy(given: {}).params.keys
          left = MB::Sound::Drums::KitSettings.flatten(entry.given.except(*OWN)).reject { |k, v| knobs.include?(k) && v.is_a?(Numeric) }
          left.each_value { |v| RubyValue.to_ruby(v) }
          MB::Sound::Drums::KitSettings.nest(left)
        end

        # Kit +entry+'s head path with its transpose (`L.kit.tr909.transpose(2)`).
        def head_text(entry)
          out = +entry.head_path
          out << ".transpose(#{RubyValue.text(entry.given[:transpose])})" if entry.given.key?(:transpose)
          out
        end

        # The message for error +e+ from building transposed kit +entry+:
        # the transpose moved notes to keys the kit has no drum for (the
        # maintainer's `L.kit.fit909_kick.transpose(-4)`, meaning a lower
        # kick), so name .tune.
        def transposed_away(entry, e)
          step = entry.given[:transpose]
          "#{e.message} (#{text(entry)} moved the notes #{RubyValue.text(step)} keys, onto drums the kit may not have; " \
            "#{entry.head_path}.tune(#{RubyValue.text(step)}) pitches its drums instead)"
        end

        # +a+ and +b+ (settings Hashes) merged, voice Hashes setting by
        # setting.
        def merge(a, b)
          a.merge(b) { |_, x, y| x.is_a?(Hash) && y.is_a?(Hash) ? x.merge(y) : y }
        end

        # +settings+ with voice keys (and :"voice/setting" keys) as the
        # design's voice names, checked: unknown voices and settings raise
        # with the ones there are.  Kits by kind take tune: only.
        def normalize(entry, settings)
          settings = MB::Sound::Drums::KitSettings.nest(settings)
          if entry.family == :installed
            # (a voice's inner paths are the track's to place: .inner_paths)
            extra = settings.reject { |k, v| v.is_a?(Hash) && (kit_word?(entry, k, v) || v.all? { |st, x| inner_setting?(st, x) }) }.keys - %i[tune transpose]
            unless extra.empty?
              raise ArgumentError, "#{entry.head_path} takes tune: only (got #{extra.map { |k| "#{k}:" }.join(', ')}; " \
                                   "#{entry.head_path}.tune(-3) pitches every drum)#{Library.suggest(extra.first, [:tune])}"
            end
            return settings
          end

          machine = (MB::Sound::Drums.design(entry) rescue nil) or return settings
          settings.to_h { |k, v|
            unless v.is_a?(Hash)
              # (a bare number for a voice did nothing and was saved; ux-test
              # of live knobs M1b, bug 5)
              if (voice = machine.voice_name(k))
                known = machine.voices[voice].defaults.keys + MB::Sound::Drums::Machine::COMMON_KNOBS
                raise ArgumentError, "#{entry.head_path}.with(#{k}: #{RubyValue.text(v) || v.inspect}): #{k} is a voice, which takes its settings as a Hash: " \
                                     "#{k}: { #{known.first}: #{RubyValue.text(v) || v.inspect} } (its settings: #{known.join(', ')})"
              end
              next [k, v]
            end

            voice = machine.voice_name(k)
            next [k, v] if kit_word?(entry, k, v)
            unless voice
              raise ArgumentError, "#{entry.head_path} has no #{k.inspect} voice (voices: #{machine.names.join(', ')})#{Library.suggest(k, machine.names)}"
            end
            known = machine.voices[voice].defaults.keys + MB::Sound::Drums::Machine::COMMON_KNOBS
            # (a path into the voice's graph, `kick: { env: { sustain: 0.3 } }`:
            # its track's container checks it as it builds; .inner_paths)
            bad = v.reject { |s, x| inner_setting?(s, x) }.keys - known
            unless bad.empty?
              raise ArgumentError, "The #{entry.head_path} #{voice.to_s.tr('_', ' ')} has no #{bad.first.inspect} setting " \
                                   "(settings: #{known.join(', ')})#{Library.suggest(bad.first, known)}"
            end
            [voice, v]
          }
        end
      end
    end
  end
end
