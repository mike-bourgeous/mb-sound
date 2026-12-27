require 'prism'

module MB
  module Sound
    module GraphNode
      class Reverb
        # Reverbs from before set format 50 (GraphIO::FORMATS :even_reverbs),
        # when each network played at its own level (OLD_LEVELS): how a set, a
        # library file, or a take from then keeps its sound, and how it saves.
        # Nobody types any of it: the maintainer took the word for it out of
        # `reverb` (2026-12-26: "Remove makeup, keep .with").
        #
        # In memory such a reverb is a call with +makeup: OWN+, which the
        # loader gives it (GraphIO::Loader#old_reverb_arguments), or a call
        # where an old take plays (Reverb.default_makeup).  Saved, printed
        # (`ruby :pad`), or copied from a library file, it says the level it
        # had in numbers: <tt>level: -18.6068.db</tt>, the same sound while its
        # decay stays where it is.  Sets saved from 2026-12-25 to 2026-12-27
        # said it on their `graph` line (<tt>reverbs: { pad: 49 }</tt>, or +49+
        # for a document of one graph), which still loads.
        module OldLevels
          # The +:makeup+ of a reverb at its network's own level, and of a new
          # one that says so inside an old take.
          OWN = Object.new.tap { |o| def o.inspect = 'its own level' }.freeze
          EVEN = Object.new.tap { |o| def o.inspect = 'even' }.freeze

          # The last format whose reverbs were so.
          FORMAT = 49

          MOVES = 'this level fits where its decay and mix start; it may differ as they move'

          module_function

          # The +level:+ at which a new reverb plays as preset +preset+ (nil:
          # the room form) with +settings+ (#reverb's) did, as Decibels.
          def level(preset, settings)
            shipped = shipped?(preset)
            old = Reverb::OLD_LEVELS[preset]
            level = settings[:level] || (shipped && old[:lines] ? Reverb.classic_level(*old[:lines]) : 1)
            level = 1 unless level.is_a?(Numeric)
            wet = settings[:wet].nil? && shipped ? old[:wet] : 1
            return 0 if level == 0
            MB::Sound::Decibels.new((20 * Math.log10([level.to_f * wet.to_f / gain(preset, settings), 1e-9].max)).round(Thread.current[:mb_sound_old_level_digits] || 4))
          end

          # Gives levels +n+ decimals in the block, for what 0.00005 dB can
          # change: a bit crusher after the reverb (GraphIO::Converter).
          def with_digits(n, &) = MB::Sound::Internal.with_local(:mb_sound_old_level_digits, n, &)

          # What to give a reverb of the library's own (`reverb(:room, wet: 0.5,
          # **OldLevels.tuned(:room, wet: 0.5))`) whose sound was tuned before
          # format 50: that level, inside an old take too.
          def tuned(preset, settings = {}) = { level: level(preset, settings), makeup: EVEN }

          # The make-up gain a new reverb with +settings+ has; one that moves
          # counts by where it is now.
          def gain(preset, settings)
            fixed = settings.except(:makeup, :wet, :dry, :mix, :level, :extra_time, :duck, :gate, :predelay).filter_map { |k, v|
              v = GraphNode.build_setting(v) if v.respond_to?(:sample)
              [k, v] unless v.respond_to?(:sample)
            }.to_h
            fixed = { room_size: Reverb::ROOM_DEFAULTS[:room_size], **fixed } if preset.nil? # (the room form, whatever couldn't be read)
            Recipe.quietly {
              MB::Sound::Internal.with_local(:mb_sound_container, nil) {
                out = Reverb.reverb(preset, input: Constant.new(0, sample_rate: 48_000), output_channels: 2, makeup: EVEN, extra_time: 0, **fixed)
                out.outputs[0].sources[:reverb].makeup
              }
            }
          end

          def shipped?(preset) = preset.nil? || (Reverb::OLD_LEVELS_OF.include?(preset) && !!Reverb.preset_entry(preset).shelf&.shipped?)

          # The settings to print for a call or a library reverb with
          # +settings+ (one with +:makeup+; others come back as they are).
          def printed(preset, settings)
            return settings unless settings.key?(:makeup)
            own = settings[:makeup].equal?(OWN)
            rest = settings.except(:makeup)
            # (a library file's own preset says it by its file's format)
            return rest unless own && shipped?(preset)
            leveled(rest, level(preset, rest))
          end

          # The settings to print for library reverb +preset+ with +settings+
          # given.  Where they leave its balance to it they say the one it had
          # too, since the mix knob of a track's effect starts there:
          # `L.fx.hall.with(wet: -20.db, level: 1.3932.db)`.
          def given(preset, settings)
            if settings[:makeup].equal?(OWN) && shipped?(preset) && !%i[wet mix].any? { |k| settings.key?(k) }
              settings = { wet: Reverb::OLD_LEVELS[preset][:wet], **settings }
            end
            printed(preset, settings)
          end

          # +settings+ with level +n+ in place of theirs; one that moves is
          # scaled.
          def leveled(settings, n)
            v = settings[:level]
            settings.merge(level: v.respond_to?(:sample) ? v * n : n)
          end

          # +said+ (a `graph` line's `reverbs:`), or an ArgumentError.
          def check(said)
            return said if said.nil? || said.is_a?(Integer) || (said.is_a?(Hash) && said.all? { |k, v| k.is_a?(Symbol) && v.is_a?(Integer) })
            raise ArgumentError, "reverbs: says which sounds have the reverbs of an older format ({ pad: 49 }, or 49 for all), not #{said.inspect}"
          end

          # Whether a level in numbers fits only where +settings+ start.
          def moves?(settings) = settings.values_at(:decay, :mix, :level).any? { |v| v.respond_to?(:sample) }

          # The byte ranges of set statements +body+ whose sounds the `graph`
          # line's `reverbs:` (+said+) names.
          def spans(body, said)
            return [] unless said.is_a?(Hash)
            old = said.reject { |_, v| GraphIO.since?(v, :even_reverbs) }.keys
            body.select { |s| old.include?(sound_of(s)) }.map { |s| s.location.start_offset...s.location.end_offset }
          end

          # The sound a set's statement defines: a track's or a bus's name, or
          # :master.
          def sound_of(s)
            return nil unless s.is_a?(Prism::CallNode) && s.receiver.nil?
            return :master if s.name == :master
            a = s.arguments&.arguments&.first
            a.is_a?(Prism::SymbolNode) ? a.unescaped.to_sym : nil if %i[track bus fx].include?(s.name)
          end
        end
      end
    end
  end
end
