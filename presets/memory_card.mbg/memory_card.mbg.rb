# mb-sound set document: a Ruby subset that MB::Sound.preset and
# MB::Sound::GraphIO.load read without running it (no eval).
graph 53,
  name: "memory_card",
  kind: :set,
  saved: "2026-12-24T08:26:18Z",
  mb_sound: "0.12.0.usegit (32e5a7d)",
  from: "bin/songs/memory_card.rb",
  description: "Set :memory_card (\"Memory Card (Sunrise Mix)\", optimistic atmospheric jungle at 165 BPM in D minor / F major): a sliced break played from chop patterns, sub, Reese, Rhodes, string pad, flute lead, ride; scenes intro..outro; its flow (play_form doc.form).  `demo :memory_card` loads it.",
  meta: { origin: "From bin/songs/memory_card.rb, the song Nev Ashdown (Skylark Junction) wrote in the persona panel experiment of 2026-10-13 (research branch research-persona-jungle)." }
knob :brk, (200.hz..16000.hz).at(16000.hz)
knob :space, (0.0..1.0).at(0.3)
asset "assets/jungle_record.flac", sha256: "37dd3d1f8581832e19736dc4904bc7d9bf45ddf91a93ab3a7c38aa3a3410ff8f"

bpm 165
key :d, :minor
master_gain 1.0
chop_full = Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(:full, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie, Tie).transpose(3).loop(align: :launch).named(:chop_full)
chop_a = Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(:k, Tie, :h, :g, :sk, Tie, Tie, Tie, :h, Tie, :kk, Tie, :s2, Tie, Tie, Tie, :k2, Tie, Tie, Tie, :s3, Tie, Tie, Tie, :h, :g, :kk, Tie, :s, Tie, [:g, 2], [:s, 3]).transpose(3).loop(align: :launch).named(:chop_a)
chop_b = Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(:k, Tie, :g, :k, :s, Tie, :g, :h, Tie, :k, :kk, Tie, :s2, Tie, :g, :h, :k2, Tie, Tie, Tie, :s, :g, :s3, Tie, Tie, Tie, :kk, Tie, Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31)[:s2].reverse, Tie, Tie, Tie, :k, Tie, :h, :g, :sk, Tie, Tie, Tie, :k, :g, :kk, Tie, :s2, Tie, Tie, :g, :k2, Tie, Tie, Tie, :s3, Tie, Tie, Tie, :h, :g, :kk, :g, [:s, 1], [:s, 2], [:s, 4], [:s, 6]).transpose(3).loop(align: :launch).named(:chop_b)
chop_build = (Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(:s, Tie, Tie, Tie, :s, Tie, Tie, Tie, :s, Tie, Tie, Tie, :s, Tie, Tie, Tie).transpose(3).vel(0.3) | Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(:s, Tie, :s, Tie, :s, Tie, :s, Tie, :s, Tie, :s, Tie, :s, Tie, :s, Tie).transpose(3).vel(0.4) | Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(:s, :s, :s, :s, :s, :s, :s, :s, :s, :s, :s, :s, :s, :s, :s, :s).transpose(3).vel(0.5) | Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop([:s, 0], [:s, 0], [:s, 1], [:s, 1], [:s, 2], [:s, 2], [:s, 2], [:s, 3], [:s, 3], [:s, 4], [:s, 4], [:s, 4], [:s, 5], [:s, 5], [:s, 6], [:s, 6]).transpose(3).vel(0.7)).loop(align: :launch).named(:chop_build)
chop_none = Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).chop(Rest).transpose(3).loop(align: :launch).named(:chop_none)
pad = (seq(C4, C4, C4, C4, C4, C4, As3, As3, key: :d).n1 & seq(E4, E4, D4, D4, E4, E4, D4, D4, key: :d).n1 & seq(F4, F4, F4, F4, G4, G4, F4, F4, key: :d).n1 & seq(A4, A4, A4, A4, A4, A4, G4, G4, key: :d).n1).legato(0.98).loop(align: :launch).named(:pad)
clip = seq(C3, key: :d).n8 & seq(E3, key: :d).n8 & seq(F3, key: :d).n8 & seq(A3, key: :d).n8
clip2 = seq(Rest).n8
clip3 = seq(C3, key: :d).n8 & seq(D3, key: :d).n8 & seq(F3, key: :d).n8 & seq(A3, key: :d).n8
clip4 = seq(Rest).n8
clip5 = seq(C3, key: :d).n8 & seq(E3, key: :d).n8 & seq(G3, key: :d).n8 & seq(A3, key: :d).n8
clip6 = seq(Rest).n8
clip7 = seq(As2, key: :d).n8 & seq(D3, key: :d).n8 & seq(F3, key: :d).n8 & seq(G3, key: :d).n8
clip8 = seq(Rest).n8
keys = (clip2 * 3 | clip | clip2 * 2 | seq(C3, key: :d).n4 & seq(E3, key: :d).n4 & seq(F3, key: :d).n4 & seq(A3, key: :d).n4 | clip2 * 3 | clip.legato(0.9) | clip2 * 4 | (clip4 * 3 | clip3 | clip4 * 2 | seq(C3, key: :d).n4 & seq(D3, key: :d).n4 & seq(F3, key: :d).n4 & seq(A3, key: :d).n4 | clip4 * 3 | clip3.legato(0.9) | clip4 * 4) | (clip6 * 3 | clip5 | clip6 * 2 | seq(C3, key: :d).n4 & seq(E3, key: :d).n4 & seq(G3, key: :d).n4 & seq(A3, key: :d).n4 | clip6 * 3 | clip5.legato(0.9) | clip6 * 4) | (clip8 * 3 | clip7 | clip8 * 2 | seq(As2, key: :d).n4 & seq(D3, key: :d).n4 & seq(F3, key: :d).n4 & seq(G3, key: :d).n4 | clip8 * 3 | clip7.legato(0.9) | clip8 * 4)).loop(align: :launch).named(:keys)
sub = seq(D2.n2.d, D2.n8, C2.n8, D2.n1, As1.n2.d, As1.n8, C2.n8, As1.n2, F1.n2, A1.n2.d, A1.n8, C2.n8, A1.n2, G1.n4, A1.n4, C2.n2.d, C2.n8, D2.n8, C2.n2, E2.n4, G1.n4, key: :d).loop(align: :launch).named(:sub)
roots = seq(D2, D2, As1, As1, A1, A1, C2, C2, key: :d).n1.loop(align: :launch).named(:roots)
lead = seq(A4.n4.d, G4.n8, F4.n4, D4.n4, E4.n2.d, Rest.n4, F4.n4.d, E4.n8, D4.n4, C4.n4, D4.n1, A4.n4.d, C5.n8, A4.n4, G4.n4, F4.n2, E4.n4, D4.n4, E4.n4.d, F4.n8, G4.n4, A4.n4, A4.n1, key: :d).loop(align: :launch).named(:lead)
bar = seq(Rest).n1.loop(align: :launch).named(:bar)
kit = grid(16, ride: "6.4.6.4.6.4.6.4.", maracas: "................", crash: "................")
perc_ride = Sequence::Kit.new({ ride: kit[:ride], maracas: kit[:maracas], crash: kit[:crash].every(16) }).loop(align: :launch).named(:perc_ride)
kit = grid(16, ride: "6.4.6.4.6.4.6.4.", maracas: "3537353735373537", crash: "................")
perc_full = Sequence::Kit.new({ ride: kit[:ride], maracas: kit[:maracas], crash: kit[:crash].every(16) }).loop(align: :launch).named(:perc_full)
kit = grid(16, ride: "6.4.6.4.6.4.6.4.", maracas: "3537353735373537", crash: "X...............")
perc_drop = Sequence::Kit.new({ ride: kit[:ride], maracas: kit[:maracas], crash: kit[:crash].every(16) }).loop(align: :launch).named(:perc_drop)
master { |mix|
  glued = mix.compress(threshold: -14.db, ratio: 2, knee: 8, attack: 0.02, release: 0.15)
  (glued * 5.0.db).limit(ceiling: -1.0.db, release: 0.1)
}
track(:breaks, level: 1.6) { |clip|
  Sample["assets/jungle_record.flac"].slices(at: [0.n16, 1.n16, 2.n16, 3.n16, 4.n16, 5.n16, 6.n16, 7.n16, 8.n16, 9.n16, 10.n16, 11.n16, 12.n16, 13.n16, 14.n16, 15.n16, 16.n16, 17.n16, 18.n16, 19.n16, 20.n16, 21.n16, 22.n16, 23.n16, 24.n16, 25.n16, 26.n16, 27.n16, 28.n16, 29.n16, 30.n16, 31.n16]).name(k: 0..1, h: 2..3, s: 4..5, sk: 4..7, g: 7..7, kk: 10..11, s2: 12..15, k2: 16..19, s3: 20..23, full: 0..31).keymap(from: 36).sampler(clip, seed: drawn_seed(900450186894289455)) { |v, s|
    s * v.env(0.0005, 0.01, 1, 0.006, gm: false) * (v.velocity * 1.3333333333333333)
  }.filter(:lowpass, cutoff: 13000, quality: 0.6).decimate(30000, mix: 0.25).filter(:lowpass, cutoff: brk, quality: 0.9).softclip(0.6, 0.98)
}
track(:perc) { |kit|
  tr808(kit, cymbal: { decay: 0.9, tone: 0.7, level: 0.4 }, maracas: { decay: 0.05, level: 0.3 }, rimshot: { level: 0.2 }, accent: 6.db, seed: drawn_seed(3969543146641149120)).filter(:highpass, cutoff: 300, quality: 0.7)
}
track(:sub, level: 0.3) { |clip|
  synth(clip, voices: 1) { |v|
    p = v.hz.glide(0.05, legato: true)
    (p.sine.free(true) + p.transpose(12).sine.free(true) * 0.15) * v.env(0.006, 0.2, 0.85, 0.12, gm: false).legato(:touching)
  }
}
track(:reese, level: 0.32) { |clip|
  synth(clip, voices: 1, seed: drawn_seed(827948490035658087)) { |v|
    p = v.hz.glide(0.06, legato: true)
    saws = p.unison(2, detune: 16.cents, phase: 0.0) { |c, _i|
      c.saw.free(true)
    }
    breath = 1.bar.hz.transpose(-12).lfo.at(260..700)
    body = saws.lp4(breath, resonance: 0.2)
    (body * 0.9 + p.sine.free(true) * 0.6) * v.env(0.02, 0.3, 0.9, 0.15, gm: false).legato(:touching)
  }.softclip(0.5, 0.95)
}
track(:keys, level: 0.853574116818683) { |clip|
  ((synth(clip, voices: 8, retrigger: :string) { |v|
    f = v.hz
    sig = v.velocity
    vel2 = sig * sig
    index = v.env(0, 1.2, 0.1, 0.4, gm: false).no_velocity * (vel2 * 0.3 + 0.03)
    body = f.sine.free(true).pm(f.sine.free(true) * index)
    bell = f.sine.free(true).pm(f.transpose(45.68825906469125).sine.free(true) * v.env(0, 0.12, 0, 0.05, gm: false).no_velocity * (sig * 0.25))
    bar2 = f.transpose(12).sine.free(true) * v.env(0.001, 1.4, 0, 0.3, gm: false).no_velocity * 0.12
    x = (body + bell * 0.3 + bar2) * v.amp_env(0.001, 4.5, 0, 0.35, curve: [12, 40, 40])
    x * (x * (sig * 0.5 * 0.5) + 1)
  }.filter(:highpass, cutoff: 30, quality: 0.7) * 0.18).softclip(0.8, 0.95) * 1.8).pan(4.6.hz.lfo.at(0.22)).reverb(:hall, mix: 0.22, level: -18.6068.db)
}
track(:pad, level: 0.085) { |clip|
  synth(clip, voices: 4, seed: drawn_seed(2691271404617651954)) { |v|
    saws = v.hz.unison(5, detune: 22.cents) { |c, _i|
      c.saw
    }
    saws.filter(:lowpass, cutoff: 2400, quality: 0.6) * v.env(1.2, 1.0, 0.8, 1.8, gm: false)
  }.filter(:highpass, cutoff: 180, quality: 0.7).chorus(:juno12).reverb(:hall, mix: 0.35, level: -18.6068.db)
}
track(:lead, level: 0.17) { |clip|
  synth(clip, voices: 1, seed: drawn_seed(3460373255228701271)) { |v|
    p = v.hz.glide(0.04, legato: true).vibrato(5.2, depth: 15.cents, delay: 0.25)
    air = noise.filter(:bandpass, cutoff: 2600, quality: 1.2) * 0.05
    (p.triangle.free(true) * 0.6 + p.sine.free(true) * 0.5 + air) * v.env(0.04, 0.3, 0.8, 0.25, gm: false)
  }.delay(1.n8.dotted, feedback: 0.35, wet: space, dry: 1).reverb(:hall, mix: 0.25, level: -18.6068.db)
}
track(:riser, fade: 1/8r) { |_clip|
  noise(seed: drawn_seed(2615250280207662552)).filter(:bandpass, cutoff: tween([400, 8000], 4.bars, log: true, loop: false), quality: 2.0) * tween([0.02, 0.12], 4.bars, loop: false)
}
scene :intro, pad: pad, perc: perc_ride, breaks: chop_none, brk: 16000
scene :lift, pad: pad, perc: perc_ride, breaks: chop_full, brk: [3500, { from: 350, over: 8, curve: :smooth }]
scene :roll, pad: pad, perc: perc_drop, breaks: chop_full, sub: roots, keys: keys, brk: 16000
scene :drop, pad: pad, perc: perc_drop, breaks: chop_a, sub: sub, keys: keys
scene :breakdown, pad: pad, perc: perc_ride, breaks: chop_none, keys: keys, lead: lead
scene :build, breaks: chop_build, riser: bar, others: :keep
scene :drop2, pad: pad, perc: perc_drop, breaks: chop_b, sub: sub, reese: sub, keys: keys, lead: lead, brk: 16000
scene :outro, pad: pad, perc: perc_full, breaks: chop_full, sub: roots, keys: keys
scene :outro2, perc: perc_ride, breaks: chop_full, brk: [2500, { over: 8, curve: :smooth }]
flow do
  intro 8
  lift 8
  roll 16
  drop 16
  breakdown 16, fill: [:build, 4]
  drop2 16
  outro 8
  outro2 8
end
