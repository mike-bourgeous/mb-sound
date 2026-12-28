module MB
  module Sound
    module Sequence
      # Chops of a drummer (Clip#chop, Kit#chop, MB::Sound#chop of a clip or
      # grid): the steps of a pattern played in a new order, the way
      # Sample::Slices#chop plays the slices of a break, written in the same
      # step syntax.  Output step i plays source step k: an Integer (counted
      # from 0 in steps of +per+, wrapping past the end), [k, semitones]
      # (each hit pitched; see +pitch+ below), [k, semitones, vel: v] (the
      # step's velocities scaled by v), [k, 0, rev: true] (reversed; see
      # +reverse+), Tie (T) to hold the hits of the last step one more step,
      # or Rest (R) / nil for silence.  Hits keep their place inside their
      # step (flams, humanized starts), their velocities, lengths, and marks.
      #
      #     drummer = grid(16, kick: 'X.....x...X..x..', snare: '....X..3.2..X..3', hat: 'x.x.x.x.x.x.x.x.')
      #     tr909(drummer.chop(0, T, 2, 7, 4, T, 6, 7, 8, 9, 10, T, 12, [12, 4], [12, 0, rev: true], 15))
      #
      # +pitch+ says how a hit's semitones play:
      # - :mark (the default): every hit carries a pitch mark (Seq::Step#pitch;
      #   0 for unpitched steps), as a slice chop's hits do, so SoundFont and
      #   sample kits (`kit(:acoustic)`, `sf2(...)`, `sampler`) play the hit
      #   that much higher, drum machines (tr808, tr909, `kit { ... }`)
      #   tune the hit's tonal layers by it (Drums::Hit#pitch_mark: bodies, FM
      #   tones, samples; noise and metal keep their pitch), and
      #   `clip.transpose(n)` moves the marks, not the drums.  MIDI out
      #   sends a mark as a pitch bend at MIDI::Event::PITCH_MARK_BEND_RANGE
      #   before the note-on (as every marked note), which drum channels of
      #   most synths ignore.
      # - :velocity: no marks; the hits of a source step that the chop
      #   pitches play softer below the highest pitch the chop gives that
      #   step (half the velocity an octave below it), so a climb of pitched
      #   snares plays as a crescendo up to its top hit, as written, on any
      #   kit and over MIDI (full-velocity hits have no room to get louder).
      # - :toms: no marks; snare family hits (side stick, snare, clap,
      #   electric snare) raised by semitones play toms instead, higher for
      #   larger steps (TOMS), the drum machine way to climb; other hits keep
      #   their drum.
      # - false: semitones are ignored.
      #
      # +reverse+ says how a reversed step plays:
      # - :mark (the default): its hits carry a reverse mark
      #   (Sequence::Event#reverse), so SoundFont and sample kits and kit
      #   voices playing samples (the 909's cymbals) play them backwards
      #   (Notes#reverse_mark), drum machines' synthesized voices, which
      #   have nothing to play backwards, swell into the next step instead
      #   (MIDI::Transform::Swell), and MIDI out sends the mark as
      #   MIDI::Event::REVERSE_CC around the note-on.
      # - :swell: each of the step's hits plays three times across the
      #   step, rising in velocity (SWELL) into the next, like a reversed
      #   hit's rise, written as notes (for MIDI gear that doesn't know the
      #   CC).
      # - :skip: nothing plays there; :hit: the step plays forwards.
      module Chop
        # What reversed steps play on drummers (see the module description).
        REVERSE = %i[mark swell skip hit].freeze

        # How semitones play on drummers (see the module description).
        PITCH = [:mark, :velocity, :toms, false].freeze

        # A reversed step's stand-in (+reverse: :swell+): [fraction of the
        # step, velocity factor] for each of three strokes.
        SWELL = [[0r, 0.25], [1/3r, 0.45], [2/3r, 0.7]].freeze

        # Snare family drums (GM side stick, snare, clap, electric snare)
        # that +pitch: :toms+ moves to toms.
        SNARES = [37, 38, 39, 40].freeze

        # Kick drums (GM acoustic and bass drum 1).
        KICKS = [35, 36].freeze

        # +pitch: :toms+: [lowest semitones, GM tom] from low to high: 1-2
        # semitones the low tom, 3-4 the low-mid, 5-6 the high-mid, 7 and up
        # the high tom.
        TOMS = [[1, 45], [3, 47], [5, 48], [7, 50]].freeze

        # Options an Array step's Hash takes.
        STEP_OPTIONS = %i[vel velocity rev reverse].freeze

        # One hit of a chop: source step +index+ (a slice index or name for
        # slices), +semitones+, a +velocity+ (nil: as it is), +reverse+.
        Hit = Data.define(:index, :semitones, :velocity, :reverse)

        module_function

        # A chop step (see the module description) as a Hit, :tie, :rest,
        # or nil for anything else (a Sample or other Seq::Step, which
        # Sample::Slices#chop reads itself).
        def parse(step)
          case step
          when nil, :rest then :rest
          when Symbol, Integer then Hit.new(index: step, semitones: 0, velocity: nil, reverse: false)
          when Array then hit_of(step)
          when Seq::Step
            return :tie if step.tie? && step.value.nil?
            return :rest if step.rest?
            nil
          end
        end

        # The Hit of an Array step: [slice, semitones] or [slice,
        # semitones, { vel:, rev: }].
        def hit_of(s)
          raise ArgumentError, "A chop step Array is [slice, semitones] or [slice, semitones, vel: 0.5, rev: true] (got #{s.inspect})" unless (2..3).cover?(s.length)
          opts = s[2] || {}
          raise ArgumentError, "A chop step's third element is a Hash like { vel: 0.5, rev: true } (got #{opts.inspect})" unless opts.is_a?(Hash)
          unknown = opts.keys - STEP_OPTIONS
          unless unknown.empty?
            hint = DidYouMean::SpellChecker.new(dictionary: STEP_OPTIONS).correct(unknown.first).first
            raise ArgumentError, "Unknown chop step option #{unknown.first.inspect}#{hint ? " (did you mean #{hint.inspect}?)" : ''}; steps take vel: and rev:"
          end
          semis = s[1]
          raise ArgumentError, "A chop step's semitones are a number or an Interval (got #{semis.inspect})" unless semis.is_a?(Numeric) || semis.is_a?(Interval)
          vel = opts[:vel] || opts[:velocity]
          raise ArgumentError, "A chop step's vel: is from 0 to 1 (got #{vel.inspect})" unless vel.nil? || (vel.is_a?(Numeric) && vel.between?(0, 1))
          Hit.new(index: s[0], semitones: semis, velocity: vel&.to_f, reverse: !!(opts[:rev] || opts[:reverse]))
        end

        # Checks +reverse+ and +pitch+ (the drummer chop options).
        def check_options(reverse, pitch)
          raise ArgumentError, "A chop's reverse: is #{REVERSE.map(&:inspect).join(', ')} (got #{reverse.inspect})" unless REVERSE.include?(reverse)
          raise ArgumentError, "A chop's pitch: is #{PITCH.map(&:inspect).join(', ')} (got #{pitch.inspect})" unless PITCH.include?(pitch)
        end

        # The source +events+ (Sequence::Events of a pattern +length+ whole
        # notes long) grouped by step of +per+: an Array of [offset in the
        # step, event] lists, one per step.
        def by_step(events, length, per)
          count = length / per
          unless count.is_a?(Integer) || count.denominator == 1
            raise ArgumentError, "A chop's source is #{RubyValue.to_ruby(length)} whole notes long, not a whole number of #{RubyValue.to_ruby(per)} steps"
          end
          count = count.to_i
          raise ArgumentError, "A chop's source has no steps (it is #{RubyValue.to_ruby(length)} whole notes long)" if count < 1
          table = Array.new(count) { [] }
          events.each do |e|
            k = (e.start / per).floor
            next unless k >= 0 && k < count
            table[k] << [e.start - per * k, e]
          end
          table.each(&:freeze).freeze
        end

        # The events of the chop +steps+ of a drummer whose steps are
        # +table+ (from .by_step), in steps of +per+ (see the module
        # description for +reverse+ and +pitch+).
        def events(table, steps, per:, reverse: :mark, pitch: :mark)
          out = []
          last = nil # (indices in out of the last hit's events, for ties)
          tops = pitch == :velocity ? velocity_tops(steps, table.length) : nil
          steps.each_with_index do |s, i|
            h = parse(s)
            case h
            when :tie
              last&.each { |j| out[j] = out[j].with(length: out[j].length + per) }
            when :rest
              last = nil
            when Hit
              k = h.index
              raise ArgumentError, "A drummer chop's steps are step numbers (Integers; got #{k.inspect})" unless k.is_a?(Integer)
              first = out.length
              top = tops && tops[k % table.length]
              place(out, table[k % table.length], per * i, per, h, reverse, pitch, top)
              last = (first...out.length).to_a
            else
              raise ArgumentError, "Unknown chop step #{s.inspect} (a step number, [step, semitones], T, R, or nil)"
            end
          end
          out
        end

        # The notes a chop of a drummer playing +values+ may play: the toms
        # too with +pitch: :toms+ when it has snares.
        def values_of(values, pitch)
          return values unless pitch == :toms && values.any? { |v| SNARES.include?(v) }
          (values + TOMS.map(&:last)).uniq
        end

        # The highest semitones +steps+ give each source step (of +count+)
        # that they pitch anywhere (for +pitch: :velocity+), else nil.
        def velocity_tops(steps, count)
          by = {}
          steps.each do |s|
            h = parse(s)
            next unless h.is_a?(Hit) && h.index.is_a?(Integer)
            k = h.index % count
            (by[k] ||= []) << Interval.semitones(h.semitones).to_f
          end
          by.select { |_, l| l.any? { |x| x != 0 } }.transform_values(&:max)
        end

        # Adds the events of Hit +h+ at +t+ (source step +list+ of [offset,
        # event] pairs) to +out+.
        def place(out, list, t, per, h, reverse, pitch, top = nil)
          semis = Interval.semitones(h.semitones).to_f
          # (pitch: :velocity: semitones below the step's top pitch)
          semis -= top if top
          if h.reverse && reverse == :mark
            list.each { |off, e| out << hit_event(e, t + off, e.length, semis, h.velocity || 1.0, pitch).tap { |x| x.reverse = true } }
            return
          end
          if h.reverse && reverse != :hit
            return if reverse == :skip
            list.each do |_, e|
              SWELL.each do |frac, gain|
                out << hit_event(e, t + per * frac, per / SWELL.length, semis, (h.velocity || 1.0) * gain, pitch).tap { |x| x.accented = nil }
              end
            end
            return
          end
          list.each { |off, e| out << hit_event(e, t + off, e.length, semis, h.velocity || 1.0, pitch) }
        end

        # A copy of +e+ at +start+, +length+ long, raised +semis+ by
        # +pitch+'s rule, its velocity scaled by +gain+.
        def hit_event(e, start, length, semis, gain, pitch)
          v = e.velocity * gain
          note = e.value
          mark = e.pitch
          case pitch
          when :mark then mark = (mark || 0.0) + semis
          when :velocity then v *= 2.0**(MB::M.min(semis, 0.0) / 12.0)
          when :toms then note = tom_for(note, semis)
          end
          e.with(start: start, length: length, last: nil, value: note, velocity: v.clamp(0.0, 1.0), pitch: mark)
        end

        # The drum a snare family hit +note+ raised +semis+ plays with
        # +pitch: :toms+ (TOMS), or +note+.
        def tom_for(note, semis)
          return note unless SNARES.include?(note) && semis >= 1
          TOMS.reverse_each { |lo, tom| return tom if semis >= lo }
          note
        end
      end

      class Clip
        # A chop of this clip (see Sequence::Chop): its steps of +per+ (1/16
        # of a whole note by default) played in the order +steps+ give, as
        # a Clip +steps.length+ steps long (looping if this clip loops) that
        # plays on any drum kit or synth and over MIDI.  +reverse+ and
        # +pitch+ as Chop says.
        #
        #     beat = grid(16, kick: 'X.....x...X..x..', snare: '....X..3.2..X..3').to_clip
        #     tr909(beat.chop(0, T, 2, 7, 4, T, 6, 7, 8, 9, 10, T, 12, 13, [12, 0, rev: true], 15).loop)
        def chop(*steps, per: 1/16r, reverse: :mark, pitch: :mark)
          per = Generative.length_of(per, :per)
          Chop.check_options(reverse, pitch)
          table = Chop.by_step(@events, @length, per)
          list = Chop.events(table, steps, per: per, reverse: reverse, pitch: pitch)
          Clip.new(list, length: per * steps.length, values: Chop.values_of(values, pitch), loop: @loop, seed: @seed, align: @align)
        end
      end

      class Kit
        # A chop of every row of this grid by the same +steps+ (see
        # Sequence::Chop and Clip#chop), as a Kit with the same rows; each
        # row wraps at its own length (a polymetric row's step 7 of 6 is its
        # step 1, as when it loops).
        #
        #     drummer = grid(16, kick: 'X.....x...X..x..', snare: '....X..3.2..X..3')
        #     tr909(drummer.chop(0, T, 2, 7, 4, T, 6, 7, 8, 9, 10, T, 12, 13, 14, 15).loop)
        def chop(*steps, per: 1/16r, reverse: :mark, pitch: :mark)
          raise ArgumentError, 'A chop needs a grid with rows' if @rows.empty?
          Kit.new(@rows.transform_values { |c| c.chop(*steps, per: per, reverse: reverse, pitch: pitch) })
        end
      end
    end
  end
end
