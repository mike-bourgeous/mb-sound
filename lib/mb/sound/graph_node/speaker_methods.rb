module MB
  module Sound
    module GraphNode
      # The damaged speaker's DSL method (GraphNode#torn_woofer), run per
      # channel (a stereo input gets a pair of damaged speakers).
      module SpeakerMethods
        # A damaged speaker whose cone motion drives flaps, rub, pops (TornWoofer).
        #
        # A mass-spring cone model whose
        # turnarounds, speed, travel, and acceleration drive damage voices
        # (flaps, a loose dust cap, wind through holes, chuffs, a port's
        # tonal chuff, a rubbing coil's metallic scrape, torn edges'
        # screech, surround pops, stop clacks) on top of the speaker's own
        # sound, with the bass's motion distorting the highs
        # (intermodulation).
        #
        # +preset+ is a damage state (TornWoofer.preset_names: :healthy,
        # :loose_dust_cap, :pinholes, :loose, :torn, :torn_cone,
        # :rubbing_coil, :blown, :shredded, :wrecked, :kicked_in; default
        # :torn_cone); +driver+ one of TornWoofer::DRIVERS (:woofer_12,
        # :woofer_15, :woofer_8, :guitar_12, :sub_18).  Part levels
        # (+cone+, +flaps+, +cap+, +wind+, +chuffs+, +port+, +rub+,
        # +screech+, +pops+, +stop+) and +damage+ (scales every part but the
        # cone) are live: linear gains, dB, nodes, or knobs.  +drive+ is the
        # amplifier's push (xmax per full-scale input; a node moves it
        # live).  +only+ plays some parts alone; +seed+ fixes the random
        # flaps and jitter.  Every other setting is TornWoofer's (KEYS).
        # Alias #blown_speaker.
        #
        #     play bass.torn_woofer(:torn_cone)
        #     play b808.torn_woofer(:loose_dust_cap, driver: :woofer_15)
        #     play riff.torn_woofer(:blown, driver: :guitar_12, drive: 3)
        #     play sub.torn_woofer(:torn, rub: knob(:rub, 0.5), damage: 2.5)
        def torn_woofer(preset = TornWoofer::DEFAULT_PRESET, seed: nil, only: nil, **settings)
          TornWoofer.build(self, preset, seed: seed, only: only, **settings)
        end
        alias blown_speaker torn_woofer
      end
    end
  end
end
