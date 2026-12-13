require 'open3'
require_relative '../../support/pty_script'

# bin/midi/sysex.rb (sysex-tools-1): real processes through a pipe and a pty,
# on the synthetic B-Control preset (spec/test_data/make_bcf_preset.rb), and
# captures and sends through a private JACK server, where this spec process
# plays the device (a source sending a dump, a destination answering each
# BCL line).
RSpec.describe('bin/midi/sysex.rb', :aggregate_failures) do
  include PtyScript

  let(:script) { 'bin/midi/sysex.rb' }
  let(:preset) { 'spec/test_data/bcf_preset.syx' }
  let(:env) { { 'MB_SOUND_CHECKOUT_TMP' => File.dirname(tmp_path('x')) } }

  def run(*args)
    out, status = Open3.capture2e(env, script, *args)
    [out, status]
  end

  it 'shows a file as dump lines, BCL text, and hex through a pipe' do
    out, status = run('show', '--text', '--hex', preset)
    expect(status).to be_success, out
    expect(out).to include(
      '46 SysEx messages, 1196 bytes',
      '1. Behringer B-Control BCF2000 preset "synthetic spec preset" (7 elements), 46 lines, 46 messages, 1196 bytes',
      "0000  F0 00 20 32 00 14 20 00  00 24 72 65 76 20 46 31  |.. 2.. ..$rev F1|\n",
      "$fader 2\n  .easypar CC 1 2 0 127 absolute\n",
    )
    expect(out).not_to include("\e[")

    out, status = run('show', '--bcl', preset)
    expect(status).to be_success, out
    expect(out).to eq(MB::Sound::BControl::Chain.from_messages(MB::Sound::MIDI::SysEx.messages(File.binread(preset))).text)
    korg = tmp_path('korg.syx')
    File.binwrite(korg, [0xF0, 0x42, 0x30, 0x68, 0x01, 0xF7].pack('C*'))
    out, status = run('show', '--bcl', korg)
    expect(status.exitstatus).to eq(1)
    expect(out).to include('korg.syx has no B-Control dump (BCL text)')
  end

  it 'compares two files, exiting 1 when they differ' do
    p = MB::Sound::MIDI::SysEx.load(preset).preset
    p.fader(2).nrpn = [1, 23]
    changed = MB::Sound::MIDI::SysEx.save(tmp_path('changed.syx'), p)
    out, status = run('diff', preset, changed)
    expect(status.exitstatus).to eq(1)
    expect(out).to include('22 bytes differ in 1 of 46 messages', 'b: Behringer B-Control BCL line 34: "  .easypar NRPN 1 151 0 127 absolute"')
    out, status = run('diff', preset, preset)
    expect(status).to be_success
    expect(out).to eq("identical: 46 messages, 1196 bytes\n")
  end

  describe 'usage and guesses (the first minute with a control surface)' do
    def run3(*args) = Open3.capture3(env, script, *args)

    it 'prints the usage block first, naming every command, the same for --help and no arguments' do
      help, err, status = run3('--help')
      expect(status).to be_success, err
      lines = help.lines
      expect(lines[0]).to start_with('Captures, shows, compares, and sends MIDI System Exclusive dumps')
      expect(lines[2]).to eq("Usage: sysex.rb COMMAND [options] [files]\n")
      expect(lines[4, 6].map { |l| l.split.first(2).join(' ') }).to eq(['capture [FILE]', 'send FILE...', 'show FILE...', 'diff A', 'ports list', 'probe --to'])
      expect(help.index('Usage:')).to be < help.index('Options for sysex.rb, by command:')
      # Every option the script declares is in the help, under its command
      declared = File.read(script)[/^SYSEX_PARAMS = \{(.*?)^\}/m, 1].scan(/^  (\w+):/).flatten
      expect(declared.length).to be > 10
      declared.each { |name| expect(help).to match(/--(\[no-\])?#{name}\b/) }
      expect(help).not_to include('Expected at least')

      bare, err, status = run3
      expect(status.exitstatus).to eq(1)
      expect(err).to eq("sysex.rb needs a command (capture, send, show, diff, ports)\n")
      expect(bare).to eq(help)
    end

    it 'shows a bare existing file, and names the line to type for other words' do
      out, err, status = run3(preset)
      expect(status).to be_success, err
      expect(err).to eq("sysex.rb: no command given, so showing (as sysex.rb show #{preset})\n")
      expect(out).to include('BCF2000 preset "synthetic spec preset"')

      _, err, status = run3('shwo', preset)
      expect(status.exitstatus).to eq(1)
      expect(err).to start_with(%Q{sysex.rb needs a command: "shwo" is not one; did you mean show?\n\nCaptures})
      expect(err).to include('Usage: sysex.rb COMMAND')

      _, err, status = run3('new.syx')
      expect(status.exitstatus).to eq(1)
      expect(err.lines.first).to eq("sysex.rb needs a command: to capture into new.syx, type: sysex.rb capture -F NAME new.syx (sysex.rb ports lists the names)\n")

      _, err, status = run3('-t', 'BCF2000', preset)
      expect(status.exitstatus).to eq(1)
      expect(err.lines.first).to eq("sysex.rb needs a command: to send #{preset}, type: sysex.rb send -t BCF2000 #{preset}\n")
    end

    # (in forks: five refusals, each a line on stderr and nothing on stdout,
    # so the combined output is that line; the examples around run the
    # script as real processes)
    it 'ends every refusal with the corrected command line built from what was typed' do
      refuse = ->(*args) { fork_script(script, *args, env: env).first }
      expect(refuse.('capture', '-F', 'BCF2000', 'a.syx', 'b.syx')).to eq("sysex.rb capture: capture takes one FILE (later dumps go to FILE-2.syx, ...), or --dir for a folder: sysex.rb capture -F BCF2000 a.syx\n")
      expect(refuse.('send', '-F', 'BCF2000', preset)).to eq("sysex.rb send: needs --to (sysex.rb ports lists the destinations): sysex.rb send -t BCF2000 #{preset}\n")
      expect(refuse.('capture', '-F', 'BCF2000', '-r', 'preset')).to eq("sysex.rb capture: --request needs --to (the device to ask): sysex.rb capture -F BCF2000 -t BCF2000 -r preset\n")
      expect(refuse.('diff', preset)).to eq("sysex.rb diff: give two files: sysex.rb diff #{preset} A.syx\n")
      expect(refuse.('show', '--bcl')).to eq("sysex.rb show: give a .syx file: sysex.rb show --bcl FILE.syx\n")
    end
  end

  it 'prints the BCL text on a terminal too' do
    status = pty_script(script, 'show', '--text', preset, rows: 60, cols: 100) do |text, _w, wait|
      expect(wait.('.easypar PB 3 127')).to eq(true), text.call
    end
    expect(status).to be_success
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API JACK_CLIENT_NAME].to_h { |k| [k, ENV.delete(k)] }
      ENV['MIDI_API'] = 'jack'
      ENV['JACK_CLIENT_NAME'] = 'mbspec_unit'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) { skip @jack_error if @jack_error }
    after(:each) do
      @unit&.kill
      @unit&.join(2)
      [@in, @out].compact.each(&:close)
      MB::Sound::Jack.close
    end

    def messages = MB::Sound::MIDI::SysEx.messages(File.binread(preset)).map(&:bytes)

    # Once this process's ports are open (client mbspec_unit), the script
    # runs as another JACK client (a script leaves its own ports out)
    def script_client! = ENV['JACK_CLIENT_NAME'] = 'mbspec_sysexscript'

    it 'captures a dump the device sends into one file, then exits' do
      @out = MB::Sound::MIDI::Output.new(same_key: :raw) # mbspec_unit:midi_out, the device's MIDI out
      script_client!
      path = tmp_path('preset.syx')
      # (his first guess: -F NAME and a new file, no command word; a part
      # of the port's name in capitals)
      cmd = [script, '--api', 'jack', '-F', 'MBSPEC_UNIT', '--timeout', '20', path]
      Open3.popen3(env, *cmd) do |_i, o, e, t|
        first = o.gets
        expect(first).to eq("sysex: capturing from mbspec_unit:midi_out into #{path} for up to 20 s, 1 dump: start the dump on the device (Ctrl-C stops)\n")
        next unless first&.include?('capturing')

        wait_until!('the script connecting') { MB::Sound::Jack.connections('mbspec_unit:midi_out').any? }
        messages.each { |m| @out.write(m) }
        rest = o.read
        expect(t.value).to be_success, rest
        expect(e.read).to eq("sysex.rb: no command given, so capturing into #{path} (as sysex.rb capture -F MBSPEC_UNIT -T 20 --api jack #{path})\n")
        expect(rest).to include('Behringer B-Control BCF2000 preset "synthetic spec preset" (7 elements), 46 lines, 46 messages, 1196 bytes from mbspec_unit:midi_out', "saved #{path}")
        expect(File.binread(path)).to eq(File.binread(preset))
      end
    end

    it 'sends every message to a device that does not answer, the last one too (--no-replies)' do
      @in = MB::Sound::MIDI::Input.new(queue_size: 8192, max_message: 1 << 20, from_env: false) # mbspec_unit:midi_in
      script_client!
      out, status = run('send', '--api', 'jack', '--to', 'mbspec_unit', '--no-replies', '--gap', '0', preset)
      expect(status).to be_success, out
      got = []
      asm = MB::Sound::MIDI::SysEx::Assembler.new
      wait_until!('every message') do
        @in.read_raw.each { |_f, data| asm.push(data).each { |bytes, _| got << bytes.bytes } }
        got.length >= messages.length
      end
      expect(got.map { |b| b.pack('C*') }).to eq(messages.map(&:b)) # (closing the JACK port dropped what was still queued before midi-stack-1)
    end

    it 'sends a preset with --store, waiting for the device to answer each line' do
      @in = MB::Sound::MIDI::Input.new(queue_size: 8192, max_message: 1 << 20, from_env: false) # mbspec_unit:midi_in
      @out = MB::Sound::MIDI::Output.new(same_key: :raw)
      script_client!
      got = Queue.new
      @unit = Thread.new do
        asm = MB::Sound::MIDI::SysEx::Assembler.new
        loop do
          @in.read_raw.each do |_f, data|
            asm.push(data).each do |bytes, _|
              l = MB::Sound::BControl.line(bytes.bytes) or next
              got << l.text
              @out.write([0xF0, 0, 0x20, 0x32, 0, 0x14, 0x21, l.index >> 7, l.index & 0x7F, 0, 0xF7])
            end
          end
          sleep 0.001
        end
      end
      # (a .bcl file edited as text: fader 2 becomes a 14-bit NRPN)
      bcl = tmp_path('fader.bcl')
      File.write(bcl, MB::Sound::MIDI::SysEx.load(preset).preset.to_bcl.sub('.easypar CC 1 2 0 127 absolute', '.easypar NRPN 1 151 0 16383 absolute/14'))
      out, status = run('send', '--api', 'jack', '--to', 'mbspec_unit', '--store', '5', preset, bcl)
      expect(status).to be_success, out
      expect(out).to include("sysex: sending #{preset}", "sysex: sending #{bcl}")
      expect(out).to match(/^sysex: sent 47 messages \(1214 bytes\) to mbspec_unit:midi_in( in 0:0\d)?, every one acknowledged$/)
      expect(out).to match(/^sysex: sent 47 messages \(1223 bytes\) to mbspec_unit:midi_in( in 0:0\d)?, every one acknowledged$/)
      texts = Array.new(got.size) { got.pop }
      expect(texts.length).to eq(94)
      expect(texts[45, 2]).to eq(['$store 5', '$end'])
      expect(texts).to include('  .easypar NRPN 1 151 0 16383 absolute/14')
    end

    it 'stops a capture on Ctrl-C in a terminal, saying what it kept' do
      @out = MB::Sound::MIDI::Output.new(same_key: :raw)
      script_client!
      status = pty_script(script, 'capture', '--api', 'jack', '--from', 'mbspec_unit', '--timeout', '60', '--dir', File.dirname(tmp_path('x'))) do |text, w, wait|
        expect(wait.('capturing from mbspec_unit:midi_out', 15)).to eq(true), text.call
        w.write("\x03")
        expect(wait.('sysex: stopped after', 15)).to eq(true), text.call
      end
      expect(status.exitstatus).to eq(0) # (the bin/midi scripts' one convention for the Ctrl-C their line promises: a normal end; midi-ctrl-c-1)
    end

    # The diagnostic after a send that got no reply: the device answers its
    # identity request (this process plays a BCF2000), or stays silent
    it 'probes a device: an answer exits 0, silence exits 1 saying what to try' do
      @in = MB::Sound::MIDI::Input.new(queue_size: 8192, max_message: 1 << 20, from_env: false) # mbspec_unit:midi_in
      @out = MB::Sound::MIDI::Output.new(same_key: :raw)
      script_client!
      answer = true
      @unit = Thread.new do
        asm = MB::Sound::MIDI::SysEx::Assembler.new
        loop do
          @in.read_raw.each do |_f, data|
            asm.push(data).each do |bytes, _|
              # (the Universal Identity Request: the port name finds no reader here)
              next unless answer && bytes.bytes == [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]

              @out.write([0xF0, 0x7E, 0x00, 0x06, 0x02, 0x00, 0x20, 0x32, 0x14, 0x00, 0x00, 0x00, 0x01, 0x10, 0xF7])
            end
          end
          sleep 0.001
        end
      end
      out, status = run('probe', '--api', 'jack', '--to', 'mbspec_unit')
      expect(status).to be_success, out
      expect(out).to include('sysex: probe: asking "mbspec_unit" who it is (JACK)', 'universal non-real-time, 15 bytes from mbspec_unit:midi_out',
                             'sysex: probe: 1 answer through JACK: the route works both ways')
      answer = false
      out, status = run('probe', '--api', 'jack', '--to', 'mbspec_unit', '-T', '0.3')
      expect(status.exitstatus).to eq(1)
      expect(out).to include("sysex: probe: no answer within 0.3 s.  The request may not have reached the device, or it doesn't answer identity requests.")
    end
  end
end
