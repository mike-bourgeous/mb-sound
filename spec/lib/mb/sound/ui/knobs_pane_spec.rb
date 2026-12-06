require_relative '../../../../support/ui_helpers'

# The knobs pane's own mode (knobs-pane-keys-1, the maintainer: "I expect
# the knobs pane to let me turn the knobs with the keyboard"): the racks
# pane's knob keys through the same UI::KnobTurns.  Keys return lines
# (PaneKeys::Turn, Preview, Commit, Ask) the screen runs; outside the mode
# the pane draws exactly as before.
RSpec.describe('the knobs pane', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:pk) { ui::PaneKeys }
  let(:pane) { ui.panes.fetch(:knobs) }
  let(:snap) { ui_fake_snapshot(rack_knobs: true) } # (cut, drive, bass/dub/space, bass/dub/tone)

  def grid_of(snap, state, w: 40, h: 6)
    state[:title_in_rule] = true
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), snap, state)
    grid
  end

  def draw(snap, state, w: 40, h: 6) = grid_of(snap, state, w: w, h: h).to_text(:none).lines.map(&:rstrip)

  def key(state, action, *args) = pane.key_action(action, state, *args)

  # The pane's body as drawn before ux-friction-6 (master-ai 72e3601fe),
  # each meter as wide as its value's text left room for: the allocation
  # oracle.
  def old_body(c, s)
    name_w = [[s.knobs.map { |k| k.name.to_s.length }.max, 4].max, 8].min
    s.knobs.first(c.h).each_with_index do |k, y|
      spec = k.spec
      value = "#{ui::Panes.fmt(k.value)}#{spec.unit ? " #{spec.unit}" : ''}"
      x = c.line(y, [c.pad(k.name, name_w), :name], ' ')
      mw = [c.w - x - value.length - 1, 3].max
      x = c.meter(spec.position(k.value).to_f, width: mw, x: x, y: y, role: :key)
      c.text(x + 1, y, value, :text)
    end
  end

  around do |ex|
    @now = 100.0
    ui::Panes::Knobs.clock = -> { @now }
    ex.run
  ensure
    ui::Panes::Knobs.clock = nil
  end

  # ux-friction-6, the maintainer: "The numeric formatter for the energy
  # knob keeps changing its display width, which makes the knob bar bounce
  # back and forth whenever there's an omitted trailing zero.  Should use
  # constant width for bar"; ui-friction-7, his pick "Both": digits at the
  # knob range's precision, trailing zeros kept, and a full-width bar with
  # the number drawn over it in another color where they overlap.
  it 'draws every bar to the pane\'s edge with the value over its end at the knob\'s precision, while values turn' do
    rows = [0.3, 0.32, 0.5, 0.01, 0.0123, 0.00123, 1.0].map { |v|
      knobs = snap.knobs.map { |k| k.name == :drive ? k.with(value: v) : k }.freeze
      draw(snap.with(knobs: knobs), {})
    }
    rows.each do |lines|
      expect(lines[0]).to eq('cut      ██████████████████████▌ 2400 Hz')
      expect(lines[3]).to eq('bass/du… █████████████▏          1800 Hz')
      expect(lines.first(4).map(&:length).uniq).to eq([40]) # (every row to the edge)
    end
    expect(rows.map { |l| l[1][-4..] }).to eq(%w[0.30 0.32 0.50 0.01 0.01 0.00 1.00])
    expect(rows.map { |l| l[1].rindex(/[▏▎▍▌▋▊▉█]/) }).to eq([18, 18, 24, 9, 9, nil, 35]) # (one 31-cell bar from column 9, its last 4 under the number)
  end

  it 'colors the number reversed in the bar\'s color where the bar is filled, and plain where it is not, in every theme' do
    full = snap.knobs.map { |k| k.name == :drive ? k.with(value: 0.97) : k }.freeze
    %i[default paper phosphor mono].each do |theme|
      MB::Term::Themes.use(theme)
      g = grid_of(snap.with(knobs: full), {})
      key = MB::Term::Cells.pack(MB::Term::Themes.rgb(:key))
      text = MB::Term::Cells.pack(MB::Term::Themes.rgb(:text))
      cell = ->(x) { i = 40 + x; [g.char(x, 1), g.instance_variable_get(:@fg)[i], g.instance_variable_get(:@attr)[i] & MB::Term::Cells::REVERSE] }
      rev = MB::Term::Cells::REVERSE
      expect((36..39).map(&cell)).to eq([['0', key, rev], ['.', key, rev], ['9', key, rev], ['7', text, 0]]), theme.to_s # (the bar ends under the 9)
    end
  ensure
    MB::Term::Themes.use(:default)
  end

  it 'shows knob values at a fixed precision from the range: decimals for a linear knob, 3 figures on an exp curve, none when stepped' do
    pn = ui::Panes
    unit = ui_knob_spec(:e, 0.5, 0.0..1.0)
    expect([0.5, 0.53, 1.0, 0.0, -0.0001].map { |v| pn.knob_text(unit, v) }).to eq(%w[0.50 0.53 1.00 0.00 0.00])
    expect(pn.knob_text(ui_knob_spec(:p, 0.0, -1.0..1.0), -0.5)).to eq('-0.50')
    expect(pn.knob_text(ui_knob_spec(:g, 0.0, -12.0..12.0), 3.0)).to eq('3.0')
    expect(pn.knob_text(ui_knob_spec(:w, 10.0, 0.0..1000.0), 512.4)).to eq('512')
    expect(pn.knob_text(ui_knob_spec(:t, 0.1, 0.0..0.1), 0.05)).to eq('0.050')
    cut = ui_knob_spec(:c, 800.0, 20.0..20_000.0, curve: :exp, unit: 'Hz')
    expect([20.0, 99.96, 150.0, 2400.0, 9.996, 0.5].map { |v| pn.knob_text(cut, v) }).to eq(['20.0 Hz', '100 Hz', '150 Hz', '2400 Hz', '10.0 Hz', '0.500 Hz'])
    expect(pn.knob_text(ui_knob_spec(:n, 2, 0..8), 3)).to eq('3') # (stepped: an Integer range)
    expect([pn.knob_number(nil, 2), pn.knob_number(-Float::INFINITY, 2)]).to eq(['-', '-inf'])
  end

  it 'draws the same cells and colors outside its mode as after leaving it, with no more allocations than before' do
    # (after keys in the mode and leaving it: the same again)
    st = { mode: true }
    draw(snap, st)
    key(st, :pick, 2)
    st[:mode] = false
    expect(grid_of(snap, st).to_text(:ansi256)).to eq(grid_of(snap, {}).to_text(:ansi256))

    c = ui::Canvas.new(MB::Term::Cells.new(40, 6), 0, 0, 40, 6)
    st = {}
    count = ->(&b) { 3.times(&b); GC.disable; a = GC.stat(:total_allocated_objects); 20.times(&b); n = GC.stat(:total_allocated_objects) - a; GC.enable; n }
    ours = count.() { pane.draw_body(c, snap, st) }
    theirs = count.() { old_body(c, snap) }
    expect(ours).to be < theirs + 20 # (less than one object a draw more: the state's slots, once)
  end

  it 'picks a knob with a reversed cursor only in its mode, scrolling to it' do
    st = { mode: true }
    lines = draw(snap, st, h: 2)
    expect(lines[0]).to start_with('cut ')
    cells = grid_of(snap, st, h: 2)
    expect(cells.to_text(:ansi256)).to match(/\e\[7[;m]/) # (the cursor)
    expect(grid_of(snap, {}, h: 2).to_text(:ansi256)).not_to match(/\e\[7[;m]/)
    expect(key(st, :pick, 1)).to include('drive')
    expect(key(st, :pick, 1)).to include('bass/dub/space')
    lines = draw(snap, st, h: 2)
    expect(lines[0]).to start_with('drive ') # (scrolled: the picked one on the last row)
    expect(lines[1]).to start_with('bass/du')
    key(st, :pick, 9) # (clamped)
    expect(st[:pick]).to eq(3)
    expect(draw(snap, st, h: 2)[1]).to include('1800 Hz')
    key(st, :pick, -3)
    expect(draw(snap, st, h: 2)[0]).to start_with('cut ')
    expect(key({ snap: snap.with(knobs: [].freeze) }, :pick, 1)).to eq('no knobs')
  end

  it 'turns by position steps (Shift: fine), live while held with one line when the keys stop, and carries the value 0.6 s' do
    st = { mode: true }
    draw(snap, st)
    key(st, :pick, 1) # drive: 0.3 in 0..1
    expect(key(st, :turn, ui::KnobTurns::STEP)).to eq([pk::Preview[:drive, 0.32]])
    expect(pane.key_wait(st)).to be_within(1e-9).of(ui::TurnGesture::GAP)
    expect(draw(snap, st)[1]).to end_with('0.32') # (the gesture's target, before the snapshot has it)
    @now += ui::TurnGesture::GAP
    expect(pane.key_tick(st)).to eq(pk::Commit[:drive, 'drive 0.32'])
    pane.lines_ran(st)
    # (the snapshot still says 0.3: the next key steps on from 0.32)
    expect(draw(snap, st)[1]).to end_with('0.32')
    @now += 0.1
    expect(key(st, :turn, -ui::KnobTurns::FINE)).to eq([pk::Preview[:drive, 0.318]])
    @now += ui::TurnGesture::GAP
    pane.key_tick(st)
    pane.lines_ran(st)
    @now += ui::KnobTurns::PENDING + 0.01
    expect(draw(snap, st)[1]).to end_with('0.30') # (past PENDING: the snapshot's again)

    # A held key: repeats 33 ms apart after a 0.4 s delay, every one a step on, one commit
    previews = [key(st, :turn, ui::KnobTurns::STEP)]
    @now += 0.4
    10.times { previews << key(st, :turn, ui::KnobTurns::STEP); @now += 0.033 }
    expect(previews.map { |p| p[0].value }).to eq((1..11).map { |i| (0.3 + 0.02 * i).round(2) })
    @now += ui::TurnGesture::GAP
    expect(pane.key_tick(st)).to be_a(pk::Commit)
  end

  it "sets the knob's default with 0 and a typed value with Enter, each one turn line" do
    st = { mode: true }
    draw(snap, st)
    expect(key(st, :reset)).to eq([pk::Turn['turn :cut, 800', 'cut 800']])
    expect(draw(snap, st)[0]).to end_with('800 Hz') # (carried until the snapshot has it)
    ask = key(st, :ask)
    expect(ask).to eq([pk::Ask['turn :cut, ', 800, :typed, select: true]])
    expect(key(st, :typed, '3000.hz')).to eq(pk::Turn['turn :cut, 3000.hz', 'cut 3000.hz'])
    expect(key(st, :typed, '3000.hzz')).to match(/numbers have no \.hzz/)
    expect(key({ snap: snap.with(knobs: [].freeze) }, :turn, 0.02)).to include('no knobs to turn')
  end

  it 'turns a build knob one turn line a press, never a held sweep, as the inspector does' do
    st = { mode: true }
    s = snap.with(slow: snap.slow.with(build_knobs: [:drive].freeze))
    draw(s, st)
    key(st, :pick, 1)
    expect(key(st, :turn, ui::KnobTurns::STEP)).to eq(pk::Turn['turn :drive, 0.32', 'drive 0.32'])
    expect(key(st, :turn, ui::KnobTurns::STEP)).to eq(pk::Turn['turn :drive, 0.34', 'drive 0.34']) # (on from the carried value)
    expect(pane.key_wait(st)).to be_nil
  end

  it "shows the latest turn line on its last row only in its mode" do
    st = { mode: true, turn_line: 'turn :cut, 800' }
    expect(draw(snap, st).last).to eq('turn :cut, 800')
    st[:mode] = false
    expect(draw(snap, st).last).not_to include('turn :cut')
  end

  it 'declares the racks pane\'s knob keys (and Enter) in its mode keymap' do
    keys = ->(k) { k.mode_keymap.entries.map { |b| [b.chord, b.action, b.args] } }
    racks = keys.(ui::Panes::Racks)
    ours = keys.(ui::Panes::Knobs)
    expect(ours).to include(*racks)
    expect(ours.map { |c, _, _| c[0] }).to include(:enter, 'y')
    expect(ui::Panes::Knobs.keymap.help_groups.flatten.join(' ')).to include('Enter', 'pick and turn knobs')
    expect(ui::Panes::Knobs.jump).to eq('o') # (the maintainer's 2026-11-21 pick)
  end

  describe 'on a screen' do
    after do
      @tiles&.stop
      @term&.close
      @session&.close
      MB::Sound.rewind
    end

    it 'jumps into the pane with NAV o, and says o is no NAV key while the pane is not on screen, as r does for racks' do
      @tiles, @term = ui_tiles(:tiles, rows: 40, cols: 120)
      expect(@term.wait_for('t> ')).to eq(true)
      expect(@tiles.tiler.layout.panes).not_to include(:knobs, :racks)
      { 'o' => 'o: not a NAV key', 'r' => 'r: not a NAV key' }.each do |letter, said|
        @term.write("\x1d")
        expect(wait_mode(@tiles, :nav)).to eq(true)
        @term.type(letter)
        expect(@term.wait_for(said)).to eq(true), @term.text
        @term.write("\e")
      end
      @tiles.show(:knobs, at: :repl)
      expect(wait_until { @tiles.instance_variable_get(:@jumps)[:knobs] == 'o' }).to eq(true) # (bound, and beside its number in NAV)
      @term.write("\x1d")
      expect(wait_mode(@tiles, :nav)).to eq(true)
      expect(@term.wait_for(/\d o /)).to eq(true), @term.text
      @term.type('o')
      expect(wait_settled(@tiles) { @tiles.router.mode == :pane && @tiles.tiler.focus == :knobs }).to eq(true)
      expect(@term.wait_for(' KNOBS ')).to eq(true) # (the mode's badge)
      expect(@tiles.mode_problems).to eq([])
    end

    it 'goes into the pane from NAV, turns a knob of a loaded demo with the arrows, and journals the turn' do
      ui::Panes::Knobs.clock = nil # (the real clock: the screen ends the gesture)
      # (its own transport: the demo sets the tempo)
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      expect { MB::Sound::Session.with_context(session: @session) { MB::Sound.demo(:night_bus) } }.to output(/demo :night_bus/).to_stdout
      4.times { @session.process_buffer }
      @tiles, @term = ui_tiles(:session, rows: 40, cols: 120, session: @session)
      stop = false
      pump = Thread.new { until stop; @session.process_buffer; sleep 0.02; end }
      @tiles.show(:knobs, at: :repl) unless @tiles.tiler.layout.panes.include?(:knobs) # (beside the REPL when the layout left it out)
      expect(@term.wait_for('cut ')).to eq(true), @term.text
      @tiles.enter(:knobs)
      expect(wait_until { @tiles.router.mode == :pane }).to eq(true)
      @term.write("\e") # (Esc: NAV, the knobs pane focused)
      expect(wait_until { @tiles.router.mode == :nav && @tiles.tiler.focus == :knobs }).to eq(true)
      @term.write("\r") # (NAV Enter: the pane's mode)
      expect(wait_until { @tiles.router.mode == :pane && @tiles.tiler.focus == :knobs }).to eq(true)
      st = @tiles.instance_variable_get(:@states)[:knobs]
      expect(wait_until { st[:snap] && !st[:snap].knobs.empty? }).to be_truthy
      name = st[:snap].knobs[0].name
      before = @session.knobs[name].value
      before_turns = @session.journal.changes.count { |e| e.kind == :turn }
      @term.write("\e[C")
      expect(wait_until { @session.knobs[name].value > before }).to eq(true) # (live, as the key goes)
      # (the gesture's one line: the pane's turn line, on its last row, not
      # in the REPL pane: KnobTurns, inspector-headers-1)
      expect(wait_until { st[:turn_line].to_s.start_with?("turn #{name.inspect}, ") }).to eq(true), st[:turn_line].inspect
      rows_of = ->(pane) { r = @tiles.tiler.placed.find { |p| p.name == pane }.rect; @term.lines[r.y, r.h].map { |l| l[r.x, r.w].to_s } }
      expect(wait_until { rows_of.(:knobs).any? { |l| l.include?("turn #{name.inspect}") } }).to eq(true), rows_of.(:knobs).join("\n")
      expect(rows_of.(:repl).join("\n")).not_to include("turn #{name.inspect}, ")
      expect(wait_until { @session.journal.changes.count { |e| e.kind == :turn } == before_turns + 1 }).to eq(true)
      expect(@tiles.mode_problems).to eq([])
    ensure
      stop = true
      pump&.join
    end
  end
end
