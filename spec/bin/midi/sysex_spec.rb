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

  it 'names a mistyped command and refuses sends without --to' do
    out, status = run('shwo', preset)
    expect(status.exitstatus).to eq(1)
    expect(out).to include('unknown command "shwo"; did you mean show?')
    out, status = run('send', preset)
    expect(status.exitstatus).to eq(1)
    expect(out).to include('give one or more .syx files and --to')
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
      dir = File.dirname(tmp_path('x'))
      cmd = [script, 'capture', '--api', 'jack', '--from', 'mbspec_unit', '--count', '1', '--timeout', '20', '--dir', dir]
      Open3.popen2e(env, *cmd) do |_i, o, t|
        first = o.gets
        expect(first).to eq("sysex: listening on mbspec_unit:midi_out\n")
        next unless first&.include?('listening')

        wait_until!('the script connecting') { MB::Sound::Jack.connections('mbspec_unit:midi_out').any? }
        messages.each { |m| @out.write(m) }
        rest = o.read
        expect(t.value).to be_success, rest
        expect(rest).to include('Behringer B-Control BCF2000 preset "synthetic spec preset" (7 elements), 46 lines, 46 messages, 1196 bytes from mbspec_unit:midi_out')
        files = Dir[File.join(dir, '*.syx')]
        expect(files.length).to eq(1)
        expect(File.binread(files.first)).to eq(File.binread(preset))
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
        expect(wait.('listening on mbspec_unit:midi_out', 15)).to eq(true), text.call
        w.write("\x03")
        expect(wait.('sysex: stopped after', 15)).to eq(true), text.call
      end
      expect(status.exitstatus).to eq(130)
    end
  end
end
