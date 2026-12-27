RSpec.describe(MB::Sound::GraphNode::RoomSmash, :aggregate_failures) do
  # A seeded drum-like source: bursts that decay, every 0.1 s, as in a
  # kit (same samples on every call).
  def hits(n = 24000, level: 0.5, seed: 3)
    rng = Random.new(seed)
    Numo::SFloat.cast(Array.new(n) { |i| t = i % 4800; (rng.rand - 0.5) * 2 * level * Math.exp(-t / 600.0) })
  end

  def arr(data)
    MB::Sound::ArrayInput.new(data: [data.dup])
  end

  def stereo_hits(n = 24000)
    MB::Sound.stereo(arr(hits(n)), arr(hits(n, seed: 4) * 0.7))
  end

  def render(graph, buffers: 40, size: 600)
    RecipeHelpers.render(graph, buffers: buffers, size: size)
  end

  def max_diff(a, b)
    RecipeHelpers.max_diff(a, b)
  end

  it 'is the maintainer\'s 2026-11-21 chain as :slow_smash (mono: no mono lows to add)' do
    his = arr(hits).reverb(:room, wet: 0.db, level: MB::Sound::GraphNode::Reverb.own_level(:room, level: MB::Sound::GraphNode::Reverb.classic_level(8, 4))).compress(threshold: -50.db, attack: 250.ms).*(30.db).softclip(0.7, 1)
    smash = arr(hits).room_smash(:slow_smash)
    expect(smash).not_to be_a(MB::Sound::GraphNode::Channels)
    expect(max_diff(render(arr(hits).room_smash(punch: 250.ms, drive: 6.db, clip: :soft)), render(arr(hits).room_smash(:slow_smash)))).to eq(0)
    a = render(his)
    b = render(smash)
    expect(a[0].abs.max).to be > 0.5
    # (makeup in the compressor instead of a gain after it: float rounding only)
    expect(max_diff(a, b)).to be < 1e-5
  end

  it 'is the same chain built from library pieces, the room\'s lows mono, on stereo input' do
    built = ->(s) {
      ((s + s.reverb(:room, dry: 0, wet: 1.0, level: MB::Sound::GraphNode::Reverb.own_level(:room, level: MB::Sound::GraphNode::Reverb.classic_level(8, 4))).mono_below(120)).compress(threshold: -50.db, attack: 0.005, auto_makeup: true) * 6.db).softclip(0.5, 0.75)
    }
    smash = stereo_hits.room_smash
    expect(smash.channel_count).to eq(2)
    expect(max_diff(render(built.(stereo_hits)), render(smash))).to eq(0)
  end

  it 'moves the threshold and makeup together with smash: a steady -18 dBFS level stays put' do
    level = 10.0**(-18 / 20.0)
    [0.0, 0.4, 0.8, 1.0].each do |s|
      out = render(level.constant.room_smash(room: 0, smash: s, drive: 1, punch: 0), buffers: 4, size: 400)[0]
      expect(20 * Math.log10(out[-1])).to be_within(1e-3).of(-18), "smash #{s}"
    end
    # (louder levels come down further the harder the smash)
    loud = [0.2, 0.9].map { |s| render(0.5.constant.room_smash(room: 0, smash: s, drive: 1, punch: 0), buffers: 4, size: 400)[0][-1] }
    expect(loud[1]).to be < loud[0]
  end

  it 'takes knobs as nodes, with the numbers\' samples at a node\'s constant value' do
    a = render(stereo_hits.room_smash(room: 0.5, smash: 0.7, punch: 0.05, drive: 1.5, blend: 0.6))
    b = render(stereo_hits.room_smash(room: 0.5.constant, smash: 0.7.constant, punch: 0.05.constant, drive: 1.5.constant, blend: 0.6.constant))
    expect(max_diff(a, b)).to be < 1e-4
    moving = render(stereo_hits.room_smash(smash: 3.hz.lfo.at(0.2..1), blend: 0.5.constant + 2.hz.lfo.at(-0.3..0.3)))
    expect(moving.all? { |c| c.isfinite.all? }).to eq(true)
  end

  it 'blends the smashed sound against the dry input, linearly' do
    dry = render(stereo_hits)
    wet = render(stereo_hits.room_smash)
    expect(max_diff(render(stereo_hits.room_smash(blend: 0)), dry)).to eq(0)
    half = render(stereo_hits.room_smash(blend: 0.5))
    expect(max_diff(half, dry.zip(wet).map { |d, w| d * 0.5 + w * 0.5 })).to be < 1e-6
  end

  it 'caps the attacks lower with the tighter clip curves (round 3)' do
    peaks = MB::Sound::GraphNode::RoomSmash::CLIPS.keys.to_h { |c| [c, render(stereo_hits.room_smash(clip: c)).map { |ch| ch.abs.max }.max] }
    expect(peaks[:soft]).to be > 0.9
    expect(peaks[:firm]).to be_between(0.6, 0.76)
    expect(peaks[:hard]).to be < 0.62
    expect(peaks[:crush]).to be < 0.61
    built = ->(s) { ((s + s.reverb(:room, dry: 0, wet: 1.0, level: MB::Sound::GraphNode::Reverb.own_level(:room, level: MB::Sound::GraphNode::Reverb.classic_level(8, 4))).mono_below(120)).compress(threshold: -50.db, attack: 0.005, auto_makeup: true) * 6.db).clip(-0.6, 0.6) }
    expect(max_diff(render(built.(stereo_hits)), render(stereo_hits.room_smash(clip: :hard)))).to eq(0)
    expect { arr(hits).room_smash(clip: :hrad) }.to raise_error(ArgumentError, /clip: is .*did you mean :hard/)
  end

  it 'reads room and drive as gains (Decibels exactly, bare numbers linear) and checks its knobs' do
    expect(max_diff(render(arr(hits).room_smash(drive: 6.db, room: -6.db)), render(arr(hits).room_smash(drive: 10**0.3, room: 10**-0.3)))).to be < 1e-5
    expect { arr(hits).room_smash(smash: 1.5) }.to raise_error(ArgumentError, /smash: is 0\.\.1/)
    expect { arr(hits).room_smash(punch: -1) }.to raise_error(ArgumentError, /punch/)
    expect { arr(hits).room_smash(drive: -2) }.to raise_error(ArgumentError, /drive/)
    expect { arr(hits).room_smash(smahs: 0.5) }.to raise_error(ArgumentError, /did you mean :smash/)
    expect { arr(hits).room_smash(0.5) }.to raise_error(ArgumentError, /preset name/)
  end

  it 'prints back as Ruby and loads from a graph document with the same samples' do
    g = -> { 110.hz.saw.at(0.3).until(0.2).stereo.room_smash(smash: 0.6, punch: 25.ms, blend: 0.5, clip: :hard) }
    code = g.().to_ruby
    expect(code).to include('room_smash(', 'smash: 0.6', 'punch: 25.ms', 'blend: 0.5', 'clip: :hard')
    ref = render(g.(), buffers: 30)
    expect(max_diff(ref, render(RecipeHelpers.eval_recipe(code), buffers: 30))).to eq(0)
    expect(max_diff(ref, render(MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g.())), buffers: 30))).to eq(0)
  end

  it 'is a library effect: L.fx.room_smash, L.fx.drums.room_smash, and a track insert by name' do
    e = MB::Sound::L.fx.room_smash
    expect(e).to be_a(MB::Sound::Library::Entry)
    expect(e.kind).to eq(:effect)
    expect(MB::Sound::L.fx.drums.room_smash).to eq(e)
    expect(e.params.keys).to eq(%i[room smash punch drive blend clip])
    expect(e.params[:punch].default).to eq(0.005)
    expect(e.params[:clip].default).to eq(:firm)
    expect(MB::Sound::L.fx.slow_smash.family).to eq(:smash)
    expect(MB::Sound::Arrangement::Fx.chain(:room_smash)).to eq([e])
    expect(max_diff(render(e.(stereo_hits)), render(stereo_hits.room_smash))).to eq(0)
  end
end
