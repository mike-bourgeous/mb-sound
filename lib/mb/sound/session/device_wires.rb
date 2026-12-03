module MB
  module Sound
    class Session
      # MIDI wired into the keyboard's input, with no track (ux-friction-5;
      # the maintainer, 2026-12-02: "pressing enter on a midi port should
      # bind it to the keyboard even if no track is armed", and for the
      # spelling `wire midi('jack-keyboard')`: "have it behave like [adding
      # it to the default input] and just wire the existing JACK MIDI port
      # (or the closest equivalent on other audio systems)"; and "Why
      # wouldn't we be able to wire an arpeggiator from live MIDI into the
      # on-screen keyboard?").
      #
      # The keyboard's input is the Session's default MIDI input, the one
      # the terminal keyboard plays into.  Everything that hears it hears a
      # wire: armed tracks, the keyboard's default patch (`keyboard/live`),
      # `rec`, `capture`, the MIDI log, and takes.
      #
      # - `wire midi("jack-keyboard")` (a source as it is) connects the
      #   source to the default input: on JACK a plain port connection from
      #   the source to the default input's port (`sound:midi_in`) on the
      #   shared client; with RtMidi (the ALSA sequencer, CoreMIDI), whose
      #   input connects to one source, the closest equivalent: a second
      #   RtMidi input on the source, merged into the default input.
      # - `wire midi("jack-keyboard").arp(:up)` (a transformed live stream)
      #   and `wire midi_file("x.mid")` merge the stream into the default
      #   input (MidiInput#add_source); the source keeps its own input
      #   feeding the transform, not connected to the default input (one
      #   wire per source: this replaces `wire midi("jack-keyboard")`).
      #
      # `unwire midi("jack-keyboard")` (or the name) takes a wire out.
      # Each command is one undo step (#restore_undo_state connects or
      # disconnects to match).  While a take replays, the input plays the
      # take's log, so nothing is connected or merged.
      class DeviceWires
        STORE = PerSession.new(:device_wires)

        # A wire into the keyboard's input: its +name+ (the source's name
        # as given, one wire per source; a stream's text for streams of no
        # source), the source +port+ (full name, or nil), +how+ (:jack, a
        # port connection; :rtmidi, a second RtMidi input; :merge, a stream
        # merged into the input; :replay, nothing while a take replays),
        # the Stream merged into the default input (or nil), and +text+,
        # what follows `wire` in its console line (`midi("x")`,
        # `midi("x").arp(:up, n16)`).
        Entry = Data.define(:name, :port, :how, :stream, :text) do
          # The console line that makes this wire.
          def ruby = "wire #{text}"

          def to_s = ruby
        end

        # The text of source +name+ wired as it is (`midi("x")`).
        def self.source_text(name) = "midi(#{RubyValue.to_ruby(name.to_s)})"

        @lock = Mutex.new
        @pending = nil

        class << self
          # This +session+'s DeviceWires (made on first use).  The default
          # Session's wires follow it when an output switch (`latency
          # :low`, which opening live MIDI may do; Session.use_output)
          # replaces it: the next default Session takes over the wires of
          # the closed one (#take_over).
          def for(session)
            @lock.synchronize {
              w = STORE[session]
              return w if w
              w = STORE[session] = new(session)
              old = @pending
              if old && !old.session.equal?(session) && console?(session)
                @pending = nil
                w.take_over(old)
              end
              w
            }
          end

          # Called by Session.use_output with the default Session it
          # closes: its wires (if any) go to the next default Session.
          def hand_over(session)
            @lock.synchronize {
              w = STORE[session]
              @pending = w if w && !w.entries.empty?
            }
          end

          # The wires of +session+ (nil: none) by source port name, for
          # the :midi_ports pane and `midi_ports`; never takes the render
          # lock.
          def by_port(session)
            return {} unless session
            w = STORE[session] || (self.for(session) if @pending)
            w ? w.entries.values.select(&:port).to_h { |e| [e.port, e] } : {}
          end

          private

          # True if +session+ is the console's default Session (no context
          # Session on this thread).
          def console?(session)
            Session.context&.session.nil? && Session.existing.equal?(session)
          end
        end

        attr_reader :session

        def initialize(session)
          @session = session
          @wires = {}
          @input_stream = nil
          @lock = Mutex.new
        end

        # Takes over the wires of +old+ (a DeviceWires of a closed Session):
        # the default input reads the live input +old+'s did (where JACK
        # connections land), and merged streams merge here.
        def take_over(old)
          stream = old.instance_variable_get(:@input_stream)
          input = @session.midi_in(nil)
          if stream && input.input.nil? && !(stream.source.respond_to?(:closed?) && stream.source.closed?)
            input.input = stream
          end
          @input_stream = stream
          old.entries.each do |n, e|
            e = e.with(stream: input.add_source(e.stream, label: :wire)) if %i[merge rtmidi].include?(e.how) && e.stream
            @lock.synchronize { @wires[n] = e }
          end
        end

        # The wires, a Hash from name to Entry.
        def entries = @lock.synchronize { @wires.dup }

        # The Entry named +name+, or nil.
        def [](name) = entries[name]

        # Connects source +name+ (part of a source's name; see
        # MIDI::Ports.find) to the default input, after +attach+ (a block
        # that gives the default input live input, e.g. the console's),
        # replacing a stream of that source.  Returns the Entry (the
        # existing one if the source is wired as it is already).
        def wire(name, &attach)
          text = DeviceWires.source_text(name)
          old = self[name]
          return old if old && old.text == text

          input = @session.midi_in(nil)
          entry =
            if input.replaying?
              Entry.new(name: name, port: nil, how: :replay, stream: nil, text: text)
            else
              port = MIDI::Ports.find(name, :in).name
              taken = entries.values.find { |e| e.port == port && e.text == DeviceWires.source_text(e.name) }
              return taken if taken
              attach&.call
              connect(name, port)
            end
          change(name, entry)
          entry
        end

        # Merges +stream+ (a transformed live stream, a MIDI file's) into
        # the default input as wire +name+ (+port+ the source it reads, or
        # nil; +text+ its console text), replacing what +name+ wired
        # before.  Returns the Entry.
        def merge(name, stream, text:, port: nil)
          input = @session.midi_in(nil)
          entry =
            if input.replaying?
              Entry.new(name: name, port: port, how: :replay, stream: nil, text: text)
            else
              Entry.new(name: name, port: port, how: :merge, stream: input.add_source(stream, label: :wire), text: text)
            end
          change(name, entry)
          entry
        end

        # Takes wire +name+ out.  Returns its Entry, or nil if there is
        # none.
        def unwire(name)
          entry = self[name] or return nil
          change(name, nil)
          entry
        end

        # The default input's port (`sound:midi_in` on JACK), or nil.
        def input_port = default_midi_input&.port

        # Undo state (see Session#note_undo_extra).
        def undo_state = entries

        # Connects and disconnects to match +state+ (undo and redo).
        def restore_undo_state(state)
          entries.each_key { |n| change(n, nil) unless state.key?(n) }
          state.each do |n, e|
            next if self[n].equal?(e)
            case e.how
            when :replay then change(n, e)
            when :merge then change(n, e.with(stream: @session.midi_in(nil).add_source(e.stream, label: :wire)))
            else
              begin
                change(n, connect(n, e.port))
              rescue ArgumentError, IOError, FastAudio::Error, FastMIDI::Error => err
                $stdout.puts "\e[2m#{e.ruby} not restored: #{err.message.lines.first.strip}\e[0m"
              end
            end
          end
        end

        private

        # Makes the connection from source +port+ to the default input: a
        # JACK port connection, else a second RtMidi input.  Returns the
        # Entry.
        def connect(name, port)
          input = @session.midi_in(nil)
          midi = default_midi_input
          text = DeviceWires.source_text(name)
          @input_stream = input.input
          if midi&.api == :jack
            FastAudio.jack_connect(port, midi.port) or raise IOError, "JACK could not connect #{port} to #{midi.port}"
            Entry.new(name: name, port: port, how: :jack, stream: nil, text: text)
          else
            source = MIDI::LiveSource.new(connect: port)
            source.output = @session.output if @session.output_open?
            stream = input.add_source(MIDI::Stream.new(source), label: :wire)
            Entry.new(name: name, port: port, how: :rtmidi, stream: stream, text: text)
          end
        end

        # The MIDI::Input the default input reads (nil if none).
        def default_midi_input
          live = @session.midi_in(nil).input&.source
          midi = live.respond_to?(:input) ? live.input : nil
          midi.is_a?(MIDI::Input) && !midi.closed? ? midi : nil
        end

        # Puts +entry+ (nil: none) in for +name+, ending the old one's
        # connection.
        def change(name, entry)
          old = @lock.synchronize {
            o = @wires[name]
            entry ? @wires[name] = entry : @wires.delete(name)
            o
          }
          disconnect(old) if old && !old.equal?(entry)
        end

        def disconnect(entry)
          case entry.how
          when :jack
            midi = default_midi_input
            FastAudio.jack_disconnect(entry.port, midi.port) if midi
          when :rtmidi
            @session.midi_in(nil).remove_source(entry.stream)
            entry.stream.source.close
          when :merge
            @session.midi_in(nil).remove_source(entry.stream)
          end
        rescue FastAudio::Error, FastMIDI::Error, IOError
          nil
        end
      end
    end
  end
end
