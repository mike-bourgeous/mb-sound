module MB
  module Sound
    # The process's one JACK client (FastAudio's shared client; see
    # ext/mb/sound/fast_audio/mb_jack.h): DeviceOutput, DeviceInput,
    # MIDI::Input, and MIDI::Output put their ports on it whenever JACK is
    # the backend, so a script's outputs, inputs, and MIDI ports are all on
    # one JACK (and PipeWire) node, added at any time, as with the old
    # JackFFI.  Port names follow JackFFI's: out_1, out_2, ... for audio
    # outputs, in_1, ... for audio inputs (numbered across the client), and
    # midi_in/midi_out for MIDI.
    #
    # New audio ports are connected once (to the physical ports, or to ports
    # whose names contain OUTPUT_DEVICE/INPUT_DEVICE; 'none' for no
    # connections); later rewiring (qjackctl, qpwgraph, session managers) is
    # left alone.
    module Jack
      # Seconds .ask_period waits for the server to take a new period.
      ASK_WAIT = 0.25

      # Environment variables through which the user (or the system: Ubuntu
      # Studio exports PIPEWIRE_QUANTUM from /etc/profile.d into every login
      # session) asks PipeWire's JACK for a quantum, "frames/rate": a
      # force (PIPEWIRE_QUANTUM: node.force-quantum) or a request
      # (PIPEWIRE_LATENCY: node.latency).  See USER_PERIOD_POLICY.
      USER_PERIOD_ENV = %w[PIPEWIRE_QUANTUM PIPEWIRE_LATENCY].freeze

      # What a quantum in USER_PERIOD_ENV means for .ask_period
      # (pw-quantum-1, the maintainer's pick of 2026-12-06): :smaller asks
      # anyway when the output wants fewer frames than the variable names
      # (the variable is often inherited, not chosen: `latency :low` wins),
      # and leaves the variable alone when it names the same or fewer;
      # :respect asks nothing while one is set (the policy before); :ignore
      # asks as if none were set.  A node quantum in PIPEWIRE_PROPS, or a
      # variable whose value isn't "frames[/rate]", always counts as the
      # user's choice.
      USER_PERIOD_POLICY = :smaller

      # How many connections this process removed .disconnect remembers
      # (see .unlinked_by_us?; the oldest are forgotten first).
      OWN_UNLINKS = 256

      @own_unlinks = {} # ([port, other port] => true, in removal order)
      @own_unlinks_lock = Mutex.new

      class << self
        # Opens the shared client (named DeviceOutput.client_name) if needed,
        # raising FastAudio::Error if no JACK server answers.  The client
        # closes at exit (ExitClose, after the Sessions and outputs using
        # it): a process that exited with it open stalled a --sync server
        # for 5 s (ten client timeouts), every other client with it.
        def open
          ExitClose.register(self)
          FastAudio.jack_open(DeviceOutput.client_name)
        end

        # True if the shared client is open.
        def open?
          !FastAudio.jack_info.nil?
        end

        # True if the shared client was open and its server went away
        # (shut down, restarted, or dropped the client): its ports are
        # gone until MB::Sound::Reconnector opens a new client.
        def lost?
          FastAudio.jack_lost?
        end

        # Opens a new shared client after its server went away (one
        # attempt, without .open's few seconds of retries; libjack's
        # messages are silenced while it opens), raising FastAudio::Error
        # if no server answers.  For MB::Sound::Reconnector,
        # which reopens the ports that were on the old client and makes
        # their connections again (.remembered_connections).
        def reopen
          ExitClose.register(self)
          FastAudio.jack_close if lost?
          @asked = nil # (the server forgot the period it was asked for)
          FastAudio.jack_open(DeviceOutput.client_name, false)
          nil
        end

        # How many times the shared client has opened in this process
        # (FastAudio.jack_generation): ports opened under an earlier count
        # went away with their client.
        def generation
          FastAudio.jack_generation
        end

        # The connections of the shared client's ports as the server
        # announced them (made by this process, qpwgraph, or anyone else),
        # as [[our port (no client prefix), the other port (full name),
        # true if ours is the output], ...]: kept through a server that
        # went away (FastAudio.jack_remembered).
        def remembered_connections
          FastAudio.jack_remembered
        end

        # The shared client's name (JACK may add a suffix if the name was
        # taken), or nil if it isn't open.
        def client_name
          FastAudio.jack_info&.dig(:client_name)
        end

        # The shared client's :client_name, :sample_rate, :buffer_size,
        # :cycles, :skipped_cycles, and :repeated_cycles, or nil if it isn't
        # open.  An asynchronous server (jackd without --sync) skips cycles
        # for a client that is late, losing what other clients sent it then,
        # or calls it twice for one cycle (MIDI::Input drops the repeated
        # messages, DeviceInput the repeated audio, and DeviceOutput plays
        # the repeated cycle's period once).
        def info
          FastAudio.jack_info
        end

        # True once an audio output or input has warned about a repeated
        # JACK cycle (see #warn_audio_repeats).
        attr_accessor :audio_repeats_reported

        # Says once per process that JACK ran a cycle twice for an audio
        # output or input (+what+, e.g. 'audio output rspec:out_1'), which
        # +handled+ the repeat (e.g. 'played 3 repeated cycles once').
        # Called by DeviceOutput#write and DeviceInput#read.
        def warn_audio_repeats(what, handled)
          return if audio_repeats_reported

          self.audio_repeats_reported = true
          skipped = info&.dig(:skipped_cycles)
          warn "JACK ran a cycle twice for #{what}: the server is asynchronous and this client " \
            "was late, so it #{handled}.  The #{skipped || 'unknown number of'} cycles it skipped " \
            'are gaps in the audio.  `jackd --sync` or a lighter load avoids this ' \
            '(MB::Sound::Jack.info counts them).'
        end

        # Closes the shared client (its outputs and inputs stop; PipeWire
        # forgets the period it asked for with the client's node).
        def close
          FastAudio.jack_close
          @asks&.clear
          @asked = nil
        end

        # True if the process's libjack is PipeWire's (pipewire-jack, loaded
        # from PipeWire's folder through pw-jack or its ld.so drop-in, e.g.
        # .../pipewire-0.3/jack/libjack.so.0; it talks only to PipeWire,
        # while jackd2's talks only to jackd).  Read from /proc/self/maps
        # once libjack is loaded (false before, and on systems without
        # /proc).
        def pipewire?
          return @pipewire unless @pipewire.nil?

          lib = library
          return false if lib.nil?
          @pipewire = lib.include?('pipewire')
        end

        # The path of the libjack the process loaded, or nil.
        def library
          return nil unless RUBY_PLATFORM.include?('linux') && File.readable?('/proc/self/maps') # (Linux; not ProcessStats: the audio I/O boundary)

          File.foreach('/proc/self/maps') do |l|
            path = l.split(' ', 6)[5]&.strip
            return path if path && File.basename(path).start_with?('libjack.so')
          end
          nil
        rescue SystemCallError
          nil
        end

        # Asks the server for +frames+ per cycle on behalf of +owner+ (a
        # DeviceOutput, which calls .release_period when it closes), if the
        # client is under PipeWire's JACK (.pipewire?) and the environment
        # doesn't settle the quantum (.asking?: a USER_PERIOD_ENV quantum of
        # +frames+ or fewer, or node.latency/node.force-quantum in
        # PIPEWIRE_PROPS; a larger inherited quantum is asked over, by
        # USER_PERIOD_POLICY).  The request
        # is the smallest that open owners asked for, made once the server's
        # period is larger than an owner's (and followed while any owner
        # asks: `latency :default` after `latency :low` asks for 512 again);
        # with no owner left it is taken back.  Waits up to ASK_WAIT for the
        # server to take a new request.  Returns the frames asked for, or
        # nil when nothing was asked (not PipeWire, the environment's setting,
        # or the server's period already small enough).
        #
        # Under PipeWire the request is jack_set_buffer_size, which
        # pipewire-jack turns into node.force-quantum on this client's node
        # alone (while it is active; checked against PipeWire 1.4.2, and its
        # source since 0.3.65): a client's node.latency request (what
        # PIPEWIRE_LATENCY sets) is read only when the client opens, and
        # PipeWire ignores it while another JACK client runs, since every
        # pipewire-jack client locks the quantum by default.  Real jackd
        # servers are never asked: jack_set_buffer_size changes every
        # client's period there, with a glitch.
        def ask_period(owner, frames)
          return nil unless asking?(frames)

          (@asks ||= {})[owner.object_id] = Integer(frames)
          apply_period
        end

        # Forgets +owner+'s request (see .ask_period); takes the request
        # back when no owner is left.  Returns the frames still asked for,
        # or nil.  When the request changes to another owner's (`latency
        # :safe` after :default: the new output opens before the old one
        # closes, so 800 is asked here), it waits for the server as
        # .ask_period does, so what the console prints next is the new
        # period (pipewire-docker-1: the line after `latency :safe` showed
        # the old one until the next sound).
        def release_period(owner)
          return nil unless @asks&.delete(owner.object_id)
          apply_period
        end

        # The frames the client asked the server for (see .ask_period), or
        # nil.
        def asked_period
          @asked
        end

        # True if .ask_period would ask for +frames+ (nil: any request):
        # PipeWire's JACK, and nothing in the environment that
        # USER_PERIOD_POLICY lets win (see .user_period).
        def asking?(frames = nil)
          return false unless open? && pipewire?
          return false if ENV['PIPEWIRE_PROPS'].to_s.match?(/node\.(latency|force-quantum)/)

          name, value, q = user_period
          return true if name.nil? || USER_PERIOD_POLICY == :ignore
          return false if USER_PERIOD_POLICY == :respect || q.nil?
          frames.nil? || Integer(frames) < q
        end

        # The first quantum setting of USER_PERIOD_ENV in the environment,
        # as [name, value, frames] (frames nil when the value isn't
        # "frames[/rate]"), or nil when none is set.
        def user_period
          USER_PERIOD_ENV.each do |k|
            v = ENV[k].to_s.strip
            next if v.empty?
            q = v[%r{\A(\d+)(?:/\d+)?\z}, 1]&.to_i
            return [k, v, q&.positive? ? q : nil]
          end
          nil
        end


        # Returns +count+ free port names: "#{prefix}_N" numbered after the
        # highest number in use on the client (as JackFFI numbered ports),
        # or +prefix+ itself for a single unnumbered port (e.g. 'midi_in',
        # then 'midi_in_2').
        def port_names(prefix, count, numbered: true)
          open
          taken = FastAudio.jack_ports("^#{Regexp.escape(client_name)}:", nil, 0).map { |n| n.split(':', 2).last }

          if !numbered && count == 1 && !taken.include?(prefix)
            return [prefix]
          end

          # The unnumbered name counts as 1 (midi_in, then midi_in_2)
          used = taken.filter_map { |n| n[/\A#{Regexp.escape(prefix)}_(\d+)\z/, 1]&.to_i }
          used << 1 if !numbered && taken.include?(prefix)
          first = (used.max || 0) + 1
          Array.new(count) { |i| "#{prefix}_#{first + i}" }
        end

        # Connects new +ports+ (full names) once: audio outputs (+output+
        # true) to playback ports, inputs from capture ports.  +device+ nil
        # or 'default' means the physical ports, 'none' no connections, and
        # anything else the ports whose names contain it (ignoring case).
        # Port i goes to the i-th match; extra ports stay unconnected.
        def connect(ports, device, output:, midi: false)
          targets = targets(device, output: output, midi: midi)

          ports.zip(targets).filter_map { |port, target|
            next unless target
            ok = output ? FastAudio.jack_connect(port, target) : FastAudio.jack_connect(target, port)
            output ? connected(port, target) : connected(target, port) if ok
            warn "Could not connect JACK port #{port} to #{target}" unless ok
            target if ok
          }
        end

        # Disconnects +port+ (full name; ours, or the source of a connection
        # into ours) from +other+ and remembers that this process did, so
        # DeviceOutput::JackRoutes never connects it again by its rule:
        # a removal made here is meant, even when the server goes away
        # within its TEARDOWN_WINDOW after it, which otherwise counts
        # removals as part of the outage (fixes-25).  Returns true if it
        # was connected.  Every disconnection in lib/ goes through here.
        def disconnect(port, other)
          ok = FastAudio.jack_disconnect(port, other)
          @own_unlinks_lock.synchronize do
            @own_unlinks.delete([port, other])
            @own_unlinks[[port, other]] = true
            @own_unlinks.shift while @own_unlinks.length > OWN_UNLINKS
          end
          ok
        end

        # True if this process removed the connection from +port+ to
        # +other+ (full names) through .disconnect and hasn't connected it
        # again since (.connected).
        def unlinked_by_us?(port, other)
          @own_unlinks_lock.synchronize { @own_unlinks.key?([port, other]) }
        end

        # Notes that this process connected +port+ to +other+ (full names):
        # it is no longer one .disconnect removed.
        def connected(port, other)
          @own_unlinks_lock.synchronize { @own_unlinks.delete([port, other]) }
          nil
        end

        # The ports .connect would connect new ports to, in order, by its
        # rule for +device+ (full names; [] for 'none' or when none are
        # there): the physical playback (+output+) or capture ports for nil
        # or 'default', else the ports whose names contain +device+
        # (ignoring case).  The same rule connects an output again when the
        # ports it played into went away (DeviceOutput::JackRoutes).
        def targets(device, output:, midi: false)
          return device if device.is_a?(Array)
          return [] if device.to_s == 'none'

          flags = output ? FastAudio::JACK_PORT_IS_INPUT : FastAudio::JACK_PORT_IS_OUTPUT
          if device.nil? || device.to_s.empty? || device.to_s == 'default'
            FastAudio.jack_ports(nil, midi, flags | FastAudio::JACK_PORT_IS_PHYSICAL)
          else
            FastAudio.jack_ports(nil, midi, flags).select { |n| n.downcase.include?(device.to_s.downcase) }
          end
        end

        # The audio inputs to choose from (full names, in the server's
        # order): .targets' for +device+ without this process's own ports
        # and without monitors, which PipeWire lists beside a sound card's
        # inputs though they carry what it plays (unless +device+ asks for
        # them by name).
        def capture_ports(device = nil)
          own = "#{client_name}:"
          monitors = device.to_s.match?(/monitor/i)
          targets(device, output: false).reject { |n| n.start_with?(own) || (!monitors && n.split(':', 2).last.match?(/\Amonitor/i)) }
        end

        # Those of +names+ (full names) that are on the server now.
        def present(names)
          names & FastAudio.jack_ports(nil, nil, 0)
        end

        # True if a port named +name+ (full name) is on the server.
        def port?(name)
          FastAudio.jack_ports(nil, nil, 0).include?(name)
        end

        # The full names of the ports connected to +port+.
        def connections(port)
          FastAudio.jack_connections(port)
        end

        private

        # Sets the server's period to the smallest request, if it changed.
        def apply_period(wait: true)
          want = @asks&.values&.min
          if want.nil?
            FastAudio.jack_set_buffer_size(release_frames) if @asked && open?
            @asked = nil
            return nil
          end
          return @asked if @asked == want

          server = info&.dig(:buffer_size).to_i
          return nil if @asked.nil? && server <= want

          return nil unless FastAudio.jack_set_buffer_size(want) == 0
          @asked = want
          wait_for_period(want) if wait
          want
        end

        # What the last release sets the node's force back to: what an
        # inherited PIPEWIRE_QUANTUM had forced before mb-sound asked over
        # it, else 0 (PipeWire takes the force back).
        def release_frames
          name, _, q = user_period
          name == 'PIPEWIRE_QUANTUM' && q ? q : 0
        end

        # Waits up to ASK_WAIT for the server's period to become +frames+.
        def wait_for_period(frames)
          deadline = MB::U.clock_now + ASK_WAIT
          sleep 0.002 until info&.dig(:buffer_size) == frames || MB::U.clock_now > deadline
          nil
        end
      end
    end
  end
end
