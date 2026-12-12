module MB
  module Sound
    module MIDI
      # The last value of every controller and the last velocity of every
      # note, per channel and for all channels at once (midi-charts-1,
      # 2026-12-12: what the terminal UI's :midi_ccs and :midi_notes panes
      # show, in the console and in bin/midi/midi_cc_chart.rb and
      # midi_note_chart.rb).  A Session keeps one (Session#midi_chart),
      # written by its MidiInputs from every span's events on the render
      # thread, where they track the held notes (MidiInput#held_notes), and
      # read by any thread without a lock: the tables are preallocated
      # Arrays of Integers and booleans, so a write allocates nothing, and
      # a reader may see a span's events half applied (a chart, not a log).
      #
      #     chart = MB::Sound::MIDI::Chart.new
      #     chart.event(MB::Sound::MIDI::Event.parse([0xB0, 7, 100], time: 0r), 480)
      #     chart.cc(7)            # => 100 (any channel)
      #     chart.cc(7, channel: 2) # => nil (channels counted from 1)
      #     chart.cc_frame(7)      # => 480 (the frame it changed on)
      #
      # Channels are counted from 1 here, as people type and see them;
      # nil means all channels, merged (the last event on any channel
      # wins, as the old charts showed).
      class Chart
        # Controllers and notes per channel.
        NUMBERS = 128

        # MIDI channels.
        CHANNELS = 16

        # The table row of all channels merged.
        ANY = CHANNELS

        # Changes so far (an Integer that grows with every event charted;
        # panes may skip work while it stands still).
        attr_reader :version

        def initialize
          size = (CHANNELS + 1) * NUMBERS
          @cc = Array.new(size)
          @cc_frame = Array.new(size)
          @velocity = Array.new(size)
          @held = Array.new(size, false)
          @note_frame = Array.new(size)
          @version = 0
          @last_cc = nil # (the table index of the last controller that changed)
          @last_note = nil # (the table index of the last note event)
        end

        # Charts +event+ (a MIDI::Event), which landed on Session frame
        # +frame+: a controller's value, a note-on's attack velocity (held
        # until its note-off), a note-off's release velocity (a note-on with
        # velocity 0 releases at 64, as MIDI::Event reads it).  Other
        # events are ignored.  Returns self.
        def event(event, frame)
          case event.type
          when :cc
            set_cc(event.channel, event.note, event.raw, frame)
          when :note_on
            set_note(event.channel, event.note, event.raw, true, frame)
          when :note_off
            set_note(event.channel, event.note, event.raw, false, frame)
          end
          self
        end

        # The last value (0..127) of controller +number+ on +channel+
        # (1..16; nil for any), or nil if it hasn't moved.
        def cc(number, channel: nil)
          @cc[index(number, channel)]
        end

        # The Session frame controller +number+ last moved on (+channel+ as
        # in #cc), or nil.
        def cc_frame(number, channel: nil)
          @cc_frame[index(number, channel)]
        end

        # The controller number that moved last (on any channel), or nil.
        def last_cc
          i = @last_cc
          i && i % NUMBERS
        end

        # The channel (1..16) of the controller that moved last, or nil.
        def last_cc_channel
          i = @last_cc
          i && i / NUMBERS + 1
        end

        # The note number that played or ended last (on any channel), or
        # nil.
        def last_note
          i = @last_note
          i && i % NUMBERS
        end

        # The channel (1..16) of the note that played or ended last, or nil.
        def last_note_channel
          i = @last_note
          i && i / NUMBERS + 1
        end

        # Note +note+'s last velocity (0..127) on +channel+ (as in #cc): its
        # attack velocity while held (see #held?), else the release
        # velocity of its note-off; nil if it hasn't played.
        def velocity(note, channel: nil)
          @velocity[index(note, channel)]
        end

        # True while note +note+ is held on +channel+ (as in #cc; for all
        # channels: the last event on any channel was a note-on).
        def held?(note, channel: nil)
          @held[index(note, channel)]
        end

        # The Session frame of note +note+'s last event (+channel+ as in
        # #cc), or nil.
        def note_frame(note, channel: nil)
          @note_frame[index(note, channel)]
        end

        # The last values of the controllers that moved on +channel+ (nil:
        # any), as { number => value } (the MIDI pane's knob rows, through
        # UI::Poll; allocates the Hash).
        def ccs(channel: nil)
          base = row(channel) * NUMBERS
          out = {}
          NUMBERS.times { |n| v = @cc[base + n]; out[n] = v unless v.nil? }
          out
        end

        # True if nothing has been charted (since the start or #clear).
        def empty?
          @version == 0
        end

        # Forgets every value.  Returns self.
        def clear
          [@cc, @cc_frame, @velocity, @note_frame].each { |a| a.fill(nil) }
          @held.fill(false)
          @last_cc = nil
          @last_note = nil
          @version = 0
          self
        end

        # Checks +channel+ (1..16 or nil), raising ArgumentError otherwise.
        # Returns it.
        def self.channel!(channel)
          return nil if channel.nil?
          unless channel.is_a?(Integer) && channel.between?(1, CHANNELS)
            raise ArgumentError, "MIDI channels are 1 to #{CHANNELS}, or nil for all of them (got #{channel.inspect})"
          end
          channel
        end

        private

        def row(channel)
          channel.nil? ? ANY : Chart.channel!(channel) - 1
        end

        def index(number, channel)
          raise ArgumentError, "MIDI numbers are 0 to #{NUMBERS - 1} (got #{number.inspect})" unless number.is_a?(Integer) && number >= 0 && number < NUMBERS
          row(channel) * NUMBERS + number
        end

        def set_cc(channel, number, value, frame)
          return if channel.nil? || number.nil? || value.nil?
          i = (channel & 15) * NUMBERS + number
          a = ANY * NUMBERS + number
          @cc[i] = value
          @cc[a] = value
          @cc_frame[i] = frame
          @cc_frame[a] = frame
          @last_cc = i
          @version += 1
        end

        def set_note(channel, note, velocity, held, frame)
          return if channel.nil? || note.nil? || velocity.nil?
          i = (channel & 15) * NUMBERS + note
          a = ANY * NUMBERS + note
          @velocity[i] = velocity
          @velocity[a] = velocity
          @held[i] = held
          @held[a] = held
          @note_frame[i] = frame
          @note_frame[a] = frame
          @last_note = i
          @version += 1
        end
      end
    end
  end
end
