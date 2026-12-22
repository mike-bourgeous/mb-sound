# (examples of SettingStates: filters, shaping, and mixing)
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(:lowpass, cutoff: 900, quality: 3) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(:peak, cutoff: 900, quality: 3, gain: 9.db) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(:lowpass, cutoff: 900, resonance: 0.35) }
SettingStates.example('MB::Sound::Filter::SVF', 'lp1') { |v| v.hz.saw.lp1(700, response: :matched) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(cutoff: 900) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(1200.hz) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(1200.hz.highpass(quality: 2)) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(:lowpass, cutoff: 600, slope: 12, resonance: 0.4) }
SettingStates.example('MB::Sound::Filter::SVF', 'filter') { |v| v.hz.saw.filter(:lowshelf1p, cutoff: 600, gain: 6.db) }
SettingStates.example('MB::Sound::Filter::Cookbook', 'filter') { |v| v.hz.saw.filter(:peak, cutoff: 900, quality: 3, gain: 9.db, structure: :biquad) }
SettingStates.example('MB::Sound::Filter::Cookbook', 'filter') { |v| v.hz.saw.filter(:lowpass, cutoff: 900, resonance: 0.3, structure: :biquad) }
SettingStates.example('MB::Sound::Filter::FirstOrder', 'filter') { |v| v.hz.saw.filter(700.hz.lowpass1p) }
SettingStates.example('MB::Sound::Filter::Butterworth', 'filter') { |v| v.hz.saw.filter(MB::Sound::Filter::Butterworth.new(:lowpass, 3, 48000, 900)) }
SettingStates.example('MB::Sound::Filter::LinearFollower', 'clip_rate') { |v| v.hz.square.clip_rate(300, -600) }
SettingStates.example('MB::Sound::Filter::Smooth', 'smooth') { |v| v.hz.square.smooth(1.ms) }
SettingStates.example('MB::Sound::Filter::Smooth', 'smooth') { |v| v.hz.square.smooth(2.ms, curve: :elastic) }
