require 'optparse'

module MB
  module Sound
    class Take
      # Replays a take (see Take#save and Take#replay): evaluates each
      # console line again at the time it was typed, with every change it
      # makes forced to land where it landed live (see
      # Session::Changes#change), starting from the take's tempo, master
      # gain, default fades, and random generator state.
      #
      # Lines are evaluated a little ahead of their time on the scheduler
      # (see Session::Scheduler), so building graphs doesn't hold up the
      # render thread; decisions that depend on time (undo cancelling
      # changes that haven't landed, launch points) use the line's recorded
      # time (Session#now), so the replay matches the performance.
      #
      # The session's own timing (launches, swaps, stops, fades, mutes,
      # undo) is exact at any buffer size.  Not reproduced exactly: tempo
      # and master gain changes (they apply at buffer starts and when the
      # line runs), and anything nondeterministic in the code.  MIDI read
      # by the session's inputs (Session::MidiInput) replays on the same
      # timeline positions (see #midi).
      # Oscillators accumulate their phase per buffer, so tones differ
      # between buffer sizes by about 1e-12 (naive shapes like asaw can
      # move an edge by a sample).
      class Replay
        Line = Struct.new(:issued, :lands, :code, :epoch, :choices, :held, :hand, keyword_init: true) do
          # The position it runs at: where it was typed, or where its first
          # change landed (a gesture's, before its line).
          def at = [issued, *lands.map { |t| Array(t).first }].min
        end

        # What a replay keeps instead of writing to the library (the
        # maintainer, 2026-11-23: "Make replays skip save"): a replay never
        # writes to the user's library shelves or commits there (save,
        # save!, collect, promote, promote!, and everything else that goes
        # through Library::Saving).  Each skipped line prints one dim line;
        # a graph a skipped save would have written is kept here as its
        # document text, for the replay's length only, and `preset(name)`
        # reads it before the shelves, so later lines sound as they did
        # live without the shelf (see GraphIOMethods#preset).
        class Saves
          def initialize
            @documents = {}
            @told = {}
            @line = nil
          end

          # [index, code] of the take line running (set by Replay#run_line).
          attr_accessor :line

          # The document text kept for preset +name+ (a Symbol or a path),
          # or nil.
          def document(name)
            @documents[key(name)]
          end

          # Keeps document +text+ as preset +name+ for the replay.
          def keep(name, text)
            @documents[key(name)] = text
          end

          # Says (once per take line) that the line's library write was
          # skipped; +what+ describes the call when no take line runs (a
          # block a line scheduled).
          def tell(what)
            index, code = @line
            return if index && @told[index]
            @told[index] = true if index
            shown = code ? code.lines.first.to_s.strip : what
            puts "\e[2mskipped in replay: #{shown} (a replay does not write to your library)\e[0m"
          end

          private def key(name)
            t = name.to_s
            t.include?('/') || t.end_with?('.rb') ? GraphIO.target_path(t) : t.to_sym
          end
        end

        # The Saves of the replay playing in each Session (held by the
        # Session: a replay whose Session is gone leaves nothing behind).
        SAVES = Session::PerSession.new(:take_replay_saves)

        # The last Replay created (for loading a saved take from code).
        class << self
          attr_accessor :last

          # The Saves of the take replaying in +session+, or nil when no
          # take replays there (then library writes go ahead).
          def saves_for(session)
            session && SAVES[session]
          end
        end

        # The longest a replay of a take without a recorded length (see
        # +:seconds+ in #initialize) renders or plays before stopping with a
        # warning; pass +max_seconds:+ to #render or #play for longer takes.
        MAX_SECONDS = 3600

        # How much longer than the live take (its +:seconds+) a replay may
        # run before it stops with a warning (a replay that never reaches
        # the take's end, e.g. code that changed since the take).
        EXTRA_SECONDS = 60

        attr_reader :lines, :ends

        # The take's length in seconds as performed (nil for takes saved
        # before it was recorded).
        attr_reader :seconds

        # +:master_gain_post+ is where the master gain applied (see
        # Session#master_gain_post?); takes saved before it existed (before
        # 2026-10-13) don't give it, and played it after the master chain.
        # +:replace_declick+ likewise (see Session#replace_declick): takes
        # saved before 2026-10-17 don't give it, and switched replacements
        # with a hard cut, so they replay exactly.  +:tempo_map+ is the
        # transport's tempo map as rows (Sequence::TempoMap#rows) when it
        # wasn't one constant tempo (takes saved before tempo-2 don't give
        # it, and replay from the tempo alone).  +:versions+ are the code
        # and format versions the take was saved with (Take::Versions; nil
        # for takes saved before 2026-12-14): a replay on other versions
        # warns once and plays on (see #check_versions).  +:hands+ is true
        # for a take whose lines say which a hand ran (#line); in one saved
        # before (before 2026-12-22, when instruments got knobs of their own)
        # every turn moves the sound heard, as it did (Session::Sounds#meant).
        # +:one_synth+ is true for a take whose armed tracks played on their
        # one synth (Arrangement::OneSynth; :last_note with #hands_win= off);
        # one saved before replays with the second copy they had, its changes
        # landing where that logged them.
        # +:named+ is true for a take made since a clip on an unknown name was
        # refused (Session#questions_names?); in one saved before, it plays, and
        # `untrack` refuses what it refused.
        def initialize(bpm:, bar_length:, master_gain:, master_gain_post: true, fade_in:, fade_out:, rng:, root_seed: nil, replace_declick: false, meters: [], key: nil, ends: nil, ends_epoch: 0, seconds: nil, run_frame: 0, odometer: 0, tempo_map: nil, meta: nil, midi_one_based: false, drive_mode: :input, hands: false, one_synth: false, named: false, versions: nil, touching_strikes: false, reverb_makeup: false, echo_dry: 0, exact_points: false, typed_blocks: false)
          @meta = MB::Sound::Meta::Value.of(meta) # (Take#meta, saved; never read to replay)
          @versions = versions&.to_h&.transform_keys(&:to_sym)
          @versions_checked = false
          @hands = hands
          @one_synth = one_synth
          @named = named
          # Takes saved before midi-one-based-1 typed MIDI channels and
          # programs counted from 0 (`cc(1, channel: 0)`); their lines run
          # inside MIDI::Channel.zero_based (graphs built later from their
          # blocks are not covered: a known limit)
          @midi_one_based = midi_one_based
          # Where the drive of an lp4 or diode that doesn't say sat when
          # the take was recorded (Session#drive_mode); takes saved before
          # 2026-12-23 don't give it, and had it before the filter
          @drive_mode = drive_mode
          # Whether a note that touches the last strikes a legato envelope;
          # takes saved before 2026-12-25 don't say, and it didn't
          @touching_strikes = touching_strikes
          # Whether reverbs that don't say get the make-up gain
          # (Session#reverb_makeup); takes saved before set format 50 don't
          # say, and had none
          @reverb_makeup = reverb_makeup
          # The dry level of a delay with feedback: that doesn't say
          # (Session#echo_dry); takes saved before set format 51 don't give
          # it, and had none
          @echo_dry = echo_dry
          # How +at:+ and the lines that look at what plays were read
          # (Session#old_points); takes saved before 2026-12-26 don't say
          @exact_points = exact_points
          # Whether `undo` takes back a scheduled block typed last, and one that
          # keeps raising stops (Session#old_blocks); takes saved before
          # 2026-12-27 don't say
          @typed_blocks = typed_blocks
          @start = { bpm: bpm, tempo_map: tempo_map, bar_length: bar_length, meters: meters, key: key, master_gain: master_gain, master_gain_post: master_gain_post, fade_in: fade_in, fade_out: fade_out, replace_declick: replace_declick, rng: rng, root_seed: root_seed, run_frame: run_frame, odometer: odometer }
          @ends = ends&.to_r
          @ends_epoch = ends_epoch
          @seconds = seconds
          @lines = []
          @lines_left = 0 # (take lines not run yet: see #schedule, #render)
          @midi = {}
          @decisions = []
          @gestures = []
          yield self if block_given?
          self.class.last = self
        end

        # The take's metadata (Take#with_meta, Take#note; a Meta::Value):
        # it describes the take and changes nothing about the replay.
        attr_reader :meta

        # The versions the take was saved with (see Take::Versions), or nil
        # for a take saved before they were kept.
        attr_reader :versions

        # Says once, before the first replay, when the take was saved with
        # other code or formats than those running (a warning), or before
        # takes kept versions (a notice): the replay plays on the code
        # running now either way (maintainer, 2026-12-14: "accept changed
        # behavior").  Returns the text said, or nil.
        def check_versions
          return nil if @versions_checked
          @versions_checked = true
          text = Versions.warning(@versions)
          return nil unless text
          if @versions
            warn "warning: #{text}"
          else
            puts "\e[2mnote: #{text}\e[0m"
          end
          text
        end

        # Adds a console line typed at +issued+ (whole notes) whose changes
        # landed at +lands+ (each a position, or [position, time] for a
        # change made for a time already past, e.g. a lead: track's
        # launch), after +epoch+ seeks had landed (the line runs in that
        # pass over the timeline; see Session#epoch).  +choices+ are the
        # answers the line got live ([kind, key, choice]; see
        # Take.note_choice), given again instead of asking.  +held+ (a line
        # typed while the transport was paused) is the frames into the
        # replayed pause where it runs (Session::TransportPause).  +hand+: a
        # hand ran it (Take::Line).
        def line(issued, lands, code, epoch: 0, choices: [], held: nil, hand: false)
          lands = lands.map { |t| t.is_a?(Array) ? t.map(&:to_r) : t.to_r }
          @lines << Line.new(issued: issued.to_r, lands: lands, code: code, epoch: epoch, choices: choices, held: held&.to_i, hand: hand)
          self
        end

        # Adds MIDI the session's input named +input+ read during the take:
        # [epoch, pos, bytes] rows (see Take#midi), played again on the
        # same timeline positions (see Session::MidiInput#replay).
        def midi(rows, input: nil)
          (@midi[input] ||= []).concat(rows.map { |epoch, pos, bytes| [epoch, pos.to_r, bytes] })
          self
        end

        # Adds decisions made during the take by params read ahead of time
        # (knobs read for a future position: [name, epoch, pos, value]
        # rows; see Session::Decisions), answered again instead of decided
        # anew.
        def decisions(rows)
          @decisions.concat(rows.map { |name, epoch, pos, value| [name, epoch, pos.to_r, value] })
          self
        end

        # The recorded decisions (see #decisions).
        # Raw steps of knob gestures (see Take#gestures).
        def gestures(rows)
          @gestures.concat(rows.map { |name, epoch, pos, steps| [name, epoch, pos.to_r, steps] })
          self
        end

        # The recorded MIDI (a Hash from input name to rows; see #midi).
        def midi_events
          @midi
        end

        # Sets up +session+ (fresh, with its timeline at the start) to play
        # the take: restores the start state and schedules every line.
        def schedule(session)
          check_versions
          t = session.transport
          t.bar_length = @start[:bar_length]
          (@start[:meters] || []).each { |pos, len| t.meter(len, at: pos) }
          # The session key the take started in (takes saved before
          # midi-consol-2 start in C major, the only key there was)
          root, mode = @start[:key] || ['C', :major]
          t.reset_key(MusicalKey.default.with_root(root).with_mode(mode))
          t.reset_tempo(@start[:bpm])
          t.tempo_map = Sequence::TempoMap.from_rows(@start[:tempo_map]) if @start[:tempo_map] # (tempo-2: ramps and history the take started with)
          session.master_gain = @start[:master_gain]
          session.master_gain_post = !!@start[:master_gain_post]
          session.fade_in = @start[:fade_in]
          session.fade_out = @start[:fade_out]
          session.replace_declick = @start[:replace_declick]
          session.drive_mode = @drive_mode
          session.old_strikes = !@touching_strikes
          session.reverb_makeup = @reverb_makeup
          session.echo_dry = @echo_dry == 1 ? nil : @echo_dry
          session.old_points = !@exact_points
          session.old_blocks = !@typed_blocks
          session.restore_run(@start[:run_frame], @start[:odometer]) if @start[:run_frame].to_i > 0
          # (a take from before they kept the seed: the usual one, a guess
          # that is wrong for an evening that began after a `seed 7`)
          MB::Sound::Internal.restore_rng(Marshal.load(@start[:rng].unpack1('m0')), @start[:root_seed] || MB::Sound::Internal.default_seed) if @start[:rng]

          binding = Take.console_binding
          @base_epoch = session.epoch
          SAVES[session] = Saves.new # (library writes skipped, saves kept in memory: see Saves)

          # MIDI plays from the take, never from live input
          session.arrangement.one_synth = !!@one_synth
          session.questions_names = !!@named
          session.arrangement.hands_win = @one_synth != :last_note
          session.replay_midi!(@base_epoch)
          session.controls.code_order = @lines.none? { |l| l.code.include?('.controls.columns(') }
          @midi.each { |name, rows| session.midi_in(name).replay(rows, base_epoch: @base_epoch) }
          session.replay_decisions!(@decisions, base_epoch: @base_epoch) unless @decisions.empty?
          session.replay_gestures!(@gestures, base_epoch: @base_epoch) unless @gestures.empty?
          @lines_left = @lines.length
          @lines.each_with_index do |l, i|
            session.schedule(l.at, description: "take line #{i + 1}", epoch: @base_epoch + l.epoch.to_i, owner: :take, exact: true, held: l.held) do
              @lines_left -= 1
              run_line(session, binding, l, i)
            end
          end
          session
        end

        # Renders the take to +output+ (a filename or an output object) in
        # buffers of +buffer_sizes+ (cycled, e.g. [367, 368]), until the
        # take's end (+:finish+ whole notes; see Take#save), then stops
        # everything and adds +:tail+ seconds for master effects tails.
        # Yields each buffer of the mix if a block is given.  Returns the
        # frames rendered.
        #
        # The render also ends (before the tail) when the session has gone
        # quiet for good short of +:finish+: nothing playing or due, so the
        # timeline has stopped (see Session; a take's end is where the live
        # timeline was when it was saved).  It stops with a warning after
        # +:max_seconds+ (the live take's length plus EXTRA_SECONDS, or
        # MAX_SECONDS for takes without a recorded length), so a replay that
        # never reaches its end can't run forever.
        def render(output, buffer_sizes: [800], finish: @ends, tail: 2, channels: 2, max_seconds: nil, overwrite: true, &tap)
          raise ArgumentError, 'Pass finish: (whole notes) for a take without an end' if finish.nil?

          output = MB::Sound.file_output(output, channels: channels, overwrite: overwrite) if output.is_a?(String)
          transport = Sequence::Transport.new(bpm: @start[:bpm], bar_length: @start[:bar_length])
          session = Session.new(output: output, transport: transport, channels: channels, buffer_size: buffer_sizes.first, realtime: false, raise_errors: false)
          session.exact_lanes = true # the same lanes at any buffer size (Synth#exact_lanes?)
          session.add_tap(&tap) if tap
          live = MB::Sound.live?
          MB::Sound.live = true
          schedule(session)

          max_seconds ||= default_max_seconds
          max_frames = (max_seconds * output.sample_rate).round
          frames = 0
          sizes = buffer_sizes.cycle
          until transport.position >= finish && session.epoch >= @base_epoch + @ends_epoch
            if frames >= max_frames
              warn "Stopped replaying the take after #{max_seconds.round(3)} seconds without reaching its end (#{stamp(session, finish)}; at #{stamp(session, transport.position)}); pass max_seconds: to render longer"
              break
            end

            # Recorded MIDI still to come means the live timeline was moving
            # (something not in the take, like the keyboard's default patch,
            # kept it going), so it keeps moving here until the last row
            # plays, then pauses when idle as it would live
            # So do take lines still to run: the live timeline moved to
            # where they were typed, maybe through foreground plays the
            # replay skips (ux-notes-1: a take whose first line failed and
            # whose next ran 7.7 whole notes later, after `play
            # L.inst.ambient_gong`, went quiet at 1:1 with 448 lines left;
            # #play keeps its :take_clock player moving for the same reason)
            session.advance_idle = midi_pending?(session) || @lines_left > 0

            before = transport.position
            n = [sizes.next, max_frames - frames].min
            session.process_buffer(n)
            frames += n

            # The timeline stops when nothing plays; with nothing playing or
            # due, it never moves again
            # (a pause stands the timeline still too: lines typed during it
            # are still to run)
            break if transport.position == before && session.idle? && !session.schedule_due? && !(session.transport_paused? && @lines_left > 0) && ended_short(session, finish)
          end

          if tail && tail > 0
            session.remove(fade: 0)
            left = (tail * output.sample_rate).round
            while left > 0
              n = [sizes.next, left].min
              session.process_buffer(n)
              frames += n
              left -= n
            end
          end

          frames
        ensure
          MB::Sound.live = live unless live.nil?
          SAVES.delete(session) if session
          session&.close
        end

        # Plays the take in the background session until its end, then
        # fades out and waits for the tails.  Gives up with a warning after
        # +:max_seconds+ (see #render).
        def play(max_seconds: nil)
          session = Session.default
          raise 'Stop the background players first (e.g. panic)' unless session.idle?
          MB::Sound.rewind
          live = MB::Sound.live?
          MB::Sound.live = true
          keys = session.arrangement.keys_design
          named = session.questions_names?
          before = [session.exact_lanes, session.drive_mode, session.old_strikes, session.reverb_makeup, session.echo_dry, session.old_points, session.old_blocks]
          session.exact_lanes = true # as #render (Synth#exact_lanes?)
          schedule(session)
          session.add(0.constant, name: :take_clock, on: :now) # keeps the timeline moving between lines
          max_seconds ||= default_max_seconds
          deadline = MB::U.clock_now + max_seconds
          until session.transport.position >= (@ends || 0) && session.epoch >= @base_epoch + @ends_epoch
            if MB::U.clock_now > deadline
              warn "Stopped playing the take after #{max_seconds.round(3)} seconds without reaching its end (#{stamp(session, @ends || 0)}); pass max_seconds: to play longer"
              break
            end
            Internal.wait_audio(session, 0.1)
          end
          MB::Sound.outro
          MB::Sound.wait
        ensure
          session&.end_replay_midi!
          SAVES.delete(session) if session
          session.arrangement.keys_design = keys if keys
          session.questions_names = named unless named.nil?
          session.exact_lanes, session.drive_mode, session.old_strikes, session.reverb_makeup, session.echo_dry, session.old_points, session.old_blocks = before if before
          MB::Sound.live = live unless live.nil?
        end

        # Command-line entry for saved takes: `-o file` renders, `-b
        # 367,368` picks buffer sizes; otherwise plays.  Only runs when
        # +file+ is the script being run.  Returns the Replay.
        def main(argv, file = nil)
          return self if file && File.expand_path(file) != File.expand_path($PROGRAM_NAME)

          out = nil
          sizes = [800]
          force = false
          rest = OptionParser.new do |o|
            o.banner = "Usage: #{$PROGRAM_NAME} [-o output.flac] [-f] [-b buffer_sizes]"
            o.on('-o', '--output FILE', 'Render to a file instead of playing') { |f| out = f }
            o.on('-f', '--force', '--overwrite', 'Overwrite the output file') { force = true }
            o.on('-b', '--buffer-sizes LIST', Array, 'Buffer sizes to cycle through (e.g. 367,368)') { |l| sizes = l.map { |x| Integer(x) } }
          end.parse!(argv)
          # An audio file name alone renders to it, as in song scripts
          out ||= rest.find { |a| a.match?(ScriptRunner::AUDIO_EXTENSIONS) }

          if out
            frames = render(out, buffer_sizes: sizes, overwrite: force ? true : :prompt)
            puts "Rendered #{frames} frames to #{out}"
          else
            play
          end
          self
        end

        private

        # The default +:max_seconds+ (see #render).
        def default_max_seconds
          @seconds ? @seconds + EXTRA_SECONDS : MAX_SECONDS
        end

        # True if any MIDI input of +session+ has recorded rows left to play.
        def midi_pending?(session)
          @midi.each_key.any? { |name| session.midi_in(name).replay_pending? }
        end

        # A timeline position for messages: bar:beat and whole notes.
        def stamp(session, pos)
          "#{session.stamp(pos)}, #{pos.to_f.round(4)} whole notes"
        end

        # Called when the replay's timeline has stopped for good short of
        # +finish+ (see #render): warns if take lines never ran (they were
        # typed further along the timeline, so the replay went quiet where
        # the performance didn't).  Returns true.
        def ended_short(session, finish)
          left = session.scheduled.count { |h| h.owner == :take }
          if left > 0
            warn "The take's replay went quiet at #{stamp(session, session.transport.position)} with #{left} take line#{left == 1 ? '' : 's'} left to run (the take ends at #{stamp(session, finish)})"
          end
          true
        end

        def run_line(session, binding, line, index)
          code = Foreground.without(line.code, locals: binding.local_variables) # (what waits or only shows something)
          saves = SAVES[session]
          saves.line = [index, line.code] if saves
          Session.with_context(session: session, time: line.issued, source: :replay) do
            Session.with_perform(session: session, forced: line.lands.dup, now: line.issued, source: :replay) do
              Session.with_context_fields(choices: line.choices, hand: (@hands ? (Session::Sounds::HandLine.new(at: line.at) if line.hand) : Session::Sounds::OldLine.new(at: line.at))) do
                if @midi_one_based
                  binding.eval(code, "take line #{index + 1}")
                else
                  MIDI::Channel.zero_based { binding.eval(code, "take line #{index + 1}") }
                end
              end
            end
          end
        rescue StandardError, ScriptError => e # (a mistyped `load`: the console went on too)
          warn "Take line #{index + 1} raised #{e.class}: #{e.message}"
        ensure
          saves.line = nil if saves
        end
      end
    end
  end
end
