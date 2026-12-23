require_relative '../support/ui_helpers'

# The console's history in screen order (repl-history-1; the maintainer's
# 2026-12-05 notes, synthesized): bin/sound.rb in a pty (read by a
# MB::Term::VT), with the band, then the tiled screen.  A line put together
# with the library list's auto-complete, a line run again a few lines later,
# a recalled line emptied with Ctrl-U and left unrun, and a `ui.note`; then
# Up walks the lines exactly as the screen shows them, newest first.  In the
# tiles, the same after more lines, the band's lines below them.
RSpec.describe('bin/sound.rb history order', :aggregate_failures) do
  it 'walks the lines in the order they ran, in the band and in the tiles' do
    require 'pty'
    rows, cols = 40, 140
    vt = MB::Term::VT.new(rows, cols, scrollback: 2000)
    lock = Mutex.new
    env = {
      'MB_SOUND_HELP_DIR' => tmp_path('help'), 'COLUMNS' => cols.to_s, 'LINES' => rows.to_s, 'OUTPUT_TYPE' => 'null',
      'INPUTRC' => tmp_path('inputrc'), 'XDG_DATA_HOME' => tmp_path('xdg'), 'MB_SOUND_CHECKOUT_TMP' => tmp_path('checkout'),
    }
    File.write(env['INPUTRC'], "# empty\n")
    r, w, pid = PTY.spawn(env, 'bin/sound.rb')
    w.winsize = [rows, cols]
    reader = Thread.new do
      loop do
        d = r.readpartial(65_536)
        lock.synchronize do
          vt.feed(d)
          x = vt.take_replies
          w.write(x) unless x.empty?
        end
      end
    rescue IOError, SystemCallError
      nil
    end

    text = -> { lock.synchronize { vt.text } }
    wait = lambda { |what, t = 20|
      d = MB::U.clock_now + t
      until MB::U.clock_now > d
        s = text.call
        return true if what.is_a?(Regexp) ? s.match?(what) : s.include?(what)
        sleep 0.03
      end
      false
    }
    type = ->(s) { s.each_char { |c| w.write(c); sleep 0.003 } }
    # The text on the prompt's line (wrapped rows joined; in the tiles, the
    # REPL pane's part, left of the panes)
    prompt_text = lambda {
      lock.synchronize do
        ls = vt.lines.map { |l| l.sub(/\s*│.*/, '').rstrip }
        i = (0..vt.row).to_a.reverse.find { |k| ls[k].include?('MB::Sound(0) ') }
        i ? ls[i..vt.row].join.sub(/\A.*?MB::Sound\(0\) [>*] ?/, '') : nil
      end
    }
    # One more "=> " row than before (the line ran)
    run_line = lambda { |code|
      n = text.call.scan(/^=> /).length
      type.("#{code}\r")
      d = MB::U.clock_now + 20
      sleep 0.03 until text.call.scan(/^=> /).length > n || MB::U.clock_now > d
      expect(text.call.scan(/^=> /).length).to be > n, "#{code}: #{text.call}"
    }
    prompt_is = lambda { |want, t = 8|
      d = MB::U.clock_now + t
      sleep 0.03 until prompt_text.call == want || MB::U.clock_now > d
      prompt_text.call
    }
    # Up once per line of +lines+, each showing that line; then Down back to
    # an empty prompt
    walk = lambda { |lines, why|
      lines.each_with_index do |l, i|
        w.write("\e[A")
        expect(prompt_is.(l)).to eq(l), "#{why}: Up #{i + 1} (screen:\n#{text.call})"
      end
      lines.length.times { w.write("\e[B"); sleep 0.02 }
      expect(prompt_is.('')).to eq(''), why
    }

    expect(wait.(/MB::Sound\(0\) >/, 60)).to eq(true), text.call
    run_line.('ui')
    run_line.('a = 1')
    # Auto-complete from the library list: Tab goes into it, Enter puts the
    # picked chain on the line, Enter runs it
    type.('k = L.kit.acou')
    expect(wait.('Tab or Down: pick')).to eq(true), text.call
    # (all of it drawn: a Tab that arrives with the last letter, before the
    # list is drawn for it, completes the word instead of going in)
    expect(prompt_is.('k = L.kit.acou')).to eq('k = L.kit.acou')
    w.write("\t")
    expect(wait.('Enter or Tab: put it on the line')).to eq(true), text.call
    w.write("\r")
    expect(prompt_is.('k = L.kit.acoustic')).to eq('k = L.kit.acoustic')
    run_line.('')
    run_line.('b = 2')
    # The same line again, recalled
    w.write("\e[A")
    expect(prompt_is.('b = 2')).to eq('b = 2')
    w.write("\e[A")
    expect(prompt_is.('k = L.kit.acoustic')).to eq('k = L.kit.acoustic')
    run_line.('')
    # Recalled, emptied, left (Up, Down, Down), then another line
    w.write("\e[A")
    expect(prompt_is.('k = L.kit.acoustic')).to eq('k = L.kit.acoustic')
    w.write("\x15")
    expect(prompt_is.('')).to eq('')
    w.write("\e[A")
    expect(prompt_is.('b = 2')).to eq('b = 2')
    w.write("\e[B")
    w.write("\e[B")
    expect(prompt_is.('')).to eq('')
    run_line.('c = 3')
    run_line.("ui.note 'up goes in screen order'")

    band = ["ui.note 'up goes in screen order'", 'c = 3', 'k = L.kit.acoustic', 'b = 2', 'k = L.kit.acoustic', 'a = 1', 'ui']
    walk.(band, 'band')

    type.("ui :tiles\r") # (the REPL pane starts with its result)
    expect(wait.(' REPL ')).to eq(true), text.call
    expect(wait.('=> #<UI::Tiles')).to eq(true), text.call
    run_line.('d = 4')
    run_line.('b = 2')
    run_line.('d = 4')
    walk.(['d = 4', 'b = 2', 'd = 4', 'ui :tiles', *band], 'tiles')
  ensure
    Process.kill(:KILL, pid) rescue nil
    Process.wait(pid) rescue nil
    reader&.join(1)
  end
end
