require_relative '../../../../support/ui_helpers'

# The tiled console, headless: a FakeTerminal (a pty read by a MB::Term::VT) is
# the terminal, and the REPL is a real Pry and Reline on the screen's own
# pty (in a thread here; the console adopts its main-thread Pry instead).
RSpec.describe(MB::Sound::UI::Tiles, :aggregate_failures) do
  after do
    @tiles&.stop
    @term&.close
  end

  def start(layout = :tiles, **opts)
    @tiles, @term = ui_tiles(layout, **opts)
    expect(@term.wait_for('t> ')).to eq(true), @term.text
  end

  def nav(keys)
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.type(keys)
  end

  def repl_rect = @tiles.tiler.rects[:repl]

  # The text of +rect+ (default: the REPL pane) on the fake terminal and in
  # the screen's grid (scope panes write their own bytes, so whole screens
  # differ there).
  def region(text, rect = repl_rect)
    text.lines.map(&:chomp)[rect.y, rect.h].map { |l| l[rect.x, rect.w] }
  end

  def expect_same_screen
    @term.settle
    expect(region(@term.text)).to eq(region(@tiles.to_text))
    status = @tiles.rows - 1
    expect(@term.lines[status]).to eq(@tiles.to_text.lines[status].chomp)
  end

  it 'owns the alternate screen, runs Pry in the REPL pane, and gives the terminal back' do
    mode = @term&.slave&.console_mode
    start
    term = @term
    expect(term.vt.alt?).to eq(true)
    expect(term.text).to include('TRACKS', 'MASTER', ' REPL ')
    term.type("6 * 7\r")
    expect(term.wait_for('=> 42')).to eq(true)
    r = repl_rect
    row = term.lines.index { |l| l.include?('=> 42') }
    expect(term.lines[row][r.x, 5]).to eq('=> 42')

    # The cursor sits after the prompt in the REPL pane
    term.settle
    expect([term.vt.row, term.vt.col]).to eq([r.y + 2, r.x + 3])

    # What the terminal shows is exactly the screen's grid (diffed frames add up)
    expect_same_screen

    before = term.slave.console_mode
    # The input thread ends when told to (the wake pipe), not killed after
    # its 0.5 s wait for input (test-speed-3: every stop took 0.5 s)
    reader = @tiles.instance_variable_get(:@reader)
    allow(reader).to receive(:kill).and_call_original
    @tiles.stop
    expect(reader).not_to have_received(:kill)
    expect(reader.alive?).to eq(false)
    term.settle
    expect(term.vt.alt?).to eq(false)
    expect(term.vt.cursor_visible?).to eq(true)
    expect(term.slave.console_mode.to_s).not_to eq(before.to_s) if mode.nil?
  end

  # (tuner-fixes-1: "Running plot when UI is up should ... rescale the plot
  # to the panel size instead of the console size")
  it 'sizes text plots to the REPL pane while it is up' do
    start(:tiles, rows: 40, cols: 160)
    MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
    r = @tiles.repl_size
    expect(r).to eq([repl_rect.w, repl_rect.h])
    expect(r[0]).to be < 160
    expect(MB::Sound::UI.console_size).to eq(r)
    p = MB::Sound::Plot::Plotter.terminal(height_fraction: 0.8)
    expect(p.width).to eq(r[0] - 1)
    expect(p.height).to eq(((r[1] - 1) * 0.8).round)
  ensure
    MB::Sound::UI.instance_variable_set(:@tiles, nil)
  end

  # (tuner-fixes-1, the maintainer's answer: plots in "either their own
  # pane or a modal toggle with the pry pane")
  it 'shows plots in a plot pane beside the REPL, the next one replacing it, q closing it' do
    start(:tiles, rows: 40, cols: 160)
    MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
    out = StringIO.new
    $stdout = out
    MB::Sound.plot(440.hz.sine, samples: 480)
    $stdout = STDOUT
    expect(out.string).not_to include('⠀' * 4) # (no text plot printed)
    expect(@tiles.tiler.layout.panes).to include(:plot, :repl)
    pane = MB::Sound::UI.panes[:plot]
    first = pane.figure
    expect(first).not_to be_nil
    expect(@tiles.tiler.rects[:plot].h).to be >= 6
    expect(@tiles.tiler.focus).not_to eq(:plot) # (the console keeps its keys)
    @tiles.refresh
    expect(region(@tiles.to_text, @tiles.tiler.rects[:plot]).join).to match(/[⠁-⣿]/) # (drawn)
    chart = MB::Sound.chart { line Numo::SFloat[0, 1, 0, -1, 0] }
    expect(chart.pretty_inspect).to eq("(in the plot pane)\n")
    expect(pane.figure).not_to equal(first)
    expect(@tiles.tiler.layout.panes.count(:plot)).to eq(1)
    expect(pane.key_action(:close, {})).to eq(:close) # (q)
    @tiles.send(:pane_result, :plot, :close)
    expect(@tiles.tiler.layout.panes).not_to include(:plot)
    expect(chart.pretty_inspect).to eq("(in the plot pane)\n") # (opens it again)
    expect(@tiles.tiler.layout.panes).to include(:plot)
    MB::Sound::UI.facade.plot(false)
    expect(@tiles.tiler.layout.panes).not_to include(:plot)
    $stdout = out = StringIO.new
    MB::Sound::UI.instance_variable_set(:@tiles, nil)
    MB::Sound.chart { line Numo::SFloat[0, 1, 0] }.show
    $stdout = STDOUT
    expect(out.string).not_to be_empty # (no screen: printed)
  ensure
    $stdout = STDOUT
    MB::Sound::UI.instance_variable_set(:@tiles, nil)
  end

  it 'enters NAV with Ctrl-], picks, zooms, and leaves with i, keys going back to the REPL' do
    start
    nav('z')
    expect(@term.wait_for('(zoomed)')).to eq(true)
    expect(@tiles.tiler.rects.keys).to eq([:repl])
    expect(@tiles.host.size).to eq([29, 100]) # the whole screen but the status line
    @term.type('z4')
    expect(@term.wait_for(/ 4 \w+ /)).to eq(true)
    @term.type('i')
    expect(@term.wait_for(' REPL ')).to eq(true)
    @term.type("1 + 2\r")
    expect(@term.wait_for('=> 3')).to eq(true)
  end

  it 'splits, shows a pane in the new slot from the palette, resizes to the cell, and undoes' do
    start
    w = repl_rect.w
    nav('v')
    expect(@term.wait_for('an empty slot')).to eq(true)
    expect(@tiles.tiler.focus).to eq(:empty1)
    @term.type(":show :knobs\r")
    expect(@term.wait_for('KNOBS')).to eq(true)
    expect(@tiles.tiler.layout.panes).to include(:knobs)
    @term.type('1') # transport is pane 1 (reading order); back to the REPL with h/l
    @tiles.act(MB::Term::Input::Action.of(:focus_index, @tiles.tiler.numbered.index(:repl) + 1))
    before = repl_rect.w
    @term.write("\e[1;2C\e[1;2C\e[1;6C") # shift-right, shift-right, ctrl-shift-right: 7 cells
    @term.settle
    expect(repl_rect.w).to eq(before + 7)
    expect(@tiles.host.size[1]).to eq(before + 7)
    expect(@tiles.layout.to_ruby).to match(/weight: \d+/)
    @term.type('uuuuu')
    @term.settle
    expect(@tiles.tiler.layout).to eq(MB::Sound::UI.tile_layouts[:tiles])
    expect(repl_rect.w).to eq(w)
  end

  it 'takes multi-line input, Tab completion, bracketed pastes, and Ctrl-C' do
    start
    @term.type("def spec_tiles_x\r42\rend\r")
    expect(@term.wait_for('=> :spec_tiles_x')).to eq(true)
    @term.type("spec_tiles_\t")
    expect(@term.wait_for('t> spec_tiles_x')).to eq(true)
    @term.type("\r")
    expect(@term.wait_for(/=> 42 /)).to eq(true)
    @term.write("\e[200~[1,\r 2].sum\e[201~")
    @term.type("\r")
    expect(@term.wait_for('=> 3')).to eq(true)
    @term.type("sleep 20\r")
    sleep 0.3
    @term.write("\x03")
    expect(@term.wait_for('Interrupt')).to eq(true)
    @term.type("7 * 3\r")
    expect(@term.wait_for('=> 21')).to eq(true)
  end

  it 'keeps a scrollback: scrolls back, searches, and returns to the live view' do
    start
    @term.type("pry_instance.output.puts((0...200).map { |i| \"row \#{i}\" })\r")
    expect(@term.wait_for('row 199')).to eq(true)
    nav('g')
    expect(@term.wait_for(/lines up/)).to eq(true)
    expect(@term.wait_for(/\brow 0\b/)).to eq(true)
    @term.type('/row 150')
    expect(@term.wait_for('/row 150')).to eq(true)
    @term.type("\r")
    @term.settle
    expect(@tiles.scroll).to be > 0
    expect(@term.text).to match(/\brow 150\b/)
    @term.type('G')
    @term.settle
    expect(@tiles.scroll).to eq(0)
    expect(@term.text).to include('row 199')
    expect(@tiles.copy).to include('row 199')
  end

  it 'hides with Ctrl-Z (the console on the normal screen through the pty), and Ctrl-Z brings back the layout and scrollback' do
    start
    @term.type("6 * 7\r")
    expect(@term.wait_for('=> 42')).to eq(true)
    nav('v')
    expect(@term.wait_for('an empty slot')).to eq(true)
    @term.type('i')
    @term.write("\x1a")
    d = MB::U.clock_now + 3
    sleep 0.02 until !@term.vt.alt? || MB::U.clock_now > d
    expect(@term.vt.alt?).to eq(false)
    expect(@tiles.hidden?).to eq(true)
    expect(@tiles.active?).to eq(false)
    expect(@tiles.host.active?).to eq(true)
    expect(@term.wait_for('tiles hidden; the session plays on')).to eq(true)
    @term.type("10 + 1\r") # typed on the plain screen, evaluated by the same Pry
    expect(@term.wait_for('=> 11')).to eq(true)

    @term.write("\x1a")
    expect(@term.wait_for('an empty slot')).to eq(true) # the split survived
    expect(@term.wait_for('=> 42')).to eq(true) # and the REPL's screen
    expect(@tiles.hidden?).to eq(false)
    @term.type("1 + 2\r")
    expect(@term.wait_for('=> 3')).to eq(true)
  end

  it 'follows the terminal size' do
    start(rows: 24, cols: 80)
    @term.resize(30, 110)
    @term.settle
    expect(@term.wait_for(/ REPL /)).to eq(true)
    expect(@tiles.rows).to eq(30)
    expect(@tiles.cols).to eq(110)
    expect(@tiles.host.size).to eq([repl_rect.h, repl_rect.w])
    expect_same_screen
  end

  # Every LUFS line on the screen lies inside the meters pane (a pane body
  # kept from an old layout drew at its old place: ux-1 bug 1).
  def expect_meters_only_in_place
    @term.settle
    r = @tiles.tiler.rects[:meters]
    [@tiles.to_text, @term.text].each do |text|
      rows = text.lines.each_index.select { |y| text.lines[y].include?('LUFS') }
      expect(rows.length).to eq(1), text
      expect(rows[0]).to be_between(r.y, r.y + r.h - 1)
      expect(text.lines[rows[0]].index('LUFS')).to be_between(r.x, r.x + r.w - 1)
    end
  end

  it 'repaints every pane in its new place after a resize, a layout switch, and a terminal resize' do
    start(source: -> { ui_fake_snapshot })
    expect(@term.wait_for('LUFS')).to eq(true)
    expect_meters_only_in_place

    # Grow the transport row: everything below moves down
    @tiles.resize(:down, 3, name: :transport)
    expect_meters_only_in_place

    @tiles.layout(:studio) # meters is the first tab of the right column
    expect_meters_only_in_place
    @tiles.layout(:tiles)
    expect_meters_only_in_place

    @term.resize(36, 120)
    expect_meters_only_in_place
    @tiles.undo
    expect_meters_only_in_place
  end

  it 'wakes the painter once for the REPL output after a key with Tiles.echo_wake (ui-perf-1, an option)' do
    old = MB::Sound::UI::Tiles.echo_wake
    MB::Sound::UI::Tiles.echo_wake = true
    start
    host = @tiles.instance_variable_get(:@host)
    expect(host.on_output).not_to be_nil
    painter = @tiles.instance_variable_get(:@painter)
    wakes = 0
    fake = Object.new
    fake.define_singleton_method(:wakeup) { wakes += 1 if Thread.current.name == 'MB::Term pty' } # (the echo's wakes, not the key's)
    begin
      @tiles.instance_variable_set(:@painter, fake)
      @term.type('1')
      ok = wait_until(timeout: 2) { wakes >= 1 }
      expect(ok).to eq(true)
      @term.type('2')
      expect(wait_until(timeout: 2) { wakes >= 2 }).to eq(true)
      settled = wakes
      @tiles.send(:echo_output) # (more output: no key since the last wake)
      expect(wakes).to eq(settled)
      @tiles.instance_variable_set(:@echo_key_at, @tiles.instance_variable_get(:@clock).call - 1.0)
      @tiles.send(:echo_output) # (a key long ago: no wake)
      expect(wakes).to eq(settled)
    ensure
      @tiles.instance_variable_set(:@painter, painter)
      MB::Sound::UI::Tiles.echo_wake = old
    end
  end

  it 'sends a full repaint as the cells that changed, the terminal showing the grid after focus moves, zooms, overlays, and modes (ui-perf-1)' do
    start(source: -> { ui_fake_snapshot })
    expect(@term.wait_for('LUFS')).to eq(true)
    whole = -> { [@term.text, @tiles.to_text].map { |t| t.lines.map(&:rstrip).join("\n") } }
    same = lambda do |what|
      @term.read_and_settle
      ok = wait_until(timeout: 2) { a, b = whole.(); a == b }
      a, b = whole.()
      expect(ok).to eq(true), "#{what}: the terminal shows\n#{a}\n\nthe grid holds\n#{b}"
    end
    same.('start')

    cleared = @term.bytes
    nav('2')
    same.('focus 2')
    nav('3')
    same.('focus 3')
    nav('z')
    same.('zoom')
    nav('z')
    same.('unzoom')
    nav('?')
    expect(@term.wait_for('keys (Esc closes')).to eq(true)
    same.('key overlay')
    @term.write("\e")
    same.('overlay closed')
    @term.type('i')
    same.('back to the REPL')
    # (every step sent the whole screen before: 34 KB for these seven
    # steps; their changed cells are 10 KB, 2026-11-16)
    expect(@term.bytes - cleared).to be < 20_000

    @tiles.act(MB::Term::Input::Action.of(:redraw)) # Ctrl-L still sends everything
    same.('redraw')
  end

  it 'draws rules between stacked panes, joined, with the lower pane\'s title set into the rule (ux-1 item 9)' do
    %i[unicode ascii].each do |glyphs|
      @tiles&.stop
      @term&.close
      start(:studio, rows: 34, cols: 120, glyphs: glyphs, source: -> { ui_fake_snapshot })
      expect(@term.wait_for('QUEUED')).to eq(true)
      @term.settle
      lines = @term.lines
      q = @tiles.tiler.rects[:queue]
      h, j = glyphs == :ascii ? ['-', '+'] : ['─', '┤']
      n = @tiles.tiler.numbered.index(:queue) + 1
      expect(lines[q.y - 1][0, q.w + 1]).to eq("#{h} QUEUED ".ljust(q.w - 4, h) + " #{n} #{h}" + j), lines[q.y - 1] # (the pane's number at the right, ux-1 r3 item 37)
      expect(lines[q.y]).to include('17:3   knob :cut') # the body starts on the pane's first row
      expect(@tiles.to_text.scan('QUEUED').length).to eq(1)
      r = @tiles.tiler.rects[:repl]
      expect(lines[r.y + r.h][r.x - 1]).to eq(glyphs == :ascii ? '+' : '├') # the REPL's rule meets the column rule
    end
  end

  it 'shows the keys with ? in NAV (the focused keyboard\'s too); Esc closes them, a listed key closes them and acts (ux-1 items 10, r3 20)' do
    start(:keys, rows: 40, cols: 140)
    expect(@term.wait_for(' KEYS ')).to eq(true)
    @term.write("\x1d") # KEYS -> NAV (the keyboard stays focused)
    expect(@term.wait_for(' NAV ')).to eq(true)
    expect(@tiles.tiler.focus).to eq(:keyboard)
    @term.type('?')
    expect(@term.wait_for('keys (Esc closes')).to eq(true)
    @term.settle(quiet: 0.1)
    expect(@term.text).to include('Panes', 'Console', 'Modes', 'pick a pane by its number', 'Keyboard', 'capture into the armed tracks', 'Ctrl-W then')
    @term.write("\e") # Esc closes only
    expect(@term.wait_for(/\A(?!.*Esc closes;)/m)).to eq(true)
    expect(@tiles.key_help?).to eq(false)
    expect(@tiles.router.mode).to eq(:nav)
    @term.type('?')
    expect(@term.wait_for('keys (Esc closes')).to eq(true)
    @term.type('z') # closes the overlay and zooms, as NAV z would
    expect(wait_until { @tiles.tiler.layout.zoom == :keyboard }).to eq(true)
    expect(@tiles.key_help?).to eq(false)
    @term.type('z')
    expect(wait_until { @tiles.tiler.layout.zoom.nil? }).to eq(true)
    # Focus elsewhere: only NAV's keys
    @tiles.act(MB::Term::Input::Action.of(:focus_index, @tiles.tiler.numbered.index(:repl) + 1))
    @term.type('?')
    expect(@term.wait_for('keys (Esc closes')).to eq(true)
    expect(@term.text).not_to include('capture into the armed tracks')
    @term.write("\x1d") # Ctrl-] closes it, in NAV
    expect(wait_until { !@tiles.key_help? }).to eq(true)
    expect(@tiles.router.mode).to eq(:nav)
    expect(@tiles.mode_problems).to eq([])
    expect(MB::Sound::UI::Tiles.key_table(:nav).join("\n")).to include("Panes:\n  1-9")
  end

  it 'measures the frames it writes (fps), apart from the target, and shows them with NAV f (ux-1 item 12)' do
    # (240 columns: the status row is right-aligned and cut at its left,
    # and under load the readout grows to about 170 characters, "28/30 Hz
    # (transport 12/s) · 27 written · paint 12.1 write 0.7 wait 18.2+1.2 ms
    # · late p99 12.6 / stall 89 ms · 1 missed · 44 kB/s · rates level 2
    # (painter 0.50 of a frame, render 0.31)", so at 100 columns the counts
    # this checks were cut off in loaded merge gates, 2026-12-06)
    start(cols: 240, fps: 20, source: -> { ui_fake_snapshot(t: MB::U.clock_now, seq: (MB::U.clock_now * 100).to_i, scope_phase: MB::U.clock_now) })
    expect(@tiles.target_fps).to eq(20)
    sleep 2.1
    expect(@tiles.fps).to be_between(17, 21) # the painter's refreshes, as the status line counts them (ui-api-1)
    expect(@tiles.written_fps).to be_between(5, 21) # what was written, at most the target
    @tiles.target_fps = 30
    expect { @tiles.target_fps = 0 }.to raise_error(ArgumentError, /1 to 240/)
    @term.write("\x1d")
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.type('f')
    # Refreshes against the target, frames written, and where a frame's time goes (ux-1 r3 item 23)
    # (a slow live pane's rate comes after the Hz under load: "(transport 12/s)")
    readout = %r{\d+/30 Hz(?: \([^)]*\))? · \d+ written · paint \d+\.\d write \d+\.\d wait \d+\.\d\+\d+\.\d ms}
    expect(@term.wait_for(readout)).to eq(true), @term.lines.last
    expect(@tiles.frame_rate[:text]).to match(/\A#{readout}/) # (the readout alone, whatever the row's width)
    expect(@tiles.stats[:pacing]).to include(:refreshes, :written, :paint_ms, :write_ms, :oversleep_ms, :skipped)
    stats = @tiles.stats
    expect(stats[:pane_cpu_ms].keys).to include(:meters, :scope)
    expect(stats[:target_fps]).to eq(30)
  end

  it 'tips ui :wall on a big terminal, and not on a small one (ux-1 round 2)' do
    start(rows: 60, cols: 200)
    expect(@term.wait_for('ui :wall shows the performance panes')).to eq(true), @term.lines.last
    @tiles.stop
    @term.close
    start(rows: 30, cols: 100)
    @term.settle
    expect(@term.text).not_to include('ui :wall')
  end

  it 'evaluates palette lines in the console binding and shows the result' do
    start
    nav(':')
    @term.type("[6, 7].reduce(:*)\r")
    expect(@term.wait_for('=> 42')).to eq(true)
    expect(@term.wait_for(' NAV ')).to eq(true)
    @term.type(":nosuch_thing_xyz\r")
    expect(@term.wait_for('NameError')).to eq(true)
  end

  it 'enters NAV with a lone Esc only when nav_esc is set, sending Esc and a quick key to the REPL' do
    start(nav_esc: 0.2)
    @term.write("\e")
    expect(@term.wait_for(' NAV ', timeout: 2)).to eq(true)
    @term.type('i')
    expect(@term.wait_for(' REPL ')).to eq(true)
    @term.type('abc')
    @term.write("\eb") # Alt-b (one read): back a word in Reline
    @term.type("x\r")
    expect(@term.wait_for(/xabc/)).to eq(true)
    expect(@tiles.router.mode).to eq(:repl)
  end

  it 'maps MIDI notes and controllers to the same actions' do
    start
    @tiles.on(36, :zoom).on_cc(21, [:tab, 1])
    @tiles.router.midi(:note, 36, 0.8)
    expect(@tiles.tiler.layout.zoom).to eq(:repl)
    calls = []
    @tiles.on(37) { calls << :hit; :ok }
    @tiles.router.midi(:note, 37, 1.0)
    @tiles.router.midi(:note, 37, 0.0) # note-off: nothing
    expect(calls).to eq([:hit])
  end

  it "reads ui.on bindings from the Session's MIDI log" do
    ev = MB::Sound::MIDI::Event
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    events = [ev.parse([0x90, 36, 100], time: 0.01r), ev.parse([0x80, 36, 0], time: 0.05r), ev.parse([0xb0, 21, 127], time: 0.06r)]
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    start(session: session)
    @tiles.on(36, :zoom).on_cc(21, [:split, :rows])
    sleep 0.1 # the painter has seen the (empty) log
    10.times { session.process_buffer(800) }
    deadline = MB::U.clock_now + 3
    sleep 0.02 until @tiles.tiler.layout.panes.include?(:empty1) || MB::U.clock_now > deadline
    expect(@tiles.tiler.layout.panes).to include(:empty1)
    expect(@tiles.tiler.layout.zoom).to be_nil # the split ended the zoom the pad started
    expect(@tiles.tiler.undo?).to eq(true)
  ensure
    session&.close
  end
  # omnibus15 (maintainer 2026-10-28: "help in the UI should change focus
  # to the pager where help is displayed", "escape from pager should maybe
  # go back to repl", the pager titled HELP; from his take: "show-doc
  # should go in page if it can", "the pry cat command ... could go into
  # the pager pane")
  describe 'help pages and Pry output in the page pane' do
    before do
      require 'mb/sound/help'
      MB::Sound::UI::PryPages.install
    end
    after { MB::Sound::UI.instance_variable_set(:@tiles, nil) }

    def state = [@tiles.tiler.focus, @tiles.router.mode]
    def page_pane = @tiles.instance_variable_get(:@panes)[:page]

    it 'focuses the page, Esc and q going back to what opened it, titled HELP · page' do
      start(:studio, rows: 40, cols: 120)
      MB::Sound::UI.instance_variable_set(:@tiles, @tiles) # (UI.screen, as `ui :studio` sets it)

      @term.type("MB::Sound::Help.show(MB::Sound::Help.page_for(:knobs))\r")
      expect(wait_settled(@tiles) { state == %i[page pane] }).to eq(true), state.inspect
      expect(@term.wait_for('HELP · KNOBS')).to eq(true), @term.text
      # (in its colors, though the console's output isn't a terminal;
      # help-page-color-1)
      expect(page_pane.styled.runs(0)&.first&.last&.color).to eq(:title)
      expect(page_pane.full_text).not_to include("\e")
      @term.type('/turn')
      @term.write("\r")
      expect(wait_until { page_pane.offset > 0 }).to eq(true) # (searched down the page)
      expect(@term.wait_for(/turn  match 1 of \d+/)).to eq(true), @term.text
      @term.write("\e")
      expect(wait_settled(@tiles) { state == %i[repl repl] }).to eq(true), state.inspect
      expect(@tiles.tiler.layout.panes).to include(:page) # (Esc keeps it; q closes it)
      @term.type("6 * 7\r")
      expect(@term.wait_for('=> 42')).to eq(true) # (typing goes to the prompt again)

      # A page opened from a pane goes back to that pane
      @tiles.enter(:tracks)
      @tiles.page("one\ntwo", title: 'notes')
      expect(@tiles.page_opener).to eq(:tracks)
      expect(@term.wait_for(' NOTES ')).to eq(true), @term.text # (ui.page keeps a caller's title)
      @term.write('q')
      expect(wait_settled(@tiles) { @tiles.tiler.focus == :tracks && !@tiles.tiler.layout.panes.include?(:page) }).to eq(true), state.inspect
    end

    # ui-friction-7, the maintainer: "I'd also like empty `/` to go to the
    # next match, and empty `?` to go to the previous match or search
    # upward"; the screen's keys stay a NAV key away
    it 'searches up with ? in the page, / or ? and Enter alone stepping, and shows the keys from Ctrl-] ? or Ctrl-W ?' do
      start(:studio, rows: 40, cols: 120)
      MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
      @tiles.page((1..12).map { |i| i.even? ? "row #{i} needle" : "row #{i}" }.join("\n"), title: 'notes')
      expect(wait_settled(@tiles) { state == %i[page pane] }).to eq(true), state.inspect
      @term.type('?')
      expect(@term.wait_for(/^\?/)).to eq(true), @term.text # (a prompt, not the key overlay)
      expect(@tiles.key_help?).to eq(false)
      @term.type("needle\r")
      expect(wait_until { page_pane.match == 5 }).to eq(true), page_pane.match.inspect # (the last of six: upward)
      expect(@term.wait_for('?needle  match 6 of 6')).to eq(true), @term.text
      @term.type("?\r")
      expect(wait_until { page_pane.match == 4 }).to eq(true), page_pane.match.inspect
      @term.type("/\r")
      @term.type("/\r")
      expect(wait_until { page_pane.match == 0 }).to eq(true), page_pane.match.inspect # (wrapping)
      @term.type('Z')
      expect(@term.wait_for('Ctrl-] then ? lists')).to eq(true), @term.text
      @term.write("\x1d")
      expect(wait_mode(@tiles, :nav)).to eq(true)
      @term.type('?')
      expect(wait_until { @tiles.key_help? }).to eq(true)
      expect(@term.wait_for("the screen's keys (? here searches up")).to eq(true), @term.text # (the page's keys listed first)
      @term.write("\e")
      expect(wait_until { !@tiles.key_help? }).to eq(true)
      @term.write("\x1d")
      expect(wait_settled(@tiles) { state == %i[page pane] }).to eq(true), state.inspect
      @term.write("\x17?")
      expect(wait_until { @tiles.key_help? }).to eq(true)
      @term.write("\e")
      expect(wait_settled(@tiles) { state == %i[page pane] }).to eq(true), state.inspect # (back in the page)
    end

    # (ux-friction-3: from the drums topic's "Commands" rows he retyped
    # `help :tr808`)
    it 'picks a listed page with Up/Down, reads it with Enter, and comes back with Backspace' do
      start(:studio, rows: 50, cols: 120)
      MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
      @term.type("MB::Sound::Help.show(MB::Sound::Help.page_for(:drums))\r")
      expect(wait_settled(@tiles) { state == %i[page pane] }).to eq(true), state.inspect
      expect(@term.wait_for('Up Down pick a page, Enter reads it')).to eq(true), @term.text
      expect(page_pane.links.map(&:last)).to include(':tr808')
      expect(page_pane.pick).to be_nil # (nothing picked until Up/Down)
      @term.write("\e[B")
      expect(wait_until { page_pane.pick == 0 }).to eq(true), page_pane.pick.inspect
      @term.write("\e[B")
      expect(wait_until { page_pane.pick == 1 }).to eq(true)
      @term.write("\e[A")
      expect(wait_until { page_pane.pick == 0 }).to eq(true)
      @term.write("\r")
      expect(wait_until { page_pane.full_text.start_with?('tr808(source') }).to eq(true), page_pane.full_text[0, 200]
      expect(@term.wait_for('HELP · TR808')).to eq(true), @term.text
      expect(@term.wait_for('Backspace back')).to eq(true), @term.text
      @term.write("\x7f")
      expect(wait_until { page_pane.full_text.start_with?('Drums') }).to eq(true), page_pane.full_text[0, 80]
      expect(page_pane.pick).to eq(0) # (where it was)
      expect(page_pane.history).to be_empty
      @term.write('q')
      expect(wait_settled(@tiles) { state == %i[repl repl] }).to eq(true), state.inspect
    end

    # sd-ux-fixes-1 (the review's #5): a result taller than the REPL pane
    # opened the console Pry's pager (its own config, copied at start), and
    # the next typed lines went into it
    it 'prints results taller than the REPL pane without a pager while the tiles host it' do
      prompt = Pry::Prompt.new('ui-spec', 'ui spec', [proc { 't> ' }, proc { 't* ' }])
      start(:studio, rows: 30, cols: 100, pry: { prompt: prompt, color: false, correct_indent: false, pager: true })
      MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
      expect(MB::Sound::UI::PryPages.tiles_own_repl?).to eq(true)
      @term.type("(1..80).map { |i| \"pager_row_\#{i}\" * 4 }\r")
      expect(@term.wait_for(/pager_row_80/)).to eq(true), @term.text
      @term.type("6 * 7\r")
      expect(@term.wait_for('=> 42')).to eq(true), @term.text
      MB::Sound::UI.instance_variable_set(:@tiles, nil)
      expect(MB::Sound::UI::PryPages.tiles_own_repl?).to eq(false)
    end

    it "shows Pry's show-source and long output in the page pane, and short output in the REPL" do
      start(:studio, rows: 40, cols: 120)
      MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
      @term.type("show-source MB::Sound::Decibels#to_f\r")
      expect(wait_settled(@tiles) { state == %i[page pane] }).to eq(true), state.inspect
      expect(@term.wait_for('SHOW-SOURCE MB::SOUND::DECIBELS#TO_F')).to eq(true), @term.text
      expect(page_pane.full_text).to include('def to_f')
      @term.write('q')
      expect(wait_settled(@tiles) { state == %i[repl repl] }).to eq(true), state.inspect

      @term.type("omnibus15_x = 1\r")
      @term.type("ls -l\r") # (short: one local)
      expect(@term.wait_for(/omnibus15_x/)).to eq(true)
      expect(wait_settled(@tiles) { true }).to eq(true)
      expect(@tiles.tiler.layout.panes).not_to include(:page)

      # Tiles down: Pry pages as before
      MB::Sound::UI.instance_variable_set(:@tiles, nil)
      @term.type("show-source MB::Sound::Decibels#to_f\r")
      expect(@term.wait_for(/def to_f/)).to eq(true)
      expect(@tiles.tiler.layout.panes).not_to include(:page)
    end
  end
end
