require_relative '../../../../support/graph_sweep'

RSpec.describe(MB::Sound::Session::BadNumbers) do
  let(:session) {
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: 2, buffer_size: 256, realtime: false, raise_errors: true, master_gain: 1)
  }

  after { session.close }

  def in_session(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  # +count+ buffers of the mix, checked to be finite
  def mix(count)
    out = Array.new(count) { Numo::SFloat.cast(session.process_buffer.map(&:dup)) }
    expect(out).to all(satisfy { |b| b.isfinite.all? })
    out
  end

  # An expectation on one line of stderr
  def one_warning(pattern, &block)
    expect(&block).to output(/\A[^\n]*#{pattern}[^\n]*\n\z/).to_stderr
  end

  power_hint = Regexp.escape("Perhaps its `x ** 3.2`: a negative x has no such power.  `x.aabs ** 3.2` always has one, and `x * x.aabs ** 2.2` keeps x's sign.")

  it 'names the track once, keeps the others and a shared bus playing, and plays the track again when it is fixed' do
    in_session do
      MB::Sound.bus(:verb) { |i| i.reverb(:hall, mix: 1) }
      MB::Sound.track(:good, MB::Sound.seq(MB::Sound::A2).n8.loop) { |c| c.hz.saw.at(0.2) }
      MB::Sound.track(:org, MB::Sound.seq(MB::Sound::A1).n8.loop, send: { verb: 0.3 }) { |c| c.hz.sine.at(0.2) }
      MB::Sound.bg(:good)
      MB::Sound.bg(:org)
      mix(20)

      one_warning("Track :org makes numbers that aren't finite \\(NaN or infinity\\): those blocks are silent, and everything else plays on\\.  #{power_hint}") do
        MB::Sound.track(:org, MB::Sound.seq(MB::Sound::A1).n8.loop, send: { verb: 0.3 }) { |c| (c.hz.sine**3.2).chebyshev(h1: 1, h3: 0.28).at(0.2) }
        expect(mix(600).last(50).map { |b| b.abs.max }.min).to be > 0.05
      end

      MB::Sound.track(:org, MB::Sound.seq(MB::Sound::A1).n8.loop, send: { verb: 0.3 }) { |c| c.hz.sine.at(0.2) }
      MB::Sound.untrack(:good)
      expect(mix(900).last(100).map { |b| b.abs.max }.max).to be > 0.15
    end
  end

  it 'says nothing of a rehearsal, whose knobs are at numbers of its own' do
    box = session.warm_sandbox
    expect {
      box.add((-0.5.constant)**0.5, name: :rehearsed)
      expect(Numo::SFloat.cast(box.process_buffer).abs.max).to eq(0)
    }.not_to output.to_stderr
  ensure
    box&.close
  end

  it "keeps a clip's limits at 0 or above on their knobs where the code has them there" do
    limits = ->(lo, hi) { 1.constant.aclip(lo, hi).then { |n| [n.declared[:min], n.declared[:max]].compact.map { |d| r = d.param_for(n).magnitude_range; [r.begin, r.end] } } }
    expect(limits.(250, 5000)).to eq([[0, 5000]] * 2)
    expect(limits.(0, 1)).to eq([[0, 1]] * 2)
    expect(limits.(0.1, nil)).to all(eq([0, 1]))
    expect(limits.(-0.5, 0.5)).to eq([[-1, 1]] * 2)
    expect(limits.(nil, 2)).to all(eq([-2, 2]))
  end

  it 'plays silence only for the blocks that hold a bad number, on every channel' do
    bad = GraphSweep::BadNumber.new(Float::INFINITY, at: 300)
    in_session do
      MB::Sound.bg(:a, MB::Sound.stereo(0.25.constant + bad, 0.5.constant))
      blocks = nil
      one_warning('Player :a makes numbers.*Look for a power of a negative number') { blocks = mix(4) }
      expect(blocks.map { |b| [b[0, 100], b[1, 100]] }).to eq([[0.25, 0.5], [0, 0], [0.25, 0.5], [0.25, 0.5]])
    end
  end

  # (1 Hz and quality 1e-10 for them, until nan-guard-1, was a peak of 500
  # here and no message)
  it 'names a track whose filter has bad settings, silent for those blocks and never louder' do
    in_session do
      m = 3.hz.sine**1.5
      MB::Sound.bg(:a, 110.hz.saw.at(0.1).filter(:highpass, cutoff: m * 2000 + 100, quality: m * 3 + 1))
      peaks = nil
      one_warning('Player :a makes numbers.*`x \*\* 1.5`') { peaks = mix(375).map { |b| b.abs.max } }
      expect(peaks.max).to be_between(0.05, 0.5)
      expect(peaks.count(0)).to be_between(150, 225) # (half of them)
    end
  end

  it 'names a bus and the master' do
    in_session do
      MB::Sound.bus(:verb) { |i| i**1.5 }
      MB::Sound.bg(:a, 100.hz.sine.at(0.2), send: { verb: 0.5 })
      one_warning('Bus :verb makes numbers.*, and everything else plays on.*`x \*\* 1.5`') { expect(mix(20).last.abs.max).to be > 0.15 }
      one_warning('The master makes numbers.*: those blocks are silent\.  Perhaps its') do
        MB::Sound.master { |m| m**1.5 }
        mix(400) # (a bar)
      end
    end
  end

  it 'holds a level at its last value where it follows a bad number, and says so' do
    in_session do
      MB::Sound.bg(:a, 100.hz.sine.at(0.2))
      MB::Sound.knob(:k, 0.5, range: 0..1)
      MB::Sound.level(:a, :k)
      mix(5)
      session.knob(:k).follow(0.25.constant + GraphSweep::BadNumber.new(Float::NAN, at: 700), frame: session.frame)
      one_warning('Knob :k follows numbers that aren\'t finite \(NaN or infinity\), and holds its last value there') { mix(20) }
      expect(mix(10).last.abs.max).to be_within(0.005).of(0.05)
    end
  end

  it 'says it once for a track, however often it starts, until the track changes' do
    in_session do
      play = proc { MB::Sound.bg(:org); mix(400); MB::Sound.stop(:org); mix(400) }
      define = -> { MB::Sound.track(:org, MB::Sound.seq(MB::Sound::A1).n8.loop) { |c| (c.hz.sine**1.5).at(0.2) } }
      define.call
      one_warning('Track :org makes numbers') { 4.times(&play) }
      define.call
      one_warning('Track :org makes numbers') { 2.times(&play) }
    end
  end

  it 'says it once for a player started again with the same graph, and again for another' do
    in_session do
      one_warning('Player :org .*`x \*\* 1.5`') { 3.times { MB::Sound.bg(:org, (100.hz.sine**1.5).at(0.2)); mix(400) } }
      one_warning('Player :org .*`x \*\* 0.5`') { 2.times { MB::Sound.bg(:org, (100.hz.sine**0.5).at(0.2)); mix(400) } }
      one_warning('Player :b .*`x \*\* 0.5`') { MB::Sound.bg(:b, (100.hz.sine**0.5).at(0.2)); mix(400) }
    end
  end

  # (it held the value from the start of the piece, up to a buffer earlier)
  it 'holds the last good value of what a knob follows, the same at any buffer size' do
    runs = [1, 128, 367, 800].map do |size|
      knob = MB::Sound::GraphNode::Knob.new(:k, 0.5, range: 0..1)
      knob.follow(3.hz.sine**1.5, frame: 0)
      allow(knob).to receive(:warn)
      out = Numo::SFloat.zeros(24000)
      (0...24000).step(size) do |f|
        n = [size, 24000 - f].min
        out[f...(f + n)] = knob.sample(n)
      end
      out
    end
    expect(runs).to all(eq(runs[0]))
    # (3 Hz: negative from 1/6 s, where it was just above 0, to 1/3 s)
    expect(runs[0][8010...15990].to_a.minmax).to all(be_between(0, 1e-3))
    expect(runs[0][4000]).to be > 0.99
    expect(runs[0][20000]).to be > 0.99
  end

  it "keeps a bad node inside a track out of another track's duck" do
    in_session do
      MB::Sound.bg(:k, (100.hz.sine**3.2).named(:kick) * 0.5)
      MB::Sound.bg(:b, 200.hz.sine.at(0.1).duck(:k, only: :kick))
      one_warning('Player :k makes') { expect(mix(60).last(10).map { |b| b.abs.max }.max).to be > 0.005 }
    end
  end

  # What the messages say to write
  describe '.hint' do
    x = -> { 100.hz.sine }
    hint = ->(g) { MB::Sound::Session::BadNumbers.hint(g.graph) }

    # The code between backticks that a message says to write, all but the
    # first (what the graph has).
    advice = ->(text) { text.scan(/`([^`]+)`/).flatten.drop(1) }

    it 'gives only code that plays, for any power, logarithm, or division' do
      [
        *[3.2, 1.5, 1.0001, 0.9, 0.5, 0.01, -0.01, -0.5, -1, -2, -3.2, -20.5].map { |e| x.call**e },
        x.call**3.hz.lfo.at(0.5..2), x.call**3.hz.lfo.at(-2..2), x.call.aabs**3.hz.lfo.at(-2..-1), x.call.aabs**-0.5,
        x.call.log, x.call.log2, x.call.log10, x.call.aabs.log, x.call / x.call,
      ].each do |g|
        expect(g.sample(4800).isfinite.all?).to eq(false), "#{g} is finite"
        code = advice.(hint.(g))
        expect(code).not_to be_empty, "nothing to write for #{g}"
        code.each do |ruby|
          scope = TOPLEVEL_BINDING.dup
          scope.local_variable_set(:x, x.call)
          scope.local_variable_set(:y, 3.hz.lfo.at(-2..2))
          out = scope.eval(ruby).sample(48000)
          expect(out.isfinite.all?).to eq(true), "`#{ruby}` isn't finite"
          expect(out.abs.max).to be > 0.01
        end
      end
    end

    it 'words a power, a logarithm, or a division as a guess, and names nothing it does not find' do
      expect(hint.(x.call**0.5)).to eq("Perhaps its `x ** 0.5`: a negative x has no such power.  `x.aabs ** 0.5` always has one, and `x * x.aabs.aclip(1e-6, nil) ** -0.5` keeps x's sign.")
      expect(hint.(x.call**3.hz.lfo.at(1..2))).to start_with('Perhaps its `x ** y`').and include('`x.aabs.aclip(1e-3, nil) ** y`')
      expect(hint.(x.call**-1)).to start_with('Perhaps its `x ** -1`')
      expect(hint.(x.call.log)).to include('`x.aclip(1e-6, nil).log`')
      expect(hint.(x.call / 3.hz.lfo)).to include('`x / y.aclip(0.1, nil)`')
      expect(hint.(x.call**2)).to start_with('Look for')
      expect(hint.(10**(3.hz.lfo / 20))).to start_with('Look for')
    end

    it "blames a power only where its base can be negative, or 0 for a power below 0" do
      expect(hint.((x.call.aabs**2.2).log)).to start_with('Perhaps its `x.log`')
      expect(hint.((x.call.abs**2.2) / x.call)).to start_with('Perhaps its `x / y`')
      expect(hint.((3.hz.lfo.at(0..1)**2.5) * (x.call / x.call))).to start_with('Perhaps its `x / y`')
      expect(hint.(((x.call.aclip(0, nil) + 0.5)**0.5) / x.call)).to start_with('Perhaps its `x / y`')
      expect(hint.((x.call * x.call.aabs)**0.5)).to start_with('Perhaps its `x ** 0.5`')
      expect(hint.(x.call / (x.call.aabs + 0.1))).to start_with('Look for')
      expect(hint.(x.call.aclip(0.1, 2)**-0.5)).to start_with('Look for')
    end
  end

  describe '.bounds' do
    it 'finds what a graph says about its values, and holds for what it plays' do
      sine = -> { 100.hz.sine.at(1) }
      {
        sine.call.at(0..3) => [0, 3],
        sine.call.aabs => [0, Float::INFINITY],
        sine.call.clip(-0.5, 0.25) => [-0.5, 0.25],
        sine.call * 0.5 + 2 => [1.5, 2.5],
        2 - sine.call.aclip(0, 1) => [1, 2],
        sine.call * -3 => [-3, 3],
        MB::Sound::GraphNode::MapNode.at_numbers(sine.call, 1, 2) => [1, 2],
        1234.hz.sine.fm_feedback(1).at(0..1) => [-Float::INFINITY, Float::INFINITY],
        sine.call.lp1(500) => [-Float::INFINITY, Float::INFINITY],
      }.each do |node, bounds|
        expect(described_class.bounds(node)).to eq(bounds), "#{node}: #{described_class.bounds(node)}"
        out = node.sample(4800)
        expect(out.min).to be >= bounds[0] - 1e-6
        expect(out.max).to be <= bounds[1] + 1e-6
      end
    end

    it 'works a node read in many places out once' do
      x = 100.hz.sine.aabs
      40.times { x = x * 0.5 + x * x.aabs } # (2 ** 80 paths)
      expect(described_class.bounds(x)[0]).to eq(0)
    end
  end
end
