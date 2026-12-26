require_relative 'script_runner'

module MB
  module Sound
    # Helpers for standalone scripts in bin/: effects, synths, songs, and
    # general scripts.  Each parses the common options and declared
    # parameters (see ScriptRunner); effects, synths, and songs then play
    # through the background Session or render to a file.  Run any script
    # with --help to see its options.
    module ScriptingMethods
      # Runs an effect script: the block gets the input (an audio file given
      # as the first audio argument or --input, rung out after it ends, or
      # live input) and the parameters, and returns the processed graph.
      # Multichannel inputs are bundles, so effects run on every channel.
      # A second audio argument or --output writes a file.
      #
      # Example:
      #     MB::Sound.effect_script(delay: [0.25, 'Delay seconds'], feedback: 0.5) { |input, p|
      #       input.delay(p.delay, feedback: p.feedback, dry: 1)
      #     }
      #
      # +input_channels+ sets the default input channel count (e.g. 2 for a
      # stereo effect; -c/--input-channels overrides it); files are up- or
      # down-mixed to it.  +live_channels+ sets only the live input's
      # default channel count (2 if neither is given), so files keep their
      # channels.
      #
      # +profile+ (also for #synth_script and #song_script) is the sound card
      # latency profile the script plays with by default (see
      # DeviceOutput::PROFILES; e.g. :low for light patches);
      # -L/--latency-profile and AUDIO_PROFILE override it.
      #
      # +description+ (also for #synth_script) is the text --save writes
      # into the graph document's header (`description: "..."`): a String,
      # or a Proc called with the parameters (e.g. to describe the patch
      # picked with -p), returning a String or nil.  It says what the sound
      # is; +origin+ (a String or Proc the same way) says where it came
      # from (who made it, for which song, history), saved as the
      # document's descriptive metadata (`meta: { origin: "..." }`), out
      # of library listings and help (`entry.meta[:origin]` reads it).
      def effect_script(input_channels: nil, live_channels: nil, profile: nil, description: nil, origin: nil, **params, &block)
        raise ArgumentError, 'Pass a block that turns the input into a graph' unless block
        ScriptRunner.declared!(:effect, params, caller_locations(1, 1)[0]&.absolute_path)
        r = runner(:effect, params, input_channels: input_channels, live_channels: live_channels, profile: profile, description: description, origin: origin)
        script_errors { r.run_effect(&block) }
      end

      # Runs a synthesizer script: the block gets the script's MIDI (a
      # MIDI file, or live input from a port; see ScriptRunner#run_synth)
      # as a MB::Sound::Notes and, with two block parameters, the declared
      # parameters, and returns the graph.  The Notes is a mono voice
      # (applying the sustain pedals; `Notes.new(midi.stream, sustain:
      # false)` ignores them) and a MIDI source for polyphonic synths
      # (Notes#synth, Synth.new).  Live
      # MIDI switches to the :low latency profile unless +profile+,
      # -L/--latency-profile, or AUDIO_PROFILE chose one.  An audio file
      # argument or --output writes a file.
      #
      # Example:
      #     MB::Sound.synth_script(cutoff: 900) { |midi, p|
      #       midi.synth(voices: 6) { |v| v.hz.saw.filter(:lowpass, cutoff: v.cutoff(p.cutoff)) * v.amp_env }
      #     }
      #     MB::Sound.synth_script { |midi| midi.hz.square * midi.amp_env }   # mono
      def synth_script(profile: nil, description: nil, origin: nil, **params, &block)
        raise ArgumentError, 'Provide a block that turns the MIDI input into a node graph' unless block
        ScriptRunner.declared!(:synth, params, caller_locations(1, 1)[0]&.absolute_path)
        r = runner(:synth, params, profile: profile, description: description, origin: origin)
        script_errors { r.run_synth(&block) }
      end

      # Runs a song script: the block arranges the song on the current
      # session (#bg, #at_bar, #master, ...) with the declared parameters.
      # It plays live until it has ended (including master effects tails),
      # or with an audio file argument (or --output) renders +bars+ bars
      # (or --bars; nil until everything ends) plus the tail.
      #
      # Example:
      #     MB::Sound.song_script(bars: 8) { |p| my_song }
      def song_script(bars: nil, profile: nil, **params, &block)
        raise ArgumentError, 'Pass a block that arranges the song' unless block
        file = caller_locations(1, 1)[0]&.absolute_path || $0
        ScriptRunner.declared!(:song, params, file)
        ScriptRunner.register_song(file, params, block)
        # Loaded by a take replay (ScriptRunner.replay_song): only register
        return nil if ScriptRunner.song_replay_file == File.expand_path(file)

        r = runner(:song, params, profile: profile)
        script_errors { r.run_song(bars: bars, &block) }
      end

      # Returns true if +file+ (pass __FILE__) is the script being run, rather
      # than loaded by another script or bin/sound.rb.  Unlike
      # `$0 == __FILE__`, it matches however the path was written (e.g. when
      # the test coverage helper requires the script by its full path).
      #
      # Example:
      #     song_script(bars: 8) { my_song } if main_script?(__FILE__)
      def main_script?(file)
        f = File.expand_path(file)
        File.expand_path($0) == f || ScriptRunner.song_replay_file == f || ScriptRunner.declaring_file == f
      end

      # Runs a general script (a utility, plot, file processor, benchmark,
      # etc.): parses -h/--help and the declared parameters (see
      # ScriptRunner), then calls the block with the positional arguments (an
      # Array of Strings) and the parameters.  +args+ is the number of
      # positional arguments allowed (an Integer or Range; nil for any), and
      # a different count prints the option help.
      #
      # Example:
      #     MB::Sound.script(args: 1.., channels: [nil, Integer, 'Channels to read']) { |files, p|
      #       files.each { |f| puts MB::Sound.read(f, channels: p.channels).map(&:length).inspect }
      #     }
      def script(args: nil, **params, &block)
        raise ArgumentError, 'Pass a block that runs the script' unless block
        ScriptRunner.declared!(:script, params, caller_locations(1, 1)[0]&.absolute_path)
        r = runner(:script, params, args: args)
        script_errors { r.run_script(&block) }
      end

      private

      # Creates a ScriptRunner for the script calling a *_script method,
      # printing the error and option help and exiting for invalid
      # arguments.
      #
      # Color codes are dropped from the script's output when it isn't a
      # terminal (or NO_COLOR or TERM=dumb; ColorPolicy).
      def runner(kind, params, **options)
        script = caller_locations(2, 1)[0]&.absolute_path || $0
        MB::U.sigquit_backtrace # Ctrl-\ prints every thread's backtrace
        ColorPolicy.strip_output!
        # (MB_SOUND_SHORT_ERRORS=1 prints an error ending the script short,
        # as for song files; fixes-21)
        ExitClose.error_printer = ErrorFormat.method(:print_script_error)
        ScriptRunner.new(kind, params, script: script, **options)
      rescue ScriptRunner::UsageError => e
        $stderr.puts "#{File.basename(script.to_s)}: #{e.message}\n\n"
        $stderr.puts e.help
        exit 1
      rescue ScriptRunner::InputError => e
        script_input_error(script, e)
      end

      # Errors #script_errors prints as one line (exit status 2): problems
      # with the script's inputs or the sound card, not bugs.
      def self.script_errors
        [
          ScriptRunner::InputError, RenderWindow::TargetError,
          DeviceOutput::Unavailable, DeviceOutput::NoSuchDevice,
          MB::Util::FileMethods::FileExistsError,
        ]
      end

      # Runs the block (a script runner's run), printing errors about the
      # script's inputs or the sound card as one line and exiting with
      # status 2 (ux-fix-1: these were backtraces and walls of ALSA text).
      def script_errors(script = $0)
        yield
      rescue *ScriptingMethods.script_errors => e
        script_input_error(script, e)
      end

      def script_input_error(script, e)
        message, suggestions = ErrorFormat.message_and_suggestions(e)
        message += " (did you mean #{suggestions.first(3).join(', ')}?)" unless suggestions.empty?
        $stderr.puts "#{File.basename(script.to_s)}: #{message}"
        exit 2
      end
    end
  end
end
