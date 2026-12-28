module MB
  module Sound
    module Surface
      # The mapping at work: listens to a Model's events and turns them into
      # session actions through a SessionSide, and sends the session's state
      # back as values and lights (control_surface.md, Mapping).  One focus
      # at a time (DESIGN in this slice): a list of pages inside a fixed
      # frame:
      #
      # - the frame (never remapped): page keys :page1-4 are the sections; a
      #   tap opens one (the lit one: its next page), and while one is held
      #   the upper and lower rows are its pages (lit: exists, blinking:
      #   showing), a press jumping there (#open_menu; SHIFT + :page4 is the
      #   fifth section); :lower8 is DIM (SHIFT: motors), :user4 SHIFT.  In
      #   a track focus column 8 is the master (fader 8 the listening level,
      #   encoder 8 the phones level); in DESIGN it is a column like the
      #   others, and SHIFT + fader 8 moves the listening level by as much
      #   as it moves;
      # - a page's body: by the column rule (column N's fader and encoder
      #   turn param N, fader coarse, encoder fine: 14 bits, eight slow
      #   turns end to end), each param on the column it has everywhere
      #   (UI::Inspect::Slots), or a free page's own controls;
      # - the focus's keys: actions by name (ACTIONS), on press, on a hold
      #   (+holds+: once the key is held that long), with SHIFT.
      #
      # Moves are live and unjournaled while a control moves
      # (SessionSide#preview) and become one console line, one undo step,
      # GAP seconds after it stops (SessionSide#commit).  Slow actions
      # (saving, loading the next preset, auditioning, gathering a page)
      # run on a worker thread, never the surface's reading thread.  What
      # an action said (a refusal's reason too) is #message, shown on the
      # :surface pane and printed on the console.
      class Mapper
        # Seconds after a control's last move before its gesture becomes
        # one console line (UI::TurnGesture::GAP, the screen's).
        GAP = 0.6

        # Seconds between reads of the session's values (knob positions,
        # the listening level) and of what differs from the saved sound.
        POLL = 0.1
        DIFF_POLL = 0.5

        # Seconds after a control's last move during which the session's
        # value of its param is not read back onto it (a live move lands on
        # the render thread's next buffer: read sooner, the old value would
        # pull the control back).
        SETTLE = 1.5

        # In columns view a column's fader follows its encoder once the
        # encoder has been still this long (one motor move per turn, not a
        # stream of them: the replays of his hand logs sent 419 motor
        # targets in 49 s otherwise), and never within HANDS seconds of the
        # fader's own last move (a hand may still rest on it).
        FOLLOW = 0.3
        HANDS = 2.0

        # Seconds between live session moves of one knob: a control moving
        # faster (a fader reports every ~18 ms, an encoder every 2-3 ms, and
        # a burst after a stall at once) moves its knob at most about 50
        # times a second, the latest value each time; the last value always
        # lands (#flush_previews), and the gesture's one journal line is
        # unchanged.  Measured beside a playing song: the session's moves
        # were most of a busy surface's allocations.
        PREVIEW = 0.02

        # Control ids by column (index 1..8; built once: an interpolated
        # Symbol allocates its String on every poll).
        FADER_IDS = (0..8).map { |n| :"fader#{n}" }.freeze
        ENCODER_IDS = (0..8).map { |n| :"encoder#{n}" }.freeze
        UPPER_IDS = (0..8).map { |n| :"upper#{n}" }.freeze
        LOWER_IDS = (0..8).map { |n| :"lower#{n}" }.freeze

        # The keys a held page key turns into its section's pages, in their
        # order (page N on key N; a kit's voices on their seats).
        MENU_KEYS = (UPPER_IDS.drop(1) + LOWER_IDS.drop(1)).freeze

        # A held page key's menu: its +id+, +pages+ ({ key id => [page of the
        # focus, page of its section] }), +under+ (what the rows' lights
        # were, or were set to meanwhile), +jumped+ once a page was chosen.
        Menu = Struct.new(:id, :pages, :under, :jumped)

        # Listening level drop of DIM (dB).
        DIM_DB = 20.0

        # Sections a DESIGN page shows after its own: the FX page goes on
        # into the track's effect insert (TRACK FX, after all of the patch's
        # own effects, so a page has the number the inspector and a keyboard
        # give it, with an insert or without; surface-design-params-1).
        PAGE_FOLLOWS = { fx: :track_fx }.freeze

        NO_PAGES = [].freeze

        # A watched fader counts as grabbed only after it moved this much
        # (0..1; his unit's faders step ~1/1000 and stick after a motor move,
        # so a light touch changes nothing: four steps are a real move).
        GRAB = 0.004

        # How motor faders follow values the session changed by itself:
        # :smooth (a MotorFollower gliding at its rate, 50 positions a
        # second unless a number gives another), or :stepped (at most one
        # move every MOTOR_EVERY).  Page and focus changes move faders
        # directly either way.
        attr_reader :motor_follow

        def motor_follow=(setting)
          MotorFollower.check(setting)
          @follower = case setting
                      when :smooth then MotorFollower.new(@model)
                      when :stepped then nil
                      else MotorFollower.new(@model, rate: setting)
                      end
          @motor_follow = setting.is_a?(Numeric) ? :smooth : setting
        end

        # The positions a second a smooth follow sends per fader (nil when
        # :stepped).
        def motor_rate = @follower&.rate

        # True while the smooth follower moves a fader (Link#busy_while).
        def following? = @follower&.active? || false

        # Seconds between motor moves of one fader following a value the
        # session changed by itself (the inspector's arrow keys, console
        # turns, undo): while it keeps changing the fader goes there at most
        # this often, the latest value each time, and once it stops the
        # last move lands within this long (surface-hands-on-2, the
        # maintainer's "Holding a key on the keyboard caused the fader to
        # jump suddenly to the new increment set by the keyboard, at the key
        # repeat rate": a move every poll, 10 a second; full travel takes
        # the unit's motor about 150 ms).
        MOTOR_EVERY = 0.25

        # Tempo on SHIFT + encoder 8: BPM per encoder unit (0.1 BPM per 51
        # units: a slow full turn, 2048 units, is ~4 BPM), and the center
        # the encoder goes back to after a turn.
        TEMPO_PER_UNIT = 0.1 / 51
        CENTER = 0.5

        # Seconds between reads of mutes, solos, cues, and the transport for
        # the lights of the track focuses.
        STATE_POLL = 0.25

        # Seconds both focus keys are held for the home focus (PERFORM).
        HOME_HOLD = 0.5

        # The focus code on the focus keys (49, 50): DESIGN on/off, PERFORM
        # off/on, MIX on/on.
        FOCUS_LEDS = { design: %i[on off], perform: %i[off on], mix: %i[on on] }.freeze

        # Actions by name, what they do (focus keys name them).
        ACTIONS = {
          revert: 'turns its column\'s param back to the saved value (the light: differs from saved)',
          prev: 'loads the previous preset of the shelf onto the track', next: 'loads the next preset of the shelf',
          compare: 'while held, plays the saved sound (the tuned one again on release)',
          audition: 'auditions the track\'s library entry (a track not playing plays, as `design` plays it)', revert_all: 'turns every param back to the saved sound',
          ab: 'switches between the tuned and the saved sound (latched compare)',
          before: 'switches between the version before the sound\'s last line and the one after',
          save: 'saves the tuned sound as a new preset (a bumped name)', save_over: 'saves the tuned sound over the loaded preset',
          reset: 'turns the encoder\'s param back to the saved value (pushes)',
        }.freeze

        # What a focus key's action is called on the panel map and in names
        # (#role): short, in capitals.
        ROLES = {
          revert: 'REVERT', prev: 'PREV', next: 'NEXT', compare: 'COMPARE', audition: 'AUDITION', revert_all: 'REV ALL', ab: 'A/B', before: 'BEFORE',
          save: 'SAVE', save_over: 'SAVE OVER', reset: 'RESET',
        }.freeze

        # The MOD page's source keys (live knobs M4, plan.md: "to patch,
        # hold a source key (velocity, key, LFO 1-2) and move a target's
        # fader"): key => [label, the source as `wire` takes it].  LFO 1
        # and 2 are a new LFO per patch at these rates until shared LFOs
        # exist (his question); velocity and key are the Symbol sources
        # `wire` takes from knobs-m4 on.
        MOD_SOURCES = {
          lower1: ['VEL', ':velocity'],
          lower2: ['KEY', ':keytrack'],
          lower3: ['LFO 1', '0.5.hz.lfo'],
          lower4: ['LFO 2', '5.hz.lfo'],
        }.freeze

        # SHIFT + this page key shows the MOD page (again: the next seven
        # cables, then DESIGN's encoders back).
        MOD_KEY = :page3

        attr_reader :model, :side, :focuses, :focus, :page_index, :track, :bindings, :message, :messages, :diffs, :bank, :selected

        # True while the MOD page shows (see #mod=): DESIGN's faders, the
        # track's live cables on the encoders.
        def mod? = @mod

        # Shows the MOD page (true) or DESIGN's encoders again (false):
        # what SHIFT + page 3 does (#mod_key).  The faders keep the
        # section page showing (page keys still choose it); encoder N is
        # the Nth live cable on the track's sound (its amount), push N
        # mutes or unmutes it (SHIFT: `unwire`), upper key N shows it on
        # and toggles it too, and holding a source key (lower 1-4:
        # MOD_SOURCES) while a fader moves patches that source into the
        # fader's param (`wire`, at SessionSide#cable_amount).  The
        # encoders change without the faders moving, so under ring_styles
        # :design the rings keep their styles (a restyle is a partial
        # upload that engages the motors); :pages restyles them.
        def mod=(on)
          on ? (@mod = true) : mod_off
          @mod_offset = 0
          enqueue { refresh(:encoders) }
        end

        # The cables the MOD page lists (SessionSide::Cable), as last read.
        def mod_cables = @mod_cables

        # True while the current focus watches (faders show what is heard).
        def watching? = !!@watch[@focus.name]

        # True while focus key +id+ has nothing to act on for the DESIGN
        # track: no saved sound to compare, revert to, or save over, no
        # library entry to step from (SessionSide#idle_actions, read twice
        # a second).  The pane draws its role dim; #keys_note says why.
        def idle_key?(id) = !@focus.tracks? && @idle_keys.key?(id)

        # The line saying which keys have nothing to act on and why
        # ("REVERT COMPARE REV ALL A/B SAVE: nothing to act on (bass plays
        # its own patch, not a library preset)"), or nil.
        def keys_note = @focus.tracks? ? nil : @keys_note

        # Puts focus +name+ (or index) on the surface.
        def focus=(name)
          i = name.is_a?(Integer) ? name : @focuses.index { |f| f.name == name.to_sym }
          raise ArgumentError, "no focus #{name.inspect} (#{@focuses.map { |f| f.name.inspect }.join(', ')})" unless i && @focuses[i]

          end_compare
          @focus = @focuses[i]
          mod_off
          @page_index = 0
          @sub = 0
          @key = @lost = @blank = nil
          @subs = {}
          close_menu
          @model.motors = !@motors_off[@focus.name]
          enqueue { refresh(:focus) }
          say("focus #{@focus.name.to_s.upcase}#{" (ui :#{@focus.ui})" if @focus.ui}")
          f = @focus
          hooks = @focus_hooks
          enqueue { hooks.each { |h| h.call(f) } } unless hooks.empty?
        end

        # Calls the block with the encoders' ring kinds ({ n => [kind,
        # source] }, see #ring_kinds), why they were gathered (:focus a
        # focus change, :page a DESIGN page or view or track change: the
        # faders move too, :encoders a track focus's encoder page or bank),
        # and in a track focus the kinds decided across its pages
        # (#aligned_ring_kinds; else nil) after every refresh, on the
        # worker (Surface::Restyler#want).
        # Replaces the last one; returns the block.
        def on_rings(&block)
          @rings_out = block
        end

        # A proc giving the set's ring kinds ({ track => { param => kind } },
        # Mappings), or nil.
        attr_accessor :ring_table

        # The ring kind of each encoder showing now, by encoder number, with
        # where it came from: [kind, source], source :mapping (the page's
        # `ring:`), :set (the set's rings table), :param (the param's own
        # kind, RingStyle.kind), :generic (nothing better), :unbound (no
        # param), :frame (the master column's encoder 8: a level), :mod (a
        # cable's amount on the MOD page: centered), :learned (the knob the
        # encoder is learned to, whatever the page and focus).
        # +b+ and +p+: another page's encoder bindings and Page (see
        # #aligned_ring_kinds).
        def ring_kinds(b = nil, p = page)
          b ||= @lock.synchronize { @bindings[:encoders].dup }
          table = @ring_table&.call || {}
          (1..8).to_h do |n|
            next [n, learned_ring(@learned[ENCODER_IDS[n]], table)] if learned?(ENCODER_IDS[n])
            # (its empty column in DESIGN keeps the style: an upload less)
            next [n, %i[level frame]] if n == 8 && (@focus.tracks? || !b[n])

            eb = b[n]
            next [n, %i[generic unbound]] unless eb
            # (the MOD page: a cable's amount moves its param either way
            # from where the fader puts it)
            next [n, %i[pan mod]] if @mod && !@focus.tracks?

            if (k = p&.rings&.[](n))
              next [n, [k, :mapping]]
            end

            track = @focus.tracks? ? eb.label.to_sym : @track
            leaf = (Session::Name[eb.knob].leaf rescue nil)
            if track && leaf && (k = table[track]&.[](leaf.to_sym))
              next [n, [k, :set]]
            end

            k = if eb.knob || !eb.respond_to?(:default) || eb.default.nil?
                  @side.ring_kind(eb.knob, filter: eb.filter)
                else
                  RingStyle.kind(eb.default, filter: eb.filter, name: eb.label.split.last) # (an unbound param: the knob it would make)
                end
            [n, [k, k == :generic ? :generic : :param]]
          end
        end

        # The ring of an encoder learned to +knob+: the set's for it, else its
        # param's own kind, a cutoff's filter read from its path
        # (:"lead/lp4/cutoff": nothing else says it off its own page).
        private def learned_ring(knob, table)
          nm = Session::Name[knob]
          if (k = table[nm.owner]&.[](nm.leaf))
            return [k, :set]
          end

          filter = nm.parts.length > 2 ? nm.parts[-2].sub(/_\d+\z/, '') : nil
          [@side.ring_kind(knob, filter: filter), :learned]
        end

        # A track focus's ring kinds decided per encoder across its pages
        # (the maintainer, 2026-12-13: "Try to assign encoders such that they
        # don't have to change styles across pages; otherwise generic if
        # multiple pages are required and style alignment isn't possible"):
        # an encoder whose pages all put one kind on it (pages where it
        # turns nothing aside) gets that kind, else [:generic,
        # :pages_differ].  Nil in a DESIGN focus.
        def aligned_ring_kinds
          return nil unless @focus.tracks?

          per_page = @focus.pages.map { |pg| ring_kinds(track_encoders(pg), pg) }
          (1..8).to_h do |n|
            next [n, per_page[0][n]] if learned?(ENCODER_IDS[n])
            bound = per_page.map { |k| k[n] }.reject { |_, src| src == :unbound }
            next [n, %i[generic unbound]] if bound.empty?
            next [n, bound.first] if bound.map(&:first).uniq.length == 1

            [n, %i[generic pages_differ]]
          end
        end

        # What control +id+ does in the focus showing ("SAVE", "WATCH",
        # "PLAY"), or nil: the frame's keys, then the focus's keys and holds
        # (a hold says so), then a track focus's rows.
        def role(id)
          if (m = @menu) && MENU_KEYS.include?(id)
            i, j = m.pages[id]
            return i && pages_of(@focus.pages[i])[j]&.title
          end
          frame = case id
                  when :user1 then 'FOCUS left'
                  when :user2 then 'FOCUS right'
                  when :user3 then 'PLAY'
                  when :user4 then 'SHIFT'
                  when :upper8 then @focus.tracks? ? 'WATCH' : nil
                  when :lower8 then 'DIM'
                  end
          return frame if frame

          if @mod && !@focus.tracks? && (c = @model.controls[id])
            return MOD_SOURCES[id][0] if MOD_SOURCES.key?(id)
            has = c.index <= 7 && @mod_cables[@mod_offset + c.index - 1]
            return has ? 'ON/OFF' : nil if c.role == :upper && c.index <= 7
            return has ? 'MUTE' : nil if c.role == :push && c.index <= 7
          end
          return 'MOD' if id == MOD_KEY && !@focus.tracks? && @mod
          if (a = @focus.keys[id])
            return ROLES.fetch(a) { a.to_s.upcase }
          end
          if (h = @focus.holds[id])
            return "hold #{ROLES.fetch(h[1]) { h[1].to_s.upcase }}"
          end
          return nil unless @focus.tracks?

          c = @model.controls[id] or return nil
          return 'SELECT' if c.role == :upper && c.index <= 7
          return 'MUTE' if c.role == :lower && c.index <= 7

          nil
        end

        # Control +id+ as people say it: its position, and its role in the
        # focus showing ("lower row 7 (hold SAVE)", "user top-left (FOCUS
        # left)").  Device numbers never appear.
        def spoken(id)
          c = @model.controls[id] or return id.to_s
          r = role(id)
          r ? "#{c.name} (#{r})" : c.name
        end

        # What encoder 8 turns in a track focus, in words ("phones", "cue
        # mix", "preview gain", "master gain").
        def master_encoder_name = master_encoder.to_s.tr('_', ' ')

        # The encoder bound now on column +n+ (a SessionSide::Binding), or
        # nil.
        def encoder_binding(n) = @lock.synchronize { @bindings[:encoders][n] }

        # Calls the block with the new Focus after every focus change (on
        # the worker: the console's follow_ui).  Returns the block.
        def on_focus(&block)
          @focus_hooks = [*@focus_hooks, block].freeze
          block
        end

        # +model+: a Surface::Model; +side+: a SessionSide (or a stand-in);
        # +focuses+: Focuses (Mappings.defaults); +track+: the track DESIGN
        # shows (nil: the inspector's); +worker+ false runs slow actions at
        # once (specs); +out+ is called with messages for the console.
        # +rings_out+ and +ring_table+: see #on_rings and #ring_table (given
        # here, the first refresh's report goes out too).
        def initialize(model, side, focuses: Mappings.defaults, track: nil, clock: nil, worker: true, out: nil, rings_out: nil, ring_table: nil,
                       motor_follow: :smooth)
          @model = model
          @motor_follow = :smooth
          @follower = nil
          self.motor_follow = motor_follow
          @side = side
          @focuses = focuses
          @focus = focuses.first
          @page_index = 0
          @sub = 0 # (the page of the section showing)
          # (that page by what it is, a cymbal's second whatever its number
          # in this scene: UI::Inspect::Slots.key; nil the section's first)
          @key = nil
          @lost = nil # (the page it stands in for, gone from the track, until it's back)
          @blank = nil # (the title of a page gone under a hand: nothing turns until it lets go)
          @subs = {} # (section page index => the page he left, by what it is)
          @pages = {}
          @level_text = nil
          @menu = nil
          @menu_held = {} # (keys pressed in a menu, until released)
          @menu_lock = Mutex.new
          @learned = {}.freeze
          @place_lock = Mutex.new # (for @page_index, @sub, and @key, one place)
          @shift_at = nil
          @level_from = nil
          @level_hand = nil
          @track = track
          @fixed_track = !track.nil?
          @fixed_seen = false # (the fixed track was seen in the set: #follow_track)
          @bindings = { faders: {}, encoders: {} }
          @sections = {}
          @clock = clock || -> { MB::U.clock_now }
          @gestures = {}
          @gesture_due = Float::INFINITY
          @touched = {}
          @follow = {}
          @pending = {}
          @previewed = {}
          @rel = {}
          @rel_at = {}
          @bank_cache = nil
          @last_poll = -Float::INFINITY
          @last_diff = -Float::INFINITY
          @diffs = {}
          @compare = nil
          @ab = nil
          @dim = nil
          @bank = 0
          @selected = nil
          @watch = {}
          @latched = Hash.new { |h, k| h[k] = {} }
          @motors_off = {}
          @watched_at = {}
          @tempo = nil
          @tempo_from = nil
          @enc8 = nil
          @taps = []
          @last_state = -Float::INFINITY
          @user_held = {}
          @together = nil # (knobs that one hand moved together: #turn_joints)
          @message = nil
          @messages = []
          @out = out
          @focus_hooks = [].freeze
          @idle_track = false
          @binding = {} # (bind knob name => the latest move while its bind runs)
          @fixed_said = {}
          @said_errors = {}
          @said_context = {}
          @idle_keys = NO_IDLE_KEYS
          @keys_note = nil
          @left_off = nil
          @refreshed_track = nil
          @texts = EMPTY_TEXTS
          @across = nil
          @follow_notes = true
          @chart_seen = nil
          @note_seen = nil
          @switched_at = -Float::INFINITY
          @filter_seen = nil
          @motor_at = {}
          @mod = false
          @mod_offset = 0
          @mod_held = {}
          @mod_patched = {}
          @mod_cables = [].freeze
          @rings_out = rings_out
          @ring_table = ring_table
          @lock = Mutex.new
          @jobs = worker ? Queue.new : nil
          @worker = nil
          @listener = model.on_event { |e| handle(e) }
          start_worker if worker
          enqueue { refresh(:focus) }
        end

        # Stops listening and the worker.
        def close
          @model.off_event(@listener)
          @side.show_page(nil) if @side.respond_to?(:show_page)
          if @jobs
            @jobs << :stop
            @worker&.join(2)
          end
        end

        # The track given to show (not the inspector's), or nil.
        def fixed_track = @fixed_track ? @track : nil

        # The current Page, or nil.
        def page = @focus&.pages&.[](@page_index)

        # Shows track +track+ (nil: the inspector's again).
        def track=(track)
          @fixed_track = !track.nil?
          @fixed_seen = false
          @track = track && Session::Name[track].symbol
          enqueue { refresh }
        end

        # Chooses page +n+ (0-based) of the focus, its section's first.
        def page=(n)
          place!(n.clamp(0, [@focus.pages.length - 1, 0].max), 0)
          enqueue { refresh }
        end

        # The page showing: [the focus's page, the page of its section], and
        # setting it, both numbers at once (the link's thread sets it while
        # the worker's refresh reads it).
        def place_now = @place_lock.synchronize { [@page_index, @sub] }

        def place!(i, sub)
          key = page_key(@focus.pages[i], sub)
          @place_lock.synchronize do
            @page_index = i
            @sub = sub
            @key = key
            @lost = @blank = nil
          end
        end

        # The place from +was+ to +to+, page +key+ there, standing in for
        # +lost+; false, changing nothing, when it is another one by now.
        def move_place(was, to, key, lost)
          @place_lock.synchronize do
            next false unless [@page_index, @sub] == was

            @page_index, @sub = to
            @key = key
            @lost = lost
            @blank = nil
            true
          end
        end

        # The page of its section showing (a SessionSide::Columns: ENV, a
        # kit's SNARE), or nil on a page of a mapping's own.
        def columns_page = page&.kind == :section && @track ? pages_of(page)[@sub] : nil

        # Runs timed work (from the link thread): gesture ends, polls.
        def tick(now = @clock.call)
          flush_previews(now) unless @pending.empty?
          @follower&.tick(now)
          # (the earliest a gesture can end: nothing is looked at, or
          # allocated, before it; a move only makes it later)
          if now >= @gesture_due
            due = @lock.synchronize do
              d = @gestures.select { |_, t| now - t >= GAP }.keys.each { |k| @gestures.delete(k) }
              @gesture_due = @gestures.empty? ? Float::INFINITY : @gestures.each_value.min + GAP
              d
            end
            due.each do |k|
              # (the last value lands before its line, on this thread: the
              # pending values are this thread's)
              if (v = @pending.delete(k))
                side_preview(k, v)
              end
            end
            if @together && (all = @together & due).length > 1
              @together = nil
              due -= all
              enqueue { commit_together(all) }
            end
            due.each { |k| enqueue { commit(k) } }
          end
          follow_faders(now)
          level_let_go(now) if @level_hand
          tempo_commit(now)
          watch_notes(now) if @follow_notes && @track && !@focus.tracks?
          if now - @last_poll >= POLL
            @last_poll = now
            # (the shared filter changed: the inspector's / or surface.only)
            unless UI::Inspect.filter.equal?(@filter_seen)
              @filter_seen = UI::Inspect.filter
              refilter unless @focus.tracks?
            end
            # (the title's "not playing" follows a launch or a stop within a
            # poll; before, only the next refresh changed it)
            enqueue { refresh } if @blank && !hand_on?
            @idle_track = !@side.playing_now?(@track) if @track && !@focus.tracks? && @side.respond_to?(:playing_now?)
            @focus.tracks? ? poll_tracks : poll_values
            poll_master
          end
          level_said(now) if @level_moved && now - @level_moved >= GAP
          if @focus.tracks? && now - @last_state >= STATE_POLL
            @last_state = now
            enqueue { poll_state }
            enqueue { refresh(:focus) if learned_changed? } # (:focus: its ring too)
          end
          if !@focus.tracks? && now - @last_diff >= DIFF_POLL
            @last_diff = now
            enqueue { poll_diff }
            enqueue { follow_track }
            # (a bind's rebuild landed, a new instrument: the pages again)
            enqueue { refresh if @track && @side.respond_to?(:sections_changed?) && @side.sections_changed?(@track) }
            enqueue { refresh(:focus) if learned_changed? } # (:focus: its ring too)
          end
        end

        # The columns for the pane: [[column, fader label, encoder label]]
        # (labels nil where nothing is bound).
        def columns
          b = @lock.synchronize { @bindings.transform_values(&:dup) }
          (1..8).map { |n| [n, shown_label(b[:faders][n]), shown_label(b[:encoders][n])] }
        end

        # The knob each column's param is or would be (a bound knob, else
        # the knob a first touch makes), for labels: [[column, fader knob,
        # encoder knob]] (nil where there is none).
        def column_knobs
          b = @lock.synchronize { @bindings }
          k = ->(x) { x && (x.knob || (x.respond_to?(:bind_knob) ? x.bind_knob : nil)) }
          (1..8).map { |n| [n, k.(b[:faders][n]), k.(b[:encoders][n])] }
        end

        # True while DESIGN shows track +name+ (UI::Design.designing?: a
        # rebuild there lands on the next beat).
        def designing?(name) = !@focus.tracks? && !name.nil? && @track == Session::Name[name].symbol

        # What keyboards' knobs and sliders hold (Controls::Layer#
        # column_lines), for the panel map.
        def keyboard_lines = @side.respond_to?(:keyboard_lines) ? @side.keyboard_lines(column_knobs.map { _2 }) : []

        # A column's label: an unbound param's ends in UNBOUND (its first
        # touch binds it), a fixed one's in FIXED.
        def shown_label(b)
          return nil unless b
          return "#{b.label}#{REBUILD}" if b.knob && b.respond_to?(:rebuild) && b.rebuild
          return b.label if b.knob || !b.respond_to?(:bind)

          "#{b.label}#{b.bind ? UNBOUND : FIXED}"
        end

        # Seconds after a followed voice switch before another may come: a
        # roll or a groove of two drums doesn't flip the pages at every hit
        # (16ths at 120 BPM are 0.125 s apart; a voice played for half a
        # second is the one being looked at).
        FOLLOW_SETTLE = 0.5

        # The kit voice whose page DESIGN shows, or nil.
        def voice = columns_page&.voice

        # Shows kit voice +v+'s page (a followed note does).
        def voice=(v)
          enqueue { show_voice(v&.to_sym) }
        end

        # The param shown across a kit's voices (`surface.across :decay`:
        # each column a voice), or nil.
        attr_reader :across

        def across=(param)
          raise ArgumentError, "across takes a setting's name as a Symbol (:decay), or nil to leave it; got #{param.inspect}" unless param.nil? || param.is_a?(Symbol)

          @across = param
          @sub = 0
          @key = @lost = nil
          enqueue { refresh }
        end

        # Gathers the pages again after the shared filter changed
        # (UI::Inspect.filter: `surface.only`, the inspector's /).
        def refilter
          @sub = 0
          @key = @lost = nil
          enqueue { refresh }
          nil
        end

        # True while a live note selects the kit voice DESIGN shows (see
        # #follow_note).
        attr_accessor :follow_notes

        # What DESIGN's pages are narrowed to, for titles: the across view,
        # the shared filter (UI::Inspect.filter).
        def view_note
          f = UI::Inspect::Filter.describe(UI::Inspect.filter)
          parts = []
          parts << "across #{@across.inspect}" if @across
          parts << f if f
          parts.empty? ? nil : parts.join(', ')
        end

        # The value texts of the columns (see #texts) before any.
        EMPTY_TEXTS = { faders: {}.freeze, encoders: {}.freeze }.freeze

        # The columns' values as text in their units, { faders: { column =>
        # "63.9 Hz" }, encoders: { ... } } (frozen; worked out on the
        # mapper's side at each refresh and poll, so a pane reads it without
        # touching the session).
        attr_reader :texts

        # What DESIGN left off the controls, as one line ("fixed: hp cut,
        # hp q; nothing turns on AMP (4 fixed)"), or nil: params of the page
        # showing that can't turn from the surface, and the pages skipped
        # for having nothing that turns (worked out at each refresh, for
        # the pane and `surface.map`; surface-friction-2).
        attr_reader :left_off

        # The listening level as text, as last read (a pane draws it).
        attr_reader :level_text

        # Characters a refusal on the pane's message line keeps.
        NOTE_CHARS = 60

        # Marks on labels (see #shown_label; the panel map's legend).
        UNBOUND = '*'
        FIXED = '#'
        # (a knob each turn of which rebuilds the track, carried: a build
        # knob, a structural setting; surface-entries-1)
        REBUILD = '~'
        MARKS = [UNBOUND, FIXED, REBUILD].freeze

        # "DESIGN  AMP ENV 1/2 (bass)" for the pane and status.
        def title
          p = page
          name = p ? p.name.to_s.upcase : '(no page)'
          if @focus.tracks?
            return "#{@focus.name.to_s.upcase}  #{name}  bank #{@bank + 1}#{' WATCH' if watching?}#{' motors off' if @motors_off[@focus.name]}" \
                   "#{" (#{@selected} selected)" if @selected}"
          end
          return "#{@focus.name.to_s.upcase}  #{name}  (no track: design :name, or surface.focus :design, track: :name)" unless @track

          if p&.kind == :section
            list = pages_of(p)
            here = list[@sub]
            name = 'ACROSS' if @across
            own = here&.title.to_s
            own = here&.voice ? own.delete_suffix(" #{@sub + 1}") : own.sub(/ \d+\z/, '')
            name = "#{name} #{own}" unless own.empty? || own == name || own == name.tr('_', ' ')
            # (its number in its own section, as the inspector counts, of a
            # kit's or an effect's several front pages, unless one behind
            # them shows)
            sec, i = page_place(p, @sub)
            mine = @pages[sec]&.[](i).equal?(here) && here ? @pages[sec] : list
            front = mine.count { |c| !c.detail }
            n = front > 1 && !here&.detail ? front : mine.length
            name = "#{name} #{UI::Inspect::Slots.number(i)}/#{n}" if n > 1
            name = @blank if @blank
          end
          note = view_note
          mod = @mod ? "  MOD #{@mod_cables.length} #{@mod_cables.length == 1 ? 'cable' : 'cables'}" : ''
          "#{@focus.name.to_s.upcase}  #{name} (#{@track}#{', not playing' if @idle_track})#{mod}#{"  #{note}" if note}"
        end

        # The mapping as Ruby (every focus).
        def to_ruby = Mappings.to_ruby(@focuses)

        private

        def start_worker
          @worker = Thread.new do
            Thread.current.name = 'surface actions'
            Thread.current.report_on_exception = false
            loop do
              job = @jobs.pop
              break if job == :stop

              begin
                # (behind the render thread: a build knob's turn builds the
                # track's sound here, 0.1-0.3 s of Ruby)
                Internal.yielding_to_render { job.call }
              rescue StandardError => e
                refuse(:job, e)
              end
            end
          end
        end

        def enqueue(&block)
          @jobs ? @jobs << block : run_now(block)
        end

        def run_now(block)
          block.call
        rescue StandardError => e
          refuse(:job, e)
        end

        # +text+ on the pane's message line only (not the console).
        def note(text)
          @message = text
          @messages << text
          @messages.shift if @messages.length > 20
        end

        # Why fixed param +b+ can't turn, in at most NOTE_CHARS characters:
        # its label and the reason's first clause ("cutoff: set inside the
        # fit909_kick kick's code").
        def short_refusal(b)
          why = b.fixed.to_s.split(/[;(]/).first.to_s.strip
          why = why.delete_prefix("#{b.label}:").delete_prefix("#{b.label} is").strip
          why = why.delete_prefix("#{b.label.split.last}:").strip # (a reason naming the param again: "quality: set inside ...")
          t = "#{b.label}: #{why}"
          t.length > NOTE_CHARS ? "#{t[0, NOTE_CHARS - 1]}…" : t
        end

        # Keeps the columns' value texts (see #texts).
        def publish_texts(faders, encoders, level_text = nil)
          return unless @side.respond_to?(:binding_text)

          f = faders.transform_values { |b| @side.binding_text(b) }
          f[8] = level_text if level_text && !faders.key?(8)
          e = encoders.transform_values { |b| @side.binding_text(b) }
          if @mod
            # (a muted or switched-off cable's amount still shows: "off 1 oct")
            e.each_key { |n| (c = @mod_cables[@mod_offset + n - 1]) && !c.on && (e[n] = "off #{e[n]}") }
          end
          @texts = { faders: f.freeze, encoders: e.freeze }.freeze
        end

        # Says error +e+ (an exception or a line) from a move of +key+'s
        # param (a knob name, or a label) once per param and cause until
        # something changes (see #refuse; repeats say nothing, the pane
        # too: a move fails at every step): surface-friction-2, where every
        # gesture on a param that couldn't turn printed the same three
        # lines in the console again.
        def say_error(key, e) = refuse(key, e, pane: false)

        # Says why a key or a move did nothing (+e+ an exception or a line;
        # +key+ what it was about: a knob name, a label, an action) on the
        # pane's message line every time (+pane+ false: the first time
        # only), and on the console once per key and cause until something
        # changes: another track, focus, page, or view, the track's pages
        # or what differs from its saved sound (#context_changed).
        # surface-friction-3: the maintainer's console had "kit tune is not
        # a saved param of kick's preset" nine times, a REVERT press each,
        # and COMPARE's "nothing to compare" six: the keys' refusals went
        # past surface-friction-2's rule, which covered moves.
        def refuse(key, e, pane: true)
          text = e.is_a?(String) ? e : "#{e.class == ArgumentError ? '' : "#{e.class}: "}#{e.message}"
          cause = text.lines.first.to_s.strip
          first = @lock.synchronize { @said_errors.key?([key, cause]) ? false : (@said_errors[[key, cause]] = true) }
          if first
            say(text)
          elsif pane
            note(text)
          end
          nil
        end

        # Forgets what #refuse said (each is said once again) when +context+
        # (what the frame shows, or what differs from the saved sound:
        # +what+ names which) differs from the last one given for +what+.
        def context_changed(what, context)
          return if @said_context[what] == context

          @said_context[what] = context
          @fixed_said = {} # (a fixed param's refusal again, on the pane)
          @lock.synchronize { @said_errors.clear }
        end

        def say(text)
          @message = text
          @messages << text
          @messages.shift if @messages.length > 20
          @out&.call("surface: #{text}")
        end

        # Gathers the page's params and puts them on the controls (faders
        # jump once; rings follow), then reports the rings' kinds (see
        # #on_rings; +reason+ nil: a page's, for the focus's kind).
        # Puts the knobs set bindings give controls (#overlay: learned, assigned)
        # on their columns, in place of the page's params.  Such a control is its
        # knob's alone, on every page and in every focus, until `unlearn`; while
        # the knob isn't there (its track is gone) the page has it back.
        def overlay!(faders, encoders)
          return unless @overlay
          learned = {}
          (1..(@focus.tracks? ? 7 : 8)).each do |n| # (a track focus's column 8 stays the master's)
            [[faders, :"fader#{n}"], [encoders, :"encoder#{n}"]].each do |list, id|
              k = learned_knob(id) or next
              learned[id] = k
              list[n] = SessionSide::Binding.new(knob: k, label: "#{Session::Name[k].leaf}=", param: nil)
            end
          end
          @learned = learned.freeze
        end

        # The knob control +id+ is learned to, if it is there now, or nil.
        def learned_knob(id) = @overlay.call(id)&.then { |k| k if @side.position(k) }

        # True once a control was learned or let go, or its knob went or came
        # back, since the page was put up.
        def learned_changed?
          return false unless @overlay

          (1..(@focus.tracks? ? 7 : 8)).any? { |n| learned_knob(FADER_IDS[n]) != @learned[FADER_IDS[n]] || learned_knob(ENCODER_IDS[n]) != @learned[ENCODER_IDS[n]] }
        end

        # True while control +id+ is a knob's own (#overlay!).
        def learned?(id) = @learned.key?(id)

        def refresh(reason = nil)
          return refresh_tracks(reason || :encoders) if @focus.tracks?

          @track = (@selected || @side.inspected_track) unless @fixed_track
          @fixed_seen ||= @fixed_track && @side.respond_to?(:track?) && @side.track?(@track)
          # (another track: the message about the last one goes; his drums
          # pane kept saying "No knob :"bass/phase"")
          another = @track != @refreshed_track
          @message = @lost = nil if another
          @refreshed_track = @track
          # (a track that isn't playing shows what it will play: the title says so)
          @idle_track = !!(@track && @side.respond_to?(:playing?) && !@side.playing?(@track))
          pi, sub = was = place_now
          lost = @lost
          p = @focus.pages[pi]
          faders = {}
          encoders = {}
          if p && @track
            if p.kind == :section
              @sections = @side.sections(@track)
              @pages = @side.pages(@track)
              want = @key
              if lost && place_of(lost) && !hand_on?
                want = lost # (it's back)
                lost = nil
              end
              at = want && place_of(want)
              if want && at.nil?
                # (the page went under a hand, with its kit or its instrument:
                # nothing else comes under it until it lets go: #tick)
                return (go_blank(want) if place_now == was) if hand_on? && !another

                lost ||= want unless another
                at = near_place(want)
              end
              if at
                pi, sub = at
                p = @focus.pages[pi]
              end
              if empty_page?(p) && (i = @focus.pages.index { |q| !empty_page?(q) && q.kind == :section })
                # (a page with nothing that turns is skipped: the first
                # page that has something; surface-friction-2)
                pi = i
                sub = 0
                p = @focus.pages[pi]
              end
              list = pages_of(p)
              sub = list.index { |c| !c.empty? } || 0 if list[sub].nil? || list[sub].empty?
              # (another page chosen while this one was worked out: its own
              # refresh is on the way, and no motor goes to this one)
              return unless move_place(was, [pi, sub], key = page_key(p, sub), lost)

              @subs[pi] = lost || key
              if (c = list[sub])
                c.bindings.each_with_index { |b, k| faders[k + 1] = b }
                (c.encoders || c.bindings).each_with_index { |b, k| encoders[k + 1] = b }
              end
            else
              label = ->(k) { Session::Name[k].leaf.to_s }
              p.faders.each { |n, k| faders[n] = SessionSide::Binding.new(knob: k, label: label.(k), param: nil) }
              p.encoders.each { |n, k| encoders[n] = SessionSide::Binding.new(knob: k, label: label.(k), param: nil) }
            end
          end
          faders.compact!
          encoders.compact!
          if @mod && p && @track
            # (the MOD page: the faders stay the section's, the encoders
            # are the track's live cables, each its amount)
            @mod_cables = side_cables.freeze
            @mod_offset = 0 if @mod_offset >= @mod_cables.length
            encoders = {}
            (1..7).each do |n|
              c = @mod_cables[@mod_offset + n - 1] or next
              encoders[n] = SessionSide::Binding.new(knob: c.amount, label: mod_label(c), param: nil)
            end
          end
          overlay!(faders, encoders)
          # (everything read from the session or worked out from it comes
          # first: a read that fails leaves the frame showing as it was,
          # never half of a new one; surface-hands-on-2, where a ring kind
          # that raised after the faders moved left the rings and the diff
          # lights of the page before)
          fpos = (1..8).map { |n| (fb = faders[n]) && place(fb) }
          epos = (1..8).map { |n| (eb = encoders[n]) && place(eb) }
          rings = @rings_out && ring_kinds(encoders, p)
          # (and again: reading positions and rings takes a while)
          return unless place_now == [pi, sub]

          @lock.synchronize { @bindings = { faders: faders, encoders: encoders } }
          (1..8).each do |n|
            # (a param without a position stays where it is, never at 0;
            # an empty column goes to 0)
            # (a control the unit already shows there stays: a regather
            # after a rebuild landed put a fader's rounded value back out,
            # engaging its motor for no move; Model#place)
            @follower&.cancel(FADER_IDS[n]) # (a page change moves faders directly)
            f = (fpos[n - 1] || !faders[n]) && has?(FADER_IDS[n]) && !(n == 8 && @level_hand) # (fader 8 on its way back from the level: #level_let_go)
            @model.place(FADER_IDS[n], fpos[n - 1] || 0.0, jump: true) if f
            @model.place(ENCODER_IDS[n], epos[n - 1] || 0.0) if (epos[n - 1] || !encoders[n]) && has?(ENCODER_IDS[n])
          end
          # (a refusal or an error again once the frame shows something
          # else: another track, page, or view, or the track's pages
          # changed; a refresh that gathers the same again, the 2/s
          # regather, a poll, keeps them said: #refuse)
          context_changed(:frame, [@focus.name, @track, pi, sub, @across, @sections])
          renew_menu
          @left_off = left_off_line(p)
          publish_texts(faders, encoders)
          show_keyboards(p, list, sub)
          page_lights
          @diffs = {}
          # (before the diff's lights: a failing read must not keep the rings)
          @rings_out.call(rings, reason || :page, aligned_ring_kinds) if rings
          poll_diff
        end

        # Tells keyboards on the track what the columns hold, before a set
        # binding covers one (SessionSide#show_page).
        def show_keyboards(p, pages, sub)
          return unless @side.respond_to?(:show_page)
          return @side.show_page(nil) unless p&.kind == :section && @track && (c = pages&.[](sub))

          here = page_key(p, sub)
          @side.show_page(@track, here, here ? UI::Inspect::Slots.full_title(here[0], c.title) : c.title, c.bindings.map { |b| b&.knob })
        end

        # Nothing on the columns for now, under a hand on the faders: page
        # +key+ is gone.  The motors stay where they are.
        def go_blank(key)
          @blank = UI::Inspect::Slots.key_title(key)
          @lock.synchronize { @bindings = { faders: {}, encoders: {} } }
          publish_texts({}, {})
          @side.show_page(@track, key, @blank, [nil] * 8) if @side.respond_to?(:show_page)
          note("#{@blank} is gone: another page once the faders are let go")
        end

        # True while a hand is on one of the faders (Model#held?).
        def hand_on? = FADER_IDS.any? { |id| has?(id) && @model.held?(id) }

        # What page +sub+ of focus page +p+ is (UI::Inspect::Slots.key), or
        # nil for none, one with nothing on it, or a filtered view's.
        def page_key(p, sub)
          return nil if p&.kind != :section || @across || UI::Inspect.filter

          sec, i = page_place(p, sub)
          c = @pages[sec]&.[](i)
          c && !c.empty? ? UI::Inspect::Slots.key(sec, c) : nil
        end

        # [the focus's page, the page of its section] where page +key+ is, or
        # nil when it's gone or has nothing on it.
        def place_of(key)
          at = UI::Inspect::Slots.find(@pages, key) or return nil
          @pages[at[0]][at[1]].empty? ? nil : focus_place(at)
        end

        # The same for the page to show in its place, or nil.
        def near_place(key) = (at = UI::Inspect::Slots.near(@pages, key)) && focus_place(at)

        def focus_place((sec, i))
          c = @pages[sec][i]
          @focus.pages.each_with_index do |q, pi|
            next unless q.kind == :section && [q.section, PAGE_FOLLOWS[q.section]].include?(sec)

            sub = pages_of(q).index { |x| x.equal?(c) } and return [pi, sub]
          end
          nil
        end

        # The [section, page index] showing (the FX page's list goes on into
        # the section after it).
        def page_place(p, sub)
          c = pages_of(p)[sub]
          [p.section, PAGE_FOLLOWS[p.section]].compact.each { |sec| i = @pages[sec]&.index { |x| x.equal?(c) } and return [sec, i] }
          [p.section, sub]
        end

        # (on the worker, every DIFF_POLL) DESIGN follows the track the
        # inspector shows (SessionSide#inspected_track: the track designed
        # while it is there, else the clip matrix's selected one, else the
        # first), or PERFORM's selected track.  A track given to show
        # (`surface.focus :design, track:`) or selected that is gone
        # (untracked, another set loaded) is let go, so the surface follows
        # again instead of showing a blank page (surface-friction-3: "the
        # surface stayed blank until I typed design :bass").
        def follow_track
          gone = ->(t) { t && @side.respond_to?(:track?) && !@side.track?(t) }
          @selected = nil if gone.(@selected)
          # (only a track that was there: a free page's mapping may name
          # knobs of a name no track has)
          let_go = nil
          if @fixed_track && !@fixed_seen && @side.respond_to?(:track?)
            @fixed_seen = @side.track?(@track)
          elsif @fixed_track && gone.(@track)
            let_go = @track
            @fixed_track = false
            @fixed_seen = false
          end
          return if @fixed_track

          want = @selected || @side.inspected_track
          refresh if want != @track && (want || gone.(@track))
          # (after the refresh, which clears the last track's message)
          note("#{let_go} is gone: DESIGN follows the inspector's track") if let_go
        end

        def report_rings(reason)
          out = @rings_out or return
          out.call(ring_kinds, reason, aligned_ring_kinds)
        end

        # { column => Binding } of a track focus's page +p+ for the bank
        # showing.
        def track_encoders(p)
          bank_tracks.each_with_object({}) do |(n, t), out|
            k = track_encoder_knob(p&.section, t)
            out[n] = SessionSide::Binding.new(knob: k, label: t.to_s, param: nil) if k
          end
        end

        # Track +t+'s knob a track focus's page of +section+ puts on its
        # encoder, or nil.
        def track_encoder_knob(section, t)
          case section
          when :pan then @side.pan_knob(t)
          when :key then @side.key_knob(t)
          when :legato then @side.legato_knob(t)
          when :send_a then @side.send_knob(t, 0)
          when :send_b then @side.send_knob(t, 1)
          when :macro_a then @side.macro_knob(t, 0)
          when :macro_b then @side.macro_knob(t, 1)
          end
        end

        # Page keys: the section showing steady (the MOD page: page key 3
        # blinking fast), others off.
        def page_lights
          (1..4).each do |i|
            id = :"page#{i}"
            next unless @model.controls.key?(id)

            state = if @mod && id == MOD_KEY
                      :fast
                    elsif i - 1 == @page_index || (i == 4 && @page_index >= 4)
                      :on
                    else
                      :off
                    end
            @model.led(id, state)
          end
          focus_lights
        end

        # The focus code on the focus keys, PLAY, and SHIFT's motor light.
        def focus_lights
          a, b = FOCUS_LEDS.fetch(@focus.name, %i[on on])
          @model.led(:user1, a) if @model.controls.key?(:user1)
          @model.led(:user2, b) if @model.controls.key?(:user2)
          @model.led(:user4, @motors_off[@focus.name] ? :slow : :off) if @model.controls.key?(:user4)
          led(:upper8, watching? ? :on : :off) if @focus.tracks?
        end

        # The bank's tracks: column N is track bank * 7 + N.
        def bank_tracks
          names = @side.track_names
          # (the same tracks and bank: the same Hash, polled 4 times a second)
          return @bank_cache[2] if @bank_cache && @bank_cache[0] == names && @bank_cache[1] == @bank

          @bank_cache = [names, @bank, (1..7).to_h { |n| [n, names[@bank * 7 + n - 1]] }.compact.freeze]
          @bank_cache[2]
        end

        # A track focus: faders the bank's tracks' levels, encoders the page's.
        def refresh_tracks(reason = :encoders)
          p = page
          @side.show_page(nil) if @side.respond_to?(:show_page)
          faders = {}
          encoders = {}
          bank_tracks.each do |n, t|
            Thread.pass # (let the render thread in between tracks)
            faders[n] = SessionSide::Binding.new(knob: @side.level_knob(t), label: t.to_s, param: nil)
            k = track_encoder_knob(p&.section, t)
            encoders[n] = SessionSide::Binding.new(knob: k, label: t.to_s, param: nil) if k
          end
          overlay!(faders, encoders)
          @lock.synchronize { @bindings = { faders: faders, encoders: encoders } }
          @left_off = nil
          (1..7).each do |n|
            fb = faders[n]
            pos = fb && (watching? && !learned?(FADER_IDS[n]) && !@latched[@focus.name][n] ? @side.heard_position(fb.label.to_sym) : @side.position(fb.knob))
            @follower&.cancel(FADER_IDS[n])
            @model.place(FADER_IDS[n], pos || 0.0, jump: true) # (as DESIGN's refresh: Model#place)
            eb = encoders[n]
            @model.place(ENCODER_IDS[n], (eb && @side.position(eb.knob)) || 0.0)
          end
          @model.place(:fader8, @side.level_position, jump: true)
          @enc8 = master_encoder_position || 0.0
          @model.place(:encoder8, @enc8)
          page_lights
          report_rings(reason)
          poll_state
        end

        # What encoder 8 shows in a track focus: MIX page 2 the cue mix,
        # page 3 the preview gain, page 4 the master gain, else the phones.
        def master_encoder_position
          case master_encoder
          when :cue_mix then @side.position(:cue_mix)
          when :preview_gain then @side.preview_gain_position
          when :master_gain then @side.master_gain_position
          else @side.position(:phones)
          end
        end

        def master_encoder
          return :phones unless @focus.name == :mix

          { 1 => :cue_mix, 2 => :preview_gain, 3 => :master_gain }.fetch(@page_index, :phones)
        end

        # The controller layer's hooks (live knobs M2; SurfaceMethods
        # sets them): +claim+ takes a model event a learn waits for (true:
        # taken, the mapper leaves it), +overlay+ names the knob a set
        # binding gives a control (a learned or assigned fader or encoder
        # shows and turns it in place of its column's param).
        attr_accessor :claim, :overlay
        public :claim, :claim=, :overlay, :overlay=

        def handle(e)
          if @claim && e.type == :move && @claim.call(e, masters?(e))
            enqueue { refresh(:focus) } # (the learned control shows its knob)
            return
          end
          case e.type
          when :move then move(e)
          when :step then step(e)
          when :press then press(e)
          when :release then release(e)
          when :hold then hold(e)
          when :hello
            # (the unit came back: a page key's release may have been lost)
            close_menu
            @menu_held.clear
            enqueue { refresh(:focus) }
          end
        end

        # True when move +e+ is the frame's, not a column's: a track focus's
        # column 8, the listening level (#level_move?), the tempo.
        def masters?(e)
          c = e.control
          return false unless c&.index == 8

          @focus.tracks? || (c.fader? ? level_move?(e) : e.shift)
        end

        def move(e)
          c = e.control
          n = c.index
          return turn_joints(e) if c.encoder? && e.shift && joints? && !learned?(c.id)
          # (a fader moved under SHIFT is where the hand left it: #shift_up)
          @shift_at[c.id] = e.value if n != 8 && @shift_at&.key?(c.id)
          if n == 8 && c.encoder? && e.shift
            tempo_turn(e)
            @enc8 = e.value
            return
          end
          @enc8 = e.value if n == 8 && c.encoder?
          return master(c, e.value, e.from) if n == 8 && @focus.tracks?
          return level_turn(e) if n == 8 && c.fader? && level_move?(e)

          b = @lock.synchronize { (c.fader? ? @bindings[:faders] : @bindings[:encoders])[n] }
          return mod_patch(b) if @mod && c.fader? && !@mod_held.empty?
          return unless b

          # (the page standing in for one that is gone is the one he plays now)
          @lost = nil
          return touch_unbound(b, e.value) unless b.knob
          if c.fader? && @focus.tracks? && watching? && !learned?(c.id) && !@latched[@focus.name][n]
            # (a watched fader: a grab after a real move latches it out of watch)
            last = @watched_at[n]
            return if last && (e.value - last).abs < GRAB

            @latched[@focus.name][n] = true
            say("#{b.label} latched out of watch (SHIFT + push #{n} watches it again)")
          end
          t = e.time || @clock.call
          preview(b.knob, e.value, t)
          @lock.synchronize do
            @gestures[b.knob] = t
            @gesture_due = t + GAP if t + GAP < @gesture_due
            @touched[b.knob] = t
          end
          # (the column's other control on the same param follows: a ring at
          # once, a motor fader once the encoder is still: #follow_faders).  Not
          # where the two have params of their own: a learned fader's encoder
          # (it showed the fader's place, and its own again at the next poll: the
          # maintainer's flickering rings, 2026-12-27), a track focus's, MOD's
          # cable, a curve's joint.
          if @lock.synchronize { (c.fader? ? @bindings[:encoders] : @bindings[:faders])[n] }&.knob == b.knob
            if c.fader?
              @model.set(ENCODER_IDS[n], e.value)
            else
              @lock.synchronize { @follow[n] = [t, e.value] }
            end
          end
        end

        # True where DESIGN shows a drawn curve's points: the encoders are the
        # joints between them.
        public def joints? = !@focus.tracks? && !@mod && !columns_page&.encoders.nil?

        # SHIFT + an encoder on a curve's page: every joint of the page goes where
        # this one does, in one gesture (one undo step).
        def turn_joints(e)
          b = @lock.synchronize { @bindings[:encoders] }.reject { |n, _| learned?(ENCODER_IDS[n]) }
          list = b.values.filter_map(&:knob)
          return if list.empty?
          @lost = nil
          t = e.time || @clock.call
          list.each { |k| preview(k, e.value, t) }
          @lock.synchronize do
            list.each { |k| @gestures[k] = @touched[k] = t }
            @together = list
            @gesture_due = t + GAP if t + GAP < @gesture_due
          end
          b.each_key { |n| @model.set(ENCODER_IDS[n], e.value) unless n == e.control.index }
        end

        # A move of a param no knob drives yet (SessionSide::Binding#bind):
        # the first touch binds it (the inspector's bind line: a playing
        # track rebuilds at its launch point, one that isn't takes it at its
        # next launch) on the worker, then turns the new knob to where the
        # control went last; a fixed param says why once.
        def touch_unbound(b, v)
          unless b.bind
            # (once per control a page visit, on the pane's message line
            # only, short: the maintainer's "This is what I am talking about
            # (status line)", a long refusal at every touch)
            unless @fixed_said.key?(b.label)
              @fixed_said[b.label] = true
              note(short_refusal(b))
            end
            return
          end
          first = @lock.synchronize do
            f = !@binding.key?(b.bind_knob)
            @binding[b.bind_knob] = v
            f
          end
          return unless first

          say("binding #{b.label}: #{b.bind}")
          enqueue { finish_bind(b) }
        end

        # (on the worker) The bind, then the latest move.
        def finish_bind(b)
          t0 = @clock.call
          knob, out = @side.bind(b)
          v = @lock.synchronize { @binding.delete(b.bind_knob) }
          unless knob
            say_error(b.bind_knob || b.label, "#{b.label}: #{out}")
            refresh # (one that can't be a knob leaves its column: SessionSide#cannot)
            return
          end
          bound = b.with(knob: knob, bind: nil)
          @lock.synchronize do
            @bindings = @bindings.transform_values { |h| h.transform_values { |x| x.equal?(b) ? bound : x } }
          end
          now = @clock.call
          preview(knob, v, now) if v
          @lock.synchronize do
            @gestures[knob] = now
            @gesture_due = now + GAP if now + GAP < @gesture_due
            @touched[knob] = now
          end
          say("#{b.label} is knob #{knob.inspect} (#{((now - t0) * 1000).round} ms; #{out.to_s.include?('next launch') ? 'its next launch plays it' : 'the track rebuilds at its launch point'})")
        rescue StandardError => e
          @lock.synchronize { @binding.delete(b.bind_knob) }
          say_error(b.bind_knob || b.label, "#{b.label}: #{e.message}")
          refresh
        end

        # Where a binding's control shows (see SessionSide#binding_position).
        def place(b)
          @side.respond_to?(:binding_position) ? @side.binding_position(b) : @side.position(b.knob)
        end

        # A relative control's steps (an encoder sending increments and
        # decrements; Event#value the signed count): a move from where the
        # control is by the count times its step, 1 / (2**bits - 1) of the
        # range.  During a gesture the position is the mapper's own (the
        # session's lags the previews); otherwise the bound param's.
        def step(e)
          c = e.control
          return unless c&.encoder? || c&.fader?

          size = 1.0 / ((1 << (c.bits || 7)) - 1)
          from = @rel[c.id] if @rel.key?(c.id) && (t = @rel_at[c.id]) && (e.time || @clock.call) - t < GAP
          if from.nil?
            b = @lock.synchronize { (c.fader? ? @bindings[:faders] : @bindings[:encoders])[c.index] }
            from = (b && @side.position(b.knob)) || @model.value(c.id) || CENTER
          end
          b ||= @lock.synchronize { (c.fader? ? @bindings[:faders] : @bindings[:encoders])[c.index] }
          # (a stepped param or a list of choices, musical lengths: one step
          # a click, a detent)
          v = detent(b, from, e.value.to_i) || (from + e.value.to_f * size).clamp(0.0, 1.0)
          @rel[c.id] = v
          @rel_at[c.id] = e.time || @clock.call
          @model.set(c.id, v) if c.ring # (the ring shows where it went)
          move(Event.new(type: :move, control: c, value: v, raw: e.raw, time: e.time, shift: e.shift))
        end

        # (on the link's thread: only a changed chart is looked at, so a
        # still input costs a comparison a tick)
        def watch_notes(now)
          return unless @side.respond_to?(:chart_version)

          v = @side.chart_version
          return if v.nil? || v == @chart_seen

          @chart_seen = v
          n = @side.last_note or return
          return if n == @note_seen

          @note_seen = n
          enqueue { follow_note(n[0], now) }
        end

        # A live note +key+ (at +now+) shows its drum voice's pages: not
        # while a hand holds a fader (Model::HELD), nor within FOLLOW_SETTLE
        # of the last switch, nor for a note no voice of the track plays.
        def follow_note(key, now)
          return if FADER_IDS.any? { |id| @model.controls.key?(id) && @model.held?(id) }
          return if now - @switched_at < FOLLOW_SETTLE

          v = @side.voice_for_note(@track, key) or return
          return if v == voice || !show_voice(v)

          @switched_at = now
          note("#{@track}: #{v} (the note played; surface.follow_notes = false keeps the page)")
        end

        # Puts drum voice +v+'s page on the columns.  False when the track
        # has none.
        def show_voice(v)
          i = @focus.pages.index { |q| q.kind == :section && q.section == :source }
          j = v && i && pages_of(@focus.pages[i]).index { |c| c.voice == v && !c.empty? } or return false

          place!(i, j)
          refresh
          true
        end

        # The position +clicks+ steps of a stepped param or a list of
        # choices away from position +from+ along binding +b+'s Param (one
        # value a click), or nil for continuous params.
        def detent(b, from, clicks)
          pr = b.respond_to?(:default) ? b.default : nil
          return nil unless pr.respond_to?(:choices?) && (pr.choices? || pr.stepped?)
          return nil if clicks.zero?

          if pr.choices?
            n = pr.range.length
            return nil if n < 2

            i = ((from * (n - 1)).round + clicks).clamp(0, n - 1)
            return i.to_f / (n - 1)
          end
          pr.position(pr.value(from) + clicks).to_f.clamp(0.0, 1.0)
        rescue StandardError
          nil
        end

        # A live move of +knob+ to +v+, at most every PREVIEW seconds per
        # knob; the latest value waits for #flush_previews.
        def preview(knob, v, t)
          last = @previewed[knob]
          if last.nil? || t - last >= PREVIEW
            @pending.delete(knob)
            @previewed[knob] = t
            side_preview(knob, v)
          else
            @pending[knob] = v
          end
        end

        # Sends the values that waited (see #preview) once their knob's
        # interval passed.
        def flush_previews(now)
          @pending.each_key do |k|
            next if now - @previewed[k].to_f < PREVIEW

            @previewed[k] = now
            side_preview(k, @pending[k])
            @pending[k] = nil
          end
          @pending.delete_if { |_, v| v.nil? }
        end

        # The session side's live move of +knob+ to +v+; a failure is said
        # once per knob and cause (#say_error), never raised into the link's
        # thread (which kept it unseen).
        def side_preview(knob, v)
          @side.preview(knob, v)
        rescue StandardError => e
          say_error(knob, e)
          nil
        end

        # +from+: what the control showed before this move.
        def master(c, v, from = nil)
          if c.fader?
            @side.level_position = v
            @dim = nil
            @level_moved = @clock.call # (a line once the hand leaves it: #level_said)
            return
          end
          case @focus.tracks? ? master_encoder : :phones
          when :preview_gain, :master_gain then master_gain_turn(v, from)
          when :cue_mix then @side.preview(:cue_mix, v) if @side.position(:cue_mix)
          else @side.preview(:phones, v) if @side.position(:phones)
          end
        end

        # A gain on encoder 8, by as much as the encoder turned from where it
        # is: what the unit shows can be another page's value, or older than
        # a gain typed in the console, and taking it as the gain jumped the
        # speakers (up to 30 dB; #poll_master puts the ring right after).
        def master_gain_turn(v, from)
          at = master_encoder_position
          to = (at + v - (from || v)).clamp(0.0, 1.0)
          return if to == at

          master_encoder == :preview_gain ? @side.preview_gain_position = to : @side.master_gain_position = to
        end

        # SHIFT + encoder 8: the tempo by the encoder's change (0.1 BPM per
        # TEMPO_PER_UNIT), one `bpm` line once it is still; the encoder goes
        # back to the center then.
        def tempo_turn(e)
          @tempo_from ||= @enc8 || CENTER
          raw = ((e.value - @tempo_from) * 16_383).round
          base = @tempo&.first || @side.bpm
          bpm = (base + raw * TEMPO_PER_UNIT).round(1).clamp(20.0, 400.0)
          @tempo_from = e.value
          @tempo = [bpm, e.time || @clock.call]
          note(format('tempo %.1f BPM (lands when the encoder stops)', bpm)) # (each step: the pane; the console once it lands)
        end

        def tempo_commit(now)
          return unless @tempo && now - @tempo[1] >= GAP

          bpm = @tempo[0]
          @tempo = nil
          @tempo_from = nil
          enqueue do
            @side.run("bpm #{RubyValue.to_ruby(bpm)}")
            say(format('tempo %.1f BPM', bpm))
          end
          # (DESIGN's encoder 8 back to its param, a track focus's to the
          # center)
          b = @focus.tracks? ? nil : encoder_binding(8)
          @enc8 = (b && place(b)) || CENTER
          @model.set(:encoder8, @enc8)
        end

        # A push of encoder 8 with SHIFT: one tap (TapTempo); four or more
        # set the tempo.
        def tap(e)
          t = (e.time || @clock.call).to_f
          bpm = MB::Sound::TapTempo.tap(@taps, t)
          return note("tap (#{@taps.length})") unless bpm

          enqueue { @side.run("bpm #{RubyValue.to_ruby(bpm)}") }
          say(format('tapped %.1f BPM (%d taps)', bpm, @taps.length))
        end

        def press(e)
          id = e.id
          return if menu_press(id)
          return if frame_press(e)

          @shift_at = fader_values if id == @model.shift_id
          if (m = id.to_s.match(/\Apage(\d)\z/))
            i = m[1].to_i - 1
            if e.shift && @focus.tracks?
              same = @bank == i
              @bank = i
              # (the bank showing chosen again changes nothing: the pane)
              t = "bank #{i + 1}: tracks #{i * 7 + 1}-#{i * 7 + 7}"
              same ? note(t) : say(t)
              enqueue { refresh }
              return
            end
            return mod_key if e.shift && id == MOD_KEY && !@focus.tracks?

            return choose_page(i) if @focus.tracks?
            return choose_page(4) if i == 3 && e.shift

            open_menu(id, i)
            return
          end
          if id == :lower8
            e.shift ? toggle_motors : dim
            return
          end
          return track_press(e) if @focus.tracks?
          return if @mod && mod_press(e)

          keys = e.shift ? @focus.shift_keys : @focus.keys
          action = keys[id] or return
          act(action, e.control)
        end

        def release(e)
          @user_held.delete(e.id)
          return if @menu_held.delete(e.id)
          return tap_page(e.id) if @menu&.id == e.id
          return shift_up if e.id == @model.shift_id

          if @mod_held.delete(e.id)
            @mod_patched.delete_if { |(id, _), _| id == e.id }
            led(e.id, :off)
            return
          end
          a = @focus.keys[e.id]
          end_compare if a == :compare
        end

        def hold(e)
          if %i[user1 user2].include?(e.id) && (e.duration.to_f - HOME_HOLD).abs < 1e-6 && @user_held.key?(:user1) && @user_held.key?(:user2)
            self.focus = :perform if @focuses.any? { |f| f.name == :perform }
            return
          end
          return if @menu_held.key?(e.id)
          return track_hold(e) if @focus.tracks?

          holds = e.shift ? @focus.shift_holds : @focus.holds
          seconds, action = holds[e.id]
          return unless action && (e.duration.to_f - seconds).abs < 1e-6

          act(action, e.control)
        end

        # The frame's keys in every focus (layout-decided.md section 2):
        # focus keys (SHIFT: undo, redo), PLAY (SHIFT: panic), SHIFT + push
        # 8: tap; in a track focus, upper row 8 WATCH (SHIFT: motors, as
        # SHIFT + lower row 8 is in every focus) and SHIFT + push N: watch a
        # column again.  True when the press was the frame's.
        def frame_press(e)
          id = e.id
          case id
          when :user1, :user2
            @user_held[id] = true
            if e.shift
              enqueue { @side.run(id == :user1 ? 'undo' : 'redo!'); say(id == :user1 ? 'undo' : 'redo') }
            elsif !(@user_held.key?(:user1) && @user_held.key?(:user2))
              i = @focuses.index(@focus)
              self.focus = (i + (id == :user1 ? -1 : 1)) % @focuses.length
            end
            true
          when :user3
            if e.shift
              enqueue { @side.run('panic'); say('panic') }
            else
              enqueue { play_key }
            end
            true
          when :upper8
            return false unless @focus.tracks?

            if e.shift
              toggle_motors
            else
              @watch[@focus.name] = !@watch[@focus.name]
              @latched[@focus.name].clear
              say("watch #{watching? ? 'on: faders show what is heard' : 'off: faders show the levels set'}")
              enqueue { refresh }
            end
            focus_lights
            true
          when :push8
            return false unless e.shift

            tap(e)
            true
          else
            if e.shift && e.control&.role == :push && @focus.tracks?
              n = e.control.index
              if @latched[@focus.name].delete(n)
                say("column #{n} watched again")
              else
                @latched[@focus.name][n] = true
                say("column #{n} not watched")
              end
              enqueue { refresh }
              return true
            end
            false
          end
        end

        # Motors on or off for the focus showing.
        def toggle_motors
          @motors_off[@focus.name] = !@motors_off[@focus.name]
          @model.motors = !@motors_off[@focus.name]
          say("motors #{@motors_off[@focus.name] ? 'off' : 'on'} in #{@focus.name.to_s.upcase}")
          focus_lights
        end

        # A page key held: the upper and lower rows become its section's
        # pages (page N on key N, a kit's voices on their seats; page key 4:
        # MOD's on the upper row, FX's on the lower), lit where something
        # turns, blinking where it is; a press jumps there (#menu_press), and
        # letting go without one is a tap (#tap_page).  Nothing moves until
        # then.
        def open_menu(id, i)
          pages = menu_pages(i)
          @menu_lock.synchronize do
            # (over another page key's, held with it or its release lost:
            # the last one pressed has the rows, whose own lights are kept)
            under = @menu&.under || MENU_KEYS.select { |k| has?(k) }.to_h { |k| [k, @model.led_state(k)] }
            @menu = Menu.new(id, pages, under, false)
          end
          menu_lights
        end

        # { row key id => [page, page of its section] } of page key +i+.
        def menu_pages(i) = {}.tap { |pages| each_menu_page(i) { |key, pi, j| pages[key] ||= [pi, j] } }

        # An open menu's pages again: another track, or the track's changed.
        def renew_menu
          m = @menu or return
          pages = menu_pages(m.id.to_s.delete_prefix('page').to_i - 1)
          @menu_lock.synchronize { m.pages = pages }
          menu_lights
        end

        # Page key +i+'s sections: its own, and for the last key the ones
        # after it.
        def key_sections(i) = i == 3 ? (3...@focus.pages.length).to_a : [i]

        # Calls the block with each page of page key +i+'s sections that has
        # something on it: its key id (nil past the rows), the focus's page,
        # and the section's.
        def each_menu_page(i)
          key_sections(i).each_with_index do |pi, row|
            pages_of(@focus.pages[pi]).each_with_index do |c, j|
              next if c.empty?

              n = c.seat || j + 1
              yield (row.zero? ? MENU_KEYS[n - 1] : (LOWER_IDS[n] if n <= 8)), pi, j
            end
          end
        end

        def menu_lights
          here = place_now
          # (all under the lock, as closing it is: a light written late
          # stayed on, #poll_diff never writing those keys again)
          @menu_lock.synchronize do
            m = @menu or next
            m.under.each_key { |k| @model.led(k, (at = m.pages[k]) ? (at == here ? :slow : :on) : :off) }
          end
        end

        # The rows' own lights again, as they were or were set meanwhile.
        def close_menu
          @menu_lock.synchronize do
            m = @menu
            @menu = nil
            m&.under&.each { |k, state| @model.led(k, state) }
            m
          end
        end

        # Key +id+'s light, kept for later while a menu has it.
        def led(id, state)
          return unless has?(id)

          @menu_lock.synchronize do
            u = @menu&.under
            u&.key?(id) ? u[id] = state : @model.led(id, state)
          end
        end

        # A row key pressed while a page key is held: its page; a drum's key
        # again, the pages behind it one by one.  True when the press was the
        # menu's.
        def menu_press(id)
          m = @menu
          return false unless m && m.under.key?(id)

          @menu_held[id] = true
          m.jumped = true
          at = m.pages[id]
          unless at
            note(menu_missing(id))
            return true
          end
          place!(*(voice_after(at) || at))
          menu_lights
          enqueue { refresh; menu_lights }
          true
        end

        # The place of the drum's next page (its inner numbers, then what it
        # shares with others) if +at+, its first, is one of the drum showing
        # now; after the last nil.
        def voice_after(at)
          pi, j = place_now
          list = pages_of(@focus.pages[at[0]])
          v = list[at[1]]&.voice
          return nil unless v && pi == at[0] && list[j]&.voice == v

          n = (j + 1...list.length).find { |x| (list[x].voice == v || list[x].drums.include?(v)) && !list[x].empty? }
          n && [pi, n]
        end

        def menu_missing(id)
          c = @model.controls[id]
          seat = MENU_KEYS.index(id) + 1
          v = pages_of(page).find { |x| x.seat == seat }&.voice
          v ? "#{v}: nothing on it turns" : "no page on #{c.name}"
        end

        # A page key let go without a page chosen: the lit section's next
        # page (after the last, the first), another section where it was
        # left.
        def tap_page(id)
          m = close_menu
          return if m.nil? || m.jumped
          return refuse(:key, NO_TRACK) unless @track

          i = id.to_s.delete_prefix('page').to_i - 1
          return choose_page(i) if i >= @focus.pages.length || @focus.pages[i].kind != :section

          list = []
          each_menu_page(i) { |_, pi, j| list << [pi, j] }
          return choose_page(i) if list.empty? # (says why)

          at = list.index(place_now)
          if at && list.length == 1
            return refuse(:key, "#{page.name.to_s.upcase.tr('_', ' ')}: one page")
          end
          place!(*(at ? list[(at + 1) % list.length] : (list.find { |x| x == [i, left_at(i)] } || list.first)))
          enqueue { refresh }
        end

        # SHIFT let go: the unit's motors were off while it was down, so a
        # fader whose value the session changed meanwhile (not a hand) is
        # sent it again; with the focus's motors off none is.
        def shift_up
          was = @shift_at
          @shift_at = nil
          @level_from = nil
          return unless was && @model.motors?

          fader_values.each { |id, v| @model.resend(id) if v && v != was[id] && !(id == :fader8 && @level_hand) }
        end

        def fader_values = FADER_IDS.drop(1).select { |id| has?(id) }.to_h { |id| [id, @model.value(id)] }

        def has?(id) = @model.controls.key?(id)

        # True for a move of DESIGN's fader 8 that is the listening level's:
        # SHIFT is down, or it was and the same hand hasn't let go yet (no
        # move for HANDS seconds), so what is left of the move turns no
        # param.
        def level_move?(e)
          t = e.time || @clock.call
          return true if e.shift
          return false unless @level_hand && t - @level_hand < HANDS

          true
        end

        # SHIFT + fader 8 in DESIGN: the listening level by as much as the
        # fader moves from where SHIFT found it, or, without a motor running
        # (the value it was given says nothing about where it stands), from
        # its first event.  Past an end it stays there and comes back at once
        # when the fader turns around.
        def level_turn(e)
          @level_hand = e.time || @clock.call
          return unless e.shift

          @level_from ||= [(@shift_at&.[](:fader8) if e.control.motor && @model.motors?) || e.value, @side.level_position]
          at, level = @level_from
          v = (level + e.value - at).clamp(0.0, 1.0)
          @level_from = [e.value, v]
          @side.level_position = v
          @dim = nil
          @level_moved = @clock.call
        end

        # Fader 8 back to its param once the hand that moved the level is
        # off it and SHIFT is up.
        def level_let_go(now)
          return if now - @level_hand < HANDS || @model.shift?

          @level_hand = nil
          return if @focus.tracks?

          b = @lock.synchronize { @bindings[:faders][8] }
          @model.set(:fader8, (b && place(b)) || 0.0, jump: true)
        end

        # PLAY: start, pause, or unpause (as the transport commands mean them).
        def play_key
          line = case @side.transport_state
                 when :paused then 'unpause'
                 when :playing then 'pause'
                 else 'start'
                 end
          @side.run(line)
          say(line)
          poll_state
        end

        # A track focus's strip keys: upper select (SHIFT: the bank's
        # scene N), lower mute (SHIFT: solo); MIX's upper key cues.
        def track_press(e)
          c = e.control or return
          t = bank_tracks[c.index]
          case c.role
          when :upper
            if e.shift
              scene = @side.scene_names[@bank * 7 + c.index - 1]
              return refuse(:key, "no scene #{@bank * 7 + c.index}") unless scene

              enqueue { @side.run("go #{RubyValue.to_ruby(scene)}"); say("scene #{scene.inspect}") }
              return
            end
            return refuse(:key, "no track on column #{c.index}") unless t

            if @focus.name == :mix
              enqueue { @side.run("#{@side.cued?(t) ? 'uncue' : 'cue'} #{RubyValue.to_ruby(t)}"); poll_state }
            else
              @selected = t
              say("#{t} selected (FOC< designs it)")
              poll_state
            end
          when :lower
            return refuse(:key, "no track on column #{c.index}") unless t

            if e.shift
              enqueue { @side.run("#{@side.soloed?(t) ? 'unsolo' : 'solo'} #{RubyValue.to_ruby(t)}"); poll_state }
            else
              enqueue { @side.run("#{@side.muted?(t) ? 'unmute' : 'mute'} #{RubyValue.to_ruby(t)}"); poll_state }
            end
          end
        end

        # Upper keys held half a second: PERFORM cues the track (or, cued
        # already, launches it); MIX launches the cued track.
        def track_hold(e)
          c = e.control
          return unless c&.role == :upper && !e.shift && (e.duration.to_f - Model::HOLD_TIMES.first).abs < 1e-6

          t = bank_tracks[c.index] or return
          enqueue do
            if @side.cued?(t)
              @side.run("launch #{RubyValue.to_ruby(t)}")
              say("#{t} launched")
            elsif @focus.name == :perform
              @side.run("cue #{RubyValue.to_ruby(t)}")
              say("#{t} cued (hold again: launch)")
            end
            poll_state
          end
        end

        # Lights of a track focus: upper selected (on) or cued (slow), lower
        # muted (on) or soloed (fast), PLAY playing (on) or paused (slow).
        def poll_state
          tracks = bank_tracks
          (1..7).each do |n|
            t = tracks[n]
            up = if t.nil? then :off
                 elsif @side.cued?(t) then :slow
                 elsif t == @selected then :on
                 else :off
                 end
            low = if t.nil? then :off
                  elsif @side.soloed?(t) then :fast
                  elsif @side.muted?(t) then :on
                  else :off
                  end
            led(UPPER_IDS[n], up)
            led(LOWER_IDS[n], low)
          end
          st = @side.transport_state
          @model.led(:user3, { playing: :on, paused: :slow }.fetch(st, :off)) if @model.controls.key?(:user3)
        end

        # A track focus's values: with watch, faders show what is heard
        # (level x scene automation), except latched columns; rings and
        # unwatched faders as poll_values does.
        def poll_tracks
          return poll_values unless watching?

          now = @clock.call
          b = @lock.synchronize { @bindings }
          b[:faders].each do |n, x|
            next if settling?(x.knob, now) || @latched[@focus.name][n]

            v = (learned?(FADER_IDS[n]) ? @side.position(x.knob) : @side.heard_position(x.label.to_sym)) or next
            @watched_at[n] = v
            next unless ((@model.value(FADER_IDS[n]) || -1) - v).abs > 0.5 / 1024

            @model.set(FADER_IDS[n], v) unless motor_to(n, v, now)
          end
          b[:encoders].each do |n, x|
            next if settling?(x.knob, now)

            v = @side.position(x.knob)
            @model.set(ENCODER_IDS[n], v) if v && ((@model.value(ENCODER_IDS[n]) || -1) - v).abs > 0.5 / 16_384
          end
        end

        # The pages of DESIGN page +p+ (a focus's Page): its section's
        # (SessionSide::Columns), then those of the section following it
        # there (PAGE_FOLLOWS); under the shared filter or across a kit's
        # voices, what they leave, eight a page.  [] for a mapping's own
        # page.
        #
        # Only params that turn (a knob, or a bind line its first touch
        # runs): params that can't turn from the surface leave it
        # (surface-friction-2; the maintainer: "If I can't change something
        # it shouldn't be on the surface"), listed on the pane's and
        # `surface.map`'s fixed line instead (#page_fixed, #left_off).
        def pages_of(p)
          return NO_PAGES unless p&.kind == :section

          if (@across && @side.respond_to?(:across)) || UI::Inspect.filter
            list = page_list(p.section).reject { |b| b && fixed_binding?(b) }
            title = @across ? 'ACROSS' : p.name.to_s.upcase
            return list.each_slice(8).with_index.map { |x, i|
              SessionSide::Columns.new(title: i.zero? ? title : "#{title} #{i + 1}", seat: nil, voice: nil, nth: i, bindings: x + [nil] * (8 - x.length))
            }
          end
          list = @pages[p.section] || NO_PAGES
          after = PAGE_FOLLOWS[p.section]
          after && @pages[after] ? list + @pages[after] : list
        end

        # Which page of the focus's page +i+ he left, or its first.
        def left_at(i)
          at = @subs[i] && (place_of(@subs[i]) || near_place(@subs[i]))
          at && at[0] == i ? at[1] : 0
        end

        # The params of a DESIGN page of +section+ that can't turn (see
        # #pages_of), in their order.
        def page_fixed(section) = page_list(section).select { |b| b && fixed_binding?(b) }

        # (every gathered param of a page, turning or not)
        def page_list(section)
          if @across && @track && @side.respond_to?(:across)
            # (one param across a kit's voices: the same on every section
            # page, a column a voice, each at its seat)
            list = @side.across(@track, @across)
            return list unless UI::Inspect.filter

            list = list.compact
          else
            list = @sections.fetch(section, [])
            after = PAGE_FOLLOWS[section]
            list = list + @sections[after] if after && @sections.key?(after)
          end
          # (the shared filter first; a zoom level, when there is one, after it)
          UI::Inspect::Filter.apply(list, UI::Inspect.filter) { |b| [b.label, b.knob || (b.respond_to?(:bind_knob) ? b.bind_knob : nil), b.respond_to?(:entry) ? b.entry&.voice : nil] }
        end

        # True for a param that can't turn (no knob, no bind line).
        def fixed_binding?(b) = b.knob.nil? && b.respond_to?(:bind) && b.bind.nil?

        # True for a DESIGN section page with nothing on it that turns: a
        # page key skips it (#choose_page), and a refresh landing on it goes
        # to the first page that has something (#refresh).
        def empty_page?(p) = p&.kind == :section && pages_of(p).all?(&:empty?)

        # The fixed line (see #left_off) for page +p+: its params left off
        # the controls, then the section pages skipped for having nothing
        # that turns, or nil when nothing was left off.
        def left_off_line(p)
          return nil unless @track && p && !@focus.tracks?

          parts = []
          if p.kind == :section
            fixed = page_fixed(p.section).map(&:label)
            parts << "fixed: #{PanelMap.shorten(fixed, PanelMap::CELL - 1).join(', ')}" unless fixed.empty?
          end
          # (pages without any params, a patch without a MOD section, go
          # unnamed: only what was left off is listed)
          skipped = @focus.pages.filter_map { |q|
            next if q.equal?(p) || !empty_page?(q)

            n = page_fixed(q.section).length
            "#{q.name.to_s.upcase.tr('_', ' ')} (#{n} fixed)" if n > 0
          }
          parts << "nothing turns on #{skipped.join(', ')}" unless skipped.empty?
          parts.empty? ? nil : parts.join('; ').freeze
        end

        # Shows page +i+ of the focus: a track focus's encoder page, a
        # mapping's own page, a section where it was left.
        def choose_page(i)
          return if i >= @focus.pages.length
          return refuse(:key, NO_TRACK) unless @track || i != @page_index

          q = @focus.pages[i]
          if @track && empty_page?(q)
            # (nothing on it turns: the page is skipped, the frame stays
            # where it is; the fixed line names what it holds)
            n = page_fixed(q.section).length
            note("#{q.name.to_s.upcase.tr('_', ' ')}: nothing on it turns#{" (#{n} fixed)" if n > 0}")
            return
          end
          place!(i, left_at(i))
          enqueue { refresh }
        end

        # The master fader follows the listening level, whatever set it:
        # a console `monitor_gain`, the play screen's volume keys, or a
        # setup whose snapshot came back after the level went out (the
        # unit's old position taken as shown; faders 1-7 are put back by
        # #poll_values, column 8 was not).  A held fader waits (Model#set).
        # knobs-fixes-1, his "it is very quiet": nothing moved fader 8 after
        # the setup, so his first touch set the level wherever it rested.
        def poll_master
          @level_text = @side.level_text if @side.respond_to?(:level_text)
          return unless @focus.tracks? # (DESIGN's fader 8 is a column's)

          poll_master_encoder

          v = @side.level_position
          return if v.nil? || ((@model.value(:fader8) || -1) - v).abs <= 0.5 / 1024

          @model.set(:fader8, v)
        end

        # Encoder 8 follows a gain it turns, whatever set it (Model#set waits
        # for a hand).
        def poll_master_encoder
          return unless %i[preview_gain master_gain].include?(master_encoder)

          v = master_encoder_position
          return if v.nil? || ((@model.value(:encoder8) || -1) - v).abs <= 0.5 / 1024

          @enc8 = v
          @model.set(:encoder8, v)
        end

        # One console line per listening-level gesture (fader 8), GAP after
        # its last move, so a take's printed lines show where it went
        # (monitor_gain never reaches a take).
        def level_said(_now)
          @level_moved = nil
          text = @side.respond_to?(:level_text) ? @side.level_text : format('%.2f', @side.level_position.to_f)
          say("listening level #{text} (#{'SHIFT + ' unless @focus.tracks?}fader 8)")
        end

        def dim
          if @dim
            @side.level_position = @dim
            @dim = nil
            led(:lower8, :off)
          else
            @dim = @side.level_position
            down = @dim <= 0 ? 0.0 : [@dim - DIM_DB / -SessionSide::LEVEL_FLOOR_DB, 0.0].max
            @side.level_position = down
            led(:lower8, :on)
          end
          say("listening level #{@side.respond_to?(:level_text) ? @side.level_text : format('%.2f', @side.level_position.to_f)} (DIM #{@dim ? 'on' : 'off'})")
          @model.set(:fader8, @side.level_position, jump: true) if @focus.tracks?
        end

        # A focus key's action on the DESIGN track.  What does nothing (no
        # track, no saved param on the column, a refusal from the session
        # side) is said through #refuse: on the pane at every press, on the
        # console once per cause until something changes.
        def act(action, control)
          track = @track
          return refuse(:key, NO_TRACK) unless track
          # (a key with nothing to act on says why: no saved sound, no
          # library entry; its role is dim on the pane, see #idle_key?)
          return refuse(:key, @keys_note) if @keys_note && @idle_keys[control&.id]
          return act_container(action, control, track) if CONTAINER_ACTIONS.include?(action)

          case action
          when :prev, :next
            act_job(action) do
              e = @side.step(track, action == :next ? 1 : -1)
              say("#{track} plays #{e&.name.inspect}")
              refresh
            end
          when :audition then act_job(action) { say(@side.audition(track)) }
          when :save_over
            act_job(action) do
              path = @side.save(track, replace: action == :save_over)
              say(path ? "saved #{track}'s sound: #{path}" : "#{track}: nothing saved")
            end
          else
            refuse(:action, "no action #{action.inspect} (#{ACTIONS.keys.map(&:inspect).join(', ')})")
          end
        end

        # The keys a track's container answers (live knobs M1a; every
        # track's since M1b): REVERT per column and REV ALL (`revert`),
        # COMPARE held and A/B (`compare`), BEFORE (`compare :x, :before`), and SAVE held (WRITE: `update!`,
        # the edits become the sound's definition; SHIFT + SAVE still saves
        # over the library entry).  Each a console line, journaled.
        CONTAINER_ACTIONS = %i[revert reset revert_all compare ab before save].freeze

        # A focus key's action on a designed track (see CONTAINER_ACTIONS).
        def act_container(action, control, track)
          return refuse(:key, "player #{track} has no name, so no settings of its own to compare, revert, or keep (track :x, ... gives a sound one)") if track.is_a?(Integer)

          case action
          when :revert, :reset
            b = @lock.synchronize { (action == :reset ? @bindings[:encoders] : @bindings[:faders])[control.index] }
            return refuse(:key, 'nothing on that column') unless b&.knob
            act_job(action) { said(@side.run("revert #{b.knob.inspect}").to_s); refresh }
          when :revert_all then act_job(action) { said(@side.run("revert #{track.inspect}").to_s); refresh }
          when :compare then start_compare(track)
          when :ab then @compare ? end_compare : start_compare(track, latched: true)
          when :before then act_job(action) { said(@side.run("compare #{track.inspect}, :before").to_s); refresh }
          when :save then act_job(action) { said(@side.run("update! #{track.inspect}").to_s); refresh }
          end
        end

        # Says a container line (see #act_container): one with nothing to
        # do ("nothing to revert", "nothing new") as a refusal, once per
        # cause on the console and at every press on the pane (#refuse).
        def said(line)
          line.include?('nothing to') || line.include?('nothing new') ? refuse(:key, line) : say(line)
        end

        # What a key with no track to act on says.
        NO_TRACK = 'no track to design: design :name (or surface.focus :design, track: :name)'

        # (no focus key idle: see #idle_key?)
        NO_IDLE_KEYS = {}.freeze

        # Runs an action's slow part on the worker; a refusal it raises
        # (ArgumentError: "plays no library instrument to step from") is
        # said through #refuse (keys' refusals: once per cause, whichever
        # key said it: PREV and NEXT say the same).
        def act_job(action, &block)
          enqueue do
            block.call
          rescue StandardError => e
            refuse(:key, e)
          end
        end

        # COMPARE (held, or latched by A/B): the track's edits at its
        # definition, its live cables off, through `compare` (one path
        # for every track: Session#compare_sound).  With no edits it says
        # so on the pane, as the console does.
        #
        # A sound without edits goes to the version before its last line instead
        # (Session#compare_versions), or back from it: letting go flips again,
        # where nothing else did.
        def start_compare(track, latched: false)
          was = version_side(track)
          line = @side.run("compare #{track.inspect}").to_s
          return refuse(:key, line) if line.include?('nothing to compare')

          if (is = version_side(track)) != was
            @compare = [:version, track, is]
            say(line)
            return compare_lights(latched)
          end
          @compare = [:container, track, (@side.container(track) if @side.respond_to?(:container))]
          compare_lights(latched)
          say(latched ? "B: #{track} as defined (A/B again: your edits)" : "#{track} as defined while held")
        end

        def compare_lights(latched)
          led(:lower3, latched ? :fast : :on) unless @mod # (MOD: LFO 1's key)
          led(:lower6, :fast) if latched
        end

        # Which version of +track+'s sound is heard while two are compared
        # (:before or :after), or nil.
        def version_side(track) = @side.respond_to?(:version_side) ? @side.version_side(track) : nil

        def end_compare
          return unless @compare

          if @compare[0] == :version
            _, track, side = @compare
            @compare = nil
            say(@side.run("compare #{track.inspect}, :before").to_s) if version_side(track) == side
            return poll_diff
          end
          @side.respond_to?(:end_compare) ? @side.end_compare(*@compare[1..]) : @side.run("compare #{@compare[1].inspect}")
          @compare = nil
          # (back to what they show outside a compare: lit while the track
          # differs from its saved sound; #poll_diff)
          lit = @diffs.empty? ? :off : :on
          led(:lower3, @focus.keys[:lower3] && DIFF_LIT.include?(@focus.keys[:lower3]) ? lit : :off) unless @mod
          led(:lower6, @focus.keys[:lower6] && DIFF_LIT.include?(@focus.keys[:lower6]) ? lit : :off)
          say('A: the tuned sound')
        end

        # A gesture's end: its line (see SessionSide#commit); a failure is
        # said once per knob and cause (#say_error).
        def commit(knob)
          @side.commit(knob)
        rescue StandardError => e
          say_error(knob, e)
          nil
        end

        # The end of one gesture of several knobs (#turn_joints).
        def commit_together(knobs)
          @side.commit_together(knobs)
        rescue StandardError => e
          say_error(knobs.first, e)
          nil
        end

        # Hands column +n+'s fader target +v+ to the smooth follower;
        # false when following is :stepped (the caller moves it).
        def motor_to(n, v, _now)
          return false unless @follower

          @follower.target(FADER_IDS[n], v)
          true
        end

        # Moves a fader to its encoder's value once the encoder is still,
        # unless a hand moved the fader lately (see FOLLOW, HANDS).
        def follow_faders(now)
          return if @follow.empty?

          due = @lock.synchronize do
            next nil if @follow.empty?

            d = @follow.select { |_, (t, _)| now - t >= FOLLOW }
            d.each_key { |n| @follow.delete(n) }
            d
          end
          return unless due

          due.each do |n, (_, v)|
            last = @model.last_input(FADER_IDS[n])
            next if last && now - last < HANDS

            @model.set(FADER_IDS[n], v) unless motor_to(n, v, now)
          end
        end

        # Values the session changed by itself (a console turn, a ramp)
        # back on the controls; never a control being moved.
        # True while +knob+'s control moved in the last SETTLE seconds.
        def settling?(knob, now)
          t = @lock.synchronize { @touched[knob] }
          t && now - t < SETTLE
        end

        def poll_values
          now = @clock.call
          b = @lock.synchronize { @bindings }
          b[:faders].each do |n, x|
            next if settling?(x.knob, now) || (n == 8 && @level_hand)

            v = @side.position(x.knob)
            next unless v && ((@model.value(FADER_IDS[n]) || -1) - v).abs > 0.5 / 1024
            next if motor_to(n, v, now)

            # (:stepped: the motor at most every MOTOR_EVERY; the ring and
            # the pane follow at every poll)
            next if (t = @motor_at[n]) && now - t < MOTOR_EVERY

            @motor_at[n] = now
            @model.set(FADER_IDS[n], v)
          end
          b[:encoders].each do |n, x|
            next if settling?(x.knob, now)

            v = @side.position(x.knob)
            @model.set(ENCODER_IDS[n], v) if v && ((@model.value(ENCODER_IDS[n]) || -1) - v).abs > 0.5 / 16_384
          end
          publish_texts(b[:faders], b[:encoders], (@side.level_text if @focus.tracks? && @side.respond_to?(:level_text)))
        end

        # The upper keys' lights: on for a column whose param differs from
        # the saved preset.
        def poll_diff
          unless @track
            publish_idle(nil)
            return
          end

          raw = @side.diff(@track)
          # (what differs from the saved sound changed, or a saved sound
          # came or went: COMPARE's and REVERT's refusals may be said again)
          context_changed(:saved, [@track, raw&.keys&.sort])
          d = raw || {}
          @diffs = d
          publish_idle(@side.respond_to?(:idle_actions) ? @side.idle_actions(@track) : nil)
          b = @lock.synchronize { @bindings[:faders] }
          return poll_mod if @mod

          (1..8).each do |n|
            id = UPPER_IDS[n]
            next unless @focus.keys[id] == :revert

            x = b[n]
            led(id, (x&.param && d.key?(x.param)) || (x&.knob && d.key?(x.knob)) ? :on : :off)
          end
          # (the keys acting on the whole saved sound light while there is
          # a difference to act on, as the REVERT keys do per column; off
          # with nothing to compare, or no saved sound at all.  While a
          # compare runs its own lights stay.)
          return if @compare

          @focus.keys.each do |id, action|
            next unless DIFF_LIT.include?(action)

            # (A/B blinks while the version before is heard)
            led(id, action == :ab && version_side(@track) == :before ? :fast : d.empty? ? :off : :on)
          end
        end

        # (on the worker, with #poll_diff) The MOD page's lights and list:
        # upper key N on while cable N plays (off muted or compared), a
        # held source key on, the rest of the focus's lit keys as
        # #poll_diff lights them; the encoders gathered again when the
        # track's cables changed (a `wire` or `unwire` at the console).
        def poll_mod
          now = side_cables
          refresh(:encoders) if now.map(&:path) != @mod_cables.map(&:path)
          @mod_cables = now.freeze
          (1..7).each do |n|
            c = @mod_cables[@mod_offset + n - 1]
            led(UPPER_IDS[n], c&.on ? :on : :off)
          end
          MOD_SOURCES.each_key { |id| led(id, @mod_held.key?(id) ? :on : :off) }
          b = @lock.synchronize { @bindings }
          publish_texts(b[:faders], b[:encoders])
          return if @compare

          @focus.keys.each do |id, action|
            next unless DIFF_LIT.include?(action) && !MOD_SOURCES.key?(id)

            led(id, @diffs.empty? ? :off : :on)
          end
        end

        # SHIFT + MOD_KEY: the MOD page, then its next seven cables, then
        # DESIGN's encoders again.
        def mod_key
          return refuse(:key, NO_TRACK) unless @track

          n = side_cables.length
          if !@mod
            @mod = true
            @mod_offset = 0
            say("MOD: #{n == 0 ? 'no live cables yet' : "#{n} live #{n == 1 ? 'cable' : 'cables'} on the encoders"} " \
                "(hold #{MOD_SOURCES.values.map(&:first).join(', ')} on lower 1-4 and move a fader to patch)")
          elsif @mod_offset + 7 < n
            @mod_offset += 7
            say("MOD: cables #{@mod_offset + 1}-#{[@mod_offset + 7, n].min} of #{n}")
          else
            mod_off
            @mod_offset = 0
            say('MOD off: DESIGN\'s encoders')
          end
          enqueue { refresh(:encoders) }
        end

        # Leaves the MOD page: source keys let go, their lights off (the
        # refresh after puts DESIGN's lights back).
        def mod_off
          return unless @mod

          @mod = false
          @mod_held.each_key { |id| led(id, :off) }
          @mod_held.clear
          @mod_patched.clear
        end

        # A key on the MOD page: a source key held (MOD_SOURCES), push N
        # (or upper key N) muting or unmuting cable N, SHIFT + push N
        # unwiring it.  True when the press was the MOD page's.
        def mod_press(e)
          c = e.control or return false
          if MOD_SOURCES.key?(e.id)
            label = MOD_SOURCES[e.id][0]
            @mod_held[e.id] = MOD_SOURCES[e.id]
            led(e.id, :on)
            note("#{label} held: move a fader to patch #{label} into its param")
            return true
          end
          return false unless %i[push upper].include?(c.role) && c.index.between?(1, 7)
          return false if e.shift && c.role == :upper

          cable = @mod_cables[@mod_offset + c.index - 1]
          unless cable
            refuse(:key, "no cable on encoder #{c.index} (hold #{MOD_SOURCES.values.map(&:first).join(', ')} and move a fader to patch one)")
            return true
          end
          line = if e.shift then "unwire #{cable.path.inspect}"
                 else "#{cable.muted ? 'unmute' : 'mute'} #{cable.path.inspect}"
                 end
          act_job(:mod) do
            r = @side.run(line)
            say(r.is_a?(String) ? r : line) # (unwire returns the path)
            refresh(:encoders)
          end
          true
        end

        # A fader moved while source keys are held on the MOD page: each
        # held source patched once into the fader's param (a `wire` line,
        # at SessionSide#cable_amount); the fader's own param doesn't turn
        # (the motor takes it back once the hand lets go).
        def mod_patch(b)
          return refuse(:key, 'nothing on that fader to patch into') unless b
          return refuse(:key, "#{b.label}: not a knob yet (turn it once, then patch)") unless b.knob

          @mod_held.each do |id, (label, source)|
            key = [id, b.knob]
            next if @mod_patched[key]

            @mod_patched[key] = true
            line = "wire #{b.knob.inspect}, #{source}, #{@side.cable_amount(b.knob)}"
            act_job(:mod) do
              @side.run(line)
              say("#{label} -> #{b.label}: #{line}")
              refresh(:encoders)
            end
          end
          nil
        end

        # The track's live cables (SessionSide#cables; none from a side
        # without them).
        def side_cables
          @side.respond_to?(:cables) ? @side.cables(@track) : []
        end

        # An encoder's label on the MOD page: the param the cable moves and
        # the cable's word ("cutoff lfo").
        def mod_label(c)
          n = Session::Name[c.path]
          "#{Session::Name[n.base].leaf} #{n.leaf}"
        rescue StandardError
          c.path.to_s
        end

        # Focus key actions lit while the track differs from its saved
        # sound (see #poll_diff).
        DIFF_LIT = %i[compare revert_all ab].freeze

        # Keeps which focus keys have nothing to act on (#idle_key?) and
        # the line saying why (#keys_note), from +idle+
        # (SessionSide#idle_actions: [actions, why], or nil).
        def publish_idle(idle)
          if idle.nil? || @focus.tracks?
            @idle_keys = NO_IDLE_KEYS
            @keys_note = nil
            return
          end
          actions, why = idle
          ids = [*@focus.keys, *@focus.holds.transform_values(&:last), *@focus.shift_keys, *@focus.shift_holds.transform_values(&:last)]
                .select { |_, a| actions.include?(a) }.map(&:first).uniq
          @idle_keys = ids.to_h { |id| [id, true] }.freeze
          roles = ids.filter_map { |id| ROLES[@focus.keys[id]] || (h = @focus.holds[id]) && ROLES[h[1]] }.uniq
          @keys_note = (roles.empty? ? nil : "#{roles.join(' ')}: nothing to act on (#{why})").freeze
        end
      end
    end
  end
end
