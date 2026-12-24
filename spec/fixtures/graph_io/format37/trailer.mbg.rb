# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 37, name: "m5", kind: :set, saved: "2026-12-22T03:48:42Z", mb_sound: "0.12.0.usegit (dd1b609)"
knob :"x/drop", (0.0..5.0).at(2.0), description: "Octaves the body falls onto the note"
knob :"x/sweep", (0.005..8.0).at(0.4), curve: :exp, unit: "s", description: "Seconds the pitch fall takes (to -60 dB of the drop along sweep_curve)"
knob :"x/sweep_curve", (0.0..90.0).at(30.0), description: "Shape of the pitch fall in dB (0 falls evenly in octaves, 60 dives fast and settles)"
knob :"x/shape", (0.0..1.0).at(0.2), description: "Body wave: 0 sine, 1 triangle"
knob :"x/punch", (0.0..1.0).at(0.35), description: "How far the level falls from the strike to the body (0 none)"
knob :"x/punch_time", (0.005..1.0).at(0.1), curve: :exp, unit: "s", description: "Seconds the strike takes to fall to the body"
knob :"x/decay", (0.05..20.0).at(6.0), curve: :exp, unit: "s", description: "Seconds the body takes to fall silent after the strike"
knob :"x/curve", (0.0..90.0).at(6.0), description: "Shape of the body decay in dB (0 linear, 60 exponential)"
knob :"x/sub", (0.0..1.0).at(0.5), description: "Level of a sine sub on the note (held while the body falls)"
knob :"x/sub_decay", (0.05..20.0).at(7.0), curve: :exp, unit: "s", description: "Seconds the sub takes to fall silent"
knob :"x/click", (0.0..4.0).at(0.6), description: "Height of the click on the strike (a lowpassed impulse after the drive; 1 peaks about as high as a full-velocity body)"
knob :"x/click_tone", (200.0..16000.0).at(1500.0), curve: :exp, unit: "Hz", description: "Lowpass cutoff of the click in Hz (lower: a softer, wider thump)"
knob :"x/noise", (0.0..1.0).at(0.15), description: "Level of a noise burst on the strike (air, hiss, debris)"
knob :"x/noise_tone", (100.0..18000.0).at(3000.0), curve: :exp, unit: "Hz", description: "Lowpass cutoff of the noise burst in Hz"
knob :"x/noise_decay", (0.002..10.0).at(1.5), curve: :exp, unit: "s", description: "Seconds the noise burst takes to fall 60 dB"
knob :"x/rumble", (0.0..1.0).at(0.5), description: "Level of a low noise tail under the boom"
knob :"x/rumble_tone", (40.0..4000.0).at(600.0), curve: :exp, unit: "Hz", description: "Lowpass cutoff of the rumble in Hz"
knob :"x/rumble_decay", (0.05..20.0).at(5.0), curve: :exp, unit: "s", description: "Seconds the rumble takes to fall silent (along the body's curve)"
knob :"x/rumble_fall", (0.0..6.0).at(2.0), description: "Octaves the rumble's lowpass falls over its decay (along the body's curve), so it darkens as it fades (0 none)"
knob :"x/drive", (0.0..1.0).at(0.35), description: "Soft clipping of the body and noise burst (0 clean, 1 up to +18 dB into the clipper)"
knob :"x/vel_depth", (0.0..1.0).at(0.5), description: "How much velocity scales the drop (0 none, 1 all)"
knob :"x/vel_bright", (0.0..1.0).at(0.5), description: "How much velocity scales the click, noise burst, and drive (0 none, 1 all)"
knob :"x/below", (0.0..4.0).at(0.0), description: "Octaves under the note the fall lands (0 on the note; with floor, a drop that fades out instead of holding a tone)"
knob :"x/tail", (0.0..2.0).at(0.768), description: "Reverb tail level (wet gain; the dry boom stays at 1; 0 for none)"
knob :"x/width", (0.0..1.0).at(0.9), description: "Stereo width of the tail (0 mono, 1 the reverb as it is)"
knob :"x/env[1]/t2_level/punch.level", (-2.0..2.0).at(-0.5), written: -1.0

bpm 120
key :c, :major
riff = seq(A3, C4, E4, key: :c).n8.loop.named(:riff)
track :x, riff, L.inst.trailer.with("env[1]": { t2_level: { "punch.level": -1.0 } })
playing :x
