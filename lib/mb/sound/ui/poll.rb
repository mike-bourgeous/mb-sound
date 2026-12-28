module MB
  module Sound
    module UI
      # Gathers Slow data on the painter thread a few times a second, from
      # Session APIs that never take the render lock: the arrangement's
      # tracks, scenes, and armed tracks (its own mutex), the journal's
      # queued changes (its own mutex; reading it folds the render
      # thread's notes), the form (its own lock), and the knobs (the knob
      # lock).  Session#players, #strip_info, and #clock are avoided (render
      # lock); players and their states come from the per-buffer Snapshot.
      class Poll
        # Session +s+'s level for player name +name+ in dB (a Float), or nil
        # at unity or with no level set (Session::Faders; read without the
        # render lock).
        def self.level_db(s, name)
          k = s.fader(name) or return nil
          g = k.value.to_f
          return nil if g == 1
          g > 0 ? (20 * Math.log10(g)).round(1) : -Float::INFINITY
        end

        # Session +s+'s automation level for player name +name+ in dB (a
        # Float; what scenes and sections set, times the level), or nil at
        # unity or with none set (Session::Faders#auto_fader).
        def self.auto_db(s, name)
          k = s.auto_fader(name) or return nil
          g = k.value.to_f
          return nil if g == 1
          g > 0 ? (20 * Math.log10(g)).round(1) : -Float::INFINITY
        end

        # Track +name+'s strip pan (-1..1), or nil at the center or when
        # none was set (Session::Faders#pan).
        def self.pan_of(s, name)
          k = s.pan_fader(name) or return nil
          v = k.value.to_f
          v == 0 ? nil : v
        end

        # Queued changes kept.
        QUEUED = 8

        # Landed changes kept (the log pane).
        LANDED = 40

        # MIDI events kept (the MIDI pane; a tall one on bin/midi's chart
        # screens shows about 35).
        MIDI_EVENTS = 64

        # Columns of a clip's one-line pattern.
        PATTERN = 32

        # Note names by pitch class (the MIDI pane).
        NOTE_NAMES = %w[C C# D D# E F F# G G# A A# B].freeze

        # Journal kinds that change what a track plays (the clip matrix).
        LANE_KINDS = [:bg, :resume, :restore, :swap, :stop, :capture, :forget].freeze

        # Events kept per clip for the detail pane (ClipInfo#events).
        CLIP_EVENTS = 512

        def initialize(session)
          @session = session
          # Queued changes and recordings, kept from the journal's new
          # entries (reading all of #changes grows with the session)
          @open = {}
          @landed = []
          @clip_cache = {}.compare_by_identity
          @midi_seen = nil
          @midi_events = []
          @midi_params = LogParams.new
          @live_names = {} # (input name => [checked at, source text]: #source_text)
          # The clip matrix: journal entries per subject that change what
          # it plays ({ subject => { seq => Entry } }; the newest landed
          # one and the queued ones are kept), and queued scene launches
          @lanes = {}
          @scene_launches = {}
          @lock = Mutex.new
          @inspector = nil # (the inspector's Inspect::Gatherer, made when a pane first needs it)
          @render_walk = nil # (#render_source: the inspected graph's Synth and nodes)
          @keys_text = nil # (#keys_text)
          @subscription = session.journal.subscribe { |e| note(e) }
          session.journal.changes.each { |e| note(e, seen: false) }
        end

        # Which keyboards `design` moved and where (Arrangement::Keys), kept
        # while they stay.
        def keys_text(arr)
          lent = arr.lent_keys
          return nil if lent.empty?
          @keys_text = [lent, arr.keys_status.join(' ').freeze] unless @keys_text && @keys_text[0].equal?(lent)
          @keys_text[1]
        end

        # Stops following the journal.
        def close
          @session.journal.unsubscribe(@subscription) if @subscription
          @subscription = nil
        end

        # A new Slow, and the knobs to read per buffer ([name, knob] pairs)
        # for Feed#knob_refs=.  +needs+ is what the visible panes need
        # (Feed#needs): :inspect gathers the inspector's InspectInfo, :render
        # the inspected track's PatchRender::Source.
        #
        # The knobs are those of the sounds heard (Session::Sounds), what a
        # screen's keys turn.
        def call(needs = nil) = @session.heard_view { gather(needs) }

        def gather(needs)
          s = @session
          arr = s.arrangement
          armed = arr.armed.keys.freeze
          tracks = arr.tracks.map { |name, tr|
            TrackInfo.new(name: name, q: (tr.q || arr.quant).inspect.freeze, clip: (tr.patch? ? (tr.clip ? arr.name_of(tr.clip) : 'no clip') : 'graph').freeze, armed: armed.include?(name), trigger: tr.trigger || false, level: Poll.level_db(s, name),
                          instrument: tr.patch? ? Arrangement::InstrumentPatch.entry_of(tr.patch) : nil, pan: Poll.pan_of(s, name),
                          auto: Poll.auto_db(s, name))
          }.freeze

          s.journal.fold # new entries reach #note
          changes = @lock.synchronize { @open.values }
          pos = s.transport.position
          queued = changes.select { |e| e.status == :queued }.last(QUEUED).map { |e|
            QueuedInfo.new(seq: e.seq, kind: e.kind == :line ? e.data[:word] : e.kind, subject: e.subject, lands: e.lands.to_s.freeze, pos: e.lands&.pos, source: e.source)
          }.freeze
          recording = changes.select { |e| e.kind == :rec && e.status != :failed && e.status != :cancelled }.filter_map { |e|
            ends = e.data[:ends]
            next if ends.nil? || ends.pos.nil? || ends.pos <= pos
            RecordingInfo.new(name: e.subject, ends: ends.to_s.freeze, pos: ends.pos, queued: e.status == :queued)
          }.freeze

          knobs = s.knobs
          landed = @lock.synchronize { @landed.dup.freeze }
          slow = Slow.new(
            tracks: tracks,
            scenes: arr.scenes.keys.freeze,
            scene: arr.current_scene,
            queued: queued,
            recording: recording,
            armed: armed,
            keys: keys_text(arr),
            keys_to: arr.record_names.freeze,
            form: form_info(arr.playback),
            # (the panel's: not the tracks' inner numbers, cells, which the
            # knobs pane leaves to `knobs :name, :all`; live knobs M3b)
            knob_specs: knobs.select { |_, k| Session::Knobs.panel_knob?(k) }.transform_values(&:spec).freeze,
            inner_knobs: knobs.filter_map { |n, k| n unless Session::Knobs.panel_knob?(k) }.to_set.freeze,
            buses: bus_infos(s),
            routes: (s.routes.freeze rescue {}.freeze),
            landed: landed,
            clips: clip_infos(arr),
            midi: midi_info(s, knobs),
            matrix: matrix_info(arr),
            racks: rack_infos(s),
            clocks: clock_infos(s),
            stopped: (s.stopped.keys.freeze rescue [].freeze),
            build_knobs: arr.respond_to?(:build_knob_names) ? arr.build_knob_names : [].freeze,
            knob_users: knob_users(s, arr),
            inspector: (info = needs&.include?(:inspect) ? (@inspector ||= Inspect::Gatherer.new).call(s) : nil),
            render_source: needs&.include?(:render) ? render_source(s, arr, info) : nil,
            cue_heard: (s.cue_heard? rescue false),
            editor: needs&.include?(:edit) ? editor_info(s, arr) : nil
          )
          # (live wave displays: the node the preview shows, watched by the
          # render thread's tap; off by default, ui-wave-perf-1; the last one
          # let go once it is off or no preview pane shows it)
          if WaveView.live? && info && needs.include?(:preview)
            WaveView.watch_for(s, @inspector, info)
          elsif WaveView.target && s.ui_feed && WaveView.feed.equal?(s.ui_feed)
            WaveView.clear(s.ui_feed)
          end
          [slow, knobs.to_a.freeze]
        end

        private :gather

        # The clip editor's track and the clip it plays next (an
        # EditorInfo): the editor's target (Panes::ClipEditor.target), else
        # the clip matrix's cursor track, else the first track with a clip.
        def editor_info(_s, arr)
          name = Panes::ClipEditor.target || Panes::Clips.selected&.first ||
                 arr.tracks.find { |_, tr| tr.patch? && clip_like?(tr.clip) }&.first
          return EditorInfo.new(track: nil, error: 'no track to edit (ui.edit :bass, or o on a clip matrix cell)') unless name
          tr = arr.tracks[name]
          return EditorInfo.new(track: name, error: "no track #{name.inspect}") unless tr
          return EditorInfo.new(track: name, error: "#{name.inspect} plays a graph, not clips") unless tr.patch?
          clip = tr.clip
          return EditorInfo.new(track: name, error: "#{name.inspect} has no clip yet") unless clip.is_a?(Sequence::Clip) || clip.is_a?(Sequence::Kit)
          EditorInfo.new(track: name, clip: clip, name: arr.name_of(clip).to_s.freeze)
        rescue StandardError => e
          warn_once(e)
          nil
        end

        # { player name => [knob names] }: the knobs each player's graph
        # reads (Session#knob_readers, the same frozen Hash while nothing
        # joined) with the build knobs each track's patch read
        # (Arrangement::BuildKnobs), for the knobs pane's track filter.
        def knob_users(s, arr)
          readers = s.respond_to?(:knob_readers) ? s.knob_readers : {}.freeze
          names = arr.respond_to?(:build_knob_names) ? arr.build_knob_names : []
          return readers if names.empty?
          # (build_knobs_of: its own lock only, never the render lock)
          users = readers.dup
          arr.tracks.each_key do |t|
            built = arr.build_knobs_of(t)
            users[t] = ((users[t] || []) | built).freeze unless built.empty?
          end
          users.freeze
        end

        # +slow+ with the inspector's info for the current Inspect.target
        # (a key picked another row or track: its info now, not at the
        # next 4/s poll; inspector-nav-1), or nil when the target's track
        # changed (the render source too: a whole #call then).
        def inspect_again(slow, needs = nil)
          info = slow&.inspector
          return slow unless info && @inspector
          fresh = @inspector.call(@session)
          return nil unless fresh.track == info.track
          slow.with(inspector: fresh)
        end

        # +slow+ with the selected envelope's playhead read again
        # (Inspect::Gatherer#live_info), or +slow+ itself.
        def live_again(slow)
          info = slow&.inspector
          return slow unless info && @inspector
          fresh = @inspector.live_info(info)
          fresh.equal?(info) ? slow : slow.with(inspector: fresh)
        end

        private

        # The inspected track's PatchRender::Source (the RENDER pane): the
        # Synth in its graph (whose voice block builds the preview's copy),
        # the live graph's nodes (a copy sharing one is refused), the
        # track's clip (for its first note), and the session's tempo,
        # meter, key, and tuning, or nil when nothing is inspected.  The
        # graph walk is kept per graph (by its roots' identity).
        def render_source(s, arr, info)
          name = info&.track or return nil
          roots = Inspect.roots(s.ui_graphs[name])
          walk = @render_walk
          unless walk && walk[:name] == name && walk[:roots].length == roots.length && walk[:roots].zip(roots).all? { |a, b| a.equal?(b) }
            nodes = roots.flat_map { |r| [r, *(r.respond_to?(:graph) ? r.graph(include_tees: true) : [])] }.uniq(&:__id__)
            synth = nodes.find { |n| n.is_a?(Synth) }
            # (a kit that can be copied plays in the pane too: a fitted
            # kick; hand-tune-1)
            synth ||= nodes.find { |n| n.is_a?(Drums::Kit) && n.copier }&.then { |k| PatchRender::KitCopy.new(k) }
            live = nodes.each_with_object({}) { |n, h| h[n.__id__] = true }
            if synth.is_a?(Synth)
              synth.voice_list.each { |v| v.graph&.each { |n| live[n.__id__] = true } }
            end
            walk = @render_walk = { name: name, roots: roots, synth: synth, live: live.freeze }
          end
          tr = arr.tracks[name]
          t = s.transport
          note = walk[:synth] ? nil : "#{name} has no synth voice to copy (the preview plays one voice of a synth: synth(midi) { |v| ... })"
          PatchRender::Source.new(track: name, synth: walk[:synth], clip: tr&.clip, bpm: t.bpm, bar_length: t.bar_length, key: t.key,
                                  tuning: s.tuning, channels: s.instance_variable_get(:@channels) || 2, note: note&.freeze,
                                  words: "#{name} #{info.code}".freeze, live: walk[:live], frames: (walk[:frames] ||= -> { s.frames_rendered }),
                                  thread: (walk[:thread] ||= -> { s.render_thread }), drive_mode: s.container?(name)&.drive_mode || s.drive_mode,
                                  echo_dry: s.container?(name)&.echo_dry || s.echo_dry, cells: !!s.container?(name)&.inner,
                                  wired: wired_knobs(s, name, info.knobs))
        rescue StandardError => e
          warn_once(e)
          nil
        end

        # PatchRender::Source#wired for track +name+, whose code
        # reads the knobs +read+ (names), or nil.
        def wired_knobs(s, name, read)
          own = "#{name}/"
          found = s.knobs.filter_map { |n, k| [n, k.heard] if (n.start_with?(own) || read.include?(n)) && (!k.cables.empty? || k.following) }
          found.to_h.freeze unless found.empty?
        end

        # The clocks (Session#clocks: its own mutex; positions read without
        # the render lock, extrapolated past the last rendered cell).
        def clock_infos(s) = UI.clock_infos(s)

        # The buses (Session#bus_info: its own mutex).
        def bus_infos(s)
          routes = (s.routes rescue {})
          s.bus_info.map { |name, desc|
            to = desc[/\(to (\S+?)[,)]/, 1]&.to_sym || :master
            sends = routes.select { |_, r| Session::Buses::SEND_KEYWORDS.any? { |kw| (r[kw] || {}).key?(name) } }.keys.freeze
            sources = routes.select { |_, r| r[:to] == name }.keys.freeze
            BusInfo.new(name: name, to: to, description: desc.sub(/ \(to .*\z/, '').freeze, asleep: desc.include?(', asleep'), muted: desc.include?(', muted'),
                        sends: sends, sources: sources)
          }.freeze
        rescue StandardError
          [].freeze
        end

        # The clips the set uses (tracks' clips and scenes' values), each
        # with a one-line pattern (cached: clips are immutable).
        def clip_infos(arr)
          used = Hash.new { |h, k| h[k] = [] }.compare_by_identity
          arr.tracks.each { |name, tr| used[tr.clip] << name if tr.respond_to?(:clip) && clip_like?(tr.clip) }
          arr.scenes.each_value do |sc|
            (sc.values || {}).each_value { |v| used[v] << sc.name if clip_like?(v) }
          end
          used.map { |clip, where|
            info = (@clip_cache[clip] ||= clip_info(arr, clip))
            info.with(used: where.uniq.freeze)
          }.sort_by { |c| [c.name.to_s, c.kind.to_s] }.freeze
        rescue StandardError
          [].freeze
        end

        def clip_like?(v) = v.respond_to?(:events) && v.respond_to?(:length) && !v.is_a?(Symbol)

        def clip_info(arr, clip)
          kit = clip.respond_to?(:rows)
          len = kit ? (clip.rows.each_value.map { |c| c.length.to_r }.max || 0r) : clip.length.to_r
          bar = (@session.transport.bar_length rescue 1r).to_r
          events = kit ? clip.rows.each_value.flat_map(&:events) : ((clip.send(:first_cycle_events) rescue clip.events))
          cells = Array.new(PATTERN, ' ')
          if len > 0
            Array(events).each do |e|
              a = (e.start.to_r / len * PATTERN).floor
              b = ((e.start.to_r + e.length.to_r) / len * PATTERN).ceil
              next unless a >= 0 && a < PATTERN
              (a + 1...[b, PATTERN].min).each { |i| cells[i] = '─' if cells[i] == ' ' }
              cells[a] = '█'
            end
          end
          notes = note_infos(clip)
          values = notes.filter_map(&:note)
          ruby = begin
            clip.respond_to?(:to_ruby) ? clip.to_ruby.freeze : nil
          rescue StandardError
            nil
          end
          ClipInfo.new(name: arr.name_of(clip).freeze, kind: clip.class.name.split('::').last.downcase.to_sym,
                       bars: bar > 0 ? (len / bar) : len, pattern: cells.join.freeze, used: [].freeze,
                       key: (clip.respond_to?(:named?) && clip.named? ? clip.name.to_s.freeze : nil),
                       loop: clip.respond_to?(:looping?) ? clip.looping? : clip.rows.each_value.any?(&:looping?),
                       length: len, events: notes, ruby: ruby, range: values.empty? ? nil : (values.min..values.max),
                       history: history_of(arr, clip))
        end

        # A tweak version's lineage for ClipInfo#history (empty for other
        # clips).
        def history_of(arr, clip)
          root, ops = arr.respond_to?(:tweak_history) ? arr.tweak_history(clip) : nil
          return [].freeze unless ops
          [root.to_s, *ops].map(&:freeze).freeze
        end

        # A clip's (or kit's) first cycle as frozen NoteInfos (see
        # ClipInfo), at most CLIP_EVENTS.
        def note_infos(clip)
          rows = clip.respond_to?(:rows) ? clip.rows : { nil => clip }
          out = []
          rows.each do |row, c|
            evs = (c.send(:first_cycle_events) rescue c.events)
            Array(evs).each do |e|
              v = e.value
              note = v.is_a?(Integer) ? v : (v.respond_to?(:number) ? v.number.round : (v.is_a?(Numeric) ? v.round : nil))
              marks = []
              marks << :accent if e.accented
              marks << :slide if e.slid
              marks << :flam if e.flam
              marks << :fill if e.fill_mark
              marks << :pitch if e.pitch
              out << NoteInfo.new(start: e.start.to_r, length: e.length.to_r, note: note, velocity: e.velocity.to_f, row: row, marks: marks.freeze)
              break if out.length >= CLIP_EVENTS
            end
          end
          out.sort_by! { |n| [n.start, n.note || 0] }
          out.freeze
        rescue StandardError
          [].freeze
        end

        # The clip matrix (see MatrixInfo): each track's slots, the slot
        # playing (from the journal: the newest landed change that changed
        # what it plays, and the clip the Arrangement launched with it),
        # and launches waiting; each scene's cells.
        def matrix_info(arr)
          tracks = arr.tracks
          return nil if tracks.empty?

          lanes = @lock.synchronize { @lanes.transform_values(&:values) }
          scene_launches = @lock.synchronize { @scene_launches.values }
          all = arr.all_slots
          lane_infos = tracks.map { |name, tr|
            slots = all[name] || []
            index = ->(clip) { clip && slots.index { |c| c.equal?(clip) } }
            entries = (lanes[name] || []).sort_by(&:seq)
            landed = entries.select(&:landed?).last
            state = :stopped
            playing = nil
            if landed && ![:stop, :forget].include?(landed.kind)
              state = :playing
              clip = arr.launch_clip(landed.seq)
              clip = tr.clip if clip.nil? || landed.kind == :capture || landed.kind == :restore
              playing = index.(clip)
            end
            queued = entries.select(&:queued?).map { |e|
              kind = [:stop, :forget].include?(e.kind) ? :stop : :launch
              LaunchInfo.new(seq: e.seq, kind: kind, slot: kind == :stop ? nil : index.(arr.launch_clip(e.seq)), lands: e.lands.to_s.freeze, pos: e.lands&.pos)
            }.freeze
            infos = slots.each_with_index.map { |c, i|
              info = (@clip_cache[c] ||= clip_info(arr, c))
              info.key ? info : info.with(key: "#{name}##{i}".freeze)
            }.freeze
            LaneInfo.new(name: name, q: (tr.q || arr.quant).inspect.freeze, state: state, playing: playing, queued: queued, slots: infos)
          }.freeze

          scene_infos = arr.scenes.map { |sname, sc|
            values = sc.values || {}
            cells = tracks.keys.to_h { |t|
              v = values.key?(t) ? values[t] : arr.unnamed_value(sc, tracks[t])
              cell = case v
                     when :keep, :on, true then :keep
                     when :off, :cut, :stop, false, nil then :stop
                     else (all[t] || []).index { |c| c.equal?(v) } || :keep
                     end
              [t, cell]
            }.freeze
            q = scene_launches.select { |e| e.subject == sname && e.queued? }.max_by(&:seq)
            SceneInfo.new(name: sname, cells: cells, current: arr.current_scene == sname,
                          queued: q && LaunchInfo.new(seq: q.seq, kind: :scene, slot: nil, lands: q.lands.to_s.freeze, pos: q.lands&.pos))
          }.freeze
          MatrixInfo.new(tracks: lane_infos, scenes: scene_infos)
        rescue StandardError => e
          warn_once(e)
          nil
        end

        # The rack instances (Session::Racks#rack_info; its own mutex).
        def rack_infos(s)
          return [].freeze unless s.respond_to?(:racks)
          s.racks.rack_info.values.flatten.freeze
        rescue StandardError => e
          warn_once(e)
          [].freeze
        end

        # Warns about a poll failure once per message (the panes go on with
        # what they have).
        def warn_once(e)
          @warned ||= {}
          key = "#{e.class}: #{e.message}"
          return if @warned[key]
          @warned[key] = true
          warn "UI poll: #{key} (#{e.backtrace&.first})"
        end

        # Recent MIDI from the Session's log (its own lock), read from where
        # the last poll stopped: events as text, the last value of each
        # controller (from the Session's MIDI::Chart), and the knobs mapped
        # to controllers.  Each event is [stamp, source, kind, text,
        # seconds, channel]: the timeline position, where it came from
        # (#source_text), :on, :off, :cc, :bend, :pressure, or :other, the
        # event with its note name and number (C4 = 60), velocity, and
        # channel (counted from 1), "D2 38 v64 ch1" (ux-friction-6: the
        # maintainer wanted to see which note numbers his synth and
        # jack-keyboard send), and the Session time it landed at as text
        # ("12.34", seconds; midi-charts-1: the MIDI pane shows it while the
        # timeline stands, where every stamp is the same), and its channel
        # (1..16, nil for system messages; midi-charts-2: the pane's
        # channel: option).  Controllers are named (MIDI::ControlNames:
        # "cc 74 Brightness = 90 ch1").  Realtime
        # messages (clock, active sensing: 0xF8 and up) are left out, as
        # bin/midi's charts left them out: a clock would push everything
        # else out of the list.
        def midi_info(s, knobs)
          n = s.midi_log_length
          @midi_seen = [n - MIDI_EVENTS, 0].max if @midi_seen.nil? || @midi_seen > n
          if n > @midi_seen
            sources = s.midi_log_sources(@midi_seen)
            frames = s.midi_log_frames(@midi_seen)
            rate = s.sample_rate.to_f
            s.midi_log(@midi_seen).each_with_index do |(name, _epoch, pos, bytes), i|
              stamp = (Session::Stamp.at(pos, s.transport).to_s rescue '')
              f = frames[i]
              src = source_text(s, name, sources[i])
              # (RPN, NRPN, and 14-bit pairs as one row each: LogParams)
              @midi_params.row(bytes, f, rate) do |kind, text, channel, frame|
                secs = frame && rate > 0 ? format('%.2f', frame / rate) : ''
                @midi_events << [stamp.freeze, src, kind, text.freeze, secs.freeze, channel].freeze
              end
            end
            @midi_params.finish(s.frame, rate) do |kind, text, channel, frame|
              @midi_events << [''.freeze, ''.freeze, kind, text.freeze, format('%.2f', frame / rate).freeze, channel].freeze
            end
            @midi_events.shift while @midi_events.length > MIDI_EVENTS
            @midi_seen = n
          end
          mapped = knobs.filter_map { |name, k| [name, k.spec.cc] if k.spec.cc }.freeze
          MidiInfo.new(events: @midi_events.dup.freeze, ccs: s.midi_chart.ccs.freeze, mapped: mapped)
        rescue StandardError
          nil
        end

        # MIDI message +bytes+ (Integers) as the MIDI pane shows it: [kind,
        # text], kind :on, :off, :cc, :bend, :pressure, or :other, the text
        # with the note's name and number (C4 = 60), velocity, and channel
        # (counted from 1), "D2 38 v64 ch1"; nil for nothing and for
        # realtime messages (0xF8 and up: clock, active sensing).
        # bin/midi's chart scripts print their plain lines with it.
        def self.midi_text(bytes)
          st, d1, d2 = bytes
          return nil if st.nil? || st >= 0xF8
          ch = " ch#{(st & 15) + 1}"
          case st & 0xF0
          when 0x90 then d2.to_i > 0 ? [:on, "#{Poll.note_text(d1)} v#{d2}#{ch}"] : [:off, "#{Poll.note_text(d1)} off#{ch}"]
          when 0x80 then [:off, "#{Poll.note_text(d1)} off#{ch}"]
          when 0xB0 then [:cc, "#{d1.is_a?(Integer) && d1 < 128 ? MIDI::ControlNames.label(d1) : "cc #{d1}"} = #{d2}#{ch}"]
          when 0xE0 then [:bend, "bend #{((d2.to_i << 7 | d1.to_i) - 8192)}#{ch}"]
          when 0xD0 then [:pressure, "pressure #{d1}#{ch}"]
          when 0xA0 then [:pressure, "#{Poll.note_text(d1)} pressure #{d2}#{ch}"]
          when 0xC0 then [:other, "program #{d1.to_i + 1}#{ch}"]
          else [:other, bytes.map { |b| format('%02X', b) }.join(' ')]
          end
        end

        # A decoded parameter Event (+type+ :param; MIDI::ParamDecoder) as
        # the MIDI pane and bin/midi's plain lines show it: [:param, text],
        # "nrpn 151 (1:23) = 8192 ch1", "rpn 0 (0:0) Bend Range = 1536 (12.00) ch1",
        # "cc 1+33 Mod Wheel = 8197 ch1", with " (msb only)", " (lsb
        # only)", or " step" for values that weren't a whole pair: the
        # parameter's text from MIDI::EventFormat.param_text (the one place
        # it is made; bin/midi/midi_events.rb's lines and the :midi_events
        # pane show the same text in their rows), then the channel.
        def self.param_text(event)
          e = event.is_a?(MIDI::EventFormat::StepBurst) ? event.event : event
          [:param, "#{MIDI::EventFormat.param_text(event)} ch#{e.channel + 1}"]
        end

        # Turns the Session's MIDI log rows into the MIDI pane's rows, with
        # RPNs, NRPNs, and 14-bit controller pairs as one row each: a
        # MIDI::ParamDecoder of its own reads the logged bytes at their
        # frames (the log keeps what came in, for takes), the controllers
        # it decoded are left out, and each decoded value is a row
        # (Poll.param_text).  MidiViewer's plain lines use it too.
        class LogParams
          def initialize
            @decoder = MIDI::ParamDecoder.new
            # (an encoder's burst of steps as one row: EventFormat::StepBursts)
            @bursts = MIDI::EventFormat::StepBursts.new
          end

          # Yields the rows of one log row (+bytes+, an Array of Integers,
          # landed on Session frame +frame+ at +rate+): |kind, text,
          # channel (1..16 or nil), frame|.
          def row(bytes, frame, rate)
            t = frame && rate.to_f > 0 ? Rational(frame.to_i, rate.to_i) : 0r
            @decoder.expire(t)
            emit(rate) { |*r| yield(*r) }
            events = MIDI::Event.parse_all(bytes, time: t)
            unless events.any? { |e| @decoder.reads?(e) }
              # (as the pane always showed a row: its first message)
              kind, text = Poll.midi_text(bytes)
              first = events.first
              @bursts.raw(first&.channel, first&.type == :cc ? first.note : nil, t) { |b| shown(b, rate) { |*r| yield(*r) } }
              yield kind, text, bytes[0].to_i < 0xF0 ? (bytes[0] & 15) + 1 : nil, frame if kind
              return
            end
            events.each do |e|
              @decoder.expire(t)
              emit(rate) { |*r| yield(*r) }
              claimed = @decoder.reads?(e) && @decoder.feed(e)
              decoded = @decoder.emitted.dup
              @bursts.raw(e.channel, e.type == :cc ? e.note : nil, t) { |b| shown(b, rate) { |*r| yield(*r) } }
              unless claimed
                kind, text = Poll.midi_text(e.bytes.bytes)
                yield kind, text, e.channel && e.channel + 1, frame if kind
              end
              decoded.each { |pe| @bursts.param(pe) { |it| shown(it, rate) { |*r| yield(*r) } } }
            end
          end

          # Yields the rows of halves whose window ended before Session
          # frame +frame+ (see #row).
          def finish(frame, rate)
            return unless frame && rate.to_f > 0
            @decoder.expire(Rational(frame.to_i, rate.to_i))
            emit(rate) { |*r| yield(*r) }
            @bursts.flush { |b| shown(b, rate) { |*r| yield(*r) } }
          end

          private

          # The Session frame decoded Event +pe+ landed on (an Integer rate
          # times its Rational time: exact).
          def frame_of(pe, rate)
            r = rate.to_i
            (pe.time * r).floor
          end

          # Yields the row of a decoded parameter or a burst of steps.
          def shown(item, rate)
            e = item.is_a?(MIDI::EventFormat::StepBurst) ? item.event : item
            yield(*Poll.param_text(item), e.channel + 1, frame_of(e, rate))
          end

          def emit(rate)
            @decoder.emitted.dup.each { |pe| @bursts.param(pe) { |it| shown(it, rate) { |*r| yield(*r) } } }
          end
        end

        # A note number as the MIDI pane shows it: its name and the number,
        # "D2 38" (C4 = 60).
        def self.note_text(note)
          n = note.to_i
          "#{NOTE_NAMES[n % 12]}#{n / 12 - 1} #{n}"
        end

        # Where a MIDI log row came from, as text (frozen): its input's name
        # (named inputs), then "keys" for the terminal keyboard, "wire",
        # "take" (a replay), or for live input the ports connected to it
        # (their client names when they differ, e.g. "jack-keyboard",
        # looked up once a second per input), "live" when none is known.
        def source_text(s, name, label)
          base =
            case label
            when :keyboard then 'keys'
            when :wire then 'wire'
            when :take then 'take'
            when :input, nil then live_text(s, name)
            else label.to_s
            end
          (name.nil? ? base : "#{name} #{base}").freeze
        end

        # The ports connected to input +name+'s live source (see
        # #source_text), kept for a second.
        def live_text(s, name)
          now = MB::U.clock_now
          hit = @live_names[name]
          return hit[1] if hit && now - hit[0] < 1

          ports = (s.midi_inputs[name]&.live_port_names || [])
          clients = ports.map { |p| p.split(':', 2).first }
          names = clients.uniq.length == clients.length ? clients : ports
          text = (names.empty? ? 'live' : names.join('+')).freeze
          @live_names[name] = [now, text]
          text
        end

        # Keeps queued changes and recordings that may still be running,
        # and the changes that landed (the log pane).
        def note(e, seen: true)
          if e.status == :landed
            @lock.synchronize do
              unless @landed.any? { |x| x.seq == e.seq }
                @landed << LandedInfo.new(seq: e.seq, kind: e.kind, subject: e.subject, lands: e.lands.to_s.freeze, pos: e.lands&.pos,
                                          at: seen ? MB::U.clock_now : nil)
                @landed.shift while @landed.length > LANDED
              end
            end
          end
          @lock.synchronize {
            if LANE_KINDS.include?(e.kind) && e.subject.is_a?(Symbol)
              lane = (@lanes[e.subject] ||= {})
              if e.status == :queued || e.status == :landed
                lane[e.seq] = e
              else
                lane.delete(e.seq)
              end
              # Only the newest landed change counts
              newest = lane.each_value.select(&:landed?).max_by(&:seq)
              lane.delete_if { |_, x| x.landed? && !x.equal?(newest) } if newest
            elsif e.kind == :scene
              e.status == :queued ? @scene_launches[e.seq] = e : @scene_launches.delete(e.seq)
            end
            if e.status == :queued || (e.kind == :rec && e.status == :landed)
              @open[e.seq] = e
            else
              @open.delete(e.seq)
            end
            # Recordings that have ended
            pos = @session.transport.position
            @open.delete_if { |_, x| x.kind == :rec && x.status == :landed && (x.data[:ends].nil? || x.data[:ends].pos.to_r <= pos) }
          }
        end

        def form_info(pb)
          return nil if pb.nil?
          return FormInfo.new(section: nil, pass: nil, from: nil, to: nil, next: nil, next_at: nil, committed: true, looping: false, ended: true) if pb.ended?
          return nil if pb.section.nil?

          nxt = pb.upcoming
          FormInfo.new(
            section: pb.section, pass: pb.pass, from: pb.pass_start, to: pb.boundary,
            next: nxt.section, next_at: nxt.at.to_s.freeze, committed: nxt.committed,
            looping: pb.looping?, ended: false, sections: pb.section_rows
          )
        end
      end
    end
  end
end
