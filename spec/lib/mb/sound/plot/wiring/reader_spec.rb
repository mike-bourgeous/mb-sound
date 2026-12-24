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

  # (The review of this branch: each drew a wrong picture.)
  describe 'everyday sounds' do
    def read(node) = MB::Sound::Plot.wiring(node)
    def into(snap, i) = snap.into(i).map { |c| [snap.parts[c.from].title, c.label] }

    # The last box's wave is what the sound itself puts out from its onset.
    def expect_heard(snap, node, part: snap.parts.last)
      expect(part.wave).not_to be_nil
      played = Numo::SFloat.zeros(0)
      played = played.concatenate(node.sample(256).dup) while played.length < 8192
      from = (0..).step(256).find { |k| played[k...k + 256].abs.max > 1e-3 }
      expect((part.wave[0...4096] - played[from...from + 4096]).abs.max).to be < 1e-3
    end

    it 'draws compressors, limiters, gates, and ducks, as loud as they leave the sound' do
      comp = -> { 110.hz.saw.at(2).compress(threshold: -20.db, ratio: 4) }
      snap = read(comp.call)
      expect(snap.parts.map(&:name)).to eq(%w[saw compress])
      expect_heard(snap, comp.call)
      expect(read(110.hz.saw.limit).parts.length).to eq(2)
      expect(read(110.hz.saw.noise_gate(threshold: -30.db)).parts.length).to eq(2)
      duck = read(110.hz.saw.duck(2.hz.square))
      expect(into(duck, duck.index(:duck)).map(&:first)).to contain_exactly('saw 110 Hz', 'square 2 Hz')
    end

    it 'draws an oversampled part on the clock that is heard' do
      plain = read(110.hz.sine.at(4).softclip(0.25, 1))
      over = read(110.hz.sine.at(4).softclip(0.25, 1).oversample(4))
      step = ->(p) { (p.wave[1..] - p.wave[0...-1]).abs.max }
      expect(step.(over.parts[0])).to be_within(0.005).of(step.(plain.parts[0]))
      expect(step.(over.parts[1])).to be < 0.08
      expect(over.window(over.parts[1].wave).abs.max).to be_within(0.01).of(0.875)
    end

    it 'hears every output of a node with several, and gives a reader the one it reads' do
      pan = read(110.hz.saw.pan(0.3)).parts.last
      expect(pan.copies.length).to eq(1)
      expect(pan.copies[0].abs.max).to be > pan.wave.abs.max
      both = 110.hz.saw.pan(0.3)
      snap = read(both.left * 0.001 + both.right.softclip(0.9, 1))
      clip = snap.parts[snap.index(:softclip)]
      expect(clip.input.abs.max).to be_within(0.01).of(pan.copies[0].abs.max)
      expect(clip.curve).not_to be_nil
    end

    it 'shows the voice that plays of each of two synths' do
      one = ->(n, w) { MB::Sound.seq(n).n1.synth(voices: 4) { |v| v.hz.public_send(w) * v.amp_env } }
      snap = read(one.(MB::Sound::A1, :saw) + one.(MB::Sound::E3, :square))
      expect(snap.parts.map(&:title)).to contain_exactly('saw', 'amp_env', 'times', 'square', 'amp_env', 'times', 'sum')
      expect(snap.parts.map { |p| p.wave.abs.max }.min).to be > 0.3
    end

    it 'draws arithmetic that bends a wave, and labels what a cable adds, turns over, or silences' do
      cube = read((110.hz.sine**3).lp4(800))
      expect(cube.parts.map(&:title)).to eq(['sine 110 Hz', '**', 'lp4'])
      expect(cube.parts[1].curve.kind).to eq(:transfer)
      expect(read(1 / (110.hz.sine + 2)).parts.length).to eq(2)

      { (110.hz.sine + 0.5) => '+0.5', 110.hz.sine / 4 => '-12 dB', 110.hz.sine * -0.5 => '×-0.5', (110.hz.sine + 1) * 0.5 => '-6.02 dB +0.5' }.each do |x, label|
        snap = read(x.softclip(0.9, 1))
        expect(into(snap, 1)).to eq([['sine 110 Hz', label]])
      end
      mix = read(MB::Sound::GraphNode::Mixer.new([[110.hz.sine, 0.5], [220.hz.saw, 0.1]]))
      expect(into(mix, 2)).to contain_exactly(['sine 110 Hz', '-6.02 dB'], ['saw 220 Hz', '-20 dB'])
    end

    it 'keeps partials of different pitch and level apart' do
      snap = read(110.hz.sine + 220.hz.sine * 0.5 + 330.hz.sine * 0.25)
      expect(into(snap, 3)).to contain_exactly(['sine 110 Hz', nil], ['sine 220 Hz', '-6.02 dB'], ['sine 330 Hz', '-12 dB'])
    end

    it 'says which channel goes over full scale' do
      snap = read(MB::Sound.stereo(110.hz.sine.at(0.05).softclip(0.5, 1), 220.hz.saw.at(4).lp4(900)))
      expect(snap.parts[snap.index(:softclip)].over).to be_nil
      expect(snap.parts[snap.index(:lp4)].over).to be_within(1).of(10.3)
    end

    it 'says when a sound had not started' do
      expect(read((110.hz.saw * 0).lp4(300)).title).to match(/silent for its first 4\.\d+ s/)
    end

    it 'closes the files its copy opened' do
      opened = []
      allow(MB::Sound::FFMPEGInput).to receive(:new).and_wrap_original { |m, *a, **o| m.call(*a, **o).tap { |f| opened << f } }
      node = MB::Sound.file_input('spec/test_data/arp_a7.flac').softclip
      mine = opened.length
      closed = []
      allow_any_instance_of(MB::Sound::FFMPEGInput).to receive(:close).and_wrap_original { |m, *a| closed << m.receiver; m.call(*a) }
      read(node)
      expect(closed.map(&:__id__)).to match_array(opened.drop(mine).map(&:__id__))
      expect(closed).not_to be_empty
    ensure
      opened.first(mine.to_i).each(&:close)
    end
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
