# (examples of SettingStates: effects.  A delay time that turns glides there,
# and what an echo's line holds goes on through a turn and a re-run, so an echo
# leaves something of the turn behind it for a while: `leaves:`.)
ECHO_LEAVES = 'its line still holds what the turn played'.freeze
SettingStates.example('MB::Sound::Filter::Delay', 'delay', after: true, leaves: %w[delay dry wet smooth interpolation].to_h { |n| ["delay/#{n}", ECHO_LEAVES] },
                      silent: { 'delay/smooth' => 'the time rests' }) { |x| x.delay(0.0123, dry: 0.7, wet: 0.6) }
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', after: true, leaves: %w[delay feedback dry wet smooth interpolation].to_h { |n| ["delay/#{n}", ECHO_LEAVES] },
                      silent: { 'delay/smooth' => 'the time rests' }) { |x| x.delay(0.0323, feedback: 0.37, dry: 0.7, wet: 0.6) }
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', after: true, leaves: %w[delay feedback mix smooth interpolation lp4/mode].to_h { |n| ["delay/#{n}", ECHO_LEAVES] },
                      silent: { 'delay/smooth' => 'the time rests' }) { |x| x.delay(31.005.ms, feedback: 0.37, mix: 0.3) { |d| d.lp4(9000.7) } }
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', leaves: { 'delay/delay' => ECHO_LEAVES }, silent: { 'delay/smooth' => 'the time rests' }) { |v| v.hz.saw.delay(0.0123, feedback: -0.4, dry: 1) { |d| d.fb { |f| f.softclip(0.2, 0.9) }; d.wet { |w| w.lp4(2000) } } }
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
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::MonoBelow', 'mono_below', after: true) { |x| x.haas(0.0043).mono_below(310.3) }
RIDE_LEAVES = %w[target range down up gate].to_h { |n| ["ride/#{n}", 'the gain rides on from where the turn left it'] }
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Ride', 'ride', after: true, leaves: RIDE_LEAVES,
                      silent: { 'ride/gate' => 'the notes are all as loud', 'ride/range' => 'it never moves that far', 'ride/up' => 'it has settled (declared_effects_spec)', 'ride/down' => 'as up' }) { |x|
  x.ride(-14, range: 14.db, up: 0.05, down: 0.07)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsSettings::Ride', 'ride', after: true, leaves: RIDE_LEAVES,
                      silent: %w[target down up gate].to_h { |n| ["ride/#{n}", 'the gain stays at the end of its range'] }) { |x| x.ride(-9, range: 2.db, up: 0.05, down: 0.07) }
SettingStates.example('MB::Sound::GraphNode::DynamicsMethods::Squeeze', 'squeeze', after: true, silent: { 'squeeze/max_gain' => 'its bands never ask for so much' }) { |x|
  x.squeeze(depth: 0.6, upward: 0.2, downward: 0.8, gain: 2.3.db, max_gain: 9.db)
}
SettingStates.example('MB::Sound::GraphNode::DynamicsMethods::Squeeze', 'squeeze', after: true, silent: { 'squeeze/upward' => 'max_gain: holds it' }) { |x| x.squeeze(time: 0.7, max_gain: 2.db) }
SettingStates.example('MB::Sound::GraphNode::RoomSmash', 'room_smash', after: true, leaves: { 'room_smash/room' => 'the room rings on' }) { |x| x.room_smash(smash: 0.67, room: 0.7) }
LFO_LEAVES = 'the LFO goes on from where the turn left it'.freeze
SettingStates.example('MB::Sound::GraphNode::TremoloSettings', 'tremolo', after: true, leaves: { 'tremolo/rate' => LFO_LEAVES }, silent: { 'tremolo/floor' => 'the depth stays above it' }) { |x| x.tremolo(7.3, depth: 9.3.db, mix: 0.8) }
SettingStates.example('MB::Sound::GraphNode::TremoloSettings', 'tremolo', leaves: { 'tremolo/rate' => LFO_LEAVES }, silent: { 'tremolo/depth' => 'the floor holds it' }) { |v| v.hz.saw.tremolo(7.3, depth: 20.db, floor: -8.db) }
SettingStates.example('MB::Sound::GraphNode::FrequencyShifter', 'freq_shift', after: true, leaves: { 'freq_shift/hz' => LFO_LEAVES, 'freq_shift/direction' => LFO_LEAVES }) { |x| x.freq_shift(77.3, mix: 0.6) }
SettingStates.example('MB::Sound::GraphNode::FreqShiftSettings', 'freq_shift', after: true, leaves: { 'freq_shift/hz' => LFO_LEAVES, 'freq_shift/back' => LFO_LEAVES }) { |x|
  x.freq_shift(300.3, back: 250.7, mix: 0.6) { |s| s.softclip(0.2, 0.9) }
}
