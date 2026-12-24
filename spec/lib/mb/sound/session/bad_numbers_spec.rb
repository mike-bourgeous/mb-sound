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

  power_hint = Regexp.escape("Its graph has `x ** 3.2`, and a negative x has no such power: write `x.aabs ** 3.2`, or `x * x.aabs ** 2.2` to keep x's sign.")

  it 'names the track once, keeps the others and a shared bus playing, and plays the track again when it is fixed' do
    in_session do
      MB::Sound.bus(:verb) { |i| i.reverb(:hall) }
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

  it 'plays silence only for the blocks that hold a bad number, on every channel' do
    bad = GraphSweep::BadNumber.new(Float::INFINITY, at: 300)
    in_session do
      MB::Sound.bg(:a, MB::Sound.stereo(0.25.constant + bad, 0.5.constant))
      blocks = nil
      one_warning('Player :a makes numbers.*Look for a power of a negative number') { blocks = mix(4) }
      expect(blocks.map { |b| [b[0, 100], b[1, 100]] }).to eq([[0.25, 0.5], [0, 0], [0.25, 0.5], [0.25, 0.5]])
    end
  end

  it 'names a bus and the master' do
    in_session do
      MB::Sound.bus(:verb) { |i| i**1.5 }
      MB::Sound.bg(:a, 100.hz.sine.at(0.2), send: { verb: 0.5 })
      one_warning('Bus :verb makes numbers.*, and everything else plays on.*`x \*\* 1.5`') { expect(mix(20).last.abs.max).to be > 0.15 }
      one_warning('The master makes numbers.*: those blocks are silent\.  Its graph') do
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

  it "keeps a bad node inside a track out of another track's duck" do
    in_session do
      MB::Sound.bg(:k, (100.hz.sine**3.2).named(:kick) * 0.5)
      MB::Sound.bg(:b, 200.hz.sine.at(0.1).duck(:k, only: :kick))
      one_warning('Player :k makes') { expect(mix(60).last(10).map { |b| b.abs.max }.max).to be > 0.005 }
    end
  end

  # What the messages say to write
  describe '.hint' do
    it 'gives code that plays' do
      x = -> { 100.hz.sine }
      [
        -> { x.call.aabs**3.2 }, -> { s = x.call; s * s.aabs**2.2 }, -> { x.call.aclip(1e-6, nil).log }, -> { x.call / x.call.aclip(1e-3, nil) },
      ].each { |g| expect(g.call.sample(4800).isfinite.all?).to eq(true) }
    end

    it 'names a power, a logarithm, or a division, and nothing it does not find' do
      hint = ->(g) { described_class.hint(g.graph) }
      expect(hint.(100.hz.sine**3.hz.lfo.at(1..2))).to include('`x.aabs ** y`')
      expect(hint.(100.hz.sine.log)).to include('`x.aclip(1e-6, nil).log`')
      expect(hint.(100.hz.sine / 3.hz.lfo)).to include('`x / y.aclip(1e-3, nil)`')
      expect(hint.(100.hz.sine**2)).to start_with('Look for')
      expect(hint.(10**(3.hz.lfo / 20))).to start_with('Look for')
    end
  end
end
