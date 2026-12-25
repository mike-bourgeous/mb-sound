# (examples of SettingStates; one file a family of classes)
# (an envelope's switches for notes that meet, which none here does)
SettingStates::NOTE_SWITCHES = ->(key) {
  { "#{key}/retrigger" => 'no note strikes one that rings', "#{key}/legato" => 'no two notes overlap in one voice', "#{key}/hold_last" => 'it ends at 0' }
}
SettingStates.example('MB::Sound::GraphNode::FourPole', 'lp4', silent: { 'lp4/drive_makeup' => 'the drive is 0', 'lp4/drive_mode' => 'the drive is 0: both places are the same' },
                      written: ->(n, x) { ->(v) { (v.hz.saw * x).lp4(800, resonance: 0.4) } if n == 'lp4/input/saw.level' && x }) { |v| v.hz.saw.lp4(800, resonance: 0.4) }
SettingStates.example('MB::Sound::Notes::KeyedTone', 'wavetable', silent: { 'wavetable/scan_wrap' => 'its scan stays inside the table' }) { |v| v.hz.wavetable(:basic, scan: 0.3) }
SettingStates.example('MB::Sound::GraphNode::MapNode', 'lp4', silent: { 'lp4/drive_makeup' => 'the drive is 0', 'lp4/drive_mode' => 'the drive is 0: both places are the same' }.merge(SettingStates::NOTE_SWITCHES.('lp4/cutoff/env'))) { |v| v.hz.saw.lp4(v.env(0.01, 0.1, 0.3, 0.1).around(700, 2.oct), resonance: 0.4) }
SettingStates.example('MB::Sound::GraphNode::Strip', 'mix') { |v| v.hz.saw * 0.4 + v.hz.square * 0.3 }
SettingStates.example('MB::Sound::GraphNode::FilterBank', 'filter_bank', written: ->(n, x) {
                        pair = ->(other) { n.include?('[0]') ? [x, other] : [other, x] }
                        given = { 'width' => { width: pair.(2.0) }, 'type' => { type: pair.(:bandpass), width: 2.0 } }[n[/\w+\z/]]
                        ->(v) { v.hz.saw.filter_bank([300, 800], gain: [1, 0.5], **given) } if given && x
                      }) { |v| v.hz.saw.filter_bank([300, 800], width: 2.0, gain: [1, 0.5]) }
SettingStates.example('MB::Sound::Notes::NoteEnvelope', 'env', silent: SettingStates::NOTE_SWITCHES.('env'),
                      written: ->(n, x) {
                        range = { 'env/velocity_low' => [x, 1], 'env/velocity_high' => [0.5, x] }[n]
                        ->(v) { v.hz.saw * v.env(0.01, 0.04, 0.5, 0.05, sensitivity: range[0]..range[1]) } if range && x
                      }) { |v| v.hz.saw * v.env(0.01, 0.04, 0.5, 0.05) }
SettingStates.example('MB::Sound::Envelope', 'env', silent: %w[time level curve shape].to_h { |n| ["env/segment[2]/#{n}", 'the release, never reached: it holds for a minute'] }.merge('env/hold_last' => 'it loops'),
                      leaves: %w[hold segment[0]/time segment[1]/time].to_h { |n| ["env/#{n}", 'a loop goes on from where the turn left it'] }) { |v| v.hz.saw * MB::Sound.env([[1, 0.02], [0.2, 0.06], [0, 0.1]], release_at: 2, loop: true, hold: 60) }
SettingStates.example('MB::Sound::Notes::Glide', 'glide', silent: { 'glide/legato' => 'no two notes here overlap in one voice' },
                      written: ->(n, x) { { 'glide/time' => ->(v) { v.hz.glide(x).saw }, 'glide/overshoot' => ->(v) { v.hz.glide(0.05, overshoot: x).saw }, 'glide/legato' => ->(v) { v.hz.glide(0.05, legato: x).saw } }[n] }) { |v| v.hz.glide(0.05).saw }
SettingStates.example('MB::Sound::Tone', 'wavetable', silent: { 'wavetable/scan_wrap' => 'its scan stays inside the table' }, leaves: { 'wavetable/frequency' => 'a free tone goes on from the phase the turn left it at' },
                      written: ->(n, x) { ->(v) { x.hz.wavetable(:basic, scan: 0.3) } if n == 'wavetable/frequency' && x }) { |v| 110.hz.wavetable(:basic, scan: 0.3) }
SettingStates.example('MB::Sound::GraphNode::Flanger', 'flanger', after: true, leaves: { 'flanger/rate' => 'the LFO goes on from where the turn left it' }) { |x| x.flanger(:jet, mix: 0.6, depth: 0.7) }
