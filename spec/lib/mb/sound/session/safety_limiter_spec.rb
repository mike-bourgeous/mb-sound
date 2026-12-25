# The live output's safety limiter (Session::SafetyLimiter, omnibus9).
RSpec.describe(MB::Sound::Session::SafetyLimiter, :aggregate_failures) do
  # A NullOutput that keeps what the Session wrote.
  let(:output) {
    Class.new(MB::Sound::NullOutput) {
      attr_reader :written

      def write(data)
        (@written ||= []) << data.map(&:dup)
        super
      end
    }.new(channels: 2, sleep: false)
  }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def session(**opts)
    MB::Sound::Session.new(
      master_gain: 1, output: output, transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      buffer_size: 800, realtime: false, raise_errors: true, **opts
    ).tap { |s| sessions << s }
  end

  # The written output and the returned mix of +buffers+ buffers.
  def run(s, buffers)
    mixes = Array.new(buffers) { s.process_buffer.map(&:dup) }
    [output.written.last(buffers).transpose.map { |c| SpecBuffers.join(c) }, mixes.transpose.map { |c| SpecBuffers.join(c) }]
  end

  let(:ceiling) { described_class::SAFETY_CEILING.to_f }

  it 'is on by default for realtime Sessions only' do
    expect(session.safety_limiter).to eq(false)
    rt = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: :virtual), realtime: true).tap { |s| sessions << s }
    expect(rt.safety_limiter).to eq(true)
    expect(rt.master_info).to eq('bypass (live output: a safety limiter at -1 dBFS until a master chain is set; master { it } plays the mix unprocessed)')
  end

  it 'holds the live output under -1 dBFS without a master chain, leaving the mix it returns (renders, recordings, taps) alone' do
    s = session(safety_limiter: true)
    s.add([220.hz.sine.at(2), 330.hz.sine.at(0.5)])
    written, mix = run(s, 10)
    expect(mix[0].abs.max).to be > 1.9
    expect(written.map { |c| c.abs.max }.max).to be <= ceiling + 1e-6
    expect(written[0].abs.max).to be > ceiling - 0.01
    # One gain for both channels: the quiet channel comes down as much
    expect(written[1].abs.max).to be < 0.45
  end

  it 'is bit-transparent below the ceiling, and off without safety_limiter (renders)' do
    s = session(safety_limiter: true)
    s.add([220.hz.sine.at(0.8), 330.hz.sine.at(0.5)])
    written, mix = run(s, 5)
    expect(written).to eq(mix)

    plain = session
    plain.add([2.constant, 2.constant])
    w, = run(plain, 1)
    expect(w[0].to_a.uniq).to eq([2.0])
  end

  it 'steps aside for a master chain and comes back with master nil' do
    s = session(safety_limiter: true)
    s.add([2.constant, 2.constant])
    s.master(on: :now) { |mix| mix * 1 }
    w, = run(s, 2)
    expect(w[0].to_a.uniq).to eq([2.0])
    expect(s.safety_limiting?).to eq(false)
    expect(s.master_info).not_to include('safety')

    s.master(on: :now, fade: 0)
    run(s, 2)
    w, = run(s, 2)
    expect(w[0].abs.max).to be <= ceiling + 1e-6
    expect(s.safety_limiting?).to eq(true)
    expect(s.master_info).to include('safety limiter')
  end

  it 'comes after a post-chain master gain and before the monitor trim' do
    old = MB::Sound::Session.monitor_gain
    MB::Sound::Session.monitor_gain = 0.5
    s = session(safety_limiter: true, monitor: true, master_gain_post: true)
    s.master_gain = 4
    s.add([0.5.constant, 0.5.constant])
    w, mix = run(s, 2)
    expect(mix[0][-1]).to eq(2.0)
    expect(w[0][-1]).to be_within(1e-6).of(ceiling * 0.5)
  ensure
    MB::Sound::Session.monitor_gain = old
  end

  # Until 2026-12-25 the CUE split wrote what it had mixed before the
  # limiter: from the first cue, neither MAIN nor the phones was held.
  describe 'with a cue' do
    # Everything written in +frames+ frames, in buffers of +size+.
    def written(s, frames, size: 800)
      (frames / size).times { s.process_buffer(size) }
      output.written.transpose.map { |c| SpecBuffers.join(c) }
    end

    def peaks(chans) = chans.map { |c| c[800..].abs.max }

    # An output of +n+ channels that keeps what is written.
    def wide(n) = output.class.new(channels: n, sleep: false)

    { split: [2, [0], [1]], ports: [4, [0, 1], [2, 3]] }.each do |mode, (n, main, phones)|
      context "on #{mode}" do
        let(:output) { super().class.new(channels: n, sleep: false) }

        it 'holds MAIN and the phones under the ceiling, each by its own limiter' do
          s = session(safety_limiter: true, cue_output: mode)
          s.add(220.hz.sine.at(2), name: :a)
          s.cue_player(:b, 330.hz.sine.at(3), start_time: 0)
          w = written(s, 8000)
          expect(peaks(w)).to all(be_between(ceiling - 0.01, ceiling + 1e-6))
        end

        it 'never turns the room down for a loud cue, nor the phones for a loud room' do
          s = session(safety_limiter: true, cue_output: mode)
          s.add(0.5.constant, name: :a)
          s.cue_player(:b, 4.constant, start_time: 0)
          w = written(s, 8000)
          expect(w.values_at(*main).flat_map { |c| c.to_a.uniq }.uniq).to eq([0.5])
          expect(peaks(w.values_at(*phones))).to all(be_within(1e-6).of(ceiling))

          s.add(4.constant, name: :a, on: :now)
          s.uncue
          s.cue_player(:c, 0.25.constant)
          w = written(s, 48000).map { |c| c[-800..] }
          expect(w.values_at(*main).map(&:max)).to all(be_within(1e-6).of(ceiling))
          expect(w.values_at(*phones).map(&:max)).to all(be_within(1e-4).of(0.25))
        end

        it 'still limits the phones under a master chain, which plays MAIN as it is' do
          s = session(safety_limiter: true, cue_output: mode)
          s.master(on: :now, fade: 0) { |mix| mix }
          s.add(2.constant, name: :a)
          s.cue_player(:b, 3.constant, start_time: 0)
          w = written(s, 4000)
          expect(w.values_at(*main).map { |c| c[-1] }).to all(eq(2.0))
          expect(peaks(w.values_at(*phones))).to all(be_within(1e-6).of(ceiling))
        end
      end
    end

    it 'limits the phones mix on both channels (:phones), MAIN blended in, after the :phones level' do
      s = session(safety_limiter: true, cue_output: :phones)
      s.add([0.9.constant, 0.45.constant], name: :a)
      s.cue_player(:b, 0.1.constant, start_time: 0)
      s.turn(:cue_mix, 1.0)
      s.turn(:phones, 2.0)
      w = written(s, 8000)
      expect(w[0][-1]).to be_within(1e-5).of(ceiling)
      expect(w[1][-1]).to be_within(1e-5).of(ceiling / 2) # one gain for both ears
    end

    it "doesn't change MAIN's level when the first cue splits the output, and is the same at any buffer size" do
      results = [800, 128, 50].map { |size|
        out = wide(2)
        s = session(safety_limiter: true, output: out)
        s.add([220.hz.sine.at(2), 330.hz.sine.at(1.2)], name: :a)
        s.cue_player(:b, 330.hz.saw.at(3), start_time: 1/16r) # (frame 6000)
        (16000 / size).times { s.process_buffer(size) }
        out.written.transpose.map { |c| SpecBuffers.join(c) }
      }
      alone = wide(2)
      s = session(safety_limiter: true, output: alone)
      s.add([220.hz.sine.at(2), 330.hz.sine.at(1.2)], name: :a)
      20.times { s.process_buffer(800) }
      l, r = alone.written.transpose.map { |c| SpecBuffers.join(c) }

      expect(results[0][0][0...6000]).to eq(l[0...6000])
      expect(results[0][0][6000..]).to eq(((l + r) * 0.5)[6000..])
      results.drop(1).each { |w| expect(w).to eq(results[0].map { |c| c[0...w[0].length] }) }
    end

    # (the limiter writes each span into the same buffers: a buffer of
    # several spans once played its last one over the others)
    it 'is the same at any buffer size where a buffer holds several spans (a tempo ramp), on every mode' do
      [[2, 2, :split], [2, 2, :phones], [2, 4, :ports], [1, 2, :split]].each do |channels, n, mode|
        a, b = [3200, 50].map { |size|
          out = wide(n)
          s = session(safety_limiter: true, cue_output: mode, output: out, channels: channels)
          s.add(220.hz.sine.at(0.4), name: :a, start_time: 0)
          s.cue_player(:b, 330.hz.saw.at(3), start_time: 0)
          s.change_tempo_map(150, over: 1)
          (9600 / size).times { s.process_buffer(size) }
          out.written.transpose.map { |c| SpecBuffers.join(c) }
        }
        expect(a).to eq(b), "#{channels} channels on #{mode}"
        expect(a.last.abs.max).to be_within(1e-3).of(ceiling)
      end
    end

    it 'fills an output with more channels than MAIN and the phones with silence' do
      out = wide(6)
      s = session(safety_limiter: true, output: out)
      s.add(0.5.constant, name: :a)
      s.process_buffer
      s.cue_player(:b, 0.25.constant)
      s.process_buffer
      expect(out.written.map { |w| w.map { |c| c[-1] } }).to eq([[0.5, 0.5, 0, 0, 0, 0], [0.5, 0.5, 0.25, 0.25, 0, 0]])
    end

    it 'leaves the mix that recordings and taps read alone' do
      s = session(safety_limiter: true, cue_output: :split)
      s.add(2.constant, name: :a)
      s.cue_player(:b, 3.constant, start_time: 0)
      mix = Array.new(3) { s.process_buffer }.last
      expect(mix.map { |c| c.to_a.uniq }).to eq([[2.0], [2.0]])
    end
  end
end
