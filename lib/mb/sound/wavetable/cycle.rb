module MB
  module Sound
    class Wavetable
      # One cycle of a drawn curve as a sound (Wavetable.from_curve): its DC
      # gone, brought to the library saw's loudness, raised by at most RAISE; a
      # flat one is silent.  Its levels are those of a table with every harmonic,
      # each made once it is asked for, and shared by all that play it.
      #
      # A curve under a hand makes a new one every few milliseconds
      # (GraphNode::CurveWave).  So a tone that moves asks for the levels its
      # pitch reads (#first_level), and for .between: a table of two frames, to
      # fade from one cycle to the next.
      class Cycle
        # The most a cycle is raised: one that is nearly flat stays quiet, rather
        # than turning into the noise of its last digits.
        RAISE = 10**(24 / 20.0)

        SIZE = 2048

        # The spectrum, as Wavetable#spectra has a row.
        attr_reader :spectrum

        # +row+: the spectrum of the curve as drawn (Wavetable.curve_spectrum).
        def initialize(row, size: SIZE)
          row[0] = 0
          db = Loudness.frame_db(row)
          @spectrum = (db > -200 ? row * [10**((Loudness.reference_db - db) / 20.0), RAISE].min : row * 0.0).freeze
          @size = size
          @counts = Builder.level_harmonics(row.length - 1, Wavetable::SPACINGS.fetch(Wavetable::DEFAULT_MIPS))
          @levels = Array.new(@counts.length)
          @lock = Mutex.new
          @table = nil
          @read = nil
        end

        # How many levels it has, the brightest first.
        def level_count = @counts.length

        # The brightest level a tone reads at +freq+ Hz and +sample_rate+, or
        # MARGIN lower: the one with the most harmonics that don't fold back.
        def first_level(freq, sample_rate)
          top = [0.5, 1.0 - Wavetable::AUDIBLE_LIMIT / sample_rate].max * sample_rate / [freq.abs / MARGIN, 1e-3].max
          @counts.index { |c| c <= top } || @counts.length - 1
        end
        MARGIN = 1.2

        # Level +k+ (a Wavetable::Level of one frame).
        def level(k)
          @levels[k] || @lock.synchronize {
            @levels[k] ||= begin
              h, n, gains = Cycle.shapes(@counts)[k]
              # (Builder.synthesize and .wrap_guard for one frame, in few steps)
              bins = Numo::DComplex.zeros(n / 2 + 1)
              bins[1..h] = @spectrum[1..h] * gains
              wave = Numo::Pocketfft.irfft(bins)
              data = Numo::SFloat.zeros(1, n + 2 * GUARD)
              data[0, 0...GUARD] = wave[(n - GUARD)..]
              data[0, GUARD...(GUARD + n)] = wave
              data[0, (GUARD + n)..] = wave[0...GUARD]
              Level.new(data.freeze, n, n.to_f, h.to_f)
            end
          }
        end

        # [harmonics, length, what each harmonic is times in its transform] of
        # levels with +counts+ harmonics.
        def self.shapes(counts)
          (@shapes ||= {})[counts] ||= counts.map { |h|
            n = Builder.level_length(h)
            [h, n, (Emphasis.gains(h + 1, n, :optimal)[1..] * (n / 2.0)).freeze].freeze
          }.freeze
        end

        # Makes one level that isn't made yet, if there is one.  True once all
        # are.
        def fill
          k = @levels.rindex(&:nil?) or return true
          level(k)
          @levels.none?(&:nil?)
        end

        # The table with every level.
        def table
          @table ||= Wavetable.new(spectra: @spectrum.reshape(1, @spectrum.length), size: @size, name: 'curve', levels: Array.new(level_count) { |k| level(k) })
        end

        # The levels a tone whose pitch moves a little reads while it fades: its
        # own, and for as many half octaves up.
        WINDOW = 4

        # The table of two frames, +a+ and +b+, for a tone that reads level
        # +level+ (nil: any).  It has WINDOW levels from there on, and those of
        # the tones that faded to +a+: a synth's voices, each at its pitch, fade
        # together, so one table does for all of them.  The last few are kept.
        def self.between(a, b, level)
          key = [a.object_id, b.object_id].freeze
          last = a.level_count - 1
          want = level ? level..[level + WINDOW - 1, last].min : 0..last
          range, made = @lock.synchronize { @between[key] }
          # (one that has the level and the next serves: the others are margin)
          if range && range.begin <= want.begin && range.end >= (level ? [level + 1, last].min : last)
            b.reads(want)
            return made
          end

          range = [want.begin, *range&.begin, *a.read&.begin].min..[want.end, *range&.end, *a.read&.end].max
          b.reads(want)
          levels = range.map { |k|
            x = a.level(k)
            y = b.level(k)
            data = Numo::SFloat.zeros(2, x.data.shape[1])
            data[0, true] = x.data[0, true]
            data[1, true] = y.data[0, true]
            Level.new(data.freeze, x.count, x.rate, x.bandwidth)
          }
          made = Wavetable.new(spectra: Numo::DComplex.vstack([a.spectrum, b.spectrum]), size: SIZE, name: 'curve', levels: levels)
          @lock.synchronize {
            @between[key] = [range, made]
            @between.shift while @between.length > 16
          }
          made
        end
        @between = {}
        @lock = Mutex.new

        # The levels that tones fading to it read (a Range), or nil.
        attr_reader :read

        # Notes that a tone fading to it reads levels +range+.
        def reads(range)
          @read = @read ? [@read.begin, range.begin].min..[@read.end, range.end].max : range
        end

        KEPT = 64

        # The Cycle of +curve+; the last few are kept.
        def self.of(curve) = keep(curve) { Wavetable.curve_spectrum(curve, SIZE) }

        # The Cycle that +handles+ (Curve::Handles) make now.
        def self.now(handles)
          return of(handles.written) if handles.turns == 0
          now = handles.now
          keep([handles.written.object_id, now].freeze, handles.written) {
            rows = handles.polynomials(now)
            rows ? Wavetable.polynomial_spectrum(rows, (SIZE - 1) / 2) : Wavetable.curve_spectrum(handles.written.fit? ? handles.curve : handles.cycle, SIZE)
          }
        end

        def self.keep(key, *with)
          hit = @lock.synchronize { @made[key] }
          return hit[0] if hit
          made = new(yield)
          @lock.synchronize {
            @made[key] = [made, *with]
            @made.shift while @made.length > KEPT
          }
          made
        end
        private_class_method :keep
        @made = {}
      end
    end
  end
end
