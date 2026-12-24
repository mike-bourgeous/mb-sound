RSpec.describe(MB::Sound::Notes::ParamControl) do
  # Values checked on exact event samples (smoothing has its own spec).
  before do
    MB::Sound::Notes.control_smoothing = false
  end

  let(:ev) { MB::Sound::MIDI::Event }

  def cc(n, v, t) = ev.cc_raw(n, v, time: t)

  # A complete NRPN or RPN message at time +t+: selection, Data Entry MSB
  # and LSB (a 14-bit value).
  def nrpn(num, v14, t) = [cc(99, num >> 7, t), cc(98, num & 127, t), cc(6, v14 >> 7, t), cc(38, v14 & 127, t)]
  def rpn(num, v14, t) = [cc(101, num >> 7, t), cc(100, num & 127, t), cc(6, v14 >> 7, t), cc(38, v14 & 127, t)]

  # A Notes instance on +events+ (times in seconds), with an extra event at
  # 1000 s so the source doesn't end during the example.
  def notes_for(*events)
    MB::Sound::Notes.new(MIDIListSource.new(events.flatten, cc(119, 0, 1000r)))
  end

  # The node's output at the end of each 4800-sample buffer (0.1 s each).
  def ends(node, buffers)
    Array.new(buffers) { node.sample(4800)[-1].to_f }
  end

  # (a turned curve or end: `turn :"x/learn/curve", :exp` made every sample of
  # the mix NaN from a range starting at 0)
  it 'maps an :exp curve over a range from, to, or across 0' do
    { 0..1 => [1e-3, 1], 1..0 => [1, 1e-3], -1..1 => [-1, 1], -2..0 => [-2, -2e-3], 0..0 => [0, 0], 3..3 => [3, 3] }.each do |range, (low, high)|
      n = notes_for(nrpn(129, 0, 0.05r), nrpn(129, 16383, 0.15r), nrpn(129, 8192, 0.25r))
      node = n.nrpn(129, range: range, curve: :exp, default: range.end)
      lo, hi, mid = ends(node, 3)
      expect([lo, hi, mid]).to all(be_finite)
      expect(lo).to be_within(1e-6).of(low), range.to_s
      expect(hi).to be_within(1e-6).of(high), range.to_s
      expect(mid).to be_between(*[lo, hi].minmax)
    end
    expect(ends(notes_for.nrpn(129, range: 0..1, default: 0.7, curve: :exp), 1)[0]).to be_within(1e-6).of(0.7)
  end

  it 'follows an NRPN at full 14-bit resolution, mapped onto its range' do
    n = notes_for(nrpn(129, 8192, 0.05r), nrpn(129, 16383, 0.15r), nrpn(130, 0, 0.25r))
    out = ends(n.nrpn(129, range: 100..300), 3)
    expect(out[0]).to be_within(1e-4).of(100 + 200 * 8192 / 16383.0)
    expect(out[1]).to be_within(1e-4).of(300)
    expect(out[2]).to be_within(1e-4).of(300) # (another NRPN leaves it)
  end

  it 'starts at its default, in the range\'s units' do
    n = notes_for(nrpn(129, 0, 0.5r))
    expect(ends(n.nrpn(129, range: 100..8000, default: 800), 1)[0]).to be_within(1e-3).of(800)
    expect(ends(n.nrpn(130, range: 100..8000), 1)[0]).to eq(100)
  end

  it 'maps along a curve' do
    n = notes_for(nrpn(129, 8192, 0.05r))
    expect(ends(n.nrpn(129, range: 100..10000, curve: :exp), 1)[0]).to be_within(1).of(1000)
  end

  it 'is one node for the same NRPN by number or halves, and for cc({ nrpn: })' do
    n = notes_for(nrpn(129, 1, 0.05r))
    node = n.nrpn(129, range: 0..2)
    expect(n.nrpn([1, 1], range: 0..2)).to equal(node)
    expect(n.cc({ nrpn: 129 }, range: 0..2)).to equal(node)
    expect(node.param).to eq(MB::Sound::MIDI::ParamNumber.new(kind: :nrpn, number: 129))
  end

  it 'reads an RPN' do
    n = notes_for(rpn(0, 16383, 0.05r))
    expect(ends(n.rpn(0, range: 0..24), 1)[0]).to be_within(1e-4).of(24)
  end

  it 'reads a 14-bit controller pair through cc' do
    n = notes_for(cc(1, 64, 0.05r), cc(33, 0, 0.05r))
    expect(ends(n.cc([1, 33]), 1)[0]).to be_within(1e-4).of(8192 / 16383.0)
  end

  it 'keeps its value through reset all controllers' do
    n = notes_for(nrpn(129, 16383, 0.05r), cc(121, 0, 0.15r))
    expect(ends(n.nrpn(129), 2)).to all(be_within(1e-4).of(1.0))
  end

  it 'raises for a number out of range, naming the forms' do
    expect { notes_for.nrpn(16384) }.to raise_error(ArgumentError, /nrpn: 151/)
  end

  it "follows an NRPN and a 14-bit pair on a Session's live MIDI input (its taps)" do
    raw = ->(n, v, t) { ev.parse([0xb0, n, v], time: t) }
    events = [99, 98, 6, 38].zip([1, 1, 64, 0]).map { |n, v| raw.(n, v, 0.05r) } + [raw.(1, 32, 0.05r), raw.(33, 0, 0.05r), raw.(119, 0, 1000r)]
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    n = MB::Sound::Notes.new(s.midi_in.stream)
    nrpn = n.nrpn(129, range: 0..2)
    pair = n.cc([1, 33])
    expect(s.midi_in.param_decoder.pair?(1)).to eq(true) # (opted in through the tap)
    out = Array.new(2) { s.process_buffer(4800); [nrpn.sample(4800)[-1], pair.sample(4800)[-1]] }
    expect(out[1][0]).to be_within(1e-4).of(2 * 8192 / 16383.0)
    expect(out[1][1]).to be_within(1e-4).of(4096 / 16383.0)
  ensure
    s&.close
  end

  describe '#learn' do
    it 'learns the first NRPN moved at full resolution, not the controllers carrying it' do
      n = notes_for(nrpn(129, 16383, 0.15r), nrpn(130, 0, 0.25r), nrpn(129, 0, 0.35r))
      node = n.learn(range: 10..20)
      expect(node.learning?).to eq(true)
      out = ends(node, 4)
      expect(node.param).to eq(MB::Sound::MIDI::ParamNumber.new(kind: :nrpn, number: 129))
      expect(out).to eq([10.0, 20.0, 20.0, 10.0])
    end

    it 'learns a plain controller as itself' do
      n = notes_for(cc(74, 127, 0.05r), cc(7, 0, 0.15r))
      node = n.learn
      expect(ends(node, 2)).to eq([1.0, 1.0])
      expect(node.param).to eq(74)
    end

    it 'makes a new node each call, and learns again after learn!' do
      n = notes_for(cc(74, 127, 0.05r), cc(7, 0, 0.15r), cc(7, 127, 0.25r))
      a = n.learn
      expect(n.learn).not_to equal(a)
      ends(a, 1)
      a.learn!
      expect(ends(a, 2)).to eq([0.0, 1.0])
      expect(a.param).to eq(7)
    end
  end
end
