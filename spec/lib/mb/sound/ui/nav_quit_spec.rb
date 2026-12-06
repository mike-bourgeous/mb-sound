require_relative '../../../../support/ui_helpers'

# NAV q and Ctrl-W q close the console's screen as `ui off` does
# (ui-friction-7, the maintainer's "`NAV q` should close the UI, unless
# there's a good reason not to", then "`^W q` same"); the focused pane's
# own q comes first, a script screen's q quits it, and another screen says
# it isn't the console's.  The console's real path (the line typed into
# its REPL) is in spec/bin/sound_tiles_spec.rb.
RSpec.describe('UI NAV q', :aggregate_failures) do
  after do
    MB::Sound::UI.instance_variable_set(:@tiles, nil) if MB::Sound::UI.tiles.equal?(@tiles)
    MB::Sound::UI.off_note = nil
    @tiles&.stop
    @term&.close
  end

  def start(layout = :tiles, **opts)
    @tiles, @term = ui_tiles(layout, **opts)
    expect(@term.wait_for('t> ')).to eq(true), @term.text
  end

  def flash = @tiles.instance_variable_get(:@flash)&.first

  it 'closes the console\'s screen from NAV and from Ctrl-W, printing how to bring it back' do
    %W[\x1dq \x17q].each do |keys|
      start
      MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
      expect {
        @term.write(keys)
        expect(wait_until { !@tiles.active? && MB::Sound::UI.off_note.nil? }).to eq(true), @term.text
      }.to output(/screen off: ui :tiles brings it back \(Ctrl-Z hides it instead, keeping its changes\)/).to_stdout
      MB::Sound::UI.instance_variable_set(:@tiles, nil)
      @term.close
    end
  end

  it 'lets the focused pane\'s own q go first: NAV q on a page closes the page, not the screen' do
    start
    MB::Sound::UI.instance_variable_set(:@tiles, @tiles)
    @tiles.page("one\ntwo", title: 'notes')
    expect(wait_until { @tiles.tiler.layout.panes.include?(:page) }).to eq(true)
    @tiles.router.mode = :nav
    @tiles.focus(:page)
    expect(wait_until { @tiles.router.mode == :nav && @tiles.tiler.focus == :page }).to eq(true)
    @term.write('q')
    expect(wait_until { !@tiles.tiler.layout.panes.include?(:page) }).to eq(true), @term.text
    expect(@tiles.active?).to eq(true)
  end

  it 'says a screen that isn\'t the console\'s stays' do
    start
    @term.write("\x1dq")
    expect(wait_until { flash.to_s.start_with?('q: closes the console') }).to eq(true), flash.inspect
    expect(@tiles.active?).to eq(true)
  end

  it 'quits a script screen through its own q' do
    term = UIHelpers::FakeTerminal.new(30, 120)
    actions = []
    tiles = MB::Sound::UI::Tiles.new(layout: MB::Sound::UI.show_layouts[:show], input: term.slave, output: term.slave, repl: :none,
                                     probe: false, play_keys: MB::Sound::UI::Keys::SONG_SCREEN, on_action: ->(a) { actions << a.name })
    tiles.start
    expect(term.wait_for('PLAY')).to eq(true)
    term.write("\x1d")
    expect(wait_until { tiles.router.state == :nav }).to eq(true)
    term.write('q')
    expect(wait_until { actions.include?(:quit) }).to eq(true), actions.inspect
  ensure
    tiles&.stop
    term&.close
  end
end
