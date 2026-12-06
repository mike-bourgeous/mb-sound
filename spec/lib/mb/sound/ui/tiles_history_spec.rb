require_relative '../../../../support/ui_helpers'

# The tiled screen's REPL history (repl-history-1): lines the screen runs
# and prints above the prompt (the palette's Ruby, a pane key's line such as
# the library picker's `track :bass, L.inst...`) are in the history where
# they show, so Up walks the REPL pane's lines in order (UI::ReplHistory).
# The whole console in a pty is spec/bin/sound_history_spec.rb.
RSpec.describe('UI::Tiles REPL history', :aggregate_failures) do
  before { MB::Sound::UI::ReplHistory.install! }

  after do
    @tiles&.stop
    @term&.close
  end

  # The REPL's last prompt line, from its VT (see tiles_keys_spec.rb).
  def prompt_line
    host = @tiles.instance_variable_get(:@host)
    host.synchronize { host.vt.lines }.reverse.find { |l| l.match?(/\At[>*] /) }&.rstrip
  end

  def up_shows(line)
    @term.write("\e[A")
    expect(wait_until { prompt_line == "t> #{line}" }).to eq(true), "Up showed #{prompt_line.inspect}, wanted #{line.inspect}"
  end

  it 'walks typed, palette, and pane-key lines in the order the REPL pane shows them' do
    @tiles, @term = ui_tiles
    expect(@term.wait_for('t> ')).to eq(true), @term.text

    @term.type("a = 1\r")
    expect(@term.wait_for('=> 1')).to eq(true)
    # The palette's Ruby
    @term.write("\x1d")
    expect(wait_mode(@tiles, :nav)).to eq(true)
    @term.type(":[6, 7].reduce(:*)\r")
    expect(@term.wait_for('=> 42')).to eq(true)
    @term.type('i')
    expect(wait_mode(@tiles, :repl)).to eq(true)
    # A pane key's line (as the library picker's Enter runs one)
    @tiles.send(:run_pane_line, MB::Sound::UI::PaneKeys::Run['10 + 1', 'eleven'])
    expect(@term.wait_for('=> 11')).to eq(true)
    @term.type("a = 1\r")
    expect(wait_until { @term.text.scan('=> 1').length >= 3 }).to eq(true), @term.text

    up_shows('a = 1')
    up_shows('10 + 1')
    up_shows('[6, 7].reduce(:*)')
    up_shows('a = 1')
  end
end
