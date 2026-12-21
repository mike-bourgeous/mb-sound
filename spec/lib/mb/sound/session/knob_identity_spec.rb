# Where an inner knob's identity lives (K40, knobs fixes 3: C + E, decided
# on his delegation from the comparison of names and graph structure).
#
# E: a set's knob line for a track's inner cell carries the number the code
# wrote at its path (`written:`); a load whose code writes another number
# there lists the line and plays the code's number, so a saved value never
# lands silently on a node it wasn't turned on.
RSpec.describe('inner knob identity (K40)', :aggregate_failures) do
  K40_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  def k40_session(channels: 1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: channels, sleep: false), realtime: false, buffer_size: 512)
  end

  def k40_run(s, blocks = 4, &block)
    MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) } if block
    blocks.times { s.process_buffer }
  end

  # Loads set text +text+ into a fresh session, yielding the session after
  # a few blocks; closes it after.
  def k40_load(text, channels: 1)
    s = k40_session(channels: channels)
    MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(text, session: s) }
    4.times { s.process_buffer }
    yield s
  ensure
    s&.close
  end

  after { MB::Sound.rewind }

  describe 'E: knob lines carry what the code wrote' do
    def saved_text
      s = k40_session
      k40_run(s) {
        track(:a, K40_RIFF) { |v| v.hz.saw.lp4(300) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5 }
        bg :a
      }
      MB::Sound::Session.with_context(session: s) { s.turn(:"a/lp4/cutoff", 5000); s.turn(:"a/amp_env/release", 0.5) }
      k40_run(s)
      MB::Sound::GraphIO.dump(s.arrangement, name: 'k40_e')
    ensure
      s&.close
    end

    it 'writes the code\'s number on each inner knob line, and a reload applies the lines with nothing listed' do
      text = saved_text
      expect(text).to match(/^knob :"a\/lp4\/cutoff", .*written: 300\.0$/)
      expect(text).to match(/^knob :"a\/amp_env\/release", .*written: 0\.2$/)
      k40_load(text) do |s|
        expect(s.container?(:a).mismatches).to eq([])
        expect(s.knobs[:"a/lp4/cutoff"].value).to eq(5000)
        expect(s.knobs[:"a/amp_env/release"].value).to eq(0.5)
      end
    end

    it 'lists a line whose path the code now writes another number at, and plays the code\'s number' do
      text = saved_text.sub('lp4(300)', 'lp4(400)')
      out = nil
      k40_load(text) do |s|
        out = s.container?(:a).mismatches
        expect(out.map(&:path)).to eq([:"a/lp4/cutoff"])
        expect(out[0].to_s).to include('saved where the code wrote 300.hz', 'the code here writes 400.hz', 'turn :"a/lp4/cutoff", 5000.hz puts it back')
        expect(s.knobs[:"a/lp4/cutoff"].value).to eq(400)
        expect(s.knobs[:"a/lp4/cutoff"].cell.defined).to eq(400)
        expect(s.knobs[:"a/amp_env/release"].value).to eq(0.5)
      end
    end

    it 'loads a line without written: (a set before format 37) unchecked' do
      text = saved_text.gsub(/, written: [\d.e+-]+$/, '').sub('lp4(300)', 'lp4(400)')
      k40_load(text) do |s|
        expect(s.container?(:a).mismatches).to eq([])
        expect(s.knobs[:"a/lp4/cutoff"].value).to eq(5000)
      end
    end

    it 'refuses written: on a graph document\'s knob line' do
      expect {
        MB::Sound::GraphIO.parse("graph 37, kind: :graph\nknob :cut, (20.hz..20000.hz).at(800.hz), written: 300.0\n\n0.constant\n")
      }.to raise_error(MB::Sound::GraphIO::LoadError, /unknown knob option written/)
    end
  end
end
