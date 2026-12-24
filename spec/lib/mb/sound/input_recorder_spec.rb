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

  def eventually(seconds = 10)
    d = MB::U.clock_now + seconds
    sleep 0.005 until (r = yield) || MB::U.clock_now > d
    expect(r).to be_truthy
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

  it 'gives keeps in quick succession files of their own' do
    rec = recorder(2, nil, arm: [1])
    feed(rec, 2)
    Array.new(4) { rec.keep(wait: false) }.each(&:join)
    expect(rec.files.map(&:path).uniq.length).to eq(4)
    expect(rec.files.map { |f| MB::Sound.read(f.path)[0].length }).to eq([1600] * 4)
    expect(rec.finishing).to be_empty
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
    feed(rec, 1)
    eventually { rec.take.error }
    feed(rec, 1) # (the block that finds the file gone)
    expect(rec.state).to eq(:ready)
    eventually { rec.failure }
    expect(rec.failure).to include('disk full')
    expect(rec.files).to be_empty
    expect(err.string).to include('broke off: disk full')
    rec.record
    feed(rec, 1)
    expect(rec.finish.seconds).to be > 0
  end

  it 'writes nothing while the sound card is away, then goes on in the same file with a fade' do
    path = tmp_path('away.wav')
    rec = recorder(2, path)
    source = rec.instance_variable_get(:@source)
    away = false
    source.define_singleton_method(:reconnect_needed?) { away }
    rec.act(:record)
    2.times { rec.send(:read_block) }
    away = true
    t = MB::U.clock_now
    3.times { rec.send(:read_block) }
    expect(MB::U.clock_now - t).to be > 0.045 # (as long as the audio would be: no racing ahead)
    expect(rec.away).to include('sound card away')
    away = false
    2.times { rec.send(:read_block) }
    expect(rec.away).to be_nil
    written = rec.finish
    expect(written.breaks).to eq([1600 / 48000.0])
    data = MB::Sound.read(path)[0]
    expect(data.length).to eq(4 * 800)
    fade = (Numo::SFloat.new(240).seq + 1) / 240
    expect(difference(data[1600...1840], ((Numo::SFloat.new(240).seq + 5 * 800) / 1_000_000.0 + 0.05) * fade)).to be < 1e-6
  end

  describe 'with JACK ports that come and go' do
    let(:there) { ['A:1', 'A:2', 'B:1', 'B:2'] }
    let(:links) { there.each_with_index.to_h { |p, i| ["record:in_#{i + 1}", p] } }
    let(:refuse) { [] }

    def ported(file = nil, **opts)
      rec = recorder(4, file, **opts)
      rec.instance_variable_get(:@source).define_singleton_method(:jack_ports) { Array.new(4) { |i| "record:in_#{i + 1}" } }
      rec.instance_variable_set(:@ports, there.dup)
      links
      rec
    end

    def look(rec) = rec.send(:read_block)

    before do
      stub_const("#{described_class}::PORT_CHECK", 0)
      allow(MB::Sound::Jack).to receive(:present) { |names| names & there }
      allow(MB::Sound::Jack).to receive(:connections) { |own| [links[own]].compact }
      allow(MB::Sound::Jack).to receive(:connect) { |(own), (port), **|
        next [] if refuse.include?(port)
        links[own] = port
        [port]
      }
    end

    it "leaves one card's recording alone while another is away" do
      path = tmp_path('one_card.wav')
      rec = ported(path, arm: [1, 2])
      rec.record
      2.times { look(rec) }
      gone = there.pop(2)
      %w[record:in_3 record:in_4].each { |l| links.delete(l) }
      2.times { look(rec) }
      expect(rec.away).to eq('inputs 3, 4 away')
      expect(rec.state).to eq(:recording)
      expect([rec.off?(0), rec.off?(2)]).to eq([false, true])
      there.concat(gone)
      2.times { look(rec) }
      expect(rec.away).to be_nil
      written = rec.finish
      expect(written.breaks).to be_empty
      expect(difference(MB::Sound.read(path)[0], Numo::SFloat.new(4800).seq / 1_000_000.0 + 0.05)).to be < 1e-6
    end

    it 'connects a card again that was gone only between two looks, and notes it in the file' do
      rec = ported(tmp_path('flicker.wav'), arm: [1])
      rec.record
      2.times { look(rec) }
      links.clear
      look(rec)
      expect(links['record:in_1']).to eq('A:1')
      expect(rec.finish.breaks).to eq([1600 / 48000.0])
    end

    it 'tries a refused connection again, and says the input is away until it works' do
      rec = ported
      links.delete('record:in_2')
      refuse << 'A:2'
      2.times { look(rec) }
      expect(rec.away).to eq('input 2 away')
      refuse.clear
      look(rec)
      expect(rec.away).to be_nil
    end

    it 'lets a connection taken away twice by hand stay away, and says so' do
      rec = ported
      links.delete('record:in_2')
      look(rec)
      expect(links['record:in_2']).to eq('A:2')
      links.delete('record:in_2')
      3.times { look(rec) }
      expect(links['record:in_2']).to be_nil
      expect(rec.away).to eq('input 2 away')
    end
  end

  it "doesn't take a double tap of q for leaving files behind" do
    rec = recorder(1)
    2.times { rec.act(:quit) }
    expect(rec.instance_variable_get(:@quit)).to eq(true)
    stub_const("#{described_class}::QUIT_WAIT", 0)
    rec.act(:quit)
    expect(rec.instance_variable_get(:@quit)).to eq(:now)
  end

  it 'takes back a resume no block has heard, without a click' do
    path = tmp_path('flutter.wav')
    rec = recorder(1, path)
    rec.act(:record)
    feed(rec, 1)
    rec.act(:record)
    feed(rec, 1)
    2.times { rec.act(:record) }
    feed(rec, 1)
    rec.act(:record)
    feed(rec, 1)
    rec.finish
    data = MB::Sound.read(path)[0]
    expect(data.length).to eq(800 + 240 + 800)
    expect(data[1039].abs).to be < 1e-6
    expect(data[1040].abs).to be < 0.001
  end

  it 'refuses names and folders it could not write, and k with nothing armed' do
    error = MB::Sound::ScriptRunner::InputError
    expect { described_class.new('take9', ui: false).run }.to raise_error(error, /take9 needs an ending/)
    expect { described_class.new('/no/such/folder/x.flac', ui: false).run }.to raise_error(error, %r{no folder /no/such/folder})
    expect { described_class.parse_inputs('8-1') }.to raise_error(error, /write 1-8/)
    rec = recorder(2)
    feed(rec, 1)
    rec.act(:keep)
    expect(rec.files).to be_empty
    expect(err.string).to include('no input is armed')
  end

  describe 'splitting by level' do
    # Two tones of 0.3 s with 0.8 s of near silence around them, on input 2.
    let(:audio) {
      x = Numo::SFloat.zeros(48000 * 3)
      t = Numo::SFloat.new(14400).seq
      x[38400...52800] = Numo::NMath.sin(t * 0.05) * 0.5
      x[91200...105600] = Numo::NMath.sin(t * 0.08) * 0.25
      x
    }

    def play(rec, frames = 800)
      quiet = Numo::SFloat.zeros(audio.length)
      (0...audio.length).step(frames) { |i| rec.push([quiet[i...(i + frames)], audio[i...(i + frames)]].map { |c| c[0...[frames, audio.length - i].min] }) }
    end

    def closed(rec) = rec.instance_variable_get(:@closing).each(&:join)

    it 'writes a numbered file for each sound, with its attack and tail, and listens on' do
      rec = recorder(2, tmp_path('organ.wav'), arm: [2], split: true)
      rec.act(:record)
      expect(rec).to be_listening
      play(rec)
      expect(rec).to be_listening
      rec.act(:finish)
      closed(rec)
      expect(rec.state).to eq(:ready)
      files = rec.files.sort_by(&:path)
      expect(files.map { |f| File.basename(f.path) }).to eq(%w[organ_01.wav organ_02.wav])
      files.zip([38400, 91200]).each do |f, at|
        data = MB::Sound.read(f.path)
        expect(data.length).to eq(1)
        # (50 ms before, 100 ms after, on a grid of 5 ms)
        expect(data[0].length).to be_within(480).of(2400 + 14400 + 4800)
        expect(difference(data[0], audio[(at - 2400)...(at - 2400 + data[0].length)])).to be < 1e-6
      end
    end

    it 'ends a sound still playing when it is stopped, and takes free numbers the next time' do
      rec = recorder(2, tmp_path('stop.wav'), arm: [2], split: true)
      2.times do
        rec.act(:record)
        rec.push([audio[38400...48000]] * 2)
        rec.act(:record)
      end
      closed(rec)
      expect(rec.files.map { |f| File.basename(f.path) }).to match_array(%w[stop_01.wav stop_02.wav])
      expect(rec.files.map(&:seconds)).to eq([0.2, 0.2])
    end

    it 'never writes over a file that was there, also after splitting is turned off' do
      path = tmp_path('old.wav')
      MB::Sound.write(path, [Numo::SFloat[0.1, 0.2, 0.3]], sample_rate: 48000)
      FileUtils.cp(path, path.sub('.wav', '_01.wav'))
      rec = recorder(2, path, arm: [2], split: true)
      expect(rec.next_name).to eq('old_02.wav')
      rec.act(:record)
      play(rec)
      rec.act(:finish)
      rec.act(:auto_split)
      rec.act(:record)
      feed(rec, 1)
      closed(rec)
      rec.finish
      expect(rec.files.map { |f| File.basename(f.path) }).to match_array(%w[old_02.wav old_03.wav old_2.wav])
      [path, path.sub('.wav', '_01.wav')].each { |f| expect(MB::Sound.read(f)[0].length).to eq(3) }

      asked = recorder(2, path, overwrite: true)
      asked.record
      feed(asked, 1)
      expect(asked.finish.path).to eq(path)
    end

    it 'stops listening when a sound could not be written, however short' do
      dir = File.join(folder, 'gone')
      Dir.mkdir(dir)
      rec = recorder(2, File.join(dir, 'x.wav'), arm: [2], split: true)
      rec.act(:record)
      Dir.rmdir(dir)
      play(rec)
      eventually { rec.failure }
      eventually { !rec.listening? }
      expect(rec.state).to eq(:ready)
      closed(rec)
    end

    it 'applies a new level at once, in the middle of a sound too, and keeps the lead of the next one' do
      rec = recorder(2, tmp_path('level.wav'), arm: [2], split: true)
      rec.act(:record)
      rec.push([audio[0...43200]] * 2)
      14.times { rec.act(:threshold_up) } # (to -8 dB: over the second tone's peak of -12)
      rec.push([audio[43200...86400]] * 2)
      rec.push([audio[86400..]] * 2)
      rec.act(:finish)
      closed(rec)
      expect(rec.files.length).to eq(1)
    end

    it 'counts sounds that wait for the disk after their end' do
      rec = recorder(2, tmp_path('slow.wav'), arm: [2], split: true)
      go = Queue.new
      allow(MB::Sound).to receive(:file_output).and_wrap_original { |m, *a, **o| go.pop; m.call(*a, **o) }
      rec.act(:record)
      play(rec)
      expect(rec).to be_listening
      expect(rec.behind).to be_within(0.03).of(2 * 0.45)
      2.times { go << true }
      closed(rec)
      expect(rec.behind).to eq(0)
    end

    it 'takes a name spelled another way for the same file' do
      rec = recorder(2, tmp_path('Same.wav'), arm: [2], split: true)
      rec.act(:record)
      rec.push([audio[0...48000]] * 2) # (in the middle of the first sound: its file isn't there yet)
      expect(rec.name_file(File.join(folder, '..', File.basename(folder), 'same.wav'))).to start_with('after this one: same_02.wav in ')
      rec.push([audio[48000..]] * 2)
      rec.act(:finish)
      closed(rec)
      expect(rec.files.map { |f| File.basename(f.path) }).to match_array(%w[Same_01.wav same_02.wav])
      expect(rec.files.sum { |f| MB::Sound.read(f.path)[0].length / 48000.0 }).to be_within(1e-6).of(rec.files.sum(&:seconds))
    end

    it 'forgets files that ended or broke off, and shows a name typed after a failure' do
      rec = recorder(2, nil, arm: [2], split: true)
      rec.act(:record)
      play(rec)
      closed(rec)
      rec.push([audio[38400...48000]] * 2)
      eventually { rec.take.out }
      allow(rec.take.out).to receive(:write).and_raise(IOError, 'disk full')
      rec.push([audio[43200...48000]] * 2)
      eventually { rec.take.error }
      rec.push([audio[43200...48000]] * 2)
      closed(rec)
      expect(rec.state).to eq(:ready)
      expect(rec.failed.length).to eq(1)
      expect(rec.behind).to eq(0)
      expect(rec.instance_variable_get(:@takes)).to be_empty
      expect(rec.name_file('jazz')).to start_with('jazz_01.flac in ')
    end

    it 'starts a new series under a typed name, while it listens' do
      rec = recorder(2, tmp_path('one.wav'), arm: [2], split: true)
      rec.act(:record)
      play(rec)
      expect(rec.name_file('jazz organ')).to start_with('jazz organ_01.flac in ')
      play(rec)
      rec.act(:finish)
      closed(rec)
      expect(rec.files.map { |f| File.basename(f.path) }).to match_array(['one_01.wav', 'one_02.wav', 'jazz organ_01.flac', 'jazz organ_02.flac'])
    end

    it 'changes the level between sounds, and turns splitting on only between files' do
      rec = recorder(2, nil, arm: [2])
      rec.act(:auto_split)
      expect(rec.split).to eq(true)
      7.times { rec.act(:threshold_up) }
      expect(rec.threshold).to eq(-29)
      rec.act(:record)
      play(rec)
      6.times { rec.act(:threshold_up) } # (-11 dB: under the first tone's peak, over the second's)
      play(rec)
      rec.act(:auto_split)
      expect(rec.split).to eq(true)
      rec.act(:finish)
      closed(rec)
      expect(rec.files.length).to eq(3)
      expect(rec.files.map { |f| File.basename(f.path) }).to all(match(/\Ain_2_\d+_\d+_0\d\.flac\z/))
    end
  end

  it 'names the next file from the screen, and refuses what it could not write' do
    rec = recorder(16, tmp_path('first.wav'), arm: [1, 2])
    expect(rec.name_file('bass v1.5')).to start_with('bass v1.5.flac in ')
    rec.record
    expect(rec.name_file('pad.wav')).to start_with('after this one: pad.wav in ')
    feed(rec, 1)
    expect(rec.finish.path).to eq(File.join(folder, 'bass v1.5.flac'))
    rec.record
    feed(rec, 1)
    expect(File.basename(rec.finish.path)).to eq('pad.wav')
    expect(rec.name_file('pad.wav')).to be_nil
    expect(rec.name_file('/no/such/x')).to be_nil
    expect(err.string).to match(/pad\.wav exists.*There is no folder/m)
    expect(rec.next_name).to eq('pad_2.wav')
    expect(rec.name_file(' ')).to match(/\Ain_1-2_/)
    rec.toggle((2..15).to_a)
    expect(rec.name_file('all')).to start_with('all.w64 in ')
  end

  it 'keeps the armed meters steady when the screen looks more often than audio comes' do
    rec = recorder(2, nil, arm: [1, 2])
    feed = MB::Sound::UI::BufferFeed.new(channels: 2, sample_rate: 48000)
    tone = Numo::SFloat.cast(Numo::NMath.sin(Numo::SFloat.new(8000).seq * 0.0054) * 0.5)
    levels = [[], []]
    (0...8000).step(800) do |at|
      block = [tone[at...(at + 800)]] * 2
      [rec, feed].each_with_index do |x, i|
        x.push(block)
        3.times { levels[i] << x.snapshot.master }
      end
    end
    levels.each { |l| l.drop(9).each { |m| expect(m.peak + m.rms).to all(be > -16) } }
    # (and falls when the sound stops, rather than holding or jumping)
    falling = Array.new(12) { rec.push([Numo::SFloat.zeros(800)] * 2); rec.snapshot.master.peak[0] }
    expect(falling.each_cons(2).map { |a, b| a - b }).to all(be_between(0.5, 3))
    rec.toggle([0, 1])
    expect(rec.snapshot.master).to be_nil
  end

  it 'keeps files in the last folder named, and never makes one' do
    sub = File.join(folder, 'samples')
    Dir.mkdir(sub)
    Dir.mkdir(File.join(folder, 'drums'))
    rec = recorder(2, tmp_path('start.wav'), arm: [1])
    take = -> { rec.record; feed(rec, 1); rec.finish.path }
    expect(take.()).to eq(File.join(folder, 'start.wav'))
    rec.name_file('samples/organ')
    expect(take.()).to eq(File.join(sub, 'organ.flac'))
    rec.name_file('jazz')
    expect(take.()).to eq(File.join(sub, 'jazz.flac'))
    rec.name_file('')
    expect(File.dirname(take.())).to eq(sub)
    expect(rec.name_file('../drums/')).to match(%r{\Ain_1_.* in .*/drums\z})
    expect(File.dirname(take.())).to eq(File.join(folder, 'drums'))
    rec.name_file('..')
    expect(File.dirname(take.())).to eq(folder)
    rec.name_file('samples') # (a bare name is a file's, folder or not)
    expect(take.()).to eq(File.join(folder, 'samples.flac'))
    expect(rec.name_file('nowhere/')).to be_nil
    expect(rec.name_file('nowhere/x')).to be_nil
    expect(err.string.scan('There is no folder').length).to eq(2)
    expect(rec.folder_text).to eq(folder)
    allow(Dir).to receive(:home).and_return(folder)
    rec.name_file('samples/')
    expect(rec.folder_text).to eq('~/samples')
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
    # (the screen does an action it has a method for itself, and never hands it on)
    expect(actions.select { |a| MB::Sound::UI::Tiles.method_defined?(a) }).to be_empty
  end

  it 'keeps pairs together when inputs spill into more columns' do
    arrange = MB::Sound::UI::RecorderPanes::Inputs.method(:arrange)
    expect(arrange.(16, 78, 16)).to eq([1, 16, 1])
    expect(arrange.(16, 120, 40)).to eq([2, 8, 4])
    expect(arrange.(2, 200, 40)).to eq([1, 2, 4])
    (1..40).each { |n| [60, 120, 240].each { |w| expect(arrange.(n, w, 30)[1]).to be_even } }
  end

  it 'shows what tells the inputs apart' do
    short = MB::Sound::UI::RecorderPanes::Inputs.method(:short)
    expect(short.(['Card A Pro:capture_AUX0', 'Card A Pro:capture_AUX1', 'Card B Pro:capture_AUX0'])).to eq(['A Pro:AUX0', 'A Pro:AUX1', 'B Pro:AUX0'])
    expect(short.(['Synth:capture_FL', 'Synth:capture_FR'])).to eq(%w[FL FR])
    expect(short.(['system:capture_1', 'system:capture_2'])).to eq(['', ''])
    expect(short.(['Synth:capture_MONO'])).to eq(['Synth:MONO'])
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
