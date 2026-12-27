require 'set'

module MB
  module Sound
    # Plays sound on a sound card through miniaudio (the fast_audio C
    # extension; see MB::Sound::FastAudio::Playback): CoreAudio on macOS, and
    # JACK, PulseAudio/PipeWire, or ALSA on Linux, with no daemon or extra
    # packages needed.
    #
    # #write queues audio for the sound card and returns at once while there
    # is room.  When a write doesn't fit, it queues what fits (up to
    # +:latency+ seconds) and waits (without holding Ruby's GVL) only until
    # the rest fits, so the sound card's clock paces whatever is writing one
    # write at a time: writes are evenly spaced (about one write's length
    # apart, give or take a sound card period) and the queue stays within a
    # period or so of full.  A C callback feeds the
    # sound card, so Ruby's garbage collection and busy threads don't cause
    # dropouts unless they take longer than the queue.
    #
    # Latency settings come from a profile (see PROFILES; :default unless
    # +:profile+ or AUDIO_PROFILE says otherwise), and any of them can be
    # set separately.  Environment variables take precedence over the
    # constructor's arguments:
    #   AUDIO_PROFILE=low              latency profile (low, default, video, safe)
    #   AUDIO_BUFFER=512               frames per write (Session's block size)
    #   AUDIO_PERIOD=128               sound card period in frames
    #   AUDIO_LATENCY=0.05             seconds of audio queued ahead (at least
    #                                  two writes)
    #   AUDIO_BACKEND=jack,pulseaudio  backends to try, in order (see .backends)
    #   OUTPUT_DEVICE=name or DEVICE   device index or part of its name (see .devices)
    #   AUDIO_SAMPLE_RATE=44100        rate of the audio written (default 48000)
    #   AUDIO_DEVICE_RATE=44100        rate to open the sound card at (default:
    #                                  AUDIO_SAMPLE_RATE, else the card's own)
    #   AUDIO_RESAMPLE=fastest         resampler when the card's rate differs:
    #                                  fastest (default), medium, best (sinc),
    #                                  linear, zoh, or off (run at the card's
    #                                  rate; #sample_rate is then the card's)
    #   AUDIO_ADAPTIVE=0               don't grow the queue after dropouts
    #   AUDIO_CONCEAL=repeat           what plays when the queue runs dry:
    #                                  repeat (default: grains of the last
    #                                  audio, see Concealment), silence,
    #                                  fixed; a grain range in
    #                                  ms may follow (repeat:20-60)
    #   AUDIO_SET_DEVICE_RATE=1        let CoreAudio switch the card's
    #                                  system-wide rate (macOS; changes it for
    #                                  every app, as in Audio MIDI Setup)
    #   JACK_CLIENT_NAME=name          JACK client name (default: script name)
    #
    # JACK servers are never started; JACK is used when a server (jackd or
    # PipeWire's JACK) is running, through the script's one shared JACK
    # client (see MB::Sound::Jack): outputs are out_1, out_2, ... ports next
    # to the script's inputs and MIDI ports, all on one JACK/PipeWire node.
    # New ports are connected once (to the physical outputs, or to ports
    # whose names contain OUTPUT_DEVICE; 'none' for no connections), and
    # later rewiring (qjackctl, qpwgraph, session managers) is left alone.
    #
    # Example:
    #     out = MB::Sound::DeviceOutput.new(channels: 2)
    #     out.write([left, right])
    #     out.close
    class DeviceOutput
      # Raised when no sound card could be opened (ux-fix-1): one line that
      # says what to do instead of miniaudio's error and a wall of ALSA
      # messages.  A FastAudio::Error, so code rescuing that still works.
      class Unavailable < FastAudio::Error
        # Builds the message from the FastAudio::Error +error+ (+kind+ is
        # :output or :input).
        def self.from(error, kind: :output)
          reason = error.message.sub(/\ACould not open audio device(?: at \d+ Hz)?: /, '')
          help = if kind == :input
                   'bin/audio_check.rb --list shows devices; scripts read a file instead (script.rb in.flac -o out.flac)'
                 else
                   "bin/audio_check.rb --list shows devices; OUTPUT_TYPE=null plays silently, and render 'x.flac', graph, seconds: 4 writes a file"
                 end
          new("No audio #{kind} device (#{reason}).  #{help}")
        end
      end

      # Raised when OUTPUT_DEVICE/INPUT_DEVICE (or +device:+) names no
      # device; the message lists the devices.  Scripts print it without a
      # backtrace (ScriptingMethods#script_errors; ux-fix-2).
      class NoSuchDevice < ArgumentError; end

      # Runs the block (a FastAudio device open) with stderr captured (see
      # Internal.quiet_stderr), raising Unavailable if it fails.  +kind+ is
      # :output or :input.
      def self.opening(kind: :output)
        Internal.quiet_stderr(FastAudio::Error) { yield }
      rescue Unavailable
        raise
      rescue FastAudio::Error => e
        raise Unavailable.from(e, kind: kind)
      end

      # Latency profiles: frames per write (the block size Session renders),
      # the sound card period in frames (nil for miniaudio's low-latency
      # default, 10 ms), and seconds queued ahead of the sound card (at least
      # two writes).  Chosen with bin/audio_load_check.rb on the user's Mac
      # (2026-10-04; latencies at 48 kHz, plus driver delay):
      # - :low (16-19 ms) for playing light patches live; heavier graphs
      #   (fm_bass at 4x oversampling, fm_bass + stereo_drone) drop out
      # - :default (45-56 ms) had no dropouts with fm_bass, stereo_drone, or
      #   both
      # - :video (about 45-58 ms) writes 400 frames, one 120 fps video frame
      #   at 48 kHz; about 8-10 points more render load than :default (more
      #   calls), which failed fm_bass + stereo_drone at 4x oversampling
      # - :safe (about 110 ms) is the first version's setting, for heavy
      #   graphs or busy machines; its 800-frame writes are 60 fps frames
      #
      # +hold:+ (:low) keeps the queue at its size through occasional
      # dropouts, raising it only when they are frequent or the render
      # can't keep up, and never past a ceiling (QueueRule::Hold, whose
      # DEFAULTS this Hash overrides); the other profiles' queues grow
      # after each dropout (QueueRule::Grow; see +:adaptive+).
      #
      # Every profile asks PipeWire's JACK for its write size as the period
      # (see +:ask_period+ in #initialize; the maintainer, 2026-12-06: "So
      # yes I would like every profile to ask"; until then only :low did).
      PROFILES = {
        low: { buffer_size: 256, period: 128, latency: 0, hold: {}.freeze }.freeze,
        default: { buffer_size: 512, period: 128, latency: 0.05 }.freeze,
        video: { buffer_size: 400, period: 128, latency: 0.05 }.freeze,
        safe: { buffer_size: 800, period: nil, latency: 0.085 }.freeze,
      }.freeze

      class << self
        # The backends to try, in order, for +:backends+ (an Array of Symbols
        # or a comma-separated String), the AUDIO_BACKEND environment
        # variable, or the platform default: on Linux, JACK first if a JACK
        # server is running, then PulseAudio (PipeWire), then ALSA; elsewhere
        # miniaudio's order (CoreAudio on macOS).
        def backends(backends = nil)
          backends = ENV['AUDIO_BACKEND'] if ENV['AUDIO_BACKEND'] && !ENV['AUDIO_BACKEND'].empty?
          backends = backends.split(/[\s,]+/) if backends.is_a?(String)
          return backends.map { |b| b.to_s.delete_prefix(':').to_sym } if backends

          if RUBY_PLATFORM =~ /linux/
            # Checked here so that a missing JACK server doesn't print
            # libjack's connection errors.
            jack = jack_running? ? [:jack] : []
            jack + [:pulseaudio, :alsa]
          end
        end

        # Lists the playback devices of the first working backend from
        # .backends: an Array of Hashes with :index, :name, and :default.
        def devices(backends: nil, kind: :playback)
          FastAudio.devices(self.backends(backends), client_name)[kind]
        end

        # The backend .devices and new outputs would use.
        def backend(backends: nil)
          FastAudio.devices(self.backends(backends), client_name)[:backend]
        end

        # Returns the device index for +device+ (an Integer index, a String of
        # digits, or part of a device name, case-insensitive), or -1 for the
        # default device if +device+ is nil, empty, or 'default'.  +:kind+ is
        # :playback or :capture (see DeviceInput).
        def device_index(device, backends: nil, kind: :playback)
          return -1 if device.nil? || device.to_s.strip.empty? || device.to_s == 'default'
          return Integer(device) if device.is_a?(Integer) || device.to_s =~ /\A\d+\z/

          list = devices(backends: backends, kind: kind)
          found = list.find { |d| d[:name].downcase.include?(device.to_s.downcase) }
          if found.nil?
            names = list.map { |d| "  #{d[:index]}: #{d[:name]}" }.join("\n")
            raise NoSuchDevice, "No #{kind == :capture ? 'input' : 'output'} device matches #{device.inspect}.  Devices:\n#{names}"
          end

          found[:index]
        end

        # The JACK client name: JACK_CLIENT_NAME, or the script's name.
        def client_name
          name = ENV['JACK_CLIENT_NAME'] || File.basename($0.to_s, '.*')
          name = name.gsub(/[^A-Za-z0-9_.-]+/, '_')
          name = 'mb-sound' if name.empty? || name == '-e' || name == '_e'
          name[0, 63]
        end

        # True if a JACK server accepts clients: jackd, or PipeWire through
        # pipewire-jack (FastAudio.jack_server? loads libjack at run time and opens
        # and closes a client without starting a server; ~5 ms).  False without
        # libjack.
        # Guessing from processes and files failed under PipeWire (no jackd) and
        # after jackd exits (JACK2 leaves /dev/shm/jack-shm-registry).
        def jack_running?
          FastAudio.jack_server?
        end
        
        # Called by outputs and inputs (DeviceOutput, DeviceInput,
        # MIDI::Input, MIDI::Output) as they open and close, so open ones
        # are closed at exit before Ruby tears down (see ExitClose), and
        # reopened after their device or server goes away (Reconnector).
        def track(output, open)
          if open
            ExitClose.register(output)
            Reconnector.track(output)
          else
            ExitClose.unregister(output)
            Reconnector.untrack(output)
          end
        end
      end

      # libsamplerate converters for +:resample+ (false or :off for none).
      RESAMPLE_QUALITIES = { best: 0, medium: 1, fastest: 2, zoh: 3, linear: 4, off: -1 }.freeze

      # Seconds without dropouts before an adaptive output's grown queue
      # shrinks back by a third (see +:adaptive+); doubled after each
      # dropout that follows a shrink, up to SHRINK_AFTER_MAX.
      SHRINK_AFTER = 10.0

      # The longest wait before shrinking (see SHRINK_AFTER).
      SHRINK_AFTER_MAX = 160.0

      # How many of the last channels are CUE channels (see #initialize).
      attr_reader :cue_channels

      attr_reader :channels, :sample_rate, :device_rate, :buffer_size, :backend, :device_name, :device_channels, :profile

      # Opens and starts the sound card.  +:channels+ is how many channels
      # #write takes (a mono output plays on both channels of a stereo
      # device).  +:sample_rate+ is the rate of the audio written (graphs and
      # Sessions run at it).  The sound card opens at +:device_rate+
      # (default: +:sample_rate+), or at its own rate if it can't; when its
      # rate differs from +:sample_rate+, the C extension resamples with
      # +:resample+ (see RESAMPLE_QUALITIES; :fastest sinc by default), or
      # with +resample: false+ doesn't, and #sample_rate is the card's rate.
      # +:set_device_rate+ lets CoreAudio change the card's system-wide rate
      # (macOS).  #device_rate is the card's rate.
      #
      # +:device+ is a device index or part of a device name (see .devices;
      # default: the system default).  +:profile+ is a latency profile from
      # PROFILES (:low, :default, :video, :safe), whose settings
      # +:buffer_size+ (the block size Session renders), +:period+ (the sound
      # card period in frames), and +:latency+ (the most audio queued ahead of
      # the sound card, in seconds) override.  +:backends+ is an Array of
      # backends to try (see .backends).
      #
      # +:cue+ is how many of the last channels are CUE (headphones)
      # channels (see Session::Cue): on JACK they are the ports cue_1,
      # cue_2, ... after out_1, out_2, ..., connected after them (to
      # physical playback 3-4 for `channels: 4, cue: 2`, if it exists).
      #
      # With +:adaptive+ (the default), the queue grows by half after each
      # dropout while audio is being written, up to the :safe profile's
      # queue, with a note on stderr; the write size and period stay.  After
      # SHRINK_AFTER seconds without dropouts (e.g. after stalls while YJIT
      # compiles at startup), it shrinks back by a third at a time, down to
      # where it started (see also #reset_queue).  A dropout right after a
      # shrink (the smaller queue wasn't enough) doubles that wait, up to
      # SHRINK_AFTER_MAX, so the queue settles instead of going back and
      # forth (#shrink_wait).  Profiles with a +hold:+ rule (:low) keep their
      # queue instead (QueueRule::Hold): +:hold+ overrides the profile's
      # settings (a Hash; true for the defaults, false for the growing
      # queue).  AUDIO_ADAPTIVE=0 fixes the queue either way.
      #
      # +:ask_period+: under PipeWire's JACK, an output whose writes are
      # smaller than the server's period asks for its write size as the
      # period (see Jack.ask_period; never on a real jackd), whatever the
      # profile; false (or AUDIO_ASK_PERIOD=0, which wins over the
      # argument) asks nothing.
      #
      # +:render_priority+: a Session rendering to this output gives its
      # render thread realtime scheduling (RenderPriority): on Linux below
      # the sound card thread's, on macOS the time-constraint policy; false
      # (or AUDIO_RENDER_PRIORITY=0, which wins over the argument) leaves it
      # at normal priority on Linux and at the user-interactive QoS class on
      # macOS.
      #
      # +:conceal+ chooses what plays when the queue runs dry anyway (see
      # Concealment.settings; AUDIO_CONCEAL wins): by default
      # (Concealment::DEFAULT) :repeat grains of the last audio played,
      # crossfaded and fading out, or :silence.
      # Underruns are counted either way.
      def initialize(
        channels: 2, sample_rate: 48000, device: nil, profile: nil, buffer_size: nil, latency: nil, period: nil,
        backends: nil, device_rate: nil, resample: :fastest, set_device_rate: false, adaptive: true, capture: 0, cue: 0,
        conceal: nil, hold: nil, ask_period: nil, render_priority: true
      )
        raise ArgumentError, 'Channels must be positive' if channels < 1
        raise ArgumentError, "cue: must be 0 to #{channels - 1} (got #{cue.inspect})" unless cue.is_a?(Integer) && cue >= 0 && (cue == 0 || cue < channels)

        profile = (ENV['AUDIO_PROFILE'] || profile || :default).to_s.delete_prefix(':').to_sym
        settings = PROFILES.fetch(profile) {
          raise ArgumentError, "Unknown audio profile #{profile.inspect} (#{PROFILES.keys.join(', ')})"
        }
        @profile = profile

        device = ENV['OUTPUT_DEVICE'] || ENV['DEVICE'] || device
        requested_rate = Integer(ENV['AUDIO_SAMPLE_RATE'] || sample_rate)
        latency = Float(ENV['AUDIO_LATENCY'] || latency || settings[:latency])
        period = Integer(ENV['AUDIO_PERIOD'] || period || settings[:period] || 0)
        backends = self.class.backends(backends)

        @channels = channels
        @cue_channels = cue
        @buffer_size = Integer(ENV['AUDIO_BUFFER'] || buffer_size || settings[:buffer_size])
        @requested_rate = requested_rate

        device_rate = Integer(ENV['AUDIO_DEVICE_RATE'] || device_rate || 0)
        resample = ENV['AUDIO_RESAMPLE'] || resample
        resample = :off if resample == false || resample.nil?
        resample = resample.to_s.delete_prefix(':').to_sym
        quality = RESAMPLE_QUALITIES.fetch(resample) {
          raise ArgumentError, "Unknown resampler #{resample.inspect} (#{RESAMPLE_QUALITIES.keys.join(', ')})"
        }
        set_device_rate = ENV.key?('AUDIO_SET_DEVICE_RATE') ? ENV['AUDIO_SET_DEVICE_RATE'] == '1' : set_device_rate
        @adaptive = ENV.key?('AUDIO_ADAPTIVE') ? ENV['AUDIO_ADAPTIVE'] != '0' : adaptive
        @concealment = Concealment.settings(ENV['AUDIO_CONCEAL'].to_s.empty? ? conceal : nil)
        hold = settings[:hold] if hold.nil?
        hold = settings[:hold] || {} if hold == true
        @hold = hold ? hold.to_h : nil
        @ask_period = ENV['AUDIO_ASK_PERIOD'] == '0' ? false : ask_period != false
        @render_priority = render_priority != false
        @render_scheduling = nil
        @render_refused = nil

        # A mono output still opens two channels, so mono plays on both
        # speakers (and on both JACK playback ports).
        @device_channels = channels == 1 ? 2 : channels
        queue = [(latency * requested_rate).round, @buffer_size * 2, 64].max

        max_queue = @adaptive ? [max_adaptive_queue(requested_rate), queue].max : 0
        init_routes
        @asking = false
        @period_warned = false

        # What #reopen opens again (see Reconnector)
        @open_settings = {
          backends: backends, device: device, requested_rate: requested_rate, device_rate: device_rate, period: period,
          queue: queue, capture: capture, quality: quality, set_device_rate: set_device_rate, max_queue: max_queue, cue: cue,
        }
        @jack_names = nil
        @jack_generation = nil
        @fallback = false
        @playback = nil
        @dropout_log = DropoutLog.new
        @underruns_seen = 0
        @last_write = nil
        @last_exit = nil
        @busy = 0.0
        @busy_frames = 0
        @load = nil
        open_playback(nil)

        if @playback.resampling?
          warn "#{@device_name} runs at #{@device_rate.round} Hz; resampling from #{requested_rate} Hz (#{resample})"
        elsif @sample_rate != requested_rate
          warn "#{@device_name} runs at #{@sample_rate.round} Hz instead of #{requested_rate} Hz"
        end

        self.class.track(self, true)
      end

      # Queues audio for playback: an Array with one Numo::NArray per
      # channel, all the same length.  Waits (without the GVL) while the
      # queue is full.  Returns the number of frames written.
      def write(data)
        raise "Expected #{@channels} channels, got #{data.length}" unless data.length == @channels
        entered = clock
        pb = @playback
        frames = begin
          pb.write(data)
        rescue IOError, FastAudio::Error
          # (Reconnector reopened the output while this write waited on the
          # old device: write to the new one)
          raise if pb.equal?(@playback)
          @playback.write(data)
        end
        follow_period if @jack && FastAudio.jack_period_changes != @period_changes
        # (before #adapt, which may lengthen the queue that ran dry)
        @dropout_log.wrote(entered, clock, @playback.underruns, @playback.queue_limit / @device_rate.to_f)
        adapt(entered, frames) if @adaptive
        warn_repeats if !Jack.audio_repeats_reported && @playback.repeated != 0
        frames
      end

      # The underrun concealment settings (see +:conceal+ and Concealment).
      attr_reader :concealment

      # Marks everything written so far as the end of the audio: if the
      # queue runs dry right after it, the silence is intended and isn't
      # concealed (see Concealment).  Writing more clears the mark.  Session
      # calls it before closing; call it when pausing writes on purpose.
      def end_stream
        @dropout_log.pause
        @playback.end_stream
        nil
      end

      # True if the queue grows after underruns (see +:adaptive+).
      def adaptive?
        @adaptive
      end

      # Session may write any number of frames per call.
      def strict_buffer_size?
        false
      end

      # Seconds from a sample being written to it reaching the sound card's
      # output (the queue plus the sound card's own buffer).  Changes as the
      # queue fills and drains.
      def latency
        (@playback.stats[:queued] + @device_buffer) / @device_rate
      end

      # True if written audio is resampled to the sound card's rate.
      def resampling?
        @playback.resampling?
      end

      # Frames queued ahead of the sound card at most, at the card's rate
      # (see +:latency+).  #stats frame counts are at the card's rate too.
      def queue_limit
        @playback.queue_limit
      end

      # The most frames an adaptive output's queue grows to (see
      # +:adaptive+).
      def max_queue
        @playback.max_queue
      end

      # Puts an adaptive output's queue back where it started (it also
      # shrinks back on its own after #shrink_wait seconds without
      # dropouts), and the wait back to SHRINK_AFTER.
      def reset_queue
        @playback.queue_limit = @base_queue
        @rule.reset(clock)
        nil
      end

      # Seconds without dropouts before an adaptive output's grown queue
      # shrinks by a third: SHRINK_AFTER, doubled after each dropout that
      # followed a shrink (up to SHRINK_AFTER_MAX).  A held queue (+:hold+)
      # comes back after its +recover+ seconds.
      def shrink_wait
        @rule.state[:shrink_wait]
      end

      # The queue's size for the profile (device frames; at least two of
      # the server's periods), where an adaptive queue comes back to.
      def base_queue
        @base_queue
      end

      # The most a held queue (+:hold+) rises to, in device frames (nil for
      # a growing queue: #max_queue).
      def queue_ceiling
        @rule.is_a?(QueueRule::Hold) ? @rule.ceiling : nil
      end

      # The writer's load over its last half second: time spent outside
      # #write (rendering, waiting for Ruby's lock) over the audio written,
      # so 1.0 means the writer only just keeps up (nil before a window).
      def writer_load
        @load
      end

      # The sound card's period (frames per callback).
      def period
        @period
      end

      # The adaptive queue's state, for readers on other threads (e.g.
      # DropoutProbe): :queue_limit and :base_queue (device frames),
      # :shrink_wait (seconds), :last_adapt (:grow, :shrink, or nil; a held
      # queue's :steady, :raised, :capped), :last_change (MB::U.clock_now
      # of the queue's last change or dropout), :rule (:grow or :hold), and
      # for a held queue :mode, :ceiling (frames), and :load (#writer_load).
      def adapt_state
        { queue_limit: @playback.queue_limit, base_queue: @base_queue, adaptive: @adaptive, **@rule.state }
      end

      # The dropout trace (FastAudio::Playback#trace_start; read by
      # DropoutProbe): every write and counted underrun leaves a record of
      # its times and the queue, drained by #trace_drain.  Clock reads and
      # stores only on the writing and device threads.
      def trace_start(writes = 8192, gaps = 1024)
        @playback.trace_start(writes, gaps)
      end

      def trace_stop
        @playback.trace_stop
      end

      # [writes, gaps] since the last drain (see FastAudio::Playback#trace_drain).
      def trace_drain
        @playback.trace_drain
      end

      # The trace's counters, or nil before #trace_start.
      def trace_stats
        @playback.trace_stats
      end

      # Statistics from the C extension: :queued, :frames_written,
      # :frames_played (the sound card's clock, including silence), and
      # :underruns (times the audio ran out while the sound card needed it,
      # counted once per gap), :concealed (frames filled by underrun
      # concealment) and :concealed_gaps (see Concealment).
      def stats
        @playback.stats
      end

      def frames_written
        stats[:frames_written]
      end

      def frames_played
        stats[:frames_played]
      end

      def underruns
        stats[:underruns]
      end

      # The interleaved frames played so far, if +:capture+ was given (for
      # specs): an Array of SFloat channels.
      def captured
        data = @playback.captured
        return nil if data.nil?
        frames = Numo::SFloat.from_binary(data).reshape(true, @device_channels)
        @device_channels.times.map { |c| frames[true, c].dup }
      end

      # Stops the sound card.  Safe to call more than once.
      def close
        @playback.close
        if @asking
          @asking = false
          Jack.release_period(self)
        end
        self.class.track(self, false)
        nil
      end

      # The period the shared JACK client asked the server for while this
      # output takes part in the request (see +:ask_period+ and
      # Jack.ask_period: the smallest write of the outputs open), or nil.
      def asked_period
        @asking ? Jack.asked_period : nil
      end

      # True if this output takes part in the period request when the
      # server's period is larger than its writes (see +:ask_period+).
      def ask_period?
        @ask_period
      end

      # True unless opened with +render_priority: false+ (see
      # RenderPriority, which also reads AUDIO_RENDER_PRIORITY).
      def render_priority?
        @render_priority
      end

      # How the render thread writing to this output is scheduled, in
      # words (RenderPriority.apply sets it; `latency` prints it), or nil
      # before a render thread has started.
      attr_accessor :render_scheduling

      # What the render thread got instead where realtime was asked for and
      # refused ("nice -10", "normal priority"; RenderPriority.apply sets
      # it before #render_scheduling), else nil: DeviceReport's one dim
      # line in the console says so and how to allow it.
      attr_accessor :render_refused

      # The sound card thread's scheduling, read inside its callback
      # ([:fifo, 88], [:other, 0]; on macOS [:time_constraint, 2667] or
      # [:qos, :user_interactive]; nil before the first callback or while
      # closed; FastAudio::Playback#audio_thread_scheduling).
      def audio_thread_scheduling
        pb = @playback
        pb && !pb.closed? ? pb.audio_thread_scheduling : nil
      end

      def closed?
        @playback.closed?
      end

      # True if the sound card stopped by itself (unplugged, its server gone,
      # or the JACK server dropped the shared client): #write raises
      # FastAudio::Error until #reopen (Reconnector does that).
      def stopped?
        @playback.stopped?
      end

      # True if the device stopped pulling for its stall timeout while
      # #write waited for room (#stopped? too; miniaudio devices, which
      # don't always say when they stop: see FastAudio::Playback#stalled?).
      def stalled?
        @playback.stalled?
      end

      # The device this output was asked for by name or index (+:device+ or
      # OUTPUT_DEVICE), or nil for the default device.
      def named_device
        d = @open_settings[:device]
        d.nil? || d.to_s.strip.empty? || d.to_s == 'default' ? nil : d
      end

      # True if a `reconnect` typed while #named_device was gone opened the
      # default device instead (see #reopen).
      def fallback?
        @fallback
      end

      # True if #named_device is in the device list again (a miniaudio
      # output on its fallback; see #reopen), or for JACK if ports match
      # its name (JackRoutes#connect_by_rule).
      def named_device_present?
        return false unless named_device
        return !Jack.targets(named_device, output: true).empty? if @jack

        self.class.device_index(named_device, backends: @open_settings[:backends])
        true
      rescue NoSuchDevice, FastAudio::Error
        false
      end

      # Stops the device as if it went away, so Reconnector reopens it (the
      # console's `reconnect` moving an output on its fallback back to its
      # named device).
      def stop_device
        @playback.stop_device
        nil
      end

      # True if this output has to #reopen to play again: its device
      # stopped, or (JACK) its ports went with a shared client that the
      # server dropped (Reconnector).
      def reconnect_needed?
        return true if @playback.stopped?
        @jack && (Jack.lost? || @jack_generation != Jack.generation)
      end

      # Opens the sound card again with the same settings (Reconnector,
      # after the device or its server went away): on JACK the same ports
      # on the shared client (which must be open again; their connections
      # are Reconnector's), else the same device (by name or index, or the
      # default) on the backend that opened.  The queue starts over at the
      # profile's size.  Raises FastAudio::Error (or Unavailable) if it
      # can't open yet, leaving the stopped output as it was.  Returns
      # self.
      #
      # An output asked for by name (#named_device) waits for that device:
      # the reopen fails while it is gone, and an output that fell back to
      # the default device tries its named device first.  With +:fallback+
      # (the console's `reconnect`, the maintainer's choice of 2026-12-06:
      # "wait, unless I type reconnect"), a named device that is still gone
      # opens the default device instead (#fallback?), keeping the name for
      # the next reopen.
      def reopen(fallback: false)
        old = @playback
        if @asking
          @asking = false
          Jack.release_period(self)
        end
        begin
          open_playback(@jack ? @jack_names : nil, reopen: true)
          @jack ? routes_reopened : (@fallback = false)
        rescue NoSuchDevice, FastAudio::Error
          raise unless fallback && !@jack && named_device
          open_playback(nil, reopen: true, device: nil)
          @fallback = true
        end
        old.close
        self
      end

      # The full names of this output's ports on the shared JACK client (see
      # MB::Sound::Jack), or nil if it isn't a JACK output.
      def jack_ports
        @playback.jack_ports
      end

      # For JACK outputs, where the next JACK cycle starts, as the latest
      # one left it: a Hash with its :frame_time (JACK's 32-bit frame
      # counter), the queue's :read_pos and :write_pos (device-rate frames
      # since opening), and the device clock (:frames_played).  Queued
      # frame +x+ plays at JACK frame `frame_time + (x - read_pos)` (until
      # the queue runs short), the time base of JACK MIDI input (see
      # MIDI::LiveSource).  nil for other backends.
      def jack_clock
        @playback.jack_clock
      end

      # The FastAudio::Playback of a JACK output (nil for other backends),
      # for timed MIDI that follows its queue
      # (FastAudio::JackMIDIOutput#write_after, MIDI::Destination).
      def jack_playback
        @backend == :jack ? @playback : nil
      end

      # For JACK outputs, the JACK frame time (32 bits, wrapping) at which
      # the frame +ahead+ frames past the queue's write position (0: the
      # next frame #write queues) reaches the ports, by the latest cycle's
      # clock (see #jack_clock), without allocating; nil for other backends
      # and before the first cycle.  +ahead+ is at the card's rate.  A
      # prediction for frames not queued yet: a cycle that runs short before
      # them moves them (timed MIDI output uses #jack_playback instead).
      def jack_frame_of(ahead)
        @playback.jack_frame_of(ahead)
      end

      def inspect
        rate = resampling? ? "#{@sample_rate.round}Hz->#{@device_rate.round}Hz" : "#{@sample_rate.round}Hz"
        "#<#{self.class.name} #{@backend} #{@device_name.inspect} #{@channels}ch #{rate} #{@profile}#{' closed' if closed?}>"
      end
      alias to_s inspect

      private

      # Opens the sound card with the settings #initialize worked out
      # (@open_settings) and sets what follows from it.  +jack_names+
      # (#reopen) are the JACK ports to register again: the reopen stays on
      # JACK and connects nothing (Reconnector makes the old connections
      # again); nil (a new output) names new ports, connects them once, and
      # falls back to the next backend if no JACK server answers.
      # +:reopen+ leaves stderr alone (see .opening); +:device+ is the device
      # to open (the named one, or nil for the default: #reopen's fallback).
      def open_playback(jack_names, reopen: false, device: @open_settings[:device])
        s = @open_settings
        backends = s[:backends]
        cue = s[:cue]
        playback = nil

        if backends&.first == :jack
          # Ports on the shared JACK client (see MB::Sound::Jack), falling
          # back to the other backends if no JACK server answers
          begin
            names = jack_names || Jack.port_names('out', @device_channels - cue)
            names += Jack.port_names('cue', cue) if cue > 0 && jack_names.nil?
            # (before the playback opens, so it starts at the period it
            # gets; Jack.ask_period waits briefly for PipeWire's answer)
            jack_rate = Jack.info&.dig(:sample_rate).to_i
            ask_frames = jack_rate > 0 ? (@buffer_size * jack_rate / s[:requested_rate].to_f).round : @buffer_size
            @asking = @ask_period && Jack.asking?(ask_frames)
            Jack.ask_period(self, ask_frames) if @asking
            playback = FastAudio::Playback.new(
              backends, -1, self.class.client_name, @channels, @device_channels, s[:requested_rate], 0, 0,
              s[:queue], s[:capture], s[:quality], false, s[:max_queue], names, @concealment
            )
          rescue FastAudio::Error => e
            Jack.release_period(self) if @asking
            @asking = false
            raise if jack_names
            backends = backends.drop(1)
            raise if backends.empty?
            s[:backends] = backends # (a reopen tries what opened)
            warn "JACK: #{e.message}; trying #{backends.join(', ')}"
          end
        end

        playback ||= begin
          open = -> {
            FastAudio::Playback.new(
              backends, self.class.device_index(device, backends: backends), self.class.client_name,
              @channels, @device_channels, s[:requested_rate], s[:device_rate], s[:period], s[:queue], s[:capture],
              s[:quality], s[:set_device_rate], s[:max_queue], nil, @concealment
            )
          }
          # (a reopen runs on Reconnector's thread, where capturing the
          # process's stderr would break other threads' writes to it)
          reopen ? open.call : self.class.opening(kind: :output, &open)
        end
        @playback = playback
        @dropout_log.reset(0)
        @underruns_seen = 0
        @last_write = nil
        @last_exit = nil
        @busy = 0.0
        @busy_frames = 0
        @load = nil

        @sample_rate = playback.sample_rate.to_f
        @device_rate = playback.device_rate.to_f
        @backend = playback.backend
        @device_name = playback.device_name
        @period = playback.period
        @device_buffer = @period * playback.periods
        @jack = @backend == :jack
        @period_changes = @jack ? FastAudio.jack_period_changes : nil
        @jack_names = @jack ? playback.jack_ports.map { |n| n.split(':', 2).last } : nil
        @jack_generation = @jack ? Jack.generation : nil
        # (a new JACK output connects by its rule; a reopen connects nothing
        # here: Reconnector remakes the old connections, and #check_routes
        # the rule's)
        open_routes(device) if @jack && jack_names.nil?

        # The queue the profile asked for, at the card's rate (the playback
        # keeps at least two periods; #follow_period recomputes from it)
        @wanted_queue = (s[:queue] * @device_rate / s[:requested_rate]).ceil
        @base_queue = playback.queue_limit
        rule = { base: @base_queue, max: playback.max_queue, rate: @device_rate, profile: @profile, say: ->(text, severity) { say(text, severity) } }
        @rule = @hold && @adaptive ? QueueRule::Hold.new(settings: @hold, **rule) : QueueRule::Grow.new(**rule)
        nil
      end

      # The largest queue (frames at +rate+) an adaptive output grows to: the
      # :safe profile's.
      def max_adaptive_queue(rate)
        (PROFILES[:safe][:latency] * rate).round
      end

      # Seconds of audio per writer load window (see #writer_load).
      LOAD_WINDOW = 0.5

      # Tells the queue's rule (QueueRule) about this write, which
      # +entered+ #write at MB::U.clock_now and queued +frames+, and sets
      # the queue limit it returns: the dropouts since the last write while
      # something was writing (a gap between writes, e.g. between sounds
      # played with MB::Sound.play, isn't counted), and the writer's load
      # (time outside #write over the audio written, per LOAD_WINDOW).
      # Allocates nothing unless the queue changes or a message is said.
      def adapt(entered, frames)
        underruns = @playback.underruns
        now = clock
        # (the most the queue and the card hold, not #latency's current
        # fill: no stats Hash per write)
        active = @last_write && now - @last_write < (@playback.queue_limit + @device_buffer) / @device_rate + 0.1

        if active && @last_exit
          @busy += entered - @last_exit
          @busy_frames += frames
          if @busy_frames >= LOAD_WINDOW * @device_rate
            @load = @busy * @device_rate / @busy_frames
            @busy = 0.0
            @busy_frames = 0
          end
        else
          @busy = 0.0
          @busy_frames = 0
        end

        limit = @playback.queue_limit
        to = @rule.step(now: now, dropouts: underruns - @underruns_seen, active: active, limit: limit, load: active ? @load : nil)
        @playback.queue_limit = to if to && to != limit # (clamped to two periods and max_queue)

        @underruns_seen = underruns
        @last_write = now
        @last_exit = now
      end

      # The JACK server's period changed (another client's request, ours,
      # or the server's own; FastAudio.jack_period_changes): the playback,
      # #period, #latency, and the queue follow it (the queue's size for
      # the profile is at least two periods; a queue at its size stays at
      # it).  On the writer's thread, once per change.
      def follow_period
        @period_changes = FastAudio.jack_period_changes
        n = Jack.info&.dig(:buffer_size).to_i
        return if n <= 0 || n == @period

        was = @playback.queue_limit
        begin
          @playback.period = n # (raises the queue to two periods if needed)
        rescue ArgumentError => e
          # (a fixed queue's small ring: AUDIO_ADAPTIVE=0 and a period that
          # grew past half of it; the server's pulls run it dry until the
          # output reopens)
          warn "Audio out: #{e.message}; `latency` (or a new output) reopens it" unless @period_warned
          @period_warned = true
          return
        end
        @period = n
        @device_buffer = n * @playback.periods
        @base_queue = [@wanted_queue, 2 * n].max.clamp(nil, @playback.max_queue)
        to = @rule.rebase(@base_queue, was, max: @playback.max_queue)
        @playback.queue_limit = to if to && to != @playback.queue_limit
      end

      # The time for the queue's rule and the writer's load
      # (MB::U.clock_now; specs give a virtual clock).
      def clock
        MB::U.clock_now
      end

      # Says +text+ (from the queue's rule): :warn lines through warn (the
      # messages pane opens for them while a screen is up), :note lines
      # dimmed (Internal.device_note).
      def say(text, severity = :warn)
        severity == :note ? Internal.device_note(text) : warn(text)
      end

      def warn_repeats
        n = @playback.repeated
        Jack.warn_audio_repeats("audio output #{jack_ports&.join(', ')}", "played #{n} repeated cycle#{'s' unless n == 1} once")
      end
    end
  end
end
