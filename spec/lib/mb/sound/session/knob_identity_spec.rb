# Where an inner knob's identity lives (K40, knobs fixes 3: C + E, decided
# on his delegation from the comparison of names and graph structure).
#
# C: an inner node's path is its route from the nearest name downstream
# (a node the code named, a kit voice, else the output) plus the
# parameters the route enters: `filter/cutoff/env/attack`, `kick/mix/...`.
# Typed paths may be the shortest unique ending of a route.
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

  # The {path => written number} of container +name+'s inner cells.
  def k40_cells(s, name)
    c = s.container?(name)
    c.entries.each_with_object({}) { |(p, e), h|
      k = e.knob
      next unless k&.cell&.literal? && k.cell.container.equal?(c)
      h[p.to_s] = k.cell.written
    }
  end

  describe 'C: paths route from names' do
    # (a five-voice kit, the shape of a shipped set's drums: a kit builds
    # the voices its clip has rows for)
    K40_KIT = proc { |c|
      MB::Sound.kit(c, clap: { weight: 0.45 }, seed: 5) {
        voice(:kick, tune: 78) { |h| (h.body(h.tune, decay: 0.3, sweep: 2.6) * 1.3 + h.click(0.25)).filter(:highpass, cutoff: 70, quality: 0.7).softclip(0.6, 1.0) }
        voice(:snare) { |h|
          (h.fm(820, ratio: 1.83, index: 3.0, decay: 0.07, index_decay: 0.02) * 0.7 + h.body(235, decay: 0.16, sweep: 1.4) * 0.8 +
            h.noise(decay: 0.22, highpass: 1500).filter(:lowpass, cutoff: 9000) * 0.5).softclip(0.5, 1.0)
        }
        voice(:clap, weight: 0.45) { |h| (h.body(196, decay: 0.24, sweep: 1.5) * 0.7 + h.noise(decay: 0.38, highpass: 1900).filter(:lowpass, cutoff: 10000) * 0.5).softclip(0.5, 1.0) * h.weight }
        voice(:rim) { |h| h.fm(1400, ratio: 2.41, index: 1.2, decay: 0.025, index_decay: 0.008) * 0.8 }
        voice(:hat, decay: 0.03) { |h| h.metal.filter(:highpass, cutoff: 9000).filter(:lowpass, cutoff: 13000) * h.env(h.decay) * 9 }
      }.at(4.8.db).at(-4.8.db)
    }

    def kit_cells(grid)
      s = k40_session
      k40_run(s) { track(:drums, &K40_KIT); bg :drums, grid }
      k40_cells(s, :drums)
    ensure
      s&.close
    end

    it 'names a kit voice\'s cells alike whichever voices a scene builds (kick alone, then every voice)' do
      kick = kit_cells(MB::Sound.grid(16, kick: 'X.........x.....'))
      all = kit_cells(MB::Sound.grid(16, kick: 'X...............', snare: '....X...........', clap: '........X.......', rim: '..x.............', hat: 'x.x.x.x.x.x.x.x.'))
      expect(kick).not_to be_empty
      expect(kick.keys).to all(start_with('kick/').or(start_with('kit/'))) # (the kit's accent and velocity curve)
      expect(kick).to include('kick/mix/resonator.level' => 1.3)
      expect(all.slice(*kick.keys)).to eq(kick)
      expect(all.keys.map { |k| k.split('/').first }.uniq.sort).to include('clap', 'kick', 'snare')
    end

    K40_FILTERED = proc { |v|
      f = v.env(0.01, 0.3, 0.2, 0.4)
      v.hz.saw.lp4(f.around(800.hz, 2.oct)).named('filter') * v.amp_env(0.02, 0.1, 0.7, 0.25) * 0.5
    }
    # (the same voice with a vibrato envelope written before the filter's)
    K40_VIBRATO = proc { |v|
      vib = v.env(0.5, 0.5, 1, 0.5)
      f = v.env(0.01, 0.3, 0.2, 0.4)
      (v.hz + vib * 3).tone.saw.lp4(f.around(800.hz, 2.oct)).named('filter') * v.amp_env(0.02, 0.1, 0.7, 0.25) * 0.5
    }

    def voice_cells(voice)
      s = k40_session
      k40_run(s) { track(:a, K40_RIFF, &voice); bg :a }
      k40_cells(s, :a)
    ensure
      s&.close
    end

    it 'keeps the filter envelope\'s paths when an envelope is written before it' do
      a = voice_cells(K40_FILTERED)
      b = voice_cells(K40_VIBRATO)
      expect(a).to include('filter/cutoff/env/attack' => 0.01, 'filter/cutoff/env.amount' => 2.0, 'amp_env/release' => 0.25)
      # (the oscillator is `tone.saw` there, so its wire into the filter
      # is named by its call, `filter/input/tone.level`; and no note restarts it, so
      # it has no start phase, nor what it does at one)
      same = a.keys - ['filter/input/saw.level', 'filter/saw/phase', 'filter/saw/retrigger', 'filter/saw/legato']
      expect(b.slice(*same)).to eq(a.slice(*same))
      expect(b).to include('filter/input/tone.level' => 1.0)
      expect(b).to include('filter/env/attack' => 0.5)
    end

    it 'gives a chain after a synth cells of its own where its words are the voice\'s' do
      s = k40_session
      k40_run(s) { track(:a, K40_RIFF) { |c| c.synth { |v| v.hz.saw.lp4(800) * v.amp_env(0.01, 0.1, 0.5, 0.2) }.lp4(3000) }; bg :a }
      expect(k40_cells(s, :a)).to include('lp4/cutoff' => 800, 'lp4[1]/cutoff' => 3000)
    ensure
      s&.close
    end

    it 'takes the shortest unique ending of a route, and lists the full routes when an ending is ambiguous' do
      s = k40_session
      k40_run(s) { track(:a, K40_RIFF, &K40_VIBRATO); bg :a }
      MB::Sound::Session.with_context(session: s) {
        s.turn(:"a/cutoff/env/attack", 0.05)
        expect { s.turn(:"a/env/attack", 0.2) }.to raise_error(ArgumentError) { |e|
          expect(e.message).to include(':"a/env/attack" could be', ':"a/filter/env/attack"', ':"a/filter/cutoff/env/attack"')
        }
        s.turn(:"a/amp_env/release", 0.4)
      }
      k40_run(s)
      expect(s.knobs[:"a/filter/cutoff/env/attack"].value).to eq(0.05)
      expect(s.knobs[:"a/filter/env/attack"].value).to eq(0.5)
      expect(s.knobs[:"a/amp_env/release"].value).to eq(0.4)
    ensure
      s&.close
    end

    it 'loads a set saved before format 37 by the old rule, each cell taking its route\'s path' do
      s = k40_session
      k40_run(s) { track(:a, K40_RIFF, &K40_VIBRATO); bg :a }
      MB::Sound::Session.with_context(session: s) { s.turn(:"a/filter/cutoff/env/attack", 0.05) }
      k40_run(s)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'k40_old')
      s.close
      # (as format 36 wrote it: the filter's envelope was the second env
      # the code called, `env[1]`; no written:)
      old = text.sub(/^graph \d+,/, 'graph 36,').gsub(/, written: [\d.e+-]+$/, '').gsub('a/filter/cutoff/env/attack', 'a/env[1]/attack')
      expect(old).to include('knob :"a/env[1]/attack"')
      k40_load(old) do |l|
        expect(l.knobs[:"a/filter/cutoff/env/attack"].value).to eq(0.05)
        expect(l.knobs[:"a/filter/env/attack"].value).to eq(0.5)
        expect(l.knobs.key?(:"a/env[1]/attack")).to eq(false)
        again = MB::Sound::GraphIO.dump(l.arrangement, name: 'k40_old')
        expect(again).to include('knob :"a/filter/cutoff/env/attack"')
        expect(again).to match(/^graph #{MB::Sound::GraphIO::FORMAT},/)
      end
    ensure
      s&.close
    end
  end

  describe 'K18: the init voice\'s oscillator levels' do
    it 'gives each oscillator its own level, and loads a set before format 37 with the old mix knob as the two levels' do
      s = k40_session
      k40_run(s) { track :lead, K40_RIFF, :init; bg :lead }
      expect(s.knobs[:"lead/level1"].value).to eq(0.5)
      expect(s.knobs[:"lead/level2"].value).to eq(0.5)
      expect(s.knobs.key?(:"lead/mix")).to eq(false)
      expect(k40_cells(s, :lead)).to include('filter/input/osc1.level' => 1.0, 'filter/input/osc2.level' => 1.0)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'k18')
      s.close
      old = text.sub(/^graph \d+,/, 'graph 36,')
                .gsub(/^knob :"lead\/level[12]".*\n/, '')
                .sub("\n\n", "\nknob :\"lead/mix\", (0.0..1.0).at(0.8), description: \"OSC1 0 .. OSC2 1\"\n\n")
      expect(old).to include('knob :"lead/mix"')
      k40_load(old) do |l|
        expect(l.knobs[:"lead/level1"].value).to be_within(1e-12).of(0.2)
        expect(l.knobs[:"lead/level2"].value).to be_within(1e-12).of(0.8)
        expect(l.knobs.key?(:"lead/mix")).to eq(false)
      end
    ensure
      s&.close
    end
  end
end
