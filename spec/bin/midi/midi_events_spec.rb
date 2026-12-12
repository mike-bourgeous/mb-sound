require_relative '../../support/pty_script'

# bin/midi/midi_events.rb started without a source (midi-port-list-1): the
# notice MIDI::Input.open_live prints while it waits, with the sources a
# dummy JACK server has grouped by device and an example command line, in a
# terminal (fitting its width) and through a pipe (100 columns, no color).
RSpec.describe('bin/midi/midi_events.rb', :aggregate_failures) do
  include PtyScript

  let(:script) { 'bin/midi/midi_events.rb' }

  before(:context) { @jack_error = JackDummy.start }
  after(:context) { JackDummy.stop }
  before(:each) { skip @jack_error if @jack_error }

  # Two programs' MIDI sources (one port each) on the dummy server.
  before(:each) do
    @sources = [
      MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_pads', nil, 'Pads Out'),
      MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_keys', nil, 'mbspec_keys MIDI 1'),
    ]
  end
  after(:each) { @sources.each(&:close) }

  it 'lists the sources grouped by device in a terminal, with an example line' do
    status = pty_script(script, rows: 30, cols: 80) do |text, w, wait|
      expect(wait.('e.g. ')).to eq(true), text.call
      screen = text.call.lines.map(&:rstrip).join("\n")
      expect(screen).to match(/^Waiting for MIDI on midi_events:midi_in \(JACK\)$/)
      expect(screen).to include('Connect a source to that port, or pass part of a name:')
      expect(screen).to match(/^  mbspec_pads +Pads Out$/)
      expect(screen).to match(/^  mbspec_keys +MIDI 1$/) # (the client's name repeated in the port's left out)
      expect(screen).to match(%r{^  e\.g\. bin/midi/midi_events\.rb \S+$})
      w.write("\x03") # (Ctrl-C)
    end
    expect(status).to be_success
  end

  it 'prints plain text through a pipe' do
    env = { 'OUTPUT_TYPE' => 'null', 'NO_COLOR' => nil, 'FORCE_COLOR' => nil }
    IO.popen(env, [script], err: [:child, :out]) do |io|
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
end
