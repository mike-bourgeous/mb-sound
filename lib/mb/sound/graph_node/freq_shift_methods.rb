module MB
  module Sound
    module GraphNode
      # Frequency shifting (freq-shift-1): #freq_shift, a single-sideband
      # frequency shifter (GraphNode::FrequencyShifter), and #shifted, which
      # runs any effect between a shift up and the same shift back down.
      # Included in GraphNode and Channels; #freq_shift runs per channel,
      # #shifted hands a bundle to its block whole (ChannelDispatch::EXCLUDED).
      module FreqShiftMethods
        # What #freq_shift returns: the upper sideband or the lower.  Both
        # at once is per-channel values (ChannelDispatch):
        # `channels(4, -4)` or `output: channels(:up, :down)`.
        OUTPUTS = %i[up down].freeze

        # Moves every frequency of this signal by +hz+ (a frequency shifter).
        #
        # Unlike a pitch shift, which multiplies frequencies, a shift adds
        # the same number of Hz to each, so harmonics go out of tune with
        # each other: a few Hz beat against the dry signal like a slow
        # chorus or phaser (`mix: 0.5`), tens to hundreds of Hz make
        # metallic, bell-like partials, a moving +hz+ swoops.  A single-
        # sideband (Bode) shifter: the other sideband stays under -55 dB
        # from 50 Hz to 15 kHz.
        #
        # +hz+ - Hz (a number; a Pitch is its frequency) or a node of Hz:
        #        positive shifts up, negative down, and a node may sweep
        #        through zero (`0.05.hz.lfo.at(-30..30)`).  Per channel:
        #        `channels(3, -3)`.
        # +output:+ - :up (default) shifts by +hz+, :down by -+hz+.  Per
        #             channel, `output: channels(:up, :down)` makes a mono
        #             input stereo, up on the left (one +hz+ node read by
        #             both shifters).
        # +mix:+ - Linear crossfade from the input (0) to the shifted
        #          signal (1, the default); a number or node.  Equal parts
        #          with a small shift make a barber-pole phaser: the notches
        #          of the sum glide one way forever, +hz+ times a second.
        #
        # Frequencies shifted past Nyquist (24 kHz at 48 kHz) fold back
        # down, and below 0 Hz fold back up, as on analog shifters.  See
        # GraphNode::FrequencyShifter.
        #
        # Examples (bin/sound.rb):
        #     bg :pad, 110.hz.saw.at(-12.db).freq_shift(-150)                 # metallic, down 150 Hz
        #     bg :pad, 110.hz.saw.at(-12.db).freq_shift(0.5, mix: 0.5)        # barber-pole phasing
        #     bg :pad, 110.hz.saw.at(-12.db).freq_shift(0.05.hz.lfo.at(-40..40))  # through zero
        #     bg :pad, 110.hz.saw.at(-12.db).freq_shift(4, output: channels(:up, :down))  # up left, down right
        #     bg :pad, 110.hz.saw.at(-12.db).freq_shift(channels(4, -4))       # the same
        def freq_shift(hz, output: :up, mix: 1.0)
          case output
          when :up, :down
            FrequencyShifter.new(self, hz, direction: output, mix: mix)
          when :both
            raise ArgumentError, 'freq_shift output: :both is gone: use per-channel values, ' \
              'freq_shift(4, output: channels(:up, :down)) (a node hz too) or freq_shift(channels(4, -4))'
          else
            raise ArgumentError, "freq_shift output: is #{OUTPUTS.map(&:inspect).join(', ')} (got #{output.inspect})"
          end
        end
        alias frequency_shift freq_shift

        # Runs the block's effect between a shift up by +hz+ and the same
        # shift back down.
        #
        # The effect works on frequencies +hz+ higher than the input's:
        # a phaser's notches, a flanger's comb, a filter's resonance, a
        # reverb's modes sit at fixed places in the shifted spectrum, so
        # after the shift back they land +hz+ lower on the input, and moving
        # +hz+ slides them across it in a way the bare effect can't (a
        # comb's teeth stay evenly spaced in Hz but move as a whole; a
        # phaser's notches, spaced by ratios, all move down by the same Hz,
        # so their spacing in pitch changes across the spectrum).  Whatever
        # the effect adds (distortion's harmonics, a resonance) comes back
        # shifted, so it is inharmonic to the input.  A negative +hz+ shifts
        # down first.
        #
        # +hz+ is a number (a Pitch is its frequency) or a node of Hz, read
        # by both shifters.  The block gets the shifted signal (a bundle
        # whole) and returns the effect (a node or bundle; each channel is
        # shifted back).
        #
        # Examples (bin/sound.rb):
        #     bg :pad, pad.shifted(300) { |s| s.phaser(:barberpole) }
        #     bg :pad, pad.shifted(0.1.hz.lfo.at(50..500)) { |s| s.flanger(:steel) }
        #     bg :beat, beat.shifted(-200) { |s| s.softclip(0.2) }        # distortion's harmonics, inharmonic
        def shifted(hz, &block)
          raise ArgumentError, 'shifted needs a block making the effect: sig.shifted(300) { |s| s.phaser(:barberpole) }' unless block

          hz = hz.frequency if hz.is_a?(MB::Sound::Pitch)
          up = freq_shift(hz)
          wet = block.call(up)
          unless wet.respond_to?(:sample) || wet.is_a?(Channels)
            raise ArgumentError, "shifted's block must return the effect (a graph node or bundle; got #{wet.class})"
          end
          wet.freq_shift(hz, output: :down)
        end
        alias frequency_shifted shifted
      end
    end
  end
end
