RSpec.describe MB::Sound::Stage::Board do
  # A console session that has no output open yet: nothing renders.
  let(:session) { MB::Sound::Session.new(buffer_size: 800) }
  let(:board) { described_class.of(session) }
  let(:title) { board.elements.fetch(:title) }

  before { allow(session).to receive(:output).and_raise('opened the sound card') }
  after do
    allow(session).to receive(:output).and_call_original
    session.close
    MB::Sound.rewind
  end

  def on(s = session, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  def played(seconds = 0)
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_size: 800)
    (yield s; (seconds * 60).ceil.times { s.process_buffer }) if block_given?
    s
  end

  it 'makes a picture whose place, size, and light are knobs, and undoes it whole' do
    on { big :title, 'Hello', y: 10 }
    expect(title.text).to eq('Hello')
    expect(session.knobs.keys).to contain_exactly(:"title/x", :"title/y", :"title/size", :"title/light", :"title/chase")
    expect(board.value(title, :y)).to eq(10)
    expect(session.names.kind(:title)).to eq(:picture)
    on { undo }
    expect(board.elements).to be_empty
    expect(session.knobs).to be_empty
    expect(session.names.kind(:title)).to be_nil
    on { redo! }
    expect(title.text).to eq('Hello')
    expect(board.value(title, :y)).to eq(10)
  end

  it 'changes only what a second line gives' do
    on do
      big :title, 'Hello', color: :ok
      turn :"title/x", 5
      big :title, 'Goodbye', y: 20
    end
    board.tick(0.0)
    board.tick(0.1)
    expect(title).to have_attributes(text: 'Goodbye', color: :ok)
    expect(%i[x y].map { |k| board.value(title, k) }).to eq([5, 20])
  end

  it 'takes a picture off with its knobs and cables, and undo puts them back' do
    on do
      big :title, 'Hello'
      wire :"title/x", 2.hz.lfo, 20
      big :title, :off
    end
    expect(session.knobs).to be_empty
    expect(board.elements).to be_empty
    on { undo }
    expect(session.knob_named(:"title/x").cables.length).to eq(1)
    expect(title.text).to eq('Hello')
  end

  it 'moves cabled knobs while nothing plays, by the painter\'s clock, and opens no output' do
    on do
      big :title, 'Hello'
      wire :"title/x", 1.hz.lfo, 20
    end
    board.tick(10.0)
    xs = (1..30).map { |i| board.tick(10 + i / 30.0); board.value(title, :x) }
    expect(xs.minmax).to match([be_within(1).of(-20), be_within(1).of(20)])
    expect(session.knob_named(:"title/x").value).to eq(0)
    expect(session.frames_rendered).to be_within(800).of(48000)
    on { turn :"title/x", 50, over: 0.5.seconds }
    8.times { |i| board.tick(11 + i / 10.0) }
    expect((1..30).map { |i| board.tick(12 + i / 30.0); board.value(title, :x) }.sum / 30).to be_within(1).of(50)
  end

  it 'leaves the knobs to the render once something plays' do
    s = played(0.25) { |ses| on(ses) { bg :a, 100.hz.sine.at(-30.db); big :title, 'Hello'; wire :"title/x", 1.hz.lfo, 20 } }
    b = described_class.of(s)
    before = s.frames_rendered
    expect(b.value(b.elements[:title], :x)).to be_within(2).of(20)
    b.tick(1.0)
    b.tick(2.0)
    expect(s.frames_rendered).to eq(before)
    expect(b.moment.beat).to be_within(1e-9).of(0.5)
  ensure
    s&.close
  end

  it 'gives each effect a knob, and says what it can\'t take' do
    on { big :title, 'Hello'; fx :title, ->(pic) { pic.fuzz(0.2, seed: 3).tear(seed: 4).fuzz(seed: 5) } }
    expect(session.knobs.keys).to include(:"title/fuzz", :"title/tear", :"title/fuzz[1]")
    expect(board.value(title, :fuzz)).to be_within(1e-6).of(0.2)
    expect(on { fx :title }.to_ruby).to eq('->(pic) { pic.fuzz(0.2, seed: 3).tear(seed: 4).fuzz(seed: 5) }')
    expect { on { fx :title, ->(pic) { pic.fuz(0.2) } } }.to raise_error(ArgumentError, /did you mean fuzz/)
    expect { on { fx :title, ->(pic) { pic.fuzz(2) } } }.to raise_error(ArgumentError, /0 to 1/)
    expect { on { fx :title, ->(pic) { pic.fuzz(2.hz.lfo) } } }.to raise_error(ArgumentError, /wire :"title/)
    expect { on { fx :title, ->(_pic) { 3 } } }.to raise_error(ArgumentError, /gives the picture back/)
    expect { on { fx :title, ->(pic) { pic }, on: :bar } }.to raise_error(ArgumentError, /on: :bar/)
    on { fx :title, :off }
    expect(session.knobs.keys.grep(/fuzz|tear/)).to be_empty
    on { undo }
    expect(session.knobs.keys).to include(:"title/fuzz")
  end

  it 'refuses names that are other things, and options there are not' do
    on { track(:bass) { 100.hz.saw }; big_scope :wave }
    {
      -> { big :bass, 'x' } => /already a track/,
      -> { big :title } => /needs its text/,
      -> { big :title, 'x', spin: 3 } => /spin/,
      -> { big :title, 'x', color: :mauve } => /color/,
      -> { big :"a/b", 'x' } => /plain/,
      -> { big :wave, 'x' } => /is a big_scope/,
      -> { big_scope :wave, chase: 2 } => /chase/,
      -> { big :nothing, :off } => /nothing on the stage/,
    }.each { |line, says| expect { on(&line) }.to raise_error(ArgumentError, says) }
    expect(board.elements.keys).to eq([:wave])
  end

  it 'saves with a set, and loads as it was' do
    a = played do |s|
      on(s) do
        big :title, "Sample\ntitle", color: [255, 200, 0], y: 10
        wire :"title/x", 0.5.hz.lfo, 20
        fx :title, ->(pic) { pic.fuzz(0.1, reach: 5, seed: 3).echo(0.5, time: 1.n16).tear(seed: 1) }
        big_scope :wave, y: -25
        turn :"title/tear", 0.5
      end
    end
    a.process_buffer
    text = MB::Sound::GraphIO.dump(a.arrangement)
    b = played
    MB::Sound::GraphIO.load(text, session: b)
    2.times { b.process_buffer }
    ba, bb = [a, b].map { |s| described_class.of(s) }
    expect(bb.elements).to eq(ba.elements)
    e = bb.elements[:title]
    expect([:y, :tear, :fuzz].map { |w| bb.value(e, w).round(5) }).to eq([10, 0.5, 0.1])
    expect(b.knob_named(:"title/x").cables.length).to eq(1)
    expect(MB::Sound::GraphIO.dump(b.arrangement).lines.drop(3)).to eq(text.lines.drop(3))
  ensure
    [a, b].each { |s| s&.close }
  end

  it 'loads as it was over a picture of the same name' do
    a = played { |s| on(s) { big :title, 'New'; big_scope :wave; fx :wave, ->(pic) { pic.fuzz(0.1, seed: 2) }; turn :"wave/fuzz", 0.7 } }
    a.process_buffer
    text = MB::Sound::GraphIO.dump(a.arrangement)
    b = played { |s| on(s) { big :title, 'Old', color: :warn; fx :title, ->(pic) { pic.fuzz(0.5) }; big :wave, 'a word' } }
    MB::Sound::GraphIO.load(text, session: b)
    2.times { b.process_buffer }
    expect(described_class.of(b).elements).to eq(described_class.of(a).elements)
    expect(b.knobs.keys).to match_array(a.knobs.keys)
    expect(b.knob_named(:"wave/fuzz").value).to be_within(1e-6).of(0.7)
  ensure
    [a, b].each { |s| s&.close }
  end

  it 'turns an effect whose number was typed anew, and leaves the others where they are' do
    on do
      big :title, 'Hello'
      fx :title, ->(pic) { pic.fuzz(0.1, seed: 1).tear(0.2, seed: 1) }
      turn :"title/tear", 0.9
      fx :title, ->(pic) { pic.fuzz(0.6, seed: 1).tear(0.2, seed: 1) }
    end
    board.tick(0.0)
    board.tick(0.2)
    expect(%i[fuzz tear].map { |w| board.value(title, w).round(5) }).to eq([0.6, 0.9])
    expect { on { fx :title, ->(pic) { pic.fuzz(seed: 0.5) } } }.to raise_error(ArgumentError, /whole number/)
  end

  it 'reads only effects from a set\'s fx line' do
    b = played
    ['fx :title, ->(pic) { pic.fuzz(0.1).instance_eval }', 'fx :title, ->(pic) { exit }', 'fx :title, :hall', 'fx :none, ->(pic) { pic.fuzz(0.1) }'].each do |line|
      text = "graph 47, kind: :set\n\nbig :title, \"x\"\n#{line}\n"
      expect { MB::Sound::GraphIO.load(text, session: b) }.to raise_error(MB::Sound::GraphIO::LoadError)
    end
  ensure
    b&.close
  end

  it 'goes out with the set, and undo brings it back' do
    s = played
    on(s) { big :title, 'Hello'; clear_set }
    expect(described_class.of(s).elements).to be_empty
    on(s) { big :title, 'Again'; undo; undo }
    expect(described_class.of(s).elements[:title].text).to eq('Hello')
    expect(s.names.kind(:title)).to eq(:picture)
  ensure
    s&.close
  end
end
