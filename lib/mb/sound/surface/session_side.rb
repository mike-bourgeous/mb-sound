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
      # library (Library::TrackSound: entry, save, step; `track`,
      # `audition`); COMPARE, REVERT, and WRITE are the console's `compare`,
      # `revert`, and `update!` on the track's container (#run; every track
      # is one since live knobs M1b).  The mapper calls it; specs give the mapper a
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
        # +default+: the param's MB::Sound::Param (range, curve, unit,
        # steps or choices: where a control maps); +rebuild+: each turn
        # rebuilds the track; +entry+: the inspector's UI::Inspect::Entry it
        # came from (nil for a mapping's own knob).
        Binding = Data.define(:knob, :label, :param, :filter, :bind, :bind_knob, :default, :value, :fixed, :unit, :rebuild, :entry) do
          include OneLinePrint

          def initialize(knob:, label:, param:, filter: nil, bind: nil, bind_knob: nil, default: nil, value: nil, fixed: nil, unit: nil, rebuild: false, entry: nil)
            super
          end

          # True when a knob drives it.
          def bound? = !knob.nil?

          def inspect = "#<Surface::Binding #{knob || "#{label} (#{bind ? 'unbound' : 'fixed'})"}>"
        end

        # One page of a DESIGN section (UI::Inspect::Slots::Page) with its
        # columns as Bindings (nil an empty one), +encoders+ those of its encoders
        # where they turn something else (a drawn curve's joints, over its
        # points; else nil).
        Columns = Data.define(:title, :seat, :voice, :bindings, :detail, :part, :drums, :nth, :curve, :encoders) do
          def initialize(detail: false, part: nil, drums: [].freeze, curve: nil, encoders: nil, **) = super

          def whose = voice || part || curve

          def empty? = bindings.none?
        end

        # Listening level positions: 0 is silence, else -48 dB..0 dB evenly
        # in dB.
        LEVEL_FLOOR_DB = -48.0

        # What a take says ran the surface's lines (Take::Line#from; its
        # gestures' turns, its keys' actions): `# from: surface`.
        FROM = 'surface'

        # +session+: a Session (default: the current one, read at each call).
        def initialize(session = nil)
          @session = session
          @gatherer = UI::Inspect::Gatherer.new
          @sections = {}
          @pages = {}
          @rows = {}
          @filter_envs = {}
          @voices = {}
          # (build knobs moved during a gesture: knob => the last value;
          # #preview on the link's thread, #commit on the mapper's worker)
          @build_moves = {}
          # (build knobs' turns waiting for their launch point: knob =>
          # [the value it lands on, the value before, when]; #position)
          @build_pending = {}
          @build_lock = Mutex.new
        end

        def session = @session || Session.current

        # The track the inspector shows, or nil without tracks: its
        # target's while that track is there, else the clip matrix's
        # selected one, else the first (UI::Inspect.shown_track).  Before
        # surface-friction-3 this read the target alone, so after `design
        # :kick` and `untrack :kick` DESIGN kept showing the gone track,
        # blank, while the inspector had moved on to the next one.
        def inspected_track = UI::Inspect.shown_track(session)

        # True while track +name+ is in the set or playing (one the
        # inspector can show).
        def track?(name) = !name.nil? && UI::Inspect.track_names(session).include?(Session::Name[name].symbol)

        # { section => [Binding, ...] } of track +track+'s params the
        # inspector shows (UI::Inspect::SECTIONS): those on its pages, in
        # their order, then those that can't turn.
        def sections(track) = all_sections(track)

        # { section => [Columns, ...] }: the pages of track +track+'s DESIGN,
        # from the one table the inspector and keyboards read too
        # (UI::Inspect::Slots).
        def pages(track)
          all_sections(track)
          @pages[track] || {}
        end

        # The eight envelope stages of +track+ for a bank of sliders (Bindings
        # and nils; after #pages): the filter envelope's on 1-4, the amp's on
        # 5-8.  Nil without a filter envelope, or where AMP's own page has
        # another on 1-4.
        def env_bank(track)
          pages = @pages[track] or return nil
          amp, filter = pages[:amp]&.first, pages[:filter]&.first
          return nil unless @filter_envs[track] && amp && filter && amp.bindings.first(4).none?

          filter.bindings.last(4) + amp.bindings.last(4)
        end

        # The page of row +node+ (InspectInfo#nodes' index) of track
        # +track+: [section, index], or nil.
        def row_page(track, node)
          all_sections(track)
          @rows[track]&.[](node)
        end

        # Tells the controller layer what DESIGN's columns hold (keyboards on
        # the track follow; Controls::ColumnFinder#show); +track+ nil when it
        # shows none.
        def show_page(track, page = nil, title = nil, names = nil)
          session.controls.show_page(track, page, title, names) if session.respond_to?(:controls)
        end

        # What the session's keyboards' knobs and sliders hold, beside
        # columns +names+ (Controls::Layer#column_lines).
        def keyboard_lines(names) = session.respond_to?(:controls) ? session.controls.column_lines(names) : []

        # A kit track +track+'s drum voices with rows in the inspector
        # (Symbols, its order), or [] for one without voices.
        def voices(track)
          all_sections(track)
          @voices[track] || []
        end

        # The settings named +param+ (a label, or a knob name's last part)
        # of every drum voice of kit track +track+, one Binding a voice,
        # each labeled with its voice and at its voice's seat, nil where the
        # kit has none (`surface.across :decay`).
        def across(track, param)
          p = param.to_s
          list = []
          (pages(track)[:source] || []).each do |c|
            b = c.voice && c.bindings.find { |x| x && (x.entry ? x.entry.label.to_s : x.label) == p && !inner?(x.knob) } or next
            # (labeled by voice in words: "high conga" shortens as words do,
            # where "high_conga" lost its "high_" to the shared-prefix rule)
            list[c.seat - 1] ||= b.with(label: c.voice.to_s.tr('_', ' '))
          end
          list.freeze
        end

        # The knob +name+ of the sound heard (Session::Sounds), what a fader
        # there moves, or nil.
        def knob_heard(name) = session.heard_view { session.knob_named(name) }

        # True if +name+ is the knob of a number inside the sound (a cell, no
        # panel's).
        def inner?(name) = !(k = name && knob_heard(name)).nil? && !Session::Knobs.panel_knob?(k)

        # The drum voice of kit track +track+ that note +note+ plays (by the
        # General MIDI drum map the shipped kits follow), or nil.
        def voice_for_note(track, note)
          mine = (pages(track)[:source] || []).filter_map(&:voice).uniq
          mine.find { |v| Sequence::Grid::GM_DRUMS[v] == note } || (v = Drums::TR808.voice_name(note)) && mine.include?(v) && v || nil
        end

        # A number that changes whenever the Session's MIDI inputs read an
        # event (MIDI::Chart#version), or nil without a chart.
        def chart_version
          c = session.respond_to?(:midi_chart) ? session.midi_chart : nil
          c&.version
        end

        # [note, frame] of the latest note event the Session's MIDI inputs
        # read (MIDI::Chart: live input, never a track's own playback), or
        # nil before any.
        def last_note
          c = session.respond_to?(:midi_chart) ? session.midi_chart : nil
          n = c&.last_note or return nil
          [n, c.note_frame(n, channel: c.last_note_channel)]
        end

        # (every voice's sections; see #sections)
        def all_sections(track)
          # (kept per track until its graph changes: gathering walks the graph
          # and held the GVL 8-10 ms a page change, measured beside a playing
          # song; the graph is what the session plays, read under its mutex)
          # (a track that is not playing: what it will play, the same
          # gatherer on Arrangement#idle_graph)
          # (and until its patch changes: a bind's knob is the param's from
          # the bind on, before its rebuild lands)
          graph = session.ui_graphs[track] || session.arrangement.idle_graph(track)
          patch = session.arrangement.tracks[track]&.patch
          # (and until knobs come or go: an instrument's own that no row
          # shows, a cable's amount)
          n = session.knob_generation
          hit = @sections[track]
          return hit[1] if hit && hit[0].equal?(graph) && hit[2].equal?(patch) && hit[3] == n

          @sections[track] = [graph, gather_sections(track), patch, n]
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

        # Gathers track +track+'s #sections and #pages from the inspector's
        # entries (UI::Inspect::Entry: one per setting, labels unique within
        # a section, state, Param) and its Slots::Table: one source with the
        # inspector, so the panes and the surface agree on which column is
        # which param.  Knobs no row shows (an insert's read through
        # arithmetic, an instrument's own) have no Entry.
        def gather_sections(track)
          info = @gatherer.call(session, { track: track })
          @pages[track] = {}
          return {} unless info && info.track == track

          @voices[track] = info.voices
          entry_params = entry(track)&.params&.keys || []
          by_id = {}
          fixed = Hash.new { |h, k| h[k] = [] }
          touch = UI::Inspect::FirstTouch.new(session, track)
          info.nodes.each do |n|
            next unless n.section && UI::Inspect::SECTIONS.include?(n.section)

            filter = filter_of(n)
            n.entries.each do |e|
              b = binding_of(touch.entry(n, e), filter, entry_params)
              if b.knob || b.bind then by_id[e.id] = b
              else fixed[n.section] << [n.section == :track_fx ? n.link || 0 : 0, b.label.split.last.to_s.match?(UI::Inspect::Slots::PHASE) ? 1 : 0, e.relevance, b]
              end
            end
          end
          pages = info.slots.pages.transform_values { |list|
            list.map { |p|
              bound = ->(slots) {
                slots.map { |x|
                  next nil unless x

                  (b = by_id[x.id]) ? (b.label == x.label ? b : b.with(label: x.label)) : knob_binding(x)
                }.freeze
              }
              Columns.new(title: p.title, seat: p.seat, voice: p.voice, detail: p.detail, part: p.part, drums: p.drums, nth: p.nth, curve: p.curve,
                          bindings: bound.(p.slots), encoders: p.encoders && bound.(p.encoders))
            }.freeze
          }.freeze
          @pages[track] = pages
          @filter_envs[track] = info.slots.filter_env
          @rows[track] = info.nodes.map { |n| (at = n.columns.each_value.min) && [n.voice || n.part ? :source : n.section, at[0] - 1].freeze }.freeze
          UI::Inspect::SECTIONS.filter_map { |sec|
            list = (pages[sec] || []).flat_map { |c| [*c.bindings, *c.encoders].compact }.uniq { |b| b.knob || b.entry&.id }
            list += fixed[sec].each_with_index.sort_by { |(link, phase, rel, _), i| [link, phase, rel, i] }.map { |(_, _, _, b), _| b }
            [sec, list.freeze] unless list.empty?
          }.to_h
        end

        # The Binding of Slot +x+, a knob no row shows.
        def knob_binding(x)
          k = knob_heard(x.name) or return nil
          Binding.new(knob: x.name, label: x.label, param: nil, default: k.spec.param, value: k.latest_value)
        end

        # The unit entry +e+'s value shows in: its Param's, else the one its
        # range was chosen by (the names or times table: a cutoff in Hz, a
        # decay in seconds), else none (a guessed range says nothing about
        # a unit: a kit voice's "attack" is an amount).
        def unit_of_entry(e)
          u = e.param&.unit
          return u if u
          return nil unless %i[names time envelope].include?(e.range_from)

          Param.name_unit(e.param&.name || e.label.to_s.split.last)
        rescue StandardError
          nil
        end

        # Entry +e+ as a column's Binding: a :live or :rebuild entry turns
        # its knob (+rebuild+ marks the second: each turn rebuilds the track,
        # carried); a :bind entry binds on its first touch (+bind+ its line;
        # a knob of its name that exists already turns instead); a :fixed
        # one says why.  +filter+: the row's filter type (ring kinds);
        # +entry_params+: the track's library entry's params (revert).
        def binding_of(e, filter, entry_params)
          knob = e.name if e.state == :live
          # (a :rebuild entry with a bind line is a default bound while
          # building: its knob exists only once the line ran, so until then
          # it binds on its first touch like a :bind entry; surface-friction-2,
          # the maintainer's house bass, whose phases were put on the faders
          # as knobs that did not exist: "No knob :"bass/phase"" at every
          # gesture)
          knob ||= e.name if e.state == :rebuild && (e.line.nil? || knob_heard(e.name))
          knob ||= e.name if e.state == :bind && e.name && knob_heard(e.name)
          leaf = knob && ((Session::Name[knob].leaf rescue nil) || knob)
          bind = !knob && %i[bind rebuild].include?(e.state) && e.line ? e.line : nil
          Binding.new(knob: knob, label: e.label.to_s, param: leaf && entry_params.include?(leaf.to_sym) ? leaf.to_sym : nil, filter: filter,
                      bind: bind, bind_knob: e.name, default: e.param, value: e.value,
                      fixed: knob || bind ? nil : (e.reason || "#{e.label} is set in the track's code"), unit: unit_of_entry(e),
                      rebuild: e.state == :rebuild, entry: e)
        end

        # Where +binding+'s control shows (0..1): its knob's position, an
        # unbound param's number in the knob a bind would make (the first
        # touch binds it), or nil (a fixed param).
        def binding_position(binding)
          return position(binding.knob) if binding.knob

          # (an unbound or fixed param shows where its value sits along its
          # Param: never at 0 for a value that isn't 0; surface-hands-on-2,
          # the maintainer's FILTER page of seven 0.00s)
          pr = binding.default
          v = binding.value
          return nil unless pr.respond_to?(:position) && (v.is_a?(Numeric) || pr.choices?)

          pr.position(v).to_f.clamp(0.0, 1.0)
        rescue StandardError
          nil
        end

        # +binding+'s value as text in its unit ("63.9 Hz", "469ms"): its
        # knob's latest value, else the gathered number; nil when it has no
        # number to show.
        def binding_text(binding)
          if binding.knob
            k = knob_heard(binding.knob) or return nil
            return Curve::Handles.joint_text(k.latest_value.to_f) if MB::Sound::Curve::Handles.point_of(binding.knob)&.last == :joint
            leaf = (Session::Name[binding.knob].leaf.to_s rescue binding.label)
            v = k.latest_value
            return v.is_a?(Numeric) ? UI::Panes.with_unit(v, UI::Panes.unit_of(k.spec, leaf)) : v&.to_s
          end
          # (a unit only where the graph or the Param says one: a kit voice's
          # "attack" is an amount, not a time, so names alone don't decide
          # it; a step's own name, n8 or 3 × n32, for musical lengths)
          v = binding.value
          v.is_a?(Numeric) ? UI::Panes.with_unit(v, binding.unit) : v&.to_s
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
        #
        # The bind alone, landing at once: the gesture that began with it ends
        # in its one turn (#commit), as any gesture does.
        def bind(binding)
          raise ArgumentError, "#{binding.label} is #{binding.fixed}" unless binding.bind

          out = Session.with_context(session: session) { UI.run_line("#{binding.bind}, on: :now", session, from: FROM) }
          kn = binding.bind_knob
          return [kn, out.to_s] if knob_heard(kn)

          cannot(binding)
          [nil, out.to_s]
        rescue StandardError
          cannot(binding)
          raise
        end

        # Takes +binding+'s number off the controls while the patch stays: its
        # bind line was refused, for good (Arrangement#bind_refusal).
        def cannot(binding)
          why = session.arrangement.bind_refusal or return
          t = Session::Name[binding.bind_knob].owner
          UI::Inspect::FirstTouch.refuse(session, t, binding.bind, why)
          @sections.delete(t)
        end

        # True when track +track+'s graph changed since its sections were
        # gathered (a bind's rebuild landed, a new instrument): DESIGN
        # gathers its pages again.
        def sections_changed?(track)
          hit = @sections[track] or return false
          return true unless hit[2].equal?(session.arrangement.tracks[track]&.patch) && hit[3] == session.knob_generation

          graph = session.ui_graphs[track] || session.arrangement.idle_graph(track)
          !hit[0].equal?(graph)
        end

        # Knob +name+'s position 0..1, or nil (no such knob).
        # The ring kind (Surface::RingStyle) of knob +name+'s param: its
        # Param read by its leaf name (+filter+ the filter type of the node
        # it belongs to), or :generic when it has none.
        def ring_kind(name, filter: nil)
          k = knob_heard(name) or return :generic
          RingStyle.kind(k.spec.param, filter: filter, name: Session::Name[name].leaf)
        rescue StandardError
          :generic
        end

        # Knob +name+'s position (0..1), with the changes waiting for its
        # next frame (Knob#latest_value: a Session that renders nothing yet
        # applies a move only when something plays, and a control showing
        # the last rendered value would be pulled back), or nil.
        def position(name)
          k = knob_heard(name) or return nil
          v = pending_value(k) || k.latest_value
          return nil unless v.is_a?(Numeric)

          k.spec.position(v.to_f).to_f.clamp(0.0, 1.0)
        end

        # Seconds a build knob's turn may wait for its launch point before
        # #position gives up on it (a turn undone before it landed).
        PENDING_LIMIT = 60.0

        # The value build knob +k+'s committed turn lands on while it waits
        # for the track's launch point, or nil (surface-friction-3).  The
        # knob keeps its old value until the rebuild: read as it was, the
        # mapper's poll moved the fader the hand had just left back to the
        # old value 1.5 s after the gesture, then to the new one when the
        # turn landed ("these track rebuild knobs are engaging the fader
        # motors when they land").  Forgotten once it lands, once the knob
        # changes to something else, or after PENDING_LIMIT.
        def pending_value(k)
          return nil if @build_pending.empty?

          @build_lock.synchronize do
            to, before, at = @build_pending[k.name]
            next nil unless to

            now = k.latest_value
            if now == before && MB::U.clock_now - at < PENDING_LIMIT
              to
            else
              @build_pending.delete(k.name)
              nil
            end
          end
        end

        # Knob +name+'s value as text ("2400 Hz"), or nil.
        def value_text(name)
          k = knob_heard(name) or return nil
          return GraphNode::Knob.number(k.value).to_s unless k.respond_to?(:latest_value)

          v = k.latest_value
          v.is_a?(Numeric) ? "#{GraphNode::Knob.number(MB::M.sigfigs(v, 4))}#{k.spec.unit ? " #{k.spec.unit}" : ''}" : k.value_string
        end

        # Moves knob +name+ to position +pos+ live (unjournaled, a gesture
        # step).  Returns the value.
        #
        # A build knob of a playing track (Arrangement::BuildKnobs: read
        # while the track builds, so each turn rebuilds it; a kit's tune, a
        # bound oscillator phase) isn't previewed: nothing would be heard
        # until a rebuild, and its line takes plain values only.  Its
        # gesture's last value lands at the gesture's end as one plain
        # `turn` (#commit: one rebuild, one undo step), as the inspector's
        # keys turn it (surface-friction-2: the kit's tune printed "takes
        # plain values" at every gesture and never turned).
        def preview(name, pos)
          k = knob_heard(name) or return nil
          # (moved from the surface: touched from its first move, as a turn
          # marks it; Session#touched_knobs, the entries' +touched+)
          session.note_touched(k.name) if session.respond_to?(:note_touched)
          v = k.spec.value(pos.to_f.clamp(0.0, 1.0))
          build = build_now?(k.name)
          if k.steps?
            # (a stepped knob, the init voice's sync: whole steps, past the
            # midpoint by Spec::STEP_HYSTERESIS before the next; from the
            # gesture's last step, else the turn waiting to land, else the
            # knob)
            from = (build && @build_lock.synchronize { @build_moves[k.name] }) || pending_value(k) || k.latest_value
            v = k.stepped_value(v, from: from)
          end
          if build
            @build_lock.synchronize { @build_moves[k.name] = v }
            return v
          end
          # (another sound landed under the hand: the turn on the one before is
          # over, its line written)
          session.preview_turn(name, v) { |kn| (code = session.gesture_line(kn)) && UI.run_line(code, session, from: FROM) }
        end

        # Ends knob +name+'s gesture: its one console line (journaled, one
        # undo step), run as the screen runs a pane's line.  Returns the
        # line, or nil when there was no gesture.  A build knob's gesture
        # (see #preview) is one plain turn to its last value.
        def commit(name)
          k = knob_heard(name)
          full = k&.name || name
          v = @build_lock.synchronize { @build_moves.delete(full) }
          # (a build knob's gesture that ends where it is, or where its turn
          # waiting to land puts it: nothing to rebuild, no line; a fader
          # resting on the init voice's sync between its steps)
          return nil if v && k && v == (pending_value(k) || k.latest_value)

          code = v.nil? ? session.gesture_line(name) : "turn #{full.inspect}, #{UI::TurnGesture.number(v)}"
          return nil unless code

          before = k&.latest_value
          UI.run_line(code, session, from: FROM)
          # (a build knob's turn waits for the launch point: #pending_value)
          if v && k && k.latest_value == before
            to = Float(UI::TurnGesture.number(v))
            @build_lock.synchronize { @build_pending[full] = [to, before, MB::U.clock_now] } unless to == before
          end
          code
        end

        # Ends the gestures of knobs +names+, which one hand moved together
        # (every joint of a curve): a line each, all of them one undo step.
        def commit_together(names)
          Session.with_context(session: session) do
            session.command("turn #{names.length} joints") { names.each { |n| commit(n) } }
          end
        end

        # True if knob +name+ is a build knob of a track playing now (or
        # queued to): a turn rebuilds it (Arrangement#build_knob_tracks).
        # A track that isn't playing reads the knob at its next build, so
        # its gestures preview as any knob's.
        def build_now?(name)
          arr = session.arrangement
          arr.respond_to?(:build_knob?) && arr.build_knob?(name) && !arr.build_knob_tracks(name).empty?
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

        # Its legato knob, made where its clip's notes are (a page of the
        # user's own mapping, `encoders :legato`: once there it goes for every
        # clip of the track, so no page made by default asks for it).
        def legato_knob(track) = session.legato_fader!(track)&.name

        # Its send knob to the +i+th bus (0-based, the buses' order), or
        # nil (no such bus, or the track does not feed it: `feed` first).
        def send_knob(track, i)
          bus = session.bus_names[i] or return nil
          k = Session::Name.send_knob(track, bus)
          knob_heard(k) ? k : nil
        end

        # Leaves of a track's strip knobs (not its sound's).
        STRIP_LEAVES = %i[level pan auto key live cue legato].freeze

        # The +i+th knob of the track's own sound (0-based; its knobs in the
        # order the patch made them): its "macros" until a patch names its
        # own.  Read from the knob names, never by walking the graph (the
        # inspector's walk held the GVL up to ~100 ms on a page change,
        # measured beside a playing song).
        # Not the sound's inner numbers (cells of its nodes: every track's
        # since live knobs M3b), so macro N stays the panel's Nth knob.
        def macro_knob(track, i)
          t = Session::Name[track].symbol
          n = -1
          session.heard_view { session.knobs }.each do |k, knob|
            nm = Session::Name[k]
            next unless nm.owner == t && !nm.plain? && !STRIP_LEAVES.include?(nm.leaf)
            next unless Session::Knobs.panel_knob?(knob)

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

        # True while track +track+ plays (or a queued launch will play it); one
        # whose synth only waits for the keys doesn't.
        def playing?(track) = session.chain_name?(track) || session.arrangement.clip_playing?(track)

        # True while a player plays track +track+ now (cheap: the surface's
        # poll; Session#player_current?).
        def playing_now?(track) = session.chain_name?(track) || session.player_current?(track)

        def muted?(track) = session.muted?(track)
        def soloed?(track) = session.soloed?(track)
        def cued?(track) = session.cued?(track)

        # :playing, :paused, or :stopped.  Paused is the transport's pause
        # (`pause`, Session#transport_paused?) or the old freeze
        # (`suspend`, Session#paused?): reading the freeze alone, the PLAY
        # key sent `pause` again on a paused transport (its toggle played
        # on, saying "pause" twice) and its light never blinked.
        def transport_state
          s = session
          return :paused if s.paused? || (s.respond_to?(:transport_paused?) && s.transport_paused?)

          # (Session#idle?: one look under the render lock, never #players,
          # which describes every player)
          s.idle? ? :stopped : :playing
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

        # The preview gain (Session.preview_gain: how loud `play` is) as a
        # position: -30 dB..+10 dB, even in dB, and silence at 0.
        PREVIEW_DB = (-30.0..10.0)

        def preview_gain_position
          g = Session.preview_gain
          return 0.0 if g <= 0

          ((20 * Math.log10(g) - PREVIEW_DB.begin) / (PREVIEW_DB.end - PREVIEW_DB.begin)).clamp(0.0, 1.0)
        end

        def preview_gain_position=(pos)
          p = pos.to_f.clamp(0.0, 1.0)
          Session.preview_gain = p == 0 ? 0.0 : 10**((PREVIEW_DB.begin + p * (PREVIEW_DB.end - PREVIEW_DB.begin)) / 20.0)
        end

        # Runs console Ruby +code+ as the screen runs a pane's line
        # (journaled where the command is).  Returns its result.
        def run(code) = UI.run_line(code, session, from: FROM)

        # The library entry track +track+ plays, or nil.
        def entry(track) = Library::TrackSound.entry(track, session: session)

        # { knob name => [defined, now] } of track +track+'s edited cells
        # (its container's: the panel, and inner cells once designed;
        # empty as defined), or nil for no such track.
        def diff(track)
          c = container(track) or return nil
          c.knobs.select { |k| k.cell && k.edited? }.to_h { |k| [k.name, [k.cell.defined, k.latest_value]] }
        end

        # Lets go of COMPARE on +sound+ (#container as the key went down): the
        # line again while it is the one heard, unless WRITE or REV ALL ended
        # it.  One that another sound took over from meanwhile keeps its own,
        # and comes back with its edits (Session#returned_sound).
        def end_compare(track, sound)
          run("compare #{track.inspect}") if sound && sound.equal?(container(track)) && sound.comparing.key?(track)
        end

        # Which version of +track+'s sound is heard while two are compared
        # (Session::Versions), or nil.
        def version_side(track) = track && session.version_shown(track)&.side

        # The Session::Container of track +track+ (every track is one: live
        # knobs M1b), of a bus, or of the master, or nil for none: its COMPARE,
        # REVERT, and WRITE are the console's `compare`, `revert`, and
        # `update!` on it.
        def container(track) = track && session.saved_sound?(track) ? session.heard_view { session.sound_container(track) } : nil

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
            unless playing?(track)
              _, what = UI::Design.play_track(track)
              next "#{track} plays #{what} on MAIN (it was not playing: what is tuned is heard)"
            end
            e = entry(track) or raise ArgumentError, "track #{track.inspect} plays no library instrument to audition"
            MB::Sound.audition(e)
            "auditioning #{track}'s preset"
          end
        end

        # One live cable for the MOD page (live knobs M4): +path+ the
        # cable's (:"lead/cutoff/lfo", what `mute` and `unwire` take),
        # +amount+ the name of its amount's knob (what an encoder turns;
        # nil for a fixed amount), +on+ false while muted or switched off,
        # +muted+ true while `mute` holds it, +text+ its word and amount in
        # its units ("lfo 1 oct").
        Cable = Data.define(:path, :amount, :on, :muted, :text)

        # Every live cable on track +track+'s container (each of its knobs'
        # cables, in the order the knobs were made, then wired), as Cables;
        # [] for no such track.
        def cables(track)
          c = container(track) or return []
          c.knobs.flat_map do |k|
            k.cables.map do |cb|
              amt = cb.amount.is_a?(GraphNode::Knob) ? cb.amount.name : nil
              Cable.new(path: Session::Name.join(k.name, cb.name), amount: amt, on: cb.on?, muted: cb.muted?, text: "#{cb.name} #{cb.amount_text}")
            end
          end
        rescue StandardError
          []
        end

        # The amount a cable patched from the unit starts at on knob +name+
        # (live knobs M4; the encoder then turns it), as Ruby: an octave on
        # a frequency, else a quarter of the knob's range.
        def cable_amount(name)
          k = knob_heard(name) or return '1'
          return '1.oct' if Param.implied_unit(k.spec, k.name) == 'Hz'

          r = k.spec.range
          span = r.is_a?(Range) && r.begin.is_a?(Numeric) && r.end.is_a?(Numeric) ? (r.end - r.begin).to_f.abs : 1.0
          RubyValue.number(span / 4.0)
        end

        # Actions of DESIGN's keys that have nothing to act on for track
        # +track+, and why: [[action, ...], "why"], or nil when every key
        # acts (surface-friction-3).  COMPARE, REVERT, and WRITE act on
        # every track (its container: live knobs M1b); without a library
        # entry PREV and NEXT have nothing to step from, SHIFT + SAVE
        # nothing to save over, nor AUDITION on a playing track (one that
        # isn't playing plays as `design` plays it).
        def idle_actions(track)
          return nil if track.nil? || entry(track)
          return [%i[prev next audition save save_over], "#{track} is effects, which the set saves with its line"] if session.chain_name?(track)

          playing = playing?(track)
          [%i[prev next] + (playing ? %i[audition] : []), "#{track} plays its own patch, not a library preset"]
        rescue StandardError
          nil
        end
      end
    end
  end
end
