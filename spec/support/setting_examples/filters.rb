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
SettingStates.example('MB::Sound::GraphNode::Shaper', 'softclip') { |v| (v.hz.saw * 1.3).softclip(0.4, 0.83) }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'asoftclip') { |v| (v.hz.saw * 1.3).asoftclip }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'clip') { |v| v.hz.saw.clip(-0.3, 0.45) }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'quantize') { |v| v.hz.saw.quantize(0.13) }
SettingStates.example('MB::Sound::GraphNode::Decimator', 'decimate', leaves: %w[rate jitter].to_h { |n| ["decimate/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.decimate(6100.7, jitter: 0.2, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Decimator', 'decimate', leaves: %w[rate jitter].to_h { |n| ["decimate/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.decimate(6100, mix: 0.7, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Crusher', 'crush', leaves: %w[rate jitter].to_h { |n| ["crush/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.crush(bits: 4.3, rate: 6100.7, mix: 0.7, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Crusher', 'crush') { |v| v.hz.saw.crush(bits: 5, rate: nil) }
