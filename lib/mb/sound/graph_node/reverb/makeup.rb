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
        # The diffusion and the feedback matrix keep energy, so a network is
        # loud by what its lines keep from pass to pass: 1 / (1 - k) for an
        # input of 1, with k the mean over the lines (within 0.2 dB of the
        # energies' linear system, solved line by line).  A long decay isn't
        # filled by a phrase and goes on after it, so it counts for less
        # (.phrase_share).
        #
        # Measured with ten sounds (design/notes/reverbs.md, Levels), it is
        # within 1 dB for plain networks.  It doesn't know what drive, crush,
        # a gate, or a frequency shift take away, or what a shimmer adds;
        # presets built on those have a +:level:+ of their own.
        module Makeup
          # The bands (Hz) the energy is averaged over.
          BANDS = [125, 315, 800, 2000, 5000].freeze

          # What a stereo reverb's output carries over the dry sound's, for
          # lines that only keep their input's energy.  Other channel counts
          # have their rule on top (Reverb.channel_trim, the maintainer's:
          # a reverb with one output is 3 dB louder, since it carries both
          # sides' energy).
          OUTPUT_ENERGY = 2.0

          # The longest decay (seconds) that counts: a loop that never dies
          # (+feedback_gain: 1+, an endless decay) has the gain of this one.
          LONGEST = 60.0

          # The reverb's settings that the gain counts and that turn while it
          # plays (Follow), in the order Follow takes them.  All others that
          # turn aren't in the gain, typed or turned, and what else is in it
          # (room size, damping, the low cut, stages, and channels) is built
          # into the network, so another number there is a new reverb.
          TURNS = %i[decay highpass lowpass].freeze

          module_function

          # The linear make-up gain for a network of +layout+
          # (Network::Layout) at +rate+.  +highpass+, +lowpass+, and
          # +low_cut+ are the loop's filters in Hz (0 for none), and +power+
          # how many times as fast as built the loops decay
          # (Network#decay_power=).
          def gain(layout, rate:, power: 1, **filters)
            Math.sqrt(1.0 / (energy(layout, rate: rate, power: power, **filters) * OUTPUT_ENERGY))
          end

          # The energy a phrase leaves on the lines, over its own.
          def energy(layout, rate:, highpass: 0, lowpass: 0, low_cut: 0, power: 1)
            return 1.0 unless layout.taps

            n = layout.lines
            power = 0.0 unless power > 0 # (as the kernel's set_decay; and NaN)
            line = Array.new(n) { |j|
              most = 10.0**(-6.0 * (layout.taps[j] + layout.loop_extra) / LONGEST)
              [layout.gains[j].abs**(2 * power), most].min
            }
            loop = layout.taps.sum / n + layout.loop_extra
            BANDS.sum { |hz|
              z = Complex.polar(1.0, -2.0 * Math::PI * hz / rate)
              cuts = filter_power(z, rate, highpass, lowpass) * cut_power(hz, low_cut)
              kept = 0.0
              n.times { |j| kept += line[j] * damping_power(layout, j, z, power) }
              e = 1.0 / (1.0 - cuts * kept / n)
              e * phrase_share(loop * e)
            } / BANDS.length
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
              q = (c / (2.0 - c))**power
              c = 2.0 * q / (1.0 + q)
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

          # The make-up gain of a reverb whose decay time or filters turn
          # (TURNS), over the gain it was built with, a block at a time.
          #
          # The lines go on holding what they held: their energy moves to what
          # the new numbers keep as fast as the decay time there decays.  The gain follows
          # the energy, not the knob, so a turn in one move neither lets the
          # old tail jump out nor cuts it down.
          class Follow
            # +built+ is what it was built with, a number for each of TURNS,
            # and +loop+ the loops' mean length (seconds), a trip through
            # which passes before a line's new gain is heard; the block gives
            # the lines' energy at such numbers.
            def initialize(built, loop, rate, &energy)
              @loop = loop
              @built = built.dup.freeze
              @rate = rate
              @energy = energy
              @base = energy.call(*built)
              @at = built.dup
              @target = @now = nil # (energies over the built one)
            end

            # The gain for +count+ samples of a block that ends with +values+
            # (for each of TURNS): a number at rest (exactly 1 at what it was
            # built with), else a DFloat for each sample.
            def gain(values, count)
              unless @target && values == @at
                @at.replace(values)
                @target = values == @built ? 1.0 : @energy.call(*values) / @base
              end
              @now ||= @target
              return @target == 1 ? 1.0 : 1.0 / Math.sqrt(@target) if @now == @target

              k = Numo::NMath.exp(Numo::DFloat.new(count).seq(1) * (-1.0 / ((values[0].clamp(0.001, LONGEST) / 13.8155 + @loop) * @rate)))
              e = k * (@now - @target) + @target
              @now = e[-1]
              @now = @target if (@now / @target - 1).abs < 1e-5
              1.0 / Numo::NMath.sqrt(e)
            end

            # Goes on from where +other+, of the same network, is (built with
            # other filters, its energies are over another one).
            def go_on_from(other)
              @now = other.now && other.now * (other.base / @base)
            end

            protected

            attr_reader :now, :base
          end
        end
      end
    end
  end
end
