require_relative '../../../../support/ui_helpers'

# ui :blank (ui-looks-1, the maintainer, 2026-12-06: "a truly empty layout
# like `ui :blank` that just has the REPL and _maybe_ the transport bar at
# the top"): the transport bar over the console, which can go too, and the
# screen's NAV, key help, flashes, and messages still have somewhere to
# show.
RSpec.describe('UI blank layout', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  it 'is the transport bar over the console, listed and found by help' do
    l = ui.tiles_layout_named(:blank)
    expect(l.panes).to eq(%i[transport repl])
    row = ui.layout_table.find { |r| r[0] == :blank }
    expect(row[1]).to eq(:tiles)
    expect(row[2]).to include('just the console', 'ui.close :transport')
    expect(ui::HelpIndex.search(/blank/).map(&:label)).to include('layout blank')
  end

  it 'leaves the console alone after ui.close :transport, with NAV, key help, flashes, and messages still shown' do
    @tiles, @term = ui_tiles(:blank, rows: 24, cols: 80)
    expect(@term.wait_for('t> ')).to eq(true)
    expect(@tiles.tiler.rects[:transport].h).to eq(1)
    @tiles.close(:transport)
    expect(@tiles.tiler.layout.panes).to eq(%i[repl])
    expect(@tiles.tiler.rects[:repl].h).to eq(23) # (every row but the status line)
    @tiles.router.mode = :nav
    expect(@term.wait_for('NAV')).to eq(true), @term.text
    @tiles.key_help(true)
    expect(@term.wait_for('keys (Esc closes')).to eq(true), @term.text
    @tiles.key_help(false)
    @tiles.send(:flash, 'a blank flash', :ok)
    expect(@term.wait_for('a blank flash')).to eq(true), @term.text # (on the status line)
    ui.messages.add('a blank warning')
    expect(wait_settled(@tiles) { @tiles.tiler.layout.panes.include?(:messages) }).to eq(true) # (a warning opens the messages pane)
  ensure
    ui.messages.clear # (else the next screen's summary prints it)
    @tiles&.stop
    @term&.close
  end
end
