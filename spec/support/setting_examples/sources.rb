# (oscillators, envelopes, and players: live knobs M5; see SettingStates)
SettingStates::FREE_PHASE = 'a free tone goes on from the phase the turn left it at'

SettingStates::STRIKE = 'read as a note strikes, and one strikes as the turn starts'
SettingStates::OTHER_DRAWS = 'its random draws went another way meanwhile'

# A second of a saw gliding up, for what plays samples.
def SettingStates.tone_sample
  @tone_sample ||= MB::Sound::Sample.new([Numo::SFloat.cast((Numo::DFloat.new(48000).seq / 48000.0).then { |t| t * 150 + t**2 * 200 }.then { |x| (x - x.floor) * 1.6 - 0.8 })], sample_rate: 48000)
end

SettingStates.example('MB::Sound::Notes::KeyedTone', 'saw', written: ->(n, x) { ->(v) { v.hz.saw.with_phase(x).pwm(0.3).gain(0.4) } if n == 'saw/phase' && x }) { |v| v.hz.saw.with_phase(0.2).pwm(0.3).gain(0.4) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'sine') { |v| v.hz.sine.fm_feedback(0.12, gain: 0.8) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'pm') { |v| v.hz.sine.pm(v.hz.sine * 0.3).named(:pm) }
SettingStates.example('MB::Sound::Tone', 'saw', leaves: { 'saw/frequency' => SettingStates::FREE_PHASE }, written: ->(n, x) { ->(_) { x.hz.saw.gain(0.5) } if n == 'saw/frequency' && x }) { |v| 110.hz.saw.gain(0.5) }
SettingStates.example('MB::Sound::Tone', 'lfo', leaves: { 'lfo/frequency' => SettingStates::FREE_PHASE }, written: ->(n, x) { ->(v) { v.hz.saw * x.hz.lfo } if n == 'lfo/frequency' && x }) { |v| v.hz.saw * 5.hz.lfo }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'triangle') { |v| v.hz.triangle.pwm(0.2, dc: true, pivot: 0.1).at(0.6) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'sync') { |v| v.hz.saw.sync(ratio: 2.3).named(:sync) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'fm', leaves: { 'fm/lfo/frequency' => SettingStates::FREE_PHASE }) { |v| v.hz.sine.fm(v.hz.sine, 300).log_fm(6.hz.lfo, 0.3).named(:fm) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'noisy') { |v| v.hz.saw.noise(1e-5, seed: 4).named(:noisy) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'tri_table') { |v| v.hz.wavetable(:basic, scan: 1.2, scan_wrap: true).pwm(0.3).at(0.5).named(:tri_table) }
SettingStates.example('MB::Sound::GraphNode::Drift', 'lp4/cutoff/drift', leaves: %w[rate walk jitter].to_h { |n| ["lp4/cutoff/drift/#{n}", SettingStates::OTHER_DRAWS] }) { |v| v.hz.saw.lp4(MB::Sound.drift(9, range: 0.3..1.0, jitter: 0.2, hold: 0.1, walk: 0.5, seed: 3) * 1500) }
SettingStates.example('MB::Sound::GraphNode::Dust', 'dust') { |v| MB::Sound.dust(80, min_gap: 0.002, seed: 5).ping(900, decay: 0.05) }
SettingStates.example('MB::Sound::GraphNode::Wavetable', 'phase_table', silent: { 'phase_table/wrap' => 'its phase stays in 0..1' }) { |v| v.hz.phasor.phase_table(:basic, scan: 1.2) }
SettingStates.example('MB::Sound::GraphNode::HarmonicTable', 'harmonics') { |v| v.hz.harmonics([1, 0.5, 0.2]) }
SettingStates.example('MB::Sound::GraphNode::Sounding', 'sounding') { |v| v.hz.saw * (v.hz.saw * v.env(0.001, 0.03, 0, 0.01)).sounding(hold: 0.05, fade: 0.05) }
SettingStates::GRAINS = { density: 60, size: 0.05, position: 0.3, spread: 0.1, pitch_spread: 1, reverse: 0.2, seed: 6 }.freeze
SettingStates.example('MB::Sound::GraphNode::Grains', 'grains', written: ->(n, x) {
                        k = n.delete_prefix('grains/').to_sym
                        ->(_) { SettingStates.tone_sample.grains(**SettingStates::GRAINS.merge(k => x)).mono }
                      }, leaves: { 'grains/density' => SettingStates::OTHER_DRAWS, 'grains/jitter' => SettingStates::OTHER_DRAWS, 'grains/scan' => 'the position it moved to stays' }) { |v| SettingStates.tone_sample.grains(density: 60, size: 0.05, position: 0.3, spread: 0.1, pitch_spread: 1, reverse: 0.2, seed: 6).mono }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'square', written: ->(n, x) { ->(v) { v.hz.transpose(x).square } if n == 'square/transpose' && x }) { |v| v.hz.transpose(7.03).square }
SettingStates.example('MB::Sound::Notes::Glide', 'glide', silent: { 'glide/legato' => 'no two notes here overlap in one voice' },
                      written: ->(n, x) { { 'glide/time' => ->(v) { v.hz.glide(x, overshoot: 0.2, legato: false).saw }, 'glide/overshoot' => ->(v) { v.hz.glide(0.05, overshoot: x, legato: false).saw },
                                          'glide/legato' => ->(v) { v.hz.glide(0.05, overshoot: 0.2, legato: x).saw } }[n] }) { |v| v.hz.glide(0.05, overshoot: 0.2, legato: false).saw }
SettingStates.example('MB::Sound::Notes::KeyedLfo', 'lfo/tone', silent: { 'lfo/tone/legato' => 'no two notes here overlap in one voice', 'lfo/tone/retrigger' => 'every note comes to silence first' }) { |v| v.hz.saw * (v.lfo(3) * 0.3 + 0.6) * v.env(0.001, 0.05, 0.5, 0.02) }
SettingStates::STILL = 'no controller moves in this riff'
SettingStates.example('MB::Sound::Notes::Bend', 'lp4/cutoff/bend_semitones', silent: %w[/range /smooth .amount].to_h { |n| ["lp4/cutoff/bend_semitones#{n}", SettingStates::STILL] },
                      written: ->(n, x) { ->(v) { v.hz.saw.lp4(v.bend_semitones(x, smooth: 0.03) * 100 + 900) } if n.end_with?('/range') && x }) { |v| v.hz.saw.lp4(v.bend_semitones(12, smooth: 0.03) * 100 + 900) }
SettingStates.example('MB::Sound::Notes::Control', 'cc', silent: { 'cc/smooth' => SettingStates::STILL }) { |v| v.hz.saw * v.cc(20, range: 0.2..1.0, default: 90, smooth: 0.03) }
SettingStates.example('MB::Sound::Notes::ParamControl', 'learn', silent: { 'learn/smooth' => SettingStates::STILL },
                      written: ->(n, x) { ->(v) { v.hz.saw * v.learn(range: n == 'learn/low' ? x..1.0 : 0.3..x, default: 0.6, smooth: 0.03) } if %w[learn/low learn/high].include?(n) && x }) { |v| v.hz.saw * v.learn(range: 0.3..1.0, default: 0.6, smooth: 0.03) }
SettingStates.example('MB::Sound::Notes::Pressure', 'pressure', silent: { 'pressure/smooth' => SettingStates::STILL }) { |v| v.hz.saw * (v.pressure(smooth: 0.03) + 0.5) }
SettingStates.example('MB::Sound::Notes::PolyPressure', 'poly_pressure', silent: { 'poly_pressure/smooth' => SettingStates::STILL }) { |v| v.hz.saw * (v.poly_pressure(smooth: 0.03) + 0.5) }
SettingStates.example('MB::Sound::Notes::FadeIn', 'vibrato/fade_in', written: ->(n, x) { ->(v) { v.hz.vibrato(6, depth: 0.5, delay: x).saw } if n.end_with?('/delay') }) { |v| v.hz.vibrato(6, depth: 0.5, delay: 0.05).saw }
SettingStates.example('MB::Sound::Notes::Accent', 'accent') { |v| v.hz.saw * (v.accent(0.76) + 0.5) }
SettingStates.without('MB::Sound::Notes::StruckAccent', 'struck_accent', "what turns is the threshold of the accent it holds") { |v| v.hz.saw * (v.accent(0.76, struck: true) + 0.5) }
SettingStates.example('MB::Sound::Envelope', 'adsr', silent: SettingStates::NOTE_SWITCHES.('adsr')) { |v|
  v.hz.saw * MB::Sound.adsr(0.01, 0.05, 0.3, 0.05, trigger: v.trigger, velocity: v.velocity, sensitivity: 0.2..1, hold: 0.1)
}
SettingStates.example('MB::Sound::Notes::NoteEnvelope', 'lp4/cutoff/filter_env', silent: SettingStates::NOTE_SWITCHES.('lp4/cutoff/filter_env')) { |v| v.hz.saw.lp4(v.filter_env(0.01, 0.1, 0.2, 0.1, octaves: 3) * 200) }
SettingStates.example('MB::Sound::Synth', 'synth', silent: { 'synth/glide_mode' => 'nothing glides', 'synth/same_key' => 'no key is played while it is down' }) { |v| v.hz.saw }
SettingStates.example('MB::Sound::GraphNode::SamplerVoice', 'new', silent: { 'new/declick' => 'no note cuts another off' }) { |v|
  MB::Sound::GraphNode::SamplerVoice.new(MB::Sound.sampler(SettingStates.tone_sample), trigger: v.trigger, number: v.number)
}
SettingStates.example('MB::Sound::GraphNode::SignalDetector', 'up/detector/detect', silent: { 'up/detector/detect/hysteresis' => 'a clean wave crosses no level twice' }, leaves: { 'up/detector/detect/holdoff' => 'which crossings count goes on from the last one' }) { |v| v.hz.sine.detect(holdoff: 0.003).up.ping(700, decay: 0.03) }
SettingStates.example('MB::Sound::Drums::Repeats', 'new', silent: { 'new/repeat_tap[0]/gain' => 'the one hit in each step lands as its turn starts' }) { |v| MB::Sound::Drums::Repeats.new(v.trigger, [[0, 1], [0.03, 0.6]]).ping(300, decay: 0.05) }
SettingStates.example('MB::Sound::Drums::Flams', 'new') { |v| MB::Sound::Drums::Flams.new(v.trigger, -1.constant, spacing: 0.02).ping(300, decay: 0.05) }
SettingStates.without('MB::Sound::GraphNode::LoopPlayer', 'new', 'each setting is a rebuild') { |v| MB::Sound::GraphNode::LoopPlayer.new(SettingStates.tone_sample.with(bpm: 120)) }
SettingStates.without('MB::Sound::GraphNode::RegionPlayer', 'new', 'each setting is a rebuild') { |v| MB::Sound::GraphNode::RegionPlayer.new([[SettingStates.tone_sample, 0]]) }
SettingStates.example('MB::Sound::Bass808', 'bass808', silent: %w[tone click keytrack].to_h { |n| ["bass808/#{n}", SettingStates::STRIKE] }.merge('bass808/release' => 'too little of it is left under the voice\'s own envelope'),
                      written: ->(n, x) { ->(v) { MB::Sound::Bass808.voice(v, MB::Sound::Bass808.settings(:trap_808, **{ settle: 40, drive_track: -3, keytrack: -2 }, n.delete_prefix('bass808/').to_sym => x)) } if x && n.count('/') == 1 }) { |v| MB::Sound::Bass808.voice(v, MB::Sound::Bass808.settings(:trap_808, settle: 40, drive_track: -3, keytrack: -2)) }
SettingStates.example('MB::Sound::Boom', 'boom',
                      silent: %w[click click_tone].to_h { |n| ["boom/#{n}", SettingStates::STRIKE] },
                      leaves: %w[punch punch_time curve decay sub_decay rumble_decay].to_h { |n| ["boom/#{n}", 'a boom rings on for seconds from where the turn left it'] },
                      written: ->(n, x) { ->(v) { MB::Sound::Boom.voice(v.trigger, v.freq, MB::Sound::Boom.settings(:trailer, **{ below: 0.4 }, n.delete_prefix('boom/').to_sym => x)) } if x && n.count('/') == 1 }) { |v|
  MB::Sound::Boom.voice(v.trigger, v.freq, MB::Sound::Boom.settings(:trailer, below: 0.4))
}
SettingStates.example('MB::Sound::Drums::Kit', 'tr808', after: :track, silent: { 'tr808/accent' => SettingStates::STRIKE },
                      leaves: { 'tr808/velocity_curve' => 'inside .oversample a strike is read before the turn back' }) { |c| MB::Sound.tr808(c, map: { kick: [57, 64] }) }
# (a filter's settings are cells once the wrapper around it hosts them, the
# filters' family's: this one joins with it)
if MB::Sound::Filter::SampleWrapper.include?(MB::Sound::GraphNode::Declared)
  SettingStates.example('MB::Sound::Filter::NoiseColor', 'noise', written: ->(_, x) { ->(v) { v.hz.saw * 0.1 + MB::Sound.noise(x, seed: 3) } if x }) { |v| v.hz.saw * 0.1 + MB::Sound.noise(:pink, seed: 3) }
else
  SettingStates.without('MB::Sound::Filter::NoiseColor', 'noise', 'its wrapper hosts no settings yet') { |v| v.hz.saw * 0.1 + MB::Sound.noise(:pink, seed: 3) }
end
# (the points of a curve that is a wave, an LFO, a bend of a cable)
SettingStates.example('MB::Sound::Notes::KeyedTone', 'wavetable') { |v| v.hz.wavetable(MB::Sound::Curve[0 => 0.3, 0.3 => [0.8, :through], 0.7 => -0.6]) }
SettingStates.example('MB::Sound::GraphNode::CurveShaper', 'lp4/cutoff/lfo') { |v| v.hz.saw.lp4(MB::Sound::Curve[0 => 300.hz, 0.3 => [2200.hz, :through], 0.7 => 700.hz].lfo(7.3)) }
