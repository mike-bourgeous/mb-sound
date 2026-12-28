module MB
  module Sound
    class Notes
      # Base for nodes that follow the held notes of the stream with a
      # NoteStack (last-note priority when notes overlap; see Notes).
      # Note-ons push, note-offs pop, and :choke events, all sound off (CC
      # 120), and all notes off (CC 123-127) release every note.
      class NoteNode < Node::Held
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @stack = NoteStack.new
        end

        # True if a note-on read so far has no note-off yet (see
        # Notes#held?).
        def held?
          @stack.held?
        end

        # The notes it holds (as MIDI::Allocator#notes_now's).
        def notes_now
          @stack.entries.map { |e| MIDI::Allocator::NoteNow.new(channel: e.key[0], note: e.note, velocity: e.velocity.to_f, held: e.count) }
        end

        private

        # Its own NoteStack knows the held notes (see Node#end_held?).
        def end_held?
          @stack.held?
        end

        def handle(event)
          case event.type
          when :note_on
            @stack.note_on(event)
            note_on(event)

          when :note_off
            top = @stack.top
            note_off(event) if @stack.note_off(event)
            uncovered(@stack.top) if @stack.top && !@stack.top.equal?(top)

          when :choke
            @stack.clear

          when :cc
            @stack.clear if event.all_sound_off? || event.all_notes_off?
            other(event)

          else
            other(event)
          end
        end

        # Called for each note-on.
        def note_on(event)
        end

        # Called for each note-off of a held note.
        def note_off(event)
        end

        # Called when releasing the newest note uncovers an older held
        # NoteStack::Entry (the mono note returns to it).
        def uncovered(entry)
        end

        # Called for other events (e.g. :glide, :cc).
        def other(event)
        end
      end

      # For a node that tells touching notes from overlapping ones by its
      # NoteStack (@stack; see MIDI::Touching): it reads the end of a held
      # note before a note that starts on the same sample.  Not from live input:
      # there the order is what the hands did.
      module Touches
        private

        def items(events, chase, from, rate, count)
          return super if events.length < 2 || MIDI::Touching.live?(@stream)
          super(MIDI::Touching.ends_first(events, @stack.method(:count)) { |e| offset(e.time, from, rate, count) }, chase, from, rate, count)
        end

        # Notes the end of held note +event+, for #touches?.
        def note_ended(event)
          @ended_at = @stack.held? ? nil : event.time
        end

        # True if note-on +event+ starts on the sample where the last note
        # ended.  Not on a lane of a polyphonic Synth, where the last note
        # was another voice of the chord.
        def touches?(event)
          !@ended_at.nil? && !MIDI::Touching.live?(@stream) && ((event.time - @ended_at) * @sample_rate).abs < 1 && !(@stream.respond_to?(:allocator) && !@stream.allocator.mono?)
        end
      end

      # For a node that asks which notes are legato (MIDI::Touching) by its
      # NoteStack (@stack): those that overlap or touch the last one, or are
      # marked so.  Not on a lane of a polyphonic Synth, where each note has
      # a voice of its own: the last note there was another of the chord.
      module Joins
        include Touches

        # Moves the times this node keeps by +by+ seconds of its stream's time,
        # and those it keeps in samples to rate +to+ from +from+: it has the
        # state of a node of another graph, whose stream has a zero of its own
        # (Session::Carry), or starts later than it was made to (Node#arrive).
        def moved_in_time(by, from: @sample_rate, to: @sample_rate)
          @ended_at += by if @ended_at
          at = ->(v) { v.nil? || v.infinite? ? v : ((v / from.to_r + by) * to.to_r).to_f.round(3) }
          @strike_times = @strike_times.transform_values(&at) if @strike_times
          @later = at.(@later)&.round if @later
          self
        end

        private

        # Before note-on +event+ is put on the stack.
        def joined?(event)
          mono_voice? && (@stack.held? || event.legato? || touches?(event))
        end

        def mono_voice?
          !(@stream.respond_to?(:allocator) && !@stream.allocator.mono?)
        end

        # The sample of the stream's time at offset +off+ of the block that
        # starts at stream time +from+ (nil: outside a block, Node#take_in).
        def sample_at(from, off) = ((from || @reader.cursor) * step_rate).round + off
      end

      # 1 while any note is held, else 0 (see Notes#gate).
      class Gate < NoteNode
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @node_type_name = 'Notes Gate'
        end

        def ends_graph?
          true
        end

        private

        def level
          @stack.held? ? 1.0 : 0.0
        end
      end

      # The note number of the newest held note, held after it is released
      # (see Notes#number).
      #
      # With +chase: false+ content jumps leave the number alone (see
      # Notes#number); with +chase: :resume+ only jumps that resume a note
      # on this lane move it (Notes#resumes?: the resumed note is the latest
      # note-on of a sampler voice that plays it).
      #
      # With +marks: true+ (Notes#freq and NotePitch, so `v.hz` and
      # `v.freq`; maintainer decision 2026-10-18) each note's pitch mark
      # (MIDI::Event#pitch, e.g. a cents scale's `micro: :mark` notes) is
      # added to its number; notes without a mark give the same numbers
      # either way.
      class Number < NoteNode
        settings :@marks, :@chase

        def initialize(stream, notes: nil, sample_rate: 48000, marks: false, chase: true)
          super(stream, notes: notes, sample_rate: sample_rate)
          @marks = marks
          @chase = chase
          first_value
          @node_type_name = 'Notes Number'
        end

        # True if pitch marks are added to note numbers (see the class
        # description).
        def marks?
          @marks
        end

        # The current note number (Float).
        def value
          @number
        end

        private

        def first_value
          first = @stream.first_note
          @number = first ? marked_number(first) : DEFAULT_NUMBER
        end

        def level
          @number
        end

        def note_on(event)
          @number = marked_number(event)
        end

        def uncovered(entry)
          @number = marked_number(entry)
        end

        # (+chase: false+ keeps the latest note-on's number: see
        # Notes#number)
        def chase(event)
          @number = marked_number(event) if @chase == true
        end

        # (+chase: :resume+ takes a resumed note's number as a note-on's)
        def chase_item(c)
          return super unless @chase == :resume
          @number = marked_number(c.event) if resumes_here?(c)
        end

        # The note number of +e+ (an Event or NoteStack::Entry), plus its
        # pitch mark if marks are on and it has one.
        def marked_number(e)
          n = number_of(e.note)
          @marks && e.pitch ? n + e.pitch : n
        end
      end

      # The velocity (0..1) of the latest note-on (see Notes#velocity).
      class Velocity < NoteNode
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          first_value
          @node_type_name = 'Notes Velocity'
        end

        def value
          @velocity
        end

        private

        def first_value
          @velocity = @stream.first_note&.velocity.to_f
        end

        def level
          @velocity
        end

        def note_on(event)
          @velocity = event.velocity.to_f
        end

        def chase(event)
          @velocity = event.velocity.to_f
        end
      end

      # The latest note-on's pitch mark in semitones (MIDI::Event#pitch; 0
      # for notes without one), held until the next note-on (see
      # Notes#pitch_mark).
      class PitchMark < NoteNode
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @pitch = stream.first_note&.pitch.to_f
          @node_type_name = 'Notes PitchMark'
        end

        def value
          @pitch
        end

        private

        def level
          @pitch
        end

        def note_on(event)
          @pitch = event.pitch.to_f
        end

        def chase(event)
          @pitch = event.pitch.to_f
        end
      end

      # 1 while the latest note-on is reversed, else 0 (see
      # Notes#reverse_mark): its reverse mark (MIDI::Event#reverse, from a
      # clip event's), or, from live MIDI 1.0, MIDI::Event::REVERSE_CC at 64
      # or more on its channel when it played (a pedal or button held).
      class ReverseMark < NoteNode
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @held = [false] * 16
          @reverse = stream.first_note&.reverse ? 1.0 : 0.0
          @node_type_name = 'Notes ReverseMark'
        end

        def value
          @reverse
        end

        private

        def level
          @reverse
        end

        def note_on(event)
          @reverse = event.reverse || (event.channel && @held[event.channel]) ? 1.0 : 0.0
        end

        def chase(event)
          @reverse = event.reverse ? 1.0 : 0.0
        end

        def other(event)
          return unless event.type == :cc && event.note == MIDI::Event::REVERSE_CC && event.channel
          @held[event.channel] = event.raw >= 64
        end
      end

      # The latest note-on's flam mark (MIDI::Event#flam), held until the
      # next note-on: 0 for none, seconds, or DEFAULT (-1) for a mark of
      # true (the kit's spacing); see Notes#flam_mark.
      class FlamMark < NoteNode
        # The value of a flam mark of true.
        DEFAULT = -1.0

        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @flam = FlamMark.encode(stream.first_note&.flam)
          @node_type_name = 'Notes FlamMark'
        end

        # The node value for an event's flam mark.
        def self.encode(flam)
          flam == true ? DEFAULT : flam.to_f
        end

        def value
          @flam
        end

        private

        def level
          @flam
        end

        def note_on(event)
          @flam = FlamMark.encode(event.flam)
        end

        def chase(event)
          @flam = FlamMark.encode(event.flam)
        end
      end

      # 1 while the latest note's velocity is at least +threshold+, else 0
      # (see Notes#accent).
      class Accent < Velocity
        attr_reader :threshold

        settings :@threshold

        include GraphNode::Declared
        param :threshold, -> { (0.0..1.0).at(0.8) }, role: :level, place: 0, deliver: true, description: 'Velocity an accent starts at', write: ->(v) { @threshold = v.to_f }

        def initialize(stream, threshold:, notes: nil, sample_rate: 48000)
          @threshold = Float(threshold)
          super(stream, notes: notes, sample_rate: sample_rate)
          @node_type_name = 'Notes Accent'
        end

        def value
          @velocity >= @threshold ? 1.0 : 0.0
        end

        private

        def level
          value
        end
      end

      # An Accent held from strike to strike: a joined note leaves it as it is
      # (see Notes#accent, +struck:+).  What turns is the accent's threshold.
      class StruckAccent < GraphNode::SampleHold
        def initialize(accent, strikes, sample_rate: 48000)
          super
          @node_type_name = 'Notes Struck Accent'
        end
      end

      # The release velocity (0..1) of the latest note-off (see Notes#lift).
      class Lift < NoteNode
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @lift = MIDI::Event::DEFAULT_RELEASE / 127.0
          @node_type_name = 'Notes Lift'
        end

        def value
          @lift
        end

        private

        def level
          @lift
        end

        def note_off(event)
          @lift = event.velocity.to_f if event.velocity
        end
      end

      # A single-sample impulse at every note-on, valued at its velocity
      # (see Notes#trigger).
      class Trigger < Node::Impulse
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @node_type_name = 'Notes Trigger'
        end

        private

        def impulse(event)
          event.velocity if event.type == :note_on
        end
      end

      # A Trigger without legato note-ons (see Notes#trigger's +legato:+):
      # one that overlaps or touches the last note, or is marked legato
      # (MIDI::Event#legato?, as a mono Synth lane gets when a note takes
      # over), gives no impulse: the rule of Notes::Glide and the envelopes
      # (MIDI::Touching).  So such notes glide on without a new strike.
      # Nothing is held after a content jump (a launch, a
      # seek) until a note starts, as for Glide: the chased note gives
      # values, not a key that is down.  It may be long over (a loop that
      # starts with a rest chases its last note), and its note-off never
      # comes (sources drop those of notes they didn't start), so counting
      # it as held kept every later note from striking: silent 808s.
      class LegatoTrigger < Trigger
        include Joins

        # +legato+ nil goes by the voice's, as it plays (Synth's +legato:+,
        # else true): false, and legato notes strike too.
        def initialize(stream, notes: nil, legato: true, sample_rate: 48000)
          super(stream, notes: notes, sample_rate: sample_rate)
          @legato = legato
          @stack = NoteStack.new
          @ended_at = nil
          @node_type_name = 'Notes Legato Trigger'
        end

        # Whether legato notes go on without a strike, as it plays.
        def goes_on? = @legato.nil? ? @notes&.part_legato != false : @legato

        private

        # Impulse#render, also letting go of held notes at chases (which it
        # skips).
        def render(buf, items)
          BufferHelper.zero(buf)
          quiet = 0.0
          items.each do |off, item|
            if item.is_a?(MIDI::Source::Chase)
              @stack.clear
              next
            end

            v = impulse(item)
            if v && v > buf[off]
              buf[off] = v
              quiet = nil
            end
          end
          quiet
        end

        def impulse(event)
          case event.type
          when :note_on
            legato = joined?(event)
            @stack.note_on(event)
            legato && goes_on? ? nil : event.velocity
          when :note_off
            note_ended(event) if @stack.note_off(event)
            nil
          when :choke
            @stack.clear
            nil
          when :cc
            @stack.clear if event.all_sound_off? || event.all_notes_off?
            nil
          end
        end
      end

      # A single-sample impulse of 1 at every :choke event and all sound off
      # (CC 120) (see Notes#choke).
      class Choke < Node::Impulse
        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @node_type_name = 'Notes Choke'
        end

        private

        def impulse(event)
          1.0 if event.type == :choke || event.all_sound_off?
        end
      end
    end
  end
end
