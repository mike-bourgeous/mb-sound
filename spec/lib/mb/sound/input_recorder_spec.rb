# bin/record.rb's recorder (record-inputs-1): arming inputs, one file over
# pauses, and what a file can hold.  Reads made-up inputs, never a device.
RSpec.describe(MB::Sound::InputRecorder, :aggregate_failures) do
  # Inputs whose samples say which input and when: (input + 1) * 0.05, plus
  # a ramp over the frames read.
  let(:source_class) {
    Struct.new(:channels, :sample_rate, :frame) do
      def read(n)
        t = (Numo::SFloat.new(n).seq + frame) / 1_000_000.0
        self.frame += n
        Array.new(channels) { |i| t + (i + 1) * 0.05 }
      end

      def close = nil
    end
  }
  let(:folder) { File.dirname(tmp_path('x')) }
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }

  def recorder(channels, file = nil, **opts)
    source = source_class.new(channels, 48000, 0)
    described_class.new(file, source: source, folder: folder, ui: false, output: out, err: err, **opts).open_input
  end

  # The largest difference between two signals of one length.
  def difference(a, b)
    expect(a.length).to eq(b.length)
    (a - b).abs.max
  end

  def feed(rec, blocks, frames = 800)
    source = rec.instance_variable_get(:@source)
    blocks.times { rec.push(source.read(frames)) }
  end

  it 'pauses and resumes into one file, with nothing lost but the pause and a 5 ms fade at each side of it' do
    path = tmp_path('pause.wav')
    rec = recorder(4, path, arm: [2, 3])
    rec.act(:record)
    feed(rec, 3)
    rec.act(:record)
    expect(rec.state).to eq(:paused)
    feed(rec, 5)
    rec.act(:record)
    feed(rec, 2)
    written = rec.finish

    data = MB::Sound.read(path)
    expect(data.length).to eq(2)
    # (three blocks, the 240 frames of the fade out, two blocks)
    expect(data[0].length).to eq(3 * 800 + 240 + 2 * 800)
    ramp = ->(from, n, input) { (Numo::SFloat.new(n).seq + from) / 1_000_000.0 + input * 0.05 }
    [2, 3].each_with_index do |input, ch|
      expect(difference(data[ch][0...2400], ramp.(0, 2400, input))).to be < 1e-6
      fade = (Numo::SFloat.new(240).seq + 1) / 240
      expect(difference(data[ch][2400...2640], ramp.(2400, 240, input) * (1 - fade))).to be < 1e-6
      expect(difference(data[ch][2640...2880], ramp.(8 * 800, 240, input) * fade)).to be < 1e-6
      expect(difference(data[ch][2880..], ramp.(8 * 800 + 240, 1360, input))).to be < 1e-6
    end
    expect(written.pauses).to eq([2640 / 48000.0])
    expect(written.inputs).to eq([1, 2])
  end

  it 'records on without a gap when a pause is taken back before the next block' do
    path = tmp_path('quick.wav')
    rec = recorder(2, path)
    rec.act(:record)
    feed(rec, 1)
    2.times { rec.act(:record) }
    feed(rec, 1)
    expect(rec.finish.pauses).to be_empty
    expect(difference(MB::Sound.read(path)[0], (Numo::SFloat.new(1600).seq / 1_000_000.0) + 0.05)).to be < 1e-6
  end

  it 'arms inputs and pairs from the cursor, and keeps an open file to the inputs it started with' do
    rec = recorder(8)
    expect(rec.armed).to be_empty
    4.times { rec.act(:down) }
    rec.act(:arm_pair)
    expect(rec.armed).to eq([4, 5])
    rec.act(:down)
    rec.act(:arm)
    expect(rec.armed).to eq([4])
    rec.act(:arm_pair) # (one of the two: the pair is armed, not disarmed)
    expect(rec.armed).to eq([4, 5])
    rec.per_column = 4
    rec.act(:left)
    expect(rec.cursor).to eq(1)
    rec.act(:left)
    expect(rec.cursor).to eq(1)

    rec.act(:record)
    rec.act(:arm)
    expect(rec.armed).to eq([4, 5])
    expect(err.string).to include('s finishes it')
    feed(rec, 1)
    rec.act(:finish)
    rec.act(:arm)
    expect(rec.armed).to eq([1, 4, 5])
  end

  it 'names files by input, and never writes over one' do
    rec = recorder(16)
    rec.toggle([4, 5])
    names = Array.new(2) { rec.record; feed(rec, 1); rec.finish.path }
    expect(names.map { |n| File.basename(n) }).to all(match(/\Ain_5-6_\d{8}_\d{6}(_\d)?\.flac\z/))
    expect(names.uniq.length).to eq(2)

    rec.toggle([4, 5])
    rec.toggle((0..15).to_a)
    rec.record
    feed(rec, 1)
    path = rec.finish.path
    expect(File.basename(path)).to match(/\Ain_1-16_.*\.w64\z/)
    data = MB::Sound.read(path)
    expect(data.length).to eq(16)
    data.each_with_index { |c, i| expect(c[100]).to be_within(1e-6).of((1600 + 100) / 1_000_000.0 + (i + 1) * 0.05) }

    numbered = recorder(2, tmp_path('song.flac'))
    numbered.record
    numbered.finish
    numbered.record
    expect(File.basename(numbered.finish.path)).to eq('song_2.flac')
  end

  it 'refuses more than 8 channels in a .flac, before anything is recorded' do
    expect { recorder(16, tmp_path('all.flac'), arm: (1..9).to_a) }
      .to raise_error(MB::Sound::ScriptRunner::InputError, /8 channels at most \(9 are armed\): name a \.wav or \.w64/)
    expect(recorder(16, tmp_path('all.flac'), arm: (1..8).to_a).armed.length).to eq(8)
    expect { recorder(4, nil, arm: [5]) }.to raise_error(MB::Sound::ScriptRunner::InputError, /from 1 to 4/)
  end

  it 'keeps what the armed inputs played before anything was recorded' do
    rec = recorder(4)
    feed(rec, 6)
    rec.toggle([2])
    rec.act(:keep)
    f = rec.files.fetch(0)
    expect(File.basename(f.path)).to match(/\Ain_3_kept_/)
    expect(difference(MB::Sound.read(f.path)[0], (Numo::SFloat.new(4800).seq / 1_000_000.0) + 0.15)).to be < 1e-6
  end

  it 'keeps no more than its last seconds' do
    stub_const("#{described_class}::KEEP", 0.1)
    rec = recorder(1, nil, arm: [1])
    feed(rec, 20)
    rec.act(:keep)
    data = MB::Sound.read(rec.files[0].path)[0]
    expect(data.length).to be_between(4800, 5600)
    expect(data[-1]).to be_within(1e-6).of((16000 - 1) / 1_000_000.0 + 0.05)
  end

  it 'says when a file could not be written, and goes on' do
    rec = recorder(2, nil, arm: [1, 2])
    rec.record
    allow(rec.take.out).to receive(:write).and_raise(IOError, 'disk full')
    feed(rec, 2)
    expect(rec.finish).to be_nil
    expect(rec.files).to be_empty
    expect(err.string).to include('disk full')
    rec.record
    feed(rec, 1)
    expect(rec.finish.seconds).to be > 0
  end

  it 'reads input lists' do
    expect(described_class.parse_inputs('5,6')).to eq([5, 6])
    expect(described_class.parse_inputs('1-4, 9')).to eq([1, 2, 3, 4, 9])
    expect { described_class.parse_inputs('five') }.to raise_error(MB::Sound::ScriptRunner::InputError, /5,6 or 1-8/)
  end

  it "binds the recorder screen's keys only to its actions" do
    actions = MB::Sound::UI::Keys::RECORDER_SCREEN.entries.map(&:action).uniq
    expect(actions - described_class::ACTIONS).to be_empty
    expect(described_class::ACTIONS - actions).to be_empty
  end

  it 'keeps pairs together when inputs spill into more columns' do
    arrange = MB::Sound::UI::RecorderPanes::Inputs.method(:arrange)
    expect(arrange.(16, 78, 16)).to eq([1, 16, 1])
    expect(arrange.(16, 120, 40)).to eq([2, 8, 4])
    expect(arrange.(2, 200, 40)).to eq([1, 2, 4])
    (1..40).each { |n| [60, 120, 240].each { |w| expect(arrange.(n, w, 30)[1]).to be_even } }
  end

  describe 'the ports a name chooses' do
    before do
      allow(MB::Sound::Jack).to receive(:client_name).and_return('record')
      allow(MB::Sound::FastAudio).to receive(:jack_ports).and_return(
        ['Card A:monitor_FL', 'Card A:capture_1', 'Card A:capture_2', 'Card B:capture_1', 'record:out_1', 'Webcam:capture_MONO']
      )
    end

    it 'are the inputs of every card it matches, without what a card plays' do
      expect(MB::Sound::Jack.capture_ports('card')).to eq(['Card A:capture_1', 'Card A:capture_2', 'Card B:capture_1'])
      expect(MB::Sound::Jack.capture_ports('Card A:monitor')).to eq(['Card A:monitor_FL'])
      expect(MB::Sound::Jack.capture_ports).to eq(['Card A:capture_1', 'Card A:capture_2', 'Card B:capture_1', 'Webcam:capture_MONO'])
    end
  end
end
