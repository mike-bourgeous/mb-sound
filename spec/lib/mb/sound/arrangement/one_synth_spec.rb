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
  voices = ->(n) { ["track(:x) { |c| c.synth(voices: #{n}) { |v| v.gate } }", 'bg :x, seq(C4, E4).n1.legato(1).loop, on: :now'] }

  # (second-line-1: his `track :lead, seq(R).loop, :init` over an armed track.
  # The check built it for the line's clip, the rebuild for the silent one, and
  # all that garbage brought a major collection beside the sound.  One build
  # draws one build's seeds: library_load_spec has it for a track that plays.)
  describe "a library instrument typed where only the keys play" do
    def typed(line, note: 60)
      builds = []
      allow(MB::Sound).to receive(:preset).and_wrap_original { |m, *a, **k, &blk| builds << a; m.call(*a, **k, &blk) }
      s = new_session
      s.midi_in.input = keyboard([note, 2.6, 3.2])
      perform(s, { 0 => ['track :x, seq(R).loop, L.inst.fm_ep', 'arm :x'] }, 0.5)
      expect(s.arrangement.resting?(:x)).to eq(true)
      builds.clear
      out = perform(s, { 0 => [line] }, 4)
      [builds.length, out, s]
    end

    it 'is built once, with a clip on the line or without, and again, and the keys play it' do
      ['track :x, seq(R).loop, :init', 'track :x, seq(C2, E2).n8.loop, :init', 'track :x, :init', 'track :x, L.inst.fm_ep'].each do |line|
        builds, out, = typed(line)
        expect(builds).to eq(1), "#{line}: #{builds} builds"
        expect(out[0...100_000].abs.max).to eq(0), line # (the keys alone)
        expect(out[100_000..].abs.max).to be > 0.01, line
      end
    end

    it 'plays the clip it was given once that starts' do
      _, _, s = typed('track :x, seq(C2, E2).n8.loop, :init')
      expect(perform(s, { 0 => ['bg :x, on: :now'] }, 1).abs.max).to be > 0.01
    end

    # (a synth silenced by a swap was built for its clip, and the same
    # instrument carries on from that build)
    it 'is built once after a stop too, typed again and again' do
      builds = 0
      allow(MB::Sound).to receive(:preset).and_wrap_original { |m, *a, **k, &blk| builds += 1; m.call(*a, **k, &blk) }
      s = new_session
      s.midi_in.input = keyboard
      perform(s, { 0 => ['track :x, seq(C2, E2).n8.loop, L.inst.fm_ep', 'bg :x, on: :now', 'arm :x'] }, 0.5)
      expect { perform(s, { 0 => ['stop :x, on: :now'] }, 0.5) }.to output(/its clip stops/).to_stderr
      expect(s.arrangement.resting?(:x)).to eq(true)
      2.times do
        builds = 0
        perform(s, { 0 => ['track :x, L.inst.fm_ep'] }, 2.5)
        expect(builds).to eq(1)
      end
    end

    # (a silent clip never fails: accepted, such a line was silent at its `bg`)
    it 'refuses a clip its drums have nothing for, and the old beat plays on' do
      s = new_session
      s.midi_in.input = keyboard
      perform(s, { 0 => ["track :x, grid(16, kick: 'x...').loop, L.kit.tr909", 'arm :x'] }, 0.5)
      root = MB::Sound::Internal.root_rng.dup
      expect { perform(s, { 0 => ["track :x, grid(16, kick: 'x...', cowbell: 'x.x.').loop, L.kit.tr909"] }, 0.1) }.to raise_error(/cowbell/)
      expect(MB::Sound::Internal.root_rng).to eq(root)
      expect(perform(s, { 0 => ['bg :x, on: :now'] }, 0.5).abs.max).to be > 0.1

      s = typed('track :x, :init').last
      ['L.kit.tr909', 'L.inst.funk_kit'].each do |kit|
        expect { perform(s, { 0 => ["track :x, seq(C9).loop, #{kit}"] }, 0.1) }.to raise_error(/seq\(C9\)|C9/)
      end
    end

    it 'takes a kit where a melody rested, and leaves a refused line without a trace' do
      s = typed("track :x, grid(16, kick: 'x...').loop, L.kit.tr909").last
      expect(s.arrangement.tracks[:x].clip).to be_a(MB::Sound::Sequence::Kit)
      _, _, s = typed('track(:x) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.gate } }')
      was = MB::Sound::Internal.root_rng.dup
      expect { perform(s, { 0 => ['track(:x) { |c| c.nothing_there }'] }, 0.1) }.to raise_error(/nothing_there/)
      expect(MB::Sound::Internal.root_rng).to eq(was)
    end
  end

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
        1.9 => ['bg :x, seq(C3, R).n2.legato(1).loop.named(:riff)'],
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

    it 'has its synth made with it in silence, so its first arm builds nothing, and keeps the last ones' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: :virtual, buffer_size: 800), channels: 1, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      sessions << s
      s.midi_in.input = keyboard
      run = ->(code) { MB::Sound::Session.with_context(session: s) { b.eval(code) } }
      sound = ->(n) { "track(:#{n}) { |c| c.synth(voices: 2) { |v| v.number * v.gate } }" }
      run.(sound.(:early))
      expect(s.kept_graph(:early)).to be_nil # (nothing played yet: no build can be heard)
      run.('bg :z, 0.constant, on: :now')
      run.(sound.(:busy))
      expect(s.kept_graph(:busy)).to be_nil # (something plays: a build could interrupt it)
      run.('stop :z, on: :now, fade: 0')
      $one_synth_builds = 0
      run.('track(:x) { |c| $one_synth_builds += 1; c.synth(voices: 2) { |v| v.number * v.gate } }')
      expect($one_synth_builds).to eq(1) # (the check of its definition is that build)
      graph = s.kept_graph(:x)
      expect(graph).not_to be_nil
      expect(s.stopped.keys).to eq([:z]) # (`resume` starts what was stopped, not this)
      expect(s.players.keys).to eq([])
      run.('arm :x')
      expect(s.graph_after_queue(:x).first).to equal(graph)

      last = described_class::READY
      (0..last).each { |i| run.(sound.("t#{i}")) }
      expect((0..last).map { |i| s.kept_graph(:"t#{i}").nil? }).to eq([true] + [false] * last)
      run.('arm :t0') # (one let go is built again)
      expect(s.arrangement.arm_problems).to eq([])
      expect(s.graph_after_queue(:t0).first).not_to be_nil

      # (a set's tracks come by the dozen: loading one took twice as long)
      text = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'many').gsub(/:t(\d)/, ':u\\1') }
      MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) }
      expect(s.arrangement.tracks.keys).to include(:u1)
      expect((0..last).map { |i| s.kept_graph(:"u#{i}") }).to all(be_nil)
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

  # (each was wrong once: the branch's review)
  describe 'stopping and starting around the keys' do
    # (its idle voices rest then, Synth#rest_lanes: the keys played nothing)
    it 'plays keys that come while a one-shot clip is over and its last note rings' do
      [[800], [128, 672]].each do |sizes|
        s = new_session
        s.midi_in.input = keyboard([60, 2.5, 3.0])
        out = perform(s, {
          0 => ['track(:x, seq(C3).n4) { |c| c.synth(voices: 4) { |v| v.hz.sine * v.env(0.001, 0.1, 0.7, 6) } }', 'bg :x, on: :now'],
          1.7 => ['arm :x'],
        }, 3.0, sizes: sizes)
        expect(s.players).to include(:x)
        expect(out[(2.6 * 48_000).to_i...(2.9 * 48_000).to_i].abs.max).to be > 1.5 * out[(2.1 * 48_000).to_i...(2.4 * 48_000).to_i].abs.max
      end
    end

    # (KN4: the clip's end had ended the drum, the voice, or the synth before the
    # effect, and `arm` left the keys on it.  A note at 0, over at 0.5 s; `arm` at
    # 1 s, a key at 1.5 s.)
    describe 'with a synth of their own once a one-shot is over and only rings' do
      voice = 'c.synth(voices: 2) { |v| v.hz.sine * v.env(0.001, 0.1, 0.7, 0.05) }'
      echo = "track(:x, seq(C3).n4) { |c| #{voice}.delay(1.n4, feedback: 0.95) }"
      sounds = {
        'a delay after the synth' => echo,
        'an effect in its fx' => "track(:x, seq(C3).n4, fx: ->(s) { s.delay(1.n4, feedback: 0.95) }) { |c| #{voice} }",
        'a reverb in each voice' => 'track(:x, seq(C3).n4) { |c| c.synth(voices: 2) { |v| (v.hz.sine * v.env(0.001, 0.1, 0.7, 0.05)).reverb(:hall) } }',
        'a voice that goes on by and_then' => 'track(:x, seq(C3).n4) { |c| c.synth(voices: 2) { |v| (v.hz.sine * v.env(0.001, 0.1, 0.7, 0.05)).and_then(0.constant.until(3)) } }',
        'no voices of its own' => 'track(:x, seq(C3).n4) { |c| (c.hz.saw * c.env(0.001, 0.1, 0.7, 0.05)).delay(1.n4, feedback: 0.95) }',
        'a long release' => 'track(:x, seq(C3).n4) { |c| c.synth(voices: 2) { |v| v.hz.sine * v.env(0.001, 0.1, 0.7, 6) } }',
        'a drum kit' => "track :x, grid(kick: 'x...', crash: 'x...'), L.kit.tr909",
      }

      # What a key adds from its start on, and what plays without one.
      def added(lines, at: 1.5, seconds: 2.5, note: 60)
        with, without = [[[note, at, at + 0.4]], []].map { |keys|
          MB::Sound.seed(4)
          s = new_session
          s.midi_in.input = keyboard(*keys)
          out = perform(s, lines, seconds)
          MB::Sound::Session.with_context(session: s) { MB::Sound::UI::Design.close } if MB::Sound::UI::Design.designing?(:x)
          expect(s.arrangement.arm_problems + s.arrangement.copy_problems).to eq([])
          out
        }
        from = (at * 48_000).to_i
        expect((with - without)[0...from - 800].abs.max).to eq(0)
        [(with - without)[from..].abs.max, without]
      end

      sounds.each do |what, line|
        it "plays them on #{what}, and leaves what rings as it was" do
          note = what == 'a drum kit' ? 36 : 60
          play = [line, 'bg :x, on: :now']
          key, armed = added({ 0 => play, 1 => ['arm :x'] }, note: note)
          expect(key).to be > 0.2
          _, unarmed = added({ 0 => play }, note: note)
          expect((armed - unarmed).abs.max).to be < 1e-6
        end
      end

      it 'plays them as design brings them, and after an undo, a disarm, and an arm for recording alone' do
        play = [echo, 'bg :x, on: :now']
        [{ 0.5 => ['track(:y) { |c| c.synth(voices: 2) { |v| 0.1 * v.gate } }', 'arm :y'], 1 => ['design :x'] },
         { 0.7 => ['arm :x'], 0.8 => ['undo(on: :now)'], 1.2 => ['arm :x'] },
         { 0.7 => ['arm :x'], 0.9 => ['disarm :x'], 1.2 => ['arm :x'] },
         { 0.7 => ['arm :x, monitor: false'], 1.2 => ['arm :x'] }].each do |lines|
          expect(added({ 0 => play, **lines })[0]).to be > 0.2, lines.inspect
        end
        # (an undone arm leaves the echo, and no keys)
        key, out = added({ 0 => play, 0.7 => ['arm :x'], 1 => ['undo(on: :now)'] })
        expect(key).to eq(0)
        expect(out[-24_000..].abs.max).to be > 0.1
        # (nor the one-shot from its start again)
        long = [sounds.fetch('a long release'), 'bg :x, on: :now']
        undone = added({ 0 => long, 0.7 => ['arm :x'], 1 => ['undo(on: :now)'] })[1]
        expect((undone - added({ 0 => long })[1]).abs.max).to be < 1e-6
      end

      it 'leaves a patch alone that takes no notes' do
        deaf = { 0 => ["track(:x, seq(C3).n4) { |_c| seq(C4, D4).n4.synth(voices: 1) { |v| v.hz.sine * v.env(0.001, 0.1, 0.7, 0.05) }.delay(1.n4, feedback: 0.9) }", 'bg :x, on: :now'] }
        plain = perform(new_session.tap { |s| s.midi_in.input = keyboard }, deaf, 2.5)
        armed = nil
        expect { armed = perform(new_session.tap { |s| s.midi_in.input = keyboard }, { **deaf, 1.2 => ['arm :x'] }, 2.5) }.to output(/can't play the keys/).to_stderr
        expect(armed).to eq(plain)
      end

      # (no keys: a stop's ring-out silences a one-shot that is over too, or its
      # voices end, and what brings it back is silent)
      it 'brings back a one-shot stopped while only its end rang, by resume, bg, or a scene' do
        kit = sounds.fetch('a drum kit')
        [{ 0.7 => ['stop :x, ring: true'], 1 => ['resume :x, on: :now'] },
         { 0.7 => ['stop :x, ring: true'], 1 => ['bg :x, on: :now'] },
         { 0 => [kit, 'scene :a, x: :on', 'scene :b, x: :off', 'go :a, on: :now'], 0.7 => ['go :b, on: :now'], 1 => ['go :a, on: :now'] }].each do |lines|
          out = perform(new_session, { 0 => [kit, 'bg :x, on: :now'], **lines }, 2.5)
          expect(out[48_000..].abs.max).to be > 0.9 * out[0...33_600].abs.max, lines.inspect
        end
      end

      it 'plays the clip again over it, and replays from a take sample for sample' do
        lines = { 0 => [echo, 'bg :x, on: :now'], 1 => ['arm :x'], 2 => ['bg :x, on: :now'] }
        s = new_session
        s.midi_in.input = keyboard([60, 1.5, 1.9], [64, 2.6, 2.9])
        MB::Sound.seed(5)
        take = MB::Sound::Take.new(session: s)
        out = perform(s, lines, 4, take: take)
        alone = added(lines.reject { |t, _| t == 2 }, at: 3.9, seconds: 4)[1]
        expect((out - alone)[96_000...110_000].abs.max).to be > 0.2
        again = []
        MB::Sound.seed(5)
        take.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [367, 368], channels: 1, tail: 0) { |m| again << m[0].dup }
        again = SpecBuffers.join(again)
        n = [out.length, again.length].min
        expect(n).to be > 180_000
        expect((again[0...n] - out[0...n]).abs.max).to be < 1e-6
      end
    end

    let(:sound) { 'track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }' }
    let(:loop) { 'bg :x, seq(C2).n1.legato(1).loop, on: :now' }
    let(:once) { 'bg :x, seq(C2, D2).n2.legato(1), on: :now' }

    def heard(lines, *notes, seconds: 6)
      s = new_session
      s.midi_in.input = keyboard(*notes)
      out = nil
      expect { out = perform(s, lines, seconds) }.to output(/\A(stop :x: its clip stops.*\n)?\z/).to_stderr
      expect(s.arrangement.arm_problems).to eq([])
      runs(out).each_with_object([]) { |(v, ms), all| all.last && all.last[0] == v ? all.last[1] += ms : all << [v, ms] }
    end

    it 'plays the clip again on a synth still ringing out after its keys left (bg, a scene, resume)' do
      ['bg :x, on: :now', 'go :s, on: :now', 'resume :x, on: :now'].each do |again|
        out = heard({ 0 => [sound, 'track(:s1) { |c| c.number * 0 }', 'scene :s, x: :on', 'arm :x', loop], 2.1 => ['stop :x, fade: 0'], 2.2 => ['disarm :x', again] })
        expect(out).to eq([[36, 2100], [0, 1900], [36, 2000]]), "#{again}: #{out}"
      end
    end

    it 'brings the clip back with resume while the keys play its synth' do
      expect(heard({ 0 => [sound, 'arm :x', loop], 2.1 => ['stop :x, fade: 0'], 2.4 => ['resume :x, on: :now'] })).to eq([[36, 2100], [0, 1900], [36, 2000]])
    end

    it 'keeps the synth for the keys when a one-shot stops where it ends' do
      expect(heard({ 0 => [sound, 'arm :x', once], 1 => ['stop :x, on: :bar'] }, [60, 5, 5.5])).to eq([[36, 1000], [38, 1000], [0, 3000], [60, 500], [0, 500]])
      lines = { 0 => [sound, 'arm :x', 'scene :a, x: seq(C2, D2).n2.legato(1)', 'scene :b, x: :off', 'go :a, on: :now'], 1 => ['go :b, on: :bar'] }
      expect(heard(lines, [60, 5, 5.5])).to eq([[36, 1000], [38, 1000], [0, 3000], [60, 500], [0, 500]])
    end

    it 'plays a held key on when a one-shot that is over starts again, or a capture lands on it' do
      expect(heard({ 0 => [sound, 'arm :x', once], 4 => ['bg :x, on: :now'] }, [60, 3, 7], seconds: 8)).to eq(
        [[36, 1000], [38, 1000], [0, 1000], [60, 1000], [96, 1000], [98, 1000], [60, 1000], [0, 1000]]
      )
      expect(heard({ 0 => [sound, 'arm :x', once], 2.5 => ['capture :x, length: 1'] }, [60, 1, 6], seconds: 8)[2..3].map(&:first)).to eq([60, 120]).or eq([60, 0])
    end

    it 'stops a clip at its launch point though the keys leave before it' do
      expect(heard({ 0 => [sound, 'arm :x', loop], 2.2 => ['stop :x, on: :bar'], 2.3 => ['disarm :x'] })).to eq([[36, 4000], [0, 2000]])
    end

    # (without keys too)
    it 'keeps a clip launched on a muted or held track through an fx there' do
      %w[mute hold].each do |word|
        out = heard({ 0 => [sound, loop], 0.4 => ["#{word} :x"], 0.6 => ['bg :x, seq(D2).n1.loop, on: :now'], 0.8 => ['fx :x, ->(s) { s * 2 }, on: :now'], 1 => ["un#{word} :x"] }, seconds: 3)
        expect(out.last).to eq([76, 1000]), "#{word}: #{out}"
      end
    end

    it "mutes a held track's own lines too where no keys play it" do
      own = 'track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } + seq(1).n1.loop.synth(voices: 1) { |v| 100 * v.gate } }'
      expect(heard({ 0 => [own, loop], 1 => ['hold :x'], 2.5 => ['unhold :x'] }, seconds: 5)).to eq([[136, 1000], [0, 3000], [136, 1000]])
    end
  end

  it 'ends a note two keyboards hold once both have let go' do
    s = new_session
    s.midi_in('A').input = keyboard([60, 0.5, 2])
    s.midi_in('B').input = keyboard([60, 1, 3])
    out = perform(s, { 0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'bg :z, 0.constant, on: :now', "arm :x, input: 'A'"],
                       0.2 => ["MB::Sound::Session.current.arrangement.design_keys(:x, ['B'])"] }, 4)
    expect([0.4, 0.6, 1.5, 2.5, 3.2].map { |t| out[(t * 48_000).to_i] }).to eq([0, 60, 60, 60, 0])
  end

  it 'records what a keyboard plays into a track armed without its monitor, also once design has moved the keyboard' do
    s = new_session
    s.midi_in.input = keyboard([62, 5, 5.5])
    lines = { 0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'track(:y) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'bg :z, 0.constant, on: :now',
                    'arm :x', 'MB::Sound::Session.current.arrangement.design_keys(:y)'],
              0.5 => ['MB::Sound::Session.current.arrangement.keys_home', 'disarm :x', 'arm :x, monitor: false'], 1.5 => ['rec 2, on: :bar'] }
    perform(s, lines, 8)
    expect(s.arrangement.captures[:x_1].events.map(&:value)).to eq([62])
  end

  it 'goes back to one synth after an old take was played in the session, its armed tracks too' do
    s = new_session
    s.midi_in.input = keyboard([60, 1, 2])
    arr = s.arrangement
    was = arr.keys_design
    arr.one_synth = false
    perform(s, { 0 => ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', 'bg :z, 0.constant, on: :now', 'arm :x'] }, 0.1)
    expect(s.players.keys).to include(:'x/live')
    MB::Sound::Session.with_context(session: s) { arr.keys_design = was }
    out = perform(s, {}, 1.5)
    expect(arr.one_synth?).to eq(true)
    expect(s.players.keys).to eq(%i[z x])
    expect(out[60_000]).to eq(60)
    expect(arr.arm_problems).to eq([])
  end

  # (the second copy's keys fell silent here until the next note)
  it 'plays a held key on through a new instrument, over a clip or alone, and through undoing it' do
    { 'bg :x, seq(C2).n1.legato(1).loop, on: :now' => 36, nil => 0 }.each do |bg, clip|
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

    # (the undo hadn't landed as `redo!` took it back: playback stopped, and
    # so did the replay of a take with `arm` and `undo` close together)
    it 'plays and replays an arm undone and done again before the undo\'s bar' do
      line = 'track(:x) { |c| c.synth(voices: 2) { |v| v.gate } }'
      play = { 0 => [line, 'bg :x, seq(C4).n1.loop, on: :now'], 0.5 => ['arm :x'], 0.7 => ['undo'], 0.9 => ['redo!(on: :now)'] }
      [play, play.except(0.9), play.except(0.7, 0.9).merge(0.5 => ['arm :x', 'undo(on: :now)'])].each do |lines|
        s = new_session
        s.midi_in.input = keyboard([64, 2.2, 2.8])
        take = MB::Sound::Take.new(session: s)
        out = perform(s, lines, 3, take: take)
        expect(s.arrangement.arm_problems).to eq([])
        expect(out[(2.5 * 48_000).to_i]).to eq(lines.key?(0.9) ? 2 : 1), lines.inspect
        again = []
        take.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [800], channels: 1, tail: 0) { |m| again << m[0].dup }
        again = SpecBuffers.join(again)
        n = [again.length, out.length].min
        expect(n).to be > 120_000
        # (a replay has no keyboard, but the keys its take kept)
        expect((again[0...n] - out[0...n]).abs.max).to be < 1e-6, lines.inspect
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

    # The same with the tracks sent to a bus by lines among the others.
    def routed_walk(seed, sizes)
      w = ClipAndHands::Walk.new(Random.new(seed), routes: true)
      s = new_session(channels: 4)
      err = $stderr
      $stderr = StringIO.new
      levels = []
      out = w.play(s, sizes: sizes, binding: b) {
        problems = s.arrangement.arm_problems + s.arrangement.copy_problems
        raise problems.inspect unless problems.empty?
        levels << ClipAndHands.send_levels(s)
      }
      [ClipAndHands.differ(w, out) || ClipAndHands.tap_differs(w, out, levels), levels.count(&:any?)]
    ensure
      $stderr = err
      s&.close
    end

    it 'play the same with sends made, turned, muted, taken out, and undone between, and the bus has what they play', render_budget: { seconds: 60, reason: 'each session is 4 s of lines and keys at random' } do
      sent = [[24, [800]], [7, [367, 433]], [51, [64, 736]], [20, [800]]].sum { |seed, sizes|
        problem, fed = routed_walk(seed, sizes)
        expect(problem).to be_nil, "seed #{seed}: #{problem}"
        fed
      }
      expect(sent).to be > 400 # (buffers with a send open)
    end

    SlowTier.slow_tier((300...360).each_slice(12).to_a, keep: 0).each do |seeds|
      it "play the same with sends between (seeds #{seeds.minmax.join('-')})", render_budget: { seconds: 60, reason: 'each session is 4 s of lines and keys at random' } do
        seeds.each { |seed| sizes = [[800], [367, 433], [64, 736]][seed % 3]; expect(problem = routed_walk(seed, sizes)[0]).to be_nil, "seed #{seed} at #{sizes}: #{problem}" }
      end
    end

    SlowTier.slow_tier((100...220).each_slice(12).to_a, keep: 0).each do |seeds|
      it "play the clip and the keys note for note (seeds #{seeds.minmax.join('-')})", render_budget: { seconds: 60, reason: 'each session is 4 s of lines and keys at random' } do
        seeds.each { |seed| sizes = [[800], [367, 433], [64, 736]][seed % 3]; expect(problem = walk(seed, sizes)).to be_nil, "seed #{seed} at #{sizes}: #{problem}" }
      end
    end
  end
end
