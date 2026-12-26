# The monitor trim (Session::MonitorTrim): a live-only listening gain after
# the master chain, the limiter, and the master gain, which renders,
# recordings, taps, and takes never see.
RSpec.describe(MB::Sound::Session::MonitorTrim) do
  around do |ex|
    old = MB::Sound::Session.monitor_gain
    ex.run
  ensure
    MB::Sound::Session.monitor_gain = old
  end

  # Keeps every buffer written to it.
  let(:out_class) {
    Class.new(MB::Sound::NullOutput) {
      def written = @written ||= []
      def write(data)
        written << data.map(&:dup)
        super
      end
      # (one concatenate: pairwise ones over thousands of buffers were quadratic)
      def channel(c) = Numo::SFloat.zeros(0).concatenate(*written.map { |b| b[c] })
    }
  }

  let(:keep_class) {
    Class.new {
      attr_reader :buffers
      def initialize = @buffers = []
      def write(bufs) = @buffers << bufs.map(&:dup)
      def close = nil
      def channel(c) = SpecBuffers.join(@buffers.map { |b| b[c] })
    }
  }

  let(:sessions) { [] }
  after { sessions.each(&:close) }

  def new_session(output:, monitor: nil, realtime: false, master_gain: 1)
    MB::Sound::Session.new(
      output: output, transport: MB::Sound::Sequence::Transport.new(bpm: 120), master_gain: master_gain,
      channels: 2, buffer_size: 800, realtime: realtime, raise_errors: true, monitor: monitor
    ).tap { |s| sessions << s }
  end

  def peak(a) = 20 * Math.log10(a.abs.max)

  it 'is off by default and applies only to sessions that monitor (realtime ones by default)' do
    expect(MB::Sound::Session.monitor_gain).to eq(1)
    expect(new_session(output: out_class.new(channels: 2, sleep: false)).monitor).to eq(false)
    expect(new_session(output: out_class.new(channels: 2, sleep: false), realtime: true).monitor).to eq(true)
    expect(new_session(output: out_class.new(channels: 2, sleep: false), realtime: true, monitor: false).monitor).to eq(false)
  end

  it 'scales only what is written to the output: not the returned mix, taps, or audio recordings' do
    MB::Sound::Session.monitor_gain = -6.db
    out = out_class.new(channels: 2, sleep: false)
    keep = keep_class.new
    s = new_session(output: out, monitor: true)
    tapped = []
    s.add_tap { |mix| tapped << mix[0].dup }
    s.add(100.hz.sine.at(-20.db), name: :tone, on: :now)
    s.record_audio('unused.flac', output: keep)
    mix = SpecBuffers.join(Array.new(30) { s.process_buffer(800)[0].dup })
    s.stop_recording
    s.process_buffer(800)
    s.recordings.first.wait

    expect(peak(mix)).to be_within(0.05).of(-20)
    expect(peak(out.channel(0)[0...mix.length])).to be_within(0.05).of(-26)
    expect(out.channel(0)[0...mix.length]).to eq(mix * -6.db)
    expect(peak(SpecBuffers.join(tapped))).to be_within(0.05).of(-20)
    expect(peak(keep.channel(0))).to be_within(0.05).of(-20)
  end

  it 'applies after the master chain and its limiter' do
    MB::Sound::Session.monitor_gain = -3.db
    out = out_class.new(channels: 2, sleep: false)
    s = new_session(output: out, monitor: true)
    s.master { |l, r| [l.limit(ceiling: -6.db, true_peak: false), r.limit(ceiling: -6.db, true_peak: false)] }
    s.add(100.hz.square, name: :loud, on: :now)
    mix = SpecBuffers.join(Array.new(60) { s.process_buffer(800)[0].dup })
    tail = 24000...mix.length
    expect(peak(mix[tail])).to be_within(0.2).of(-6)
    expect(peak(out.channel(0)[tail])).to be_within(0.2).of(-9)
  end

  # audio-safety-2 (2026-11-01): a +15 dB trim from the level check
  # hard-clipped the maintainer's -10 dBFS sine on the way out
  it 'only turns down: a louder request sets 0 dB with a note to raise the system volume, and full scale passes unclipped' do
    expect(MB::Sound::Session::MonitorTrim::MAX_MONITOR_GAIN).to eq(1)
    expect {
      MB::Sound::Session.monitor_gain = 6.db
    }.to output(/Monitor trim \+6\.0 dB asked: .*0 dB.*raise a track \(level :lead, 3\.db\), the mix before the master chain \(master_gain 3\.db\), or the system or audio interface volume/).to_stderr
    expect(MB::Sound::Session.monitor_gain).to eq(1)

    out = out_class.new(channels: 2, sleep: false)
    s = new_session(output: out, monitor: true)
    s.add(100.hz.sine.at(-0.1.db), name: :tone, on: :now)
    mix = nil
    expect {
      mix = SpecBuffers.join(Array.new(5) { s.process_buffer(800)[0].dup })
    }.not_to output.to_stderr
    expect(out.channel(0)[0...mix.length]).to eq(mix)
    expect(peak(mix)).to be_within(0.01).of(-0.1)
    expect(s.monitor_clips).to eq(0)
  end

  it 'leaves renders alone' do
    a = tmp_path('a.flac')
    b = tmp_path('b.flac')
    MB::Sound.render(a, 100.hz.sine.at(-20.db), seconds: 0.5)
    MB::Sound::Session.monitor_gain = -12.db
    MB::Sound.render(b, 100.hz.sine.at(-20.db), seconds: 0.5)
    expect(MB::Sound.read(b)).to eq(MB::Sound.read(a))
  end

  it 'is a console command that takes replays skip' do
    expect(MB::Sound.monitor_gain(-6.db).to_db).to be_within(1e-9).of(-6)
    expect(MB::Sound.monitor.to_db).to be_within(1e-9).of(-6)
    expect { MB::Sound.monitor_gain(40.db) }.to output(/0 dB at most/).to_stderr
    expect(MB::Sound.monitor_gain.to_db).to eq(0)
    expect { MB::Sound.monitor_gain(-1) }.to raise_error(ArgumentError, /monitor_gain: -1 .*write -1\.db/)
    expect(MB::Sound::Take::FOREGROUND).to include('monitor_gain', 'monitor')
  end

  it 'reaches foreground play (which plays through the live Session)' do
    MB::Sound::Session.monitor_gain = -6.db
    live = out_class.new(channels: 2, buffer_size: 800, sleep: :virtual) # a virtual clock: unpaced, the render thread wrote (and this kept) GBs while play waited
    MB::Sound.use_output(live)
    MB::Sound.play(100.hz.sine.at(-20.db).until(0.1), plot: false, quiet: true)
    expect(peak(live.channel(0))).to be_within(0.05).of(-26) # (beside the mix: no master gain)
  ensure
    MB::Sound::Session.default.close
    MB::Sound.use_output(nil)
    MB::Sound.rewind
  end

  # The warning couldn't fire from 2026-11-01 (the trim stopped boosting) to
  # 2026-12-25: `master { it }` over full scale clipped at the sound card, unsaid.
  describe 'the warning about live output over full scale' do
    before { MB::Sound::Session.instance_variable_set(:@monitor_warned_at, nil) }

    # A Session playing +level+ through `master { it }`, and what it writes.
    def loud(level, chain: true, **opts)
      out = out_class.new(channels: 2, sleep: false)
      s = new_session(output: out, monitor: true, **opts)
      s.master(on: :now, fade: 0) { |mix| mix } if chain
      s.add(level.constant, name: :a, on: :now)
      [s, out]
    end

    it 'says how far over, once per MONITOR_WARN_SECONDS, and writes the samples as they are' do
      s, out = loud(2)
      expect { 5.times { s.process_buffer(800) } }.to output(/\A[^\n]*Live output 6\.0 dB over full scale[^\n]*\n\z/).to_stderr
      expect(out.channel(0).to_a.uniq).to eq([2.0])
      expect(s.monitor_clips).to eq(5)
    end

    it 'measures what is written, after the listening level: a trim that brings it under full scale is quiet' do
      MB::Sound::Session.monitor_gain = -7.db
      s, = loud(2)
      expect { 5.times { s.process_buffer(800) } }.not_to output.to_stderr
      expect(s.monitor_clips).to eq(0)

      MB::Sound::Session.monitor_gain = -3.db
      expect { 5.times { s.process_buffer(800) } }.to output(/Live output 3\.0 dB over/).to_stderr
    end

    it 'names `master nil` only where that brings a limiter back' do
      s, = loud(2)
      expect { s.process_buffer(800) }.not_to output(/master nil/).to_stderr
      MB::Sound::Session.instance_variable_set(:@monitor_warned_at, nil)
      s, = loud(2)
      s.safety_limiter = true
      expect { s.process_buffer(800) }.to output(/over full scale.*`master nil` brings back/).to_stderr
    end

    it 'is quiet at full scale, under the safety limiter, and in Sessions that render' do
      s, = loud(1)
      expect { 3.times { s.process_buffer(800) } }.not_to output.to_stderr
      s, out = loud(2, chain: false)
      s.safety_limiter = true
      expect { 3.times { s.process_buffer(800) } }.not_to output.to_stderr
      expect(out.channel(0).max).to be < 1
      s, = loud(2)
      s.monitor = false
      expect { 3.times { s.process_buffer(800) } }.not_to output.to_stderr
    end
  end
end
