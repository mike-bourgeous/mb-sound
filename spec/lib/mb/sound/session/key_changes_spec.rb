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
    todo = { 0 => ['key :c, :major', "bg :a, #{clip}.number * 0.001, at: :now"] }.merge(lines).to_a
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
    scales = { c: [:major, :c], fs: [:major, :fs], eb: [:major, :eb], fs_minor: [:minor, :fs], fs_locrian: [:locrian, :fs] }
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

  # name => [lines, the keys from the first bar on].  (Key changes land on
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

  it 'plans the key an undo brings back before either has landed' do
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 240),
      channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
    sessions << session
    key = session.change(:key, :key, 1r, data: { root: 'F#' }) { |t| session.transport.key_change(session.transport.key_at(t).with_root('F#'), at: t) }
    MB::Sound::Session.with_context(session: session) { session.send(:restore_key_change, nil, key, 2r) }
    expect([0.5r, 1r, 1.5r, 2r, 3r].map { |pos| session.planned_key_at(pos).to_s }).to eq(['C major', 'F# major', 'F# major', 'C major', 'C major'])
  end
end
