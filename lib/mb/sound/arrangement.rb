module MB
  module Sound
    # The Set layer above a Session (see design/notes/arrangement.md):
    # +tracks+ are named players that remember their patch (a block that
    # builds a graph from a clip) or graph, the clip they play, and their
    # launch quantization; +scenes+ are full states of the tracks (which
    # clip each one plays, or off), launched with #go.  Launching a scene
    # changes only what differs, at each track's launch point, as changes
    # in the Session's change queue (so they are exact, journaled, and
    # undoable as one step).
    #
    # Tracks and (later) knobs share one namespace of names; a name used
    # for two kinds of things goes through MB::Sound.live_error.
    #
    # One Arrangement belongs to each Session (Session#arrangement).  The
    # console methods are in ArrangementMethods.
    #
    # Launch quantizations (+q:+, +quant+) are alignments like +on:+ (see
    # LaunchPoint): :now, :beat, :bar, :clip, a number of bars (e.g. 4 for
    # the next 4-bar line), or a Duration (e.g. 2.beats).  #go and #play
    # also take +on:+ (which overrides them), and +in:+ and +at:+ (after
    # which tracks still align to their quantization).
    class Arrangement
      include Recording
      include Wires
      include PatchCheck
      include ClipMatrix

      # A track: a +patch+ (a block that builds a graph from a clip, or
      # nil), a +graph+ (for tracks without a patch), its launch
      # quantization +q+ (nil for the set's), a +fade+ in bars for its
      # starts and stops (nil for none, with a declick on stops), the
      # +clip+ it plays (or will play once queued changes land), its +lead+
      # (how early it plays: bars, a Duration, a Length, or a
      # Length::Attack such as `0.5.attack`; `lead: :attack` is stored as
      # `1.attack`) and
      # +nudge+ (a timing offset, negative for early: a Length or
      # Duration), +lead_max+ (the cap of an attack lead), and +ahead+,
      # the lead and nudge combined in whole notes, and +capped+ (true if
      # an attack lead hit its cap) (see #track).
      # The longest lead a `lead: :attack` track takes by default (bars;
      # see #track's +lead_max:+).  Maintainer-approved 2026-10-11.
      ATTACK_LEAD_MAX = 1

      # +build_rev+ names what #build builds from (the patch and the
      # effect insert): every Track and every change of +patch+ or +fx+
      # takes a new one (Track::BuildRevision), and undo puts the old one
      # back with them (#put_back).  A graph built from the track
      # (an armed track's monitor, a cued track's copy) remembers it, so a
      # copy built from an older patch or effect is found and built again
      # (BuildCopies#sync_copies; arm-monitor-fx-1).
      Track = Struct.new(:name, :patch, :graph, :q, :fade, :clip, :lead, :nudge, :ahead, :lead_max, :capped, :clock, :clocked, :trigger, :fx, :build_rev, :laid_by, keyword_init: true) do
        include OneLinePrint

        # The Arrangement it is a track of (set by #track; for #inspect).
        attr_accessor :arrangement

        # Its line, as `ruby :bass` prints it.
        def inspect
          text = arrangement && arrangement.tracks[name].equal?(self) ? RecipeMethods::Named.text(name, arrangement.session) : nil
          text&.chomp || "#<Track #{name.inspect}, not in the set>"
        rescue StandardError
          "#<Track #{name.inspect}>"
        end
        alias to_s inspect

        def patch?
          !patch.nil?
        end

        # Puts back +only+ of what +was+ (a copy of this track from before)
        # had (undo and redo; see Arrangement#restore_undo_state): no new
        # build revision, as the old one comes back too.
        def put_back(was, only)
          only.each { |m| self[m] = was[m] }
        end

        # The track's graph for +clip+: its patch, through its effect
        # insert (+fx+, see Arrangement::Fx).
        def build(clip)
          # (marked: the inspector shows the insert apart; built as the
          # track's insert, so library effects' params are its knobs)
          owner = patch.respond_to?(:knob_owner) ? patch.knob_owner : nil
          graph = Fx.apply_marked(fx, patch.call(clip), track: owner && name, session: owner&.last)
          # (the container that took the patch: a warm-up's copy has its own, .building_sound)
          (Session.context&.session || owner&.last || Session.current).container?(name)&.wire_insert!(graph) unless fx.nil? || fx.empty?
          graph
        end

        # +clip+ on the track's clock (the same clocked copy each time, so
        # a scene giving the clip again finds it playing), or +clip+.
        def clocked_clip(clip)
          return clip unless clock && clip.is_a?(Sequence::Clip) && clip.clocking.nil?
          (self.clocked ||= {}.compare_by_identity)[clip] ||= clip.clocked(clock)
        end
      end

      # What undo puts back of a track: all its line says, and what was made of
      # it.
      Track::UNDONE = (Track.members - %i[name]).freeze

      # Of those, what a scene's launch can change (#take_back_launch).
      Track::LAUNCHED = %i[clip patch fx].freeze

      # A new build revision for every Track and every change of a track's
      # +patch+ or +fx+ (see Track's +build_rev+): the one place they
      # change, so no writer can leave a copy built from the old ones
      # unnoticed.
      module Track::BuildRevision
        @lock = Mutex.new
        @last = 0

        # The next build revision (an Integer, never reused in a process).
        def self.next
          @lock.synchronize { @last += 1 }
        end

        def initialize(**kw)
          @arrangement = nil
          super(**kw, build_rev: kw[:build_rev] || Track::BuildRevision.next)
        end

        def patch=(patch)
          self[:build_rev] = Track::BuildRevision.next
          super
        end

        def fx=(fx)
          self[:build_rev] = Track::BuildRevision.next
          super
        end
      end
      Track.prepend(Track::BuildRevision)

      # A scene: what each track plays (+values+: a Clip or Kit, :on, :off
      # or nil, :cut, or :keep), its launch quantization +q+, a +fade+ for
      # the tracks that change, what happens to tracks it doesn't name
      # (+others+: :stop (or :ring) rings them out, :cut cuts them, :keep
      # keeps them playing), and a +block+ run at launch.  Tracks a scene
      # stops ring out unless +others+ is :cut (tracks given :cut always
      # cut).
      Scene = Struct.new(:name, :values, :q, :fade, :others, :block, keyword_init: true)

      # #track's +fx:+ when not given: the track keeps its effect insert.
      KEEP_FX = Object.new.freeze

      # #track's +q:+, +fade:+, +lead:+, +lead_max:+, +nudge:+, and
      # +clock:+ when not given: a track defined again keeps its own
      # (track-strip-2; nil gives the default back).
      KEEP = Object.new.freeze

      # Values a scene can give a track besides clips.
      TRACK_STATES = [:on, :off, :cut, :keep, true, false, nil].freeze

      # How a scene stops tracks: :stop (or :ring) rings them out, :cut
      # stops them with a 5 ms declick (see Scene's +others+).
      STOP_MODES = [:stop, :ring, :cut].freeze

      attr_reader :session

      # The set-wide launch quantization (bars or a launch point; 1 bar by
      # default).
      attr_reader :quant

      # The scene launched last (by #go or undo).
      attr_reader :current_scene

      def initialize(session)
        @session = session
        @tracks = {}
        @scenes = {}
        @quant = 1
        @current_scene = nil
        @mutex = Mutex.new
        @sections = {}
        @playback = nil
        @arms = {} # (Recording: name => Arm)
        init_one_synth
        init_keys
        @copy_revs = ObjectSpace::WeakKeyMap.new # (BuildCopies: a copy's graph input => the track's build revision it was built from)
        @copy_failed = {} # (BuildCopies: a copy's player name => the build revision its rebuild failed at)
        @copy_players = {} # (BuildCopies: player names a copy was noted for => true)
        @patch_checked = nil # (PatchCheck: patch => clips checked)
        @slurs_said = {} # (SlurHint: the tracks that said it)
        @failed_tracks = {} # track name => why its last definition failed (see #track, #scene)
        @last_patch_error = nil # (PatchCheck#report_patch_error)
        @demo_document = nil
        @slots = {} # (ClipMatrix: name => clips)
        @launch_clips = {} # (ClipMatrix: journal seq => clip)
        @tweaks = {}.compare_by_identity # (ClipMatrix: tweak version => its root, mark, transforms)
        @versions = {} # (ClipMatrix: version root => last version made)
        @form_checks = [] # (#before_form: Procs called with each Form #play_form starts)
        @warmed = nil # (#warm_up: track name => clips warmed => patch)
        @rehearsable = {} # (#warm_up: track name => its patch if every build played, else false)
        @rehearsal = nil # (#warm_up: sections rehearsed)
        @exercise_skipped = [] # (#warm_up: tracks whose exercise raised)
        @build_knobs = {} # (BuildKnobs: knob name => tracks whose patches read it while building)
        @insert_reads = {} # (BuildKnobs: an effect chain's id => knobs its blocks read while building)
        @build_rngs = {} # (#build_patch: track name => [root generator, seed] its last build started from)
        @checked_builds = {}.compare_by_identity # (PatchCheck#check_build, by thread: the build #build_patch takes next)
        @kept_builds = {} # (PatchCheck#keep_build: track name => [the build its `track` line checked, what it depends on])
        @build_for = nil # (#building_for: [track name, clip] #track's check builds for)
        @checked_graph = nil # (PatchCheck: the graph #check_patch built last, for #unread_track_knobs)
        @build_knob_lock = Mutex.new
        @idle_graphs = {} # (PatchCheck#idle_graph: track name => [patch, clip, graph])
        @bind_refusal = nil # (LiteralBinding)
        @idle_lock = Mutex.new
        @start_tracks = nil # (#start_tracks: a loaded set's `playing` line)
        @captures = nil # (Recording: name => clip)
        @capture_names = nil # (Recording#capture_into: names queued captures took)
        @built = nil # (#start_track: track name => the graph built last)
        @last_form = nil # (#build_form)
        @design_previews = nil # (Recording: name => [clip, text])
        @bind_refusal = nil # (LiteralBinding)
        @probe = nil # (PatchCheck)
        @insert_spec_cache = @player_documents = @written_values = @preset_values = nil # (TrackKnobs)
      end

      # Calls +block+ with each Form #play_form is about to start, before
      # its warm-up and before anything changes; an exception from the block
      # stops it there.  ScriptRunner checks --from/--to this way, so a
      # misspelled section is one line before a 2 s warm-up (ux-fix-2).
      # Returns +block+ (for #remove_before_form).
      def before_form(&block)
        raise ArgumentError, 'Pass a block that checks the form' unless block
        @mutex.synchronize { @form_checks << block }
        block
      end

      # Removes a block added with #before_form.
      def remove_before_form(block)
        @mutex.synchronize { @form_checks.delete(block) }
        nil
      end

      # Sections declared outside a form with #section (a Hash from name to
      # Form::Section), which bare calls in a `flow` block can play.
      def sections
        @mutex.synchronize { @sections.dup }
      end

      # Declares a section outside a form (see Form::Builder for the
      # options): `section :verse, 8.bars, fill: :roll`.  Returns the
      # Form::Section.
      def section(name, length, times: 1, fill: nil, scene: nil, fade: nil, **others)
        raise ArgumentError, "#{name}: sections no longer take next: (what follows belongs to the flow: goto and pick)" if others.key?(:next)
        knobs = Session.with_context(session: @session) { Form.section_options(name, others)[1] }
        knobs.each { |k, v| check_knob_value(name, k, v) or return nil }
        sec = Form::Section.new(name: name, length: length, times: times, fill: Form::Fill.from(fill, section: name), scene: scene, fade: fade, knobs: knobs)
        @mutex.synchronize { @sections[name] = sec }
      end

      # Builds a Form from a block (see Form::Builder), with the sections
      # declared by #section available to bare calls.  The form is kept as
      # #last_form (whether or not it plays).
      def build_form(&block)
        Form.build(sections: sections, &block).tap { |f| @mutex.synchronize { @last_form = f } }
      end

      # The form built last (by `flow`, played or not), or nil.  Set
      # documents save the playing form, else this one.
      def last_form
        @mutex.synchronize { @last_form }
      end

      # The form playing (or played last), a Form::Playback, or nil.
      attr_reader :playback

      # The tracks the next start (`play`, `start`, `go`, or NAV Space with
      # nothing playing) starts, as a loaded set was playing when saved (a
      # set document's `playing` line; knobs fixes 2, his "sets save
      # their playing state"), in order; empty when there are none.  The
      # start takes them (TransportMethods#start), so they start once.
      def start_tracks
        @mutex.synchronize { (@start_tracks || []).select { |n| @tracks.key?(n) } }
      end

      # Sets #start_tracks to +names+ (track names; nil or [] for none).
      def start_tracks=(names)
        names = Array(names)
        unknown = names.reject { |n| n.is_a?(Symbol) && tracks.key?(n) }
        raise ArgumentError, "playing names tracks of the set (no track #{unknown.map(&:inspect).join(', ')})" unless unknown.empty?
        @mutex.synchronize { @start_tracks = names.uniq.freeze }
      end

      # Takes #start_tracks for a start (they start once).
      def take_start_tracks
        list = start_tracks
        @mutex.synchronize { @start_tracks = nil }
        list
      end

      # Plays +form+ (a Form) from its launch point (+on:+, +in:+, +at:+;
      # the next bar by default, or now if nothing plays), replacing any
      # form already playing (which stops launching sections).  +seed+ seeds
      # its chance (weighted gotos and picks; MB::Sound.next_seed by default, so takes
      # replay the same choices).  +warm_up+ builds every track's patch once
      # first (see #warm_up): :auto (the default) for a realtime session
      # that isn't playing yet, true, or false (`flow(warm_up: false) { }`
      # in the console); when it runs it prints one line ("Warmed up 12
      # tracks in 2.0 s").  With YJIT it also rehearses the form (see
      # #rehearse); without, it only builds: the builds fill caches
      # (wavetables, the TR-909 ROM) that a scene would otherwise make when
      # it lands (techno's breakdown scene, YJIT off: 584-614 ms -> 93-102
      # ms; the rehearsal compiles code and nothing more, 2.2 s for no gain
      # without YJIT; kit-live-1, the maintainer's "Yes, always warm",
      # 2026-11-02; before, :auto ran with YJIT only).  The first section's
      # tracks land together once the last is built (Form::Playback#begin_first);
      # in the console a realtime session that isn't playing yet says so
      # first (#start_note).  Returns the Form::Playback.
      def play_form(form, at: nil, on: nil, in: nil, seed: nil, warm_up: :auto)
        point = LaunchPoint.of(binding) or return nil
        raise ArgumentError, "Expected a Form (got #{form.class})" unless form.is_a?(Form)
        @mutex.synchronize { @form_checks.dup }.each { |check| check.call(form) }
        if MB::Sound.live? && @session.realtime? && @session.idle? && !Session.context&.replaying? && (note = start_note(form))
          puts "\e[2m#{note}\e[0m"
        end

        # Compile the tracks' builds before the first scene change needs
        # them.  The warm-up and the first section's builds run on the
        # calling thread (the console's) while a realtime session's render
        # thread already writes silence (`demo` opened the output): handing
        # it the GVL whenever it waits (Internal.yielding_to_render) keeps
        # them from holding it for whole time slices (demo-cold-start-1: the
        # render thread waited up to 110 ms for the console thread at a
        # cold `start`, an underrun before the landing that raised the
        # adaptive queue).
        raise ArgumentError, "warm_up: must be :auto, true, or false (got #{warm_up.inspect})" unless [:auto, true, false].include?(warm_up)
        Internal.yielding_to_render(@session) do
          if warm_up == true || (warm_up == :auto && @session.realtime? && @session.idle?)
            t0 = MB::U.clock_now
            result = self.warm_up(form: form)
            sections = @rehearsal if result
            if result && (!result.empty? || sections)
              built = result.count { |_, (_, how)| how == :built }
              skipped = @exercise_skipped.empty? ? '' : "skipped #{@exercise_skipped.join(', ')}; "
              puts format("\e[2mWarmed up %d track%s%s in %.1f s (%s%sskip with warm_up: false)\e[0m",
                result.length, result.length == 1 ? '' : 's', sections ? " and #{sections} section#{sections == 1 ? '' : 's'}" : '',
                MB::U.clock_now - t0, built > 0 ? "#{built} only built, reaching nodes made outside their patch; " : '', skipped)
            end
          end

          launch_form(form, point, seed || MB::Sound.next_seed)
        end
      end

      # What starting +form+ does first, for the console and NAV Space
      # (form-start-1): "starting: building 8 tracks, landing together
      # ..." for its first section's scene (Form::Playback#begin_first),
      # or nil when that scene starts no track.
      def start_note(form)
        first = form.generative? ? nil : form.steps.first&.first
        sec = first && form.sections[first]
        return nil unless sec && sec.scene != false
        sc = @mutex.synchronize { @scenes[sec.scene || first] } or return nil
        n = tracks.count { |name, tr| v = sc.values.key?(name) ? sc.values[name] : unnamed_value(sc, tr); v != :off && v != :keep && !v.is_a?(Numeric) }
        return nil if n == 0
        "starting: building #{n} track#{'s' unless n == 1}, landing together ..."
      end

      # Sets the set-wide launch quantization (see the class comment).
      def quant=(q)
        check_quant(q)
        @quant = q
      end

      # The set document `demo` loaded into this Session (see
      # DemoMethods), or nil.
      attr_accessor :demo_document

      # Saves this set as preset +name+: `set.save :gig` is `save :gig,
      # set` (GraphIOMethods#save: the same file, messages, options, and
      # return), beside `take.save` (the maintainer's Linux test of M2/M3,
      # note 10: "set.save would mirror take.save").
      def save(name, **opts)
        MB::Sound.save(name, self, **opts)
      end

      # The tracks (a Hash from name to Track).
      def tracks
        @mutex.synchronize { @tracks.dup }
      end

      # Removes track +name+ from the set (tuner-fixes-1, the maintainer:
      # "How do I remove a track from the tracks list?"): stopped on the
      # next beat with a declick (Session::Fades::DECLICK_SECONDS, 5 ms) if
      # it plays (surface-friction-2, the maintainer: "Fadeout is too long
      # for `untrack`.  Should stop on the next beat."; before, it stopped
      # now over the session's four-bar stop fade), its name freed now, one
      # undo step through Session#change (undo puts the track back as it
      # was, playing again if it played).  Its
      # knobs go with it (the knobs named under it, their cells, its
      # container, and the set bindings moving them; undo brings them back
      # with their values), so a new track of the name starts from its own;
      # its level, pan, mute, and routes stay (a new track of that name
      # takes them).  An armed or wired track is disarmed with it.  Refused,
      # with why, for a track a scene gives a value.  Returns the journal
      # entry of the stop, or true when it wasn't playing (nil when refused,
      # in live mode).
      #
      # `untrack`, `unplay`, and `unbus` each take out whatever has the name
      # (the maintainer's `untrack :echo` on a bus, `unplay :light` on a
      # player), so a bus goes as Session#unbus takes it, at +start_time+, and
      # a player that is no track stops the same way and can't be resumed.
      # +word+ is the command typed, for what it says.  With +exact+ it goes at
      # +start_time+ itself (`untrack :clap, at: bar(17)`), not at the beat after
      # it.  (A take from before
      # replays what they did then: Session#questions_names?.)
      def untrack(name, word: 'untrack', start_time: nil, exact: false)
        tr = @mutex.synchronize { @tracks[name] }
        if tr.nil?
          # (one that an undo brings back at its bar is a bus too)
          return @session.unbus(name, start_time: start_time) if (@session.questions_names? || word == 'unbus') && (@session.bus?(name) || @session.bus_returning?(name))
          return MB::Sound.live_error(ArgumentError.new(nothing_named(word, name))) unless @session.player_named?(name)
        end
        return if !@session.questions_names? && refused_before?(name, tr)
        in_scenes = scenes_with(name)
        unless in_scenes.empty?
          return MB::Sound.live_error(ArgumentError.new("#{word} #{name.inspect}: scene#{'s' unless in_scenes.length == 1} #{in_scenes.map(&:inspect).join(', ')} " \
                                                        "give#{'s' if in_scenes.length == 1} it a value; take it out of #{in_scenes.length == 1 ? 'that scene' : 'those scenes'} first"))
        end
        keys_leave(name)
        removal = TrackRemoval.new(self, @session, name)
        result = true
        knobs, kept = name.is_a?(Symbol) ? untrack_knob_names(name) : [[], []] # (player 1 has none)
        # (a scheduled block's time goes on: `at_bar(3) { untrack :clap }` took
        # it out up to half a bar early)
        time = start_time unless @session.old_points
        Session.with_context(session: @session, time: time) do
          @session.command("#{word} #{name.inspect}") do
            before = undo_state
            if arms.key?(name)
              disarm_now(name, @session.now)
              @session.note_undo_extra(self, before, undo_state)
            end
            # (a start that waits for a later bar never plays; and one whose stop
            # waits goes at the beat too)
            @session.cancel_starts(name) if @session.questions_names?
            if @session.playing_after_queue?(name) || @session.playing_now?(name)
              result = MB::Sound.send(:session_command, name, kind: :stop) { |s, _|
                s.remove(name, time: exact && start_time ? start_time : s.send(:launch_time, LaunchPoint.on(:beat), [], default: nil), fade: Session::Fades::DECLICK)
              }
            end
            # (so `resume` doesn't bring back a player without its track)
            @session.let_go(name) if @session.questions_names?
            if tr
              removal.restore_undo_state(nil)
              @session.note_undo_extra(removal, tr, nil)
            end
            # (his answer before live knobs M4: untrack clears the track's
            # knobs, so a new track of the name starts from its own values;
            # its sound keeps its own, which its graph reads until it stops)
            # (the fader and pan stay, without what moved them: a cable on one
            # played on for the next track of the name, its amount gone)
            strip_cables(name).each { |path| @session.unwire_param(path, start_time: time) }
            @session.drop_knobs(knobs.reject { |n| @session.sound_knob?(n) || !@session.knobs.key?(n) })
            @session.drop_bindings(knobs)
            @session.drop_container(name, keep: kept) if name.is_a?(Symbol)
          end
        end
        result.nil? ? true : result
      end

      # The paths of the live cables on the strip of +name+ (its level, automation
      # level, key level, and pan).
      def strip_cables(name)
        nm = Session::Name
        [nm.level(name), nm.auto(name), nm.key(name), nm.pan(name)].flat_map { |n| (@session.knobs[n]&.cables || []).map { |cb| nm.join(n, cb.name).to_sym } }
      end
      private :strip_cables

      # True, saying why, for what `untrack` refused before it took out
      # whatever has the name: a player (+tr+ nil) and an armed track.
      def refused_before?(name, tr)
        return false if tr && !arms.key?(name)
        MB::Sound.live_error(ArgumentError.new(tr ? "untrack #{name.inspect}: it is armed (disarm #{name.inspect} first)" : "untrack: no track #{name.inspect}#{track_hint}"))
        true
      end
      private :refused_before?

      # What `untrack`, `unplay`, or `unbus` (+word+) says when nothing has
      # +name+: the near names of what there is.
      def nothing_named(word, name)
        names = (tracks.keys + @session.bus_names + @session.players.keys + @session.stopped.keys).uniq
        near = Arrangement.near_names(name, names)
        "#{word}: nothing is named #{name.inspect}" + (near.empty? ? track_hint : " (did you mean #{near.map(&:inspect).join(' or ')}?)")
      end
      private :nothing_named

      # The names of the scenes that give track +name+ a value.
      def scenes_with(name) = @mutex.synchronize { @scenes.values.select { |sc| sc.values.is_a?(Hash) && sc.values.key?(name) }.map(&:name) }

      # Up to two of +names+ spelled like +name+, for a question.
      def self.near_names(name, names)
        return [] unless name.is_a?(Symbol)
        DidYouMean::SpellChecker.new(dictionary: names.grep(Symbol).map(&:to_s)).correct(name.to_s).first(2).map(&:to_sym)
      end

      # The Session knobs #untrack takes out with track +name+ (and
      # Session#unbus with a bus): those named
      # under it (its cells, panel, and `knob :"name/x"` knobs), but not
      # its strip's (level, automation level, key level, pan: they stay
      # with the name, like its mute and routes).  Returns them, and those that
      # stay: knobs other players read, and knobs the scenes name.
      def untrack_knob_names(name)
        own = @session.knobs.keys.select { |kn|
          next false unless kn.is_a?(Symbol) && Session::Name.under?(kn, name)
          nm = Session::Name[kn]
          !(nm.owner == name && nm.strip?)
        }
        return [[], []] if own.empty?
        read = knobs_used_outside(name)
        own.partition { |kn| !read.include?(kn) }
      end

      # The undo participant of #untrack: puts track +name+ back (a Track)
      # or takes it out (nil), its name claimed or freed.
      class TrackRemoval
        attr_reader :name

        def initialize(arrangement, session, name)
          @arrangement = arrangement
          @session = session
          @name = name
        end

        def restore_undo_state(track)
          @arrangement.send(:put_track, @name, track)
          track ? @session.names.claim(@name, :track) : @session.names.release(@name)
        end
      end

      # The scenes (a Hash from name to Scene).
      def scenes
        @mutex.synchronize { @scenes.dup }
      end

      # Defines (or redefines) a track named +name+: with a block, a patch
      # that builds the track's graph from the clip it plays (so scenes and
      # `bg :name, clip` can give it clips); otherwise a +graph+ to play.
      # +q:+ is the track's launch quantization (the set's #quant if nil),
      # and +fade:+ a fade in bars for its starts and stops.  Returns the
      # name.
      #
      # +lead:+ plays the track early (maintainer, 2026-10-11: "Slow pads
      # sometimes need to lead the beat because of their slow attack"):
      # its clips' notes sound that much before the timeline, and its
      # launches, swaps, and stops land that much early, so a slow attack
      # peaks on the downbeat.  Bars (plain numbers), a Duration, a Length,
      # or :attack (the attack time of the patch's amplitude envelope, the
      # longest `amp_env` attack in its graph, else the longest envelope
      # attack; measured each time the patch is built), or attack times
      # like any other unit: `1.attack` is :attack, `0.5.attack` half of it
      # (Numeric#attack, Length::Attack; maintainer, 2026-10-11: "Might be
      # good to have a fractional lead amount on the attack as well" and
      # "What about lead: 0.5.attack so attack is like any other time
      # unit?": half a slow swell before the beat, half after), capped at
      # +lead_max:+ (default ATTACK_LEAD_MAX, 1 bar: a 4 s pad attack
      # would lead by 2 bars at 120 BPM, starting before the previous
      # section's last bar; bars, a Duration, or a Length; `tracks` says
      # "capped").  +nudge:+ moves its
      # notes by a fixed time (a Length or Duration; negative pushes them
      # early for urgency, positive pulls them late to relax, like a
      # drummer's backbeat: `nudge: 6.ms`).  Both apply to clip-driven
      # graphs (MIDI::ClipSource#ahead).
      #
      #     track(:bass, q: 1) { |c| c.tone.saw.lp4(800) * c.amp_env }
      #     track :pad, pad_graph
      #     track(:pad, lead: :attack) { |c| c.synth { |v| v.hz.saw * v.amp_env(1.5, 1, 0.8, 2) } }
      #     track(:swell, lead: :attack, lead_max: 2) { |c| c.synth { |v| v.hz.saw * v.amp_env(4, 1, 0.8, 2) } }
      #     track(:pad, lead: 0.5.attack) { |c| ... }   # half the attack before the beat
      #     track(:drums, nudge: 5.ms) { |k| tr808(k) }
      #
      # +send:+ (bus name => level), +pre_send:+ and +pre_mute_send:+ (the
      # same, pre-fader and pre-mute), and +to:+ (a bus for the track's main
      # out, or :master) set the track's routing (see Session::Buses#route;
      # left as they are when not given):
      #
      #     track(:keys, send: { verb: -12.db }) { |c| c.synth { |v| v.hz.triangle * v.amp_env } }
      #     track(:lead, pre_send: { verb: -6.db }) { |c| ... }   # `level :lead, 0` keeps feeding it
      #     track(:kick, to: :drums) { |k| tr808(k) }
      #
      # +clock:+ plays the track's clips on a clock (a clock's name, a
      # Tempo, a Rational ratio, or a loop period; see MB::Sound::Clock):
      # every clip a scene, `bg`, or `launch` gives it (clips with a clock
      # of their own keep theirs).  A graph track's clips and loops are
      # clocked once.
      #
      #     track(:bowl, clock: :tide) { |c| c.trigger.resonate(:bowl) }
      #
      # +trigger: true+ makes it a trigger track (SidechainMethods#sidechain): heard
      # only by readers such as `duck(:name)`, never mixed (see
      # Session::Buses#route); +to:+ and +send:+ don't apply.
      #
      # +level:+ and +pan:+ set the track's fader (its base level) and pan
      # as Session::Faders#level and #pan do (track-strip-2; the
      # maintainer, 2026-12-06: "Options on track make sense for saved
      # formats; also want the standalone commands for my own use"): at
      # the definition (now; without a glide while nothing of the track was
      # heard), journaled and undoable like the commands; left as they are
      # when not given.  Set documents save a track's level and pan here.
      #
      #     track :pad, :tape_pad, level: -11.6.db, pan: -0.3
      #
      # +at:+, +on:+, and +in:+ (LaunchPoint) say where a playing track's new
      # sound or graph lands, in place of its launch quantization.  What the
      # track is changes now, as with any line that waits for its bar.
      def track(name, *values, q: KEEP, fade: KEEP, lead: KEEP, nudge: KEEP, lead_max: KEEP, to: nil, send: nil, pre_send: nil, pre_mute_send: nil, clock: KEEP, trigger: false, fx: KEEP_FX, level: nil, pan: nil, at: nil, on: nil, in: nil, &patch)
        point = LaunchPoint.of(binding) or return nil
        raise ArgumentError, "Track names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
        # (a track defined again keeps its own settings unless given: what
        # isn't the instrument stays, the maintainer, 2026-12-06: "Keep
        # whatever isn't instrument-specific"; an attack lead is derived
        # again from the new instrument when it builds, a fixed one kept
        # and said: #kept_lead_notice)
        was = @mutex.synchronize { @tracks[name] }
        lead_kept = lead.equal?(KEEP) && !was&.lead.nil?
        q = was&.q if q.equal?(KEEP)
        fade = was&.fade if fade.equal?(KEEP)
        lead_max = (lead.equal?(KEEP) ? was&.lead_max : nil) if lead_max.equal?(KEEP)
        lead = was&.lead if lead.equal?(KEEP)
        nudge = was&.nudge if nudge.equal?(KEEP)
        clock = was&.clock if clock.equal?(KEEP)
        level = Decibels.typed_gain(level, 'level')
        @session.check_level_value(level) unless level.nil?
        @session.check_pan_value(pan) unless pan.nil?
        values = track_values(name, values, patch) or return nil
        unless fx.equal?(KEEP_FX)
          begin
            fx = Fx.chain(fx, track: name)
          rescue Fx::Error => e
            return MB::Sound.live_error(e)
          end
          fx = nil if fx.empty?
          raise ArgumentError, Fx.graph_track_message("track #{name.inspect}, fx:", name, values[0]) if fx && values[0]
          raise ArgumentError, Fx.midi_track_message("track #{name.inspect}, fx:", name) if fx && values[3].is_a?(MIDI::Destination)
        end
        graph, clip, entry, voice = values
        # (a MIDI out whose name matched several ports changes nothing: the
        # maintainer's `track :drums, midi_out('KRONOS')` made a silent
        # track after the Ambiguous warning, as if it half worked; one whose
        # port is missing still makes the track, as set documents loading
        # on another machine need, and says so; fixes-24)
        if voice.is_a?(MIDI::Destination) && voice.lookup
          return MB::Sound.live_error(ArgumentError.new("track #{name.inspect} wasn't changed: #{voice.to_ruby} matches several ports (listed above); give one of the names shown")) if voice.lookup == :ambiguous
          warn "track #{name.inspect} plays nothing: #{voice.to_ruby} #{voice.lookup == :not_found ? 'found no port (above)' : "didn't open its port (above)"}; give the track line again once the port is there (midi_ports :out lists them)" unless NoDevices.unsaid?
        end
        # (an older set's or take's line: the tuning the sound had then)
        entry = Library::Former.entry(entry) if entry
        patch = InstrumentPatch.patch(entry) if entry
        # (a sampler instrument plays the track's clips: InstrumentPatch.voice?)
        patch = InstrumentPatch.voice_patch(voice) if voice
        font_notice(name, voice) if voice.is_a?(Sampler::SF2::Font)
        kept_lead_notice(name, lead, was, entry || voice) if lead_kept
        check_quant(q) if q
        lead = 1.attack if lead == :attack
        check_offset(:lead, lead) unless lead.is_a?(Length::Attack)
        check_offset(:nudge, nudge)
        check_offset(:lead_max, lead_max)
        raise ArgumentError, "lead_max: caps an attack lead (lead: :attack or 0.5.attack; got lead: #{lead.inspect})" if lead_max && !lead.is_a?(Length::Attack)
        raise ArgumentError, "nudge: takes a Length or Duration (e.g. 5.ms; got #{nudge.inspect})" if nudge.is_a?(Numeric)
        clock = Sequence::Clocked.check_name(clock) if clock.is_a?(Symbol)
        clock = MB::Sound::Clock.coerce(clock) unless clock.nil? || clock.is_a?(Symbol)
        graph = Sequence::Clocked.apply(graph, clock) if graph && clock
        # (a graph wider than the mix: Session#wide_graph_message; a patch's
        # build is checked below, PatchCheck#wide_error)
        if graph.respond_to?(:outputs) && @session.wide_graph?(graph.outputs.length)
          return MB::Sound.live_error(Session::WideGraph.new(@session.wide_graph_message("track #{name.inspect}", graph.outputs.length) + '; nothing was changed'))
        end
        patch = Arrangement.counted(patch, track: name, session: @session) if patch
        # (a playing track given an instrument is built for its rebuild)
        playing = entry && @mutex.synchronize { @tracks[name] }&.patch? && @session.playing_after_queue?(name)
        landings = {}
        had = @mutex.synchronize { @tracks[name] }
        prior = InstrumentPatch.entry_of(had&.patch)
        # (another instrument, or the same one given other settings on its line,
        # L.kit.tr909.tune(-2) after .tune(-6), is a sound with knobs of its own,
        # each starting at its number: Session::Sounds; the maintainer,
        # 2026-10-30: "Always reset")
        # (not a save's, which plays the entry it wrote, the sound that plays
        # now)
        was_sound = had && @session.container_track(name)
        same = InstrumentPatch.same_instrument?(prior, entry)
        sound = if entry && had && !(same && prior.given == entry.given) && !was_sound.same_sound?
                  # (his answers, 2026-12-21/22: live cables go with the sound,
                  # and stay for the same instrument with other settings)
                  Session::Container.new(@session, name, inner: was_sound.inner, after: was_sound, cables: same, lines: TrackKnobs.loading?)
                end
        # (else the sound changes in place: its routes and numbers before, for
        # undo; #sound_change)
        state = was_sound.sound_state if was_sound && !sound
        # (its lp4s' drive sits where this code was written for; undone with
        # the sound)
        drive_was = if sound then sound.drive_mode = Filter::FourPole.given_drive_mode
                    elsif patch || entry then take_drive_mode(name, had)
                    end
        # (the document loading now: its lines for the knobs there already)
        @session.land_lines(name) if TrackKnobs.loading? && !sound
        # (not playing, its knobs turn at once, in the line's command below, so
        # undo turns them back)
        # (a patch block too: one that plays another instrument, L.inst.pulse_bass.(it),
        # gives the panel its numbers and ranges)
        defer = if sound then ->(&b) { @session.with_new_sound(sound) { b.call } }
                elsif patch && had&.patch? then ->(&b) { TrackKnobs.deferring(landings) { b.call } }
                else ->(&b) { b.call }
                end
        # Built once now, so a broken patch fails here (see PatchCheck); a
        # playing track's new instrument is built for its rebuild, which
        # takes that build (PatchCheck#check_build: built once, not twice)
        source = clip || @mutex.synchronize { @tracks[name]&.clip }
        # (or the clip a play inside #building_for gives it next: `design`)
        ahead = @build_for if patch && !playing && @build_for&.first == name
        source = ahead[1] if ahead
        # (a synth that only the keys play is rebuilt for its silent clip)
        rest = silent_source(name, source, entry) if playing && source && resting?(name)
        # (the same line again carries the running state, and so does any
        # patch block: PatchCheck#carry_check)
        again = patch && had&.patch? && had.clip && source && !sound && @session.playing_after_queue?(name) ? (rest ? silent_carry(name, rest) : carry_check(name, source, line: !clip.nil?)) : nil
        # (the effect insert stays through a new instrument or patch unless
        # fx: is given; checked with it: PatchCheck)
        kept = fx.equal?(KEEP_FX) ? (patch && !voice.is_a?(MIDI::Destination) ? had&.fx : nil) : fx
        hint = "its effects stay through a new #{entry || voice ? 'instrument' : 'patch'}: give fx: with it (fx: :off) or change them first (fx #{name.inspect}, ...)" if fx.equal?(KEEP_FX) && kept
        made = [] # (the knobs the new patch makes or reuses: TrackKnobs.collecting)
        for_play = nil # (the check's build, for the play to come: PatchCheck#check_ahead)
        ok = nil
        build_reads = nil # (the build knobs the new build reads: #unread_track_knobs)
        knobs_before = @session.knobs.keys
        # (a redefinition's kinds and ranges for the knobs there land with it)
        specs = @session.start_ahead(knobs_before) if had && !sound
        raise ArgumentError, "A trigger track's sound goes only to its readers (duck(#{name.inspect})); it takes no to: or send:" if trigger && (to || send || pre_send || pre_mute_send)
        begin
          TrackKnobs.collecting(made) {
            build_reads, ok = reading_build_knobs(name) {
              defer.call {
                check = -> {
                  if again && rest then carry_reach(name) { check_silent(name, patch, again[0], source, fx: kept, hint: hint, carry: again[1]) }
                  elsif again then carry_reach(name) { check_build(name, patch, again[0], fx: kept, hint: hint, carry: again[1]) }
                  elsif rest then check_silent(name, patch, rest, source, fx: kept, hint: hint)
                  elsif (playing || ahead) && source then check_build(name, patch, source, fx: kept, hint: hint)
                  elsif source.nil? && patch && !playing && !sound && check_rest(name, patch, kept) then true # (#ready takes it)
                  elsif entry && source && !sound && keepable?(entry, kept) && !TrackKnobs.loading? # (a document's knob lines come after its track's)
                    passed, for_play = check_ahead(name, patch, source, fx: kept, hint: hint)
                    passed
                  else check_patch(name, patch, source, fx: kept, hint: hint)
                  end
                }
                sound ? check.call : landing_builds(name, nil, &check)
              }
            }
          }
        rescue PatchCheck::PatchError => e
          forget_failed_build(name, knobs_before, had, drive_was, aside: sound)
          note_failed_track(name, e)
          raise
        end
        unless ok
          forget_failed_build(name, knobs_before, had, drive_was, aside: sound)
          return note_failed_track(name, @last_patch_error)
        end
        @mutex.synchronize { @failed_tracks.delete(name) }
        # (the knobs named under the track that its new patch doesn't read:
        # dropped with the redefinition, one undo step; take-friction-2)
        # (a new sound's own don't count: those of the sound before go with it)
        unread = had&.patch? && patch ? unread_track_knobs(name, checked_build&.graph || @checked_graph, clip || had.clip, build_reads, loose: !!sound) - made : []
        unread -= still_drummed(name, unread, checked_build&.graph || @checked_graph) unless !playing || sound || unread.empty?
        # (and the knobs the new patch made: undo takes them out with it)
        # (its own names only: a knob another thread made meanwhile, a learn
        # or the next scene's, isn't the swap's)
        fresh = had&.patch? && patch ? (@session.knobs.keys - knobs_before).select { |kn| kn.is_a?(Symbol) && Session::Name.under?(kn.name, name) } : []
        seen = checked_build&.graph || @checked_graph
        @checked_graph = nil
        begin
          unless @session.names.claim(name, :track)
            forget_failed_build(name, knobs_before, had, drive_was, aside: sound)
            return nil
          end
          if trigger || @session.trigger_track?(name)
            routed = @session.trigger_state(name)
            @session.route(name, trigger: !!trigger)
          end
          # (checked here, in place with the command below: at its launch point)
          routing = to || send || pre_send || pre_mute_send ? @session.plan_route(name, to: to || :keep, send: send, pre_send: pre_send, pre_mute_send: pre_mute_send) : nil
        rescue Session::Buses::RouteLoop => e
          # (said in live mode, and the track goes on without its new routing)
          MB::Sound.live_error(ArgumentError.new(e.message))
        rescue StandardError
          # (refused after its build, `to:` a bus that isn't there: nothing changes)
          @session.take_back_trigger(name, routed) if routed
          forget_failed_build(name, knobs_before, had, drive_was, aside: sound)
          raise
        end

        tr = nil
        old = nil
        before = had && undo_state
        @mutex.synchronize {
          old = @tracks[name]
          # (a graph has no use for an instrument's clip, which is laid by for
          # the next instrument)
          had_clip = old&.clip || old&.laid_by
          tr = @tracks[name] = Track.new(name: name, patch: patch, graph: graph, q: q, fade: fade, clip: clip || (graph ? (old&.clip unless old&.patch) : had_clip), laid_by: (had_clip if graph), lead: lead, nudge: nudge, ahead: 0r, lead_max: lead_max, capped: false, clock: clock, clocked: nil, trigger: !!trigger,
                                         fx: kept)
          tr.arrangement = self
        }
        # (accepted: what the build made of the Session's knobs is its sound's; a
        # new sound's with its command: Session::Sounds#take_sound)
        @session.container?(name)&.take_in! unless sound
        set_ahead(tr, graph) if graph || !lead.is_a?(Length::Attack)
        # (what the new code makes of the cells there: in the line's command,
        # so undo turns those numbers back too)
        settled = !(old && patch) || !!sound
        settle = lambda { |time = nil, after = nil|
          next if settled

          settled = true
          settle_cells(name, time: time, after: after)
        }
        change = SoundChange.new(sound: sound, was: was_sound, state: state, landings: landings, unread: unread, fresh: fresh, routing: routing, line: clip ? :clip : :code, to_come: clip && (old&.clip || old&.laid_by))
        heard = @session.playing_after_queue?(name)
        rebuilt = patch && old&.patch? && (tr.clip || resting?(name)) && heard
        there = resolve(tr.q || @quant, tr, point) if heard && point.given? # (where all of the line lands)
        line = lambda {
          @session.note_trigger(name, routed) if routed && old
          if graph
            names = @session.knobs.keys
            graph_container(name, graph)
            @session.note_made_knobs(@session.knobs.keys - names) if old # (undo takes them out)
          end
          # (the strip's level and pan: Session::Faders, as the commands set them)
          strip = [(@session.level(name, level, start_time: there) unless level.nil?), (@session.pan(name, pan, start_time: there) unless pan.nil?)]
          # (an armed track's monitor and a cued track's copy are rebuilt at the
          # end of the command: BuildCopies#sync_copies)
          if rebuilt && entry
            defer.call { change_instrument(tr, entry, before, change, point, &settle) }
          elsif rebuilt
            # A redefined patch block rebuilds the playing graph, carrying its
            # state where it can and spilling over the rest (carry-1; the
            # maintainer, 2026-10-30: "Immediately or within 1 beat if working
            # on sound design; at the launch point if working from cue")
            defer.call { redefine_patch(tr, before, change, point, &settle) }
          elsif old
            redefine_unheard(tr, before, change, there, &settle)
            # (a graph plays on through a line without a time)
            replace_player(tr, point) if heard && point.given? && (tr.graph || tr.clip)
          else
            @session.apply_route(routing) if routing
            take_over_player(tr, point) if heard
          end
          # (a redefined instrument: its container keeps the edits a re-run
          # keeps and says what it couldn't; live knobs M1a)
          settle.call
          strip_last(strip.grep(Session::Changes::Change))
        }
        # The line is one undo step, its level and pan too, whatever the track
        # is and whether it plays: without one, undo reached past it to the
        # command before, a `bg`, and stopped the track.  (A new track's isn't
        # a step yet: there is no line before it to go back to.)
        if old || heard
          @session.command(rebuilt && entry ? "track #{name.inspect} -> #{entry.head_path}" : "track #{name.inspect}#{' redefined' if old}", &line)
        else
          line.call
        end
        ready(tr)
        # (its `bg` takes the build the check made)
        keep_build(name, for_play) if for_play && !@session.playing_after_queue?(name)
        slur_hint(name, tr.clip, seen) if tr.patch?
        name
      ensure
        @session.stop_ahead(specs) if specs
        drop_checked_build unless ahead
        # (after the kept build's: one for a play to come is wired too)
        # (a build kept by an earlier line of the track goes first, also where
        # this one was refused: its voices are among those let go, and played
        # then, their cables would answer no `unwire` or `mute`)
        unless ahead || (for_play && @kept_builds[name]&.first.equal?(for_play))
          @mutex.synchronize { @kept_builds.delete(name) }
          @session.prune_cable_voices(name)
        end
      end

      # Track +tr+'s line typed again while its graph isn't rebuilt: it doesn't
      # play, or it plays a graph (the one there plays on).  +before+ is the
      # Set state before it, +change+ its SoundChange, +at+ where its new graph
      # takes over (nil: where it is launched next).
      def redefine_unheard(tr, before, change, at = nil)
        name = tr.name
        if tr.patch?
          # (not playing: the knobs take their values now, or where a stop on
          # its way ends the sound still heard)
          at ||= @session.stopping_at(name)
          @session.take_sound(name, change.sound) if change.sound
          land_change(name, change, at)
          yield(at)
          @session.land_specs(at)
        end
        @session.note_undo_extra(self, before, undo_state)
        sound_change(name, change.state)
        @session.apply_route(change.routing, time: at) if change.routing
      end
      private :redefine_unheard

      # Puts +turns+ (the fader's, by a track's line) after the running
      # command's other changes, so undo takes them back last: a take saved
      # when undo left them alone has the others' landings in this order.
      def strip_last(turns)
        return if turns.empty?
        changes = Session.context&.command&.changes or return
        turns.each { |t| changes << t if changes.reject! { |c| c.equal?(t) } }
      end
      private :strip_last

      # Track +name+'s cells after a redefinition of it (see #track).
      #
      # (an undesigned track's panel is its knobs, whose values TrackKnobs
      # carries: the cells only learn the new code's numbers; a track design
      # didn't open keeps its panel's values that way while its inner
      # numbers follow the re-run rules, live knobs M3b)
      #
      # +time+ is where the new code's graph lands, and the numbers it
      # changed with it (now when nil), +after+ its start
      # (Session#turn_with_sound).
      def settle_cells(name, time: nil, after: nil)
        c = @session.container_track(name) or return
        if c.inner then Session::Container.say(c.rerun!(panel: @session.designed_track?(name) ? nil : :carry, defer: true)).land(@session, time, after: after)
        else c.sync!
        end
      end
      private :settle_cells

      # Track +name+'s graph (one typed at the console: `track :g,
      # 220.hz.saw.lp4(900)`) in its container: every declared number a
      # cell, as a named console player's (live knobs M1b; M1a's
      # Session::Container rules: only live, never a graph document's
      # graph, a Synth's voices left as built).  Graph tracks in scripts
      # keep their numbers.
      def graph_container(name, graph)
        c = @session.container_track(name)
        return c unless MB::Sound.live? && !Session::Containers.document_in?(graph.respond_to?(:outputs) && !graph.respond_to?(:sample) ? graph.outputs : graph)

        c.inner = true
        Session::Container.say(c.define!(graph)).land(@session)
        @session.land_specs
        c
      end

      # The error for keywords #track doesn't take (+unknown+, for track
      # +name+): each with what was meant (a mixer word for the fader or
      # pan, Session::Knobs::FADER_WORDS, else did_you_mean over #track's
      # keywords), then the keywords it takes (track-strip-2).
      def self.track_keyword_message(name, unknown)
        keys = instance_method(:track).parameters.filter_map { |kind, n| n if kind == :key }.map(&:to_s)
        hints = unknown.map { |u|
          meant = Session::Knobs::FADER_WORDS[u.to_sym] || DidYouMean::SpellChecker.new(dictionary: keys).correct(u.to_s).first
          meant ? "#{u}: (did you mean #{meant}:?)" : "#{u}:"
        }
        "track #{name.inspect}: unknown keyword#{'s' if unknown.length > 1} #{hints.join(', ')}; track takes #{keys.map { |k| "#{k}:" }.join(', ')} " \
          "(its fader and pan: track #{name.inspect}, ..., level: -6.db, pan: 0.3)"
      end

      # A new track +tr+ named like a playing player that isn't a track (a
      # `bg :x, graph`) takes the name over (gen-ux-1 round 2; the
      # maintainer's take, 2026-11-21: `track(:x) { }` over a playing bg
      # graph returned :x while the graph played on): with something to
      # play (its graph, or its patch with a clip) it starts at its launch
      # point in place of the graph, as a scene's :on would; with nothing
      # yet (a patch, no clip) the graph plays on and the console says how
      # to go on.  +point+ is the line's own launch point.
      def take_over_player(tr, point = LaunchPoint::NONE)
        name = tr.name
        unless tr.graph || (tr.patch? && tr.clip)
          if MB::Sound.live?
            $stdout.puts "track #{name.inspect}: the graph playing as #{name.inspect} plays on until the track gets a clip (bg #{name.inspect}, clip) or it stops (stop #{name.inspect})"
          end
          return nil
        end

        $stdout.puts "track #{name.inspect}: takes over the graph playing as #{name.inspect} at its launch point" if MB::Sound.live?
        replace_player(tr, point)
      end

      # Starts track +tr+ in place of the graph playing under its name, at
      # +point+ (its launch quantization without one).
      def replace_player(tr, point)
        result = nil
        @session.command("track #{tr.name.inspect}") {
          before = undo_state
          time = (Session.context&.time unless point.given?) || resolve(tr.q || @quant, tr, point)
          result = start_track(tr, tr.clocked_clip(tr.clip), time, tr.fade, numbers: false)
          @session.note_undo_extra(self, before, undo_state)
        }
        result
      end
      private :replace_player

      # Runs the block with #track's check of a new instrument for track
      # +name+ (one that isn't playing) built for +clip+, the clip a play
      # in the block gives the track next, and kept for that play's build
      # to take (PatchCheck#check_build: `design` built the instrument
      # twice, once to check it on a test clip and once to play it, ~130
      # ms each for the init voice; fix-batch-1106).  A kept build nothing
      # took is dropped at the end (the random state put back).
      def building_for(name, clip)
        old = @build_for
        @build_for = [name, clip]
        yield
      ensure
        @build_for = old
        drop_checked_build
      end

      # The track's positional +values+ (see #track) sorted into [graph,
      # clip, entry]: a Clip or Kit (or a clip Entry) is the clip it plays,
      # an instrument Entry or a Symbol naming one is its instrument (see
      # InstrumentPatch), anything else its graph.  At most one of each,
      # and an instrument or graph, or the +patch+ block.  Nil (after
      # MB::Sound.live_error) for a value that can't be an instrument.
      def track_values(name, values, patch)
        graph = clip = entry = voice = nil
        values.each do |v|
          # (clip entries and clip generators give their clip; a
          # generator's clip plays on its entry's instrument unless the
          # track gets another: Library::Generators.instrument)
          if v.is_a?(Library::Entry) && v.kind == :clip && v.builder
            v = v.call
          end
          # (several library entries where one goes: L.inst.reese; sd-ux-fixes-1)
          raise ArgumentError, Library::Heads.several(v, "track #{name.inspect}") if v.is_a?(Library::Heads::Query)
          # (a generator's params the call left out become the track's
          # knobs, :"drums/energy": Library::Generators.track_clip)
          v = Library::Generators.track_clip(v, name, @session) if v.is_a?(Library::Entry) || v.is_a?(Sequence::Clip)
          if v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit)
            raise ArgumentError, "track #{name.inspect}: give it one clip (got two)" if clip
            clip = v
          elsif InstrumentPatch.voice?(v)
            raise ArgumentError, "track #{name.inspect}: give it one instrument (got two)" if entry || voice
            voice = v
          elsif InstrumentPatch.instrument?(v)
            raise ArgumentError, "track #{name.inspect}: give it one instrument (got two)" if entry || voice
            begin
              entry = InstrumentPatch.entry_for(v, track: name)
            rescue InstrumentPatch::Error => e
              return MB::Sound.live_error(e)
            end
          else
            raise ArgumentError, "track #{name.inspect}: give it one graph (got two)" if graph
            graph = v
          end
        end
        if clip && !graph && !entry && !voice && !patch && (inst = Library::Generators.instrument(clip))
          begin
            entry = InstrumentPatch.entry_for(inst, track: name)
          rescue InstrumentPatch::Error => e
            return MB::Sound.live_error(e)
          end
        end
        # (a clip alone plays as a graph, on what plays it: Playable.graph)
        graph, clip = clip, nil if clip && !graph && !entry && !voice && !patch
        raise ArgumentError, "track #{name.inspect}: give it an instrument or a graph, not both" if (entry || voice) && graph
        raise ArgumentError, "track #{name.inspect}: give it a sampler instrument or a patch block, not both (the block can play it: kit.sampler(c))" if voice && patch
        raise ArgumentError, 'Give a track a patch block or a graph, not both' if graph && patch
        raise ArgumentError, "track #{name.inspect}: give it an instrument or a patch block, not both" if entry && patch
        unless graph || patch || entry || voice
          if (tr = @tracks[name])
            # (sd-ux-fixes-1, the review's #30: `ruby track(:ghost)` on a
            # track with a patch; track(:name) alone defines, never reads)
            plays = (e = InstrumentPatch.entry_of(tr.patch)) ? "plays #{e.name}" : tr.patch ? 'has a patch block' : 'plays a graph'
            raise ArgumentError, "track #{name.inspect} #{plays}; track(#{name.inspect}) alone would define it again (with nothing).  " \
              "To see it: `ruby set` prints its track line (and the set), `design #{name.inspect}` shows its knobs, " \
              "`tracks` lists the tracks; to change it: track #{name.inspect}, L.inst..., or track(#{name.inspect}) { |clip| ... }"
          end
          raise ArgumentError, "Give track #{name.inspect} a patch block, an instrument, or a graph (track #{name.inspect}, L.inst.dnb.dnb_reese; " \
            "track(#{name.inspect}) { |clip| ... }; track #{name.inspect}, riff, :dnb_reese)"
        end
        [graph, clip, entry, voice]
      end

      # Rebuilds playing track +name+ so its inner parameters open now
      # (`design :bass` on a track already playing whose inner numbers
      # aren't cells yet, Session::Containers.every_track switched off:
      # Session#container_track! takes effect from a build on), carrying
      # its state: one Session#command, one undo step.  Returns the
      # Change, or nil when the track isn't there.
      def open_inner(name)
        tr = @mutex.synchronize { @tracks[name.to_sym] } or return nil
        before = undo_state
        @session.command("design #{tr.name.inspect}") {
          c = rebuild_track(tr, LaunchPoint::NONE, nil, carry: true, spill: true)
          @session.note_undo_extra(self, before, undo_state)
          c
        }.first
      end

      # Rebuilds track +tr+'s playing graph for its redefined patch block
      # (see #track): one Session#command, one undo step.
      # +change+ (a SoundChange) has the numbers an instrument it calls gives
      # the panel.
      def redefine_patch(tr, before, change, point = LaunchPoint::NONE)
        @session.command("track #{tr.name.inspect} redefined") {
          c = rebuild_track(tr, point, nil, carry: true, spill: true, line: change.line, to_come: change.to_come)
          land_change(tr.name, change, c&.time, after: c)
          yield(c&.time, c)
          @session.land_specs(c&.time, after: c)
          @session.note_undo_extra(self, before, undo_state)
          sound_change(tr.name, change.state)
          @session.apply_route(change.routing, time: c&.time, after: c) if change.routing
        }
      end

      # What a track's line makes of its sound (see #track): the new +sound+ (a
      # Session::Container with knobs of its own) in place of +was+; or, +sound+
      # nil, the one there changed in place, +state+ what it was
      # (Container#sound_state) and +landings+ ({ knob => value } from
      # TrackKnobs.deferring) the numbers its panel takes.  +unread+ are the names of the Session's knobs that the
      # new patch doesn't read, +fresh+ of those it made, +routing+ the
      # Session's plan for the to: and sends the line gives (nil for none).
      # +line+ is what it gives of the clips (#start_track), and +to_come+ the
      # clip the track had, which may be queued for later.
      SoundChange = Data.define(:sound, :was, :state, :landings, :unread, :fresh, :routing, :line, :to_come)

      # Track +tr+, playing, was given a new instrument (+entry+): built
      # again with its clip at its launch point (or +point+), keeping its routing (one
      # Session#command: journaled, one undo step; +before+ is the Set state
      # before the redefinition).  A new sound (+change+, a SoundChange) is the
      # track's from here and heard there; the one before spills.  The same
      # instrument again (a new version of a fit patch, retune;
      # InstrumentPatch.same_instrument?) carries the running state where it
      # maps, as a redefined patch block does.
      def change_instrument(tr, entry, before, change, point = LaunchPoint::NONE)
        @session.command("track #{tr.name.inspect} -> #{entry.head_path}") {
          @session.take_sound(tr.name, change.sound) if change.sound
          c = rebuild_track(tr, point, nil, carry: change.sound.nil?, spill: true, line: change.line, to_come: change.to_come)
          time = c&.time || resolve(tr.q || @quant, tr, point)
          land_change(tr.name, change, time, after: c)
          yield(time, c)
          @session.land_specs(time, after: c)
          @session.note_undo_extra(self, before, undo_state)
          sound_change(tr.name, change.state)
          @session.apply_route(change.routing, time: time, after: c) if change.routing
        }
      end

      # What the line of track +name+ gives and takes (+change+, a SoundChange),
      # in the running command.  A sound changed in place takes the panel's
      # numbers at +time+ (now when nil) with +after+, the start of its graph; a
      # new one goes on with the knobs that more than the old one uses.
      def land_change(name, change, time, after: nil)
        TrackKnobs.land(@session, change.landings, time, after: after)
        gone, kept = change.sound ? share_outside_knobs(name, change.was, change.sound) : [{}, []]
        # (its live cables go with it, but for those the new one took:
        # Container#knob_made)
        cables = change.sound ? change.was.live_cables.reject { |k, cb| kept.include?(k.name) || change.sound.table[k.name]&.cable(cb.name) } : []
        drop_track_knobs(name, change.unread, change.fresh, gone: gone, cables: cables.map { |k, cb| Session::Name.join(k.name, cb.name) })
      end
      private :land_change

      # Has +sound+, the new one of +name+, go on with the knobs of +was+, the one
      # before, that it has none of and that more than +was+ uses.  Returns
      # those that go ({ name => knob }), and the names of those that stay.
      def share_outside_knobs(name, was, sound)
        gone = was.table.except(*sound.table.keys)
        kept = outside_knobs(name, gone)
        kept.each { |n| @session.share_knob(gone.delete(n), sound) }
        [gone, kept]
      end

      # Those of +knobs+ ({ name => knob }, of the sound track +name+ had) that
      # more than the sound uses: other players read them, a scene names them, a
      # controller moves them; and the amounts of their cables.  They stay by
      # their names (Session::Sounds#share_knob).
      def outside_knobs(name, knobs)
        return [] if knobs.empty?
        used = knobs_used_outside(name)
        kept = knobs.keys.select { |n| used.include?(n) || controlled?(knobs[n]) }
        kept | kept.flat_map { |n| knobs[n].cables.map(&:amount).grep(GraphNode::Knob).map(&:name) }.select { |n| knobs.key?(n) }
      end
      private :outside_knobs

      # The names of the knobs that players other than track +name+ and its
      # copies read, and those the scenes name.
      def knobs_used_outside(name)
        @session.knob_readers.reject { |p, _| p == name || Session::Name.under?(p, name) }.values.flatten + scene_knob_names
      end
      private :knobs_used_outside

      # Notes in the running command that track +name+'s sound changed:
      # +sound+ is its container's state before it
      # (Session::Container#sound_state), so undo brings back the routes,
      # ranges, and written numbers of the sound it brings back.
      def sound_change(name, sound)
        c = sound && @session.container?(name) or return
        @session.note_undo_extra(c.sound_step, sound, c.sound_state)
      end
      private :sound_change

      # The knobs named under track +name+ (:"bass/cutoff") that +graph+,
      # the build of its new patch (PatchCheck), doesn't read, which a
      # redefinition drops (less the knobs the patch made or reused while
      # building, TrackKnobs.collecting, which #track takes away) (take-friction-2; the maintainer, 2026-12-14:
      # "New patch drops them"; before, `track :bass, L.inst.house_bass`
      # then a block not reading its knobs left them in `knobs`, turning
      # unheard).  Kept: knobs the build reads (readers, and build knobs
      # its patch reads while building), knobs +clip+ reads (a steered
      # generator's), knobs other players read (not the track's own copies
      # on CUE or an armed monitor, which are rebuilt from the new patch),
      # the track's strip knobs (level, pan, key, auto), knobs a scene
      # names, knobs following a MIDI controller (#controlled?), and knobs
      # the loading document's knob lines made (TrackKnobs.owning).  Nothing when the build is unknown (a probe build that
      # didn't fit the patch).
      #
      # +build_reads+ are the build knobs the new build read (see
      # BuildKnobs#reading_build_knobs); nil counts every build knob a
      # build of the track ever read (#build_knobs_of).  A live cable's
      # amount knob stays while the knob its cable moves stays.  Before
      # (knobs fixes 3, his second hardware test, cause O), the init
      # voice's build knob `sync` and the cable amounts survived an
      # instrument swap (the amounts one swap more), shifting the KRONOS
      # sliders by one.
      #
      # With +loose+ (a new sound) only those the sound before doesn't own: an
      # effect's, a clip's, the user's.
      def unread_track_knobs(name, graph, clip, build_reads = nil, loose: false)
        return [] unless graph
        own = @session.knobs.filter_map { |kn, k| kn if kn.is_a?(Symbol) && Session::Name.under?(kn, name) && !@session.track_strip_knob?(kn) && !(loose && k.sound) }
        return [] if own.empty?

        read = knob_names_in([graph]) + (build_reads || build_knobs_of(name))
        read += knob_names_in(clip.param_nodes) if clip.respond_to?(:param_nodes)
        read += knobs_used_outside(name)
        # (the user's: a set document's knob lines while it loads, and
        # knobs that follow a MIDI controller, learned, bound, or waiting
        # to learn; take-friction-3)
        # (a rack's: the build's own aren't named after their use yet)
        uses = rack_uses_in(graph)
        in_rack = ->(k) { !uses.empty? && (use = @session.racks.use_of(k)) && uses.include?(use) }
        kept = ->(kn) { read.include?(kn) || in_rack.(@session.knob_named(kn)) || TrackKnobs.owned?(kn) || controlled?(@session.knob_named(kn)) }
        # (a live cable's amount rides on the knob the cable moves: kept
        # while that knob is, for a cable that waits for its bar too; live
        # knobs M1a)
        # (the track's level and pan stay whatever sound it has)
        stays = ->(kn) { @session.track_strip_knob?(kn) || kept.(kn) }
        strip = @session.knobs.keys.select { |kn| kn.is_a?(Symbol) && Session::Name.under?(kn, name) && @session.track_strip_knob?(kn) }
        amounts = (strip + own.select(&kept)).flat_map { |kn| (@session.knob_named(kn)&.cables || []).filter_map { |cb| cb.amount.is_a?(GraphNode::Knob) ? cb.amount.name : nil } }
        amounts += @session.cable_amounts(@session.waiting_wires(name).filter_map { |k, cb, _| cb if stays.(k.name) })
        own.reject { |kn| kept.(kn) || amounts.include?(kn) }
      end

      # Those of +unread+ (see #unread_track_knobs) that belong to drums which
      # play on: a kit's line typed again with a grid that drops a drum
      # (+graph+, its build) lets the one struck before the landing ring out.
      def still_drummed(name, unread, graph)
        kits = ->(g) { LiteralBinding.nodes(Array(g)).grep(Drums::Kit).to_h { |k| [k.machine, k.voices.keys] } }
        new = kits.(graph)
        gone = kits.(@session.player_graph(name)).flat_map { |m, voices| new.key?(m) ? voices - new[m] : [] }
        return [] if gone.empty?

        parts = (gone + Drums::KIT_PARTS).map(&:to_s)
        unread.select { |kn| parts.include?(Session::Name[kn].parts[1].to_s) }
      end
      private :still_drummed

      # True if knob +k+ follows a MIDI controller (learned, bound, or
      # declared) or is waiting to learn one.
      def controlled?(k) = !k.nil? && (!k.cc.nil? || k.learning?)

      # The rack knobs that +graph+ reads, as [rack name, short name].
      def rack_uses_in(graph)
        LiteralBinding.nodes(Array(graph)).filter_map { |n|
          k = n.is_a?(GraphNode::Knob::Reader) ? n.knob : n
          [k.rack_knob.rack_name, k.rack_knob.knob] if k.is_a?(GraphNode::Knob) && k.rack_knob&.rack_name
        }.uniq
      end

      # The names of the Session knobs read by +nodes+ and the graphs
      # behind them.
      def knob_names_in(nodes)
        LiteralBinding.nodes(Array(nodes)).each_with_object([]) { |n, names|
          if n.is_a?(GraphNode::Knob::Reader) then names << n.knob.name
          elsif n.is_a?(GraphNode::Knob) then names << n.name
          elsif n.is_a?(GraphNode::Declared) then n.delivered_cells.each { |k| names << k.name } # (a switch's, which hands its choice over: no reader)
          end
        }.uniq
      end

      # The knob names the scenes give values (:"bass/cutoff" =>, and a
      # track hash's params, `bass: { cutoff: 900 }`).
      def scene_knob_names
        @mutex.synchronize { @scenes.values.map(&:values) }.flat_map { |vals|
          next [] unless vals.is_a?(Hash)
          vals.flat_map { |k, v|
            next [] unless k.is_a?(Symbol)
            v.is_a?(Hash) ? v.keys.map { |p| @session.track_knob_name(k, p) } : [k]
          }
        }
      end

      # Drops knobs +names+ of track +name+ (see #unread_track_knobs) in
      # the running command, so undo puts them back, values and learned
      # controllers with them (Session::Knobs#drop_knobs), and says so at
      # the console.  The knobs +fresh+ (names) that the new patch made
      # are noted in the same step, so undo takes them out again (knobs
      # fixes 3: after undoing a swap to acid, acid's knobs stayed first on
      # the panel ahead of the old patch's).
      #
      # +gone+ ({ name => knob }) are those that go with the track's sound before
      # its new one, and +cables+ the paths of its live cables, named instead of
      # their amounts.
      def drop_track_knobs(name, names, fresh = [], gone: {}, cables: [])
        @session.note_made_knobs(fresh)
        return if names.empty? && gone.empty? && cables.empty?
        dropped = @session.drop_knobs(names).merge(gone)
        # (their paths with them: the new patch's build found the old
        # panel's knobs still there, and init's 15 stayed listed under acid)
        @session.container?(name)&.forget_gone!
        # (a cell at its definition, an inner number the new code doesn't
        # write any more, goes without a word: nothing of yours is lost;
        # the container's re-run names edited ones; live knobs M3b)
        said = dropped.reject { |_, k| k.cell&.literal? && !k.edited? && k.cables.empty? }.keys
        said -= cables.map { |c| :"#{c}.amount" }
        return if said.empty? && cables.empty?
        # (said in scripts and set loads too, take-friction-3: a load's
        # drops went unnoticed)
        what = [("its new patch doesn't read #{said.map(&:inspect).join(', ')}" unless said.empty?),
                ("its live cable#{'s' unless cables.length == 1} #{cables.map(&:inspect).join(', ')} #{cables.length == 1 ? 'goes' : 'go'} with the instrument before" unless cables.empty?)].compact
        line = "track #{name.inspect}: #{what.join('; ')}: dropped (undo brings #{said.length + cables.length == 1 ? 'it' : 'them'} back)"
        $stdout.puts(MB::Sound.live? ? "\e[2m#{line}\e[0m" : line)
      end

      # Runs the block, a build of the sound of +name+ (a track's patch, a bus's
      # or the master's effects), whose numbers and params become that sound's
      # knobs.  Returns the block's value.
      def self.building_sound(name, session, &block)
        TrackKnobs.building(name, session) {
          # (the container of the Session the build runs in, as
          # TrackKnobs.current names its knobs: a warm-up's sandbox
          # builds into its own copy, never the track's.  Adopting into
          # the track's put the sandbox's knobs, turned by
          # Warming#warm_turns to a quarter or three quarters of their
          # ranges, in the track's container beside its own, so `ruby
          # :lead` printed each init param twice: his hardware test of
          # live knobs M4)
          owner = Session.context&.session || session
          Session::Container.adopting(owner&.container_track(name)) { GraphNode::Recipe.counting(&block) }
        }
      end

      # +patch+ (a track's patch block) counting its top-level recorded
      # calls while it builds (GraphNode::Recipe.counting), so a literal in
      # the graph it built can be named by where its call was made and
      # bound to a knob (LiteralBinding).  A block like the patch: arity,
      # parameters, lambda?, and source location are the patch's.
      #
      # +track+ and +session+ name the track whose patch it is: the build
      # runs in TrackKnobs.building, so a graph document the patch loads
      # makes its params the track's knobs.
      def self.counted(patch, track: nil, session: nil)
        return patch if patch.respond_to?(:unbound_patch) || patch.respond_to?(:counted_patch)
        # (the track's container adopts the declared parameters of what
        # the patch builds: their cells, live knobs M1a; Session::Container)
        build = ->(&blk) { track ? building_sound(track, session, &blk) : GraphNode::Recipe.counting(&blk) }
        wrapped = proc { |*a, **kw, &b| build.() { kw.empty? ? patch.call(*a, &b) : patch.call(*a, **kw, &b) } }
        wrapped.define_singleton_method(:arity) { patch.arity }
        wrapped.define_singleton_method(:parameters) { |**k| patch.parameters(**k) }
        wrapped.define_singleton_method(:lambda?) { patch.lambda? }
        wrapped.define_singleton_method(:source_location) { patch.source_location }
        wrapped.define_singleton_method(:counted_patch) { patch }
        # (writers that wrap the user's block themselves, e.g. a set
        # document's, run it in #patch_context)
        wrapped.define_singleton_method(:patch_block) { patch }
        wrapped.define_singleton_method(:patch_context) { |&blk| build.(&blk) }
        # (the track and Session it builds for: Track#build builds its
        # effect insert as theirs, Fx.for_track)
        wrapped.define_singleton_method(:knob_owner) { track && [track, session] }
        wrapped
      end

      # How far ahead of the timeline track +name+ plays, in whole notes
      # (see #track's +lead:+ and +nudge:+).
      def ahead(name)
        tracks[name]&.ahead || 0r
      end

      # A short name for a clip, kit, or state, for listings: the name
      # given with Sequence::Named#named (`bass_a.named(:bass_a)`), else
      # the kind of value (seq, clip, kit).
      def name_of(value)
        return value.inspect if TRACK_STATES.include?(value)
        return MB::M.sigfigs(value, 4).to_s if value.is_a?(Numeric)
        return value.inspect if value.is_a?(Symbol)
        return "#{name_of(value[0])}~" if value.is_a?(Array)
        return value.name.to_s if value.respond_to?(:named?) && value.named?
        value.class.name.split('::').last.downcase
      end

      # Defines (or redefines) a scene: the state of every track.  Each
      # keyword names a track and gives a Clip or Kit to play, :on to play
      # what it played last (or its graph), :off or nil to stop, or :keep.
      # Tracks not named stop (a scene is a full state), unless +others:
      # :keep+ (a partial scene, e.g. a fill).  Stopping tracks ring out:
      # their clips stop sending notes at the launch point and the track
      # plays on until it is silent (see Session::Tails), so releases,
      # delays, and reverbs inside it finish.  +others: :cut+ (or a track's
      # value :cut) stops with a 5 ms declick instead, and +fade:+ fades.  +q:+ is the scene's launch
      # quantization (tracks' own +q:+ come first), and +fade:+ a fade in
      # bars for the tracks that start or stop.  A block runs at launch for
      # anything else (it gets the launch time, and #bg and the other
      # commands inside it land there, like in an #at_bar block).  Returns
      # the name.
      #
      #     scene :verse, pad: chords_a, bass: bass_a, drums: beat
      #     scene :fill, drums: roll, others: :keep
      def scene(name, q: nil, fade: nil, others: :stop, **values, &block)
        raise ArgumentError, "Scene names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
        raise ArgumentError, "others: must be :stop (or :ring), :cut, or :keep (got #{others.inspect})" unless [*STOP_MODES, :keep].include?(others)
        check_quant(q) if q
        # (a track hash, drums: { clip: beat, energy: 0.8 }, is the track's
        # value and its knob values spelled out: .expand_track_hashes)
        begin
          values = Arrangement.expand_track_hashes(name, values, @session)
        rescue ArgumentError => e
          return MB::Sound.live_error(e)
        end
        # (a knob's short name, :"bass/reso", is the knob's full name in the
        # scene: Session::Lookup#full_knob_name)
        values = values.transform_keys { |k| (k.is_a?(Symbol) && @session.full_knob_name(k)) || k }
        # (a track's generator, L.gen.beat.techno or a clip it built, plays
        # with the track's knobs for its params, :"drums/energy", made if
        # missing and left as they are if not: Library::Generators.track_clip)
        values = values.to_h { |k, v|
          gen = (v.is_a?(Library::Entry) && v.kind == :generator) || Library::Generators.generator_clip?(v)
          [k, gen && k.is_a?(Symbol) && @session.names.kind(k) != :knob ? Library::Generators.track_clip(v, k, @session, reuse: true) : v]
        }

        values.each do |k, v|
          if KEY_VALUES.include?(k)
            check_key_value(name, k, v) or return nil
            next
          end
          if tempo_value?(k)
            check_tempo_value(name, k, v) or return nil
            next
          end
          kind = @session.names.kind(k)
          if k == :bpm && kind.nil?
            return MB::Sound.live_error(ArgumentError.new(Arrangement.bpm_value_message(name, v)))
          end
          if kind == :knob || control_value?(k, v) || @session.track_strip_knob?(k)
            check_knob_value(name, k, v) or return nil
            next
          end
          if kind.nil? && (why = @mutex.synchronize { @failed_tracks[k] })
            # (ux-fix-1: the scene was accepted, then `go` failed without
            # saying why)
            return MB::Sound.live_error(ArgumentError.new("Scene #{name.inspect} names #{k.inspect}, which isn't a track: #{why}; fix the track, then define the scene"))
          end
          next if kind.nil? || kind == :track
          MB::Sound.live_error(ArgumentError.new("Scene #{name.inspect}: #{k.inspect} is a #{kind}, not a track or knob")) or return nil
        end

        # Each track's patch built with the scene's clip for it (see
        # PatchCheck), once per patch and clip
        values.each do |k, v|
          tr = @mutex.synchronize { @tracks[k] }
          next unless tr&.patch? && v.respond_to?(:events)
          seen = @mutex.synchronize { ((@patch_checked ||= {}.compare_by_identity)[tr.patch] ||= {}.compare_by_identity) }
          next if seen[v]
          check_patch(k, tr.patch, v, what: "scene #{name.inspect}, track #{k.inspect}") or return nil
          @mutex.synchronize { seen[v] = true }
        end

        @mutex.synchronize {
          @scenes[name] = Scene.new(name: name, values: values.freeze, q: q, fade: fade, others: others, block: block)
        }
        note_scene_slots(values)
        name
      end

      # Remembers that track +name+'s definition failed with +error+ (a
      # PatchError), so scenes naming it say why (see #scene, #go).
      # Returns nil.
      # Why track +name+'s last definition was refused (a String), while
      # no track of that name exists; else nil.
      def failed_track(name)
        @mutex.synchronize { @tracks.key?(name) ? nil : @failed_tracks[name] }
      end

      # Takes out what a refused track's check made (ux-test of live knobs
      # M1b, bug 6: `knobs :x` listed the init voice's panel after "nothing
      # was changed"): the knobs named under +name+ that weren't there
      # before (+knobs_before+, names), and the track's container when the
      # track didn't exist (+had+ nil); the one it had gets back
      # +drive_was+ (#take_drive_mode).  A new sound (+aside+) leaves with its
      # own knobs: nobody else has seen it.
      def forget_failed_build(name, knobs_before, had, drive_was = nil, aside: nil)
        fresh = @session.knobs.keys.select { |n| Session::Name.under?(n, name) } - knobs_before
        @session.forget_knobs(fresh) unless fresh.empty?
        return if aside
        # (a build refused once it was over, its insert's or its width's
        # error, has changed the container already)
        return @session.forget_container(name) if had.nil?
        c = @session.container?(name) or return
        c.abandon_build
        c.drive_mode, c.reverb_makeup, c.echo_dry = drive_was if drive_was
      end
      private :forget_failed_build

      # Gives track +name+'s container the drive mode its new patch's
      # filters have without a `drive_mode:` (Session::Container#drive_mode:
      # :input while a set from before format 46 loads, else nil), which its
      # later builds keep, and likewise its reverbs' level and the dry level
      # of its echoes (Session::Container#reverb_makeup, #echo_dry); returns
      # the ones it had (+had+: the track before, or nil).
      def take_drive_mode(name, had)
        mode = Filter::FourPole.given_drive_mode
        return nil if had.nil? && mode.nil?
        c = @session.container_track(name)
        was = [c.drive_mode, c.reverb_makeup, c.echo_dry]
        return was if c.same_sound? # (a save playing what it saved)
        c.drive_mode = mode
        c.reverb_makeup = @session.reverb_makeup == false ? false : nil
        c.echo_dry = @session.echo_dry
        was
      end
      private :take_drive_mode

      def note_failed_track(name, error)
        return nil if error.nil?

        why = "track #{name.inspect} wasn't defined: its patch raised #{error.original&.class&.name || 'an error'}"
        where = error.message[/ \(at ([^,]+),/, 1]
        why += " at #{where}" if where
        @mutex.synchronize { @failed_tracks[name] = why unless @tracks.key?(name) }
        nil
      end

      # Launches the scene +name+: each track that should change does, at
      # its launch point (+on:+, +in:+, +at:+ for every track if given (see
      # LaunchPoint), else the track's +q:+, the scene's, or the set's
      # #quant).  Tracks already playing
      # what the scene says are left alone, so a scene can be launched
      # again freely.  +fade:+ overrides the scene's fade.  Returns the
      # journal entry for the scene launch (it lands at the scene's launch
      # point).
      def go(name, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        sc = @mutex.synchronize { @scenes[name] }
        if sc.nil?
          known = scenes.keys
          # (desktop-notes-5: his `go :breackdown` listed the scenes; the
          # did-you-mean comes first)
          close = known.empty? ? [] : DidYouMean::SpellChecker.new(dictionary: known.map(&:to_s)).correct(name.to_s).first(2)
          mean = close.empty? ? '' : " (did you mean #{close.map { |n| n.to_sym.inspect }.join(' or ')}?)"
          return MB::Sound.live_error(ArgumentError.new("No scene #{name.inspect}#{mean}#{known.empty? ? '' : " (scenes: #{known.map(&:inspect).join(', ')})"}"))
        end

        knob_values = sc.values.select { |k, v| KEY_VALUES.include?(k) || tempo_value?(k) || @session.names.kind(k) == :knob || control_value?(k, v) || @session.track_strip_knob?(k) || (k.is_a?(Symbol) && @session.cell_at(k)) }
        unknown = sc.values.keys - tracks.keys - knob_values.keys
        unless unknown.empty?
          why = @mutex.synchronize { unknown.filter_map { |u| "#{u.inspect}: #{@failed_tracks[u]}" if @failed_tracks[u] } }
          names = tracks.keys
          # (a knob of a track that it doesn't have, from a track hash or a
          # quoted key: the track's own knobs suggested; form-knobs-1)
          if why.empty? && (u = unknown.find { |x| x.is_a?(Symbol) && (nm = Session::Name[x]).parts.length == 2 && names.include?(nm.owner) })
            return MB::Sound.live_error(ArgumentError.new(@session.track_knob_message("Scene #{name.inspect}", Session::Name[u].owner, Session::Name[u].leaf)))
          end
          hint = unknown.length == 1 ? Form.suggest(unknown.first, names) : ''
          return MB::Sound.live_error(ArgumentError.new(
            "Scene #{name.inspect} names #{unknown.map(&:inspect).join(', ')}, which #{unknown.length == 1 ? 'is not a track or knob' : 'are not tracks or knobs'}" \
            "#{" (#{why.join('; ')})" unless why.empty?}#{" (tracks: #{names.map(&:inspect).join(', ')})" if why.empty? && !names.empty?}#{hint}"
          ))
        end

        # (typed, all of it or nothing: one track that can't play its clip stopped
        # the scene halfway, with no step to undo.  In a form or a block at its
        # bar the rest plays.  A take's line is as it was typed: one that has
        # landings launched, whatever it did then)
        c = Session.context
        typed = c&.time.nil? || c.source == :replay
        unplayable = []
        sc.values.except(*knob_values.keys).each do |k, v|
          break if typed && c&.forced&.first
          check_scene_value(tracks[k], v)
        rescue ArgumentError => e
          raise if typed
          MB::Sound.live? ? MB::Sound.live_error(e) : warn(e.message)
          unplayable << k
        end

        _, changes = @session.command("go #{name.inspect}") {
          before = undo_state
          time = resolve(sc.q || @quant, nil, point)
          entry = @session.change(:scene, name, time, data: { scene: name }) { |_t| }

          # Knobs turn at the scene's launch point (a number, a node or
          # knob name to follow, or [value, over: ..., curve: ...])
          knob_values.each do |k, v|
            turn_knob(k, v, time)
          end

          tracks.each_value do |tr|
            # (a trigger track given a number: its level turns, the line plays on)
            value = knob_values.key?(tr.name) ? :keep : sc.values.key?(tr.name) ? sc.values[tr.name] : unnamed_value(sc, tr)
            next if value == :keep || unplayable.include?(tr.name)
            stop = sc.others == :cut ? :cut : :ring
            set_track(tr, value, resolve(tr.q || sc.q || @quant, tr, point), fade: fade.nil? ? sc.fade : fade, stop: stop)
          end

          if sc.block
            Session.with_context(session: @session, time: time, source: :set) { sc.block.call(time) }
          end

          @mutex.synchronize { @current_scene = name }
          @session.note_undo_extra(self, before, undo_state)
          entry
        }

        scene_change = changes&.find { |c| c.kind == :scene }
        scene_change && @session.journal[scene_change.seq]
      end

      # Plays +value+ (a Clip or Kit for a track with a patch, :on, or
      # :off) on track +name+ at the launch point (+on:+, +in:+, +at:+; see
      # LaunchPoint) or +start_time:+ (else the track's +q:+ or the set's
      # #quant).  Used by `bg :name, clip` on tracks.  Returns the
      # journal entry of the track's change.
      def play(name, value, at: nil, on: nil, in: nil, start_time: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        tr = tracks[name] or raise ArgumentError, "No track #{name.inspect}"
        result = nil
        @session.command("bg #{name.inspect}") {
          before = undo_state
          time = start_time ? start_time.to_r : resolve(tr.q || @quant, tr, point)
          result = set_track(tr, value, time, fade: fade)
          @session.note_undo_extra(self, before, undo_state) if result # (nothing changed: no step)
        }
        result && @session.journal[result.seq]
      end

      # True if track +name+ is over but for its echo or release: it plays a
      # one-shot that has ended, and no keys.  A launch of its clip at +time+
      # plays it again (`bg`, a scene, a flow's section), over what still rings
      # of it, unless a launch that waits plays there.  It has ended where the
      # launch is asked for (Session#now: a flow's section asks for its start,
      # a line typed while the notes play changes nothing).  Never where a jump
      # lands: what rings goes along and may play its clip again by itself
      # (Session#jump_unread?).
      def rings_out?(name, time)
        tr = tracks[name]
        !tr.nil? && tr.patch? && !tr.clip.nil? && clip_playing?(name) && !@session.keys_on?(name) && !@session.jump_unread?(name) &&
          @session.clips_over_by?(name, @session.now) && @session.clips_over_by?(name, time)
      end

      # True if track +tr+, one without a patch, plays clips: what plays as it
      # now (an instrument plays on under a graph typed over it), else its graph.
      def plays_clips?(tr)
        nodes = @session.playing_after_queue?(tr.name) ? @session.timeline_nodes_of(tr.name) : @session.timeline_nodes_in(tr.graph)
        nodes.any?(MIDI::ClipSource)
      end
      private :plays_clips?

      # Raises for what track +tr+ can't play of a scene: +value+ as there.
      def check_scene_value(tr, value)
        return check_clip(tr, value) unless TRACK_STATES.include?(value)
        return unless [:on, true].include?(value) && tr.patch? && tr.clip.nil? && !@session.playing_after_queue?(tr.name)

        raise ArgumentError, "Track #{tr.name.inspect} has a patch; give it a clip to play"
      end
      private :check_scene_value

      # Records a console swap (PlaybackMethods#swap) of +clips+ into
      # track +name+'s player as the track's clip, the record `bg :name,
      # clip` (#play) keeps, so a later `bg :name`, a scene's :on, or a
      # rebuild plays the swapped clip instead of the one the track had
      # before (lesson-fixes-1: a scene's :on after a stop played the
      # track's first clip again, losing the swap's seed and knobs).  The
      # swapped clip becomes one of the track's slots (see ClipMatrix) and
      # the launch clip of +change+ (the swap's Change), and the record is
      # part of the command's undo step.  Called inside the command (see
      # Session#command).  Does nothing for a name that isn't a track.
      def note_swap(name, clips, change = nil)
        tr = tracks[name] or return nil
        before = undo_state
        clip = @mutex.synchronize {
          new_clip = swapped_track_clip(tr.clip, clips)
          tr.clip = new_clip if new_clip
          new_clip
        }
        return nil unless clip

        note_launch(name, change, clip)
        @session.note_undo_extra(self, before, undo_state)
        clip
      end

      # What track clip +old+ becomes when +clips+ (a Clip, a Kit, or a
      # Hash of old => new clips, kits, or rows) is swapped in (see
      # #note_swap): a Clip or Kit replaces it, a Hash maps it (by
      # identity) or, for a Kit, maps its rows; nil if +clips+ doesn't
      # change it.
      def swapped_track_clip(old, clips)
        case clips
        when Sequence::Clip, Sequence::Kit
          clips
        when Hash
          pair = clips.find { |k, _| k.equal?(old) }
          next_clip = pair&.last
          return next_clip if next_clip.is_a?(Sequence::Clip) || next_clip.is_a?(Sequence::Kit)
          return nil unless old.is_a?(Sequence::Kit)

          # Row pairs (kick_a => kick_b, or kits whose rows match by name)
          rows = clips.each_with_object({}.compare_by_identity) { |(k, v), map|
            if k.is_a?(Sequence::Kit) && v.is_a?(Sequence::Kit)
              (k.rows.keys & v.rows.keys).each { |r| map[k.rows[r]] = v.rows[r] }
            elsif k.is_a?(Sequence::Clip) && v.is_a?(Sequence::Clip)
              map[k] = v
            end
          }
          mapped = old.rows.transform_values { |c| rows[c] || c }
          return nil if mapped.all? { |r, c| c.equal?(old.rows[r]) }
          Sequence::Kit.new(mapped)
        end
      end

      # What scene +sc+ does to track +tr+ when it doesn't name it: :keep
      # with `others: :keep`, and for trigger tracks always (omnibus17,
      # Munro's M5: a full scene stopped the pump of a hand-built set, so it
      # pumped only until the first `go`; templates named it in every
      # scene; `pump: :off` still stops one), else :off.
      def unnamed_value(sc, tr)
        sc.others == :keep || tr.trigger ? :keep : :off
      end

      # A listing of the tracks: name => "q:1 bass_a (playing)", ending
      # with the instrument a track plays when it is known (see
      # #instrument_label): "q:1 bar (playing) sf2 Harpsichord", and its
      # effect insert (Fx.label): "... L.inst.bar fx: L.fx.hall + a block
      # at (pry):12".  Given
      # +query+ (a String, Symbol, or Regexp; desktop-notes-5), only the
      # tracks whose name or line matches it, ignoring case for words:
      # `tracks('harpsichord')`.
      def track_info(query = nil)
        match = case query
                when nil then nil
                when Regexp then ->(t) { t.match?(query) }
                when String, Symbol then (q = query.to_s.downcase) && ->(t) { t.downcase.include?(q) }
                else raise ArgumentError, "tracks takes words or a Regexp to find in track names and lines (got #{query.inspect})"
                end
        info = tracks.transform_values { |tr|
          state = clip_playing?(tr.name) ? 'playing' : 'stopped'
          state += ', muted' if @session.muted?(tr.name)
          state += ', soloed' if @session.soloed?(tr.name)
          state += ', held (unhold brings it back)' if @session.track_held?(tr.name)
          arm = arms[tr.name]
          # (a monitor that failed to build says why: the error's first
          # line; fixes-22)
          why = if arm.nil? || !one_synth? then arm&.problem ? "monitor failed: #{arm.problem}" : 'no monitor'
                elsif arm.problem then "the keys can't play it: #{arm.problem}"
                else arm.monitor ? 'its synth is stopped' : 'no monitor'
                end
          if arm&.wired?
            state += arm.monitoring? ? ", wired: #{arm.wire.text}" : ", wired (#{why}): #{arm.wire.text}"
          elsif arm
            state += arm.monitoring? ? ', armed' : ", armed (#{why})"
          end
          keys = keys_note(tr.name)
          state += ", #{keys}" if keys
          state = "trigger, #{state}" if tr.trigger
          k = @session.fader(tr.name)
          state += ", level #{@session.level(tr.name).inspect}" if k && @session.strip_value(k) != 1
          ak = @session.auto_fader(tr.name) # (a scene's automation level, times the level)
          state += ", auto #{@session.auto_level(tr.name).inspect}" if ak && @session.strip_value(ak) != 1
          pk = @session.pan_fader(tr.name)
          state += ", pan #{GraphNode::Knob.number(@session.strip_value(pk))}" if pk && @session.strip_value(pk) != 0
          what = tr.patch? ? (tr.clip ? name_of(tr.clip) : 'no clip') : 'graph'
          lead = tr.ahead && !tr.ahead.zero? ? " #{tr.ahead > 0 ? 'ahead' : 'behind'} #{MB::M.sigfigs((@session.transport.seconds_of(tr.ahead.abs) * 1000).to_f, 3)} ms" : ''
          lead += ' (attack capped)' if tr.capped
          inst = instrument_label(tr)
          # (its effect insert, blocks with where they were written:
          # fx-recipes-1)
          inst = [inst, "fx: #{Fx.label(tr.fx, where: true)}"].compact.join(' ') if tr.fx && !tr.fx.empty?
          "#{pair(:q, (tr.q || @quant).inspect)} #{what}#{lead} (#{state})#{" #{inst}" if inst}"
        }
        match ? info.select { |name, line| match.(name.to_s) || match.(line) } : info
      end

      # A short name for the instrument track +tr+ plays (desktop-notes-5,
      # the maintainer: "There is still a harpsichord somewhere but I cannot
      # find which track"): "sf2 Harpsichord" or "sfz Name" for a sampler
      # instrument, the library path for a library entry ("L.inst.bar"),
      # "midi_out(...)" for a MIDI destination; nil for patch blocks and
      # graphs (their Ruby is `ruby :name`).
      def instrument_label(tr)
        return nil unless tr.patch?
        voice = InstrumentPatch.voice_of(tr.patch)
        case voice
        when Sampler::SF2::Font then "sf2 #{voice.presets.first&.name}"
        when Sampler::Instrument
          kind = voice.lineage.is_a?(Array) && %i[sf2 sfz].include?(voice.lineage[0]) ? voice.lineage[0] : :sampler
          "#{kind} #{voice.name}".rstrip
        when MIDI::Destination then voice.to_ruby
        else
          entry = InstrumentPatch.entry_of(tr.patch)
          entry&.head_path
        end
      rescue StandardError
        nil
      end

      # A listing of the scenes: name => "pad:chords_a bass:bass_a", with
      # the current scene marked.
      def scene_info
        scenes.transform_values { |sc|
          parts = sc.values.map { |k, v| pair(k, name_of(v)) }
          parts << 'others:keep' if sc.others == :keep
          parts << pair(:q, sc.q.inspect) if sc.q
          parts << '(block)' if sc.block
          "#{sc.name == @current_scene ? '▶ ' : ''}#{parts.join(' ')}"
        }
      end

      # Track +name+ set to +track+ (a Track), or taken out (nil): #untrack
      # and its undo.
      private def put_track(name, track)
        @mutex.synchronize {
          @kept_builds.delete(name)
          track ? @tracks[name] = track : @tracks.delete(name)
        }
      end

      # The Set state for undo (see Session#note_undo_extra): a copy of each
      # Track, whole, so a new option of its line is undone too.
      def undo_state
        @mutex.synchronize {
          { tracks: @tracks.transform_values(&:dup), scene: @current_scene, arms: (@arms || {}).dup }
        }
      end

      # Puts the Set state back (called by Session undo and redo), each track's
      # values (Track::UNDONE).  Its patch and effect insert
      # come back with their build revision (Track#put_back), so an armed
      # track's monitor that undo puts back is known to match
      # (BuildCopies#sync_copies).
      def restore_undo_state(state)
        @mutex.synchronize {
          @current_scene = state[:scene]
          @arms = state[:arms].dup if state[:arms]
        }
        put_back_tracks(state[:tracks])
      end

      # Puts back the values of tracks +list+ ({ name => a copy of the Track }).
      def put_back_tracks(list)
        moved = @mutex.synchronize {
          list.filter_map { |n, was|
            tr = @tracks[n] or next
            had = [tr.graph, tr.ahead]
            tr.put_back(was, Track::UNDONE)
            tr if tr.graph && !(tr.graph.equal?(had[0]) && tr.ahead == had[1])
          }
        }
        # (one graph typed again with another lead: its clips have the last one's)
        moved.each { |tr| @session.timeline_nodes_in(tr.graph).each { |s| s.ahead = tr.ahead if s.is_a?(MIDI::ClipSource) || s.is_a?(Sequence::Tween) } }
      end

      # Builds playing track +name+ again, now, as COMPARE has put it back
      # (Session::Versions): where the version it goes to has no graph that was
      # heard, its line typed while the track was stopped.
      def rebuild_version(name, carry:)
        rebuild_track(tracks[name], LaunchPoint.new(on: :now), nil, carry: carry, spill: true, line: :code)
      end

      # Takes back a scene's launch that never landed (a fill's, when the form
      # skips on: Form::Playback#undo_commit): what the launch changed goes back
      # to +before+, where nothing was typed over it since +after+ (each an
      # #undo_state).
      def take_back_launch(before, after)
        @mutex.synchronize {
          @current_scene = before[:scene] if @current_scene == after[:scene]
          @arms = before[:arms].dup if @arms == after[:arms]
          before[:tracks].each do |n, was|
            tr = @tracks[n] or next
            done = after[:tracks][n] or next
            back = Track::LAUNCHED.reject { |m| was[m].equal?(done[m]) || !tr[m].equal?(done[m]) }
            tr.put_back(was, back == [:clip] ? back : [*back, :build_rev]) unless back.empty?
          end
        }
      end

      # True if a track's line made the difference between +before+ and
      # +after+ (#undo_state), and nothing heard was built again for it: the
      # track plays a graph, or doesn't play, and nothing waits to start or
      # stop it.
      def unheard_line?(before, after)
        typed = after[:tracks].select { |n, tr| before[:tracks][n]&.then { |was| was.build_rev != tr.build_rev } }
        typed.any? && typed.all? { |n, tr|
          @session.queued(n).empty? && (tr.graph || before[:tracks][n].graph || !@session.playing_after_queue?(n))
        }
      end

      # Resolves launch quantization +q+ (see the class comment), after
      # +point+'s +in:+ or +at:+ if given (a LaunchPoint; its +on:+
      # replaces +q+), to an exact timeline position, counting from
      # Session#now.  +track+ gives :clip the track's clips.
      def resolve(q, track = nil, point = nil)
        point ||= LaunchPoint::NONE
        nodes = (point.on || q) == :clip && track ? @session.timeline_nodes_of(track.name) : []
        @session.send(:launch_time, point, nodes, default: q)
      end

      # How much of each track #warm_up plays (bars).
      WARM_UP_BARS = 1/2r

      # Builds every patch track's graph for each clip the scenes give it
      # (and the clip it plays now) in a throwaway Session, and plays it
      # there for WARM_UP_BARS, so YJIT has compiled the code that builds
      # and renders it before a scene change needs it.  With YJIT, the
      # first build of a patch costs 5-20x a later one (night_bus_flow's
      # pluck: ~100 ms, then ~25 ms; ~35 ms every time without YJIT), and
      # a graph's first buffers compile its nodes' code on the render
      # thread (15-60 ms at a scene change, dropouts at 128 frames).
      #
      # The throwaway Session (a "sandbox") has its own transport (the
      # session's tempo and meter) and copies of the session's knobs, at
      # their values, so a patch's knob(:cut) reads the copy; it is made
      # current while the patch runs.  A patch that reaches nodes made
      # outside it (a node captured by its block, shared with live graphs
      # or other tracks) would have them advanced by the sandbox, so each
      # graph is built twice and played only if the two builds share no
      # node; otherwise it is only built (+result+ says :built).  The root
      # random generator is put back as it was (synths draw their seeds
      # from it), and nothing is added to the session, so renders and takes
      # play the same.  Only while the session is idle (nothing playing or
      # queued): a scene built on the scheduler thread meanwhile would draw
      # its seeds from the warm-up's generator (MB::Sound.with_seed swaps
      # the root generator for every thread); otherwise
      # MB::Sound.live_error.
      #
      # +tracks+ limits it to some track names.  Pairs of track and clip
      # already warmed are skipped unless +again+; +play: false+ only
      # builds.  With a +form:+ (a Form), the tracks are built (twice, to
      # find the self-contained ones) but not played on their own: #rehearse
      # then plays the form's transitions with them (#rehearsal is the
      # number of sections it played), and each self-contained track plays
      # its exercise (#warm_exercise), when +rehearse+ (by default while
      # YJIT runs, MB::Sound::JIT.compiling?: both only compile code).
      # Returns a Hash of track name => [milliseconds, :played or :built].
      # Called by #play_form for an idle realtime session (see #play_form's
      # +warm_up:+); console: `warm_up(tracks: true)`.
      def warm_up(*tracks, again: false, play: true, form: nil, rehearse: JIT.compiling?)
        unless @session.idle?
          return MB::Sound.live_error(RuntimeError.new('warm_up builds the tracks before anything plays (a scene built meanwhile could draw other random seeds)'))
        end

        chosen = self.tracks.values.select { |tr| tr.patch? && (tracks.empty? || tracks.include?(tr.name)) }
        values = Hash.new { |h, k| h[k] = [] }
        scenes.each_value do |sc|
          sc.values.each { |k, v| values[k] << v if v.is_a?(Sequence::Clip) || v.is_a?(Sequence::Kit) }
        end

        @warmed ||= Hash.new { |h, k| h[k] = {}.compare_by_identity }
        @exercise_skipped = []
        result = {}
        MB::Sound.with_seed(0) do
          chosen.each do |tr|
            clips = ([tr.clip].compact + values[tr.name]).uniq(&:object_id)
            warmed = @mutex.synchronize { @warmed[tr.name] }
            clips.reject! { |c| warmed[c] && warmed[c].equal?(tr.patch) } unless again
            next if clips.empty?

            t0 = MB::U.clock_now
            how = clips.map { |c|
              done = warm_build(tr, c, play: play && !form, check: play)
              @mutex.synchronize { warmed[c] = tr.patch } if done
              done
            }
            # (#rehearse plays only tracks whose every build was played)
            @mutex.synchronize { @rehearsable[tr.name] = how.all?(:played) ? tr.patch : false } if play
            # The rehearsal's short sections never reach a voice's second
            # note: an exercise does (see #warm_exercise)
            if play && form && rehearse && how.all?(:played) && warm_exercise(tr, clips[0]) == false
              @exercise_skipped << tr.name
            end
            result[tr.name] = [((MB::U.clock_now - t0) * 1000).round(1), how.include?(:built) ? :built : :played]
          end
        end
        @rehearsal = play && form && rehearse ? self.rehearse(form) : nil
        # The warm-up's garbage collected now, before anything plays, which
        # also puts off the next major collection (they stop every thread,
        # the render thread too)
        GC.start if form && !result.empty?
        result
      end

      # The number of sections the last #warm_up with a +form:+ rehearsed
      # (see #rehearse), or nil.
      attr_reader :rehearsal

      # The names of the tracks whose exercise the last #warm_up skipped
      # because their patch raised on it (see #warm_exercise); #play_form's
      # warm-up line names them.
      attr_reader :exercise_skipped

      # Each section #rehearse plays lasts the fewest sixteenth notes that
      # hold this many buffers, so code that runs once a buffer is called
      # often enough for YJIT to compile it (MB::Sound::JIT::CALL_THRESHOLD calls;
      # Ruby's default 30 with YJIT started by Ruby's own options).
      REHEARSAL_BUFFERS = 48

      # The most passes of a section #rehearse plays.
      REHEARSAL_PASSES = 2

      # Rehearses +form+'s transitions in a sandbox Session (see #warm_up)
      # at the session's buffer size, so YJIT has compiled what a scene
      # change runs (changes landing, swaps, fades, ring-outs, scheduled
      # blocks, the form's own bookkeeping, players' first buffers, the
      # master and bus chains) before the live form needs it.  Without it,
      # each transition compiled 10-75 ms of new code on the render thread
      # (memory_card at 128 frames: 435 ms in all; scene-jit-1).
      #
      # The sandbox gets the session's master chain, buses, routes, clocks,
      # knobs, the tracks #warm_up played (tracks only built, or graph
      # tracks, are left out of it and of the scenes), and the scenes,
      # and plays a copy of the form straight through (gotos not taken,
      # the first option of each pick), with every section a few
      # sixteenth notes long (see REHEARSAL_BUFFERS) and at most
      # REHEARSAL_PASSES passes, launching at the sections' starts.  Seeds are restored as by
      # #warm_up; nothing changes in the session.  Only while the session
      # is idle.  Returns the number of sections played, or nil if there
      # was nothing to play (an error stops the rehearsal with a warning;
      # the form plays anyway).
      def rehearse(form = last_form)
        return nil unless form
        unless @session.idle?
          return MB::Sound.live_error(RuntimeError.new('rehearse plays the form before anything plays (a scene built meanwhile could draw other random seeds)'))
        end

        names = @mutex.synchronize { @tracks.select { |n, tr| tr.patch? && @rehearsable[n].equal?(tr.patch) }.keys }
        return nil if names.empty?

        rehearse_names(form, names)
      end

      protected

      # Starts +form+ at LaunchPoint +point+ with chance seed +seed+ (see
      # #play_form, which warms up first).  Returns the Form::Playback.
      def launch_form(form, point, seed)
        pb = Form::Playback.new(self, form, seed: seed)
        time = @session.send(:launch_time, point, [])
        old = @mutex.synchronize { prev = @playback; @playback = pb; prev }
        old&.stop
        pb.start(time)
        @session.ensure_running
        pb
      end

      # Takes copies of +tracks+ (Track structs) and +scenes+ for a
      # rehearsal sandbox's Arrangement (see #rehearse).
      def adopt_rehearsal(tracks, scenes, quant)
        tracks.each_key { |n| @session.names.claim(n, :track) }
        @mutex.synchronize {
          @tracks = tracks
          @scenes = scenes
          @quant = quant
        }
      end

      private

      # Says (live) which preset track +name+ plays when given a whole
      # SoundFont +font+ of more than one preset (its first, as Playable
      # plays a font), and how to choose another (desktop-notes-5: the
      # maintainer's "What does it mean to load a soundfont without a
      # preset: then?").  A one-preset font (a drum kit file) says nothing.
      # Says at the console that track +name+ keeps its fixed +lead+ (a
      # time, not an attack lead) through a new instrument (+given+, a
      # library entry or sampler instrument, replacing +was+'s): a lead
      # timed for one instrument may not fit the next (track-strip-2).
      def kept_lead_notice(name, lead, was, given)
        return if given.nil? || lead.nil? || lead.is_a?(Length::Attack)
        return unless MB::Sound.live? && !Session.context&.replaying?
        prior = InstrumentPatch.entry_of(was&.patch)
        return if given.is_a?(Library::Entry) && prior && InstrumentPatch.same_instrument?(prior, given)
        $stdout.puts "\e[2mtrack #{name.inspect} keeps lead: #{RubyValue.to_ruby(lead)} (a fixed lead, timed for the instrument before: " \
                     "lead: :attack derives one from the new instrument's attack, lead: nil drops it)\e[0m"
      end

      def font_notice(name, font)
        return unless MB::Sound.live? && !Session.context&.replaying?
        list = font.presets
        return if list.length < 2

        file = File.basename(font.path.to_s, '.*')
        $stdout.puts "\e[2mtrack #{name.inspect} plays #{file}'s first preset, #{list.first} (one of #{list.length}: " \
                     "font.preset('name') or sf2(#{file.inspect}, preset: ...) plays another; font.presets lists them)\e[0m"
      end

      # (#rehearse after its checks) Plays the form's copy, then its first
      # section again in a new sandbox: the song's start, where every
      # track and the master chain start at once, compiled 30-60 ms more
      # in the first live buffer after one pass (memory_card: 62 -> 24 ms
      # at 512 frames for ~0.1 s more).  Returns the sections the first
      # pass played, or nil after an error (warned).
      def rehearse_names(form, names)
        steps = nil
        MB::Sound.with_seed(0) do
          steps = rehearse_pass(names) { |section, bar_length| rehearsal_form(form, section, bar_length) }
          first = rehearsal_steps(form).first[0]
          rehearse_pass(names) { |section, bar_length|
            rehearsal_form(Form.new(sections: form.sections, order: [Form::Play.new(name: first, times: 1)]), section, bar_length)
          }
        end
        steps
      rescue => e
        warn "warm_up: the form's rehearsal stopped (#{e.class}: #{e.message})"
        nil
      end

      # One rehearsal in a new sandbox: the block gets a section length
      # (see REHEARSAL_BUFFERS) and the bar length, and returns the form
      # to play.  Returns the number of sections played.
      def rehearse_pass(names)
        box = warm_sandbox
        t = box.transport
        n16 = t.frames_of(1/16r, box.sample_rate).to_f
        section = 1.n16 * [(REHEARSAL_BUFFERS * box.buffer_size / n16).ceil, 1].max
        short = yield(section, t.bar_length)
        steps = short.steps.sum { |_, times| times }
        Session.with_context(session: box) {
          others = rehearsal_setup(box, names, section)
          box.arrangement.launch_form(rehearsal_sections(short, box, others), LaunchPoint::NONE, 0)
        }
        frames = t.frames_of((steps + 1/2r) * section.to_r, box.sample_rate).to_f
        (frames / box.buffer_size).ceil.times { box.process_buffer }
        steps
      ensure
        box&.close
      end

      # The sections a rehearsal plays: the form's straight order, or, for a
      # form with generate steps (G4), the first REHEARSAL_GENERATED passes
      # its plan decides (seed 0).
      def rehearsal_steps(form)
        return form.steps unless form.generative?
        form.plan(seed: 0).first(REHEARSAL_GENERATED).map { |p| [p.section, 1] }
      end

      # Passes of a generated form's plan a rehearsal plays.
      REHEARSAL_GENERATED = 12

      # A copy of +form+ for #rehearse: its straight order, every section
      # +length+ long (a Duration; fills half that, phrase fills every
      # other section, counting +bar_length+ whole notes a bar), at most
      # REHEARSAL_PASSES passes.
      def rehearsal_form(form, length, bar_length)
        half = Sequence::Duration.new(length.to_r / 2)
        sections = form.sections.transform_values { |sec| sec.with(length: length, fill: sec.fill&.with(length: half)) }
        order = rehearsal_steps(form).map { |name, times| Form::Play.new(name: name, times: [times, REHEARSAL_PASSES].min) }
        fills = form.phrase_fills.map { |f| f.with(every: 2 * length.to_r / bar_length, length: half) }
        Form.new(sections: sections, order: order, phrase_fills: fills)
      end

      # Gives sandbox +box+ (current) the session's master chain, buses,
      # routes, and clocks, and the tracks named +names+ with the scenes
      # (other tracks left out of them), launching on multiples of
      # +length+ (a section's), for #rehearse.  Returns the names of the
      # tracks left out.
      def rehearsal_setup(box, names, length)
        s = @session
        box.master(s.master_preset, &s.master_block) if s.master_preset || s.master_block

        defs = s.bus_definitions
        until defs.empty?
          ready = defs.select { |_, (_, to, _)| to == :master || box.bus_definitions.key?(to) }
          break if ready.empty?
          ready.each { |name, (block, to, desc)| box.bus(name, to: to, description: desc, &block) }
          defs = defs.except(*ready.keys)
        end

        s.clocks.each do |name, c|
          box.define_clock(name, c.base, speed: c.speed.is_a?(Numeric) || c.speed.is_a?(Symbol) ? c.speed : 1)
        end

        tracks = @mutex.synchronize { @tracks.slice(*names).transform_values { |tr| tr.dup.tap { |c| c.q = nil } } }
        routes = s.routes
        tracks.each_key do |n|
          r = routes[n] or next
          if r[:trigger]
            box.route(n, trigger: true)
          else
            sends = Session::Buses::SEND_KEYWORDS.to_h { |kw|
              [kw, (r[kw] || {}).select { |b, v| v.is_a?(Numeric) && box.bus_definitions.key?(b) }]
            }
            to = r[:to] == :master || box.bus_definitions.key?(r[:to]) ? r[:to] : :master
            box.route(n, to: to, **(sends.values.all?(&:empty?) ? {} : sends))
          end
        end

        others = @mutex.synchronize { @tracks.keys } - names
        scenes = self.scenes.transform_values { |sc| sc.dup.tap { |c| c.values = rehearsal_values(sc.values, box, others).freeze; c.q = nil } }
        box.arrangement.adopt_rehearsal(tracks, scenes, length)
        others
      end

      # Scene or section +values+ without what names a track left out of
      # rehearsal sandbox +box+ (+others+, see #rehearsal_setup): the
      # track's own key, and its strip keys (:"pad/level", :"kick/key",
      # from a track hash's level:), which name a control only while the
      # track is there (Session::Knobs#track_strip_knob?).  Knobs the box
      # has copies of (a track's param knobs, :"pad/cutoff") stay, so the
      # rehearsal turns them as the live form does.  (fixes-17: every
      # section of a flow whose scenes faded a left-out track's level
      # failed in the console's warm-up, "Scene :weather names
      # :"vinyl/level", which is not a track or knob", 13 lines at
      # `start`, and rehearsed nothing.)
      def rehearsal_values(values, box, others)
        return values if others.empty?
        values.reject { |k, _|
          next true if others.include?(k)
          next false unless k.is_a?(Symbol)
          others.include?(Session::Name[k].owner) && box.names.kind(k) != :knob
        }
      end

      # Rehearsal copy +form+ (see #rehearsal_form) with its sections' knob
      # values filtered as #rehearsal_values filters the scenes'.
      def rehearsal_sections(form, box, others)
        return form if others.empty?
        sections = form.sections.transform_values { |sec| sec.knobs.empty? ? sec : sec.with(knobs: rehearsal_values(sec.knobs, box, others)) }
        Form.new(sections: sections, order: form.order, phrase_fills: form.phrase_fills)
      end

      # Builds +tr+'s patch with +clip+ in sandbox Sessions and plays it
      # there if it is self-contained (see #warm_up).  Returns :played,
      # :built, or nil if the patch raised.
      def warm_build(tr, clip, play:, check: play)
        boxes = []
        graphs = (check ? 2 : 1).times.map {
          box = warm_sandbox
          boxes << box
          Session.with_context(session: box) { tr.build(clip) }
        }

        contained = check && (second = warm_nodes(graphs[1])) && warm_nodes(graphs[0]).each_key.none? { |n| second.include?(n) }
        box = boxes[0]
        box.add(graphs[0], on: :now)
        if play && contained
          bar = box.transport.frames_of(box.transport.bar_length, box.sample_rate).to_f
          (bar * WARM_UP_BARS / box.buffer_size).ceil.times { box.process_buffer }
        end
        contained ? :played : :built
      rescue => e
        warn "warm_up: track #{tr.name.inspect} with #{name_of(clip)} raised #{e.class}: #{e.message}"
        nil
      ensure
        boxes&.each(&:close)
      end

      # Notes per round, rounds, and the step between rounds (whole notes)
      # of #warm_exercise.
      EXERCISE_NOTES = 8
      EXERCISE_ROUNDS = 6
      EXERCISE_STEP = 1/32r

      # Plays self-contained track +tr+'s patch alone in a sandbox (see
      # #warm_build) with an exercise made from +clip+'s notes: rounds of
      # every note (up to EXERCISE_NOTES) an EXERCISE_STEP apart, each held
      # three steps, at alternating velocities, so voices are reused,
      # re-struck on held keys, stolen, and released within half a bar.
      # #rehearse plays each section a few sixteenths long, so a synth
      # there plays only its first notes, and its second notes compiled
      # on the render thread live (memory_card's pad at 128 frames: 45 ms
      # in bar 2, phase jumps of reused voices; 18 ms in bar 3, stealing;
      # alloc-2).  Kits (a Sequence::Kit) and clips without notes are
      # skipped (nil), and a patch that can't take the exercise is skipped
      # without a warning (false; it's only a warm-up, and #play_form's
      # warm-up line names it).  Returns true if it played.
      def warm_exercise(tr, clip)
        return nil unless clip.is_a?(Sequence::Clip)
        values = clip.values.first(EXERCISE_NOTES)
        return nil if values.empty?

        events = []
        EXERCISE_ROUNDS.times do |r|
          values.each do |v|
            events << Sequence::Event.new(start: r * EXERCISE_STEP, length: 3 * EXERCISE_STEP, value: v, velocity: r.even? ? 1.0 : 0.5)
          end
        end
        exercise = Sequence::Clip.new(events)

        box = warm_sandbox
        graph = Session.with_context(session: box) { tr.build(exercise) }
        box.add(graph, on: :now)
        bar = box.transport.frames_of(box.transport.bar_length, box.sample_rate).to_f
        (bar * WARM_UP_BARS / box.buffer_size).ceil.times { box.process_buffer }
        true
      rescue StandardError
        false
      ensure
        box&.close
      end

      # The nodes of +graph+ (a Hash of node => true compared by identity;
      # numbers in the graph's sources left out), for #warm_build.
      def warm_nodes(graph)
        set = {}.compare_by_identity
        @session.send(:to_nodes, graph).each { |o| [o, *o.graph].each { |n| set[n] = true unless n.is_a?(Numeric) } }
        set
      end

      # A throwaway Session for #warm_build (Session#warm_sandbox: the
      # session's tempo, meter, channels, rate, and buffer size, and
      # copies of its knobs).
      def warm_sandbox
        @session.warm_sandbox
      end

      # "key:text" for the listings, or "key: :sym" when +text+ is a
      # Symbol's inspect (2026-10-12: `pad: :on` was listed as "pad::on").
      def pair(key, text)
        text.start_with?(':') ? "#{key}: #{text}" : "#{key}:#{text}"
      end

      # Turns knob +name+ to a scene's or section's +value+ at +time+: a
      # number, a node or knob name to follow, or an Array of a value and
      # turn options (`[8000, over: 2.bars, curve: :smooth]`).  A track's
      # level (`pad: -6.db`, `pad: { level: 0.5 }`, :"pad/level") turns its
      # automation level, which multiplies the level set by hand
      # (track-strip-2; Session::Faders#scene_control_name).
      def turn_knob(name, value, time)
        return change_key_value(name, value, time) if KEY_VALUES.include?(name)
        return change_tempo_value(value, time) if tempo_value?(name)
        v, options = knob_value(value)
        @session.names_at(time) { @session.turn(@session.scene_control_name(name), v, start_time: time, **options) }
      end

      # True if scene or section value +value+ for +name+ turns the
      # primary control of +name+'s owner (Session::Lookup#control_name:
      # `pump: 0` is the trigger track :pump's on/off level) rather than
      # giving the track a clip: a number, or [number, over: ...].
      def control_value?(name, value)
        return false unless @session.primary_control(name)
        v = value.is_a?(Array) ? value[0] : value
        v.is_a?(Numeric)
      end

      # Splits a scene's knob value into the value and turn options.
      def knob_value(value)
        return [value, {}] unless value.is_a?(Array)
        v, options = value
        [v, (options || {}).slice(:over, :curve, :smooth, :from)]
      end

      # The key of a track hash (`drums: { clip: beat, energy: 0.8 }`) that
      # gives the track its clip or state in a scene; every other key names
      # one of the track's knobs (see .expand_track_hashes).
      TRACK_HASH_CLIP = :clip

      # Scene and section values with track hashes spelled out
      # (form-knobs-1, the maintainer's decision of 2026-11-22: "the track
      # hash"): `drums: { energy: [0.8, over: :section], fill: 0.7 }` is
      # the knob values `"drums/energy": [0.8, over: :section],
      # "drums/fill": 0.7` (knob names by Session::Knobs#track_knob_name)
      # plus, in a scene, the track's value: its clip: (a Clip, Kit,
      # generator, or state :on, :off, :cut, :keep), else :keep (the track
      # plays on what it plays, even in a full scene).  One mechanism: the
      # scene stores and launches the spelled-out values, and set documents
      # print them back as track hashes (.track_hash_pairs).  +owner+ names
      # the scene or section for errors; +section+ true refuses clip: (a
      # section's clips come from its scene).  Raises ArgumentError for
      # keys that aren't Symbols, a knob given twice, or a Hash on a knob's
      # name.
      def self.expand_track_hashes(owner, values, session, section: false)
        return values unless values.any? { |_, v| v.is_a?(Hash) }
        out = {}
        add = ->(k, v) {
          raise ArgumentError, "#{owner.inspect}: #{k.inspect} is given twice (once in a track hash)" if out.key?(k)
          out[k] = v
        }
        values.each do |track, v|
          next add.(track, v) unless v.is_a?(Hash)
          if !track.is_a?(Symbol) || session.names.kind(track) == :knob || KEY_VALUES.include?(track) || TEMPO_VALUES.include?(track)
            raise ArgumentError, "#{owner.inspect}: #{track.inspect} takes a value, not a Hash (a Hash of knob values goes on a track's name: drums: { energy: 0.8 })"
          end
          bad = v.keys.reject { |p| p.is_a?(Symbol) }
          raise ArgumentError, "#{owner.inspect}, #{track}: knob names in a track hash are Symbols (got #{bad.map(&:inspect).join(', ')})" unless bad.empty?
          if v.key?(TRACK_HASH_CLIP)
            raise ArgumentError, "#{owner.inspect}, #{track}: a section turns knobs; the track's clip comes from the section's scene (scene #{owner.inspect}, #{track}: { clip: ... })" if section
            add.(track, v[TRACK_HASH_CLIP])
          elsif !section
            add.(track, :keep)
          end
          v.each do |p, kv|
            add.(session.track_knob_name(track, p), kv) unless p == TRACK_HASH_CLIP
          end
        end
        out
      end

      # How a scene's or section's spelled-out +values+ print as track
      # hashes (the inverse of .expand_track_hashes): [key, value] pairs in
      # the values' order, where a track's knob values (two-part names
      # :"drums/energy" whose owner the block accepts as a track) join the
      # track's entry as a Hash (`[:drums, { clip: beat, energy: 0.8 }]`;
      # clip: left out for :keep).  In a scene (+scene+ true) only tracks
      # the scene gives a clip or state group (a knob of a track the scene
      # doesn't name, which then stops, keeps its quoted key, as does a
      # track given a level number); in a section a track's hash stands
      # where its first knob was.  A knob whose leaf is clip, or that a
      # track hash wouldn't name the same way back, keeps its key.
      def self.track_hash_pairs(values, session, scene: true, &track)
        groups = {}
        values.each_key do |k|
          next unless k.is_a?(Symbol)
          nm = Session::Name[k]
          next unless nm.parts.length == 2 && nm.leaf != TRACK_HASH_CLIP
          owner = nm.owner
          next unless track.call(owner)
          next if scene ? !(values.key?(owner) && track_state_value?(values[owner])) : values.key?(owner)
          next unless session.track_knob_name(owner, nm.leaf) == k
          (groups[owner] ||= []) << k
        end
        return values.to_a if groups.empty?

        owner_of = groups.flat_map { |o, ks| ks.map { |kn| [kn, o] } }.to_h
        hash_of = ->(o, base) { groups[o].each_with_object(base) { |kn, h| h[Session::Name[kn].leaf] = values[kn] } }
        pairs = []
        done = {}
        values.each do |k, v|
          if (o = owner_of[k])
            next if scene || done[o]
            done[o] = true
            pairs << [o, hash_of.(o, {})]
          elsif scene && groups.key?(k)
            pairs << [k, hash_of.(k, v == :keep ? {} : { TRACK_HASH_CLIP => v })]
          else
            pairs << [k, v]
          end
        end
        pairs
      end

      # True for a scene's track value that a track hash's clip: holds (a
      # clip, kit, generator, or state; not a number or ramp turning the
      # track's level).
      def self.track_state_value?(v)
        !(v.is_a?(Numeric) || v.is_a?(Array) || v.is_a?(Hash))
      end

      # Scene and section values that change the session key (see
      # KeyMethods): `key: :d`, `key: [:a, :minor]`, `mode: :dorian`.
      KEY_VALUES = [:key, :mode].freeze

      # Scene and section values that change the session tempo
      # (tempo-maps-1; tempo-3: `tempo:`, like the #tempo command, since a
      # scene's tempo is a change where it lands, not the song's base):
      # `tempo: 140`, `tempo: [160, over: 4.bars, curve: :smooth]` (a ramp
      # from the tempo in effect), `tempo: :pace` (follow a knob), `tempo:
      # 4.bars.lfo.at(150..180)`.  :tempo is a reserved name (no knob or
      # track takes it; Session::Names::RESERVED), so `tempo:` always means
      # the tempo.  `bpm:` (the base) raises unless something is named :bpm
      # (see .bpm_value_message).
      TEMPO_VALUES = [:tempo].freeze

      # True if scene or section value name +name+ changes the session
      # tempo (see TEMPO_VALUES).
      def tempo_value?(name)
        name == :tempo
      end

      # The error for a scene's or section's `bpm:` value (tempo-3: the
      # base tempo is the song's, set with the bpm command; a scene or
      # section changes the tempo with tempo:).
      def self.bpm_value_message(owner, value)
        v, options = value.is_a?(Array) ? value : [value, nil]
        text = [v, *(options || {}).map { |k, o| "#{k}: #{RubyValue.to_ruby(o) rescue o.inspect}" }].map { |x| x.is_a?(String) ? x : (RubyValue.to_ruby(x) rescue x.inspect) }
        spelled = text.length > 1 ? "[#{text.join(', ')}]" : text.first
        "#{owner.inspect}: bpm: would set the song's base tempo (the bpm command); a scene or section changes the tempo where it lands with tempo: #{spelled}"
      end

      # The tempo (or source) and ramp options of a tempo value.
      def tempo_value(value)
        return [value, {}] unless value.is_a?(Array)
        v, options = value
        [v, (options || {})]
      end

      # Changes the session tempo at +time+ (a scene's or section's bpm:).
      def change_tempo_value(value, time)
        v, options = tempo_value(value)
        follow = v.is_a?(Numeric) || v.is_a?(Tempo) ? nil : v
        @session.change_tempo_map(follow ? nil : v, follow: follow, over: options[:over], curve: options[:curve], start_time: time)
      end

      # Checks a scene's (or section's) bpm: value; false (after
      # live_error) if it can't be used.
      def check_tempo_value(owner, name, value)
        v, options = tempo_value(value)
        extra = options.is_a?(Hash) ? options.keys - [:over, :curve] : [:not_a_hash]
        raise ArgumentError, "unknown options #{extra.inspect}" unless extra.empty? && (!value.is_a?(Array) || value.length <= 2)
        if v.is_a?(Numeric) || v.is_a?(Tempo)
          Sequence::TempoMap.check_bpm(v)
        else
          raise ArgumentError, 'over: ramps to a tempo' if options[:over]
          @session.check_tempo_source(v)
        end
        true
      rescue ArgumentError => e
        !!MB::Sound.live_error(ArgumentError.new(
          "#{owner.inspect}: #{name}: takes a tempo (140), [140, over: 4.bars, curve: :smooth], a knob name, or a tempo LFO (got #{value.inspect}: #{e.message})"
        ))
      end

      # The root and mode of a scene's (or section's) key value.
      def key_value(name, value)
        if name == :mode
          [nil, value]
        elsif value.is_a?(Array)
          value
        elsif MusicalKey.mode_name?(value)
          [nil, value]
        else
          [value, nil]
        end
      end

      # Changes the session key at +time+ (a scene's or section's key:
      # or mode: value).
      def change_key_value(name, value, time)
        root, mode = key_value(name, value)
        @session.change_key(root: root, mode: mode, start_time: time)
      end

      # Checks a scene's (or section's) key: or mode: value; false (after
      # live_error) if it can't be used.
      def check_key_value(owner, name, value)
        root, mode = key_value(name, value)
        raise ArgumentError, 'empty' if root.nil? && mode.nil?
        MusicalKey.parse_root(root) unless root.nil?
        MusicalKey.check_mode(mode) unless mode.nil?
        true
      rescue ArgumentError => e
        !!MB::Sound.live_error(ArgumentError.new("#{owner.inspect}: #{name}: takes a root (:d), a mode (:dorian), or [root, mode] (got #{value.inspect}: #{e.message})"))
      end

      # Checks a scene's (or section's) knob value; false (after
      # live_error) if it can't be used.
      def check_knob_value(owner, name, value)
        v, options = knob_value(value)
        ok = begin
               ValueSource.coerce(v, "knob #{name.inspect}")
               true
             rescue ArgumentError
               false
             end
        extra = value.is_a?(Array) ? ((value[1] || {}).keys - [:over, :curve, :smooth, :from]) : []
        ok &&= extra.empty? && (!value.is_a?(Array) || value.length <= 2) && options.is_a?(Hash)
        return true if ok
        !!MB::Sound.live_error(ArgumentError.new("#{owner.inspect}: knob #{name.inspect} takes a number, a node, a knob name, or [value, over:, curve:, from:] (got #{value.inspect})"))
      end

      def check_quant(q)
        ok = q.is_a?(Length) || Session::LAUNCH_POINTS.include?(q) || (q.is_a?(Numeric) && q >= 0)
        raise ArgumentError, "Launch quantization must be #{Session::LAUNCH_POINTS.map(&:inspect).join(', ')}, a number of bars, or a Duration (got #{q.inspect})" unless ok
      end

      # Changes track +tr+ to +value+ at +time+.  Returns the last change
      # made (or nil).
      #
      # Stopping tracks ring out (+stop: :ring+; see Session::Tails) unless
      # given a fade, +stop: :cut+, or the value :cut (a 5 ms declick).
      def set_track(tr, value, time, fade:, stop: :ring, slot: true)
        change = change_track(tr, value, time, fade: fade, stop: stop)
        # (the clip matrix: which clip each change plays; see ClipMatrix)
        clip = value == :on || value == true ? tr.clip : value
        note_launch(tr.name, change, slot ? clip : nil) if change && !TRACK_STATES.include?(clip)
        change
      end

      # (#set_track without the clip matrix's bookkeeping)
      def change_track(tr, value, time, fade:, stop: :ring)
        fade = tr.fade if fade.nil?
        playing = @session.playing_after_queue?(tr.name)
        musical = time
        time = early(tr, time)

        case value
        when :off, :cut, false, nil
          return nil unless playing
          if one_synth? && !keys_of(tr.name).empty?
            return nil if resting?(tr.name)
            return last_change(tr.name) if rest_clip(tr.name, musical)
          end
          if fade || value == :cut || stop == :cut
            @session.remove(tr.name, fade: fade || Session::Fades::DECLICK, time: time)
          else
            @session.remove(tr.name, ring: true, time: time)
          end
          last_change(tr.name)

        when :on, true
          return wake(tr, tr.clocked_clip(tr.clip), musical, fade) if tr.clip && resting?(tr.name, @session.now)
          return play_again(tr, musical, fade) if playing
          start_track(tr, tr.clocked_clip(tr.clip), musical, fade)

        else
          check_clip(tr, value)
          value = tr.clocked_clip(value)
          return wake(tr, value, musical, fade) if resting?(tr.name, @session.now)
          if playing && tr.clip.equal?(value)
            play_again(tr, musical, fade)
          elsif playing && tr.patch? && (tr.clip.nil? || new_rows?(tr.clip, value) || !swappable?(tr, value))
            start_track(tr, value, musical, fade)
          elsif playing && tr.patch?
            begin
              @session.swap(tr.name, { tr.clip => silence_dropped_rows(tr.clip, value) }, start_time: time)
              @mutex.synchronize { tr.clip = value }
              last_change(tr.name)
            rescue ArgumentError
              # The patch doesn't play the clip in a way swap can find;
              # build it again with the new clip
              start_track(tr, value, musical, fade)
            end
          elsif playing
            @session.swap(tr.name, tr.clip && !value.is_a?(Sequence::Clip) ? { tr.clip => value } : value, start_time: time)
            @mutex.synchronize { tr.clip = value }
            last_change(tr.name)
          else
            start_track(tr, value, musical, fade)
          end
        end
      end

      # Launches track +tr+'s clip, which it plays, at +musical+: a loop, or a
      # one-shot that still plays, goes on as it is (nil); a one-shot that is over
      # plays again, and its echo or release rings on under it (#rings_out?; not
      # asked for the launch's #early time: a first pass that nothing could lead
      # ends on the bar).
      def play_again(tr, musical, fade)
        return nil if changed_nothing? || !rings_out?(tr.name, musical)
        start_track(tr, tr.clocked_clip(tr.clip), musical, fade, spill: :release)
      end

      # +time+ for a change to track +tr+: #ahead earlier (see #track).
      def early(tr, time)
        tr.ahead.nil? || tr.ahead.zero? ? time : time - tr.ahead
      end

      # Computes track +tr+'s #ahead (for an attack lead, from +graph+'s
      # envelopes) and gives it to +graph+'s clip sources (+timeline+: its
      # timeline nodes, when listed already).
      def set_ahead(tr, graph, timeline = nil)
        capped = false
        if tr.lead.is_a?(Length::Attack)
          lead = whole_notes(tr.lead.of(attack_lead(graph)))
          cap = whole_notes(tr.lead_max || ATTACK_LEAD_MAX)
          capped = lead > cap
          lead = cap if capped
        else
          lead = whole_notes(tr.lead)
        end
        ahead = lead - whole_notes(tr.nudge)
        @mutex.synchronize { tr.ahead = ahead; tr.capped = capped }
        (timeline || @session.timeline_nodes_in(graph)).each { |s| s.ahead = ahead if s.is_a?(MIDI::ClipSource) || s.is_a?(MIDI::Transform::Place) || s.is_a?(Sequence::Tween) } if graph
        ahead
      end

      # The attack time (a Length) of +graph+'s amplitude envelope: the
      # longest attack of envelopes made by amp_env, else of any envelope
      # (0 without envelopes).  A voice envelope with
      # GM2 time scaling (Notes::NoteEnvelope#gm, on by default) has a node
      # for its attack (the time times CC 73's factor), so its time as
      # given counts (CC 73 at its center).
      def attack_lead(graph)
        envs = GraphNode.graphs(@session.send(:to_nodes, graph)).grep(MB::Sound::Envelope).uniq
        amp = envs.select { |e| e.preset_name == :amp_env }
        times = (amp.empty? ? envs : amp).filter_map { |e| envelope_attack(e) }
        (times.max || 0).to_f.seconds
      end

      # The attack time in seconds of envelope +env+ (see #attack_lead), or
      # nil if it can't be known before playing (a node).
      def envelope_attack(env)
        t = env.attack_time rescue nil
        return t if t
        # (a cell, the attack as a knob: every track's inner numbers are;
        # live knobs M3b): its value now, as given
        # (a new instrument's lands with it: its definition, the attack as
        # given)
        k = env.respond_to?(:cell_of) ? env.cell_of(:attack) : nil
        d = k&.cell&.literal? ? (k.cell.next_written || k.cell.defined) : k&.latest_value
        return d.to_f if d.is_a?(Numeric)
        return nil unless env.respond_to?(:base_times)

        base = env.base_times[env.names[0]]
        return nil unless base.is_a?(Numeric) || (base.is_a?(Length) && !(base.respond_to?(:node) && base.node))
        Length.seconds(base, sample_rate: env.sample_rate).to_f
      rescue ArgumentError
        nil
      end

      # A lead or nudge in whole notes at the current tempo.
      def whole_notes(v)
        t = @session.transport
        case v
        when nil then 0r
        when Sequence::Duration then v.to_r
        when Length then Sequence::Duration.rational(t.whole_notes_of(Length.seconds(v, transport: t)))
        else Sequence::Duration.rational(v) * t.bar_length
        end
      end

      def check_offset(name, v)
        ok = v.nil? || v.is_a?(Length) || (v.is_a?(Numeric) && v.real? && v.finite?)
        raise ArgumentError, "#{name}: takes bars, a Duration, or a Length#{name == :lead ? ', or :attack / 0.5.attack' : ''} (got #{v.inspect})" unless ok
        raise ArgumentError, "lead_max: must be more than 0 (got #{v.inspect})" if name == :lead_max && v && !(v.is_a?(Numeric) ? v.positive? : v.to_seconds.positive?)
      end

      # Starts track +tr+ with +clip+ at +time+: builds its patch, or plays
      # its graph (resuming it if it was stopped).
      #
      # +line+ is for a carrying rebuild by the track's line typed again:
      # :clip if it gave +clip+, whose notes play then, :code if not
      # (Session::Carry.keep_clips).
      def start_track(tr, clip, time, fade, carry: false, spill: false, full_now: nil, numbers: true, rest: false, line: nil, check: nil)
        # A carrying rebuild (a bind's, a build knob's) builds for the clip
        # the playing graph was built for (a launch waiting to land has
        # already set the track's clip, and a kit's rows decide its voices;
        # the rebuilt clip sources play on what the old ones played, swaps
        # included: MIDI::ClipSource#carry_adopt), and leaves the track's
        # clip as it is (carry-1; SessionFuzz's :carry relation).  A line that
        # gives other notes is built for those, and so is what takes its place
        # before it lands (a bind in the same bar).
        waits = @session.waiting_line(tr.name) if carry && !rest
        # (with a clip queued for later, the track's clip is that one, and the
        # waiting line's is what its build was built for)
        clip = @session.built_clip(tr.name) || clip if waits == :clip && line != :clip && time && @session.swap_waits?(tr.name, time)
        line = :clip if waits == :clip
        line ||= waits
        clip = tr.clocked_clip(clip) if carry && line == :clip
        if carry && (built = @session.built_clip(tr.name))
          # (not a melody's block over a kit's beat, or the other way: its
          # line gave it the clip it can play, and there is nothing to carry)
          carry = false if built.is_a?(Sequence::Kit) != clip.is_a?(Sequence::Kit)
          clip = built if carry && line != :clip
        end
        musical = time
        time = early(tr, time)
        if tr.patch? && clip && clip.equal?(tr.clip) && @session.ringing?(tr.name) && !@session.playing_after_queue?(tr.name) && kept_build?(tr)
          # (not an older graph's tail under the one that plays: an `fx` then
          # changed nothing)
          # Still ringing out with this clip: bring the same graph back
          wake_kept(tr.name, time) { @session.resume(tr.name, start_time: time, fade: 0) }
        elsif tr.patch?
          raise ArgumentError, "Track #{tr.name.inspect} has a patch; give it a clip to play" if clip.nil?
          sound = @session.container?(tr.name)&.sound_state if numbers
          build = -> { landing_builds(tr.name, time) { build_patch(tr, clip, carry) } }
          reaching = -> { carry ? carry_reach(tr.name, &build) : build.call }
          if @session.landing_line? && !carry && !check
            need = start_need(tr, clip)
            graph, ready = @session.built(need.key) { need.build.call(time) }
            timeline = ready.timeline_nodes
          else
            graph = check ? check.call(reaching) : reaching.call
            timeline = @session.timeline_nodes_in(graph)
          end
          container = @session.container?(tr.name)&.take_in!
          @mutex.synchronize { (@built ||= {})[tr.name] = graph }
          set_ahead(tr, graph, timeline)
          time = early(tr, musical) # (an attack lead is measured on the new graph)
          # (a generator clip's first cycles, edge tables, and chase, made
          # here, not where the graph lands: Session#prepare_clips; a
          # carrying rebuild's sources go on with the playing clips)
          @session.prepare_clips(timeline, time) unless (carry && line != :clip) || time.nil?
          @session.add(ready || graph, name: tr.name, start_time: time, fade: fade || 0, description: "#{tr.name}: #{name_of(clip)}",
                       # (the warm-up's copy reads the sandbox's knobs, so it plays:
                       # Library::Generators.copy_reading)
                       # (with the way in for its keys, which a carry hands over)
                       warm: warm_copy(tr, clip),
                       carry: carry, clip: clip,
                       spill: spill, full_now: full_now, container: container, line: carry ? line : nil)
          # (a live cable wired while the track didn't play lets go of the
          # build it was shown on)
          @session.prune_cable_voices(tr.name)
          land_numbers(tr.name, last_change(tr.name), sound) if numbers
          note_copy_build(tr.name, tr.build_rev) if one_synth?
          @mutex.synchronize { tr.clip = clip } unless carry || rest
        elsif @session.resumable?(tr.name) && @session.keeps_graph?(tr.name, tr.graph)
          clip = nil unless plays_clips?(tr)
          @session.resume(tr.name, start_time: time, fade: fade || 0)
          @session.swap(tr.name, clip, start_time: time) if clip && !clip.equal?(tr.clip)
        else
          clip = nil unless plays_clips?(tr) # (the one of an instrument there before)
          @session.add(tr.graph, name: tr.name, start_time: time, fade: fade || 0, container: @session.container?(tr.name))
          @session.swap(tr.name, clip, start_time: time) if clip
        end
        @mutex.synchronize { tr.clip = clip } if clip && !carry && !rest
        last_change(tr.name)
      end

      # The numbers track +name+'s new graph wrote where its cells have others
      # (a build knob turned while the track was stopped: a kit's tune, whose
      # hats stayed at the old pitch), landing with +start+, its Change.
      # +sound+ is the container's state before the build, for undo.
      def land_numbers(name, start, sound, shift: false)
        c = @session.container?(name) or return
        return unless c.new_numbers?

        c.rebuilt!(shift: shift).land(@session, start&.time, after: start)
        sound_change(name, sound)
      end
      private :land_numbers

      # Runs the block, a carrying rebuild of track +name+: its clip sources take
      # over the playing ones, swaps included, so its drum kits cover those
      # clips' keys too (Sampler::Reach).
      def carry_reach(name, &block)
        clips = @session.timeline_nodes_of(name).grep(MIDI::ClipSource).flat_map { |n| [n.ring_clip, n.pending_clip, n.clip].compact }
        Sampler::Reach.covering(clips, &block)
      end
      private :carry_reach

      # What `fadein` of track +name+ builds, where it plays its clip anew
      # (PlaybackMethods#fadein; a line with a bar to come: Session::LineBuilds).
      public def start_needs(name)
        tr = tracks[name]
        return [] unless tr&.patch? && tr.clip && plays_anew?(name) && !resting?(name)
        [start_need(tr, tr.clocked_clip(tr.clip))]
      end

      # True if nothing is kept of track +name+ that a resume could bring back.
      public def plays_anew?(name) = !@session.resumable?(name) && !@session.fading_out?(name) && !@session.playing_after_queue?(name)

      # A copy of track +tr+'s build for +clip+, to warm its code with.
      def warm_copy(tr, clip)
        -> { copy = Library::Generators.copy_reading(clip, Session.current); with_keys(tr.name, copy, Session.current) { build_in_ring(tr, copy) } }
      end
      private :warm_copy

      # The build of track +tr+ for +clip+, for a line with a bar to come: known
      # by its patch, its clip, and the numbers its build knobs give.  It takes
      # its start time and gives [the graph, the graph ready to start], all that
      # #start_track does before the start and that takes long.
      def start_need(tr, clip)
        numbers = build_knobs_of(tr.name).filter_map { |n| (k = @session.knob_named(n)) && "#{n} #{@session.waiting_turn(k)&.first || k.value}" }
        Session::LineBuilds::Need.new(["track #{tr.name}", tr.build_rev, clip.__id__, *numbers], ->(time) {
          graph = landing_builds(tr.name, time) { build_patch(tr, clip) }
          container = @session.container?(tr.name)&.take_in!
          timeline = @session.timeline_nodes_in(graph)
          set_ahead(tr, graph, timeline)
          @session.prepare_clips(timeline, early(tr, time))
          ready = @session.prepare_graph(graph, tr.name, container, "#{tr.name}: #{name_of(clip)}")
          @session.warm_ahead(tr.name, ready, warm_copy(tr, clip), time)
          [graph, ready]
        })
      end
      private :start_need

      # Runs the block, a build of track +name+ that starts at +time+, with its
      # build knobs at the values that turns still waiting give them by then
      # (`turn :"x/tune", -5`, then another clip before the bar: the clip's
      # kit was built at the old tune, and its hats' numbers landed last).
      def landing_builds(name, time)
        knobs = build_knobs_of(name).filter_map { |n|
          k = @session.knob_named(n) or next
          v, at = @session.waiting_turn(k)
          [k, v] unless v.nil? || k.build_turned? || (time && at && at > time)
        }
        knobs.each { |k, v| k.build_value = v }
        yield
      ensure
        knobs&.each { |k, _| k.build_value = nil }
      end
      private :landing_builds

      # Rebuilds track +tr+'s playing graph (a bind, a build knob's turn, a
      # new instrument, a redefined patch block) at launch point +point+,
      # by default the track's launch point, or, while the track is in
      # sound design (UI::Design.designing?: `design :x`, the sound
      # screen's track; the maintainer, 2026-10-30/31: "Next buffer in sound
      # design only", "Immediately or within 1 beat if working on sound
      # design"), on the next buffer when every state carries and the next
      # beat otherwise.  +carry+ carries the running state (Session::Carry),
      # +spill+ lets what can't carry ring out under the new graph.  Returns
      # the Change (see #start_track, also for +line+).  +to_come+ is the track's
      # clip again if a clip change waits to land after this.
      # +check+ is called with the build (a Proc) and returns its graph, before
      # anything plays it, or raises if it won't do (a bind's: LiteralBinding).
      def rebuild_track(tr, point, fade, carry:, spill: true, line: nil, to_come: nil, check: nil)
        point ||= LaunchPoint::NONE
        if !point.given? && designing?(tr.name)
          time = resolve(1/4r, tr, point)
          now = @session.now
        else
          time = resolve(tr.q || @quant, tr, point)
          now = nil
        end
        # (a synth that only the keys play changes at once, as nothing of the
        # set waits for its bar)
        if resting?(tr.name)
          rest = silent_clip(tr.name, tr.clip)
          return start_track(tr, rest, point.given? ? time : @session.now, fade, carry: carry, spill: spill, numbers: false, rest: true, line: line && :code, check: check)
        end
        start_track(tr, tr.clip, time, fade, carry: carry, spill: spill, full_now: now, numbers: false, line: line, check: check).tap {
          # (a clip queued for later is still the one to come: MIDI::ClipSource#stands_for)
          @mutex.synchronize { tr.clip = to_come } if to_come && @session.swap_waits?(tr.name, time)
        }
      end

      # True while track +name+ is in sound design (see #rebuild_track).
      def designing?(name)
        UI::Design.designing?(name)
      end

      # Runs the block with the random generators at +seeds+ ([rng, seed]), and
      # puts them back.
      def self.from_seeds(seeds)
        MB::Sound.keeping_random_state {
          Internal.restore_rng(seeds[0].dup, seeds[1])
          yield
        }
      end

      # Builds track +tr+'s patch for +clip+.  Each build remembers the
      # random generator's state it started from; a rebuild that carries
      # the running state (+carry+: a bind's or a build knob's; see
      # Session::Carry) builds from that same state, outside the root
      # generator's stream, so the seeds it draws (unison layouts, random
      # phases, noise) are the replaced graph's and its voices continue
      # where those left off (sound-design-2).
      def build_patch(tr, clip, carry = false)
        build = -> { with_keys(tr.name, clip) { build_in_ring(tr, clip) } }
        saved = carry && @mutex.synchronize { @build_rngs[tr.name] }
        if saved
          # (the same line again: its check built it from these seeds)
          checked = take_checked_build(tr, clip, saved)
          return checked ? checked.graph : Arrangement.from_seeds(saved, &build)
        end
        if (checked = take_checked_build(tr, clip))
          # (#track's check built the patch for this rebuild through its
          # effect insert, drawing what this build would have)
          @mutex.synchronize { @build_rngs[tr.name] = checked.start }
          return checked.graph
        end
        if !carry && (kept = take_kept_build(tr, clip))
          # (the same, by the `track` line before this one)
          @mutex.synchronize { @build_rngs[tr.name] = kept.start }
          return kept.graph
        end
        start = [Internal.root_rng.dup, Internal.root_seed]
        graph = build.call
        @mutex.synchronize { @build_rngs[tr.name] = start }
        graph
      end

      # The last change made for +name+ by the command running now.
      def last_change(name)
        group = Session.context&.command
        group && group.changes.reverse.find { |c| c.subject == name }
      end

      # True if +value+ is a Kit with rows +old+ doesn't have (a patch built
      # from +old+ has no voices for them, so it is built again instead of
      # swapped).
      def new_rows?(old, value)
        return false unless value.is_a?(Sequence::Kit)
        return true unless old.is_a?(Sequence::Kit)
        !(value.rows.keys - old.rows.keys).empty?
      end

      # A swap target for Kit +value+ replacing Kit +old+: +value+ with a
      # silent looping row for each row of +old+ it doesn't have, so those
      # rows stop on the swap instead of playing on (swaps match kit rows
      # by name, and a row missing from the new kit was left alone: a dnb
      # drop's kick and snares kept playing through the hats-only
      # breakdown; patches-5, 2026-10-13).  Other values pass through.
      def silence_dropped_rows(old, value)
        return value unless old.is_a?(Sequence::Kit) && value.is_a?(Sequence::Kit)
        dropped = old.rows.keys - value.rows.keys
        return value if dropped.empty?
        Sequence::Kit.new(value.rows.merge(dropped.to_h { |k| [k, MB::Sound.seq(MB::Sound::R).n1.loop] }))
      end

      # False if the graph last built for track +tr+ has a node that can't
      # play clip +value+ by a swap (a node with #plays_clip?, e.g. a drum
      # kit built for another clip's notes or velocity curve; see
      # Drums::Kit#plays_clip?), so the patch is built again for it.
      #
      # A track playing a kit entry given a transpose (L.kit.tr909.transpose(2),
      # Library::KitEntry) builds its patch again for every clip: the kit
      # was built for the moved notes.
      def swappable?(tr, value)
        return false if InstrumentPatch.entry_of(tr.patch)&.given&.key?(:transpose)
        graph = @mutex.synchronize { @built&.[](tr.name) }
        return true if graph.nil? || !value.is_a?(Sequence::Clip)

        outputs = graph.respond_to?(:outputs) ? graph.outputs : Array(graph)
        outputs.flat_map { |n| n.is_a?(GraphNode) ? GraphNode.graph(n) : [] }.uniq.all? { |n|
          !n.respond_to?(:plays_clip?) || n.plays_clip?(value)
        }
      end

      def check_clip(tr, value)
        ok = value.is_a?(Sequence::Clip) || value.is_a?(Sequence::Kit) || value.is_a?(Hash)
        raise ArgumentError, "Track #{tr.name.inspect}: give a Clip, a Kit, :on, :off, or :keep (got #{value.class})" unless ok
        # (a stopped one started, and then the clip was refused)
        return if tr.patch? || plays_clips?(tr)
        raise ArgumentError, "Track #{tr.name.inspect} doesn't play any clips: its sound is a graph (`track #{tr.name.inspect}, clip, instrument` gives it one)"
      end
    end
  end
end
