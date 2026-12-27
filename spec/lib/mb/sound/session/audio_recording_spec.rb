RSpec.describe(MB::Sound::Session::AudioRecording) do
  # 120 BPM at 48kHz: one bar is 96000 frames
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def new_session(channels: 2)
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: channels, sleep: false)
    MB::Sound::Session.new(master_gain: 0.5, output: out, transport: transport, channels: channels, buffer_size: 800, realtime: false, raise_errors: true).tap { |s| sessions << s }
  end

  # An output that keeps what is written.
  class AudioRecordingKeepOutput
    attr_reader :buffers, :closed

    def initialize
      @buffers = []
    end

    def write(bufs)
      @buffers << bufs
    end

    def close
      @closed = true
    end

    def channel(c)
      SpecBuffers.join(@buffers.map { |b| b[c] })
    end
  end

  # (its thread ended unheard at the program's exit, with the file cut short,
  # and the program hung: a loop_church render, 2026-12-26)
  it 'waits at close for a recording that stopped earlier and is still being written' do
    s = new_session
    slow = AudioRecordingKeepOutput.new
    slow.define_singleton_method(:write) { |bufs| sleep 0.02; super(bufs) }
    s.add(0.5.constant, name: :a)
    s.record_audio('slow.flac', output: slow)
    8.times { s.process_buffer(800) }
    s.stop_recording
    2.times { s.process_buffer(800) }
    expect(s.recording_audio).to eq([])
    s.close
    expect(slow.closed).to eq(true)
    expect(slow.channel(0).length).to eq(6400)
  end

  # (his recordings: the reviewed cases of 2026-12-26, one by one)
  describe 'closing' do
    let(:finish) { MB::Sound::Session::AudioRecording::Finish }

    # An output each of whose writes takes +seconds+.
    def slow_output(seconds)
      AudioRecordingKeepOutput.new.tap { |o| o.define_singleton_method(:write) { |bufs| sleep seconds; super(bufs) } }
    end

    # Runs the block with each line the wait says also given to +heard+.
    def hearing(heard)
      allow(finish).to receive(:say).and_wrap_original { |m, text|
        m.call(text)
        heard.call(text)
      }
    end

    def stopped_recording(path, output, buffers: 20)
      new_session.tap { |s|
        s.record_audio(path, output: output, frames: buffers * 800)
        (buffers + 1).times { s.process_buffer(800) }
      }
    end

    it 'waits for every recording still being written, however many stopped after it' do
      s = new_session
      long = slow_output(0.005)
      s.record_audio('long.wav', output: long, frames: 60 * 800)
      61.times { s.process_buffer(800) }
      17.times { |i|
        s.record_audio("short#{i}.wav", output: AudioRecordingKeepOutput.new, frames: 800)
        2.times { s.process_buffer(800) }
      }
      expect(s.recordings.map(&:path)).not_to include('long.wav')
      s.close
      expect(long.closed).to eq(true)
      expect(long.channel(0).length).to eq(60 * 800)
    end

    it 'tells all running recordings to finish before it waits for any' do
      s = new_session
      second = AudioRecordingKeepOutput.new
      first = AudioRecordingKeepOutput.new
      first.define_singleton_method(:close) { sleep 0.005 until second.closed; super() }
      s.record_audio('1.wav', output: first)
      s.record_audio('2.wav', output: second)
      s.process_buffer(800)
      stub_const("#{finish}::STUCK", 5)
      expect { s.close }.not_to output.to_stderr
      expect(first.closed).to eq(true)
    end

    it 'makes no file, and touches none, for a recording whose start never came, and says so' do
      s = new_session
      new, old = tmp_path('never.flac'), tmp_path('there.flac')
      File.write(old, 'a take')
      s.record_audio(new, start_time: 4r)
      s.record_audio(old, start_time: 4r, overwrite: true)
      s.process_buffer(800)
      expect { s.close }.to output(/never\.flac wasn't recorded: its start never came, so nothing was written$/).to_stderr
      expect(File.exist?(new)).to eq(false)
      expect(File.read(old)).to eq('a take')
      expect(s.recordings).to eq([])
    end

    it 'says what it still writes and how long that may take' do
      stub_const("#{finish}::QUIET", 0.1)
      s = stopped_recording('/somewhere/take.wav', slow_output(0.02))
      expect { s.close }.to output(%r{\Astill writing take\.wav: 0:00 of 0:00 to go, about 1 s \(Ctrl-C twice gives up what is left\)\n\z}).to_stderr
    end

    it 'keeps writing after a first Ctrl-C' do
      stub_const("#{finish}::QUIET", 0.05)
      sent = false
      hearing(->(_) { sent ||= Process.kill(:INT, Process.pid) })
      before = Signal.trap('INT', 'DEFAULT').tap { |h| Signal.trap('INT', h) }
      out = slow_output(0.02)
      s = stopped_recording('take.wav', out)
      expect { s.close }.to output(/^Ctrl-C: still writing take\.wav: .* to go.*; another Ctrl-C gives up what is left$/).to_stderr
      expect(out.channel(0).length).to eq(16000)
      expect(Signal.trap('INT', before)).to eq(before)
    end

    it 'gives up what is left at a second Ctrl-C, naming the file' do
      stub_const("#{finish}::QUIET", 0.05)
      stub_const("#{finish}::GRACE", 0)
      hearing(->(text) { Process.kill(:INT, Process.pid) unless text.include?('given up') })
      s = stopped_recording('/somewhere/take.wav', slow_output(0.1), buffers: 60)
      expect { s.close }.to output(%r{^/somewhere/take\.wav may not be whole: given up \(a second Ctrl-C\) with 0:00 of 0:01 written$}).to_stderr
      expect(s.recordings.first.to_s).to match(/; NOT WHOLE: given up \(a second Ctrl-C\)/)
    end

    it 'writes to the end when the terminal closes or the program is told to end, which it does after' do
      stub_const("#{finish}::QUIET", 0.05)
      out = slow_output(0.02)
      got = []
      old = %w[TERM HUP].to_h { |sig| [sig, Signal.trap(sig) { got << [sig, out.closed] }] }
      %w[TERM HUP].each do |sig|
        got.clear
        out = slow_output(0.02)
        sent = false
        hearing(->(_) { sent ||= Process.kill(sig, Process.pid) })
        s = stopped_recording('take.wav', out)
        expect { s.close }.to output(/still writing/).to_stderr
        expect(got).to eq([[sig, true]])
        expect(out.channel(0).length).to eq(16000)
      end
    ensure
      old&.each { |sig, h| Signal.trap(sig, h || 'DEFAULT') }
    end

    it 'gives up on an ffmpeg that takes nothing more or never ends, but not on a slow one' do
      stub_const("#{finish}::STUCK", 0.3)
      gate = Thread::Queue.new
      stuck = AudioRecordingKeepOutput.new
      stuck.define_singleton_method(:close) { gate.pop; super() }
      s = stopped_recording('/somewhere/stuck.wav', stuck)
      expect { s.close }.to output(%r{\A/somewhere/stuck\.wav may not be whole: given up \(ffmpeg got no further for 0\.3 s\) with 0:00 of 0:00 written\n\z}).to_stderr

      slow = slow_output(0.05)
      s = stopped_recording('slow.wav', slow, buffers: 14)
      expect { s.close }.not_to output.to_stderr
      expect(slow.channel(0).length).to eq(14 * 800)
    ensure
      gate << true
    end

    it 'says a failure at the end of the file, in recordings too' do
      s = new_session
      full = tmp_path('full.wav')
      File.symlink('/dev/full', full)
      s.record_audio(full, overwrite: true, frames: 4000)
      expect {
        6.times { s.process_buffer(800) }
        s.recordings.first.wait
      }.to output(/\ARecording to .*full\.wav failed, so the file isn't whole: .*No space left on device/).to_stderr
      expect(s.recordings.first.to_s).to match(/full\.wav \(0\.08333 s, peak .* dBFS; NOT WHOLE: .*No space left on device/)
    end

    it 'finishes recordings after a Ctrl-C earlier in the close' do
      out = slow_output(0.005)
      s = stopped_recording('take.wav', out)
      s.output.define_singleton_method(:end_stream) { raise Interrupt }
      expect { s.close }.to raise_error(Interrupt)
      expect(out.channel(0).length).to eq(16000)
    end

    it 'refuses a closed session before it starts an ffmpeg' do
      s = new_session
      s.close
      expect(MB::Sound).not_to receive(:file_output)
      expect { s.record_audio(tmp_path('x.wav')) }.to raise_error(IOError, /closed/)
    end

    it 'writes the whole file where a script ends without closing its own session' do
      path = tmp_path('own.wav')
      script = tmp_path('own.rb')
      File.write(script, <<~RUBY)
        require 'mb/sound'
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
        s.record_audio(ARGV[0])
        3600.times { s.process_buffer(800) }
        s.stop_recording
        2.times { s.process_buffer(800) }
      RUBY
      out, status = Open3.capture2e('timeout', '-k', '1', '60', RbConfig.ruby, "-I#{File.expand_path('../../../../../lib', __dir__)}", script, path)
      expect([out, status.exitstatus]).to eq(['', 0])
      expect(MB::Sound.read(path)[0].length).to eq(3600 * 800)
    end
  end

  def render(session, frames, sizes)
    out = []
    left = frames
    sizes.cycle do |n|
      break if left <= 0
      n = [n, left].min
      out << session.process_buffer(n)[0].dup
      left -= n
    end
    SpecBuffers.join(out)
  end

  it 'records the master bus from the exact start frame to the exact stop frame at any buffer size' do
    [[800], [367, 368], [64], [1001, 13]].each do |sizes|
      s = new_session
      keep = AudioRecordingKeepOutput.new
      s.add(MB::Sound.noise.at(0.5), name: :noise, on: :now)
      s.record_audio('unused.flac', output: keep, start_time: 1/4r) # frame 24000
      s.stop_recording(start_time: 5/8r)                            # frame 60000
      mix = render(s, 96000, sizes)
      r = s.recordings.first
      r.wait

      expect(r.start_frame).to eq(24000)
      expect(r.stop_frame).to eq(60000)
      expect(r.frames).to eq(36000)
      expect(keep.closed).to eq(true)
      expect(keep.channel(0)).to eq(mix[24000...60000])
      expect(r.peak).to be_within(1e-6).of(keep.channel(0).abs.max)
      expect(s.journal.changes.map(&:kind)).to include(:record, :stop_record, :recorded)
    end
  end

  it 'writes a file whose length and level match the mix' do
    path = tmp_path('take.flac')
    s = new_session
    s.add(0.5.constant, name: :dc, on: :now)
    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.rec_audio(path) }.to output(/Recording the master bus to .*take\.flac/).to_stdout
    end
    render(s, 4800, [800])
    MB::Sound::Session.with_context(session: s) { MB::Sound.stop_rec_audio }
    render(s, 1600, [800])
    s.recordings.first.wait

    data = MB::Sound.read(path)
    expect(data.length).to eq(2)
    expect(data[0].length).to eq(4800)
    expect(data[0].max).to be_within(1e-4).of(0.25) # master gain 0.5
    expect(data[0].min).to be_within(1e-4).of(0.25)

    MB::Sound::Session.with_context(session: s) do
      expect { MB::Sound.rec_audio(path) }.to raise_error(ArgumentError, /exists/)
    end
  end

  # (ux-friction-10: the maintainer's `rec_audio :clip, 8.bars` raised
  # "wrong number of arguments"; `stop` while recording stopped a player)
  describe 'a length, and what stops a recording' do
    it 'records frames for a length and stops by itself, at any buffer size' do
      [[800], [367, 368]].each do |sizes|
        s = new_session
        keep = AudioRecordingKeepOutput.new
        s.add(MB::Sound.noise.at(0.5), name: :noise, on: :now)
        s.record_audio('unused.flac', output: keep, start_time: 1/4r, frames: 12000)
        mix = render(s, 48000, sizes)
        r = s.recordings.first
        r.wait
        expect([r.start_frame, r.stop_frame, r.frames]).to eq([24000, 36000, 12000])
        expect(keep.channel(0)).to eq(mix[24000...36000])
        expect(s.recording_audio).to be_empty
      end
    end

    it 'takes rec_audio path, length in either order, and points other arguments at capture_audio and rec' do
      path = tmp_path('take.flac')
      s = new_session
      s.add(0.5.constant, name: :dc, on: :now)
      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.rec_audio(1.n16, path) }.to output(%r{Recording the master bus to .*take\.flac\e\[0m for 1\.n16 \(stop_rec_audio stops it sooner\)}).to_stdout
      end
      render(s, 24000, [800])
      s.recordings.first.wait
      expect(MB::Sound.read(path)[0].length).to eq(6000) # a sixteenth at 120 BPM

      MB::Sound::Session.with_context(session: s) do
        e = (MB::Sound.rec_audio(:clip, 8.bars) rescue $!)
        expect(e.message).to eq("rec_audio records the master bus to a file: rec_audio 'take.flac', rec_audio 'take.flac', 8.bars (stops by itself), " \
                                'or rec_audio 8.bars (a timestamped file); got :clip, 8.bars.  For a Sample to play, reverse, or put on the keys: ' \
                                'cap = capture_audio(8.bars), then cap.sample once it is done; MIDI into a clip on a track is rec :clip, 8')
        expect { MB::Sound.rec_audio(4) }.to raise_error(ArgumentError, /rec_audio 4\.bars \(a timestamped file\); got 4\..*capture_audio\(4\.bars\).*; MIDI recording is rec 4\z/)
      end
    end

    it 'says after a stop of players that the recording goes on, and points stop :rec at stop_rec_audio' do
      s = new_session
      keep = AudioRecordingKeepOutput.new
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.bg(:dc, 0.5.constant, on: :now)
        s.record_audio('/somewhere/take.flac', output: keep)
      end
      render(s, 1600, [800])
      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.stop }.to output(/\AStill recording the master bus to take\.flac: stop stops players; stop_rec_audio stops the recording\n\z/).to_stderr
        expect { MB::Sound.stop(:rec) }.to output(/No background player :rec is playing \(.*\); stop_rec_audio stops the recording of the master bus to take\.flac\n/).to_stderr
        MB::Sound.stop_rec_audio
      end
      render(s, 800, [800])
      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.stop(:audio) }.to output(/; stop_rec_audio stops a recording of the master bus \(none is running\)\n/).to_stderr
        expect { MB::Sound.stop }.not_to output.to_stderr
      end
    end

    it 'names stop_rec_audio for the stop words that are no commands and for unrec_audio (Help::Opposites)' do
      %w[stop_rec stop_recording stop_audio unrec_audio].each do |word|
        e = (MB::Sound.module_eval(word) rescue $!)
        expect(MB::Sound::ErrorFormat.summary(e)).to include('did you mean stop_rec_audio (stops recording the master bus'), word
      end
      expect(MB::Sound::ErrorFormat.summary((MB::Sound.module_eval('unrec') rescue $!))).to include('did you mean undo (a MIDI rec that has not landed')
    end
  end

  it 'writes nothing while a take replays, but still makes the change' do
    s = new_session
    c = MB::Sound::Session.with_perform(session: s, source: :replay) { s.record_audio('/nonexistent/x.flac') }
    expect(c.entry.data[:replay]).to eq(true)
    expect(s.recordings).to be_empty
  end
end
