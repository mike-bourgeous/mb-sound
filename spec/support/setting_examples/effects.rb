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
SettingStates.example('MB::Sound::GraphNode::DelaySettings', 'delay', leaves: { 'delay/delay' => ECHO_LEAVES }, silent: { 'delay/smooth' => 'the time rests' }) { |v| v.hz.saw.delay(0.0123, feedback: -0.4, dry: 1) { |d| d.fb { |f| f.softclip(0.2, 0.5) }; d.wet { |w| w.lp4(2000) } } }
