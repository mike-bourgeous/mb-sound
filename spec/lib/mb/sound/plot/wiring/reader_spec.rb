# Plot.wiring: a graph read into plain modules and cables, from a copy.
RSpec.describe('MB::Sound::Plot.wiring') do
  let(:snap) { MB::Sound::Plot.wiring(node) }

  def part(name) = snap.parts[snap.index(name)]

  # Every value reachable from the snapshot that isn't plain data.
  def not_plain(x)
    case x
    when nil, true, false, Numeric, Symbol then []
    when String, Numo::NArray then x.frozen? ? [] : ["unfrozen #{x.class}"]
    when Array then (x.frozen? ? [] : ['unfrozen Array']) + x.flat_map { |v| not_plain(v) }
    when Data then x.to_h.values.flat_map { |v| not_plain(v) }
    else [x.class.to_s]
    end
  end

  after { MB::Sound.rewind }

  describe 'an FM' do
    let(:node) { 110.hz.fm(220.hz.sine.at(500)) }

    it 'has the modulator and the carrier, with the pitch the carrier read' do
      expect(snap.parts.map(&:title)).to eq(['sine 220 Hz', 'fm'])
      expect(snap.cables).to eq([MB::Sound::Plot::Wiring::Cable.new(from: 0, to: 1, row: 0, type: :control)])
      expect(snap.parts[1].rows).to eq([['frequency', '110 ± 500']])
      expect(snap.parts[0].wave.abs.max).to be_within(1).of(500)
      expect(snap.parts[1].pitch.minmax).to match([be_within(2).of(-390), be_within(2).of(610)])
    end

    it 'shows three periods of the carrier' do
      expect(snap.period).to be_within(0.01).of(48000 / 110.0)
      expect(snap.span).to eq((3 * 48000 / 110.0).round)
    end

    it 'is plain, frozen data' do
      expect(not_plain(snap)).to eq([])
    end
  end

  describe 'a shaper' do
    let(:node) { 110.hz.sine.at(4).softclip(0.25, 1) }

    it 'has what went in, what came out, and the curve between them at the same instants' do
      clip = snap.parts[1]
      x = snap.window(clip.input)
      y = snap.window(clip.wave)
      expect(x.abs.max).to be_within(0.01).of(4)
      curve = clip.curve.y[clip.curve.x.ge(2.0).where[0]]
      at = (x - 2.0).abs.min_index
      expect(y[at]).to be_within(0.03).of(curve)
    end
  end

  describe 'a filter with an envelope on its cutoff' do
    let(:node) { 110.hz.saw.at(1).lp4(MB::Sound.adsr(0.005, 0.25, 0.2, 0.2) * 3500 + 150, resonance: 0.7).at(-20.db) }

    it 'folds arithmetic into the cables, and says where the cutoff goes' do
      expect(snap.parts.map(&:name)).to contain_exactly('adsr', 'saw', 'lp4')
      expect(part(:lp4).rows).to include(['cutoff', '150…3650'], ['out', '-20 dB'])
      expect(part(:lp4).curve.sweep).to match([be_within(1).of(150), be_within(5).of(3650)])
      expect(part(:adsr)).to have_attributes(slow: true, kind: :env)
      expect(part(:saw).slow).to eq(false)
    end
  end

  it 'says how far over full scale the output is' do
    expect(MB::Sound::Plot.wiring(110.hz.sine.at(2)).parts.last.over).to be_within(0.1).of(6.02)
    expect(MB::Sound::Plot.wiring(110.hz.sine.at(1)).parts.last.over).to eq(nil)
    # (inside, before a gain that brings it back, nothing clips)
    expect(MB::Sound::Plot.wiring(110.hz.sine.at(2).softclip(0.2, 0.5)).parts.filter_map(&:over)).to eq([])
  end

  describe 'a feedback loop' do
    it 'hears inside it what the loop computes' do
      [{ compensate: false }, {}].each do |opts|
        snap = MB::Sound::Plot.wiring(110.hz.saw.at(0.5).feedback(**opts) { |fb, i| (i + fb.delay(0.01, smooth: false) * 0.6).softclip(0.3, 0.9) })
        clip = snap.parts[snap.index(:softclip)]
        sum = snap.parts[snap.index(:sum)]
        echo = snap.parts[snap.index(:delay)]
        saw = snap.parts[snap.index(:saw)]
        expect(snap.cables.count(&:feedback)).to eq(1)
        w = [clip, sum, echo, saw].map { |p| snap.window(p.wave) }
        # (the shaper's input is the dry saw and the delay, as wired)
        expect((w[1] - (w[3] + w[2] * 0.6)).abs.max).to be < 1e-3
        # the delay hands back what came out 10 ms earlier (up to the
        # loop's latency, a sample or so)
        early = clip.wave[snap.at - 480...snap.at - 480 + snap.span]
        near = (-2..2).map { |k| (clip.wave[snap.at - 480 + k...snap.at - 480 + k + snap.span] - w[2]).abs.median }.min
        expect(near).to be < 0.02 * early.abs.max
      end
    end
  end

  describe 'a library instrument' do
    let(:node) { MB::Sound::L.inst.house_bass.(MB::Sound.seq(MB::Sound::A1).n1) }

    it 'shows one voice playing the clip, with its note plumbing folded away' do
      expect(snap.total).to be > 20
      expect(snap.parts.map(&:name)).to contain_exactly('saw', 'env', 'lp4', 'sine', 'sum', 'env', 'times', 'softclip')
      expect(snap.period).to be_within(0.01).of(48000 / 55.0)
      expect(part(:softclip).wave.abs.max).to be > 0.1
    end

    it 'never samples, changes, or freezes the graph itself' do
      heard = 0
      node.graph.each { |n| n.spy { heard += 1 } if n.respond_to?(:spy) && n.respond_to?(:sample) }
      before = node.to_ruby
      state = node.graph.map { |n| n.frozen? }
      snap
      expect(heard).to eq(0)
      expect(node.to_ruby).to eq(before)
      expect(node.graph.map { |n| n.frozen? }).to eq(state)
      expect { MB::Sound.bpm(MB::Sound.bpm) }.not_to raise_error
    end
  end

  it 'folds copies wired alike into one module that keeps their waves' do
    unison = MB::Sound::Plot.wiring(MB::Sound::L.inst.supersaw.(MB::Sound.seq(MB::Sound::A2).n1))
    ramp = unison.parts.find { |p| p.name == 'ramp' }
    expect(ramp.title).to eq('ramp ×7')
    expect(ramp.copies.length).to eq(6)
    # (different work wired differently stays apart)
    two = MB::Sound::Plot.wiring(110.hz.saw.lp4(300) + 110.hz.saw.lp4(300).softclip)
    expect(two.parts.map(&:title)).to include('softclip', 'sum').and satisfy { |t| t.count { |x| x.start_with?('lp4') } == 2 }
  end

  it 'gives a box with its neighbors' do
    snap = MB::Sound::Plot.wiring(MB::Sound::L.inst.house_bass.(MB::Sound.seq(MB::Sound::A1).n1))
    near = snap.near(snap.index(:lp4))
    expect(near.parts.map(&:name)).to contain_exactly('saw', 'env', 'lp4', 'sum')
    expect(near.cables.length).to eq(3)
    expect { snap.index(:lp5) }.to raise_error(ArgumentError, /did you mean "lp4"/)
  end

  it 'refuses what it cannot copy, saying why' do
    expect { MB::Sound::Plot.wiring(110.hz.saw.proc { |b| puts b; b }) }.to raise_error(MB::Sound::Plot::Wiring::CopyError)
  end
end
