module MB
  module Sound
    module Sequence
      # A single note or hit within a Clip.
      #
      # +start+ and +length+ are Rational numbers of whole notes from the start
      # of the clip.  +value+ is usually a MIDI note number, but may be any
      # Numeric (e.g. a filter cutoff for a control sequence).  +velocity+
      # ranges from 0 to 1.  +probability+ is the chance from 0 to 1 that the
      # event plays in any given loop cycle (nil means always).  +accented+
      # and +slid+ are true for notes marked as accented or slid in a Seq (see
      # Seq::Step#accent and #slide): a slid note overlaps the next one, and
      # Clip#legato leaves it alone.  +condition+ is nil (every cycle) or
      # [n, from]: the event plays every +n+th loop cycle starting with
      # cycle +from+ (counting from 1; Elektron's "from:n" trig condition;
      # see Seq::Step#every and Clip#every).  +fill_mark+ is nil (plays in and
      # out of fills) or [mode, name]: mode :fill plays only during fills
      # (only fill +name+ if given), :nofill only outside them (outside fill
      # +name+ if given); fills come from a playing song form (see
      # Seq::Step#fill, Clip#fill, and FillMap).  +pitch+ is nil or a pitch
      # mark in semitones (Seq::Step#pitch; samplers play the note's slice
      # that much higher; Clip#transpose moves it instead of +value+).
      # +flam+ is nil, true, or seconds: a flam mark (Seq::Step#flam; drum
      # kits play a grace stroke, then the hit that long later, true for
      # the kit's own spacing).  +reverse+ is nil or true: a reverse mark
      # (chop-gen-1: a drummer chop's reversed step, `[k, 0, rev: true]`):
      # sampler voices play the note's sample backwards
      # (Notes#reverse_mark), drum machines swell their synthesized voices
      # into the next step (MIDI::Transform::Swell), and MIDI 1.0 sends it
      # as MIDI::Event::REVERSE_CC around the note-on.
      #
      # +length+ is the length as written; +legato+ is the share of it the
      # note sounds for (Clip#legato: 0.99 for notes a seq or generator
      # writes, Clip::LEGATO; more than 1 overlaps the next note), or nil for
      # all of it (a recorded, imported, or listed note's own length), or
      # false for a note whose length something else decided from the notes
      # before it (an arpeggiator's steps), which a track's legato knob
      # leaves alone.  It is a setting beside the length, so the last one
      # said wins and transforms see whole steps.  +last+ is the length it is
      # a share of when that isn't the whole note: a tied note's last step
      # (nil for the whole).  #sounds is the length that is heard.
      Event = Struct.new(:start, :length, :value, :velocity, :probability, :accented, :slid, :condition, :fill_mark, :pitch, :flam, :reverse, :legato, :last, keyword_init: true) do
        # True if the event plays when the fills named +names+ (an Array,
        # empty outside fills) are playing (see +fill_mark+).
        def plays_in_fill?(names)
          return true if fill_mark.nil?
          mode, name = fill_mark
          active = name ? names.include?(name) : !names.empty?
          mode == :fill ? active : !active
        end

        # A reverse mark as events keep it: true, or nil for none (from
        # true, false, or nil).
        def self.reverse_mark(x)
          raise ArgumentError, "An event's reverse: mark is true or false (got #{x.inspect})" unless x == true || x == false || x.nil?
          x ? true : nil
        end

        # An Event from an events row: [start, length, value, velocity],
        # plus a Hash of note marks (ROW_MARKS) when it has any.  Starts
        # and lengths are exact whole notes (Rationals or Integers); values
        # are numbers or Pitches (a Note is its number, as in a seq: C3 is
        # 48, a detuned one its fractional number; clip-editor-2, so rows
        # printed with note names load as the numbers they were);
        # velocities numbers from 0 to 1.  How
        # SequenceMethods#events and NoteEdit's +add:+ read their rows (one
        # reader, one set of messages).  +velocity:+, if given, is the
        # velocity of a row given as [start, length, value] (or with marks
        # after the value).
        def self.from_row(row, velocity: nil)
          short = velocity.nil? ? 4 : 3
          unless row.is_a?(Array) && row.length.between?(short, 5)
            raise ArgumentError, "Event rows are Arrays [start, length, value, #{velocity.nil? ? 'velocity' : '(velocity)'}, { marks }] (got #{row.inspect})"
          end
          start, len, value, vel, marks = row
          value = value.detune == 0 ? value.number : value.detuned_number if value.is_a?(MB::Sound::Note)
          if !velocity.nil? && (vel.nil? || vel.is_a?(Hash))
            marks = vel if vel.is_a?(Hash) && marks.nil?
            vel = velocity
          end
          [start, len].each { |t|
            raise ArgumentError, "Event starts and lengths are whole notes (got #{t.inspect})" unless t.is_a?(Numeric) && t.real? && !t.is_a?(Float)
          }
          raise ArgumentError, "Event lengths can't be negative (got #{len})" if len < 0
          raise ArgumentError, "Event values are numbers or Pitches (got #{value.inspect})" unless (value.is_a?(Numeric) && value.real?) || value.is_a?(MB::Sound::Pitch)
          raise ArgumentError, "Event velocities are numbers from 0 to 1 (got #{vel.inspect})" unless vel.is_a?(Numeric) && vel.real?
          marks ||= {}
          raise ArgumentError, "Event marks are a Hash (got #{marks.inspect})" unless marks.is_a?(Hash)
          unknown = marks.keys - Event::ROW_MARKS
          raise ArgumentError, "Unknown event marks #{unknown.map(&:inspect).join(', ')} (#{Event::ROW_MARKS.join(', ')})" unless unknown.empty?
          marks = marks.merge(reverse: reverse_mark(marks[:reverse])) if marks.key?(:reverse)
          marks = marks.merge(legato: marks[:legato] && Clip.legato_mark(Clip.check_legato(marks[:legato]))) if marks.key?(:legato)
          if (l = marks[:last]) && !(l.is_a?(Rational) && l > 0 && l <= len)
            raise ArgumentError, "An event's last: is the length of its last step in whole notes, up to its length (got #{l.inspect})"
          end
          Event.new(start: start.to_r, length: len.to_r, value: value, velocity: vel, **marks)
        end

        # The events row of this event: [start, length, value, velocity],
        # plus a Hash of its marks when it has any (see .from_row; what
        # #to_ruby prints for clips without a recipe).
        def to_row
          marks = Event::ROW_MARKS.to_h { |k| [k, self[k]] }.compact
          marks.delete(:legato) if legato == false
          [start, length, value, velocity, *(marks.empty? ? [] : [marks])]
        end

        # True for values Event#to_s prints as note names: Integers from
        # 12 (C0) to 127 (G9).  Lower ones are more often semitone or
        # degree offsets (a transpose clip) than notes below 16 Hz.
        def self.note_value?(v)
          v.is_a?(Integer) && v >= 12 && v <= 127
        end

        # The name of MIDI note +number+ (an Integer 0..127), e.g. "Fs2",
        # as MB::Sound::Note spells it (the constant you would type).
        def self.note_name(number)
          (@note_names ||= Array.new(128) { |n| MB::Sound::Note.new(n).name.freeze }.freeze)[number]
        end

        # The time at which the event ends as written, in whole notes (a
        # gated note stops before it: #sounds).
        def end_time
          start + length
        end

        # How long the note is heard, in whole notes: +share+ (its #legato
        # by default) of its length, or of its last step for a tied one.  A
        # slid note's length is what it sounds for already.
        def sounds(share = legato)
          return length if share.nil? || slid || legato == false
          return length * share if last.nil?
          length - last + last * share
        end

        # A copy written +len+ whole notes long from +at+, sounding for the
        # same share of it.
        def sized(len, at: start)
          with(start: at, length: len, last: last && MB::M.min(last, len))
        end

        # A copy that is heard for +len+ whole notes: its length as written
        # is what gives that (#sounds).
        def sounding(len)
          return sized(len) if legato.nil? || slid || legato == false
          tied = last && len + last * (1 - legato)
          sized(tied && tied >= last ? tied : len / legato)
        end

        # Returns a copy of this event with the given attributes changed.
        def with(**changes)
          dup.tap { |e| changes.each { |k, v| e[k] = v } }
        end

        # The event as text, e.g. "C4@1/4+n8 v1.0 !": the value (a note
        # name for note numbers, see Event.note_value?), @ the start in
        # whole notes, + the length, then velocity and marks.  +names:+
        # nil decides per value; true or false names every Integer value
        # or none (Clip#to_s decides once per clip, so a clip of
        # semitone offsets like seq(0, 7, 12) prints numbers throughout).
        def to_s(names: nil)
          t = start.denominator == 1 ? start.numerator : start
          v = value
          text = if v.is_a?(MB::Sound::Pitch)
                   v.to_s
                 elsif v.is_a?(Numeric)
                   (names.nil? ? Event.note_value?(v) : names && v.is_a?(Integer) && v.between?(0, 127)) ? Event.note_name(v) : MB::M.sigfigs(v, 6)
                 else
                   v.inspect
                 end
          s = "#{text}@#{t}+#{Duration.format(length)}"
          s << " v#{MB::M.sigfigs(velocity, 3)}" if velocity != Clip::DEFAULT_VELOCITY
          s << " p#{probability}" if probability
          s << " #{condition[1]}:#{condition[0]}" if condition
          s << " #{fill_mark[0]}#{fill_mark[1] ? ":#{fill_mark[1]}" : ''}" if fill_mark
          s << ' !' if accented
          s << ' ~' if slid
          s << " legato#{MB::M.sigfigs(legato.to_f, 4)}" if legato && legato != Clip::LEGATO
          s << " pitch#{pitch >= 0 ? '+' : ''}#{MB::M.sigfigs(pitch, 4)}" if pitch
          s << (flam == true ? ' flam' : " flam#{MB::M.sigfigs(flam * 1000, 3)}ms") if flam
          s << ' rev' if reverse
          s
        end

        include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)
        def inspect
          "#<Event #{self}>"
        end
      end

      # Note marks an events row (SequenceMethods#events, NoteEdit's add:)
      # may give in its trailing Hash (see Event.from_row).
      Event::ROW_MARKS = [:probability, :accented, :slid, :condition, :fill_mark, :pitch, :flam, :reverse, :legato, :last].freeze
    end
  end
end
