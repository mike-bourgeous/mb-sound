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
