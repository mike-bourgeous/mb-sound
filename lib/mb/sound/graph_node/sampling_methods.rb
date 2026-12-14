module MB
  module Sound
    module GraphNode
      # DSL methods that turn graphs into Samples (see MB::Sound::Sample).
      module SamplingMethods
        # Renders this graph offline into a Sample for +length+ (see
        # SamplerMethods#bounce).  +length+ is a Duration, Length, or bars.
        # E.g. resampling a bass:
        #
        #     reese = 55.hz.unison(5, detune: 20.cents) { |p| p.saw }.lp4(900)
        #     bass = reese.bounce(1.bar, root: A1)
        #     synth(midi, voices: 1) { |v| bass.looped.play(v) * v.env(0.005, 0.2, 0.8, 0.1) }
        #
        # A multichannel graph (a stereo instrument, a bundle) bounces into
        # one Sample as wide as the graph unless +channels:+ says otherwise
        # (fixes-21: a stereo library instrument bounced channel by channel,
        # reading its reverb's outputs one at a time, and then raised; since
        # bounce-width-1 every bounce follows its graph's width).
        def bounce(length, **options)
          MB::Sound.bounce(self, length, **options)
        end
      end
    end
  end
end
