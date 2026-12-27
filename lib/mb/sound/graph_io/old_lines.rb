module MB
  module Sound
    module GraphIO
      class Loader
        # The lines of a set from before format 44 with the names that numbers
        # inside a sound have now: each is translated once, as it is read
        # (#old_line), against the build its track line made
        # (Session::Container#now_called), and saves again in today's names.  A
        # scene's block is read as the scene launches, against what plays then, and
        # printed with today's names (#new_scene_text).
        module OldLines
          # The text of an old set's scene block +b+ as it is written now, so it
          # saves as it plays: its commands' paths as they are named
          # (#legacy_paths), a line that moved two synths' numbers once for
          # each, and what its calls meant (`reverb(:hall)` with the `level:` it
          # had, a delay's `dry: 0`; Library::Source::DocumentText).
          def new_scene_text(b)
            head = 'scene(:x) '
            Library::Source::DocumentText.current_code("#{head}#{new_scene_paths(b)}\n", @document.format).chomp.delete_prefix(head)
          end

          private def new_scene_paths(b)
            text = b.slice
            return text unless @old_routes

            start = b.location.start_offset
            put = ->(s, from, len, with) { s.byteslice(0, from) + with + s.byteslice(from + len..) }
            (b.body&.body || []).grep(Prism::CallNode).reverse_each do |st|
              next unless %i[turn mute unmute].include?(st.name)
              node = st.arguments&.arguments&.first
              next unless node.is_a?(Prism::SymbolNode)
              path = node.unescaped.to_sym
              loc = st.location
              if st.arguments.arguments.grep(Prism::SymbolNode).any? { |n| gone_path(n.unescaped.to_sym, block_value(st)) }
                # (a number the sound has no more: said, and not saved again)
                rest = text.byteslice(loc.end_offset - start..)[/\A[ \t]*(?:;[ \t]*|\n[ \t]*)?/]
                text = put.(text, loc.start_offset - start, loc.length + rest.bytesize, '')
                next
              end
              now = now_called(path)
              next if now == [path]
              nl = node.location
              lines = now.map { |p| put.(st.slice, nl.start_offset - loc.start_offset, nl.length, p.inspect) }
              text = put.(text, loc.start_offset - start, loc.length, lines.join('; '))
            end
            text
          end

          private

          # The arguments of set or scene command +name+ with today's names, or nil
          # for a line that names nothing any more (said).  The command runs again
          # for each of #twin_lines.
          def old_line(name, args, kwargs)
            return [args, kwargs] unless @old_routes || @old_words
            legacy_paths(name, args, kwargs) unless gone_line(name, args)
          end

          # The paths that path +p+ of the set has now, its own first
          # (Session::Container#now_called); what is no path stays as it is.
          def now_called(p)
            return [p] unless p.is_a?(Symbol) && Session::Name.path?(p)
            list = @session.container?(Session::Name[p].owner.to_sym)&.now_called(p) || [p]
            # (a set of format 38 and later named two synths' numbers apart)
            @old_routes ? list : list.first(1)
          end

          # Marks every track's container of a set before format 38 as
          # naming its inner cells by its format's rule
          # (Session::Container#legacy!), before anything builds.  A later set
          # may hold a `with` of one before it (#old_withs!).
          def legacy_tracks(body)
            body.each do |s|
              next unless s.is_a?(Prism::CallNode) && s.receiver.nil? && s.name == :track
              arg = s.arguments&.arguments&.first
              next unless arg.is_a?(Prism::SymbolNode)
              c = @session.container_track(arg.unescaped)
              @old_routes ? c.legacy!(@old_routes) : c.old_withs!
            end
          end

          # The arguments of set command +name+ with the inner paths a set
          # before format 38 wrote by its own rule (:"a/env[1]/attack" before
          # 37, :"a/lp4[3]/cutoff" in 37) as their routes now
          # (Session::Container#translate, against the track's build): a
          # `wire`, `assign`, or `turn` line's path (a turn's source knob
          # too), and scene and section values by path.
          def legacy_paths(name, args, kwargs)
            tr = ->(p) { now_called(p)[0] }
            case name
            when :wire, :turn, :mute, :unmute, :unwire then [args.map(&tr), kwargs]
            when :assign
              args = args.map(&tr)
              if @legacy_paths && args[0].is_a?(Symbol) && (lv = old_mix_levels(args[0]))
                # (one controller moved the old crossfade: it moves OSC2's
                # level now, OSC1's holding 1 - mix as loaded; review 2,
                # finding 4b)
                say_legacy("assign #{args[0].inspect} (the init voice's old crossfade) moves #{lv[1].inspect} now, OSC2's level; #{lv[0].inspect} holds where the set left it")
                args = [lv[1], *args[1..]]
              end
              [args, kwargs]
            when :scene, :section
              out = {}
              kwargs.each do |k, v|
                next if k.is_a?(Symbol) && gone_path(k, v)
                v = v.reject { |p, x| gone_path(Session::Name.join(k, p), x) } if v.is_a?(Hash) && k.is_a?(Symbol)
                if v.is_a?(Hash) && k.is_a?(Symbol)
                  # (a track hash: its keys are paths under the track)
                  h = {}
                  v.each do |p, x|
                    full, *twins = now_called(Session::Name.join(k, p))
                    if (lv = old_mix_levels(full)) && x.is_a?(Numeric)
                      h[Session::Name[lv[0]].leaf.to_sym] = 1.0 - x
                      h[Session::Name[lv[1]].leaf.to_sym] = x
                    else
                      h[full == Session::Name.join(k, p) ? p : Session::Name.below(full, k).to_sym] = x
                      twins.each { |t| h[Session::Name.below(t, k).to_sym] = x }
                    end
                  end
                  out[k] = h
                elsif (lv = old_mix_levels(tr.(k))) && v.is_a?(Numeric)
                  out[lv[0]] = 1.0 - v
                  out[lv[1]] = v
                else
                  now_called(k).each { |t| out[t] = v }
                end
              end
              [args, out]
            else [args, kwargs]
            end
          end

          # The arguments of an old set's line +name+ again for each of its
          # path's #twin_paths.
          def twin_lines(name, args)
            return [] unless @old_routes && %i[wire turn mute unmute unwire assign].include?(name)
            twins = twin_paths(args[0])
            if name == :assign && !twins.empty?
              # (one controller moves one knob)
              say_legacy("assign #{args[0].inspect} moves the first synth's now; #{twins.map(&:inspect).join(', ')} #{twins.length == 1 ? 'is a knob' : 'are knobs'} of #{twins.length == 1 ? 'its' : 'their'} own")
              return []
            end
            twins.map { |t| [t, *args[1..]] }
          end

          # The other numbers path +p+, as it is called now, moved in an old set: the
          # second synth's in a track, which has its own now
          # (Session::Container#twins).
          def twin_paths(p)
            return [] unless p.is_a?(Symbol) && Session::Name.path?(p)
            c = @session.container?(Session::Name[p].owner.to_sym)
            c&.legacy? ? c.twins(p) : []
          end

          # True for a `turn`, `wire`, `assign`, or `mute` line of an old set
          # whose path names a node that has none now (inside a builder): it is
          # listed, and the rest of the set loads.
          def gone_line(name, args)
            return false unless %i[wire turn mute unmute unwire assign].include?(name)
            args.grep(Symbol).any? { |p| gone_path(p, name == :turn ? args[1] : "#{name} line") }
          end

          # Lists path +p+ of an old set, given +value+, if it names nothing now
          # (Session::Container#gone?).
          def gone_path(p, value)
            return false unless Session::Name.path?(p)
            c = @session.container?(Session::Name[p].owner.to_sym)
            return false unless c&.legacy? && c.gone?(p)
            c.not_placed!(p, value.is_a?(Numeric) ? GraphNode::Knob.number(value) : (value.is_a?(String) ? value : 'line'), (value if value.is_a?(Numeric)))
            true
          end

          # [level1, level2] of the track whose old init voice crossfade
          # +path+ names (:"lead/mix", K18, format 37: OSC1 0 .. OSC2 1 became
          # two levels), or nil: the track has both levels and nothing of its
          # sound is named +path+.
          def old_mix_levels(path)
            return nil unless path.is_a?(Symbol)
            nm = Session::Name[path]
            return nil unless nm.parts.length == 2 && nm.leaf.to_s == 'mix'
            l1 = Session::Name.join(nm.owner, :level1)
            l2 = Session::Name.join(nm.owner, :level2)
            return nil unless @session.knob_named(l1) && @session.knob_named(l2)
            k = @session.knob_named(path)
            return nil if k&.cell
            [l1, l2]
          end

          # A set before format 37's `wire` on the init voice's old crossfade
          # (`wire :"lead/mix", lfo, 0.3`): two wires, OSC2's level by the
          # amount and OSC1's the other way, so the LFO crossfades as before
          # (review 2 of K40, finding 4d); else nil.
          def legacy_mix_wire(args)
            path, source, amount, *rest = args
            lv = old_mix_levels(path) or return nil
            return [[lv[1], source, amount, *rest]] unless amount.is_a?(Numeric)
            [[lv[0], source, -amount, *rest], [lv[1], source, amount, *rest]]
          end

          # The init voice's crossfade `mix` (OSC1 0 .. OSC2 1) became two
          # levels, level1 and level2 (his K18, 2026-12-20: "Give osc1 and
          # osc2 independent gains"; format 37): a set before it with a
          # track's `mix` knob line whose track has those levels turns them
          # to 1 - mix and mix, and takes the old knob out.
          def legacy_osc_levels
            @document.params.each do |name, spec|
              next unless spec[:knob]
              nm = Session::Name[name]
              next unless nm.parts.length == 2 && nm.leaf.to_s == 'mix'
              l1 = Session::Name.join(nm.owner, :level1)
              l2 = Session::Name.join(nm.owner, :level2)
              next if @document.params.key?(l1) || @document.params.key?(l2)
              next unless (m = @session.knob_named(name)) && @session.knob_named(l1) && @session.knob_named(l2)

              v = m.latest_value.to_f
              @session.turn(l1, 1.0 - v, smooth: 0)
              @session.turn(l2, v, smooth: 0)
              @session.forget_knobs([name])
            end
          end

          # Says +line+ about a set before format 37 read in the new form.
          def say_legacy(line)
            $stdout.puts(MB::Sound.live? ? "\e[2m#{line}\e[0m" : line)
          end

          # What a scene block's command +st+ gives its path, as #gone_line says it.
          def block_value(st)
            v = st.arguments.arguments[1]
            return "#{st.name} line" if st.name != :turn || v.nil?
            return v.unescaped.to_sym if v.is_a?(Prism::SymbolNode)
            v.is_a?(Prism::FloatNode) || v.is_a?(Prism::IntegerNode) ? v.value : v.slice
          end

          # What a set's knob lines hold for its filters made by type, which a
          # filter without its type doesn't read, as a clause for #misprinted_filter.
          def turned_filter_note
            names = (@knobs || {}).keys.select { |k|
              node, setting = Session::Name[k].parts.drop(1).last(2)
              Session::Name.word(node) == 'filter' && %w[cutoff resonance drive].include?(setting)
            }
            names.empty? ? '' : ", without the values turned on it (of #{names.map(&:inspect).join(', ')})"
          end
        end
      end
    end
  end
end
