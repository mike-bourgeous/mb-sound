module MB
  module Sound
    # Console methods for arranging and performing a live set (see
    # Arrangement and design/notes/arrangement.md): tracks, scenes, mutes
    # and solos, undo, and the take.  MB::Sound extends itself with this
    # module.
    #
    # Example (bin/sound.rb):
    #     bass_a = seq(A1, A1, rest, A2, A1, rest, G1, E1).n8.loop
    #     track(:bass, q: 1) { |c| c.tone.saw.lp4(600, resonance: 0.4) * c.amp_env }
    #     track :pad, 220.hz.triangle.at(-18.db)
    #     scene :intro, pad: :on
    #     scene :verse, pad: :on, bass: bass_a
    #     go :intro
    #     go :verse          # => scene :verse lands 3:1 (queued)
    #     mute :pad          # now, with a 5 ms declick
    #     unmute :pad, on: :bar
    #     go :drop, at: bar(33)   # or in: 2.bars, on: 4 (bars), on: :beat
    #     solo :bass; solo   # solo, then clear solos
    #     undo               # the last change, at the next bar
    #     take.save          # a replay script of everything played
    module ArrangementMethods
      # Defines a track (see Arrangement#track): a named player that
      # remembers its patch (a block building a graph from a clip) or graph,
      # its clip, and its launch quantization +q:+.  `bg :name, clip` and
      # scenes play clips on it.  +lead:+ plays it early (bars, a Duration
      # or Length, or :attack for its amp envelope's attack, so slow pads
      # peak on the beat, or `0.5.attack` for a fraction of that
      # attack; capped at 1 bar unless +lead_max:+ says
      # otherwise), +nudge:+ moves its notes by a fixed time (e.g.
      # `nudge: 6.ms` pulls a backbeat late).  +send:+ sends it to buses
      # (`send: { verb: -12.db }`; +pre_send:+ pre-fader, +pre_mute_send:+
      # pre-mute) and +to:+ plays it into a bus instead of the master (see
      # BusMethods).  +clock:+ plays its clips on a clock
      # (`track :bowl, clock: :tide do |c| ... end`; see MB::Sound::Clock).
      # Also available as #define_track.
      # +trigger: true+ makes it a trigger track, heard only by sidechain readers
      # (see SidechainMethods#sidechain).
      #
      # A library instrument plays the track's clips (library-instruments-1):
      # an Entry or a preset's name, optionally with the clip it plays
      # (either order), e.g. `track :bass, L.inst.dnb.dnb_reese`, `track
      # :bass, :dnb_reese`, `track :bass, riff, :dnb_reese` (then `bg :bass,
      # riff` or a scene plays it).  The same as `track(:bass) { |clip|
      # preset :dnb_reese, midi: clip }`.  Giving a playing track another
      # instrument builds it again at its launch point (one undo step).
      # Resonator effects play as struck instruments (`track :bells,
      # L.fx.bell` is L.inst.bell); other effects raise with where they go.
      #
      # A track named like a playing `bg` graph takes the name over: with a
      # graph, or a patch and a clip, it plays in place of the graph at its
      # launch point; a patch with no clip yet leaves the graph playing
      # until `bg :name, clip` (gen-ux-1).
      #
      # +fx:+ is the track's effect insert (Arrangement::Fx): `track :keys,
      # L.inst.tine_piano, fx: L.fx.reverb.hall`, a chain `fx: [:juno1,
      # :hall]`; it stays through new instruments until given again (#fx
      # swaps it on a playing track).
      #
      # +at:+, +on:+, and +in:+ say when it is heard (LaunchPoint): a playing
      # track's new sound lands there, and a track with a clip or a graph that
      # doesn't play starts there, in one undo step.  Returns the journal entry.
      #
      #     track :lead, L.inst.reese, riff, at: bar(9)
      #     track :lead, L.inst.acid, at: bar(17)       # another instrument from bar 17
      #
      # A track's name alone gives the track itself, which the console prints
      # as its line: `track(:bass).clip` is the clip it plays.
      #
      # (A trial: with Session::Container::Run.enabled, `track` alone stands
      # for the voice in a `wire` line's source: `wire :"lead/cutoff",
      # track.hz.lfo, 1.oct` gives every voice an LFO of its own.)
      def track(name = nil, *values, q: Arrangement::KEEP, fade: Arrangement::KEEP, lead: Arrangement::KEEP, nudge: Arrangement::KEEP, lead_max: Arrangement::KEEP, to: nil, send: nil, pre_send: nil, pre_mute_send: nil,
                clock: Arrangement::KEEP, trigger: false, fx: Arrangement::KEEP_FX, level: nil, pan: nil, at: nil, on: nil, in: nil, **others, &patch)
        if name.nil?
          return Session::Container::PerVoice.new if Session::Container::Run.enabled && patch.nil?
          raise ArgumentError, 'track takes a name (track :lead, ...)'
        end
        session = Session.current
        # (track-strip-2: `track :pad, ..., gain: -6.db` and other guesses
        # say which keyword works)
        return MB::Sound.live_error(ArgumentError.new(Arrangement.track_keyword_message(name, others.keys))) unless others.empty?
        point = LaunchPoint.of(binding) or return nil
        keep = Arrangement::KEEP
        bare = values.empty? && patch.nil? && [q, fade, lead, nudge, lead_max, clock].all? { |v| v.equal?(keep) } && [to, send, pre_send, pre_mute_send, level, pan].all?(&:nil?) && !trigger && fx.equal?(Arrangement::KEEP_FX)
        if bare && name.is_a?(Symbol) && session.arrangement.tracks.key?(name)
          # (ux-friction-5: the maintainer's bare `track :piano` on a track
          # wanted to see it; and "How do I get the clip from the track to
          # mutate it?": the track itself, which prints as `ruby :piano`
          # does)
          return session.arrangement.tracks[name] unless point.given?
          return MB::Sound.live_error(ArgumentError.new("track #{name.inspect} with only a time changes nothing: `bg #{name.inspect}, #{point}` starts it there"))
        end
        define = -> { session.arrangement.track(name, *values, q: q, fade: fade, lead: lead, nudge: nudge, lead_max: lead_max, to: to, send: send, pre_send: pre_send, pre_mute_send: pre_mute_send, clock: clock, trigger: trigger, fx: fx, level: level, pan: pan, at: point, &patch) }
        return track_at(name, point, &define) if point.given?
        result = define.call
        if result.is_a?(Symbol) && (patch || !values.empty?) && !Session.context&.time && MB::Sound.live? &&
           Internal.user_call?(caller_locations(1, 1).first) && !session.playing_after_queue?(name)
          # (ux-friction-1 round 2: his third take redefined a stopped
          # track's voice and saw only `=> :test`, like round 1's fx)
          # (his hardware test, 2026-12-20: the hint offered `launch`, whose
          # one-argument form launches the cue; bg :name alone starts it)
          $stdout.puts "\e[2mtrack #{name.inspect}: #{name.inspect} isn't playing, so its new sound plays from its next launch: #{ArrangementMethods.start_hint(session.arrangement, name)}\e[0m"
        end
        result
      end
      alias define_track track

      # The tracks playing now, or with nothing playing, those the next
      # start (`play`, `start`, `go`, NAV Space) starts: a loaded set's
      # tracks as they were playing when it was saved.  Given track names,
      # the next start with nothing playing starts those (nothing starts
      # now): the `playing` line a set document ends with (knobs fixes 2,
      # his "sets save their playing state").  Returns the names.
      #
      # Example (bin/sound.rb):
      #     preset :gig       # Loaded set gig: tracks drums, bass; play starts :drums, :bass, as saved
      #     playing           # => [:drums, :bass]
      #     play              # starts them
      #     playing :drums    # the next play (with nothing playing) starts only :drums
      def playing(*names)
        session = Session.current
        arr = session.arrangement
        names = names.flatten
        unless names.empty?
          arr.start_tracks = names
          return arr.start_tracks
        end
        now = arr.tracks.keys.select { |n| arr.clip_playing?(n) }
        now.empty? ? arr.start_tracks : now
      end

      # How to start stopped track +name+ of +arrangement+: `bg :name
      # starts it`, and the scenes that play it (`go :drop`), for the hints
      # after `track` and `fx` on a stopped track and after loading a set.
      def self.start_hint(arrangement, name)
        scenes = arrangement.scenes.select { |_, sc| (v = sc.values[name]) && !%i[off cut keep].include?(v) && v != false && !v.is_a?(Numeric) }.keys
        go = scenes.empty? ? '' : " (or #{scenes.first(3).map { |n| "go #{n.inspect}" }.join(', ')})"
        "bg #{name.inspect} starts it#{go}"
      end

      # Removes track +name+ from the set: it stops on the next beat (a
      # 5 ms declick, never a long fade) if it plays, its name is free again, and undo puts it back as it was (one undo
      # step).  Its knobs go with it (their values, cells, and learned or
      # assigned controllers: undo brings them back too), so a new track of
      # that name starts from its own; its level, pan, and routes stay.  An
      # armed track is disarmed with it; one a scene gives a value is
      # refused with why.  A bus or a player of that name goes too: untrack,
      # #unplay, and #unbus each take out whatever has the name.  d in the
      # tracks pane (twice) does it too.
      #
      # +at:+, +on:+, and +in:+ (LaunchPoint) take it out there instead, on the
      # exact sample: until then it plays, and its knobs, scenes, and name
      # are looked at then (Session::LaterLines).
      #
      #     untrack :clap_ref
      #     undo               # it's back
      #     untrack :clap_ref, at: bar(17)
      def untrack(name, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        take_out('untrack', name, point)
      end

      # Takes out what #play or #bg started: a track, a player, or a bus,
      # whatever has the name, as #untrack does.  `stop :pad` only stops it.
      #
      #     unplay :pad
      #     undo               # it's back
      #     unplay :pad, on: :bar
      def unplay(name, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        take_out('unplay', name, point)
      end

      # Clears the set (fixes-15): stops everything now and takes out the
      # tracks, scenes, flow, knobs, buses, routes, mute groups, clocks,
      # racks, and master chain, so a new set starts empty (a demo does
      # this first).  The tempo, meter, key, tuning, and master gain stay.
      # One undo step: undo puts the whole set back, its players at the
      # next bar.  Refused while a track is armed or wired.  Prints what
      # it cleared.  Plain bg players and stopped ones kept for resume go
      # too.  The guesses `reset`, `clear_all`, `Session.clear`, ... and
      # `help clear` point here; `clear` clears the screen.
      #
      #     clear_set
      #     undo               # the set is back
      def clear_set
        s = Session.current
        what = s.set_summary
        return nil if s.clear_set.nil?

        puts "clear_set: #{what.empty? ? 'the set was empty' : "cleared #{what}"} (undo puts it back)#{"; #{PlaybackMethods::STILL_PAUSED}" if s.transport_paused?}"
        true
      end

      # Gives track +name+ the effect insert +effects+ (Arrangement::Fx): a
      # library effect (`L.fx.reverb.hall`, `:hall`, `{ reverb: :plate }`;
      # followed by DSL methods, `L.fx.room_smash.limit`, it is a new
      # effect, saved as written), an effect rack (`rack(:glue)`, `arack { |sig| ... }`, or a named
      # rack's name: `:glue`, also one `master.save_rack :glue` saved), a
      # Proc taking the signal, or a list of those, processing what its
      # instrument or patch plays; `:off` takes it out.  On a playing track
      # it lands at the track's launch point (or +on:+/+in:+/+at:+), the
      # instrument's notes carrying on and the old effect's tail ringing
      # out: journaled, one undo step; returns the journal entry.  A
      # stopped track plays it from its next launch.  With only a name,
      # returns the track's insert, an Array that prints as Ruby (empty for
      # none): `fx :keys` shows `[:juno1, ->(sig) { sig.lp4(900) }]`, its
      # blocks built on a stand-in input as set documents save them
      # (Arrangement::Fx::Chain; `.source` gives the text).
      #
      #     fx :keys, L.fx.reverb.hall
      #     fx :keys, [:juno1, :hall], on: :bar
      #     fx :drums, L.fx.room_smash.limit(ceiling: -1.db)
      #     fx :keys, :glue                # a rack (master.save_rack :glue)
      #     fx :keys, :off
      #
      # A picture (`big :title, 'Hello'`, `big_scope :wave`) takes effects too, a
      # Proc of the picture: `fx :title, ->(pic) { pic.fuzz(0.1).tear }`.
      # Each has a knob of 0..1 named after it (:"title/fuzz"), which turns
      # and takes cables; :off takes them all out (help :stage).
      #
      # A block is not an effect: Ruby would drop it silently (the
      # maintainer's `fx(:sub) { it.pan(1) }` changed nothing), so a block
      # warns once per line, naming the Proc spelling, and is ignored.
      def fx(name, effects = Arrangement::KEEP_FX, *_more, at: nil, on: nil, in: nil)
        unless _more.empty?
          # (ux-friction-1: the maintainer's guesses at a chain)
          list = [effects, *_more].map { |e| e.is_a?(Library::Entry) ? e.head_path : e.inspect }.join(', ')
          return MB::Sound.live_error(ArgumentError.new("fx #{name.inspect} takes one effect or a list: fx #{name.inspect}, [#{list}] (a list chains them in order)"))
        end
        if block_given?
          n = name.inspect
          Internal.warn_once_per_site(:fx_block,
            "fx #{n} takes its effect as an argument, not a block, so the block was ignored#{' and nothing changed' if effects.equal?(Arrangement::KEEP_FX)}; " \
            "give a Proc taking the track's signal: fx #{n}, ->(s) { s.pan(1) }")
        end
        if (board = Stage::Board.of(Session.current)).elements.key?(name)
          return picture_fx(board, name, effects, at || on || binding.local_variable_get(:in))
        end
        arrangement = Session.current.arrangement
        if effects.equal?(Arrangement::KEEP_FX)
          tr = arrangement.tracks[name] or raise ArgumentError, "fx #{name.inspect}: no track #{name.inspect}#{GraphIO.suggest(name, arrangement.tracks.keys)}"
          return Arrangement::Fx::Chain.new(tr.fx || [], arrangement: arrangement, track: name)
        end
        point = LaunchPoint.of(binding) or return nil
        result = arrangement.fx(name, effects, point)
        if result.is_a?(Symbol) && !Session.context&.time && MB::Sound.live? && Internal.user_call?(caller_locations(1, 1).first)
          # (ux-friction-1: fx on a stopped track returned :pluck and he
          # couldn't tell anything had happened until his next `bg :pluck`)
          tr = arrangement.tracks[name]
          what = tr&.fx ? Arrangement::Fx.label(tr.fx) : 'no effect'
          $stdout.puts "\e[2mfx #{name.inspect}: #{name.inspect} isn't playing, so #{what} plays from its next launch: #{ArrangementMethods.start_hint(arrangement, name)}\e[0m" unless Session.current.playing_after_queue?(name)
        end
        result
      rescue Arrangement::Fx::Error => e
        MB::Sound.live_error(e)
      end

      # #fx for picture +name+ (`big :title, 'Hello'`): a Proc of the picture,
      # whose effects each get a knob (Stage::Effects).
      private def picture_fx(board, name, effects, point)
        return board.elements[name].fx if effects.equal?(Arrangement::KEEP_FX)
        raise ArgumentError, "a picture's effects change at once; to move one on the bar, turn its knob: turn :\"#{name}/fuzz\", 1, on: :bar" if point

        board.fx(name, effects)
      rescue ArgumentError, NoMethodError => e
        MB::Sound.live_error(e.is_a?(ArgumentError) ? e : ArgumentError.new(e.message))
      end

      # Lists the tracks: name => "q:1 bass_a (playing)", with the
      # instrument a track plays when known ("sf2 Harpsichord",
      # "L.inst.bar").  Words or a Regexp keep the tracks whose name or line
      # matches: `tracks('harpsichord')` finds the tracks playing it.
      def tracks(query = nil)
        Session.current.arrangement.track_info(query)
      end

      # Defines a scene (see Arrangement#scene): the state of every track,
      # e.g. `scene :verse, pad: :on, bass: bass_a, drums: beat`.  Also
      # available as #define_scene.
      def scene(name, q: nil, fade: nil, others: :stop, **values, &block)
        Session.current.arrangement.scene(name, q: q, fade: fade, others: others, **values, &block)
      end
      alias define_scene scene

      # Lists the scenes, marking the one launched last.
      def scenes
        Session.current.arrangement.scene_info
      end

      # True when the running command was typed at the console: no
      # scheduled block's or set action's time, or a take replaying a
      # console line (Take::Replay runs each line with its issue time as
      # the context's time; sf2-levels-1: a replayed `go :breakdown` typed
      # while the flow played launched the scene instead of seeking the
      # flow, so the replay never reached the seek's timeline pass and ran
      # every later line nowhere).  A set action a replayed line starts
      # (a flow pass) carries its own time, so it is no console line.
      def self.console_line?
        ctx = Session.context
        return true if ctx.nil? || ctx.time.nil?
        ctx.replaying? && ctx.source == :replay && ctx.time == ctx.now
      end

      # Launches a scene at its launch point (+on:+, +in:+, or +at:+
      # overrides it; see LaunchPoint and Arrangement#go).  Returns the journal entry, which says where it
      # lands.  Also available as #launch_scene.  With no name, starts
      # playback (see TransportMethods#start).
      #
      # Typed at the console while a flow plays, `go` seeks within the flow
      # (maintainer, 2026-10-18: "Seek within the flow"; `go :outro` used
      # to land and then the flow's next scenes took over): the flow jumps
      # to the section that plays the scene (Form::Playback
      # #section_for_scene: the next one forward, else the nearest behind),
      # a :seek change at the scene's launch point, and plays on from
      # there.  +section:+ picks the section by name when several play the
      # scene (`go :drop, section: :drop2`).  When no section plays it, the
      # scene launches and the flow ends where it lands ("you're driving";
      # `start` plays the flow again), and it says so.
      def go(name = nil, section: nil, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        return start(at: point) if name.nil?

        arr = Session.current.arrangement
        pb = arr.playback
        console = pb && !pb.ended? && ArrangementMethods.console_line?
        if section
          return MB::Sound.live_error(ArgumentError.new("go #{name.inspect}, section: #{section.inspect}: no flow is playing")) unless pb && !pb.ended?
          choices = pb.sections_for_scene(name)
          unless choices.include?(section)
            return MB::Sound.live_error(ArgumentError.new(
              "go #{name.inspect}, section: #{section.inspect}: sections playing #{name.inspect}: #{choices.empty? ? 'none' : choices.map(&:inspect).join(', ')}#{Form.suggest(section, choices)}"
            ))
          end
        end
        if console && (section ||= pb.section_for_scene(name))
          sc = arr.scenes[name]
          point = LaunchPoint.on(sc&.q || arr.quant || :bar) unless point.given?
          entry = seek(section, at: point)
          others = pb.sections_for_scene(name) - [section]
          also = others.empty? ? '' : "; also #{others.map(&:inspect).join(', ')}: go #{name.inspect}, section: #{others.first.inspect}"
          if entry
            # (fixes-15: "(101:1)" alone read as where the section is; it
            # is where the seek lands, here before the section's place)
            lands = entry.respond_to?(:lands) ? entry.lands : nil
            to = pb.seek_target(section)
            way = to && lands ? (to < lands.pos ? ' back' : to > lands.pos ? ' ahead' : '') : ''
            place = to ? " (#{arr.session.stamp(to)})" : ''
            puts "\e[2mgo #{name.inspect}: #{lands ? "at #{lands}" : 'when it lands'} the flow seeks#{way} to its section #{section.inspect}#{place} and plays on from there#{also}\e[0m"
          end
          return entry
        end

        entry = arr.go(name, at: point, fade: fade)
        if console && entry.respond_to?(:lands) && entry.lands
          at = pb.end_at(entry.lands.pos)
          puts "\e[2mgo #{name.inspect}: no section of the flow plays it, so the flow ends at #{at}; you're driving (start plays the flow again)\e[0m"
        end
        entry
      end
      alias launch_scene go

      # Plays a clip slot of track +name+ (the clip matrix: see
      # Arrangement::ClipMatrix): +ref+ is a slot index or a clip's name
      # (`.named(:bass_b)`, a capture like :bass_1).  The `bg :bass, clip`
      # path: journaled, one undo step, at the track's launch point or
      # +on:+/+in:+/+at:+.  Returns the journal entry.
      #
      #     launch :bass, :bass_b
      #     launch :bass, 3, on: :beat
      def launch(name, ref, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        Session.current.arrangement.launch(name, ref, at: point, fade: fade)
      end

      # Replaces track +name+'s clip with a transformed copy at its launch
      # point (one change, one undo step; the copy gets a version mark,
      # e.g. :bass_a_v2, then :bass_a_v3, and becomes a slot; what made it
      # shows in the clip detail pane and the undo step's label):
      # `transpose: 2`
      # (an octave is 12), `legato: 0.8`, `swing: 0.6`, `quantize: 1/16r`
      # (or true), or one of :reverse, :halftime (twice as long),
      # :doubletime (half as long), :double (played twice), :half (its
      # first half).  Returns the journal entry.  A stopped track isn't
      # started: the version becomes the clip its next launch plays (the
      # version is returned).
      #
      # Note edits (the clip editor's lines; Sequence::NoteEdit) change
      # single notes, picked by index with `notes:` (a kit's row with
      # `row:`), and write the version as a literal, `seq(...)` or
      # `events(...)` (Sequence::SeqLiteral), to edit
      # by hand (a generator clip is baked to its first cycle first): move:,
      # lengthen:, transpose:/quantize: with notes:, velocity:, accent:,
      # slide:, flam:, add: [start, length, note], :delete, duplicate:,
      # shift: with from:.
      #
      #     tweak :bass, transpose: -12
      #     tweak :bass, :reverse, on: :beat
      #     tweak :bass, move: 1/16r, notes: 3
      #     tweak :bass, add: [1/4r, 1/16r, E2]
      #     tweak :drums, :delete, notes: 2, row: :sd
      #
      # A block gets the clip and gives the new one, so any clip method
      # works; `track(:bass).clip` reads the clip.
      #
      #     tweak(:bass) { it.legato(1) }
      #     tweak(:bass) { |riff| riff.transpose(5).swing(0.6) }
      def tweak(name, op = nil, at: nil, on: nil, in: nil, fade: nil, **opts, &block)
        point = LaunchPoint.of(binding) or return nil
        Session.current.arrangement.tweak(name, op, at: point, fade: fade, **opts, &block)
      end

      # Makes a number in track +name+'s patch turnable (live literals): a
      # new knob, :"bass/resonance" for `lp4: :resonance` (`as:` names it,
      # `range:` ranges it; else the Param names table's range for the
      # param, holding the literal's value), and the patch built again with
      # `knob(:"bass/resonance")` in that argument's place, swapped in at the
      # track's launch point (`on:`, `in:`, `at:`) keeping its routing.
      # The new graph sounds the same at the knob's starting value, and it
      # takes the old one's running state on the swap frame (held notes,
      # phases, envelope levels, filter states; Session::Carry): where every
      # stateful node matched, bit for bit; delays and reverbs start fresh
      # behind a 5 ms crossfade.  +what+ is { method => param } (the
      # DSL method that took the literal: lp4, amp_env, filter, ...; `nth:`
      # which of the patch's calls of it, in the order the patch makes them) or a graph
      # document param's name (a preset's param no knob drives).  One undo
      # step: undo brings the literal (the old patch and graph) back.
      # Returns the swap's journal entry.  The inspector (ui :sound) runs
      # it for a picked param on Enter.
      #
      #     bind :bass, lp4: :resonance           # knob :"bass/resonance"
      #     bind :bass, amp_env: :attack, as: :att
      #     bind :bass, env: :t2                  # env([[1, 0.01], [0.6, 0.3]])'s second time: :"bass/t2"
      #     bind :bass, env: :t2_level            # its level (:t1_curve a segment's curve)
      #     bind :bass, curve: :release           # a chained .curve(release: 30): :"bass/release_curve"
      #     bind :bass, cutoff: :cut              # preset :dnb_reese's param follows knob :cut
      #
      # Settings the code didn't write (a keyword left at its default, like
      # `filter(:highpass, cutoff: 150)`'s quality; an lfo's frequency from
      # the Pitch it was called on, `4.8.hz.lfo`; a tone's starting phase)
      # and settings read once while the patch builds (a softclip's
      # threshold) bind as build knobs (editability-1): the patch is given
      # the knob's value as it builds, so each turn rebuilds the track (its
      # state carried), a step a key in the inspector.
      #
      #     bind :pad, filter: :quality           # quality: 0.7071 (the default) as knob :"pad/quality"
      #     bind :pad, lfo: :frequency            # 4.8.hz.lfo: :"pad/frequency", turn rebuilds
      #
      # A literal in a block of the track's effect insert (`fx :pad,
      # ->(sig) { sig.lp4(900) }`) binds the same way, to a knob under
      # the insert (fx-recipes-1): :"pad/fx/cutoff", then :"pad/fx/cutoff2"
      # for another; the stored block is rewritten (`fx :pad` prints
      # `->(sig) { sig.lp4(knob(:"pad/fx/cutoff")) }`), one undo step;
      # `nth:` counts the patch's own calls of that name first.
      #
      #     bind :pad, lp4: :cutoff               # the insert's lp4: :"pad/fx/cutoff"
      #
      # A track playing a graph document already has its params as knobs
      # (:"bass/cutoff"; Arrangement::TrackKnobs), so `bind :bass, :cutoff`
      # names that knob; `bind :bass, cutoff: :cut` makes the param follow
      # an existing knob instead (one undo step, like a literal's bind).
      def bind(name, what = nil, nth: 0, as: nil, range: nil, at: nil, on: nil, in: nil, fade: nil, **method_param)
        point = LaunchPoint.of(binding) or return nil
        what ||= method_param
        Session.current.arrangement.bind_literal(name, what, nth: nth, as: as, range: range, point: point, fade: fade)
      end

      # With an argument, sets the set-wide launch quantization (an
      # alignment like +on:+: a number of bars, :beat, :bar, :clip, :now, or
      # a Duration).  Returns it.
      def quant(q = nil)
        arrangement = Session.current.arrangement
        arrangement.quant = q unless q.nil?
        arrangement.quant
      end

      # Mutes background players or tracks (or mute groups; see #mutes):
      # right away with a 5 ms declick, or at a launch point (+on:+, +in:+,
      # +at:+; see LaunchPoint) over +fade:+ bars.  Muted players sleep
      # (cost no CPU) and come back in time with the timeline.  Returns the
      # change's journal entry (an Array for several names).
      #
      # A live cable's path (its knob's path and the cable's word; see
      # #wire) switches that cable off, fading over one block, its amount
      # kept (it still turns): `unmute` switches it on again.  One undo
      # step each, journaled; COMPARE leaves it muted, `revert` removes it
      # as any live cable, `update!` keeps it muted.  Returns a line.
      #
      #     mute :"lead/cutoff/lfo"
      #     unmute :"lead/cutoff/lfo", on: :bar
      def mute(*names, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        cables, names = cable_names(names)
        r = cables.empty? ? nil : cable_command(:mute, cables, point, fade)
        return r if names.empty? && !cables.empty?

        (hint = SidechainMethods.mute_hint(names)) && puts(hint) # (trigger tracks: their level knob)
        strip_command(:mute, names, point, fade: fade)
      end

      # Sets the level of track or player +name+ (its fader: the strip's
      # gain stage, after its fades and before its mute) to +value+: a
      # linear gain (`-6.db`, 0.5, 0 for silence, up to +12 dB), a knob
      # name, or a node to follow; right away with a short glide, at a
      # launch point (+on:+, +in:+, +at:+), or over +over:+ (bars, a
      # Duration, or a Length; shaped by +curve:+, from where it is or
      # +from:+).  The level is the knob :"name/level" (made at unity the
      # first time), so scenes take `bass: -6.db` and `turn :bass, 0.5`
      # works too.  Journaled, undoable, replayed by takes, saved by set
      # documents.  Returns the journal entry.  With only a name, returns
      # the level (a Decibels); with nothing, every level set so far.
      #
      #     level :bass, -6.db
      #     level :pad, 0, over: 8, on: :bar     # an 8-bar fade-out that stays
      def level(name = nil, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil)
        session = Session.current
        return session.levels if name.nil?
        if name.is_a?(Numeric) && !name.is_a?(Integer)
          # (ux-friction-1 round 2: the maintainer's `level -30.db`)
          return MB::Sound.live_error(ArgumentError.new(
            "level takes a name first: level :drums, #{name.inspect} (a player's number: level 2, #{name.inspect}); the whole mix is master_gain #{name.inspect}"
          ))
        end
        name = player_name(name)
        return session.level(name) if value.nil?
        point = LaunchPoint.of(binding) or return nil
        return nil unless strip_names_known?(:level, [name])
        if name.is_a?(Symbol) && session.names.kind(name) == :bus
          # (ux-friction-1: his `level :hall, -80.db` made a knob that
          # nothing reads; buses have no fader, Faders#fader_levels is
          # players' only)
          sends = session.routes.select { |_, r| r[:send]&.key?(name) }.keys
          return MB::Sound.live_error(ArgumentError.new(
            "level #{name.inspect}: a bus has no level of its own (the knob would change nothing); mute #{name.inspect} silences it, " \
            "feed :#{sends.first || 'track'}, #{name.inspect}, 0 closes one send#{sends.empty? ? '' : " (sending: #{sends.map(&:inspect).join(', ')})"}"
          ))
        end
        session_command(name, label: "level #{name.inspect}", kind: :turn) { |s, time|
          s.level(name, value, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: point.given? ? nil : time)
        }
      end

      # Pans track or player +name+ to +value+, from -1 (left) through 0
      # (the center: as if there were no pan) to 1 (right): the strip's
      # pan, beside its #level, after the track's instrument and effect
      # insert (#fx).  A stereo track is balanced (its far side fades out)
      # and a mono one placed, on one law (the favored side stays at full
      # level; PanLaws.balance), in a stereo session.  Post-fader sends
      # follow the pan; pre-fader sends and readers (`duck(:x)`) hear the
      # track before it.  The same launch points and ramps as #level; the
      # knob is :"name/pan" (made at the center the first time), so scenes
      # take `pad: { pan: 0.3 }`.  It stays through a new instrument
      # (`track :pad, other`), like the level and sends.  Journaled,
      # undoable, replayed by takes, saved by set documents.  Returns the
      # journal entry.  With only a name, returns the pan; with nothing,
      # every pan set so far.
      #
      #     pan :hats, 0.3
      #     pan :pad, -0.5, over: 8       # drifts left over eight bars
      def pan(name = nil, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil)
        session = Session.current
        return session.pans if name.nil?
        if name.is_a?(Numeric) && !name.is_a?(Integer)
          return MB::Sound.live_error(ArgumentError.new(
            "pan takes a name first: pan :hats, #{name.inspect} (a player's number: pan 2, #{name.inspect}); inside a graph, node.pan(#{name.inspect})"
          ))
        end
        name = player_name(name)
        return session.pan(name) if value.nil?
        point = LaunchPoint.of(binding) or return nil
        return nil unless strip_names_known?(:pan, [name])
        if name.is_a?(Symbol) && session.names.kind(name) == :bus
          return MB::Sound.live_error(ArgumentError.new(
            "pan #{name.inspect}: a bus has no pan of its own (its chain places it: bus(#{name.inspect}) { |sig| sig.balance(0.3) }); pan the tracks that feed it"
          ))
        end
        session_command(name, label: "pan #{name.inspect}", kind: :turn) { |s, time|
          s.pan(name, value, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: point.given? ? nil : time)
        }
      end

      # Sets the key level of track or player +name+ to +value+: how hard
      # it drives the sidechain readers that read it (`duck(:kick)`,
      # `bus(:kick)`, `duck(:drums, only: :kick)`).  Readers hear tracks
      # pre-fader (a kick's #level doesn't change how hard it ducks), so
      # this is the sidechain's own level, independent of the fader and
      # fade.  The same values, launch points, and ramps as #level; the
      # knob is :"name/key" (scenes take `"kick/key": 0.5`).  With only a
      # name, returns the key level (a Decibels); with nothing, every key
      # level set so far.
      #
      #     key_level :drums, -6.db              # the bass ducks less
      #     key_level :drums, 0, over: 4         # the pump fades out
      def key_level(name = nil, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil)
        session = Session.current
        return session.key_levels if name.nil?
        name = player_name(name)
        return session.key_level(name) if value.nil?
        point = LaunchPoint.of(binding) or return nil
        session_command(name, label: "key_level #{name.inspect}", kind: :turn) { |s, time|
          s.key_level(name, value, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: point.given? ? nil : time)
        }
      end

      # Unmutes players (every muted player if none are named), or
      # switches a muted live cable on again.  See #mute.
      def unmute(*names, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        cables, names = cable_names(names)
        r = cables.empty? ? nil : cable_command(:unmute, cables, point, fade)
        return r if names.empty? && !cables.empty?

        strip_command(:unmute, names, point, fade: fade)
      end

      # Solos players: while any player is soloed, the others are silent
      # (and sleep).  With no names, clears every solo.  See #mute.
      def solo(*names, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        strip_command(:solo, names, point, fade: fade)
      end

      # Clears the solo of the named players (every solo if none are named).
      def unsolo(*names, at: nil, on: nil, in: nil, fade: nil)
        point = LaunchPoint.of(binding) or return nil
        strip_command(:unsolo, names, point, fade: fade)
      end

      # Holds tracks: their clips (and cue players and wired streams) go
      # silent while an armed track's keys play on, right away or at a
      # launch point (+on:+, +in:+, +at:+).  #unhold brings them back in
      # time with the timeline, with the clip's next note.  The sound-design screen's
      # KEYS mode holds the track it inspects, so the keyboard is all that
      # plays it (Session::Holds).  Journaled, undoable.  With no names,
      # lists the held tracks.  Also available as #hold_track.
      #
      #     arm :bass; hold :bass      # play the bass patch from the keyboard
      #     unhold :bass               # its clip again, in time
      def hold(*names, at: nil, on: nil, in: nil)
        return Session.current.held_tracks if names.empty?
        point = LaunchPoint.of(binding) or return nil
        hold_command(:hold, names, point)
      end
      alias hold_track hold

      # Releases held tracks (every held track if none are named): their
      # clips come back in time.  See #hold.  Also available as
      # #unhold_track.
      def unhold(*names, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        hold_command(:unhold, names, point)
      end
      alias unhold_track unhold

      # With a group name and player names, defines a mute group that
      # #mute, #unmute, #solo, and #unsolo accept (`mutes :breakdown,
      # :drums, :bass`, then `mute :breakdown`).  With no arguments, shows
      # what is muted and soloed and the groups.  Also available as
      # #mute_group.
      def mutes(group = nil, *names)
        session = Session.current
        return session.strip_info if group.nil?
        session.mute_group(group, *names)
      end
      alias mute_group mutes

      # Undoes the last change (a command, scene launch, mute, ...; or the
      # last +count+) by launching the state from before it, at the next bar
      # by default (+on: :now+ for right away).  An undo of a turn (or of
      # several knob changes, a recall, an xfade) lands at once, so it never
      # lands a bar later over what your hands did since.  Changes that haven't
      # landed yet, and lines that wait for their bar, are cancelled instead.
      # It takes no bar (`at_bar(9) { undo }` does).  Undo is itself undoable
      # with #redo!.
      # Returns what was undone and where it lands.  Also available as
      # #undo_change.
      #
      # Bindings (#learn, #assign, #unassign, #unlearn) are not undo steps:
      # an undo right after them undoes nothing and says so (unlearn or
      # unassign takes one back); the next undo reaches the change before.
      def undo(count = 1, at: nil, on: nil, in: nil)
        point = undo_point('undo', binding) or return nil
        skipped = Session.current.binding_changes_since_undo
        unless skipped.empty?
          before = Session.current.undo_steps.last
          return MB::Sound.live_error(ArgumentError.new(
            "undo: undone nothing: the last changes were bindings (#{skipped.join('; ')}), which undo doesn't step back " \
            "(unlearn or unassign takes one back)#{"; undo again undoes #{before}" if before}"
          ))
        end
        steps = Session.current.undo(count, at: point)
        steps && (steps.length == 1 ? steps.first : steps)
      end
      alias undo_change undo

      # Redoes the last undone change (see #undo).  (`redo` is a Ruby
      # keyword.)  Also available as #redo_change.
      def redo!(count = 1, at: nil, on: nil, in: nil)
        point = undo_point('redo!', binding) or return nil
        steps = Session.current.redo(count, at: point)
        steps && (steps.length == 1 ? steps.first : steps)
      end
      alias redo_change redo!

      # Lists the changes that #undo can undo, oldest first, with where
      # each landed.  (`history` is a Pry command.)
      def changes
        Session.current.undo_list.each_with_index.map { |s, i| "#{i + 1}. #{s}" }
      end

      # The console's take (see Take): an always-on log of what was typed
      # and when each change landed; `take.save` writes a replay script,
      # `take.save_debug` the same with what the console printed as
      # comments (for debugging).
      def take
        Take.current
      end

      private

      # The launch point of an `undo` or `redo!` (+word+): now, or none.  What one
      # with a bar to come would undo, nobody can tell (his answer, 2026-12-26).
      # A take from before replays the one it has.
      def undo_point(word, b)
        point = LaunchPoint.of(b) or return nil
        return point if !point.given? || (point.on == :now && point.at.nil? && point.offset.nil?) || Session.current.old_points
        MB::Sound.live_error(ArgumentError.new("#{word} takes no bar, only on: :now (at_bar(9) { #{word} } does it at bar 9)"))
      end

      # A `track` line with launch point +point+: the block defines the track,
      # which starts there unless it plays (or waits to) by then.
      def track_at(name, point)
        session = Session.current
        heard = session.playing_after_queue?(name)
        entry = nil
        session.command("track #{name.inspect}") {
          return nil if yield.nil?
          arr = session.arrangement
          tr = arr.tracks[name]
          if heard
            entry = session.queued(name).last || session.journal.changes.reverse_each.find { |c| c.subject == name }
          elsif tr.graph || tr.clip
            entry = arr.play(name, :on, at: point)
          else
            warn "track #{name.inspect}: it has no clip yet, so nothing starts there (bg #{name.inspect}, clip, #{point})"
          end
        }
        entry || name
      end

      # `untrack`, `unplay`, and `unbus` (+word+) of whatever has +name+, now or
      # at launch point +point+ (Arrangement#untrack).
      def take_out(word, name, point)
        name = player_name(name)
        session = Session.current
        out = ->(exact) { session.arrangement.untrack(name, word: word, start_time: Session.context&.time, exact: exact) }
        return out.(false) unless point.given?

        time = session.send(:launch_time, point, session.timeline_nodes_of(name), default: nil)
        return nil unless time.nil? || time <= session.now || later_name?(word, name)
        waits = session.later(word.to_sym, name, time) { out.(true) }
        return waits if waits
        gone = Session.with_context_fields(session: session, time: time) { out.(true) }
        gone.is_a?(Session::Changes::Change) ? session.journal[gone.seq] : gone
      end

      # False, after saying so, if +name+ in a line with a bar to come (+word+)
      # is a typo: nothing has it, and something is spelled nearly so.  The bar
      # would be the first to say it, in the middle of the song.  A name that
      # nothing has yet, and an `untrack` that a scene refuses, are only told.
      def later_name?(word, name)
        session = Session.current
        return true if session.old_points || Session.context&.source == :schedule || Session.context&.replaying?
        arr = session.arrangement
        waiting = session.queued.map(&:subject)
        names = arr.tracks.keys | session.bus_names | session.players.keys | session.stopped.keys | waiting.grep(Symbol)
        if names.include?(name) || session.player_named?(name) || session.bus_returning?(name)
          scenes = word.start_with?('un') ? arr.scenes_with(name) : []
          warn "#{word} #{name.inspect}: scene#{'s' unless scenes.length == 1} #{scenes.map(&:inspect).join(', ')} give#{'s' if scenes.length == 1} it a value; it stays unless that is taken out by then" unless scenes.empty?
          return true
        end
        near = Arrangement.near_names(name, names)
        if near.empty?
          warn "#{word} #{name.inspect}: nothing is named #{name.inspect} yet; it is looked for at that bar"
          return true
        end
        MB::Sound.live_error(ArgumentError.new("#{word}: nothing is named #{name.inspect} (did you mean #{near.map(&:inspect).join(' or ')}?)"))
        false
      end

      # Runs a mute/solo command through #session_command (so it lands at a
      # scheduled block's time inside one, and is one undo step).
      def strip_command(kind, names, point, fade:)
        names = names.flatten.map { |n| player_name(n) }
        return nil unless strip_names_known?(kind, names)
        label = "#{kind} #{names.map(&:inspect).join(', ')}".strip
        value = session_command(names, label: label) { |session, time|
          session.public_send(kind, *names, at: point, fade: fade, start_time: point.given? ? nil : time)
        }
        return value unless value.is_a?(Array) && value.all?(Session::Changes::Change)

        session = Session.current
        entries = value.map { |c| session.move_shown(session.journal[c.seq]) }
        entries.length == 1 ? entries.first : entries
      end

      # False (after MB::Sound.live_error with a did-you-mean, so the
      # command does nothing) if a name in +names+ is nothing a strip
      # command (+command+: mute, solo, level, ...) can act on, a track,
      # player, bus, rack, or mute group (or a monitor, cue, or wire of
      # one), or a name already muted or soloed, while a known name is
      # spelled close to it: a typo (ux-friction-1: the maintainer's
      # `solo :plubk` silenced every track but a name that wasn't there;
      # `level :plubk` made a knob).  A new name nothing is spelled like
      # still works, applying when a player of that name starts (lesson
      # :design sets `level :l_lead, -16.db` before `design :l_lead`);
      # live, a dim line says so.  Scheduled blocks (a context with a
      # time) skip the check.
      def strip_names_known?(command, names)
        ctx = Session.context
        return true if ctx&.time || ctx&.batch || names.empty?
        session = Session.current
        info = session.strip_info
        known = session.names.to_h.reject { |_, kind| kind == :knob || kind == :knob_group || kind == :clock }.keys |
                session.players.keys | session.arrangement.tracks.keys | session.mute_groups.keys | info[:muted] | info[:soloed]
        names.each do |n|
          next if n.is_a?(Integer) || known.include?(n) || known.include?(Session::Name[n].strip_owner)

          hint = GraphIO.suggest(n, known)
          if hint.empty?
            $stdout.puts "\e[2m#{command} #{n.inspect}: nothing is named #{n.inspect} yet; it applies when a player of that name starts#{(w = LaunchPoint.as_name(command, n, names - LaunchPoint::ALIGNMENTS)) && "; #{w}"}\e[0m" if MB::Sound.live?
            next
          end
          MB::Sound.live_error(ArgumentError.new("#{command} #{n.inspect}: no track, player, bus, or mute group #{n.inspect}#{hint} (tracks lists them)"))
          return false
        end
        true
      end

      # [cable paths, other names] of +names+ given to mute or unmute: a
      # live cable's path (Session#cable_path?, the test unwire uses; a
      # String path of a container's too) goes to its cable.
      def cable_names(names)
        session = Session.current
        names = names.flatten.map { |n| n.is_a?(String) && Session::Name.path?(n) && session.container?(Session::Name[n].owner) ? n.to_sym : n }
        session.meant { names.partition { |n| session.cable_path?(n) } }
      end

      # `mute`/`unmute` (+kind+) on live cables +paths+ at launch point
      # +point+: one undo step.  Returns the line (an Array for several).
      def cable_command(kind, paths, point, fade)
        raise ArgumentError, "#{kind} #{paths.first.inspect}: a cable fades over one block; fade: is for tracks and players" if fade

        r = session_command(nil, label: "#{kind} #{paths.map(&:inspect).join(', ')}", knobs: true) { |s, time|
          paths.map { |p| s.cable_on(p, kind == :unmute, at: point.given? ? point : nil, start_time: point.given? ? nil : time) }
        }
        r.is_a?(Array) && r.length == 1 ? r.first : r # (nil in a batch: it runs later)
      end

      # Runs a hold or unhold command (see #hold) like #strip_command.
      def hold_command(kind, names, point)
        names = names.flatten.map { |n| player_name(n) }
        label = "#{kind} #{names.map(&:inspect).join(', ')}".strip
        value = session_command(names, label: label) { |session, time|
          session.public_send(kind, *names, at: point, start_time: point.given? ? nil : time)
        }
        return value unless value.is_a?(Array) && value.all?(Session::Changes::Change)

        session = Session.current
        entries = value.map { |c| session.move_shown(session.journal[c.seq]) }
        entries.length == 1 ? entries.first : entries
      end
    end
  end
end
