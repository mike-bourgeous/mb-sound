require_relative '../../../../support/ui_helpers'

# Text that doesn't fit is never chopped silently (ux-1 r3 item 38): every
# text pane fed over-long names ends cut lines with an ellipsis, and the
# messages panes wrap long messages so their tails stay readable.
RSpec.describe('UI text fitting', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  def long = 'LONGNAME_' * 8

  def long_snapshot
    base = ui_fake_snapshot
    slow = base.slow.with(
      tracks: [ui::TrackInfo.new(name: :"#{long}track", q: '1', clip: "#{long}clip", armed: false)].freeze,
      queued: [ui::QueuedInfo.new(seq: 1, kind: :knob, subject: :"#{long}subject", lands: '18:1', pos: 17r)].freeze,
      buses: [ui::BusInfo.new(name: :"#{long}bus", to: :master, description: "#{long}chain", asleep: false, muted: false)].freeze,
      routes: { "#{long}player": { to: :master, send: { "#{long}bus": 0.5 } } }.freeze,
      landed: [ui::LandedInfo.new(seq: 2, kind: :mute, subject: :"#{long}landed", lands: '17:1', pos: 16r, at: nil)].freeze,
      clips: [ui::ClipInfo.new(name: "#{long}clip", kind: :clip, bars: 1r, pattern: '█' * 32, used: [:"#{long}track"].freeze)].freeze,
      midi: ui::MidiInfo.new(events: [['17:1', :"#{long}src", :on, "#{long}event"]].freeze, ccs: {}.freeze, mapped: [].freeze),
      recording: [].freeze,
      editor: ui::EditorInfo.new(track: :"#{long}track", clip: MB::Sound.seq(MB::Sound::C4, MB::Sound::E4).n8.loop, name: "#{long}clip"),
      matrix: ui_fake_matrix(long),
      racks: ui_fake_racks(long),
      inspector: ui_fake_inspector(long, knob: :"#{long}knob"),
      form: base.slow.form.with(section: :"#{long}section", next: :"#{long}next")
    )
    base.with(
      slow: slow,
      parts: [ui::PartLoad.new(name: :"#{long}part", kind: :player, state: :playing, load: 0.1),
              ui::PartLoad.new(name: :"#{long}lead/cue", kind: :player, state: :playing, load: 0.1)].freeze,
      knobs: [ui::KnobValue.new(name: :"#{long}knob", value: 1.0, spec: ui_knob_spec(:"#{long}knob", 0.0, 0.0..2.0, unit: "#{long}unit"))].freeze
    )
  end

  # The pane's rows drawn into a +w+ x +h+ canvas.
  def draw(pane, snap, w, h)
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), snap, { title_in_rule: true })
    grid.to_text(:none).lines.map(&:chomp)
  end

  it 'ends every cut line of every text pane in an ellipsis' do
    snap = long_snapshot
    ui.panes.each_value do |pane|
      next if ui::STAGE_PANES.include?(pane.name) # (pictures)
      next if pane.plot? || %i[messages message keyboard page].include?(pane.name) # (page: its text is a help page, not snapshot names; density_spec)
      rows = draw(pane, snap, 30, 6)
      cut = rows.select { |r| r.include?('LONGNAM') }
      expect(cut).not_to be_empty, "#{pane.name} shows no long name: #{rows.inspect}" unless %i[transport meters picker sound_keys tuner tune_strip midi_ports midi_ccs midi_notes midi_cc_history midi_events surface wiring].include?(pane.name) # (the picker and keys panes: fixed text; the tuner's: its own state; MIDI ports: the devices present, none without a JACK server; the MIDI charts: numbers from the Session's MIDI::Chart; the MIDI monitor: the Session's MIDI log, its own spec cuts its rows; the surface: the connected surface's state, none here; wiring: a fake voice's modules, its own spec cuts its names)
      # (the code pane wraps: a word broken across lines ends in Canvas::BREAK, a mark too)
      mark = pane.name == :code ? /…|\\\z/ : /…/
      cut.each { |r| expect(r).to match(mark), "#{pane.name}: #{r.inspect}" }
      # Whatever reaches the right edge was cut with an ellipsis, or is a number or meter that fits
      # (the clip editor's and the wiring pane's rows below their header are a drawing: grid and bar glyphs, waves reach the edge)
      edge = %i[editor wiring].include?(pane.name) ? rows.first(1) : rows
      edge.each { |r| expect(r[-1]).to match(pane.name == :code ? /[\s…\\]/ : /[\s…\d%█▏▎▍▌▋▊▉·│]/), "#{pane.name}: #{r.inspect}" }
    end
  end

  it 'clips at the canvas, marking anything but blanks' do
    expect(ui::Canvas.clip('abcdef', 4)).to eq('abc…')
    expect(ui::Canvas.clip('ab    ', 3)).to eq('ab ')
    expect(ui::Canvas.clip('abc', 3)).to eq('abc')
  end

  it 'wraps with a hanging indent, breaking words longer than a line' do
    lines = ui::Canvas.wrap('one two three /a/very/long/path/name.rb:12 end', 14, indent: 2)
    expect(lines).to eq(['one two three', '  /a/very/lon\\', '  g/path/name\\', '  .rb:12 end'])
    expect(lines.map(&:length).max).to be <= 14
    expect(ui::Canvas.wrap("first line\nsecond", 20)).to eq(['first line', 'second'])
  end

  it 'wraps messages beside their numbers, newest at the bottom, keeping a long warning\'s tail' do
    ui.messages.clear
    ui.messages.add('older warning', now: 1.0)
    ui.messages.add("Track :y can't monitor live MIDI (ArgumentError: wrong number of arguments (given 1, expected 0)) TAILEND", severity: :error, now: 2.0)
    rows = draw(ui.panes[:messages], nil, 30, 6)
    text = rows.join("\n")
    expect(text).to include('TAILEND')
    last = rows.rindex { |r| !r.strip.empty? }
    expect(rows[last]).to include('TAILEND') # (the newest at the bottom of what is there)
    expect(rows[0]).to start_with('2 older') # (filled from the top down: maintainer, 2026-10-18)
    expect(rows.find { |r| r.include?('older') }).to start_with('2 ')
    expect(rows.find { |r| r.include?('Track :y') }).to start_with('1 ')
    expect(rows.select { |r| r.start_with?('  ') && !r.strip.empty? }).not_to be_empty # (hanging indent)

    detail = ui.panes[:message]
    detail.index = 1
    rows = draw(detail, nil, 30, 8).join("\n")
    expect(rows).to include('#1 error', 'TAILEND')
  ensure
    ui.messages.clear
  end

  # ui-perf-2 round 3: Canvas#text cuts without a new String, and
  # #text_fit, #text_pad, #run_pad write what #text of #fit, #text of #pad
  # and #run of #pad write, on both grids, for any text, width, and place
  it 'writes the same cells through the allocation-free variants' do
    rng = Random.new(7)
    words = ['abc', 'saw ×6', '日本語', '   ', 'x', "tab\tend", 'ab  ', '…', '', 'longer words here']
    [MB::Sound::Plot::Text::NativeCells, MB::Term::Cells].each do |cells|
      300.times do
        w = rng.rand(1..30)
        str = Array.new(rng.rand(0..4)) { words.sample(random: rng) }.join(rng.rand < 0.5 ? ' ' : '')
        x = rng.rand(-3..w + 2)
        y = rng.rand(-1..2)
        n = rng.rand(-2..w + 4)
        role = %i[dim key text].sample(random: rng)
        rev = rng.rand < 0.5
        cases = {
          text: [->(c) { c.text(x, y, str, role) }, ->(c) { c.text(x, y, str.dup, role) }],
          fit: [->(c) { c.text(x, y, c.fit(str, n), role) }, ->(c) { c.text_fit(x, y, str, n, role) }],
          pad: [->(c) { c.text(x, y, c.pad(str, n.abs), role) }, ->(c) { c.text_pad(x, y, str, n.abs, role) }], # (pad of a negative width raises in both)
          run_pad: [->(c) { c.run(x, y, c.pad(str, n.abs), role, reverse: rev) }, ->(c) { c.run_pad(x, y, str, n.abs, role, reverse: rev) }],
        }
        cases.each do |kind, (old, new)|
          ga = cells.new(40, 4)
          gb = cells.new(40, 4)
          ra = old.(ui::Canvas.new(ga, 3, 1, w, 2))
          rb = new.(ui::Canvas.new(gb, 3, 1, w, 2))
          expect([rb, gb.to_text(:truecolor)]).to eq([ra, ga.to_text(:truecolor)]), "#{cells} #{kind} #{str.inspect} w=#{w} x=#{x} y=#{y} n=#{n}"
        end
      end
    end
  end

  it 'cuts, fits, and pads into a native grid without new objects' do
    c = ui::Canvas.new(MB::Sound::Plot::Text::NativeCells.new(40, 4), 2, 1, 12, 2)
    long = 'a much longer line than fits'
    run = -> { c.text(0, 0, long, :dim); c.text_fit(1, 1, long, 8, :key); c.text_pad(0, 1, -'ab', 6); c.run_pad(0, 0, -'abc', 9, :name, reverse: true) } # (-'': literals allocate in a spec file)
    3.times { run.() }
    GC.disable
    a = GC.stat(:total_allocated_objects)
    100.times { run.() }
    expect(GC.stat(:total_allocated_objects) - a).to be <= 2 # (none; slack for a stray one)
  ensure
    GC.enable
  end
end
