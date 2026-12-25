module MB
  module Sound
    module GraphNode
      # Pitch shifting: #pitch_shift (GraphNode::PitchShifter).  It handles
      # channels itself (ChannelDispatch::EXCLUDED): a bundle's channels are
      # shifted together, per-channel values shift each on its own.
      module PitchShiftMethods
        # Moves this signal's pitch by semitones, keeping its length and its tuning.
        #
        # Chords stay chords (every frequency is multiplied by one ratio;
        # #freq_shift adds the same Hz to each and makes them clang).  The
        # sound's character moves along: a vowel gets smaller going up.
        #
        # +semitones+ - A number (7 is a fifth up, -12 an octave down, 0.1 ten
        #               cents), an interval (`7.st`, `-1.oct`), or a node, so it
        #               moves while it plays: an LFO for vibrato on anything, a
        #               knob, an envelope for a dive.  Through 0 it is smooth.
        #               From -24 to 24; for more, shift twice.  Per channel:
        #               `channels(-0.1, 0.1)`.
        # +mix:+ - Crossfade from the input (0) to the shifted sound (1, the
        #          default); a number or node.  The input is delayed by the
        #          shifter's #latency (12 ms with :splice), so hits line up.  To keep the
        #          input on time instead, add them: `lead + lead.pitch_shift(7)`.
        # +mode:+ - How it shifts:
        #           :splice (the default) plays the input itself at another speed
        #           and jumps where the waveform matches: exact and quick, for
        #           notes, bass, and drums.
        #           :spectral moves every partial on its own, for chords and pads
        #           (where splices sound like echoes); 51 ms late.  Not for low
        #           bass: notes closer than about 30 Hz blur.
        #           :voice is :spectral with the formants left in place, so a
        #           vowel stays that vowel and a singer that singer.
        # +window:+ - For :splice, how far a jump may reach (0.05 s; 0.01 to 0.1,
        #             or a length): longer finds better matches in bass and
        #             chords; shorter keeps the shifted sound closer behind the
        #             input (sounds without an attack trail it by up to a
        #             window).  For the other two, how much sound each look takes
        #             in (0.085 s; 0.04 to 0.2): longer tells low notes apart,
        #             shorter is quicker, and the latency is 0.6 of it.  Read
        #             once: turning a knob here rebuilds the track.
        #
        # :splice plays hits once, 12 ms late, at any shift; rolls too, to about 20 ms
        # between hits (50 ms over a loud bass, 42 if they are one sample, 55
        # for a kick or tom: closer, they are a low tone, and its pitch moves).
        # Stereo channels jump together, so the image holds still.
        #
        # Examples (bin/sound.rb):
        #     bg :lead, lead + lead.pitch_shift(7).at(-3.db)          # a fifth above
        #     bg :beat, beat.pitch_shift(-5)                          # bigger drums, the same tempo
        #     bg :lead, lead.pitch_shift(5.hz.lfo.at(-0.3..0.3))      # vibrato on anything
        #     bg :pad, pad.pitch_shift(channels(-0.1, 0.1), mix: 0.5) # wide: ten cents down left, up right
        #     bg :pad, pad.pitch_shift(12, mode: :spectral, mix: 0.3)  # an octave of air over chords
        #     bg :lead, lead.pitch_shift(-5, mode: :voice)            # lower, but the same singer
        #     bg :lead, lead.pitch_shift(knob(:dive, 0.0, range: -24.0..24.0))
        def pitch_shift(semitones, mix: 1.0, window: nil, mode: :splice)
          if [semitones, mix, window].any? { |v| ChannelDispatch.per_channel?(v) }
            return ChannelDispatch.call(self, :pitch_shift, [semitones], { mix: mix, window: window, mode: mode }, nil) { pitch_shift(semitones) }
          end
          return PitchShifter.new(self, semitones, window: window, mix: mix, mode: mode) unless is_a?(Channels) || channel_count > 1

          inputs = outputs
          nodes = PitchShifter.linked(inputs, semitones, window: window, mix: mix, mode: mode)
          group = ChannelGroup.new(:pitch_shift, inputs, nodes, [], [semitones, mix].grep(GraphNode))
          nodes.each { |n| n.channel_group = group }
          group.bundle = Channels.new(nodes, names: is_a?(Channels) ? names : nil)
        end
      end
    end
  end
end
