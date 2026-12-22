# (oscillators, envelopes, and players: live knobs M5; see SettingStates)
SettingStates::FREE_PHASE = 'a free tone goes on from the phase the turn left it at'
SettingStates.example('MB::Sound::Notes::KeyedTone', 'saw') { |v| v.hz.saw.pwm(0.3).gain(0.4) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'sine') { |v| v.hz.sine.fm_feedback(0.12, gain: 0.8) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'pm') { |v| v.hz.sine.pm(v.hz.sine * 0.3).named(:pm) }
SettingStates.example('MB::Sound::Tone', 'saw', leaves: { 'saw/frequency' => SettingStates::FREE_PHASE }) { |v| 110.hz.saw.gain(0.5) }
SettingStates.example('MB::Sound::Tone', 'lfo', leaves: { 'lfo/frequency' => SettingStates::FREE_PHASE }) { |v| v.hz.saw * 5.hz.lfo }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'triangle') { |v| v.hz.triangle.pwm(0.2, dc: true, pivot: 0.1).at(0.6) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'sync') { |v| v.hz.saw.sync(ratio: 2.3).named(:sync) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'fm', leaves: { 'fm/lfo/frequency' => SettingStates::FREE_PHASE }) { |v| v.hz.sine.fm(v.hz.sine, 300).log_fm(6.hz.lfo, 0.3).named(:fm) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'noisy') { |v| v.hz.saw.noise(1e-5, seed: 4).named(:noisy) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'tri_table') { |v| v.hz.wavetable(:basic, scan: 1.2, scan_wrap: true).pwm(0.3).at(0.5).named(:tri_table) }
