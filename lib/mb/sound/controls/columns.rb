module MB
  module Sound
    module Controls
      # What a keyboard's knobs and sliders turn: the page of the track its
      # panel follows, column by column as a control surface's DESIGN shows it
      # and the inspector numbers it (UI::Inspect::Slots), so slider 5 is
      # the attack where fader 5 is (live knobs M5; the maintainer on his
      # KRONOS, 2026-12-20: "the slider order/position did not match the
      # inspector order/position, so I have no idea where the attack slider
      # is").
      #
      # The page is the surface's while its DESIGN shows the track; else the
      # last one shown or picked in the inspector (a row, a kit's voice);
      # else ENV, or the first that has something.  A drum played on the
      # device brings its voice's page.  ENV on a keyboard has both
      # envelopes, the filter's on 1-4 and the amp's on 5-8, though AMP's
      # page has the amp's alone (SessionSide#env_bank); while a surface shows
      # the page, the sliders are its faders.
      #
      # Finding the page walks the track's graph, so it never runs on the
      # render thread of a playing Session: a worker finds it, and what each
      # device's columns are lands as a change (Layer#columns), a line of
      # the running take, so a take's sliders turn on replay exactly what
      # they turned.  The render thread only reads the last landed columns.
      class ColumnFinder
        # A device's columns: +track+, +title+ ("AMP ENV"), +names+ (eight
        # knob names or nils), +serials+ (a number a column that changes
        # when its knob does: a control with no motor picks the new one up).
        Columns = Data.define(:track, :title, :names, :serials) do
          def same?(track, title, names) = self.track == track && self.title == title && self.names == names

          # "lead AMP ENV: 1 env/attack, ... 5 attack, 6 decay, ..." for
          # people: the knobs by their names on the track.
          def to_s
            list = names.each_with_index.filter_map { |n, i| "#{i + 1} #{Session::Name.below(n, track)}" if n }
            "#{track} #{title}: #{list.empty? ? 'nothing' : list.join(', ')}"
          end
        end

        # Seconds after a device's control last moved during which a drum
        # played on it doesn't change its page (Surface::Model::HELD: a hand
        # on the kick's decay keeps it).
        HELD = 1.5

        # What the columns were found from (see #stale?).
        Seen = Struct.new(:track, :generation, :page, :target, :graph)

        def initialize(layer)
          @layer = layer
          @session = layer.session
          @seen = {}
          @pages = {}.freeze # ({ track => the page last shown, by what it is: UI::Inspect::Slots.key })
          @standin = {} # ({ track => [the page shown while that one is gone, the frame it came] })
          @blank = {} # ({ device name => true }: its page went under a hand)
          @surface = nil # (the track a surface's DESIGN shows, with its columns)
          @lock = Mutex.new
          @put_lock = Mutex.new # (a page found and a page shown land in turn)
          @side = nil
          @wanted = {} # ({ device name => [device, note or nil] }, for the worker)
          @looking = false # (the worker runs)
          @want_lock = Mutex.new
          @kits = {}.freeze # ({ track => { note => voice } })
          @voice = {}.freeze # ({ device name => the voice whose page it shows })
          @picked = UI::Inspect.target # (rows picked from here on)
        end

        # A surface's DESIGN shows +names+ (eight knob names or nils) of
        # track +track+, page +page+ (UI::Inspect::Slots.key; nil for a
        # filtered view) titled +title+: the keyboards on that track follow.  Nil
        # when it shows none.
        def show(track, page = nil, title = nil, names = nil)
          @put_lock.synchronize do
            @surface = track && [track, title, names].freeze
            next unless track

            @pages = @pages.merge(track => page.freeze).freeze if page
            next if @session.midi_replaying? # (the take's columns stay)

            @layer.panel_devices.each { |d| put(d, track, title, names) if @layer.device_track(d) == track }
          end
          nil
        end

        # Device +name+ came (again) or went: nothing is known of its page.
        def forget(name)
          @seen.delete(name)
          @voice = @voice.except(name).freeze
        end

        # True when device +d+ on track +t+ needs its columns found again: it
        # follows another track, the knobs changed, another page was picked,
        # or another graph plays (a swap that waited for its launch point:
        # its knobs came before it).  (Render thread.)
        def stale?(d, t)
          return false if t.nil? || @surface&.first == t && @seen[d.name]&.track == t

          s = @seen[d.name]
          s.nil? || s.track != t || (@blank[d.name] && !@layer.hand_on?(d.name)) || s.generation != @session.knob_generation || !s.page.equal?(@pages[t]) || !s.target.equal?(UI::Inspect.target) ||
            s.graph != @session.ui_graph(t).object_id # (its id: a graph gone isn't kept)
        end

        # True when note +n+ plays a drum of kit track +t+ whose page device
        # +d+ doesn't show (render thread: reads what the last look kept).
        def kit?(d, t, n)
          return false if @surface&.first == t

          v = @kits[t]&.[](n)
          !v.nil? && v != @voice[d.name]
        end

        # Has device +d+'s columns found: now in a Session without a render
        # thread, else soon, on a worker.  +note+: a drum played.
        # Nothing during a take's replay, whose lines say what the columns
        # were.
        def look(d, note = nil)
          return nil if @session.midi_replaying?
          return find!(d, note) unless live?

          @want_lock.synchronize do
            @wanted[d.name] = [d, note || @wanted[d.name]&.last]
            next if @looking

            @looking = true
            # (started from the render thread it would have that thread's
            # priority and keep the GVL from it for tens of ms: 50-88 ms
            # gaps between blocks, measured; it gives way instead)
            Thread.new {
              Thread.current.priority = 0
              Internal.yielding_to_render(@session) { work }
            }.name = 'panel columns'
          end
          nil
        end

        # Device +d+'s columns as they are now, found on this thread:
        # [track, title, names], or nil without a track.
        def now(d, note = nil)
          t = @layer.device_track(d) or return nil
          return @surface if @surface&.first == t

          @lock.synchronize do
            side = (@side ||= Surface::SessionSide.new(@session))
            pages = side.pages(t)
            sec, i = pick(t, pages, side, note, d)
            @blank[d.name] = sec == :blank
            next [t, i, [nil] * 8] if sec == :blank

            c = sec && pages[sec][i]
            @voice = @voice.merge(d.name => c&.voice).freeze unless @voice[d.name] == c&.voice
            voices = (pages[:source] || []).filter_map(&:voice).uniq
            @kits = @kits.merge(t => voices.empty? ? nil : (0..127).filter_map { |n| (v = side.voice_for_note(t, n)) && [n, v] }.to_h.freeze).freeze
            next [t, 'KNOBS', panel(t)] unless c

            # (a keyboard's bank of envelopes is no AMP page: the sliders AMP
            # leaves empty have the filter envelope that FILTER shows)
            if sec == :amp && i.zero? && (bank = side.env_bank(t))
              next [t, 'ENV', bank.map { |b| b&.knob }]
            end

            [t, UI::Inspect::Slots.full_title(sec, c.title), c.bindings.map { |b| b&.knob }]
          end
        end

        # True where a render thread plays (columns are found on a worker and
        # land as changes); an offline Session finds them where it renders.
        def live? = @session.realtime?

        # Track +t+'s declared knobs in the order they were made, column by
        # column (the master slider's the ninth): what a keyboard's panel
        # was before live knobs M5, for the replay of a take from then
        # (Layer#code_order=).
        def code_order(t)
          n = @session.knob_generation
          return @code_order[1] if @code_order && @code_order[0] == [t, n]

          names = declared(t).freeze
          cols = Columns.new(track: t, title: 'KNOBS', names: names, serials: ([nil] * names.length).freeze)
          @code_order = [[t, n].freeze, cols].freeze
          cols
        end

        private

        # The first eight knobs named under +t+, in the order they were made:
        # a panel of knobs that is no track (`knob :"pad/a", ...`, `follow:
        # :pad`).
        def panel(t) = declared(t).first(8).then { |list| list + [nil] * (8 - list.length) }

        def declared(t)
          @session.heard_view { @session.knobs }.filter_map { |k, v|
            nm = Session::Name[k]
            k if nm.owner == t && !nm.plain? && !Surface::SessionSide::STRIP_LEAVES.include?(nm.leaf) && Session::Knobs.panel_knob?(v)
          }
        end

        # (the worker: every look asked for, those asked meanwhile too)
        def work
          Thread.current.report_on_exception = false
          loop do
            _, (d, note) = @want_lock.synchronize { @wanted.empty? ? (@looking = false; nil) : @wanted.shift }
            break unless d

            find!(d, note)
          end
        end

        def find!(d, note)
          gen = @session.knob_generation
          target = UI::Inspect.target
          graph = (t = @layer.device_track(d)) && @session.ui_graph(t).object_id
          shown = @surface
          leave_page(d, t)
          t, title, names = now(d, note)
          @put_lock.synchronize do
            # (a surface showed a page meanwhile, or let go of one: what was
            # found is older; not noted, so the next event looks again)
            next unless shown.equal?(@surface)

            @seen[d.name] = Seen.new(t, gen, @pages[t], target, graph)
            put(d, t, title, names) if t
          end
        rescue StandardError => e
          @layer.trouble(d, e)
        end

        # Device +d+ follows track +t+ now: its columns turn nothing from
        # here until that track's page is found (a take has the move by this
        # line).
        def leave_page(d, t)
          cols = @layer.columns_of(d.name)
          return unless live? && t && cols && cols.track != t

          @put_lock.synchronize { put(d, t, '', [nil] * 8) }
        end

        # The page of track +t+ to show on device +d+: [section, index], or
        # nil; [:blank, title] while a hand is on a page that is gone.
        def pick(t, pages, side, note, d)
          v = note && side.voice_for_note(t, note)
          here = (v && voice_page(pages, v)) || picked(t, pages, side)
          here = nil unless here && (c = pages[here[0]]&.[](here[1])) && !c.empty?
          here ||= kept(t, pages, d)
          return here if here&.first == :blank

          # (a kit's drums before its own settings)
          first = pages[:source]&.any?(&:voice) ? %i[source amp] : %i[amp source]
          order = [*first, :filter, :mod, :fx, :track_fx]
          # (one with nothing but how many voices there are comes last)
          here ||= [->(c) { !c.empty? && !only_voices?(c) }, ->(c) { !c.empty? }].each { |ok|
            at = nil
            order.each { |sec| i = pages[sec]&.index(&ok) and break at = [sec, i] }
            break at if at
          }
          return nil unless here[0].is_a?(Symbol) && here[1].is_a?(Integer)

          key = UI::Inspect::Slots.key(here[0], pages[here[0]][here[1]])
          unless @pages[t] == key || @standin[t]&.first == key
            @standin.delete(t)
            @pages = @pages.merge(t => key).freeze
          end
          here
        end

        def only_voices?(page) = page.bindings.compact.all? { |b| b.label.to_s == 'voices' && (b.knob || b.bind_knob).to_s.end_with?('/voices') }

        # The page last shown: where it is now, or while it's gone the one
        # that stands in for it (Slots.near), which stays once a hand moved
        # something on it.
        def kept(t, pages, d)
          slots = UI::Inspect::Slots
          key = @pages[t] or return nil
          in_for = @standin[t]
          if in_for && @layer.moved_since?(d.name, in_for[1])
            key = in_for[0]
            @standin.delete(t)
            @pages = @pages.merge(t => key).freeze
          end
          at = slots.find(pages, key)
          if at && !pages[at[0]][at[1]].empty?
            return slots.find(pages, @standin[t][0]) if @standin[t] && @layer.hand_on?(d.name)

            @standin.delete(t)
            return at
          end
          return [:blank, slots.key_title(key)] if @layer.hand_on?(d.name)

          near = slots.near(pages, key) or return nil
          k = slots.key(near[0], pages[near[0]][near[1]])
          @standin[t] = [k, @session.run_frame] unless @standin[t]&.first == k
          near
        end

        def voice_page(pages, v) = (i = pages[:source]&.index { |c| c.voice == v }) && [:source, i]

        # The page of the row (or a kit's voice) picked in the inspector
        # since the last look, or nil.
        def picked(t, pages, side)
          target = UI::Inspect.target
          return nil if target.nil? || target.equal?(@picked) || target[:track] != t

          @picked = target
          return side.row_page(t, target[:node]) if target[:node]

          target[:voice] && voice_page(pages, target[:voice])
        end

        # Lands columns as device +d+'s, when they differ from what it has:
        # in a take, as a line of it (UI.run_line), which its replay runs.
        def put(d, track, title, names)
          return if @layer.columns_of(d.name)&.same?(track, title, names)
          return @layer.set_columns(d.name, track, title, names) unless live?

          if Take.active&.session_ok?(@session)
            UI.run_line("MB::Sound::Session.current.controls.columns(#{d.name.inspect}, #{track.inspect}, #{title.inspect}, #{names.inspect})", @session, from: 'panel columns')
          else
            @layer.columns(d.name, track, title, names)
          end
        end
      end
    end
  end
end
