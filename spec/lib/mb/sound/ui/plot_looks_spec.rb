require_relative '../../../../support/ui_helpers'

# Plot pane looks (ux-1 r3 item 4; ui-looks-1): Braille by default at
# every size, a look per pane cycled with ui.look or NAV L and kept in the
# layout, :braille named so with :scope as its old alias.
RSpec.describe('UI plot pane looks', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  it 'picks Braille at every size, tall narrow and zoomed panes too' do
    [[46, 8], [30, 5], [200, 40], [40, 30], [60, 50], [236, 79]].each do |w, h|
      expect(ui::Panes::Scope.auto_look(w, h)).to eq(:braille)
    end
  end

  it 'draws a tall narrow scope in Braille by default (quadrants until ui-looks-1)' do
    grid = MB::Sound::Plot::Text::NativeCells.new(40, 30)
    ui::Panes::Scope.new.draw(ui::Canvas.new(grid, 0, 0, 40, 30), ui_fake_snapshot, {}, look: :auto)
    expect(grid.to_text(:none)).to match(/[⠁-⣿]/)
  end

  it 'names the Braille look :braille, with :scope as an alias' do
    expect(MB::Sound::Plot::Text::LOOKS.keys).to include(:braille)
    expect(MB::Sound::Plot::Text::LOOKS.keys).not_to include(:scope)
    expect(MB::Sound::Plot::Text.options(:scope, :none, nil)[0].name).to eq(:braille)
    expect(MB::Sound::Plot::Text.options('scope', :none, nil)[0].name).to eq(:braille)
    expect(MB::Sound::Plot::Terminal.look({})).to eq(:braille)
    expect(MB::Sound::Plot::Terminal.look({ 'PLOT_LOOK' => 'scope' })).to eq(:scope) # (read as :braille by Text.options)
    expect { MB::Sound::Plot::Text.options(:brail, :none, nil) }.to raise_error(ArgumentError, /:braille.*:scope is :braille/)
    expect(ui::PlotLook.canonical!(:scope)).to eq(:braille)
    expect(ui::PlotLook.canonical!(:auto)).to eq(:auto)
    expect { ui::PlotLook.canonical!(:brail) }.to raise_error(ArgumentError, /Unknown look :brail .*Did you mean :braille\?/)
    expect(ui::Band.new(layout: ui.layout_named(:band), io: StringIO.new, look: :scope).look).to eq(:braille)
  end

  it 'loads an old layout saved with look: :scope, printing :braille' do
    old = MB::Term::Viewports::Loader.parse("layout :old do\n  rows do\n    repl\n    pane :scope, height: 8, look: :scope\n  end\nend\n", 'old.rb')[0]
    expect(ui.tiles_layout_named(old).to_ruby).to include('pane :scope, height: 8, look: :braille')
    term = UIHelpers::FakeTerminal.new(24, 80)
    tiles = ui::Tiles.new(layout: old, input: term.slave, output: term.slave, repl: :none, probe: false,
                          size: [24, 80], clock: -> { 0.0 }, source: -> { ui_fake_snapshot })
    expect(tiles.tiler.layout.options_of(:scope)).to eq(look: :braille)
    expect(tiles.list.panes.find { |p| p.name == :scope }.look).to eq(:braille)
  ensure
    tiles&.stop
    term&.close
  end

  it 'draws a short scope in Braille by default' do
    pane = ui::Panes::Scope.new
    text = ->(look) {
      grid = MB::Sound::Plot::Text::NativeCells.new(40, 6)
      pane.draw(ui::Canvas.new(grid, 0, 0, 40, 6), ui_fake_snapshot, {}, look: look)
      grid.to_text(:none)
    }
    expect(text.(nil)).to match(/[⠁-⣿]/)
    expect(text.(:quad)).not_to match(/[⠁-⣿]/)
  end

  it 'cycles the focused plot pane\'s look and keeps it in the layout' do
    term = UIHelpers::FakeTerminal.new(40, 120)
    tiles = ui::Tiles.new(layout: ui.tiles_layout_named(:tiles), input: term.slave, output: term.slave, repl: :none, probe: false,
                          size: [40, 120], clock: -> { 0.0 }, source: -> { ui_fake_snapshot },
                          keyboard: ui::Keyboard.new(out: UIHelpers::NullKeyboardOut.new))
    tiles.start(thread: false)
    tiles.refresh(0.0)
    tiles.focus(:scope)
    expect(tiles.look).to eq(:quad) # (after :braille, which :auto picked)
    tiles.refresh(0.0)
    expect(tiles.look).to eq(:blocks)
    expect(tiles.look(:scope)).to eq(:braille)
    expect(tiles.tiler.layout.to_ruby).to include('pane :scope, height: 8, look: :braille')
    tiles.refresh(0.0)
    expect(tiles.look).to eq(:quad) # (the next after :braille, also when set by its alias)
    expect { tiles.look(:nope) }.to raise_error(ArgumentError, /Unknown look :nope/)
    expect { tiles.look(pane: :tracks) }.to raise_error(ArgumentError, /isn't a plot pane/)
  ensure
    tiles&.stop
    term&.close
  end

  it 'gives every plot pane kind the look key and the look: option (guard)' do
    plots = ui.panes.values.select(&:plot?)
    expect(plots.map(&:name)).to include(:scope, :spectrum)
    plots.each do |p|
      expect(p).to be_a(ui::PlotLook), "#{p.name}: plot panes include UI::PlotLook"
      expect(p.class.keymap&.[](MB::Term::Input::Key.of('L'))&.name).to eq(:cycle_look), p.name.to_s
      expect(p.placement_options).to include(:look, :rate)
    end
  end

  it 'cycles a focused plot pane\'s look with NAV L, flashing it, listed in its keys and help :ui' do
    [ui::Panes::Scope, ui::Panes::Spectrum, ui::Panes::PlotView, ui::Panes::Preview, ui::Panes::Render].each do |k|
      expect(k.keymap&.[](MB::Term::Input::Key.of('L'))&.name).to eq(:cycle_look), k.name
    end
    expect(ui::Keys.table[:nav].flat_map(&:last).map(&:first)).to include('L') # (help :ui)
    expect(ui::Tiles::KEY_HELP[:nav].flat_map(&:last).map(&:first)).to include('L')
    @tiles, @term = ui_tiles(:tiles, rows: 40, cols: 120)
    expect(@term.wait_for('t> ')).to eq(true)
    @tiles.router.mode = :nav
    @tiles.focus(:scope)
    expect(wait_settled(@tiles) { @tiles.tiler.focus == :scope }).to eq(true)
    @term.type('L')
    expect(@term.wait_for('scope: look :quad')).to eq(true), @term.text
    expect(@tiles.tiler.layout.options_of(:scope)[:look]).to eq(:quad)
    @term.type('L')
    expect(@term.wait_for('scope: look :blocks')).to eq(true), @term.text
    expect(@tiles.send(:overlay_groups).map(&:first)).to include('Plot (scope)')
    # (l stays the library picker's jump: it doesn't change the look, so
    # the next L goes on from :blocks)
    @term.type('l')
    @tiles.router.mode = :nav
    @tiles.focus(:scope)
    @term.type('L')
    expect(@term.wait_for('scope: look :mosaic')).to eq(true), @term.text
  ensure
    @tiles&.stop
    @term&.close
  end

  it 'shows a pane with placement options, checked per kind and kept by ui.save' do
    @tiles, @term = ui_tiles(:tiles, rows: 40, cols: 120)
    expect(@term.wait_for('t> ')).to eq(true)
    @tiles.focus(:meters)
    @tiles.show(:spectrum, look: :scope)
    expect(@tiles.tiler.layout.options_of(:spectrum)).to eq(look: :braille)
    @tiles.show(:meters, at: :spectrum, rate: 15)
    expect(@tiles.tiler.layout.options_of(:meters)).to eq(rate: 15)
    expect { @tiles.show(:scope, lok: :quad) }.to raise_error(ArgumentError, /:scope takes no option :lok \(did you mean look:\?\); its options: rate: .*look: /)
    expect { @tiles.show(:tracks, look: :quad) }.to raise_error(ArgumentError, /:tracks takes no option :look; its options: rate: /)
    expect { @tiles.show(:scope, look: :brail) }.to raise_error(ArgumentError, /Did you mean :braille/)
    expect { @tiles.show(:scope, rate: -1) }.to raise_error(ArgumentError, /positive number/)
    expect(@tiles.tiler.layout.options_of(:scope)).to eq({}) # (nothing set when an option is wrong)
    dir = tmp_path('ui')
    old = ENV['MB_SOUND_UI_DIR']
    ENV['MB_SOUND_UI_DIR'] = dir
    @tiles.focus(:tracks)
    @tiles.show(:scope, look: :mosaic, rate: 20)
    @tiles.save(:shown)
    ui.tile_layouts.delete(:shown)
    text = File.read(File.join(dir, 'shown.rb'))
    expect(text).to include('pane :scope', 'look: :mosaic', 'rate: 20', 'look: :braille')
    expect(ui.tiles_layout_named(:shown).options_of(:scope)).to eq(look: :mosaic, rate: 20)
  ensure
    ENV['MB_SOUND_UI_DIR'] = old if dir
    ui.tile_layouts.delete(:shown)
    @tiles&.stop
    @term&.close
  end
end
