# A clip that is over plays again when its launch comes round (a flow's
# section, `go`, `bg`), whatever its sound still does (scenes-again-1; session
# fuzz seed 192).  A scene took a track whose release or echo still rang, even
# far below hearing, for one that plays the scene's clip already, and left it
# alone: the section passed without its hit.
RSpec.describe(MB::Sound::Arrangement, :aggregate_failures) do
  let(:sessions) { [] }
  let(:b) { MB::Sound::Take.console_binding }

  after { sessions.each(&:close) }

  def new_session(bpm = 120)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: bpm), channels: 1, buffer_size: 800, realtime: false, raise_errors: true).tap { |s| sessions << s }
  end

  # Runs +lines+ (bars => console lines, typed there) for +bars+ in buffers of
  # +sizes+; returns the first channel.
  def perform(lines, bars, bpm: 120, sizes: [800], keys: [], take: false)
    ev = MB::Sound::MIDI::Event
    MB::Sound.seed(3)
    s = new_session(bpm)
    s.exact_lanes = true
    bar = 240 * 48_000 / bpm
    events = keys.flat_map { |n, on, off| [ev.parse([0x90, n, 100], time: (on * 240 / bpm).to_r), ev.parse([0x80, n, 64], time: (off * 240 / bpm).to_r)] }
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events)) unless keys.empty?
    @take = MB::Sound::Take.new(session: s) if take
    s.advance_idle = true
    left = lines.sort.to_h
    out = []
    done = 0
    total = (bars * bar).round
    sizes.cycle do |n|
      break if done >= total
      left.keys.select { |t| t * bar <= done }.each { |t|
        left.delete(t).each { |code| MB::Sound::Session.with_context(session: s) { take ? @take.line(code, b) : b.eval(code) } }
      }
      n = [n, total - done].min
      out << s.process_buffer(n)[0].dup
      done += n
    end
    SpecBuffers.join(out)
  end

  # The peak of the 40 ms after each of +times+ (bars).
  def peaks(out, times, bpm: 120)
    times.map { |t|
      f = (t * 240 * 48_000 / bpm).round
      out[f...[f + 1920, out.length].min].abs.max.to_f
    }
  end

  # +out+ has a hit at each of +times+ as loud as the first one.
  def expect_hits(out, times, about = nil, bpm: 120)
    p = peaks(out, times, bpm: bpm)
    expect(p[0]).to be > 0.01, about.to_s
    expect(p.min).to be > 0.6 * p[0], "#{about}: peaks #{p.map { |x| x.round(4) }} at bars #{times}"
  end

  crash = ['track(:x) { |k| tr808(k) }', "$c = grid(16, cymbal: 'X')"]
  organ = ['track :x, L.inst.house_organ', '$c = seq(C3, E3).n8']
  # (a short note, far quieter by the next bar, with a release of 6 s)
  pluck = ['track(:x) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.env(0.001, 0.1, 0.02, 6).no_velocity } }', '$c = seq(C3).n16']
  # (a linear patch: what rings adds to what is struck)
  echo = ['track(:x) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.env(0.001, 0.05, 0, 0.01).no_velocity }.delay(3.n16, feedback: 0.8) }', '$c = seq(C3).n16']
  hall = ['track(:x) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.env(0.001, 0.05, 0, 0.01).no_velocity }.reverb(:hall) }', '$c = seq(C3).n16']
  # (each gate that is open adds its note number)
  gates = ['track(:x) { |c| c.synth(voices: 4) { |v| v.number * v.gate } }', '$c = seq(C3).n16']

  { 'a crash' => [crash, 1], 'an organ' => [organ, 2] }.each do |what, (sound, len)|
    it "plays #{what} at every pass of a flow and at every go, the same in 256 and 800 frames" do
      times = [0, len, 2 * len]
      { 'flow' => ["flow { a #{len}, times: 3 }"],
        'go' => ['go :a', "at_bar(#{1 + len}) { go :a }", "at_bar(#{1 + 2 * len}) { go :a, on: :beat }"] }.each do |how, lines|
        big, small = [800, 256].map { |n| perform({ 0 => [*sound, 'scene :a, x: $c', *lines] }, 2 * len + 0.1, sizes: [n]) }
        expect_hits(big, times, how)
        expect_hits(small, times, how)
        expect((big - small).abs.max).to be < 1e-4 * big.abs.max, how
      end
    end
  end

  it 'plays a clip as long as its section, at any tempo' do
    sound = ['track(:x) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.env(0.001, 0.05, 0, 0.01).no_velocity } }', '$c = seq(C3, C3, C3, C3).n4']
    [126, 133.7, 174].each do |bpm|
      [800, 256].each do |n|
        out = perform({ 0 => [*sound, 'scene :a, x: $c', 'flow { a 1, times: 3 }'] }, 3, bpm: bpm, sizes: [n])
        expect_hits(out, (0...12).map { |i| i / 4.0 }, "#{bpm} bpm, #{n} frames", bpm: bpm)
      end
    end
  end

  it 'plays it in sections that take turns, in one that loops, by :on, and on a track with a lead' do
    flow = 'flow { verse 1; chorus 1; verse; chorus }'
    { 'turns' => ['scene :verse, x: $c', 'scene :chorus, x: $c', flow],
      ':on' => ['scene :verse, x: $c', 'scene :chorus, x: :on', flow],
      'loop!' => ['scene :a, x: $c', 'flow { a 1 }', 'loop!'] }.each do |what, lines|
      expect_hits(perform({ 0 => [*pluck, *lines] }, 3.5), [0, 1, 2, 3], what)
    end
    lead = ['track(:x, lead: 0.02) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.env(0.001, 0.1, 0.02, 6).no_velocity } }', '$c = seq(C3, C3).n2']
    # (the first pass, which nothing could lead, ends on the bar, after the
    # second one's start)
    p = peaks(perform({ 0 => [*lead, 'scene :a, x: $c', 'flow { a 1, times: 3 }'] }, 3), [1, 1.5, 2, 2.5].map { |t| t - 0.02 })
    expect(p.min).to be > 0.5, p.inspect
  end

  { 'an echo' => echo, 'a reverb' => hall }.each do |what, sound|
    it "lets #{what} ring on over the new hit" do
      head = [*sound, 'scene :a, x: $c']
      [[800], [256]].each do |sizes|
        both, first, second = [%w[1 2], %w[1], %w[2]].map { |at|
          perform({ 0 => [*head, *at.map { |n| "at_bar(#{n}) { go :a, on: :now }" }] }, 2.5, sizes: sizes)
        }
        tail = first[96_000...240_000].abs.max
        expect(tail).to be > 0.01
        expect((both - first - second).abs.max).to be < 1e-3 * tail
      end
    end
  end

  it 'plays it on an armed track, under a key that is held over the repeat' do
    head = { 0 => [*gates, 'scene :a, x: $c', 'arm :x', 'flow { a 1, times: 3 }'] }
    note = MB::Sound::C3.number
    out = perform(head, 3, keys: [[72, 0.5, 1.5]])
    at = ->(bar) { out[(bar * 96_000).round].round(3) }
    expect([0.03, 0.3, 0.75, 1.03, 1.3, 1.75, 2.03, 2.3].map(&at)).to eq([note, 0, 72, note + 72, 72, 0, note, 0])

    # (as long as its section: over at the repeat, not where the flow asks)
    long = { 0 => [gates[0], '$c = seq(C3, D3).n2', 'scene :a, x: $c', 'arm :x', 'flow { a 1, times: 3 }'] }
    out = perform(long, 3, keys: [[72, 0.6, 1.2]])
    expect([0.25, 0.55, 0.75, 1.1, 1.25, 1.75, 2.25, 2.75].map { |t| out[(t * 96_000).round].round(3) }).to eq(
      [note, note + 2, note + 74, note + 72, note, note + 2, note, note + 2]
    )
  end

  it 'plays it muted unheard, and heard again once unmuted' do
    out = perform({ 0 => [*pluck, 'scene :a, x: $c', 'flow { a 1, times: 4 }'], 0.8 => ['mute :x, on: :now'], 1.8 => ['unmute :x, on: :now'] }, 3.5)
    p = peaks(out, [0, 1, 2, 3])
    expect(p[1]).to be < 1e-4
    expect(p.values_at(2, 3).min).to be > 0.6 * p[0], p.inspect
  end

  it 'is one step to undo, as bg is, and plays again after' do
    head = [*echo, 'scene :a, x: $c', 'go :a']
    once = perform({ 0 => head }, 2.5)
    expect((perform({ 0 => head, 0.7 => ['go :a'], 0.9 => ['undo'] }, 2.5) - once).abs.max).to be < 1e-6 # (before it lands)
    twice = perform({ 0 => head, 0.7 => ['go :a'] }, 2.5)
    expect_hits(twice, [0, 1])
    expect((perform({ 0 => head, 0.7 => ['go :a'], 0.8 => ['undo'], 0.9 => ['redo!'] }, 2.5) - twice).abs.max).to be < 1e-6

    go, bg = %w[go\ :a bg\ :x].map { |again| perform({ 0 => head, 0.7 => [again], 1.2 => ['undo(on: :now)'], 1.4 => ['go :a'] }, 2.5) }
    expect(go).to eq(bg)
    expect_hits(go, [0, 1, 2])
  end

  it 'replays from a take, sample for sample' do
    lines = { 0 => [*echo, 'scene :a, x: $c', 'go :a'], 0.7 => ['go :a'], 1.2 => ['bg :x'], 2.2 => ['flow { a 1, times: 2 }'] }
    out = perform(lines, 4.9, take: true)
    expect_hits(out, [0, 1, 2, 3, 4])
    again = []
    MB::Sound.seed(3)
    expect { @take.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [367, 368], channels: 1, tail: 0) { |m| again << m[0].dup } }.not_to output(/wasn't in the take/).to_stderr
    again = SpecBuffers.join(again)
    n = [out.length, again.length].min
    expect(n).to be > 4 * 96_000
    expect((again[0...n] - out[0...n]).abs.max).to be < 1e-6
  end

  it 'plays it with bg on the next bar, once however often it is typed, beside an fx that waits' do
    { 'bg' => ['bg :x'], 'bg, bg' => ['bg :x', 'bg :x'], 'bg clip' => ['bg :x, $c'], 'fx, bg' => ['fx :x, ->(s) { s * 1 }', 'bg :x'] }.each do |what, lines|
      out = perform({ 0 => [*pluck, 'bg :x, $c'], 0.7 => lines }, 1.5)
      p = peaks(out, [0, 1])
      expect(p[1]).to be_within(0.1 * p[0]).of(p[0]), "#{what}: #{p}"
      expect(sessions.last.undo_steps.length).to eq(what == 'fx, bg' ? 3 : 2), what
    end
  end

  # (as bg, which says "already playing")
  it 'changes nothing for a go typed while the notes play' do
    head = [gates[0], '$c = seq(C3, D3).n2', 'scene :a, x: $c', 'go :a']
    alone, typed = [{}, { 0.7 => ['go :a'] }].map { |more| perform({ 0 => head, **more }, 2) }
    expect(typed).to eq(alone)
  end

  it 'leaves alone what still plays: a loop, a one-shot longer than the section, a track the scene gives no clip' do
    { 'a loop' => ['$c = seq(C3, D3).n2.loop', 'scene :a, x: $c'],
      'a longer one-shot' => ['$c = seq(C3, D3, E3, F3).n1', 'scene :a, x: $c'],
      'keep' => ['$c = seq(C3).n16', 'scene :a, others: :keep'] }.each do |what, lines|
      alone, flow = [[], ['flow { a 1, times: 3 }']].map { |f| perform({ 0 => [gates[0], *lines, 'bg :x, $c, on: :now', *f] }, 3) }
      expect(flow).to eq(alone), what
    end
  end

  # (launches planned before the player's first buffer: it has read nowhere
  # yet, which isn't a jump; repeats-1's review)
  it 'plays every hit that `every` and `after` launch, from the first on' do
    patch = 'track(:x) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.amp_env(0.001, 0.05, 0, 0.05).no_velocity } }'
    { 'every(1.beat) { bg :x, $c }' => [0.25, 0.5, 0.75, 1, 1.25, 1.5], 'every(2.beats) { bg :x, $c }' => [0.5, 1, 1.5] }.each do |line, hits|
      expect_hits(perform({ 0 => [patch, '$c = seq(C3).n16', line] }, 2), hits, line)
    end
    typed = ['bg :x, $c, on: :now', 'after(in: 1.beat) { bg :x, on: :now }', 'after(in: 2.beats) { bg :x, on: :now }']
    out = perform({ 0 => [patch, '$c = seq(C3).n16'], 0.5 => typed, 2 => typed }, 3)
    expect_hits(out, [0.5, 0.75, 1, 2, 2.25, 2.5], 'after')
  end
end
