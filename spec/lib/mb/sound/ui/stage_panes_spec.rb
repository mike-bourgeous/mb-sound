RSpec.describe 'Panes of large pictures' do
  let(:ui) { MB::Sound::UI }
  let(:grid) { MB::Sound::Plot::Text::NativeCells.new(80, 20) }

  after do
    ui.typed_line = nil
    MB::Sound.rewind
  end

  def draw(pane, state = {}, snapshot = MB::Sound::UI::Snapshot.fake, w: 60, h: 14)
    pane.draw(MB::Sound::UI::Canvas.new(grid, 5, 3, w, h), snapshot, state)
    grid.lines(:none)
  end

  def inked(lines) = lines.each_index.select { |i| !lines[i].strip.empty? }

  it 'writes the line typed last in letters rows tall, inside the pane' do
    pane = ui.panes.fetch(:typed)
    state = {}
    ui.typed_line = "bg :a, C2.saw\n"
    lines = draw(pane, state)
    expect(inked(lines).length).to be > 5
    expect(inked(lines).minmax).to satisfy { |a, b| a >= 3 && b < 17 }
    expect(lines.map { |l| l[0, 5] + l[65..] }.join.strip).to be_empty

    ui.typed_line = 'stop'
    expect(draw(pane, state)).not_to eq(lines)
    ui.typed_line = nil
    expect(inked(draw(pane, state))).to be_empty
  end

  it 'shows a block with its own lines, and a pane too small for letters as text' do
    pane = ui.panes.fetch(:typed)
    ui.typed_line = "track(:a) do\n  C2.saw\nend\n"
    expect(inked(draw(pane)).length).to be > 8
    expect(draw(pane, w: 20, h: 1)[3]).to include('track(:a) do')
  end

  it 'takes the console line from the hook that keeps its binding' do
    pry = Class.new { def current_binding = binding }.new
    allow(Pry.config).to receive(:hooks).and_return(hooks = Pry::Hooks.new)
    allow(MB::Sound::UI::ConsoleKeys).to receive(:install)
    allow(MB::Sound::UI::PryPages).to receive(:install)
    ui.install_pry!
    hooks.exec_hook(:before_eval, "C2.saw\n", pry)
    expect(ui.typed_line).to eq("C2.saw\n")
  end

  it 'draws the sound as a line rows thick' do
    data = [Numo::SFloat[*Array.new(4096) { |i| Math.sin(i / 100.0) * 0.8 }]]
    pane = ui.panes.fetch(:big_scope)
    lines = draw(pane, {}, ui::Snapshot.fake(long_scope: data))
    expect(inked(lines).length).to be > 11
    expect(lines.join.count('█')).to be > 40
    expect(inked(draw(pane, {}, nil)).length).to be_between(1, 2)
  end

  it 'shows what is on the stage of the Session in use, moving while nothing plays' do
    s = MB::Sound::Session.new(buffer_size: 800)
    allow(s).to receive(:output).and_raise('opened the sound card')
    pane = ui.panes.fetch(:stage)
    state = {}
    MB::Sound::Session.with_context(session: s) do
      expect(draw(pane, state).join).to include("big :title, 'Hello'")
      MB::Sound.big(:title, 'Hello')
      still = draw(pane, state)
      expect(inked(still).length).to be > 5
      MB::Sound.wire(:"title/x", 1.hz.lfo, 40)
      t = MB::U.clock_now
      allow(MB::U).to receive(:clock_now) { t += 0.07 }
      expect(3.times.map { draw(pane, state) }.uniq.length).to eq(3)
    end
  ensure
    allow(s).to receive(:output).and_call_original
    s.close
  end

  it 'gives a pane that needs it a longer piece of the mix' do
    feed = ui::Feed.new
    feed.needs = [:long_scope]
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_size: 800)
    s.ui_feed = feed
    s.add(100.hz.sine.at(-6.db), name: :a)
    7.times { s.process_buffer }
    got = feed.take
    expect(got.long_scope.map(&:length)).to eq([4096, 4096])
    expect(got.long_scope[0].abs.max).to be > 0.01
    expect(got.scope).to be_nil
  ensure
    s&.close
  end

  it 'gives the stage words that name nothing else on the screens' do
    words = MB::Sound::StageMethods.public_instance_methods
    expect(words).to contain_exactly(:big, :big_scope, :slides)
    named = words.flat_map { |w| ui::HelpIndex.named(w) }.map(&:label)
    expect(named).to eq(['pane big_scope']) # (the same thick line, alone)
  end
end
