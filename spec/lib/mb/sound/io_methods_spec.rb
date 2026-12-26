RSpec.describe(MB::Sound::IOMethods) do
  describe '#list' do
    it 'does not depend on yard' do
      if File.respond_to?(:relative_path)
        expect(File).not_to receive(:relative_path)
      end

      expect { MB::Sound.list }.to output(/synth0.flac/).to_stdout
    end
  end

  describe '#input' do
    it 'returns the same input when called twice with the same options' do
      o1 = MB::Sound.input(device: :null)
      o2 = MB::Sound.input(device: :null)
      expect(o1).to equal(o2)
    end

    it 'returns a different input when called with different options' do
      o1 = MB::Sound.input(channels: 7, device: :null)
      o2 = MB::Sound.input(channels: 6, device: :null)
      expect(o1).not_to equal(o2)
    end
  end

  describe '#close_outputs' do
    around(:each) do |ex|
      ENV['OUTPUT_TYPE'] = ':null'
      ex.run
    ensure
      ENV.delete('OUTPUT_TYPE')
    end

    it 'closes cached outputs so #output returns new ones' do
      o = MB::Sound.output
      expect(MB::Sound.output).to equal(o)

      MB::Sound.close_outputs
      expect(o).to be_closed
      expect(MB::Sound.output).not_to equal(o)
    end
  end

  describe '#output' do
    before(:each) {
      ENV['OUTPUT_TYPE'] = ':null'
    }

    after(:each) {
      ENV.delete('OUTPUT_TYPE')
    }

    it 'returns a working null output when ENV["OUTPUT_TYPE"] is :null' do
      o = MB::Sound.output
      expect(o).to be_a(MB::Sound::NullOutput)
      expect { o.write([Numo::SFloat.zeros(800)] * 2) }.not_to raise_error
      o.close
    end

    it 'returns a working PlotOutput when plot is set' do
      begin
        ENV['OUTPUT_TYPE'] = ':null'
        o = MB::Sound.output(plot: { plot: MB::Sound::Plot::Plotter.terminal.tap { |p| p.print = false } })
        expect(o).to be_a(MB::Sound::PlotOutput)
        expect(o.output).to be_a(MB::Sound::NullOutput)

        o.sleep = false
        expect { o.write([Numo::SFloat.zeros(800)] * 2) }.not_to raise_error

      ensure
        o&.close
      end
    end

    context 'with the :ffmpeg output type' do
      before(:each) {
        ENV.delete('OUTPUT_TYPE')
        stub_const('RUBY_PLATFORM', 'arm64-darwin24')
      }

      it 'plays float samples to the default audiotoolbox device' do
        expect(MB::Sound::FFMPEGOutput).to receive(:new)
          .with('default', sample_rate: 48000, channels: 2, buffer_size: nil, format: 'audiotoolbox', codec: 'pcm_f32le', realtime: true)
          .and_return(MB::Sound::NullOutput.new(channels: 2))

        o = MB::Sound.output(output_type: :ffmpeg)
        expect(o).to be_a(MB::Sound::BackgroundOutput)
        expect(o.output).to be_a(MB::Sound::NullOutput)
      ensure
        o&.close
      end

      it 'passes the device through as an audiotoolbox device index' do
        expect(MB::Sound::FFMPEGOutput).to receive(:new)
          .with('3', hash_including(format: 'audiotoolbox'))
          .and_return(MB::Sound::NullOutput.new(channels: 2))

        o = MB::Sound.output(output_type: :ffmpeg, device: 3)
      ensure
        o&.close
      end

      it 'uses ffmpeg pulse output on other platforms' do
        stub_const('RUBY_PLATFORM', 'x86_64-linux')
        expect(MB::Sound::FFMPEGOutput).to receive(:new)
          .with('default', hash_including(format: 'pulse', codec: 'pcm_f32le', realtime: true))
          .and_return(MB::Sound::NullOutput.new(channels: 2))

        o = MB::Sound.output(output_type: :ffmpeg, device: 'default', shared: false)
      ensure
        o&.close
      end

      it 'uses OUTPUT_FORMAT, OUTPUT_CODEC, and OUTPUT_DEVICE for other ffmpeg outputs' do
        ENV['OUTPUT_FORMAT'] = 'mpegts'
        ENV['OUTPUT_CODEC'] = 'aac'
        ENV['OUTPUT_DEVICE'] = 'udp://127.0.0.1:1234'
        expect(MB::Sound::FFMPEGOutput).to receive(:new)
          .with('udp://127.0.0.1:1234', hash_including(format: 'mpegts', codec: 'aac', realtime: true))
          .and_return(MB::Sound::NullOutput.new(channels: 2))

        o = MB::Sound.output(output_type: :ffmpeg, shared: false)
        expect(o).to be_a(MB::Sound::BackgroundOutput)
      ensure
        ENV.delete('OUTPUT_FORMAT')
        ENV.delete('OUTPUT_CODEC')
        ENV.delete('OUTPUT_DEVICE')
        o&.close
      end
    end
  end

  describe '#detect_output' do
    around(:each) do |ex|
      orig = ENV.delete('OUTPUT_TYPE')
      ex.run
    ensure
      ENV['OUTPUT_TYPE'] = orig if orig
    end

    ['arm64-darwin24', 'x86_64-linux'].each do |platform|
      it "uses the sound card on #{platform}" do
        stub_const('RUBY_PLATFORM', platform)
        expect(MB::Sound::Internal.detect_output).to eq(:device)
      end
    end

    it 'uses OUTPUT_TYPE' do
      ENV['OUTPUT_TYPE'] = ':ffmpeg'
      expect(MB::Sound::Internal.detect_output).to eq(:ffmpeg)
    end

    it 'rejects the removed JACK and ALSA output types' do
      [:jack_ffi, :jack, :alsa_pulse, :alsa].each do |type|
        expect { MB::Sound.output(output_type: type, shared: false) }.to raise_error(ArgumentError, /Unsupported output type.*use device, ffmpeg, or null/)
      end
    end
  end

  describe '#detect_input' do
    around(:each) do |ex|
      orig = ENV.delete('INPUT_TYPE')
      ex.run
    ensure
      orig ? ENV['INPUT_TYPE'] = orig : ENV.delete('INPUT_TYPE')
    end

    ['arm64-darwin24', 'x86_64-linux'].each do |platform|
      it "uses the sound card on #{platform}" do
        stub_const('RUBY_PLATFORM', platform)
        expect(MB::Sound::Internal.detect_input(nil)).to eq(:device)
      end
    end

    it 'uses the null input for a null device' do
      expect(MB::Sound::Internal.detect_input(:null)).to eq(:null)
    end

    it 'uses INPUT_TYPE' do
      ENV['INPUT_TYPE'] = 'null'
      expect(MB::Sound::Internal.detect_input(nil)).to eq(:null)
    end

    it 'rejects the removed JACK and ALSA input types' do
      ENV['INPUT_TYPE'] = 'alsa'
      expect { MB::Sound.input(channels: 1) }.to raise_error(ArgumentError, /Unsupported input type.*use device or null/)
    end
  end

  describe '#read' do
    it 'can read a sound file' do
      a = MB::Sound.read('sounds/sine/sine_100_1s_mono.flac')
      expect(a.length).to eq(1)
      expect(a[0].length).to eq(48000)
      expect(a[0].max).to be_between(0.4, 1.0)
    end

    it 'resamples to 48k' do
      a = MB::Sound.read('sounds/sine/sine_100_44k.flac')
      expect(a.length).to eq(1)
      expect(a[0].length).to eq(48000)
      expect(a[0].max).to be_between(0.4, 1.0)
    end

    it 'can read without resampling' do
      a = MB::Sound.read('sounds/sine/sine_100_44k.flac', sample_rate: nil)
      expect(a.length).to eq(1)
      expect(a[0].length).to eq(44100)
      expect(a[0].max).to be_between(0.4, 1.0)
    end

    it 'can read part of a sound file' do
      a = MB::Sound.read('sounds/sine/sine_100_1s_mono.flac', max_frames: 500)
      expect(a.length).to eq(1)
      expect(a[0].length).to eq(500)
    end
  end

  describe '#write' do

    context 'when writing to a file that does not yet exist' do
      let(:name) { tmp_path('sound_write_test.flac') }
      let(:data) { Numo::SFloat[0, 0.5, -0.5, 0] }

      it 'can write an array of NArrays to a sound file' do
        MB::Sound.write(name, [data], sample_rate: 48000)
        info = MB::Sound::FFMPEGInput.parse_info(name)
        expect(info[:streams][0][:duration_ts]).to eq(4)
      end

      it 'can write a raw NArray to a sound file' do
        MB::Sound.write(name, data, sample_rate: 48000)
        info = MB::Sound::FFMPEGInput.parse_info(name)
        expect(info[:streams][0][:duration_ts]).to eq(4)
      end

      it 'can write a Tone to a sound file' do
        MB::Sound.write(name, 100.hz.until(1), sample_rate: 48000)
        info = MB::Sound::FFMPEGInput.parse_info(name)
        expect(info[:streams][0][:duration_ts]).to eq(48000)
        expect(info[:streams][0][:channels]).to eq(1)
      end

      it 'can write multiple tones to a sound file' do
        MB::Sound.write(name, [100.hz.until(1), 200.hz.until(1)], sample_rate: 48000)
        info = MB::Sound::FFMPEGInput.parse_info(name)
        expect(info[:streams][0][:duration_ts]).to eq(48000)
        expect(info[:streams][0][:channels]).to eq(2)
      end

      pending 'can write a single signal graph node to a sound file'
      pending 'can write an array of signal graph nodes to a sound file'
    end

    context 'when overwrite is false (by default)' do
      it 'raises an error if the sound already exists' do
        name = tmp_path('sound_write_exists.flac')
        FileUtils.touch(name)
        allow(STDOUT).to receive(:write).with(/Not overwriting/)
        expect {
          MB::Sound.write(name, [Numo::SFloat[0, 0.1, -0.2, 0.3]], sample_rate: 48000)
        }.to raise_error(MB::Util::FileMethods::FileExistsError)
      end
    end

    context 'when overwrite is true' do
      it 'overwrites an existing file' do
        name = tmp_path('sound_write_exists.flac')

        FileUtils.touch(name)
        expect(File.size(name)).to eq(0)

        MB::Sound.write(name, [Numo::SFloat[0, 0.1, -0.2, 0.3]], sample_rate: 48000, overwrite: true)
        expect(File.size(name)).to be > 0
      end
    end

    context 'when overwrite is :prompt' do
      it 'asks before overwriting' do
        name = tmp_path('sound_write_exists.flac')
        FileUtils.touch(name)
        expect(STDIN).to receive(:readline).and_return('Y')
        allow(STDOUT).to receive(:write)
        MB::Sound.write(name, [Numo::SFloat.zeros(4)], overwrite: :prompt)
        expect(File.size(name)).to be > 0
      end

      it 'says the file exists and how to replace it where nobody can answer' do
        name = tmp_path('sound_write_exists.flac')
        FileUtils.touch(name)
        expect(STDIN).to receive(:readline).and_raise(EOFError, 'end of file reached')
        allow(STDOUT).to receive(:write)
        expect {
          MB::Sound.write(name, [Numo::SFloat.zeros(4)], overwrite: :prompt)
        }.to raise_error(MB::Sound::IOMethods::FileExists, "#{name} exists; add -f to replace it")
        expect(File.size(name)).to eq(0)
      end

      it 'raises an error if told not to overwrite' do
        name = tmp_path('sound_write_exists.flac')
        FileUtils.touch(name)
        expect(STDIN).to receive(:readline).and_return('N')
        allow(STDOUT).to receive(:write)
        expect {
          MB::Sound.write(name, [Numo::SFloat.zeros(4)], overwrite: :prompt)
        }.to raise_error(MB::Util::FileMethods::FileExistsError)
      end
    end
  end

  describe '#read of a file with nothing in it' do
    let(:whole) {
      name = tmp_path('whole.flac')
      MB::Sound.write(name, [Numo::SFloat.new(48000 * 3).rand * 0.5], overwrite: true)
      name
    }

    it 'says there is no audio in an empty file' do
      %w[flac wav].each do |ext|
        name = tmp_path("empty.#{ext}")
        FileUtils.touch(name)
        [-> { MB::Sound.read(name) }, -> { MB::Sound::Sample[name] }, -> { MB::Sound.file_input(name) }].each do |read|
          expect(&read).to raise_error(RuntimeError, /\A(No audio in|ffprobe can't read) .*empty\.#{ext}/)
        end
      end
    end

    it 'says there is no audio in a file of 0 samples' do
      name = tmp_path('none.flac')
      expect(system('ffmpeg', '-loglevel', '8', '-y', '-f', 'lavfi', '-i', 'anullsrc', '-t', '0', name)).to eq(true)
      expect { MB::Sound.read(name) }.to raise_error(RuntimeError, "No audio in #{name}")
    end

    it 'reads what an unfinished file has, which says no length' do
      bytes = File.binread(whole)
      # STREAMINFO's 36-bit count of samples, in bits 108-143 of the 34
      # bytes after the first block's header: 0, as ffmpeg leaves it until
      # it finishes
      (8 + 13..8 + 17).each { |i| bytes.setbyte(i, i == 8 + 13 ? bytes.getbyte(i) & 0xf0 : 0) }
      name = tmp_path('unfinished.flac')
      File.binwrite(name, bytes)
      expect(MB::Sound.file_input(name).tap(&:close).frames).to eq(0)
      expect(MB::Sound.read(name)).to eq(MB::Sound.read(whole))
    end

    it 'says what ffprobe says about a file that is no audio' do
      name = tmp_path('junk.wav')
      File.write(name, 'not a sound ' * 50)
      expect { MB::Sound.read(name) }.to raise_error(/can't read .*junk\.wav": Invalid data found/)
    end

    it 'says what ffmpeg says when a read fails' do
      input = MB::Sound.file_input(whole)
      log = input.instance_variable_get(:@log)
      input.read(1000)
      # (ffmpeg's own failure, which a limit on threads gives)
      allow(input.instance_variable_get(:@child)).to receive(:wait).and_wrap_original { |wait|
        wait.call
        File.write(log.path, "[af#0:0 @ 0x55d0] Error while opening: Resource temporarily unavailable\n")
        MB::Sound::Starter::Status.new(1, 245, nil)
      }
      expect { input.close }.to raise_error(/whole\.flac failed: Error while opening: Resource temporarily unavailable \(too many threads or processes/)
      expect(log.path).to be_nil
    end
  end

  describe '#file_input' do
    it 'can open a mono sound for reading' do
      begin
        input = MB::Sound.file_input('sounds/sine/sine_100_1s_mono.flac')
        expect(input.sample_rate).to eq(48000)
        expect(input.channels).to eq(1)
        expect(input).to respond_to(:read)
      ensure
        input&.close
      end
    end

    it 'can read without resampling' do
      begin
        input = MB::Sound.file_input('sounds/sine/sine_100_44k.flac', resample: nil)
        expect(input.frames).to eq(44100)
        expect(input.channels).to eq(1)
        expect(input.read(1).length).to eq(1)
      ensure
        input&.close
      end
    end

    it 'can resample when reading' do
      begin
        input = MB::Sound.file_input('sounds/sine/sine_100_44k.flac', resample: 75000)
        expect(input.sample_rate).to eq(75000)
        a = input.read(75000)
        expect(a.length).to eq(1)
        expect(a[0].length).to eq(75000)
        expect(a[0].max).to be_between(0.4, 1.0)
      ensure
        input&.close
      end
    end

    it 'returns graph-node-compatible objects' do
      begin
        input = MB::Sound.file_input('sounds/sine/sine_100_44k.flac')
        expect(input).to respond_to(:tee)
        expect(input).to respond_to(:sample)
        expect(input.sample(10000).max).to be_between(0.4, 1.0)
      ensure
        input&.close
      end
    end
  end

  describe '#file_output' do

    it 'can generate an audio file' do
      name = tmp_path('file_output_test.flac')

      begin
        output = MB::Sound.file_output(name, sample_rate: 32000, channels: 3)
        output.write([Numo::SFloat.zeros(127)] * 3)
      ensure
        output&.close
      end

      expect(File.readable?(name)).to eq(true)

      info = MB::Sound::FFMPEGInput.parse_info(name)
      expect(info[:streams][0][:duration_ts]).to eq(127)
      expect(info[:streams][0][:channels]).to eq(3)
      expect(info[:streams][0][:sample_rate]).to eq(32000)

      begin
        input = MB::Sound.file_input(name, resample: nil)
        expect(input.sample_rate).to eq(32000)
        data = input.read(10000)
        expect(data.length).to eq(3)
        expect(data[0].length).to eq(127)
      ensure
        input&.close
      end
    end

    context 'when overwrite is false (by default)' do
      it 'raises an error if the sound already exists' do
        name = tmp_path('file_output_exists.flac')
        FileUtils.touch(name)
        allow(STDOUT).to receive(:write).with(/Not overwriting/)
        expect {
          MB::Sound.file_output(name, channels: 2)
        }.to raise_error(MB::Util::FileMethods::FileExistsError)
      end
    end

    context 'when overwrite is true' do
      it 'overwrites an existing file' do
        name = tmp_path('file_output_exists.flac')

        FileUtils.touch(name)
        expect(File.size(name)).to eq(0)

        output = MB::Sound.file_output(name, sample_rate: 48000, channels: 1, overwrite: true)
        output.close
        expect(File.size(name)).to be > 0
      end
    end
  end
end
