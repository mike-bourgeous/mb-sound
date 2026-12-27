require_relative 'render_window'
require_relative 'render_peak'
require_relative 'render_hold'
require_relative 'mix_report'

module MB
  module Sound
    # Command-line interface methods for playing sounds.  MB::Sound extends
    # itself with this module.
    module PlaybackMethods
      # The fade of a stop, outro, or fadeout given as +fade:+ (bars) or
      # +over:+ (the same span as a length: the word level, turn, and feed
      # use), refusing both.
      def self.fade_over(command, fade, over)
        return fade if over.nil?
        raise ArgumentError, "#{command}: give the fade once, fade: (bars) or over: (a length; over: 8.bars)" unless fade.nil?
        over
      end

      # Plays +sound+ in the foreground, for a listen: it starts right away
      # in the background Session, in time with anything playing there but
      # beside its mix, and the prompt waits until it ends; Ctrl-C stops it
      # (and returns to the prompt).
      # It goes to the phones when the output has a CUE (see
      # CueMethods#cue_output), else straight to the output: no master
      # gain or effects, so you can pull the mix down and still listen to
      # something new, and #rec_audio and buses don't hear it (see
      # Session::Aside; a sidechain naming :play still does).  How loud is
      # #preview_gain: at 0 dB a recording read from a file (`play
      # 'x.flac'`, `Sample['x.flac']` and its trims and slices) plays as it
      # is, and anything else as loud as on a track at the master gain's
      # starting -10 dB.  #monitor_gain turns it down with everything, and a
      # limiter keeps it under -1 dBFS.  `bg x` plays in the mix.  Genre
      # templates and tracker modules set up tracks, so they play in the mix.
      # PLAY_OUTPUT=main (Session.play_output = :main) puts every play back
      # in the mix.
      #
      # Anything playable plays (see Playable.graph), each in a useful way:
      # - graphs and bundles (oscillators play until Ctrl-C), Pitches and
      #   Notes as sines, an Envelope as the level of a soft triangle plus pink noise
      # - sound files, Numo arrays (48 kHz), Arrays (one channel each)
      # - a Sample once (stereo kept); Slices one by one with gaps
      # - an Instrument, an SFZ or SF2 file or font: a demo phrase
      # - a Clip, Notes, a MIDI file or Stream on a soft saw (loops play
      #   until Ctrl-C); a grid on a TR-909 (a TR-808 for 808-only voices); a kit design's voices once
      # - a Wavetable as one note; a preset's Symbol (synth presets play a
      #   demo phrase); a genre template (`genre(:dnb)`, or `play :dnb`):
      #   about a minute of its form (set up in the background Session)
      # - a tracker module (`play 'tune.mod'`, .669, .s3m, .xm, .it) or its
      #   set (`play mod_import(path)`): the whole song (see #mod_import)
      # Anything else prints what it is and how to play it (an error in
      # scripts; see LiveMethods#live_error).
      #
      # +gain+ scales the sound; +fade+ (bars, or a Length) fades it in;
      # +:on+, +:in+, or +:at+ start it at a launch point instead of now
      # (see #bg).  The player is named :play (see #players; `resume :play`
      # after Ctrl-C).  Inside a scheduled block or a #render block, play
      # starts the sound like #bg (under a number) and doesn't wait.  A take's
      # replay builds what a foreground play was given, for the random seeds it
      # draws, and doesn't play it (genre templates and modules set up tracks
      # that stay, so those play as they did).
      #
      # Example (bin/sound.rb):
      #     play 220.hz.triangle.at(-20.db)               # until Ctrl-C
      #     play Sample['sounds/drums.flac']              # once, then back to the prompt
      #     play seq(C4, E4, G4, C5).n8                   # a clip on the default patch
      #     play grid(16, kick: 'x...x...', hat: '..x...x.')   # a TR-909
      #     play sf2('GeneralUser.sf2')                   # a demo phrase
      #     play riff, clock: 138.75.bpm                 # on a clock (see #bg)
      #     play                                          # no sound: starts the transport (see TransportMethods#start)
      def play(sound = (no_sound = true), *more, gain: nil, plot: nil, graphical: false, spectrum: false, quiet: false, fade: nil, at: nil, on: nil, in: nil, clock: nil)
        unless more.empty?
          # (ux-notes-1: the maintainer's `play :bowl, riff` for a clip on a
          # track's instrument)
          hint = sound.is_a?(Symbol) ? "; for a clip on #{sound.inspect}'s instrument: bg #{sound.inspect}, clip (or swap #{sound.inspect}, clip while it plays)" : ''
          raise ArgumentError, "play takes one sound (got #{more.length + 1})#{hint}"
        end
        point = LaunchPoint.of(binding) or return nil
        return start(at: point) if no_sound
        given = sound # (a recording on a clock is still one: .recording?)
        sound = Sequence::Clocked.apply(sound, clock) if clock
        foreground = Session.context&.session.nil? && Session.current.realtime?

        if sound.is_a?(Genre::Template) || (sound.is_a?(Symbol) && Genre.names.include?(sound) && !GraphIO.find_preset(sound))
          return play_genre(sound.is_a?(Symbol) ? Genre[sound] : sound, foreground: foreground, quiet: quiet, plot: plot, graphical: graphical, spectrum: spectrum)
        end
        sound = mod_import(sound) if Tracker.module_file?(sound)
        if sound.is_a?(Tracker::Set)
          return play_tracker(sound, foreground: foreground, quiet: quiet, plot: plot, graphical: graphical, spectrum: spectrum)
        end

        begin
          playable = Playable.graph(sound, sample_rate: Session.current.sample_rate)
        rescue Playable::Unplayable => e
          return MB::Sound.live_error(e)
        end

        # (a bare -14 is a slip for -14.db: Decibels.gain_of's rule)
        gain = Decibels.gain_of(gain, 'gain', zero: true) if gain.is_a?(Numeric) && !gain.is_a?(Decibels)
        unless gain.nil? || gain == 1
          playable = playable.with(nodes: playable.nodes.map { |n| n * gain })
        end

        if (ended = Take.replay_audition) # (a replay doesn't audition)
          Session.current.note_audition('bg :play') if %i[played stopped].include?(ended)
          Session.current.note_audition('stop :play') if ended == :stopped
          return nil unless ended == :bg
        end

        point = LaunchPoint.on(:now) unless point.given?
        unless foreground
          Take.note_audition(:bg)
          return bg(playable, at: point, fade: fade || 0)
        end

        header = "\e[36mPlaying\e[0m #{playable.description}"
        header = MB::U.wrap(header.lines.map(&:strip).join(' ') + "\n")
        header += "\e[2m#{playable.note}\e[0m\n" if playable.note
        header += "\e[33mPress Ctrl-C to stop\e[0m\n" unless playable.ends
        session = Session.current
        aside = PlaybackMethods.play_aside(given)
        header += "\e[2m#{PlaybackMethods.aside_note(session, aside)}\e[0m\n" if aside
        nodes = session.transport_paused? ? session.timeline_nodes_in(playable) : nil
        if nodes && (session.after_pause?(session.send(:launch_time, point, nodes)) || !session.listens_through?(:play, nodes))
          header += "\e[33mThe transport is #{Session::TransportPause::PAUSED_NOTE}; Ctrl-C gives it up\e[0m\n"
        end
        $stderr.puts header unless quiet

        row = Take.note_audition(:refused)
        Session.with_context_fields(audition: aside || true) do
          bg(:play, playable, at: point, fade: fade || 0) or return nil
          row[-1] = :played if row
          quietly = PlaybackEnd.quietly(playable.nodes)
          ending = PlaybackEnd.new(session, busy: -> {
            quietly = nil if quietly&.call(session, :play) # (asked again while its start waits for a bar)
            session.playing_after_queue?(:play)
          })
          next if wait_for_player(ending, plot: plot_option(plot, quiet), graphical: graphical, spectrum: spectrum, header: header)
          row[-1] = :stopped if row
          stop(:play, fade: STOP_FADE)
        end
        nil
      end

      # How a foreground #play of +sound+ goes beside the mix (one of
      # Session::Aside::ASIDES), or nil for one in the mix.
      def self.play_aside(sound)
        case Session.play_output
        when :main then nil
        else recording?(sound) ? :recording : :level
        end
      end

      # True if +sound+ is a recording, read from a file: its path, or a
      # Sample read from it, with what was cut or edited from that (#trim,
      # #slices, #stretch, ...).  Its #node, or an effect on it, is a graph,
      # as loud as on a track.  So is audio made in the session (a #bounce,
      # an array, #capture_audio), and a #breakbeat, which is the library's.
      def self.recording?(sound)
        sound = sound.sample if sound.is_a?(Sample::Slices)
        return sound.from_file? && !(sound.origin.file && SamplerMethods.breakbeat_name(sound.origin.file)) if sound.is_a?(Sample)
        sound.is_a?(String) && Playable.sound_file?(sound)
      end

      # What #play says about how loud a sound beside the mix is (+aside+: see
      # .play_aside), and, when that differs from what the mix is or keeps,
      # where it plays: on CUE, past the master effects, in no recording.
      def self.aside_note(session, aside)
        level = if aside == :recording then 'as loud as it was recorded'
                elsif (session.master_gain - Session::DEFAULT_MASTER_GAIN).abs < 1e-6 then 'as loud as on a track'
                else 'as loud as on a track at master_gain -10 dB'
                end
        g = Session.preview_gain_text
        level = "#{level}, preview_gain #{g}" if g
        parts = []
        parts << 'on CUE, in the phones' if session.aside_in_phones?
        parts << 'past the master effects' if session.master_active?
        parts << 'not in the recording' unless session.recording_audio.empty?
        [level, *parts].join(', ') + (parts.empty? ? '' : ' (bg plays it in the mix)')
      end

      # The fade when Ctrl-C stops a sound #play is playing (a declick).
      STOP_FADE = Length::Seconds.new(0.005)

      # The longest a genre template plays in #play (seconds; longer forms
      # play Template#short of it).
      GENRE_PREVIEW_SECONDS = 60

      # The longest #render will run when neither +:bars+ nor +:seconds+ is
      # given and the sounds never end (+:max_seconds+ overrides it).
      MAX_RENDER_SECONDS = 600

      # Plays a sound in the background and returns its player name for
      # #stop.  The prompt stays available, so you can keep working while it
      # plays (e.g. change #bpm or start more sounds).
      #
      # Give a Symbol +name+ first to play in a named slot.  Running #bg again
      # with the same name replaces the old sound in sync when the new one
      # starts, so you can edit a line and re-run it to iterate.  Without a
      # name, the sound gets the lowest unused number.
      #
      # New sounds fade in over half a bar by default; pass +:fade+ to choose
      # the number of bars, or 0 for no fade.  Replacing a named sound
      # crossfades over 5 ms on exact frames (a declick), or over +:fade+
      # bars if given (0 cuts on the exact sample).  Change the defaults with Session.default.fade_in= and
      # fade_out= (in bars).
      #
      # Accepts anything #play does (see Playable.graph): a GraphNode, an
      # Array of GraphNodes (one per channel), a sound filename, a Sample,
      # a Clip, an Instrument, ...  Everything played with #bg is mixed in one shared
      # Session, locked to one timeline, so sequences stay in sync.  If
      # something is already playing, the new sound starts on the next bar;
      # pass +:on+ to align it elsewhere (:now, :beat, :bar, :clip, a number
      # of bars, or a note length grid like 1.n4), +:in+ to start it that
      # long from now (bars or a Duration), or +:at+ for a position on the
      # timeline (e.g. bar(9)); see LaunchPoint.
      #
      # Errors during playback are printed and remove only the sound that
      # failed.
      #
      # Returns the change's journal entry (see Session::Journal), which
      # prints where it lands (e.g. `bg :bass lands 9:1 (queued)`) and gives
      # the player name as +name+ (#stop and the other commands accept it in
      # place of the name).  Inside a scheduled block, returns the name.
      # Every command is one undo step (see #undo).
      #
      # Example (bin/sound.rb):
      #     bass = seq(C2, C2, rest, C3, C2, rest, As1, G1).n16.loop
      #     bg :bass, bass.tone.saw.at(1).filter(:lowpass, cutoff: 250 + bass.env(0.001, 0.012, 0, 0.012) * 4000, quality: 4).softclip(0.1, 0.5)
      #     bg bass.transpose(12).tone.triangle.at(0.3) * bass.env    # player 1, joins on the next bar
      #     bpm 140
      #     stop       # stops the last one started (player 1)
      #     outro      # fades everything out over four bars
      #     panic      # stops everything right away
      #
      # +send:+ (bus name => level, e.g. `send: { verb: -12.db }`;
      # +pre_send:+ pre-fader, +pre_mute_send:+ pre-mute) and +to:+ (a bus
      # for its main out) route a named player (see BusMethods).
      #
      # On a track (see ArrangementMethods#track), a clip or generator
      # entry is its clip at the defaults: `bg :drums, L.gen.beat.techno`
      # plays `L.gen.beat.techno.()` on the track, steered by the track's
      # knobs (:"drums/energy"; a new player auditions the entry, as #play
      # does).
      #
      # A clip on a name nothing has is refused, with the near names (`bg
      # :light, riff` for :lights): `track :light, L.inst.x, riff` makes a new
      # one, and `play riff` only plays it.  A generator brings its instrument,
      # so only a name spelled like another is refused.
      #
      # +clock:+ plays the clip (or Sample loop, or the clips and loops in a
      # graph) on a clock (see MB::Sound::Clock): `bg :bass, bassline,
      # clock: :reese`, `bg :bowl, strike, clock: 19.7.seconds`.
      def bg(name_or_sound, sound = nil, at: nil, on: nil, in: nil, fade: nil, to: nil, send: nil, pre_send: nil, pre_mute_send: nil, clock: nil)
        point = LaunchPoint.of(binding) or return nil
        # `bg :pad` with a track's name: the track plays its clip again
        # (from the take of 2026-10-27; omnibus15)
        if sound.nil? && name_or_sound.is_a?(Symbol) && (s = Session.current).arrangement.tracks[name_or_sound]
          name = name_or_sound
          tr = s.arrangement.tracks[name]
          return MB::Sound.live_error(ArgumentError.new("bg #{name.inspect}: the track has no clip yet; give it one (`bg #{name.inspect}, clip`)")) if tr.patch? && tr.clip.nil?
          if s.arrangement.clip_playing?(name) && !s.arrangement.rings_out?(name)
            $stdout.puts "bg #{name.inspect}: #{name.inspect} is already playing (`bg #{name.inspect}, clip` changes its clip)" if MB::Sound.live?
            return nil
          end
          return s.arrangement.play(name, :on, at: point.given? ? point : nil, fade: fade)
        end
        if sound.nil? && name_or_sound.is_a?(Symbol) && Session.left_behind.include?(name_or_sound) && !Session.current.arrangement.tracks[name_or_sound]
          # (ux-friction-9: the maintainer's `bg :drums` after `latency :low`
          # had dropped the set said "No preset or genre :drums to play")
          n = name_or_sound.inspect
          return MB::Sound.live_error(ArgumentError.new(
            "bg #{n}: there is no track #{n} now: it went with the old session when latency or use_output changed the output; " \
            "define it again (track #{n}, ...), then bg #{n}, clip"
          ))
        end
        name, sound = sound.nil? ? [nil, name_or_sound] : [name_or_sound, sound]
        # (a track whose definition was just refused: bg played the clip on a
        # stand-in synth under its name; ux-test of live knobs M1b, bug 6)
        if name.is_a?(Symbol) && (sound.is_a?(Sequence::Clip) || sound.is_a?(Sequence::Kit)) && (why = Session.current.arrangement.failed_track(name))
          return MB::Sound.live_error(ArgumentError.new("bg #{name.inspect}: #{why}, so there is no track #{name.inspect} to play; fix its track line first (nothing was changed)"))
        end
        if (e = Internal.unknown_name_error('bg', name, sound))
          return MB::Sound.live_error(e)
        end
        (note = Sequence::Clip.finite_note(sound)) && warn(note) # (a repeated loop stops; take-friction-2)
        # (a sampler instrument given to a track: `track` changes the
        # track's instrument; ux-friction-4)
        if (e = Internal.voice_for_track_error('bg', name, sound))
          return MB::Sound.live_error(e)
        end
        # A library entry given to a track: a clip or generator entry is its
        # clip at the defaults (as `track :x, entry` takes it), played on
        # the track; instruments and effects say how to change the track's
        # (lesson-fixes-1: `bg :drums, L.gen.beat.techno` played the 8-bar
        # audition in place of the track; `play` keeps it)
        if sound.is_a?(Library::Entry) && name && Session.current.arrangement.tracks[name]
          sound = Internal.entry_for_track('bg', name, sound)
          return MB::Sound.live_error(sound) if sound.is_a?(Exception)
        end
        # A generator entry with no track of that name plays its clip on its
        # instrument without an end (beat-halftime-1, 2026-11-22: `bg
        # :drums, L.gen.beat.halftime` after a new output had dropped the
        # track played the 8-bar audition and stopped; `play entry` keeps
        # the audition), saying what it plays on, and naming a track of
        # that name that a new output left behind (his `latency` after
        # `panic` had dropped the set unseen)
        notice = MB::Sound.live? && Session.context&.session.nil? && !Session.context&.batch
        gone = notice && name.is_a?(Symbol) && !Session.current.arrangement.tracks[name] && Session.left_behind.include?(name)
        gone_text = gone ? ": it went with the old session when latency or use_output changed the output" : ''
        if sound.is_a?(Library::Entry) && sound.kind == :generator
          sound = Library::Generators.endless(sound, name)
          $stdout.puts "\e[2mbg#{" #{name.inspect}" if name}: #{sound.description}, as a player#{" (no track #{name.inspect}#{gone_text})" if name}; #{sound.note}\e[0m" if notice
        elsif gone
          $stdout.puts "\e[2mbg #{name.inspect}: a player, not a track #{name.inspect}#{gone_text}\e[0m"
        end
        sound = Sequence::Clocked.apply(sound, clock) if clock
        raise ArgumentError, ':all is reserved for stop(:all)' if name == :all
        # (a clip's echo or arp stream on a track: it would replace the
        # track's instrument with the default patch; ux-notes-1)
        if (e = Internal.stream_for_track_error('bg', name, sound) || Internal.clip_name_for_track_error('bg', name, sound))
          return MB::Sound.live_error(e)
        end

        # A clip given to a track with a patch plays through the patch (see
        # ArrangementMethods#track)
        if name && (sound.is_a?(Sequence::Clip) || sound.is_a?(Sequence::Kit))
          session = Session.current
          if session.arrangement.tracks[name]
            # (a clip a generator built plays with the track's knobs for
            # the params its call left out: Library::Generators.track_clip)
            sound = Library::Generators.track_clip(sound, name, session, reuse: true)
            Internal.pitched_on_kit_notice('bg', name, sound) if notice
            if point.given?
              result = session.arrangement.play(name, sound, at: point, fade: fade)
            else
              time = Session.context&.time
              time = session.send(:launch_time, nil, []) if time.nil? && !session.arrangement.tracks[name].q
              result = session.arrangement.play(name, sound, start_time: time, fade: fade)
            end
            # (ux-friction-4, the maintainer's take: `bg :drums,
            # L.gen.acid_rhythm(seed: 13)` right after swapping in the
            # same call returned nil without a word: the same clip again
            # changes nothing)
            if result.nil? && notice && session.arrangement.clip_playing?(name) && session.arrangement.tracks[name].clip.equal?(sound)
              $stdout.puts "\e[2mbg #{name.inspect}: #{name.inspect} already plays that clip (or has it queued), so nothing changes\e[0m"
            end
            return session.paused_shown(result)
          end
        end

        # Converted once here, so knobs and the player share one graph
        begin
          playable = Playable.graph(sound, sample_rate: Session.current.sample_rate)
        rescue Playable::Unplayable => e
          return MB::Sound.live_error(e)
        end

        # A ringing sum with an input that never ends (`drone + hit`): say
        # once in the console how to end it with its first input
        # (GraphNode::RingHint; scripts end their graphs themselves, e.g.
        # effect scripts after their input rings down)
        GraphNode::RingHint.notice(playable.nodes) if playable.ends.nil? && MB::Sound.live?

        # Graph documents' knobs join the session (Session#add does this
        # too); those with a controller get live MIDI input.  A named
        # player's graph documents' params become its knobs, :"pad/cutoff"
        # (Arrangement::TrackKnobs.follow_params; reused knobs' new values
        # land with the graph)
        s = Session.current
        specs = s.start_ahead(s.knobs.keys) if name && s.players.key?(name)
        landings = Arrangement::TrackKnobs.follow_params(s, name, playable.nodes)
        attach_knob_midi(s, s.adopt_knobs(playable.nodes, player: name))
        # A named player is a container: its declared parameters become
        # cells (:"wah/lp4/resonance"), and playing it again is a re-run
        # (live knobs M1a; Session::Container)
        rerun = nil
        if MB::Sound.live? && name.is_a?(Symbol) && !Session::Name.path?(name) && !s.arrangement.tracks[name] && !Session::Containers.document_in?(playable.nodes)
          rerun = Session::Container.say(s.player_container(name).define!(playable.nodes))
        end

        started = session_command(name, label: "bg #{name.inspect}", kind: :bg) { |session, time|
          land = landings.empty? ? nil : (time || session.send(:launch_time, point, session.timeline_nodes_in(playable)))
          # (a generator clip's first reads made here, for where the graph
          # will start, not in the buffer where it lands: Session#prepare_clips)
          nodes = session.timeline_nodes_in(playable)
          session.prepare_clips(nodes, land || time || session.send(:launch_time, point, nodes)) if nodes.any?(MIDI::ClipSource)
          added = session.add(playable, at: point, name: name, fade: fade, start_time: point.given? ? nil : time, to: to || :keep, send: send, pre_send: pre_send, pre_mute_send: pre_mute_send)
          # (the new code's numbers, and the kinds and ranges it gives them,
          # land with the new graph: the one playing until then keeps its own)
          if added && (land || rerun || specs)
            start = session.last_start(name)
            at = start&.time || land || time || session.send(:launch_time, point, nodes)
            Arrangement::TrackKnobs.land(session, landings, at, after: start) if land
            rerun&.land(session, at, after: start)
            session.land_specs(at, after: start) if specs
          end
          added
        }
        s.paused_shown(started)
      ensure
        s.stop_ahead(specs) if specs
      end

      # Stops background players (see #bg): with no arguments, the most
      # recently started one; with names or numbers, those players; with
      # :all, every player (see also #outro and #panic).  Players fade out
      # over four bars by default; pass +:fade+ for a different number of
      # bars, or 0 to stop right away; +over:+ is the same span as a
      # length, the word other commands use for a span (`over: 8.bars`, as
      # `level :pad, 0, over: 2.bars`).  When nothing is left playing, the
      # timeline pauses where it is (see SequenceMethods#seek and #rewind).
      #
      # Stops land right away (or at a scheduled block's time) unless given
      # a launch point (see LaunchPoint): `stop :bass, on: :bar`, `stop
      # :bass, in: 2.beats`, `stop :all, at: bar(17)`.
      #
      # +ring: true+ rings the players out instead (as scenes do; see
      # Session::Tails): their clips stop sending notes and each keeps
      # playing until its tail is silent, e.g. `stop :bass, ring: true`.
      #
      # Returns the stop's journal entry (see #bg; e.g. `stop :bass lands
      # 9:1 (queued), fading over 4 bars to 13:1`), an Array of entries for
      # several players, or an empty Array if nothing was playing.  Inside
      # a scheduled block, returns the names.
      def stop(*names, fade: nil, over: nil, ring: false, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        fade = PlaybackMethods.fade_over(:stop, fade, over)
        names = names.map { |n| player_name(n) }
        return end_all(:stop, fade, point, ring: ring) if names == [:all]
        session_command(names, label: "stop #{names.map(&:inspect).join(', ')}".strip, kind: :stop, all: true) { |session, time|
          time = session.send(:launch_time, point, [], default: nil) if point.given?
          if names.empty?
            [session.remove_last(fade: fade, time: time, ring: ring)].compact.tap { PlaybackMethods.still_recording(session) }
          else
            asked = names
            # (a track his keys play: its clip stops, and its synth plays on)
            rested = names.select { |n| n.is_a?(Symbol) && session.arrangement.rest_clip(n, time) }
            unless rested.empty?
              list = rested.map(&:inspect).join(', ')
              wire = session.arrangement.arms[rested[0]]&.wire if rested.length == 1
              warn "stop #{list}: #{rested.length == 1 ? "its clip stops; its #{wire ? "wire (#{wire.text}) still plays it" : 'keys still play it'}" : 'their clips stop; the keys still play them'} (#{wire ? 'unwire' : 'disarm'} #{list})"
              names -= rested
              next rested if names.empty?
            end
            session.remove(*names, fade: fade, time: time, ring: ring).tap { |stopped|
              names.each do |name|
                # An armed track's live monitor keeps playing (maintainer,
                # 2026-10-13: stop stops the clips; "Keep, but add hints")
                mon = name.is_a?(Symbol) && !names.include?(Session::Name.monitor(name)) && Session::Name.monitor(name)
                if mon && session.playing_after_queue?(mon) && (w = session.arrangement.arms[name]&.wire)
                  warn "stop #{name.inspect}: its wire (#{w.text}) still plays through #{mon.inspect} (unwire #{name.inspect})"
                elsif mon && session.playing_after_queue?(mon)
                  warn "stop #{name.inspect}: its live monitor #{mon.inspect} is still playing (disarm #{name.inspect} or stop #{mon.inspect})"
                elsif !stopped.include?(name)
                  playing = session.players.keys
                  list = playing.empty? ? 'nothing is playing' : "playing: #{playing.map(&:inspect).join(', ')}"
                  # (`stop :lead, :now`: the maintainer, 2026-12-26)
                  if !session.arrangement.tracks.key?(name) && (w = LaunchPoint.as_name(:stop, name, asked - LaunchPoint::ALIGNMENTS))
                    warn "stop #{asked.map(&:inspect).join(', ')}: #{name.inspect} is no player; #{w}, and fade: 0 stops without the fade"
                    next
                  end
                  rec = RECORDING_WORDS.include?(name) ? PlaybackMethods.recording_note(session) : nil
                  warn "No background player #{name.inspect} is playing (#{list})#{rec ? "; #{rec}" : (Form.suggest(name, playing.grep(Symbol)) if name.is_a?(Symbol))}"
                end
              end
            }.then { |stopped| rested + stopped }
          end
        }
      end

      # Names people give #stop for a recording (ux-friction-10: the
      # maintainer's `stop` while recording, then `no` and `stop the
      # aduio`, before stop_rec_audio).
      RECORDING_WORDS = %i[rec recording record audio rec_audio record_audio take].freeze

      # What stops the master bus recordings +session+ is making (or that
      # none is running), for #stop's notes.
      def self.recording_note(session)
        recs = session.respond_to?(:recording_audio) ? session.recording_audio : []
        return 'stop_rec_audio stops a recording of the master bus (none is running)' if recs.empty?

        "stop_rec_audio stops the recording of the master bus to #{recs.map { |r| File.basename(r.path) }.join(', ')}"
      end

      # Says, after a #stop of players, that a recording of the master bus
      # goes on and what stops it (nothing when none is running).
      def self.still_recording(session)
        recs = session.respond_to?(:recording_audio) ? session.recording_audio : []
        return if recs.empty?

        warn "Still recording the master bus to #{recs.map { |r| File.basename(r.path) }.join(', ')}: stop stops players; stop_rec_audio stops the recording"
      end

      # Ends everything playing in the background, fading out over four bars
      # by default (+:fade+ sets the number of bars, +over:+ the same as a
      # length: `outro over: 8.bars`), starting now or at a launch point
      # (`outro on: 4`, `outro at: bar(33)`; +in:+ is when the fade starts,
      # not its length).  A flow playing
      # ends at the same point (no section begins after it; as `stop
      # :all`).  With a bar to come it fades what plays there, parts that
      # started since included (Session::LaterLines).  Typed at the console, it
      # also cancels all that waits there: blocks (`at_bar`, `every`), and lines
      # with +at:+ or +in:+; one in a song or a scheduled block doesn't.  Undo
      # brings back the sound and what is still to come (Session::Cancels).
      # #fadeout without names does the same.  Returns the journal entries, as #stop (its own one
      # while it waits for its bar).  See #stop, and #panic to stop
      # everything right away.
      def outro(fade: nil, over: nil, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        end_all(:outro, PlaybackMethods.fade_over(:outro, fade, over), point, clears: PlaybackMethods.typed?(caller_locations(1, 1).first))
      end

      # True for a command called from +caller+ in a line typed at the console
      # (or replayed), not in a file, a song called from the console, or a
      # scheduled block.
      def self.typed?(caller)
        ArrangementMethods.console_line? && caller.absolute_path.nil?
      end

      # Ends all that plays, and the flow, at +point+ (`stop :all`, `outro`).  With
      # +clears+ (a typed `outro`) all that waits is canceled there too
      # (Session::Cancels; not in a take from before).
      private def end_all(word, fade, point, ring: false, clears: false)
        label = word == :outro ? 'outro' : 'stop :all'
        waits = later_line(word, :all, point, label: label, on: clears) { end_all(word, fade, LaunchPoint::NONE, ring: ring, clears: clears) }
        return flow_end_note(waits, label) if waits
        session_command([:all], label: 'stop :all', kind: :stop, all: true) { |session, time|
          time = session.send(:launch_time, point, [], default: nil) if point.given?
          n = clears && !session.old_points ? session.cancel_all : 0
          puts "\e[2moutro: canceled #{n} waiting line#{'s' unless n == 1} or block#{'s' unless n == 1}\e[0m" if n > 0
          end_flow(session, time, 'stop :all')
          session.remove(fade: fade, time: time, ring: ring).tap { PlaybackMethods.still_recording(session) }
        }
      end

      # Fades out and stops the named tracks or players (+names+, as #stop
      # takes them; unknown names get a did-you-mean), or with no names
      # everything, exactly as #outro.  (gen-ux-1, the maintainer,
      # 2026-11-17: "I'd like fadeout to accept a track name".)
      #
      # - +fade:+ the fade's length in bars (4 by default; 0 stops at once;
      #   it ends on that bar whatever the tempo does on the way),
      #   or +over:+ the same as a length (`over: 8.bars`, `over: 6.seconds`:
      #   the word `level`, `turn`, and `feed` use for a span).
      # - +on:+, +in:+, +at:+ when the fade starts (a launch point: `on:
      #   :bar`, `in: 8.bars` from now, `at: bar(33)`); now by default.
      #   +in:+ is not the fade's length.
      #
      # Returns the journal entries, as #stop; each says how long the fade
      # is and where it ends: `stop :pad lands 9:1 (queued), fading over 8
      # bars to 17:1`.  (The maintainer's take, 2026-11-21: `fadeout over:
      # 8.bars` was an unknown keyword, and "fadeout help does not describe
      # arguments and does not show fade length".)
      #
      #     fadeout :pad                 # the pad fades out over 4 bars
      #     fadeout :pad, over: 8.bars   # over 8 bars
      #     fadeout :pad, :bell, fade: 8, on: :bar
      #     fadeout in: 8.bars           # everything, starting 8 bars from now
      #     fadeout                      # everything (outro)
      def fadeout(*names, fade: nil, over: nil, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        fade = PlaybackMethods.fade_over(:fadeout, fade, over)
        return end_all(:outro, fade, point, clears: PlaybackMethods.typed?(caller_locations(1, 1).first)) if names.empty?
        stop(*names, fade: fade, at: point)
      end

      # A fade in, the opposite of #fadeout: brings back the named tracks or
      # players that a stop or #fadeout ended or is still fading out,
      # fading them in over four bars by default (the session's fade-out
      # length, as #fadeout) (ux-friction-9: the maintainer's `fadeout :bass`, then
      # `fadein :bass`, `start :bass`, and `bg :bass`).  A stopped player
      # comes back as #resume brings it (its clips in phase with the
      # timeline; one still fading out turns around from where its fade
      # is); a track that is not kept for resume (forgotten, or never
      # played since it was defined) plays its clip again, as `bg :name`.
      # With no names, resumes the player stopped last (as #resume).
      #
      # - +fade:+ the fade's length in bars, or +over:+ the same as a
      #   length (`over: 8.bars`).
      # - +on:+, +in:+, +at:+ when it starts (a launch point); the next bar
      #   by default, as #resume and #bg.
      #
      # Returns the resume's journal entry (an Array for several names), or
      # nil when there was nothing to bring back (it says why).
      #
      #     fadeout :bass                # fades out over 4 bars
      #     fadein :bass                 # back on the next bar, over 4 bars
      #     fadein :pad, over: 8.bars, on: 4
      def fadein(*names, fade: nil, over: nil, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        fade = PlaybackMethods.fade_over(:fadein, fade, over)
        fade = Session.current.fade_out if fade.nil?
        names = names.map { |n| player_name(n) }
        return resume(at: point, fade: fade) if names.empty?
        waits = later_line(:fadein, names.first, point, default: :auto, label: "fadein #{names.map(&:inspect).join(', ')}",
                           needs: -> { names.flat_map { |n| Session.current.arrangement.start_needs(n) } }) { fadein(*names, fade: fade, on: :now) } # (:now: there, not at the next bar line)
        return waits || nil unless waits.nil?

        one = ->(name) {
          s = Session.current
          tr = name.is_a?(Symbol) && s.arrangement.tracks[name]
          if tr && tr.clip && (s.arrangement.resting?(name) || s.arrangement.plays_anew?(name))
            bg(name, at: point, fade: fade)
          else
            resume(name, at: point, fade: fade)
          end
        }
        return one.(names.first) if names.length == 1

        session_command(names, label: "fadein #{names.map(&:inspect).join(', ')}", kind: :resume, all: true) { names.each(&one) }
      end

      # Stops every background player immediately, with no fade, including
      # players that are fading out or waiting to start.  The master effects
      # (see #master) stay, but their reverb and delay tails are cleared.
      # Audio already sent to the sound card may play for a moment longer.
      #
      # Panic also stops what would start things again: changes still
      # waiting to land (players waiting to start, scene launches, swaps,
      # mutes, ...) are cancelled, and the scheduler is reset (see
      # ScheduleMethods#reset_scheduler: the song form stops, every
      # scheduled block is cancelled, and a stuck or dead scheduler thread
      # is replaced).  Every armed track is disarmed (an armed track may be
      # the broken one making noise; `arm` it again to play it).  It always
      # prints one line saying what it stopped, cancelled, and disarmed.
      #
      # Returns the journal entries of the stops and of the cancelled
      # changes (one entry, or an Array; see #stop).
      #
      # Panic is immediate: a launch point (+at:+, +on:+, +in:+) is an
      # error naming the timed ends (outro, finish).
      def panic(at: nil, on: nil, in: nil)
        given = { at: at, on: on, in: binding.local_variable_get(:in) }.compact
        unless given.empty?
          spelled = given.map { |k, v| "#{k}: #{Form.ruby_value(v) rescue v.inspect}" }.join(', ')
          return MB::Sound.live_error(ArgumentError.new(
            "panic is immediate (no launch points); for a timed end: outro #{spelled} (fades out and ends the flow), or finish (the flow's ending next)"
          ))
        end
        cancelled = []
        disarmed = []
        message = nil
        stops = session_command([], label: 'panic', kind: :stop, all: true) { |session, time|
          report = session.reset_scheduler
          message = Session::Scheduler.reset_message(report)

          waiting = session.queued.reject { |e| time && e.lands&.pos && e.lands.pos < time }
          cancelled = session.cancel_changes(*waiting.map(&:seq)) unless waiting.empty?

          session.remove(fade: 0, time: time).tap {
            session.reset_master(time: time)
            session.reset_buses(time: time)
            # Panic disarms every track (maintainer, 2026-10-17: an armed
            # track may be the broken one making noise; see Arrangement::Arm)
            disarmed = session.arrangement.panic_disarm
          }
        }
        # MIDI out: all notes off now on every destination (the stopped
        # tracks' own note-offs follow on their stop frame)
        MIDI::Destination.panic_all
        return stops if Session.context&.batch

        stopped = Array(stops).grep(Session::Journal::Entry)
        warn "panic: #{panic_summary(stopped.length, cancelled.length, message, disarmed)}"

        entries = [*stopped, *cancelled]
        entries.length == 1 ? entries.first : entries
      end

      # Ends the flow playing in +session+ (if any) at +time+ (whole notes,
      # nil for now), for +what+ (`stop :all`, an outro; see
      # Form::Playback#end_at), saying so outside scheduled blocks.
      private def end_flow(session, time, what)
        pb = session.arrangement.playback
        return unless pb && !pb.ended?
        at = pb.end_at(time || session.now)
        # (a scheduled block says nothing, nor does a line that waited: it said
        # so when it was typed, #flow_end_note)
        puts "\e[2m#{what}: the flow ends at #{at} too\e[0m" unless Session.context&.batch || Session.context&.source == :schedule
      end

      # Says of +entry+, an `outro` or `stop :all` (+what+) that waits for its
      # bar, that the playing flow ends there too.  Returns +entry+.
      private def flow_end_note(entry, what)
        pb = Session.current.arrangement.playback
        puts "\e[2m#{what}: the flow ends at #{entry.lands} too\e[0m" unless pb.nil? || pb.ended? || Session.context&.batch
        entry
      end

      # What `panic` and `clear_set` say when they leave the transport paused.
      STILL_PAUSED = 'still paused (start plays on)'

      # The one line #panic prints: players stopped, changes cancelled, and
      # what resetting the scheduler did (+scheduler+, or nil).
      private def panic_summary(stopped, cancelled, scheduler, disarmed = [])
        parts = ["stopped #{stopped} player#{'s' unless stopped == 1}"]
        parts << "disarmed #{disarmed.map(&:inspect).join(', ')}" unless disarmed.empty?
        parts << "cancelled #{cancelled} queued change#{'s' unless cancelled == 1}" if cancelled > 0
        parts << scheduler if scheduler
        parts << STILL_PAUSED if Session.current.transport_paused?
        parts.join('; ')
      end

      # Plays background sounds (#bg, songs) through +output+ from now on:
      # an output object (anything with #write, #sample_rate, #buffer_size,
      # and #close, e.g. an FFMPEGOutput streaming to a URL), an output type
      # Symbol for MB::Sound.output (e.g. :device, :ffmpeg, :null), or nil
      # to go back to the automatic output.  The output changes inside the
      # background session (Session#replace_output; ux-friction-10): the
      # set, players, master effects, and scheduled blocks stay, and the
      # sound fades out and in over a few milliseconds.  An output with
      # another channel count or sample rate than the session's can't
      # change in place: then the session restarts with it (stop the
      # players first; a line says why, and what was dropped).
      # Returns the new output (nil for the automatic one).
      #
      # Example (bin/sound.rb):
      #     use_output :device
      #     use_output FFMPEGOutput.new('udp://127.0.0.1:1234', format: 'mpegts', codec: 'aac', sample_rate: 48000, channels: 2, realtime: true)
      #     use_output nil
      def use_output(output = nil)
        # (a take replays the set, not the sound card it played through)
        return output if Session.context&.replaying?

        output = Session.default.open_output(output_type: output) if output.is_a?(Symbol)
        switch_output(output, label: 'use_output', hint: 'choose the output before building a set')
        output
      end

      # Reconnects audio now after the audio server (JACK, PipeWire) or the
      # sound card went away: the same attempt that runs by itself in the
      # background for a minute after audio goes away (Reconnector).  It
      # reopens the shared JACK client with the same name, the same output,
      # input, and MIDI ports, and their connections (to the speakers, MIDI
      # keyboards, synths, wires, armed inputs), or the same sound card,
      # then plays on where sound stopped, with the set as it was.  An
      # output asked for by name (OUTPUT_DEVICE) whose device is still gone
      # opens the default device instead (the background attempts wait for
      # the named one), and a later `reconnect` moves it back once the named
      # device is there again.  Under JACK (and PipeWire's JACK) an output
      # whose ports are connected to nothing (the sound card's ports did
      # not come back, came back under other names, or were never there) is
      # connected by the rule it opened with (the physical playback ports,
      # or those matching OUTPUT_DEVICE; for a named device that is gone,
      # the physical ones, moved back by a later `reconnect`), saying so.
      # Returns true if audio is back (or never went away), false if the
      # server or device still doesn't answer or there are no ports to
      # connect to yet.
      #
      # Example (bin/sound.rb):
      #     reconnect   # after "Audio: still gone after 60 s"
      def reconnect
        Reconnector.reconnect
      end

      # With a +profile+ (:low, :default, :video, or :safe; see
      # DeviceOutput::PROFILES), plays background sounds through the sound
      # card with that latency from now on: the background session gets a
      # new output in place (see #use_output; ux-friction-10, the
      # maintainer's pick "Swap output in place"), so the set, the players,
      # and scheduled blocks stay, and the sound fades out and in over a
      # few milliseconds.  In a take replay it changes nothing.
      # Light patches (e.g. a few band-limited oscillators) can use :low;
      # heavy graphs need :default or :safe.  An AUDIO_PROFILE environment
      # variable still takes precedence.  Without a profile, prints what the
      # output gets (DeviceReport.report: backend, device, rate, buffer,
      # period, how many frames the sound server pulls at a time, the queue,
      # the underruns (xruns) so far, and how the render thread is scheduled:
      # realtime below the sound server's thread on Linux, RenderPriority;
      # console-offers-1) and returns the current output's profile (nil if it has none).  Before the output
      # has opened it says so and returns nil, opening nothing: asking would
      # otherwise open it at the default profile, and live MIDI could no
      # longer give the session :low (fixes-23).  Also available as #lag.
      #
      # :low keeps its queue through occasional dropouts and raises it (at
      # most to twice its size) only when they are frequent or the render
      # can't keep up (DeviceOutput::QueueRule::Hold); the other profiles'
      # queues grow after each dropout.  Under PipeWire's JACK every
      # profile asks for its buffer size as the period (Jack.ask_period;
      # AUDIO_ASK_PERIOD=0 asks nothing).
      #
      # Example (bin/sound.rb):
      #     latency :low     # about 16-19 ms on the user's Mac
      #     lag :default     # about 45-56 ms
      #     latency          # prints the facts, => :default
      def latency(profile = nil)
        if profile.nil?
          session = Session.default
          unless session.output_open?
            puts DeviceReport.unopened
            return nil
          end

          out = session.output
          puts DeviceReport.report(out)
          return out.respond_to?(:profile) ? out.profile : nil
        end

        name = profile.to_s.delete_prefix(':').to_sym
        unless DeviceOutput::PROFILES.key?(name)
          # (ux-friction-1: the maintainer's `latency :Low` and `:video`
          # guesses; a null output took any name silently)
          names = DeviceOutput::PROFILES.keys
          close = names.find { |n| n.to_s.casecmp?(name.to_s) }
          hint = close ? " (did you mean #{close.inspect}?)" : GraphIO.suggest(name, names)
          return MB::Sound.live_error(ArgumentError.new("latency #{profile.inspect}: no such profile#{hint}; the profiles are #{names.map(&:inspect).join(', ')}"))
        end
        # (a take replays the set, not the sound card it played through)
        return name if Session.context&.replaying?

        type = Internal.detect_output == :null ? :null : :device
        switch_output(Session.default.open_output(output_type: type, profile: name),
                      label: "latency #{name.inspect}", hint: "set the latency before building a set, or start with AUDIO_PROFILE=#{name}")
        name
      end
      alias lag latency

      # Switches the background session to the sound card's :low latency
      # profile for live MIDI (about 18 ms from key to sound with exact MIDI
      # timing instead of about 63 ms; see MIDI::LiveSource).  Called when
      # live MIDI input opens (#midi, synth scripts, effect scripts' MIDI
      # controls); heavy patches still play, since the adaptive output
      # queue grows after dropouts (see DeviceOutput).
      #
      # Does nothing (returns nil) when a profile was chosen: AUDIO_PROFILE
      # (which scripts' -L/--latency-profile and +profile:+ set), or an
      # output given to #latency or #use_output.  Also nothing for outputs
      # other than the sound card (OUTPUT_TYPE ffmpeg or null).
      #
      # A session whose output hasn't opened yet takes the :low output
      # itself (Session#give_output), keeping whatever it holds: a fresh
      # console's `midi`, a set built before anything played (`track
      # :piano, piano` then `arm :piano`), and a line pinned to the default
      # session (Session.with_context: the MIDI ports pane's Enter runs
      # `wire midi("name")` that way), since no new session starts.  Once
      # the output is open, an unpinned line changes it in place
      # (Session#replace_output; ux-friction-11, the maintainer: "Yes,
      # now"), keeping the tracks, knobs, scenes, players, and everything
      # else the session holds.  An output that can't change in place (CUE
      # on ports) stays, with one line saying why and how to get :low: the
      # switch never starts a new session for a set (arm-low-1: `track
      # :piano, piano` then `arm :piano` closed the session holding the
      # track).  A line pinned to the session leaves an open output alone
      # (the swap waits for the render thread, which a scheduled block runs
      # on); lines pinned to another session, and take replays, change
      # nothing.  Returns :low
      # when the session plays (or will play) through the :low profile.
      #
      # Example (bin/sound.rb; #midi calls it):
      #     live_midi_latency    # => :low
      def live_midi_latency(quiet: false)
        return nil if !ENV['AUDIO_PROFILE'].to_s.empty? || Session.output_chosen? || Internal.detect_output != :device

        session = Session.default
        out = session.output_open? ? session.output : nil
        return :low if out.respond_to?(:profile) && out.profile == :low

        ctx = Session.context
        pinned = ctx&.session
        return nil if (pinned && !pinned.equal?(session)) || ctx&.replaying?

        # (an output not opened yet, in a fresh console or under a set built
        # before anything played: the session takes :low itself, keeping
        # what it holds; chosen overnight 2026-12-03 for the maintainer to
        # confirm, pinned lines since fixes-22)
        held = session.held_parts(names: true)
        held << 'master effects' if held.empty? && !session.master_bypassed?
        return :low if out.nil? && session.idle? && give_low_output(session, quiet, kept: !held.empty?)

        if pinned
          # (a pane key's line or a scheduled block may run on a thread the
          # swap waits for, so a pinned line leaves an open output alone;
          # once per cause: one Enter on a MIDI source opened several
          # inputs, each asking; desktop-notes-5)
          note = kept_latency_note(out, [])
          warn note unless quiet || !Internal.first_for_cause?(:kept_latency, [session.object_id, note])
          return nil
        end

        # (the maintainer, 2026-12-09, to "should the automatic switch swap
        # in place too?": "Yes, now"; the output changes inside the session
        # (Session::OutputSwap), so tracks, scenes, knobs, and players stay)
        low = MB::Sound.output(output_type: :device, channels: 2, shared: false, profile: :low)
        reason = session.replace_output(low)
        if reason.nil?
          retarget_live_midi if respond_to?(:retarget_live_midi, true)
          warn "Live MIDI: using the :low latency profile#{', keeping the set' unless held.empty?} (-L, AUDIO_PROFILE, or `latency` choose another)" unless quiet
          return :low
        end

        if held.empty? && session.idle?
          # (nothing a new session would lose)
          switch_output(low, chosen: false)
          warn 'Live MIDI: using the :low latency profile (-L, AUDIO_PROFILE, or `latency` choose another)' unless quiet
          return :low
        end

        low.close
        note = kept_latency_note(out, held.empty? ? ['players'] : held, reason: reason)
        warn note unless quiet || !Internal.first_for_cause?(:kept_latency, [session.object_id, note])
        nil
      end

      # Sets master effects that the whole background mix (see #bg) runs
      # through, e.g. to tame levels or add a shared reverb.  The block gets
      # the mix and returns the processed mix.  Also available as
      # #master_fx.
      #
      # A block with one parameter gets the whole mix as a stereo bundle
      # (GraphNode::Channels): most methods run on each channel (e.g.
      # `mix.softclip`), and #reverb takes both channels as inputs.  A block
      # with one parameter per channel (`|l, r|`) gets them separately.
      # Return a bundle, an Array of nodes (one per channel), or one node for
      # every channel.  Call with nil (or false) to remove the effects, and
      # with no arguments to see what is set.
      #
      # A mastering preset name (:club, :streaming, :quiet, :vinyl; see
      # Mastering and #masters) with its options ends the chain with that
      # preset: loudness target, glue, limiting.  With a block too, the
      # block's effects come first.  Renders reach the preset's loudness
      # target exactly (see #render); live, the preset's drive assumes a mix
      # around -20 LUFS, or `ride: true` rides it toward the target.
      #
      # Like #bg, new effects start on the next bar while anything is
      # playing (+:on+, +:in+, or +:at+ picks another launch point; see #bg).  By default the old
      # effects get no more sound from that point but finish what they were
      # doing, so reverb and delay tails ring out ("spillover").  Pass
      # +:fade+ to crossfade over a number of bars instead, or 0 to cut over.
      # Master effects keep processing while nothing is playing, so tails
      # ring out at the end, and #render adds up to ten seconds of tail
      # after the last player stops.
      #
      # Example (bin/sound.rb):
      #     master { |mix| mix.softclip(0.5, 0.95) }
      #     master { |mix| mix.filter(:highpass, cutoff: 30).reverb(:room, mix: 0.15).softclip(0.5, 0.95) }
      #     master { |l, r| [l, r.delay(0.012)] }   # Haas widening
      #     master :club                             # loud dance master, -0.5 dBTP
      #     master :streaming, platform: :apple, ride: true
      #     master(:quiet) { |mix| mix.reverb(:hall, wet: -16.db) }
      #     master          # shows the current effects
      #     master nil      # removes them on the next bar
      #
      # An effect rack plays as the chain (Session::MasterRack; the
      # maintainer, 2026-11-22: "Rack, and master takes racks"): a Rack,
      # its name, or a library effect's name (L.fx; a mastering preset's
      # name plays the preset).  `master.save_rack :glue` saves the chain
      # shown as rack document :glue (`.master(:club)` at its end for a
      # preset; knobs the chain reads become rack knobs at their current
      # values) and defines rack :glue, for `master :glue` or `fx :drums,
      # :glue`; `master.save_rack! :glue` replaces it.
      #
      #     master.save_rack :glue
      #     master :glue                              # the saved chain again
      #     master rack(:glue)                        # the same
      #     master arack { |sig| sig.hp1(30).softclip }
      def master(effects = :show, at: nil, on: nil, in: nil, fade: nil, **options, &block)
        point = LaunchPoint.of(binding) or return nil
        session = Session.current
        if effects.equal?(:show) && block.nil? && options.empty?
          return Session::MasterRack::View.new(session.master_info, session: session, block: session.master_block, preset: session.master_preset)
        end

        rack = effects.equal?(:show) ? nil : Session::MasterRack.effect(effects, session) # (errors before anything is queued)
        if rack
          raise ArgumentError, "master #{Session::MasterRack.label(rack)} takes no block (the rack is the chain; master { |mix| ... } alone sets a block)" if block
          unless options.empty?
            raise ArgumentError, "master #{Session::MasterRack.label(rack)} takes no options (#{options.keys.map { "#{_1}:" }.join(', ')} go with a mastering preset, master :club)"
          end
          label = "master #{Session::MasterRack.label(rack)}"
          return session_command(nil, label: label, kind: :master) { |s, time|
            s.master(rack, at: point, fade: fade, start_time: point.given? ? nil : time)
          }
        end
        if effects.is_a?(Symbol) && session.racks[effects] && MB::Sound.live?
          # (a rack named like a mastering preset: the preset plays)
          $stdout.puts "\e[2mmaster #{effects.inspect} plays the mastering preset; master rack(#{effects.inspect}) plays the rack of that name\e[0m"
        end

        preset = effects.is_a?(Mastering::Preset) || (effects.is_a?(Symbol) && effects != :show) || effects.is_a?(String) ? effects : nil
        if preset
          preset = Mastering.from_preset(preset, **options) # (errors before anything is queued)
        elsif !options.empty?
          raise ArgumentError, "master options #{options.keys.map(&:inspect).join(', ')} go with a mastering preset (master :club, #{options.keys.first}: ...)"
        elsif block.nil? && effects == :show
          return session.master_info
        elsif !block.nil? && effects != :show
          raise ArgumentError, 'Pass a block for master effects, or nil to remove them, not both'
        elsif block.nil? && effects
          # (ux-friction-1 round 2: the maintainer's `master -30.db`)
          level = effects.is_a?(Numeric) ? "; the master level is master_gain #{effects.inspect}" : ''
          raise ArgumentError, "Pass a block for master effects, a mastering preset (#{Mastering.names.map(&:inspect).join(', ')}), or nil to remove them (got #{effects.inspect})#{level}"
        end

        label = preset ? "master #{preset.call_ruby}" : block ? 'master' : 'master nil'
        session_command(nil, label: label, kind: :master) { |s, time|
          s.master(preset, at: point, fade: fade, start_time: point.given? ? nil : time, &block)
        }
      end
      alias master_fx master

      # Lists the mastering presets for #master (name, target loudness,
      # true-peak ceiling, chain) and returns their names.  With a +name+,
      # returns that preset (a Mastering::Preset: `.steps`, `.notes`,
      # `.source`), with +options+ applied.
      #
      # Example (bin/sound.rb):
      #     masters
      #     masters(:vinyl).notes
      #     masters(:streaming, platform: :apple).target
      def masters(name = nil, **options)
        return Mastering.from_preset(name, **options) if name

        Mastering.built_presets.each_value do |p|
          puts format('  %-11s %-44s %s', p.name.inspect, p.title, p.summary.sub(/\A\w+: /, ''))
        end
        Mastering::REQUIRED_OPTIONS.each do |n, opts|
          puts format('  %-11s %-44s (needs %s)', n.inspect, Mastering.preset_entry(n).about, opts.map { |o| "#{o}:" }.join(', '))
        end
        Mastering.names
      end

      # Returns the master bus gain of the current session (linear, -10 dB by
      # default), applied to the whole mix live and in renders alike
      # (renders start with the current session's gain and placement, or
      # pass +gain:+ to #render).  With a +gain+, changes it first.
      #
      # The gain applies before the master effects (see #master) by default,
      # so a limiter or clipper there keeps its ceiling whatever the gain.
      # +post: true+ moves it after them (the placement before 2026-10-13;
      # like a DAW's pre/post-fader switch for master inserts), +post: false+
      # back; the placement stays until changed.  Without master effects
      # both give the same samples.
      #
      # With a launch point (+at:+, +on:+, +in:+; see LaunchPoint), or in a
      # scheduled block, the change lands there, on the exact sample: one undo
      # step, returning its journal entry.
      #
      # Example (bin/sound.rb):
      #     master_gain -6.db
      #     master_gain.to_db   # => -6.0
      #     master_gain(-3.db, at: bar(17))
      #     master_gain 2.db, post: true   # after the master chain
      def master_gain(gain = nil, post: nil, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        session = Session.current
        gain = Decibels.typed_gain(gain, 'master_gain') if gain
        # (a replayed take's line has a time too, where it was typed)
        block = Session.context&.source == :schedule && Session.context.time_for(session) && !session.old_points
        if (point.given? || block) && !(gain.nil? && post.nil?)
          return session_command(nil, label: 'master_gain', kind: :master_gain) { |s, t|
            s.change_master_gain(gain, post: post, at: point, start_time: point.given? ? nil : t)
          }
        end
        session.master_gain = gain if gain
        session.master_gain_post = post unless post.nil?
        session.master_gain
      end

      # Sets the master bus gain of the current session (see #master_gain).
      def master_gain=(gain)
        master_gain(gain)
      end

      # Returns the monitor trim (linear, 1.0 = 0 dB): a listening gain for
      # live playback only, after the master chain, any limiter, and the
      # master gain, that never reaches #render, stems, #rec_audio files,
      # vis, or takes (see Session::MonitorTrim).  With a +gain+ (linear,
      # 0 dB at most: the trim only turns down, so it never clips the
      # output; louder asks for 0 dB with a note to raise the system or
      # interface volume), sets it first.  The listening level check
      # (`help.level`) sets it too.  Also available as #monitor.
      #
      # Example (bin/sound.rb):
      #     monitor_gain -6.db      # quieter in the speakers, renders unchanged
      #     monitor_gain.to_db      # => -6.0
      #     monitor 0.db            # the mix as it is, up to full scale
      def monitor_gain(gain = nil)
        Session.monitor_gain = Decibels.typed_gain(gain, 'monitor_gain') if gain
        Session.monitor_gain
      end
      alias monitor monitor_gain

      # Returns the preview gain (linear, 1.0 = 0 dB): how loud #play plays
      # beside the mix, on CUE or straight to the output, whatever the
      # master gain is (see Session::Aside), so you can pull the mix down and
      # still listen to something new.  With a +gain+ (linear, +10 dB at
      # most), sets it first.  At 0 dB a recording read from a file plays as
      # it is, and anything else as loud as on a track at the master gain's
      # starting -10 dB.  #monitor_gain turns it down with everything else.
      # Like that one it is for this console: not in a saved set, not
      # undone, and a take's replay skips it.
      #
      # Example (bin/sound.rb):
      #     preview_gain -6.db      # what you play is quieter, the mix unchanged
      #     preview_gain.to_db      # => -6.0
      #     master_gain -30.db; play L.inst.acid     # the mix far down, the new sound as before
      def preview_gain(gain = nil)
        Session.preview_gain = Decibels.typed_gain(gain, 'preview_gain') if gain
        Session.preview_gain
      end

      # Changes the sequence a background player (see #bg) plays, keeping
      # its synth and effects as they are, e.g. to try a new bass line
      # through the same filter and reverb.  Like #bg, the change happens
      # on the next bar (+:on+, +:in+, or +:at+ picks another launch point;
      # see #bg), exactly on the
      # sample.  Returns the change's journal entry (see #bg).
      #
      # Pass the new clip to replace the clip that every clip in the graph
      # was made from, or old => new pairs to choose.  Clips made from the
      # old clip (e.g. bass.transpose(12), or the voices of Clip#synth) are
      # rebuilt from the new one the same way.  Stopped players can be
      # swapped too, and play the new clip when resumed.  On a track (see
      # ArrangementMethods#track), the new clip becomes the track's clip,
      # as with `bg :name, clip`, so `bg :name` or a scene's :on after a
      # stop plays it; a track that isn't playing (stopped, or its
      # one-shot clip ended) starts with the new clip, exactly as `bg
      # :name, clip` at the same launch point (a line says so in the
      # console).  A graph given for a player that isn't a track (`bg :x,
      # graph` earlier, or nothing yet) replaces its graph, or starts it,
      # as `bg :x, graph` at the swap's launch point.  See Session#swap.
      #
      # Pairs with a bar to come (`swap :drums, b => a, at: bar(13)`) are
      # looked up where they land, so +b+ may come in with an earlier line
      # that still waits (Session::LaterLines).
      #
      # A rack slot's name swaps the slot's content (racks R3; see
      # Session#swap_slot): the old content spills over (an instrument
      # slot's rings for a second at most, +ring:+ a length for longer),
      # crossfades over +fade:+ bars, or is cut (`fade: 0`).  A named
      # rack's name defines the rack again from a rack or block, and its
      # instances in instance slots (`arack :dub, slot: true`) swap the same
      # way (see Session::Racks#redefine).
      #
      #     swap :"dub/color", arack { |s| s.diode(900) }, fade: 1.n8
      #     swap :"keys/inst", irack { |n| n.synth { |v| v.hz.triangle * v.amp_env } }, ring: 4.bars
      #
      #     bg :hum, 55.hz.saw.lp4(300)
      #     swap :hum, 55.hz.square.lp4(500)        # the new hum on the next bar
      #
      # Example (bin/sound.rb):
      #     bass = seq(C2, C2, rest, C3).n16.loop
      #     bg :bass, bass.tone.saw.at(1).filter(:lowpass, cutoff: 400 + bass.env * 3000, quality: 4) * bass.env
      #     swap :bass, seq(C2, Eb2, G2, Bb2).n16.loop
      #     swap :bass, bass                         # back to the first bass line
      #
      #     beat = grid(16, kick: 'x...x...', snare: '....x...')
      #     beat2 = grid(16, kick: 'x..x..x.', snare: '....x..x')
      #     swap :drums, beat => beat2               # swaps each matching row
      #     swap :drums, beat2                       # the same: rows by name (rows it lacks go silent)
      def swap(name, clips = nil, at: nil, on: nil, in: nil, fade: nil, ring: nil, **pairs, &block)
        point = LaunchPoint.of(binding) or return nil
        if name.is_a?(Symbol) && pairs.empty? && Internal.slot_name?(name)
          # A rack slot (racks R3): its content swaps on the launch point
          return swap_slot_command(name, clips || block, point, fade, ring)
        end
        if name.is_a?(Symbol) && pairs.empty? && Session.existing&.names&.kind(name) == :rack
          # A named rack (racks R3): defined again, its instances swap
          return swap_rack_command(name, clips || block, point, fade, ring)
        end
        raise ArgumentError, "swap #{name.inspect}: fade: goes with rack slots (swap :\"dub/color\", arack { ... }, fade: 1.n8)" unless fade.nil?
        raise ArgumentError, "swap #{name.inspect}: ring: goes with rack slots (swap :\"keys/inst\", irack { ... }, ring: 4.bars)" unless ring.nil?
        if name.is_a?(Hash) && clips.nil? && pairs.empty?
          # (ux-notes-1: the maintainer's `swap({bowl: riff})`, a Hash in
          # parentheses, which Ruby passes as the name)
          example = name.length == 1 ? "swap #{name.keys.first.inspect}, clip" : 'swap :bass, clip'
          return MB::Sound.live_error(ArgumentError.new("swap takes the player's name first, then its new clip: #{example} (a Hash in parentheses is the name; old => new pairs follow the name: swap :drums, beat => beat2)"))
        end
        if (e = Internal.sound_for_name_error('swap', name) || Internal.stream_for_track_error('swap', name, clips, any: true) ||
                Internal.clip_name_for_track_error('swap', name, clips) || Internal.voice_for_track_error('swap', name, clips))
          return MB::Sound.live_error(e)
        end
        raise ArgumentError, 'Pass a new clip or old => new pairs, not both' if clips && !pairs.empty?
        (note = Sequence::Clip.finite_note(clips)) && warn(note) # (a repeated loop stops; take-friction-2)
        clips ||= pairs
        raise ArgumentError, 'Pass a new clip or old => new pairs to swap' if clips.is_a?(Hash) && clips.empty?
        if clips.is_a?(Library::Entry) && clips.kind != :clip && clips.kind != :generator
          # (library-instruments-1: the maintainer's guess `swap :bass, L.inst.x`)
          return MB::Sound.live_error(ArgumentError.new(
            "swap changes a player's clips; #{clips.head_path} is #{clips.kind == :effect ? 'an effect' : 'an instrument'}: " \
            "track #{name.inspect}, #{clips.head_path} gives track #{name.inspect} that instrument (built again at its launch point)"
          ))
        end
        clips = clips.call if clips.is_a?(Library::Entry) && clips.kind != :generator
        given = clips

        name = player_name(name)
        if clips.is_a?(Hash)
          # (old => new pairs: +old+ may only come in before the swap lands)
          Session.current.check_swap_pairs(clips)
          waits = later_line(:swap, name, point, default: :auto) { swap(name, clips) }
          return waits || nil unless waits.nil?
        end
        if clips.is_a?(Library::Entry) || clips.is_a?(Sequence::Clip)
          # (a generator on a track: the track's knobs steer it,
          # Library::Generators.track_clip; another player: the defaults)
          track = name.is_a?(Symbol) && Session.current.arrangement.tracks[name]
          clips = track ? Library::Generators.track_clip(clips, name, Session.current, reuse: true) : (clips.is_a?(Library::Entry) ? clips.call : clips)
          Internal.pitched_on_kit_notice('swap', name, clips) if track
        end
        # A track that isn't playing (stopped, never started, or a one-shot
        # clip ended) starts with the new clip, as `bg :name, clip`, at the
        # same launch point (gen-ux-1, the maintainer, 2026-11-17: "swap on
        # a track that's not playing should act like bg instead of
        # displaying an error"; since ux-notes-1 it was an error naming bg)
        # A track whose one-shot clip has ended while its tail still rings
        # (or will have when the swap lands) starts the same way
        # (ux-friction-3, the maintainer's `swap :drums, euclid(8, 8).loop`
        # after a one-bar euclid had played once: "this is really effing
        # annoying"; Session#swap raises ClipsOver there).
        session = Session.current
        track = name.is_a?(Symbol) && session.arrangement.tracks[name]
        stopped = track && !session.arrangement.clip_playing?(name)
        ended = track && !stopped && !clips.is_a?(Hash) &&
                session.swap_unheard?(name, at: point, start_time: point.given? ? nil : Session.context&.time)
        if stopped || ended
          unless clips.is_a?(Hash)
            if MB::Sound.live?
              why = ended ? "#{name.inspect}'s clip had ended (only its tail rang); starting it again" : "#{name.inspect} wasn't playing; starting it"
              $stdout.puts "swap #{name.inspect}: #{why} with the new clip (as bg #{name.inspect}, clip)"
            end
            plays_once_note(name, clips)
            return bg(name, given, at: point.given? ? point : nil)
          end
          if track.patch? && !session.resumable?(name)
            return MB::Sound.live_error(ArgumentError.new(
              "swap #{name.inspect}: track #{name.inspect} isn't playing, so there are no clips to pair with old => new; bg #{name.inspect}, clip plays a clip on its instrument"
            ))
          end
        end
        # A graph (not a clip, kit, or pairs) for a player that isn't a
        # track replaces the player's graph, or starts it, as `bg :name,
        # graph` at the swap's launch point (gen-ux-1 round 2, the maintainer,
        # 2026-11-21: "don't make me type bg first and then swap"; it raised
        # "Player :x doesn't play any clips")
        graph = !(clips.is_a?(Sequence::Clip) || clips.is_a?(Sequence::Kit) || clips.is_a?(Hash) || clips.is_a?(Library::Entry))
        if graph && name.is_a?(Symbol) && !session.arrangement.tracks[name]
          if MB::Sound.live?
            what = session.playing_after_queue?(name) ? "the new graph replaces #{name.inspect}'s" : "#{name.inspect} wasn't playing; starting it with the new graph"
            $stdout.puts "swap #{name.inspect}: #{what} (as bg #{name.inspect}, graph)"
          end
          return bg(name, given, at: point.given? ? point : nil)
        end
        plays_once_note(name, clips)
        session_command(name, label: "swap #{name.inspect}", kind: :swap) { |session, time|
          session.swap(name, clips, at: point, start_time: point.given? ? nil : time)
          # A track remembers the swapped clip, as `bg :track, clip` does
          # (lesson-fixes-1; see Arrangement#note_swap)
          if name.is_a?(Symbol) && session.arrangement.tracks[name]
            change = Session.context&.command&.changes&.reverse&.find { |c| c.kind == :swap && c.subject == name }
            session.arrangement.note_swap(name, clips, change)
          end
          name
        }
      end

      # A dim line when #swap puts a one-shot clip on player +name+: it
      # plays once and the player ends with its tail (ux-friction-3: the
      # maintainer's `swap :drums, euclid(8, 8)` replaced a loop, played
      # one bar, and went quiet; his next swap then met the ended clip).
      private def plays_once_note(name, clip)
        return unless MB::Sound.live? && clip.is_a?(Sequence::Clip) && !clip.looping? && !Session.context&.batch

        text = clip.to_s
        text = "#{text[0, 37]}..." if text.length > 40
        $stdout.puts "\e[2mswap #{name.inspect}: #{text} plays once (a one-shot clip; .loop repeats it)\e[0m"
      end

      # The console side of #swap for a rack slot (see Session#swap_slot).
      def swap_slot_command(name, content, point, fade, ring)
        session_command(name, label: "swap #{name.inspect}", kind: :slot) { |session, time|
          session.swap_slot(name, content, at: point, fade: fade, ring: ring, start_time: point.given? ? nil : time)
          name
        }
      end
      private :swap_slot_command

      # The console side of #swap for a named rack: +content+ (a Rack, or a
      # block taking what the rack takes) becomes rack +name+'s definition,
      # and its instances playing swap to it on the launch point (see
      # Session::Racks#redefine).
      def swap_rack_command(name, content, point, fade, ring)
        session = Session.current
        old = session.racks.fetch(name)
        rack = case content
               when Rack then content.composed? ? raise(ArgumentError, "swap #{name.inspect}: a composed rack (>>) can't be a named rack's definition") : content.renamed(name, slot: old.slot? || content.slot?)
               when Proc then Rack.new(name, in: old.input.type, out: old.out, constructor: old.constructor, block: content, ports: old.ports.transform_values(&:type), quiet: true, slot: old.slot?)
               else raise ArgumentError, "swap #{name.inspect}: the rack's new definition is a rack or a block (got #{content.class})"
               end
        held = session.racks.unslotted_players(name)
        if !held.empty? && session.send(:rack_instance_slots, name).empty?
          # (racks-r3-2: instance slots are opt-in; a swap that couldn't
          # reach any instance playing changes nothing)
          return MB::Sound.live_error(ArgumentError.new(
            "swap #{name.inspect}: its instances in #{held.map(&:inspect).join(', ')} aren't in instance slots, so they can't swap " \
            "(define it with #{old.constructor} #{name.inspect}, slot: true, then play it again)"
          ))
        end
        context = Session.context
        last = session.journal.changes.last&.seq || -1
        session.racks.redefine(rack, label: "swap #{name.inspect}", at: point, fade: fade, ring: ring, start_time: point.given? ? nil : context&.time)
        session.journal.changes.reverse.find { |c| c.seq > last && c.kind == :rack && c.subject == name } || rack
      end
      private :swap_rack_command

      # Brings back a named background player that was stopped (see #bg and
      # #stop), unchanged, e.g. to fade a track back in.  With no name,
      # resumes the most recently stopped player.  Like #bg, it starts on the
      # next bar and fades in over half a bar by default (+:on+, +:in+,
      # +:at+, and +:fade+ work the same way).  Returns the change's journal entry (see #bg),
      # or nil if there was nothing to resume.
      #
      # With no arguments on a paused transport (see TransportMethods#pause) or
      # a suspended Session, it plays on from there, as `start` (or `play`,
      # or pause again) does, and returns start's Status; `resume :pad`
      # still brings back a stopped player (the maintainer, 2026-11-21:
      # `pause`, then `resume` said "No background player to resume").
      #
      # With a bar to come (`resume :pad, at: bar(21)`), what is stopped by then
      # comes back, whatever plays now (Session::LaterLines).
      #
      # Only players with Symbol names are kept after stopping; see
      # #stopped and #forget.  A player a stop is still fading out comes
      # back from where its fade is (the stop is cancelled; its clips play
      # on in phase), as a player still ringing out does.
      #
      # Example (bin/sound.rb):
      #     bg :pad, pad_graph
      #     stop :pad      # fades out over four bars
      #     resume :pad    # fades the same graph back in on the next bar
      def resume(name = nil, at: nil, on: nil, in: nil, fade: nil)
        bare = name.nil? && at.nil? && on.nil? && binding.local_variable_get(:in).nil? && fade.nil?
        return start if bare && TransportMethods.paused?(Session.current)
        point = LaunchPoint.of(binding) or return nil
        name = player_name(name)
        waits = later_line(:resume, name || :last, point, default: :auto, label: "resume#{" #{name.inspect}" if name}") { resume(name, fade: fade) }
        return waits || nil unless waits.nil?
        session_command(name, label: "resume #{name.inspect}", kind: :resume) { |session, time|
          arr = session.arrangement
          name ||= session.stopped.keys.last
          # (its synth plays on for the keys: its clip comes back)
          next arr.play(name, :on, at: point, fade: fade) if name.is_a?(Symbol) && arr.resting?(name) && arr.clip_of(name)
          resume = -> { session.resume(name, at: point, fade: fade, start_time: point.given? ? nil : time) }
          (name.is_a?(Symbol) ? arr.wake_kept(name, &resume) : resume.call).tap { |resumed|
            if resumed.nil? && !(name && session.failed_player(name)) # (#resume said why)
              what = name ? "#{name.inspect} (not stopped, or already playing)" : '(nothing has been stopped)'
              warn "No background player to resume #{what}"
            end
          }
        }
      end

      # Returns a Hash from name to description of stopped background
      # players that can be resumed (see #resume).
      def stopped
        Session.current.stopped
      end

      # Discards stopped background players so they can't be resumed (all of
      # them if no names are given); undoable (see #undo).  Returns the
      # journal entry (an Array for several, empty if nothing was stopped),
      # like #stop.
      def forget(*names)
        names = names.map { |n| player_name(n) }
        session_command(names, label: "forget #{names.map(&:inspect).join(', ')}".strip, kind: :forget, all: true) { |session, time|
          session.forget(*names, time: time)
        }
      end

      # Shows the background mix (see #bg) live until you press Ctrl-C,
      # then returns to the prompt while playback continues: a band of the
      # terminal UI under the console (UI.layouts :vis, master meters with
      # true peak and short-term loudness beside a big scope; :vis_spectrum
      # with +spectrum+, a spectrum over log frequency with note names),
      # each buffer drawn when it reaches the speakers (the output's
      # latency).  With a tiled screen or band already up, its scope (or
      # spectrum) pane shows the mix instead.  Also available as #vis.
      #
      # +:graphical+ plots inline images (iTerm2, kitty, sixel) of each
      # buffer instead (a PlotOutput, without meters).
      #
      # +:stop+ is an optional callable checked about every 50 ms; the view
      # ends when it returns true (e.g. when a script's #wait has returned,
      # so `--plot` doesn't keep a finished script running).
      #
      # +:header+ is the title line above an inline-image plot (#play shows
      # what it plays there).
      #
      # Returns a Hash with the number of frames drawn and the frame rate.
      #
      # (play-ui-1: the band replaced the old text meters,
      # MB::Sound::Meter.linear_meters, which drew cursor-up rows of bars
      # above the plot and raised in terminals under 22 columns.)
      def visualize(graphical: false, spectrum: false, stop: nil, header: nil)
        return nil if Session.context&.replaying? # (nobody watches, and it would hold up the replay)

        session = Session.default
        unless session.running?
          warn 'Nothing is playing in the background; start something with bg first'
          return nil
        end

        # With the terminal UI up, its scope (or spectrum) pane shows the mix
        if (screen = UI.screen)
          return visualize_in_ui(screen, spectrum: spectrum, stop: stop)
        end
        return visualize_images(session, spectrum: spectrum, stop: stop, header: header) if graphical

        visualize_band(session, spectrum: spectrum, stop: stop)
      end
      alias vis visualize

      # Waits until everything playing in the background (see #bg) has ended,
      # including master effects tails: nothing is playing or waiting to
      # start, and the mix has been quiet for QuietRun::QUIET_SECONDS
      # (after at most Session::MAX_TAIL_SECONDS of tail).  Returns true, or
      # false if +:timeout+ seconds pass first.  Returns right away if the
      # background session isn't running.
      #
      # Use it at the end of scripts so they don't exit (and cut off reverb
      # tails) while the song is still ringing:
      #
      #     my_song
      #     wait
      def wait(timeout: nil)
        raise 'Cannot wait inside a scheduled block (it would block the scheduler)' if Session.context&.batch
        # (a take's line runs on the thread that renders: it would wait for
        # itself; each change lands where it did live, after the wait)
        return true if Session.context&.replaying?

        session = Session.current
        return true unless session.playing_on? # (a reconnect waits too: Session#playing_on?)

        rate = session.output.sample_rate
        window = (QuietRun::QUIET_SECONDS * rate).round
        max_tail = (Session::MAX_TAIL_SECONDS * rate).round
        # (frame-exact, session-2: the quiet stretch counts from the frame
        # the last sound ended, or its tail's last loud sample, not from
        # whole buffers)
        quiet = nil
        tail_from = nil
        done = false
        tap = session.add_tap { |mix|
          n = mix[0]&.length || 0
          f0 = session.frame - n
          # (a form playing on through a silent stretch keeps the song going:
          # its timeline moves on to the next section; Form::Playback#keeps_time?)
          if session.idle? && !session.schedule_due? && !session.form_keeps_time?
            unless quiet
              tail_from = MB::M.clamp(session.sound_end_frame, f0, session.frame)
              quiet = QuietRun.new(window, from: tail_from)
            end
            quiet.track_all(mix, f0)
            done = true if session.frame >= quiet.ends_at || session.frame - tail_from >= max_tail
          else
            quiet = nil
          end
        }

        deadline = timeout && MB::U.clock_now + timeout
        until done
          return false if deadline && MB::U.clock_now > deadline
          return true unless session.playing_on?
          Internal.wait_audio(session, 0.05)
        end

        true
      ensure
        session&.remove_tap(tap) if tap
      end

      # Returns a Hash from background player name (see #bg) to a
      # description of what it is playing.
      def players
        Session.current.players
      end

      # Renders +sounds+ (GraphNodes, Arrays of GraphNodes, or filenames) to
      # an audio file as fast as possible.  All sounds start together at the
      # beginning of a fresh timeline, at the current tempo unless +:bpm+ is
      # given.  Rendering stops after +:bars+ (counted on the timeline, so
      # tempo changes during the render are followed) or +:seconds+, or when
      # every sound has ended and no scheduled block is still to come.
      # Returns the number of seconds rendered.
      #
      # Unlike a live session, whose timeline pauses while nothing plays, a
      # render keeps time while it waits for scheduled blocks, rendering
      # silence until they start something: `render('x.flac', bars: 3) {
      # at_bar(2) { bg :a, a } }` is a bar of silence, then +a+ from bar 2's
      # exact frame.  Blocks that count are one-shot blocks (#at_bar,
      # #after) and, with +:bars+ (before the end bar) or +:seconds+,
      # repeating ones (#every); without either, a render waiting on a block
      # stops at MAX_RENDER_SECONDS like sounds that never end.  Once
      # nothing is scheduled, the render ends when every sound has ended
      # (what the last block started plays out; it is never cut at the
      # block's time), without padding silence to the end bar.
      #
      # A +:bars+ render has no time limit of its own: it ends at its end
      # bar (plus the tail, below), or earlier when its sounds end as above,
      # however long that takes (a song form that loops back renders until
      # it gets there).  Only renders without +:bars+ or +:seconds+ stop at
      # MAX_RENDER_SECONDS (ten minutes, with a warning) if their sounds
      # never end.  +:max_seconds+ caps any render explicitly, tail
      # included, without a warning (for renders without a length it
      # replaces MAX_RENDER_SECONDS).
      #
      # If a block is given, it runs first with the rendering session as the
      # current session, so #bg, #at_bar, #every, #bpm, etc. inside it
      # arrange a song on the file's timeline (see ScheduleMethods).
      #
      #     render 'song.flac', bars: 32 do
      #       bg :pad, pad_graph
      #       at_bar(9) { bg :drums, drum_graph }
      #       at_bar(25) { outro }
      #     end
      #
      # If master effects are set inside the block (see #master), up to ten
      # seconds of their tail are added after the last sound stops, until a
      # second of silence (within the +:bars+ or +:seconds+ limit, if given).
      # With +tail: true+, the tail is also added after the +:bars+ or
      # +:seconds+ limit: any sounds still playing stop there, and the
      # master effects ring out, e.g. `render('song.flac', bars: 16, tail:
      # true) { my_song }`.
      #
      # Build fresh graphs to render, rather than rendering graphs that are
      # playing in the background, because graphs keep their playback state.
      #
      # Instead of a filename, +filename+ may be an output object (anything
      # with #write, #sample_rate, and #close, e.g. an FFMPEGOutput with
      # realtime: true streaming to a URL); it is closed when the render
      # finishes.
      #
      # With +:loudness+ (a number of LUFS or a Loudness::TARGETS name like
      # :spotify or :ebu_r128; see Loudness.target), the finished file is
      # normalized in a second pass: measured per ITU-R BS.1770 and
      # rewritten with the gain that reaches the target (see
      # Loudness.normalize_file; gain only, no limiter).  +:peak+ says what
      # to do when that gain would put the true peak above the target's
      # ceiling: :warn (default) keeps the loudness and warns, :reduce lowers
      # the gain to the ceiling (missing the loudness target, with a
      # warning).  Needs a filename (not an output object).  The master
      # gain still applies while rendering, so it doesn't change the result
      # (except for clipping in integer formats, which the second pass
      # can't undo: leave headroom, as the default -10 dB master gain does).
      # Any file render warns if its mix went over full scale (RenderPeak),
      # with the +gain:+ that would leave headroom.
      #
      # With +:stems+ (a directory), each player (track) is also written to
      # its own file there, "<name>.<ext>" (+:stem_format+, else the
      # extension of +filename+, e.g. 'mp3'): its part of the mix as it
      # enters the master chain, times the master gain, from the first frame
      # and padded to the length of the render, so stems line up sample for
      # sample.  Without master effects they sum to the mix; with them, to
      # the mix before the chain (see Session::Stems).  +:stem_gain+ scales
      # every stem (headroom: before a master limiter a part may peak above
      # full scale, which integer formats clip; the render warns).
      # A track that sends or plays into buses (see BusMethods) carries its
      # own share of each bus in its stem (its own copy of every bus it
      # reaches, fed only by it), so stems still sum to the mix before the
      # master chain; +:bus_stems+ (true) also writes each bus's output as
      # "<bus>.<ext>".  +:loudness+ normalizes only the mix file.
      #
      # Render windows: +:from+ starts the file where a section, label, or
      # marker of the song (a Symbol: `from: :drop`) or a bar (a number
      # from 1, through the meter map) starts, and +:bars+ then counts from
      # there; +:to+ (instead of +:bars+/+:seconds+) ends it where another
      # one starts (`from: :drop, to: :breakdown`; also without +:from+).
      # By default the song plays from its start up to +:from+ without
      # being written (a pre-roll in whole buffers, the same buffers as a
      # render from the start), so the file is exactly the song's own
      # samples from the frame where +:from+ lands (tails from before, held
      # notes, the form's picks and seeds, take-like exactness at any
      # buffer size the whole render has); stems start there too.
      # +preroll: false+ seeks there instead (Session#seek, as `seek :drop`
      # in the console): faster for a section late in a long song, with
      # fresh state: no tails from before, parts over by then left out, and
      # one still playing there from its beginning.  See RenderWindow.
      #
      #     render 'drop.flac', from: :drop, bars: 8 { my_song }
      #     render 'drop.flac', from: :drop, to: :breakdown, preroll: false { my_song }
      #
      # +report: :tracks+ prints a mix report when the render is done (see
      # MixReport; MixReport.last keeps it): integrated loudness, short-term
      # maximum, true peak, and PLR (true peak minus integrated loudness) of every track (its stem, also
      # without +:stems+) and of the mix, and with a song form the
      # integrated loudness of each track and the mix per section pass.
      # Measured before +:loudness+ normalization.
      #
      # +bar_stats: true+ (or a Hash of BarStats.analyze options) records the
      # render's own beat grid (every beat on the frame the timeline crossed
      # it, through tempo changes and meters, sections from the song form)
      # and writes bar statistics beside the file when it's done
      # ("song.flac.bar_stats.rb"; BarStats.load reads it; with +:stems+,
      # each stem's too).  See BarStats.
      #
      #     render 'song.flac', bars: 64, bar_stats: true { my_song }
      #
      # +ring: :first+ makes every sum built for the render (in the block,
      # scheduled blocks, and track patches; `a + b`) end with its first
      # input to end, the old default; sums ring until every input ends
      # otherwise (see GraphNode#ring for one sum).
      #
      # +:exact_lanes+ (true) makes the render the same at any buffer size
      # where Synths free lanes for new notes (see Synth#exact_lanes?; costs
      # CPU at buffer sizes other than 800).
      #
      #     render('song.flac', bars: 32, stems: 'song_stems') { my_song }
      #
      # Example (bin/sound.rb):
      #     bass = seq(C2, C2, rest, C3).n16.loop
      #     render '/tmp/bass.flac', bass.tone.saw.at(1) * bass.env * 0.5, bars: 4
      #     render '/tmp/bass_spotify.flac', bass.tone.saw.at(1) * bass.env, bars: 4, loudness: :spotify
      #
      # Mastering presets (see #master and Mastering): a render whose
      # block sets one (`master :club`), or given +master:+ (a preset name,
      # or a Mastering::Preset; it replaces the presets #master calls in the
      # block give and is added after their plain blocks; false drops
      # them), reaches the preset's loudness target exactly: the block runs
      # twice, the first pass measures, and the second renders with the
      # trim that reaches the target (see Mastering::Targeting;
      # Mastering::Targeting.last keeps the result, and a line is printed).
      # +:loudness+ then overrides the preset's target instead of
      # normalizing the file afterwards, and `loudness: false` renders once
      # with the presets' own drive.  Without +master:+ (nil, the default)
      # there is no preset, but the master gain (-10 dB by default; +gain:+,
      # #master_gain) still applies: levels, reports, and the over-full-scale
      # warning are after it.  The block must build its graphs (a
      # graph built outside it would play on from where the first pass
      # left it, which raises).
      #
      #     render 'song.flac', bars: 64 { master :club; my_song }
      #     render 'song_streaming.flac', bars: 64, master: :streaming { my_song }
      #
      # A render is a fresh song: it starts in C major, as at +bpm:+ or the
      # session tempo, whatever the session key; +key:+ sets the key it
      # starts in, spelled as the console's `key` takes it (`key: :d`,
      # `key: [:d, :dorian]`, `key: :dorian`; nil for C major), so clips
      # written in another key move into it (Sequence::Keyed; seq-key-2,
      # the maintainer: "it should be possible to set the key in some
      # other way on a rendered song").
      #
      #     render 'riff_in_d.flac', seq(F3, A3, C4, key: :f).n8.loop.tone.saw.at(0.5), bars: 2, key: :d
      #
      # Returns the seconds rendered (a Float); at the console it also prints
      # `rendered 4.0 s to x.flac` (ux-fix-1 item 20: Pry showed a bare
      # number).
      def render(filename, *sounds, loudness: nil, peak: :warn, master: nil, bar_stats: false, **kwargs, &block)
        if bar_stats
          raise ArgumentError, 'bar_stats: measures a sound file; render to a file name' unless filename.is_a?(String)
          raise ArgumentError, "bar_stats: is true or a Hash of BarStats.analyze options (got #{bar_stats.inspect})" unless bar_stats == true || bar_stats.is_a?(Hash)
          kwargs[:grid_out] = grid_out = {}
        end
        seconds = render_targeted(filename, *sounds, loudness: loudness, peak: peak, master: master, **kwargs, &block)
        if grid_out && grid_out[:grid] && File.file?(filename)
          options = bar_stats == true ? {} : bar_stats
          options = { stems: kwargs[:stems] }.merge(options) if kwargs[:stems]
          BarStats.analyze(filename, grid: grid_out[:grid], save: true, **options)
          puts "bar statistics in #{BarStats::Sidecar.path(filename)}" if MB::Sound.live?
        end
        if MB::Sound.live? && filename.is_a?(String) && seconds.is_a?(Numeric)
          puts "rendered #{MB::M.sigfigs(seconds.to_f, 4)} s to #{filename}"
        end
        seconds
      end

      private def render_targeted(filename, *sounds, loudness: nil, peak: :warn, master: nil, **kwargs, &block)
        override = master == :none ? false : master
        override = Mastering.from_preset(override) if override
        targeting = loudness != false
        loudness = nil if loudness == false

        if block.nil?
          if override && targeting
            raise ArgumentError, 'A render with master: runs twice to reach the loudness target; give it a block that builds the sounds (render(file, master: :club) { bg ... }), or pass loudness: false'
          end
          seconds = render_session(filename, *sounds, mastering: { override: override }, **kwargs)
          normalize_render(filename, loudness, peak) if loudness
          return seconds
        end

        rng = Internal.root_rng.dup
        seed = Internal.root_seed
        capture = targeting ? Mastering::Targeting::Capture.new : nil
        # Both passes show render progress: label them (ux-fix-2; the line
        # seemed to restart for no reason)
        first = { override: override, capture: capture, defer_report: true, pass: (override && targeting ? 'pass 1/2, measuring' : nil) }
        seconds = render_session(filename, *sounds, mastering: first, **kwargs, &block)
        return seconds if first[:interrupted]

        if capture.nil? || capture.targeted.empty?
          warn first[:peak_warning] if first[:peak_warning]
          normalize_render(filename, loudness, peak) if loudness
          if kwargs[:report] && MixReport.last
            MixReport.last.codec_peaks = Mastering.codec_peaks(filename) if filename.is_a?(String)
            puts MixReport.last
          end
          return seconds
        end

        session = first[:session]
        post = session.master_gain_post? ? session.master_gain : 1.0
        result = Mastering::Targeting.solve(session, capture, origin: first[:origin], target: loudness && Loudness.target(loudness), post_gain: post)
        Mastering::Targeting.last = result

        Internal.restore_rng(rng.dup, seed)
        second = { override: override, trim: result.trims || result.trim.to_f, tilt: result.tilt, check: capture, defer_report: true, pass: 'pass 2/2, mastered' }
        # The second pass replays the first exactly: what the song's blocks
        # print (scheduled-command logs) was printed by the first already
        seconds = Internal.without_stdout {
          render_session(filename, *sounds, mastering: second, **kwargs.merge(overwrite: true), &block)
        }
        # Decoded peaks for streaming masters and reports (see Mastering::CodecPeaks)
        if filename.is_a?(String) && (kwargs[:report] || result.preset == :streaming)
          result = result.with(codec_peaks: Mastering.codec_peaks(filename))
        end
        Mastering::Targeting.last = result
        if kwargs[:report] && MixReport.last
          MixReport.last.mastering = result
          MixReport.last.codec_peaks = result.codec_peaks
          puts MixReport.last
        else
          puts result
        end
        seconds
      end

      private

      # The frame count and rate returned by #visualize.
      # #visualize while the terminal UI is up: the screen's scope pane
      # (:spectrum with +spectrum+) shows the mix, put in if the layout has
      # none (UI::Tiles#plot_pane, UI::Band#plot_pane), so nothing draws
      # over the screen.  With +stop+ (a playback waiting to end), waits
      # for it (or Ctrl-C), then takes a pane it put in out again; without
      # (the console's `vis`), returns at once, leaving the pane.
      def visualize_in_ui(screen, spectrum:, stop:)
        kind = spectrum ? :spectrum : :scope
        restore = screen.plot_pane(kind)
        session = Session.existing if stop # (what `play` plays on CUE is drawn too)
        session&.plot_aside = true
        if stop.nil?
          restore = nil
          puts "\e[2mvis: the #{kind} pane shows the mix#{screen.is_a?(UI::Tiles) ? " (ui.close :#{kind} takes it out)" : ''}\e[0m"
          return { pane: kind }
        end
        sleep 0.05 until stop.call
        { pane: kind }
      rescue Interrupt
        { pane: kind }
      ensure
        session&.plot_aside = false
        restore&.call
      end

      # #visualize on a band of the terminal UI (UI.layouts :vis or
      # :vis_spectrum) under the console, until +stop+ (or Ctrl-C).
      def visualize_band(session, spectrum:, stop:)
        io = $stdout
        size = io.respond_to?(:winsize) && io.tty? ? nil : [MB::U.height, MB::U.width]
        band = UI::Band.new(layout: UI.layouts.fetch(spectrum ? :vis_spectrum : :vis), session: session, io: io, size: size)
        puts "\e[2mvis: the mix (Ctrl-C returns)\e[0m" if stop.nil?
        UI.warm_up
        start = MB::U.clock_now
        session.plot_aside = !stop.nil?
        band.start
        if stop
          sleep 0.05 until stop.call
        else
          sleep 0.05 while session.playing_on?
        end
        visualize_result(start, band.stats[:frames])
      rescue Interrupt
        visualize_result(start, band&.stats&.[](:frames))
      ensure
        session.plot_aside = false
        band&.stop
      end

      # #visualize with inline images: each buffer when it reaches the
      # speakers (the tap runs right after a buffer is written, so it plays
      # after the output's latency, DeviceOutput#latency) through a
      # PlotOutput's image plotter.
      def visualize_images(session, spectrum:, stop:, header:)
        output = session.output
        due = []
        due_lock = Mutex.new
        tap = session.add_tap(heard: true) { |mix|
          delay = output.respond_to?(:latency) ? output.latency : 0
          due_lock.synchronize {
            due << [MB::U.clock_now + delay, mix.map(&:dup)] # (the render thread reuses its mix)
            due.shift while due.length > 1000
          }
        }

        header = "\e[H\e[J#{header || "\e[36mVisualizing the background mix\e[0m\n"}\n"
        $stdout.write header
        session.plot_aside = !stop.nil?
        plot_output = PlotOutput.new(session.output, plot: plotter(graphical: true), graphical: true, spectrum: spectrum,
                                     header_lines: header.lines.count, window_size: 1 << 20) # (the whole buffer, whatever its size)

        frames = 0
        start = MB::U.clock_now
        shown = nil
        latest = nil
        next_check = start
        loop do
          now = MB::U.clock_now
          if stop && now >= next_check
            break if stop.call
            next_check = now + 0.05
          end
          due_lock.synchronize { latest = due.shift[1] while due.first && due.first[0] <= now }
          data = latest
          if data.nil? || data.equal?(shown)
            sleep 0.001
            next
          end
          shown = data
          plot_output.plot(data)
          frames += 1
        end
        visualize_result(start, frames)
      rescue Interrupt
        visualize_result(start, frames)
      ensure
        session.plot_aside = false
        session.remove_tap(tap) if tap
      end

      def visualize_result(start, frames)
        elapsed = MB::U.clock_now - start if start
        { frames: frames || 0, fps: elapsed && elapsed > 0 ? ((frames || 0) / elapsed).round(1) : 0 }
      end

      # Normalizes a rendered file to +loudness+ (gain only; see #render).
      def normalize_render(filename, loudness, peak)
        raise ArgumentError, 'render(loudness:) needs a filename to normalize (not an output object)' unless filename.is_a?(String)
        Loudness.normalize_file(filename, Loudness.target(loudness), peak: peak)
      end

      # Renders without normalization (see #render).  +mastering+ (a Hash)
      # passes a render's mastering settings to its Session (+:override+,
      # +:trim+, +:tilt+, +:capture+ for the first pass, +:check+ for the second; see
      # Mastering::Targeting), gets back +:session+ and +:origin+ (the frame
      # where the file starts), and with +:defer_report+ leaves printing the
      # report to the caller.
      def render_session(filename, *sounds, bars: nil, seconds: nil, tail: false, bpm: nil, channels: 2, overwrite: false, buffer_size: 800, gain: nil, stems: nil, stem_format: nil, stem_gain: 1.0, bus_stems: false, max_seconds: nil, exact_lanes: false, from: nil, to: nil, preroll: true, ring: nil, report: nil, mastering: {}, grid_out: nil, midi_export: nil, key: nil, &block)
        raise ArgumentError, 'Pass one or more sounds or a block to render' if sounds.empty? && block.nil?
        raise ArgumentError, "max_seconds: must be positive (got #{max_seconds.inspect})" if max_seconds && max_seconds <= 0
        raise ArgumentError, 'Pass bars: or seconds:, not both' if bars && seconds
        raise ArgumentError, 'Pass to: or bars:/seconds:, not both' if to && (bars || seconds)
        raise ArgumentError, "preroll: is true or false (got #{preroll.inspect})" unless preroll == true || preroll == false

        gain = Decibels.gain_of(gain, 'gain', zero: true) unless gain.nil?
        stem_gain = Decibels.typed_gain(stem_gain, 'stem_gain')

        current = Sequence.current_transport
        transport = Sequence::Transport.new(bpm: bpm || current.bpm, bar_length: current.bar_length)
        # (a fresh song starts in C major unless key: says otherwise; seq-key-2)
        transport.reset_key(MusicalKey.of(key))
        output = filename.respond_to?(:write) ? filename : file_output(filename, channels: channels, overwrite: overwrite)
        # The last buffer waits, so the render can end inside it, on the
        # frame its sounds or tails ended (see #render_end)
        output = hold = RenderHold.new(output)
        # Files keep their peak, to warn if the mix went over full scale
        output = peak_meter = RenderPeak.new(output) unless filename.respond_to?(:write)
        # A pre-roll plays the song up to +from+ without writing it
        output = RenderWindow::Gate.new(output) if from
        session = Session.new(output: output, transport: transport, master_gain: gain || master_gain, master_gain_post: Session.current.master_gain_post?, channels: channels, buffer_size: buffer_size, realtime: false, raise_errors: true)
        session.exact_lanes = exact_lanes
        session.ring = ring
        session.mastering_override = mastering[:override]
        session.mastering_trim = mastering[:trim]
        session.mastering_tilt = mastering[:tilt]
        if (capture = mastering[:capture])
          session.mastering_capture = capture
          session.add_tap { |mix| capture.add_mix(session.frame - (mix[0]&.length || 0), mix) }
        elsif mastering[:check]
          session.mastering_capture = Mastering::Targeting::Capture.new(check: mastering[:check])
        end
        mastering[:session] = session
        mastering[:origin] = 0
        # The render's beat grid, for bar statistics (see BarStats::Grid::Recorder)
        recorder = grid_out && BarStats::Grid::Recorder.new(session)
        # A MIDI file of what the tracks play (see MidiMethods#save_midi)
        midi_export&.attach(session)
        # (a song that never sets master effects gets the override too)
        session.master(mastering[:override], on: :now) if mastering[:override]
        if stems
          stem_format ||= filename.is_a?(String) && !File.extname(filename).empty? ? File.extname(filename) : 'flac'
          session.stems = Session::Stems::Writer.new(stems, format: stem_format, channels: channels, sample_rate: output.sample_rate, overwrite: overwrite, gain: stem_gain, buses: bus_stems)
        end
        if report
          raise ArgumentError, "report: is :tracks (got #{report.inspect})" unless report == :tracks || report == true
          meter = MixReport::Meter.new(session, writer: session.stems)
          session.stems = meter
          session.add_tap { |mix| meter.mix_tap(mix, session.frame - mix[0].length) }
        end

        rate = output.sample_rate
        bars = Sequence::Duration.bars(bars, transport.bar_length, transport: transport, sample_rate: rate)
        seconds = Length.seconds(seconds, sample_rate: rate, transport: transport) if seconds
        # The end bar's position through the meter map (read every buffer,
        # so meter changes made while rendering count); see below for from:
        end_time = bars && -> { transport.bar_position(bars.to_r + 1) }
        # A bars: render has no time limit of its own (it ends at its end
        # bar plus the tail); the others stop at seconds: or
        # MAX_RENDER_SECONDS (maintainer decision 2026-10-13), and
        # max_seconds: caps any of them (replacing MAX_RENDER_SECONDS)
        max_frames =
          if seconds
            (seconds * rate).round
          elsif bars || max_seconds
            Float::INFINITY
          else
            (MAX_RENDER_SECONDS * rate).round
          end
        max_frames = MB::M.min(max_frames, (max_seconds * rate).round) if max_seconds

        sounds.each { |s|
          # (a tracker module's set plays its flow: Tracker::Set#play)
          s = mod_import(s) if Tracker.module_file?(s)
          next Session.with_context(session: session) { s.play } if s.is_a?(Tracker::Set)
          session.add(s, on: :now)
        }
        start_pos = transport.position # (see the rebase below)
        Session.with_context(session: session) { block.call } if block

        label = filename.is_a?(String) ? File.basename(filename) : 'output'
        label = "#{label} (#{mastering[:pass]})" if mastering[:pass]
        progress = RenderProgress.new(session, label: label)
        interrupted = false

        # A render window (see RenderWindow): play up to +from+ without
        # writing it (or seek there), then count bars: from there, or end
        # where +to+ starts
        if from || to
          RenderWindow.check_target(session, from, 'from:') if from
          RenderWindow.check_target(session, to, 'to:') if to
        end
        skip = 0
        if from
          # Stems start at the window too (nothing before it is written)
          session.stems&.origin = Float::INFINITY
          if preroll
            limit = ((max_seconds || MAX_RENDER_SECONDS) * rate).round
            unless mastering[:check] # (once, not again in a targeted render's second pass)
              known = RenderWindow.position(session, from, 0)
              span = known ? "bars 1-#{transport.bar_at(known).ceil - 1}" : "the song up to #{from.inspect}"
              if known.nil? || transport.bar_at(known) - 1 > RenderProgress::LONG_PREROLL_BARS
                progress.notice("\e[2mrender: playing #{span} unheard first, so #{from.inspect} starts as it would in the song " \
                                "(preroll: false, or a song_script's --seek, starts there fresh and sooner)\e[0m")
              end
            end
            skip = RenderWindow.preroll(session, from, buffer_size: buffer_size, limit: limit, repeating: !!(bars || seconds || to), progress: progress)
            from_pos = RenderWindow.position(session, from, 0)
          else
            from_pos = RenderWindow.seek(session, from)
          end
          output.open!(skip)
          session.stems&.origin = session.frame + skip
          mastering[:origin] = session.frame + skip
          recorder.origin = mastering[:origin] if recorder
          midi_export&.origin = mastering[:origin]
          end_time = bars && -> { transport.bar_position(transport.bar_at(from_pos) + bars.to_r) }
        end
        if to
          after = (from_pos || 0) + Rational(1, 10**9)
          end_time = -> { RenderWindow.position(session, to, after) }
        end

        # Frames left to render: up to the end bar at the current tempo (so
        # tempo changes during the render count), or up to the time limit
        frames = 0
        frames_left = -> {
          left = max_frames - frames + skip
          if (end_pos = end_time&.call)
            to_go = end_pos - transport.position
            # (in Rationals: a Float rate made the product of an exact frame
            # count land just above it, e.g. 204.00000000000003, so ceil
            # rendered one frame past the end bar at some buffer sizes;
            # fuzz-fixes-1's Session fuzzer)
            left = MB::M.min(left, to_go <= 0 ? 0 : transport.frames_of(to_go, Rational(rate)).ceil)
          end
          left
        }

        # While nothing plays, the timeline keeps moving (rendering silence)
        # as long as a scheduled block is still to come: any block before the
        # end bar, or with seconds:, any block; without either, only one-shot
        # blocks (a lone `every` would never end), up to the time limit
        bounded = bars || seconds || to
        waiting = -> {
          session.schedule_due? ||
            session.schedule_waiting?(repeating: bounded ? true : false, before: end_time&.call)
        }
        session.advance_idle = true
        mix = nil
        # (fixes-20: a flow playing plus `go :x, on: :now` in the block
        # seeks the timeline ahead to the flow's section :x, past the end
        # bar, and the render wrote an empty file: a jump ahead before the
        # first frame, in the block or as the first buffer starts, moves
        # bars: with it, so they count from where the timeline landed)
        rebase = bars && !from && !to
        rebase_to = ->(pos) {
          origin = transport.bar_at(pos)
          end_time = -> { transport.bar_position(origin + bars.to_r) }
          rebase = false
        }
        rebase_to.(transport.position) if rebase && transport.position > start_pos
        begin
          until frames_left.call <= 0 || (session.idle? && !waiting.call) || midi_export&.done?
            # The end bar's frame is found in the span holding it (see
            # Session#process_buffer's until_pos:): the estimate at this
            # buffer's tempo only bounds the buffer
            end_pos = end_time&.call
            count = end_pos ? MB::M.min(buffer_size, max_frames - frames + skip) : MB::M.min(buffer_size, frames_left.call)
            mix = session.process_buffer(count, until_pos: end_pos)
            count = mix.empty? ? 0 : mix[0].length if end_pos
            rebase_to.(transport.position) if rebase && frames == 0 && count == 0 && transport.position > start_pos
            frames += count - skip
            skip = 0
            progress.update(:render, frames: frames)
          end
        rescue Interrupt
          # Ctrl-C: keep what was written (a valid, shorter file)
          interrupted = true
        end
        progress.clear
        # Tails ring out on a paused timeline, as before
        session.advance_idle = false

        if midi_export&.done?
          # (a MIDI file of a looping flow ends where it first jumped back)
        elsif interrupted
          mastering[:interrupted] = true
          where = filename.is_a?(String) ? "#{filename} keeps" : 'the output got'
          warn "render stopped at #{progress.clock(frames.to_f / rate)} (Ctrl-C): #{where} the #{(frames.to_f / rate).round(1)} seconds rendered so far"
        elsif frames_left.call > 0
          # Every sound ended: the render ends on the frame the last one did
          # (or where the tails after it went quiet), not at the end of the
          # buffer holding it (session-2)
          # (or the time of a scheduled block or the frame of a queued
          # change it kept time for)
          ended = [session.sound_end_frame, session.schedule_ran_frame || 0, session.change_landed_frame].max
          # (the tail stops at the end bar's frame as if the timeline had
          # kept moving through the tempo's cells, not as estimated at the
          # tempo where the render stopped: fixes-16)
          left = max_frames - frames + skip
          if (end_pos = end_time&.call)
            left = MB::M.min(left, session.frames_to_position(end_pos))
          end
          frames += render_end(session, hold, mix, ended, left, buffer_size)
        elsif tail && (bars || seconds || to) && !interrupted
          # The song reached its end; stop anything still playing (and the
          # flow: no section begins in the tail, whose timeline doesn't move)
          # and let the master effects ring out
          session.arrangement.playback&.stop
          session.remove(fade: 0)
          # (up to Session::MAX_TAIL_SECONDS, or what max_seconds: leaves)
          frames += render_end(session, hold, nil, session.frame, max_seconds ? (max_seconds * rate).round - frames : Float::INFINITY, buffer_size)
        end

        if !interrupted && bars.nil? && seconds.nil? && to.nil? && max_seconds.nil? && !midi_export&.done? && (!session.idle? || session.schedule_waiting?(repeating: false))
          hint = GraphNode::RingHint.message(sounds.select { |s| s.respond_to?(:sample) || s.is_a?(GraphNode::Channels) })
          warn "Stopped rendering #{filename} after #{MAX_RENDER_SECONDS} seconds; pass bars: or seconds: for sounds that never end (or blocks scheduled later)#{"\n#{hint}" if hint}"
        end

        if peak_meter && (message = peak_meter.warning(filename, session.master_gain))
          # A targeted render's first pass isn't the file it writes: its
          # warning waits until #render knows whether a second pass follows
          if mastering[:capture]
            mastering[:peak_warning] = message
          else
            warn message
          end
        end

        if meter
          meter.finish(session.frame - (hold.trimmed || 0))
          MixReport.last = meter.report
          MixReport.last.master_gain_db = 20 * Math.log10(session.master_gain) if session.master_gain > 0
          puts MixReport.last unless mastering[:defer_report]
        end

        # (each was said at its bar; the file is whole, but not the song as written)
        unless session.failed_lines.empty?
          n = session.failed_lines.length
          MB::Sound.live_error(Session::LaterLines::Failed.new("#{n} line#{'s' unless n == 1} of the song failed: #{session.failed_lines.join('; ')}"))
        end

        grid_out[:grid] = recorder.grid(frames) if recorder && !interrupted
        midi_export&.finish(session.frame - (hold.trimmed || 0)) unless interrupted

        frames.to_f / rate

      rescue StandardError
        failed = true
        raise
      ensure
        begin
          session&.stems&.close(session.frame - (hold&.trimmed || 0))
        ensure
          # (a mix whose ffmpeg quit was closed by the error being raised)
          hold&.flush unless failed && hold.respond_to?(:closed?) && hold.closed?
          session&.close
        end
        # An error before the first frame (a --from the song lacks, a patch
        # that raises) leaves no empty file behind (ux-fix-2), but a file
        # the render didn't open (FileExists without overwrite: +output+
        # is nil) stays (kit-live-1: a refused render deleted the existing
        # file it refused to replace)
        if failed && output && filename.is_a?(String) && (frames.nil? || frames == 0)
          output.close if session.nil? && output.respond_to?(:close)
          File.delete(filename) if File.file?(filename)
        end
      end

      # Replaces the background session's output (see Session.use_output),
      # and points live MIDI sources opened by #midi at the new output's
      # clock (see MIDI::LiveSource#output=).  With a +label+ (the command,
      # "latency :low"), prints one line naming what the closed session
      # held (Session.dropped), if anything, then +hint+.
      def switch_output(output, chosen: true, label: nil, hint: nil)
        begin
          Session.use_output(output, chosen: chosen, hint: hint)
        rescue StandardError
          output.close if output.respond_to?(:close) && !(output.respond_to?(:closed?) && output.closed?) # (refused: nothing took it)
          raise
        end
        retarget_live_midi if respond_to?(:retarget_live_midi, true)
        dropped = Session.dropped
        return if label.nil? || dropped.empty?

        # (arm-low-1: the dropped set went silently before; since
        # ux-friction-10 the output changes in place, and this line comes
        # only when it couldn't, saying why)
        why = Session.swap_refusal ? " (the output couldn't change in place: #{Session.swap_refusal})" : ''
        warn "#{label} started a new session#{why} without the set: #{Session::SetClear.join_parts(dropped)} dropped#{"; #{hint}" if hint}"
      end

      # Gives +session+ (whose output hasn't opened) a :low device output,
      # saying so unless +quiet+ (", keeping the set" when +kept+; see
      # #live_midi_latency).  Returns true if it took it.
      def give_low_output(session, quiet, kept: true)
        low = MB::Sound.output(output_type: :device, channels: 2, shared: false, profile: :low)
        unless session.give_output(low)
          low.close
          return false
        end
        retarget_live_midi if respond_to?(:retarget_live_midi, true)
        warn "Live MIDI: using the :low latency profile#{', keeping the set' if kept} (-L, AUDIO_PROFILE, or `latency` choose another)" unless quiet
        true
      end

      # The one line #live_midi_latency prints when it leaves the output
      # +out+ (nil if not opened yet) alone because it can't change in
      # place (+reason+, Session#output_swap_refusal) while the session
      # holds +held+ (Session#held_parts), or (+held+ empty) because the
      # line runs pinned to the session (a pane key's line or a scheduled
      # block): the latency now and the order that gets :low.
      def kept_latency_note(out, held, reason: nil)
        profile = out.respond_to?(:profile) ? out.profile : :default # (a new DeviceOutput's without AUDIO_PROFILE, which skips the switch)
        typical = MIDI::LiveSource::TYPICAL_LATENCY
        now = typical[profile] ? " (about #{(typical[profile] * 1000).round} ms from key to sound)" : ''
        low = typical[:low] ? "for about #{(typical[:low] * 1000).round} ms, " : ''
        if held.empty?
          return "Live MIDI: staying on the #{profile.inspect} latency#{now}, since a line run from a pane or a " \
            "scheduled block keeps its session; #{low}run `latency :low` at the console, or start with AUDIO_PROFILE=low"
        end

        # (ux-friction-11: the automatic switch changes the output in place
        # like `latency :low`, so this line comes only when it can't, e.g.
        # CUE on ports, whose output takes twice the channels)
        "Live MIDI: staying on the #{profile.inspect} latency#{now} while the session holds " \
          "the #{Session::SetClear.join_parts(held)}, since the output can't change in place (#{reason}); " \
          "#{low}start with AUDIO_PROFILE=low (`latency :low` would start a new session without the set)"
      end

      # Ends a render whose sounds ended at session frame +ended+ (see
      # #render): renders the tail of the master effects and buses after
      # it, if they are active (for up to +max_frames+ more, and
      # Session::MAX_TAIL_SECONDS past +ended+), until
      # the mix has been quiet for QuietRun::QUIET_SECONDS, ending on the
      # exact frame where that quiet stretch completes; then drops the
      # frames already rendered past the end from +hold+'s last buffer
      # (session-2, the maintainer's "Exact frame": the file is the same
      # length at any buffer size; before, the tail ran in whole buffers
      # and a render ended at the end of the buffer holding its end).
      # Returns the change in frames rendered (negative for a trim).
      def render_end(session, hold, last_mix, ended, max_frames, buffer_size)
        start = session.frame
        ended = MB::M.clamp(ended, start - hold.held_frames, start)
        finish = ended
        if session.master_active? || session.buses_awake?
          rate = session.output.sample_rate
          limit = MB::M.min(start + max_frames, ended + (Session::MAX_TAIL_SECONDS * rate).round)
          quiet = QuietRun.new((QuietRun::QUIET_SECONDS * rate).round, from: ended)
          quiet.track_all(last_mix, start - last_mix[0].length) if last_mix && !last_mix.empty? # (the frames since +ended+ already rendered)
          while true # (not loop do: see Session#render_player)
            finish = MB::M.min(quiet.ends_at, limit)
            break if session.frame >= finish

            count = MB::M.min(buffer_size, finish - session.frame)
            mix = session.process_buffer(count)
            break if mix.empty?
            quiet.track_all(mix, session.frame - mix[0].length)
          end
        end

        cut = session.frame - finish
        hold.trimmed = hold.trim(cut) if cut > 0
        session.frame - start - (hold.trimmed || 0)
      end

      # Runs a background playback command with the current session (see
      # Session.current) and the scheduled time, if any, as one undo step
      # labeled +label+ (see Session#command).  Inside a scheduled block
      # (see ScheduleMethods), the command is queued to take effect at the
      # block's time instead, and +result+ is returned.  With +knobs+, names
      # of a track's knobs in it mean those of the sound the line means
      # (Session::Sounds#meant).
      #
      # With a +kind+, returns the journal entry of the command's last
      # change of that kind (as it is now; see Session::Journal), or the
      # command's value if it made none.  With +all+, every entry of that
      # kind: one entry, or an Array for several.
      def session_command(result, label: nil, kind: nil, all: false, knobs: false, &command)
        context = Session.context
        session = Session.current
        run = knobs ? ->(time) { session.meant { command.call(session, time) } } : ->(time) { command.call(session, time) }
        time = context&.time

        if context&.batch
          context.batch << Arrangement::TrackKnobs.in_load(-> { run.(time) })
          result
        else
          value, changes = session.command(label) { run.(time) }
          return value if kind.nil? || value.nil?
          # (a turn says what it waits for only past Session::Knobs::SHOWN_WAIT)
          shown = kind == :turn ? ->(e) { session.turn_shown(e) } : ->(e) { e }
          if all
            entries = (changes || []).select { |c| c.kind == kind }.map { |c| session.move_shown(shown.(session.journal[c.seq])) }
            return value if entries.empty?
            return entries.length == 1 ? entries.first : entries
          end
          e = changes&.reverse&.find { |c| c.kind == kind }&.then { |c| session.journal[c.seq] }
          e ? session.move_shown(shown.(e)) : value
        end
      end

      # Has +line+ wait for launch point +point+ when that is a bar to come,
      # as the command +word+ on +subject+ (Session::LaterLines#later): the
      # command again without its point, which looks at what plays there.
      # +default+ is the command's own alignment (Session#launch_time).  Returns
      # its journal entry; nil for a line to run now: one without a bar to come,
      # or with +on:+ alone (unless +on+ is true); or false for a typo, said.
      def later_line(word, subject, point, default: nil, on: false, **options, &line)
        return nil if (point.at.nil? && point.offset.nil? && !(on && point.on)) || point.on == :clip # (the clips playing now)
        session = Session.current
        time = session.send(:launch_time, point, [], default: default)
        return nil if time.nil? || time <= session.now
        return false if subject.is_a?(Symbol) && !%i[all last].include?(subject) && !later_name?(word.to_s, subject)
        session.later(word, subject, time, **options, &line)
      end

      # A player name given to a command: a Symbol or Integer, or a journal
      # entry returned by another command.
      def player_name(name)
        name.is_a?(Session::Journal::Entry) ? name.subject : name
      end

      # The plot option of #play: false if +quiet+ or PLOT=0 (unless given),
      # else +plot+ (true by default).
      #
      # The live scope draws only to a terminal that animates (ux-fix-1: a
      # Braille scope per frame made 3 MB of log per 10 s through a pty
      # or `script`): not under TERM=dumb or NO_COLOR, or when $stdout
      # isn't a terminal (ColorPolicy.animate?).  PLOT=1 forces it, PLOT=0
      # turns it off.
      def plot_option(plot, quiet)
        return plot unless plot.nil?
        return false if quiet || ENV['PLOT'] == '0'
        return true if ENV['PLOT'] == '1'

        ColorPolicy.animate?($stdout)
      end

      # Waits until +ending+ (a PlaybackEnd) says the playback is over,
      # plotting the mix if +plot+ (see #visualize).  Returns true if the
      # sound ended, false if Ctrl-C interrupted it.  A render thread that
      # stopped or an output that stopped taking audio is warned about
      # (and counts as ended); players still playing after a form's tail
      # ran out are stopped.
      def wait_for_player(ending, plot:, graphical:, spectrum:, header:)
        session = Session.current
        if plot
          # (the scope's setup, frames, and stats run Ruby on this thread
          # while the sound plays: it hands the GVL to the render thread
          # whenever that wakes, as the painter does; the end of a play
          # held it 3-6 ms on :low's 11 ms queue, fixes-19)
          # (the scope's frames are not kept with the take: Take::Output)
          Internal.yielding_to_render(session) {
            Take::Output.quiet { visualize(graphical: graphical, spectrum: spectrum, stop: -> { ending.over? }, header: header) }
          }
        else
          Internal.wait_audio(session, 0.01) until ending.over?
        end
        return false unless ending.over?
        finish_playback(ending)
        true
      rescue Interrupt
        false
      end

      # What a PlaybackEnd that ended says: a warning for failures and
      # stalls, and leftovers stopped (see PlaybackEnd#leftovers).
      def finish_playback(ending)
        case ending.state
        when :failed, :stalled then warn "\e[33mPlayback ended: #{ending.reason}\e[0m"
        when :ended
          if ending.leftovers
            warn "\e[2m#{ending.reason}\e[0m"
            Take.line_within("stop :all, fade: 5.ms", from: 'play') { stop(:all, fade: STOP_FADE) }
          end
        end
        nil
      end

      # #play for a genre template: about a minute of its form
      # (Template#short of GENRE_PREVIEW_SECONDS), set up and played in the
      # current Session (see Genre::Template#play).  In the foreground,
      # waits until the form and its tails end; Ctrl-C stops everything (see
      # #panic).
      def play_genre(template, foreground:, quiet:, plot:, graphical:, spectrum:)
        t = template.seconds.to_f > GENRE_PREVIEW_SECONDS * 1.5 ? template.short(GENRE_PREVIEW_SECONDS) : template
        unless quiet || !foreground
          header = "\e[36mPlaying\e[0m genre #{t.name.inspect}: #{t.title} (#{t.seconds.to_f.round} s#{" of #{template.seconds.to_f.round}; `genre(#{t.name.inspect}).play` for all" unless t.equal?(template)})\n" \
            "\e[2mtracks, scenes, knobs, and master effects stay set up afterwards (`tracks`, `go :scene`)\e[0m\n" \
            "\e[33mPress Ctrl-C to stop\e[0m\n"
          $stderr.puts header
        end
        playback = t.play
        return playback unless foreground

        wait_for_player(PlaybackEnd.for_form(Session.current, playback), plot: plot_option(plot, quiet), graphical: graphical, spectrum: spectrum, header: header) or
          Take.line_within('panic', from: 'Ctrl-C') { panic }
        nil
      end

      # #play for a tracker module's set (Tracker::Set, from #mod_import):
      # the whole song once through, set up and played in the current
      # Session (see Tracker::Set#play).  In the foreground, waits until it
      # ends; Ctrl-C stops everything (see #panic).
      def play_tracker(set, foreground:, quiet:, plot:, graphical:, spectrum:)
        unless quiet || !foreground
          secs = set.seconds.round
          header = "\e[36mPlaying\e[0m #{set.song.format} #{set.name.inspect} (#{secs / 60}:#{format('%02d', secs % 60)}, #{set.tracks.length} tracks)\n" \
            "\e[2mtracks and scenes stay set up afterwards (`tracks`, `go :#{set.scenes.first}`)\e[0m\n" \
            "\e[33mPress Ctrl-C to stop\e[0m\n"
          $stderr.puts header
        end
        playback = set.play
        return playback unless foreground

        wait_for_player(PlaybackEnd.for_form(Session.current, playback), plot: plot_option(plot, quiet), graphical: graphical, spectrum: spectrum, header: header) or
          Take.line_within('panic', from: 'Ctrl-C') { panic }
        nil
      end

      # A description of +sound+ (see Playable.describe), for Session::Master.
      def playback_info(sound)
        Playable.describe(sound)
      end
    end
  end
end
