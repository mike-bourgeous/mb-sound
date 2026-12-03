require_relative '../../../../support/pitch_track'

RSpec.describe(MB::Sound::GraphNode::LoopPlayer::Restretch) do
  let(:lp) { MB::Sound::GraphNode::LoopPlayer }

  # A held saw chord, one second: 2 beats at 120 BPM
  let(:loop) {
    i = Numo::DFloat.new(48000).seq / 48000
    x = [110.0, 164.8].sum { |f| (1..20).sum { |k| Numo::NMath.sin(i * (2 * Math::PI * f * k)) / k } } * 0.2
    MB::Sound::Sample[Numo::SFloat.cast(x), bpm: 120, beats: 2]
  }

  # A held 220 Hz saw (20 harmonics), one second, for pitch tracking
  let(:saw) {
    i = Numo::DFloat.new(48000).seq / 48000
    x = (1..20).sum { |k| Numo::NMath.sin(i * (2 * Math::PI * 220 * k)) / k } * 0.3
    MB::Sound::Sample[Numo::SFloat.cast(x), bpm: 120, beats: 2]
  }

  after { described_class.simulate = nil }

  # +frames+ of +player+ in +size+-frame buffers, the transport moved to
  # +bpm+ after +change+ frames.
  def render(player, transport, frames, change: nil, bpm: nil, size: 800)
    out = []
    done = 0
    while done < frames
      transport.bpm = bpm if change && done == change
      n = [size, frames - done, change && done < change ? change - done : size].min
      out << player.sample(n).dup
      done += n
    end
    SpecBuffers.join(out)
  end

  def player(transport, sample = loop, **stretch)
    lp.new(sample, stretch: { mode: :spectral }.merge(stretch), transport: transport)
  end

  # The fundamental's frequency per 20 ms of +y+ (the saw's harmonics
  # dropped), from +from+ frames (the last 20 ms left out: the analytic
  # signal's edge).
  def pitches(y, from)
    ticks = (y.length - from) / 960 - 1
    PitchTrack.per_tick(y[from..], 960, ticks, cutoff: 330.0)
  end

  def rms(x) = Math.sqrt((Numo::DFloat.cast(x)**2).mean)

  # The most frames the drift onto a new stretch can take (Retime).
  let(:drift_frames) {
    reach = (lp::Retime::REACH * 2048).round
    (reach / (2 ** (lp::Retime::DRIFT / 1200.0) - 1)).ceil + 2048
  }

  it 'makes stretches at once without a live render thread, moving to each without a click or a glide (offline renders)' do
    expect(described_class.background?).to eq(false)
    t = MB::Sound::Sequence::Transport.new(bpm: 120)
    p = player(t)
    expect(described_class).not_to receive(:submit)
    frames = 1600 + drift_frames + 4800
    y = render(p, t, frames, change: 1600, bpm: 100)
    # (once the drift closed: the new stretch at the loop's place)
    s = loop.stretch(1.2, mode: :spectral, wrap: true).data(0)
    tail = (frames - 4800)...frames
    expect(y[tail]).to eq(s[Numo::Int64.new(4800).seq(320 + tail.first) % s.length])
    # (stretches for two tempos have unrelated phases: the hard switch
    # offline renders made clicked, stretch-attacks-1)
    steady = y[0...1600].diff.abs.max
    expect(y[1500...6000].diff.abs.max).to be < 1.5 * steady
  end

  it 'keeps the pitch through an offline tempo change, the same at any buffer size' do
    t = MB::Sound::Sequence::Transport.new(bpm: 120)
    y = render(player(t, saw), t, 48000, change: 9600, bpm: 100)
    f = pitches(y, 4800)
    expect(f.compact.length).to eq(f.length)
    f.each_with_index { |hz, i| expect(PitchTrack.cents(220, hz).abs).to be < 6, "tick #{i}: #{hz.round(2)} Hz" }

    slow_tier([367, 128]).each do |size|
      u = MB::Sound::Sequence::Transport.new(bpm: 120)
      z = render(player(u, saw), u, 48000, change: 9600, bpm: 100, size: size)
      expect(rms(z - y)).to be < 1e-4 * rms(y), "#{size}-frame buffers"
    end
  end

  [:hold, :slice, :coarse].each do |interim|
    it "keeps the pitch through a live tempo change with interim: #{interim.inspect} and the move to the new stretch" do
      described_class.simulate = { interim: 0.05, full: 0.3 }
      t = MB::Sound::Sequence::Transport.new(bpm: 120)
      y = render(player(t, saw, interim: interim), t, 48000 + 9600, change: 9600, bpm: 100)
      f = pitches(y, 4800)
      # (the slice interim's repeats cross out of phase on a held tone:
      # the level dips almost to nothing in some 20 ms, which aren't
      # measured; its pitch stays)
      expect(f.compact.length).to be >= f.length - (interim == :slice ? 3 : 0)
      f.each_with_index { |hz, i| expect(PitchTrack.cents(220, hz).abs).to be < 6, "tick #{i}: #{hz.round(2)} Hz" if hz }
    end
  end

  it 'moves the pitch with the tempo until the new stretch with interim: :varispeed (opt-in)' do
    described_class.simulate = { interim: 0.0, full: 0.3 }
    t = MB::Sound::Sequence::Transport.new(bpm: 120)
    y = render(player(t, saw, interim: :varispeed), t, 9600 + 14400, change: 9600, bpm: 100)
    f = pitches(y[9600...(9600 + 12000)], 0)
    expect(f[1..10].map { |hz| PitchTrack.cents(220, hz) }).to all(be_within(5).of(1200 * Math.log2(100 / 120.0)))
  end

  it 'plays the stretch it was playing at the new tempo, then the interim, then the new stretch, when simulated as live' do
    described_class.simulate = { interim: 0.02, full: 0.2 }
    a = MB::Sound::Sequence::Transport.new(bpm: 120)
    live = render(player(a, interim: :slice), a, 48000 + drift_frames, change: 9600, bpm: 100)

    # References: the same timeline through a player that makes each
    # stretch at once
    described_class.simulate = nil
    b = MB::Sound::Sequence::Transport.new(bpm: 120)
    full = render(player(b), b, 48000 + drift_frames, change: 9600, bpm: 100)

    expect(live[0...9600]).to eq(full[0...9600])
    # (the hold, the interim, and the full stretch differ, but nothing
    # clicks)
    expect(live[9600...20000]).not_to eq(full[9600...20000])
    steady = full[0...9600].diff.abs.max
    expect(live[9500...(19200 + 9600)].diff.abs.max).to be < 2.5 * steady
    # (once the drift onto the full stretch closed: the full stretch)
    tail = (48000 + drift_frames - 4800)...(48000 + drift_frames)
    expect(live[tail]).to eq(full[tail])
  end

  it 'chooses the same grain places for every channel from their mix' do
    # (held on the unstretched sample: re-timed reads are linear in the
    # data, so the channels' outputs add up to the output of their mix
    # only if every channel's player chose the same places)
    i = Numo::DFloat.new(48000).seq / 48000
    l = Numo::SFloat.cast((1..10).sum { |k| Numo::NMath.sin(i * (2 * Math::PI * 110 * k)) / k } * 0.3)
    r = Numo::SFloat.cast(Numo::NMath.sin(i * (2 * Math::PI * 329.6)) * 0.3 + Numo::NMath.sin(i * (2 * Math::PI * 37)) * 0.2)
    stereo = MB::Sound::Sample[[l, r], bpm: 120, beats: 2]
    mono = MB::Sound::Sample[[(l + r) * 0.5], bpm: 120, beats: 2]
    described_class.simulate = { full: 10.0 }
    outs = [[stereo, 0], [stereo, 1], [mono, 0]].map { |s, c|
      t = MB::Sound::Sequence::Transport.new(bpm: 120)
      render(lp.new(s, channel: c, stretch: { mode: :spectral, interim: :hold }, transport: t), t, 24000, change: 4800, bpm: 105)
    }
    mix = (outs[0] + outs[1]) * 0.5
    expect(rms(mix - outs[2])).to be < 1e-5 * rms(outs[2])
  end

  it 'holds the stretch made for the tempo nearest' do
    described_class.simulate = { interim: 0.0, full: 10.0 }
    t = MB::Sound::Sequence::Transport.new(bpm: 120)
    p = player(t)
    p.prepare(100)
    render(p, t, 2400, change: 800, bpm: 101)
    near = p.send(:stretched, p.send(:ratio_for, MB::Sound::Sequence::TempoMap.whole_notes_per_second(100)))
    expect(p.instance_variable_get(:@playing)).to equal(near)
  end

  it 'holds by default, makes interim stretches only when asked, and quick stretch modes always hold' do
    described_class.simulate = { interim: 0.0, full: 0.1 }
    a = MB::Sound::Sequence::Transport.new(bpm: 120)
    p = player(a)
    expect(described_class).to receive(:submit).once.and_call_original # (the full stretch only)
    render(p, a, 9600, change: 4800, bpm: 100)
    expect(lp.interim_for(mode: :slice)).to eq(:hold)
    expect(lp.interim_for(mode: :spectral)).to eq(:hold)
    expect(lp.interim_for(mode: :spectral, interim: :coarse)).to eq(:coarse)
    expect(lp.interim_for(mode: :spectral, interim: :varispeed)).to eq(:varispeed)
    expect { lp.interim_for(mode: :spectral, interim: :wobble) }.to raise_error(ArgumentError, /interim: is one of/)
  end

  it 'makes stretches off a realtime Session\'s render thread' do
    t = MB::Sound::Sequence::Transport.new(bpm: 120)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: :virtual), transport: t, channels: 1, realtime: true)
    threads = []
    allow_any_instance_of(described_class::Job).to receive(:run).and_wrap_original { |m, *a|
      threads << Thread.current
      m.call(*a)
    }
    s.add(player(t), name: :x)
    s.ensure_running
    s.output.consume(0.1)
    before = described_class.stats[:full][:jobs]
    MB::Sound::Session.with_context(session: s) { MB::Sound.tempo(100) }
    deadline = MB::U.clock_now + 30
    s.output.consume(0.05) until described_class.stats[:full][:jobs] > before || MB::U.clock_now > deadline
    expect(threads).not_to be_empty
    expect(threads).not_to include(s.render_thread)
    expect(threads.map(&:name).uniq).to all(start_with('MB::Sound restretch'))
  ensure
    s&.close
    MB::Sound.rewind
  end
end
