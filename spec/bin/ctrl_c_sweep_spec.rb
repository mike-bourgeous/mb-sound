require_relative '../support/pty_script'

# Ctrl-C keeps the promise of the line that makes it (midi-ctrl-c-1): every
# bin/ script that prints "(Ctrl-C quits)" or "(Ctrl-C stops)" when it reads
# live input ends normally (status 0, no backtrace) when Ctrl-C comes the
# moment that line appears.  The Mac's merge gate caught midi_events.rb
# dying of SIGINT in that window; the chart scripts had it too.  The
# scripts are found from the texts, so a new one printing such a line
# fails the second example until it joins the sweep.
RSpec.describe('Ctrl-C from the line that says so (bin/ sweep)', :aggregate_failures) do
  include PtyScript

  CTRL_C_SWEEP_ROOT = File.expand_path('../..', __dir__)

  # Code that prints the promise (a string literal with it): the bin/
  # scripts that reach it, found by its entry points' names, or why it is
  # not a script's live-input line.
  CTRL_C_PRINTERS = {
    'lib/mb/sound/midi/input.rb' => /\b(RealtimeReader|MidiViewer)\b|open_live/, # (MIDI::Input.reading_text, live input's first line)
    'lib/mb/sound/sysex_methods.rb' => /\bsysex\.capture\b/, # (the console's default announce; bin/midi/sysex.rb passes its own)
  }.freeze
  CTRL_C_NOT_SCRIPT_LINES = {
    'lib/mb/sound/graph_node/ring_hint.rb' => "a console hint about play, which Pry's Ctrl-C handles",
    'lib/mb/sound/reconnector.rb' => "a script's audio reconnect wait, not live input; reconnect_ports_spec's Ctrl-C example checks the promise (status 0, no backtrace)",
  }.freeze

  # The sweep: each script, the arguments that make it read live input
  # (CTRL_C_SOURCE: a JACK port the spec makes), and :pty to run it on a
  # terminal (Ctrl-C as the terminal sends it, before a screen takes the
  # keys) instead of through a pipe (SIGINT).
  CTRL_C_SOURCE = 'mbspec_ctrlc'.freeze
  CTRL_C_SWEEP = {
    'bin/midi/midi_events.rb' => [[]],
    'bin/midi/midi_cc_chart.rb' => [['--no-ui'], [:pty]],
    'bin/midi/midi_note_chart.rb' => [['--no-ui']],
    'bin/midi/sysex.rb' => [['capture', '--from', CTRL_C_SOURCE]],
    'bin/midi/midi_parameter_test.rb' => [[]],
    # (the host of a MIDI bridge, its COMMAND the hub: the device is the
    # spec's source and destination; midi-bridge-1)
    'bin/midi/midi_bridge.rb' => [['--api', 'jack', CTRL_C_SOURCE, '--', 'bin/midi/midi_bridge.rb', '--hub']],
  }.freeze

  CTRL_C_PROMISE = /Ctrl-C (quits|stops)/

  # Code lines (not comments) of +file+ with the promise in a string.
  def promises(file)
    File.readlines(File.join(CTRL_C_SWEEP_ROOT, file)).each_with_index.filter_map { |l, i| i + 1 if l.match?(/["'][^"'#]*#{CTRL_C_PROMISE.source}/) && !l.strip.start_with?('#') }
  end

  it 'knows every piece of code that prints the promise' do
    found = Dir.glob('lib/**/*.rb', base: CTRL_C_SWEEP_ROOT).select { |f| !promises(f).empty? }
    expect(found.sort).to eq((CTRL_C_PRINTERS.keys + CTRL_C_NOT_SCRIPT_LINES.keys).sort)
  end

  it 'sweeps every bin/ script that prints the promise or reaches code that does' do
    scripts = Dir.glob('bin/**/*.rb', base: CTRL_C_SWEEP_ROOT).select { |f|
      text = File.read(File.join(CTRL_C_SWEEP_ROOT, f))
      !promises(f).empty? || CTRL_C_PRINTERS.values.any? { |re| text.match?(re) }
    }
    expect(scripts.sort).to eq(CTRL_C_SWEEP.keys.sort), 'a script printing "(Ctrl-C quits)" or "(Ctrl-C stops)" belongs in CTRL_C_SWEEP with the arguments that make it read live input'
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API MIDI_DEVICE JACK_CLIENT_NAME NO_COLOR].to_h { |k| [k, ENV.delete(k)] }
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) do
      skip @jack_error if @jack_error
      ENV['MIDI_API'] = 'jack'
      ENV['NO_COLOR'] = '1'
      @source = MB::Sound::FastMIDI::Output.new(:jack, CTRL_C_SOURCE, nil, 'out')
      # (a destination too, for scripts that open a device both ways)
      @destination = MB::Sound::FastMIDI::Input.new(:jack, CTRL_C_SOURCE, nil, 'in', 16, nil)
    end
    after(:each) do
      @source&.close
      @destination&.close
      MB::Sound::Jack.close
    end

    # Runs +script+ with +args+ through a pipe, sends INT the moment the
    # promise appears; returns [output, Process::Status].
    def interrupted(script, args)
      text = +''
      status = nil
      IO.popen({ 'OUTPUT_TYPE' => 'null' }, [File.join(CTRL_C_SWEEP_ROOT, script), *args], err: [:child, :out], chdir: CTRL_C_SWEEP_ROOT) do |io|
        deadline = MB::U.clock_now + 40
        until text.match?(CTRL_C_PROMISE) || MB::U.clock_now > deadline
          chunk = io.read_nonblock(4096, exception: false)
          break if chunk.nil?
          chunk == :wait_readable ? io.wait_readable(1) : text << chunk
        end
        Process.kill('INT', io.pid)
        text << io.read.to_s
      end
      status = $?
      [text, status]
    end

    CTRL_C_SWEEP.each do |script, runs|
      runs.each do |args|
        it "ends #{script}#{args == [:pty] ? ' on a terminal' : " #{args.join(' ')}"} normally on Ctrl-C the moment it says so" do
          if args == [:pty]
            status = pty_script(File.join(CTRL_C_SWEEP_ROOT, script), rows: 40, cols: 120) do |text, w, wait|
              expect(wait.(CTRL_C_PROMISE)).to eq(true), text.call
              w.write("\x03")
            end
          else
            out, status = interrupted(script, args)
            expect(out).to match(CTRL_C_PROMISE)
            expect(out).not_to match(/Interrupt|\.rb:\d+:in /), out
          end
          expect(status&.termsig).to be_nil, status.inspect
          expect(status).to be_success, status.inspect
        end
      end
    end
  end
end
