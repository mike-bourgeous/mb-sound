require 'fileutils'

module MB
  module Sound
    # Console methods for recording a performance (see
    # design/notes/arrangement.md, Recording): MIDI into tracks (a looper,
    # `rec 4`, and Capture MIDI, `capture :lead`) and the master bus to an
    # audio file (`rec_audio 'sets/take3.flac'`).  MIDI and audio have
    # their own commands (maintainer, 2026-10-12: "Audio and midi recording
    # should be separate commands"), so `rec` alone never means audio.
    # MB::Sound extends itself with this module.
    #
    # Example (bin/sound.rb):
    #     track(:lead, q: 1) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(1800) * v.amp_env } }
    #     arm :lead              # hear the keyboard through the lead's patch
    #     rec 4                  # the next 4 bars loop on :lead when they close
    #     capture :lead          # or: what you just played, from the next bar
    #     capture :lead, 2, quantize: 16      # the last 2 bars, on 16ths
    #     captures               # the clips recorded so far, by name
    #     rec_audio 'sets/take3.flac'   # the master bus, from now; alone: a timestamped file
    #     stop_rec_audio on: :bar
    #     wire :lead, midi.arp(:up, 16)       # a stream into :lead's patch, as if played live
    #     wire :lead, riff.stream.echo(1.n8, 3), on: :bar
    #     wires                  # => {lead: "riff.stream.echo(1.n8, 3)"}
    #     unwire :lead
    module RecordMethods
      # Arms tracks: `rec` and `capture` without names record into them,
      # and each track's synth plays the live MIDI input, beside its clip,
      # unless +monitor: false+.  +input:+ picks a
      # named MIDI input (see MidiMethods#midi; the default input
      # otherwise), or a MIDI stream played instead of live input
      # (`arm :lead, input: midi.arp(:up)`: the track is wired to it now;
      # see #wire).  Returns the :arm journal entries.  Also available as
      # #arm_track.
      def arm(*names, monitor: true, input: nil)
        # (a MIDI input's name where a track goes: the maintainer's `arm
        # :pad, 'mioXL Korg KRONOS'`, which said only `No track "mioXL Korg
        # KRONOS"`; his Linux test of M2/M3, note 14)
        if input.nil? && (port = names.flatten.find { |n| RecordMethods.input_name?(n) })
          tracks = names.flatten - [port]
          return MB::Sound.live_error(ArgumentError.new(
            "arm: #{port.inspect} names a MIDI input, not a track; the input goes in input: " \
            "(arm #{tracks.empty? ? ':track' : tracks.map(&:inspect).join(', ')}, input: #{port.inspect})"
          ))
        end
        input = Internal.midi_port_text(input, :in) or return nil if input.is_a?(Regexp)
        attach_session_midi(Session.current, input) unless Arrangement::Wire.stream?(input)
        # (the session current after opening live MIDI, which may have
        # switched outputs; arm-low-1)
        session = Session.current
        r = session.arrangement.arm(*names, monitor: monitor, input: input)
        keyboard_default_patch(session) if r # (rings out `keyboard/live`)
        keys_stay_note(session, names.flatten, input) if r
        r
      end
      alias arm_track arm

      # True if +name+ is a String naming a MIDI input (MIDI::Ports'
      # matching, as `input:` finds one) and no track (see #arm).
      def self.input_name?(name)
        return false unless name.is_a?(String) && !name.strip.empty?
        return false if Session.current.arrangement.tracks.key?(name.to_sym)
        MIDI::Ports.matching(MIDI::Ports.list(:in).reject(&:own), name).any?
      rescue StandardError
        false
      end

      # Wires a MIDI stream into track +name+'s instrument at the track's
      # launch point (+on:+, +in:+, +at:+, else its +q:+): the stream
      # plays through the track's patch exactly as live input does (the
      # track is armed on it), so `rec`
      # and `capture` record it and takes replay it.  Anything
      # MIDI::Stream.for takes: `midi.arp(:up)` (live input through an
      # arp), `riff.stream.echo(1.n8, 3)` (a clip as a live stream, its
      # echoes ringing past the loop), `midi_file('x.mid')`.  The track's
      # clip plays on beside it.  Clips go on tracks with #swap.  One undo
      # step.  Also available as #connect.
      #
      # With no track, the MIDI goes to the keyboard's input (the default
      # input, which the terminal keyboard plays into): the armed tracks
      # hear it, or the keyboard's default patch while nothing is armed
      # (see Session::DeviceWires).  A source as it is (`midi("name")`, or
      # its name) is connected to the existing MIDI input port (on JACK a
      # port connection; with RtMidi a second input); a stream made from
      # one (`midi("name").arp(:up)`) or a MIDI file is merged into the
      # input.  One wire per source; unwire takes it out.
      #
      #     wire :lead, midi.arp(:up, 16, octaves: 2)
      #     wire :keys, riff.stream.echo(1.n8, 3, pitch: 7.st), on: :bar
      #     wire midi('jack-keyboard')              # into the keyboard's input
      #     wire midi('jack-keyboard').arp(:up, 16) # arpeggiated
      #
      # A parameter path and a graph node make a live cable (live knobs
      # M1a): the node moves the parameter around its knob by +amount+,
      # the units picking the curve (`1.oct` in pitch, `3.db` in dB, plain
      # and Hz amounts linearly; +curve:+ overrides), from the next block,
      # broadcast to every voice.  Its amount is a parameter of its own
      # (:"lead/cutoff/lfo.amount").  An edit: COMPARE switches it off,
      # REVERT removes it, `update!` keeps it.  One undo step.  By its
      # ends (`lfo.at(400.hz..1600.hz)`, no amount), the knob turns to the
      # range's middle and the amount is half its span.  A second cable on
      # one knob is `lfo[1]`.  It goes with the sound it was wired on:
      # another instrument on the track drops it where it lands, as it does
      # the knobs' values, and `undo` brings both back; the same
      # instrument's line again keeps it.  A saved set keeps it
      # as this line.  A source that reads a track or bus
      # (`bus(:k).mono.abs`) is silent in a wire so far: the line says so,
      # and what to write in the track's code.
      #
      #     wire :"lead/cutoff", 0.3.hz.lfo, 1.oct
      #     wire :"lead/cutoff", 0.3.hz.lfo.at(400.hz..1600.hz)
      #     unwire :"lead/cutoff/lfo"
      #
      # A per-note source by name (:velocity, :keytrack, :aftertouch, :gate)
      # patches member to member (live knobs M4): each voice's own source
      # moves that voice's parameter, one map node per voice, landing in
      # the next block with a one-block fade and no re-plan there; it then
      # plays exactly as the same cable written in code
      # (`v.velocity.around(cutoff, 2.oct)`).
      #
      #     wire :"lead/cutoff", :velocity, 2.oct
      #     unwire :"lead/cutoff/velocity"
      #
      # So do the controllers of the track's own notes, live or in its clip:
      # :modwheel, :breath, :foot, :expression, :sustain, :bend, and any other
      # by number.
      #
      #     wire :"lead/filter/drive", :modwheel, 4
      #     wire :"lead/cutoff", cc(74), 3.oct
      #
      # A setting after the voices, a filter that all the notes go through,
      # takes them too: a per-note source gives the newest note's there.
      def wire(name = nil, stream = nil, amount = nil, monitor: true, curve: nil, at: nil, on: nil, in: nil)
        name = Session::Name.typed(name) # (a path typed as a String)
        # (a parameter's path is no track's name, whatever is wired there)
        path = name.is_a?(Symbol) && !stream.nil? && !Session.current.arrangement.tracks.key?(name) &&
          (Session::Name.path?(name) || ((parameter_source?(stream) || stream.respond_to?(:sample)) && Session.current.knob_called(name)))
        if path || name.is_a?(Symbol) && (stream.respond_to?(:sample) || stream.is_a?(Session::Container::PerVoice) || (stream.is_a?(Symbol) && Session::Name.path?(name))) && (Session::Name.path?(name) || !amount.nil?)
          point = LaunchPoint.of(binding) or return nil
          return session_command(nil, label: "wire #{name.inspect}", knobs: true) { |s, t|
            s.wire_param(name, stream, amount, curve: curve, start_time: s.wire_time(point, t))
          }
        end
        if stream.nil? && (target = keyboard_wire_target(name, 'wire'))
          return target == :refused ? nil : keyboard_wire(target)
        end
        Session.current.arrangement.wire(name, stream, monitor: monitor, at: at, on: on, in: binding.local_variable_get(:in))
      end
      alias connect wire

      # True for what moves a parameter and is no stream of notes: a source of a
      # voice's own (:velocity, :modwheel) or a controller (`cc(74)`).
      def parameter_source?(source)
        source.is_a?(MIDI::Param::CC) || (source.is_a?(Symbol) && !GraphNode::Knob::MemberCable.source(source).nil?)
      end
      private :parameter_source?

      # Stops the streams wired into tracks +names+ (every wired track if
      # none are named) at each track's launch point (+on:+, +in:+,
      # +at:+); the tracks are disarmed.  One undo step.  A source or
      # stream (`unwire midi("name")`, or the source's name) takes a wire
      # into the keyboard's input out (see #wire); bare `unwire` leaves
      # those.  A parameter's path takes all of its live cables off.
      #
      #     unwire :"lead/cutoff"
      def unwire(*names, at: nil, on: nil, in: nil)
        # (a live cable's path, :"lead/cutoff/lfo": see #wire)
        # (a cable's path typed as a String; other Strings name keyboard sources)
        names = names.map { |n| n.is_a?(String) && Session::Name.path?(n) && (Session.current.container?(Session::Name[n].owner) || Session.current.knob_called(n.to_sym) || Session.current.racks.group_members(n.to_sym)) ? n.to_sym : n }
        cables, names = Session.current.meant { names.partition { |n| Session.current.cable_path?(n) || (n.is_a?(Symbol) && !Session.current.arrangement.tracks.key?(n) && (Session::Name.path?(n) ? Session.current.knob_called(Session.current.control_name(n)) || Session.current.racks.group_members(n) : Session.current.cables_of(n))) } }
        unless cables.empty?
          point = LaunchPoint.of(binding) or return nil
          r = session_command(nil, label: "unwire #{cables.map(&:inspect).join(', ')}", knobs: true) { |s, t|
            time = s.wire_time(point, t)
            cables.map { |c| s.unwire_param(c, start_time: time) }
          }
          return r.is_a?(Array) && r.length == 1 ? r.first : r if names.empty? # (nil in a scheduled block: it runs later)
        end
        keyboard, tracks = names.partition { |n| !n.is_a?(Symbol) && !n.is_a?(Array) }
        unless keyboard.empty?
          r = keyboard_unwire(keyboard)
          return r if tracks.empty?
        end
        Session.current.arrangement.unwire(*tracks, at: at, on: on, in: binding.local_variable_get(:in))
      end

      # The wired tracks: a Hash from track name to the stream wired into
      # it, as Ruby (`live ...` for live streams); wires into the
      # keyboard's input follow, by source name (`"jack-keyboard" =>
      # "midi(\"jack-keyboard\") into the keyboard's input"`), then the live
      # cables of parameters, by the path that unwires each
      # (`:"lead/cutoff/lfo" => "lfo 1 oct"`).  Knobs that follow one another
      # are in `links`.
      def wires
        session = Session.current
        keyboard = Session::DeviceWires.for(session).entries
        cables = session.cables_to_come.to_h { |k, cb, muted| [Session::Name.join(k.name, cb.name).to_sym, "#{cb.name} #{cb.amount_text}#{', muted' if muted}"] }
        all = session.arrangement.wires.merge(keyboard.transform_values { |e| "#{e.text} into the keyboard's input" }, cables)
        puts 'nothing is wired; `links` lists the knobs that follow one another' if all.empty? && !session.links.empty?
        all
      end

      # Disarms tracks (every armed track if none are named) and stops
      # their monitors.  Also available as #unarm (desktop-notes-5, the
      # maintainer: "Alias unarm to disarm; generally want un- to be the
      # opposite action"; Help::Opposites), #disarm_track, and
      # #unarm_track.
      def disarm(*names)
        Session.current.arrangement.disarm(*names)
      end
      alias unarm disarm
      alias disarm_track disarm
      alias unarm_track disarm

      # The armed tracks (a Hash from name to MIDI input name).  Also
      # available as #armed_tracks.
      def armed
        Session.current.arrangement.armed
      end
      alias armed_tracks armed

      # Records MIDI: a loop of +length+ (bars, or a Duration such as
      # 4.bars) from the next launch point of each armed track (or the
      # tracks named after the length, or before it: `rec :lead, 4`), which
      # swaps into the track when it closes (see Arrangement#record for
      # +quantize:+, +humanize:+, +channel:+, +sustain:+, and +cc:+; the
      # loop follows the timeline's phase, or with +align: :launch+ starts
      # from what was played first).  +cc: true+ keeps the controllers
      # played (CCs, bend, pressure) as lanes in the clip, +cc: :split+ in a
      # clip of their own (`captures[:lead_1_cc]`).  Audio is #rec_audio.
      # Returns the journal entry.  Also available as #record.
      def rec(*args, at: nil, on: nil, in: nil, input: nil, quantize: nil, humanize: nil, channel: nil, sustain: true, align: :timeline, cc: false)
        point = LaunchPoint.of(binding) or return nil
        session = Session.current

        if args.empty? || args.any?(String)
          return MB::Sound.live_error(ArgumentError.new(
            "rec records MIDI and takes a length in bars (rec 4, rec 4.bars, rec :lead, 4); " \
            "for the master bus to an audio file use rec_audio#{args.empty? ? '' : " #{args.grep(String).first.inspect}"}"
          ))
        end

        length = args.find { |a| a.is_a?(Numeric) || a.is_a?(Sequence::Duration) }
        names = args - [length]
        unless length && names.all?(Symbol)
          return MB::Sound.live_error(ArgumentError.new("rec takes a length in bars (rec 4, rec 4.bars, rec :lead, 4) or an audio path (got #{args.inspect})"))
        end

        attach_recording_midi(session, input, names)
        session = Session.current # (opening live MIDI may switch outputs; see #arm)
        record_away_note(session, 'rec') if names.empty?
        session.arrangement.record(length, *names, at: point, input: input, quantize: quantize, humanize: humanize, channel: channel, sustain: sustain, align: align, cc: cc)
      end
      alias record rec

      # Records the master bus (after master gain) to an audio file, from
      # the launch point (now by default) until #stop_rec_audio: to +path+,
      # or without one a timestamped file in the take directory (Take#home,
      # `sets/` with +repo: true+, else the user data directory, as
      # Take#save chooses; during a lesson, the lesson's folder in the help
      # directory, see Help::LessonRunner#files_dir).  An existing file needs +overwrite: true+.
      #
      # A +length+ (a Duration or Length, after the path or alone; a plain
      # number points at MIDI's #rec) records that long and stops by itself (ux-friction-10: the
      # maintainer's `rec_audio :clip, 8.bars`); #stop_rec_audio still
      # stops it sooner.  For a Sample in memory to play, reverse, or put
      # on the keys, #capture_audio records the same way.
      #
      #     rec_audio 'take.flac'          # until stop_rec_audio
      #     rec_audio 'take.flac', 8.bars  # eight bars
      #     rec_audio 8.bars, on: :bar     # eight bars from the next bar, to a timestamped file
      #
      # Returns the journal entry.  Also available as #record_audio.
      def rec_audio(*args, at: nil, on: nil, in: nil, repo: false, overwrite: false)
        point = LaunchPoint.of(binding) or return nil
        # (either order; a typed length only: a plain number stays the
        # pointer to MIDI's rec, omnibus6's "audio has its own command")
        path = args.find { |a| a.is_a?(String) || a.is_a?(Pathname) }
        length = args.find { |a| a.is_a?(Sequence::Duration) || a.is_a?(Length) }
        rest = args.dup
        rest.delete_at(rest.index { |a| a.equal?(path) }) if path
        rest.delete_at(rest.index { |a| a.equal?(length) }) if length
        return MB::Sound.live_error(ArgumentError.new(RecordMethods.rec_audio_usage(args))) unless rest.empty?
        path = path&.to_s
        record_audio_file(Session.current, path, point, repo: repo, overwrite: overwrite, length: length)
      end
      alias record_audio rec_audio

      # #rec_audio's refusal of arguments +bad+ (ux-friction-10: the
      # maintainer's `rec_audio :clip, 8.bars` said "wrong number of
      # arguments (given 2, expected 0..1)"): what it takes, and the
      # commands for a playable Sample and for MIDI.
      def self.rec_audio_usage(bad)
        text = ->(v) { RubyValue.text(v) rescue v.inspect }
        sym = bad.find { |a| a.is_a?(Symbol) }
        num = bad.find { |a| a.is_a?(Numeric) }
        midi = if sym && num then "; MIDI into a clip on a track is rec #{sym.inspect}, #{text.(num)}"
               elsif sym then "; MIDI into a clip on a track is rec #{sym.inspect}, 8"
               elsif num then "; MIDI recording is rec #{text.(num)}"
               end
        bars = num ? "#{text.(num)}.bars" : '8.bars'
        "rec_audio records the master bus to a file: rec_audio 'take.flac', rec_audio 'take.flac', #{bars} (stops by itself), " \
          "or rec_audio #{bars} (a timestamped file); got #{bad.map(&text).join(', ')}.  " \
          "For a Sample to play, reverse, or put on the keys: cap = capture_audio(#{bars}), then cap.sample once it is done#{midi}"
      end

      # Stops recording the master bus (see #rec_audio) at the launch point
      # (now by default).  Returns the journal entry.  Also available as
      # #stop_recording_audio.
      def stop_rec_audio(at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        session = Session.current
        c = session.stop_recording(at: point, start_time: point.given? ? nil : schedule_time(session))
        session.journal[c.seq]
      end
      alias stop_recording_audio stop_rec_audio

      # Captures what was just played into tracks (the armed ones if none
      # are named): from the next launch point of each track the last
      # +length+ bars (or a Duration; by default the last phrase, see
      # Arrangement#capture) loop on it.  Options as in #rec (`capture
      # :lead, cc: true` keeps the controllers played as lanes in the clip;
      # `cc: :split` in a clip of their own, captures[:lead_1_cc], to play
      # on another track or put back with with_controls).  Returns the
      # :capture journal entry.  Also available as #capture_midi.
      def capture(*names, length: nil, at: nil, on: nil, in: nil, input: nil, quantize: nil, humanize: nil, channel: nil, sustain: true, align: :timeline, cc: false)
        point = LaunchPoint.of(binding) or return nil
        number = names.find { |a| a.is_a?(Numeric) || a.is_a?(Sequence::Duration) }
        if number
          raise ArgumentError, 'Give the capture length once (capture :lead, 2 or length: 2)' if length
          length = number
          names -= [number]
        end

        session = Session.current
        attach_recording_midi(session, input, names)
        session = Session.current # (opening live MIDI may switch outputs; see #arm)
        record_away_note(session, 'capture') if names.empty?
        r = session.arrangement.capture(*names, length: length, at: point, input: input, quantize: quantize, humanize: humanize, channel: channel, sustain: sustain, align: align, cc: cc)
        capture_monitor_note(session, names, r, input) if r && !(r.respond_to?(:empty?) && r.empty?)
        r
      end
      alias capture_midi capture

      # The clips recorded by #rec and #capture (a Hash from name, like
      # :lead_1, to Sequence::Clip), to play elsewhere (`scene :verse,
      # lead: captures[:lead_2]`).  Given names and clips, keeps them among
      # the captures (replacing any of the same name), as a saved set's
      # `captures` line does (sets keep their captures).  Also available as
      # #recorded_clips.
      #
      # Example (bin/sound.rb):
      #     captures                       # => { lead_1: ..., lead_2: ... }
      #     bg :keys, captures[:lead_2]    # a capture on another track
      #     captures riff: seq(C4, E4, G4).loop
      def captures(**clips)
        arr = Session.current.arrangement
        clips.empty? ? arr.captures : arr.keep_captures(clips)
      end
      alias recorded_clips captures

      # The audio recordings of the master bus (see #rec_audio), as text.
      def recordings
        Session.current.recordings.map(&:to_s)
      end

      private

      # After a capture: where its clip will be (live; his hardware test,
      # 2026-12-20: he looked for the clip with `clips`), and for tracks
      # that stay armed with their monitors (by design: the performer
      # plays on over the loop), that and how to stop either
      # (ux-friction-5).  +entries+ are the :capture journal entries.
      def capture_monitor_note(session, names, entries, input = nil)
        return if Session.context&.replaying?
        arr = session.arrangement
        names = arr.record_names if names.empty?
        live = names.select { |n| arr.arms[n]&.monitoring? }
        entries = Array(entries).select { |e| e.data.is_a?(Hash) && e.data[:as] }
        where = nil
        if MB::Sound.live? && !entries.empty?
          refs = entries.map { |e| "captures[#{e.data[:as].inspect}]" }
          spans = entries.each_with_index.map { |e, i| "#{refs[i]} #{capture_span_text(arr, e, input)}" }
          where = "#{spans.join('; ')} (bg :name, #{refs.first} plays it on another track; save keeps it with the set)"
        end
        return if live.empty? && where.nil?

        list = (live.empty? ? names : live).map(&:inspect).join(', ')
        monitor = live.empty? ? nil : "the loop plays on #{list} from its launch point, and #{live.length == 1 ? 'it stays' : 'they stay'} armed, " \
                                      "so the keys play over it (disarm #{list} takes the keys off; stop #{list} stops the loop)"
        Internal.console_puts("\e[2mcapture #{list}: #{[where, monitor].compact.join('; ')}\e[0m")
      end

      # "holds the 8 bars before 50:1 (42:1-50:1, the last phrase; capture
      # :larp, 4 keeps the last 4)" for :capture journal +entry+ (see
      # Arrangement#capture_span; hardware test 2 of live knobs M4, note 9:
      # "holds the clip from its launch point" read as starting there).
      def capture_span_text(arr, entry, input)
        from, to, bars, phrase = arr.capture_span(entry, input)
        return 'holds the clip from before its launch point' if to.nil?

        n = bars.denominator == 1 ? bars.to_i : bars.to_f.round(2)
        text = "holds the #{n} bar#{'s' unless n == 1} before #{to} (#{from}-#{to}"
        return "#{text})" unless phrase

        other = n.is_a?(Integer) && n > 1 ? n / 2 : 2
        "#{text}, the last phrase; capture #{entry.subject.inspect}, #{other} keeps the last #{other})"
      end

      # Gives the session's MIDI input live input unless it replays a take
      # (see MidiMethods#attach_live_midi); warns if there is no MIDI input.
      def attach_session_midi(session, input)
        return if input == Arrangement::Keys::SCREEN # (the terminal's own keyboard: no port)
        attach_live_midi(session, input)
      rescue => e
        # (Quiet when another source plays into the input, e.g. the
        # terminal UI's virtual keyboard)
        warn "No live MIDI input (#{e.class}: #{e.message})" if session.midi_in(input).sources.empty?
      end

      # Attaches the MIDI inputs #rec and #capture read: +input+ if given,
      # else each track's armed input (the tracks +names+, or the armed
      # ones), so recording a track armed on a named input doesn't also
      # open the default input.
      def attach_recording_midi(session, input, names)
        return attach_session_midi(session, input) if input

        arr = session.arrangement
        armed = arr.armed
        names = arr.record_names if names.empty?
        # (a wired track's input plays its stream, not live input; keys lent
        # to a track by `design` are open already)
        inputs = names.reject { |n| !armed.key?(n) && !arr.keys_on(n).empty? }.map { |n| armed[n] }.uniq
        return if inputs.empty? && !names.empty?
        (inputs.empty? ? [nil] : inputs).each { |i| attach_session_midi(Session.current, i) unless Session::Name.wired(i) }
      end

      # What `wire x` with no track wires into the keyboard's input:
      # [:source, name] for a source as it is, [:merge, name, stream,
      # text, port] for a stream; nil when +obj+ names a track (or is no
      # MIDI: the track wire's errors apply), :refused after a live_error.
      def keyboard_wire_target(obj, command)
        return nil if obj.nil? || obj.is_a?(Symbol) || obj.is_a?(Integer) || obj.is_a?(Sequence::Clip) || obj.is_a?(Sequence::Kit)
        session = Session.current
        if obj.is_a?(Regexp)
          text = Internal.midi_port_text(obj, :in) or return :refused
          return [:source, text]
        end
        if obj.is_a?(String)
          # (a String that names a track keeps meaning the track)
          return nil if session.arrangement.tracks.key?(obj.to_sym)
          return [:source, obj]
        end
        stream = begin
          MIDI::Stream.for(obj)
        rescue ArgumentError, TypeError
          return nil
        end
        if Arrangement::Wire.roots(stream).length > 1
          # (one wire per source, so a source replaces its own wire; the
          # keyboard's input merges its wires already)
          MB::Sound.live_error(ArgumentError.new(
            "#{command} takes one source at a time into the keyboard's input, which merges what is wired into it: " \
            'wire midi("a"), then wire midi("b") (a merged stream plays on a track: arm :lead, input: midi("a").merge(midi("b")))'
          ))
          return :refused
        end
        chain = []
        s = stream
        while s.source.is_a?(MIDI::Transform)
          chain.unshift(s.source)
          s = s.source.parent
        end
        root = s.source
        if root.is_a?(Session::MidiInput::Tap)
          hub = root.hub
          if hub.name.nil?
            # (the keyboard's own input: merging a stream of it back into
            # it would feed it its own notes)
            MB::Sound.live_error(ArgumentError.new(
              "#{command} #{chain.empty? ? 'midi' : "midi.#{chain.map(&:to_s).join('.')}"}: that is the keyboard's input itself, so it can't be wired into it; " \
              "a track can play it: arm :lead, input: midi#{chain.empty? ? '' : ".#{chain.map(&:to_s).join('.')}"} (or wire :lead, midi...); " \
              "a device into the keyboard's input: wire midi(\"name\") (midi_ports lists sources)"
            ))
            return :refused
          end
          name = hub.name.to_s
          return [:source, name, hub] if chain.empty?
          text = "#{Session::DeviceWires.source_text(name)}.#{chain.map(&:to_s).join('.')}"
          return [:merge, name, stream, text, hub_port(hub)]
        end
        return nil if root.respond_to?(:hub) # (a track's input)
        text = Arrangement::Wire.text(stream)
        [:merge, text, stream, text, nil]
      end

      # The source port a named input reads (full name), or nil.
      def hub_port(hub)
        live = hub.input&.source
        live.respond_to?(:input) && live.input.respond_to?(:connected_to) ? live.input.connected_to : nil
      end

      # Runs `wire` into the keyboard's input for +target+ (see
      # #keyboard_wire_target), one undo step, and says what it did.
      def keyboard_wire(target)
        kind, name, *rest = target
        # The default input's live input first: opening it may switch to
        # the :low latency profile, which replaces the default Session
        # (the wire then belongs to the new one)
        if kind == :source && !Session.current.midi_in(nil).replaying?
          attach_session_midi(Session.current, nil)
        end
        # (then the session current after it, as every command opening live
        # MIDI does; a pane key's line runs pinned to the screen's Session,
        # where live MIDI never switches; arm-low-1, output_switch_spec)
        session = Session.current
        dw = Session::DeviceWires.for(session)
        old = dw[name]
        entry = nil
        begin
          session.command("wire #{kind == :source ? Session::DeviceWires.source_text(name) : rest[1]}") {
            before = dw.undo_state
            entry =
              if kind == :source
                dw.wire(name) { attach_session_midi(session, nil) }
              else
                dw.merge(name, rest[0], text: rest[1], port: rest[2])
              end
            session.note_undo_extra(dw, before, dw.undo_state) unless entry.equal?(old)
          }
        rescue MIDI::Ports::NotFound, MIDI::Ports::Ambiguous, IOError, FastAudio::Error, FastMIDI::Error => e
          return MB::Sound.live_error(e)
        end
        release_named_midi(session, rest[0]) if kind == :source && rest[0]
        if entry.equal?(old)
          Internal.console_puts("\e[2m#{entry.ruby}: already wired into the keyboard's input (unwire #{entry.text} takes it out)\e[0m") unless Session.context&.replaying?
          return nil
        end
        keyboard_default_patch(session)
        unless entry.how == :replay
          armed = session.arrangement.armed.keys
          via = case entry.how
                when :jack then "#{entry.port} now plays into #{dw.input_port || 'the default input'}, the keyboard's input"
                when :rtmidi then "#{entry.port} now plays into the keyboard's input (a second MIDI input: this MIDI system connects one source per input)"
                else "now plays into the keyboard's input#{" (from #{entry.port})" if entry.port}"
                end
          plays = armed.empty? ? (keyboard_screen? ? "the keyboard's default patch (nothing armed; arm :name plays a track)" : 'nothing yet: arm :name plays a track') : "the armed tracks (#{armed.map(&:inspect).join(', ')})"
          Internal.console_puts("#{entry.ruby}: #{via}: #{plays}; unwire #{entry.text} takes it out#{"; it replaces #{old.ruby}" if old}")
        end
        nil
      end

      # Takes wires into the keyboard's input out (see #unwire).
      def keyboard_unwire(objs)
        session = Session.current
        dw = Session::DeviceWires.for(session)
        names = objs.map { |o|
          t = keyboard_wire_target(o, 'unwire')
          return nil if t == :refused
          release_named_midi(session, t[2]) if t && t[0] == :source && t[2]
          t ? t[1] : o.to_s
        }
        missing = names.reject { |n| dw[n] }
        unless missing.empty?
          list = dw.entries.empty? ? 'nothing is wired into the keyboard\'s input' : "wired into the keyboard's input: #{dw.entries.values.map(&:text).join(', ')}"
          return MB::Sound.live_error(ArgumentError.new("unwire: #{missing.map { |n| Session::DeviceWires.source_text(n) }.join(', ')} isn't wired (#{list})"))
        end
        texts = names.map { |n| dw[n].text }
        session.command("unwire #{texts.join(', ')}") {
          before = dw.undo_state
          names.each { |n| dw.unwire(n) }
          session.note_undo_extra(dw, before, dw.undo_state)
        }
        Internal.console_puts("\e[2munwire #{texts.join(', ')}: out of the keyboard's input (undo puts it back)\e[0m") unless Session.context&.replaying?
        nil
      end

      # Closes the named input +hub+ that `midi("name")` opened for a
      # `wire` into the keyboard's input (the source plays into the
      # default input instead), unless a track is armed on it, `design` has
      # its keys, or a wire reads it.
      def release_named_midi(session, hub)
        name = hub.name
        return if session.arrangement.armed.value?(name) || session.arrangement.lent_keys.key?(name)
        dw = Session::DeviceWires::STORE[session]
        return if dw&.entries&.any? { |n, e| n == name.to_s && e.how == :merge }
        return if session.arrangement.send(:arms).any? { |_, a| a.wired? && reads_hub?(a.wire.stream, hub) }
        close_midi_input(name)
      end

      # True if +stream+ reads named input +hub+ (through its transforms).
      def reads_hub?(stream, hub)
        Arrangement::Wire.roots(stream).any? { |s| s.respond_to?(:hub) && s.hub.equal?(hub) }
      end

      # After an arm on a keyboard `design` has on another track: the keys
      # stay there (the maintainer, 2026-12-21: arm moves them "only when
      # not designing").
      def keys_stay_note(session, names, input)
        return if Session.context&.replaying? || Arrangement::Wire.stream?(input)
        to = session.arrangement.lent_keys.fetch(input, nil)
        names -= [to]
        return if to.nil? || names.empty?
        list = names.map(&:inspect).join(', ')
        Internal.console_puts("\e[2marm #{list}: armed; #{Arrangement::Keys.keyboard_text(input)} stays on #{to.inspect} until design off, then plays #{list} too\e[0m")
      end

      # Before `rec` or `capture` without names: which track it takes, when
      # `design` has an armed track's keyboard.
      def record_away_note(session, what)
        return if Session.context&.replaying?
        arr = session.arrangement
        away = arr.away_names
        return if away.empty?
        list = arr.record_names.map(&:inspect).join(', ')
        Internal.console_puts("\e[2m#{what}: #{list} (the keyboard of #{away.map(&:inspect).join(', ')} plays #{arr.lent_keys.values.uniq.map(&:inspect).join(', ')} until design off)\e[0m")
      end

      # Starts the keyboard's default patch while nothing is armed, or
      # rings it out once a track is armed (the terminal keyboard's
      # player, `keyboard/live`; only with a terminal UI screen up).
      def keyboard_default_patch(session)
        return unless keyboard_screen?
        link = UI.keyboard.out
        return unless link.respond_to?(:ensure_monitor)
        Session.with_context(session: session) { link.ensure_monitor if link.target_session.equal?(session) }
      rescue StandardError => e
        Internal.console_puts("keyboard: #{e.class}: #{e.message}")
      end

      def keyboard_screen?
        defined?(UI) && UI.respond_to?(:screen) && !UI.screen.nil?
      end

      # The scheduled block's time inside one (see Session::Changes#now).
      def schedule_time(session)
        Session.context&.time_for(session)
      end

      def record_audio_file(session, path, point, repo:, overwrite:, length: nil)
        # (Help loads with bin/sound.rb)
        dir = Help::LessonRunner.active&.files_dir if !repo && defined?(Help::LessonRunner)
        dir ||= Take.current.home || (repo && Internal.checkout_dir ? File.join(Internal.checkout_dir, 'sets') : Take.data_dir)
        path ||= File.join(dir, "rec_#{Time.now.strftime('%Y%m%d_%H%M%S')}.flac")
        path = File.expand_path(path)
        replay = Session.context&.replaying?
        unless replay
          FileUtils.mkdir_p(File.dirname(path))
          if File.exist?(path) && !overwrite
            return MB::Sound.live_error(ArgumentError.new("#{path} exists; pass overwrite: true to replace it"))
          end
        end

        frames = nil
        if length
          length = length.bars if length.is_a?(Numeric)
          frames = Length.samples(length, sample_rate: session.output_open? ? session.sample_rate : 48000, transport: session.transport).round
          return MB::Sound.live_error(ArgumentError.new("rec_audio needs a positive length (got #{length.inspect})")) unless frames > 0
        end
        c = session.record_audio(path, at: point, start_time: point.given? ? nil : schedule_time(session), overwrite: true, frames: frames)
        session.ensure_running
        entry = session.journal[c.seq]
        unless replay
          how_long = length ? " for #{RubyValue.text(length) rescue length} (stop_rec_audio stops it sooner)" : ' (stop_rec_audio stops it)'
          puts "Recording the master bus to \e[1m#{path}\e[0m#{how_long} (#{entry})"
        end
        entry
      end
    end
  end
end
