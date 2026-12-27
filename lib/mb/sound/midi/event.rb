module MB
  module Sound
    module MIDI
      # One MIDI event as an immutable value, created once where events enter
      # the program (a Source; see Source, FileSource, and ClipSource) and
      # passed unchanged through Streams and their transforms (the
      # pull-based MIDI layer: Event, Source, Stream).
      #
      # Fields:
      # - +type+: :note_on, :note_off, :poly_pressure, :cc, :program,
      #   :channel_pressure, :bend, :sysex, or :system.  A note-on with
      #   velocity 0 becomes a :note_off (with the conventional release
      #   velocity of 64).  Channel mode messages (CC 120-127) stay :cc; see
      #   #all_sound_off?, #reset_controllers?, and #all_notes_off?.
      # - +channel+: 0 to 15, the wire's 0-based number (MIDI channel 10,
      #   drums, is 9), or nil for system messages.  Events are the
      #   wire-level layer: their fields, constructors (Event.note_on(...,
      #   channel:)), and #with_channel stay 0-based, while every
      #   user-facing argument and display counts channels from 1
      #   (MIDI::Channel; #to_s shows ch1 for channel 0).
      # - +note+ (alias #index): the note number for notes and poly
      #   pressure, the controller number for CCs, else nil.  Usually an
      #   Integer, but clip sources and #transpose may give other Numerics or
      #   a Pitch.
      # - +value+: the main value, normalized: velocity 0..1 for notes, 0..1
      #   for CCs and pressure, -1..1 for pitch bend (center 8192; down to
      #   -1 at 0 and up to +1 at 16383), and the program number (an
      #   Integer) for program changes.
      # - +velocity+: 0..1 for note events (the same as +value+), else nil.
      # - +raw+: the raw data value (velocity, CC, or pressure 0..127, bend
      #   0..16383, program 0..127).
      # - +bytes+: the raw message as a frozen binary String, or nil if the
      #   event can't be represented as MIDI bytes (e.g. a note transposed
      #   by 50 cents).
      # - +time+: Rational seconds since the start of the Stream it came
      #   from.  Readers turn it into a sample index at their own rate.
      # - +bend_range+: for :bend events, the bend range in semitones in
      #   effect for the event's channel (set by Stream from RPN 0 and
      #   Stream#bend_range; see #bend_semitones).
      # - +legato+: true on a note-on that continues a held note without a
      #   new attack (made by Allocator in mono mode; see below), else
      #   false.
      # - +pitch+: a note-on's per-note pitch mark in semitones (a clip
      #   step's #pitch mark, e.g. a sampler chop hit `[:s, 2]`; MIDI 2.0
      #   calls this per-note pitch), or nil.  Samplers play the note's
      #   slice or sample this much higher (Notes#pitch_mark).  As MIDI 1.0
      #   bytes, a marked note-on is a pitch bend at PITCH_MARK_BEND_RANGE
      #   (set that bend range on the receiver) followed by the note-on.
      # - +flam+: a note-on's flam mark (a clip step's #flam): true (the
      #   drum kit's spacing) or seconds, or nil.  Drum kits read it through
      #   Notes#flam_mark and play a grace stroke, then the hit that much
      #   later (Drums::Flams).  MIDI 1.0 has no per-note flam: as bytes a
      #   flam-marked note-on is the plain note-on (outside gear hears one
      #   hit), so flams live in clips and Streams; MIDI files written by
      #   save_midi spell them as a grace note before the hit (MIDI::Export).
      # - +reverse+: true on a note-on whose sample plays backwards (a
      #   clip event's reverse mark, a drummer chop's reversed step), else
      #   nil.  Sampler voices read it through Notes#reverse_mark.  As MIDI
      #   1.0 bytes, a reversed note-on is REVERSE_CC at 127, the note-on,
      #   then REVERSE_CC at 0; incoming, a note-on while REVERSE_CC is 64
      #   or more on its channel plays reversed (a pedal or button).
      # - +length_hint+: a note-on's expected length, when its source knows
      #   it at the note-on (midi-consol-1, 2026-10-16): a
      #   Sequence::Duration (whole notes, so it follows tempo changes) or
      #   Rational seconds, else nil.  Set by clip sources, the arpeggiator,
      #   gated echoes, ratchet, note_length, and legato; other note
      #   transforms carry it (with_note, at) or recompute it when they
      #   move note-offs.  Stream#legato below 1 shortens notes by it
      #   without added latency.  In-process only: never in MIDI bytes.
      #
      # Decoded parameters (made by MIDI::ParamDecoder in Streams and
      # Session inputs, beside the controller messages they came from,
      # which pass through unchanged; no MIDI bytes of their own):
      # - :param - an RPN, NRPN, or opted-in 14-bit controller pair's
      #   value: +note+ the parameter number as one number (MSB * 128 +
      #   LSB; a pair's MSB controller), +raw+ the 14-bit value
      #   (0..16383), +value+ raw / 16383.0, +param+ a MIDI::ParamValue
      #   (kind :rpn/:nrpn/:cc14, the number's halves, the value's halves,
      #   whether the LSB came, whether it was an increment/decrement, and
      #   when the last half came).  Every other event has +param+ nil.
      #
      # Voice allocation events (made by Allocator for its lanes; they have
      # no MIDI bytes):
      # - :choke - the lane's note stops quickly (a 3 ms release,
      #   Envelope::CHOKE_TIME) because its voice was stolen.  +note+ is the
      #   note being choked.  No note-off follows for it.
      # - :glide - +note+ is the pitch the lane's next note glides from
      #   (polyphonic portamento, Allocator's +glide_mode: :last+).  It never
      #   changes a sounding note.
      # - A legato note-on (+legato+ true) follows a note-off of the
      #   previous note at the same time: process both before computing the
      #   gate, which stays up, and glide instead of retriggering.
      #
      # Examples:
      #     Event.parse("\x90\x3c\x40")          # note_on C4 (60), velocity 64/127
      #     Event.note_on(60, 0.5, channel: 9)   # normalized velocity
      #     Event.bend(-1.0).bend_semitones      # => -2.0
      class Event < Data.define(:type, :channel, :note, :value, :velocity, :raw, :bytes, :time, :bend_range, :legato, :pitch, :flam, :length_hint, :reverse, :param, :live, :slid)
        # The pitch bend range in semitones when nothing else sets it.
        DEFAULT_BEND_RANGE = 2

        # The release velocity given to note-on messages with velocity 0,
        # which mean note-off (the MIDI 1.0 specification's convention).
        DEFAULT_RELEASE = 64

        # Event types for messages with a channel, indexed by the status
        # byte's upper nibble minus 8.
        CHANNEL_TYPES = [:note_off, :note_on, :poly_pressure, :cc, :program, :channel_pressure, :bend].freeze

        # The status nibble for each channel message type.
        STATUS = {
          note_off: 0x80, note_on: 0x90, poly_pressure: 0xa0, cc: 0xb0,
          program: 0xc0, channel_pressure: 0xd0, bend: 0xe0,
        }.freeze

        # The number of data bytes after the status byte for each channel
        # message type.
        DATA_BYTES = {
          note_off: 2, note_on: 2, poly_pressure: 2, cc: 2,
          program: 1, channel_pressure: 1, bend: 2,
        }.freeze

        # The number of data bytes after each system common status byte
        # (0xf1 to 0xf6; sysex and realtime messages are handled separately).
        SYSTEM_DATA_BYTES = { 0xf1 => 1, 0xf2 => 2, 0xf3 => 1, 0xf6 => 0 }.freeze

        # (+live+: true for what a track's keys play beside its clip,
        # Session::Hands::Port; +slid+: true for a note-on that a clip's slide
        # leads to, `~C4`: see #slid?)
        def initialize(type:, time: 0r, channel: nil, note: nil, value: nil, velocity: nil, raw: nil, bytes: nil, bend_range: nil, legato: false, pitch: nil, flam: nil, length_hint: nil,
                       reverse: nil, param: nil, live: nil, slid: nil)
          bytes = bytes.pack('C*') if bytes.is_a?(Array)
          bytes = bytes.b.freeze if bytes && !(bytes.frozen? && bytes.encoding == Encoding::BINARY)
          super(
            type: type, channel: channel, note: note, value: value, velocity: velocity, raw: raw, bytes: bytes,
            time: time.to_r, bend_range: bend_range, legato: !!legato, pitch: pitch&.to_f,
            flam: flam == true ? true : flam&.to_f, length_hint: length_hint, reverse: reverse ? true : nil,
            param: param, live: live, slid: slid ? true : nil
          )
        end

        # Parses one complete MIDI message (a String or Array of bytes) at
        # +time+ seconds.  Returns nil for an incomplete message.  See
        # .parse_all for several messages or running status.
        def self.parse(bytes, time: 0r)
          parse_all(bytes, time: time).first
        end

        # Parses every message in +bytes+ (a String or Array of bytes), all
        # at +time+ seconds, following running status.  Incomplete messages
        # and stray data bytes are skipped.
        def self.parse_all(bytes, time: 0r)
          data = bytes.is_a?(String) ? bytes.bytes : bytes.to_a
          events = []
          running = nil
          idx = 0

          while idx < data.length
            b = data[idx]

            if b >= 0xf8
              # Realtime messages may appear anywhere, even inside other messages
              events << new(type: :system, raw: b, value: b, bytes: [b], time: time)
              idx += 1
              next
            end

            if b == 0xf0
              stop = (idx + 1...data.length).find { |i| data[i] == 0xf7 }
              stop = stop ? stop + 1 : data.length
              events << new(type: :sysex, bytes: data[idx...stop], time: time)
              running = nil
              idx = stop
              next
            end

            if b >= 0xf0
              count = SYSTEM_DATA_BYTES[b] || 0
              msg = data[idx, count + 1]
              events << new(type: :system, raw: b, value: b, bytes: msg, time: time) if msg.length == count + 1
              running = nil
              idx += count + 1
              next
            end

            if b >= 0x80
              running = b
              idx += 1
            elsif running.nil?
              idx += 1 # stray data byte
              next
            end

            count = DATA_BYTES[CHANNEL_TYPES[(running >> 4) - 8]]
            args = []
            while args.length < count && idx < data.length
              b = data[idx]
              if b >= 0xf8
                events << new(type: :system, raw: b, value: b, bytes: [b], time: time)
              elsif b >= 0x80
                break # incomplete message interrupted by another status byte
              else
                args << b
              end
              idx += 1
            end

            events << channel_message(running, args, time) if args.length == count
          end

          events
        end

        # Builds an Event from a channel message's status byte and data bytes.
        def self.channel_message(status, args, time)
          type = CHANNEL_TYPES[(status >> 4) - 8]
          channel = status & 0x0f
          bytes = [status, *args]

          case type
          when :note_on, :note_off
            note, vel = args
            if type == :note_on && vel == 0
              type = :note_off
              vel = DEFAULT_RELEASE
            end
            v = vel / 127.0
            new(type: type, channel: channel, note: note, value: v, velocity: v, raw: vel, bytes: bytes, time: time)

          when :poly_pressure, :cc
            new(type: type, channel: channel, note: args[0], value: args[1] / 127.0, raw: args[1], bytes: bytes, time: time)

          when :program
            new(type: type, channel: channel, value: args[0], raw: args[0], bytes: bytes, time: time)

          when :channel_pressure
            new(type: type, channel: channel, value: args[0] / 127.0, raw: args[0], bytes: bytes, time: time)

          when :bend
            raw = args[0] | (args[1] << 7)
            new(type: type, channel: channel, value: bend_value(raw), raw: raw, bytes: bytes, time: time)
          end
        end
        private_class_method :channel_message

        # Converts a raw 14-bit bend value to -1..1 (see the class
        # description).
        def self.bend_value(raw)
          raw < 8192 ? (raw - 8192) / 8192.0 : (raw - 8192) / 8191.0
        end

        # Converts a bend value from -1..1 to 0..16383.
        def self.bend_raw(value)
          value = MB::M.clamp(value.to_f, -1.0, 1.0)
          (value < 0 ? 8192 + value * 8192 : 8192 + value * 8191).round
        end

        # Converts a normalized 0..1 value to 0..127.
        def self.raw7(value)
          MB::M.clamp((value.to_f * 127).round, 0, 127)
        end

        # Returns MIDI bytes for a note event, or nil if +note+ isn't an
        # Integer from 0 to 127.
        # The bend range (semitones) a note's pitch mark is sent with as
        # MIDI 1.0 bytes (a pitch bend before the note-on; see +pitch+):
        # 24, a common synth maximum, so marks of two octaves either way
        # fit (finer than a cent).
        PITCH_MARK_BEND_RANGE = 24.0

        # The CC a reversed note-on is sent between (see +reverse+ above):
        # 89, one of MIDI 1.0's undefined controllers, at 127 before the
        # note-on and 0 after it.
        REVERSE_CC = 89

        def self.note_bytes(type, channel, note, raw)
          return nil unless note.is_a?(Integer) && note.between?(0, 127) && channel.between?(0, 15)
          [STATUS[type] | channel, note, raw]
        end

        # The bytes of a note-on with its marks (see +pitch+ and +reverse+
        # in the class description): a pitch bend for a pitch mark, then
        # REVERSE_CC around the note-on for a reverse mark; nil if the note
        # can't be sent.
        def self.note_on_bytes(channel, note, raw, pitch: nil, reverse: nil)
          bytes = note_bytes(:note_on, channel, note, raw)
          return nil unless bytes
          if reverse
            bytes = [0xb0 | channel, REVERSE_CC, 127] + bytes + [0xb0 | channel, REVERSE_CC, 0]
          end
          if pitch
            b = bend_raw((pitch.to_f / PITCH_MARK_BEND_RANGE).clamp(-1.0, 1.0))
            bytes = [0xe0 | channel, b & 0x7f, b >> 7] + bytes
          end
          bytes
        end

        # A note-on event.  +velocity+ is 0..1 and is kept as given (not
        # rounded to a MIDI value); the raw velocity is at least 1, since 0
        # would mean note-off.  See the class description for +:legato+,
        # +:pitch+, and +:reverse+.
        def self.note_on(note, velocity = 1.0, channel: 0, time: 0r, legato: false, pitch: nil, flam: nil, length_hint: nil, reverse: nil, slid: nil)
          raw = MB::M.max(raw7(velocity), 1)
          bytes = note_on_bytes(channel, note, raw, pitch: pitch, reverse: reverse)
          new(
            type: :note_on, channel: channel, note: note, value: velocity.to_f, velocity: velocity.to_f,
            raw: raw, bytes: bytes, time: time, legato: legato, pitch: pitch, flam: flam, length_hint: length_hint, reverse: reverse, slid: slid
          )
        end

        # A note-off event; +velocity+ (0..1) is the release velocity.
        def self.note_off(note, velocity = DEFAULT_RELEASE / 127.0, channel: 0, time: 0r)
          raw = raw7(velocity)
          new(
            type: :note_off, channel: channel, note: note, value: velocity.to_f, velocity: velocity.to_f,
            raw: raw, bytes: note_bytes(:note_off, channel, note, raw), time: time
          )
        end

        # A control change; +value+ is 0..1.
        def self.cc(index, value, channel: 0, time: 0r)
          raw = raw7(value)
          new(type: :cc, channel: channel, note: index, value: value.to_f, raw: raw, bytes: [0xb0 | channel, index, raw], time: time)
        end

        # A control change from a raw 0..127 value.
        def self.cc_raw(index, raw, channel: 0, time: 0r)
          parse([0xb0 | channel, index, raw], time: time)
        end

        # A pitch bend; +value+ is -1..1.
        def self.bend(value, channel: 0, time: 0r)
          raw = bend_raw(value)
          new(type: :bend, channel: channel, value: value.to_f, raw: raw, bytes: [0xe0 | channel, raw & 0x7f, raw >> 7], time: time)
        end

        # A program change (+program+ 0..127, the wire's number: program 1
        # on a synth's display is 0 here; MIDI::Program).
        def self.program(program, channel: 0, time: 0r)
          parse([0xc0 | channel, program], time: time)
        end

        # Channel pressure (aftertouch); +value+ is 0..1.
        def self.channel_pressure(value, channel: 0, time: 0r)
          raw = raw7(value)
          new(type: :channel_pressure, channel: channel, value: value.to_f, raw: raw, bytes: [0xd0 | channel, raw], time: time)
        end

        # Polyphonic (per-note) pressure; +value+ is 0..1.
        def self.poly_pressure(note, value, channel: 0, time: 0r)
          raw = raw7(value)
          new(
            type: :poly_pressure, channel: channel, note: note, value: value.to_f, raw: raw,
            bytes: note_bytes(:poly_pressure, channel, note, raw), time: time
          )
        end

        # A choke (fast release) of +note+ on a voice allocator lane (see the
        # class description).
        def self.choke(note, channel: 0, time: 0r)
          new(type: :choke, channel: channel, note: note, time: time)
        end

        # Tells a voice allocator lane that its next note glides from +note+
        # (see the class description).
        def self.glide(note, channel: 0, time: 0r)
          new(type: :glide, channel: channel, note: note, time: time)
        end

        # The note or controller number (an alias of +note+ that reads better
        # for CCs).
        def index
          note
        end

        def note_on?
          type == :note_on
        end

        def note_off?
          type == :note_off
        end

        # True for a note-on that the note before slides to (Seq::Step#slide,
        # `~C4`): legato, and meant as one gesture, so also an envelope that
        # dies away goes on through it (Envelope#legato).
        def slid? = !!slid

        # True for a legato note-on (see the class description).
        def legato?
          legato
        end

        def choke?
          type == :choke
        end

        def glide?
          type == :glide
        end

        # True for note-on and note-off events.
        def note?
          type == :note_on || type == :note_off
        end

        # True for control changes, or for control change +index+ if given.
        def cc?(index = nil)
          type == :cc && (index.nil? || note == index)
        end

        def bend?
          type == :bend
        end

        # True for channel mode messages (CC 120 to 127).
        def channel_mode?
          type == :cc && note >= 120
        end

        # CC 120: silence every sound on the channel at once.
        def all_sound_off?
          cc?(120)
        end

        # CC 121: reset controllers (pedals, bend, pressure) to their
        # defaults.
        def reset_controllers?
          cc?(121)
        end

        # CC 123 (all notes off), or 124 to 127 (omni and mono/poly mode
        # changes), which also turn all notes off per the MIDI specification.
        def all_notes_off?
          type == :cc && note >= 123
        end

        # The pitch bend in semitones (+value+ times the #bend_range in effect
        # for the channel), or nil if this isn't a bend event.
        def bend_semitones
          return nil unless type == :bend
          value * (bend_range || DEFAULT_BEND_RANGE)
        end

        # Returns a copy of this event at +time+ seconds.
        def at(time)
          with(time: time)
        end

        # Returns a copy of this note-on with +hint+ as its #length_hint (a
        # Sequence::Duration, Rational seconds, or nil).
        def with_length_hint(hint)
          hint.equal?(length_hint) ? self : with(length_hint: hint)
        end

        # Returns a note event with its note number changed to +note+,
        # rebuilding the bytes (nil if +note+ can't be sent as MIDI).
        def with_note(note)
          b = (note? || type == :poly_pressure) ? Event.note_bytes(type, channel, note, raw) : bytes
          b = Event.note_on_bytes(channel, note, raw, pitch: pitch, reverse: reverse) if type == :note_on
          with(note: note, bytes: b)
        end

        # Returns a note-on event with its velocity changed to +velocity+
        # (0..1), rebuilding the raw velocity and bytes.
        def with_velocity(velocity)
          raw = Event.raw7(velocity)
          raw = MB::M.max(raw, 1) if type == :note_on
          b = type == :note_on ? Event.note_on_bytes(channel, note, raw, pitch: pitch, reverse: reverse) : Event.note_bytes(type, channel, note, raw)
          with(velocity: velocity.to_f, value: velocity.to_f, raw: raw, bytes: b)
        end

        # Returns a note event (note-on, note-off, poly pressure, or glide)
        # moved by +step+: scale degrees of +:scale+ (a Scale, a name like
        # :minor, or nil for the chromatic scale, whose degrees are
        # semitones) for numbers, or an exact Interval (`7.st`, `1.oct`).
        # Other events are returned unchanged.  See Transform::Steps.
        #
        #     e.transpose(12)                          # an octave up
        #     e.transpose(2, scale: Scale[:minor, :a])  # two steps up A minor
        def transpose(step, scale: nil, root: nil)
          return self unless note? || type == :poly_pressure || (type == :glide && note)
          with_note(Transform::Transpose.whole(Transform::Steps.new(step, scale: scale, root: root).apply(note)))
        end

        # Returns this event on 0-based +channel+ (0..15), rebuilding its
        # bytes.  Events without a channel are returned unchanged.
        def with_channel(channel)
          return self if self.channel.nil? || channel == self.channel
          raise ArgumentError, "MIDI channels are Integers from 0 to 15 (got #{channel.inspect})" unless channel.is_a?(Integer) && channel.between?(0, 15)

          return with(channel: channel, bytes: bytes && Event.note_on_bytes(channel, note, raw, pitch: pitch, reverse: reverse)) if type == :note_on

          b = bytes
          if b && !b.empty? && b.getbyte(0) >= 0x80 && b.getbyte(0) < 0xf0
            b = b.dup
            b.setbyte(0, (b.getbyte(0) & 0xf0) | channel)
          end
          with(channel: channel, bytes: b)
        end

        def to_s
          t = MB::M.sigfigs(time.to_f, 6)
          desc = case type
                 when :note_on, :note_off then "#{note} v#{MB::M.sigfigs(velocity, 3)}#{' legato' if legato}#{' rev' if reverse}"
                 when :choke, :glide then note.to_s
                 when :cc, :poly_pressure then "#{note}=#{MB::M.sigfigs(value, 3)}"
                 when :bend then "#{MB::M.sigfigs(value, 4)}#{" (#{MB::M.sigfigs(bend_semitones, 4)} st)" if bend_range}"
                 when :sysex then "#{bytes.bytesize} bytes"
                 when :program then Program.show(value).to_s
                 when :param then EventFormat.param_text(self) # (the one parameter text)
                 else value.inspect
                 end
          # (shown counted from 1, as synths show channels and programs;
          # the fields stay the wire's 0-based numbers)
          "#{type}#{"/ch#{Channel.show(channel)}" if channel} #{desc} @#{t}s"
        end
      end
    end
  end
end
