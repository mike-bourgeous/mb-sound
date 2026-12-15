module MB
  module Sound
    module MIDI
      # Minimal live MIDI output: a midi_out port on the script's one JACK
      # client when a JACK server answers (see MIDI::Input and
      # FastAudio::JackMIDIOutput), else RtMidi (MB::Sound::FastMIDI::Output;
      # a virtual source named after the script).  Messages go out right away
      # (on JACK, at the start of the next cycle).  With +:connect+ it also
      # connects to the first destination whose name contains it (or that
      # index; see .ports).  MIDI_API chooses the API as for MIDI::Input.
      # Scheduled output, clocks, and sequencing are part of a later
      # sequence/MIDI/synth overhaul.
      #
      # Overlapping notes on one key are ambiguous for receivers (some count
      # them, most end the note at the first note-off), so by default
      # (+same_key: :restrike+) a note-on for a key this output holds on
      # that channel first sends a note-off for it, and the note-off that
      # would have ended the older note is not sent (see NoteBalancer).
      # +same_key: :raw+ sends every message as given.
      #
      # Example:
      #     out = MB::Sound::MIDI::Output.new(connect: 'Launchkey')
      #     out.write([0x90, 60, 100])
      #     out.write("\x80\x3c\x00".b)
      class Output
        include ConnectionWait

        # Keeps note messages written to a MIDI output unambiguous: at most
        # one note per (channel, key) sounds, a note-on for a held key is
        # preceded by a note-off for it, and note-offs for keys not held
        # (the older duplicates' ends) are dropped.  All notes off (CC
        # 123-127) forgets the channel's notes.  Works on raw messages
        # (binary Strings).
        class NoteBalancer
          def initialize
            @held = {}
          end

          # Returns the messages to send for +bytes+ (one message as a
          # binary String): an Array of binary Strings, maybe empty.
          def filter(bytes)
            status = bytes.getbyte(0)
            return [bytes] if status.nil? || status < 0x80 || status >= 0xC0 || bytes.bytesize < 3

            channel = status & 0x0F
            kind = status & 0xF0
            note = bytes.getbyte(1)

            if kind == 0xB0
              @held.delete_if { |(ch, _), _| ch == channel } if note >= 123
              return [bytes]
            end
            return [bytes] if kind == 0xA0

            key = [channel, note]
            if kind == 0x90 && bytes.getbyte(2) > 0
              out = []
              out << [0x80 | channel, note, 0].pack('C*') if @held[key]
              @held[key] = true
              out << bytes
            else
              @held.delete(key) ? [bytes] : []
            end
          end

          # True if +note+ is held on +channel+ (0-based).
          def held?(note, channel: 0)
            @held.key?([channel, note])
          end
        end

        # The overlapping same-key note modes (see the class description).
        SAME_KEY_MODES = [:restrike, :raw].freeze

        # Lists the names of the MIDI destinations an output can connect to.
        def self.ports(api: nil)
          Input.port_names(Input.api(api), :output)
        end

        attr_reader :api, :port_name, :connected_to

        # Opens MIDI output (see the class comment).  +:port_name+ names our
        # port (default: midi_out, or midi_out_2 etc. on JACK if taken; the
        # script's name for CoreMIDI virtual sources).  +:queue_bytes+ is the
        # JACK output queue's size.
        def initialize(connect: nil, port_name: nil, api: nil, queue_bytes: 65536, same_key: :restrike)
          unless SAME_KEY_MODES.include?(same_key)
            raise ArgumentError, "Unknown same_key mode #{same_key.inspect} (use #{SAME_KEY_MODES})"
          end
          @balancer = same_key == :restrike ? NoteBalancer.new : nil
          @too_large_seen = 0 # (long messages dropped by JACK's thread, reported; see #report_drops)
          @api = Input.api(api)
          client = DeviceOutput.client_name

          index = nil
          if connect
            # Searches the other APIs too (see Input.find_port)
            @api, index, @connected_to, lists = Input.find_port(connect, kind: :output, api: api)
            unless index
              raise ArgumentError, "No MIDI destination matches #{connect.inspect}.  Destinations:\n#{Input.port_list(lists, kind: :output)}"
            end
          end

          @queue_bytes = queue_bytes
          @jack_generation = nil
          @timed_count = 0 # (timed messages handed to the port: #wait_timed)
          @frame_rate = nil # (the server's rate and period, read again when either may have changed: #timing)
          @period = nil
          @timing_key = nil
          @timing_generation = nil
          if @api == :jack
            @port_name = port_name || Jack.port_names('midi_out', 1, numbered: false).first
            @output = FastAudio::JackMIDIOutput.new(client, @port_name, queue_bytes)
            @jack_generation = Jack.generation
            FastAudio.jack_connect(@output.port_name, @connected_to) if @connected_to
          elsif @api == :bridge
            raise ArgumentError, 'a bridged MIDI device has no virtual port: name the device (connect:)' unless @connected_to

            @port_name = @connected_to
            @output = Bridge::ClientOutput.new(Bridge.hub_for(@connected_to, :output))
          else
            @port_name = port_name || (@api == :core && connect.nil? ? client : 'midi_out')
            @output = Input.rtmidi_quietly { FastMIDI::Output.new(@api, client, index, @port_name) }
          end

          DeviceOutput.track(self, true)
        end

        # For a bridged output: the bridge's host's reason while its device
        # is gone (Bridge::DEVICE_GONE), else nil (always nil for other APIs).
        def device_gone = @output.respond_to?(:device_gone) ? @output.device_gone : nil

        # Sends one MIDI message: an Array of byte values, a binary String,
        # or a MIDI::Event with bytes (e.g. `C4.to_midi`).
        def write(message)
          if message.is_a?(Event)
            raise ArgumentError, "#{message.type} event has no MIDI bytes" if message.bytes.nil?
            message = message.bytes
          end
          bytes = message.is_a?(String) ? message.b : message.to_a.pack('C*')
          report_drops if bytes.bytesize > 3
          if @balancer
            @balancer.filter(bytes).each { |b| send_raw(b) }
          else
            send_raw(bytes)
          end
          nil
        end
        alias << write

        # True if this output can send short messages on exact JACK frames
        # (#write_at; JACK outputs).
        def timed?
          @api == :jack
        end

        # Queues one short message (+status+ with up to two data bytes; a
        # channel message or a one-byte system message) to leave on JACK
        # frame time +frame+ (32 bits, wrapping; see
        # FastAudio::JackMIDIOutput#write_at), sorted among the port's other
        # timed messages, without allocating.  Bypasses the NoteBalancer
        # (timed senders keep their own note tables).  JACK outputs only.
        # Returns false if the queue was full.
        def write_at(frame, status, data1 = 0, data2 = 0)
          raise ArgumentError, "#{@api} MIDI outputs can't send on exact frames (JACK only)" unless @api == :jack
          ok = @output.write_at(frame, status, data1, data2)
          @timed_count += 1
          ok
        rescue FastAudio::Error
          lost_server
          false
        end

        # Queues +messages+ (an Array of [status, data1, data2] short
        # messages, at most 16; a 14-bit NRPN's four) as one group on JACK
        # frame time +frame+: they leave in this order with nothing between
        # them, queued all or none (FastAudio::JackMIDIOutput
        # #write_group_at).  Without allocating.  JACK outputs only.
        # Returns false if the queue couldn't take them all.
        def write_group_at(frame, messages)
          raise ArgumentError, "#{@api} MIDI outputs can't send on exact frames (JACK only)" unless @api == :jack
          ok = @output.write_group_at(frame, messages)
          @timed_count += messages.length
          ok
        rescue FastAudio::Error
          lost_server
          false
        end

        # JACK's estimate of the current frame time (FastAudio.jack_frame_time:
        # 32 bits, wrapping; the clock #write_at counts in), or nil when the
        # shared client isn't open or this isn't a JACK output.
        def frame_time
          @api == :jack ? FastAudio.jack_frame_time : nil
        end

        # The JACK server's sample rate (frames a second of #frame_time), or
        # nil when not on JACK or the client isn't open.
        def frame_rate = timing && @frame_rate

        # The JACK server's period (frames a cycle), or nil as #frame_rate.
        def period = timing && @period

        # Waits up to +timeout+ seconds until every message queued with
        # #write_at or #write_after so far has left the port's timed queue
        # (sent, or dropped and counted), so that a message given to #write
        # after this returns leaves after them: #write's messages go at the
        # start of the next cycle, ahead of timed messages queued earlier
        # for a later frame.  Returns true if none is left (at once for
        # RtMidi, the bridge, and outputs that queued none), false after
        # +timeout+ (also after #discard_timed, whose dropped messages are
        # never counted).  Not for the render thread.
        def wait_timed(timeout: 0.5)
          return true unless @api == :jack && @timed_count > 0 && !@output.closed?

          # (only those written before this call: a stream that goes on
          # meanwhile never keeps the caller waiting)
          target = @timed_count
          deadline = MB::U.clock_now + timeout
          loop do
            s = @output.stats
            return true if s[:timed_sent].to_i + s[:timed_dropped].to_i >= target
            return false if MB::U.clock_now > deadline
            sleep 0.001
          end
        rescue FastAudio::Error
          true # (the server went: nothing timed is left to wait for)
        end

        # Queues one short message (as #write_at) to leave +offset+ frames
        # after the audio of the frame +ahead+ frames past +playback+'s
        # write position (a FastAudio::Playback on JACK, e.g.
        # DeviceOutput#jack_playback; frames at its device rate) leaves:
        # JACK's thread places it from where that frame actually goes, so it
        # stays with its audio at any start and through underruns (see
        # FastAudio::JackMIDIOutput#write_after).  Without allocating; from
        # the thread that writes +playback+.  JACK outputs only.  Returns
        # false if the queue was full, nil if +playback+ isn't on JACK.
        def write_after(playback, ahead, offset, status, data1 = 0, data2 = 0)
          raise ArgumentError, "#{@api} MIDI outputs can't send on exact frames (JACK only)" unless @api == :jack
          ok = @output.write_after(playback, ahead, offset, status, data1, data2)
          @timed_count += 1 unless ok.nil?
          ok
        rescue FastAudio::Error
          lost_server
          false
        end

        # Drops the timed messages queued and not sent yet (JACK outputs;
        # see #write_at), e.g. for a panic.
        def discard_timed
          @output.discard_timed if @api == :jack && !@output.closed?
          nil
        end

        # Counters of the port (JACK: messages, dropped, too_large,
        # timed_sent, timed_late, timed_max_late, ...; see
        # FastAudio::JackMIDIOutput#stats), or an empty Hash for RtMidi
        # outputs.  Reports long messages dropped since the last report
        # (#report_drops).
        def stats
          return {} unless @api == :jack && !@output.closed?
          @output.stats.tap { |s| report_drops(s) }
        end

        # Warns once (one line) for each batch of long messages (SysEx) that
        # JACK's thread dropped since the last report because they were
        # larger than the port takes in one cycle when their turn came: the
        # limit can shrink after a message was queued (a period change),
        # and a message that can never fit is dropped and counted
        # (stats[:too_large]) instead of holding up the queue behind it.
        # Called from #write (long messages) and #stats, never from the
        # render thread.  Returns the number newly dropped.
        def report_drops(stats = nil)
          return 0 unless @api == :jack && !@output.closed?
          n = (stats || @output.stats)[:too_large].to_i
          fresh = n - @too_large_seen
          return 0 if fresh <= 0
          @too_large_seen = n
          warn "MIDI out #{port}: dropped #{fresh} long message#{'s' unless fresh == 1} larger than the JACK port takes in one cycle now (#{@output.max_message} bytes; did the period change?)"
          fresh
        end

        # This output's port: the full JACK name (client:port), or a
        # description of the RtMidi port.
        def port
          return @port_name if @api == :bridge

          @api == :jack ? (@output.port_name || "#{Jack.client_name}:#{@port_name}") : "#{DeviceOutput.client_name}:#{@port_name} (virtual)"
        end

        # Where messages go: on JACK the port's live connections (or the port
        # itself while unconnected), else the destination or our virtual
        # source.
        def connections
          if @api == :jack
            live = @output.closed? ? [] : Jack.connections(@output.port_name)
            return live.empty? ? [port] : live
          end

          [@connected_to || port]
        end

        # Waits up to +timeout+ seconds for messages written but not yet
        # sent to go out (JACK sends them at the start of its next cycles;
        # closing the port drops what is still queued, as the last events
        # of a file bin/midi/midi_events.rb forwarded were dropped before
        # midi-events-1).  RtMidi sends at once.  Returns true if nothing is
        # left queued.
        #
        # An empty queue only means JACK's thread put the last message in
        # the port's buffer for this cycle; a port closed in that same cycle
        # can still lose it on the way to a reader processed after it (a
        # port of this client read 15 of 20 last messages; sysex-send-1,
        # 2026-12-12), so it waits two periods more, as #wait_connected does
        # after a link appears.
        def drain(timeout: 0.5)
          return true unless @api == :jack && !@output.closed?
          deadline = MB::U.clock_now + timeout
          until @output.stats[:queued].to_i == 0
            return false if MB::U.clock_now > deadline
            sleep 0.002
          end
          info = Jack.info
          period = info[:buffer_size].to_f / info[:sample_rate]
          sleep([2 * period, 0.1].min) if period.finite? && period > 0
          true
        end

        # Closes the port.  Safe to call more than once.
        def close
          @output.close
          DeviceOutput.track(self, false)
          nil
        end

        def closed?
          @output.closed?
        end

        # True if this output has to #reopen to send again: its JACK port
        # went with a shared client that the server dropped (Reconnector).
        # RtMidi outputs don't depend on an audio server.
        def reconnect_needed?
          @api == :jack && !@output.closed? && (Jack.lost? || @jack_generation != Jack.generation)
        end

        # Opens the same JACK port again on the shared client (which must
        # be open again; Reconnector makes the port's old connections).
        # Timed messages queued in the old port are gone.  Returns self.
        def reopen
          return self unless @api == :jack

          old = @output
          @output = FastAudio::JackMIDIOutput.new(DeviceOutput.client_name, @port_name, @queue_bytes)
          @jack_generation = Jack.generation
          @too_large_seen = 0
          @timed_count = 0
          old.close
          self
        end

        # True with @frame_rate and @period current: read from Jack.info
        # again only when the server's period may have changed or the shared
        # client opened again (two Integer reads otherwise: nothing
        # allocated per call).  Nil when not on JACK or the client is closed.
        private def timing
          return nil unless @api == :jack

          changes = FastAudio.jack_period_changes
          gen = FastAudio.jack_generation
          unless @frame_rate && changes == @timing_key && gen == @timing_generation
            info = Jack.info or return nil
            @frame_rate = info[:sample_rate]
            @period = info[:buffer_size]
            @timing_key = changes
            @timing_generation = gen
          end
          true
        end

        private def send_raw(bytes)
          @api == :jack ? @output.write(bytes) : @output.send_bytes(bytes)
        rescue FastAudio::Error
          lost_server
        end

        # A JACK write failed: messages are dropped while the server is
        # gone (Reconnector reopens the port); any other failure raises.
        private def lost_server
          raise unless reconnect_needed?
          Reconnector.stopped(self)
          nil
        end

        def to_s
          "#<#{self.class.name} #{@api} #{connections.first}#{' closed' if closed?}>"
        end
        alias inspect to_s
      end
    end
  end
end
