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
        # where an old take plays (Reverb.default_makeup).  Saved, a document's
        # `graph` line says once which sounds have them
        # (<tt>reverbs: { pad: 49 }</tt>; +49+ for a document of one graph), so
        # a decay or a mix that moves goes on as it did.  Code printed by
        # itself (`ruby :pad`), a copied library line, and a sound with both
        # kinds say it in numbers: <tt>level: -18.6.db</tt>, the same sound
        # while its decay and its mix stay where they are.
        module OldLevels
          # The +:makeup+ of a reverb at its network's own level, and of a new
          # one that says so inside an old take.
          OWN = Object.new.tap { |o| def o.inspect = 'its own level' }.freeze
          EVEN = Object.new.tap { |o| def o.inspect = 'even' }.freeze

          # The last format whose reverbs were so.
          FORMAT = 49

          # The keyword an old reverb has in a document's text until .stamp
          # has seen all of it.
          MARK = :own_level

          MOVES = 'this level fits where its decay and mix start; it may differ as they move'

          module_function

          # The +level:+ at which a new reverb plays as preset +preset+ (nil:
          # the room form) with +settings+ (#reverb's) did, as Decibels with +digits+.
          def level(preset, settings, digits: 2)
            shipped = shipped?(preset)
            old = Reverb::OLD_LEVELS[preset]
            level = settings[:level] || (shipped && old[:lines] ? Reverb.classic_level(*old[:lines]) : 1)
            level = 1 unless level.is_a?(Numeric)
            wet = settings[:wet].nil? && shipped ? old[:wet] : 1
            return 0 if level == 0
            MB::Sound::Decibels.new((20 * Math.log10([level.to_f * wet.to_f / gain(preset, settings), 1e-9].max)).round(digits))
          end

          # What to give a reverb of the library's own (`reverb(:room, wet: 0.5,
          # **OldLevels.tuned(:room, wet: 0.5))`) whose sound was tuned before
          # format 50: that level, inside an old take too.
          def tuned(preset, settings = {}) = { level: level(preset, settings, digits: 4), makeup: EVEN }

          # The make-up gain a new reverb with +settings+ has; one that moves
          # counts by where it is now.
          def gain(preset, settings)
            fixed = settings.except(:makeup, MARK, :wet, :dry, :mix, :level, :extra_time, :duck, :gate, :predelay).filter_map { |k, v|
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
            n = level(preset, rest)
            return rest.merge(MARK => n) if Thread.current[:mb_sound_reverb_marks]
            leveled(rest, n)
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

          # The text of a document that the block writes, with its old reverbs
          # said on its `graph` line.
          def in_document = stamp(MB::Sound::Internal.with_local(:mb_sound_reverb_marks, true) { yield })

          # Document +text+ with each MARK taken out: its sound's name goes on
          # the `graph` line, or where that sound has new reverbs too, the
          # level goes in the call.
          def stamp(text)
            return text unless text.include?("#{MARK}: ")
            body = Prism.parse(text).value.statements.body
            line = body.find { |s| s.is_a?(Prism::CallNode) && s.receiver.nil? && s.name == :graph }
            set = keyword(line, :kind)&.value&.slice == ':set'
            stamps = {}
            edits = []
            (body - [line]).group_by { |s| set ? sound_of(s) : :all }.each do |sound, list|
              marks, fresh = find(list)
              next if marks.empty?
              whole = !sound.nil? && fresh.empty? && !line.nil?
              stamps[sound] = FORMAT if whole
              marks.each { |call, kw| edits.concat(whole ? unmark(call, kw) : in_numbers(call, kw)) }
            end
            unless stamps.empty?
              value = set ? "{ #{stamps.map { |k, v| "#{k.inspect.delete_prefix(':')}: #{v}" }.join(', ')} }" : FORMAT.to_s
              at = line.arguments.location.end_offset
              edits << [at, at, ", reverbs: #{value}"]
            end
            out = text.b
            edits.sort_by { |a, _, _| -a }.each { |a, b, s| out[a...b] = s.b }
            out.force_encoding(text.encoding)
          end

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

          # [[call, its MARK keyword], ...] and the new reverbs under +nodes+.
          def find(nodes)
            marks = []
            fresh = []
            stack = nodes.dup
            while (n = stack.pop)
              marked = nil
              if n.is_a?(Prism::CallNode)
                if (kw = keyword(n, MARK)) then marks << [n, kw]
                elsif new_reverb?(n) then fresh << n
                end
                marked = n.name == :with && keyword(n, MARK)
              elsif n.is_a?(Prism::AssocNode) && n.key.is_a?(Prism::SymbolNode) && n.key.unescaped == 'fx'
                fresh.concat(names_in(n.value))
              end
              # (`L.fx.hall.with(...)`: the hall is the marked one)
              kids = n.compact_child_nodes
              kids -= [n.receiver] if marked
              stack.concat(kids)
            end
            [marks, fresh]
          end

          # The reverbs an `fx:` value names (`:hall`, `[:juno1, :hall]`,
          # `{ reverb: :plate }`).
          def names_in(node)
            case node
            when Prism::ArrayNode then node.elements.flat_map { |v| names_in(v) }
            when Prism::HashNode then node.elements.flat_map { |e| e.is_a?(Prism::AssocNode) ? names_in(e.value) : [] }
            when Prism::SymbolNode then Reverb::OLD_LEVELS_OF.include?(node.unescaped.to_sym) ? [node] : []
            else []
            end
          end

          def new_reverb?(n)
            if n.name == :reverb
              return false if Library::FileLoader.fx_head?(n)
              a = n.arguments&.arguments&.first
              return !a.is_a?(Prism::SymbolNode) || shipped?(a.unescaped.to_sym)
            end
            Reverb::OLD_LEVELS_OF.include?(n.name) && !n.receiver.nil? && Library::FileLoader.fx_head?(n.receiver)
          end

          def keyword(call, name)
            kw = call&.arguments&.arguments&.last
            kw.elements.find { |e| e.is_a?(Prism::AssocNode) && e.key.is_a?(Prism::SymbolNode) && e.key.unescaped == name.to_s } if kw.is_a?(Prism::KeywordHashNode)
          end

          # Edits that take keyword +kw+ out of +call+.
          def unmark(call, kw)
            all = arguments(call)
            i = all.index { |a| a.equal?(kw) }
            if all.length > 1
              from = i == 0 ? kw.location.start_offset : all[i - 1].location.end_offset
              to = i == 0 ? all[1].location.start_offset : kw.location.end_offset
              return [[from, to, '']]
            end
            from = call.name == :with ? call.call_operator_loc.start_offset : call.message_loc.end_offset
            [[from, call.closing_loc ? call.closing_loc.end_offset : kw.location.end_offset, '']]
          end

          # Edits that make keyword +kw+ of +call+ its level.
          def in_numbers(call, kw)
            was = keyword(call, :level)
            fixed = was.nil? || was.value.slice.match?(/\A-?[\d.e+-]+(\.db)?\z/)
            number = kw.value.slice
            return [[was.value.location.start_offset, was.value.location.end_offset, fixed ? number : "(#{was.value.slice}) * #{number}"], *unmark(call, kw)] if was
            [[kw.key.location.start_offset, kw.key.location.end_offset, 'level:']]
          end

          def arguments(call)
            call.arguments.arguments.flat_map { |a| a.is_a?(Prism::KeywordHashNode) ? a.elements : [a] }
          end
        end
      end
    end
  end
end
