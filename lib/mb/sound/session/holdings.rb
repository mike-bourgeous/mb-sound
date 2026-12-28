require 'zlib'

module MB
  module Sound
    class Session
      # What a Session holds, as plain values: its tempo and key, knobs with
      # their ranges and what they follow, live cables, tracks with their clips
      # and sounds, sends, buses, master, scenes, sections, form, mute groups,
      # and controllers.  Read from the objects that play, never from the text
      # a save prints, so that two Sessions can be compared where the printer
      # left something out (GraphIO::ReadBack: a saved set against the Session
      # it came from).
      #
      #     Holdings.of(session)["knob"]["bass/cutoff"]   # => { "value" => 900.0, "from" => 20.0, ... }
      #
      # A Hash { kind => { name => { field => value } } } of Strings, numbers,
      # true, false, and nil, which JSON holds: it goes to another process.
      # What is queued for a later bar counts as landed, as a save has it.
      class Holdings
        # .of(session), without what belongs to the tracks +without+.
        def self.of(session, without: [])
          GraphNode::Knob.as_edited { Session.with_context(session: session) { new(session, without).to_h } }
        end

        # Numbers are compared at this many digits (a document prints a knob
        # turned by a controller at fewer than a Float has).
        DIGITS = 6

        def initialize(session, without)
          @session = session
          @arrangement = session.arrangement
          @without = without.map(&:to_sym)
        end

        def to_h
          cables = cable_list
          @amounts = cables.each_with_object({}.compare_by_identity) { |(_, cb, _), h| h[cb.amount] = true if cb.amount.is_a?(GraphNode::Knob) }
          {
            'setting' => settings, 'clock' => clocks, 'knob' => knobs, 'cable' => cables_of(cables), 'track' => tracks, 'player' => players, 'sound' => sounds,
            'send' => sends, 'bus' => buses, 'master' => master, 'scene' => scenes, 'section' => sections, 'flow' => flow,
            'group' => groups, 'controller' => controllers, 'capture' => captures, 'wire' => wires,
            'snapshot' => snapshots, 'metadata' => metadata, 'picture' => pictures,
          }
        end

        private

        # +v+ as a value two Sessions compare.
        def plain(v)
          case v
          when nil, true, false then v
          when Integer then v
          when Float then number(v)
          when Rational then v.denominator == 1 ? v.numerator : number(v.to_f)
          when Symbol, String then v.to_s
          when Array then v.map { |x| plain(x) }.join(', ')
          when Hash then v.map { |k, x| "#{k}: #{plain(x)}" }.join(', ')
          when Numeric then v.real? ? number(v.to_f) : v.to_s
          else described(v)
          end
        end

        def number(v)
          return v.to_s unless v.finite?

          v == 0 ? 0.0 : MB::M.sigfigs(v, DIGITS).to_f
        end

        # An object that is no plain value, in Ruby where it has some.
        def described(v)
          case v
          when GraphNode::Knob then "knob #{v.name}"
          when GraphNode::Knob::Reader then "knob #{v.knob.name}"
          when Sequence::Clip, Sequence::Kit then clip(v)
          when GraphNode::Constant then plain(v.constant)
          when GraphNode then ruby(GraphNode.climb_tee_tree(v))
          else RubyValue.text(v) || ruby(v)
          end
        end

        # +v+'s Ruby on one line (seeds drawn for it left out), or its class.
        def ruby(v)
          text = begin
            v.to_ruby if v.respond_to?(:to_ruby)
          rescue StandardError
            nil
          end
          text ? text.gsub(/(, )?seed: drawn_seed\(\d+\)/, '').gsub(/\s+/, ' ') : v.class.name.to_s
        end

        # True if knob, cable, or send +name+ is the set's: not a left out
        # track's, nor a console player's (`bg :x, 220.hz`), which goes with it.
        def ours?(name)
          name = name.to_sym
          owner = @session.whose(name)
          return false if @without.include?(owner)
          return true if owner == name || @arrangement.tracks.key?(owner) || @session.bus_definitions.key?(owner) || owner == ChainSounds::MASTER

          k = @session.knob_named(name)
          nm = Name[name]
          !(k&.sound || k&.cell || nm.send? || nm.strip?)
        end

        # --- the song -------------------------------------------------------

        def settings
          t = @session.transport
          map = t.tempo_map
          list = {
            'tempo' => map.static? ? t.bpm : (map.base || t.bpm),
            'key' => t.key.to_ruby,
            'meter' => t.bar_length(0r),
            'master gain' => @session.master_gain,
            'master gain after the chain' => @session.master_gain_post? ? true : false,
            'quant' => @arrangement.quant,
            'tuning' => @session.tuning.frequency_of(69), # (of A4)
          }
          list.transform_values { |v| { 'value' => plain(v) } }
        end

        def clocks = @session.clocks.to_h { |n, c| [n.to_s, { 'value' => plain(c.line_args) }] }

        # --- knobs and cables -----------------------------------------------

        def knobs
          @session.knobs.filter_map { |n, k| [n.to_s, knob(k)] if !@amounts.key?(k) && ours?(n) && !unbuilt?(k) && !(k.cell && alone?(@arrangement.tracks[@session.whose(n)])) }.to_h
        end

        # True for a number of a kit's voice as its code has it: another
        # Session has the voice once it has played.
        def unbuilt?(k) = k.sound&.kit? && k.cell&.literal? && !Library::Variants.edited?(k, @session) && k.cc.nil? && k.cables.empty?

        # True for a knob at rest of a setting that nobody said, at the number
        # its rule came to (Unsaid): nothing the set must bring back.  One
        # whose attack was turned comes back with another number there, and
        # plays the same.
        def by_rule?(k)
          return false unless k.cell&.literal? && k.cables.empty? && k.cc.nil? && k.cell.container.respond_to?(:entry)
          return false if k.follow_source || k.mode == :ramp || @session.queued_turn_value(k) || k.queued_state != [:hold, k.latest_value]
          (k.cell.container.entry(k.cell.path)&.nodes || []).any? { |n, name|
            at = n.unsaid_at(name) if name && n.is_a?(Unsaid)
            !at.nil? && (at == true ? 1.0 : at || 0.0) == k.latest_value
          }
        end

        def knob(k)
          spec = @session.sound_spec(k) || k.spec
          how, v = k.queued_state
          node, map = k.follow_source
          h = range(spec)
          if node
            h['follows'] = plain(node)
            h['link'] = plain(map.now) if map.is_a?(Links::Link)
          else
            queued = @session.queued_turn_value(k)
            v = k.latest_value unless how == :hold
            if queued || k.mode == :ramp
              # (what a scene, a flow, or a block moves, it moves again)
              typed?(k) ? h['on its way'] = true : (queued, v = nil, k.latest_value)
              h['moves'] = true unless h['on its way']
            end
            v = queued || v
            h['value'] = spec.choices? && v.is_a?(Numeric) ? plain(spec.choice(v)) : plain(v)
          end
          h['controller'] = plain(k.cc.to_s) if k.cc
          h['by rule'] = true if by_rule?(k)
          h['definition'] = plain(code_value(k)) if k.cell&.literal? && !k.sound&.kit? # (whose voices build as they play)
          h
        end

        # What the code gives knob +k+'s cell: a number, a choice by its word
        # (one side may have it as its number: a filter's `mode 0.0` for
        # `mode lp4`), or nil.
        def code_value(k)
          d = k.cell&.defined
          spec = @session.sound_spec(k) || k.spec
          return d.is_a?(Numeric) ? d : nil unless spec.choices?

          d.is_a?(Numeric) ? spec.choice(d) : d
        end

        # True if the last turn of knob +k+ was typed or made by a hand, not by
        # a scene that lands with it, whose numbers (a track's `level:` among
        # them, on its /auto) the set has in the scene.
        def typed?(k)
          return false if Name[k.name].auto? || of_scene?(k)

          @turned ||= @session.journal.entries.select { |e| e.kind == :turn }.to_h { |e| [e.subject, e.source] }
          %i[set schedule].none?(@turned[k.name])
        end

        # True if the last queued turn of knob +k+ is one of a queued scene's.
        def of_scene?(k)
          @queued ||= @session.queued
          turn = @queued.reverse_each.find { |e| e.kind == :turn && e.subject == k.name } or return false
          @queued.any? { |e|
            e.kind == :scene && e.seq < turn.seq && e.commits == turn.commits &&
              (v = @arrangement.scenes[e.data[:scene]]&.values&.[](k.name)) && plain(v.is_a?(Array) ? v.first : v) == plain(turn.data[:value])
          }
        end

        def range(spec)
          r = spec.range
          { 'from' => plain(spec.choices? ? spec.param.range.first : r.begin), 'to' => plain(spec.choices? ? spec.param.range.last : r.end),
            'curve' => plain(spec.curve), 'unit' => plain(spec.unit) }
        end

        def cable_list = @session.cables_to_come.select { |k, _, _| ours?(k.name) }

        # (by knob and place: `key[1]` left alone comes back as `key`)
        def cables_of(list)
          list.group_by { |k, _, _| k.name }.flat_map { |name, rows|
            rows.each_with_index.map { |(_, cb, muted), i|
              amount = cb.amount.is_a?(GraphNode::Knob) ? knob(cb.amount).slice('value', 'follows').values.first : plain(cb.amount)
              ["#{name} #{i + 1}", { 'source' => plain(cb.source_ruby), 'amount' => amount, 'curve' => plain(cb.curve), 'muted' => muted ? true : false }]
            }
          }.to_h
        end

        # --- tracks -----------------------------------------------------------

        def tracks
          starts = @arrangement.tracks.keys.select { |n| @arrangement.clip_playing?(n) }
          starts = @arrangement.start_tracks if starts.empty?
          starts = [] if @arrangement.playback && !@arrangement.playback.ended?
          routes = @session.route_definitions
          @arrangement.tracks.filter_map { |name, tr|
            next if @without.include?(name)

            h = %i[q fade lead lead_max nudge clock].to_h { |f| [f.to_s, plain(tr[f])] }
            h['clip'] = plain(own_clip(tr))
            h['trigger'] = tr.trigger ? true : false
            h['effects'] = tr.fx && !tr.fx.empty? ? plain(Arrangement::Fx.label(tr.fx)) : nil
            h['plays into'] = plain(routes.dig(name, :to) || :master)
            h['starts'] = starts.include?(name)
            [name.to_s, h]
          }.to_h
        end

        # What plays and is no track (`bg :riser, noise`).
        def players
          @session.sounding_names.filter_map { |n|
            nm = Name[n]
            next if nm.monitor? || nm.cue? || nm.wire? || @arrangement.tracks.key?(n) || @without.include?(nm.owner)

            [n.to_s, { 'plays' => true }]
          }.to_h
        end

        # True where +tr+'s clip plays without a sound of the track's own
        # (`track :bass, seq(...)` typed over an instrument's track, whose
        # numbers the Session has aside).
        def alone?(tr) = !tr.nil? && tr.patch.nil? && (tr.graph.is_a?(Sequence::Clip) || tr.graph.is_a?(Sequence::Kit))

        def own_clip(tr)
          c = tr.clip || tr.laid_by
          c = tr.graph if alone?(tr)
          return nil unless c.is_a?(Sequence::Clip) || c.is_a?(Sequence::Kit)

          tr.clocked&.each { |src, view| return src if view.equal?(c) }
          c
        end

        # A clip or kit by what it plays: how much, and a sum over its notes.
        # One that knobs steer plays what they say by then, so by its code.
        def clip(c)
          return ruby(Library::Generators.given_clip(c) || c) if c.is_a?(Sequence::Clip) && c.steered?
          return "a kit of #{c.rows.map { |k, v| "#{k}: #{clip(v)}" }.join(', ')}" if c.is_a?(Sequence::Kit)

          notes = c.events.map { |e| e.to_h.filter_map { |f, v| "#{f} #{plain(v)}" unless v.nil? || v == false }.join(' ') }
          "#{notes.length} notes in #{plain(c.length)}#{', looping' if c.looping?} (#{Zlib.crc32(notes.join(';')).to_s(36)})"
        end

        # The numbers inside each track's sound: { path => what turns it }, and
        # the calls that made its nodes.
        def sounds
          @arrangement.tracks.filter_map { |name, tr|
            next if @without.include?(name) || alone?(tr)

            c = @session.container?(name)
            entry = tr.patch && Arrangement::InstrumentPatch.entry_of(tr.patch)
            h = { 'instrument' => plain(entry&.name) }
            # (the words a cell has are its knob's: `update!` writes a mode into
            # the code, and the call keeps the one it was typed with)
            held = Hash.new([]).compare_by_identity
            c&.entries&.each_value { |e| e.nodes.each { |n, k| held[n] += [k] } if e.knob&.cell&.literal? && !c.kit? }
            c&.entries&.each { |path, e|
              # (a kit's voices are built as they play: #unbuilt?)
              h["path #{path}"] = e.knob.name.to_s if e.knob && !c.kit?
              next if entry # (its own code runs)
              # (a sound that waits for its bar has the nodes of the one
              # playing beside its own)
              made = e.nodes.filter_map { |n, _| made_by(n, held[n]) }.uniq.sort
              h["node #{Name.path?(path) ? Name.cut(path).first : path}"] ||= made unless made.empty?
            }
            [name.to_s, h]
          }.to_h
        end

        # The call that made node +n+, its name and the words given to it
        # (numbers are its paths', and so are the settings +held+), or nil for
        # one no call made.
        def made_by(n, held)
          c = GraphNode::Recipe.call_of(n) or return nil
          words = c.args.grep(Symbol).map(&:inspect) + c.kwargs.filter_map { |k, v| "#{k}: #{v.inspect}" if (v.is_a?(Symbol) || v == true || v == false) && !held.include?(k) }.sort
          "#{c.name}(#{words.join(', ')})"
        end

        # --- the mixer --------------------------------------------------------

        def sends
          muted = @session.coming_mutes
          rows = @session.route_definitions.flat_map { |name, r|
            Buses::SEND_KEYWORDS.flat_map { |kw| (r[kw] || {}).map { |bus, v| [name, bus, kw, v] } }
          } + @session.bus_sends(saved: true).flat_map { |name, list| list.map { |bus, v| [name, bus, :send, v] } }
          rows.filter_map { |name, bus, kw, v|
            next if @without.include?(name)
            next unless @arrangement.tracks.key?(name) || @session.bus_definitions.key?(name)

            [Name.send_knob(name, bus).to_s, { 'level' => plain(v), 'as' => kw.to_s, 'muted' => muted.include?([name, bus]) }]
          }.to_h
        end

        def buses
          chains = @session.newest_chains
          @session.bus_definitions.to_h { |n, (block, to, _)| [n.to_s, { 'plays into' => plain(to), 'block' => block ? true : false, 'chain' => chain(chains[n], block) }] }
        end

        def master
          preset = @session.master_preset
          { 'chain' => { 'preset' => preset && plain(preset.call_ruby), 'block' => @session.master_block ? true : false, 'chain' => chain(@session.newest_chains[:master], @session.master_block) } }
        end

        # The numbers of chain +c+ (a Master::Chain), which no path has: the
        # ones its nodes declare, and those the calls that made it were given.
        # Nil for no chain, or where +block+ waits for its bar to make it.
        #
        # (The other numbers a graph lists, a limiter's gain among them, are
        # where it is now.)
        #
        # The numbers of a bus or a master that has knobs are those its code
        # has, `update!` told (Cell#defined): what turns or moves one of them
        # is its knob's or a cable's to say, and the calls keep the numbers
        # they were typed with.
        def chain(c, block)
          return nil if c.nil? || c.bypass? || !(c.block.nil? || c.block.equal?(block))

          graph = c.chain_graph.graph
          cells = Hash.new { |h, n| h[n] = {} }.compare_by_identity
          c.container&.entries&.each_value { |e| (d = e.knob && code_value(e.knob)).nil? || e.nodes.each { |n, k| cells[n][k] = d } }
          held = graph.grep(GraphNode::Declared).filter_map { |n|
            numbers = n.declared.keys.map { |k| [k, cells.key?(n) && cells[n][k] || n.declared_value(k)] }.reject { |_, v| v.nil? }
            "#{n.class.name.to_s[/\w+\z/]} (#{numbers.map { |k, v| "#{k} #{declared(v)}" }.join(', ')})" unless numbers.empty?
          }
          return held.uniq.sort.join('; ') unless cells.empty?
          # (one an undo brought back, whose sound has the places of a later build:
          # its knobs are compared)
          return nil if c.container

          given = graph.flat_map { |n| [n, GraphNode::Recipe.bundle_of(n)] }.compact.uniq(&:__id__).filter_map { |n| GraphNode::Recipe.call_of(n) }.flat_map { |call| [*call.args, *call.kwargs.values] }.grep(Numeric)
          (held + given.map { |v| plain(v).to_s }).uniq.sort.join('; ')
        end

        def declared(v)
          k = GraphNode::Declared.knob_of(v)
          v.is_a?(GraphNode) && k.nil? && !v.is_a?(GraphNode::Constant) ? 'moves' : plain(k || v)
        end

        # --- the arrangement ----------------------------------------------------

        def scenes
          @arrangement.scenes.to_h { |name, sc|
            h = sc.values.reject { |k, _| !ours?(k) }.to_h { |k, v| [k.to_s, plain(v)] }
            h['q:'] = plain(sc.q)
            h['fade:'] = plain(sc.fade)
            h['others:'] = plain(sc.others)
            h['block'] = sc.block ? true : false
            [name.to_s, h]
          }
        end

        def sections
          @arrangement.sections.to_h { |name, s| [name.to_s, section(s)] }
        end

        def section(s)
          h = %i[length times fill scene fade].to_h { |f| ["#{f}:", plain(s.public_send(f))] }
          s.knobs.each { |k, v| h[k.to_s] = plain(v) if ours?(k) }
          h
        end

        def flow
          f = @arrangement.playback&.form || @arrangement.last_form or return {}
          f.sections.to_h { |name, s| [name.to_s, section(s)] }.merge('order' => { 'value' => f.to_ruby })
        end

        def groups = @session.mute_groups.to_h { |g, names| [g.to_s, { 'tracks' => plain(names - @without) }] }

        def controllers
          @session.controls.bindings.filter_map { |b| [b.to_ruby, { 'there' => true }] if ours?(b.target) }.to_h
        end

        def captures = @arrangement.captures.to_h { |n, c| [n.to_s, { 'clip' => plain(c) }] }

        def wires
          @arrangement.wire_definitions.filter_map { |n, w| [n.to_s, { 'from' => w.lineage ? w.text.to_s : 'a live stream' }] unless @without.include?(n) }.to_h
        end

        def snapshots
          @session.snapshots.to_h { |n, values| [n.to_s, values.filter_map { |k, v| [k.to_s, plain(within(k, v))] if ours?(k) }.to_h] }
        end

        # Snapshot value +v+ of knob +name+ as a `snap` line gives it back: in the
        # knob's range (a decay whose code says 0, below what a knob goes to).
        def within(name, v)
          r = @session.knob_named(name)&.range
          r && v.is_a?(Numeric) && r.begin.is_a?(Numeric) && r.end.is_a?(Numeric) ? v.clamp(*[r.begin, r.end].minmax) : v
        end

        # What is on the stage (big, scope), whose numbers are knobs.
        def pictures
          list = Stage::Board.of(@session).elements.each_value.reject { |e| e.kind == :code }
          list.to_h { |e| [e.name.to_s, { 'line' => e.to_ruby, 'effects' => e.fx.empty? ? nil : e.fx_ruby }] }
        end

        def metadata = @session.metadata.to_h.to_h { |n, m| [n.to_s, { 'text' => plain(m.to_h) }] }
      end
    end
  end
end
