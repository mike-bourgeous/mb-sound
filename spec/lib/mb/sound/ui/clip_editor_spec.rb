require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/golden'

# The clip editor (clip-editor-1): its piano roll and tracker views from
# a snapshot's EditorInfo, the keys' tweak lines (each one the edit the
# editor predicts, checked against a Session running the lines), the
# screen's ui.edit and the clip matrix's o, and golden captures of both
# views at 160x45 and 80x24.
RSpec.describe(MB::Sound::UI::Panes::ClipEditor, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:pane) { ui.panes.fetch(:editor) }
  let(:riff) do
    MB::Sound.seq(MB::Sound::C3, MB::Sound::E3.acc, MB::Sound::G3, MB::Sound::B3.n4, MB::Sound::C4.slide, MB::Sound::D4).n8.loop
             .edit(move: -1/128r, notes: 0).edit(move: 1/64r, notes: 2)
  end
  let(:kit) { MB::Sound.grid(16, bd: 'x...x...x...x...', sd: '....X.......X..x', hh: 'x.x.x.x.x.x.x.x.').loop }

  after { described_class.target = nil }

  # A snapshot at 1/8 into the loop with the editor on +clip+.
  def esnap(clip, track: :bass, name: 'riff_a', base: nil)
    base ||= MB::Sound::UI::Snapshot.fake(pos: 1/8r, bpm: 120, bar_length: 1r, playing: true)
    base.with(slow: base.slow.with(editor: ui::EditorInfo.new(track: track, clip: clip, name: name)))
  end

  def draw(state, snap, w: 100, h: 20)
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), snap, state)
    grid.to_text(:none).lines.map(&:rstrip)
  end

  def key(state, action, *args) = pane.key_action(action, state, *args)
  def codes(r) = Array(r).grep(ui::PaneKeys::Run).map(&:code)

  describe 'drawing' do
    it 'shows the piano roll: pitch rows, grid and beat lines, notes with half-cell ends, marks, and the play head' do
      st = { title_in_rule: true, mode: true }
      lines = draw(st, esnap(riff))
      expect(lines[0]).to include('bass', 'riff_a', 'grid 1/16', 'snap', 'roll x6')
      expect(lines.find { |l| l.start_with?('G3') }).to include('▐████') # (G3 is a 64th late: it starts on a half cell)
      expect(lines.find { |l| l.start_with?('E3') }).to include('!█') # (accented)
      expect(lines.find { |l| l.start_with?('C4') }).to include('~█') # (slid)
      expect(lines.find { |l| l.start_with?('C3') }).to start_with('C3   ███') # (early: from the start)
      expect(lines[2..-2].reject { |l| l.start_with?('E3') }.map { |l| l[5 + 12] }.uniq).to eq(['┃']) # (the play head at 1/8, where no note is)
      expect(lines.last).to include('6 notes')
    end

    it 'shows the tracker: rows of steps, a column per voice, velocities, marks, and off-grid offsets' do
      st = { title_in_rule: true, mode: true, view: :tracker }
      lines = draw(st, esnap(riff))
      expect(lines[0]).to include('tracker')
      expect(lines[1]).to match(/voice 1\s+voice 2/)
      expect(lines[2]).to start_with('   0 C-3 75 <1') # (an eighth of a step early)
      expect(lines[4]).to start_with('▶  2 E-3 99!') # (the play head's row; the accent)
      expect(lines[6]).to start_with('   4 G-3 75 >2')
      expect(lines[3]).to include(' │') # (C3 held)
      expect(lines[12]).to include('C-4 75~')
      expect(lines.last).to include('1.1', 'C3', 'early 1/128r', 'note 0')
    end

    it 'shows a kit with a row per drum (roll) or a column per drum (tracker)' do
      st = { title_in_rule: true, mode: true }
      lines = draw(st, esnap(kit, track: :drums))
      expect(lines[2]).to start_with('bd  ██████')
      expect(lines[3]).to include('!█████')
      st[:view] = :tracker
      lines = draw(st, esnap(kit, track: :drums))
      expect(lines[1]).to match(/bd\s+sd\s+hh/)
      expect(lines[6]).to start_with('   4 x 75    X 99!   x 75')
    end

    it 'says why when there is nothing to edit, and that a generator gets baked' do
      st = { title_in_rule: true }
      info = ui::EditorInfo.new(track: :pad, error: ':pad plays a graph, not clips')
      base = MB::Sound::UI::Snapshot.fake
      expect(draw(st, base.with(slow: base.slow.with(editor: info)))[0]).to eq(':pad plays a graph, not clips')
      MB::Sound.seed(3)
      gen = MB::Sound.motifs(MB::Sound.scale(:minor, :a), 4)
      expect(draw({ title_in_rule: true }, esnap(gen))[0]).to include('generated: the first edit bakes it')
    end
  end

  describe 'keys' do
    let(:st) { { title_in_rule: true, mode: true } }

    before { draw(st, esnap(riff)) }

    it 'moves the cursor, auditions the note it lands on, and switches views' do
      st[:pitch] = 48
      r = key(st, :arrow, :right) # (C3 held at 1/16: no new note under it? C3 covers it)
      expect(st[:t]).to eq(1/16r)
      expect(key(st, :arrow, :left)).to be_nil # (the same note: heard once)
      st[:pitch] = 52
      r = key(st, :arrow, :right)
      r = key(st, :arrow, :right)
      expect(r).to eq(ui::PaneKeys::Audition[52, 127, 0.25]) # (E3: an eighth at 120 BPM)
      expect(key(st, :view)).to eq('tracker view')
      key(st, :arrow, :down)
      expect(st[:t]).to eq(3/16r)
      expect(key(st, :home, :last)).to be_nil
      expect(st[:t]).to eq(13/16r)
    end

    it 'runs a tweak line for each edit, on the note under the cursor or the selection' do
      st[:pitch] = 52
      st[:t] = 1/8r
      expect(codes(key(st, :shift_arrow, :right))).to eq(['tweak :bass, move: 1/16r, notes: 1, on: :now'])
      expect(st[:t]).to eq(3/16r) # (the cursor goes with the note)
      expect(codes(key(st, :nudge, -1))).to eq(['tweak :bass, move: -1/128r, notes: 1, on: :now'])
      expect(codes(key(st, :transpose, 12))).to eq(['tweak :bass, transpose: 12, notes: 1, on: :now'])
      st[:pitch] = 64
      expect(codes(key(st, :lengthen, 1))).to eq(['tweak :bass, lengthen: 1/16r, notes: 1, on: :now'])
      expect(codes(key(st, :velocity, 5))).to eq(['tweak :bass, velocity: 0.5, notes: 1, on: :now'])
      expect(codes(key(st, :mark, :accent))).to eq(['tweak :bass, accent: false, notes: 1, on: :now'])
      expect(codes(key(st, :mark, :slide))).to eq(['tweak :bass, slide: true, notes: 1, on: :now'])
      expect(codes(key(st, :quantize))).to eq(['tweak :bass, quantize: 1/16r, notes: 1, on: :now'])
      expect(codes(key(st, :duplicate))).to eq(['tweak :bass, duplicate: 3/16r, notes: 1, on: :now']) # (3/16 long now: copied right after)
      expect(codes(key(st, :delete))).to eq(['tweak :bass, :delete, notes: 1, on: :now'])
      st[:t] = 0r
      st[:pitch] = 60
      r = key(st, :toggle)
      expect(codes(r)).to eq(['tweak :bass, add: [0r, 1/16r, C4], on: :now'])
      expect(r.last).to be_a(ui::PaneKeys::Audition)
      expect(codes(key(st, :step, 1))).to eq(['tweak :bass, shift: 1/16r, from: 0r, on: :now'])
      expect(codes(key(st, :step, -1))).to eq(['tweak :bass, shift: -1/16r, from: 0r, on: :now'])
      expect(codes(key(st, :undo))).to eq(['undo on: :now'])
    end

    it 'enters notes from the lower row: a new note, or the cursor note moved to it' do
      st[:view] = :tracker
      st[:lane] = 1
      st[:t] = 1/16r
      st[:octave] = 3
      r = key(st, :note, 4)
      expect(codes(r)).to eq(['tweak :bass, add: [1/16r, 1/16r, E3], on: :now'])
      st[:lane] = 0
      st[:t] = 0r
      expect(codes(key(st, :note, 2))).to eq(['tweak :bass, transpose: 2, notes: 0, on: :now']) # (C3 -> D3)
      expect(key(st, :octave, 1)).to eq('note entry from C4')
    end

    it 'selects notes with Space, edits them together, and clears with Esc' do
      st[:pitch] = 48
      st[:t] = 0r
      expect(key(st, :select)).to eq('1 selected (Esc clears)')
      st[:pitch] = 55
      st[:t] = 1/4r
      expect(key(st, :select)).to eq('2 selected (Esc clears)')
      expect(codes(key(st, :velocity, 9))).to eq(['tweak :bass, velocity: 0.9, notes: [0, 2], on: :now'])
      expect(pane.key_escape(st)).to eq('selection cleared')
      expect(pane.key_escape(st)).to be_nil
    end

    it 'changes the grid, triplets, snap, and zoom, and moves by them' do
      expect(key(st, :grid)).to eq('grid 1/32')
      expect(key(st, :triplet)).to eq('grid 1/32t')
      expect(key(st, :grid)).to eq('grid 1/64t')
      expect(key(st, :grid)).to eq('grid 1/4t')
      key(st, :triplet)
      key(st, :grid) # 1/8
      key(st, :grid) # 1/16
      expect(key(st, :snap)).to eq('no snap: moves by 1/128r (1/8 step)')
      st[:t] = 0r
      key(st, :arrow, :right)
      expect(st[:t]).to eq(1/128r)
      expect(key(st, :zoom, 1)).to eq('zoom 7 cells a step')
      expect(draw(st, esnap(riff))[0]).to include('free', 'roll x7')
    end

    it 'edits a kit by row: hits added on the cursor row, lines naming the row' do
      ks = { title_in_rule: true, mode: true }
      draw(ks, esnap(kit, track: :drums))
      ks[:lane] = 1
      ks[:t] = 1/16r
      expect(codes(key(ks, :toggle))).to eq(['tweak :drums, add: [1/16r, 1/16r, 38], row: :sd, on: :now'])
      ks[:t] = 1/4r
      expect(codes(key(ks, :delete))).to eq(['tweak :drums, :delete, notes: 1, row: :sd, on: :now']) # (the new hit is note 0 now)
      expect(key(ks, :note, 0)).to include('plays a kit')
      expect(codes(key(ks, :step, 1))).to eq(['tweak :drums, shift: 1/16r, from: 1/4r, row: :bd, on: :now', 'tweak :drums, shift: 1/16r, from: 1/4r, row: :sd, on: :now', 'tweak :drums, shift: 1/16r, from: 1/4r, row: :hh, on: :now'])
    end
  end

  # The lines the keys make, run in a Session: each edit lands as the
  # editor predicted it (the prediction stands in until the poll catches
  # up, and the next key picks notes from it).
  it 'predicts what its lines make: the keys run in a Session give the clip it shows' do
    s = MB::Sound::Session.new(realtime: false, channels: 1)
    arr = s.arrangement
    MB::Sound::Session.with_context(session: s) do
      arr.track(:bass) { |c| c.tone.saw.at(0.1) * c.amp_env }
      arr.play(:bass, riff.named(:riff_a))
    end
    st = { title_in_rule: true, mode: true }
    snap = -> { esnap(arr.tracks[:bass].clip) }
    draw(st, snap.())
    st[:pitch] = 52
    st[:t] = 1/8r
    b = MB::Sound::Take.console_binding
    steps = [[:shift_arrow, :right], [:nudge, 1], [:transpose, 1], [:toggle], [:mark, :accent], [:lengthen, -1], [:velocity, 3], [:duplicate], [:step, 1], [:quantize], [:delete]]
    steps.each do |action, *args|
      r = key(st, action, *args)
      codes(r).each { |code| MB::Sound::Session.with_context(session: s) { b.eval(code) } }
      expect(st[:model].clip.events).to eq(arr.tracks[:bass].clip.events), "after #{action} #{args.inspect}"
      draw(st, snap.()) # (the snapshot has it now: the prediction goes)
    end
    expect(arr.tracks[:bass].clip.to_ruby).to start_with('events(')
  ensure
    s&.close
  end

  it 'says so when ui.edit has no terminal to show it on' do
    expect { expect(MB::Sound::UI.facade.edit(:bass)).to be_nil }.to output(/ui.edit: no terminal to show the clip editor on/).to_stdout
    expect(MB::Sound::UI.facade.mode).to eq(:off)
  end

  describe 'on a screen' do
    after do
      @tiles&.stop
      @term&.close
    end

    def screen(layout, rows, cols, snap)
      @tiles&.stop
      @term&.close
      @term = UIHelpers::FakeTerminal.new(rows, cols)
      @tiles = ui::Tiles.new(layout: ui.tiles_layout_named(layout), input: @term.slave, output: @term.slave, repl: :none,
                             probe: false, size: [rows, cols], clock: -> { 0.0 }, source: -> { snap },
                             keyboard: ui::Keyboard.new(out: UIHelpers::NullKeyboardOut.new))
      @tiles.start(thread: false)
      @tiles.refresh(0.0)
      @tiles
    end

    it 'opens with ui.edit on a layout without it (for a while; q takes it away) and from the clip matrix with o' do
      t = screen(:session, 45, 160, esnap(riff, base: ui_fake_snapshot(rack_knobs: true)))
      expect(t.tiler.layout.panes).not_to include(:editor)
      expect(t.edit(:bass, view: :tracker)).to eq('ui.edit: editing :bass (tracker; Tab switches, ? lists keys)')
      expect(described_class.target).to eq(:bass)
      expect(t.tiler.layout.panes).to include(:editor, :clips)
      expect(t.tiler.focus).to eq(:editor)
      expect(t.router.mode).to eq(:pane)
      t.refresh(1.0)
      expect(t.to_text).to include('CLIP EDITOR', 'voice 1')
      t.send(:pane_result, :editor, :close)
      expect(t.tiler.layout.panes).not_to include(:editor)
      expect { t.edit('bass') }.to raise_error(ArgumentError, /names a track/)
      expect { t.edit(:bass, view: :rol) }.to raise_error(ArgumentError, /did you mean :roll/)

      clips = ui.panes.fetch(:clips)
      st = t.instance_variable_get(:@states)[:clips]
      st[:mode] = true
      st[:cursor] = [1, 2] # (bass, break: the slot queued next)
      r = clips.key_action(:open_editor, st)
      expect(r).to eq(ui::PaneKeys::Focus[:editor, :open, :bass, rows: 20, note: nil])
      t.send(:pane_result, :clips, r)
      expect(t.tiler.focus).to eq(:editor)
    end

    # Keys typed into the editor on a screen with a console: each runs its
    # tweak line through UI.run_line (journaled, in the console), and the
    # track's clip ends as the editor shows it.
    it 'runs typed keys as console lines on a screen, journaled, the track\'s clip ending as shown' do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new) # (the editor arms :bass: no MIDI port)
      arr = @session.arrangement
      MB::Sound::Session.with_context(session: @session) do
        arr.track(:bass) { |c| c.tone.saw.at(0.1) * c.amp_env }
        arr.play(:bass, riff.named(:riff_a))
      end
      tiles, term = ui_tiles(:edit, rows: 45, cols: 160, session: @session)
      expect(term.wait_for('t> ')).to eq(true)
      tiles.edit(:bass)
      st = tiles.instance_variable_get(:@states)[:editor]
      expect(wait_until { st[:model] && tiles.router.mode == :pane }).to eq(true)
      st[:pitch] = 52
      st[:t] = 1/8r
      tweak_lines = -> { term.text.scan(/^tweak :bass, .*?(?=  |│|$)/) } # (the REPL pane's lines)
      term.write("\e[1;2C") # (Shift-Right: a step later)
      expect(wait_until { tweak_lines.().length >= 1 }).to eq(true), term.text
      term.type('+')
      expect(wait_until { tweak_lines.().length >= 2 }).to eq(true), term.text
      term.type('a')
      expect(wait_until { tweak_lines.().length >= 3 }).to eq(true), term.text
      expect(tweak_lines.()).to eq(['tweak :bass, move: 1/16r, notes: 1, on: :now', 'tweak :bass, transpose: 1, notes: 1, on: :now', 'tweak :bass, accent: false, notes: 1, on: :now'])
      expect(@session.undo_steps.map(&:label).grep(/\Atweak :bass/).length).to eq(3)
      expect(arr.tracks[:bass].clip.events.find { |e| e.start == 3/16r }.to_h.slice(:value, :accented, :velocity)).to eq(value: 53, accented: nil, velocity: 0.75)
      expect(tiles.mode_problems).to eq([])
    end

    # clip-editor-2 (the maintainer's "Set + arm"): the track is armed
    # while the editor is in its mode (auditions play its sound) and
    # disarmed after only if the editor armed it; a stopped track's edits
    # set its clip without starting it.
    it 'arms its track while in its mode, disarms only what it armed, and leaves a stopped track stopped' do
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      @session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new) # (no MIDI port)
      arr = @session.arrangement
      MB::Sound::Session.with_context(session: @session) do
        arr.track(:bass) { |c| c.tone.saw.at(0.1) * c.amp_env }
        arr.track(:lead) { |c| c.tone.square.at(0.1) * c.amp_env }
        arr.play(:bass, riff.named(:riff_a), on: :now)
        arr.play(:lead, MB::Sound.seq(MB::Sound::A2).n4.loop.named(:riff_b), on: :now)
        @session.process_buffer(800)
        MB::Sound.stop(:bass, on: :now)
        @session.process_buffer(800)
      end
      expect(@session.playing_after_queue?(:bass)).to eq(false)
      tiles, term = ui_tiles(:edit, rows: 45, cols: 160, session: @session)
      expect(term.wait_for('t> ')).to eq(true)
      tiles.edit(:bass)
      st = tiles.instance_variable_get(:@states)[:editor]
      expect(wait_until { st[:model] && tiles.router.mode == :pane && arr.armed?(:bass) }).to eq(true), term.text
      st[:pitch] = 52
      st[:t] = 1/8r
      before = arr.tracks[:bass].clip
      term.write("\e[1;2C") # (Shift-Right: a step later)
      expect(wait_until { !arr.tracks[:bass].clip.equal?(before) }).to eq(true), term.text
      @session.process_buffer(800)
      expect(arr.clip_playing?(:bass)).to eq(false) # (its synth is there for the keys)
      expect(arr.tracks[:bass].clip.name).to eq(:riff_a_v2)

      # Another track: :bass given back, :lead armed
      tiles.edit(:lead)
      expect(wait_until { arr.armed?(:lead) && !arr.armed?(:bass) }).to eq(true)
      tiles.act(MB::Term::Input::Action.of(:mode, :nav))
      expect(wait_until { !arr.armed?(:lead) }).to eq(true)

      # Armed before: left armed
      MB::Sound::Session.with_context(session: @session) { MB::Sound.arm(:bass) }
      tiles.edit(:bass)
      expect(wait_until { tiles.router.mode == :pane }).to eq(true)
      tiles.act(MB::Term::Input::Action.of(:mode, :nav))
      expect(wait_until { tiles.router.mode == :nav }).to eq(true)
      expect(arr.armed?(:bass)).to eq(true)
      expect(@session.journal.changes.select { |c| %i[arm disarm].include?(c.kind) }.map { |c| [c.kind, c.subject] }).to eq([[:arm, :bass], [:disarm, :bass], [:arm, :lead], [:disarm, :lead], [:arm, :bass]])
      expect(tiles.mode_problems).to eq([])
    ensure
      @session&.close
      MB::Sound.rewind
    end

    [[45, 160], [24, 80]].each do |rows, cols|
      it "matches the golden captures of ui :edit's piano roll and tracker at #{cols}x#{rows}" do
        snap = esnap(riff, base: ui_fake_snapshot(rack_knobs: true))
        t = screen(:edit, rows, cols, snap)
        expect_golden("tiles_edit_roll_#{cols}x#{rows}", t.to_text)
        t.edit(:bass, view: :tracker)
        t.refresh(1.0)
        expect_golden("tiles_edit_tracker_#{cols}x#{rows}", t.to_text)
      end
    end
  end
end
