# The modeled acoustic drums (Drums::Modeled, L.kit.modeled): two snares, a
# pair of hats, and a crash made of measured modes and shaped noise.
RSpec.describe(MB::Sound::Drums::Modeled, :aggregate_failures) do
  let(:entry) { MB::Sound::L.kit.modeled }
  let(:design) { described_class.modeled }

  # The samples of +node+ for +seconds+, in +buffer+-frame buffers.
  def collect(node, seconds: 0.5, buffer: 800)
    out = []
    total = 0
    while total < seconds * 48000 && (buf = node.sample(buffer))
      out << buf.dup
      total += buf.length
    end
    Numo::DFloat.cast(Numo::SFloat.hstack(out))[0...(seconds * 48000).round]
  end

  # One hit of +voice+ at full level (or +velocity+), +seconds+ long.
  def hit(voice, seconds: 0.5, seed: 1, velocity: 1.0, buffer: 800, **settings)
    note = design.voices.fetch(voice).gm.first
    clip = MB::Sound.events([0r, 1 / 16r, note, velocity], length: 4r, performed: true)
    collect(entry.(clip, seed: seed, voice => settings), seconds: seconds, buffer: buffer)
  end

  # Power (dB) of +x+ from +from+ to +to+ ms, or of its +range+ (Hz).
  def level(x, from, to, range = nil)
    seg = x[(from * 48).round...(to * 48).round]
    return 10 * Math.log10((seg**2).mean + 1e-20) unless range
    window = 0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(seg.length).seq * (2 * Math::PI / seg.length))
    m = Numo::Pocketfft.rfft(seg * window).abs**2
    hz = Numo::DFloat.new(m.length).seq * (48000.0 / seg.length)
    10 * Math.log10(m[(hz >= range.begin) & (hz < range.end)].sum / seg.length**2 + 1e-20)
  end

  # The strongest frequency (Hz) of +x+ in +range+, from +from+ to +to+ ms.
  def peak_hz(x, from, to, range)
    seg = Numo::DFloat.zeros(96000)
    len = ((to - from) * 48).round
    seg[0...len] = x[(from * 48).round...((from * 48).round + len)]
    m = Numo::Pocketfft.rfft(seg).abs
    a, b = (range.begin * 2).round, (range.end * 2).round
    (m[a..b].max_index + a) / 2.0
  end

  it 'is a kit entry whose drums all play, ranged, pinned, and found' do
    expect(entry).to be_a(MB::Sound::Library::Entry)
    expect(entry.kind).to eq(:kit)
    expect(entry.family).to eq(:machine)
    expect(entry.head_path).to eq('L.kit.modeled')
    expect(entry.location).to match(%r{\Alib/mb/sound/drums/modeled\.rb:\d+\z})
    entry.params.each_value { |prm| expect(prm.range).to cover(prm.default), prm.name.inspect }

    text = MB::Sound::Library::Pins.fingerprint_text(entry)
    expect(text).to include('POWER_MODES', 'def steel_snare', '177.07', 'CRASH_SHIMMER', '51.328155') # (and the kick's)
    expect(text).not_to include('clicky hat') # (nor the settings' descriptions)
    expect(MB::Sound::Library.index.find('crash breakbeat').hits.map(&:entry)).to include(entry)

    design.names.each { |v| expect(hit(v, seconds: 0.1).abs.max).to be_between(0.05, 2.0), v.inspect }
  end

  it 'routes GM and grid rows: the second snare, the pedal, and every hat' do
    { snare: 38, electric_snare: 40, hat: 42, pedal_hat: 44, open_hat: 46, half_open_hat: 100, crash2: 57, high_tom: 50, ride_bell: 53 }.each do |row, note|
      expect(design.voice_name(row)).to eq(design.voice_name(note)), row.inspect
    end
    expect(design.voice_name(40)).to eq(:steel_snare)
    expect(design.voice_name(44)).to eq(:pedal_hat)
    expect(design.voice_name(100)).to eq(:half_open_hat)
    # (every GM note the 909 answers, this kit answers)
    MB::Sound::Drums::TR909::GM_MAP.each_value { |notes| notes.each { |n| expect(design.voice_name(n)).not_to be_nil, n.to_s } }
    expect(entry.(MB::Sound.grid(16, snare: 'x...', electric_snare: '..x.')).voices.keys).to eq(%i[snare steel_snare])
  end

  # The maintainer on the hats: "It would be nice to have knobs to go back
  # to round 4 [a click over a thin body], or go further in this round 5
  # direction [a soft chick with a body behind it]".
  it 'takes the hats from a click to a body with full, about as loud all the way' do
    %i[closed_hat open_hat].each do |voice|
      sweep = [-1.0, -0.5, 0.0, 0.5, 1.0].map do |full|
        xs = (1..3).map { |s| hit(voice, seed: s, full: full, seconds: 0.12) }
        mean = ->(a, b) { 10 * Math.log10(xs.sum { |x| 10**(level(x, a, b) / 10) } / xs.length) }
        { click: mean.(0, 1) - mean.(5, 20), held: mean.(80, 110) - mean.(5, 20), loud: mean.(0, 100) }
      end
      clicks = sweep.map { |s| s[:click] }
      expect(clicks).to eq(clicks.sort.reverse), "#{voice} #{clicks.inspect}"
      expect(clicks.first).to be > 2
      expect(clicks[2]).to be_between(-9, -2) # (the acoustic kits' closed hats: -4 to -8)
      expect(clicks.last).to be < -8
      expect(sweep.last[:held] - sweep.first[:held]).to be > 3, voice.inspect
      expect(sweep.map { |s| s[:loud] }.minmax.reduce(:-).abs).to be < 4, voice.inspect
    end
  end

  # The maintainer on that knob: "What happens past -1 and 1?"  (By 4 the
  # swell peaks a quarter of a second after the hit, so it stops at 3.)
  it 'goes on past both ends of full: a shorter tick under -1, a later swell over 1' do
    late, held, loud = [-2.0, -1.0, 1.0, 2.0, 3.0].map { |full|
      xs = (1..3).map { |s| hit(:closed_hat, seed: s, full: full, seconds: 0.36) }
      frames = Array.new(70) { |i| xs.sum { |x| 10**(level(x, i * 5, i * 5 + 10) / 10) } / xs.length }
      top = frames.max
      [frames.index(top) * 5, frames.rindex { |f| f > top / 100 } * 5, 10 * Math.log10(frames.first(20).sum)]
    }.transpose
    expect(late).to eq(late.sort)
    expect(late[2]).to be <= 15
    expect(late.last).to be_between(60, 130)
    expect(held).to eq(held.sort)
    expect(held[0]).to be < held[1] * 0.7
    expect(loud.minmax.reduce(:-).abs).to be < 7
    expect(hit(:closed_hat, seconds: 0.1, full: -3)).to eq(hit(:closed_hat, seconds: 0.1, full: -2.0))
    expect(hit(:open_hat, seconds: 0.1, full: 4)).to eq(hit(:open_hat, seconds: 0.1, full: 3.0))
  end

  # The maintainer on the deep snare: "There is a ringing (definitely above
  # 500, I'd guess 800 or 1500 ...)".  Its 1859 Hz mode rang for 3 s, the
  # recording's for 0.7, so it stood alone in the tail.
  it 'lets no tone of the deep snare ring on after the recording\'s' do
    x = hit(:snare, seconds: 0.8, wires: 0, shell: 0, tick: 0)
    [700..1000, 1000..1300, 1300..1700, 1700..2100, 2100..4000].each do |range|
      expect(level(x, 500, 700, range) - level(x, 100, 300, range)).to be < -25, range.to_s
    end
  end

  # The maintainer: "the default modeled kit should let the bass through on
  # the kick unlike the DnB kicks that need to make room for the bass".
  it 'has a kick with its low end: the most under 60 Hz, and short enough for a break' do
    x = hit(:kick, seconds: 0.5)
    expect(level(x, 0, 150, 30..60)).to be > level(x, 0, 150, 60..130)
    expect(level(x, 0, 150, 60..130)).to be > level(x, 0, 150, 130..2000)
    expect(level(x, 250, 350) - level(x, 0, 100)).to be < -18
    # (over the snare, as in the maintainer's reference kit)
    expect(level(x, 0, 100) - level(hit(:snare), 0, 100)).to be_between(2, 6)
  end

  # The maintainer picked this crash over one of 600 modes ("600 tones
  # basically turn into noise"), and asked for its beating pairs one at a
  # time: "isolate the tone pairs that were beating ... to figure out the
  # actual frequency I'm hearing as out of place".  Then he marked it good
  # without two of the pairs, and without all eight, and chose all eight.
  it 'rings the crash without the eight pairs that beat, the other doubled modes as pairs' do
    rows = described_class::CRASH_ROWS
    pair = rows.find { |hz, *| hz == 1711.2 }
    only = ->(metal) {
      clip = MB::Sound.events([0r, 1 / 16r, 49, 1.0], length: 8r, performed: true)
      kit = MB::Sound.kit(clip, seed: 2) { # (a strike whose noise rings both pairs well)
        voice(:crash, **MB::Sound::Drums::Modeled.params(:crash), gm: [49]) { |h|
          MB::Sound::Drums::Modeled.crash(h, MB::Sound::Drums::Modeled.settings(h, :crash), metal: metal)
        }
      }
      collect(kit, seconds: 2.5)
    }
    line = ->(x) { level(x, 300, 1300, 1706..1717) }
    all, without = only.(rows), only.(rows - [pair])
    expect(line.(all) - line.(without)).to be > 8
    alone = all - without
    # (its two tones are 1.1 Hz apart: they cancel once in 0.91 s)
    expect(peak_hz(alone, 300, 1300, 1000..3000)).to be_within(1.5).of(1711.7)
    dips = Array.new(40) { |i| level(alone, 300 + i * 40, 340 + i * 40) + i * 0.04 * 60 / (pair[2] * 2.4) }
    expect(dips.max - dips.min).to be > 6
    expect(level(only.([]), 0, 100)).to be > -40 # (the noise alone)

    out = described_class::CRASH_PAIRS
    expect(out.length).to eq(8)
    expect(out).to include(1574.3, 1711.2) # (the two he heard as out of place)
    expect(described_class::CRASH_PAIRS.map { |hz| rows.assoc(hz)&.at(3) }).to all(be >= 1) # (each a doubled row)
    expect(described_class::CRASH_METAL).to eq(rows.reject { |hz, *| out.include?(hz) })
    clip = MB::Sound.events([0r, 1 / 16r, 49, 1.0], length: 8r, performed: true)
    kit = collect(MB::Sound.kit(clip, seed: 2) { borrow :modeled, :crash, crash: { level: 1.0 } }, seconds: 2.5)
    expect((kit - only.(described_class::CRASH_METAL)).abs.max).to eq(0)
    # (gone from the kit's crash, a mode between them still there, and the
    # rest at its pitch: nearly as loud over 2 kHz)
    [1570..1582, 1706..1717, 2013..2021, 2554..2562].each { |range|
      down = level(kit, 1200, 2400, range) - level(all, 1200, 2400, range)
      expect(down).to be < -8, "#{range} #{down}"
    }
    expect(level(kit, 300, 1300, 2410..2421) - level(all, 300, 1300, 2410..2421)).to be_within(1).of(0)
    expect(level(kit, 0, 300, 2000..16_000) - level(all, 0, 300, 2000..16_000)).to be_between(-0.8, 0)
  end

  # The maintainer on the steel snare: "Knobs for the tuning and noise".
  it 'has a tuning and a noise knob for the snares, alone or on a track' do
    %i[snare steel_snare].each do |voice|
      full, half, none = [1, 0.5, 0].map { |wash| hit(voice, seconds: 0.4, wash: wash) }
      wires = [full, half].map { |x| level(x, 40, 200, 3000..12_000) }
      expect(wires[0] - wires[1]).to be_within(1.5).of(6), voice.inspect
      expect(none).to eq(hit(voice, seconds: 0.4, **(voice == :snare ? { wires: 0, shell: 0 } : { wires: 0, snap: 0, shell: 0 }))), voice.inspect
      expect(entry.params.keys).to include(:"#{voice}/tune", :"#{voice}/wash")
    end
  end

  it 'tunes the steel snare to its first design, and the deep snare to its recording' do
    heads = { wires: 0, snap: 0, shell: 0, tick: 0, reso: 0, bend: 0 }
    expect(peak_hz(hit(:steel_snare, **heads), 1, 40, 150..900)).to be_within(8).of(231.8)
    expect(peak_hz(hit(:snare, wires: 0, shell: 0, tick: 0), 150, 450, 100..220)).to be_within(3).of(described_class::POWER_HZ)
  end

  # The maintainer on the steel snare: "This attack is way too high".  Its
  # lows were: the peak 27 dB over the body, and 100-400 Hz 19 over it in
  # the first 10 ms, where the recorded steel snare has 25 and 12 and the
  # deep snare 24 and 13.
  # (his pick by ear, 2026-12-24: the softer strike with half the stick)
  it 'clicks the steel snare at half the stick it had' do
    x, half, old = [{}, { tick: 0.6 }, { tick: 1.2 }].map { |how| hit(:steel_snare, seconds: 0.2, seed: 1, **how) }
    expect(x).to eq(half)
    expect((old - x)[0...240].abs.max / x[0...240].abs.max).to be > 0.05
  end

  # The steel snare before the kit's compressor.
  def bare_steel(seconds:, seed:, velocity: 1.0, **settings)
    m = described_class
    clip = MB::Sound.events([0r, 1 / 16r, 40, velocity], length: 4r, performed: true)
    collect(MB::Sound.kit(clip, seed: seed, steel_snare: settings) {
      voice(:steel_snare, **m.params(:steel_snare), gm: 40, level: 1.2) { |h| m.steel_snare(h, m.settings(h, :steel_snare)) }
    }, seconds: seconds)
  end

  # (his picks on a Bench set, 2026-12-24: hats 4 dB up, the snare at 2:1)
  it 'plays its hats 4 dB up, and its steel snare compressed 2:1 with a hard hit\'s body as loud' do
    hats = design.names.grep(/hat/)
    expect(hats.length).to eq(4)
    hats.each { |v| expect(20 * Math.log10(hit(v, seconds: 0.1).abs.max / hit(v, seconds: 0.1, level: 0.5).abs.max)).to be_within(0.05).of(3.97) }

    over = ->(x) { 20 * Math.log10(x.abs.max) - level(x, 30, 150) }
    pairs = (1..4).map { |seed| [bare_steel(seconds: 0.2, seed: seed), hit(:steel_snare, seconds: 0.2, seed: seed)] }
    expect(pairs.sum { |bare, x| over.(bare) - over.(x) } / 4).to be_between(2, 5)
    expect(pairs.sum { |bare, x| level(x, 30, 150) - level(bare, 30, 150) } / 4).to be_within(0.6).of(0)
  end

  # (he chose the hats alone; the closed hat plays these notes too)
  it 'leaves the shaker, maracas, cabasa, and tambourine at their old level, the hats up' do
    play = ->(kit, clip, buffer = 800) { collect(kit.(clip, seed: 1), seconds: 1, buffer: buffer) }
    old = MB::Sound::Drums.machine(:old) { borrow :modeled, closed_hat: { level: 0.5 } }
    old.voices[:closed_hat].note_level = nil
    { shaker: 'x.x.X.x.5.x.xxxx', maracas: 'xxxx....', cabasa: 'X...x...', tambourine: 'x..fx...' }.each do |row, hits|
      clip = MB::Sound.grid(16, row => hits)
      now = play.(design, clip)
      expect(level(now - play.(old, clip), 0, 1000)).to be < -140, row.inspect
      expect(play.(design, clip, 367)).to eq(now), row.inspect
    end

    # (the review: a hat with a quiet shaker on its sample dropped 4 dB)
    pair = MB::Sound.events([0r, 1 / 16r, 42, 1.0], [0r, 1 / 16r, 70, 0.3], [1 / 2r, 1 / 16r, 42, 1.0], length: 1r)
    hats = MB::Sound.events([0r, 1 / 16r, 42, 1.0], [1 / 2r, 1 / 16r, 42, 1.0], length: 1r)
    expect(level(play.(design, pair) - play.(design, hats), 0, 1000)).to be < -140

    # Each hit of one clip at its own note's level
    clip = MB::Sound.events([0r, 1 / 16r, 42, 1.0], [1 / 4r, 1 / 16r, 54, 1.0], [1 / 2r, 1 / 16r, 42, 1.0], [3 / 4r, 1 / 16r, 70, 1.0], length: 1r)
    x, was = [design, old].map { |k| collect(k.(clip, seed: 1), seconds: 2) }
    ups = [0, 500, 1000, 1500].map { |ms| level(x, ms, ms + 40) - level(was, ms, ms + 40) }
    expect(ups).to match([be_within(0.05).of(3.97), be_within(0.05).of(0), be_within(0.05).of(3.97), be_within(0.05).of(0)])
  end

  it 'strikes the steel snare as far over its body as recorded snares, and keeps its crack' do
    over = ->(xs, to, range = nil) { xs.sum { |x| level(x, 0, to, range) - level(x, 30, 150) } / xs.length }
    [{ velocity: 1.0 }, { velocity: 0.4 }, { tune: 309.0 }].each do |how|
      xs = (1..6).map { |seed| bare_steel(seconds: 0.2, seed: seed, **how) }
      expect(xs.sum { |x| 20 * Math.log10(x.abs.max) - level(x, 30, 150) } / xs.length).to be_between(21.5, 25.5), how.inspect
      expect(over.(xs, 10)).to be_between(13.5, 17.5), how.inspect # (was 19 to 21)
      expect(over.(xs, 20, 100..400)).to be_between(1, 6), how.inspect # (was 6.4 to 9)
      expect(over.(xs, 10, 2000..10_000)).to be_between(-8.5, -3), how.inspect # (its windows fade the first ms)
    end
  end

  it 'follows the kit tune, the note\'s velocity, and its settings as numbers or nodes, at any buffer size' do
    a, b = [0, 12].map { |t|
      clip = MB::Sound.events([0r, 1 / 16r, 38, 1.0], length: 4r, performed: true)
      peak_hz(collect(entry.(clip, seed: 1, tune: t, snare: { wires: 0, shell: 0, tick: 0 })), 150, 450, 100..500)
    }
    expect(b / a).to be_within(0.03).of(2)

    %i[snare steel_snare closed_hat crash].each do |voice|
      settings = design.voices[voice].defaults
      ref = hit(voice, seconds: 0.2)
      # (the steel snare's compressor closes some of the distance)
      expect(level(ref, 0, 100) - level(hit(voice, seconds: 0.2, velocity: 0.3), 0, 100)).to be_between(voice == :steel_snare ? 6 : 8, 20), voice.inspect
      nodes = hit(voice, seconds: 0.2, **settings.transform_values { |v| v.to_f.constant })
      expect(level(nodes - ref, 0, 200) - level(ref, 0, 200)).to be < -60, voice.inspect
      [64, *slow_tier([1024])].each do |buffer|
        expect((hit(voice, seconds: 0.2, buffer: buffer) - ref).abs.max).to be < 1e-4, "#{voice} at #{buffer}"
      end
    end
  end

  # (the DnB kick's review found its second hit unlike its first, and a
  # Length for a setting raising)
  it 'plays every hit of a loop alike, a soft hit after a loud one as softly, and takes typed settings' do
    %i[snare steel_snare closed_hat].each do |voice|
      # (the mean of five seeds: the noise makes single hits differ by a dB
      # or two, as a drummer's do)
      loops_of = ->(row) { (1..5).map { |s| collect(entry.(design.grid(4, voice => row).loop, seed: s, voice => { decay: 0.15 }), seconds: 1) } }
      mean = ->(xs, from) { xs.sum { |x| level(x, from, from + 100) } / xs.length }
      even = loops_of.('XX..')
      expect(mean.(even, 500)).to be_within(1.5).of(mean.(even, 0)), voice.inspect
      expect(mean.(loops_of.('X3..'), 500)).to be_within(1.5).of(mean.(loops_of.('.3..'), 500)), voice.inspect
    end

    plain = hit(:snare, decay: 0.4, tune: 220.0, seconds: 0.2)
    expect((hit(:snare, decay: 400.ms, tune: MB::Sound::A3, seconds: 0.2) - plain).abs.max).to be < 1e-4
    expect(hit(:steel_snare, tone: 3.db, bend: 2.st, seconds: 0.2)).to eq(hit(:steel_snare, tone: 3.0, bend: 2.0, seconds: 0.2))
    expect(entry.params[:"closed_hat/full"].description).to include('a swell (3)')
    expect(entry.params[:"steel_snare/tone"].unit).to eq('dB')
    expect(entry.params[:"closed_hat/decay"].unit).to eq('x') # (a multiple, not seconds)
    expect(entry.(steel_snare: { tone: 3.db }).params[:"steel_snare/tone"].default).to eq(3.0) # (not its gain)
    # (a length for a multiple: refused as `turn` refuses it; it played as
    # 0.2 of the length)
    clip = design.grid(4, closed_hat: 'x')
    expect { entry.(closed_hat: { decay: 200.ms }) }.to raise_error(ArgumentError, /closed_hat: \{ decay: 200\.ms \}\): closed_hat\/decay is a multiple/)
    expect { entry.(clip, closed_hat: { decay: 200.ms }) }.to raise_error(ArgumentError, /is a multiple/)
    expect { MB::Sound.kit(clip, closed_hat: { decay: 200.ms }) { borrow :modeled } }.to raise_error(ArgumentError, /is a multiple/)
  end

  # (the review: every hat went almost silent under .oversample, since a
  # layer built and left out kept the hit's trigger from being oversampled;
  # one spec of the whole kit passed without them)
  it 'plays every drum oversampled, whole or with a layer turned off, near its level' do
    cases = design.names.first(8).drop(1).to_h { |v| [v, [{}]] }
    cases[:snare] += [{ wires: 0 }, { shell: 0 }, { wash: 0 }]
    cases[:steel_snare] += [{ reso: 0 }, { shell: 0 }, { wash: 0 }]
    cases[:closed_hat] += [{ full: 0.5 }]
    cases[:crash] += [{ blast: 0 }]
    expect(cases.keys).to eq(%i[snare steel_snare closed_hat half_open_hat open_hat pedal_hat crash])
    cases.each do |voice, settings|
      grid = design.grid(16, voice => 'X...')
      settings.each do |s|
        plain, over = [1, 2].map { |m|
          xs = (1..2).map { |seed| entry.(grid, seed: seed, voice => s).then { |k| collect(m == 1 ? k : k.oversample(m), seconds: 0.15) } }
          [[0, 20], [20, 150]].map { |from, to| xs.sum { |x| level(x, from, to) } / 2 }
        }
        # (noise spreads over the wider band: 3 dB either way; without it,
        # a hit keeps its level)
        plain.zip(over) { |a, b| expect(b).to be_within(s == { wash: 0 } ? 1 : 5).of(a), "#{voice} #{s} #{plain} #{over}" }
      end
    end
  end

  # (the review: tune: 0, neutral on the hats and the crash, played the
  # snare at +31 dBFS)
  it 'holds settings to their ranges, and refuses semitones for a pitch in Hz' do
    { snare: { tune: 0 }, steel_snare: { tune: 0.0.constant }, closed_hat: { full: -9 }, open_hat: { full: 9.0.constant } }.each do |voice, s|
      expect(hit(voice, seconds: 0.1, **s).abs.max).to be < 3, voice.inspect
    end
    expect(hit(:snare, seconds: 0.1, tune: 0)).to eq(hit(:snare, seconds: 0.1, tune: 90.0))
    expect { hit(:snare, tune: 5.st) }.to raise_error(ArgumentError, %r{snare/tune is in Hz})
    # (100.st was 100 Hz on the creation line)
    expect { entry.with(snare: { tune: 100.st }) }.to raise_error(ArgumentError, %r{snare/tune is in Hz.*whole kit in semitones})
    expect { MB::Sound.kit(design.grid(4, snare: 'x'), snare: { tune: 5.st }) { borrow :modeled } }.to raise_error(ArgumentError, /in Hz/)
  end

  # (the review: loading the kit on a track printed the plan layer's
  # "folded 0 * x to 0" line)
  it 'plays on a track without a warning' do
    MB::Sound.rewind
    warnings = MB::Sound::Plan.fold_warnings
    MB::Sound::Plan.fold_warnings = :all # (not once per process)
    s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false)
    expect {
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:drums, entry)
        MB::Sound.bg(:drums, design.grid(16, **design.names.to_h { |v| [v, 'x...'] }).loop, on: :now)
      end
      4.times { s.process_buffer }
    }.not_to output(/folded.*(modeled|Drums::Modeled)|folded 0 \* x/).to_stderr
  ensure
    MB::Sound::Plan.fold_warnings = warnings
    s&.close
    MB::Sound.rewind
  end

  it 'chokes the open hats with the closed hat and the pedal' do
    %i[closed_hat pedal_hat].product(%i[open_hat half_open_hat]).each do |by, open|
      ring = design.grid(16, open => 'X...')
      cut = design.grid(16, open => 'X...', by => '.X..')
      x, y = [ring, cut].map { |g| collect(entry.(g, seed: 1, by => { level: 0 }), seconds: 0.4) }
      expect(level(y, 200, 300) - level(x, 200, 300)).to be < -40, "#{open} by #{by}"
    end
  end

  it 'plays the same borrowed, records and saves as kit { borrow :modeled }, and lends one drum' do
    beat = MB::Sound.grid(16, snare: 'X...', hat: 'x.x.')
    k = entry.(beat, seed: 1)
    expect(k.to_ruby).to include('{ borrow :modeled }')
    text = MB::Sound::GraphIO.dump(k)
    ref = collect(k)
    expect((collect(MB::Sound::GraphIO.load(text)) - ref).abs.max).to eq(0)
    expect((collect(MB::Sound.kit(beat, seed: 1) { borrow :modeled }) - ref).abs.max).to eq(0)
    mine = MB::Sound.kit { borrow :modeled, :snare, :closed_hat; tr909 :kick }
    expect(mine.names).to eq(%i[snare closed_hat kick])
  end

  # (the review: the crash's filter was a few samples too long for a voice
  # to sleep at 96 kHz)
  it 'colors its noise with filters short enough for a voice to sleep, at 96 and 192 kHz too' do
    %i[snare steel_snare closed_hat crash].each { |voice| hit(voice, seconds: 0.01) } # (makes them)
    filters = described_class.instance_variable_get(:@filters)
    expect(filters.keys.map(&:first)).to include(:POWER_COLOR, :STEEL_COLOR, :HAT_COLOR, :CRASH_COLOR, :POWER_CLICK, :STEEL_CLICK)
    filters.each do |key, fir|
      convolver = MB::Sound.noise.convolve(fir, wet: 1, dry: 0, normalize: false)
      expect(convolver).to be_brief, key.inspect
      [96_000, 192_000].each do |rate|
        convolver.sample_rate = rate
        expect(convolver).to be_brief, "#{key.inspect} at #{rate}"
      end
    end
    # (whole voices, their bursts and clicks included)
    %i[snare steel_snare closed_hat crash].each do |voice|
      k = entry.(MB::Sound.events([0r, 1 / 16r, design.voices[voice].gm.first, 1.0], length: 16r, performed: true), seed: 1, voice => { decay: 0.3 })
      over = k.oversample(4)
      90.times { over.sample(800) }
      expect(k.voices[voice].sleeping?).to eq(true), voice.inspect
    end
  end

  # (a review: equal hits came out 6 to 8 dB apart, so an `x` could beat an
  # `X`: a band 40 Hz wide has one level for a whole hit.  A mean of seeds
  # hides it, so every hit is measured alone)
  it 'plays equal snare hits equally loud, a softer one softer, and no two the same' do
    %i[snare steel_snare].each do |voice|
      note = design.voices[voice].gm.first
      play = ->(seed, vels, step = 8000, **settings) {
        clip = MB::Sound.events(*vels.each_with_index.map { |v, i| [i * step / 96_000r, 1 / 64r, note, v] }, length: 4r, performed: true)
        x = collect(entry.(clip, seed: seed, voice => settings), seconds: vels.length * step / 48_000.0)
        Array.new(vels.length) { |i| x[(i * step)...((i + 1) * step)] }
      }
      hits = (1..2).flat_map { |seed| play.(seed, [1.0] * 16) }
      levels = hits.map { |x| level(x, 0, 100) }
      mean = levels.sum / levels.length
      expect(Math.sqrt(levels.sum { |l| (l - mean)**2 } / levels.length)).to be_between(0.1, 0.7), "#{voice} #{levels.minmax}" # (was 1.3)
      expect(levels.max - levels.min).to be < 3, voice.inspect # (was 6 to 8)
      expect(hits.map { |x| x.abs.max }.max).to be < 2.2, voice.inspect # (was up to 2.7)
      expect((hits[1] - hits[2]).abs.max).to be > 0.05 # (the noise is new)

      # The maintainer marked both the steady hits and the looser ones good:
      # +vary+ goes from one to the other, at the same mean level.
      spread = [0, 1].map { |vary|
        ls = (1..3).flat_map { |seed| play.(seed, [1.0] * 16, vary: vary) }.map { |x| level(x, 0, 100) }
        m = ls.sum / ls.length
        [m, Math.sqrt(ls.sum { |l| (l - m)**2 } / ls.length)]
      }
      expect(spread[1][1]).to be > spread[0][1] * 1.4, "#{voice} #{spread}"
      expect(spread[1][1]).to be < 1.2, "#{voice} #{spread}"
      expect(spread[1][0]).to be_within(0.4).of(spread[0][0]), voice.inspect
      expect(play.(1, [1.0] * 2, vary: 0)).to eq(play.(1, [1.0] * 2)), voice.inspect
      expect(play.(1, [1.0] * 2, vary: -3.0.constant).flat_map(&:to_a).any?(&:nan?)).to eq(false) # (held to its range)

      # (0.7 is 3 dB down, a ghost 0.3 10.5)
      soft = play.(4, [1.0, 0.7, 1.0, 0.7, 0.3, 1.0, 0.7, 0.3] * 2).map { |x| level(x, 0, 100) }.each_slice(8).to_a
      soft.each do |a, b, c, d, e, f, g, h|
        expect([a, c, f].min - [b, d, g].max).to be > 0.5, voice.inspect
        expect([b, d, g].min - [e, h].max).to be > 4, voice.inspect
      end
      # a roll of 32nds at 170 BPM neither swells nor falls
      roll = play.(5, [1.0] * 12, 2118).map { |x| level(x, 0, 40) }
      expect(roll[1..].minmax.reduce(:-).abs).to be < 4, "#{voice} #{roll}"
      expect((roll[7..].sum / 5 - roll[1..5].sum / 5).abs).to be < 1, "#{voice} #{roll}"

      # (a second review: a hit adds to the one still ringing, so a roll
      # played a little unevenly is less even; it was sd 1.6 to 2)
      dice = Random.new(1)
      at = Array.new(24) { |i| i * 2118 + (i == 0 ? 0 : dice.rand(-72..72)) }
      clip = MB::Sound.events(*at.map { |a| [a / 96_000r, 1 / 64r, note, 1.0] }, length: 4r, performed: true)
      x = collect(entry.(clip, seed: 1), seconds: 1.2)
      loose = at[2..].map { |a| level(x[a..], 0, 29) }
      mean = loose.sum / loose.length
      expect(Math.sqrt(loose.sum { |l| (l - mean)**2 } / loose.length)).to be < 1.3, "#{voice} #{loose}"

      # (and as loud as before at every tune, not only the default)
      range = entry.params[:"#{voice}/tune"].range
      tunes = [0.25, 0.4, 0.6, 0.75].map { |t| level(hit(voice, seconds: 0.1, tune: range.begin + t * (range.end - range.begin)), 0, 100) }
      expect(tunes.minmax.reduce(:-).abs).to be < 3, "#{voice} #{tunes}"
    end
  end
end
