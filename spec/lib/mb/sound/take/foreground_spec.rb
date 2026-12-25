# What a replay leaves out of a console line, and what it runs (takes-keep-1).
RSpec.describe(MB::Sound::Take::Foreground) do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:take) { MB::Sound::Take.new(session: session) }
  after { session.close }

  it 'skips lines of nothing but commands that show things or wait, and no others' do
    ['players', 'help :play', 'take.save :tmp, "x"', "ui :tiles", 'wait', "help\nplayers; tracks('pad')", 'knobs(:bass)', 'take.form.to_ruby', 'take.note(<<~X)', '  players  '].each do |code|
      code = "#{code}\n  words\nX" if code.end_with?('<<~X)')
      expect(described_class.skipped?(code)).to eq(true), code
    end
    ['play C4.saw', 'plot C4.saw', 'play', 'players; bg :a, C4', "help\nbg :a, C4", 'players = 3', 'players.each { |x| stop x }', 'knobs.each(&:reset)', 'scheduled.last.cancel', 'bpm 120; scheduled.last.cancel', 'x = players',
     'players if x', 'bg :a, C4; wait', 'tracks[:a].level = 3', '1', 'playersx', '# nothing'].each do |code|
      expect(described_class.skipped?(code)).to eq(false), code
    end
  end

  it 'gives the code without them, its lines where they were' do
    {
      'players; bg :a, x' => '(); bg :a, x',
      "help :play\nbg :a, x\nwait" => "()\nbg :a, x\n()",
      "ui(:tiles,\n  at: 3)\nbg :a, x" => "()\n\nbg :a, x",
      "take.note(<<~X); y = 1\n  words\nX\nz = 2" => "(); y = 1\n\n\nz = 2",
      "take.note(<<~X\n  words\nX\n); bg :b, x" => "()\n\n\n; bg :b, x",
      'bpm 120; scheduled.last.cancel' => 'bpm 120; scheduled.last.cancel',
      "é = 1; players; ü = 2" => "é = 1; (); ü = 2",
      'play C4.saw; bg :a, x' => 'play C4.saw; bg :a, x',
      'players' => 'players',
      'not ruby (' => 'not ruby (',
    }.each { |code, want| expect(described_class.without(code)).to eq(want) }
  end

  it "keeps a call on a variable of the line's that has a command's name" do
    expect(described_class.without('take.stop; x = 1', locals: [:take])).to eq('take.stop; x = 1')
  end

  it 'splits a line after its only play, where that stands alone' do
    expect(described_class.split_at_play("a = 1\nplay :house # x\nbg :a, a; b")).to eq(["a = 1\nplay :house # x\n", 'bg :a, a; b'])
    ['play x', 'a; play x', 'play x; play y; z', '3.times { play x }; y', 'play(<<~X); y' + "\n a\nX", 'x.play; y'].each { |c| expect(described_class.split_at_play(c)).to eq(nil), c }
  end

  it 'keeps the whole of a line it skips, which a console replay reads back' do
    b = MB::Sound::Take.console_binding
    MB::Sound::Session.with_context(session: session) { take.line("players\ntracks(\n  'x')", b) }
    text = take.to_ruby
    expect(text).to include("  # skipped (foreground): players\n  # ... tracks(\n  # ...   'x')\n")
    path = tmp_path('skipped.rb')
    File.write(path, text)
    expect(MB::Sound::Take::ConsoleReplay.entries(path).map(&:code)).to eq(["players\ntracks(\n  'x')"])
  end

  it 'leaves lines that begin with play out of console replays unless asked, as before' do
    ['play 0.constant.until(0.01)', 'bg :a, 0.1.constant'].each { |c| MB::Sound::Session.with_context(session: session) { take.line(c, MB::Sound::Take.console_binding) } }
    path = tmp_path('play.rb')
    File.write(path, take.to_ruby)
    [take, path].each do |source|
      expect(MB::Sound::Take::ConsoleReplay.entries(source).map(&:typed)).to eq([false, true])
      expect(MB::Sound::Take::ConsoleReplay.entries(source, foreground: true).map(&:typed)).to eq([true, true])
    end
  end

  it 'replays what stands in a line beside wait, vis, ui, and take.save, without waiting, drawing, or saving' do
    allow(MB::Sound::Take).to receive(:data_dir).and_return(tmp_path('takes'))
    expect(MB::Sound::UI).not_to receive(:show)
    rp = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: 0, fade_out: 0, rng: nil, ends: 1r, versions: MB::Sound::Take::Versions.current(dirty: false)) do |r|
      r.line 0r, [0r], "ui :tiles\nbg :a, 0.1.constant\nwait\nvis; take.save"
      r.line 1/2r, [1/2r], '[1].each { wait; vis; keys; (ui :tiles if true); x = take.save }; bg :b, 0.2.constant'
    end
    heard = []
    rp.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, tail: 0) { |mix| heard << mix[0][-1].round(3) }
    expect(heard.uniq).to eq([0.1, 0.3])
    expect(Dir[File.join(tmp_path('takes'), '**', '*.rb')]).to eq([])
  end
end
