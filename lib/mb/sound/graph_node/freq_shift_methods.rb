module MB
  module Sound
    module GraphNode
      # Frequency shifting (freq-shift-1): #freq_shift, a single-sideband
      # frequency shifter (GraphNode::FrequencyShifter), which with a block
      # runs any effect between a shift up and a shift back down (#shifted).
      # Included in GraphNode and Channels; the shifters run per channel
      # (ChannelDispatch.call), a block gets a bundle whole.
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
        # +dc_block:+ - false (default), true, or a cutoff in Hz: highpasses
        #               the input first (a one-pole highpass, 5 Hz for
        #               true), so a DC offset doesn't come out as a tone at
        #               +hz+ (0.1 of DC through freq_shift(100): a -17 dBFS
        #               100 Hz tone), nor climb through a feedback spiral
        #               (`fb.delay(0.25).freq_shift(30, dc_block: true)`).
        #               The dry part of +mix:+ is the blocked input too.
        #               With a block, both shifters block DC (an effect's
        #               own offset would otherwise become a tone at -+hz+).
        #
        # With a block, runs the block's effect between a shift up by +hz+
        # and a shift back down by +back:+ (default +hz+; a negative +hz+,
        # or `output: :down`, shifts down first).  The effect works on
        # frequencies +hz+ higher than the input's: a phaser's notches, a
        # flanger's comb, a filter's resonance, a reverb's modes land +hz+
        # lower on the input after the shift back, and moving +hz+ slides
        # them across it in a way the bare effect can't (a phaser's notches,
        # spaced by ratios, all move by the same Hz, so their spacing in
        # pitch changes across the spectrum).  Whatever the effect adds
        # (distortion's harmonics, a resonance) comes back shifted, so it is
        # inharmonic to the input.  A +back:+ different from +hz+ leaves the
        # whole result shifted by the difference.  The block gets the
        # shifted signal (a bundle whole) and returns the effect (a node or
        # bundle); +hz+ and +back:+ may be nodes (read by both shifters) and
        # per-channel values (`channels(300, 310)`, `spread(200..400)`),
        # each channel shifted back by its own value.  +mix:+ crossfades the
        # input (0) with the whole round trip (1), linearly, the input
        # delayed by any latency the effect reports (as #blend does); a
        # number, node, or per-channel values.  #shifted is an alias.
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
        #     bg :pad, pad.freq_shift(300) { |s| s.phaser(:barberpole) }      # an effect between shifts
        #     bg :pad, pad.freq_shift(0.1.hz.lfo.at(50..500)) { |s| s.flanger(:steel) }
        #     bg :pad, pad.freq_shift(300, back: 250) { |s| s.phaser }      # ends 50 Hz up
        #     bg :pad, pad.freq_shift(channels(300, 310)) { |s| s.flanger }  # per side
        #     bg :beat, beat.freq_shift(-200) { |s| s.softclip(0.2) }        # distortion's harmonics, inharmonic
        #     bg :pad, (pad + 0.1).freq_shift(100, dc_block: true)           # no 100 Hz tone from the offset
        def freq_shift(hz, output: :up, mix: 1.0, back: nil, dc_block: false, &block)
          return shift_around(hz, back, output, mix, dc_block, block) if block

          unless back.nil?
            raise ArgumentError, 'freq_shift back: is the shift back after a block\'s effect: sig.freq_shift(300, back: 250) { |s| s.phaser }'
          end

          opts = { output: output, mix: mix }
          opts[:dc_block] = dc_block if dc_block
          ChannelDispatch.call(self, :freq_shift, [hz], opts, nil) do
            case output
            when :up, :down
              FrequencyShifter.new(self, hz, direction: output, mix: mix, dc_block: dc_block)
            when :both
              raise ArgumentError, 'freq_shift output: :both is gone: use per-channel values, ' \
                'freq_shift(4, output: channels(:up, :down)) (a node hz too) or freq_shift(channels(4, -4))'
            else
              raise ArgumentError, "freq_shift output: is #{OUTPUTS.map(&:inspect).join(', ')} (got #{output.inspect})"
            end
          end
        end
        alias frequency_shift freq_shift

        # #freq_shift with a block (one implementation, printed as
        # freq_shift).
        alias shifted freq_shift
        alias frequency_shifted freq_shift

        private

        # #freq_shift with a block: the shift up (per channel), the block's
        # effect on the whole result, then each channel shifted back by its
        # own +back+ (default +hz+).
        def shift_around(hz, back, output, mix, dc_block, block)
          unless output == :up || output == :down
            raise ArgumentError, "freq_shift with a block shifts by hz first (output: :up) or by -hz (:down), not #{output.inspect}"
          end

          hz = hz.frequency if hz.is_a?(MB::Sound::Pitch)
          same = back.nil? # (not told by its number: `back: 300` beside 300 has a knob of its own)
          back = hz if same
          back = back.frequency if back.is_a?(MB::Sound::Pitch)
          cells = EffectSection.new(FreqShiftSettings, :freq_shift, self)
          hz = cells.live(:hz, hz)
          if same then cells.off(:back, 'without back: it shifts back by hz')
          else back = cells.live(:back, back)
          end
          back = hz if same
          if mix.is_a?(Numeric) && !(mix.real? && (0..1).cover?(mix))
            raise ArgumentError, "freq_shift mix is 0..1 (0 the input, 1 the round trip; got #{mix})"
          end
          mix = cells.live(:mix, mix)
          shifted = freq_shift(hz, output: output, dc_block: dc_block)
          EffectSection.channels(shifted).each { |n| cells.mark(n) }
          wet = block.call(shifted)
          unless wet.respond_to?(:sample) || wet.is_a?(Channels)
            raise ArgumentError, "freq_shift's block must return the effect (a graph node or bundle; got #{wet.class})"
          end
          EffectSection.channels(wet).each { |n| cells.block(n) }
          wet = wet.freq_shift(back, output: output == :up ? :down : :up, dc_block: dc_block)
          cells.built(mix.is_a?(Numeric) && mix == 1.0 ? wet : crossfade_round_trip(wet, mix, cells))
        end

        # Crossfades this node (0) with +wet+, the whole shift-effect-shift
        # round trip (1), linearly like the plain form's mix:, per channel
        # (+mix+ a number, a node, or per-channel values).  The dry path is
        # delayed by any latency the effect reports, as #blend aligns it
        # (the shifters themselves add none).
        def crossfade_round_trip(wet, mix, cells)
          count = ChannelDispatch.channel_count(wet, [mix], {})
          lag = BlendMethods.latency_of(wet, self)
          dry = lag > 0 ? DelayMethods.latency(self, lag) : self
          dry_outs = dry.outputs
          wet_outs = wet.outputs
          results = Array.new(count) { |i|
            m = ChannelDispatch.pick(mix, i, count)
            if m.is_a?(Numeric)
              raise ArgumentError, "freq_shift mix is 0..1 (0 the input, 1 the round trip; got #{m})" unless m.real? && (0..1).cover?(m)
              m = m.to_f
            elsif !m.respond_to?(:sample)
              raise ArgumentError, "freq_shift mix is a number or a node (got #{m.inspect})"
            end
            dry_gain = cells.derive(m) { |v| BlendMethods.gains(v, :linear)[0] }
            wet_gain = m
            d = dry_outs.length == 1 ? dry_outs[0] : dry_outs[i]
            w = wet_outs.length == 1 ? wet_outs[0] : wet_outs[i]
            d * dry_gain + w * wet_gain
          }
          count == 1 && !wet.is_a?(Channels) ? results[0] : Channels.new(results)
        end
      end
    end
  end
end
