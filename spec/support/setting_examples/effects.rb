# (examples of SettingStates: effects.  A delay time that turns glides there,
# and what an echo's line holds goes on through a turn and a re-run, so an echo
# leaves something of the turn behind it for a while: `leaves:`.)
ECHO_LEAVES = 'its line still holds what the turn played'.freeze
PLAIN_LP4 = { 'delay/lp4/compensation' => 'its resonance is 0', 'delay/lp4/resonance_curve' => 'its resonance is 0', 'delay/lp4/drive_makeup' => 'the drive is 0', 'delay/lp4/drive_mode' => 'the drive is 0: both places are the same' }.freeze
SettingStates.example('MB::Sound::Filter::Delay', 'delay', after: true, leaves: %w[delay dry wet smooth interpolation].to_h { |n| ["delay/#{n}", ECHO_LEAVES] },
                      silent: { 'delay/smooth' => 'the time rests' }) { |x| x.delay(0.0123, dry: 0.7, wet: 0.6) }
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', after: true, leaves: %w[delay feedback dry wet smooth interpolation].to_h { |n| ["delay/#{n}", ECHO_LEAVES] },
                      silent: { 'delay/smooth' => 'the time rests' }) { |x| x.delay(0.0323, feedback: 0.37, dry: 0.7, wet: 0.6) }
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', after: true, leaves: %w[delay feedback mix smooth interpolation lp4/mode].to_h { |n| ["delay/#{n}", ECHO_LEAVES] },
                      silent: { 'delay/smooth' => 'the time rests' }.merge(PLAIN_LP4)) { |x| x.delay(31.005.ms, feedback: 0.37, mix: 0.3) { |d| d.lp4(9000.7) } }
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', leaves: { 'delay/delay' => ECHO_LEAVES }, silent: { 'delay/smooth' => 'the time rests' }.merge(PLAIN_LP4)) { |v| v.hz.saw.delay(0.0123, feedback: -0.4, dry: 1) { |d| d.fb { |f| f.softclip(0.2, 0.9) }; d.wet { |w| w.lp4(2000) } } }
SettingStates.example('MB::Sound::GraphNode::HaasSettings', 'haas', after: true, leaves: { 'haas/time' => ECHO_LEAVES }) { |x| x.haas(0.0123, side: :left, level: 0.7) }
SettingStates.example('MB::Sound::GraphNode::PingPongSettings', 'ping_pong', after: true, leaves: %w[time feedback low_cut high_cut interpolation].to_h { |n| ["ping_pong/#{n}", ECHO_LEAVES] }) { |x|
  x.ping_pong(0.0323, feedback: 0.37, spread: 0.8, dry: 0.7, wet: 0.6, low_cut: 210.3, high_cut: 5000.7)
}
SettingStates.example('MB::Sound::GraphNode::DualDelaySettings', 'dual_delay', after: true, leaves: %w[left right feedback low_cut interpolation].to_h { |n| ["dual_delay/#{n}", ECHO_LEAVES] }) { |x|
  x.dual_delay(0.0323, 0.0213, feedback: 0.37, level: 0.7, pan: [-1, 0.2], mix: 0.4, low_cut: 210.3)
}
RMS_ONLY = 'it measures peaks: rms: is read with detector: :rms'.freeze
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Compress', 'compress', after: true, silent: { 'compress/rms' => RMS_ONLY }) { |x|
  x.compress(threshold: -9.3.db, ratio: 3.7, upward_threshold: -20.db, max_gain: 3.db, attack: 0.001, release: 0.003, mix: 0.8)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Compress', 'compress', after: true) { |x| x.compress(threshold: -18.3.db, detector: :rms, rms: 0.02, attack: 5.ms, hold: 0.001) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Expand', 'expand', after: true, silent: { 'expand/rms' => RMS_ONLY }) { |x| x.expand(threshold: -9.3.db, ratio: 1.7, range: -20.db, hold: 0.001) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::NoiseGate', 'noise_gate', after: true, silent: { 'noise_gate/rms' => RMS_ONLY }) { |x| x.noise_gate(threshold: -9.3.db, ratio: 4, range: -60.db) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Duck', 'duck', after: true, silent: { 'duck/rms' => RMS_ONLY }) { |x| x.duck(11.hz.sine.at(0..0.05), amount: -3.db, release: 0.05, hold: 0.001) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Swell', 'swell', after: true, silent: { 'swell/rms' => RMS_ONLY }) { |x| x.swell(11.hz.sine.at(0..0.05), amount: 2.db, release: 0.05, hold: 0.001) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Compand', 'compand', after: true, silent: { 'compand/rms' => RMS_ONLY }) { |x|
  x.compand([[-60.db, -40.db], [-20.db, -18.db], [0.db, -10.db]], makeup: 3.db, min_gain: -2.db, max_gain: 8.db, upward_attack: 0.003, hold: 0.001)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Limit', 'limit', after: true) { |x| x.limit(ceiling: -12.3.db, release: 30.ms) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Transients', 'transients', after: true) { |x| x.transients(attack: 6.3.db, sustain: -5.1.db, attack_time: 0.012) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Follower', 'envelope', after: true) { |x| x * x.envelope(attack: 0.012, release: 0.23, detector: :rms, rms: 0.021) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::MonoBelow', 'mono_below', after: true) { |x| x.haas(0.0043).mono_below(310.3) }
RIDE_LEAVES = %w[target range down up gate].to_h { |n| ["ride/#{n}", 'the gain rides on from where the turn left it'] }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Ride', 'ride', after: true, leaves: RIDE_LEAVES,
                      silent: { 'ride/gate' => 'the notes are all as loud', 'ride/range' => 'it never moves that far', 'ride/up' => 'it has settled (declared_effects_spec)', 'ride/down' => 'as up' }) { |x|
  x.ride(-14, range: 14.db, up: 0.05, down: 0.07)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Ride', 'ride', after: true, leaves: RIDE_LEAVES,
                      silent: %w[target down up gate].to_h { |n| ["ride/#{n}", 'the gain stays at the end of its range'] }) { |x| x.ride(-9, range: 2.db, up: 0.05, down: 0.07) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Squeeze', 'squeeze', after: true, silent: { 'squeeze/max_gain' => 'its bands never ask for so much' }) { |x|
  x.squeeze(depth: 0.6, upward: 0.2, downward: 0.8, gain: 2.3.db, max_gain: 9.db)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Squeeze', 'squeeze', after: true, silent: { 'squeeze/upward' => 'max_gain: holds it' }) { |x| x.squeeze(time: 0.7, max_gain: 2.db) }
SettingStates.example('MB::Sound::GraphNode::RoomSmash', 'room_smash', after: true, leaves: { 'room_smash/room' => 'the room rings on' }) { |x| x.room_smash(smash: 0.67, room: 0.7) }
LFO_LEAVES = 'the LFO goes on from where the turn left it'.freeze
SettingStates.example('MB::Sound::GraphNode::TremoloSettings', 'tremolo', after: true, leaves: { 'tremolo/rate' => LFO_LEAVES }, silent: { 'tremolo/floor' => 'the depth stays above it' }) { |x| x.tremolo(7.3, depth: 9.3.db, mix: 0.8) }
SettingStates.example('MB::Sound::GraphNode::TremoloSettings', 'tremolo', leaves: { 'tremolo/rate' => LFO_LEAVES }, silent: { 'tremolo/depth' => 'the floor holds it' }) { |v| v.hz.saw.tremolo(7.3, depth: 20.db, floor: -8.db) }
SettingStates.example('MB::Sound::GraphNode::FrequencyShifter', 'freq_shift', after: true, leaves: { 'freq_shift/hz' => LFO_LEAVES, 'freq_shift/direction' => LFO_LEAVES }) { |x| x.freq_shift(77.3, mix: 0.6) }
TAP_LEAVES = 'the shifter goes on from where the turn left its reader'.freeze
SettingStates.example('MB::Sound::GraphNode::PitchShifter', 'pitch_shift', after: true, leaves: { 'pitch_shift/semitones' => TAP_LEAVES }) { |x| x.pitch_shift(4.3, mix: 0.6) }
SettingStates.example('MB::Sound::GraphNode::PitchShifter', 'pitch_shift', after: true, leaves: { 'pitch_shift/semitones' => TAP_LEAVES }) { |x| x.pitch_shift(-5.3, mix: 0.7, mode: :spectral) }
SettingStates.example('MB::Sound::GraphNode::FreqShiftSettings', 'freq_shift', after: true, leaves: { 'freq_shift/hz' => LFO_LEAVES, 'freq_shift/back' => LFO_LEAVES }) { |x|
  x.freq_shift(300.3, back: 250.7, mix: 0.6) { |s| s.softclip(0.2, 0.9) }
}
SettingStates.example('MB::Sound::GraphNode::PhaserSettings', 'phaser', after: true, leaves: { 'phaser/rate' => LFO_LEAVES }) { |x| x.phaser(0.7, depth: 0.7, feedback: 0.37, mix: 0.43) }
SettingStates.example('MB::Sound::GraphNode::PhaserSettings', 'phaser', after: true, leaves: %w[rate depth mix feedback level oscillate pitch range].to_h { |n| ["phaser/#{n}", LFO_LEAVES] }) { |x| x.phaser(:barberpole, stages: 32, oscillate: 1, pitch: 700.7, feedback: -1.1) }
SettingStates.example('MB::Sound::GraphNode::Rotary', 'rotary', after: true, leaves: { 'rotary/crossover' => ECHO_LEAVES, 'rotary/speed' => LFO_LEAVES }) { |x| x.rotary(:whirl, crossover: 703.3, horn: 0.8, mix: 0.7) }
SettingStates.example('MB::Sound::GraphNode::Rotary', 'rotary', after: true, leaves: { 'rotary/crossover' => ECHO_LEAVES, 'rotary/speed' => LFO_LEAVES }) { |x| x.rotary(speed: :chorale, ramp: 0.2) }
SettingStates.example('MB::Sound::GraphNode::Rotary', 'rotary', after: true, leaves: { 'rotary/crossover' => ECHO_LEAVES, 'rotary/speed' => LFO_LEAVES }, silent: { 'rotary/tremolo' => 'its rotors stand facing the left microphone' }) { |x| x.rotary(speed: :stop, ramp: 0.2) }
SettingStates.example('MB::Sound::GraphNode::TapeEchoSettings', 'tape_echo', after: true, leaves: %w[time feedback tone low_cut drive wow].to_h { |n| ["tape_echo/#{n}", ECHO_LEAVES] }) { |x| x.tape_echo(time: 0.0313, seed: 5, mix: 0.43, wow: 0.8) }
SettingStates.example('MB::Sound::GraphNode::TapeEchoSettings', 'tape_echo', after: true, leaves: %w[time feedback tone low_cut drive wow].to_h { |n| ["tape_echo/#{n}", ECHO_LEAVES] }) { |x| x.tape_echo(:ping_pong, time: 0.0213, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::ChorusSettings', 'chorus', after: true, leaves: { 'chorus/rate' => LFO_LEAVES }) { |x| x.chorus(:lush, mix: 0.4) }
SettingStates.example('MB::Sound::GraphNode::ChorusSettings', 'chorus', after: true, leaves: { 'chorus/rate' => LFO_LEAVES }) { |x| x.chorus(:juno12, dry: 0.8) }
IMPULSE = Numo::DFloat.new(2400).seq.then { |t| Numo::NMath.exp(t * -0.002) * Numo::NMath.sin(t * t * 0.37) }.freeze
SettingStates.example('MB::Sound::GraphNode::ConvolveSettings', 'convolve', after: true) { |x| x.convolve(IMPULSE, dry: 0.5) }
SettingStates.example('MB::Sound::GraphNode::ConvolveSettings', 'convolve', after: true) { |x| x.stereo.convolve(IMPULSE, mix: 0.3) }
ROOM_LEAVES = %w[predelay lowpass highpass drive crush shimmer freeze gate duck threshold wet dry level mix shift diffusion_shift].to_h { |n| ["reverb/#{n}", 'its room rings on'] }
SettingStates.example('MB::Sound::GraphNode::ReverbSettings', 'reverb', after: true, leaves: ROOM_LEAVES) { |x| x.reverb(room_size: 0.2, decay: 0.3, wet: 0.5, predelay: 0.0123, highpass: 200.3, duck: -9.3.db, threshold: -20.3.db) }
SettingStates.example('MB::Sound::GraphNode::ReverbSettings', 'reverb', after: true, leaves: ROOM_LEAVES, silent: { 'reverb/threshold' => 'the gate opens on every note' }) { |x|
  x.reverb(room_size: 0.3, decay: 0.4, mix: 0.4, gate: 0.033, lowpass: 5000.7)
}
SettingStates.example('MB::Sound::GraphNode::ReverbSettings', 'reverb', after: true, leaves: ROOM_LEAVES, silent: { 'reverb/threshold' => 'nothing ducks or gates' }) { |x|
  x.reverb(room_size: 0.2, decay: 0.3, mix: 0.4, shift: 2.7, diffusion_shift: 0.73, shift_low_cut: true)
}
SettingStates.example('MB::Sound::GraphNode::MultitapSettings', 'multitap', after: true, leaves: { 'multitap/tap[0]/time' => ECHO_LEAVES }, silent: { 'multitap/tap[1]/time' => 'it plays on the right' }) { |x| x.multitap(0.0323, 0.0213) }
SettingStates.example('MB::Sound::GraphNode::MultitapSettings', 'multitap', after: true, leaves: %w[tap[0]/time tap[1]/time interpolation feedback].to_h { |n| ["multitap/#{n}", ECHO_LEAVES] }) { |x| x.multitap(0.0323, 0.0213, feedback: 0.5).mono }
SettingStates.example('MB::Sound::GraphNode::MultitapSettings', 'multitap', after: true, leaves: %w[tap[0]/time tap[1]/time interpolation tap[0]/gain tap[1]/gain].to_h { |n| ["multitap/#{n}", ECHO_LEAVES] }) { |x| x.multitap(0.0323, 0.0213, feedback: [0.3, 0.2]).mono }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Bands', 'bands', after: true) { |x| x.bands(210.3, 2503) { |a, b, c| [a, b * 0.3, c.softclip(0.1, 0.2)] } }
SettingStates.example('MB::Sound::GraphNode::PhaserSettings', 'phaser', after: true, leaves: { 'phaser/rate' => LFO_LEAVES }) { |x| x.phaser(:jet, spread: 0.2) }
# (numbers written in another form than the knob's, settings that share a
# curve with a node, and ones that are absent only by what is given: review 6)
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Duck', 'duck', after: true, silent: { 'duck/rms' => RMS_ONLY }) { |x| x.duck(11.hz.sine.at(0..0.05), amount: 3.db, release: 0.05, hold: 0.001) }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Compress', 'compress', after: true, silent: { 'compress/rms' => RMS_ONLY }) { |x|
  x.compress(threshold: -21.db, ratio: Float::INFINITY, attack: 0.001, release: 0.003, makeup: 3.db)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Compress', 'compress', after: true, silent: { 'compress/rms' => RMS_ONLY }, leaves: { 'compress/threshold/sine/frequency' => LFO_LEAVES }) { |x|
  x.compress(threshold: 11.hz.sine.at(0.05..0.2), ratio: 2.7, attack: 0.001, release: 0.003)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Expand', 'expand', after: true, silent: { 'expand/rms' => RMS_ONLY }, leaves: { 'expand/ratio/sine/frequency' => LFO_LEAVES }) { |x| x.expand(threshold: -9.3.db, ratio: 11.hz.sine.at(1.5..4), range: -20.db) }
SettingStates.example('MB::Sound::GraphNode::ReverbSettings', 'reverb', after: true, leaves: ROOM_LEAVES, silent: { 'reverb/threshold' => 'at 0 dB nothing ducks' }) { |x| x.reverb(room_size: 0.2, decay: 0.3, mix: 0.4, duck: 0.db, threshold: -40.db) }
SettingStates.example('MB::Sound::GraphNode::FreqShiftSettings', 'freq_shift', after: true, leaves: { 'freq_shift/hz' => LFO_LEAVES, 'freq_shift/back' => LFO_LEAVES }) { |x| x.freq_shift(300, back: 300) { |s| s.softclip(0.2, 0.9) } }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Bands', 'bands', after: true) { |x| x.bands(3000, 200) { |a, b, c| [a, b * 0.3, c * 0.7] } }
