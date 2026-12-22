module MB
  module Sound
    module GraphNode
      # The live settings of GraphNode#tremolo (:"lead/tremolo/depth").
      module TremoloSettings
        extend MB::Sound::Presettable

        param :rate, 5.0, range: 0.01..40.0, unit: 'Hz', role: :time, place: 0, description: 'LFO rate'
        param :depth, -12.db, range: -80.db..0.db, either_sign: true, role: :level, description: "The trough's level"
        param :mix, 1.0, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade, linear'
        param :law, :db, range: Tremolo::LAWS, tier: :switch, role: :shape, description: 'How the LFO becomes a gain: evenly in dB, or in amplitude'
        param :floor, Tremolo::DEFAULT_FLOOR.db, range: -120.db..-6.db, either_sign: true, role: :level, description: "The :db law's deepest trough"
        param :phase, 0.0, range: 0.0..1.0, unit: 'cycles', tier: :note, description: 'Where the LFO starts'
        param :stereo_phase, 0.0, range: 0.0..1.0, unit: 'cycles', tier: :note, description: "The right side's phase offset from the left"
      end

      # The live settings of GraphNode#freq_shift around an effect
      # (`freq_shift(300) { |s| s.phaser }`; without a block the
      # FrequencyShifter declares its own).
      module FreqShiftSettings
        extend MB::Sound::Presettable

        param :hz, 0.0, range: -2000.0..2000.0, unit: 'Hz', role: :pitch, place: 0, description: 'Shift into the effect in Hz'
        param :back, 0.0, range: -2000.0..2000.0, unit: 'Hz', role: :pitch, description: 'Shift back after it in Hz'
        param :mix, 1.0, range: 0.0..1.0, role: :mix, description: 'Crossfade with the whole round trip'
      end
    end
  end
end
