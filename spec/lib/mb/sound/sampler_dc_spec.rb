require_relative '../../../support/sf2_writer'

# DC removal for SoundFont instruments (sf2-dc-1; the maintainer's decision
# of 2026-12-06: "add a single-pole highpass such that the phase difference
# at 25Hz would cause at most 1dB of cancellation with a non-highpassed
# equivalent, targeting 10Hz if possible").  Sampler::Instrument::DC.
RSpec.describe('Sampler DC removal', :aggregate_failures) do
  let(:m) { MB::Sound }
  let(:io) { MB::Sound::GraphIO }

  # A font at +path+ of one looped sample: a sine of +freq+ Hz (whole
  # cycles in the loop) plus +offset+ of DC, its root key A4.
  def sine_font(path, freq: 441, offset: 0.0, amp: 0.4)
    cycle = 44100 / freq
    n = cycle * (4410 / cycle + 1)
    data = SF2Writer.sine(freq, n, amp: amp).map { |x| x + offset }
    SF2Writer.write(path, samples: [{ name: 'sine', data: data, rate: 44100, pitch: 69, loop: [0, n] }],
                          instruments: [{ name: 'Sine', zones: [{ sample_id: 0, sample_modes: 1 }] }],
                          presets: [{ name: 'Sine', program: 0, zones: [{ instrument: 0 }] }])
  end

  # The first output of +graph+ (a synth) for +n+ samples in buffers of
  # +size+.
  def render(graph, n, size: 800)
    out = graph.respond_to?(:outputs) && graph.channel_count > 1 ? graph.outputs.to_a[0] : graph
    sizes = [size] * (n / size) + (n % size == 0 ? [] : [n % size])
    SpecBuffers.join(sizes.filter_map { |c| out.sample(c)&.dup })
  end

  def rms(x)
    Math.sqrt((x * x).mean)
  end

  let(:clip) { m.seq(m::A4).n1.loop }

  it 'cancels at most 1 dB at 25 Hz against an unfiltered copy, with the 10 Hz one-pole the maintainer chose' do
    path = sine_font(tmp_path('low.sf2'), freq: 25)
    on = render(m.sf2(path, 0).sampler(clip), 72000)[24000..]
    off = render(m.sf2(path, 0, dc: :keep).sampler(clip), 72000)[24000..]
    # (one second: 25 whole cycles)
    loss = 20 * Math.log10(rms(on + off) / rms(off * 2))
    expect(loss).to be >= -1.0
    # The design numbers (design/notes/sampler.md, "DC removal"): 10 Hz,
    # first order, the sum 0.47 dB under two plain copies; a change of
    # corner or order moves this
    expect(loss).to be_within(0.03).of(-0.474)
    expect(m::Sampler::Instrument::DC_CUTOFF).to eq(10)
    own = 20 * Math.log10(rms(on) / rms(off))
    expect(own).to be_within(0.03).of(-0.64)

    # The same criterion from the filter's response: the limit is near
    # 15.4 Hz, so 10 Hz is the target and within it
    sum_db = ->(fc) {
      h = m::Filter::SVF.new(:highpass1p, 48000, fc).response(2 * Math::PI * 25 / 48000.0)
      h = h.to_a[0] if h.respond_to?(:to_a)
      20 * Math.log10((1 + h).abs / 2)
    }
    expect(sum_db.(m::Sampler::Instrument::DC_CUTOFF)).to be_within(0.005).of(-0.474)
    expect(sum_db.(15.3)).to be > -1.0
    expect(sum_db.(15.5)).to be < -1.0
  end

  it 'removes a sample\'s DC by default, and dc: :keep plays it' do
    path = sine_font(tmp_path('dc.sf2'), offset: 0.2)
    on = render(m.sf2(path, 0).sampler(clip), 48000)
    off = render(m.sf2(path, 0, dc: :keep).sampler(clip), 48000)
    expect(off[24000..].mean).to be > 0.1
    expect(on[24000..].mean.abs).to be < 1e-3
    # (both sides of zero alike once the offset is gone)
    expect((on[24000..].max + on[24000..].min).abs).to be < 0.01
  end

  it 'plays dc: :keep exactly as the voices sum, and the default exactly as hp1(10) after them' do
    path = sine_font(tmp_path('dc.sf2'), offset: 0.2)
    keep = m.sf2(path, 0, dc: :keep)
    plain = render(m.synth(clip, voices: 1) { |v| keep.play(v) }, 24000) # (the construction before sf2-dc-1)
    expect(render(keep.sampler(clip), 24000)).to eq(plain)
    expect(render(m.sf2(path, 0, dc: false).sampler(clip), 24000)).to eq(plain)
    expect(render(m.sf2(path, 0).sampler(clip), 24000)).to eq(render(keep.sampler(clip).hp1(10), 24000))
    # at any buffer size
    expect(render(m.sf2(path, 0).sampler(clip), 24000, size: 367 * 3)).to eq(render(m.sf2(path, 0).sampler(clip), 24000))
  end

  it 'filters each channel of a stereo instrument, and only the instruments that remove DC' do
    path = sine_font(tmp_path('dc.sf2'), offset: 0.2)
    inst = m.sf2(path, 0)
    syn = inst.sampler(clip)
    expect(syn.instance_variable_get(:@highpass).length).to eq(syn.channel_count)
    expect(m.sf2(path, 0, dc: :keep).sampler(clip).instance_variable_get(:@highpass)).to be_nil
    # plain instruments and SFZ keep their DC (only SoundFonts were in the decision)
    s = m::Sample.new(Numo::SFloat.new(4800).fill(0.25), name: 'flat')
    expect(m::Sampler::Instrument.new { |i| i.region(s) }.dc).to eq(:keep)
    # copies keep the setting
    expect(inst.transpose(-12).dc).to eq(:remove)
    expect(m.sf2(path, 0, dc: :keep).transpose(-12).dc).to eq(:keep)
    expect(m.sf2(path, 0, dc: :keep).reversed.dc).to eq(:keep)
  end

  it 'prints dc: :keep only when it is not the default, and says which values it takes' do
    path = sine_font(tmp_path('dc.sf2'))
    expect(m.sf2(path, 0).sampler(clip).to_ruby).not_to include('dc:')
    expect(m.sf2(path, 0, dc: :keep).sampler(clip).to_ruby).to include("sf2(#{path.inspect}, preset: 0, dc: :keep).sampler(")
    expect(m.sf2(path, 0, dc: false).lineage).to eq([:sf2, :sf2, [path], { preset: 0, dc: :keep }])
    expect(m.sf2(path, 0, dc: :keep, transpose: -12).sampler(clip).to_ruby).to include('dc: :keep, transpose: -12)')
    expect(m.sf2(path, dc: true)).to be_a(m::Sampler::SF2::Font) # (the default: still the font)
    expect { m.sf2(path, 0, dc: :off) }.to raise_error(ArgumentError, /dc: is :remove .* or :keep/)
    s = m::Sample.new(Numo::SFloat.new(4800).fill(0.25), name: 'flat')
    inst = m::Sampler::Instrument.new(dc: :remove) { |i| i.region(s) }
    expect(m.synth(clip, voices: 1) { |v| inst.play(v) }.to_ruby).to include('dc: :remove')
  end

  it 'loads documents older than format :sf2_dc with the filter off, and saves them again with dc: :keep' do
    dir = File.dirname(tmp_path('x'))
    sine_font(File.join(dir, 'dc.sf2'), offset: 0.2)
    first = io::FORMATS.key(:sf2_dc)
    doc = <<~DOC
      graph %d, name: "s"
      inputs :midi
      sf2("dc.sf2", preset: 0).sampler(midi, voices: 1)
    DOC
    midi = -> { m::Notes.new(m.seq(m::A4).n1.loop) }
    load = ->(version) {
      File.write(File.join(dir, "v#{version}.mbg.rb"), format(doc, version))
      io.load(File.join(dir, "v#{version}.mbg.rb"), inputs: { midi: midi.() })
    }
    old = load.(first - 1)
    now = load.(first)
    expect(render(old, 24000)[12000..].mean).to be > 0.1
    expect(render(now, 24000)[12000..].mean.abs).to be < 0.01
    expect(io.dump(old, inputs: { midi: midi.() })).to include('sf2("dc.sf2", preset: 0, dc: :keep)')
    expect(io.dump(now, inputs: { midi: midi.() })).to include('sf2("dc.sf2", preset: 0).sampler')
    expect(io.dump(now, inputs: { midi: midi.() })).to match(/^graph #{io::FORMAT},/)
  end

  it 'loads library files of format 3 with the filter off, and upgrades statements copied out of them' do
    text = "library 3\ninstrument :pad do |midi|\n  sf2(\"x.sf2\", 0).sampler(midi, voices: 1)\nend\n"
    up = m::Library::FileLoader.upgrade(text, 3)
    expect(up).to include('sf2("x.sf2", 0, dc: :keep)')
    expect(up).to start_with("library #{m::Library::FORMAT}")
    expect(m::Library::FileLoader.upgrade("library 3\nsf2 \"x.sf2\", 0, dc: :remove\n", 3)).to include('sf2 "x.sf2", 0, dc: :remove')
    expect(m::Library::FileLoader.upgrade("library 3\nf = sf2(\"x.sf2\")\n", 3)).to include('sf2("x.sf2")') # (a font, not an instrument)
    expect(m::Library::FileLoader.upgrade("library 3\nsf2 \"x.sf2\", 0\n", 3)).to include('sf2 "x.sf2", 0, dc: :keep')
  end

  it 'carries the filter states into a rebuilt synth' do
    path = sine_font(tmp_path('dc.sf2'), offset: 0.2)
    inst = m.sf2(path, 0)
    a = inst.sampler(clip)
    b = inst.sampler(clip)
    render(a, 8000)
    m::Session::Carry.carry_highpass(a, b)
    a.instance_variable_get(:@highpass).zip(b.instance_variable_get(:@highpass)).each { |x, y| expect(y.state).to eq(x.state) }
    expect(a.instance_variable_get(:@highpass)[0].state[1]).not_to eq(0)
  end

  it 'removes DC on a SoundFont track' do
    path = sine_font(tmp_path('dc.sf2'), offset: 0.2)
    session = m::Session.new(realtime: false, channels: 1, master_gain: 1)
    means = m::Session.with_context(session: session) do
      m.track(:pad, m.sf2(path, 0))
      m.bg(:pad, m.seq(m::A4).n1.loop)
      Array.new(60) { session.process_buffer(800) }
      bufs = Array.new(30) { session.process_buffer(800).then { |b| b.is_a?(Array) ? b[0] : b }.dup }
      SpecBuffers.join(bufs).mean
    end
    expect(means.abs).to be < 0.01
  ensure
    session&.close
    m.rewind
  end
end
