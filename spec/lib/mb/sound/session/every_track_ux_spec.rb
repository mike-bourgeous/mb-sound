# The UX test of live knobs M1b (every track a container, `with` on library
# entries): one example per bug and friction item it found, each failing
# before its fix.
RSpec.describe('every track a container: the M1b UX fixes', :aggregate_failures) do
  UX_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)
  UX_BEAT = MB::Sound.grid(16, kick: 'x...x...x...x...', snare: '....x.......x...').loop.named(:beat)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(size: 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size)
    @sessions << s
    s
  end

  def run(s, code)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.module_eval(code)
    }
  end

  # What `ruby x` prints, as a String.
  def printed(s, code)
    out = StringIO.new
    old = $stdout
    $stdout = out
    run(s, code)
    out.string
  ensure
    $stdout = old
  end

  # Plays a kit track and runs +steps+ ([[seconds, code], ...]) at their
  # times; the left channel to +length+ seconds.
  def kit_render(steps, length)
    s = session
    run(s, 'track :drums, UX_BEAT, L.kit.tr909; bg :drums, UX_BEAT')
    said = steps.map { |t, code|
      s.process_buffer while s.frame < 48000 * t
      run(s, code)
    }
    s.process_buffer while s.frame < 48000 * length
    [Numo::DFloat.cast(s.output.captured[0])[0...(48000 * length)], said]
  end

  describe 'bugs' do
    it '1: an unnamed inner cell written with update! is named as not saved, in the set and by update!' do
      s = session
      run(s, 'track :bass, UX_RIFF, L.inst.house_bass')
      run(s, 'design :bass; bg :bass, UX_RIFF')
      4.times { s.process_buffer }
      run(s, 'turn :"bass/lp4/drive", 6.db')
      s.process_buffer
      expect(run(s, 'update! :bass')).to include('lp4/drive: an unnamed node of a library instrument, not saved with a set')
      text = nil
      expect { text = MB::Sound::GraphIO.dump(s.arrangement) }.to output(/lp4\/drive.*isn't saved at 6\.db/).to_stderr
      expect(text).to include(%q{# WARNING(graph-io): track :bass: :"bass/lp4/drive" (an unnamed node's parameter) isn't saved at 6.db})
    end

    it '2: ruby :name on a designed kit prints its line and turns, Ruby that runs' do
      s = session
      run(s, 'track :drums, UX_BEAT, L.kit.tr909; bg :drums, UX_BEAT')
      s.process_buffer
      run(s, 'turn :"drums/kick/decay", 0.3; update! :drums')
      run(s, 'design :drums')
      s.process_buffer
      text = printed(s, 'ruby :drums')
      expect(text).to include('track :drums, beat, L.kit.tr909.with(kick: { decay: 0.3 })')
      expect(text).not_to include('kick/tune =')
    end

    it '3: ruby :name on a library track prints its live edits as turn lines' do
      s = session
      run(s, 'track :drums, UX_BEAT, L.kit.tr909; bg :drums, UX_BEAT')
      run(s, 'track :keys, UX_RIFF, L.inst.init.with(cutoff: 900.hz, filter: { drive: 6.db }); bg :keys, UX_RIFF')
      s.process_buffer
      run(s, 'turn :"drums/kick/decay", 0.3; turn :"drums/snare/snappy", 0.9')
      run(s, 'turn :"keys/cutoff", 2000.hz; turn :"keys/filter/drive", 3.db')
      s.process_buffer
      text = printed(s, 'ruby :drums')
      expect(text).to include("track :drums, beat, :tr909\n")
      expect(text).to include(%Q{turn :"drums/kick/decay", 0.3\nturn :"drums/snare/snappy", 0.9})
      text = printed(s, 'ruby :keys')
      expect(text).to include('L.inst.init.with(cutoff: 900.hz, filter: { drive: 6.0.db })').or include('L.inst.init.with(cutoff: 900.0, filter: { drive: 6.0.db })')
      expect(text).to include('turn :"keys/cutoff", 2000.hz')
      expect(text).to include('turn :"keys/filter/drive", 3.db')
    end

    it '7a: COMPARE and REVERT see a turn made in the same block' do
      s = session
      run(s, 'track :bass, UX_RIFF, L.inst.house_bass; bg :bass, UX_RIFF')
      4.times { s.process_buffer }
      k = s.knob_named(:"bass/cutoff")
      expect(run(s, 'turn :"bass/cutoff", 800.hz; compare :bass')).to include('1 edit at the definition')
      4.times { s.process_buffer }
      expect(k.value).to be_within(1e-9).of(200.0)
      expect(run(s, 'compare :bass')).to include('back to your edits')
      4.times { s.process_buffer }
      expect(k.value).to be_within(1e-9).of(800.0)
      expect(run(s, 'turn :"bass/cutoff", 600.hz; revert :bass')).to include('1 back to the definition')
      4.times { s.process_buffer }
      expect(k.value).to be_within(1e-9).of(200.0)
    end

    it '7b: COMPARE and REVERT of a kit tune rebuild it, queued or landed, so they are heard' do
      base, = kit_render([], 6)
      # (landed at the bar, then compared: before the fix the knob moved and
      # the kit played on tuned)
      landed, said = kit_render([[0.5, 'turn :"drums/tune", -2'], [2.5, 'compare :drums']], 6)
      expect(said[1]).to include('1 edit at the definition')
      expect((landed[(48000 * 4.5).to_i..] - base[(48000 * 4.5).to_i..]).abs.max).to be < 1e-6
      tuned, = kit_render([[0.5, 'turn :"drums/tune", -2']], 6)
      expect((tuned[(48000 * 4.5).to_i..] - base[(48000 * 4.5).to_i..]).abs.max).to be > 0.01

      # (queued for the bar: compare and revert see it)
      queued, said = kit_render([[0.5, 'turn :"drums/tune", -2'], [0.6, 'revert :"drums/tune"']], 6)
      expect(said[1]).to include('1 back to the definition')
      expect((queued[(48000 * 2.5).to_i..] - base[(48000 * 2.5).to_i..]).abs.max).to be < 1e-6
    end

    it '8: a set saved while a new instrument waits for its launch saves the knobs it lands with' do
      s = session
      run(s, 'track :bass, UX_RIFF, L.inst.house_bass; bg :bass, UX_RIFF')
      4.times { s.process_buffer }
      run(s, 'turn :"bass/cutoff", 500.hz')
      2.times { s.process_buffer }
      run(s, 'update! :bass')
      run(s, 'track :bass, UX_RIFF, L.inst.acid')
      k = s.knob_named(:"bass/cutoff")
      expect(k.value).to be_within(1e-9).of(500.0)
      text = MB::Sound::GraphIO.dump(s.arrangement)
      expect(text).to include('track :bass, riff, :acid')
      expect(text[/^knob :"bass\/cutoff".*$/]).to include('.at(300.0)')
    end

    it '4: refuses a with value past the knob range, naming the range' do
      expect { MB::Sound::L.inst.house_bass.with(cutoff: 300000.hz) }.to raise_error(ArgumentError, /cutoff goes 40\.hz\.\.2000\.hz/)
      expect { MB::Sound::L.kit.tr909.with(kick: { decay: 99 }) }.to raise_error(ArgumentError, /kick: \{ decay: 99 \}.*goes 0\.0001\.\.30/)
      expect { MB::Sound::L.kit.tr909.with(tune: -30) }.to raise_error(ArgumentError, /tune goes -24\.\.24/)
      expect(MB::Sound::L.inst.house_bass.with(cutoff: 300.hz).given).to include(:cutoff)
    end

    it '5: refuses a bare number for a kit voice' do
      expect { MB::Sound::L.kit.tr909.with(kick: 0.4) }.to raise_error(ArgumentError, /kick is a voice, which takes its settings as a Hash: kick: \{ level: 0.4 \}/)
    end

    it '6: a refused track leaves no knobs, container, or stand-in player' do
      s = session
      expect { run(s, 'track :x, UX_RIFF, L.inst.init.with(f: { drive: 6.db })') }.to raise_error(ArgumentError, /names f: \{ drive: \}/)
      expect(s.knobs.keys.grep(%r{\Ax/})).to eq([])
      expect(s.container?(:x)).to be_nil
      expect { run(s, 'bg :x, UX_RIFF') }.to raise_error(ArgumentError, /no track :x to play/)
      expect(s.players.keys).not_to include(:x)
    end
  end
end
