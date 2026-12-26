module MB
  module Sound
    module GraphNode
      class Reverb
        # How loud a reverb's network comes out, worked out from its layout,
        # and the make-up gain that takes it off again, so that at a +:wet:+
        # of 1 (+mix: 1+) a phrase is about as loud through any reverb as it
        # was dry (the maintainer, 2026-12-25: "I do think it's worth
        # normalizing the wet level across reverb presets"; until then a
        # steady saw at +mix: 1+ came back 19 dB under its input from :hall
        # and 9 dB over it from :shimmer).
        #
        # The diffusion keeps energy, so a network is loud by how long its
        # loops keep each sound: the energy on each line is what goes in plus
        # what comes back, which is one linear equation per line and band
        # (.line_energy).  A long decay isn't filled by a phrase and goes on
        # after it, so it counts for less (.phrase_share).
        #
        # Measured with ten sounds (design/notes/reverbs.md, Levels), it is
        # within 1 dB for plain networks.  It doesn't know what drive, crush,
        # a gate, or a frequency shift take away, or what a shimmer adds;
        # presets built on those have a +:level:+ of their own.
        module Makeup
          # The bands (Hz) the energy is averaged over.
          BANDS = [125, 315, 800, 2000, 5000].freeze

          # The phrase's length (seconds) behind .phrase_share's numbers.
          PHRASE = 8.0

          # Kept gains by what they were worked out from (a track's rebuilds
          # and a polyphonic patch make the same network over and over).
          CACHE_SIZE = 256
          @cache = {}
          @lock = Mutex.new

          module_function

          # The linear make-up gain for a network of +layout+
          # (Network::Layout) with +inputs+ and +outputs+ channels at
          # +rate+.  +highpass+, +lowpass+, and +low_cut+ are the loop's
          # filters in Hz (0 for none), and +power+ how many times as fast as
          # built the loops decay (Network#decay_power=).
          def gain(layout, inputs:, outputs:, rate:, highpass: 0, lowpass: 0, low_cut: 0, power: 1)
            key = [layout.taps, layout.gains, layout.normal, layout.order, layout.damping, layout.loop_extra, rate, highpass, lowpass, low_cut, power].hash
            energy = @lock.synchronize { @cache[key] }
            unless energy
              energy = network_energy(layout, rate, highpass, lowpass, low_cut, power)
              @lock.synchronize {
                @cache.shift if @cache.length >= CACHE_SIZE
                @cache[key] = energy
              }
            end
            Math.sqrt(1.0 / (energy * channel_energy(inputs, outputs)))
          end

          # What one output carries of the reverb over what it carries of the
          # dry sound, for lines that keep their input's energy (see
          # Reverb.channel_trim, and how the lines are shared out).
          def channel_energy(inputs, outputs) = 4.0 / [inputs, outputs].max

          # The energy a phrase leaves on the lines, over its own.
          def network_energy(layout, rate, highpass, lowpass, low_cut, power)
            return 1.0 unless layout.taps

            n = layout.lines
            loop = layout.taps.sum / n + layout.loop_extra
            BANDS.sum { |hz|
              z = Complex.polar(1.0, -2.0 * Math::PI * hz / rate)
              keep = filter_power(z, rate, highpass, lowpass) * cut_power(hz, low_cut)
              e = line_energy(layout, Array.new(n) { |j| layout.gains[j].abs**(2 * power) * keep * damping_power(layout, j, z, power) })
              e * phrase_share(loop * e)
            } / BANDS.length
          end

          # The summed energy on the lines for an input of 1 spread over
          # them, each line +kept+[j] of its energy after a pass: E = H (1/n +
          # kept E), with H the energies the feedback matrix (a Householder
          # reflection, then the lines' order) passes from line to line.
          def line_energy(layout, kept)
            n = layout.lines
            normal = layout.normal
            rows = Array.new(n) { |k|
              into = layout.order[k]
              h = Array.new(n) { |j| ((into == j ? 1.0 : 0.0) - 2.0 * normal[into] * normal[j])**2 }
              Array.new(n + 1) { |j| j == n ? h.sum / n : (k == j ? 1.0 : 0.0) - h[j] * kept[j] }
            }
            solve(rows, n)
          end

          # The sum of the unknowns of the +n+ equations +rows+ (each with its
          # right side last), by elimination.  (No pivoting: each diagonal is
          # larger than the rest of its column, since a line keeps under 1.)
          def solve(rows, n)
            i = 0
            while i < n
              a = rows[i]
              k = i + 1
              while k < n
                b = rows[k]
                f = b[i] / a[i]
                j = i + 1
                while j <= n
                  b[j] -= f * a[j]
                  j += 1
                end
                k += 1
              end
              i += 1
            end
            x = Array.new(n, 0.0)
            (n - 1).downto(0) do |r|
              a = rows[r]
              v = a[n]
              j = r + 1
              while j < n
                v -= a[j] * x[j]
                j += 1
              end
              x[r] = v / a[r]
            end
            x.sum
          end

          # How much less than its steady level a sound that decays with time
          # constant +tau+ (seconds) reaches as gated loudness over a phrase
          # and its tail (a curve through the measure of an 8 second phrase:
          # -0.3 dB at 0.2 s, -1.4 at 1, -4.6 at 4).
          def phrase_share(tau) = 1.0 / (1.0 + 0.345 * tau + 0.035 * tau * tau)

          # The power a pass through line +j+'s damping keeps at +z+.
          def damping_power(layout, j, z, power)
            c = layout.damping&.[](j)
            return 1.0 if c.nil? || c >= 1
            if power != 1
              # (its share of a decay turned to another time, as the kernel's
              # set_decay)
              pole = 1.0 - c
              r = ((1.0 - pole) / (1.0 + pole))**power
              c = 1.0 - (1.0 - r) / (1.0 + r)
            end
            (c / (1.0 - (1.0 - c) * z)).abs2
          end

          # The power the loop's one-pole filters keep at +z+.
          def filter_power(z, rate, highpass, lowpass)
            p = 1.0
            if highpass > 0
              c = 1.0 - Math.exp(-2.0 * Math::PI * highpass / rate)
              p *= (1.0 - c / (1.0 - (1.0 - c) * z)).abs2
            end
            if lowpass > 0
              c = 1.0 - Math.exp(-2.0 * Math::PI * lowpass / rate)
              p *= (c / (1.0 - (1.0 - c) * z)).abs2
            end
            p
          end

          # The power a 12 dB/octave bass cut at +cut+ Hz keeps at +hz+.
          def cut_power(hz, cut)
            return 1.0 unless cut > 0
            r = (hz.to_f / cut)**4
            r / (1.0 + r)
          end
        end
      end
    end
  end
end
