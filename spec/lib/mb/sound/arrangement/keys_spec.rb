# The keyboard follows `design` (device model, slice 1).  Every track plays
# its held notes' numbers as a level on a channel of its own, so each sample
# says which notes the track hears: one dropped, doubled, sent to another
# track, or left hanging changes it.  The expected levels are worked out
# from the notes played.  120 BPM at 48 kHz, 800-frame buffers (60 a second).
RSpec.describe(MB::Sound::Arrangement::Keys, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:sessions) { [] }

  before do
    allow(MB::Sound::UI).to receive_messages(show: nil, off: nil)
    # (stand-ins play the keyboards: nothing opens a port)
    allow(MB::Sound).to receive(:attach_session_midi)
  end

  after do
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    MB::Sound::UI::Inspect.target = nil
    sessions.each(&:close)
    MB::Sound.rewind
  end

  TRACKS = %i[pad bass drums lead].freeze

  def new_session
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 4, sleep: false), channels: 4, buffer_size: 800, realtime: false, raise_errors: true,
      transport: MB::Sound::Sequence::Transport.new(bpm: 120)
    ).tap { |s| sessions << s }
  end

  # The console line for track +name+, its held notes' sum (times +scale+)
  # on its own channel.
  def track_line(name, scale = 1)
    i = TRACKS.index(name)
    "track(#{name.inspect}) { |c| MB::Sound::GraphNode::Channels.new(Array.new(4) { |ch| ch == #{i} ? c.synth(voices: 8) { |v| v.gate * v.number * #{scale} } : 0.constant }) }"
  end

  # +name+ on a clip of rests (so `design` plays no phrase on it).
  def rest_line(name) = "bg #{name.inspect}, seq(R).n1.loop, on: :now"

  # [note, on, off] rows (seconds) as events, with +more+ raw messages
  # ([bytes, seconds]).
  def keys(notes, more = [])
    list = notes.flat_map { |n, on, off| [[[0x90, n, 100], on], [[0x80, n, 64], off]] } + more
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(*list.map { |b, t| ev.parse(b, time: t.to_r) }, realtime: true))
  end

  # Plays +lines+ ({ buffer => console lines }) for +buffers+ buffers with
  # +boards+ ({ input name => Stream }).  Returns [channels, take, session].
  def perform(boards, lines, buffers)
    s = new_session
    boards.each { |n, st| s.midi_in(n).input = st }
    take = MB::Sound::Take.new(session: s)
    b = MB::Sound::Take.console_binding
    out = Array.new(4) { [] }
    buffers.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: s) { take.line(code, b) } }
      s.process_buffer.each_with_index { |c, ch| out[ch] << c.dup }
    end
    [out.map { |c| SpecBuffers.join(c) }, take, s]
  end

  # The level of +notes+ ([note, on, off] seconds) over +frames+ frames.
  def level(notes, frames, scale: 1)
    out = Numo::SFloat.zeros(frames)
    notes.each do |n, on, off|
      a = (on.to_r * 48000).floor
      b = [(off.to_r * 48000).floor, frames].min
      out[a...b] += n * scale if b > a
    end
    out
  end

  def expect_heard(data, expected)
    expected.each do |name, want|
      got = data[TRACKS.index(name)]
      want = level(want, got.length) if want.is_a?(Array)
      bad = (got - want).abs.gt(1e-3).where
      expect(bad.length).to eq(0), "#{name}: #{bad.length} samples differ, the first at #{bad[0].to_f / 48000} s (#{got[bad[0]]}, expected #{want[bad[0]]})" if bad.length > 0
    end
  end

  # +take+ replayed at each of +sizes+ matches +data+ sample for sample.
  def expect_replays(take, data, sizes = [[800], [367, 368], [64]])
    sizes.each do |z|
      got = Array.new(4) { [] }
      expect { take.replay.render(MB::Sound::NullOutput.new(channels: 4, sleep: false), buffer_sizes: z, channels: 4, tail: 0) { |m| m.each_with_index { |c, i| got[i] << c.dup } } }
        .not_to output(/wasn't in the take|raised/).to_stderr
      got.each_with_index do |c, i|
        c = SpecBuffers.join(c)
        n = [c.length, data[i].length].min
        expect(n).to be > data[i].length - 1000
        expect((c[0...n] - data[i][0...n]).abs.max).to eq(0), "#{TRACKS[i]} differs in the replay at #{z}"
      end
    end
  end

  let(:setup) { [track_line(:pad), track_line(:bass), rest_line(:bass), 'bg :clock, 0.constant, on: :now'] }

  it 'moves the armed keyboard to the designed track and back, each held note ending where it began, and replays' do
    k = keys([[60, 0.5, 2.0], [64, 0.6, 1.2], [40, 1.5, 1.8], [43, 2.2, 3.4], [62, 3.0, 3.2]])
    data, take, s = perform({ 'K' => k }, { 0 => [*setup, "arm :pad, input: 'K'"], 60 => ['design :bass'], 170 => ['design off'] }, 330)
    # (design at 1 s, off at 2.83 s)
    expect_heard(data, pad: [[60, 0.5, 2.0], [64, 0.6, 1.2], [62, 3.0, 3.2]], bass: [[40, 1.5, 1.8], [43, 2.2, 3.4]])
    moves = s.journal.changes.select { |e| e.kind == :keys }
    expect(moves.map { |e| [e.data[:input], e.data[:to], e.lands.frame] }.uniq).to eq([['K', :bass, 48000], ['K', nil, 136000]])
    expect(s.players.keys.grep(/live/)).to eq([])
    expect(s.arrangement.arm_problems).to eq([])
    expect(take.to_ruby).to include('choices: [[:keys, :bass, [["K"]]]]')
    expect_replays(take, data)
  end

  it 'moves on the exact frame inside a buffer, at any buffer size' do
    # (a scheduled block's design lands on its beat: 2 s + 1/3 beat)
    at = 'at_bar(2, beat: 4/3r) { MB::Sound::Session.current.arrangement.design_keys(:bass) }'
    k = keys([[60, 2.1, 2.5], [61, 2.1666, 2.3], [62, 2.16670, 2.4]])
    data, = perform({ 'K' => k }, { 0 => [*setup, "arm :pad, input: 'K'", at] }, 180)
    expect_heard(data, pad: [[60, 2.1, 2.5], [61, 2.1666, 2.3]], bass: [[62, 2.16670, 2.4]])
  end

  it 'ends pedals, a bent wheel, and aftertouch where they began, and a pedal still down holds the new track too' do
    pedal = ->(v, t) { [[0xb0, 64, v], t] }
    k = keys([[60, 0.5, 0.8], [40, 1.4, 1.6], [41, 2.1, 2.3]], [pedal.(127, 0.6), pedal.(0, 1.9), pedal.(127, 2.2), pedal.(0, 2.6)])
    data, take, = perform({ 'K' => k }, { 0 => [*setup, "arm :pad, input: 'K'"], 60 => ['design :bass'] }, 200)
    # (the pedal held at the move keeps the pad's note, and what the bass
    # plays while it is down)
    expect_heard(data, pad: [[60, 0.5, 1.9]], bass: [[40, 1.4, 1.9], [41, 2.1, 2.6]])
    expect_replays(take, data, [[800], [367, 368]])
  end

  it 'keeps an accompaniment on a second keyboard untouched through design, turns, a swap, a third track, design off, and undo' do
    # K is designed with, N plays the drums all along, I is armed and idle
    # until the end
    n = (0...60).map { |i| [36 + (i * 5) % 24, 0.3 + i * 0.1, 0.3 + i * 0.1 + [0.05, 0.17, 0.33][i % 3]] }
    k = [[60, 0.5, 2.1], [41, 1.3, 1.6], [42, 1.9, 2.6], [43, 2.7, 3.1], [70, 3.2, 3.9], [71, 3.6, 4.4], [61, 4.6, 4.9], [62, 5.2, 5.6]]
    boards = { 'K' => keys(k), 'N' => keys(n), 'I' => keys([[80, 6.0, 6.2]]) }
    lines = {
      0 => [*setup, track_line(:drums), track_line(:lead), rest_line(:lead), 'knob :"bass/gain", 1.0, range: 0..2',
            "arm :pad, input: 'K'", "arm :drums, input: 'N'", "arm :lead, input: 'I'"],
      60 => ['design :bass'],
      75 => ['turn :"bass/gain", 0.5'],
      150 => [track_line(:bass, 2)], # (2.5 s: 42 is held)
      200 => ['design :lead'],
      260 => ['design off'],
      300 => ['undo'],
    }
    data, take, s = perform(boards, lines, 400)
    expect_heard(data, drums: n)
    expect_heard(data, pad: [k[0], k[6], k[7]])
    expect_heard(data, lead: [k[5], [80, 6.0, 6.2]]) # (lent K beside its own I)
    # (the bass's new synth plays the held 42 on)
    bass = level([k[1], [42, 1.9, 2.5]], data[1].length) + level([[42, 2.5, 2.6], k[3]], data[1].length, scale: 2) + level([[70, 3.2, 3.9]], data[1].length, scale: 2)
    expect_heard(data, bass: bass)
    expect(s.arrangement.lent_keys).to be_empty
    expect(s.arrangement.arm_problems).to eq([])
    expect_replays(take, data)
  end

  # Random moves of three keyboards over four tracks against the rule: a note
  # is played by the tracks its keyboard is on when it is struck, until it
  # is let go.
  (1..3).each do |seed|
    it "keeps three keyboards apart through random arms, disarms, and designs (seed #{seed})" do
      rng = Random.new(seed)
      names = %w[K N I]
      home = {} # (track => keyboard)
      lent = {} # (keyboard => track)
      lines = { 0 => [*TRACKS.map { |t| track_line(t) }, 'bg :clock, 0.constant, on: :now'] }
      on = names.to_h { |n| [n, [[0r, []]]] } # (keyboard => [time, its tracks] from there on)
      18.times do |i|
        t = 5 + i * 17
        track = TRACKS.sample(random: rng)
        board = names.sample(random: rng)
        case rng.rand(5)
        when 0, 1
          next if home[track] && lent.key?(home[track]) # (see "arms without moving the keys")
          lines[t] = ["arm #{track.inspect}, input: '#{board}'"]
          home[track] = board
        when 2
          next unless home[track]
          lines[t] = ["disarm #{track.inspect}"]
          home.delete(track)
        when 3
          lines[t] = ["design #{track.inspect}, keys: '#{board}'"]
          lent = { board => track }
        else
          lines[t] = ['design off']
          lent = {}
        end
        names.each { |n| on[n] << [Rational(t, 60), lent[n] ? [lent[n]] : home.select { |_, b| b == n }.keys] }
      end
      heard = TRACKS.to_h { |t| [t, []] }
      boards = names.each_with_index.to_h { |n, k|
        at = 0.2
        notes = []
        while at < 5.2
          len = 0.05 + rng.rand * 0.9
          note = [30 + k * 20 + notes.length % 19, at, at + len]
          notes << note
          on[n].reverse.find { |t, _| t * 48_000 <= (at.to_r * 48_000).floor }[1].each { |t| heard[t] << note }
          at += 0.05 + rng.rand * 0.4
        end
        [n, keys(notes)]
      }
      data, take, s = perform(boards, lines, 380)
      expect(s.arrangement.arm_problems).to eq([])
      expect_heard(data, heard)
      expect_replays(take, data, [[367, 368]])
    end
  end

  it 'leaves the keys with keys: false, or with none armed, and says nothing about it' do
    k = keys([[60, 0.5, 2.0], [62, 1.5, 1.8]])
    data, _, s = perform({ 'K' => k }, { 0 => [*setup, "arm :pad, input: 'K'"], 60 => ['design :bass, keys: false'] }, 150)
    expect_heard(data, pad: [[60, 0.5, 2.0], [62, 1.5, 1.8]], bass: [])
    expect(s.journal.changes.map(&:kind)).not_to include(:keys)

    s = new_session
    run = ->(code) { MB::Sound::Session.with_context(session: s) { MB::Sound::Take.console_binding.eval(code) } }
    setup.each(&run)
    text = nil
    expect { text = run.('design :bass').to_s }.not_to output.to_stderr
    expect(text).not_to match(/keyboard|keys/)
    expect(s.arrangement.lent_keys).to be_empty
    expect(run.('design off').to_s).not_to match(/keyboard|keys/)
  end

  it 'moves the keyboard keys: names, and gives it back at the next design or design off' do
    boards = { 'mioXL Korg KRONOS' => keys([[60, 0.5, 0.7], [61, 1.5, 1.7], [62, 2.5, 2.7], [63, 3.5, 3.7]]), 'nanoKEY2' => keys([[50, 0.5, 0.7], [51, 1.5, 1.7], [52, 2.5, 2.7], [53, 3.5, 3.7]]) }
    lines = {
      0 => [*setup, track_line(:drums), track_line(:lead), rest_line(:lead), "arm :pad, input: 'mioXL Korg KRONOS'", "arm :drums, input: 'nanoKEY2'"],
      60 => ["design :bass, keys: 'nanokey'"], 120 => ['design :lead'], 180 => ['design off'],
    }
    data, take, = perform(boards, lines, 240)
    expect_heard(data, pad: [[60, 0.5, 0.7], [61, 1.5, 1.7], [63, 3.5, 3.7]], drums: [[50, 0.5, 0.7], [52, 2.5, 2.7], [53, 3.5, 3.7]],
                       bass: [[51, 1.5, 1.7]], lead: [[62, 2.5, 2.7]])
    expect_replays(take, data, [[367, 368]])
  end

  it 'refuses keys: that name no one keyboard' do
    s = new_session
    s.midi_in('USB MIDI 1').input = keys([])
    s.midi_in('USB MIDI 2').input = keys([])
    arr = s.arrangement
    expect(arr.keyboard_named(:'usb midi 2')).to eq('USB MIDI 2')
    expect { arr.keyboard_named('usb') }.to raise_error(ArgumentError, /"USB MIDI 1" or "USB MIDI 2"/)
    expect { arr.keyboard_named(true) }.to raise_error(ArgumentError, /names a keyboard/)
    expect(arr.keyboard_named('nano')).to eq('nano') # (a port to open, as arm's input: is)
  end

  it 'arms without moving the keys while designing, but connects another keyboard at once' do
    boards = { 'K' => keys([[60, 1.5, 1.7], [61, 2.5, 2.7]]), 'N' => keys([[50, 1.5, 1.7], [51, 2.5, 2.7]]) }
    lines = {
      0 => [*setup, track_line(:drums), track_line(:lead), "arm :pad, input: 'K'"],
      60 => ['design :bass'], 70 => ["arm :lead, input: 'K'", "arm :drums, input: 'N'"], 120 => ['design off'],
    }
    data, take, s = perform(boards, lines, 180)
    expect_heard(data, bass: [[60, 1.5, 1.7]], lead: [[61, 2.5, 2.7]], pad: [[61, 2.5, 2.7]], drums: [[50, 1.5, 1.7], [51, 2.5, 2.7]])
    expect(s.arrangement.arm_problems).to eq([])
    expect_replays(take, data, [[367, 368]])
  end

  it 'records and captures the track under the keys with nothing armed there, and only what that track heard' do
    k = keys([[60, 0.5, 0.7], [40, 1.2, 1.4], [41, 1.6, 1.8], [44, 4.5, 4.7]])
    lines = { 0 => [*setup, "arm :pad, input: 'K'"], 60 => ['design :bass'], 110 => ['capture'], 240 => ['rec 1'] }
    _, _, s = perform({ 'K' => k }, lines, 430)
    caps = s.arrangement.captures
    expect(caps.keys).to eq(%i[bass_1 bass_2])
    expect(caps[:bass_1].events.map(&:value)).to eq([40, 41])
    expect(caps[:bass_2].events.map(&:value)).to eq([44])

    # An armed track with its keyboard at hand is recorded, as ever
    boards = { 'K' => keys([[40, 1.2, 1.4]]), 'N' => keys([[36, 1.2, 1.4]]) }
    lines = { 0 => [*setup, track_line(:drums), "arm :pad, input: 'K'", "arm :drums, input: 'N'"], 60 => ['design :bass'], 110 => ['capture'] }
    _, _, s = perform(boards, lines, 130)
    expect(s.arrangement.captures.transform_values { |c| c.events.map(&:value) }).to eq(drums_1: [36])
  end

  it 'gives the keys back when the designed track goes, drops them at a panic, and never moves them with undo' do
    k = keys([[60, 0.5, 2.5], [40, 1.5, 1.7], [61, 2.6, 2.8]])
    lines = { 0 => [track_line(:pad), 'bg :clock, 0.constant, on: :now', "arm :pad, input: 'K'", track_line(:bass)],
              60 => ['design :bass, seq(R).n1.loop'], 65 => ['undo on: :now'], 130 => ['untrack :bass'] }
    data, take, s = perform({ 'K' => k }, lines, 180)
    expect_heard(data, pad: [[60, 0.5, 2.5], [61, 2.6, 2.8]])
    expect_heard(data, bass: [[40, 1.5, 1.7]]) # (the undo took design's clip out, not the keys)
    expect(s.journal.changes.find { |e| e.subject == :bass && e.kind == :swap }.status).to eq(:cancelled)
    expect(s.arrangement.lent_keys).to be_empty
    expect_replays(take, data, [[800]])

    MB::Sound::Session.with_context(session: s) do
      MB::Sound.module_eval(track_line(:bass))
      MB::Sound.design :bass
      expect(s.arrangement.lent_keys).to eq('K' => :bass)
      expect { MB::Sound.panic }.to output(/panic/).to_stderr
      expect(s.arrangement.lent_keys).to be_empty
      expect(s.arrangement.armed).to be_empty
    end
  end

  it 'plays a KRONOS\'s keys on the pad while its sliders edit the bass (keys: false, its panel on DESIGN)' do
    cc = MB::Sound::Controls::Profile.kronos.controls.find { |c| c.role == :panel && c.slot == 0 }.address.number
    sweep = (0..127).step(3).map { |v| [[0xb0, cc, v], 1.2 + v / 254.0] }
    k = keys([[60, 1.3, 1.6]], sweep)
    knobs = %i[pad bass].map { |t| "track(#{t.inspect}) { |c| MB::Sound::GraphNode::Channels.new(Array.new(4) { |ch| ch == #{TRACKS.index(t)} ? c.synth(voices: 4) { |v| v.gate * v.number } * 1 + knob(:\"#{t}/cut\", 0.5, range: 0..1) * 0 : 0.constant }) }" }
    dev = ->(follow) { "MB::Sound::Session.current.controls.device('K', profile: :kronos#{follow})" }
    turned = lambda { |follow, design|
      lines = { 0 => [*knobs, rest_line(:pad), rest_line(:bass), "arm :pad, input: 'K'", dev.(follow)], 60 => [design] }
      data, _, s = perform({ 'K' => k }, lines, 150)
      [data, %w[pad bass].map { |t| s.knob_named(:"#{t}/cut").latest_value.round(2) }]
    }
    data, values = turned.(', follow: :design', 'design :bass, keys: false')
    expect_heard(data, pad: [[60, 1.3, 1.6]], bass: [])
    expect(values).to eq([0.5, 0.99])

    # (by default its panel goes where its keys are)
    k = keys([[60, 1.3, 1.6]], sweep)
    data, values = turned.('', 'design :bass')
    expect_heard(data, pad: [], bass: [[60, 1.3, 1.6]])
    expect(values).to eq([0.5, 0.99])
    k = keys([[60, 1.3, 1.6]], sweep)
    _, values = turned.('', 'design :bass, keys: false')
    expect(values).to eq([0.99, 0.5])
  end

  it 'says which keyboard follows, in the line, the prompt, and tracks' do
    s = new_session
    run = ->(code) { MB::Sound::Session.with_context(session: s) { MB::Sound::Take.console_binding.eval(code) } }
    [*setup, "arm :pad, input: 'KRONOS'"].each(&run)
    s.process_buffer
    expect(run.('design :bass').to_s).to end_with('; KRONOS plays :bass until design off (then :pad again)')
    s.process_buffer
    MB::Sound::Session.with_context(session: s) { expect(MB::Sound::UI.prompt_status(color: false)).to eq('arm:pad keys:KRONOS>bass') }
    expect(s.arrangement.track_info[:bass]).to include('played by KRONOS')
    expect(s.arrangement.track_info[:pad]).to include('armed, KRONOS is on :bass until design off')
    expect(run.('design off').to_s).to end_with('; KRONOS plays :pad again')
  end

  # The review's evening (data the maintainer's own words started: "if I type
  # `design :bass` I expect the keyboard to play the bass")
  it 'plays the evening through: a bass designed, a pad added, back to the bass, recorded, swapped, undone, saved' do
    k = keys([[60, 0.5, 0.8], [40, 1.2, 1.5], [62, 2.2, 2.6], [41, 3.2, 3.4], [42, 4.2, 4.6], [43, 7.2, 7.6]])
    lines = {
      0 => [track_line(:lead), 'bg :clock, 0.constant, on: :now', "arm :lead, input: 'K'", track_line(:bass), rest_line(:bass)],
      60 => ['design :bass'],
      110 => [track_line(:pad), 'design off', 'disarm', "arm :pad, input: 'K'"],
      170 => ['design :bass'],
      230 => ['rec 1'],
      400 => [track_line(:bass, 2)],
      405 => ['undo on: :now'],
      420 => ['design off'],
    }
    data, take, s = perform({ 'K' => k }, lines, 480)
    expect_heard(data, lead: [[60, 0.5, 0.8]], pad: [[62, 2.2, 2.6], [43, 7.2, 7.6]])
    live = data[1][0...(4 * 48000)]
    expect((live - level([[40, 1.2, 1.5], [41, 3.2, 3.4]], live.length)).abs.max).to be < 1e-3
    expect(s.arrangement.captures[:bass_1].events.map(&:value)).to eq([42])
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.ruby(s.arrangement) rescue '' }.to_s).not_to include('lent')
    expect_replays(take, data, [[800], [367, 368]])
  end

  it 'replays a take from before this by the old rules: its design line moves nothing' do
    k = keys([[60, 0.5, 0.8], [62, 1.5, 1.8]])
    s = new_session
    s.midi_in('K').input = k
    lines = [*setup, "arm :pad, input: 'K'"]
    rows = [[0r, 0.5r, [0x90, 60, 100]], [0r, 0.8r, [0x80, 60, 64]], [0r, 1.5r, [0x90, 62, 100]], [0r, 1.8r, [0x80, 62, 64]]].map { |e, t, b| [e.to_i, t / 2, b] }
    r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1, master_gain: 1, fade_in: 0, fade_out: 0, rng: nil, midi_one_based: true, ends: 1.5r, seconds: 3) { |x|
      x.midi rows, input: 'K'
      lines.each { |l| x.line 0r, [0r, 0r], l }
      x.line 0.5r, [], 'design :bass'
    }
    got = Array.new(4) { [] }
    expect { r.render(MB::Sound::NullOutput.new(channels: 4, sleep: false), channels: 4, tail: 0) { |m| m.each_with_index { |c, i| got[i] << c.dup } } }
      .to output(/before|version/i).to_stdout.or output(//).to_stdout
    expect_heard(got.map { |c| SpecBuffers.join(c) }, pad: [[60, 0.5, 0.8], [62, 1.5, 1.8]], bass: [])
  end
end
