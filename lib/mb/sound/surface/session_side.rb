module MB
  module Sound
    module Surface
      # What the mapping layer does to a Session, through the commands and
      # Session methods that exist (never a parallel engine): the inspected
      # track's params by inspector section (UI::Inspect), knob positions
      # 0..1 (each knob's own range and curve), a live move while a control
      # moves (Session#preview_turn) and one journaled console line when it
      # stops (Session#gesture_line run as the console runs a pane's line:
      # one undo step), the listening level (Session.monitor_gain), and the
      # library (Library::TrackSound: entry, diff, revert, save, step;
      # `track`, `audition`).  The mapper calls it; specs give the mapper a
      # stand-in with the same methods.
      class SessionSide
        # One param on a column: +knob+ (the Session knob's name), +label+
        # (the param's name, as the inspector shows it), +param+ (its
        # name on the track's library entry, for revert; nil when it is not
        # an entry param), +filter+ (the type of the filter the param
        # belongs to, when known: :lowpass, :highpass, ...; a ring's kind).
        #
        # A param no knob drives yet (the inspector's literals) has +knob+
        # nil and either +bind+, the line that makes it one (`bind :pad,
        # unison: :spread`; +bind_knob+ the knob it makes, +default+ that
        # knob's Param, +value+ the param's number: the control shows it
        # before the first touch binds it), or +fixed+, why it can't be (a
        # count read once while the patch builds).
        # +unit+: the unit an unbound or fixed param's +value+ shows in.
        Binding = Data.define(:knob, :label, :param, :filter, :bind, :bind_knob, :default, :value, :fixed, :unit) do
          include OneLinePrint

          def initialize(knob:, label:, param:, filter: nil, bind: nil, bind_knob: nil, default: nil, value: nil, fixed: nil, unit: nil)
            super
          end

          # True when a knob drives it.
          def bound? = !knob.nil?

          def inspect = "#<Surface::Binding #{knob || "#{label} (#{bind ? 'unbound' : 'fixed'})"}>"
        end

        # Listening level positions: 0 is silence, else -48 dB..0 dB evenly
        # in dB.
        LEVEL_FLOOR_DB = -48.0

        # +session+: a Session (default: the current one, read at each call).
        def initialize(session = nil)
          @session = session
          @gatherer = UI::Inspect::Gatherer.new
          @sections = {}
        end

        def session = @session || Session.current

        # The track the inspector shows (its target), or nil.
        def inspected_track
          t = UI::Inspect.target
          t && t[:track]
        end

        # { section => [Binding, ...] } of track +track+'s params the
        # inspector shows, in its order (sections in signal order: source,
        # filter, amp, mod, fx; params a knob drives only).
        def sections(track)
          # (kept per track until its graph changes: gathering walks the graph
          # and held the GVL 8-10 ms a page change, measured beside a playing
          # song; the graph is what the session plays, read under its mutex)
          # (a track that is not playing: what it will play, the same
          # gatherer on Arrangement#idle_graph)
          # (and until its patch changes: a bind's knob is the param's from
          # the bind on, before its rebuild lands)
          graph = session.ui_graphs[track] || session.arrangement.idle_graph(track)
          patch = session.arrangement.tracks[track]&.patch
          hit = @sections[track]
          return hit[1] if hit && hit[0].equal?(graph) && hit[2].equal?(patch)

          @sections[track] = [graph, gather_sections(track), patch]
          @sections[track][1]
        end

        # The filter type of an inspected node (NodeInfo), or nil: a
        # Filter's own type, :lowpass for the four-pole ladder.
        def filter_of(info)
          snap = info.params
          return nil unless snap.respond_to?(:node_class)

          t = snap.preview.is_a?(Hash) ? snap.preview[:filter_type] : nil
          t || (snap.node_class <= GraphNode::FourPole ? :lowpass : nil)
        rescue StandardError
          nil
        end

        def gather_sections(track)
          info = @gatherer.call(session, { track: track })
          return {} unless info && info.track == track

          entry_params = begin
            Library::TrackSound.values(track, session: session).keys
          rescue ArgumentError
            []
          end
          out = Hash.new { |h, k| h[k] = [] }
          seen = {}
          # (knobs a bind made whose rebuild hasn't landed: their param is
          # the knob already)
          tr = session.arrangement.tracks[track]
          bound = tr&.patch.respond_to?(:literal_bindings) ? tr.patch.literal_bindings.map(&:last) : []
          info.nodes.each_with_index do |n, i|
            next unless n.section && UI::Inspect::SECTIONS.include?(n.section)

            # (every editable param, as the inspector offers it: knobs, and
            # literals by their bind lines, one mechanism with the inspector's)
            binds = @gatherer.node_binds(session, track, i)
            names = n.params.values.keys | binds.keys
            names.each do |pname|
              kn = n.knob_of(pname)
              b = binds[pname]
              kn ||= b.knob if b&.knob && bound.include?(b.knob)
              if kn
                next if seen[kn]

                seen[kn] = true
                leaf = (Session::Name[kn].leaf rescue nil) || kn
                out[n.section] << [Binding.new(knob: kn, label: leaf.to_s, param: entry_params.include?(leaf.to_sym) ? leaf.to_sym : nil,
                                               filter: filter_of(n)), n.label, n.link]
              elsif b
                key = [i, pname]
                next if seen[key]

                seen[key] = true
                value = n.params.values[pname]&.value
                value = Param.magnitude(b.default.default).to_f if !value.is_a?(Numeric) && b.default
                out[n.section] << [Binding.new(knob: nil, label: pname.to_s, param: nil, filter: filter_of(n), bind: b.line, bind_knob: b.knob,
                                               default: b.default, value: value, fixed: b.line ? nil : b.reason,
                                               unit: n.params.values[pname]&.unit), n.label, n.link]
              end
            end
          end
          # (knobs the insert reads that no row shows, a delay's feedback
          # amount through arithmetic: after their effect's params)
          info.insert_knobs.each do |kn, link|
            next if seen[kn]

            seen[kn] = true
            list = out[:track_fx]
            at = list.rindex { |_, _, l| l && l <= link }
            leaf = (Session::Name[kn].leaf rescue nil) || kn
            list.insert(at ? at + 1 : 0, [Binding.new(knob: kn, label: leaf.to_s, param: nil), 'knob', link])
          end
          # (TRACK FX in chain order, each effect's rows as gathered)
          out[:track_fx] = out[:track_fx].each_with_index.sort_by { |(_, _, link), i| [link || 0, i] }.map(&:first) if out.key?(:track_fx)
          distinct_labels(out, tr&.fx)
          UI::Inspect::SECTIONS.to_h { |s| [s, out[s].map(&:first).freeze] }.reject { |_, v| v.empty? }
        end

        # Gathered +out+ ({ section => [[Binding, node label, effect
        # number], ...] }) with labels that repeat on a page made distinct:
        # one param name twice among the patch's rows (two filters'
        # quality) puts the node's name before an unbound one's ("highpass
        # quality"); a track effect insert's params (TRACK FX, shown on the
        # FX page after the patch's: Mapper::PAGE_FOLLOWS) put their
        # effect's name before any label that repeats on the page when it
        # fits SHORT_LABEL ("hall mix"), else its number ("2 cutoff": a
        # chain repeating an effect stays apart in a few characters).  An
        # insert never renames the patch's own params (fx-knobs-2).
        # +chain+ is the track's effect insert (Arrangement::Fx).
        def distinct_labels(out, chain = nil)
          pages = UI::Inspect::SECTIONS.map { |sec| [sec] }
          Mapper::PAGE_FOLLOWS.each { |sec, after| pages.delete([after]) && pages.find { |p| p[0] == sec }&.push(after) }
          pages.each do |secs|
            all = secs.flat_map { |sec| out.fetch(sec, []) }
            dups = all.map { |x, _, _| x.label }.tally.select { |_, c| c > 1 }.keys
            next if dups.empty?

            own = all.reject { |_, _, link| link }.map { |x, _, _| x.label }.tally.select { |_, c| c > 1 }.keys
            secs.each do |sec|
              next unless out.key?(sec)

              out[sec] = out[sec].map { |x, node, link|
                next [x, node, link] unless dups.include?(x.label)

                if link then [x.with(label: insert_label(x.label, link, chain)), node, link]
                elsif !x.bound? && own.include?(x.label) then [x.with(label: "#{node} #{x.label}"), node, link]
                else [x, node, link]
                end
              }
            end
          end
        end

        # The longest label an insert's param takes its effect's name in
        # (a control surface's scribble strip, about nine characters).
        SHORT_LABEL = 9

        # +label+ of effect +link+ (1 for the first) of +chain+ made
        # distinct (see #distinct_labels): "hall mix", else "2 mix".
        def insert_label(label, link, chain)
          f = chain && chain[link - 1]
          f = f.entry if f.is_a?(Library::Composed)
          named = f.is_a?(Library::Entry) ? "#{f.name} #{label}" : nil
          named && named.length <= SHORT_LABEL ? named : "#{link} #{label}"
        end

        # Where +binding+'s control shows (0..1): its knob's position, an
        # unbound param's number in the knob a bind would make (the first
        # touch binds it), or nil (a fixed param).
        def binding_position(binding)
          return position(binding.knob) if binding.knob
          return nil unless binding.value.is_a?(Numeric)

          # (a fixed param shows where its value sits in the range a knob of
          # its name would have: never at 0 for a value that isn't 0;
          # surface-hands-on-2, the maintainer's FILTER page of seven 0.00s)
          default = binding.default || Arrangement::LiteralBinding.knob_default(binding.label.split.last.to_sym, binding.value)
          GraphNode::Knob::Spec.new(name: (binding.bind_knob || :param).to_sym, default: default).position(binding.value).to_f.clamp(0.0, 1.0)
        rescue StandardError
          nil
        end

        # +binding+'s value as text in its unit ("63.9 Hz", "469ms"): its
        # knob's latest value, else the gathered number; nil when it has no
        # number to show.
        def binding_text(binding)
          if binding.knob
            k = session.knob_named(binding.knob) or return nil
            leaf = (Session::Name[binding.knob].leaf.to_s rescue binding.label)
            return UI::Panes.with_unit(k.latest_value, UI::Panes.unit_of(k.spec, leaf))
          end
          # (a unit only where the graph says one: a kit voice's "attack" is
          # an amount, not a time, so names alone don't decide it)
          UI::Panes.with_unit(binding.value, binding.unit)
        rescue StandardError
          nil
        end

        # The listening level as text ("-6.0 dB", "-inf dB").
        def level_text
          g = Session.monitor_gain.to_f
          "#{UI::Panes.db(g > 0 ? 20 * Math.log10(g) : -Float::INFINITY)} dB"
        end

        # Makes +binding+'s param a knob (its bind line, run as the
        # inspector runs it: journaled, one undo step; a playing track
        # rebuilds at its launch point, one that isn't takes it at its next
        # launch).  Returns [knob name or nil, the line's result as text].
        def bind(binding)
          raise ArgumentError, "#{binding.label} is #{binding.fixed}" unless binding.bind

          out = Session.with_context(session: session) { UI.run_line(binding.bind, session) }
          kn = binding.bind_knob
          [session.knob_named(kn) ? kn : nil, out.to_s]
        end

        # True when track +track+'s graph changed since its sections were
        # gathered (a bind's rebuild landed, a new instrument): DESIGN
        # gathers its pages again.
        def sections_changed?(track)
          hit = @sections[track] or return false
          return true unless hit[2].equal?(session.arrangement.tracks[track]&.patch)

          graph = session.ui_graphs[track] || session.arrangement.idle_graph(track)
          !hit[0].equal?(graph)
        end

        # Knob +name+'s position 0..1, or nil (no such knob).
        # The ring kind (Surface::RingStyle) of knob +name+'s param: its
        # Param read by its leaf name (+filter+ the filter type of the node
        # it belongs to), or :generic when it has none.
        def ring_kind(name, filter: nil)
          k = session.knob_named(name) or return :generic
          RingStyle.kind(k.spec.param, filter: filter, name: Session::Name[name].leaf)
        rescue StandardError
          :generic
        end

        # Knob +name+'s position (0..1), with the changes waiting for its
        # next frame (Knob#latest_value: a Session that renders nothing yet
        # applies a move only when something plays, and a control showing
        # the last rendered value would be pulled back), or nil.
        def position(name)
          k = session.knob_named(name) or return nil
          v = k.latest_value
          return nil unless v.is_a?(Numeric)

          k.spec.position(v.to_f).to_f.clamp(0.0, 1.0)
        end

        # Knob +name+'s value as text ("2400 Hz"), or nil.
        def value_text(name)
          k = session.knob_named(name) or return nil
          return GraphNode::Knob.number(k.value).to_s unless k.respond_to?(:latest_value)

          v = k.latest_value
          v.is_a?(Numeric) ? "#{GraphNode::Knob.number(MB::M.sigfigs(v, 4))}#{k.spec.unit ? " #{k.spec.unit}" : ''}" : k.value_string
        end

        # Moves knob +name+ to position +pos+ live (unjournaled, a gesture
        # step).  Returns the value.
        def preview(name, pos)
          k = session.knob_named(name) or return nil
          session.preview_turn(name, k.spec.value(pos.to_f.clamp(0.0, 1.0)))
        end

        # Ends knob +name+'s gesture: its one console line (journaled, one
        # undo step), run as the screen runs a pane's line.  Returns the
        # line, or nil when there was no gesture.
        def commit(name)
          code = session.gesture_line(name) or return nil
          UI.run_line(code, session)
          code
        end

        # The listening level as a position (see LEVEL_FLOOR_DB).
        def level_position
          g = Session.monitor_gain.to_f
          return 0.0 if g <= 0

          db = 20 * Math.log10(g)
          ((db - LEVEL_FLOOR_DB) / -LEVEL_FLOOR_DB).clamp(0.0, 1.0)
        end

        # Sets the listening level from position +pos+.
        def level_position=(pos)
          pos = pos.to_f.clamp(0.0, 1.0)
          Session.monitor_gain = pos <= 0 ? 0.0 : 10**((LEVEL_FLOOR_DB * (1 - pos)) / 20.0)
        end

        # --- track focuses (PERFORM, MIX/CUE) ---

        # The set's tracks, in their order (Arrangement#tracks).
        def track_names = session.arrangement.tracks.keys

        # The set's scenes, in order.
        def scene_names = session.arrangement.scenes.keys

        # Track +track+'s level knob name, made at unity if there is none
        # (Session#fader!: what `level` does).
        def level_knob(track) = session.fader!(track)&.name

        # Its pan knob (made at the center) and key level knob.
        def pan_knob(track) = session.pan_fader!(track)&.name
        def key_knob(track) = session.key_fader!(track)&.name

        # Its send knob to the +i+th bus (0-based, the buses' order), or
        # nil (no such bus, or the track does not feed it: `feed` first).
        def send_knob(track, i)
          bus = session.bus_names[i] or return nil
          k = Session::Name.send_knob(track, bus)
          session.knob_named(k) ? k : nil
        end

        # Leaves of a track's strip knobs (not its sound's).
        STRIP_LEAVES = %i[level pan auto key live cue].freeze

        # The +i+th knob of the track's own sound (0-based; its knobs in the
        # order the patch made them): its "macros" until a patch names its
        # own.  Read from the knob names, never by walking the graph (the
        # inspector's walk held the GVL up to ~100 ms on a page change,
        # measured beside a playing song).
        def macro_knob(track, i)
          t = track.to_sym
          n = -1
          session.knobs.each_key do |k|
            nm = Session::Name[k]
            next unless nm.owner == t && !nm.plain? && !STRIP_LEAVES.include?(nm.leaf)

            n += 1
            return k if n == i
          end
          nil
        end

        # What track +track+ is heard at, as a position on its level knob:
        # the level times its scene automation (`:"x/auto"`).
        def heard_position(track)
          k = session.fader(track) or return nil
          a = session.auto_fader(track)
          g = k.latest_value.to_f * (a ? a.latest_value.to_f : 1.0)
          k.spec.position(g).to_f.clamp(0.0, 1.0)
        end

        # True while track +track+ plays (or a queued launch will play it).
        def playing?(track) = session.playing_after_queue?(track)

        # True while a player plays track +track+ now (cheap: the surface's
        # poll; Session#player_current?).
        def playing_now?(track) = session.player_current?(track)

        def muted?(track) = session.muted?(track)
        def soloed?(track) = session.soloed?(track)
        def cued?(track) = session.cued?(track)

        # :playing, :paused, or :stopped.
        def transport_state
          return :paused if session.paused?

          # (Session#idle?: one look under the render lock, never #players,
          # which describes every player)
          session.idle? ? :stopped : :playing
        rescue StandardError
          :stopped
        end

        # The tempo now (beats a minute).
        def bpm = session.transport.bpm.to_f

        # The master gain as a position: -30 dB..+6 dB, even in dB.
        MASTER_DB = (-30.0..6.0)

        def master_gain_position
          g = session.master_gain.to_f
          return 0.0 if g <= 0

          ((20 * Math.log10(g) - MASTER_DB.begin) / (MASTER_DB.end - MASTER_DB.begin)).clamp(0.0, 1.0)
        end

        def master_gain_position=(pos)
          db = MASTER_DB.begin + pos.to_f.clamp(0.0, 1.0) * (MASTER_DB.end - MASTER_DB.begin)
          session.master_gain = 10**(db / 20.0)
        end

        # Runs console Ruby +code+ as the screen runs a pane's line
        # (journaled where the command is).  Returns its result.
        def run(code) = UI.run_line(code, session)

        # The library entry track +track+ plays, or nil.
        def entry(track) = Library::TrackSound.entry(track, session: session)

        # { param => [saved, now] } (empty as saved, nil when the track's
        # sound can't be compared: not a library document).
        def diff(track)
          Library::TrackSound.diff(track, session: session)
        rescue ArgumentError
          nil
        end

        # Turns +params+ (all when none) back to the saved values.
        def revert(track, *params) = Library::TrackSound.revert(track, *params, session: session)

        # Saves the track's sound: a new entry (always a new name, bump:
        # :always) or over the loaded one
        # (+replace+).  Returns the path; raises ArgumentError with why not.
        def save(track, replace: false) = Library::TrackSound.save(track, replace: replace, bump: replace ? false : :always, session: session)

        # Loads the entry +by+ steps along the shelf (1 next, -1 previous)
        # onto the track.  Returns the entry, or nil.
        def step(track, by)
          e = entry(track) or raise ArgumentError, "track #{track.inspect} plays no library instrument to step from"
          nxt = Library::TrackSound.step(e, by)
          return e if nxt.equal?(e)

          Session.with_context(session: session) { MB::Sound.track(track, nxt) }
          nxt
        end

        # Auditions the track's library entry.
        # A track that isn't playing plays instead, as `design` plays it
        # (its clip, else its role's note), so what was tuned is heard: an
        # entry's audition plays its saved sound.  Returns what it did, a
        # line.
        def audition(track)
          Session.with_context(session: session) do
            unless session.playing_after_queue?(track)
              _, what = UI::Design.play_track(track)
              next "#{track} plays #{what} on MAIN (it was not playing: what is tuned is heard)"
            end
            e = entry(track) or raise ArgumentError, "track #{track.inspect} plays no library instrument to audition"
            MB::Sound.audition(e)
            "auditioning #{track}'s preset"
          end
        end

        # Live positions of every knob in +names+ (for compare: { name =>
        # value }), and setting them back (unjournaled).
        def values(names) = names.to_h { |n| [n, session.knob_named(n)&.latest_value] }

        def restore(values)
          values.each { |n, v| session.preview_turn(n, v) if v.is_a?(Numeric) }
        end

        # The saved values of track +track+'s entry params as knob values
        # ({ knob => value }), for compare.
        def saved_values(track)
          d = diff(track) or return {}
          d.to_h { |param, (saved, _)| [Session::Name.param(track.to_sym, param), saved] }
        end
      end
    end
  end
end
