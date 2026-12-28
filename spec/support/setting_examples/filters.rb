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
SettingStates.example('MB::Sound::GraphNode::Shaper', 'softclip', written: ->(n, x) { ->(v) { (v.hz.saw * 1.3).public_send(x ? :softclip : :asoftclip, 0.4, 0.83) } if n.end_with?('antialias') }) { |v| (v.hz.saw * 1.3).softclip(0.4, 0.83) }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'asoftclip') { |v| (v.hz.saw * 1.3).asoftclip }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'clip', written: ->(n, x) { ->(v) { v.hz.saw.public_send(x ? :clip : :aclip, -0.3, 0.45) } if n.end_with?('antialias') }) { |v| v.hz.saw.clip(-0.3, 0.45) }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'quantize', written: ->(n, x) { ->(v) { v.hz.saw.public_send(x ? :quantize : :aquantize, 0.13) } if n.end_with?('antialias') }) { |v| v.hz.saw.quantize(0.13) }
SettingStates.example('MB::Sound::GraphNode::Shaper', 'quantize', written: ->(n, x) { ->(v) { v.hz.saw.public_send(x ? :quantize : :aquantize, 0.13, dither: 0.6, seed: 5) } if n.end_with?('antialias') }) { |v| v.hz.saw.quantize(0.13, dither: 0.6, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Decimator', 'decimate', leaves: %w[rate jitter].to_h { |n| ["decimate/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.decimate(6100.7, jitter: 0.2, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Decimator', 'decimate', leaves: %w[rate jitter].to_h { |n| ["decimate/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.decimate(6100, mix: 0.7, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Crusher', 'crush', leaves: %w[rate jitter].to_h { |n| ["crush/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.crush(bits: 4.3, rate: 6100.7, mix: 0.7, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Crusher', 'crush') { |v| v.hz.saw.crush(bits: 5, rate: nil) }
SettingStates.example('MB::Sound::GraphNode::Crusher', 'crush', leaves: %w[rate jitter].to_h { |n| ["crush/#{n}", 'its holds go on from where the turn left them'] }) { |v| v.hz.saw.crush(bits: 4.3, rate: 6100.7, mix: 0.7, dither: 0.6, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Crusher', 'crush') { |v| v.hz.saw.crush(bits: 5, rate: nil, dither: 0.6, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::Resonator', 'ping') { |v| v.trigger.ping(330.7, decay: 0.13, phase: 0.1) + v.hz.sine * 0.1 }
SettingStates.example('MB::Sound::GraphNode::Inertia', 'inertia') { |v| v.hz.saw.inertia(0.023) }
SettingStates.example('MB::Sound::GraphNode::Derivative', 'derivative') { |v| v.hz.sine.derivative(per: :sample) * 20 }
SettingStates.example('MB::Sound::GraphNode::Integral', 'integral') { |v| v.hz.square.integral(leak: 0.013, range: -0.0006..0.0005) * 500 }
SettingStates.example('MB::Sound::GraphNode::Within', 'within', leaves: %w[low high].to_h { |n| ["within/#{n}", 'the oscillator goes on from where the turn left it'] }) { |v| v.hz.freq.within(MB::Sound::E2..MB::Sound::E3).tone.saw }
SettingStates.example('MB::Sound::GraphNode::SampleHold', 'lp4/cutoff/sample_hold') { |v| v.hz.saw.lp4(40.hz.square.sample_hold(range: 200..3000, seed: 3)) }
SettingStates.example('MB::Sound::GraphNode::Quantize', 'aquantize') { |v| v.hz.saw.aquantize(0.13) }
SettingStates.example('MB::Sound::GraphNode::Quantize', 'aquantize') { |v| v.hz.saw.aquantize(0.13, dither: 0.6, seed: 5) }
SettingStates.example('MB::Sound::GraphNode::ModalResonator', 'resonate', written: ->(n, x) { ->(v) { v.trigger.resonate(:bowl, x, decay: 0.3) } if n == 'resonate/freq' && x }) { |v| v.trigger.resonate(:bowl, 330.7, decay: 0.3) }
SettingStates.example('MB::Sound::GraphNode::ModalResonator', 'resonate', after: true) { |x| (x * 0.02).resonate(:gong, 131.3, decay: 0.3, spread: 0.7, glide_time: 0.1) }
SettingStates.example('MB::Sound::GraphNode::ModalResonator', 'resonate') { |v| v.trigger.resonate(v.freq, :membrane, glide: 7, glide_time: 0.12) }
SettingStates.example('MB::Sound::GraphNode::ChannelMixer::Pan', 'pan', after: true) { |x| x.pan(0.31) }
SettingStates.example('MB::Sound::GraphNode::ChannelMixer::Balance', 'balance', after: true) { |x| MB::Sound.stereo(x, x.lp4(700)).balance(0.31) }
SettingStates.example('MB::Sound::GraphNode::ChannelMixer::Width', 'width', after: true) { |x| MB::Sound.stereo(x, x.lp4(700)).width(0.61) }
SettingStates.example('MB::Sound::GraphNode::ChannelMixer::Position', 'position', after: true) { |x| x.place(x: -0.3, y: 0.41) }
SettingStates.example('MB::Sound::GraphNode::ChannelMixer::Matrix', 'matrix', after: true) { |x| MB::Sound.stereo(x, x.lp4(700)).matrix([[0.7, 0.31], [-1, 1]]).mono }
# (each of the five drive modes turned away from or to: output to input here,
# feedback to input, input to stages, bias to input)
SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4') { |v| v.hz.saw.lp4(800, quality: 4, drive: 2.3) }
SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4', silent: { 'lp4/drive_makeup' => 'saturated feedback needs no makeup' }) { |v| v.hz.saw.lp4(800, resonance: 0.71, drive: 2.3, drive_mode: :feedback, clip: :hard) }
SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4') { |v| v.hz.saw.lp4(800, resonance: 0.4, drive: 2.3, drive_mode: :input) }
SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4') { |v| v.hz.saw.lp4(800, resonance: 0.4, drive: 2.3, drive_mode: :bias) }
SettingStates.example('MB::Sound::GraphNode::FourPole', 'diode') { |v| v.hz.saw.diode(800, resonance: 0.71, drive: 12) }
SettingStates.example('MB::Sound::GraphNode::FourPole', 'filter', silent: { 'filter/drive_makeup' => 'the drive is 0', 'filter/drive_mode' => 'the drive is 0: both places are the same' }) { |v| v.hz.saw.filter(:lp2, cutoff: 800, resonance: 0.7) }
SettingStates.example('MB::Sound::GraphNode::FilterBank', 'filter_bank', after: true) { |x| x.filter_bank([310, 870], width: 1.3, gain: [1, 0.6], pan: [-0.4, 0.55], normalize: true) }
SettingStates.example('MB::Sound::GraphNode::FilterBank', 'bandpass_series') { |v| v.hz.saw.bandpass_series(331, count: 3, ratio: 1.5, width: 3) }
SettingStates.example('MB::Sound::GraphNode::FilterBank', 'peq', written: ->(n, x) { ->(v) { v.hz.saw.peq(400 => n.end_with?('gain') ? x : [9.db, x], 1300 => [-9.db, 0.5]) } if n.match?(/\[0\]\/(gain|width)/) && x }) { |v| v.hz.saw.peq(400 => 9.db, 1300 => [-9.db, 0.5]) }
SettingStates.example('MB::Sound::GraphNode::Formant', 'formant') { |v| v.hz.saw.formant(:a, :i, morph: 0.31, shift: 1.3) }
SettingStates.example('MB::Sound::GraphNode::CurveShaper', 'ease') { |v| v.hz.saw.ease(:sine, in: -0.9..0.8, out: -0.6..0.7) }
SettingStates.example('MB::Sound::GraphNode::CurveShaper', 'ease') { |v| v.hz.saw.ease(MB::Sound::Curve[-0.9 => -0.4, -0.2 => 0.5, 0.8 => [0.1, 0.3]]) }
SettingStates.example('MB::Sound::GraphNode::CurveShaper', 'aease') { |v| v.hz.saw.aease(:back, in: -0.8..0.7, overshoot: 0.3, edges: :mirror) }
SettingStates.example('MB::Sound::GraphNode::DbShaper', 'shape_db') { |v| v.hz.saw.shape_db(-30.db => -24.db, -20.db => -9.db, -12.db => -14.db, mix: 0.7) }
SettingStates.example('MB::Sound::GraphNode::Chebyshev', 'chebyshev', leaves: [*(2..14).step(2).map { |n| "h#{n}" }, "drive"].to_h { |n| ["chebyshev/#{n}", 'the filter that takes out DC settles from where the turn left it'] }) { |v| v.hz.sine.chebyshev(1, 0.3, 0.21, drive: 0.9) }
SettingStates.example('MB::Sound::GraphNode::BlendMethods', 'blend', silent: { 'blend/lp4/drive_makeup' => 'the drive is 0', 'blend/lp4/drive_mode' => 'the drive is 0: both places are the same' },
                      leaves: { 'blend/saw/phase' => 'a voice falls asleep with its last note in the filter, whose phase the turn moved: a block of the next' }) { |v| v.hz.saw.blend(0.31, curve: :power) { |s| s.lp4(700, resonance: 0.4) } }
WAVESETS_LEAVE = %w[omit_chance reverse_chance repeat multiply quirk band_low envelope_units substitute envelope].to_h { |n| ["wavesets/#{n}", 'what it wrote ahead of the turn back plays out'] }.freeze
SettingStates.example('MB::Sound::GraphNode::Wavesets', 'wavesets', after: true, leaves: WAVESETS_LEAVE) { |x| x.wavesets(repeat: 2, omit_chance: 0.2, reverse_chance: 0.1, seed: 4) }
SettingStates.example('MB::Sound::GraphNode::Wavesets', 'wavesets', after: true, silent: { 'wavesets/band_high' => 'both notes are below it' }, leaves: WAVESETS_LEAVE) { |x| x.wavesets(substitute: :sine, envelope: :rise, band: 150..500, quirk: 0.7, seed: 4) }
SettingStates.example('MB::Sound::GraphNode::TornWoofer', 'torn_woofer', after: true, fixed_rate: "a SpeakerCone's rate can't change, knobs or not", silent: %w[pops stop].to_h { |n| ["torn_woofer/#{n}", 'no swing here goes that far'] }, leaves: { 'torn_woofer/drive' => 'the cone swings on from where the turn left it' }) { |x| (x * 5).torn_woofer(:torn_cone, seed: 3, damage: 0.83, screech: 0.4, cap: 0.3, port: 0.3, rub: 0.31, misalign: 0.9, xmax: 0.5, drive: 2.23, box: 220) }
