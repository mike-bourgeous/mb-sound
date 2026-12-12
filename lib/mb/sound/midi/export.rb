require 'midilib'

module MB
  module Sound
    module MIDI
      # Standard MIDI File export (midi-export-1, 2026-12-12;
      # design/notes/midi.md, MIDI file export): clips, kits, and streams
      # (Sequence::Clip#save_midi, Sequence::Kit#save_midi,
      # Stream#save_midi), what a song's tracks played in an offline render
      # (Export::Recorder; console MidiMethods#save_midi), and a take's
      # MIDI log (Take#save_midi).  Files are format 1 at 960 PPQN: a
      # conductor track with the tempo map, meters, and section markers,
      # then one track per clip or set track.  Our importer (midi_clip,
      # midi_kit) reads them back to the same notes, within the losses
      # listed below.
      #
      # What becomes what:
      # - Notes: note-ons and note-offs at their positions (whole notes,
      #   rounded to the nearest tick), velocities as MIDI 1..127 (an
      #   accent is velocity: Clip::ACCENT_VELOCITY 1.0 is 127, the default
      #   0.75 is 95; the accent flag itself doesn't come back).
      # - Slides: the slid note's overlap into the next note (Seq's
      #   SLIDE_LEGATO), the usual MIDI spelling of a 303 slide, which
      #   midi_clip's +slides: :auto+ reads back as a slide.
      # - Pitch marks: a pitch bend before the marked note-on at a bend
      #   range of Event::PITCH_MARK_BEND_RANGE (24 semitones), set at the
      #   track's start with RPN 0; the next unmarked note gets the bend
      #   back.  They come back as a bend lane, not as marks.  Bend lanes of
      #   such a track are rescaled to the same range.
      # - Flams: a grace note (Drums::Flams::GRACE of the velocity) the
      #   flam's spacing before the main hit, which stays on its step; they
      #   come back as two notes.
      # - Reverse marks: CC 89 around the note-on (Event::REVERSE_CC).
      # - Controller lanes: CCs, pitch bend (with the lane's RPN 0 range),
      #   channel and poly pressure as the clip sends them.
      # - Left out: channel mode messages (CC 120-127: a ring-out's sound
      #   off), notes without MIDI bytes (fractional pitches), and voice
      #   allocation events.
      module Export
        # Pulses per quarter note of written files.
        PPQN = 960

        # One event to write: +pos+ (Rational whole notes from the file's
        # start), the MIDI::Event, +flam+ (whole notes between the flam's
        # grace note and its main hit, or nil), and +source+ (an Integer:
        # identical messages at one tick from different sources of one
        # track are written once, as when a mono patch reads its clip
        # through two Notes).
        Row = Data.define(:pos, :event, :flam, :source)

        # One track to write: its +name+, +channel+ (0-based, as on the
        # wire; nil keeps each event's own), +rows+ (Rows), and whether it
        # plays +drums+.
        Track = Data.define(:name, :channel, :rows, :drums)

        # What a save wrote: the +path+, its +tracks+ ([name, channel
        # counted from 1, note count] rows), the +skipped+ set tracks
        # ([name, why] rows), the +length+ (whole notes), and +notes+
        # without MIDI bytes left out.  Prints a few lines.
        Result = Data.define(:path, :tracks, :skipped, :length, :dropped) do
          def to_s
            lines = ["wrote #{path}: #{tracks.length} track#{'s' unless tracks.length == 1}, #{RubyValue.to_ruby(length)} whole notes"]
            tracks.each { |name, ch, notes| lines << "  #{name} (ch #{ch}): #{notes} note#{'s' unless notes == 1}" }
            skipped.each { |name, why| lines << "  skipped #{name}: #{why}" }
            lines << "  left out #{dropped} note#{'s' unless dropped == 1} without MIDI bytes (fractional pitches)" if dropped > 0
            lines.join("\n")
          end
          alias_method :inspect, :to_s

          def pretty_print(q) = q.text(to_s)
        end

        module_function

        # The tick of +pos+ whole notes (exact Rational arithmetic, then the
        # nearest tick).
        def tick(pos)
          (pos.to_r * 4 * PPQN).round
        end

        # A time signature [numerator, denominator] for a bar length in
        # whole notes (Sequence::Transport.meter_label: 1 -> 4/4, 3/4r ->
        # 3/4, 7/8r -> 7/8), or nil if MIDI can't write it (a denominator
        # that isn't a power of two).
        def time_signature(bar_length)
          n, d = Sequence::Transport.meter_label(bar_length).split('/').map(&:to_i)
          return nil unless d && d > 0 && (d & (d - 1)).zero? && n.between?(1, 255)
          [n, d]
        end

        # Writes a Standard MIDI File at +path+ from +tracks+ (Tracks; empty
        # ones are left out), +tempos+ ([pos, bpm] rows), +meters+ ([pos,
        # bar_length] rows), +markers+ ([pos, text] rows), and +length+
        # (whole notes: the end of track; notes still held there end
        # there).  +name+ names the conductor track.  Returns a Result.
        def write(path, tracks:, tempos:, meters:, length:, markers: [], name: nil, skipped: [])
          seq = ::MIDI::Sequence.new
          seq.ppqn = PPQN
          end_tick = tick(length)

          conductor = ::MIDI::Track.new(seq)
          conductor.name = name || 'Conductor'
          meta = []
          last_bpm = nil
          tempos.each do |pos, bpm|
            next if bpm == last_bpm
            last_bpm = bpm
            meta << [tick(pos), ::MIDI::Tempo.new((60_000_000r / bpm.to_r).round)]
          end
          last_meter = nil
          meters.each do |pos, bar_length|
            next if bar_length == last_meter
            last_meter = bar_length
            sig = time_signature(bar_length) or next
            meta << [tick(pos), ::MIDI::TimeSig.new(sig[0], Math.log2(sig[1]).round, 24, 8)]
          end
          markers.each { |pos, text| meta << [tick(pos), ::MIDI::Marker.new(text.to_s.b.bytes)] }
          place(conductor, meta, end_tick)
          seq.tracks << conductor

          written = []
          dropped = 0
          tracks.each do |t|
            messages, notes, nobytes = messages_for(t, length)
            if messages.empty?
              # (a tween's or control clip's values, not MIDI notes)
              skipped += [[t.name, 'its notes are values, not MIDI note numbers (a tween or control clip)']] if nobytes > 0
              next
            end
            dropped += nobytes

            mt = ::MIDI::Track.new(seq)
            mt.name = t.name.to_s
            place(mt, messages.map { |tk, m| [tk, midilib_event(m)] }, end_tick)
            seq.tracks << mt
            first = messages.find { |_, m| m[0] < 0xf0 }
            ch = t.channel || (first ? first[1][0] & 0x0f : 0)
            written << [t.name, ch + 1, notes]
          end

          File.open(path, 'wb') { |f| seq.write(f) }
          Result.new(path: path, tracks: written, skipped: skipped, length: Rational(end_tick, 4 * PPQN), dropped: dropped)
        end

        # The messages of +track+ as [tick, byte Array] rows in order, the
        # number of notes, and the number of note-ons without bytes left
        # out (see the module description).  Rows at or after +length+
        # whole notes are left out except note-offs of notes started
        # before; notes still held after the last row end at +length+.
        def messages_for(track, length)
          ch = track.channel
          rows = track.rows.each_with_index.sort_by { |r, i| [r.pos, i] }.map!(&:first)
          marks = rows.any? { |r| r.event.note_on? && r.event.pitch }
          range = Event::PITCH_MARK_BEND_RANGE

          out = [] # [tick, order, source, bytes, kind]
          order = 0
          add = ->(tk, src, m, kind = nil) { out << [tk, order += 1, src, m, kind] }
          nobytes = 0
          if marks
            c = ch || rows.find { |r| r.event.channel }&.event&.channel || 0
            [[101, 0], [100, 0], [6, range.to_i], [38, 0], [101, 127], [100, 127]].each { |n, v| add.(0, -1, [0xb0 | c, n, v], :rpn) }
          end

          rows.each do |r|
            e = r.event
            next if r.pos >= length && !e.note_off?
            next if r.pos < 0

            bytes = e.bytes
            if bytes.nil?
              nobytes += 1 if e.note_on?
              next
            end
            msgs = split(bytes)
            tk = tick(r.pos)
            if marks && e.type == :bend
              # (a lane's bend at the marks' range)
              raw = Event.bend_raw(e.bend_semitones / range)
              msgs = [[0xe0 | e.channel, raw & 0x7f, raw >> 7]]
            end
            if r.flam && e.note_on?
              note = msgs.find { |m| m[0] & 0xf0 == 0x90 }
              if note
                gt = [tick(r.pos - r.flam), 0].max
                gt = tk - 1 if gt >= tk && tk > 0
                add.(gt, r.source, [note[0], note[1], [(note[2] * Drums::Flams::GRACE).round, 1].max], (:marked if e.pitch))
                add.(tk, r.source, [0x80 | (note[0] & 0x0f), note[1], Event::DEFAULT_RELEASE])
              end
            end
            # (a pitch mark's bend comes before its note-on in the
            # event's bytes: Event.note_on_bytes)
            kind = e.note_on? && e.pitch ? :marked : nil
            msgs.each { |m| add.(tk, r.source, m, kind) }
          end

          out.sort_by! { |tk, o, *| [tk, o] }
          finish_messages(out, ch, marks, tick(length)) + [nobytes]
        end

        # Channels, duplicates, held notes, and mark bends (see
        # #messages_for).  Returns [rows, notes].
        def finish_messages(out, ch, marks, end_tick)
          result = []
          notes = 0
          seen = {}
          held = {} # [channel, key] => true
          # (a key struck again ends its note there; that note's own
          # note-off is then skipped, as midi_clip reads it)
          skip = Hash.new(0)
          lane_bend = Hash.new(8192) # channel => the last bend a lane sent
          mark_bent = {} # channel => true while a pitch mark's bend holds
          out.each do |tk, _o, src, m, kind|
            m = m.dup
            status = m[0] & 0xf0
            m[0] = status | ch if ch && m[0] < 0xf0
            c = m[0] & 0x0f
            next if status == 0xb0 && m[1] >= 120 # (channel mode messages)
            next if marks && kind != :rpn && status == 0xb0 && [101, 100, 6, 38].include?(m[1]) # (the marks' RPN 0 stands)

            key = [tk, m]
            other = seen[key]
            next if other && other != src # (the same message from another source of the track)
            seen[key] = src

            case status
            when 0x90
              if m[2] == 0
                next unless note_off(held, skip, c, m[1])
              else
                if held[[c, m[1]]]
                  result << [tk, [0x80 | c, m[1], Event::DEFAULT_RELEASE]]
                  skip[[c, m[1]]] += 1
                end
                held[[c, m[1]]] = true
                notes += 1
                if marks && kind != :marked && mark_bent.delete(c)
                  # (the note after a marked one plays at the lane's bend)
                  b = lane_bend[c]
                  result << [tk, [0xe0 | c, b & 0x7f, b >> 7]]
                end
              end
            when 0x80
              next unless note_off(held, skip, c, m[1])
            when 0xe0
              if marks && kind == :marked
                mark_bent[c] = true
              elsif marks
                lane_bend[c] = m[1] | (m[2] << 7)
                mark_bent.delete(c)
              end
            end
            result << [tk, m]
          end
          last = result.last ? MB::M.max(result.last[0], end_tick) : end_tick
          held.each_key { |c, k| result << [last, [0x80 | c, k, Event::DEFAULT_RELEASE]] }
          [result, notes]
        end

        # True if a note-off for +key+ on channel +c+ ends a held note (see
        # #finish_messages).
        def note_off(held, skip, c, key)
          k = [c, key]
          if skip[k] > 0
            skip[k] -= 1
            false
          else
            !held.delete(k).nil?
          end
        end

        # Splits a String of MIDI bytes into one Array per channel message
        # (system messages are left out).
        def split(bytes)
          b = bytes.bytes
          msgs = []
          i = 0
          while i < b.length
            status = b[i]
            if status < 0x80 || status >= 0xf0
              i += 1
              next
            end
            n = Event::DATA_BYTES[Event::CHANNEL_TYPES[(status >> 4) - 8]]
            msgs << b[i, n + 1] if i + n < b.length
            i += n + 1
          end
          msgs
        end

        # A midilib event for one channel message (an Array of bytes).
        def midilib_event(m)
          c = m[0] & 0x0f
          case m[0] & 0xf0
          when 0x80 then ::MIDI::NoteOff.new(c, m[1], m[2])
          when 0x90 then ::MIDI::NoteOn.new(c, m[1], m[2])
          when 0xa0 then ::MIDI::PolyPressure.new(c, m[1], m[2])
          when 0xb0 then ::MIDI::Controller.new(c, m[1], m[2])
          when 0xc0 then ::MIDI::ProgramChange.new(c, m[1])
          when 0xd0 then ::MIDI::ChannelPressure.new(c, m[1])
          when 0xe0 then ::MIDI::PitchBend.new(c, m[1] | (m[2] << 7))
          end
        end

        # Puts midilib +events+ ([tick, event] rows in order) in +track+,
        # ending it at +end_tick+ (or its last event).
        def place(track, events, end_tick)
          last = 0
          events.each do |tk, ev|
            ev.time_from_start = tk
            last = tk if tk > last
            track.events << ev
          end
          eot = ::MIDI::MetaEvent.new(::MIDI::META_TRACK_END)
          eot.time_from_start = MB::M.max(end_tick, last)
          track.events << eot
          # (a stable sort: events on one tick keep their order)
          track.recalc_delta_from_times
        end
      end
    end
  end
end

require_relative 'export/clips'
require_relative 'export/recorder'
require_relative 'export/songs'
require_relative 'export/takes'
require_relative 'export/save_methods'
