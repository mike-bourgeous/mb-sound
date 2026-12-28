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

  def play(s, sound, how = :recording, **opts)
    MB::Sound::Session.with_context_fields(session: s, audition: how) { s.add(sound, name: :play, on: :now, fade: 0, **opts) }
  end

  # The written output and the returned mix of +n+ buffers.
  def run(s, n, frames = 800)
    from = @out.written.length
    mixes = Array.new(n) { s.process_buffer(frames).map(&:dup) }
    [@out.written[from..].transpose.map { |c| SpecBuffers.join(c) }, mixes.transpose.map { |c| SpecBuffers.join(c) }]
  end

  let(:ceiling) { MB::Sound::Session::SafetyLimiter::SAFETY_CEILING.to_f }

  # (a gain change with a bar to come splits the buffer: GainChanges)
  it 'plays on as loud when the master gain lands inside a buffer' do
    s = session
    s.add([0.4.constant, 0.4.constant], name: :set, on: :now, fade: 0)
    play(s, [0.1.constant, 0.1.constant])
    MB::Sound::Session.with_context(session: s) { MB::Sound.master_gain(0, at: MB::Sound.bar(1, beat: 2)) }
    w, mix = run(s, 60, 700)
    expect(mix[0][23_000]).to be_within(1e-6).of(0.2)
    expect(mix[0][-1]).to eq(0)
    expect((w[0] - mix[0]).minmax).to all(be_within(1e-6).of(0.1))
  end

  it 'reaches the output past the master, and neither the mix nor a plain tap' do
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

  # (review: a chain peaking over -1 dBFS kept the limiter on for good)
  it 'lets go of a hot master chain once it has ended, without a step' do
    a, b = Array.new(2) {
      s = session
      s.master(on: :now) { |mix| mix * 1 }
      s.add(2.3.constant, name: :set, on: :now, fade: 0)
      [s, @out]
    }
    play(b[0], 0.1.constant.until(0.05))
    plain, got = [a, b].map { |s, out| 60.times { s.process_buffer }; SpecBuffers.join(out.written.map { |w| w[0] }) }
    expect(got[2400]).to be <= ceiling + 1e-6
    expect((got[4801..] - got[4800..-2]).abs.max).to be < 1e-3
    expect(got[30_000..]).to eq(plain[30_000..])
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
      play(s, 330.hz.sine.at(1.4).until(0.05), fade: 0.01) # (into the limiter)
      run(s, 9600 / n + 1, n)[0][0][0...9600]
    }
    # (while it plays; the limiter's glide out starts with the next buffer)
    outs[1..].each do |o|
      expect(o[0...2400]).to eq(outs[0][0...2400])
      expect((o - outs[0]).abs.max).to be < 0.01
    end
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

  it 'follows :phones and not :cue_mix, and moves to a split engaged inside a buffer without a gap' do
    s = session(channels: 4)
    s.add(0.2.constant, name: :set, on: :now, fade: 0)
    play(s, 0.3.constant)
    s.cue_knobs.each { |k| s.turn(k.name, k.name == :phones ? 0.5 : 1.0) }
    expect(run(s, 4)[0][2][-1]).to be_within(1e-5).of((0.1 + 0.3) * 0.5)

    two = session
    play(two, 0.3.constant)
    run(two, 1)
    two.cue_player(:x, 0.0.constant, start_time: two.transport.position + 400 / 96000r)
    w, = run(two, 3)
    expect(w[1].min).to be_within(1e-5).of(0.3)
    expect(w.map { |c| c[-1].round(5) }).to eq([0.0, 0.3])
  end

  it 'leaves a player of the mix that takes its name to the solo' do
    s = session
    s.add(0.2.constant, name: :set, on: :now, fade: 0)
    s.solo(:set)
    play(s, 0.3.constant)
    run(s, 2)
    s.add(0.2.constant, name: :play, on: :now, fade: 0.1)
    expect(run(s, 20)[0][0][-1]).to be_within(1e-6).of(0.1)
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

  it 'is beside the mix again when undo takes back what replaced it' do
    s = session
    MB::Sound::Session.with_context_fields(session: s, audition: :recording) { MB::Sound.bg(:play, 0.3.constant, on: :now, fade: 0) }
    run(s, 2)
    MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:play, 0.4.constant, on: :now, fade: 0) }
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.2)
    MB::Sound::Session.with_context(session: s) { MB::Sound.undo(1, on: :now) }
    expect(run(s, 2)[0][0][-1]).to be_within(1e-6).of(0.3)
    expect(s.aside?(:play)).to eq(true)
  end

  it 'plays a recording as it is and a sound at the starting master gain, whatever the master is, by the preview gain' do
    { recording: 0.4, level: 0.4 * MB::Sound::Session::DEFAULT_MASTER_GAIN }.each do |how, want|
      s = session
      s.master(on: :now) { |mix| mix * 0.1 }
      play(s, 0.4.constant, how)
      [0.5, 1.0, 0.01, 0.0].each do |gain|
        s.master_gain = gain
        expect(run(s, 1)[0][0][0]).to be_within(1e-6).of(want)
      end
      MB::Sound::Session.preview_gain = 0.5
      w, = run(s, 4) # (a glide, no step)
      expect((w[0][1..] - w[0][0...-1]).abs.max).to be < 1e-3
      expect(w[0][-1]).to be_within(1e-6).of(want * 0.5)
    ensure
      MB::Sound::Session.preview_gain = 1
    end
  end

  it 'glides to a new preview gain in the phones, across a seek inside a buffer, at any buffer size' do
    [800, 367, 64].each do |n|
      s = session(channels: 4)
      s.master_gain = 0
      play(s, 0.4.constant)
      run(s, 1, n)
      MB::Sound::Session.preview_gain = 0.5
      s.seek(9, start_time: s.transport.position + (n / 2) / 96000r)
      w, = run(s, 4000 / n + 1, n)
      expect((w[2][1..] - w[2][0...-1]).abs.max).to be < 1e-3
      expect(w.map { |c| c[-1].round(5) }).to eq([0.0, 0.0, 0.2, 0.2])
    ensure
      MB::Sound::Session.preview_gain = 1
    end
  end

  # (review: it was in a phones mix that these outputs have no channels for)
  it 'is heard with cue_output :split or :phones on an output that has no layout for them' do
    %i[split phones].each do |mode|
      s = session(channels: 4)
      s.cue_output = mode
      play(s, 0.4.constant)
      expect(run(s, 2)[0].map { |c| c[-1].round(5) }).to eq([0.4, 0.4, 0.0, 0.0]), mode.to_s
    end
  end
end
