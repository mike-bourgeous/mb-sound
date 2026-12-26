require 'fileutils'

RSpec.describe MB::Sound::FFMPEGOutput do
  let(:test_data) {
    [
      Numo::SFloat[0, 0.5, -0.5, 0],
      Numo::SFloat[0, -0.75, 0.25, 0],
      Numo::SFloat[0, -0.25, 0.75, 0],
    ]
  }

  describe '#write' do
    ['flac', 'wav'].each do |format|
      context "when writing .#{format}" do
        it 'can write a file that can be read by FFMPEGInput' do
          name = tmp_path("test_out.#{format}")
          output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 44100, channels: 3)
          expect(output.filename).to include(name)
          output.write(test_data)
          expect(output.close.success?).to eq(true)

          expect(File.readable?(name)).to eq(true)
          expect(File.size(name)).to be > 0

          input = MB::Sound::FFMPEGInput.new(name)
          expect(input.sample_rate).to eq(44100)
          expect(input.channels).to eq(3)
          expect(input.frames).to eq(4)

          data = input.read(input.frames).map { |c|
            c.map { |v| v.round(3) }
          }

          expect(input.close.success?).to eq(true)

          expect(data).to eq(test_data)
        end
      end
    end

    context 'when realtime is true' do
      # Writes +seconds+ of silence in small buffers and returns the elapsed
      # time.  Output goes to /dev/null, which never blocks, so any waiting
      # comes from ffmpeg's input pacing.
      def time_writes(output, seconds)
        buf = [Numo::SFloat.zeros(2048)] * 2
        t = MB::U.clock_now
        (seconds * 48000 / 2048).ceil.times { output.write(buf) }
        MB::U.clock_now - t
      ensure
        output.close
      end

      it 'blocks writes at roughly playback speed' do
        output = MB::Sound::FFMPEGOutput.new('/dev/null', sample_rate: 48000, channels: 2, format: 'f32le', realtime: true)
        expect(time_writes(output, 2)).to be_between(1.5, 3)
      end

      it 'does not affect writes when false' do
        output = MB::Sound::FFMPEGOutput.new('/dev/null', sample_rate: 48000, channels: 2, format: 'f32le')
        expect(time_writes(output, 2)).to be < 1
      end
    end

    it 'says why ffmpeg quit, not only that the pipe broke' do
      name = tmp_path('test_out.flac')
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 48000, channels: 1, codec: 'no_such_codec')
      expect { 100.times { output.write([Numo::SFloat.zeros(48000)]) } }.to raise_error(RuntimeError, /test_out\.flac failed: .*no_such_codec/)
      expect(output.closed?).to eq(true)
      expect(output.close).to be_nil
    end

    it 'runs ffmpeg with few threads, whatever the number of cores' do
      skip 'counts threads in /proc' unless MB::Sound::ProcessStats.linux?
      output = MB::Sound::FFMPEGOutput.new(tmp_path('test_out.flac'), sample_rate: 48000, channels: 2)
      # (it starts them once it has read some seconds)
      20.times { output.write([Numo::SFloat.zeros(48000)] * 2) }
      dir = "/proc/#{output.instance_variable_get(:@child).pid}/task"
      deadline = MB::U.clock_now + 10
      sleep 0.01 until Dir.children(dir).length > 2 || MB::U.clock_now > deadline
      most = 0
      20.times { most = MB::M.max(most, Dir.children(dir).length); sleep 0.01 }
      expect(most).to be_between(3, 8)
    ensure
      output&.close
    end

    it 'can write a bare Numo::NArray if channel count is 1' do
      output = MB::Sound::FFMPEGOutput.new(tmp_path('test_out.flac'), sample_rate: 48000, channels: 1)
      expect { output.write(Numo::SFloat.zeros(100)) }.not_to raise_error
      expect(output.close.success?).to eq(true)
    end

    it 'raises an error if the wrong number of channels are given' do
      name = tmp_path("test_out.flac")
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 44100, channels: 2)
      expect {
        output.write(test_data)
      }.to raise_error(ArgumentError, /channel/)
    ensure
      output&.close
    end

    it 'raises an error if given a bare Numo::NArray for 2 channels' do
      name = tmp_path("test_out.flac")
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 44100, channels: 2)
      expect {
        output.write(Numo::SFloat.zeros(100))
      }.to raise_error(ArgumentError, /channel/)
    ensure
      output&.close
    end
  end

  describe '#initialize' do
    it 'can override the default format for an extension' do
      name = tmp_path('test_out.wav')
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 48000, channels: 1, format: 'flac')
      output.write(test_data[0..0])
      expect(output.close.success?).to eq(true)

      info = MB::Sound::FFMPEGInput.parse_info(name)
      expect(info[:format][:format_name]).to match(/flac/)
    end

    it 'can specify a bitrate' do
      name = tmp_path('test_out.ogg')
      data = [Numo::SFloat.zeros(48000).rand]
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 48000, channels: 1, bitrate: '32k')
      output.write(data)
      expect(output.close.success?).to eq(true)

      size32 = File.size(name)

      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 48000, channels: 1, bitrate: '128k')
      output.write(data)
      expect(output.close.success?).to eq(true)

      size128 = File.size(name)

      expect(size128).to be > size32
    end

    it 'defaults .wav files to 32-bit float' do
      name = tmp_path('test_out.wav')
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 48000, channels: 1)
      output.write(Numo::SFloat.zeros(48000))
      expect(output.close.success?).to eq(true)

      info = MB::Sound::FFMPEGInput.parse_info(name)
      expect(info[:streams][0][:bits_per_sample]).to eq(32)
      expect(info[:streams][0][:codec_name]).to eq('pcm_f32le')
    end

    it 'defaults .w64 files to 32-bit float' do
      name = tmp_path('test_out.w64')
      data = [Numo::SFloat[1.5, 1e-6, -1.25]]
      MB::Sound.write(name, data, sample_rate: 48000)
      expect(MB::Sound.read(name)[0]).to eq(data[0])
    end

    it 'accepts a different codec for .wav files' do
      name = tmp_path('test_out.wav')
      output = MB::Sound::FFMPEGOutput.new(name, sample_rate: 48000, channels: 1, codec: 'pcm_s16le')
      output.write(Numo::SFloat.zeros(48000))
      expect(output.close.success?).to eq(true)

      info = MB::Sound::FFMPEGInput.parse_info(name)
      expect(info[:streams][0][:bits_per_sample]).to eq(16)
      expect(info[:streams][0][:codec_name]).to eq('pcm_s16le')
    end

    it 'can store metadata in a .flac file' do
      name = tmp_path('test_out.flac')
      output = MB::Sound.file_output(name, channels: 1, metadata: { rspec: 'Was here', title: 'Headline' })
      output.write(Numo::SFloat.zeros(4800))
      expect(output.close.success?).to eq(true)

      metadata = {}
      _data = MB::Sound.read(name, metadata_out: metadata)
      expect(metadata).to include({ rspec: 'Was here', title: 'Headline' })
    end
  end
end
