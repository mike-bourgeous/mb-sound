RSpec.describe(MB::Sound::Internal) do
  describe '.user_data_dir' do
    it 'joins its parts under the platform data directory' do
      dir = described_class.user_data_dir('takes', :tmp)
      if RbConfig::CONFIG['host_os'] =~ /darwin/
        expect(dir).to eq(File.join(Dir.home, 'Library', 'Application Support', 'mb-sound', 'takes', 'tmp'))
      else
        base = ENV['XDG_DATA_HOME'].to_s.empty? ? File.join(Dir.home, '.local', 'share') : ENV['XDG_DATA_HOME']
        expect(dir).to eq(File.join(base, 'mb-sound', 'takes', 'tmp'))
      end
    end

    it 'follows XDG_DATA_HOME off macOS', if: RbConfig::CONFIG['host_os'] !~ /darwin/ do
      old = ENV['XDG_DATA_HOME']
      ENV['XDG_DATA_HOME'] = '/x/data'
      ENV.delete('MB_SOUND_CHECKOUT_TMP') # (it moves takes; spec_helper sets it; EnvRestore puts it back)
      expect(described_class.user_data_dir('presets')).to eq('/x/data/mb-sound/presets')
      expect(MB::Sound::GraphIO.user_presets_dir).to eq('/x/data/mb-sound/presets') unless ENV['MB_SOUND_USER_PRESETS']
      expect(MB::Sound::Take.data_dir).to eq('/x/data/mb-sound/takes')
    ensure
      ENV['XDG_DATA_HOME'] = old
    end
  end

  describe '.checkout_dir and .scratch_dir' do
    # (the defaults, which MB_SOUND_CHECKOUT_TMP overrides for takes:
    # spec_helper sets it; EnvRestore puts it back)
    before { ENV.delete('MB_SOUND_CHECKOUT_TMP') }

    it 'names this checkout and its tmp/ when mb-sound runs from one (as the specs do)' do
      expect(described_class.checkout_dir).to eq(described_class::GEM_ROOT)
      expect(described_class.scratch_dir('debug')).to eq(File.join(described_class::GEM_ROOT, 'tmp', 'debug'))
      expect(MB::Sound::Take.tmp_dir).to eq(File.join(described_class::GEM_ROOT, 'tmp', 'takes'))
    end

    it 'uses the user data directory for an installed gem (no checkout)' do
      allow(described_class).to receive(:checkout_dir).and_return(nil)
      expect(described_class.scratch_dir('debug')).to eq(described_class.user_data_dir('tmp', 'debug'))
      expect(MB::Sound::Take.tmp_dir).to eq(described_class.user_data_dir('tmp', 'takes'))
    end

    it 'is nil without a Gemfile beside lib/ (an installed gem ships none)' do
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with(File.join(described_class::GEM_ROOT, 'Gemfile')).and_return(false)
      expect(described_class.checkout_dir).to be_nil
    end
  end

  # live-low-1: a held :low queue's per-burst dropout line
  describe '.device_note' do
    after { MB::Sound::UI.messages.clear }

    it 'is a dim note in the messages while a screen owns the terminal, else a warning' do
      expect { described_class.device_note('a device note') }.to output("a device note\n").to_stderr

      allow(MB::Sound::UI).to receive(:screen).and_return(double('screen', owns_terminal?: true))
      allow(MB::Sound::UI).to receive(:repl_thread?).and_return(false)
      MB::Sound::UI.messages.clear
      expect { 2.times { described_class.device_note('a device note') } }.not_to output.to_stderr
      e = MB::Sound::UI.messages.recent(1).first
      expect([e.text, e.severity, e.count]).to eq(['a device note', :note, 2])
    end
  end

  # Hardware test 2 of live knobs M4: `dropouts` raised EEXIST from
  # FileUtils.mkdir_p for tmp/dropout_probe, a folder that had held probes
  # for ten days (on a network mount), and worked when typed again.
  # FileUtils.mkdir_p raises when a mkdir says EEXIST and File.directory?
  # (any failed stat reads false) still says no; the stub stands in for
  # that stat.
  describe '.mkdir_p' do
    it 'makes a folder and its parents, and asks File.stat when a mkdir says one that read as missing exists' do
      base = File.dirname(tmp_path('mk/x'))
      FileUtils.mkdir_p(File.join(base, 'probe'))
      flaky = File.join(base, 'probe')
      allow(File).to receive(:directory?).and_call_original
      allow(File).to receive(:directory?).with(flaky).and_return(false)

      expect { FileUtils.mkdir_p(File.join(flaky, 'run-latency')) }.to raise_error(Errno::EEXIST) # (the premise)
      expect(described_class.mkdir_p(File.join(flaky, 'run-latency'))).to eq(File.join(flaky, 'run-latency'))
      expect(File.stat(File.join(flaky, 'run-latency')).directory?).to eq(true)
      expect(described_class.mkdir_p(File.join(base, 'a/b/c'))).to eq(File.join(base, 'a/b/c'))
      expect(Dir.exist?(File.join(base, 'a/b/c'))).to eq(true)

      File.write(File.join(base, 'file'), '')
      expect { described_class.mkdir_p(File.join(base, 'file')) }.to raise_error(Errno::EEXIST, /file is there but is not a directory/)
      expect { described_class.mkdir_p(File.join(base, 'file/sub')) }.to raise_error(SystemCallError)
    end

    it 'lets a latency probe start its files under a folder whose stat failed' do
      base = File.dirname(tmp_path('mk2/x'))
      FileUtils.mkdir_p(File.join(base, 'dropout_probe'))
      flaky = File.join(base, 'dropout_probe')
      allow(File).to receive(:directory?).and_call_original
      allow(File).to receive(:directory?).with(flaky).and_return(false)
      probe = MB::Sound::LatencyProbe.start(dir: File.join(flaky, 'console-latency'), memory: 4 << 20, memory_touch: 16_384, cpu_iterations: 2000)
      probe.stop
      expect(File.exist?(File.join(flaky, 'console-latency', 'seconds.csv'))).to eq(true)
    end
  end

  describe '.plain_copy' do
    let(:live) { Struct.new(:tempo).new(+'120') }

    it 'copies plain data without its hidden references, and freezes nothing it was given' do
      name = 'filter'.dup
      MB::Sound::GraphIO::FileGuard.register(name, live)
      list = [name, { 'k' => +'v' }, 1..2, :a, nil, 2.5]
      copy = described_class.plain_copy(list)
      expect(copy).to eq(list)
      expect(Ractor.shareable?(copy)).to eq(true)
      expect(copy[0].instance_variables).to eq([])
      expect([list, list[1], list[1]['k'], live, live.tempo].map(&:frozen?)).to all(eq(false))
    end

    it 'copies Data by its members' do
      box = MB::Sound::Plot::Graph::Box.new(title: MB::Sound::GraphIO::FileGuard.register(+'saw', live))
      copy = described_class.plain_copy(box)
      expect(copy).to eq(box)
      expect(Ractor.shareable?(copy)).to eq(true)
      expect(live).not_to be_frozen
    end

    it 'makes unit values again from their numbers, leaving what they were read from' do
      tone = 220.hz.saw
      range = (tone.period * 0.5)..tone.period
      copy = described_class.plain_copy(range)
      expect(copy).to eq(range)
      expect(described_class.plain_copy(tone.period)).to eq(tone.period)
      expect(described_class.plain_copy(3.n16)).to eq(3.n16)
      expect(described_class.plain_copy(3.n16).to_s).to eq(3.n16.to_s)
      expect(described_class.plain_copy(800.hz).frequency).to eq(800)
      expect(described_class.plain_copy(90.degrees)).to eq(90.degrees)
      expect(described_class.plain_copy(100.bpm)).to eq(100.bpm)
      expect(described_class.plain_copy(7.semitones)).to eq(7.semitones)
      expect([copy, 3.n16, 800.hz, 90.degrees].map { |x| Ractor.shareable?(described_class.plain_copy(x)) }).to all(eq(true))
      expect(tone).not_to be_frozen
    end

    it 'takes a Note, or a pitch that follows a tempo or a constant, at its frequency now' do
      c4 = MB::Sound::C4
      copy = described_class.plain_copy(c4..MB::Sound::C6)
      expect([copy.begin.frequency, copy.end.frequency]).to eq([c4.frequency, MB::Sound::C6.frequency])
      expect(Ractor.shareable?(copy)).to eq(true)
      expect(described_class.plain_copy(1.bar.hz).frequency).to eq(1.bar.hz.frequency)
      source = 100.constant
      expect(described_class.plain_copy(MB::Sound::Pitch.new(source, sample_rate: 96000))).to have_attributes(frequency: 100, sample_rate: 96000)
      expect([c4, source].map(&:frozen?)).to eq([false, false])
    end

    it 'keeps how a unit was written' do
      [150.cents, 1.octave, 7.semitones, 90.degrees, 0.25.cycles, 1.5.radians, 100.bpm, -6.db, 2.bars, 1.n8.triplet].each do |x|
        copy = described_class.plain_copy(x)
        expect(Ractor.shareable?(copy)).to eq(true), x.to_s
        expect([copy.class, copy.to_s, MB::Sound::Param.literal(copy)]).to eq([x.class, x.to_s, MB::Sound::Param.literal(x)])
      end
    end

    it 'refuses a live object, freezing nothing' do
      tone = 220.hz.saw
      [tone, [1, { a: tone }], 3.hz.lfo.seconds, 3.hz.lfo.cycles, MB::Sound::Pitch.new(3.hz.lfo), -> { tone }, live].each do |x|
        expect { described_class.plain_copy(x) }.to raise_error(TypeError, /not plain data/)
      end
      expect(tone).not_to be_frozen
      expect(live).not_to be_frozen
    end
  end
end
