# "Play waited a long time before returning" (his desk, 2026-12-26): a Synth
# gives ten seconds of silence after its last voice, for the effects behind
# it, and a play waited them out.  It ends once nothing more will be heard
# (PlaybackEnd.quietly): never on a sound that is still to come.
RSpec.describe('Where a play ends', :aggregate_failures) do
  let(:quiet) { MB::Sound::QuietRun::QUIET }
  let(:hit) { MB::Sound.seq(MB::Sound::A2.n8) }

  # Renders player :play of the nodes the block makes, ending as a play does
  # (+as_play+) or as anything else: [frames, channels].
  def render(as_play:, gain: nil, seconds: 60, &block)
    s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 2), realtime: false, buffer_size: 800,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    MB::Sound::Session.with_context(session: s) do
      s.master_gain = gain if gain
      nodes = MB::Sound.with_seed(3) { MB::Sound::Playable.graph(block.call).nodes }
      MB::Sound::Session.with_context_fields(audition: :level) { MB::Sound.bg(:play, nodes.length == 1 ? nodes[0] : nodes, on: :now, fade: 0) }
      @will = MB::Sound::PlaybackEnd.quietly(nodes)&.call(s, :play) if as_play
      frames = 0
      while s.players.key?(:play) && frames < seconds * 48000
        s.process_buffer
        frames += 800
      end
      @kept = s.resumable?(:play)
      [frames, s.output.captured]
    end
  ensure
    s&.close
  end

  # A play of the block's sound loses nothing at -90 dB or above, and ends
  # within +wait+ seconds of the last of it (a little over the quiet second: it
  # listens before the play's level of -10 dB).
  def expect_whole(wait: 2, gain: nil, &block)
    all_frames, all = render(as_play: false, gain: gain, &block)
    frames, out = render(as_play: true, gain: gain, &block)
    last = all.map { |c| c.abs.ge(quiet).where.then { |i| i.empty? ? 0 : i[-1] + 1 } }.max
    expect(last).to be_between(1, out[0].length)
    out.zip(all) { |a, b| expect((a[0...last] - b[0...last]).abs.max).to eq(0) }
    expect(frames).to be <= all_frames
    expect((frames - last) / 48000.0).to be_between(0, wait)
    [last / 48000.0, frames / 48000.0]
  end

  it 'ends a second after a phrase, and leaves nothing to resume' do
    expect_whole { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0.5, 0.1) } }
    expect(@will).to eq(true)
    expect(@kept).to eq(false)
    expect(render(as_play: false) { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0.5, 0.1) } }[0]).to be > 10 * 48000 # (bg, tracks, renders: as before)
  end

  it 'waits for an echo after a gap longer than the quiet it listens for, after the voices or inside them' do
    last, = expect_whole { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01) }.delay(3.seconds, dry: 1) }
    expect(last).to be > 3
    last, = expect_whole(wait: 4) { MB::Sound.synth(hit) { |v| (v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01)).delay(2.seconds, dry: 1) } }
    expect(last).to be_between(2, 2.6)
  end

  { "a ping-pong's" => ->(p) { p.ping_pong(1.5.seconds, feedback: 0.2) }, "a dual delay's" => ->(p) { p.dual_delay(1.5.seconds, 2.seconds, feedback: 0.2) },
    "a multitap's" => ->(p) { p.multitap(0.1, 4) }, "a reverb's, after its predelay" => ->(p) { p.reverb(:room, predelay: 4) } }.each do |what, fx|
    it "waits for the next echo: #{what}" do
      last, = expect_whole(wait: 9) { fx.(MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01) }) }
      expect(@will).to eq(true)
      expect(last).to be > 4
    end
  end

  it 'leaves to its own end what sounds beside or after the notes' do
    phrase = -> { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01) } }
    last, = expect_whole(wait: 11) { phrase.().and_then(440.hz.sine.at(0.3).until(2.seconds)) }
    expect(last).to be > 12
    sample = MB::Sound::Sample.new([Numo::SFloat.ones(4800) * 0.3], sample_rate: 48000)
    [
      phrase.() + MB::Sound.dust(0.5).ping(800, decay: 0.1) * 0.5,
      phrase.() + 220.hz.saw * 0.2.hz.square.at(0..1),
      phrase.() + sample.grains(density: 1),
      phrase.().proc { |b| b },
    ].each { |g| expect(MB::Sound::PlaybackEnd.quietly(g.respond_to?(:outputs) ? g.outputs : [g])).to be_nil }
  end

  it 'waits for repeats that die away slowly' do
    last, = expect_whole(wait: 3.2) { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0, 0.01) }.delay(1.5.seconds, feedback: 0.3, dry: 1) }
    expect(last).to be > 6
  end

  it 'plays out a long reverb' do
    all_last, = expect_whole(wait: 5) { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01) }.reverb(:hall) }
    expect(all_last).to be > 2
  end

  it 'waits through a rest in the clip, and for a pad quieter than anything near it' do
    last, = expect_whole { MB::Sound.synth(MB::Sound.seq(MB::Sound::A2.n8, MB::Sound::R.n1, MB::Sound::R.n1, MB::Sound::R.n1, MB::Sound::A2.n8)) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01) } }
    expect(last).to be > 6
    last, = expect_whole { MB::Sound.synth(MB::Sound.seq(MB::Sound::A2.n1)) { |v| v.hz.triangle.at(-75.db) * v.amp_env(1.5, 0.1, 1, 0.5) } }
    expect(last).to be > 1.98 # (a whole note sounds for 0.99 of its 2 s)
  end

  it 'ends a drum head struck by a clip, with no synth, which rang on for ever' do
    frames, out = render(as_play: true) { MB::Sound::L.inst.membrane_thud }
    expect(@will).to eq(true)
    expect(frames / 48000.0).to be < 6
    expect(out.map { |c| c.abs.max }.max).to be > 0.05
  end

  it 'ends after a delay in beats and a long reverb (jungle_flute)' do
    expect_whole(wait: 6) { MB::Sound::L.inst.jungle_flute }
  end

  it 'listens before the master: turned down, a play loses no more of its tail' do
    expect_whole(gain: 0.01) { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0.5, 3) } }
  end

  it 'leaves a graph with another source to its own end' do
    gap = Numo::SFloat.zeros(48000 * 5)
    gap[-4800..] = 0.5
    last, = expect_whole(wait: 11) { MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0, 0.01) } + MB::Sound::Sample.new([gap], sample_rate: 48000).node }
    expect(@will).to be_nil
    expect(last).to be_within(0.01).of(5)
  end

  it 'plays a recording whole, its silence too, and returns where it ends' do
    data = Numo::SFloat.zeros(48000 * 6)
    data[0...48000] = 0.5
    path = tmp_path('silence_at_the_end.wav')
    MB::Sound.write(path, [data], sample_rate: 48000)
    frames, = render(as_play: true) { path }
    expect(@will).to be_nil
    expect(frames / 48000.0).to be_within(0.03).of(6)
  end

  it 'is what play waits for, one that starts at the next bar too' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: :virtual), buffer_size: 800, realtime: true)
    allow(MB::Sound::Session).to receive(:current).and_return(s)
    before = s.frames_rendered
    Timeout.timeout(60) { MB::Sound.play(MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0.5, 0.1) }, plot: false, quiet: true) }
    expect((s.frames_rendered - before) / 48000.0).to be < 6
    MB::Sound.bg(:drone, 110.hz.sine.at(0.1), on: :now)
    before = s.frames_rendered
    Timeout.timeout(60) { MB::Sound.play(MB::Sound.synth(hit) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 0.5, 0.1) }, on: :bar, plot: false, quiet: true) }
    expect((s.frames_rendered - before) / 48000.0).to be < 8
  ensure
    s&.close
    MB::Sound.rewind
  end
end
