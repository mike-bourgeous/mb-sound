require_relative '../support/pty_script'

# bin/record.rb (record-inputs-1): every input on a screen, armed ones
# recorded, one file over a pause; and plain lines.  Records miniaudio's
# null device (silence).
RSpec.describe('bin/record.rb', :aggregate_failures) do
  include PtyScript

  around do |ex|
    old = %w[INPUT_TYPE AUDIO_BACKEND].to_h { |k| [k, ENV[k]] }
    ENV.update('INPUT_TYPE' => 'device', 'AUDIO_BACKEND' => 'null')
    ex.run
  ensure
    ENV.update(old)
  end

  [[24, 80], [44, 170]].each do |rows, cols|
    it "arms inputs, records, pauses, and resumes on a #{cols}x#{rows} screen" do
      path = tmp_path('rec.wav')
      after = nil
      status = pty_script('bin/record.rb', '--paused', '-i', '4', '-a', '1', path, rows: rows, cols: cols, after: ->(t) { after = t }) do |text, w, wait|
        expect(wait.('READY')).to eq(true), text.call
        %w[INPUTS ARMED FILES].each { |s| expect(wait.(s)).to eq(true), "#{s}\n#{text.call}" }
        # (the small screen has its own layout, without the scope)
        expect(text.call.include?('SCOPE')).to eq(rows > 24)
        w.write("\e[B\e[B")
        w.write('p')
        expect(wait.(/records 1 3 4/)).to eq(true), text.call
        w.write(' ')
        expect(wait.(/REC +0:00\.[3-9]/)).to eq(true), text.call
        w.write(' ')
        expect(wait.('PAUSED')).to eq(true), text.call
        w.write(' ')
        expect(wait.(/REC /)).to eq(true), text.call
        w.write('s')
        expect(wait.('rec_2.wav')).to eq(true), text.call
        w.write('n')
        expect(wait.('Next file:')).to eq(true), text.call
        w.write("organ q\r") # (typed over the selected name; q is no quit here)
        expect(wait.('to organ q.flac')).to eq(true), text.call
        w.write('a')
        expect(wait.('Space listens')).to eq(true), text.call
        w.write(' ')
        expect(wait.(/LISTEN .*organ q_01.flac/)).to eq(true), text.call
        w.write('q')
      end
      expect(status).to be_success
      expect(after.delete("\n")).to match(/inputs 1, 3, 4, .* s, peak -inf dB, paused at/)
      data = MB::Sound.read(path)
      expect(data.length).to eq(3)
      expect(data[0].length).to be > 48000 * 0.3
    end
  end

  it 'records at once with a file name and --no-ui, until Ctrl-C' do
    path = tmp_path('plain.flac')
    r, w, pid = PTY.spawn('bin/record.rb', '--no-ui', path)
    text = +''
    d = MB::U.clock_now + 40
    text << r.readpartial(4096) until text.include?('Ctrl-C stops') || MB::U.clock_now > d
    expect(text).to include("Recording inputs 1, 2 to #{path}")
    sleep 0.5
    w.write("\x03")
    status = wait_for_exit(pid, 'bin/record.rb')
    expect(status).to be_success
    expect(MB::Sound.read(path).map(&:length)).to all(be > 0)
  ensure
    if pid && !status
      Process.kill(:KILL, pid) rescue nil
      Process.wait(pid) rescue nil
    end
  end
end
