# Changing a running Session's output in place (ux-friction-10; the
# maintainer's pick, 2026-12-09: "Swap output in place"): the set and the
# players stay, the mix stays sample-exact across the swap (only what the
# sound card plays fades out and in), and a take replay ignores the switch.
RSpec.describe(MB::Sound::Session::OutputSwap, :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def realtime_session(out)
    MB::Sound::Session.new(output: out, realtime: true, channels: 2, transport: MB::Sound::Sequence::Transport.new(bpm: 120)).tap { |s| sessions << s }
  end

  it 'keeps the mix sample-exact across a swap to another buffer size, and closes the old output' do
    a = MB::Sound::NullOutput.new(channels: 2, buffer_size: 512, sleep: :virtual)
    s = realtime_session(a)
    taps = []
    s.add_tap { |mix| taps << mix[0].dup }
    s.add(220.hz.sine, name: :tone, on: :now)
    a.consume(0.1)

    b = MB::Sound::NullOutput.new(channels: 2, buffer_size: 256, sleep: :virtual)
    expect(s.replace_output(b)).to be_nil
    expect(a).to be_closed
    expect(s.output).to equal(b)
    expect(s.buffer_size).to eq(256)
    b.consume(0.1)
    wait_until!('the fade-in to end') { s.pause_state == :playing }
    expect(b.frames_written).to be > 0
    expect(s.players.keys).to eq([:tone])

    got = SpecBuffers.join(taps)
    ref_session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, channels: 2,
                                         transport: MB::Sound::Sequence::Transport.new(bpm: 120)).tap { |x| sessions << x }
    ref_session.add(220.hz.sine, name: :tone, on: :now)
    ref = SpecBuffers.join(Array.new((got.length / 800.0).ceil + 1) { ref_session.process_buffer(800)[0].dup })
    start = got.to_a.index { |v| v != 0 }
    ref_start = ref.to_a.index { |v| v != 0 }
    n = got.length - start
    expect(n).to be > 9600
    expect(got[start...(start + n)]).to eq(ref[ref_start...(ref_start + n)])
  end

  it 'refuses another channel count or sample rate, changing nothing' do
    a = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual)
    s = realtime_session(a)
    four = MB::Sound::NullOutput.new(channels: 4, sleep: false)
    slow = MB::Sound::NullOutput.new(channels: 2, sample_rate: 44100, sleep: false)
    expect(s.replace_output(four)).to eq('the new output has 4 channels and this session plays 2')
    expect(s.replace_output(slow)).to eq("the new output runs at 44100 Hz and this session's graphs at 48000 Hz")
    expect(s.output).to equal(a)
    expect(a).not_to be_closed
  ensure
    four&.close
    slow&.close
  end

  # (the maintainer's take: `latency :low` while :ep played said to stop
  # the players, and a switch after panic dropped the set)
  describe 'latency and use_output on the default session' do
    around do |ex|
      saved = %w[OUTPUT_TYPE AUDIO_PROFILE AUDIO_BACKEND AUDIO_ADAPTIVE].to_h { |k| [k, ENV[k]] }
      ENV.delete('AUDIO_PROFILE')
      ENV['AUDIO_BACKEND'] = 'null' # miniaudio's null sound card
      ENV['AUDIO_ADAPTIVE'] = '0' # (its wall-clock pulls drop out under load: no queue notices)
      ENV['OUTPUT_TYPE'] = 'device'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end

    after do
      MB::Sound::Session.existing&.close
      MB::Sound.use_output(nil)
    end

    # (his exit after three `latency` lines: "Background session stopped with
    # an error: IOError: This output is closed"; the newest output, registered
    # after the Session, closed first, under its render thread)
    it 'close the session before its newest output at exit, with no error' do
      MB::Sound.latency(:default)
      session = MB::Sound::Session.default
      MB::Sound.bg(:hum, 220.hz.sine.at(0.01), on: :now)
      %i[low video low].each { |profile| MB::Sound.latency(profile) }
      out = session.output
      mine = MB::Sound::ExitClose.objects & [session, out]
      expect { mine.each { |o| o.close; sleep 0.05 } }.not_to output(/stopped/).to_stderr
      expect(mine).to eq([session, out])
      expect(out).to be_closed
      expect(MB::Sound::ExitClose.objects & mine).to eq([])
    end

    it 'switch profiles while a set plays, keeping its tracks, scenes, knobs, and players, with none stuck' do
      MB::Sound.latency(:default)
      session = MB::Sound::Session.default
      expect {
        MB::Sound.track(:pad) { |c| MB::Sound.synth(c) { |v| v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 0.1) * 0.1 } }
        MB::Sound.scene(:a, pad: MB::Sound.seq(MB::Sound::C4).n4.loop)
        MB::Sound.knob(:cut, 0.5)
        MB::Sound.go(:a, on: :now)
        MB::Sound.bg(:hum, 220.hz.sine.at(0.01), on: :now)
      }.to output(//).to_stdout
      wait_until!('the players to start') { session.players.keys.sort == %i[hum pad] && session.players.values.none? { |d| d.include?('starts at') } }

      %i[low safe default].each do |profile|
        before = session.frames_rendered
        expect { expect(MB::Sound.latency(profile)).to eq(profile) }.not_to output.to_stderr
        expect(MB::Sound::Session.default).to equal(session)
        expect(session).not_to be_closed
        expect(session.output.profile).to eq(profile)
        wait_until!("rendering on :#{profile}") { session.frames_rendered > before + 4 * session.buffer_size && session.pause_state == :playing }
        expect(session.arrangement.tracks.keys).to eq([:pad])
        expect(session.arrangement.scenes.keys).to eq([:a])
        expect(session.knobs.keys).to include(:cut)
        expect(session.players.keys.sort).to eq(%i[hum pad])
        expect(session.players.values.join).not_to include('fading out')
      end
      expect(MB::Sound::Session.dropped).to eq([])

      MB::Sound.stop(:all, fade: 0)
      wait_until!('every player to stop') { session.players.empty? }
    end

    it 'start a new session only for an output that cannot change in place: refused while players play, naming why, then dropping the set' do
      MB::Sound.live = true
      MB::Sound.latency(:default)
      expect {
        MB::Sound.track(:drums, :tr909)
        MB::Sound.bg(:hum, 220.hz.sine.at(0.01), on: :now)
      }.to output(//).to_stdout
      four = MB::Sound::NullOutput.new(channels: 4, sleep: false)
      # (the tr909 track's knobs per drum are part of the set: kit-tune-1)
      expect { MB::Sound.use_output(four) }.to raise_error(ArgumentError, Regexp.new(Regexp.escape(
        "The output can't change in place (the new output has 4 channels and this session plays 2), so a new session would start: " \
        'Stop the background players first: :hum is playing (stop :hum, fade: 0 stops it at once; panic stops everything; ' \
        'players still fading out after a stop end with the old session); the new session starts without the set too (1 track (:drums) and 37 knobs (:"drums/tune", '
      ) + '.*choose the output before building a set\\z'))
      expect(four).to be_closed # (refused: nothing took it)

      session = MB::Sound::Session.default
      wait_until!('the player to start') { session.players[:hum].to_s !~ /starts at/ && session.frames_rendered > 0 }
      expect { MB::Sound.stop(:hum) }.to output(//).to_stdout
      wait_until!('the stop to fade') { session.players[:hum].to_s.include?('(fading out)') }
      four = MB::Sound::NullOutput.new(channels: 4, sleep: false)
      expect { MB::Sound.use_output(four) }.to output(
        /\Ause_output started a new session \(the output couldn't change in place: the new output has 4 channels and this session plays 2\) without the set: 1 track \(:drums\), 37 knobs \(.*\), and 1 player \(:hum\) dropped/
      ).to_stderr
      expect(session).to be_closed
      expect { expect(MB::Sound.bg(:drums)).to be_nil }.to output(/bg :drums: there is no track :drums now: it went with the old session/).to_stderr
    ensure
      MB::Sound.live = false
    end
  end

  it 'leaves a take replay alone: a latency line changes nothing in the render' do
    lines = [
      [0r, [0r], "bg :hum, 330.hz.triangle.at(-20.db)\n"],
      [1/4r, [], "latency :low\n"],
      # (the player, then its pitch's cell turning to the new code's number)
      [1/2r, [1/2r, 1/2r], "bg :hum, 440.hz.triangle.at(-20.db)\n"],
    ]
    render = ->(list) {
      replay = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1, master_gain: 0.5, fade_in: 0, fade_out: 0, rng: nil, ends: 1r) do |r|
        list.each { |at, lands, code| r.line(at, lands, code) }
      end
      out = []
      MB::Sound.seed(5)
      replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
      SpecBuffers.join(out)
    }
    default_before = MB::Sound::Session.existing
    with_switch = render.(lines)
    without = render.(lines.reject { |_, _, code| code.include?('latency') })
    expect(with_switch.abs.max).to be > 0.01
    expect(with_switch).to eq(without)
    expect(MB::Sound::Session.existing).to equal(default_before)
  end
end
