# Per-second levels of what a live Session plays (knobs-fx2-analytics; the
# maintainer, 2026-12-20: "lp4 drive seemed to make the output quieter;
# is that my imagination?  Might be worth adding some analytics to the
# audio ... that get saved with save_debug or debug_dump").
RSpec.describe(MB::Sound::Session::AudioStats) do
  let(:rate) { 48000 }
  let(:n) { 512 }
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:session) {
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sample_rate: rate, buffer_size: n, sleep: false),
                           transport: transport, realtime: false, buffer_size: n, master_gain: 1, raise_errors: true)
  }

  after { session.close }

  # Attaches stats without a worker thread (#drain after each buffer).
  def attach(**opts)
    stats = described_class.new(channels: 2, sample_rate: rate, buffer_size: n, worker: false, **opts)
    session.instance_variable_set(:@audio_stats, stats)
    stats
  end

  def render(seconds, stats)
    (seconds * rate).fdiv(n).ceil.times do
      session.process_buffer(n)
      stats.drain
    end
  end

  it 'measures the master and each named track per second: RMS, peak, short-term LUFS as BS.1770 reads it, tilt' do
    stats = attach
    session.add(440.hz.sine.at(-12.db), name: :sine)
    data = []
    (4 * rate / n).times do
      data << session.process_buffer(n)[0].dup
      stats.drain
    end
    rows = stats.rows
    expect(rows.length).to eq(3) # (the fourth second is still being measured)
    expect(rows.map(&:frame)).to eq([0, rate, 2 * rate])
    expect(rows.map(&:frames)).to all(eq(rate))
    expect(rows.map(&:pos)).to eq([0r, 1 / 2r, 1r]) # (1 s at 120 BPM: half a whole note)
    rms, peak, lufs, _tilt = rows.last.buses[:sine]
    expect(rows.last.buses.keys).to eq(%i[master sine])
    expect(rms).to be_within(0.05).of(-15.0) # (-12 dB peak: -15 dB RMS)
    expect(peak).to be_within(0.05).of(-12.0)

    whole = data.reduce { |a, b| a.concatenate(b) }[0...(3 * rate)]
    meter = MB::Sound::Loudness::Analyzer.new(channels: 2, sample_rate: rate)
    meter.process([whole, whole])
    expect(lufs).to be_within(0.05).of(meter.short_term)
  end

  it 'reads tilt as band levels do: about +3 dB/octave for white noise, 0 for pink, -3 for a saw' do
    tilts = { white: MB::Sound.noise(:white, seed: 1), pink: MB::Sound.noise(:pink, seed: 1), saw: 110.hz.saw }.transform_values { |g|
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sample_rate: rate, buffer_size: n, sleep: false),
                                 transport: MB::Sound::Sequence::Transport.new(bpm: 120), realtime: false, buffer_size: n, raise_errors: true)
      stats = described_class.new(channels: 2, sample_rate: rate, buffer_size: n, worker: false)
      s.instance_variable_set(:@audio_stats, stats)
      s.add(g.at(-20.db), name: :x)
      (2 * rate / n).times { s.process_buffer(n); stats.drain }
      s.close
      stats.rows.last.buses[:x][3]
    }
    expect(tilts[:white]).to be_within(0.5).of(3.0)
    expect(tilts[:pink]).to be_within(0.5).of(0.0)
    expect(tilts[:saw]).to be_within(0.5).of(-3.0)
  end

  it 'hears a track as the mix does: after its level (a -12 dB level move shows 12 dB down) and only while it sounds' do
    stats = attach
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.bg(:tone, 220.hz.triangle.at(-6.db))
      render(2, stats)
      MB::Sound.level(:tone, -12.db)
      render(2, stats)
      MB::Sound.stop(:tone)
      render(2, stats)
    end
    rows = stats.rows
    before = rows[0].buses[:tone][0]
    after = rows[3].buses[:tone][0] # (the second after the move: a fader glides)
    expect(before - after).to be_within(0.2).of(12.0)
    expect(rows.last.buses).to eq({}) # (silent seconds are left out)
  end

  it 'gives the second being measured as a partial row' do
    stats = attach
    session.add(220.hz.triangle.at(-6.db), name: :tone)
    render(1.5, stats)
    full = stats.rows
    part = stats.rows(partial: true)
    expect(part.length).to eq(full.length + 1)
    expect(part.last.frames).to be < rate
    expect(part.last.buses.keys).to eq(%i[master tone])
  end

  it 'keeps the newest rows only' do
    stats = attach(rows: 3)
    session.add(220.hz.triangle.at(-6.db), name: :tone)
    render(6, stats)
    expect(stats.rows.map(&:frame)).to eq([3, 4, 5].map { |s| s * rate })
  end

  it 'drops buffers instead of waiting when the worker falls a whole ring behind' do
    stats = attach(ring_seconds: 0.1)
    session.add(220.hz.triangle, name: :tone)
    slots = stats.stats[:slots]
    (slots + 5).times { session.process_buffer(n) }
    expect(stats.stats).to include(buffers: slots, dropped: 5, waiting: slots)
    stats.drain
    expect(stats.stats[:waiting]).to eq(0)
  end

  it 'copies on the render thread without allocating once every slot has seen the tracks' do
    stats = attach(ring_seconds: 0.2)
    d = Numo::SFloat.new(n).rand
    gain = Numo::SFloat.new(n).fill(0.5)
    mix = [Numo::SFloat.new(n).rand, Numo::SFloat.new(n).rand]
    frame = 0
    tracks = %i[a b c].freeze
    buffer = lambda {
      stats.begin_buffer(frame, n, 0r, 0)
      tracks.each { |t| stats.add(t, 0, d, frame, n, gain); stats.add(t, 1, d, frame, n, nil) }
      stats.end_buffer(mix, n)
      frame += n
    }
    (stats.stats[:slots] * 2).times { buffer.call; stats.drain }
    counts = [10, 100].map { |k|
      before = GC.stat(:total_allocated_objects)
      k.times { buffer.call }
      GC.stat(:total_allocated_objects) - before
    }
    expect(counts).to all(be <= 1) # (none per buffer: at most the measuring's own)
  end

  it 'gives the lane of a track unheard for FORGET_SECONDS to a new one, and leaves out tracks past MAX_LANES' do
    stub_const("#{described_class}::MAX_LANES", 3) # (the master and two tracks)
    stub_const("#{described_class}::FORGET_SECONDS", 0.5)
    stats = attach
    m = 480 # (seconds of whole buffers)
    d = Numo::SFloat.new(m).fill(0.25)
    mix = [d, d]
    frame = 0
    play = lambda { |seconds, tracks|
      (seconds * rate / m).times do
        stats.begin_buffer(frame, m, 0r, 0)
        tracks.each { |t| 2.times { |c| stats.add(t, c, d, frame, m, nil) } }
        stats.end_buffer(mix, m)
        stats.drain
        frame += m
      end
    }
    play.(1, %i[a b c])
    expect(stats.stats[:skipped_adds]).to be > 0 # (:c: no lane left)
    play.(1, %i[a])
    play.(1, %i[a c]) # (:b's lane, unheard for a second)
    rows = stats.rows(partial: true)
    expect(rows.map { |r| r.buses.keys }).to eq([%i[master a b], %i[master a], %i[master a c]])
    expect(rows.last.buses[:c][0, 2]).to eq(rows.last.buses[:a][0, 2]) # (a reused lane starts from zeros: the same RMS and peak)
  end

  it 'measures with its worker thread, which ends with the Session' do
    session.audio_stats = true
    stats = session.audio_stats
    session.add(220.hz.triangle.at(-6.db), name: :tone)
    (1.2 * rate / n).ceil.times { session.process_buffer(n) }
    expect(stats.rows(partial: true).first.buses.keys).to eq(%i[master tone])
    worker = stats.instance_variable_get(:@thread)
    expect(worker).to be_alive
    session.close
    expect(worker).not_to be_alive
  end

  it 'starts for realtime Sessions only while .console is set (the console sets it)' do
    out = MB::Sound::NullOutput.new(channels: 2, sample_rate: rate, buffer_size: n, sleep: :virtual)
    live = MB::Sound::Session.new(output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), buffer_size: n, raise_errors: true)
    old = described_class.console
    described_class.console = :master
    live.add(220.hz.triangle.at(-6.db), name: :tone)
    expect(live.audio_stats).to be_a(described_class)
    expect(live.audio_stats.tracks?).to eq(false)

    quiet = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sample_rate: rate, buffer_size: n, sleep: :virtual),
                                   transport: MB::Sound::Sequence::Transport.new(bpm: 120), buffer_size: n, raise_errors: true)
    described_class.console = false
    quiet.add(220.hz.triangle.at(-6.db), name: :tone)
    expect(quiet.audio_stats).to be_nil
  ensure
    described_class.console = old
    live&.close
    quiet&.close
  end

  # knobs-fx2-levels: the master alone costs the render thread about
  # 0.25% of a 256-frame buffer, every track about 1-1.7% with 8 tracks
  it 'measures the master only in the console by default; MB_SOUND_AUDIO_STATS=1 or all adds every track, 0 turns it off' do
    expect(described_class.console_mode(nil)).to eq(:master)
    expect(described_class.console_mode('')).to eq(:master)
    expect(described_class.console_mode('1')).to eq(:all)
    expect(described_class.console_mode('all')).to eq(:all)
    expect(described_class.console_mode('0')).to eq(false)
  end

  it 'leaves the tracks out with :master, and switches modes' do
    session.audio_stats = :master
    stats = session.audio_stats
    expect(stats.tracks?).to eq(false)
    session.add(220.hz.triangle.at(-6.db), name: :tone)
    (1.2 * rate / n).ceil.times { session.process_buffer(n) }
    expect(stats.rows(partial: true).map { |r| r.buses.keys }.uniq).to eq([%i[master]])
    expect(stats.stats[:skipped_adds]).to eq(0)

    session.audio_stats = true # (every track: a new AudioStats)
    expect(session.audio_stats).not_to equal(stats)
    expect(session.audio_stats.tracks?).to eq(true)
    expect(stats.closed?).to eq(true)
  end

  context 'in a take (Take#save_debug)' do
    def perform(stats)
      take = MB::Sound::Take.new(session: session)
      b = MB::Sound::Take.console_binding
      MB::Sound::Session.with_context(session: session) do
        take.line('bg :pad, 220.hz.triangle.at(-6.db)', b)
        render(2, stats)
        take.line('level :pad, -12.db', b)
        render(2, stats)
      end
      take
    end

    it 'writes each second as a `# levels` comment before the line typed after it, read back as Ruby' do
      stats = attach
      take = perform(stats)
      text = take.to_ruby(printed: true)
      lines = text.lines
      level_at = lines.index { |l| l.include?('level :pad, -12.db') }
      rows = lines.each_index.select { |i| lines[i].start_with?('  # levels ') }
      expect(rows.length).to eq(5) # (two seconds, then two more, and the next one's first buffer)
      expect(rows.count { |i| i < level_at }).to eq(2)

      read = described_class.read(text)
      expect(read.map(&:seconds)).to eq([0.0, 1.0, 2.0, 3.0, 4.0])
      expect(read.map(&:pos)).to eq([0r, 1 / 2r, 1r, 3 / 2r, 2r])
      expect(read[0].buses.keys).to eq(%i[master pad])
      expect(read[0].buses[:pad][0] - read[3].buses[:pad][0]).to be_within(0.2).of(12.0)

      # (comments: the replay is the same)
      expect(take.to_ruby.lines.grep(/# levels/)).to be_empty
      script = eval(text.sub(/\.main\(ARGV, __FILE__\)\n\z/, "\n")[/^MB::Sound::Take::Replay\.new.*/m], TOPLEVEL_BINDING) # rubocop:disable Security/Eval
      expect(script.lines.map { |l| l.code.chomp }).to eq(take.replay.lines.map { |l| l.code.chomp })
    end

    it 'writes no levels without stats' do
      take = MB::Sound::Take.new(session: session)
      expect(take.to_ruby(printed: true)).not_to include('# levels', 'Levels each second')
    end

    it 'is in debug_dump: take.rb and levels.txt' do
      stats = attach
      take = perform(stats)
      allow(MB::Sound::Take).to receive(:active).and_return(take)
      allow(MB::Sound::Session).to receive(:existing).and_return(session)
      dir = MB::Sound.debug_dump(tmp_path('dump'), quiet: true)
      expect(File.read(File.join(dir, 'take.rb'))).to include('  # levels 0.0, 0r, { master: [')
      table = File.read(File.join(dir, 'levels.txt'))
      expect(table).to match(/^\s+0\.0\s+1:1\s+pad\s+-\d/)
      expect(table.lines.grep(/ master /).length).to eq(5) # (four seconds and the next one's first buffer)
    end
  end
end
