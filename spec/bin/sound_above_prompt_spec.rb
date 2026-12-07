require 'pty'

# Lines other threads print while a line is half typed at the plain prompt
# go above it, and the line is drawn again below them
# (MB::Sound::UI::AbovePrompt; desktop-notes-5, the maintainer: "No UI up
# yet; on regular terminal, the dropouts messages overwrote my
# in-progress command line from my editing cursor instead of going on a
# new line").
RSpec.describe('bin/sound.rb notices above the prompt', :aggregate_failures) do
  it 'prints other threads\' lines above a half-typed line and keeps the line' do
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
    # (a thread that prints once the line being typed is exactly "1 + ":
    # the text is built so that it isn't in the line typed here, since
    # Reline's buffer may still hold that line when the thread starts;
    # desktop-notes-5's second runner failure, where it fired at once)
    type.("Thread.new { want = ['1', '+'].join(' ') + ' '; d = Time.now + 10; sleep 0.01 until Reline.line_buffer.to_s == want || Time.now > d; " \
          "next puts('trigger timed out') unless Reline.line_buffer.to_s == want; " \
          "warn 'a warned notice'; $stderr.puts 'a stderr notice'; puts 'a stdout notice' }; :started\r")
    # (each step that later steps depend on stops the example at once,
    # with the screen, rather than waiting out every later timeout)
    step = ->(what, why, t = 10) { wait.(what, t) or raise "#{why}; the screen:\n#{text.call}" }
    step.(/^=> :started/, 'line 1 printed no result')
    early = text.call.lines.map(&:rstrip).any? { |l| ['a warned notice', 'a stderr notice', 'a stdout notice'].include?(l) || l.start_with?('=> a ') }
    raise "the thread printed before 1 + was typed:\n#{text.call}" if early
    type.('1 + ')
    step.('a stdout notice', 'no notices after typing 1 + ')
    expect(text.call.lines.map(&:rstrip)).not_to include('trigger timed out')
    expect(wait.(/a stdout notice *\n.*MB::Sound\(0\) > 1 \+ *$/)).to eq(true), text.call
    lines = text.call.lines.map(&:rstrip)
    i = lines.index('a warned notice')
    expect(i).not_to be_nil, text.call
    expect(lines[i + 1]).to eq('a stderr notice')
    expect(lines[i + 2]).to eq('a stdout notice')
    expect(lines[i + 3]).to match(/MB::Sound\(0\) > 1 \+\z/)
    expect(lines.grep(/notice.*MB::Sound|MB::Sound.*notice/)).to eq([])

    type.("2\r")
    expect(wait.('=> 3')).to eq(true), text.call
    # (the take keeps each line once, as lines other threads printed)
    debug_path = tmp_path('debug.rb')
    type.("take.save_debug '#{debug_path}'\r")
    expect(wait.('Saved the take with')).to eq(true), text.call
    debug = File.read(debug_path)
    %w[warned stderr stdout].each { |k| expect(debug.scan(/# printed at [^:]+: a #{k} notice$/).length).to eq(1), debug }
    type.("exit\r")
    status = wait_for_exit(pid, 'bin/sound.rb')
    pid = nil
    expect(status.success?).to eq(true)
    # (the deliberate warning passes every Warning hook once, the warning
    # guard's included, before its write waits for Reline: the deferral
    # sits below them; it used to hide the warning from the hooks below it)
    warned = WarningGuard.take_subprocess
    expect(warned.map(&:message).grep(/a warned notice/).length).to eq(1), warned.inspect
    expect(warned.map(&:message).grep_v(/a warned notice/)).to eq([])
  ensure
    if pid
      Process.kill(:KILL, pid) rescue nil
      Process.wait(pid) rescue nil
    end
    reader&.kill
    r&.close rescue nil
    w&.close rescue nil
  end
end
