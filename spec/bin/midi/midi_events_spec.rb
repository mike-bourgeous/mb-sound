require 'json'
require 'open3'
require 'pty'
require_relative '../../support/midi_writer'
require_relative '../../support/pty_script'

# bin/midi/midi_events.rb (midi-events-1): one line per MIDI event in the
# terminal's own scrolling output, formatted by MIDI::EventFormat (colored
# and fitted to the width on a terminal, every column and no colors
# through a pipe), timing messages summarized as notices, a file's end
# ending it, and every event forwarded as it arrived.
RSpec.describe('bin/midi/midi_events.rb', :aggregate_failures) do
  include PtyScript

  let(:script) { 'bin/midi/midi_events.rb' }
  let(:fmt) { MB::Sound::MIDI::EventFormat }

  # CC 74 = 100 and a note on channel 1, CC 1 = 64 on channel 2, a SysEx-free
  # file that ends at +ends+ seconds (120 BPM, 1920 ticks a second).
  def events_file(name, ends = 0.4)
    MidiWriter.write(tmp_path(name), tracks: [
      { channel: 0, cc: [[96, 74, 100]], notes: [[192, (ends * 1920).round, 60, 100]] },
      { channel: 1, cc: [[144, 1, 64]] },
    ])
  end

  # The script's raw output in a +rows+ x +cols+ pty (it ends by itself at
  # the file's end), and its exit status.
  def raw_pty(*args, rows:, cols:)
    out = +''
    r, w, pid = PTY.spawn({ 'OUTPUT_TYPE' => 'null', 'COLUMNS' => cols.to_s, 'LINES' => rows.to_s }, script, *args)
    w.winsize = [rows, cols]
    deadline = MB::U.clock_now + 30
    begin
      while MB::U.clock_now < deadline
        out << r.readpartial(65_536) if r.wait_readable(0.1)
      end
    rescue IOError, SystemCallError
      nil # (EOF: the script ended)
    end
    [out.force_encoding(Encoding::UTF_8), wait_for_exit(pid, 'midi_events.rb in a pty', timeout: 10)]
  end

  it 'prints colored lines fitted to an 80-column terminal, and plain ones with --no-color' do
    path = events_file('pty.mid')
    raw, status = raw_pty(path, rows: 24, cols: 80)
    expect(status).to be_success, raw
    expect(raw).to include("\e[38;5;") # (the UI theme's colors)
    expect(raw).not_to include("\e[?1049h") # (no screen: the terminal's own scrollback)
    text = MB::U.remove_ansi(raw).delete("\r").lines.map(&:rstrip)
    expect(text.drop(1).map(&:length).max).to be <= 80 # (after the file's name)
    expect(text).to include("Reading MIDI from #{path}", fmt.new(width: 80).header.plain)
    expect(text.join("\n")).to match(/^ +0\.\d{3} {10}ch1  cc {13}74   100 Brightness {10}B0 4A 64$/)
      .and match(/^ +0\.\d{3} +\+0\.\d{3} ch2  cc {14}1    64 Mod Wheel {11}B1 01 40$/)
      .and match(/ch1  note on {8}60  v100 C4 ↓ {16}90 3C 64$/)
      .and match(/^ +0\.\d{3} {10}-- end of pty\.mid: 4 events in 0\.\d{3} s$/)

    raw, status = raw_pty('--no-color', path, rows: 24, cols: 80)
    expect(status).to be_success, raw
    expect(raw).not_to match(/\e\[[\d;]*m/)
    expect(raw).to include('Mod Wheel')
  end

  it 'fits a 120-column terminal with every column' do
    path = events_file('wide.mid')
    status = pty_script(script, path, rows: 40, cols: 120) do |text, _w, wait|
      expect(wait.('-- end of wide.mid')).to eq(true), text.call
      expect(text.call).to include(fmt.new(width: 120).header.plain)
      expect(text.call).to match(/ch1  note off {7}60   v64 C4 ↑ {16}80 3C 40 *$/)
    end
    expect(status).to be_success # (the file's end ends it)
  end

  it 'prints every column without colors through a pipe, each line as it arrives' do
    path = events_file('pipe.mid')
    out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, path)
    expect(status).to be_success, err
    expect(out).not_to include("\e")
    lines = out.lines.map(&:chomp)
    expect(lines[0]).to eq("Reading MIDI from #{path}")
    expect(lines[1]).to eq(fmt.new.header.plain)
    rows = lines[2..5]
    expect(rows.map { |l| l[19..] }).to eq([
      'ch1  cc             74   100 Brightness          B0 4A 64',
      'ch2  cc              1    64 Mod Wheel           B1 01 40',
      'ch1  note on        60  v100 C4 ↓                90 3C 64',
      'ch1  note off       60   v64 C4 ↑                80 3C 40',
    ])
    times = rows.map { |l| l[0, 9].to_f }
    expect(times[0]).to be_within(0.01).of(0.05)
    expect(rows[1][10, 8]).to eq(format('%+8.3f', times[1] - times[0]).sub(/\A( *)\+/, '\1+').rjust(8))
    expect(lines[6]).to match(/\A +0\.\d{3} {10}-- end of pipe\.mid: 4 events in 0\.\d{3} s\z/)
  end

  it 'prints a decoded NRPN after the controllers that made it, and alone with --no-param-ccs' do
    path = MidiWriter.write(tmp_path('nrpn.mid'), tracks: [{ channel: 0, cc: [[96, 99, 1], [96, 98, 23], [100, 6, 64], [100, 38, 0], [400, 7, 100]] }])
    out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, path)
    expect(status).to be_success, err
    rows = out.lines.map(&:chomp)[2..]
    expect(rows.map { |l| l[19..] }).to eq([
      'ch1  cc             99     1 NRPN MSB            B0 63 01',
      'ch1  cc             98    23 NRPN LSB            B0 62 17',
      'ch1  cc              6    64 Data Entry          B0 06 40',
      'ch1  cc             38     0 Data Entry LSB      B0 26 00',
      'ch1  ↳ nrpn        151  8192 (1:23)',
      'ch1  cc              7   100 Volume              B0 07 64',
      '-- end of nrpn.mid: 6 events in 0.208 s',
    ])

    text, status = fork_script(script, '--no-param-ccs', path)
    expect(status).to be_success, text
    expect(text).to include('ch1  ↳ nrpn        151  8192 (1:23)', '7   100 Volume', '-- end of nrpn.mid: 2 events')
    expect(text).not_to include('NRPN MSB', 'Data Entry')
  end

  # (midi-port-list-1: --save writes a MIDI event log; the log given back
  # replays the same rows)
  describe 'event logs' do
    # The event rows of the monitor's output: every line after the header
    # row except notices ("-- ...").
    def rows(out) = out.lines.map(&:chomp).drop_while { |l| !l.match?(/time +since ch/) }.drop(1).grep_v(/^ +\d+\.\d{3} +-- /)

    it 'saves a log through a pipe that replays to the same rows, also --fast, never replacing a file' do
      path = MidiWriter.write(tmp_path('nrpn.mid'), tracks: [{ channel: 0, cc: [[96, 99, 1], [96, 98, 23], [100, 6, 64], [100, 38, 0], [400, 7, 100]], notes: [[200, 300, 60, 90]] }])
      log = tmp_path('nrpn.jsonl')
      out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, '--save', log, path)
      expect(status).to be_success, err
      expect(out).to include("-- saving events to #{log}")
      lines = File.readlines(log).map { |l| JSON.parse(l) }
      expect(lines[0]).to include('type' => 'header', 'script' => 'midi_events.rb', 'timing' => 'file', 'sources' => ['nrpn.mid'])
      expect(lines.find { |h| h['derived'] }).to include('kind' => 'nrpn', 'number' => 151, 'value' => 8192, 'from' => [1, 2, 3, 4])
      expect(lines.last).to include('notice' => 'end of nrpn.mid: 8 events in 0.208 s')

      replay, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, log)
      expect(status).to be_success, err
      expect(replay.lines.first.chomp).to eq("Reading MIDI from #{log}")
      expect(rows(replay)).to eq(rows(out))
      fast, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, '--fast', log)
      expect(status).to be_success, err
      expect(rows(fast)).to eq(rows(out))

      again, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, '--fast', '--save', log, path)
      expect(status).to be_success, err
      expect(again).to include("-- saving events to #{log.sub(/\.jsonl\z/, '-2.jsonl')}")
      expect(File.read(log.sub(/\.jsonl\z/, '-2.jsonl')).lines.drop(1).map { |l| JSON.parse(l) }).to eq(lines.drop(1))
    end

    it 'says where it saves in a terminal' do
      path = MidiWriter.write(tmp_path('short.mid'), tracks: [{ channel: 0, cc: [[96, 7, 100]] }])
      log = tmp_path('pty.jsonl')
      status = pty_script(script, '--save', log, path, rows: 24, cols: 80) do |text, _w, wait|
        expect(wait.('-- end of short.mid')).to eq(true), text.call
        expect(text.call).to include('-- saving events to ')
      end
      expect(status).to be_success
      expect(File.readlines(log).length).to eq(3) # (header, the CC, the end)
    end
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API MIDI_DEVICE JACK_CLIENT_NAME].to_h { |k| [k, ENV.delete(k)] }
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) do
      skip @jack_error if @jack_error
      ENV['MIDI_API'] = 'jack'
      @ports = []
    end
    after(:each) do
      @ports.each(&:close)
      MB::Sound::Jack.close
    end

    def track(port)
      @ports << port
      port
    end

    # Reads messages from +input+ until +count+ arrive or +seconds+ pass.
    def wait_for(input, count, seconds = 10)
      events = []
      deadline = MB::U.clock_now + seconds
      while events.length < count && MB::U.clock_now < deadline
        events.concat(input.read_raw)
        sleep 0.005
      end
      events.map { |_, b| b.bytes }
    end

    # (midi-port-list-1: the notice open_live prints while it waits, the
    # sources grouped by device with an example command line)
    def two_sources
      track(MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_pads', nil, 'Pads Out'))
      track(MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_keys', nil, 'mbspec_keys MIDI 1'))
    end

    it 'lists the sources grouped by device in a terminal while it waits, with an example line' do
      two_sources
      status = pty_script(script, rows: 30, cols: 80) do |text, w, wait|
        expect(wait.('Reading live MIDI (Ctrl-C quits)')).to eq(true), text.call
        screen = text.call.lines.map(&:rstrip).join("\n")
        expect(screen).to match(/^Waiting for MIDI on midi_events:midi_in \(JACK\)$/)
        expect(screen).to include('Connect a source to that port, or pass part of a name:')
        expect(screen).to match(/^  mbspec_pads +Pads Out$/)
        expect(screen).to match(/^  mbspec_keys +MIDI 1$/) # (the client's name repeated in the port's left out)
        expect(screen).to match(%r{^  e\.g\. bin/midi/midi_events\.rb \S+\n\nReading live MIDI \(Ctrl-C quits\)$})
        w.write("\x03") # (Ctrl-C)
      end
      expect(status).to be_success
    end

    it 'lists the waiting notice as plain text through a pipe' do
      two_sources
      IO.popen({ 'OUTPUT_TYPE' => 'null', 'NO_COLOR' => nil, 'FORCE_COLOR' => nil }, [script], err: [:child, :out]) do |io|
        text = +''
        deadline = MB::U.clock_now + 40
        until text.include?('e.g. ') && text.end_with?("\n") || MB::U.clock_now > deadline
          chunk = io.read_nonblock(4096, exception: false)
          break if chunk.nil?
          chunk == :wait_readable ? io.wait_readable(1) : text << chunk
        end
        Process.kill('INT', io.pid)
        text << io.read.to_s

        notice = text[/Waiting for MIDI.*?e\.g\.[^\n]*/m].to_s
        expect(notice).to match(/^  mbspec_pads +Pads Out$/), text
        expect(notice).not_to include("\e")
        expect(notice.lines.map { |l| l.chomp.length }.max).to be <= 100
      end
      # (Ctrl-C ends the event loop; one landing before it starts ends Ruby
      # by the signal)
      expect($?.success? || $?.termsig == Signal.list['INT']).to eq(true), $?.inspect
    end

    it 'saves live events with their JACK frames, the whole SysEx, and decoded parameters, and replays them to the same rows' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_logsrc'
      out = track(MB::Sound::MIDI::Output.new) # (mbspec_logsrc:midi_out)
      log = tmp_path('live.jsonl')
      lines = Queue.new
      printed = []
      Open3.popen3({ 'OUTPUT_TYPE' => 'null', 'JACK_CLIENT_NAME' => 'mbspec_logmon' }, script, '--save', log, 'mbspec_logsrc:midi_out') do |stdin, stdout, stderr, thr|
        stdin.close
        reader = Thread.new { stdout.each_line { |l| lines << l.chomp } }
        take = lambda { |re, seconds = 20|
          deadline = MB::U.clock_now + seconds
          until printed.any? { |l| l.match?(re) } || MB::U.clock_now > deadline
            begin
              printed << lines.pop(timeout: 0.1)
            rescue ThreadError
              nil
            end
            printed.compact!
          end
          printed.any? { |l| l.match?(re) }
        }
        expect(take.(/time +since ch/)).to eq(true), printed.join("\n")
        sleep 0.3 # (connected once the header is out; a moment for JACK's connection)
        [[0x90, 60, 100], [0xB0, 99, 1], [0xB0, 98, 23], [0xB0, 6, 64], [0xB0, 38, 0], [0x80, 60, 0]].each { |m| out.write(m) }
        out.write([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7])
        expect(take.(/ sysex .*F0 7E 7F 06 01 F7$/)).to eq(true), printed.join("\n")
        Process.kill(:INT, thr.pid)
        expect(thr.value).to be_success, stderr.read
        reader.join(5)
        printed.concat(Array.new(lines.size) { lines.pop })
      end

      rows = File.readlines(log).map { |l| JSON.parse(l) }
      expect(rows[0]).to include('timing' => 'exact', 'sources' => ['mbspec_logsrc:midi_out'], 'rate' => MB::Sound::Jack.info[:sample_rate])
      events = rows.select { |h| h['bytes'] }
      expect(events.map { |h| h['bytes'] }).to eq(['90 3C 64', 'B0 63 01', 'B0 62 17', 'B0 06 40', 'B0 26 00', '80 3C 00', 'F0 7E 7F 06 01 F7'])
      expect(events.map { |h| h['frame'] }).to all(be_a(Integer))
      expect(rows.find { |h| h['derived'] }).to include('kind' => 'nrpn', 'number' => 151, 'value' => 8192, 'from' => [2, 3, 4, 5])

      replay, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, '--fast', log)
      expect(status).to be_success, err
      event_rows = ->(text) { text.drop_while { |l| !l.match?(/time +since ch/) }.drop(1).grep_v(/^ +\d+\.\d{3} +-- /) }
      expect(event_rows.(replay.lines.map(&:chomp))).to eq(event_rows.(printed))
    end

    it 'forwards every event to a destination as it arrived and says so' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_fwd'
      input = track(MB::Sound::MIDI::Input.new) # (mbspec_fwd:midi_in)
      path = MidiWriter.write(tmp_path('fwd.mid'), tracks: [
        { channel: 0, notes: [[96, 192, 60, 100], [96, 288, 60, 90]] }, # (two on one key: forwarded raw, not restruck)
        { channel: 3, cc: [[144, 7, 99]] },
      ])
      out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null', 'JACK_CLIENT_NAME' => 'mbspec_events' }, script, '--forward-to', 'mbspec_fwd:midi_in', path)
      expect(status).to be_success, err
      expect(out).to include('-- forwarding to mbspec_fwd:midi_in (jack)', '-- forwarded 5 messages')
      got = wait_for(input, 5, 2)
      expected = MB::Sound::MIDI::FileSource.new(path).then { |src|
        r = MB::Sound::MIDI::Stream.new(src).reader
        r.events(0r, 10r).filter_map { |e| e.bytes&.bytes }
      }
      expect(got).to eq(expected)
      expect(got.count { |b| b[0] == 0x90 && b[1] == 60 }).to eq(2)
    end

    it 'summarizes a live clock and active sensing as notices, prints start and stop, and quits on Ctrl-C' do
      ENV['JACK_CLIENT_NAME'] = 'mbspec_src'
      out = track(MB::Sound::MIDI::Output.new) # (mbspec_src:midi_out)
      lines = Queue.new
      Open3.popen3({ 'OUTPUT_TYPE' => 'null', 'JACK_CLIENT_NAME' => 'mbspec_mon' }, script, 'mbspec_src:midi_out') do |stdin, stdout, stderr, thr|
        stdin.close
        reader = Thread.new { stdout.each_line { |l| lines << l.chomp } }
        seen = []
        take = lambda { |re, seconds = 20|
          deadline = MB::U.clock_now + seconds
          until seen.any? { |l| l.match?(re) } || MB::U.clock_now > deadline
            begin
              seen << lines.pop(timeout: 0.1)
            rescue ThreadError
              nil
            end
            seen.compact!
          end
          seen.any? { |l| l.match?(re) }
        }
        expect(take.(/time +since ch/)).to eq(true), seen.join("\n")
        # (connected once the header is out; a moment for JACK's connection)
        sleep 0.3
        out.write([0xFA])
        49.times { |i| out.write([0xF8]); out.write([0xFE]) if i % 12 == 0; sleep 0.02 } # (about 120 BPM)
        out.write([0xFC])
        expect(take.(/-- clock running, about 1\d\d\.\d BPM/)).to eq(true), seen.join("\n")
        expect(take.(/-- clock stopped/)).to eq(true), seen.join("\n")
        expect(take.(/-- active sensing stopped/)).to eq(true), seen.join("\n")
        Process.kill(:INT, thr.pid)
        expect(thr.value).to be_success, stderr.read
        reader.join(5)
        seen.concat(Array.new(lines.size) { lines.pop })
        expect(seen).to include(a_string_matching(/ start +FA$/), a_string_matching(/ stop +FC$/), a_string_matching(/-- active sensing seen/))
        expect(seen.grep(/ clock +F8$/)).to be_empty # (summarized)
      end
    end
  end
end
