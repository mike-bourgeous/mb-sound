# Key changes and their undos land on the same bar for everything that
# follows the key: generators read the key ahead (Session#planned_key_at),
# keyed clips at each note.
RSpec.describe(MB::Sound::Session::KeyChanges, :aggregate_failures) do
  let(:generator) { 'motifs(scale, 8, step: 1.n8, form: [:a], density: 1, vary: 0, mutate: 0, legato: 0.5, seed: 3)' }
  let(:written_clip) { 'seq(C4, D4, E4, F4, G4, A4, B4, C5).n8.loop.key(:c, :major)' }
  let(:sessions) { [] }
  after { sessions.each(&:close) }

  # Runs +lines+ (whole notes => console lines; a bar is 48000 samples) as a
  # take in buffers of +size+, playing +clip+ as note numbers.  Returns the
  # output and the take.
  def perform(clip, lines, bars:, size:)
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 240),
      channels: 1, buffer_size: size, realtime: false, raise_errors: true, master_gain: 1)
    sessions << session
    b = MB::Sound::Take.console_binding
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    todo = (clip ? { 0 => ['key :c, :major', "bg :a, #{clip}.number * 0.001, at: :now"] } : {}).merge(lines).to_a
    out = []
    ((bars * 48000.0) / size).ceil.times { |i|
      while !todo.empty? && todo[0][0] * 48000 <= i * size
        todo.shift[1].each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      end
      out << session.process_buffer[0].dup
    }
    [SpecBuffers.join(out)[0...(bars * 48000)], t]
  end

  # The key (of those the cases use) holding every note of each bar.
  def keys_of(data)
    scales = { c: [:major, :c], fs: [:major, :fs], eb: [:major, :eb], fs_minor: [:minor, :fs], fs_locrian: [:locrian, :fs], c_locrian: [:locrian, :c] }
      .transform_values { |mode, root| MB::Sound::Scale[mode, root].notes(60..71).map { |n| n.number.round % 12 } }
    data.to_a.each_slice(48000).map { |bar|
      classes = bar.each_slice(100).map { |s| (s[50] * 1000).round }.select(&:positive?).map { |n| n % 12 }.uniq
      scales.find { |_, set| (classes - set).empty? }&.first
    }
  end

  def replay(take, sizes, length)
    MB::Sound.seed(5)
    out = []
    take.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: sizes, tail: 0) { |mix| out << mix[0].dup }
    SpecBuffers.join(out)[0...length]
  end

  # name => [lines, the keys from the first bar on]; "undo and redo! in one
  # bar" and "one undone before it" cancel what waits, and check that that
  # still works.  (Key changes land on
  # bars, so a bar holds one key; an undo or redo lands on the next bar.)
  {
    'undo' => [{ 1.5r => ['key :fs, on: :bar'], 3.3r => ['undo'] }, %i[c c fs fs c c]],
    'redo!' => [{ 1.5r => ['key :fs, on: :bar'], 2.3r => ['undo'], 3.3r => ['redo!'] }, %i[c c fs c fs fs]],
    'undo and redo! in one bar' => [{ 1.5r => ['key :fs, on: :bar'], 2.3r => ['undo'], 2.5r => ['redo!'] }, %i[c c fs fs fs]],
    'undo, redo!, and undo in one bar' => [{ 1.5r => ['key :fs, on: :bar'], 2.3r => ['undo'], 2.5r => ['redo!'], 2.6r => ['undo'] }, %i[c c fs c c]],
    'two keys typed for one bar, undone one by one' => [{ 1.2r => ['key :fs, on: :bar'], 1.4r => ['key :eb, on: :bar'], 2.3r => ['undo'], 3.3r => ['undo'] }, %i[c c eb fs c c]],
    'two keys typed for one bar, one undone before it' => [{ 1.2r => ['key :fs, on: :bar'], 1.4r => ['key :eb, on: :bar'], 1.6r => ['undo'] }, %i[c c fs fs]],
    'a key and a mode for one bar' => [{ 1.2r => ['key :fs, on: :bar'], 1.4r => ['mode :locrian, on: :bar'], 2.3r => ['undo'], 3.3r => ['undo'] }, %i[c c fs_locrian fs c c]],
    'two undos at once' => [{ 0.5r => ['key :fs, on: :bar'], 1.2r => ['key :eb, on: :bar'], 2.3r => ['undo', 'undo'] }, %i[c fs eb c c]],
    'undo of a scene with a key' => [{ 0.2r => ['scene :x, key: [:fs, :minor]'], 1.3r => ['go :x'], 2.3r => ['undo'], 3.3r => ['redo!'] }, %i[c c fs_minor c fs_minor]],
  }.each do |name, (lines, keys)|
    it "#{name}: a generator and a written clip change key on the same bar, and the take replays" do
      # (367: the bar falls inside a buffer, so two changes for one bar land
      # in one buffer; replayed lines run ahead of their landings)
      [800, 367].each do |size|
        written, = perform(written_clip, lines, bars: keys.length, size: size)
        data, take = perform(generator, lines, bars: keys.length, size: size)
        expect(keys_of(written)).to eq(keys), "written, #{size}: #{keys_of(written)}"
        expect(keys_of(data)).to eq(keys), "generated, #{size}: #{keys_of(data)}"
        expect((replay(take, [4096, 367], data.length) - data).abs.max).to eq(0), "replay of #{size}"
      end
    end
  end

  # A generator decides a beat ahead: what is typed after that lands from
  # its next cycle.  A replay runs the lines ahead of where they were typed
  # and must decide the same.
  {
    'key' => [{ 1.76r => ['key :fs, on: :bar'] }, %i[c c c fs]],
    'key right away' => [{ 1.76r => ['key :fs'] }, %i[c c c fs]],
    'undo' => [{ 1.5r => ['key :fs, on: :bar'], 2.76r => ['undo'] }, %i[c c fs fs c]],
    'undo of a change that has not landed' => [{ 1.5r => ['key :fs, on: :bar'], 1.8r => ['undo'] }, %i[c c fs c]],
    'redo!' => [{ 1.5r => ['key :fs, on: :bar'], 2.3r => ['undo'], 3.78r => ['redo!'] }, %i[c c fs c c fs]],
    'redo! of an undo that has not landed' => [{ 1.5r => ['key :fs, on: :bar'], 2.3r => ['undo'], 2.8r => ['redo!'] }, %i[c c fs c fs]],
  }.each do |name, (lines, keys)|
    it "#{name} typed in the last beat before a bar: the take replays the bar as it was decided" do
      data, take = perform(generator, lines, bars: keys.length, size: 800)
      expect(keys_of(data)).to eq(keys)
      [[4096], [4096, 367], [2048, 367], [16384]].each do |sizes|
        expect((replay(take, sizes, data.length) - data).abs.max).to eq(0), "replay at #{sizes}"
      end
    end
  end

  # What a clip plays first is read where it starts, when every key typed
  # before then is known, however far ahead of that a replay's buffer begins.
  # (nil: a bar a fade falls in)
  other = 'motifs(scale, 8, step: 1.n8, form: [:a], density: 1, vary: 0, mutate: 0, legato: 0.5, seed: 4).number * 0.001'
  {
    'a clip launched' => [{ 1.2r => ["bg :b, #{other}, on: 2; stop :a, on: 2"], 1.97r => ['key :fs'] }, %i[c c fs fs]],
    'a clip replaced' => [{ 1.97r => ["key :fs, on: :bar; bg :a, #{other}, on: :bar"] }, [:c, :c, nil, :fs]],
    'a clip muted for a bar' => [{ 1.3r => ['mute :a, on: :bar'], 2.4r => ['unmute :a, on: :bar'], 2.97r => ['key :fs'] }, [:c, :c, :c, nil, :fs]],
    'a clip swapped away for a bar and back' => [{ 1.3r => ["swap :a, #{other.delete_suffix('.number * 0.001')}, on: :bar"], 2.4r => ['undo'], 2.97r => ['key :fs'] },
                                                 [:c, :c, :c, :fs, :fs]],
    'a seek back over a canceled key' => [{ 1.5r => ['key :fs, on: :bar'], 1.8r => ['undo'], 3.3r => ['seek 1, on: :bar'] }, %i[c c fs c c c c]],
  }.each do |name, (lines, keys)|
    it "#{name} right after a key typed in the last beat replays as it played" do
      data, take = perform(generator, lines, bars: keys.length, size: 800)
      expect(keys_of(data)).to eq(keys)
      [[800], [4096], [2048, 367]].each do |sizes|
        expect((replay(take, sizes, data.length) - data).abs.max).to eq(0), "replay at #{sizes}"
      end
    end
  end

  it 'replays an undo typed late over a clip on its own clock' do
    data, take = perform("#{generator}.clocked(240.bpm)", { 1.3r => ['key :fs, on: :bar'], 2.8r => ['undo'] }, bars: 5, size: 800)
    [[4096], [16384], [30000]].each { |sizes| expect((replay(take, sizes, data.length) - data).abs.max).to eq(0), "replay at #{sizes}" }
  end

  # A clip decides its generator's lead, plus how far it is humanized,
  # before a unit, and a flam window sooner where flams are read ahead.
  it 'replays an undo typed just before the generator\'s own lead, over a humanized clip and one whose flams are read ahead' do
    {
      "#{generator}.humanize(1.n32, vary: true).number" => 2.73r,
      "#{generator}.number.tap { |n| n.graph.grep(MB::Sound::MIDI::ClipSource).each { |s| s.play_flams_early(0.03) } }" => 2.735r,
    }.each do |clip, typed|
      lines = { 0r => ['key :c, :major', "bg :a, #{clip} * 0.001, at: :now"], 1.3r => ['key :fs, on: :bar'], typed => ['undo'] }
      data, take = perform(nil, lines, bars: 4, size: 800)
      expect(keys_of(data).last).to eq(:fs), clip # (the undo came too late for this bar)
      [[4096, 367], [2048, 367]].each { |sizes| expect((replay(take, sizes, data.length) - data).abs.max).to eq(0), "#{clip} replayed at #{sizes}" }
    end
  end

  it 'undoes and redoes a mode a knob moves' do
    lines = { 0.2r => ['knob :dark, 1', 'mode modes(:major, :locrian, by: knob(:dark)), on: :bar'], 2.3r => ['undo'], 3.3r => ['redo!'] }
    data, take = perform(generator, lines, bars: 5, size: 367)
    # (a moving mode counts once it lands: the first bar after it is late)
    expect(keys_of(data)).to eq(%i[c c c_locrian c c_locrian])
    expect((replay(take, [4096], data.length) - data).abs.max).to eq(0)
  end

  it 'plans the key an undo brings back before either has landed' do
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 240),
      channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
    sessions << session
    key = session.change(:key, :key, 1r, data: { root: 'F#' }) { |t| session.transport.key_change(session.transport.key_at(t).with_root('F#'), at: t) }
    MB::Sound::Session.with_context(session: session) { session.send(:restore_key_change, nil, key, 2r) }
    expect([0.5r, 1r, 1.5r, 2r, 3r].map { |pos| session.planned_key_at(pos).to_s }).to eq(['C major', 'F# major', 'F# major', 'C major', 'C major'])
  end
end
