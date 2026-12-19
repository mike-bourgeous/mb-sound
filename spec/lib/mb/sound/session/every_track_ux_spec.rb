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
