module MB
  module Sound
    module GraphNode
      # Live settings beside those a shipped family's presets declare: those
      # `param` lines are also the knobs of an effect on a track's insert
      # (`fx :pad, L.fx.hall`; Arrangement::TrackKnobs.insert_specs), so a
      # setting that only the effect's section turns is declared here.
      module SettingsOf
        # +family+ (a Proc: the module may load later) whose params these
        # settings add to, or say again.
        def settings_of(family) = @settings_of = family

        def preset_params = @settings_of.call.preset_params.merge(super)

        def param_settings(name)
          own = super
          own.empty? ? @settings_of.call.param_settings(name) : own
        end
      end

      # GraphNode#reverb: what the network reads as it plays
      # (Reverb.live_settings); what lays it out is read once.
      module ReverbSettings
        extend MB::Sound::Presettable
        extend SettingsOf
        settings_of -> { Reverb }

        param :mix, 0.5, range: 0.0..1.0, role: :mix, description: 'Dry/wet mix'
        param :wet, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the reverb'
        param :dry, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
        param :level, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the network'
        param :predelay, 0.0, range: 0.0001..0.5, unit: 's', clamp: false, role: :time, description: 'Time before the reverb starts'
        param :decay, 2.0, range: 0.1..60.0, curve: :exp, unit: 's', clamp: false, role: :time, description: 'Decay time (RT60) in seconds'
        param :lowpass, nil, range: 200.0..20000.0, unit: 'Hz', role: :tone, description: 'Lowpass in the loops (each pass darker)'
        param :highpass, nil, range: 10.0..2000.0, unit: 'Hz', role: :tone, description: 'Highpass in the loops (each pass thinner)'
        param :drive, 0.0, range: 0.0..10.0, role: :tone, description: 'Saturation in the loops (0 clean)'
        param :crush, 0.0, range: 0.0..16.0, role: :tone, description: 'Bits in the loops (0 off)'
        param :shimmer, 0.0, range: 0.0..1.0, role: :tone, description: 'How much of each pass is an octave up'
        param :freeze, 0.0, range: 0.0..1.0, role: :mod, description: 'Holds the tail (1)'
        param :stretch, 1.0, range: 0.25..2.0, role: :time, description: "The lines' lengths, as a share of their own"
        param :duck, nil, range: -60.db..0.db, either_sign: true, role: :level, description: 'How far the reverb ducks while the input is over threshold:'
        param :gate, nil, range: 0.001..2.0, unit: 's', clamp: false, role: :time, description: 'Closes the reverb this long after the input falls under threshold:'
        param :threshold, -30.db, range: -80.db..0.db, role: :level, description: 'Input level for duck: and gate:'
        param :shift, 0.0, range: 0.0..100.0, unit: 'Hz', role: :pitch, description: 'Frequency shift in the loops (each pass moves again, lines in +/- pairs; 0 off)'
        param :diffusion_shift, 0.0, range: 0.0..100.0, unit: 'Hz', role: :pitch, description: 'Frequency shift in the diffusion lines (lines in +/- pairs; 0 off)'
        param :shift_low_cut, nil, range: 0.0..1000.0, unit: 'Hz', tier: :swap, role: :tone, description: 'Bass cut in the loops while they shift'
        param :low_cut, nil, range: 0.0..1000.0, unit: 'Hz', tier: :swap, role: :tone, description: 'Bass cut in the loops, shifting or not'
        param :input_low_cut, nil, range: 0.0..1000.0, unit: 'Hz', tier: :swap, role: :tone, description: 'Bass cut on what goes into the reverb'
        param :shift_dc_block, 5.0, range: 0.0..100.0, unit: 'Hz', tier: :swap, role: :tone, description: 'Drain for what a shift folds to 0 Hz'
      end

      # GraphNode#rotary.
      module RotarySettings
        extend MB::Sound::Presettable
        extend SettingsOf
        settings_of -> { Rotary }

        param :speed, :slow, range: %i[stop slow fast], tier: :switch, role: :time, description: "Rotor speed; the rotors take their time to get there (ramp:)"
      end

      # GraphNode#tape_echo.
      module TapeEchoSettings
        extend MB::Sound::Presettable
        extend SettingsOf
        settings_of -> { TapeEcho }

        param :spread, 1.0, range: 0.0..1.0, role: :mix, description: "The ping-pong echoes' width (1 hard left and right)"
        param :stereo, :mono, range: %i[mono ping_pong], tier: :swap, description: 'One tape for each channel, or repeats that bounce'
      end

      # GraphNode#phaser (a mode between two is one too: not in steps).
      module PhaserSettings
        extend MB::Sound::Presettable
        extend SettingsOf
        settings_of -> { Phaser }

        param :oscillate, nil, range: 0.0..15.0, role: :tone, description: 'Self-oscillating loop on one mode (0 the lowest notch with negative feedback; a fraction, a node, or a list); feedback past 1 whistles'
      end

      # GraphNode#chorus.
      module ChorusSettings
        extend MB::Sound::Presettable

        param :rate, 0.513, range: 0.01..20.0, unit: 'Hz', role: :time, description: "LFO rate (with two LFOs the first's; the other keeps its ratio)"
        param :depth, 1.0, range: 0.0..1.8, role: :mod, description: "Sweep width, as a share of the mode's (1 the Juno's)"
        param :mix, 0.5, range: 0.0..1.0, role: :mix, description: 'Dry/wet crossfade, linear'
        param :dry, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the input'
        param :wet, 1.0, range: 0.0..2.0, role: :level, description: 'Level of the moving copies'
        param :hiss, nil, range: 0.0..0.1, role: :level, description: 'Hiss of the bucket brigades'
        param :cutoff, nil, range: 500.0..16000.0, unit: 'Hz', role: :tone, description: "The wet path's lowpass"
        param :interpolation, :sinc, range: %i[linear cubic sinc], tier: :switch, role: :tone, description: 'How delays between samples are read'
        param :bbd, false, tier: :swap, description: "The bucket brigades' filters and hiss"
      end
    end
  end
end
