# Tests for the DSL overall, including Tone, Mixer, Multiplier
RSpec.describe(MB::Sound::GraphNode, aggregate_failures: true) do
  it 'can create a complex signal graph' do
    graph = (1.hz.asquare.at_rate(20).at(1) - 2.hz.asquare.at_rate(20).at(0.5) - 5 + 3 + 2) * 0.5.hz.asquare.at_rate(20).at(2..1) * 3 + 1
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(2.5))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(5.5))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(-3.5))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(-0.5))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(4))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(10))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(-8))
    expect(graph.sample(5)).to eq(Numo::SFloat.zeros(5).fill(-2))
  end

  it 'multiplies full-scale tones without changing their amplitudes' do
    # Oscillators default to full scale (-1..1) on either side of *
    graph = 0.hz.square.at(2) * 0.hz.square * 0.hz.square
    expect(graph.sample(100)).to eq(Numo::SFloat.zeros(100).fill(2))

    # An explicit default amplitude is kept (the old * reset it to 1)
    quiet = 0.hz.square * 0.hz.square.or_at(0.5)
    expect(quiet.sample(100)).to eq(Numo::SFloat.zeros(100).fill(0.5))
  end

  describe '#outputs and #channel_count' do
    it 'treats a single-output node as its own only output' do
      n = 1.constant
      expect(n.outputs).to eq([n])
      expect(n.channel_count).to eq(1)
    end

    it 'lists the outputs of a multi-output node' do
      l, r = [1.constant, 2.constant].reverb(:room)
      reverb = l.graph.grep(MB::Sound::GraphNode::Reverb).first
      expect(reverb.outputs).to eq([l, r])
      expect(reverb.channel_count).to eq(2)
    end
  end

  describe '#as_input' do
    # More tests in the GraphNodeInput and GraphNodeArrayMixin specs
    it 'wraps a graph in an Input with a #read method' do
      inp = 1.constant.as_input(buffer_size: 348)
      expect(inp).to respond_to(:read)
      expect(inp.buffer_size).to eq(348)
      expect(inp.read(12)).to eq([Numo::SFloat.ones(12)])
    end

    it 'can duplicate node output to fill a given number of channels' do
      inp = 1.constant.as_input(2, buffer_size: 348)
      expect(inp).to respond_to(:read)
      expect(inp.buffer_size).to eq(348)
      expect(inp.read(12)).to eq([Numo::SFloat.ones(12)] * 2)
    end
  end

  describe '#tone' do
    it 'creates tones using graph nodes as frequency value' do
      ref = 1000.hz
      test = 1000.constant.tone

      # A constant frequency advances by i * increment, a frequency node by
      # a running sum, so they round slightly differently
      expect(ref.sample(480)).to all_be_within(1e-6).of_array(test.sample(480))
    end
  end

  describe '#tee' do
    it 'returns as many branches as requested' do
      expect(1.constant.tee.count).to eq(2)
      expect(1.constant.tee(5).count).to eq(5)
    end

    it 'produces branches that yield duplicate copies of the incoming data' do
      a, b, c = 5000.hz.saw.at(2..3).tee(3)
      expect(a.sample(1)[0].round(4)).to eq(2.5)
      expect(b.sample(1)[0].round(4)).to eq(2.5)
      expect(c.sample(1)[0].round(4)).to eq(2.5)
      expect(a.sample(1)[0].round(4)).not_to eq(2.5)
      expect(b.sample(1)[0].round(4)).not_to eq(2.5)
      expect(c.sample(1)[0].round(4)).not_to eq(2.5)
    end
  end

  pending '#get_sampler'

  describe '#+' do
    it 'returns a mixer' do
      expect(1.constant + 2.constant).to be_a(MB::Sound::GraphNode::Mixer)
    end

    it 'can add two elements' do
      m = 1.constant + 2i.constant
      expect(m.sample(3)).to eq(Numo::SComplex[1+2i,1+2i,1+2i])
    end

    it 'can add the same element to itself' do
      a = 1.constant
      m = a + a
      expect(m[a]).to eq(2)
      expect(m.sample(3)).to eq(Numo::SFloat[2,2,2])
    end

    it 'can add an element repeatedly' do
      a = 1.constant
      m = a + a + a
      expect(m[a]).to eq(1)
      expect(m.sample(3)).to eq(Numo::SFloat[3,3,3])
    end
  end

  describe '#-' do
    it 'returns a mixer' do
      expect(1.constant - 2.constant).to be_a(MB::Sound::GraphNode::Mixer)
    end

    it 'can subtract the same element from itself' do
      a = 1.constant
      m = a - a
      expect(m[a]).to eq(0)
      expect(m.sample(3)).to eq(Numo::SFloat.zeros(3))
    end

    it 'can subtract an element repeatedly' do
      a = 1.constant
      m = a - a - a
      expect(m[a]).to eq(-1)
      expect(m.sample(3)).to eq(Numo::SFloat[-1,-1,-1])
    end
  end

  describe '#*' do
    let(:a) { 15.constant.at_rate(1234) }
    let(:b) { 25.constant.at_rate(2345) }
    let(:c) { 35.constant.at_rate(5432) }

    it 'creates a multiplier' do
      expect(1.constant * 2.constant).to be_a(MB::Sound::GraphNode::Multiplier)
    end

    it 'can multiply two inputs' do
      m = 2.constant * 3.constant
      expect(m.sample(2)).to eq(Numo::SFloat[6,6])
    end

    it 'can multiply more nodes without messing up prior nodes' do
      m = 2.constant * 3.constant
      m2 = m * -1.constant

      expect(m.sample(2)).to eq(Numo::SFloat[6,6])
      expect(m2.sample(2)).to eq(Numo::SFloat[-6,-6])
    end

    it 'can multiply a node by itself' do
      a = 2.constant
      m = a * a
      expect(m.sample(2)).to eq(Numo::SFloat[4,4])
    end

    it 'changes sample rates to match' do
      m = MB::Sound::GraphNode::Multiplier.new(a, b) * c

      expect(m.sample_rate).to eq(1234)
      expect(a.sample_rate).to eq(1234)
      expect(b.sample_rate).to eq(1234)
      expect(c.sample_rate).to eq(1234)
    end
  end

  describe 'proc-based arithmetic' do
    let(:nilnode) { MB::Sound::ArrayInput.new(data: Numo::SFloat[]) }
    let(:shortnode) { MB::Sound::ArrayInput.new(data: Numo::SComplex[1, 2, 3]) }
    let(:longnode) { MB::Sound::ArrayInput.new(data: Numo::DFloat[1,2,3,4,5,6,7,8,9,10]) }
    let(:emptynode) {
      nilnode.dup.tap { |n|
        allow(n).to receive(:sample).and_return(Numo::DFloat[])
      }
    }

    shared_examples_for 'an arithmetic operator' do
      it 'can operate on a graph node and a number' do
        n = 15.constant.send(operator, 5)
        expect(n.sample(10)).to eq(expected_graph_number)
      end

      it 'can operate on two graph nodes' do
        n = 15.constant.send(operator, longnode)
        expect(n.sample(10)).to eq(expected_graph_graph)
      end

      it 'can operate on a number and a graph node' do
        n = 4.send(operator, 2.constant)
        expect(n.sample(10)).to eq(expected_number_graph)
      end

      it 'returns nil for nil' do
        expect(nilnode.send(operator, shortnode).sample(3)).to eq(nil)
        expect(shortnode.send(operator, nilnode).sample(3)).to eq(nil)
      end

      it 'returns nil for empty arrays' do
        expect(emptynode.send(operator, shortnode).sample(3)).to eq(nil)
        expect(shortnode.send(operator, emptynode).sample(3)).to eq(nil)
      end

      it 'truncates short reads from self' do
        expect(shortnode.send(operator, longnode).sample(10)).to eq(expected_short_long)
      end

      it 'truncates short reads from other' do
        expect(longnode.send(operator, shortnode).sample(10)).to eq(expected_long_short)
      end

      it 'does not modify a shared input buffer', :check_shared do
        src = 3.hz.lfo.at(2) + 3
        a = src.get_sampler.send(operator, 2)
        b = src.get_sampler.send(operator, src.get_sampler)
        c = src.get_sampler
        3.times do
          ra = a.sample(480).dup
          rb = b.sample(480).dup
          rc = c.sample(480).dup
          expect(ra).to all_be_within(1e-4).of_array(rc.send(operator, 2))
          expect(rb).to all_be_within(1e-3).of_array(rc.send(operator, rc))
        end
      end
    end

    describe '#/' do
      let(:operator) { :/ }
      let(:expected_graph_number) { Numo::SFloat[*([3] * 10)] }
      let(:expected_graph_graph) { Numo::DFloat[15, 7.5, 5, 3.75, 3, 15.0 / 6, 15.0 / 7, 1.875, 15.0 / 9, 1.5] }
      let(:expected_number_graph) { Numo::SFloat[*([2] * 10)] }
      let(:expected_short_long) { Numo::SFloat[1,1,1] }
      let(:expected_long_short) { expected_short_long }

      it_behaves_like 'an arithmetic operator'
    end

    describe '#**' do
      let(:operator) { :** }
      let(:expected_graph_number) { Numo::SFloat[*([759375] * 10)] }
      let(:expected_graph_graph) { 15 ** Numo::DFloat.linspace(1, 10, 10) }
      let(:expected_number_graph) { Numo::DFloat[*([16] * 10)] }
      let(:expected_short_long) { Numo::SFloat[1, 4, 27] }
      let(:expected_long_short) { expected_short_long }

      it_behaves_like 'an arithmetic operator'
    end
  end

  describe '#log' do
    it 'takes the natural logarithm of a graph node' do
      n = Math::E.constant.log
      expect(MB::M.round(n.sample(10), 6)).to eq(Numo::SFloat.ones(10))
    end
  end

  describe '#log2' do
    it 'takes the base-2 logarithm of a graph node' do
      n = 16.constant.log2
      expect(n.sample(10)).to eq(Numo::SFloat.zeros(10).fill(4))
    end
  end

  describe '#log10' do
    it 'takes the base-10 logarithm of a graph node' do
      n = 100.constant.log10
      expect(n.sample(10)).to eq(Numo::SFloat.zeros(10).fill(2))
    end
  end

  describe '#real' do
    it 'converts complex values to real' do
      n = (5 - 3i).constant.real
      expect(n.sample(3)).to eq(Numo::SFloat[5, 5, 5])

      n = (-2 + 3i).constant.real
      expect(n.sample(3)).to eq(Numo::SFloat[-2, -2, -2])
    end

    it 'preserves real values as is' do
      n = -4.constant.real
      expect(n.sample(3)).to eq(Numo::SFloat[-4, -4, -4])
    end

    it 'returns a graph node' do
      expect(4.constant.real).to be_a(MB::Sound::GraphNode)
    end
  end

  describe '#imag' do
    it 'converts complex values to their imaginary value' do
      n = (5 - 3i).constant.imag
      expect(n.sample(3)).to eq(Numo::SFloat[-3, -3, -3])

      n = (1 + 4.25i).constant.imag
      expect(n.sample(3)).to eq(Numo::SFloat[4.25, 4.25, 4.25])
    end

    it 'turns real values into zeros' do
      n = -4.constant.imag
      expect(n.sample(3)).to eq(Numo::SFloat[0, 0, 0])
    end

    it 'returns a graph node' do
      expect(4.constant.imag).to be_a(MB::Sound::GraphNode)
    end
  end

  describe '#abs' do
    it 'converts complex values to their magnitude' do
      n = (3 - 4i).constant.abs
      expect(n.sample(3)).to eq(Numo::SFloat[5, 5, 5])

      n = (-5 + 12i).constant.abs
      expect(n.sample(3)).to eq(Numo::SFloat[13, 13, 13])
    end

    it 'takes the absolute value of real values' do
      n = -4.constant.abs
      expect(n.sample(3)).to eq(Numo::SFloat[4, 4, 4])

      n = 3.constant.abs
      expect(n.sample(3)).to eq(Numo::SFloat[3, 3, 3])
    end

    it 'returns a graph node' do
      expect(4.constant.abs).to be_a(MB::Sound::GraphNode)
    end
  end

  describe '#arg' do
    it 'converts complex values to their argument' do
      n = (1 - 1i).constant.arg
      expect(n.sample(1)).to eq(Numo::SFloat[-Math::PI / 4])

      n = (-5 + 5i).constant.arg
      expect(n.sample(2)).to eq(Numo::SFloat[Math::PI * 0.75, Math::PI * 0.75])
    end

    it 'converts the sign of real values to 0 or pi' do
      n = -4.constant.arg
      expect(n.sample(3)).to eq(Numo::SFloat[Math::PI, Math::PI, Math::PI])

      n = 3.constant.arg
      expect(n.sample(3)).to eq(Numo::SFloat[0, 0, 0])
    end

    it 'returns a graph node' do
      expect(4.constant.arg).to be_a(MB::Sound::GraphNode)
    end
  end

  context 'rounding and truncation methods' do
    let(:data) { Numo::SFloat[-1.9, -1.1, -0.7, -0.3, 0.3, 0.7, 1.1, 1.9] }
    let(:node) { MB::Sound::ArrayInput.new(data: [data]) }

    describe '#floor' do
      it 'rounds down to integers' do
        g = node.floor
        expect(g.sample(data.length)).to eq(Numo::SFloat[-2, -2, -1, -1, 0, 0, 1, 1])
      end
    end

    describe '#ceil' do
      it 'rounds up to integers' do
        g = node.ceil
        expect(g.sample(data.length)).to eq(Numo::SFloat[-1, -1, -0, -0, 1, 1, 2, 2])
      end
    end

    describe '#round' do
      it 'rounds to the nearest integer' do
        g = node.round
        expect(g.sample(data.length)).to eq(Numo::SFloat[-2, -1, -1, 0, 0, 1, 1, 2])
      end
    end
  end

  describe '#softclip' do
    it 'can apply softclipping' do
      graph = (1.hz.asquare.at_rate(20).at(10) + 9.75).asoftclip(0.5, 1)
      expect(graph.sample(10).mean).to be_between(0.5, 1.0)
      expect(graph.sample(10).mean.round(6)).to eq(-0.25)
    end
  end

  describe '#adsr' do
    it 'multiplies the node by an envelope' do
      node = 5.hz.adsr(0.5, 1, 0.25, 2)
      expect(node).to be_a(MB::Sound::GraphNode::Multiplier)
      expect(node.graph.any?(MB::Sound::Envelope)).to eq(true)

      env = node.graph.select { |s| s.is_a?(MB::Sound::Envelope) }.first
      expect(env.attack_time).to eq(0.5)
      expect(env.decay_time).to eq(1.0)
      expect(env.sustain_level).to eq(0.25)
      expect(env.release_time).to eq(2)
    end

    it 'passes options such as curves to the envelope' do
      analog = 1.constant.adsr(0.5, 1, 0.25, 2)
      swell = 1.constant.adsr(0.5, 1, 0.25, 2, curve: -30)
      expect(swell.sample(30)[-1]).to be < analog.sample(30)[-1]
    end

    it 'triggers the envelope' do
      node = 1.constant.at_rate(12345).adsr(0.00001, 0.00001, 1.0, 0.1)
      expect(node.sample(100).to_a.uniq).to eq([1])
      # Hold 0.1 s, release 0.1 s, then the end
      data = node.sample(4000)
      expect(data[2469 - 100]).to be > 0
      expect(data[2470 - 100]).to eq(0)
      expect(node.sample(100)).to eq(nil)
    end

    it 'copies the sample rate from the source node' do
      expect(500.hz.at_rate(12345).adsr(1, 1, 1, 1).sample_rate).to eq(12345)
    end
  end

  describe '#filter' do
    it 'can apply filtering' do
      graph = 400.hz.at(1).filter(400.hz.lowpass(quality: 5))
      expect(graph.sample(48000).max.round(6)).to eq(5)
    end

    it 'can create a dynamic filter' do
      graph = 500.hz.filter(:highpass, cutoff: MB::Sound.adsr(0.2, 0.0, 1.0, 0.75, hold: 0.5) * 1000 + 100, quality: MB::Sound.adsr(0.3, 0.3, 1.0, 1.0, hold: 0.7) * -5 + 6)

      # Ensure the correct types were created and stored
      expect(graph).to be_a(MB::Sound::Filter::SampleWrapper)
      expect(graph.sources[:input].original_source).to be_a(MB::Sound::Pitch)
      expect(graph.sources[:cutoff].original_source).to be_a(MB::Sound::GraphNode::Mixer)
      expect(graph.sources[:quality].original_source).to be_a(MB::Sound::GraphNode::Mixer)

      # Ensure 500Hz tone gets quieter as filter frequency rises
      attack = graph.sample(2000).abs.max
      graph.sample(14000)
      sustain = graph.sample(10000).abs.max
      expect(sustain).to be < (0.25 * attack)

      # Expect tone to get louder as frequency falls again
      graph.sample(12000)
      release = graph.sample(2000).abs.max
      expect(release).to be > (1.5 * sustain)
    end

    context 'with filter structures' do
      let(:noise) { MB::Sound.with_seed(2) { Numo::SFloat.cast(MB::Sound.noise.sample(48000)) } }
      let(:input) { MB::Sound::ArrayInput.new(data: [noise]) }

      def residual_db(a, b)
        20 * Math.log10((a - b).abs.max / b.abs.max)
      end

      it 'uses a state-variable filter by default for types and Cookbook filters' do
        expect(400.hz.saw.filter(:lowpass, cutoff: 500).base_filter).to be_a(MB::Sound::Filter::SVF)
        expect(400.hz.saw.filter(400.hz.lowpass(quality: 5)).base_filter).to be_a(MB::Sound::Filter::SVF)
        expect(400.hz.saw.filter(800).base_filter).to be_a(MB::Sound::Filter::SVF)
        expect(MB::Sound::GraphNode::FilterMethods::DEFAULT_FILTER_STRUCTURE).to eq(:svf)
      end

      it 'uses the cookbook biquad with structure: :biquad' do
        f = 400.hz.saw.filter(:lowpass, cutoff: 500, structure: :biquad)
        expect(f.base_filter).to be_a(MB::Sound::Filter::Cookbook)
        f = 400.hz.saw.filter(400.hz.lowpass(quality: 5), structure: :biquad)
        expect(f.base_filter).to be_a(MB::Sound::Filter::Cookbook)
      end

      [:lowpass, :highpass, :bandpass, :bandpass_skirt, :notch, :allpass, :peak, :lowshelf, :highshelf].each do |type|
        it "gives the biquad's static #{type} response" do
          gain = MB::Sound::Filter::SVF::GAIN_TYPES.include?(type) ? 2.0 : nil
          svf = MB::Sound::ArrayInput.new(data: [noise]).filter(type, cutoff: 900, quality: 2, gain: gain).sample(48000)
          biquad = MB::Sound::ArrayInput.new(data: [noise]).filter(type, cutoff: 900, quality: 2, gain: gain, structure: :biquad).sample(48000)
          expect(residual_db(svf, biquad)).to be < -100
        end
      end

      it 'has no DC bump when the cutoff dives quickly toward 0 Hz, unlike the biquad' do
        # tween_song's pad cutoff before it tweened in octaves: a linear
        # elastic tween from 3400 Hz to 700 Hz undershoots to -245 Hz
        peak = ->(structure) {
          MB::Sound.rewind
          cutoff = MB::Sound.tween([3400, 700], 1.bar, curve: :elastic, overshoot: 0.35, cycles: 3)
          f = 110.hz.saw.at(0.5).filter(:lowpass, cutoff: cutoff, quality: 3, structure: structure)
          200.times.map { f.sample(480).abs.max }.max
        }
        expect(peak.(nil)).to be < 1.2
        expect(peak.(:biquad)).to be > 3
      ensure
        MB::Sound.rewind
      end

      it 'takes a gain node with the SVF only' do
        gain = 0.25.hz.lfo.at(0.25..6)
        f = 110.hz.saw.filter(:peak, cutoff: 900, quality: 3, gain: gain)
        expect(f.sources[:gain]).to be_a(MB::Sound::GraphNode)
        expect(f.sample(4800).isfinite.all?).to eq(true)
        expect { 110.hz.saw.filter(:peak, cutoff: 900, gain: gain, structure: :biquad) }.to raise_error(ArgumentError, /gain/)
        # (a param or knob is its number while building: fit-patch-2)
        a = 110.hz.saw.filter(:peak, cutoff: 900, gain: 0.5.constant, structure: :biquad).sample(4800).dup
        expect(110.hz.saw.filter(:peak, cutoff: 900, gain: 0.5, structure: :biquad).sample(4800)).to eq(a)
      end

      it 'raises for unknown structures and filters without a structure' do
        expect { 110.hz.saw.filter(:lowpass, cutoff: 900, structure: :ladder) }.to raise_error(ArgumentError, /structure/)
        expect { 110.hz.saw.filter(:lp4, cutoff: 900, structure: :biquad) }.to raise_error(ArgumentError, /structure/)
        expect { 110.hz.saw.filter(MB::Sound::Filter::LinearFollower.new(sample_rate: 48000, max_rise: 100, max_fall: 50), structure: :biquad) }.to raise_error(ArgumentError, /structure/)
        expect { 110.hz.saw.filter(:bogus, cutoff: 900) }.to raise_error(ArgumentError, /type/)
      end

      it 'passes structure: through channel bundles' do
        b = MB::Sound.stereo(110.hz.saw, 220.hz.saw).filter(:lowpass, cutoff: 500, structure: :biquad)
        expect(b.outputs.map { |o| o.base_filter.class }).to eq([MB::Sound::Filter::Cookbook] * 2)
      end
    end

    # filters-acd-1 (2026-11-07)
    context 'with first-order types' do
      let(:noise) { MB::Sound.with_seed(2) { Numo::SFloat.cast(MB::Sound.noise.sample(48000)) } }
      let(:input) { MB::Sound::ArrayInput.new(data: [noise]) }

      it 'runs :lowpass1p and :highpass1p as SVFs, a cutoff number or node giving the same samples' do
        f = input.filter(:lowpass1p, cutoff: 400)
        expect(f.base_filter).to be_a(MB::Sound::Filter::SVF)
        expect(f.base_filter.filter_type).to eq(:lowpass1p)
        a = f.sample(48000).dup
        expect(MB::Sound::ArrayInput.new(data: [noise]).filter(:lowpass1p, cutoff: 400.constant).sample(48000)).to eq(a)
        expected = MB::Sound::Filter::SVF.new(:lowpass1p, 48000, 400).process(noise.dup)
        expect(a).to eq(expected)
        # the bilinear one-pole: Filter::FirstOrder's :lowpass within float32 rounding
        fo = MB::Sound::Filter::FirstOrder.new(:lowpass, 48000, 400).process(noise.dup)
        expect(20 * Math.log10((a - fo).abs.max / fo.abs.max)).to be < -100
      end

      it 'takes a moving cutoff' do
        f = 110.hz.saw.filter(:highpass1p, cutoff: 0.5.hz.lfo.at(100..4000))
        expect(f.sources[:cutoff]).to be_a(MB::Sound::GraphNode)
        expect(f.sample(4800).isfinite.all?).to eq(true)
      end

      it 'makes 6 dB/octave shelves with gain: (x + highpass1p(x) * (G - 1) for a boost)' do
        a = input.filter(:highshelf1p, cutoff: 1919, gain: 15.db).sample(48000).dup
        hp = MB::Sound::ArrayInput.new(data: [noise]).filter(:highpass1p, cutoff: 1919).sample(48000)
        b = noise + hp * (15.db.to_f - 1)
        expect(20 * Math.log10((a - b).abs.max / b.abs.max)).to be < -100
        low = MB::Sound::ArrayInput.new(data: [noise]).filter(:lowshelf1p, cutoff: 200, gain: 0.5.hz.lfo.at(0.25..4))
        expect(low.sources[:gain]).to be_a(MB::Sound::GraphNode)
        expect(low.sample(48000).isfinite.all?).to eq(true)
      end

      it 'raises for a quality, the biquad structure, or a missing shelf gain' do
        expect { 110.hz.saw.filter(:lowpass1p, cutoff: 400, quality: 2) }.to raise_error(ArgumentError, /quality/)
        expect { 110.hz.saw.filter(:lowpass1p, cutoff: 400, resonance: 0.2) }.to raise_error(ArgumentError, /quality/)
        expect { 110.hz.saw.filter(:highpass1p, cutoff: 400, structure: :biquad) }.to raise_error(ArgumentError, /SVF/)
        expect { 110.hz.saw.filter(:lowshelf1p, cutoff: 400) }.to raise_error(ArgumentError, /gain/)
      end

      it 'prints and loads back' do
        g = 110.hz.saw.filter(:lowpass1p, cutoff: 0.5.hz.lfo.at(200..800)).filter(:highshelf1p, cutoff: 3000, gain: 6.db)
        expect(g.to_ruby).to include('filter(:lowpass1p, cutoff: 0.5.hz.lfo.at(200..800))')
        expect(g.to_ruby).to include('filter(:highshelf1p, cutoff: 3000, gain: 6.db)')
        expect(MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g)).sample(800)).to eq(g.sample(800))
      end
    end

    # filters-acd-1 (2026-11-07)
    describe '#lp1 and #hp1' do
      let(:noise) { MB::Sound.with_seed(4) { Numo::SFloat.cast(MB::Sound.noise.sample(4800)) } }

      def input
        MB::Sound::ArrayInput.new(data: [noise])
      end

      it 'are filter(:lowpass1p / :highpass1p, ...), with a Pitch cutoff as its frequency and response:' do
        expect(input.lp1(800).sample(4800)).to eq(input.filter(:lowpass1p, cutoff: 800).sample(4800))
        expect(input.lp1(800.hz).sample(4800)).to eq(input.filter(:lowpass1p, cutoff: 800).sample(4800))
        expect(input.lowpass1(800).sample(4800)).to eq(input.filter(:lowpass1p, cutoff: 800).sample(4800))
        expect(input.hp1(300, response: :matched).sample(4800)).to eq(input.filter(:highpass1p, cutoff: 300, response: :matched).sample(4800))
        expect(input.highpass1(300).sample(4800)).to eq(input.filter(:highpass1p, cutoff: 300).sample(4800))
        expect(input.lp1(0.5.hz.lfo.at(200..800)).sources[:cutoff]).to be_a(MB::Sound::GraphNode)
      end

      it 'print and load back as written' do
        g = 110.hz.saw.lp1(800).hp1(0.5.hz.lfo.at(50..200), response: :matched)
        expect(g.to_ruby).to include('110.hz.saw.lp1(800).hp1(0.5.hz.lfo.at(50..200), response: :matched)')
        expect(MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g)).sample(800)).to eq(g.sample(800))
      end
    end

    # filters-acd-1 (2026-11-07)
    context 'with response: :matched' do
      it 'builds the matched SVF design' do
        f = 110.hz.saw.filter(:lowpass, cutoff: 15000, quality: 4, response: :matched)
        expect(f.base_filter.response_design).to eq(:matched)
        expect(f.base_filter.type_id).to eq(16)
        expect(110.hz.saw.filter(:lowpass, cutoff: 15000, quality: 4).base_filter.response_design).to eq(:bilinear)
        a = f.sample(4800).dup
        expect(110.hz.saw.filter(:lowpass, cutoff: 15000.constant, quality: 4, response: :matched).sample(4800)).to eq(a)
        expect(110.hz.saw.filter(:lowpass, cutoff: 15000, quality: 4).sample(4800)).not_to eq(a)
      end

      it 'takes lp4\'s resonance: on :lowpass and passes through channel bundles' do
        expect(110.hz.saw.filter(:lowpass, cutoff: 9000, resonance: 0.3, response: :matched).base_filter.response_design).to eq(:matched)
        b = MB::Sound.stereo(110.hz.saw, 220.hz.saw).filter(:highpass, cutoff: 500, response: :matched)
        expect(b.outputs.map { |o| o.base_filter.response_design }).to eq([:matched, :matched])
      end

      it 'raises for types without a matched design, the biquad, lp4, and filter objects' do
        expect { 110.hz.saw.filter(:peak, cutoff: 900, gain: 2, response: :matched) }.to raise_error(ArgumentError, /response/)
        expect { 110.hz.saw.filter(:lowshelf1p, cutoff: 900, gain: 2, response: :matched) }.to raise_error(ArgumentError, /response/)
        expect { 110.hz.saw.filter(:lowpass, cutoff: 900, structure: :biquad, response: :matched) }.to raise_error(ArgumentError, /biquad/)
        expect { 110.hz.saw.filter(:lowpass, cutoff: 900, slope: 24, response: :matched) }.to raise_error(ArgumentError, /slope/)
        expect { 110.hz.saw.filter(:lp4, cutoff: 900, response: :matched) }.to raise_error(ArgumentError, /response/)
        expect { 110.hz.saw.filter(400.hz.lowpass, response: :matched) }.to raise_error(ArgumentError, /response/)
      end

      it 'takes response: :bilinear (the default, the same samples) and raises for other values' do
        a = 110.hz.saw.filter(:lowpass, cutoff: 9000, quality: 2).sample(4800).dup
        expect(110.hz.saw.filter(:lowpass, cutoff: 9000, quality: 2, response: :bilinear).sample(4800)).to eq(a)
        expect(110.hz.saw.filter(:lowpass, cutoff: 9000, structure: :biquad, response: :bilinear).base_filter).to be_a(MB::Sound::Filter::Cookbook)
        expect { 110.hz.saw.filter(:lowpass, cutoff: 9000, response: :analog) }.to raise_error(ArgumentError, /:bilinear or :matched/)
        expect(MB::Sound::Filter::SVF::RESPONSES).to eq([:bilinear, :matched])
      end

      it 'prints and loads back' do
        g = 110.hz.saw.filter(:bandpass, cutoff: 0.5.hz.lfo.at(5000..15000), quality: 3, response: :matched)
        expect(g.to_ruby).to include('filter(:bandpass, cutoff: 0.5.hz.lfo.at(5000..15000), quality: 3, response: :matched)')
        expect(MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(g)).sample(800)).to eq(g.sample(800))
      end
    end
  end

  describe '#peq' do
    it 'builds a serial filter bank of peaks with the cookbook biquads\' response' do
      noise = MB::Sound.with_seed(4) { Numo::SFloat.cast(MB::Sound.noise.sample(24000)) }
      svf = MB::Sound::ArrayInput.new(data: [noise]).peq(200.hz => -6.db, 2000.hz => [10.db, 2])
      biquad = MB::Sound::ArrayInput.new(data: [noise]).filter(:peak, cutoff: 200, gain: -6.db, quality: MB::Sound::Filter::Cookbook.new(:peak, 48000, 200, db_gain: -6, bandwidth_oct: 1.0 / 3).quality, structure: :biquad)
        .filter(:peak, cutoff: 2000, gain: 10.db, quality: MB::Sound::Filter::Cookbook.new(:peak, 48000, 2000, db_gain: 10, bandwidth_oct: 2).quality, structure: :biquad)
      expect(svf).to be_a(MB::Sound::GraphNode::FilterBank)
      expect(svf.serial?).to eq(true)
      expect(svf.band_list.map { |b| b[:type] }).to eq([:peak, :peak])
      a = svf.sample(24000)
      b = biquad.sample(24000)
      expect(20 * Math.log10((a - b).abs.max / b.abs.max)).to be < -100
    end

    it 'gives the samples of chained SVF peaks, bit for bit' do
      noise = MB::Sound.with_seed(4) { Numo::SFloat.cast(MB::Sound.noise.sample(4800)) }
      bank = MB::Sound::ArrayInput.new(data: [noise]).peq(200.hz => -6.db, 2000.hz => [10.db, 2], 5000 => { gain: 0.5, width: 0.5 })
      # (the old peq: a FilterChain of SVFs, each filtering the buffer in place)
      svfs = [[200, -6.db, 1.0 / 3], [2000, 10.db, 2], [5000, 0.5, 0.5]].map { |f, g, bw|
        MB::Sound::Filter::SVF.new(:peak, 48000, f, db_gain: MB::Sound::Decibels.db_of(g, 'gain'), bandwidth_oct: bw)
      }
      chain = MB::Sound::ArrayInput.new(data: [noise]).filter(MB::Sound::Filter::FilterChain.new(svfs))
      expect(bank.sample(4800)).to eq(chain.sample(4800))
    end

    it 'takes typed bandwidths: Intervals as octaves, frequencies as Hz' do
      a = 100.hz.saw.peq(1000 => [6.db, 0.5]).sample(2000).dup
      expect(100.hz.saw.peq(1000 => [6.db, 6.semitones]).sample(2000)).to eq(a)
      q = 100.hz.saw.peq(1000 => [6.db, 100.hz]).band_list[0][:width]
      expect([q.mode, q.value]).to eq([:hz, 100.0])
    end

    # (omnibus19; Kez, panel 3: a moving frequency raised `to_f` on a
    # TempoNode, and an LFO Tone quietly used its own rate)
    it 'refuses a moving frequency, naming filter(:peak/:notch, cutoff: node)' do
      [3.hz.lfo.at(200..400), 1.bar.lfo.at(200..400), 300.constant].each do |f|
        expect { 100.hz.saw.peq(f => [-14.db, 0.8]) }.to raise_error(ArgumentError, /peq takes fixed frequencies.*filter\(:peak, cutoff: node.*filter\(:notch, cutoff: node/)
      end
      expect(100.hz.saw.peq(MB::Sound::A4 => -3.db, 1000 => 2.db).sample(10)).to be_a(Numo::SFloat)
    end
  end

  describe '#peq_series' do
    it 'chains peaks at the harmonics, the same as peq at those frequencies' do
      a = 110.hz.saw.peq_series(110, count: 4, gain: -6.db, width: 0.2).sample(4800).dup
      b = 110.hz.saw.peq(110 => [-6.db, 0.2], 220 => [-6.db, 0.2], 330 => [-6.db, 0.2], 440 => [-6.db, 0.2]).sample(4800)
      expect(a).to eq(b)
    end

    it 'takes per-band settings and a moving fundamental' do
      node = 110.hz.saw.peq_series(2.hz.lfo.at(100..200), count: 3, gain: MB::Sound.per_harmonic(-3.db..-12.db), width: 10.cents..40.cents)
      expect(node.band_list.map { |b| b[:width].value }).to eq([10, 25, 40].map { |c| c / 1200.0 })
      expect(node.band_list.map { |b| b[:gain].to_db.round(6) }).to eq([-3.0, -7.5, -12.0])
      expect(node.sample(800).abs.max).to be > 0.1
    end
  end

  describe '#bandpass_series' do
    it 'rings at each harmonic' do
      [440, 440.constant].each do |f0|
        imp = Numo::SFloat.zeros(48000)
        imp[0] = 1
        node = MB::Sound::ArrayInput.new(data: [imp]).bandpass_series(f0, count: 3, ratio: 1, quality: 50)
        spectrum = MB::Sound.real_fft(node.sample(48000)).abs
        peaks = [440, 880, 1320].map { |hz| spectrum[hz] }
        expect(peaks.min).to be > 10 * spectrum[660]
      end
    end

    it 'sums SVF bandpasses (within float32 rounding of the old sum of filters)' do
      noise = MB::Sound.with_seed(4) { Numo::SFloat.cast(MB::Sound.noise.sample(4800)) }
      bank = MB::Sound::ArrayInput.new(data: [noise]).bandpass_series(220, count: 5, ratio: 1.5, quality: 20).sample(4800)
      sum = Numo::DFloat.zeros(4800)
      5.times { |i| sum += MB::Sound::ArrayInput.new(data: [noise]).filter(:bandpass, cutoff: 220 * (1 + 1.5 * i), quality: 20).sample(4800) }
      expect((bank - sum).abs.max).to be < 1e-6
    end

    it 'no longer takes structure: (chain filter(..., structure: :biquad) for direct-form bands)' do
      expect { 110.hz.saw.bandpass_series(220, structure: :biquad) }.to raise_error(ArgumentError, /structure/)
      expect { 110.hz.saw.peq(200 => -3.db, structure: :biquad) }.to raise_error(ArgumentError, /structure|frequenc/)
    end
  end

  describe '#hilbert_iir' do
    it 'removes negative frequencies' do
      # Validation of indices for positive and negative frequencies
      data = MB::Sound.fft(3200.hz.at(1).sample(48000))
      expect(data[3200].abs).to be > -0.5.dB
      expect(data[-3200].abs).to be > -0.5.dB

      # Validation of suppressed negative frequency
      data = MB::Sound.fft(3200.hz.at(1).hilbert_iir.sample(48000))
      expect(data[3200].abs).to be > -0.5.dB
      expect(data[-3200].abs).to be < -40.dB
    end
  end

  describe '#named?' do
    it 'returns false before and true after a node is given a name' do
      n = 50.hz.proc {}
      # (ux-fix-2: a ProcNode's block location is its source_location, not its name)
      expect(n.source_location).to match(/graph_node_spec\.rb:\d+\z/)
      expect(n.graph_node_name).to be_nil
      expect(n.named?).to eq(false)
      n.named('test')
      expect(n.named?).to eq(true)
      expect(n.graph_node_name).to eq('test')
    end
  end

  describe '#clip' do
    # FIXME: the first sample is repeated without the with_phase option
    let(:cliposc) { 24000.hz.asquare.at(10).with_phase(0.0000001) }

    it 'can clip values to a range' do
      expect(cliposc.sample(4)).to eq(Numo::SFloat[10, -10, 10, -10])

      n = cliposc.aclip(-4.5, 2.5)
      expect(n.sample(4)).to eq(Numo::SFloat[2.5, -4.5, 2.5, -4.5])
    end

    it 'can clip without a lower bound' do
      n = cliposc.aclip(nil, 2.5)
      expect(n.sample(4)).to eq(Numo::SFloat[2.5, -10, 2.5, -10])
    end

    it 'can clip without an upper bound' do
      n = cliposc.aclip(0.5, nil)
      expect(n.sample(4)).to eq(Numo::SFloat[10, 0.5, 10, 0.5])
    end
  end

  pending '#smooth'
  pending '#clip_rate'
  pending '#multitap'
  pending '#delay'
  pending '#reverb'

  describe '#coerce' do
    it 'allows signal nodes to be preceded by numeric values in multiplication' do
      expect(5 * 5.constant).to be_a(MB::Sound::GraphNode::Multiplier)
    end

    it 'allows signal nodes to be preceded by numeric values in addition' do
      expect(5 + 5.constant).to be_a(MB::Sound::GraphNode::Mixer)
    end

    it 'allows signal nodes to be preceded by numeric values in subtraction' do
      expect(5 - 5.constant).to be_a(MB::Sound::GraphNode::Mixer)
    end
  end

  describe '#proc' do
    it 'can apply Ruby code within a signal chain' do
      graph = 0.hz.square.at(1).proc { |buf| buf * 3 }
      expect(graph.sample(10)).to eq(Numo::SFloat.new(10).fill(3))
    end

    it 'copies the source sample rate' do
      expect(1.hz.at_rate(51234).proc{}.sample_rate).to eq(51234)
    end
  end

  describe '#and_then' do
    pending 'with full-sized buffers followed by nil'
    pending 'with a short read'

    # (ux-friction-9: the maintainer's `master { it.reverb(:space).and_then }`
    # said "No sources were given", and `.and_then(L.fx.barberpole)` printed
    # a NoMethodError backtrace from inside NodeSequence)
    it 'says what goes in for nothing, a library effect, or something else, and plays what it takes' do
      sig = 220.hz.sine.until(10.0 / 48000)
      expect { sig.and_then }.to raise_error(ArgumentError, /\Aand_then plays sources after this node ends: sig\.and_then\(other_sound\).*sig\.then\(&L\.fx\.hall\)/)
      expect { sig.and_then(MB::Sound::L.fx.barberpole) }.to raise_error(ArgumentError,
        'and_then plays graph nodes after this node ends, not library entries; to run this signal through L.fx.barberpole: sig.then(&L.fx.barberpole)')
      expect { sig.and_then(MB::Sound::L.gen.beat.techno) }.to raise_error(ArgumentError, /not library entries; L\.gen\.beat\.techno is a library generator\z/)
      expect { sig.and_then(:pad) }.to raise_error(ArgumentError, /and_then plays graph nodes \(or sound arrays\) after this node ends \(got Symbol\)/)
      seq = sig.and_then(MB::Sound.silence(10.0 / 48000), Numo::SFloat.ones(5))
      out = seq.multi_sample(5, 6)
      expect(out.length).to eq(25)
      expect(out[-5..].to_a).to eq([1] * 5)
    end
  end

  describe '#multi_sample' do
    it 'does the same thing as sample if times is 1' do
      expect(123.hz.multi_sample(17, 1)).to eq(123.hz.sample(17))
    end

    it 'gives the same concatenated result as a single large sample' do
      expect(637.hz.multi_sample(5, 7)).to eq(637.hz.sample(35))
    end

    it 'raises an error if count or times are zero' do
      expect { 123.hz.multi_sample(0, 1) }.to raise_error(/Count.*positive/)
      expect { 123.hz.multi_sample(1, 0) }.to raise_error(/Times.*positive/)
    end

    it 'returns nil at end of stream' do
      expect(123.hz.until(0).multi_sample(100, 1)).to eq(nil)
    end

    it 'handles end of stream part way through concatenation' do
      result = 123.hz.until(5.0 / 48000).multi_sample(2, 10)
      expect(result.length).to eq(5)
    end
  end

  describe '#resample' do
    it 'appends a resample node' do
      expect(1.hz.resample(12000)).to be_a(MB::Sound::GraphNode::Resample)
    end

    it 'can change the resampling mode' do
      expect(1.hz.resample(15000, mode: :ruby_linear).mode).to eq(:ruby_linear)
    end

    it 'defaults to the current frequency' do
      expect(1.hz.at_rate(1515).resample.sample_rate).to eq(1515)
    end

    it 'allows changing the downstream rate later' do
      a = 1.hz.at_rate(1515)
      b = a.resample

      b.sample_rate = 5432

      expect(a.sample_rate).to eq(1515)
      expect(b.sample_rate).to eq(5432)
    end
  end

  describe '#oversample' do
    it 'changes the upstream sample rate without changing the output rate' do
      a = 15.hz.at_rate(48000)

      # The upstream rate changes when the graph first plays (or is
      # planned), once every consumer exists
      b = a.oversample(4)
      expect(a.sample_rate).to eq(48000)
      expect(b.oversample_pending).to eq(4)
      expect { b.sample(100) }.to change { a.sample_rate }.to(192000)

      expect(b).to be_a(MB::Sound::GraphNode::Resample)
      expect(b.sample_rate).to eq(48000)
    end

    context 'with nodes shared with other branches' do
      # Peak difference between two graphs over +n+ 800-sample buffers
      def diff(a, b, n = 30)
        n.times.map { (a.sample(800) - b.sample(800)).abs.max }.max
      end

      it 'keeps a node read outside the region at its rate (built in either order)' do
        [true, false].each do |region_first|
          x = 220.hz.triangle # (little above 18 kHz, where the edges' filter begins)
          if region_first
            a = (x * 0.5).oversample(2)
            b = x * 0.5
          else
            b = x * 0.5
            a = (x * 0.5).oversample(2)
          end
          mix = a - b
          out = SpecBuffers.join(20.times.map { mix.sample(800).dup })
          expect(x.sample_rate).to eq(48000)
          expect(b.sample_rate).to eq(48000)
          expect(mix.sample_rate).to eq(48000)
          # The same ramp in both, through the region's two resamplers
          expect(out.abs.max).to be < 0.002
        end
      end

      it 'runs nodes read only inside the region at the higher rate' do
        x = 220.hz.saw
        y = x * 0.5
        a = (y + y * 0.25).oversample(2) # y has two branches, both inside
        a.sample(800)
        expect(x.sample_rate).to eq(96000)
        expect(y.sample_rate).to eq(96000)
      end

      it 'moves a node read only by regions of the same rate (per-channel oversample of a bundle)' do
        q = 110.hz.saw
        l, r = MB::Sound.stereo(220.hz.saw + q, 330.hz.saw + q).oversample(2).outputs
        l.sample(800)
        r.sample(800)
        expect(q.sample_rate).to eq(96000)
        expect(q.instance_variable_get(:@internal_tee).branches.none?(&:resampled?)).to eq(true)
      end

      it 'multiplies the rates of nested regions' do
        x = 220.hz.saw
        inner = (x * 0.5).oversample(3)
        outer = (inner + 110.hz.saw).oversample(2)
        outer.sample(800)
        expect(x.sample_rate).to eq(288000)
        expect(inner.sample_rate).to eq(96000)
      end

      it 'gives two oversample regions a shared Constant at their own rate (tape_delay with one Constant per param)' do
        build = ->(shared) {
          c = 0.7.constant
          [220.hz.saw, 330.hz.saw].map { |ch|
            inp = ch.resample(mode: :libsamplerate_fastest)
            k = shared ? c : 0.7.constant
            # The shared Constant first, so the product takes its rate
            (k * inp + inp.delay(0.01) * 0.5).softclip(0.75, 0.95).oversample(2, mode: :libsamplerate_fastest)
          }
        }
        a = build.(true)
        b = build.(false)
        30.times do
          a.zip(b).each { |x, y| expect((x.sample(800) - y.sample(800)).abs.max).to eq(0) }
        end
        expect(a.map(&:sample_rate)).to eq([48000, 48000])
      end
    end

    it 'can change the resampling mode' do
      expect(15.hz.oversample(4).mode).to eq(:libsamplerate_fastest)
      expect(15.hz.oversample(4, mode: :ruby_linear).mode).to eq(:ruby_linear)
    end
  end

  describe '#spy' do
    it 'calls a block when the sample method is called' do
      b = nil
      p = ->(buf) { b = buf.dup }

      ref = 456.hz.spy(&p).sample(100)
      expect(ref.abs.max).not_to eq(0)
      expect(b).not_to equal(ref)
      expect(b).to eq(ref)
    end

    it 'can call multiple blocks' do
      b = nil
      p = ->(buf) { b = buf.dup }

      absmax = nil
      p2 = ->(buf) { absmax = buf.abs.max }

      ref = 456.hz.spy(&p).spy(&p2).sample(100)
      expect(ref.abs.max).not_to eq(0)
      expect(b).not_to equal(ref)
      expect(b).to eq(ref)
      expect(absmax).to eq(ref.abs.max)
    end

    context 'with handled spies' do
      let(:b1) { [] }
      let(:b2) { [] }
      let(:sp1) { ->(buf) { b1 << buf.dup } }
      let(:sp2) { ->(buf) { b2 << buf.dup } }
      let(:graph) { 1i.constant.spy(handle: :a, &sp1).spy(handle: :b, &sp2) }
      let(:more_spies) { graph.spy(handle: :a, &sp2) }

      it 'can notify spies with different handles' do
        expect { graph.sample(5) }.to change { b1.count }.by(1).and change { b2.count }.by(1)
      end

      it 'can notify longer lists of spies' do
        expect { more_spies.sample(5) }.to change { b1.count }.by(1).and change { b2.count }.by(2)
      end
    end

    context 'with an interval' do
      it 'calls the spy once, then waits for the interval to pass' do
        # Time.now is called once for :pre spies and once for :post spies so double the numbers
        expect(Time).to receive(:now).and_return(0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6)

        spycount = 0

        # Time.now == 0 ; last_time == -5
        node = 5.constant.spy(interval: 5) { spycount += 1 }

        # Time.now == 1 ; last_time == 1
        expect { node.sample(10) }.to change { spycount }.by(1)

        # Time.now == 2..5
        4.times do
          expect { node.sample(10) }.not_to change { spycount }
        end

        # Time.now == 6
        expect { node.sample(10) }.to change { spycount }.by(1)
      end
    end

    context 'with phase' do
      it 'calls a :pre spy with the sample count' do
        spyval = nil
        node = 42.constant.spy(phase: :pre) { |c| spyval = c }

        expect { node.sample(13) }.to change { spyval }.to(13)
      end
    end
  end

  describe '#clear_spies' do
    it 'does nothing if there are no spies' do
      expect(0.hz.clear_spies.sample(5)).to eq(Numo::SFloat.zeros(5))
    end

    it 'removes active spies' do
      b = nil
      p = ->(buf) { b = buf.dup }

      456.hz.spy(&p).clear_spies.sample(100)
      expect(b).to eq(nil)
    end

    context 'with handled spies' do
      let(:b1) { [] }
      let(:b2) { [] }
      let(:sp1) { ->(buf) { b1 << buf.dup } }
      let(:sp2) { ->(buf) { b2 << buf.dup } }
      let(:graph) { 42.constant.spy(handle: :a, &sp1).spy(handle: :b, &sp2) }

      it 'can remove spies with a specific handle' do
        graph.clear_spies(handle: :a)
        expect { graph.sample(10) }.to change { b2.count }.by(1).and(not_change { b1.count })
        expect(b1).to eq([])
        expect(b2).to eq([Numo::SFloat.zeros(10).fill(42)])
      end

      it 'can remove all handled spies' do
        graph.clear_spies
        expect { graph.sample(10) }.to not_change { b2.count }.and(not_change { b1.count })
        expect(b1).to eq([])
        expect(b2).to eq([])
      end
    end
  end

  context 'implementations' do
    context 'provide a sample_rate' do
      ObjectSpace.each_object(Class).select { |o| o.ancestors.include?(MB::Sound::GraphNode) }.each do |cl|
        example "#{cl.name} defines #sample_rate" do
          expect(cl.public_instance_methods).to include(:sample_rate)
        end
      end
    end

    context 'with #arithmetic_string' do
      it 'can return a coalesced mathematical statement' do
        q = ((1.constant + 3 + 5 + 7) * 11) / 13
        expect(q.arithmetic_string).to eq("(11 * (((1 + 3) + 5) + 7)) / 13")
      end

      pending 'unary functions when implemented'
    end
  end

  context 'graph introspection' do
    let(:a) { 50.hz.saw.named('a') }
    let(:b) { 3.hz.at(120..650).named('b') }
    let(:c) { (b * 0.01).named('c') }
    let(:d) { a.filter(:lowpass, cutoff: b, quality: c).named('d') }
    let(:e) { (d * 3).named('e') }

    describe '#graph' do
      it 'returns an ordered list of nodes in a graph without duplicates' do
        expected = [
          e,
          d,
          a,
          c,
          50,
          0.01,
          b,
          3,
          0,
        ]

        result = e.graph(include_tees: false)

        expect(result.length).to eq(expected.length)
        expect(result).to eq(expected)
      end

      it 'does not get lost in feedback loops' do
        n1 = 10.hz.named('1')
        n2 = 20.hz.named('2')
        n3 = 30.hz.named('3')

        expect(n1).to receive(:sources).at_least(3).times.and_return({input: n3})
        expect(n2).to receive(:sources).at_least(3).times.and_return({input: n1})
        expect(n3).to receive(:sources).at_least(3).times.and_return({input: n2})

        # A loop without #feedback_sources falls back to the path walk, which
        # warns when it stops following a node it keeps reaching
        expect {
          expect(n1.graph[0]).to equal(n3)
          expect(n1.graph.map(&:to_s)).to eq([n3, n2, n1].map(&:to_s))
          expect(n2.graph.map(&:to_s)).to eq([n1, n3, n2].map(&:to_s))
          expect(n3.graph.map(&:to_s)).to eq([n2, n1, n3].map(&:to_s))
        }.to output(/Possible infinite loop on .*started from/).to_stderr
      end

      # fixes-12: #graph walked every path, which grows exponentially with
      # nodes read by every lane and unison copy, and warned "Possible
      # infinite loop on MIDI sustain" hundreds of times for the jungle pad.
      it 'lists a big synth graph without warnings, each node after every node that reads it' do
        require_relative '../../../../bin/synths/jungle'
        g = MB::Sound.jungle_pad_voice(MB::Sound.seq(MB::Sound::C4).n1.notes)

        [true, false].each do |tees|
          list = nil
          expect { list = g.graph(include_tees: tees) }.not_to output.to_stderr
          expect(list.first).to equal(g)
          expect(list.length).to be > (tees ? 500 : 150)
          expect(list.uniq.length).to eq(list.length)

          pos = list.each_with_index.to_h
          list.each do |n|
            next unless n.respond_to?(:sources)

            n.sources.each_value do |s|
              s = MB::Sound::GraphNode.graph_key(s, tees)
              expect(pos.fetch(s)).to be > pos.fetch(n)
            end
          end
        end
      end

      it 'gives the order of the path walk for random graphs' do
        node = Struct.new(:id, :sources) do
          def to_s = "n#{id}"
        end
        rng = Random.new(12)
        compared = 0
        300.times do
          count = rng.rand(1..14)
          nodes = Array.new(count) { |i| node.new(i, {}) }
          nodes.each_with_index do |n, i|
            rng.rand(0..3).times do |k|
              n.sources[:"s#{k}"] = (i + 1 < count && rng.rand < 0.85) ? nodes[rng.rand(i + 1...count)] : [0, 2.0, 0.5].sample(random: rng)
            end
          end

          # Skip graphs the walk cut short (it warns then)
          walked = nil
          stderr = $stderr
          $stderr = StringIO.new
          begin
            walked = MB::Sound::GraphNode.graph_by_paths(nodes[0])
            next unless $stderr.string.empty?
          ensure
            $stderr = stderr
          end

          compared += 1
          expect(MB::Sound::GraphNode.graph(nodes[0])).to eq(walked)
        end
        expect(compared).to be > 250
      end

      pending 'when include_tees is true'
    end

    describe '#graph_edges' do
      it 'returns constant value connections for a single node' do
        expect(a.graph_edges).to eq({ 50 => Set.new([[a, :frequency]]), 0 => Set.new([[a, :phase]]) })
      end

      it 'returns connections for a simple graph' do
        expected = {
          0.01 => Set.new([[c, :constant]]),
          3 => Set.new([[b, :frequency]]),
          0 => Set.new([[b, :phase]]),
          b => Set.new([[c, :input_1]]),
        }
        expect(c.graph_edges(include_tees: false)).to eq(expected)
      end

      it 'returns connections for a more complex graph' do
        expected = {
          0 => Set.new([[a, :phase], [b, :phase]]),
          50 => Set.new([[a, :frequency]]),
          a => Set.new([[d, :input]]),
          3 => Set.new([[b, :frequency], [e, :constant]]),
          b => Set.new([[c, :input_1], [d, :cutoff]]),
          0.01 => Set.new([[c, :constant]]),
          c => Set.new([[d, :quality]]),
          d => Set.new([[e, :input_1]]),
        }
        expect(e.graph_edges(include_tees: false)).to eq(expected)
      end

      pending 'when include_tees is true'
    end

    describe '#graph_ranks' do
      it 'returns expected ordering for a simple graph' do
        a = 300.hz.sine
        m = a.adsr(0.1, 0.1, 0.6, 0.5)
        b = m.multiplicands[1]
        c = 100.hz.fm(m)
        d = c.filter(:lowpass, cutoff: 5)

        ranks = d.graph_ranks(include_tees: false)

        expect(ranks[0]).to match_array([a, b])
        expect(ranks[1]).to match_array([m])
        expect(ranks[2]).to match_array([be_a(MB::Sound::GraphNode::Mixer)])
        expect(ranks[3]).to match_array([c, be_a(MB::Sound::GraphNode::Constant), be_a(MB::Sound::GraphNode::Constant)])
        expect(ranks[4]).to match_array([d])
      end
    end

    describe '#draw' do
      it 'draws feedback edges as double lines into their slot' do
        a = Numo::SFloat.zeros(100)

        g1 = 100.hz.proc { |v| v + a }
        g2 = g1.delay(0.1).proc { |v| a[] = v }

        g1.with_feedback({ feedback_spec: g2 })

        text = g2.draw.to_s(color: :none)
        expect(text).to include('═▸feedback_spec', '╚═')
      end
    end
  end
end
