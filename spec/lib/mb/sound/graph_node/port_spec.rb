# What crosses the edge of a container with a rate of its own (GraphNode::Port),
# and what the container takes (GraphNode::Oversampling).  In a Session, through
# random lines: spec/lib/mb/sound/session/port_fuzz_spec.rb.
RSpec.describe(MB::Sound::GraphNode::Port) do
  after { MB::Sound.rewind }

  # A node counting its frames in thousandths, so that a value says where it is.
  def ramp
    n = 0
    MB::Sound::GraphNode::ProcNode.new(0.constant) { |buf| (Numo::SFloat.new(buf.length).seq + n).tap { n += buf.length } / 1000 }
  end

  def read(node, *counts) = Numo::DFloat.cast(SpecBuffers.join(counts.map { |c| Numo::SFloat.cast(node.sample(c)) }))

  def tee(node) = node.instance_variable_get(:@internal_tee)

  def off(a, b) = (a - b).abs.max

  describe MB::Sound::GraphNode::Port::Steps do
    def through(from, to, data, sizes, how)
      steps = described_class.new(from, to)
      data = Numo::SFloat.cast(data)
      SpecBuffers.join(sizes.map { |c|
        n = steps.need(c)
        d, data = data[0...n], data[n..] if n > 0
        n > 0 ? steps.public_send(how, d, c) : Numo::SFloat.new(c).fill(steps.last).tap { steps.pass(c, 0, steps.last) }
      }).to_a
    end

    it 'holds each frame until the next, whatever sizes are read' do
      data = (1..40).to_a
      expect(through(1, 2, data, [8], :hold)).to eq([1, 1, 2, 2, 3, 3, 4, 4])
      expect(through(2, 1, data, [4], :hold)).to eq([1, 3, 5, 7])
      [[1, 2], [2, 1], [2, 3], [44_100, 96_000]].each do |from, to|
        whole = through(from, to, data, [16], :hold)
        expect(through(from, to, data, [1, 2, 1, 5, 7], :hold)).to eq(whole)
      end
    end

    it 'gives an impulse one frame, at its time or the first after' do
      expect(through(1, 2, [0, 0.5, 0, 1, 0, 0], [8], :strike)).to eq([0, 0, 0.5, 0, 0, 0, 1, 0])
      expect(through(2, 1, [0, 0.5, 0, 0, 1, 0, 0, 0], [2, 2], :strike)).to eq([0, 0.5, 1, 0])
    end
  end

  it 'says how a source crosses by what that is' do
    MB::Sound.seq(60).synth(voices: 1) { |v|
      kinds = {
        v.trigger => :strike, v.velocity => :hold, v.gate => :hold, v.amp_env => :hold, 2.hz.lfo => :hold, 2.hz.lfo * 0.3 + 0.5 => :hold, 3.constant => :hold,
        200.hz.sine => :sound, 200.hz.sine * 2.hz.lfo => :sound, v.hz.saw => :sound,
      }
      expect(kinds.keys.map { |n| described_class.kind(n) }).to eq(kinds.values)
      v.hz.sine
    }
  end

  it 'reads a number at rest as that number' do
    k = 0.1.constant
    out = (200.hz.sine * k).oversample(2)
    read(out, 800)
    dry = k.get_sampler
    port = tee(k).port([k.get_sampler], 96_000)
    port.sample(64)
    expect(port.held_value).to eq(0.1)
    expect(MB::Sound::GraphNode::Held.exact?(port)).to eq(true)
    dry.destroy
  end

  it 'takes the sound that only it reads, and leaves LFOs and what is read elsewhere at their rate' do
    own, shared, lfo = 220.hz.saw, 330.hz.sine, 2.hz.lfo
    out = ((own + shared) * lfo).oversample(4)
    dry = shared * 1
    read(out, 800)
    expect([own, shared, lfo, dry, out].map(&:sample_rate)).to eq([192_000, 48_000, 48_000, 48_000, 48_000])
    expect(tee(own).container).to be_a(MB::Sound::GraphNode::Oversampling)
    expect(tee(own).container).to equal(tee(own).container)
  end

  it 'sounds as it does without it, beside its own copy, in stereo, at any buffer size' do
    build = ->(os) {
      z = MB::Sound.seq(60, 67).n8.loop.synth(voices: 2, seed: 1) { |v| (v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 0.1)).pan(2.hz.lfo) }
      w = z * 0.5
      os ? z * 0.5 + w.oversample(2) : z * 0.5 + w
    }
    [[800] * 20, [128] * 125, [367] * 43].each do |sizes|
      a, b = [false, true].map { |os|
        outs = build.(os).outputs
        parts = sizes.map { |n| outs.map { |o| o.sample(n).dup } }
        [0, 1].map { |c| Numo::DFloat.cast(SpecBuffers.join(parts.map { |x| x[c] })) }
      }
      expect(a[0].abs.max).to be > 0.1
      expect([0, 1].map { |c| off(a[c], b[c]) }.max).to be < 1e-3
    end
  end

  it 'takes both channels of a sound or neither' do
    z = 110.hz.saw.pan(0.3)
    left = (z[0] * 1).oversample(2)
    right = z[1] * 1
    3.times { read(left, 800) && read(right, 800) }
    expect([z[0], z[1]].map(&:sample_rate)).to eq([48_000, 48_000])
  end

  # (it began where the port had read to, for the filters)
  it 'begins a reader that comes later where the sound is' do
    s = ramp
    out = (s * 1).oversample(2)
    keep = s.get_sampler
    [100, 256, 256].each { |n| read(out, n) && read(keep, n) }
    keep.destroy
    read(out, 256)
    late = s.get_sampler
    a, b = [out, late].map { |x| read(x, 256) * 1000 }
    expect(b[0].round).to eq(868)
    expect(off(a, b)).to be < 1
  end

  it 'gives a reader outside what is in it at the rate outside' do
    s = ramp
    out = (s * 1).oversample(2)
    read(out, 256)
    late = s * 1
    late.sample_rate = 48_000 # (as a Session has what it plays)
    expect([s, late].map(&:sample_rate)).to eq([96_000, 48_000])
    a = read(out, 256)
    b = read(late, 256)
    # (the ramp counts frames at 96 kHz; what is inside is 38 of them ahead, for the
    # filter, and nothing it has passed is kept)
    expect(off(a[64..] + 0.038, b[64..])).to be < 0.002
  end

  it 'gives a node in it that is made as it plays its own rate' do
    s = ramp
    out = (s * 1).oversample(2)
    read(out, 256)
    late = s.get_sampler
    late.sample_rate = 96_000
    expect(late.owner_tee).to equal(tee(s))
  end

  it 'lets go of the source once nothing reads the port' do
    s = 2.hz.lfo
    b = s.get_sampler
    b2 = s.get_sampler
    tee(s).port([b], 96_000)
    b.destroy
    expect(tee(s).branches).to eq([b2])
  end

  it 'runs nested parts at the product of their rates, whichever is asked first' do
    x = 220.hz.saw
    inner = (x * 0.5).oversample(3)
    outer = (inner + 110.hz.saw).oversample(2)
    inner.apply_oversample
    expect(x.sample_rate).to eq(144_000)
    read(outer, 800)
    expect([x, inner, outer].map(&:sample_rate)).to eq([288_000, 96_000, 48_000])
  end

  it 'leaves the graph printed as it was typed' do
    lfo = 2.hz.lfo
    n = (110.hz.saw * lfo).softclip(0.5, 1).oversample(2)
    keep = lfo * 1
    was = n.to_ruby
    read(n, 800)
    expect(n.to_ruby).to eq(was)
    expect(n.graph(include_tees: false).map(&:class)).not_to include(described_class)
    keep.sample(800)
  end

  it 'keeps a complex sound complex' do
    c = 200.hz.complex_sine.at(0.3)
    keep = c * 1
    out = (c * 1).oversample(2)
    port = nil
    2.times { read(out, 800); keep.sample(800) }
    port = tee(c).branches.filter_map(&:port).first
    d = port.sample(1600)
    expect(d).to be_a(Numo::SComplex)
    expect((d.abs[200..] - 0.3).abs.max).to be < 1e-3
  end

  it 'gives channels typed with different multipliers rates of their own' do
    a, b = 110.hz.saw, 110.hz.sine
    out = MB::Sound.channels(a, b).oversample(MB::Sound.per_channel(2, 3))
    out.outputs.each { |o| read(o, 800) }
    expect([a, b].map(&:sample_rate)).to eq([96_000, 144_000])
  end

  it 'leaves the other channel as it is where one of two is oversampled again' do
    x = MB::Sound.channels(100.hz.sine, 300.hz.sine).oversample(2)
    left = x.outputs[0]
    plain = 100.hz.sine
    expect(off(read(left, 800, 800), read(plain, 800, 800))).to be < 1e-3
    again = x.outputs[1].softclip(1.5, 2).oversample(2)
    a = 2.times.map { [read(left, 800), read(again, 800)] }
    expect(off(a[1][0], read(plain, 800, 800)[800..])).to be < 1e-3
    expect(off(a[1][1], read(300.hz.sine, 800, 800)[800..])).to be < 1e-2
  end

  describe 'in a Session' do
    def session = @session ||= MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
    def run(&) = MB::Sound::Session.with_context(session: session) { MB::Sound.instance_eval(&) }
    after { session.close }

    # (each typed after the part that took `$m`, or reads `$l`; as the second operand
    # the node itself was given the new rate, past its Tee, and the players that
    # read it changed pitch and stopped)
    {
      'a product, second' => '330.hz.saw * $m * 1e-6', 'a sum' => '($m + 1.hz.sine) * 1e-6', 'FM' => '330.hz.fm($m) * 1e-6', 'PM' => '330.hz.sine.pm($m) * 1e-6',
      'a level' => '330.hz.saw.at($m) * 1e-6', 'a cutoff' => '330.hz.saw.lp4($m * 50 + 900) * 1e-6', 'itself' => '$m', 'a pan' => '($m * 1e-6).pan($l).oversample(2)',
      'one channel' => '$r.right * 1e-6', 'a knob beside it' => '$m * knob(:k) * 1e-6', 'oversampled, with the LFO' => '($m * $l * 1e-6).oversample(2)',
      'a bounce' => '($m.bounce(0.1); 1e-9.constant)',
    }.each do |what, code|
      it "plays on as another reads what it reads: #{what}" do
        ev = ->(l) { MB::Sound::Session.with_context(session: session) { MB::Sound::Take.console_binding.eval(l) } }
        ev.('$m = 220.hz.sine; $l = 4.hz.lfo; $r = 110.hz.sine.pan(0.3); knob :k, 0.5')
        a, b = [nil, code].map { |c|
          ev.("$m = 220.hz.sine; $r = 110.hz.sine.pan(0.3); $l = 4.hz.lfo; bg :a, ($m * 0.1 + $r * 0.1).oversample(2), on: :now; bg :c, $l * 0.1, on: :now")
          20.times { session.process_buffer }
          c == '$m' ? ev.('bg :b, $m, on: :now; level :b, -120.db') : ev.("bg :b, #{c}, on: :now") if c
          out = Numo::DFloat.cast(SpecBuffers.join(Array.new(250) { session.process_buffer[0].dup }))
          expect(session.players.keys).to include(:a, :c)
          out
        }
        # (each run has nodes of its own, from their start)
        expect((a - b).abs.max).to be < 1e-3
      end
    end

    # (one side was asked again before the other, which missed those frames: 0.20 off
    # in a sound of 0.08)
    {
      'a gain between' => 'y = z * 0.5; y + yOS', 'one side only' => 'y = z * 0.5; y + channels(y.leftOS, y.right)', 'a chorus' => 'y = z.mono.chorus; y * 0.5 + (y * 0.5)OS',
      'an echo' => 'y = z.ping_pong(0.1); y * 0.5 + (y * 0.5)OS', 'a compressor' => 'y = z.compress; y * 0.5 + (y * 0.5)OS', 'a reverb' => 'y = z.reverb(:room, mix: 0.3); y * 0.5 + (y * 0.5)OS',
    }.each do |what, code|
      it "gives both sides of a stereo sound all of their frames: #{what}" do
        play = ->(effect) {
          s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256, raise_errors: true)
          MB::Sound.seed(1)
          MB::Sound.rewind
          MB::Sound::Session.with_context(session: s) {
            MB::Sound::Take.console_binding.eval("track(:x, seq(C3, G3).n8.loop) { |c| z = c.synth(voices: 2, seed: 3) { |v| (v.hz.saw.lp4(500) * v.amp_env(0.02, 0.1, 0.6, 0.1)).pan(0.3) }; #{code.gsub('OS', effect)} }; bg :x, on: :now")
          }
          b = Array.new(80) { s.process_buffer.map(&:dup) }
          s.close
          [0, 1].map { |c| Numo::DFloat.cast(SpecBuffers.join(b.map { |x| x[c] })) }
        }
        plain = play.('')
        ['.oversample(2)', '.resample(96000).resample(48000)', '.with_buffer(300)'].each { |effect|
          expect(play.(effect).zip(plain).map { |a, b| (a - b).abs.max / plain[0].abs.max }.max).to be < 2e-3, effect
        }
      end
    end

    # (each line typed again read the last one's way out, through one more port)
    it 'reads a sound of the set as directly after its line is typed many times' do
      ev = ->(l) { MB::Sound::Session.with_context(session: session) { MB::Sound::Take.console_binding.eval(l) } }
      ev.('$m = 220.hz.sine')
      ports = [2, 2, 2, 3, 2, 3].map { |x|
        ev.("bg :a, ($m * 0.3).oversample(#{x}), on: :now")
        40.times { session.process_buffer }
        out = Numo::DFloat.cast(SpecBuffers.join(Array.new(100) { session.process_buffer[0].dup }))
        expect(((out[0...-1] <= 0) & (out[1..] > 0)).count * 48_000.0 / out.length).to be_within(2).of(220)
        n = session.instance_variable_get(:@players).each_value.find { |pl| pl.name == :a && pl.current? }.input.nodes[0]
        n.graph(include_tees: true).grep(described_class).length
      }
      expect(ports.max).to be <= 1
    end

    # (19 frames, 0.4 ms, further on each time: where the last one had read to)
    it 'begins a line typed again where the sound it took is heard' do
      ev = ->(l) { MB::Sound::Session.with_context(session: session) { MB::Sound::Take.console_binding.eval(l) } }
      ev.('$y = 1.hz.ramp.pan(0.0)')
      ev.('bg :r, channels(0.constant, $y.right), on: :now')
      late = Array.new(4) {
        ev.('bg :l, channels($y.left.oversample(2), 0.constant), on: :now')
        l, r = Array.new(170) { session.process_buffer.map(&:dup) }.last
        (l[100] - r[100]) / ((r[-1] - r[0]) / (r.length - 1))
      }
      expect(late).to all(be_within(0.2).of(0))
    end

    it 'keeps a shared LFO at its rate as voices join a synth in `.oversample`' do
      l = 2.hz.lfo
      s = nil
      run {
        track(:x, seq(60, 64, 67).n8.loop) { |c| s = c.synth(voices: 2, seed: 1) { |v| v.hz.sine * (l * 0.3 + 0.5) * v.amp_env(0.01, 0.1, 0.5, 0.1) }; s.oversample(2) }
        bg :x, on: :now
        bg :y, l * 0.1, on: :now
      }
      50.times { session.process_buffer }
      run { turn :"x/voices", 5 }
      400.times { session.process_buffer }
      expect(l.sample_rate).to eq(48_000)
      expect(session.players.keys).to contain_exactly(:x, :y)
      expect(s.voice_list.length).to be >= 5
    end
  end
end
