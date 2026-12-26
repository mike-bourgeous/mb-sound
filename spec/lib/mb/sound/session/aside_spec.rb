# What `play x` plays beside the mix (Session::Aside).
RSpec.describe(MB::Sound::Session::Aside, :aggregate_failures) do
  def new_output(channels)
    Class.new(MB::Sound::NullOutput) {
      def written = @written ||= []
      def write(data) = (written << data.map(&:dup); super)
    }.new(channels: channels, sleep: false)
  end

  let(:sessions) { [] }
  after { sessions.each(&:close) }

  def session(channels: 2, **opts)
    @out = new_output(channels)
    MB::Sound::Session.new(
      master_gain: 0.5, output: @out, transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      buffer_size: 800, realtime: false, raise_errors: true, safety_limiter: true, **opts
    ).tap { |s| sessions << s }
  end

  def play(s, sound, how = :direct, **opts)
    MB::Sound::Session.with_context_fields(session: s, audition: how) { s.add(sound, name: :play, on: :now, fade: 0, **opts) }
  end

  # The written output and the returned mix of +n+ buffers.
  def run(s, n, frames = 800)
    from = @out.written.length
    mixes = Array.new(n) { s.process_buffer(frames).map(&:dup) }
    [@out.written[from..].transpose.map { |c| SpecBuffers.join(c) }, mixes.transpose.map { |c| SpecBuffers.join(c) }]
  end

  let(:ceiling) { MB::Sound::Session::SafetyLimiter::SAFETY_CEILING.to_f }

  it 'reaches the output past the master, and neither the mix, a recording, nor a plain tap' do
    s = session
    s.master(on: :now) { |mix| mix * 0.5 }
    s.add([0.2.constant, 0.2.constant], name: :set, on: :now, fade: 0)
    heard = []
    plain = []
    s.add_tap(heard: true) { |m| heard << m[0][-1] }
    s.add_tap { |m| plain << m[0][-1] }
    play(s, [0.3.constant, 0.1.constant])
    w, mix = run(s, 3)
    expect(mix[0][-1]).to be_within(1e-6).of(0.05)
    expect(w[0][-1]).to be_within(1e-6).of(0.35)
    expect(w[1][-1]).to be_within(1e-6).of(0.15)
    expect(heard.last).to be_within(1e-6).of(0.35)
    expect(plain.last).to be_within(1e-6).of(0.05)
  end

  it 'leaves the output exactly as it was before, after, and without it' do
    set = -> { [220.hz.sine.at(1.2), 330.hz.sine.at(0.7)] }
    a = session
    a.add(set.(), name: :set, on: :now, fade: 0)
    plain, = run(a, 160)
    b = session
    b.add(set.(), name: :set, on: :now, fade: 0)
    before, = run(b, 5)
    play(b, 110.hz.sine.at(1.0).until(0.1))
    during, = run(b, 145)
    after, = run(b, 10)
    expect(before[0]).to eq(plain[0][0...4000])
    expect(during[0]).not_to eq(plain[0][4000...120000])
    expect(after[0]).to eq(plain[0][120000..])
  end

  it 'keeps the sum with the mix under the ceiling, under a master chain too' do
    s = session
    s.master(on: :now) { |mix| mix * 2 }
    s.add(220.hz.sine.at(0.9), name: :set, on: :now, fade: 0)
    play(s, 330.hz.sine.at(2))
    w, = run(s, 20)
    expect(w[0].abs.max).to be_between(ceiling - 0.01, ceiling + 1e-6)
  end

  it 'is the same at any buffer size' do
    outs = [800, 367, 128].map { |n|
      s = session
      s.add(220.hz.sine.at(0.3), name: :set, on: :now, fade: 0)
      play(s, 330.hz.sine.at(0.4).until(0.05), fade: 0.01)
      run(s, 4800 / n + 1, n)[0][0][0...4800]
    }
    expect(outs[1]).to eq(outs[0])
    expect(outs[2]).to eq(outs[0])
  end

  it 'goes to the phones alone when the output has them, without splitting a two-channel one' do
    s = session(channels: 4)
    s.add(0.2.constant, name: :set, on: :now, fade: 0)
    play(s, 0.3.constant)
    w, = run(s, 3)
    expect(w.map { |c| c[-1].round(5) }).to eq([0.1, 0.1, 0.3, 0.3])

    two = session
    play(two, [0.3.constant, 0.1.constant])
    w, = run(two, 3)
    expect(two.cue_mode).to eq(:off)
    expect(w.map { |c| c[-1].round(5) }).to eq([0.3, 0.1])
  end

  it 'plays over a solo, and mute, level, and stop work on it' do
    s = session
    s.add(0.2.constant, name: :set, on: :now, fade: 0)
    s.add(0.2.constant, name: :other, on: :now, fade: 0)
    s.solo(:set)
    run(s, 2)
    play(s, 0.3.constant)
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.4)
    s.unsolo
    s.solo(:other)
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.4)
    s.mute(:play)
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.1)
    s.unmute(:play)
    s.remove(:play, fade: 0)
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.1)
  end

  it 'takes the master gain at :level, not its effects' do
    s = session
    s.master(on: :now) { |mix| mix * 0.1 }
    play(s, 0.4.constant, :level)
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.2)
  end
end
