module MB
  module Sound
    module Sequence
      # A Clip built from steps played one after another, where steps may
      # leave their length unset.  The note length methods (#n8, #quarter,
      # #len, etc.) set the length of every unset step, so a whole sequence
      # can share a default:
      #
      #     seq(C4, E4, G4.n4).n8     # two eighth notes and a quarter note
      #
      # Steps that are still unset when the sequence plays or is combined with
      # other clips are quarter notes.
      #
      # Once a Seq is combined with other clips (e.g. with | or &), the result
      # is a plain Clip with every length resolved.
      class Seq < Clip
        # How far a slid note (Step#slide, `~C4`) sounds into the next step,
        # as a legato fraction of its last step: 1.02 overlaps the next note
        # by 2% of a step, so a mono voice glides (Notes::NotePitch#glide
        # with +legato: true+) and legato envelopes don't retrigger.
        SLIDE_LEGATO = 51/50r

        # One step of a Seq.  +value+ is nil for a rest.  +length+ is nil if
        # unset.  +legato+ is the fraction of the step the note sounds for (nil
        # for Clip::LEGATO).  +clip+ is set for a nested Clip that plays in place
        # of a single note.  +chord+ holds every value of a stacked step (an
        # Array or a Generative::Chord given to MB::Sound#seq, ux-fix-1:
        # `seq([C3, E3, G3], chord(:min7, root: :d)).n2`), +value+ its first.
        #
        # Note marks (see MB::Sound::Sequence::NoteMarks for Notes):
        # +accented+ is true for an accented note (#accent, `!C4`: velocity
        # Clip::ACCENT_VELOCITY, or Seq#acid's accent level); +slid+ is true
        # (or a legato fraction above 1) for a note that slides into the
        # next (#slide, `~C4`: it sounds SLIDE_LEGATO of its last step, so
        # it overlaps the next note); +tie+ is true for a step that holds the
        # previous note one more step (MB::Sound::Tie); +reverse+ is true for
        # a note played backwards (Sequence::Event's reverse mark; set by
        # `Step.new(reverse: true)`, no DSL word yet); +nudge+ moves the note
        # that fraction of its step earlier (negative) or later (a grid's
        # `<` and `>` marks, Grid::NUDGE each; nil for none).  Marks return new
        # Steps and chain in any order: `~!A1`, `!A1.up`, `A1.!.~`,
        # `A1.acc.s!.n8`.
        Step = Struct.new(:value, :length, :velocity, :probability, :legato, :clip, :accented, :slid, :tie, :condition, :fill_mark, :pitch, :flam, :chord, :reverse, :nudge, keyword_init: true) do
          # #pitch and #flam below replace the members' readers (and read them
          # without an argument).
          remove_method :pitch, :flam

          include NoteMethods

          # True for a rest (no note, clip, or tie).
          def rest?
            value.nil? && clip.nil? && tie != true
          end

          # True for a tie step (MB::Sound::Tie).
          def tie?
            tie == true
          end

          # True for an accented step (#accent).
          def accented?
            accented == true
          end

          # True for a step that slides into the next (#slide).
          def slid?
            !slid.nil? && slid != false
          end

          # Returns a copy of this step with an accent: the accent flag and
          # Clip::ACCENT_VELOCITY (Seq#acid uses its own accent level).
          # Aliases #acc, #a!, and unary ! (`!A1`).
          def accent
            marked(accented: true, velocity: value.nil? ? velocity : Clip::ACCENT_VELOCITY)
          end
          alias acc accent
          alias a! accent
          alias ! accent

          # Returns a copy of this step that slides into the next note: it
          # sounds +overlap+ of its last step (default SLIDE_LEGATO, 1.02),
          # overlapping the next note-on so a mono voice glides and legato
          # envelopes don't retrigger.  Aliases #s! and unary ~ (`~A1`).
          def slide(overlap = true)
            overlap = Clip.check_legato(overlap) unless overlap == true
            marked(slid: overlap)
          end
          alias s! slide
          alias ~ slide

          # Returns a copy of this step that plays with probability +p+
          # (0..1) in each loop cycle, decided from the clip's seed, the
          # cycle, and the step (see Clip#plays?).  Alias #maybe.
          def chance(p)
            marked(probability: Clip.check_probability(p))
          end
          alias maybe chance

          # Returns a copy of this step that plays every +n+th loop cycle,
          # starting with cycle +from+ (counting from 1): `C4.every(4)`
          # plays on cycles 1, 5, 9, ...; `C4.every(2, from: 2)` on the even
          # ones (Elektron's 2:2).  See Clip#every.
          def every(n, from: 1)
            marked(condition: Clip.check_condition(n, from))
          end

          # Returns a copy of this step that plays only during fills (only
          # fill +name+ if given): Elektron's FILL condition.  A playing
          # song form sets fills at the ends of sections and every few bars
          # (see Form and Clip#fill): `seq(C4, E4, G4.fill, C5.fill(:big))`.
          def fill(name = nil)
            marked(fill_mark: Clip.check_fill(:fill, name))
          end

          # Returns a copy of this step that plays only outside fills
          # (outside fill +name+ if given), e.g. hats that drop out while a
          # fill plays.
          def nofill(name = nil)
            marked(fill_mark: Clip.check_fill(:nofill, name))
          end

          # With +semitones+ (an Interval or a number), a copy of this step
          # with a pitch mark: the note's per-note pitch (MIDI::Event#pitch),
          # which samplers play as their slice or sample that much higher
          # while the note (the key, the slice) stays the same; a chop clip
          # (Sample::Slices#chop) marks every hit, and Clip#transpose moves
          # marked notes' marks instead of their keys.  Without an argument,
          # the mark (semitones, or nil).
          def pitch(semitones = nil)
            return self[:pitch] if semitones.nil?
            marked(pitch: Interval.semitones(semitones).to_f)
          end

          # Returns a copy of this step with a flam mark: drum kits (tr808,
          # tr909, kit) play it as a grace stroke (Drums::Flams::GRACE of
          # its velocity) and then the hit +spacing+ later (seconds or a
          # Length; true, the default, for the kit's flam: spacing, 16 ms
          # unless set).  Other voices ignore it.  `snare.flam`,
          # `D1.flam(25.ms)`, or 'f' / 'F' in a grid.  Read the mark with
          # `step[:flam]`.
          def flam(spacing = true)
            marked(flam: Clip.check_flam(spacing))
          end

          # Returns a copy of this step +octaves+ (default 1; a number or an
          # Interval, `step.up(7.st)`) higher.
          def up(octaves = 1)
            oct(octaves)
          end

          # Returns a copy of this step +octaves+ (default 1) lower.
          def dn(octaves = 1)
            oct(-octaves)
          end
          alias down dn

          # Returns a copy of this step moved by +octaves+ (negative for
          # lower).
          def oct(octaves)
            semitones = Interval.octave_semitones(octaves)
            marked(
              value: value && Sequence.transpose_value(value, semitones), clip: clip&.transpose(semitones),
              chord: chord&.map { |v| Sequence.transpose_value(v, semitones) }
            )
          end

          # Returns a one-step Seq of this step (see NoteMethods for #n8,
          # #quarter, ...).
          def to_seq
            Seq.new([self])
          end

          private

          # A copy with +changes+ (Steps may be frozen, like MB::Sound::Rest).
          def marked(**changes)
            Step.new(**to_h.merge(changes))
          end
        end

        # Converts an item given to MB::Sound#seq into a Step: a Note or
        # Numeric is a note or value, nil or :rest is a rest, and a Clip plays
        # in place.
        def self.step(item)
          case item
          when Step
            item

          when Clip
            Step.new(clip: item, length: item.length)

          when Array, MB::Sound::Generative::Chord
            # A chord: every value sounds for the step
            values = (item.is_a?(Array) ? item : item.notes).map { |v|
              raise ArgumentError, "A chord step holds notes or numbers (got #{v.inspect} in #{item.inspect})" unless v.is_a?(Numeric) || v.is_a?(MB::Sound::Pitch)
              step(v).value
            }
            raise ArgumentError, 'A chord step needs at least one note (nil is a rest)' if values.empty?
            Step.new(value: values.first, chord: values.freeze, velocity: DEFAULT_VELOCITY)

          when MB::Sound::Note
            # detuned_number keeps cents (e.g. 'A4+20'); whole notes stay Integers
            Step.new(value: item.detune == 0 ? item.number : item.detuned_number, velocity: DEFAULT_VELOCITY)

          when MB::Sound::Pitch
            # A fixed frequency (e.g. 440.hz), kept as a Pitch (see Notes::Node#number_of)
            Step.new(value: item, velocity: DEFAULT_VELOCITY)

          when Numeric
            Step.new(value: item, velocity: DEFAULT_VELOCITY)

          when nil, :rest
            Step.new

          when false
            raise ArgumentError, 'Cannot sequence false; `!A1.n8` is `!(A1.n8)`: write `(!A1).n8`, `A1.acc.n8`, or `A1.n8.acc`'

          when MB::Sound::Sequence::Kit
            raise ArgumentError, 'A drum grid goes in seq only with other drum grids (seq(verse, fill) plays them in turn as one grid); ' \
              'for notes and grids together, use the grid\'s rows (grid[:bd]) or bars joined with | in one grid'
          else
            raise ArgumentError, "Cannot sequence #{item.inspect}; use Notes (e.g. C4), numbers, nil for a rest, other clips, or an Array of notes for a chord ([C3, E3, G3])"
          end
        end

        # The Event for a note +step+ starting at +start+, held for +total+
        # whole notes (its step plus any ties), the last step being +last+
        # long, of which it sounds for the step's legato (Event#sounds), or
        # into the next step for a +slide+ (true for SLIDE_LEGATO, or a
        # legato fraction).
        def self.note_event(step, start, total, last, slide, value: step.value)
          over = slide ? (slide == true ? SLIDE_LEGATO : slide) : 1
          Event.new(
            start: start, length: total - last + last * over, value: value, velocity: step.velocity,
            legato: slide ? nil : Clip.legato_mark(step.legato || LEGATO), last: slide || last == total ? nil : last,
            probability: step.probability, accented: step.accented || nil, slid: slide ? true : nil,
            condition: step.condition, fill_mark: step.fill_mark, pitch: step[:pitch], flam: step[:flam], reverse: step.reverse
          )
        end

        # The Events of a note +step+ (see .note_event): one per value of a
        # chord step.
        def self.note_events(step, *rest)
          return [note_event(step, *rest)] unless step.chord

          step.chord.map { |v| note_event(step, *rest, value: v) }
        end

        # The Steps in this sequence.
        attr_reader :steps

        # Creates a sequence from a list of items (see Seq.step).  Nested Seqs
        # are flattened so that their unset steps can still be given a length
        # (e.g. `seq(C4, rest, E4).n8`).
        def initialize(items, seed: 0, loop: false, align: :timeline)
          @steps = items.flat_map { |i| i.is_a?(Seq) ? i.steps : [Seq.step(i)] }.freeze

          t = 0r
          events = []
          held = nil # the note being built: [step, start, total length, last step's length, slide]
          @steps.each do |s|
            len = s.length || Duration::DEFAULT
            if s.tie?
              # A tie holds the previous note one more step (a rest after a
              # rest, a clip, or at the start)
              if held
                held[2] += len
                held[3] = len
                held[4] ||= s.slid
              end
            else
              events.concat(Seq.note_events(*held)) if held
              held = nil
              if s.clip
                events.concat(s.clip.events.map { |e| e.with(start: e.start + t) })
              elsif !s.rest?
                # (a nudged step's note starts off the step, drum-grid-1;
                # notes nudged before the clip's start keep their early
                # start, see Clip#first_cycle_events)
                held = [s, s.nudge ? t + s.nudge * len : t, len, len, s.slid]
              end
            end
            t += len
          end
          events.concat(Seq.note_events(*held)) if held

          super(events, length: t, seed: seed, loop: loop, align: align)
        end

        # Returns a looping copy of this Seq (see Clip#loop), still a Seq, so
        # step transforms (#acid, #accent, #len, #permute, ...) keep working
        # on loops: `line.loop.acc`.
        # With a count, `line.loop(4)` is #repeat's Seq (take-friction-2),
        # unmarked: the count says it ends.
        def loop(count = nil, seed: @seed, align: @align)
          return repeated_steps(count) unless count.nil?
          Seq.new(@steps, seed: seed, loop: true, align: align)
        end

        Duration::DIVISIONS.each do |k|
          define_method("n#{k}") { n(k) }
        end

        # Sets the length of every unset step to 1/+k+ of a whole note.  Most
        # common divisions have their own methods, e.g. #n4 or #n16.
        def n(k)
          len(Rational(1, Integer(k)))
        end

        Duration::NAMES.each do |name, k|
          define_method(name) { n(k) }
        end

        # Sets the length of every unset step to +duration+ (an Integer note
        # division or Rational whole notes).
        def len(duration)
          whole = Duration.whole_notes(duration)
          map_steps { |s| s.length ? s : s.to_h.merge(length: whole) }
        end

        # Sets the length of every unset step to +count+ quarter-note beats.
        def beats(count)
          len(count.to_r / 4)
        end

        # Returns a Seq that plays this sequence's steps +count+ times.  Unlike
        # Clip#repeat, the result is still a Seq, so unset lengths can be set
        # afterward:
        #
        #     seq(C4, E4).repeat(4).n8    # eight eighth notes
        def repeat(count)
          out = repeated_steps(count)
          @loop ? out.mark_repeated_loop(count) : out
        end
        alias * repeat

        # (#repeat's and #loop's Seq of +count+ copies)
        def repeated_steps(count)
          raise ArgumentError, "Repeat count must be a positive Integer (got #{count.inspect})" unless count.is_a?(Integer) && count > 0
          # Cycle conditions (Step#every) unroll per copy, as in Clip#repeat
          return repeated(count) if @events.any?(&:condition)
          Seq.new(@steps * count, seed: @seed)
        end
        private :repeated_steps

        # Returns a Seq with every step's length (resolving unset steps to
        # quarter notes) multiplied by +factor+.
        def stretch(factor)
          factor = factor.to_r
          raise ArgumentError, 'Stretch factor must be positive' unless factor > 0
          map_steps { |s|
            len = (s.length || Duration::DEFAULT) * factor
            s.to_h.merge(length: len, clip: s.clip&.stretch(factor))
          }
        end

        # Returns a Seq where every note sounds for +fraction+ of its step (see
        # Clip#legato), keeping unset lengths settable.  Slid notes keep
        # their overlap.  A length instead of a fraction gives every note
        # that length (Clip#note_length).
        def legato(fraction)
          return note_length(fraction) if fraction.is_a?(Duration) || fraction.is_a?(MB::Sound::Length)
          fraction = Clip.check_legato(fraction)
          map_steps { |s| s.to_h.merge(legato: fraction, clip: s.clip&.legato(fraction)) }
        end

        # Returns a Seq with every note moved by +step+ (scale degrees of
        # +:scale+/+:root+, semitones by default, or Intervals; see
        # Clip#transpose).
        def transpose(step, scale: nil, root: nil)
          steps = MIDI::Transform::Steps.new(step, scale: scale, root: root)
          semitones = steps.scale.chromatic? ? Clip.chromatic_semitones(step, steps) : nil
          scale_kwargs = scale.nil? && root.nil? ? {} : { scale: scale, root: root }

          map_steps { |s|
            if s[:pitch]
              # A pitch-marked step (a sampler chop hit) keeps its key
              raise ArgumentError, "Pitch-marked hits (sampler chops) move by semitones; #{self} can't move by degrees of #{steps.scale}" unless semitones
              s.to_h.merge(pitch: s[:pitch] + Interval.semitones(semitones).to_f)
            elsif semitones
              s.to_h.merge(
                value: s.value && Sequence.transpose_value(s.value, semitones), clip: s.clip&.transpose(step, **scale_kwargs),
                chord: s.chord&.map { |v| Sequence.transpose_value(v, semitones) }
              )
            else
              s.to_h.merge(
                value: s.value && steps.apply_value(s.value), clip: s.clip&.transpose(step, **scale_kwargs),
                chord: s.chord&.map { |v| steps.apply_value(v) }
              )
            end
          }
        end

        # Returns a Seq with every note moved into +range+ by octaves (see
        # Clip#within), chords and nested clips too.
        def within(range, *extra)
          MB::Sound::OctaveFold.check_arguments(range, extra)
          fold = MB::Sound::OctaveFold[range]
          map_steps { |s|
            raise ArgumentError, "Pitch-marked hits (sampler chops) keep their keys; #{self} can't move into #{fold}" if s[:pitch]
            s.to_h.merge(value: fold.value(s.value), clip: s.clip&.within(range), chord: s.chord&.map { |v| fold.value(v) })
          }
        end

        # Returns a Seq with the steps in reverse order (nested clips are
        # reversed too; see Clip#reverse), keeping unset lengths settable.
        # Ties (MB::Sound::Tie) stay after the note they hold.
        #
        #     seq(C4, E4, G4).reverse.n8    # G4, E4, C4
        def reverse
          # Ties stay after the step they hold
          units = []
          @steps.each do |s|
            if s.tie? && !units.empty?
              units.last << s
            else
              # (a nudged note mirrors too: early becomes late, as
              # Clip#reverse mirrors its start)
              s = Step.new(**s.to_h, nudge: -s.nudge) if s.nudge
              units << [s.clip ? Step.new(**s.to_h.merge(clip: s.clip.reverse)) : s]
            end
          end
          steps = units.reverse.flatten(1)
          # (and, as Clip#reverse, never before the start: a late last
          # note reversed starts on the first step)
          steps[0] = Step.new(**steps[0].to_h, nudge: nil) if steps[0]&.nudge&.negative?
          Seq.new(steps, seed: @seed, loop: @loop, align: @align)
        end
        alias retrograde reverse

        # Returns a Seq with its notes (values, velocities, probabilities,
        # accents, and slides) moved among the note steps, keeping each
        # step's length, so unset lengths stay settable.  Rests, ties, and
        # nested clips stay where they are (a tie holds whichever note lands
        # before it).
        # See Clip#permute for +order+ and +:seed+; +order+ indexes the note
        # steps only.
        def permute(order = nil, seed: @seed, vary: false)
          return Clip.new(@events, length: @length, loop: @loop, seed: @seed, align: @align, performed: @performed).permute(order, seed: seed, vary: vary) if vary

          notes = @steps.each_index.select { |i| @steps[i].value }
          order = Clip.check_permutation(order, notes.length, seed)

          steps = @steps.dup
          notes.each_with_index do |slot, idx|
            src = @steps[notes[order[idx]]]
            steps[slot] = Step.new(**@steps[slot].to_h.merge(value: src.value, chord: src.chord, velocity: src.velocity, probability: src.probability, accented: src.accented, slid: src.slid, condition: src.condition, fill_mark: src.fill_mark, flam: src[:flam]))
          end

          Seq.new(steps, seed: @seed, loop: @loop, align: @align)
        end
        alias shuffle permute

        # Returns a Seq with every note's velocity set to +velocity+
        # (clamped to 0..1, like Clip#vel and MIDI::Stream#vel;
        # Feel.fixed_velocity).
        def vel(velocity)
          v = Feel.fixed_velocity(velocity)
          map_steps { |s|
            s.to_h.merge(velocity: s.value && v, clip: s.clip&.vel(v))
          }
        end

        # Returns a Seq whose notes play with probability +p+ in each loop
        # cycle, multiplied with any probability they had (like
        # Clip#chance; Step#chance marks one step).  Alias #maybe.
        def chance(p)
          Clip.check_probability(p)
          map_notes { |s| Step.new(**s.to_h.merge(probability: (s.probability || 1) * p)) }
        end
        alias maybe chance

        # Returns a Seq whose notes play every +n+th loop cycle from cycle
        # +from+ (see Step#every).
        def every(n, from: 1)
          map_notes { |s| s.every(n, from: from) }
        end

        # With no argument or a fill name, returns a Seq whose notes play
        # only during fills (see Step#fill); with a span, repeats the Seq
        # to fill it (see Clip#fill).
        def fill(span = nil)
          return super unless span.nil? || span.is_a?(Symbol)
          map_notes { |s| s.fill(span) }
        end

        # Returns a Seq whose notes play only outside fills (see
        # Step#nofill).
        def nofill(name = nil)
          map_notes { |s| s.nofill(name) }
        end

        # Returns a Seq with every note accented (see Step#accent).  Aliases
        # #acc and #a!; unary ! works on Notes and Steps only, so write
        # `(!A1).n8` or `A1.n8.acc`, since `!A1.n8` is `!(A1.n8)`.
        def accent
          map_notes(&:accent)
        end
        alias acc accent
        alias a! accent

        # Returns a Seq with every note sliding into the next (see
        # Step#slide).  Alias #s!.
        def slide(overlap = true)
          map_notes { |s| s.slide(overlap) }
        end
        alias s! slide

        # Returns a Seq +octaves+ (default 1; a number or an Interval) higher.
        def up(octaves = 1)
          transpose(Interval.octave_semitones(octaves))
        end

        # Returns a Seq +octaves+ (default 1) lower.
        def dn(octaves = 1)
          transpose(-Interval.octave_semitones(octaves))
        end
        alias down dn

        # Returns a Seq moved by +octaves+.
        def oct(octaves)
          transpose(Interval.octave_semitones(octaves))
        end

        # Returns a Seq played like a TB-303's sequencer: notes sound for
        # +gate+ of their last step (the 303's gate falls about halfway
        # through a step; ties hold until then), slid notes (Step#slide,
        # `~A1`) for +slide+ of it instead (overlapping the next note, so a
        # mono voice glides and its envelopes don't retrigger), and
        # velocities are +accent+ for accented notes (Step#accent, `!A1`)
        # and +normal+ for the rest (see Notes#accent for a 0/1 accent
        # signal).  Nested Seqs are converted too.  MB::Sound#acid is
        # `seq(...).acid` with 16th-note steps.
        #
        #     line = seq(A1, !A1, ~A2, A1, Rest, C2, !A1, Tie).n16.acid.loop
        def acid(accent: 1.0, normal: 0.6, gate: 0.5, slide: SLIDE_LEGATO)
          accent = Float(accent)
          normal = Float(normal)
          raise ArgumentError, "Acid velocities must be 0..1 (got #{accent}, #{normal})" unless (0.0..1.0).cover?(accent) && (0.0..1.0).cover?(normal)
          gate = Clip.check_legato(gate)
          slide = Clip.check_legato(slide)

          map_steps { |s|
            if s.clip
              s.clip.is_a?(Seq) ? s.to_h.merge(clip: s.clip.acid(accent: accent, normal: normal, gate: gate, slide: slide)) : s
            elsif s.value.nil?
              s
            else
              s.to_h.merge(velocity: s.accented? ? accent : normal, legato: gate, slid: s.slid? ? slide : nil)
            end
          }
        end

        private

        # A Seq with every note step (and the notes of nested Seqs) changed
        # by the block, which gets and returns a Step.
        def map_notes(&block)
          map_steps { |s|
            if s.clip
              s.clip.is_a?(Seq) ? s.to_h.merge(clip: s.clip.send(:map_notes, &block)) : s
            elsif s.value.nil?
              s
            else
              yield s
            end
          }
        end

        # Builds a new Seq with the same seed from steps changed by the block,
        # which may return a Step or a Hash of Step attributes.
        def map_steps
          Seq.new(@steps.map { |s| r = yield s; r.is_a?(Hash) ? Step.new(**r) : r }, seed: @seed, loop: @loop, align: @align)
        end

        # Seq's own versions of Clip transforms also remember their source.
        track_derivations(
          :loop, :repeat, :*, :stretch, :legato, :transpose, :within, :vel, :reverse, :retrograde, :permute, :shuffle,
          :accent, :acc, :a!, :slide, :s!, :up, :dn, :down, :oct, :acid, :chance, :maybe, :every
        )
      end
    end
  end
end
