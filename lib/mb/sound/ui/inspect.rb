module MB
  module Sound
    module UI
      # The patch inspector's data (sound-design-ui-1; design in
      # design/notes/sound_design_ui.md): what one track's graph reads and
      # is made of, gathered by Poll on the painter thread while a pane
      # needs :inspect, from Session#ui_graphs (the players' mutex, never
      # the render lock) and Traversable's settings readers (#param_info,
      # #param_snapshot, #to_ruby: no sampling).  Frozen plain data, so
      # the inspector, preview, and code panes draw without the graph.
      #
      # The panes choose what to inspect through .target (painter thread:
      # the same thread that polls and draws).
      module Inspect
        # One node of the inspected graph worth showing: +key+ its index
        # in InspectInfo#nodes, +label+ what made it (the DSL method name
        # from its recipe, else its node name; never a class name), +role+
        # what it is for in a patch ('osc', 'filter', 'env', ...; see
        # .role_of; nil when nothing fits), +count+ how many copies the graph has (synth lanes,
        # unison copies with the same settings), +params+ its frozen
        # Traversable::Params (#param_snapshot), +preview+ true when
        # Plot::Panels draws one for it, +knobs+ the knob names its params
        # read (Symbols), +live+ what a preview shows beyond the settings
        # (an envelope's sounding note: see .live_of; nil otherwise),
        # +binds+ (the selected node's; else empty) its params that no knob
        # drives, as { param => Bind }: live literals.
        #
        # Sections (sound-design-nav-1; Classify): +section+ (one of
        # SECTIONS, :plumbing for a hidden node shown with the p key, nil
        # in data made without sections), +what+ (a few words of role:
        # "amp env", "post-amp EQ"), +dest+ (where an envelope or LFO goes:
        # ["lp4 cutoff"]), +voice+ (a drum voice's name, or nil),
        # +channels+ (2 after a stereo mixer: +count+ is then the copies
        # one voice has in one channel), +param_knobs+ ({ param => knob
        # name } for params a knob drives through arithmetic, `knob(:cut)
        # * lfo`, so turning the param turns that knob), +recipe_key+ (the
        # selected oscillator's recorded call, GraphNode::Recipe.key_of: the
        # preview finds the same oscillator in a copy of the voice,
        # UI::ToneCycle; nil for other nodes).
        #
        # +masked+ ({ param => reason }, the selected row's): params whose
        # turns this voice and clip can't make heard, with why (see
        # Inspect.masked_of), so the inspector says so instead of turning
        # numbers that change nothing (inspector-nav-1).
        #
        # +param_feeds+ ({ param => [knob names] }): params two or more knobs
        # set through arithmetic (a bandpass at `sw_f * 2 ** (env *
        # sw_amt)`), so a row modulated by an envelope says which knobs set
        # its base (tuner-fixes-1).
        #
        # +bases+ ({ param => [knob names] }): of the params something moves, the
        # knobs that set where each starts (Inspect::Bases).
        #
        # +notes+ (frozen Strings): the node's commentary (`meta.notes`,
        # Meta::Carrier#note), shown quoted as text (metadata-2).
        NodeInfo = Data.define(:key, :label, :role, :count, :params, :preview, :knobs, :live, :binds, :section, :what, :dest, :voice, :channels, :param_knobs,
                               :recipe_key, :masked, :param_feeds, :notes, :link, :entries, :columns, :part, :rank, :bases) do
          # (+link+: for a TRACK FX row, the number of the insert's effect
          # it belongs to, 1 for the first; Arrangement::Fx.insert_nodes)
          # (+entries+: the row's settings as Entry records, in the
          # inspector's order, defaults included: live-params-1's gatherer
          # view for sound design screens and control surfaces; empty for
          # plumbing rows)
          # (+columns+: { param => [page, column] }, both from 1, for the
          # params the section's pages hold: Slots)
          def initialize(key:, label:, role:, count:, params:, preview:, knobs:, live: nil, binds: {}.freeze, section: nil, what: nil, dest: [].freeze,
                         voice: nil, channels: 1, param_knobs: {}.freeze, recipe_key: nil, masked: {}.freeze, param_feeds: {}.freeze, notes: [].freeze, link: nil,
                         entries: [].freeze, columns: {}.freeze, part: nil, rank: nil, bases: {}.freeze)
            super
          end

          # The knob param +name+ turns: its knob's name, directly or
          # through arithmetic, else nil.
          def knob_of(name)
            v = params.values[name]
            v&.label.is_a?(Symbol) ? v.label : param_knobs[name]
          end

          # The knob the row's arrows, a typed value, and its meter turn:
          # #knob_of, or the one that sets the base of a param something moves
          # (nil where none does, or several).
          def turned_by(name)
            knob_of(name) || (bases[name]&.length == 1 ? bases[name][0] : nil)
          end
        end

        # The sections of the inspector, in signal order (the maintainer,
        # 2026-10-29: "Fewer, envelopes inside", the Minimoog way), their
        # titles and jump keys (chosen around the inspector's own keys: m
        # learns, so MOD is o).
        # (:track_fx: the track's own effect insert, `fx :pad, ...`, apart
        # from the instrument's effects: Arrangement::Fx.insert_nodes; no
        # jump key of its own)
        SECTIONS = %i[source filter amp mod fx track_fx].freeze
        SECTION_TITLES = { source: 'SOURCE', filter: 'FILTER', amp: 'AMP', mod: 'MOD', fx: 'FX', track_fx: 'TRACK FX', plumbing: 'PLUMBING' }.freeze
        SECTION_KEYS = { source: 's', filter: 'f', amp: 'a', mod: 'o', fx: 'x' }.freeze

        # How a param no knob drives can be made one (live literals,
        # Arrangement::LiteralBinding): the console +line+ that binds it
        # (`bind :bass, lp4: :resonance`) and the +knob+ it makes, or nil
        # and the +reason+ it can't (not a number, a graph track, ...);
        # +default+ the knob's Param it would make (its range and curve: a
        # control surface places the value before binding; nil without a
        # line).
        Bind = Data.define(:line, :knob, :reason, :default) do
          def initialize(line:, knob:, reason:, default: nil)
            super
          end
        end

        # What the inspector shows of one track: +track+ (the player name,
        # nil when nothing plays), +tracks+ (players with graphs, in the
        # order the inspector cycles them), +knobs+ (the knob names the
        # graph reads, in graph order: these are what turns), +nodes+
        # (NodeInfos: knob readers first, then nodes with previews, then
        # the rest), +node+ (the selected node's index, or nil), +code+ (the
        # graph's Ruby, `to_ruby` of its roots, or nil), +error+ (why the
        # graph couldn't be read, or nil).
        #
        # Sections (sound-design-nav-1): +loose+ (the knob names no row's
        # params show: listed above the sections), +hidden+ ({ reason =>
        # count } of plumbing nodes), +voices+ (a kit's drum voices, in
        # order; empty for synths), +voice+ (the voice shown), +unfit+
        # (nodes no section takes: 0 for every shipped instrument),
        # +document+ (the graph document's name when the graph is a preset:
        # its numbers are fixed, its params are the track's knobs),
        # +voice_knobs+ (a kit's knob values per voice: { kick: { tune:
        # 50.0, ... } }), +build_knobs+ (the knobs read while the graph
        # built, such as the init voice's sync: turning one rebuilds the
        # track, so the inspector turns them a step a key, never as a held
        # sweep; Arrangement::BuildKnobs).
        # +instrument+ is the name of the library instrument the track plays
        # (`design :bass, L.inst.acid`: :acid, for the header; nil for a
        # patch block or a graph; sd-ux-fixes-1, the review's #24).
        # +idle+ is true when the track is not playing: the info is of
        # what it will play (Arrangement#idle_graph).
        InspectInfo = Data.define(:track, :tracks, :knobs, :nodes, :node, :code, :error, :loose, :hidden, :voices, :voice, :unfit, :document, :voice_knobs,
                                  :build_knobs, :instrument, :idle, :insert_knobs, :slots) do
          # (+insert_knobs+: { knob name => effect number } for the +loose+
          # knobs a track's effect insert reads, TRACK FX's, such as a
          # delay's feedback amount read through arithmetic)
          # (+slots+: where each control belongs, on every page and device: a
          # Slots::Table)
          def initialize(track:, tracks:, knobs:, nodes:, node:, code:, error:, loose: nil, hidden: {}.freeze, voices: [].freeze, voice: nil, unfit: 0, document: nil,
                         voice_knobs: {}.freeze, build_knobs: [].freeze, instrument: nil, idle: false, insert_knobs: {}.freeze, slots: Slots::EMPTY)
            super(track: track, tracks: tracks, knobs: knobs, nodes: nodes, node: node, code: code, error: error, loose: loose || knobs,
                  hidden: hidden, voices: voices, voice: voice, unfit: unfit, document: document, voice_knobs: voice_knobs, build_knobs: build_knobs,
                  instrument: instrument, idle: idle, insert_knobs: insert_knobs, slots: slots)
          end

          # The selected NodeInfo, or nil.
          def selected = node && nodes[node]

          # The rows shown (+plumbing+: the hidden nodes too) of the
          # shown voice, as indices into #nodes.
          def shown(plumbing: false)
            f = Inspect.filter
            nodes.each_index.select { |i|
              n = nodes[i]
              (plumbing || n.section != :plumbing) && (voice.nil? || n.voice.nil? || n.voice == voice) && (f.nil? || Inspect.row_matches?(n, f))
            }
          end

          # The shown rows of section +sec+ in their columns' order (Slots):
          # as a control surface pages through them, then those without a
          # column.
          def section_rows(sec, rows = shown)
            rows.select { |i| nodes[i].section == sec }.sort_by { |i| [nodes[i].columns.each_value.min || Slots::NO_COLUMN, i] }
          end

          # True when the nodes are in sections (data from Classify).
          def sections? = nodes.any?(&:section)
        end

        # Node classes never listed (plumbing: their settings are other
        # nodes' params).  Matched by class name so the list needs no
        # requires.
        SKIP = %w[
          MB::Sound::GraphNode::Constant MB::Sound::GraphNode::Knob MB::Sound::GraphNode::Knob::Reader
          MB::Sound::GraphNode::Tee MB::Sound::GraphNode::Tee::Branch MB::Sound::GraphNode::Multiplier
          MB::Sound::GraphNode::Mixer MB::Sound::GraphNode::ProcNode MB::Sound::GraphNode::BinaryOperation
          MB::Sound::GraphNode::NoteFrequency MB::Sound::GraphNode::QualityResonance MB::Sound::Notes::Frequency
          MB::Sound::Synth::Output MB::Sound::GraphNodeInput MB::Sound::Notes::NoteEnvelope::GmTime
          MB::Sound::GraphNode::MapNode MB::Sound::GraphNode::Strip
        ].freeze

        # Section rows listed at most (a big graph's tail is left out).
        MAX_NODES = 200

        # Plumbing rows (the p key's hidden nodes) listed at most.
        MAX_PLUMBING = 40

        class << self
          # True when row +n+ (a NodeInfo) has a setting +filter+ matches
          # (an entry's label, knob name, or voice; else the row's label with
          # a param's name: "highpass cutoff"), so the inspector shows it.
          def row_matches?(n, filter)
            return true if n.entries.any? { |e| Filter.match?(filter, label: e.label, name: e.name, voice: e.voice || n.voice) }

            n.params.values.each_key.any? { |pn| param_matches?(n, pn, filter) }
          end

          # True when +filter+ matches param +name+ of row +n+ (see #row_matches?).
          def param_matches?(n, name, filter)
            e = n.entries.find { |x| x.label.to_s == name.to_s || x.label.to_s.end_with?(" #{name}") }
            return true if e && Filter.match?(filter, label: e.label, name: e.name, voice: e.voice || n.voice)

            Filter.match?(filter, label: "#{n.label} #{name}", name: n.knob_of(name), voice: n.voice)
          end

          # What the inspector panes asked for: a Hash with +track:+ (a
          # player name or nil: the clip matrix's track, else the first)
          # and +node:+ (an index or nil: the first node with a preview),
          # set by the inspector pane's keys on the painter thread.
          attr_reader :target

          # (a keyboard's panel may follow the row picked:
          # Controls::ColumnFinder)
          def target=(t)
            @target = t
            s = Session.current
            s.controls.look_again if s.respond_to?(:controls) && !s.controls.devices.empty?
          rescue StandardError
            nil
          end
        end

        # Gathers InspectInfos, keeping what only changes when the graph
        # does (the node list and the code) per graph.
        class Gatherer
          def initialize
            @cache = {}
            @peaks = {} # (the last sounding note's peak per envelope group, by the group's first node)
          end

          # The InspectInfo for +session+'s track +target+ asks for (see
          # Inspect.target), or nil without a session.  Never raises: a
          # graph that can't be read (one changing as it is walked) keeps
          # the last info for that track with +error+ set.
          #
          # A track that is not playing shows what it will play
          # (Arrangement#idle_graph: its patch built, never played; +idle+
          # is true): the playing tracks come first in +tracks+, then the
          # set's others.  The knobs are those of the sound heard, whose graph
          # it shows (Session::Sounds).
          def call(session, target = Inspect.target) = session.respond_to?(:heard_view) ? session.heard_view { gather(session, target || {}) } : gather(session, target || {})

          def gather(session, target)
            graphs = session.respond_to?(:ui_graphs) ? session.ui_graphs : {}
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            tracks = Inspect.track_names(session, graphs)
            track = Inspect.pick_track(target[:track], tracks)
            return InspectInfo.new(track: nil, tracks: tracks, knobs: [].freeze, nodes: [].freeze, node: nil, code: nil, error: nil) unless track

            idle = !graphs.key?(track)
            graph = idle ? arr.idle_graph(track) : graphs[track]
            unless graph
              return InspectInfo.new(track: track, tracks: tracks, knobs: [].freeze, nodes: [].freeze, node: nil, code: nil, idle: true,
                                     error: "#{track.inspect} is not playing, and its patch did not build from its clip or a test note".freeze)
            end

            roots = Inspect.roots(graph)
            entry = @cache[track]
            unless entry && entry[:roots].length == roots.length && entry[:roots].zip(roots).all? { |a, b| a.equal?(b) }
              entry = @cache[track] = { roots: roots, **Inspect.shared_walk(roots) }
            end
            @cache.select! { |k, _| tracks.include?(k) }

            nodes = entry[:nodes]
            voices = entry[:voices]
            voice = voices.include?(target[:voice]) ? target[:voice] : voices.first
            sel = target[:node]
            sel = nil if sel && voice && (v = nodes[sel.clamp(0, [nodes.length - 1, 0].max)]&.voice) && v != voice
            sel = Inspect.default_node(nodes, voice, objects: entry[:objects]) if sel.nil?
            sel = sel.clamp(0, nodes.length - 1) if sel && !nodes.empty?
            sel = nil if nodes.empty?
            # (the selected node's snapshot again: its knob-driven values
            # and preview follow turns; the others keep their first one)
            if sel && (n = entry[:objects][sel])
              nodes = nodes.dup
              binds = binds_of(session, track, entry, sel, n)
              pk = build_bound(session, track, binds)
              nodes[sel] = nodes[sel].with(params: Inspect.snapshot(n, entry[:extras][sel], entry[:shown][sel]), live: live_of(entry[:groups][sel]), binds: binds,
                                           param_knobs: pk.empty? ? nodes[sel].param_knobs : nodes[sel].param_knobs.merge(pk).freeze,
                                           recipe_key: (entry[:recipe_keys] ||= {}).fetch(sel) { entry[:recipe_keys][sel] = ToneCycle.key_of(n) })
              nodes[sel] = nodes[sel].with(masked: Inspect.masked_of(nodes, sel, n, clip: clip_of(session, track), knobs: session.knobs))
              nodes.freeze
            end
            nodes = with_entries(session, track, entry, nodes)
            # (an insert's declared knobs no node reads, a reverb's decay read
            # while it built: after their effect, as loose insert knobs)
            unread = unread_insert_knobs(session, track, entry)
            knobs, loose, ins = unread.empty? ? [entry[:knobs], entry[:loose], entry[:insert_knobs]] :
                                  [(entry[:knobs] + unread.keys).freeze, (entry[:loose] + unread.keys).freeze, entry[:insert_knobs].merge(unread).freeze]
            info = InspectInfo.new(track: track, tracks: tracks, knobs: knobs, nodes: nodes, node: sel, code: entry[:code], error: nil,
                                   loose: loose, hidden: entry[:hidden], voices: voices, voice: voice, unfit: entry[:unfit], document: entry[:document],
                                   voice_knobs: entry[:voice_knobs], build_knobs: build_knobs_of(session, track, entry), instrument: instrument_of(session, track),
                                   idle: idle, insert_knobs: ins)
            with_slots(session, track, entry, info)
          rescue StandardError => e
            info = InspectInfo.new(track: track, tracks: tracks || [].freeze, knobs: entry&.[](:knobs) || [].freeze, nodes: entry&.[](:nodes) || [].freeze,
                                   node: nil, code: entry&.[](:code), error: "#{e.class}: #{e.message}".freeze)
            info
          end
          private :gather

          # { param => Bind } for node +index+ of the InspectInfo this
          # gatherer gave last for track +track+ (see #binds_of): a control
          # surface's DESIGN pages offer the same binds as the inspector.
          def node_binds(session, track, index)
            entry = @cache[track] or return {}
            n = entry[:objects][index] or return {}
            binds_of(session, track, entry, index, n)
          end

          # Every Entry of track +track+'s rows in sections, in the
          # inspector's order (live-params-1: the view a control surface's
          # pages and zoom levels draw from), or [] without the track.
          def entries(session, track)
            info = call(session, { track: track })
            return [].freeze unless info&.track == track

            info.nodes.flat_map(&:entries).freeze
          end

          # Track +track+'s clip (Arrangement), or nil.
          def clip_of(session, track)
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            arr&.tracks&.[](track)&.clip
          rescue StandardError
            nil
          end

          # +info+ (this Gatherer's last InspectInfo for its target) with the
          # selected envelope's playhead read again (Inspect.live_of: the
          # state the render thread left, no render lock), or +info+ itself
          # when the selected row has none or its graph is gone.  The
          # painter calls it every frame between the 4/s polls
          # (inspector-nav-1: the maintainer, 2026-11-02, "Envelope preview
          # play head sometimes just stops updating"; read 4 times a second,
          # eighth notes at 120 BPM are 4 a second too, so every poll saw
          # the same moment of the note: all idle, or the same spot of its
          # decay, the playhead frozen for seconds).
          def live_info(info)
            sel = info&.node or return info
            entry = @cache[info.track] or return info
            group = entry[:groups][sel]
            return info unless group&.first.respond_to?(:playhead_state)
            n = info.nodes[sel]
            return info unless n && entry[:nodes][sel]&.label == n.label
            live = live_of(group)
            return info if live == n.live
            nodes = info.nodes.dup
            nodes[sel] = n.with(live: live)
            info.with(nodes: nodes.freeze)
          end

          # The copies (synth lanes, unison copies) of +info+'s selected row
          # as nodes, from this Gatherer's cache, or nil (UI::WaveView's
          # watch list; ui-wave-perf-1).
          def group_of(info)
            sel = info&.node or return nil
            entry = @cache[info.track] or return nil
            return nil unless entry[:nodes][sel]&.label == info.nodes[sel]&.label
            entry[:groups][sel]
          end

          # The Synth playing +info+'s track whose lanes are the +lanes+
          # copies of a row (the first Synth with that many lanes, else the
          # first), kept with the cache entry, or nil (UI::WaveView's voice
          # output tap; ui-wave-perf-1).
          def synth_of(info, lanes)
            entry = @cache[info&.track] or return nil
            found = (entry[:synths] ||= entry[:roots].flat_map { |r| r.respond_to?(:graph) ? r.graph.grep(MB::Sound::Synth) : [] }.uniq.freeze)
            found.find { |sy| sy.lanes.length == lanes } || found.first
          rescue StandardError
            nil
          end

          # The copies of the voice's amp envelope for +info+'s selected
          # row (same voice), or nil.
          def amp_env_group(info)
            entry = @cache[info&.track] or return nil
            n = info.nodes[info.node] if info.node
            i = entry[:nodes].index { |m| m.what == 'amp env' && (n.nil? || m.voice.nil? || n.voice.nil? || m.voice == n.voice) }
            i && entry[:groups][i]
          end

          private

          # The build knobs of track +track+'s graph +entry+: the switches
          # its walk found (Tone#sync's enabled:), and the knobs the
          # Arrangement noted its patch read while building (BuildKnobs; the
          # init voice's sync, off, builds no synced tone and no reader, so
          # the walk alone missed it: the inspector took it for a plain knob,
          # and a held key's gesture was refused, "read when growl builds,
          # so it takes plain values"; ux-notes-1).
          def build_knobs_of(session, track, entry)
            found = entry[:build_knobs] || [].freeze
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            return found unless arr.respond_to?(:build_knobs_of)
            noted = arr.build_knobs_of(track)
            noted.all? { |k| found.include?(k) } ? found : (found | noted).freeze
          end

          # { knob name => effect number } for the knobs track +track+'s
          # effect insert declares (its library effects' params:
          # Arrangement::TrackKnobs.insert_names) that the Session has and
          # graph +entry+ doesn't read (settings read while it built: a
          # reverb's decay, a flanger's feedback; turning one rebuilds the
          # track), so they show and turn on TRACK FX (fx-knobs-2).
          def unread_insert_knobs(session, track, entry)
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            chain = arr&.tracks&.[](track)&.fx
            return {}.freeze if chain.nil? || chain.empty?
            hit = entry[:insert_names]
            links = hit && hit[0].equal?(chain) ? hit[1] : (entry[:insert_names] = [chain, Arrangement::TrackKnobs.insert_names(track, chain)])[1]
            read = entry[:knobs]
            have = session.knobs
            out = {}
            links.each_with_index do |link, i|
              next unless link
              link.names.each_value { |kn| out[kn] = i + 1 if !read.include?(kn) && have.key?(kn) }
            end
            out
          rescue StandardError
            {}.freeze
          end

          # The name of the library instrument track +track+ plays (a
          # Symbol), or nil.
          def instrument_of(session, track)
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            tr = arr&.tracks&.[](track) or return nil
            Arrangement::InstrumentPatch.entry_of(tr.patch)&.name
          rescue StandardError
            nil
          end

          # True while another sound waits for track +track+'s launch point: a
          # new patch, or one an undo or redo brings back (:restore).
          def waiting?(session, track) = session.queued(track).any? { |e| e.kind == :bg || e.kind == :restore }

          # +nodes+ (frozen NodeInfos of +entry+'s graph) with their
          # entries (see #entries_of), the knobs' values and the touched
          # marks read again.
          def with_entries(session, track, entry, nodes)
            list = entries_of(session, track, entry, nodes)
            touched = Inspect.touched(session)
            knobs = session.respond_to?(:knob_named)
            fresh = list.map { |e|
              k = knobs && e.name && session.knob_named(e.name)
              v = k ? k.value : e.value
              t = touched.include?(e.name)
              v == e.value && t == e.touched ? e : Inspect::Entries.shareable(e.with(value: v, touched: t))
            }
            by_row = fresh.group_by(&:row)
            nodes.each_with_index.map { |n, i| (l = by_row[i]) ? n.with(entries: l.freeze) : n }.freeze
          rescue ScriptError, StandardError
            # (the inspector keeps working without entries; the entries
            # sweep in inspect_entries_spec finds a track left without)
            nodes
          end

          # +info+ with its Slots::Table (kept with the graph's entries until
          # they, or which knobs the Session has, change) and each row's
          # columns.
          def with_slots(session, track, entry, info)
            return info unless session.respond_to?(:knob_generation) && entry[:entries]

            n = session.knob_generation
            hit = entry[:slots]
            unless hit && hit[0].equal?(entry[:entries]) && hit[1] == n && hit[2] == info.insert_knobs
              # (the graph playing keeps the places it has, and the other
              # one's knobs, made already, get theirs once it plays)
              waiting = !info.idle && waiting?(session, track)
              if !waiting || hit.nil?
                patch = session.arrangement.tracks[track]&.patch
                source = waiting ? nil : Arrangement::InstrumentPatch.entry_of(patch)
                instrument = source&.head_path&.to_s
                hit = [entry[:entries], n, info.insert_knobs, Slots.build(info, session, design_voices: entry[:design_voices], voice_settings: entry[:voice_settings], part_voices: entry[:part_voices],
                                                                                      params: source&.params&.keys || [], instrument: instrument, graph: entry[:roots][0].object_id, own: !waiting, cutoff: entry[:cutoff])]
                entry[:slots] = hit unless waiting
              end
            end
            table = hit[3]
            rows = (hit[4] ||= info.nodes.each_with_index.map { |x, i| x.section.nil? || x.section == :plumbing ? nil : row_columns(x, table, i) })
            info.with(slots: table, nodes: info.nodes.each_with_index.map { |x, i| rows[i] ? with_columns(x, *rows[i]) : x }.freeze)
          end

          # [section, { param => [page, column] }] of row +n+: the columns of
          # the params it shows, in the section whose page has them (the
          # pitch or mod envelope on ENV, row Table#second, is AMP's, beside
          # the amp envelope; another that shares one of its knobs stays where it
          # is), or nil without any.  +i+: the row's index.
          def row_columns(n, table, i)
            sec = i == table.second ? :amp : n.section
            # (all of a drum's settings are on SOURCE's pages, its filter's too)
            on = n.voice || n.part ? :source : sec
            at = {}
            n.params.values.each_key do |p|
              e = n.entries.find { |x| x.label.to_s == p.to_s || x.label.to_s.split.last == p.to_s }
              places = table.places(e&.name || n.knob_of(p))
              # (a knob on two envelopes: this one's column)
              mine = places.select { |s, _, _| s == on }
              at[p] = mine.length > 1 && mine.find { |_, _, c| (n.what == 'amp env') == (c > 4) } || mine.first || places.first
            end
            at.compact!
            return nil if at.empty?

            [sec, at.select { |_, (s, _, _)| s == on }.transform_values { |_, i, c| [Slots.number(i), c].freeze }.freeze]
          end

          # Row +n+ in section +sec+ with its +columns+ (#row_columns); one
          # moved there says whose its settings are ("pitch attack", beside
          # the amp envelope's "attack").
          def with_columns(n, sec, columns)
            return n.with(columns: columns) if sec == n.section

            word = n.what.delete_suffix(' env')
            n.with(section: sec, columns: columns, entries: n.entries.map { |e| e.with(label: "#{word} #{e.label.split.last}".freeze) }.freeze)
          end

          # The Entries of +entry+'s rows (UI::Inspect::Entry), kept per
          # graph and patch (a bind changes the patch before its rebuild
          # lands): each row's params as the inspector and DESIGN pages
          # offer them (knobs, then literals by their bind lines), the
          # literal choices and flags its call wrote (structural), and the
          # settings its DSL call left at their defaults
          # (LiteralBinding.dsl_defaults), labeled by Entries.labels.
          def entries_of(session, track, entry, nodes)
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            tr = arr&.tracks&.[](track)
            patch = tr&.patch
            hit = entry[:entries]
            return hit[1] if hit && hit[0].equal?(patch)

            lb = Arrangement::LiteralBinding
            bound = patch.respond_to?(:literal_bindings) ? patch.literal_bindings.to_h { |t, kn| [kn, t] } : {}
            all = tr&.patch? ? (entry[:all] ||= lb.nodes(entry[:roots])) : nil
            rows = []
            seen = {}
            nodes.each_with_index do |n, i|
              next unless n.section && SECTIONS.include?(n.section)

              obj = entry[:objects][i]
              binds = binds_of(session, track, entry, i, obj)
              # (the call that made the row's node, or the bundle's call for
              # a multi-output node's row: a compressor)
              call = (lb.call_of(obj) rescue nil)
              cnode = obj
              if call.nil? && obj.respond_to?(:outputs) && (out = (begin; obj.outputs.to_a.first; rescue NotImplementedError, StandardError; nil; end))
                call = (lb.call_of(out) rescue nil)
                cnode = out
              end
              written = (lb.literals(cnode).to_h rescue {})
              shown = n.params.values
              own = entry[:shown][i]&.owner
              # (a setting of a second node like the first, unless a signal of
              # its own moves it)
              twin = false
              param = nil
              add = ->(e) { rows << [n.section, n.label, n.voice, n.link, e.with(row: i, relevance: relevance_of(session, e, call, n.voice, twin, own, Settings.own(obj, param), twin && copied?(entry, i, e.name)))] }
              names = shown.keys | binds.keys
              # (a second node like the first gives its panel's knobs first)
              names = names.partition { |name| (k = n.knob_of(name)) && (k = session.knob_named(k)) && !Settings.inner?(k) }.flatten(1) if entry[:twins][i] && session.respond_to?(:knob_named)
              names.each do |name|
                param = name
                twin = entry[:twins][i] && !(shown[name] && shown[name].value.nil?)
                b = binds[name]
                kn = n.knob_of(name)
                # (a literal bound while building: the graph shows its number,
                # so the bound knob is found by the literal's target; another
                # literal whose bind would take the same name, a saw's phase
                # beside a bound sine's at the same value, is its own setting:
                # surface-friction-2, where binding a house bass's sine phase
                # took its saw phase off the pages)
                if !kn && b&.knob && (bt = bound[b.knob])
                  rt = entry[:targets]&.[]([i, name])
                  kn = b.knob if rt.nil? || (rt.key == bt.key && rt.slot == bt.slot)
                end
                if kn
                  next if seen[kn]

                  seen[kn] = true
                  t = bound[kn]
                  kind = t ? (written.key?(t.arg) ? :written : :default) : :declared
                  # (a member of an effect's list by its number: tap[1]/time)
                  label = t || name.to_s.include?('[') ? name : (pt = MB::Sound::Curve::Handles.point_of(kn)) ? [pt[1] + 1, (pt[2] unless pt[2] == :height)].compact.join(' ') : ((Session::Name[kn].leaf rescue nil) || kn)
                  add.(knob_entry(session, arr, kn, label, kind, shown[name]&.value))
                  next
                end
                next unless b

                v = shown[name]&.value
                t = entry[:targets]&.[]([i, name])
                key = seen[[t.key, t.slot]] if t
                next if key

                next if name == :rate && rate_live?(session, n)

                seen[[t.key, t.slot]] = true if t
                id = (t ? [t.key, t.slot] : [n.label, name]).freeze
                (entry[:entry_targets] ||= {})[id] = t if t
                if b.line
                  kind = written.key?(t&.arg || name) ? :written : :default
                  _, from = Param.value_range(name, t ? t.value : v, lb.kit_range(t), method: t&.call_name) rescue [nil, :guess]
                  add.(Entry.new(id: id, name: b.knob, label: name.to_s, kind: kind, state: t&.build? ? :rebuild : :bind, value: v,
                                 param: b.default && Inspect::Entries.param_for(name, b.default), range_from: from, relevance: 2, line: b.line))
                elsif v.is_a?(Integer) && lb.count?(name, v)
                  param, from = Inspect::Entries.count_param(name, v)
                  add.(Entry.new(id: id, name: nil, label: name.to_s, kind: :structural, state: :fixed, value: v, param: param, range_from: from,
                                 relevance: 3, reason: b.reason))
                else
                  ranged, from = (Param.value_range(name, v, method: call&.then { |c| c.written || c.name }) rescue [nil, :guess]) if v.is_a?(Numeric)
                  add.(Entry.new(id: id, name: nil, label: name.to_s, kind: written.key?(name) ? :written : :default, state: :fixed, value: v,
                                 param: ranged && Inspect::Entries.param_for(name, ranged), range_from: from || :guess, relevance: 2, reason: b.reason))
                end
              end
              next unless call && n.voice.nil? && tr&.patch?

              twin = entry[:twins][i]
              # (a number inside a rack or a library effect in `fx` is the
              # effect's, left out or written: #insert_bind)
              library = n.section == :track_fx && lb.library_insert?(tr, n.link)
              # (choices and flags the code wrote, and settings left at
              # their defaults: entries a later slice makes turnable live)
              taken = shown.keys | binds.keys | (entry[:shown][i]&.gone || [])
              # (one of a node's settings that is a knob and no param shown)
              chained = Settings.chained(obj)
              live = lambda do |name|
                k = Settings.cell(obj, name) || chained[name] or next false
                next true if seen[k.name]

                seen[k.name] = true
                add.(knob_entry(session, arr, k.name, name, :declared, k.value))
              end
              written.each do |name, v|
                next unless name.is_a?(Symbol) && !taken.include?(name) && !INTERNAL_SETTINGS.include?(name)
                next if live.(name)

                if v.is_a?(Symbol) || v.equal?(true) || v.equal?(false) || (v.is_a?(Integer) && lb.count?(name, v))
                  add.(structural_entry(n, name, v, :written, call))
                elsif lb.literal?(v) && !v.is_a?(Notes::NotePitch)
                  # (a number the code wrote that the row's node doesn't
                  # show: a compressor's threshold, kept by its outputs)
                  e = default_entry(track, entry, cnode, n, name, v, all, call, kind: :written, library: library)
                  next if seen[e.id]

                  seen[e.id] = true
                  add.(e)
                end
              end
              lb.dsl_defaults(call).each do |name, v|
                next if taken.include?(name) || written.key?(name) || call.kwargs.key?(name) || INTERNAL_SETTINGS.include?(name) || live.(name)

                if v.is_a?(Symbol) || v.equal?(true) || v.equal?(false) || (v.is_a?(Integer) && lb.count?(name, v))
                  add.(structural_entry(n, name, v, :default, call))
                  next
                end
                e = default_entry(track, entry, cnode, n, name, v, all, call, library: library)
                next if seen[e.id]

                seen[e.id] = true
                add.(e)
              end
            end
            list = unique_names(track, entry, Inspect::Entries.labels(rows))
            declared_any = list.any? { |e| e.kind == :declared && e.voice.nil? }
            list = list.map { |e| e.with(focus: Inspect::Entries.focus?(e, declared_any)) }
            # (a setting without a recorded call is named by its row's label:
            # two rows of one label number theirs, in the inspector's order)
            ids = Hash.new(0)
            list = list.map { |e|
              n = (ids[e.id] += 1)
              n == 1 ? e : e.with(id: [*e.id, n])
            }.map { |e| Inspect::Entries.shareable(e) }.freeze
            entry[:entries] = [patch, list]
            list
          end

          # True if row +n+ shows the rate of a voice's LFO as its tone's
          # frequency, a knob already: the `rate` the code gave
          # (`v.lfo(0.55)`) is the same number.
          def rate_live?(session, n)
            k = n.what == 'lfo' && n.knob_of(:frequency) or return false
            !session.knob_named(k)&.cell.nil?
          end

          # The Entry of a setting knob +kn+ turns.
          def knob_entry(session, arr, kn, label, kind, value)
            k = session.respond_to?(:knob_named) ? session.knob_named(kn) : nil
            Entry.new(id: [:knob, kn].freeze, name: kn, label: label.to_s, kind: kind, state: arr.respond_to?(:build_knob?) && arr.build_knob?(kn) ? :rebuild : :live,
                      value: k&.value || value, param: k&.spec&.param, range_from: :declared, relevance: 1)
          end

          # Entry +e+'s relevance: an inner number's by what it is
          # (Settings), a setting of an effect's row (built by +owner+) too,
          # others' by name (Entries.relevance).  +twin+: its row's node is
          # like one before it.
          # +own+: the Declaration of the node's own setting it is, or nil.
          # +copied+: that one has a level or an amount like this too.
          def relevance_of(session, e, call, voice, twin, owner, own, copied = false)
            k = e.name && session.respond_to?(:knob_named) ? session.knob_named(e.name) : nil
            # (its knob gone from the Session already, while an undo of the
            # sound that has it waits)
            return voice || twin ? Inspect::Entries::DETAIL : Settings.relevance_of(own.owner, own.member) if k.nil? && e.state == :live && own
            if k&.cell && Settings.inner?(k)
              return Inspect::Entries::DETAIL if voice || twin && (Settings.declared?(k) || copied)

              return Settings.relevance(k)
            end
            return Inspect::Entries::DETAIL if k.nil? && twin && e.state != :fixed

            r = Inspect::Entries.relevance(e.label, e.kind, call, voice)
            return r if owner.nil? || r == 3 || e.state == :fixed || !GraphNode::BuilderSection.declarations(owner).key?(e.label.to_sym)

            k ? r : Settings.relevance_of(owner, e.label.to_sym)
          end

          # True if knob +kn+, which joins row +i+ (a twin), is one the row it is
          # like has too: a level of the same name that the code gave the same
          # number (the other channel's mixer).
          def copied?(entry, i, kn)
            at = entry[:extras][i]&.find { |_, rd| rd.knob.name == kn }&.last&.knob&.cell or return false
            leaf = Session::Name[kn].leaf
            entry[:extras][entry[:twins][i]].any? { |_, rd| (c = rd.knob.cell) && c.defined == at.defined && Session::Name[rd.knob.name].leaf == leaf }
          end

          # DSL arguments that are plumbing, not settings (a filter call's
          # type and in-place switch): never entries (surface-entries-1's
          # question 3, option a).  And an envelope's `.legato(false)`, a
          # knob of its own.
          INTERNAL_SETTINGS = %i[filter_or_type in_place legato_legato].freeze

          # +list+ (Entries) with names unique: bind's rule names a literal
          # after its setting unless the graph reads that knob already, so
          # two unbound settings of one name (a lowpass's and a highpass's
          # quality) would make one knob; the later ones are named after
          # their call (`:"x/filter_quality"`, then `:"x/filter2_quality"`)
          # and their bind lines say so (as:).
          def unique_names(track, entry, list)
            taken = {}
            list.each { |e| taken[e.name] = true if e.name && e.line.nil? }
            lb = Arrangement::LiteralBinding
            list.map { |e|
              next e unless e.name && e.line
              next e.tap { taken[e.name] = true } unless taken[e.name]

              t = entry[:entry_targets]&.[](e.id) or next e
              k = 1
              name = nil
              loop do
                k += 1
                leaf = k == 2 ? :"#{t.call_name}_#{t.param}" : :"#{t.call_name}#{k - 1}_#{t.param}"
                name = Session::Name.param(track, leaf).to_sym
                break unless taken[name]
              end
              taken[name] = true
              e.with(name: name, line: lb.line(track, t, as: name).freeze)
            }
          end

          # A :structural Entry for choice, flag, or count +v+ of setting
          # +name+ on row +n+ (read while the patch builds: rebuild knobs
          # for them are a later slice).
          def structural_entry(n, name, v, kind, call)
            param, from = v.is_a?(Integer) ? Inspect::Entries.count_param(name, v) : [flag_param(name, v), v.is_a?(Symbol) ? :guess : :declared]
            Entry.new(id: [n.label, name].freeze, name: nil, label: name.to_s, kind: :structural, state: :fixed, value: v, param: param, range_from: from,
                      relevance: 3, reason: "#{name} is #{v.is_a?(Integer) ? 'a count' : 'a choice'} (#{v.inspect}) read while the patch builds; turning it is a later step".freeze)
          end

          # A two-way Param for flag +v+, else nil (a Symbol's other choices
          # aren't known).
          def flag_param(name, v)
            return nil unless v.equal?(true) || v.equal?(false)

            Internal.plain_copy(Param.new(name: name.to_sym, default: v, range: [false, true]))
          rescue StandardError
            nil
          end

          # A :default Entry for numeric default +v+ of setting +name+ on
          # row +n+ (node +obj+): bound while building (each turn rebuilds
          # the track, its state carried) through LiteralBinding's unwritten
          # slot, or :fixed with the reason it can't be.
          def default_entry(track, entry, obj, n, name, v, all, call, kind: :default, library: false)
            lb = Arrangement::LiteralBinding
            ranged, from = Param.value_range(name, v, method: call.written || call.name)
            param = Inspect::Entries.param_for(name, ranged)
            raise lb::LibraryEffect, INSERT_UNBOUND if library

            t = lb.target(entry[:roots], obj, name, all: all)
            (entry[:entry_targets] ||= {})[[t.key, t.slot].freeze] = t
            kname, qualified = lb.knob_name(track, t, entry[:roots], all: all)
            Entry.new(id: [t.key, t.slot].freeze, name: kname, label: name.to_s, kind: kind, state: t.build? ? :rebuild : :bind, value: Param.magnitude(v).to_f,
                      param: param, range_from: from, relevance: 2, line: lb.line(track, t, as: qualified ? kname : nil).freeze)
          rescue StandardError => e
            Entry.new(id: [n.label, name].freeze, name: nil, label: name.to_s, kind: kind, state: :fixed, value: (Param.magnitude(v).to_f rescue nil),
                      param: param, range_from: from || :guess, relevance: 2, reason: (e.is_a?(lb::Error) ? e.message : "#{e.class}: #{e.message}").dup.freeze)
          end

          # The Binds of node +n+ (index +sel+ of +entry+'s graph) of track
          # +track+ (kept per graph: literals change only when it is built
          # again): every param with a number and no knob.
          def binds_of(session, track, entry, sel, n)
            (entry[:binds] ||= {})[sel] ||= begin
              lb = Arrangement::LiteralBinding
              tr = session.respond_to?(:arrangement) ? session.arrangement.tracks[track] : nil
              all = tr&.patch? ? (entry[:all] ||= lb.nodes(entry[:roots])) : nil
              insert = entry[:nodes][sel]&.section == :track_fx
              # (the Session's knobs: one of a literal's name at another value is taken; LiteralBinding.knob_name)
              knobs = tr&.patch? && session.respond_to?(:knobs) ? lb.other_knobs(session, tr) : nil
              Inspect.snapshot(n, nil, entry[:shown][sel]).values.each_with_object({}) { |(name, v), h|
                next if v.label.is_a?(Symbol) || !v.value.is_a?(Numeric)
                h[name] =
                  if insert
                    insert_bind(session, track, entry, sel, n, name)
                  elsif !tr&.patch?
                    Bind.new(line: nil, knob: nil, reason: "#{track} plays a graph, not a patch: nothing to rebuild".freeze)
                  else
                    begin
                      t = lb.target(entry[:roots], n, name, all: all)
                      (entry[:targets] ||= {})[[sel, name]] = t
                      kname, qualified = lb.knob_name(track, t, entry[:roots], all: all, knobs: knobs)
                      default = (Internal.plain_copy(lb.knob_ranged(t)) rescue nil) # (InspectInfo is shareable)
                      Bind.new(line: lb.line(track, t, as: qualified ? kname : nil).freeze, knob: kname, reason: nil, default: default)
                    rescue StandardError => e
                      Bind.new(line: nil, knob: nil, reason: (e.is_a?(lb::Error) ? e.message : "#{e.class}: #{e.message}").dup.freeze)
                    end
                  end
              }.freeze
            end
          end

          # Why a literal of a library effect in a track's effect insert (a
          # TRACK FX row) can't be bound (read after "cutoff is "): its
          # declared params are what turns.
          INSERT_UNBOUND = "a library effect's own setting in the track's fx: read-only (its declared params turn)"

          # The Bind for literal param +name+ of node +n+ (row +sel+ of
          # gatherer cache +entry+), a node of track +track+'s effect insert
          # (Arrangement::Fx.insert_nodes): a literal in one of its blocks
          # binds like a patch's (fx-recipes-1: the line `bind :pad, lp4:
          # :cutoff`, the knob :"pad/fx/cutoff"; LiteralBinding.insert_bind),
          # so a control surface's first touch runs that line; a library
          # effect's setting is read-only (INSERT_UNBOUND).
          def insert_bind(session, track, entry, sel, n, name)
            lb = Arrangement::LiteralBinding
            begin
              line, knob, default = lb.insert_bind(session, track, entry[:roots], n, name, all: entry[:all] ||= lb.nodes(entry[:roots]),
                                                   link: entry[:nodes][sel]&.link)
              default = (Internal.plain_copy(default) rescue nil) # (InspectInfo is shareable)
              Bind.new(line: line.freeze, knob: knob, reason: nil, default: default)
            rescue lb::LibraryEffect
              Bind.new(line: nil, knob: nil, reason: INSERT_UNBOUND)
            rescue StandardError => e
              Bind.new(line: nil, knob: nil, reason: (e.is_a?(lb::Error) ? e.message : "#{e.class}: #{e.message}").dup.freeze)
            end
          end

          # { param => knob name } for the params of +binds+ (see #binds_of)
          # that track +track+'s patch already binds as build knobs
          # (editability-1: the patch is given the knob's value while it
          # builds, so the graph shows the number; the param turns its knob,
          # each turn a rebuild, instead of offering the bind again).
          def build_bound(session, track, binds)
            return {} if binds.empty?
            arr = session.respond_to?(:arrangement) ? session.arrangement : nil
            patch = arr&.tracks&.[](track)&.patch
            return {} unless patch.respond_to?(:literal_bindings)
            bound = patch.literal_bindings.filter_map { |t, kn| kn if t.build? }
            return {} if bound.empty?
            knobs = session.knobs
            binds.each_with_object({}) { |(name, b), h| h[name] = b.knob if b.knob && bound.include?(b.knob) && knobs.key?(b.knob) }
          end

          # The playhead of an envelope group's newest sounding note (see
          # Inspect.live_of), keeping the last note's peak after it ends.
          def live_of(group)
            return nil unless group&.first.respond_to?(:playhead_state)
            key = group.first.__id__
            live = Inspect.live_of(group)
            @peaks.shift while @peaks.length > 64
            if live
              @peaks[key] = live[:peak]
              live
            elsif (peak = @peaks[key])
              { stage: :idle, peak: peak }.freeze
            end
          end

        end

        module_function

        # The tracks the inspector can show in +session+: the playing ones
        # first (+graphs+, Session#ui_graphs), then the set's others, never
        # a monitored input's; then the buses and the master, whose effects it
        # shows as it does a track's sound.
        def track_names(session, graphs = session.respond_to?(:ui_graphs) ? session.ui_graphs : {})
          arr = session.respond_to?(:arrangement) ? session.arrangement : nil
          idle_names = arr ? arr.tracks.keys - graphs.keys : []
          chains, playing = graphs.keys.partition { |n| graphs[n].is_a?(Session::Master::ChainGraph) }
          ((playing + idle_names).reject { |n| Session::Name.monitored(n) } + chains).freeze
        end

        # The track the inspector shows of +tracks+ when +want+ (the
        # target's track) asked for one: +want+ while it is there, else
        # the clip matrix's selected track, else the first (a track
        # designed and then untracked leaves the target naming it).
        def pick_track(want, tracks)
          return want if want && tracks.include?(want)
          sel = Panes::Clips.selected&.first if defined?(Panes::Clips)
          return sel if sel && tracks.include?(sel)
          tracks.first
        end

        # The track the inspector shows in +session+ for +target+ (see
        # .target): the one Gatherer#call gathers, or nil without tracks.
        # The control surface's DESIGN follows it (surface-friction-3).
        def shown_track(session, target = Inspect.target)
          pick_track(target.is_a?(Hash) ? target[:track] : nil, track_names(session))
        end

        # The graphs a player's input renders: through Tees to the nodes
        # themselves, and from a multi-output node's outputs to the node
        # that has the recipe (a Synth's outputs to the Synth), without
        # duplicates.
        def roots(input)
          nodes = input.respond_to?(:nodes) ? input.nodes : [input]
          nodes.map { |n| root_of(n) }.uniq(&:object_id)
        end

        # +node+'s node with a recipe (see .roots).
        def root_of(node)
          n = GraphNode.climb_tee_tree(node)
          8.times do
            break if recipe?(n)
            owner = n.respond_to?(:sources) && n.sources.values.find { |s| GraphNode::Traversable.owner_edge?(n, s) }
            break unless owner
            n = GraphNode.climb_tee_tree(owner)
          end
          n
        end

        def recipe?(n) = (n.instance_variable_defined?(:@graph_recipe) && !n.instance_variable_get(:@graph_recipe).nil?) || !GraphNode::Recipe.bundle_of(n).nil?

        # The nodes +root+ reads, itself first: its #graph, or for a root
        # that isn't a GraphNode but has sources (a ChannelMixer: Pan,
        # Balance, Unison, the multi-output node holding the recipe) the
        # same walk from it (GraphNode.graph; before omnibus15 such roots
        # showed only themselves: tine_piano's inspector listed one node,
        # found by research-sound-design-nav).
        def nodes_of(root)
          return root.graph if root.respond_to?(:graph)
          return GraphNode.graph(root) if root.respond_to?(:sources)
          [root]
        end

        # The node list, knob names, and code of graph +roots+ (see
        # InspectInfo): { nodes:, objects:, groups:, extras:, knobs:, loose:,
        # hidden:, voices:, unfit:, code:, capped: }.
        #
        # The nodes are the sections' rows (Classify: SOURCE FILTER AMP MOD
        # FX, copies with the same settings merged, counted per voice and
        # channel), then the plumbing nodes that have params or a preview
        # (section :plumbing, +what+ the reason they're hidden; the p key
        # shows them), at most MAX_PLUMBING groups.  +objects+ holds each
        # row's first node, +groups+ its copies, +extras+ the knobs read
        # only through hidden arithmetic that join the row ([[param,
        # reader], ...]).
        def walk(roots)
          all = Arrangement::LiteralBinding.nodes(roots)
          insert = Arrangement::Fx.insert_nodes(roots, all: all)
          cls = Classify.call(roots, patch: insert.empty? ? nil : Arrangement::Fx.patch_roots(all).map { |n| root_of(n) }.uniq(&:__id__))
          knobs = []
          readers = {}
          cls.plumbing.each do |_, n|
            k = ValueSource.knob_of(n)
            next unless k&.name
            # (a node's own setting as a cell, every track's inner numbers
            # since live knobs M3b: its row shows it, not the panel's knobs)
            next if k.cell&.literal?
            knobs << k.name unless knobs.include?(k.name)
            readers[k.name] ||= n if n.is_a?(GraphNode::Knob::Reader)
          end
          # (switches read while the graph built: Tone#sync's enabled:)
          build_knobs = []
          cls.rows.each do |r|
            sw = r.nodes.first.respond_to?(:sync_switch) && GraphNode.climb_tee_tree(r.nodes.first.sync_switch)
            k = sw.is_a?(GraphNode::Knob::Reader) ? sw.knob : nil
            next unless k&.name
            knobs << k.name unless knobs.include?(k.name)
            build_knobs << k.name unless build_knobs.include?(k.name)
          end
          # (knobs a row reads that no row's shown params name: an
          # oscillator's pitch offset through note plumbing, an FM depth
          # inside its frequency; sound-design-2: the init voice's tune2 and
          # fm) join the first row reading them as knob params
          # (an insert's rows never take the place of the patch's)
          kept = cls.rows.first([cls.own, MAX_NODES].min)
          cut = cls.own - kept.length
          kept += cls.rows.drop(cls.own).first(MAX_NODES).map { |r| cut > 0 && r.twin ? r.with(twin: r.twin - cut) : r }
          # (a track's effect insert: knobs its hidden arithmetic reads
          # never join a row of the patch's, e.g. an effect document's
          # `input * drive` beside the patch's last row: they show after
          # their effect, as InspectInfo#insert_knobs; fx-knobs-2)
          own = kept.map { |r| insert.empty? || insert.key?(r.nodes.first) ? r.knobs : r.knobs.reject { |_, rd| insert.key?(rd) } }
          # (an effect's settings are its row's, and a number worked out from
          # a knob shows the knob: Settings)
          shown_of = Settings.shown(kept, cls.plumbing.map(&:last))
          own = own.each_with_index.map { |list, i|
            (Settings.worked_from(kept[i].nodes.first) + Settings.more_amounts(kept[i].nodes.first) + list).uniq { |_, rd| rd.knob.name }.reject { |_, rd| shown_of[i]&.hide&.key?(rd.knob.name) }
          }
          unseen = kept.each_with_index.map { |r, i| unshown_knobs(r.nodes.first, own[i]) }
          seen = kept.each_with_index.flat_map { |r, i| Inspect.knobs_read(r.nodes.first) - unseen[i] + own[i].map { |_, rd| rd.knob.name } }.uniq
          claimed = seen.to_h { |kn| [kn, true] }
          shown_of.each { |x| claimed.merge!(x.hide) if x }
          rows = kept.each_with_index.map { |r, i|
            n = r.nodes.first
            label = r.label
            pk = Inspect.param_knobs(n)
            pk = pk.reject { |_, kn| shown_of[i].hide.key?(kn) }.freeze if shown_of[i]
            pf = Inspect.param_feeds(n)
            extras = own[i]
            mine = unseen[i].reject { |kn| claimed[kn] }
            unless mine.empty?
              # (by the reader the row reads, not the graph's first of that
              # knob: bamboo_flute's blend has seven, one in its cutoff)
              extras = own[i] + mine.filter_map { |kn| readers[kn] && [Session::Name[kn].leaf, reader_in(n, kn) || readers[kn]] }
              mine.each { |kn| claimed[kn] = true }
            end
            snap = Inspect.snapshot(n, extras, shown_of[i])
            read = (Inspect.knobs_read(n) + extras.map { |_, rd| rd.knob.name } + (shown_of[i]&.cells&.values&.map(&:name) || [])).uniq.freeze
            label = Settings.label(n, shown_of[i], label)
            info = NodeInfo.new(key: 0, label: label, role: role_of(n, label), count: r.copies, params: snap, preview: preview?(n), knobs: read,
                                # (a node no section fits shows in MOD, marked: a row the
                                # sections view leaves out can't be reached by Up and Down,
                                # inspector-nav-1; the guard keeps Classify#unfit empty)
                                section: r.section == :other ? :mod : r.section, what: r.section == :other ? 'unsorted'.freeze : r.what, dest: r.dest, voice: r.voice, part: r.part, rank: r.rank, channels: r.channels, param_knobs: pk,
                                param_feeds: pf, bases: Bases.of(n, pk, pf), notes: Inspect.notes_of(n))
            # (a node inside an effect with nothing of its own to show: its
            # settings are the effect's.  Not an effect in `fx` whose written
            # numbers are all knobs now: the ones its call leaves out, a
            # delay's wet, are entries of this row alone; surface-columns-1)
            info = info.with(section: :plumbing, what: 'effect internals') if shown_of[i] && shown_of[i].cells.nil? && snap.values.empty? && !info.preview && !(insert.key?(n) && left_out?(n))
            [n, info, r.nodes, extras, shown_of[i], r.twin]
          }

          # (hidden nodes with settings, for the p key: grouped by settings)
          groups = {}
          cls.plumbing.each do |why, n|
            next if n.is_a?(Numeric) || !n.respond_to?(:param_info)
            next if SKIP.include?(n.class.name) # (knobs have rows of their own; arithmetic and note frequencies are other nodes' params)
            info = (n.param_info rescue {})
            if recipe?(n) # (the numbers its call was given: a synth's voices)
              lits = literal_params(n, info)
              info = info.merge(lits) unless lits.empty?
            end
            next if info.empty? && !preview?(n)
            sig = [why, n.class, info.map { |name, v| [name, v.value, v.label] }, preview?(n) ? (n.preview_data rescue nil) : nil]
            (groups[sig] ||= []) << n
          end
          capped = cls.rows.length > kept.length || groups.length > MAX_PLUMBING
          groups.first(MAX_PLUMBING).each do |sig, list|
            n = list.first
            label = label_of(n)
            info = NodeInfo.new(key: 0, label: label, role: role_of(n, label), count: list.length, params: Inspect.snapshot(n), preview: preview?(n),
                                knobs: Inspect.knobs_read(n).freeze, section: :plumbing, what: sig[0].dup.freeze)
            rows << [n, info, list.freeze, [].freeze]
          end

          # (a track's effect insert is its own section, after the patch's)
          unless insert.empty?
            # (a multi-output node's row, a limiter's, by its outputs: the
            # walk reaches the outputs, not the node; surface-entries-1)
            link_of = lambda do |n|
              next insert[n] if insert.key?(n)
              next nil unless n.respond_to?(:outputs)

              Settings.outputs_of(n).filter_map { |o| insert[o] }.min
            end
            rows = rows.each_with_index.map { |(n, info, list, ex, *more), i|
              l = info.section == :plumbing || i < cls.own - cut ? nil : link_of.(n) # (never the patch's own)
              [n, l ? info.with(section: :track_fx, link: l) : info, list, ex, *more]
            }
          end
          nodes = rows.each_with_index.map { |(_, info, _, _), i| info.with(key: i) }.freeze
          shown = {}
          nodes.each do |info|
            next if info.section == :plumbing
            info.params.values.each_value { |v| shown[v.label] = true if v.label.is_a?(Symbol) }
            info.param_knobs.each_value { |k| shown[k] = true }
          end
          voices = cls.rows.filter_map(&:voice).uniq.freeze

          # (a root that prints nothing itself, a preset's final Pan, prints as the
          # recorded bundle it is an output of; editability-1)
          code = roots.filter_map { |r| (r = r.respond_to?(:to_ruby) ? r : GraphNode::Recipe.bundle_of(r)) && r.respond_to?(:to_ruby) ? (r.to_ruby rescue nil) : nil }.uniq.join("\n").freeze
          {
            all: all, cutoff: cls.cutoff, nodes: nodes, objects: rows.map(&:first).freeze, groups: rows.map { |r| r[2] }.freeze, extras: rows.map { |r| r[3] }.freeze,
            shown: rows.map { |r| r[4] }.freeze, twins: rows.map { |r| r[5] }.freeze,
            knobs: knobs.freeze, loose: knobs.reject { |k| shown[k] }.freeze, hidden: cls.hidden, voices: voices, unfit: cls.unfit.length,
            insert_knobs: insert.empty? ? {}.freeze : knobs.filter_map { |k| [k, insert[readers[k]]] if !shown[k] && readers[k] && insert.key?(readers[k]) }.to_h.freeze,
            code: code.empty? ? nil : code, capped: capped, voice_knobs: cls.voice_knobs, build_knobs: build_knobs.freeze,
            # (a kit's voices as its design has them, playing or not: Slots)
            voice_settings: Classify.voice_settings(cls.plumbing.map(&:last) + cls.rows.flat_map(&:nodes)),
            part_voices: Classify.part_voices(cls.plumbing.map(&:last) + cls.rows.flat_map(&:nodes)),
            design_voices: (cls.plumbing.map(&:last) + cls.rows.flat_map(&:nodes)).filter_map { |n| n.design_voices if n.respond_to?(:design_voices) }.flatten.uniq.then { |v| v.empty? ? nil : v.freeze },
            document: (Arrangement::LiteralBinding.document(roots) rescue nil)&.name&.then { |n| "#{n}".freeze }, # (a new String: a name from document text carries GraphIO::FileGuard's mark)
          }
        end

        # .walk of +roots+, or the one another gatherer made of the same graph
        # within the last WALK_KEPT seconds: `design :x` reads the track, then
        # its screen does, and a control surface's DESIGN (50 ms each for
        # jungle_keys).  Held weakly, by the graph and by the gatherers that
        # show it.
        def shared_walk(roots)
          return walk(roots) if roots.empty?

          WALK_LOCK.synchronize {
            now = MB::U.clock_now
            count = GraphNode.structure_changes
            hit = WALKS[roots.first]
            next refreshed(hit.result) if hit && now - hit.at < WALK_KEPT && hit.count == count && hit.roots.length == roots.length && hit.roots.zip(roots).all? { |a, b| a.equal?(b) }

            result = walk(roots)
            WALKS[roots.first] = result[:kept] = Walk.new(roots, now, count, result)
            result
          }
        end

        # Walk +walked+ with its rows' values read again: a knob may have
        # turned since.
        def refreshed(walked)
          nodes = walked[:nodes].each_with_index.map { |info, i| info.with(params: Inspect.snapshot(walked[:objects][i], walked[:extras][i], walked[:shown][i])) }
          walked.merge(nodes: nodes.freeze)
        end

        WALK_KEPT = 1.0
        WALK_LOCK = Mutex.new
        WALKS = ObjectSpace::WeakMap.new # { a graph's first root => Walk }
        Walk = Struct.new(:roots, :at, :count, :result)
        private_constant :WALK_KEPT, :WALK_LOCK, :WALKS, :Walk

        # Params the sound panes leave out while a node feeds them (note
        # plumbing: a voice's gate, frequency, phase, ...).
        NOTE_PARAMS = %i[gate trigger velocity choke frequency phase reset release_at timeline_jumps timeline_phase].freeze

        # The knobs +node+ reads (knobs_read, depth 3) that neither its
        # shown params (a knob's own label, a param_knobs entry outside
        # NOTE_PARAMS) nor +extras+ ([[param, reader], ...]) show.
        def unshown_knobs(node, extras, pk = param_knobs(node))
          read = knobs_read(node)
          return [] if read.empty?
          info = (node.respond_to?(:param_info) ? node.param_info : {}) rescue {}
          seen = extras.map { |_, rd| rd.knob.name }
          info.each { |name, v| seen << v.label if v.label.is_a?(Symbol) }
          pk.each { |name, kn| seen << kn unless NOTE_PARAMS.include?(name) }
          read - seen
        end

        # The row the inspector opens on in +nodes+ (of drum voice +voice+,
        # or every row): the first filter whose params read a knob, else the
        # first filter (the maintainer: designing a sound starts at its
        # filter; not an envelope in FILTER), else the first SOURCE row, else the
        # first shown row; nil without rows.
        #
        # A kit's voice (+voice+ given and the row is that voice's) opens on
        # its body instead (sound-design-2; sound-design-nav-1's question 2):
        # its resonator (a `ping` or `resonate` row; +objects+ are the rows'
        # nodes), else its first SOURCE row (an oscillator, noise, or ROM
        # sample), so a 909 kick opens on its ping, not its click's highpass.
        def default_node(nodes, voice = nil, objects: nil)
          mine = nodes.each_index.select { |i| nodes[i].section != :plumbing && (voice.nil? || nodes[i].voice.nil? || nodes[i].voice == voice) }
          if voice
            own = mine.select { |i| nodes[i].voice == voice }
            body = ->(i) { objects ? objects[i].is_a?(GraphNode::Resonator) : %w[ping resonate].include?(nodes[i].label) }
            found = own.find(&body) || own.find { |i| nodes[i].section == :source }
            # (a body the kit's voices share, a row of no voice: the 808's
            # metal bank under its hats and cymbal)
            shared = mine.select { |i| nodes[i].voice.nil? }
            found ||= objects && upstream_body(own, shared, nodes, objects, body)
            return found if found
          end
          filters = mine.select { |i| nodes[i].section == :filter && nodes[i].what.nil? }
          filters.find { |i| !nodes[i].knobs.empty? } || filters.first || mine.find { |i| nodes[i].section == :filter } ||
            mine.find { |i| nodes[i].section == :source } || mine.first || (nodes.empty? ? nil : 0)
        end

        # The first of rows +among+ upstream of rows +own+ (through main
        # inputs; +objects+ are the rows' nodes) that +body+ accepts or that
        # is in SOURCE, or nil.
        def upstream_body(own, among, nodes, objects, body)
          row = {}
          objects.each_with_index { |o, i| row[o.__id__] ||= i }
          seen = {}
          queue = own.map { |i| objects[i] }
          steps = 0
          until queue.empty? || (steps += 1) > 400
            n = queue.shift
            next if seen[n.__id__]
            seen[n.__id__] = true
            i = row[n.__id__]
            return i if i && among.include?(i) && (body.(i) || nodes[i].section == :source)
            next unless n.respond_to?(:sources)
            n.sources.each do |name, src|
              next if src.is_a?(Numeric) || (n.respond_to?(:port_role) && n.port_role(name) != :main)
              queue << GraphNode.climb_tee_tree(src)
            end
          end
          nil
        end

        # The knob each param of +node+ reads through arithmetic (`cut *
        # lfo`, `2 ** env * cut`), when it reads exactly one at the
        # nearest depth that reads any: { param => knob name } (params
        # given a knob directly name it in their ParamValue#label instead).
        # So a modulation depth knob further in (`cut * 2 ** v.lfo(...,
        # depth: lfo_depth)`, dnb_reese since reese-params-1) leaves the
        # cutoff its knob.
        # { param => [knob names] } of +node+'s params that two or more
        # knobs set through arithmetic (see NodeInfo#param_feeds).
        def param_feeds(node)
          return {}.freeze unless node.respond_to?(:params)
          (node.params rescue {}).each_with_object({}) { |(name, src), h|
            next if src.is_a?(Numeric)
            s = GraphNode.climb_tee_tree(src)
            next if s.is_a?(GraphNode::Knob::Reader) || s.is_a?(GraphNode::Knob)
            found = knobs_in(s, 12, arithmetic: true, shapers: true).uniq
            h[name] = found.freeze if found.length > 1
          }.freeze
        end

        def param_knobs(node)
          return {}.freeze unless node.respond_to?(:params)
          (node.params rescue {}).each_with_object({}) { |(name, src), h|
            next if src.is_a?(Numeric)
            s = GraphNode.climb_tee_tree(src)
            next if s.is_a?(GraphNode::Knob::Reader) || s.is_a?(GraphNode::Knob)
            # (a declared parameter a map node chain drives, `decay + accent
            # * amt` in a container: its knob is the chain's base, the cell
            # at the bottom; the cables' amounts join the row as its other
            # knobs; live knobs M3b, every track's chains are cells)
            if (k = chain_base_knob(s))
              h[name] = (Settings.amounts(node, name, s).first || k).name
              next
            end
            found = knobs_in(s, 3, arithmetic: true, nearest: true)
            h[name] = found.first if found.length == 1
          }.freeze
        end

        # The cell at the bottom of map node chain +s+'s bases (a
        # container's knob for the parameter it drives), or nil.
        def chain_base_knob(s)
          return nil unless s.is_a?(GraphNode::MapNode)
          b = s
          16.times do
            break unless b.is_a?(GraphNode::MapNode)
            b = GraphNode.climb_tee_tree(b.base)
          end
          k = b.is_a?(GraphNode::Knob::Reader) ? b.knob : b
          k.is_a?(GraphNode::Knob) && k.cell&.literal? ? k : nil
        end

        # Where the newest sounding note of an envelope +group+ (the copies
        # of one envelope: synth lanes) is, as a frozen Hash for
        # Plot::Panels::EnvelopeView (+:stage+ :segment or :sustain,
        # +:segment+, +:position+ seconds into it, +:peak+, +:at+ the
        # monotonic clock when read, for painters to move it on), or nil
        # when none sounds.  Reads each envelope's state as the render
        # thread left it (Envelope#playhead_state), never the render lock.
        def live_of(group)
          best = nil
          group.each do |e|
            stage, seg, pos, since, peak, rate = e.playhead_state
            next unless stage == :segment || stage == :sustain
            best = [since, stage, seg, pos / rate, peak, since.to_f / rate] if best.nil? || since < best[0]
          end
          return nil unless best
          { stage: best[1], segment: best[2], position: best[3], peak: best[4], note: best[5], at: Process.clock_gettime(Process::CLOCK_MONOTONIC) }.freeze
        end

        # The amp envelope's release (seconds) under which another
        # envelope's longer release can't be heard: the amp ends the note
        # first (acid's 8 ms; its filter envelope's release, 20 ms, turned
        # to 0.88 s, moved the mix by -27.5 dB).
        MASKING_RELEASE = 0.05

        # { param => reason } for row +sel+ of +nodes+ (NodeInfos; +obj+ the
        # row's node) whose turns this voice and +clip+ can't make heard
        # (inspector-nav-1; the maintainer, 2026-11-02: "Pressing left/right
        # on env release seems to have no effect though the numbers
        # change"; the audibility guard in inspect_audible_spec.rb renders
        # each turn):
        #
        # - an envelope's release, other than the amp envelope's, while the
        #   voice's amp envelope releases in MASKING_RELEASE or less;
        # - the time of a glide that only legato notes take, when +clip+ has
        #   none (acid's glide on his `legato(0.5)` eighths: -220 dB).
        def masked_of(nodes, sel, obj, clip: nil, knobs: {})
          n = nodes[sel]
          out = {}
          value = lambda do |row, name|
            kn = row.knob_of(name)
            v = kn && knobs[kn] ? knobs[kn].value : row.params.values[name]&.value
            v.is_a?(Numeric) ? v.to_f : nil
          end
          if n.params.values.key?(:release) && n.what.to_s.end_with?(' env') && n.what != 'amp env'
            amp = nodes.find { |m| m.what == 'amp env' && (m.voice.nil? || n.voice.nil? || m.voice == n.voice) }
            a = amp && value.(amp, :release)
            r = value.(n, :release)
            # (one that starts below where it is falls first, so its tail moves
            # the next note: Notes::Strikes)
            # (or a wave waits for it to be silent, where the voice's volume
            # doesn't say it is one: Notes#volume_envelopes)
            falls = obj.is_a?(Notes::NoteEnvelope) && (obj.strike_depth > 0 || obj.notes.volume_envelopes.include?(obj))
            if a && r && a <= MASKING_RELEASE && !falls
              out[:release] = "heard only within the amp env's #{Panes.fmt(a * 1000)} ms release (it ends the note first)".freeze
            end
          end
          if obj.is_a?(Notes::Glide) && obj.jump >= 1 && n.params.values.key?(:time) && clip && !legato_notes?(clip, joined: joined_by_knob?(n, knobs))
            out[:time] = glide_unheard(n).freeze
          end
          meet_unheard(n, obj, clip, knobs).each { |name, why| out[name] ||= why.freeze }
          # (a random start is the draw alone: Tone#initial_state)
          if obj.is_a?(Tone) && obj.random_phase? && n.params.values.key?(:phase)
            out[:phase] = 'each note starts at a random phase, whatever this says'
          end
          # (an accent's cable, `accent * (a - d) + d` in acid_env: live
          # knobs M3 made its amount a cell)
          if clip && !accented_notes?(clip)
            n.params.values.each_key do |name|
              # (and since live knobs M3b a sum's levels on the accent and
              # the accent sweep: `acc * 0.36 + sweep * 0.112 + 0.55`)
              out[name] = 'moves only accented notes; the clip has none'.freeze if %w[accent accent_sweep].include?((c = Session::Name.cable_of(name)) && Session::Name.word(Session::Name.cut(c).last))
            end
          end
          out.freeze
        end

        # { :legato or :retrigger => why +clip+ doesn't make it heard } of part
        # +obj+ (Notes::MeetSettings), row +n+: no note is legato; none is
        # struck while the last still sounds; or a wave would start over where
        # its volume isn't at zero.
        def meet_unheard(n, obj, clip, knobs)
          return {} unless clip && obj.is_a?(Notes::MeetSettings)
          names = %i[legato retrigger].select { |x| n.params.values.key?(x) }
          return {} if names.empty?

          out = {}
          track = (k = n.knob_of(names[0])) && Session::Name.split(k)[0]
          joined = joined_by_knob?(n, knobs, names[0])
          out[:legato] = "no note of the clip is joined to the last#{" (`turn :\"#{track}/legato\", 1` joins them)" if track}" if names.include?(:legato) && !legato_notes?(clip, joined: joined)
          if obj.is_a?(Notes::Glide)
            still = (v = (g = n.knob_of(:time)) && knobs[g] ? knobs[g].value : n.params.values[:time]&.value).is_a?(Numeric) && v.zero?
            names.each { |x| out[x] = 'its time is 0: every note jumps' } if still
            return out
          end
          return out unless names.include?(:retrigger)

          volumes = obj.is_a?(Notes::NoteEnvelope) ? [obj] : obj.own_trigger&.notes&.volume_envelopes || []
          if volumes.any? && !struck_sounding?(clip, volumes.map { |e| e.release_seconds }.max)
            out[:retrigger] = 'every note here comes to silence, where it starts anew anyway'
          elsif obj.is_a?(Notes::KeyedTone) && volumes.any? { |e| e.strike_depth < 1 }
            out[:retrigger] = "heard where its volume starts from zero (the amp env's retrigger at 1): elsewhere the wave runs on, or it would click"
          end
          out
        end

        # True if a note of +clip+ starts within +release+ seconds of the last
        # one's end; true when that can't be told.
        def struck_sounding?(clip, release)
          return true if legato_notes?(clip) || !clip.respond_to?(:events) || !clip.events.is_a?(Array)
          notes = clip.events.select(&:length).sort_by(&:start)
          return false if notes.empty?
          gaps = notes.each_with_index.filter_map { |e, i|
            at = (notes[i + 1] || (clip.looping? ? notes[0].with(start: clip.length + notes[0].start) : nil))&.start
            at && at - e.start - e.sounds
          }
          gaps.any? { |g| Sequence.current_transport.seconds_of(g).to_f <= release }
        rescue StandardError
          true
        end

        # Why glide row +n+ isn't heard, with the lines that make it so.
        def glide_unheard(n)
          k = n.knob_of(:time)
          return 'glides only into legato notes (joined to the last, or slid to), and the clip has none' unless k
          track = Session::Name.split(k)[0]
          every = n.knob_of(:retrigger)
          "glides only into legato notes, and the clip has none (`turn :\"#{track}/legato\", 1` joins them#{"; `turn :\"#{every}\", 0`: every note glides" if every})"
        end

        # True if the legato knob of glide row +n+'s track joins its notes.
        def joined_by_knob?(n, knobs, name = :time)
          k = n.knob_of(name) or return false
          v = knobs[Session::Name.legato(Session::Name.split(k)[0])]&.value
          v.is_a?(Numeric) && v >= 1
        end

        # True if +clip+ has a note at or above the accent velocity
        # (Notes::ACCENT_THRESHOLD) or marked accented; true when that
        # can't be told.
        def accented_notes?(clip)
          events = clip.respond_to?(:events) ? clip.events : nil
          return true unless events.is_a?(Array)
          events.any? { |e|
            (e.respond_to?(:accent) && e.accent) ||
              (e.respond_to?(:velocity) && e.velocity.is_a?(Numeric) && e.velocity >= Notes::ACCENT_THRESHOLD)
          }
        rescue StandardError
          true
        end

        # True if +clip+ (a Sequence::Clip or anything with #events and
        # #length) has slid notes or notes that touch or overlap the next as
        # they sound (a looping clip's last into its first), all of them held
        # whole with +joined+; true when that can't be told.
        def legato_notes?(clip, joined: false)
          events = clip.respond_to?(:events) ? clip.events : nil
          return true unless events.is_a?(Array)
          notes = events.select { |e| e.respond_to?(:start) && e.respond_to?(:length) && e.length }.sort_by(&:start)
          return false if notes.empty?
          return true if notes.any? { |e| e.respond_to?(:slid) && e.slid }
          len = clip.respond_to?(:length) ? clip.length : nil
          notes.each_with_index.any? { |e, i|
            nxt = notes[i + 1]
            at = nxt ? nxt.start : len && len + notes.first.start
            at && e.start + (joined || !e.respond_to?(:sounds) ? e.length : e.sounds) >= at
          }
        rescue StandardError
          true
        end

        # True if Plot::Panels draws a preview for +node+'s class.
        def preview?(node)
          node.class.ancestors.any? { |a| a.name && Plot::Panels.registered.include?(a.name) }
        end

        # +node+'s frozen Traversable::Params (#param_snapshot; nodes with a
        # parameter API of their own that lack it get one from
        # #param_info).
        #
        # The numbers the node's recorded call was given that #param_info
        # doesn't list (a filter's `resonance: 0.25` kept as a Float) are
        # added as params (detail "literal"), so the inspector shows them
        # and can bind them (Arrangement::LiteralBinding).
        #
        # +extras+ ([[param, knob reader], ...]: knobs read only through
        # hidden arithmetic that join this node's row, Classify) are added
        # as knob params (detail "knob"), after the node's own.
        #
        # +shown+: what the row leaves to an effect's row, or shows of an
        # effect's (Settings::Shown), or nil.
        def snapshot(node, extras = nil, shown = nil)
          snap =
            if node.respond_to?(:param_snapshot) then node.param_snapshot
            else GraphNode::Traversable::Params.new(node_class: node.class, name: nil, values: node.respond_to?(:param_info) ? node.param_info : {}.freeze, preview: nil)
            end
          lits = literal_params(node, snap.values)
          snap = snap.with(values: snap.values.merge(lits).freeze) unless lits.empty?
          # (noise's frequency and phase as plain numbers set nothing you
          # hear: dead ends the review's #22 found offered as knobs)
          if node.is_a?(Tone) && node.noise_only?
            dead = %i[frequency phase].select { |k| (v = snap.values[k]) && v.detail.nil? && v.value.is_a?(Numeric) }
            snap = snap.with(values: snap.values.except(*dead).freeze) unless dead.empty?
          end
          return Settings.apply(node, snap, shown) if extras.nil? || extras.empty?
          more = extras.each_with_object({}) { |(name, rd), h|
            key = snap.values.key?(name) ? rd.knob.name : name
            h[key] = GraphNode::Traversable.describe_param(rd).with(detail: KNOB)
          }
          Settings.apply(node, snap.with(values: snap.values.merge(more).freeze), shown)
        end

        # The detail of a knob param joined to a row (see .snapshot).
        KNOB = 'knob'.freeze

        # True if +node+'s recorded call leaves a number at its default
        # (Gatherer#entries_of offers those).
        def left_out?(node)
          lb = Arrangement::LiteralBinding
          c = lb.call_of(node) or return false
          lb.dsl_defaults(c).any? { |name, v| lb.literal?(v) && !(v.is_a?(Integer) && lb.count?(name, v)) && !c.kwargs.key?(name) && !Gatherer::INTERNAL_SETTINGS.include?(name) }
        rescue StandardError
          false
        end

        # The literal arguments of +node+'s recorded call missing from
        # +values+ (see .snapshot), as { name => ParamValue }.
        def literal_params(node, values)
          lb = Arrangement::LiteralBinding
          found = lb.literals(node)
          found.each_with_object({}) { |(name, v), h|
            next unless name.is_a?(Symbol) && !values.key?(name) && lb.literal?(v)
            num, unit =
              case v
              when Pitch then [v.frequency.to_f, 'Hz']
              when Length::Seconds then [Length.seconds(v).to_f, 's']
              when Length::Samples then [v.value, 'samples']
              else [v.is_a?(Integer) ? v : v.to_f, nil]
              end
            h[name] = GraphNode::Traversable::ParamValue.new(value: num, type: :control, unit: Internal.plain_copy(unit), range: nil, label: nil, detail: LITERAL)
          }
        rescue StandardError
          {}
        end

        # The detail of a literal param (see .literal_params).
        LITERAL = 'literal'.freeze

        # The knob names +node+'s params read: directly, or through a few
        # nodes of arithmetic (`lp4(knob(:cut) * lfo)` reads :cut).
        def knobs_read(node, depth: 3)
          out = []
          return out unless node.respond_to?(:params)
          node.params.each_value do |src|
            next if src.is_a?(Numeric)
            knobs_in(src, depth - 1).each { |k| out << k unless out.include?(k) }
          end
          out
        end

        # The reader of knob +name+ among those knobs_read finds for +node+,
        # or nil.
        def reader_in(node, name, depth: 3)
          node.params.each_value do |src|
            next if src.is_a?(Numeric)
            knobs_in(src, depth - 1) { |kn, rd| return rd if kn == name && rd.is_a?(GraphNode::Knob::Reader) }
          end
          nil
        end

        # The knob names +src+ is or reads through +depth+ nodes (only
        # through Multipliers, Mixers, BinaryOperations, and ProcNodes with
        # +arithmetic+: a
        # glide reading a knob for its time doesn't make the frequency it
        # moves that knob's).  With +nearest+, only the knobs of the
        # nearest depth that has any.  A block gets each name and the node
        # that reads it, the first of each.
        #
        # With +shapers+, arithmetic reads through clips and other Shapers
        # too (a cutoff `(2 ** (env * fenv) * cutoff).clip(20, 18000)`:
        # NodeInfo#param_feeds).
        def knobs_in(src, depth, arithmetic: false, nearest: false, shapers: false)
          out = []
          seen = {}.compare_by_identity # (arithmetic shares nodes: each once)
          frontier = [src]
          (depth + 1).times do
            break if nearest && !out.empty?
            nxt = []
            frontier.each do |s|
              s = Settings.unwrap(s)
              next if seen[s]
              seen[s] = true
              k = ValueSource.knob_of(s)
              if k
                if k.name && !out.include?(k.name)
                  out << k.name
                  yield k.name, s if block_given?
                end
                next
              end
              next if arithmetic && !(s.is_a?(GraphNode::Multiplier) || s.is_a?(GraphNode::Mixer) || s.is_a?(GraphNode::BinaryOperation) || s.is_a?(GraphNode::ProcNode) || s.is_a?(GraphNode::MapNode) ||
                                      (shapers && s.is_a?(GraphNode::Shaper)))
              nxt.concat(s.sources.values.reject { |v| v.is_a?(Numeric) }) if s.respond_to?(:sources)
            end
            frontier = nxt
            break if frontier.empty?
          end
          out
        end

        # Labels for nodes built inside blocks without recipes of their
        # own (synth lanes), by class name.
        CLASS_LABELS = {
          'FourPole' => 'lp4', 'DiodeLadder' => 'diode', 'NoteEnvelope' => 'env', 'Envelope' => 'env', 'Unison' => 'unison',
          'Reverb' => 'reverb', 'Chorus' => 'chorus', 'Dynamics' => 'dynamics', 'Limiter' => 'limit', 'Formant' => 'formant', 'FilterBank' => 'filter_bank',
          'SampleWrapper' => 'filter', 'Decimator' => 'decimate', 'ModalResonator' => 'resonate', 'Resonator' => 'ping',
        }.freeze

        # Roles by class (the first of a node's ancestors listed here), for
        # the inspector's node rows: what a node is for, in the words of
        # the DSL rather than its class (maintainer, 2026-10-28: "it
        # shouldn't mention SampleWrapper").
        ROLES = {
          'MB::Sound::Tone' => 'osc', 'MB::Sound::GraphNode::Wavetable' => 'osc',
          'MB::Sound::GraphNode::SamplerVoice' => 'osc', 'MB::Sound::GraphNode::Grains' => 'osc',
          'MB::Sound::Filter::SampleWrapper' => 'filter', 'MB::Sound::GraphNode::FourPole' => 'filter',
          'MB::Sound::GraphNode::Formant' => 'filter', 'MB::Sound::GraphNode::FilterBank' => 'filter', 'MB::Sound::GraphNode::FilterBank::Router' => 'filter',
          'MB::Sound::GraphNode::Resonator' => 'filter',
          'MB::Sound::Envelope' => 'env',
          'MB::Sound::GraphNode::Shaper' => 'shaper', 'MB::Sound::GraphNode::Decimator' => 'lofi',
          'MB::Sound::GraphNode::Reverb' => 'fx', 'MB::Sound::GraphNode::Chorus' => 'fx', 'MB::Sound::GraphNode::FeedbackLoop' => 'fx',
          'MB::Sound::GraphNode::Dynamics' => 'dynamics',
          'MB::Sound::Synth' => 'voices',
          'MB::Sound::GraphNode::ChannelMixer' => 'mix', 'MB::Sound::GraphNode::ChannelMixer::Output' => 'mix', 'MB::Sound::GraphNode::Mixer' => 'mix', 'MB::Sound::GraphNode::Strip' => 'mix', 'MB::Sound::GraphNode::Multiplier' => 'mix',
          'MB::Sound::GraphNode::Knob' => 'control', 'MB::Sound::GraphNode::Knob::Reader' => 'control', 'MB::Sound::GraphNode::Constant' => 'control',
          'MB::Sound::Notes::Node' => 'control', 'MB::Sound::GraphNode::Drift' => 'mod', 'MB::Sound::GraphNode::Dust' => 'mod',
        }.freeze

        # Labels of filter-shaped nodes that are effects (a delay line in a
        # SampleWrapper).
        FX_LABELS = %w[delay multitap].freeze

        # What made +node+: its node name, else what its preview says it is
        # (a filter's type, a shaper's mode), else its recipe's method name
        # (lp4, softclip), a tone's wave, or CLASS_LABELS, else its class's
        # short name in snake_case (FadeIn: fade_in), never the class name
        # itself.
        # A node's notes (Meta::Carrier#note) for display, or none.
        def notes_of(node)
          node.respond_to?(:meta) && node.meta.is_a?(Meta::Value) ? node.meta.notes : [].freeze
        end

        def label_of(node)
          return Internal.plain_copy(node.graph_node_name.to_s) if node.respond_to?(:named?) && node.named?
          d = node.respond_to?(:preview_data) ? (node.preview_data rescue nil) : nil
          return d[:filter_type].to_s.freeze if d.is_a?(Hash) && d[:filter_type]
          return d[:mode].to_s.freeze if d.is_a?(Hash) && d[:mode]
          rec = node.instance_variable_defined?(:@graph_recipe) ? node.instance_variable_get(:@graph_recipe) : nil
          name = rec.respond_to?(:call) && rec.call.respond_to?(:name) ? rec.call.name : nil
          name ||= node.wave_type if node.respond_to?(:wave_type)
          short = node.class.name.to_s.split('::').last.to_s
          (name || CLASS_LABELS[short] || snake(short)).to_s.freeze
        end

        # What +node+ (labeled +label+) is for (see ROLES), or nil.
        def role_of(node, label = nil)
          return 'fx' if FX_LABELS.include?(label)
          node.class.ancestors.each do |a|
            r = a.name && ROLES[a.name]
            return r.freeze if r
          end
          nil
        end

        # "FadeIn" -> "fade_in".
        def snake(name)
          name.gsub(/([a-z\d])([A-Z])/, '\\1_\\2').downcase
        end
      end
    end
  end
end

require_relative 'inspect/bases'
require_relative 'inspect/classify'
require_relative 'inspect/entries'
require_relative 'inspect/filter'
require_relative 'inspect/settings'
require_relative 'inspect/slots'
