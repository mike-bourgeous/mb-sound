# Removing a track from the set (tuner-fixes-1; the maintainer, 2026-11-07:
# "How do I remove a track from the tracks list?", 2026-11-08: "Yes" to
# `untrack :clap`, undoable): it stops (on the next beat, with a declick:
# surface-friction-2), its name is free, undo puts it
# back playing, redo takes it out again; a scene that names it refuses.
RSpec.describe('MB::Sound::Arrangement#untrack', :aggregate_failures) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, channels: 1) }

  after {
    session.close
    MB::Sound.rewind
  }

  def run(n = 1, &block)
    MB::Sound::Session.with_context(session: session, &block) if block
    n.times { session.process_buffer }
  end

  def playing?(name) = session.playing_after_queue?(name)

  before do
    run(4) do
      MB::Sound.track(:clap) { |c| MB::Sound.synth(c) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
      MB::Sound.bg(:clap, MB::Sound.seq(MB::Sound::A2).n4.loop)
      MB::Sound.track(:keep) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
    end
  end

  it 'stops the track, frees its name, and undo puts it back playing; redo takes it out again' do
    tr = session.arrangement.tracks[:clap]
    expect(playing?(:clap)).to eq(true)
    run(4) { MB::Sound.untrack(:clap) }
    expect(session.arrangement.tracks.keys).to eq([:keep])
    expect(playing?(:clap)).to eq(false)
    expect(session.names.to_h).not_to have_key(:clap)
    expect(session.journal.changes.last.subject).to eq(:clap) # (the stop)

    run(4) { MB::Sound.undo(on: :now) }
    expect(session.arrangement.tracks[:clap]).to equal(tr)
    expect(session.names.to_h[:clap]).to eq(:track)
    expect(playing?(:clap)).to eq(true)

    run(4) { MB::Sound.redo!(on: :now) }
    expect(session.arrangement.tracks).not_to have_key(:clap)
    expect(playing?(:clap)).to eq(false)

    # (a stopped track: removed, no stop needed)
    expect(MB::Sound::Session.with_context(session: session) { MB::Sound.untrack(:keep) }).to eq(true)
    expect(session.arrangement.tracks).to be_empty
    run(1) { MB::Sound.undo(on: :now) }
    expect(session.arrangement.tracks.keys).to eq([:keep])
  end

  # (surface-friction-2, the maintainer: "Fadeout is too long for
  # `untrack`.  Should stop on the next beat."; it faded over the session's
  # four-bar stop fade before)
  it 'stops a playing track on the next beat with a declick, not the long stop fade' do
    MB::Sound.rewind # (the shared transport from the top: bar 1 at the first sample)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false, channels: 1, fade_in: 0, fade_out: 4)
    begin
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:pad) { |c| MB::Sound.synth(c) { |v| v.hz.saw * v.amp_env(0.001, 0.1, 1.0, 2.0) } }
        MB::Sound.bg(:pad, MB::Sound.seq(MB::Sound::A2.n1).loop, on: :now)
      end
      10.times { s.process_buffer }
      # (1/6 s in: the next beat at 120 BPM is at 0.5 s)
      MB::Sound::Session.with_context(session: s) { MB::Sound.untrack(:pad) }
      40.times { s.process_buffer }
      expect(s.journal.entries.map(&:to_s)).to include('stop :pad landed 1:2, fading over 0.003 bars to 1:2.01')
      x = out.captured[0]
      rate = 48000
      beat = (0.5 * rate).round
      rms = ->(a, b) { Math.sqrt((x[a...b]**2).mean) }
      expect(rms.(beat - 2400, beat)).to be > 0.1 # (it plays up to the beat)
      expect(x[(beat + 0.006 * rate).round..].abs.max).to be < 1e-6 # (silent 6 ms after it)
      expect(s.arrangement.tracks).not_to have_key(:pad)
    ensure
      s.close
    end
  end

  it 'refuses a track a scene gives a value, and a name nothing has' do
    run { MB::Sound.scene(:drop, clap: MB::Sound.seq(MB::Sound::C3).n4.loop) }
    expect { run { MB::Sound.untrack(:clap) } }.to raise_error(ArgumentError, /untrack :clap: scene :drop gives it a value; take it out of that scene first/)
    expect(session.arrangement.tracks).to have_key(:clap)
    expect { run { MB::Sound.untrack(:nope) } }.to raise_error(ArgumentError, /untrack: nothing is named :nope \(tracks: :clap, :keep\)/)
  end
end
