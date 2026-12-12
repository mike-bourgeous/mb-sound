require 'pty'

# Runs a bin/ script in a pseudo-terminal read by a MB::Term::VT, for specs
# of scripts with screens (midi-charts-1; spec/bin/play_spec.rb has the
# same steps inline).
#
#     status = pty_script('bin/midi/midi_cc_chart.rb', path, rows: 24, cols: 80) do |text, w, wait|
#       expect(wait.('MIDI CCS')).to eq(true), text.call
#       w.write('q')
#     end
#     expect(status).to be_success
module PtyScript
  # Runs +script+ with +args+ in a +rows+ x +cols+ pty (OUTPUT_TYPE=null).
  # Yields [text (a Proc: the screen as text), the pty's writer, wait (a
  # Proc: wait.(String or Regexp, seconds = 40) is true once the screen
  # shows it)]; then waits up to 30 s for the script to exit (killing it
  # after that) and returns its Process::Status (nil if it was killed).
  # +after+ (a Proc) receives the screen's text after the exit (the main
  # screen, once an alternate screen closed) when given.
  def pty_script(script, *args, rows: 40, cols: 120, scrollback: 0, after: nil)
    vt = MB::Term::VT.new(rows, cols, scrollback: scrollback)
    lock = Mutex.new
    r, w, pid = PTY.spawn({ 'OUTPUT_TYPE' => 'null', 'COLUMNS' => cols.to_s, 'LINES' => rows.to_s }, script, *args)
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
    wait = lambda { |what, t = 40|
      d = MB::U.clock_now + t
      until MB::U.clock_now > d
        return true if what.is_a?(Regexp) ? text.call.match?(what) : text.call.include?(what)
        sleep 0.05
      end
      false
    }
    yield text, w, wait
    status = nil
    d = MB::U.clock_now + 30
    status = Process.wait2(pid, Process::WNOHANG)&.last until status || MB::U.clock_now > d || !sleep(0.05)
    reader.join(1)
    after&.call(text.call)
    status
  ensure
    if pid && !status
      Process.kill(:KILL, pid) rescue nil
      Process.wait(pid) rescue nil
    end
  end
end
