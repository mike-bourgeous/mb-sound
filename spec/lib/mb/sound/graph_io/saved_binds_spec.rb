# A library instrument with a number bound to a knob (`bind :lead, saw:
# :phase`) saves as its name and a `bind` line (format 39; his K100): before,
# it saved as its code, and its panel's knobs moved nothing once loaded.
RSpec.describe('sets with bound numbers', :aggregate_failures) do
  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.live = false
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  end

  def within(s, blocks = 0, &block)
    MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
    blocks.times { s.process_buffer }
  end

  # dnb_pad bound as +what+ says, +turns+ turned, as a set.
  def saved(what, turns = {}, wait: 130, **options)
    s = session
    within(s, 4) { track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n4.loop, MB::Sound::L.inst.dnb_pad); bg :lead }
    expect { within(s, 130) { bind(:lead, what, **options) } }.not_to output(/refused|can't/).to_stderr
    within(s, wait) { turns.each { |k, v| turn k, v } }
    [s, MB::Sound::GraphIO.dump(s.arrangement)]
  end

  # What +text+ plays from its start with +turns+, its Session last.
  def played(text, turns = {})
    s = session
    MB::Sound::GraphIO.load(text, session: s)
    within(s, 1) { turns.each { |k, v| turn k, v }; start }
    90.times { s.process_buffer }
    [@out.captured[0].to_a.last(48000), s]
  end

  def rms(a, b = nil) = Math.sqrt(a.each_with_index.sum { |v, i| (v - (b ? b[i] : 0))**2 } / a.length)

  it 'saves the instrument by name, its knob, and the bind, and every knob still moves the sound once loaded' do
    s, text = saved({ unison: :detune }, { 'lead/detune': 0.3, 'lead/cutoff': 900 })
    expect(text).to start_with('#').and match(/^graph \d+,/)
    expect(text).to include("track :lead, lead, :dnb_pad\nbind :lead, unison: :detune\n")
    expect(text).to match(/^knob :"lead\/detune", .*\.at\(0\.3\.st\)/)
    expect(MB::Sound::GraphIO::SetWriter.new(s.arrangement).piece(:lead)).to include("bind :lead, unison: :detune\n", 'turn :"lead/detune", 0.3')

    plain, loaded = played(text)
    expect(loaded.knobs.transform_values { |k| k.latest_value.to_f.round(5) }).to eq(s.knobs.transform_values { |k| k.latest_value.to_f.round(5) })
    expect(played(text)[0]).to eq(plain) # (the same seed, the same sound)
    expect(rms(played(text, 'lead/cutoff': 60)[0], plain)).to be > rms(plain) * 0.2
    expect(rms(played(text, 'lead/detune': 1.0)[0], plain)).to be > rms(plain) * 0.2
    expect(MB::Sound::GraphIO.dump(loaded.arrangement).lines.drop(3)).to eq(text.lines.drop(3))
  end

  # (`mix` is read while the unison builds: the code printed its number, and
  # the knob beside it moved nothing once loaded)
  it 'saves the bind of a number that a track\'s own code leaves out and reads while it builds, the second of two too' do
    s = session
    within(s, 4) do
      track(:lead, seq(MB::Sound::C3, MB::Sound::E3).n4.loop) { |c|
        c.synth(voices: 2) { |v| (v.hz.unison(3, detune: 0.1) { |p| p.saw } + v.hz.unison(5, detune: 0.3) { |p| p.square } * 0.5) * v.amp_env }
      }
      bg :lead
    end
    within(s, 130) { bind(:lead, { unison: :mix }, nth: 1) }
    within(s, 130) { bind(:lead, { unison: :detune }) }
    within(s, 130) { turn :'lead/mix', 0.3 }
    text = MB::Sound::GraphIO.dump(s.arrangement)
    expect(text.scan(/^bind .*/)).to eq(['bind :lead, unison: :mix, nth: 1']) # (detune's knob is in the code)
    expect(text).to include('detune: knob(:"lead/detune")')

    plain, loaded = played(text)
    expect(loaded.knob_named(:'lead/mix').value).to eq(0.3)
    expect(rms(played(text, 'lead/mix': 1.0)[0], plain)).to be > rms(plain) * 0.05

    # (saved again, the number is one the code has: its knob is in the code)
    again = MB::Sound::GraphIO.dump(loaded.arrangement)
    expect(again).to include('mix: knob(:"lead/mix")')
    expect(again).not_to match(/^bind /)
    expect(played(again)[0]).to eq(plain)
    expect(rms(played(again, 'lead/mix': 1.0)[0], plain)).to be > rms(plain) * 0.05
  end

  # (looked for in the text, a plain name, which prints without knob(...),
  # was taken for a knob the code doesn't read)
  it 'adds no bind line for a knob the code reads, whatever its name, and one where the code reads it elsewhere only' do
    dumped = lambda do |patch, *binds|
      s = session
      within(s, 4) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 2) { |v| patch.call(v) * v.amp_env } }; bg :lead }
      binds.each { |what, opts| within(s, 130) { bind(:lead, what, **opts) } }
      MB::Sound::GraphIO.dump(s.arrangement)
    end
    unison = ->(v) { v.hz.unison(3, detune: 0.1) { |p| p.saw } }
    text = dumped.(unison, [{ unison: :detune }, { as: :wob }])
    expect(text).to include('detune: wob')
    expect(text).not_to match(/^bind /)

    text = dumped.(unison, [{ unison: :mix }, { as: :blend }])
    2.times do
      loaded = nil
      expect { _, loaded = played(text) }.not_to output(/not applied/).to_stderr
      text = MB::Sound::GraphIO.dump(loaded.arrangement)
    end
    expect(rms(played(text, blend: 0.0)[0], played(text)[0])).to be > 0.001

    text = dumped.(->(v) { unison.(v).lp4(MB::Sound.knob(:'lead/mix', 1.0, range: 0..1) * 1000 + 300) }, [{ unison: :mix }, { as: :'lead/mix' }])
    expect(text).to include("bind :lead, unison: :mix\n")
  end

  it 'keeps a knob\'s own name, and the value of a turn still waiting for its bar' do
    _, text = saved({ saw: :phase }, { warp: 0.25 }, wait: 2, as: :warp)
    expect(text).to include("bind :lead, saw: :phase, as: :warp\n", 'knob :warp, (0.0..1.0).at(0.25)')
    s = played(text)[1]
    expect(s.arrangement.tracks[:lead].patch.literal_bindings.map(&:last)).to eq([:warp])
    expect(s.knobs[:warp].value).to be_within(1e-6).of(0.25)
  end

  it 'keeps a panel setting that follows another knob' do
    s = session
    within(s, 4) { knob :cut, 1500.0, range: 100.0..8000.0; track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.init); bg :lead }
    within(s, 130) { bind :lead, cutoff: :cut }
    text = MB::Sound::GraphIO.dump(s.arrangement)
    expect(text).to include("track :lead, lead, :init\nbind :lead, cutoff: :cut\n")
    a = played(text)[0]
    expect(rms(played(text, cut: 150)[0], a)).to be > rms(a) * 0.2
  end

  it 'says and leaves out a bind the sound has no number for now, live and in a script' do
    _, text = saved({ saw: :phase }, { 'lead/cutoff': 900 })
    gone = text.sub('saw: :phase', 'saw: :gone')
    [false, true].each do |live|
      MB::Sound.live = live
      s = session
      expect { MB::Sound::GraphIO.load(gone, session: s); within(s, 2) { start } }.to output(/lead.*bind line.*gone/m).to_stdout
      expect(s.knobs[:'lead/cutoff'].value).to be_within(1e-6).of(900)
    end
    expect { MB::Sound::GraphIO.load(text.sub('saw: :phase', '3'), session: session) }.to raise_error(MB::Sound::GraphIO::LoadError, /bind in a set document takes/)
    expect { MB::Sound::GraphIO.load(text.sub('bind :lead', 'bind :nobody'), session: session) }.to raise_error(MB::Sound::GraphIO::LoadError, /No track :nobody/)
  end

  # (a fresh console renders nothing until its first start, so the turn waits
  # for the block the start builds for: the build read the knob before it)
  it 'starts a loaded set with a build knob turned just before' do
    text = "graph 38, kind: :set\nknob :\"lead/sync\", (0.0..1.0).at(0.0)\nbpm 120\nkey :c, :major\n" \
           "lead = seq(C3, key: :c).n4.loop\ntrack :lead, lead, :init\nplaying :lead\n"
    synced = played(text, 'lead/sync': 1)[0]
    expect(rms(synced, played(text)[0])).to be > rms(synced) * 0.1
    expect(rms(synced, played(text.sub('at(0.0)', 'at(1.0)'))[0])).to eq(0)
  end

  it 'binds where a drift starts to a knob over the drift\'s own range, so every value builds' do
    s = session
    within(s) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| synth(c, voices: 1) { |v| v.hz.saw * v.amp_env } * drift(0.2, range: -0.01..0.01, from: 0.0).at(0.5..1) } }
    within(s) { bind :lead, drift: :from }
    k = s.knobs[:'lead/from']
    expect([k.range.begin, k.range.end]).to eq([-0.01, 0.01])
    within(s, 3) { turn :'lead/from', 0.01; bg :lead } # (outside its range the build raises)
    expect(s.players).to include(:lead)
  end

  it 'keeps the range a bind gave its knob, or one widened since' do
    MB::Sound.live = true
    _, text = saved({ unison: :detune }, { 'lead/detune': 0.1 }, range: 0.0..0.2)
    s = session
    expect { MB::Sound::GraphIO.load(text, session: s) }.not_to output(/match/).to_stderr
    k = s.knobs[:'lead/detune']
    expect([k.range.begin, k.range.end, k.value.round(3)]).to eq([0.0, 0.2, 0.1])
    expect(s.arrangement.tracks[:lead].patch.literal_bindings.map(&:last)).to eq([:'lead/detune'])
  end

  it 'builds at the knob\'s value now while a slow ramp of it starts, not where the ramp ends' do
    s = session
    within(s) { knob :q, 0.0, range: 0.0..4.0; turn :q, 4.0, over: 8.bars }
    expect(s.knobs[:q].build_value).to eq(0.0)
    within(s) { turn :q, 3.0, smooth: 0 }
    expect(s.knobs[:q].build_value).to eq(3.0)
  end
end
