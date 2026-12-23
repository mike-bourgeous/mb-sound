# The drum-and-bass kick family model (Drums::DnbKick): a kit entry and a
# borrowable design whose raw knobs span a measured family, whose defaults
# are its center, and whose macro knobs move along it while it stays a DnB
# kick.
RSpec.describe(MB::Sound::Drums::DnbKick, :aggregate_failures) do
  let(:entry) { MB::Sound::L.kit.dnb_kick }
  let(:one) { MB::Sound.grid(16, kick: 'X...............') }

  # The samples of +node+ for +seconds+, in 800-frame buffers.
  def collect(node, seconds: 0.5, buffer: 800)
    out = []
    total = 0
    while total < seconds * 48000 && (buf = node.sample(buffer))
      out << buf.dup
      total += buf.length
    end
    Numo::SFloat.hstack(out)
  end

  # Coarse genre traits of one hit (the research checks' library version):
  # the level 250 ms after the hit, the share of the first 80 ms under 50
  # Hz, and the strongest frequency 20-50 ms in (the body; the family's
  # shortest kicks are gone by 60 ms).
  def traits(x)
    on = (0...x.length).find { |i| x[i].abs > 0.1 * x.abs.max }
    pk = x.abs.max
    tail = x[(on + 12000)..].abs.max / pk
    first = Numo::DFloat.cast(x[on...(on + 3840)])
    spec = Numo::Pocketfft.rfft(first).abs**2
    f = Numo::DFloat.new(spec.length).seq * (48000.0 / 3840)
    sub = spec[f < 50].sum / spec.sum
    seg = Numo::DFloat.cast(x[(on + 960)...(on + 2400)])
    m = Numo::Pocketfft.rfft(seg * Numo::DFloat.new(1440).seq.map { |i| Math.sin(Math::PI * i / 1440)**2 }).abs
    fm = Numo::DFloat.new(m.length).seq * (48000.0 / 1440)
    body = fm[(fm > 30) & (fm < 400)][m[(fm > 30) & (fm < 400)].max_index]
    { tail_db: 20 * Math.log10(tail + 1e-12), sub: sub, body: body }
  end

  it 'is a kit entry with ranged params, the center as defaults, and a code form' do
    expect(entry).to be_a(MB::Sound::Library::Entry)
    expect(entry.kind).to eq(:kit)
    expect(entry.family).to eq(:machine)
    expect(entry.tags).to include(:dnb, :kick)
    expect(entry.head_path).to eq('L.kit.dnb_kick')
    expect(entry.location).to match(%r{\Alib/mb/sound/drums/dnb_kick\.rb:\d+\z})

    params = entry.params
    expect(params.keys).to eq([:tune, *(described_class::MACROS.keys + described_class::RAW.keys).map { |k| :"kick/#{k}" }, :"kick/level"])
    params.each_value { |prm| expect(prm.range).to cover(prm.default), prm.name.inspect }
    described_class::RAW.each do |k, (range, center, about)|
      expect(range).to cover(center), k.inspect
      expect(about).to be_a(String)
    end
    described_class::MACROS.each do |m, spec|
      expect(params[:"kick/#{m}"].range).to eq(-1.0..1.0)
      expect(params[:"kick/#{m}"].default).to eq(0.0)
      expect(spec[:low]).to be < 0
      expect(spec[:high]).to be > 0
      expect(spec[:about]).to be_a(String)
      expect(spec[:loadings].keys - described_class::RAW.keys).to be_empty
    end

    # The center has no click (the maintainer: "Basically no click on the kick")
    expect(described_class::RAW[:attack][1]).to eq(0.0)

    # Songs pin it by its numbers and code
    text = MB::Sound::Library::Pins.fingerprint_text(entry)
    expect(text).to include('def layers', '0.9259', 'sustain')
    expect(text).not_to include('level of the body against the knock')
    expect(MB::Sound::Library::Pins.fingerprint(entry)).to match(/\A\h{16}\z/)

    expect(MB::Sound::Library.index.find('dnb kick').hits.map(&:entry)).to include(entry)
    expect(MB::Sound::Library::Audition.kit_rows(entry, MB::Sound::Library::Audition::KIT_DEMO)).to eq(kick: 'x...x...x...x...')
  end

  it 'plays a short DnB kick at its center, the same through the entry, borrowed, and as the design' do
    ref = collect(entry.(one, seed: 1))
    expect(ref.abs.max).to be > 0.2
    [MB::Sound.kit(one, seed: 1) { borrow :dnb_kick }, described_class.dnb_kick.kit(one, seed: 1)].each do |k|
      expect((collect(k) - ref).abs.max).to eq(0)
    end
    t = traits(ref)
    expect(t[:tail_db]).to be < -30
    expect(t[:sub]).to be < 0.4
    expect(t[:body]).to be_between(40, 180)
  end

  it 'stays a DnB kick across every macro, and each macro changes the sound' do
    center = collect(entry.(one, seed: 1))
    described_class::MACROS.each_key do |m|
      ends = [-1.0, 1.0].map do |pos|
        x = collect(entry.(one, seed: 1, kick: { m => pos }))
        t = traits(x)
        expect(t[:tail_db]).to be < -30, "#{m} #{pos} tail"
        expect(t[:sub]).to be < 0.45, "#{m} #{pos} sub"
        expect(t[:body]).to be_between(35, 200), "#{m} #{pos} body"
        x
      end
      n = [center.length, *ends.map(&:length)].min
      ends.each { |x| expect((x[0...n] - center[0...n]).abs.max).to be > 0.01, m.inspect }
    end
  end

  # Round 8 (the maintainer's "the volume curve is not just a simple
  # adsr"): an amp envelope, a room, and a compressor, each leaving the
  # sound alone at its neutral setting.
  it 'shapes the volume with its amp envelope, room, and compressor, each neutral when off' do
    off = { env1: 1.0, env2: 1.0, env2_time: 0.5, env3_time: 0.5, room: 0.0, comp_ratio: 1.0 }
    neutral = collect(entry.(one, seed: 1, kick: off))
    allow(described_class).to receive(:amp_env).and_return(1.constant)
    allow(described_class).to receive(:roomed) { |_, x, _| x }
    allow(described_class).to receive(:compressed) { |x, _| x }
    bypassed = collect(entry.(one, seed: 1, kick: off))
    expect((neutral - bypassed).abs.max).to eq(0)
    RSpec::Mocks.space.reset_all

    rms = ->(x, a, b) { Math.sqrt((Numo::DFloat.cast(x[(a * 48)...(b * 48)])**2).mean) }
    db = ->(a, b) { 20 * Math.log10(a / b) }

    # a transient falling onto a body 20 dB down (undriven: round 10 put
    # the envelope before the soft clip, so a driven body is squeezed back
    # up, as below)
    clean = off.merge(drive: 0.0)
    neutral_clean = collect(entry.(one, seed: 1, kick: clean))
    env = collect(entry.(one, seed: 1, kick: clean.merge(env1: 0.1, env1_time: 0.004, env2: 0.1)))
    expect(db.(rms.(env, 20, 40), rms.(neutral_clean, 20, 40))).to be < -15
    expect(db.(rms.(env, 0, 2), rms.(neutral_clean, 0, 2))).to be > -3

    # the room rings past the gate
    room = collect(entry.(one, seed: 1, kick: off.merge(room: 1.0, room_decay: 0.8)))
    expect(db.(rms.(room, 150, 250), rms.(neutral, 150, 250) + 1e-9)).to be > 20

    # the compressor lets the first 2 ms through and holds the body down
    # (measured: 12.8 dB more transient over the body than the center)
    punch = ->(x) { db.(rms.(x, 0, 2), rms.(x, 10, 30)) }
    comp = collect(entry.(one, seed: 1, kick: off.merge(comp_ratio: 20.0, comp_threshold: -30.0, comp_attack: 0.0005)))
    expect(punch.(comp) - punch.(neutral)).to be > 8
  end

  # The maintainer on a two-step whose kick had lost its makeup gain: "The
  # snare is quite a bit louder".  The kick had dropped 7.4 LU under the
  # tr909's snare; the center now plays at the 909 kick's loudness.
  it 'plays as loud as the tr909 kick, inside the headroom of the master' do
    lufs = ->(x) { MB::Sound.loudness([x], sample_rate: 48000).lufs }
    kick909 = lufs.(collect(MB::Sound.tr909(one, seed: 1)))
    expect(lufs.(collect(entry.(one, seed: 1)))).to be_within(1).of(kick909)
    room = 1 / MB::Sound::Session::DEFAULT_MASTER_GAIN
    described_class::MACROS.keys.product([-1.0, 1.0]).each do |m, pos|
      expect(collect(entry.(one, seed: 1, kick: { m => pos })).abs.max).to be < room * 0.7, "#{m} #{pos}"
    end
  end

  # The maintainer on a fitted hit at 6 bits: "Why does it sound
  # quantized?"  The voice had lost 11 dB of level ahead of a quantizer
  # with fixed steps, so the body was down to a few levels and stopped
  # dead 100 ms in.  Soft hits lost their tails the same way.
  it 'keeps the quantizer as fine under a soft hit as under a loud one' do
    k = { snap: 0.0, tick: 0.0, room: 0.0, comp_ratio: 1.0, drive: 0.0, bias: 0.0, rate: 48000.0, length: 0.4, env1: 1.0, env2: 0.5, env2_time: 0.3 }
    grain = lambda do |hit, bits|
      src = MB::Sound.grid(16, kick: "#{hit}...............")
      clean, crushed = [16.0, bits].map { |b| Numo::DFloat.cast(collect(entry.(src, seed: 1, kick: k.merge(bits: b)))[4800...9600]) }
      20 * Math.log10(Math.sqrt((clean**2).mean / ((crushed - clean)**2).mean))
    end
    loud = grain.('X', 6.0)
    expect(loud).to be > 12
    %w[x 3 1].each { |hit| expect(grain.(hit, 6.0)).to be_within(2).of(loud), hit }
    # (each bit is 6 dB)
    expect(grain.('X', 8.0) - loud).to be_within(2).of(12)
  end

  it 'shapes the combined attack with shape_attack and leaves the sound alone at 0 dB' do
    neutral = collect(entry.(one, seed: 1))
    allow(described_class).to receive(:reshaped) { |x, _| x }
    bypassed = collect(entry.(one, seed: 1))
    RSpec::Mocks.space.reset_all
    expect((neutral - bypassed).abs.max).to eq(0)

    rms = ->(x, a, b) { Math.sqrt((Numo::DFloat.cast(x[(a * 48)...(b * 48)])**2).mean) }
    punch = ->(x) { 20 * Math.log10(rms.(x, 0, 5) / rms.(x, 30, 60)) }
    up = collect(entry.(one, seed: 1, kick: { shape_attack: 9.0 }))
    down = collect(entry.(one, seed: 1, kick: { shape_attack: -9.0 }))
    expect(punch.(up) - punch.(neutral)).to be > 3
    expect(punch.(down) - punch.(neutral)).to be < -3
  end

  # The maintainer on the sustain knob: "Maybe also bind the knob to the
  # room decay time".  Without it, +1's tail was within 3 dB of the center's
  # from 200 ms on.
  it 'lengthens the body and the room with sustain, at the same pitch' do
    level = ->(x, ms) { s = Numo::DFloat.cast(x[((ms - 5) * 48)...((ms + 5) * 48)]); 10 * Math.log10((s**2).mean / Numo::DFloat.cast(x**2).max + 1e-12) }
    short, center, long = [-1.0, 0.0, 1.0].map { |pos| collect(entry.(one, seed: 1, kick: { sustain: pos })) }
    expect(level.(long, 100) - level.(center, 100)).to be > 10
    expect(level.(long, 200) - level.(center, 200)).to be > 10
    expect(level.(long, 300) - level.(center, 300)).to be > 20
    expect(level.(short, 50) - level.(center, 50)).to be < -10
    expect(level.(short, 150) - level.(center, 150)).to be < -6
    expect(described_class::MACROS[:sustain][:loadings].keys & %i[tune glide glide_time tail knock_tune]).to be_empty
  end

  # The maintainer heard no difference on the first lofi knob (16 kHz and
  # 10.7 bits at +1, 37 kHz and 13 bits at -1).
  it 'goes from clean to an audibly crushed sampler with lofi' do
    quiet = { snap: 0.0, tick: 0.0 }
    clean = collect(entry.(one, seed: 1, kick: quiet.merge(bits: 16.0, rate: 48000.0)))
    # how far the body stands over what the lo-fi does to it, 20-60 ms in
    over = lambda do |pos|
      x = collect(entry.(one, seed: 1, kick: quiet.merge(lofi: pos)))
      a, b = [clean, x - clean].map { |y| Numo::DFloat.cast(y[960...2880]) }
      10 * Math.log10((a**2).mean / ((b**2).mean + 1e-20))
    end
    expect(over.(-1.0)).to be > 80
    expect(over.(0.0) - over.(1.0)).to be > 12
    expect(over.(1.0)).to be < 25
  end

  # Round 10 (his note: the clipped-sine body after the attack "seems a
  # bit detached ... like it's unnatural and couldn't have been caused by
  # the attack"): the amp envelope comes before the soft clip, so a driven
  # body's harmonics fall with its level instead of keeping the attack's
  # clipped timbre.
  it 'drives the soft clip through the amp envelope, so a fading body cleans up' do
    k = { drive: 2.0, knock: 0.0, snap: 0.0, tick: 0.0, room: 0.0, comp_ratio: 1.0, glide: 0.0, tune: 60.0, decay: 2.0, length: 0.5, jump: 0.0,
          bits: 16.0, rate: 48000.0, env1: 1.0, env1_time: 0.01, env2: 0.05, env2_time: 0.2, env3_time: 0.2 }
    x = Numo::DFloat.cast(collect(entry.(one, seed: 1, kick: k)))
    harm = lambda do |a, b|
      seg = x[(a * 48)...(b * 48)]
      p = Numo::Pocketfft.rfft(seg * Numo::DFloat.new(seg.length).seq.map { |i| Math.sin(Math::PI * i / seg.length)**2 }).abs**2
      f = Numo::DFloat.new(p.length).seq * (48000.0 / seg.length)
      10 * Math.log10(p[(f > 150) & (f < 1500)].sum / p[(f > 40) & (f < 90)].sum)
    end
    # the third and higher harmonics of the 60 Hz body: strong while loud,
    # down once faded (measured: 7.5 dB; with the envelope after the clip,
    # round 9's order, they held within 0.2 dB)
    expect(harm.(5, 25) - harm.(150, 200)).to be > 5
  end

  # Round 10: room_tone highpasses the room ("a deep kick high-passed into
  # a higher-pitched room tone").
  it 'highpasses its room with room_tone' do
    k = { room: 1.0, room_decay: 0.8, length: 0.05, snap: 0.0, tick: 0.0, comp_ratio: 1.0, bits: 16.0, rate: 48000.0 }
    low = ->(x) { y = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 150, quality: 0.7).process(x.dup)[(100 * 48)...(300 * 48)]; Math.sqrt((Numo::DFloat.cast(y)**2).mean) }
    whole = collect(entry.(one, seed: 1, kick: k))
    thin = collect(entry.(one, seed: 1, kick: k.merge(room_tone: 800.0)))
    expect(20 * Math.log10(low.(thin) / low.(whole))).to be < -15
  end

  # Round 9 (his note on a hit: "none of them reproduced the sharp
  # click/beater hit"): the beater click is a band-passed noise burst that
  # lands attack_delay after the hit and is gone a few ms later.
  it 'plays its beater click attack_delay after the hit, band-passed, and nothing at attack 0' do
    dry = { snap: 0.0, tick: 0.0, room: 0.0, comp_ratio: 1.0, bits: 16.0, rate: 48000.0 }
    hi = ->(x) { MB::Sound::Filter::Cookbook.new(:highpass, 48000, 2500, quality: 0.7).process(x.dup) }
    rms = ->(x, a, b) { Math.sqrt((Numo::DFloat.cast(x[(a * 48).round...(b * 48).round])**2).mean) }
    off = collect(entry.(one, seed: 1, kick: dry.merge(attack: 0.0)))
    on = collect(entry.(one, seed: 1, kick: dry.merge(attack: 0.8, attack_tone: 0.6, attack_decay: 0.002, attack_delay: 0.004)))
    n = [off.length, on.length].min
    diff = on[0...n] - off[0...n]
    # nothing before the delay, a burst right after it, gone 20 ms later
    expect(rms.(diff, 0, 3.5)).to be < 1e-6
    expect(rms.(hi.(diff), 4, 6)).to be > 0.05
    expect(rms.(diff, 25, 40)).to be < rms.(diff, 4, 6) * 0.01
    # attack 0 leaves the body alone, whatever the beater's other settings
    other = collect(entry.(one, seed: 1, kick: dry.merge(attack: 0.0, attack_tone: 0.9, attack_decay: 0.01, attack_delay: 0.006)))
    expect((other[0...n] - off[0...n]).abs.max).to eq(0)
  end

  # Round 9: his short knocks are a quiet low fundamental under a loud,
  # short upper mode; body_level sets the body against the knock.
  it 'scales the body against the knock with body_level' do
    base = { knock: 0.0, snap: 0.0, tick: 0.0, room: 0.0, comp_ratio: 1.0, drive: 0.0, bias: 0.0, bits: 16.0, rate: 48000.0 }
    full = collect(entry.(one, seed: 1, kick: base))
    quiet = collect(entry.(one, seed: 1, kick: base.merge(body_level: 0.1)))
    ratio = Math.sqrt((Numo::DFloat.cast(quiet)**2).sum / (Numo::DFloat.cast(full)**2).sum)
    expect(ratio).to be_within(0.03).of(0.1)
  end

  it 'keeps macro moves inside each raw knob range, numbers and nodes alike' do
    hit = Struct.new(:knobs) do
      def [](k) = knobs.fetch(k)
    end
    defaults = described_class::RAW.to_h { |k, (_, c, _)| [k, c] }
    described_class::MACROS.each_key do |m|
      [-1.0, 1.0].each do |pos|
        s = described_class.settings(hit.new(defaults.merge(described_class::MACROS.to_h { |k, _| [k, k == m ? pos : 0.0] })))
        s.each { |k, v| expect(described_class::RAW[k][0]).to cover(v), "#{m} #{pos} #{k}" }
      end
    end
    s = described_class.settings(hit.new(defaults.merge(described_class::MACROS.to_h { |k, _| [k, 0.0] })))
    expect(s).to eq(defaults)
  end

  it 'follows the kit tune, and plays the same with numbers and knobs, at any buffer size' do
    tone = { knock: 0.0, tick: 0.0, snap: 0.0, bits: 16.0, rate: 48000.0, length: 0.4, decay: 2.0, env2: 0.9, env2_time: 0.3, glide: 0.0, room: 0.0 }
    pitch = lambda do |x|
      seg = Numo::DFloat.zeros(48000)
      seg[0...4800] = x[2880...7680]
      Numo::Pocketfft.rfft(seg).abs[20...150].max_index + 20
    end
    expect(pitch.(collect(entry.(one, seed: 1, kick: tone)))).to be_within(1).of(69)
    expect(pitch.(collect(entry.(one, seed: 1, tune: -6, kick: tone)))).to be_within(1).of(49)

    # (16 bits: a rounded float may land a coarser quantizer one step off)
    moved = { drop: 0.4, sustain: 0.3, attack: 0.2, bits: 16.0 }
    defaults = described_class.dnb_kick.voices[:kick].defaults
    ref = collect(entry.(one, seed: 1, kick: moved))
    [moved, { sustain: -0.7, dust: -0.5, bite: -1.0, bits: 16.0 }].each do |k|
      number = collect(entry.(one, seed: 1, kick: k))
      node = collect(entry.(one, seed: 1, kick: defaults.merge(k).transform_values { |v| v.to_f.constant }))
      expect((node - number).abs.max).to be < 1e-3, k.inspect
    end
    [64, 1024].each do |buffer|
      other = collect(entry.(one, seed: 1, kick: moved), buffer: buffer)
      n = [other.length, ref.length].min
      expect((other[0...n] - ref[0...n]).abs.max).to eq(0), "buffer #{buffer}"
    end
  end

  # The hits of +velocities+ (nil a rest), +div+ to a bar.
  def hits(velocities, div = 16)
    clip = MB::Sound.grid(div, kick: velocities.map { |v| v ? 'x' : '.' }.join).rows.values.first
    vels = velocities.compact.each
    clip.send(:map_clip) { |e| e.with(velocity: vels.next) }
  end

  # The adversarial review's: single hits hid what a loop plays.  The
  # swell's envelope attacked from where the last hit had left it, so only
  # the first hit swelled in.
  it 'plays every hit of a loop like the first' do
    MB::Sound.bpm(120)
    rms = ->(x, a, b) { Math.sqrt((Numo::DFloat.cast(x[(a * 48)...(b * 48)])**2).mean) }
    # (tick and snap off: every hit draws new noise)
    [{ room: 0.0 }, { room: 0.0, swell: 0.03 }, {}].each do |k|
      x = collect(entry.(MB::Sound.grid(4, kick: 'XXXX'), seed: 1, kick: { tick: 0.0, snap: 0.0 }.merge(k)), seconds: 2)
      first, second, third = [0, 1, 2].map { |n| x[(n * 24000)...(n * 24000 + 12000)] }
      expect(20 * Math.log10(rms.(second - first, 0, 60) / rms.(first, 0, 60))).to be < -24, k.inspect
      expect(20 * Math.log10(rms.(third - second, 0, 60) / rms.(first, 0, 60))).to be < -30, k.inspect
    end
  end

  # The second review's: dividing the velocity out before the room (so a
  # ghost note opened it less) stored the last loud hit's ring up to 1000
  # times too loud for the next one: 26 dB over full scale.
  it 'keeps loud hits at their level after soft ones, and soft ones near theirs after loud ones' do
    MB::Sound.bpm(120)
    alone = collect(entry.(one, seed: 1)).abs.max
    [1, 8, 32].product([16, 32]).each do |low, div|
      x = collect(entry.(hits([1.0, low / 127.0, 1.0] + [nil] * (div - 3), div), seed: 1, velocity_curve: :midi), seconds: 1)
      expect(x.abs.max).to be < alone * 1.15, "velocity #{low} at 1/#{div}"
    end
    [[{}, 0.33], [{ room: 0.6 }, 0.33], [{ drop: 1.0 }, 0.1], [{ bite: 1.0 }, 0.02]].each do |k, low|
      top = collect(entry.(one, seed: 1, kick: k)).abs.max
      x = collect(entry.(hits([1.0, nil, nil, low, 1.0] + [nil] * 11), seed: 1, kick: k), seconds: 1)
      expect(x.abs.max).to be < top * 1.3, k.inspect
    end

    energy = ->(x, a, b) { 10 * Math.log10((Numo::DFloat.cast(x[(a * 48)...(b * 48)])**2).mean) }
    [{}, { sustain: 1.0 }].each do |k|
      ghost, after = [[nil], [1.0]].map { |v| collect(entry.(hits(v + [nil, 0.33] + [nil] * 5, 8), seed: 1, kick: k.merge(tick: 0.0, snap: 0.0)), seconds: 1)[24000...36000] }
      [[0, 60], [60, 200]].each { |a, b| expect(energy.(after, a, b) - energy.(ghost, a, b)).to be_within(1).of(0), "#{k} #{a}-#{b} ms" }
    end
  end

  it 'opens the room as far as the hit is loud' do
    k = { tick: 0.0, snap: 0.0, drive: 0.0, bias: 0.0, comp_ratio: 1.0, bits: 16.0, rate: 48000.0 }
    wet = lambda do |velocity|
      with, without = [1.0, 0.0].map { |r| collect(entry.(hits([velocity] + [nil] * 15), seed: 1, velocity_curve: :midi, kick: k.merge(room: r))) }
      10 * Math.log10((Numo::DFloat.cast(with - without)[960...9600]**2).mean)
    end
    # (velocity 0.25 is -12 dB, 9 after the soft clip; -21 if it counted twice)
    expect(wet.(1.0) - wet.(0.25)).to be_between(7, 14)
  end

  # The second review's: the swell started from 0 in one sample over a body
  # that still rang; and (the recheck's) the amp envelope opened in one
  # sample over a long ring it had just silenced.
  it 'fades the last body out when a hit lands on it, without a click' do
    high = ->(x) { MB::Sound::Filter::Cookbook.new(:highpass, 48000, 2500, quality: 0.7).process(x.dup) }
    [[{ dust: -1.0, bite: -1.0 }, 174, 32], [{ drop: 1.0 }, 174, 16], [{ sustain: 1.0, decay: 2.0 }, 120, 8]].each do |k, tempo, div|
      MB::Sound.bpm(tempo)
      at = (4 * 60.0 / tempo / div * 48000).round
      alone, over = [[nil, 0.33], [1.0, 0.33]].map do |v|
        x = high.(collect(entry.(hits(v + [nil] * (div - 2), div), seed: 1, kick: k)))[at...(at + 96)]
        10 * Math.log10((Numo::DFloat.cast(x)**2).mean)
      end
      expect(over - alone).to be < 3, k.inspect
    end

    # (a review of the presets: a body under a long gate rings on while the
    # amp envelope is low, and the envelope was back at its peak in one
    # sample: 17 dB more above 2.5 kHz on a ghost note after an accent, 5 on
    # an accent after a ghost.  What else still rings a 16th later, a
    # loud knock most, leaves up to 7.)
    MB::Sound.bpm(174)
    [[1, 9], [2, 3]].each do |gap, most|
      at = (gap * 60.0 / 174 / 4 * 48000).round
      described_class::DESIGNS.each_key do |name|
        e = MB::Sound::L.kit.public_send(name)
        { [1.0, 0.33] => most, [0.33, 1.0] => 2 }.each do |(before, hit), limit|
          alone, over = [nil, before].map do |v|
            x = high.(collect(e.(hits([v] + [nil] * (gap - 1) + [hit] + [nil] * 8), seed: 1)))[at...(at + 96)]
            10 * Math.log10((Numo::DFloat.cast(x)**2).mean)
          end
          expect(over - alone).to be < limit, "#{name}: #{hit} #{gap}/16 after #{before}: #{over - alone}"
        end
      end
    end
  ensure
    MB::Sound.bpm(120)
  end

  it 'takes lengths, pitches, intervals, and dB for its raw settings, as numbers do' do
    MB::Sound.bpm(120)
    { decay: [400.ms, 0.4], length: [90.ms, 0.09], env2_time: [1.n16, 0.125], swell: [96.samples, 0.002], tune: [MB::Sound::A1, 55.0],
      glide: [7.st, 7.0], weight: [3.db, 3.0], comp_threshold: [-20.db, -20.0], rate: [11000.hz, 11000.0] }.each do |k, (typed, number)|
      [{}, { drop: 0.3 }].each do |macro|
        a, b = [typed, number].map { |v| collect(entry.(one, seed: 1, kick: { bits: 16.0 }.merge(macro, k => v))) }
        expect(a.length).to eq(b.length), "#{k} #{macro}"
        expect((a - b).abs.max).to be < 1e-4, "#{k} #{macro}"
      end
    end

    # (nodes: lengths of a node, and note lengths that follow the tempo)
    { decay: [0.4.constant.seconds, 0.4], swell: [96.constant.samples, 0.002], length: [1.bar.lfo.at(1.n16..1.n16), 0.125] }.each do |k, (typed, number)|
      a, b = [typed, number].map { |v| collect(entry.(one, seed: 1, kick: { bits: 16.0, k => v })) }
      n = [a.length, b.length].min
      expect((a[0...n] - b[0...n]).abs.max).to be < 1e-3, "node #{k}"
    end
  end

  it 'says what a setting takes when a value has the wrong unit' do
    expect { entry.(one, kick: { tune: 1.n16 }) }.to raise_error(ArgumentError, %r{kick/tune is in Hz})
    expect { MB::Sound.kit(one, kick: { tune: 1.n16 }) { borrow :dnb_kick } }.to raise_error(ArgumentError, /tune.* is in Hz/)
    expect { entry.(one, kick: { length: 0.0625.constant.bars }) }.to raise_error(ArgumentError, /kick's length is in s/)
  end

  it 'reads dB the same on the creation line, borrowed, and on a track' do
    given = entry.with(kick: { weight: 3.db, comp_threshold: -20.db })
    expect(given.params[:"kick/weight"].default).to eq(3.0)
    expect(given.params[:"kick/comp_threshold"].default).to eq(-20.0)
    expect(MB::Sound::L.kit.tr909.with(kick: { level: -6.db }).params[:"kick/level"].default).to be_within(1e-6).of(-6.db.to_f)
    kit = MB::Sound.kit { borrow :dnb_kick, kick: { weight: -12.db } }
    expect(MB::Sound::Drums::KitSettings.params(kit)[:"kick/weight"].default).to eq(-12.0)
  end

  it 'gives its knobs their units, curves, and descriptions' do
    params = entry.params
    expect(params[:"kick/bite"].description).to include('snap')
    expect(params[:"kick/rate"]).to have_attributes(unit: 'Hz', curve: :exp, description: a_string_including('sample-rate'))
    expect(params[:"kick/weight"]).to have_attributes(unit: 'dB', curve: :linear)
    expect(params[:"kick/env2_time"]).to have_attributes(unit: 's', curve: :exp)
    expect(params[:"kick/tune"]).to have_attributes(unit: 'Hz', curve: :exp)
    expect(described_class::RAW.keys).to include(*described_class::UNITS.keys, *described_class::LOG)
    # (a kit that declares none keeps the usual ones)
    expect(MB::Sound::L.kit.tr909.params[:"kick/decay"]).to have_attributes(unit: 's', curve: :exp)
  end

  it 'gives a track its macros as the first knobs, live' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800), realtime: false)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:drums, entry.(kick: { drop: 0.3 }))
      MB::Sound.bg(:drums, MB::Sound.grid(16, kick: 'X...X...').loop, on: :now)
      s.process_buffer
      expect(s.knobs.keys.first(6)).to eq(%i[drums/tune drums/kick/drop drums/kick/sustain drums/kick/bite drums/kick/dust drums/kick/lofi])
      expect(s.knobs[:"drums/kick/drop"].value).to eq(0.3)
      MB::Sound.turn(:"drums/kick/drop", -1.0)
      2.times { s.process_buffer }
      expect(s.knobs[:"drums/kick/drop"].value).to eq(-1.0)
    end
  ensure
    s&.close
    MB::Sound.rewind
  end

  # The kicks the maintainer picked by ear, each an entry of its own.
  describe 'the presets' do
    let(:presets) { described_class::PRESETS }

    it 'are kit entries, designs to borrow, and saved by name, each the center moved to its settings' do
      expect(presets.length).to be >= 5
      center = collect(entry.(one, seed: 1))
      presets.each do |name, preset|
        e = MB::Sound::L.kit.public_send(name)
        expect(e).to be_a(MB::Sound::Library::Entry), name.inspect
        expect(e.head_path).to eq("L.kit.#{name}")
        expect(e.about).to eq(preset[:about])
        expect(preset[:kick].keys).to match_array(described_class::RAW.keys), name.inspect
        preset[:kick].each { |k, v| expect(described_class::RAW[k][0]).to cover(v), "#{name} #{k}" }
        expect(e.params.keys).to eq(entry.params.keys)
        expect(e.params[:"kick/tune"].default).to eq(preset[:kick][:tune])
        expect(e.params[:"kick/drop"].default).to eq(0.0)

        x = collect(e.(one, seed: 1))
        expect((collect(MB::Sound.kit(one, seed: 1) { borrow name }) - x).abs.max).to eq(0), name.inspect
        moved = collect(entry.(one, seed: 1, kick: preset[:kick].merge(level: preset[:level])))
        n = [x.length, moved.length].min
        expect((x[0...n] - moved[0...n]).abs.max).to eq(0), name.inspect
        expect((x[0...4800] - center[0...4800]).abs.max).to be > 0.1, name.inspect

        text = e.(one, seed: 1).to_ruby
        expect(text).to include("{ borrow :#{name} }")
        expect(text).not_to include('FIXME')
        expect((collect(MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(e.(one, seed: 1)))) - x).abs.max).to eq(0), name.inspect
      end
    end

    it 'play as loud as the center, keep their level after ghost notes, and change with every macro' do
      MB::Sound.bpm(120)
      loud = ->(x) { MB::Sound.loudness([x], sample_rate: 48000).lufs }
      center = loud.(collect(entry.(one, seed: 1)))
      presets.each_key do |name|
        e = MB::Sound::L.kit.public_send(name)
        x = collect(e.(one, seed: 1))
        expect(loud.(x)).to be_within(0.5).of(center), name.inspect
        # (an accent after a ghost note against one after a rest: the
        # noise makes single hits differ more)
        rest, *after = [nil, 0.33, 0.02].map { |low| collect(e.(hits([1.0, nil, nil, low, 1.0] + [nil] * 11), seed: 1), seconds: 1).abs.max }
        expect(after.max).to be < rest * 1.35, name.inspect
        described_class::MACROS.each_key do |m|
          [-1.0, 1.0].each do |pos|
            y = collect(e.(one, seed: 1, kick: { m => pos }))
            expect(y.abs.max).to be_between(0.2, 1 / MB::Sound::Session::DEFAULT_MASTER_GAIN), "#{name} #{m} #{pos}"
            n = [x.length, y.length].min
            expect((x[0...n] - y[0...n]).abs.max).to be > 0.01, "#{name} #{m} #{pos}"
          end
        end
      end
    end

    it 'are pinned one by one: another preset\'s numbers are no news to a song' do
      texts = [:dnb_kick, *presets.keys].to_h { |name| [name, MB::Sound::Library::Pins.fingerprint_text(MB::Sound::L.kit.public_send(name))] }
      expect(texts.values.uniq.length).to eq(texts.length)
      presets.each do |name, preset|
        tune = "tune: #{preset[:kick][:tune]},"
        expect(texts.select { |_, t| t.include?(tune) }.keys).to eq([name])
        expect(texts[name]).to include('def layers')
        expect(texts[name]).not_to include(preset[:about])
        expect(texts[name]).not_to include('may go elsewhere')
      end
      # (nor is the center's: a preset sets every raw knob)
      raw = described_class::RAW.merge(tick: [0.0..3.0, 0.7, 'louder'])
      stub_const("#{described_class}::RAW", raw)
      presets.each_key { |name| expect(MB::Sound::Library::Pins.fingerprint_text(MB::Sound::L.kit.public_send(name))).to eq(texts[name]) }
      expect(MB::Sound::Library::Pins.fingerprint_text(entry)).not_to eq(texts[:dnb_kick])
    end
  end

  it 'records, saves, and loads as kit { borrow :dnb_kick }' do
    k = entry.(one, seed: 1)
    expect(k.to_ruby).to include('{ borrow :dnb_kick }')
    loaded = MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(k))
    expect((collect(loaded) - collect(entry.(one, seed: 1))).abs.max).to eq(0)
  end
end
