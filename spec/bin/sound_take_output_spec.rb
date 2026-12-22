require 'pty'

# The console in a terminal (a pty read by MB::Term::VT) keeps what it
# prints with the take (MB::Sound::Take::Output), in the dashboard band and
# in the tiled screen (where the console's descriptors move onto the REPL
# pane's pty): each line's output and Pry's result line under the line,
# lines other threads print between lines with their timeline position,
# escapes removed, and never the prompt, the typed echo, or the band's
# frames.  `take.save_debug` writes them as comments; `take.save` leaves
# them out, with the same code.
RSpec.describe('bin/sound.rb take output', :aggregate_failures) do
  it 'keeps console output in the band and the tiles for take.save_debug' do
    debug_path = tmp_path('debug.rb')
    plain_path = tmp_path('plain.rb')
    vt = MB::Term::VT.new(30, 110, scrollback: 500)
    lock = Mutex.new
    env = { 'MB_SOUND_HELP_DIR' => tmp_path('help'), 'MB_SOUND_CHECKOUT_TMP' => tmp_path('checkout_tmp'), 'COLUMNS' => '110', 'LINES' => '30', 'OUTPUT_TYPE' => 'null' }
    r, w, pid = PTY.spawn(env, 'bin/sound.rb')
    w.winsize = [30, 110]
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

    expect(wait.(/MB::Sound\(0\) >/, 60)).to eq(true), text.call

    # The band
    type.("ui\r")
    expect(wait.(/\[2\] MB::Sound\(0\) >/)).to eq(true), text.call
    type.("puts 'in the band'; 6 * 7\r")
    expect(wait.('=> 42')).to eq(true), text.call
    type.("Thread.new { puts 'band thread' }.join; :t1\r")
    expect(wait.('=> :t1')).to eq(true), text.call

    # The tiles
    type.("ui :tiles\r")
    expect(wait.(' REPL ')).to eq(true), text.call
    type.("puts 'in the tiles'; $stderr.puts \"tiles \\e[1merr\\e[0m\"; 7 * 8\r")
    expect(wait.('=> 56')).to eq(true), text.call
    type.("Thread.new { puts 'tiles thread' }.join; :t2\r")
    expect(wait.('=> :t2')).to eq(true), text.call
    # (waits for its result: the words are on screen as soon as they're typed,
    # so a busy machine typed the next line before this one had run)
    type.("warn 'tiles warning'; :t3\r")
    expect(wait.('=> :t3')).to eq(true), text.call
    type.("Integer(:not_a_number)\r") # (ux-friction-12: `# raised:`)
    expect(wait.("can't convert Symbol into Integer")).to eq(true), text.call
    type.("sleep 0.3; :slept\r") # (take-timing-1: a line's wall time)
    expect(wait.('=> :slept')).to eq(true), text.call
    type.("take.save_debug '#{debug_path}'\r")
    expect(wait.('Saved the take with')).to eq(true), text.call
    type.("take.save '#{plain_path}'\r")
    expect(wait.(/Saved the take to/)).to eq(true), text.call
    type.("exit\r")
    expect(wait_for_exit(pid, 'bin/sound.rb').success?).to eq(true)

    debug = File.read(debug_path)
    lines = debug.lines.map(&:rstrip)
    # (the comments after a line's heredoc, or after the comment of a
    # foreground line: its wall time, then what it printed)
    took = {}
    after = ->(code) {
      i = lines.index { |l| l.strip == code }
      i += 3 if i # (the code, RUBY, `# typed at`)
      i ||= lines.index("  # skipped (foreground): #{code}")&.+(2)
      expect(i).not_to be_nil, debug
      took[code] = lines[i]
      lines[(i + 1)..].take_while { |l| l.start_with?('  # printed') }
    }
    expect(after.("puts 'in the band'; 6 * 7")).to include('  # printed: in the band', '  # printed: => 42')
    expect(after.("puts 'in the tiles'; $stderr.puts \"tiles \\e[1merr\\e[0m\"; 7 * 8")).to include('  # printed: in the tiles', '  # printed: tiles err', '  # printed: => 56')
    expect(after.("warn 'tiles warning'; :t3")).to include('  # printed: tiles warning')
    expect(after.('sleep 0.3; :slept')).to eq(['  # printed: => :slept'])
    i = lines.index('    Integer(:not_a_number)')
    expect(lines[i + 4]).to start_with("  # raised: TypeError: can't convert Symbol into Integer (at "), debug
    expect(lines.grep(/\A  # raised: /).length).to eq(1)
    expect(took).to all(satisfy { |_, l| l.match?(/\A  # took (<1 ms|\d+ ms|\d+\.\d\d s)\z/) })
    typed = lines.grep(/\A  # typed at /)
    expect(typed.length).to eq(lines.grep(/\A  # (took|still running)/).length) # (one per line)
    at = typed.map { |l| l[/\A  # typed at (\d+\.\d\d) s\z/, 1]&.to_f }
    expect(at).to all(be_a(Float))
    expect(at).to eq(at.sort) # (when each line began, from the take's start)
    seconds = took['sleep 0.3; :slept'].then { |l| l.end_with?(' ms') ? l[/\d+/].to_f / 1000 : l[/[\d.]+/].to_f }
    expect(seconds).to be_between(0.3, 10) # (from the line's start to its next prompt)
    expect(lines).to include('  # skipped (foreground): take.save_debug \'' + debug_path + '\'', '  # still running when saved')
    expect(debug).to match(/^  # printed at \d+(\/\d+)?r: band thread$/)
    expect(debug).to match(/^  # printed at \d+(\/\d+)?r: tiles thread$/)

    printed = lines.grep(/\A  # printed/)
    expect(printed.join("\n")).not_to include("\e", 'MB::Sound(0) >') # no escapes, prompts, or echoes
    # (the `ui` lines print little of their own: never the band's frames)
    expect(after.('ui').length).to be <= 2
    expect(after.('ui :tiles').length).to be <= 2

    # The plain take: the same script without the comments
    plain = File.read(plain_path)
    expect(plain).not_to include('# printed')
    strip = ->(s) { s.lines.reject { |l| l.start_with?('  # printed', '  # typed at', '  # took', '  # began, in wall-clock', '  # raised', '  # still running', '  # from its start', '  # Console output as comments', '  # lines ') || l.include?('# skipped (foreground): take.save') }.join.sub(/\d+ console lines\./, 'N console lines.') }
    expect(strip.(debug)).to eq(strip.(plain))
  ensure
    begin
      Process.kill(:KILL, pid) if pid && Process.waitpid(pid, Process::WNOHANG).nil?
    rescue SystemCallError
      nil
    end
    r&.close
    w&.close
    reader&.join(1)
  end
end
