require 'fileutils'

module MB
  module Sound
    module MIDI
      # Saves what was going on when a MIDI port flooded (the maintainer,
      # midi-clock-flood-1: "Why not add an automatic pw-dump, debug_dump,
      # and Pry history dump ... if mb-sound detects this flood
      # condition?"): when MIDI::LiveSource's detector fires, one folder
      # under the checkout's tmp/flood/<time>/ (Internal.checkout_inbox;
      # $MB_SOUND_CHECKOUT_TMP when set) gets
      #
      # - flood.txt: the detector's numbers (port, rate, timing share, the
      #   thresholds, when), the Session's MIDI inputs and what they read,
      #   the shared ports (MIDI::Input::Share) and their readers, and each
      #   JACK input's links;
      # - pw-dump.json: `pw-dump`'s graph when PipeWire answers (skipped
      #   quietly elsewhere), for which links and nodes were there;
      # - debug/: `debug_dump` (now, players, journal, take, MIDI log,
      #   threads, ...);
      # - pry_history.txt: the console's last input lines (Pry's history,
      #   older sessions' too; debug_dump's take holds this session's).
      #
      # The work runs on a thread of its own, never the render thread
      # (which only queues the request), once per flooded source, at most
      # MAX_CAPTURES a process.  Off unless .install! (bin/sound.rb) set
      # LiveSource.on_flood to .request and .enabled, so scripts and specs
      # never write into his inbox.  (It lives outside lib/mb/sound/midi/:
      # LiveSource, in the audio and MIDI I/O layer, only calls its hook;
      # spec/lib/mb/sound/audio_io_boundary_spec.rb.)
      module FloodCapture
        # The most captures in one process.
        MAX_CAPTURES = 3

        # Seconds `pw-dump` may take.
        PW_DUMP_TIMEOUT = 5

        # Lines of console history kept.
        HISTORY_LINES = 300

        @enabled = false
        @count = 0
        @lock = Mutex.new
        @queue = nil
        @thread = nil
        @pending = 0

        class << self
          # True to capture (see the module comment).
          attr_accessor :enabled

          # Captures made in this process (at most MAX_CAPTURES).
          attr_reader :count

          # The command that dumps PipeWire's graph (an Array; specs stub
          # it).
          attr_writer :pw_dump_command

          def pw_dump_command = @pw_dump_command || %w[pw-dump]

          # Turns capturing on for this process: LiveSource's flood hook
          # calls .request (bin/sound.rb).
          def install!
            LiveSource.on_flood = method(:request)
            @enabled = true
            self
          end

          # Asks for a capture of +info+ (a Hash: :port, :rate, :timing,
          # :total, :span, :time; see LiveSource#check_flood).  Returns
          # the folder it will be written to, or nil when not capturing
          # (off, or MAX_CAPTURES made).  Cheap: the render thread calls
          # it; the capture runs on the capture thread.
          def request(info)
            return nil unless @enabled

            dir = @lock.synchronize {
              next nil if @count >= MAX_CAPTURES

              @count += 1
              @pending += 1
              d = File.join(Internal.checkout_inbox('flood'), "#{Time.now.strftime('%Y%m%d_%H%M%S')}_#{@count}")
              # (the Session reading the input: the render thread's own)
              (@queue ||= Thread::Queue.new) << [d, info.merge(requested: Time.now, session: Session.existing)]
              @thread = start_thread unless @thread&.alive?
              d
            }
            dir
          end

          # Waits up to +timeout+ seconds for queued captures to finish
          # (specs, and an exiting console).  True when none is left.
          def wait(timeout = 30)
            deadline = MB::U.clock_now + timeout
            sleep 0.01 while busy? && MB::U.clock_now < deadline
            !busy?
          end

          # (specs) Forgets the captures made, the queue, and the command.
          def reset!
            @lock.synchronize {
              @count = 0
              @queue&.close
              @queue = nil
              @thread = nil
              @pending = 0
              @pw_dump_command = nil
            }
          end

          # Writes one capture into +dir+ (the capture thread; public for
          # specs).
          def capture(dir, info)
            FileUtils.mkdir_p(dir)
            part(dir, 'flood.txt') { report(info) }
            pw = pw_dump
            File.write(File.join(dir, 'pw-dump.json'), pw) if pw
            part(dir, 'pry_history.txt') { pry_history }
            begin
              MB::Sound.debug_dump(File.join(dir, 'debug'), quiet: true)
            rescue StandardError, ScriptError => e
              part(dir, 'debug_failed.txt') { "#{e.class}: #{e.message}\n#{e.backtrace&.first(8)&.join("\n")}" }
            end
            dir
          end

          # The detector's numbers and the inputs open now.
          def report(info)
            lines = []
            lines << "MIDI flood on #{info[:port]}"
            lines << format('  %d messages a second over %.2f s (%d messages, %d of them clock or other timing messages)',
                            info[:rate].round, info[:span].to_f, info[:total].to_i, info[:timing].to_i)
            lines << "  thresholds: #{LiveSource::FLOOD_RATE} messages or #{LiveSource::TIMING_FLOOD_RATE} timing messages a second"
            lines << "  detected at #{info[:requested]} (stream time #{info[:time].to_f.round(3)} s)"
            lines << ''
            s = info[:session] || Session.existing
            lines << 'Session MIDI inputs:'
            if s
              s.midi_inputs.each do |name, m|
                src = m.input&.source
                lines << "  #{name.inspect}: #{m}#{src ? " reading #{src}" : ''}"
                inp = src.respond_to?(:input) ? src.input : nil
                lines << "    links: #{inp.connections.join(', ')}" if inp.respond_to?(:connections)
              end
            else
              lines << '  (no session)'
            end
            lines << ''
            lines << 'Shared MIDI ports (MIDI::Input::Share):'
            ports = Input::Share.ports
            lines << '  (none)' if ports.empty?
            ports.each do |(api, source), port|
              lines << "  #{api} #{source}: #{port.readers.length} readers, our port #{port.input.port}, links #{port.input.connections.join(', ')}"
            end
            lines.join("\n")
          end

          # `pw-dump`'s output, or nil when it isn't there or PipeWire
          # doesn't answer.
          def pw_dump
            return nil unless command?(pw_dump_command.first)

            out, _, status = Starter.capture(*pw_dump_command, err: :null, timeout: PW_DUMP_TIMEOUT)
            status&.success? && !out.to_s.strip.empty? ? out : nil
          rescue SystemCallError, IOError
            nil
          end

          # The console's last input lines (Pry's history), or why not.
          def pry_history
            return '(no Pry: not the console)' unless defined?(::Pry) && ::Pry.respond_to?(:history) && ::Pry.history
            ::Pry.history.to_a.last(HISTORY_LINES).join("\n")
          end

          private

          def busy? = @lock.synchronize { @pending > 0 }

          def start_thread
            q = @queue
            Thread.new do
              Thread.current.name = 'MIDI flood capture'
              while (job = q.pop)
                begin
                  capture(*job)
                rescue StandardError => e
                  warn "MIDI flood capture into #{job[0]} failed: #{e.class}: #{e.message}"
                ensure
                  @lock.synchronize { @pending -= 1 }
                end
              end
            end
          end

          def part(dir, name)
            text = begin
              yield.to_s
            rescue StandardError, ScriptError => e
              "(failed: #{e.class}: #{e.message})"
            end
            File.write(File.join(dir, name), text.end_with?("\n") ? text : "#{text}\n")
          end

          def command?(name)
            return File.executable?(name) if name.include?('/')

            ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).any? { |d| File.executable?(File.join(d, name)) }
          end
        end
      end
    end
  end
end
