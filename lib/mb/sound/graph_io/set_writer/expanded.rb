module MB
  module Sound
    module GraphIO
      class SetWriter < Writer
        # A track with its library instrument written out as its own block, for
        # `ruby :pad, expand: true` (expand-1; the maintainer, 2026-12-27: "I
        # wanted `update!` to expand the track definition to a block instead of
        # a library symbol"):
        #
        #     chords = seq([A3, C4, E4]).n1.loop.named(:chords)
        #     # L.inst.acid: ...
        #     track :pad, chords, fx: :hall, level: -10.db do |midi|
        #       cutoff = param :cutoff, (40.0..4000.0).at(900.0), ...
        #       ...
        #       synth(midi, voices: 1) { |v| ... }
        #     end
        #     # (:pad keeps these when this goes over it; anywhere else, type them too)
        #     # wire :"pad/cutoff", 2.hz.lfo, 1.oct
        #
        # The line is the set document's (its clip, effects, routing, level).
        # The block is the sound's own code (Library::Source), comments too,
        # with its `param` lines at the values the knobs have now, and a turned
        # number inside the sound where the code has it (Source::Turned), so
        # pasting it is one undo step and changes nothing heard.  A kit's voices are drum code of their own, so
        # it prints with every setting; a track of your own code as its block,
        # its params as `param` lines too.
        module Expanded
          # Names that no variable can have.
          RESERVED = %w[
            alias and begin break case class def defined? do else elsif end ensure false for if in it module next nil not or redo rescue retry return self
            super then true undef unless until when while yield
          ].freeze

          private

          # Track +tr+'s lines; +opts+ its options, +clip_text+ its clip's name.
          def expanded_lines(name, tr, opts, clip_text, own)
            opts[:trigger] = true if tr.trigger
            tail = opts.map { |k, v| ", #{k}: #{lit(v)}" }.join
            head = ["track #{name.inspect}", *clip_text].join(', ')
            @said = {}.compare_by_identity # (knobs whose values the code has)
            entry = Arrangement::InstrumentPatch.entry_of(tr.patch) if tr.patch
            if entry
              expanded_entry(name, tr, entry, head, tail)
            elsif tr.patch && (voice = Arrangement::InstrumentPatch.voice_of(tr.patch))
              what = voice.is_a?(MIDI::Destination) ? 'a synth outside plays it' : 'a sampler plays its recordings'
              voice = voice.instrument if voice.is_a?(Sampler::SF2::Font)
              ["# (#{what}, so there is no more code to write out)", *graph_statement(head, voice, opts.map { |k, v| "#{k}: #{lit(v)}" }), *fx_bind_lines(name, tr)]
            elsif tr.patch
              expanded_block(name, tr, head, tail, own)
            else
              graph_statement(head, tr.graph, opts.map { |k, v| "#{k}: #{lit(v)}" }, values: definitions(name), copies: held_copies(name))
            end
          end

          # Library instrument +entry+ of track +name+ written out.
          def expanded_entry(name, tr, entry, head, tail)
            bound = tr.patch.respond_to?(:literal_bindings) ? tr.patch.literal_bindings : []
            params, inside = bound.partition { |t, _| t.kind == :document }
            binds = [*bind_lines(name, tr.patch, inside), *fx_bind_lines(name, tr)]
            now = entry_now(name, entry)
            return [*Library::Source.kit(now, head: head, tail: tail).lines(chomp: true), *binds] if entry.kind == :kit

            parts = Library::Source.parts_of(now).with(after: binds)
            # (a param bound to a knob of the set reads it)
            params.each { |t, knob|
              parts = parts.with(params: parts.params.map { |l| l.match?(/\A\w+ = param :"?#{Regexp.escape(t.param.to_s)}\b/) ? "#{l[/\A\w+/]} = knob(#{knob.inspect})" : l })
            }
            printed = parts.params.join("\n")
            entry.params.each_key { |n| @said.delete(@session.knobs[Session::Name.param(name, n)]) unless printed.match?(/param :"?#{Regexp.escape(n.to_s)}\b/) }
            parts = parts.with(body: turned_body(name, parts.body))
            Library::Source.block(now, parts, "#{head}#{tail} do |#{parts.input}|")
          rescue ArgumentError, SystemCallError => e
            @problems << "track #{name.inspect}: #{entry.head_path} can't be written out (#{e.message})"
            []
          end

          # +body+ (lines) with the numbers turned inside track +name+'s sound
          # where it has them (Library::Source::Turned).
          def turned_body(name, body)
            c = @session.container?(name) or return body
            c.panel_scan
            calls = c.calls_now { |k| !k.follow_source && turned?(k) }
            return body unless calls.first&.last&.any?

            text = Library::Source::Turned.new(body.join("\n"), calls.map { |path, was, *| [path, was] }) { |v| lit(v) }
            # (every voice has the node: its call is written once)
            calls.take_while { |x| x[3].any? }.uniq { |path, was, *| [path, was.name, was.args.length, was.kwargs.keys] }.each { |path, was, now, ks|
              ks.each { |k| @said[k] = true } if text.write(path, was, now)
            }
            text.text.split("\n", -1)
          end

          # True if knob +k+, inside a library sound, isn't at the number the
          # sound's code has.
          def turned?(k)
            was = k.cell.base.nil? ? k.cell.written : k.cell.base
            v = value_now(k)
            !v.nil? && !(was.is_a?(Numeric) && Library::Variants.same?(v, was))
          end

          # +entry+ with what its knobs on track +name+ hold now as its values.
          def entry_now(name, entry)
            given = entry.given
            entry.params.each do |n, prm|
              k = @session.knobs[Session::Name.param(name, n)] or next
              @said[k] = true
              v = value_now(k)
              next if v.nil? || prm.default.nil? || Library::Variants.same?(v, Param.magnitude(prm.default).to_f)

              v = prm.typed(v) if prm.stepped?
              *voice, leaf = entry.kind == :kit ? Session::Name.split(n).compact.map(&:to_sym) : [n]
              given = Library::KitEntry.merge(given, voice.empty? ? { leaf => v } : { voice[0] => { leaf => v } })
            end
            given.equal?(entry.given) ? entry : entry.copy(given: Library.deep_freeze(given))
          end

          # The number knob +k+ has, or lands at; its definition's while it
          # follows a node (a `turn` line makes the follow).
          def value_now(k)
            v = k.follow_source ? k.cell&.defined : @session.queued_turn_value(k) || k.latest_value
            v if v.is_a?(Numeric)
          end

          # A track of your own code: its block, its params as lines at the top.
          def expanded_block(name, tr, head, tail, own)
            c = @session.container?(name)
            leaf = ->(k) { Session::Name.below(k.name, name) }
            order = @session.knobs.keys
            panel = c ? c.tap(&:panel_scan).knobs.select { |k| k.cell&.kind == :panel && k.cell.container.equal?(c) && leaf.(k).match?(/\A[a-z_]\w*\z/) } : []
            panel = panel.sort_by { |k| order.index(k.name) || order.length }
            before = @knob_nodes
            taken = [*RESERVED, *(tr.patch.respond_to?(:patch_block) ? tr.patch.patch_block : tr.patch).parameters.map { |_, n| n.to_s }]
            var = ->(k) { leaf.(k).then { |n| taken.include?(n) ? "#{n}_" : n } }
            @knob_nodes = before.dup.tap { |h| panel.each { |k| h[k] = var.(k) } }
            lines = block_statement(:track, [name, *(own ? [own] : [])], {}, tr.patch, [probe_clip(name, tr)], "track #{name.inspect}", values: c&.values_now(shown = Set.new.compare_by_identity), copies: held_copies(name))
            shown&.each { |k| @said[k] = true }
            open = "track(#{head.delete_prefix('track ')}) {"
            i = lines.index { |l| l.start_with?(open) } or return lines
            input, first = lines[i].delete_prefix(open).match(/\A(?: \|([^|]*)\|)?(.*)\z/m).captures
            body = lines[(i + 1)..]
            if body.empty? then body = ["  #{first.delete_suffix('}').strip}"]
            else body = [*("  #{first.strip}" unless first.strip.empty?), *body[..-2]]
            end
            params = panel.map { |k| @said[k] = true; "  #{var.(k)} = #{param_now(k, leaf.(k))}" }
            [*lines[...i], "#{head}#{tail} do#{" |#{input}|" if input}", *params, *([''] unless params.empty?), *body, 'end',
             *build_bind_lines(name, tr.patch), *fx_bind_lines(name, tr)]
          ensure
            @knob_nodes = before if before
          end

          # `param :cutoff, (40.0..4000.0).at(900.0), ...` for knob +k+.
          def param_now(k, leaf)
            p = k.spec.param
            v = p.typed(value_now(k))
            p.with(name: leaf.to_sym, range: p.range_holding(v), default: v).to_ruby
          end

          # What track +name+ has beside its code (live cables, follows, its
          # effects' turned knobs, a number its code has no place for), as
          # comments: pasted over the track that plays, its code keeps them, and
          # `wire` typed again would be a second cable.
          def kept_lines(name)
            stay, lost = expanded_turns(name)
            stay = [*wired(row_lines(only: name) + wire_lines(only: name), follow_lines(only: name), only: name), *stay]
            [
              *("# (#{name.inspect} keeps these when this goes over it; anywhere else, type them too)" unless stay.empty?),
              *stay.map { |l| "# #{l}" },
              *("# (its code has no place for #{lost.length == 1 ? 'this number' : 'these'}: type #{lost.length == 1 ? 'it' : 'them'} once the code plays)" unless lost.empty?),
              *lost.map { |l| "# #{l}" },
            ]
          end

          # True if new code that writes the sound's own number at +k+ leaves its
          # value: not where a `with` gave it, or for an edit of an unnamed node.
          def stays?(k)
            c = k.cell
            given = !c.base.nil? && !Library::Variants.same?(c.base, c.written)
            !given && (c.kind != :role || !k.edited?)
          end

          # The `turn` lines of track +name+'s knobs whose values its code
          # doesn't have: those that new code keeps, and those of unnamed
          # nodes, which it starts at its own number.
          def expanded_turns(name)
            c = @session.container?(name) or return [[], []]
            c.panel_scan
            knobs = c.knobs.select { |k|
              k.cell&.container.equal?(c) && !k.follow_source && !@said&.key?(k) && turned?(k)
            }
            knobs.partition { |k| stays?(k) }.map { |l| l.map { |k| "turn #{k.name.inspect}, #{k.typed_text(value_now(k))}" } }
          end
        end
      end
    end
  end
end
