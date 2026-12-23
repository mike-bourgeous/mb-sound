require_relative '../../../../support/clip_and_hands'

# One synth per track (Arrangement::OneSynth, Session::Hands): a track's clip
# and its keys play the same voices, and arming builds nothing.
RSpec.describe(MB::Sound::Arrangement::OneSynth, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:sessions) { [] }
  let(:b) { MB::Sound::Take.console_binding }

  after { sessions.each(&:close) }

  def new_session(channels: 1, one_synth: true)
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: channels, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: channels, buffer_size: 800, realtime: false, raise_errors: true).tap { |s|
      sessions << s
      s.arrangement.one_synth = one_synth
    }
  end

  # A stand-in keyboard: [note, on seconds, off seconds, velocity], and other
  # messages as [bytes, seconds].
  def keyboard(*notes)
    events = notes.flat_map { |n, on, off, vel|
      next [ev.parse(n, time: on.to_r)] if n.is_a?(Array)
      [ev.parse([0x90, n, vel || 100], time: on.to_r), ev.parse([0x80, n, 64], time: off.to_r)]
    }
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
  end

  # Runs +lines+ (seconds => console lines) in buffers of +sizes+ for
  # +seconds+; returns the first channel.
  def perform(session, lines, seconds, sizes: [800], take: nil)
    pending = lines.sort.to_h
    out = []
    done = 0
    total = (seconds * 48_000).to_i
    sizes.cycle do |n|
      break if done >= total
      pending.keys.select { |t| t * 48_000 <= done }.each do |t|
        pending.delete(t).each { |code| MB::Sound::Session.with_context(session: session) { take ? take.line(code, b) : b.eval(code) } }
      end
      n = [n, total - done].min
      out << session.process_buffer(n)[0].dup
      done += n
    end
    SpecBuffers.join(out)
  end

  # What +out+ plays, as [value, milliseconds] runs.
  def runs(out)
    out.to_a.each_slice(480).map { |s| s[240].round(3) }.chunk_while { |x, y| x == y }.map { |c| [c[0], c.length * 10] }
  end

  bass = ['track(:x) { |c| c.synth(voices: 1) { |v| v.number * v.gate } }', 'bg :x, seq(C2, E2, G2, B1).n8.loop, on: :now'].freeze
  # (each voice whose gate is open adds 1)
  voices = ->(n) { ["track(:x) { |c| c.synth(voices: #{n}) { |v| v.gate } }", 'bg :x, seq(C4, E4).n1.loop, on: :now'] }

  describe 'the clip and the keys' do
    it 'play the clip bit for bit as an unarmed track until a key is pressed' do
      MB::Sound.seed(3)
      lines = ['track :x, L.inst.fm_ep', 'bg :x, seq(C4, E4, G4, B4).n4.loop, on: :now']
      a = perform(new_session.tap { |s| s.midi_in.input = keyboard }, { 0 => lines }, 2)
      MB::Sound.seed(3)
      plain = perform(new_session.tap { |s| s.midi_in.input = keyboard }, { 0 => lines, 0.5 => ['arm :x'], 1.5 => ['disarm :x'] }, 2)
      MB::Sound.seed(3)
      copies = perform(new_session(one_synth: false).tap { |s| s.midi_in.input = keyboard }, { 0 => lines }, 2)
      expect(a.abs.max).to be > 0
      expect(plain).to eq(a)
      expect(copies).to eq(a)
    end

    it 'lets the hands win on a one-voice sound: the clip waits while a key is down, and is back at its next note' do
      s = new_session
      s.midi_in.input = keyboard([55, 1.03, 1.9])
      expect(runs(perform(s, { 0 => bass, 0.5 => ['arm :x'] }, 2.5))).to eq(
        [[36, 250], [40, 250], [43, 250], [35, 250], [36, 30], [55, 870], [0, 100], [36, 250], [40, 250]]
      )
      expect(s.players.keys).to eq([:x])
    end

    it 'plays the last note, clip or key, with hands_win off' do
      s = new_session
      s.arrangement.hands_win = false
      s.midi_in.input = keyboard([55, 1.03, 1.6])
      expect(runs(perform(s, { 0 => bass, 0.5 => ['arm :x'] }, 2))).to eq(
        [[36, 250], [40, 250], [43, 250], [35, 250], [36, 30], [55, 220], [40, 250], [43, 250], [35, 250]]
      )
    end

    it 'share one voice for one key: who strikes it restarts it, and it ends once both let go' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.8, 1.2], [64, 1.5, 2.6])
      # (C4 from the clip 0-2 s, E4 2-4 s)
      expect(runs(perform(s, { 0 => voices.(8), 0.5 => ['arm :x'] }, 3))).to eq([[1, 1500], [2, 500], [1, 1000]])
    end

    it 'give a synth without voices: a chord of keys over a one-note clip, and play the clip alone as it would without them' do
      line = ['track(:x) { |c| c.synth { |v| v.number * v.env(0, 0, 1, 0.6, gm: false).no_velocity } }', 'bg :x, seq(C2, E2, G2, B2).n8.staccato.loop, on: :now']
      alone = perform(new_session.tap { |s| s.midi_in.input = keyboard }, { 0 => line }, 2)
      expect(perform(new_session(one_synth: false), { 0 => line }, 2)).to eq(alone) # (two voices for the clip: a third note cuts a release)
      s = new_session
      s.midi_in.input = keyboard(*[60, 64, 67, 71].map { |n| [n, 0.5, 1.5] })
      out = perform(s, { 0 => ['track(:x) { |c| c.synth { |v| v.number * v.gate } }', 'bg :x, seq(C2).n1.loop, on: :now', 'arm :x'] }, 1)
      expect(out[40_000]).to eq(60 + 64 + 67 + 71 + 36)
    end

    it 'end what is held where it began, and a pedal down as the keys move holds what they play next too' do
      sound = ->(n, k) { "track(:#{n}) { |c| c.synth(voices: 4) { |v| v.number * v.gate * #{k} } }" }
      s = new_session
      s.midi_in.input = keyboard([55, 0.8, 1.0], [57, 1.4, 1.6], [[0xB0, 64, 127], 0.7], [[0xB0, 64, 0], 1.8])
      lines = { 0 => [sound.(:x, 1), sound.(:y, 100), 'bg :z, 0.constant, on: :now', 'arm :x'], 1.2 => ['arm :y; disarm :x'] }
      expect(runs(perform(s, lines, 2.2))).to eq([[0, 800], [55, 600], [5755, 400], [0, 400]])
    end

    it 'bend what the wheel reaches, and a wheel already bent when the keys get there' do
      sound = ->(n, k) { "track(:#{n}) { |c| c.synth(voices: 4) { |v| (v.number + v.bend_semitones(2)) * v.gate * #{k} } }" }
      s = new_session
      s.midi_in.input = keyboard([60, 1.0, 1.4], [[0xE0, 127, 127], 0.6], [[0xE0, 0, 64], 1.2])
      out = perform(s, { 0 => [sound.(:x, 1), 'bg :x, seq(A3).n1.loop, on: :now'], 0.8 => ['arm :x'] }, 1.6)
      expect(out[36_000]).to eq(57)
      expect(out[45_000]).to be_within(0.01).of(59) # (the clip's note too)
      expect(out[52_800]).to be_within(0.01).of(59 + 62)
      expect(out[60_000]).to be_within(0.01).of(57 + 60)
    end

    it "reach a patch's own pitch moves and transforms, not a line of its own" do
      {
        'c.transpose(12)' => 72, 'c.reverse' => 60, 'c.stream.transpose(7)' => 67, 'c.vel(0.5)' => 60,
      }.each do |clip, note|
        s = new_session
        s.midi_in.input = keyboard([60, 1.0, 1.3])
        out = perform(s, { 0 => ["track(:x) { |c| #{clip}.synth(voices: 4) { |v| v.number * v.gate } }", 'bg :x, seq(R).n1.loop, on: :now', 'arm :x'] }, 1.4)
        expect(out[55_000]).to eq(note), clip
      end
      s = new_session
      s.midi_in.input = keyboard([60, 1.0, 1.3])
      out = perform(s, { 0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } + seq(R).n1.loop.synth(voices: 4) { |v| v.gate * 1000 } }', 'bg :x, seq(R).n1.loop, on: :now', 'arm :x'] }, 1.4)
      expect(out[55_000]).to eq(60)
    end
  end

  describe 'drum kits' do
    kits = ['tr909(k)', 'tr808(k)'].freeze

    # (a grid's curve is steeper than a pad's: played as the grid's, a soft
    # snare was 3 dB down)
    it 'play every drum from the keys over a grid or a clip as loud as the second copy did, soft hits too' do
      level = ->(x) { Math.sqrt((x * x).mean) }
      kits.each do |kit|
        ["grid(kick: 'x...............').loop", 'seq(36, R, R, R).n4.loop'].each do |clip|
          play = ->(one, *keys) {
            s = new_session(one_synth: one)
            s.midi_in.input = keyboard(*keys)
            MB::Sound.seed(4)
            perform(s, { 0 => ["track(:x) { |k| #{kit} }", "bg :x, #{clip}, on: :now", 'arm :x'] }, 0.35)[4800..]
          }
          alone = play.(true)
          [20, 110].each do |vel|
            one, two = [true, false].map { |o| level.(play.(o, [38, 0.1, 0.2, vel]) - alone) }
            expect(two).to be > 0
            expect(one / two).to be_within(0.02).of(1), "#{kit} on #{clip} at #{vel}: #{one}, was #{two}"
          end
        end
      end
    end

    it 'plays the grid as it does without keys' do
      kits.each do |kit|
        lines = { 0 => ["track(:x) { |k| #{kit} }", "bg :x, grid(kick: 'x...x...', open_hat: 'x.x.x.x.').loop, on: :now"], 1 => ["bg :x, grid(kick: 'x.x.x...').loop, on: :now"] }
        a, c = [true, false].map { |one| MB::Sound.seed(4); perform(new_session(one_synth: one), lines, 2) }
        expect(a.abs.max).to be > 0
        expect(a).to eq(c), kit
      end
    end
  end

  describe 'a track without a clip' do
    it 'rests on its synth for the keys, wakes with a clip, and rests again on stop' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.5, 0.75], [62, 2.6, 2.7], [64, 3.6, 3.7])
      lines = {
        0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'bg :z, 0.constant, on: :now', 'arm :x'],
        1.9 => ['bg :x, seq(C3, R).n2.loop.named(:riff)'],
        3.2 => ['stop :x'],
      }
      out = nil
      expect { out = perform(s, lines, 4) }.to output("stop :x: its clip stops; its keys still play it (disarm :x)\n").to_stderr
      expect(runs(out)).to eq([[0, 500], [60, 250], [0, 1250], [48, 600], [110, 100], [48, 300], [0, 600], [64, 100], [0, 300]])
      expect(s.arrangement.resting?(:x)).to eq(true)
      expect(s.arrangement.track_info[:x]).to start_with('q:1 riff (stopped, armed)')
      starts = s.journal.changes.select { |e| e.subject == :x && e.kind == :bg }
      expect(starts.length).to eq(1) # (its one build: the clip was swapped in)
    end

    it 'keeps its synth when the keys leave, so arming it again builds nothing, and isn\'t something resume brings back' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.2, 0.4], [62, 3.0, 3.2])
      out = perform(s, { 0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'bg :z, 0.constant, on: :now', 'arm :x'], 0.6 => ['disarm :x'] }, 2.6)
      expect(s.players.keys).to eq([:z])
      expect(s.stopped).to eq({})
      expect(s.kept_graph(:x)).not_to be_nil
      graph = s.kept_graph(:x)
      out2 = perform(s, { 0 => ['arm :x'] }, 1)
      expect(s.graph_after_queue(:x).first).to equal(graph)
      expect(out[15_000]).to eq(60)
      expect(out2[24_000]).to eq(62)
    end

    it "doesn't count as playing in what a set saves, or as the clip's start in bg" do
      s = new_session
      s.midi_in.input = keyboard
      perform(s, { 0 => ['track(:x) { |c| c.number * c.gate }', 'arm :x'] }, 0.1)
      MB::Sound::Session.with_context(session: s) { expect(MB::Sound.playing).to eq([]) }
    end

    it 'has its synth made with it while something plays, so its first arm builds nothing, and keeps the last ones' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: :virtual, buffer_size: 800), channels: 1, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      sessions << s
      s.midi_in.input = keyboard
      run = ->(code) { MB::Sound::Session.with_context(session: s) { b.eval(code) } }
      sound = ->(n) { "track(:#{n}) { |c| c.synth(voices: 2) { |v| v.number * v.gate } }" }
      run.(sound.(:early))
      expect(s.kept_graph(:early)).to be_nil # (nothing plays: no build can be heard)
      run.('bg :z, 0.constant, on: :now')
      $one_synth_builds = 0
      run.('track(:x) { |c| $one_synth_builds += 1; c.synth(voices: 2) { |v| v.number * v.gate } }')
      expect($one_synth_builds).to eq(1) # (the check of its definition is that build)
      graph = s.kept_graph(:x)
      expect(graph).not_to be_nil
      expect(s.stopped).to eq({}) # (`resume` starts what was stopped, not this)
      expect(s.players.keys).to eq([:z])
      run.('arm :x')
      expect(s.graph_after_queue(:x).first).to equal(graph)

      last = described_class::READY
      (0..last).each { |i| run.(sound.("t#{i}")) }
      expect((0..last).map { |i| s.kept_graph(:"t#{i}").nil? }).to eq([true] + [false] * last)
      run.('arm :t0') # (one let go is built again)
      expect(s.arrangement.arm_problems).to eq([])
      expect(s.graph_after_queue(:t0).first).not_to be_nil
    end

    it 'plays on while the transport is paused, armed before or then' do
      s = new_session
      s.midi_in.input = keyboard([60, 1.0, 1.2], [62, 1.6, 1.8])
      out = perform(s, {
        0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'track(:y) { |c| c.synth(voices: 4) { |v| v.number * v.gate * 10 } }', 'bg :x, seq(C3).n4.legato(0.5).loop, on: :now', 'arm :x'],
        0.8 => ['pause'], 1.4 => ['arm :y'],
      }, 2)
      expect(out[50_000]).to eq(60)
      expect(out[80_000]).to eq(62 * 11)
    end
  end

  # (the second copy's keys fell silent here until the next note)
  it 'plays a held key on through a new instrument, over a clip or alone, and through undoing it' do
    { 'bg :x, seq(C2).n1.loop, on: :now' => 36, nil => 0 }.each do |bg, clip|
      s = new_session
      s.midi_in.input = keyboard([60, 0.5, 5], [64, 4.2, 4.6])
      sound = 'track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate * %d } }'
      out = perform(s, { 0 => [format(sound, 1), bg, 'arm :x'].compact, 1.5 => [format(sound, 1000)], 3 => ['undo'] }, 6)
      out = runs(out).each_with_object([]) { |(v, ms), all| all.last && all.last[0] == v ? all.last[1] += ms : all << [v, ms] }
      held = clip + 60
      at = bg ? 2000 : 1500 # (its launch point; at once where only the keys play)
      back = 4000
      expect(out).to eq([[clip, 500], [held, at - 500], [held * 1000, back - at], [held, 200], [held + 64, 400], [held, 400], [clip, 1000]]), "with #{bg.inspect}: #{out}"
    end
  end

  it 'keeps the keys out of a cued copy, and gives them to it once it is launched' do
    s = new_session
    s.midi_in.input = keyboard([60, 0.5, 0.7], [62, 2.5, 2.7])
    lines = { 0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'bg :x, seq(R).n1.loop, on: :now', 'arm :x', 'cue :x, seq(R, C3).n2.loop'], 1.9 => ['launch :x'] }
    out = perform(s, lines, 4)
    expect(out[26_000]).to eq(60) # (once: the copy in the phones doesn't play it)
    expect(out[122_000]).to eq(62)
    expect(out[150_000]).to eq(48)
  end

  describe 'takes' do
    lines = {
      0 => ['track(:x) { |c| c.synth(voices: 6) { |v| v.hz.ramp.at(0.1) * v.amp_env } }', 'bg :x, seq(C3, E3, G3).n8.loop, on: :now',
            'track(:y) { |c| c.synth(voices: 6) { |v| v.hz.square.at(0.1) * v.amp_env } }', 'track(:k) { |k| tr909(k) }', "bg :k, grid(kick: 'x...').loop, on: :now"],
      0.4 => ['arm :x'], 0.9 => ['arm :y; disarm :x'], 1.6 => ['fx :y, ->(s) { s.lp1(900) }'], 2.4 => ['undo on: :now'], 2.7 => ['arm :k'], 3.1 => ['stop :k'],
    }.freeze

    def play_take(lines, one_synth:)
      s = new_session(one_synth: one_synth)
      s.midi_in.input = keyboard([60, 0.6, 1.3], [64, 0.7, 1.1], [67, 1.4, 2.6], [38, 2.9, 3.0], [36, 3.4, 3.5], [71, 3.3, 3.6])
      MB::Sound.seed(5)
      take = MB::Sound::Take.new(session: s)
      out = nil
      expect { out = perform(s, lines, 4, take: take) }.to output(/\Astop :k: its/).to_stderr
      [out, take.to_ruby]
    end

    def replay(text, sizes)
      out = []
      MB::Sound::Take::Replay.last = nil
      Object.new.instance_eval(text)
      expect {
        MB::Sound::Take::Replay.last.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: sizes, channels: 1, tail: 0) { |m| out << m[0].dup }
      }.to output(/\Astop :k: its/).to_stderr
      SpecBuffers.join(out)
    end

    it 'replay moves, undo, and drums sample for sample at any buffer size' do
      out, text = play_take(lines, one_synth: true)
      expect(text).to include("  one_synth: true,\n")
      [[800], *SlowTier.slow_tier([[367, 368], [64]], keep: 1)].each do |sizes|
        again = replay(text, sizes)
        n = [out.length, again.length].min
        expect(n).to be > 180_000
        expect((again[0...n] - out[0...n]).abs.max).to be < 1e-6, "#{sizes}"
      end
    end

    it 'from before one synth replay with the copies they were played on' do
      out, text = play_take(lines, one_synth: false)
      expect(text).not_to include('one_synth')
      again = replay(text, [800])
      n = [out.length, again.length].min
      expect((again[0...n] - out[0...n]).abs.max).to be < 1e-6
    end
  end

  # Lines and keys at random against a model of what each track plays
  # (ClipAndHands), arm states and copies checked after every buffer.
  describe 'random sessions' do
    def walk(seed, sizes)
      w = ClipAndHands::Walk.new(Random.new(seed))
      s = new_session(channels: 3)
      err = $stderr
      $stderr = StringIO.new # (what the lines say)
      out = w.play(s, sizes: sizes, binding: b) {
        problems = s.arrangement.arm_problems + s.arrangement.copy_problems
        raise problems.inspect unless problems.empty?
      }
      ClipAndHands.differ(w, out)
    ensure
      $stderr = err
      s&.close
    end

    # (390, 772, and 1270 found something the first hundred seeds hadn't)
    { [800] => [390, *1..4], [367, 433] => [772, 1270, 5, 6] }.each do |sizes, seeds|
      it "play the clip and the keys note for note (#{sizes.join('/')}-frame buffers)", render_budget: { seconds: 40, reason: 'each session is 4 s of lines and keys at random' } do
        seeds.each { |seed| expect(problem = walk(seed, sizes)).to be_nil, "seed #{seed}: #{problem}" }
      end
    end

    SlowTier.slow_tier((100...220).each_slice(12).to_a, keep: 0).each do |seeds|
      it "play the clip and the keys note for note (seeds #{seeds.minmax.join('-')})", render_budget: { seconds: 60, reason: 'each session is 4 s of lines and keys at random' } do
        seeds.each { |seed| sizes = [[800], [367, 433], [64, 736]][seed % 3]; expect(problem = walk(seed, sizes)).to be_nil, "seed #{seed} at #{sizes}: #{problem}" }
      end
    end
  end
end
