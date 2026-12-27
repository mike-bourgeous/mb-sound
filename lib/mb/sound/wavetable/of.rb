module MB
  module Sound
    class Wavetable
      class << self
        # A scan table built from a list of frame sources, one frame each
        # (several for tables with several frames), in order, so
        # `pitch.wavetable(t, scan: x)` morphs through them (omnibus9,
        # 2026-10-18; the console's WavetableMethods#wavetable_of, which
        # prints itself back as Ruby).  Sources:
        # - a Symbol (or String) naming a library table (Wavetable.names),
        #   e.g. :sine, :saw; every frame of a scan table such as :basic
        # - an Array of numbers: harmonic amplitudes (first for harmonic 1),
        #   as for .from_harmonics
        # - a Proc or Method of the phase in cycles (0...1) returning a
        #   sample, called once per sample of a +size+-sample cycle
        # - a cycle-mode Wavetable (its frames)
        # - a Numo::NArray: one cycle (1D, any length) or one per row (2D)
        # - a Curve: one cycle, x from 0 to 1 (Curve::Reading.cycle)
        #
        # Frames keep at most (+size+ - 1) / 2 harmonics, are lined up in
        # time (+align+, as .from_samples does), and are band-limited per
        # level like every table.  +normalize+: :peak (the default) removes
        # each frame's DC and scales it to a peak of 1; :loudness scales
        # every frame to the library saw's perceived loudness (see
        # Loudness), so a scan keeps its level; nil keeps the sources'
        # levels.  +mips+, +interpolation+, +name+ as for .from_harmonics.
        #
        #     t = Wavetable.of(:sine, :saw, [1, 0.5, 0.33], ->(p) { Math.sin(2 * Math::PI * p) ** 3 })
        #     220.hz.wavetable(t, scan: 0.2.hz.lfo.at(0..1))
        def of(*sources, size: 2048, normalize: :peak, align: true, mips: :default, interpolation: nil, name: nil)
          raise ArgumentError, 'Wavetable.of needs at least one frame source (a table name, harmonic amplitudes, a function of phase, a table, or samples)' if sources.empty?
          unless size.is_a?(Integer) && size >= 8
            raise ArgumentError, "Wavetable.of size: is the samples per cycle, an Integer of at least 8 (got #{size.inspect})"
          end
          unless [:peak, :loudness, nil, false].include?(normalize)
            raise ArgumentError, "Wavetable.of normalize: is :peak, :loudness, or nil (got #{normalize.inspect})"
          end

          key = of_key(sources, size, normalize, align, mips, interpolation, name)
          if key && (made = @of_lock.synchronize { @of_made[key] })
            return made.clone
          end

          table = build_of(sources, size, normalize, align, mips, interpolation, name)
          if key
            @of_lock.synchronize {
              @of_made.delete(key)
              @of_made[key] = table
              @of_made.shift while @of_made.length > OF_KEPT
            }
            return table.clone
          end
          table
        end

        # The table whose one cycle is +curve+: a drawn one with plain x within
        # 0 to 1 and plain values, or one with Curve::Points#fit.  One that ends
        # before 1 goes on to its first point, and what joins the points sees
        # round the end.
        #
        # What belongs to a sound and not to the curve is done here (Cycle): its
        # DC goes, and it is brought to the library saw's loudness (Loudness),
        # raised by at most 24 dB.  A flat curve is silent.
        #
        #     110.hz.wavetable(Curve[0 => 0, 0.2 => 1, 0.6 => -0.8, 1 => 0, curve: :through])
        def from_curve(curve) = Cycle.of(curve).table.clone

        # Samples of a curve for each of the table's, so that its corners and
        # jumps don't fold into the harmonics.
        CURVE_FINER = 16

        # Tables .of keeps (the most recently made), so the same call
        # again (each Synth lane of a preset calls wavetable_of: digibrass's
        # two tables were ~1.6 ms a lane, ten lanes a build) copies one
        # instead of building it again (load-lag-1).
        OF_KEPT = 64

        private

        # The key .of keeps a table made from these arguments under, or nil
        # if a source can't be compared (functions of phase, samples, files):
        # library table names (with the table they name now, so a table
        # registered again under the name makes a new one), harmonic
        # amplitudes (frozen copies), and tables (by identity).
        def of_key(sources, size, normalize, align, mips, interpolation, name)
          key = sources.map { |src|
            case src
            when Symbol then [:named, src, named(src)]
            when Array then src.all? { |a| a.is_a?(Numeric) && a.real? } ? src.dup.freeze : (return nil)
            when Wavetable then [:table, src]
            when Curve then [:curve, src]
            else return nil
            end
          }
          [key, size, normalize, align, mips, interpolation, name].freeze
        rescue StandardError
          nil
        end

        # The table of .of's arguments (see .of).
        def build_of(sources, size, normalize, align, mips, interpolation, name)
          rows = sources.each_with_index.flat_map { |s, i| source_spectra(s, size, i) }
          harmonics = [rows.map { |r| r.length - 1 }.max, (size - 1) / 2].min
          spectra = Numo::DComplex.zeros(rows.length, harmonics + 1)
          rows.each_with_index do |r, i|
            n = [r.length, harmonics + 1].min
            spectra[i, 0...n] = r[0...n]
          end
          spectra = Builder.align(spectra) if align && rows.length > 1

          if normalize == :peak
            spectra[true, 0] = 0
            peaks = Builder.synthesize(spectra, size).abs.max(axis: 1)
            rows.length.times do |i|
              spectra[i, true] = spectra[i, true] / peaks[i] if peaks[i] > 0
            end
          end

          new(spectra: spectra, size: size, mips: mips, interpolation: interpolation, normalize: normalize == :loudness ? :loudness : nil, name: name)
        end

        # The spectra rows (DComplex, column 0 the DC) of source +s+ (see
        # .of), the +index+-th.
        def source_spectra(s, size, index)
          case s
          when Symbol, String
            table_spectra(self[s], s)
          when KeyMap
            raise ArgumentError, "Wavetable.of source #{index + 1}: a KeyMap holds several tables; give one of them"
          when Wavetable
            table_spectra(s, s)
          when Array
            unless !s.empty? && s.all? { |a| a.is_a?(Numeric) && a.real? }
              raise ArgumentError, "Wavetable.of source #{index + 1}: an Array is harmonic amplitudes (numbers, first for harmonic 1), got #{s.inspect[0, 60]}"
            end
            rows_of(Builder.spectra_from_harmonics(s))
          when Curve
            [curve_spectrum(s, size, call: :wavetable_of, at: index)]
          when Proc, Method
            cycle = Numo::DFloat.cast(Array.new(size) { |k| Float(s.call(k.to_f / size)) })
            rows_of(Builder.spectra_from_frames(cycle))
          when Numo::NArray
            raise ArgumentError, "Wavetable.of source #{index + 1}: samples are one cycle (1D) or one per row (2D)" unless [1, 2].include?(s.ndim)
            raise ArgumentError, "Wavetable.of source #{index + 1}: complex samples aren't supported" if s.is_a?(Numo::SComplex) || s.is_a?(Numo::DComplex)
            rows_of(Builder.spectra_from_frames(Numo::DFloat.cast(s)))
          else
            raise ArgumentError,
              "Wavetable.of source #{index + 1} (#{s.class}): give a table name (#{names.first(4).map(&:inspect).join(', ')}, ...), " \
              'harmonic amplitudes ([1, 0.5, 0.33]), a function of phase (->(p) { ... }), a Wavetable, or samples (a Numo::NArray)'
          end
        end

        # The spectrum of one cycle of +curve+ (see .from_curve), up to half of
        # +size+.
        public def curve_spectrum(curve, size, call: :wavetable, at: 0)
          # (a flat one is silent, with nothing to stretch)
          return Numo::DComplex.zeros((size - 1) / 2 + 1) if curve.points && curve.fit? && curve.leveled(-1.0, 1.0).nil?
          c = Curve::Reading.cycle(curve, call: call, at: at, values: -1.0..1.0)
          rows = c.respond_to?(:polynomials) && c.polynomials
          return polynomial_spectrum(rows, (size - 1) / 2) if rows

          n = size * CURVE_FINER
          x = (Numo::DFloat.new(n).seq + 0.5) / n
          row = rows_of(Builder.spectra_from_frames(c.map(x)))[0][0..(size - 1) / 2]
          # (the samples are half a step late, so a jump falls between two)
          row * Numo::NMath.exp(Numo::DComplex.new(row.length).seq * Complex(0, -Math::PI / n))
        end

        # Stretches narrower than this are straight to .polynomial_spectrum: no
        # harmonic a table keeps sees how such a one bends, and its bends would
        # take the digits of the low ones.
        NARROW = 5e-4

        # The spectrum, up to harmonic +harmonics+, of the cycle made of
        # polynomials +rows+ (Curve::Points#polynomials): exact, with nothing
        # sampled.  By parts, the integral of a piece times e^(-iwx) is what its
        # value and each of its derivatives jump by at its two ends, over iw, its
        # square, its cube, ...
        public def polynomial_spectrum(rows, harmonics)
          order = rows.map { |_, _, c| c.length }.max
          xs = rows.map(&:first)
          n = rows.length
          jumps = Numo::DFloat.zeros(order, n) # (each derivative's, where a piece starts and the one before ends)
          dc = 0.0
          rows.each_with_index do |(_, w, c), k|
            c.each_with_index { |v, m| dc += v * w / (m + 1) }
            c = [c[0], c.drop(1).sum] if w < NARROW
            scale = 1.0 # (m! / w^m)
            c.each_index do |m|
              jumps[m, k] += c[m] * scale
              choose = 1 # (j over m)
              ends = (m...c.length).sum { |j| (c[j] * choose).tap { choose = choose * (j + 1) / (j + 1 - m) } }
              jumps[m, (k + 1) % n] -= ends * scale
              scale *= (m + 1) / w
            end
          end
          row = Numo::DComplex.zeros(harmonics + 1)
          re, im = curve_parts(xs, order, harmonics)
          list = jumps.reshape(order * n)
          row.real = Numo::DFloat[dc].concatenate(list.dot(re))
          row.imag = Numo::DFloat[0.0].concatenate(list.dot(im))
          row
        end

        # What one unit of a jump in each derivative (+order+ of them, from the
        # value on) at each of +xs+ adds to every harmonic: [real, imaginary],
        # each [order * xs, harmonics], times 2 (a harmonic's amplitude).  Kept for
        # the last few: points under a hand mostly move up and down.
        def curve_parts(xs, order, harmonics)
          key = [xs, order, harmonics].freeze
          kept = @of_lock.synchronize { @curve_parts[key] }
          return kept if kept
          w = Numo::DFloat.new(1, harmonics).seq(1) * (2 * Math::PI)
          a = Numo::DFloat[*xs].reshape(xs.length, 1).dot(w)
          cos = Numo::NMath.cos(a) * 2
          sin = Numo::NMath.sin(a) * -2
          over = w.reciprocal
          rows = Array.new(order) {
            # (times 1 / iw = -i / w)
            was = cos
            cos = sin * over
            sin = was * -over
            [cos, sin]
          }
          made = [Numo::DFloat.vstack(rows.map(&:first)).freeze, Numo::DFloat.vstack(rows.map(&:last)).freeze].freeze
          @of_lock.synchronize {
            @curve_parts[key] = made
            @curve_parts.shift while @curve_parts.length > 8
          }
          made
        end

        def table_spectra(t, what)
          raise ArgumentError, "Wavetable.of: #{what.inspect} is a sample-mode table (give cycle tables)" unless t.mode == :cycle
          raise ArgumentError, "Wavetable.of: #{what.inspect} is a complex table (give real tables)" if t.complex?
          rows_of(t.cycle_spectra)
        end

        def rows_of(spectra)
          Array.new(spectra.shape[0]) { |r| spectra[r, true].dup }
        end
      end

      # A cycle of this table as a curve of +count+ points, evenly apart, joined
      # by lines: a start for a wave drawn by hand.  +scan+ (0..1) is the place
      # across its frames.
      #
      #     110.hz.wavetable(Wavetable[:saw].points(8))
      def points(count = 8, scan: 0)
        raise ArgumentError, 'points takes a cycle of a table (this one is a sound)' unless @mode == :cycle && !complex?
        raise ArgumentError, "points takes how many, 2 to 64 (got #{count.inspect})" unless count.is_a?(Integer) && count.between?(2, 64)
        Curve[(0...count).to_h { |i| [i.fdiv(count), value_at(i.fdiv(count), scan: scan).to_f.round(3)] }]
      end

      # Cycle mode: the harmonic spectra of the frames (see
      # Builder.spectra_from_frames), for Wavetable.of.
      def cycle_spectra
        @spectra || Builder.spectra_from_frames(frames)
      end
    end
  end
end
