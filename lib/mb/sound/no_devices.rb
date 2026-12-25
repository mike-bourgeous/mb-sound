require 'socket'

module MB
  module Sound
    # Shuts every way from this process to a device (save-reads-back-1): MIDI
    # ports, sound cards, JACK, the MIDI bridge, a control surface, a clock to a
    # synth.  For a process that makes a set again only to look at it
    # (GraphIO::ReadBack): the one it was saved from has the devices, and a
    # synth gets All Sound Off from the second process that opened it.
    #
    #     NoDevices.shut!   # for good: nothing opens them again in this process
    #
    # A Ruby process reaches a device in four ways, and each is shut where
    # everything above it passes through, not at the places that open one:
    #
    # - the two native modules that hold the device code (FastAudio: miniaudio
    #   and JACK; FastMIDI: RtMidi).  Everything they define is refused but
    #   what HARMLESS names, so a function or class added to them later is
    #   refused until someone says it opens nothing;
    # - sockets (the MIDI bridge);
    # - other processes (ffmpeg on a sound card, pw-dump, a player).  A file
    #   read through FFMPEGInput is the one that runs;
    # - native code elsewhere: no_devices_spec.rb fails when a third extension,
    #   a gem, or a device file (/dev/...) in lib/ could reach one.
    #
    # Where the library asks which devices there are, the answer is none, and a
    # MIDI input opens as one nobody plays, so that what is built on them is
    # built as on a machine with nothing plugged in.
    module NoDevices
      # What each native module may still do: what this process has (never a
      # device here), and plain arithmetic.
      HARMLESS = {
        FastAudio: %i[enabled_backends thread_scheduling jack_info jack_frame_time jack_period_changes jack_close jack_lost? jack_generation
                      jack_graph_changes jack_wait_graph jack_wake_graph jack_remembered jack_forget timed_midi_probe Concealer],
        FastMIDI: %i[compiled_apis timing_message?],
      }.freeze

      # What is answered instead of asking the machine.
      ANSWERS = {
        FastAudio: { jack_server?: false, devices: { backend: :null, playback: [].freeze, capture: [].freeze }.freeze },
        FastMIDI: { input_ports: [].freeze, output_ports: [].freeze },
      }.freeze

      # The environment that chooses a device, and what it is here.
      ENVIRONMENT = { 'OUTPUT_TYPE' => 'null', 'INPUT_TYPE' => 'null', 'MIDI_API' => nil, 'MIDI_DEVICE' => nil, 'AUDIO_BACKEND' => nil }.freeze

      # What a refusal says.
      WHY = 'this process opens no devices (MB::Sound::NoDevices)'.freeze

      # Refused at a socket or a process, as the system refuses one.
      class Refused < Errno::EACCES
        def initialize(what) = super("#{WHY}: #{what}")
      end

      @shut = false

      class << self
        # Shuts them, for as long as this process runs.
        def shut!
          return if @shut

          @shut = true
          ENVIRONMENT.each { |k, v| ENV[k] = v }
          shut_native(:FastAudio, FastAudio)
          shut_native(:FastMIDI, FastMIDI)
          [UNIXSocket, IPSocket, Socket, UDPSocket, UNIXServer, TCPSocket, TCPServer].each { |c| c.prepend(Sockets) }
          shut_processes
          nil
        end

        def shut? = @shut

        # Runs the block (a set made again to look at it): a device that isn't
        # there is no news in it.
        def unsaid
          was = Thread.current[:mb_sound_devices_unsaid]
          Thread.current[:mb_sound_devices_unsaid] = true
          yield
        ensure
          Thread.current[:mb_sound_devices_unsaid] = was
        end

        # True where a missing device isn't told.
        def unsaid? = @shut || Thread.current[:mb_sound_devices_unsaid] == true

        # Runs the block, which may start ffmpeg or ffprobe on +path+, a file.
        def reading(path, format)
          return yield unless @shut
          raise Refused, "ffmpeg on #{path.inspect}" if format || !File.file?(path)

          was = Thread.current[:mb_sound_reads_file]
          Thread.current[:mb_sound_reads_file] = true
          begin
            yield
          ensure
            Thread.current[:mb_sound_reads_file] = was
          end
        end

        # Raises for a process that isn't reading a file (see .reading).
        def check_process(what)
          raise Refused, "a process (#{what})" unless Thread.current[:mb_sound_reads_file]
        end

        private

        def shut_native(name, mod)
          harmless = HARMLESS.fetch(name)
          answers = ANSWERS.fetch(name)
          error = mod::Error
          mod.singleton_class.prepend(Module.new {
            (mod.singleton_methods(false) - harmless).each do |m|
              define_method(m) { |*| answers.fetch(m) { raise error, "#{WHY}: #{m}" } }
            end
          })
          mod.constants.each do |c|
            k = mod.const_get(c)
            next unless k.is_a?(Class) && !(k <= Exception) && !harmless.include?(c)

            quiet = c == :Input
            k.singleton_class.prepend(Module.new {
              define_method(:new) { |*| quiet ? Unplayed.new : raise(error, "#{WHY}: #{c}") }
              define_method(:allocate) { raise error, "#{WHY}: #{c}" }
            })
          end
        end

        def shut_processes
          Process.singleton_class.prepend(Module.new {
            %i[spawn exec daemon _fork].each { |m| define_method(m) { |*a, **o, &b| NoDevices.check_process(m); super(*a, **o, &b) } }
          })
          IO.singleton_class.prepend(Module.new { def popen(*a, **o, &b) = (NoDevices.check_process('popen'); super) })
          kernel = Module.new {
            %i[spawn system exec `].each { |m| define_method(m) { |*a, **o, &b| NoDevices.check_process(m); super(*a, **o, &b) } }
            private(*%i[spawn system exec `])
          }
          Kernel.prepend(kernel)
          Kernel.singleton_class.prepend(kernel)
          require 'pty'
          PTY.singleton_class.prepend(Module.new { %i[spawn getpty].each { |m| define_method(m) { |*| raise Refused, m.to_s } } })
        end
      end

      # Prepended to the socket classes: none connects or listens.
      module Sockets
        def initialize(*) = raise(Refused, self.class.name)
      end

      # A FastMIDI::Input nobody plays.
      class Unplayed
        def initialize
          @wake, @end = IO.pipe
        end

        def read = []
        def read_into(_list) = 0
        def wake_fd = @wake.fileno
        def dropped = 0
        def timing_dropped = 0
        def max_message = 65536
        def timing=(_on)
        end
        def timing? = false
        def api = :none
        def ports = []
        def closed? = @wake.closed?
        def close
          [@wake, @end].each { |io| io.close unless io.closed? }
        end
      end
      private_constant :Unplayed, :Sockets
    end
  end
end
