require 'mb/sound/help'
# The UX test of live knobs M1b (every track a container, `with` on library
# entries): one example per bug and friction item it found, each failing
# before its fix.
RSpec.describe('every track a container: the M1b UX fixes', :aggregate_failures) do
  UXB_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop.named(:riff)
  UXB_BEAT = MB::Sound.grid(16, kick: 'x...x...x...x...', snare: '....x.......x...').loop.named(:beat)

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
    run(s, 'track :drums, UXB_BEAT, L.kit.tr909; bg :drums, UXB_BEAT')
    said = steps.map { |t, code|
      s.process_buffer while s.frame < 48000 * t
      run(s, code)
    }
    s.process_buffer while s.frame < 48000 * length
    [Numo::DFloat.cast(s.output.captured[0])[0...(48000 * length)], said]
  end

  describe 'bugs' do
    # (it was named as not saved, in the set and by update!; since live
    # knobs M3b values never go unsaved, his K16: the with takes it by its
    # path, and an edit over it is a knob line)
    it '1: an unnamed inner cell written with update! saves in the track\'s with, an edit over it as a knob line' do
      s = session
      run(s, 'track :bass, UXB_RIFF, L.inst.house_bass; bg :bass, UXB_RIFF')
      4.times { s.process_buffer }
      run(s, 'turn :"bass/lp4/drive", 6.db')
      s.process_buffer
      expect(run(s, 'update! :bass')).to eq('update! :bass: 1 parameter written into the definition')
      run(s, 'turn :"bass/lp4/drive", 3.db')
      s.process_buffer
      text = nil
      expect { text = MB::Sound::GraphIO.dump(s.arrangement) }.not_to output.to_stderr
      expect(text).not_to include('WARNING')
      expect(text).to match(/L\.inst\.house_bass\.with\(lp4: \{ drive: 1\.99526\d* \}\)|lp4: \{ drive: 6\.0\.db \}/)
      expect(text).to match(%r{^knob :"bass/lp4/drive", })

      s2 = session
      MB::Sound::GraphIO.load(text, session: s2)
      MB::Sound::Session.with_context(session: s2) { MB::Sound.bg(:bass, UXB_RIFF) }
      4.times { s2.process_buffer }
      k = s2.knob_named(:"bass/lp4/drive")
      expect(k.value).to be_within(1e-9).of(3.db.to_f)
      expect(k.cell.defined).to be_within(1e-9).of(6.db.to_f)
    end

    it '2: ruby :name on a designed kit prints its line and turns, Ruby that runs' do
      s = session
      run(s, 'track :drums, UXB_BEAT, L.kit.tr909; bg :drums, UXB_BEAT')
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
      run(s, 'track :drums, UXB_BEAT, L.kit.tr909; bg :drums, UXB_BEAT')
      run(s, 'track :keys, UXB_RIFF, L.inst.init.with(cutoff: 900.hz, filter: { drive: 6.db }); bg :keys, UXB_RIFF')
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
      run(s, 'track :bass, UXB_RIFF, L.inst.house_bass; bg :bass, UXB_RIFF')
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
      run(s, 'track :bass, UXB_RIFF, L.inst.house_bass; bg :bass, UXB_RIFF')
      4.times { s.process_buffer }
      run(s, 'turn :"bass/cutoff", 500.hz')
      2.times { s.process_buffer }
      run(s, 'update! :bass')
      run(s, 'track :bass, UXB_RIFF, L.inst.acid')
      # (the bass goes on at its own meanwhile)
      expect(s.heard_view { s.knob_named(:"bass/cutoff") }.value).to be_within(1e-9).of(500.0)
      expect(s.knob_named(:"bass/cutoff").value).to be_within(1e-9).of(300.0)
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
      expect { run(s, 'track :x, UXB_RIFF, L.inst.init.with(f: { drive: 6.db })') }.to raise_error(ArgumentError, /names f: \{ drive: \}/)
      expect(s.knobs.keys.grep(%r{\Ax/})).to eq([])
      expect(s.container?(:x)).to be_nil
      expect { run(s, 'bg :x, UXB_RIFF') }.to raise_error(ArgumentError, /no track :x to play/)
      expect(s.players.keys).not_to include(:x)
    end
  end

  describe 'friction' do
    it '1: help :with shows a library entry\'s with, help :compare every track' do
      with = MB::Sound::Help.page_for(:with).to_s
      expect(with).to include('Library::Entry')
      expect(with).not_to include('alias copy')
      expect(MB::Sound::Help.page_for(:compare).to_s).to include('any track, a kit or a genre patch too')
    end

    it '2: an entry with settings inspects as with' do
      expect(MB::Sound::L.inst.house_bass.with(cutoff: 300.hz).inspect).to include('L.inst.house_bass.with(cutoff: 300.hz)')
      expect(MB::Sound::L.kit.tr909.tune(-2).with(kick: { decay: 0.4 }).inspect).to include('L.kit.tr909.tune(-2).with(kick: { decay: 0.4 })')
    end

    it '4 and 7: a refused path names the kit voice it means, or design for inner parameters' do
      s = session
      run(s, 'track :drums, UXB_BEAT, L.kit.tr909; bg :drums, UXB_BEAT')
      run(s, 'track :bass, UXB_RIFF, L.inst.house_bass; bg :bass, UXB_RIFF')
      s.process_buffer
      expect { run(s, 'turn :"drums/hat/decay", 0.1') }.to raise_error(ArgumentError, %r{hat is closed_hat in a with, and its knobs are named so: :"drums/closed_hat/decay"})
      # (an inner parameter turns undesigned since live knobs M3b: a path
      # naming none suggests one that is)
      expect { run(s, 'turn :"bass/filter/drive", 6.db') }.to raise_error(ArgumentError, %r{knobs :bass, :all lists them\).*Did you mean\?\s+:"bass/lp4/drive"}m)
      run(s, 'turn :"bass/lp4/drive", 6.db')
      expect(s.knob_named(:"bass/lp4/drive").cell).not_to be_nil
    end

    it 'M3b: ruby :name on an undesigned track of code prints its definitions in place and turn lines for its edits' do
      s = session
      run(s, 'track(:raw, UXB_RIFF) { |midi| midi.synth { |v| v.hz.saw.lp4(800) * v.env(0.01, 0.1, 0.5, 0.2) } }; bg :raw, UXB_RIFF')
      4.times { s.process_buffer }
      run(s, 'turn :"raw/lp4/cutoff", 1200; update! :raw; turn :"raw/env/release", 0.4')
      4.times { s.process_buffer }
      text = printed(s, 'ruby :raw')
      expect(text).to include('lp4(1200)', 'env(0.01, 0.1, 0.5, 0.2)')
      expect(text).to include('turn :"raw/env/release", ')
      expect(text).not_to include('turn :"raw/lp4/cutoff"')
    end

    it 'M3b: a new instrument has inner numbers of its own where they share a path with the old one\'s, heard with it' do
      s = session
      run(s, 'track :bass, UXB_RIFF, L.inst.house_bass; bg :bass, UXB_RIFF')
      4.times { s.process_buffer }
      k = s.knob_named(:"bass/env/decay")
      old = k.value
      run(s, 'track :bass, UXB_RIFF, L.inst.acid')
      n = s.knob_named(:"bass/env/decay")
      expect(n.cell.written).not_to eq(old) # (the case: one path, two numbers)
      expect([n.value, n.cell.defined, n.edited?]).to eq([n.cell.written, n.cell.written, false])
      expect(s.heard_view { s.knob_named(:"bass/env/decay") }).to equal(k)
      expect(k.value).to eq(old) # (the playing build reads it until the launch point)
      s.process_buffer while s.frame < 48000 * 2.5 # (past the next bar)
      expect(s.heard_view { s.knob_named(:"bass/env/decay") }).to equal(n)
      expect([n.value, k.value]).to eq([n.cell.written, old])
    end

    it '8: knobs on a track with no panel says how to list its inner numbers' do
      s = session
      run(s, 'track(:raw, UXB_RIFF) { |midi| midi.synth { |v| v.hz.saw.lp4(800) * v.env(0.01, 0.1, 0.5, 0.2) } }')
      expect { run(s, 'knobs :raw') }.to raise_error(ArgumentError, /:raw: no panel knobs .*inner numbers: knobs :raw, :all/)
      all = run(s, 'knobs :raw, :all')
      expect(all.keys).to include(:"raw/lp4/cutoff", :"raw/env/attack")
      expect(run(s, 'knobs :all').keys).to include(:"raw/lp4/cutoff")
      expect(run(s, 'knobs').keys).not_to include(:"raw/lp4/cutoff")
      expect { run(s, 'knobs :raw, :every') }.to raise_error(ArgumentError, /no knob under :raw matches :every \(knobs :raw, :all lists them\)/)
    end

    it '9: a knob in Hz given semitones says the Hz they mean' do
      s = session
      run(s, 'track :drums, UXB_BEAT, L.kit.tr909; bg :drums, UXB_BEAT')
      s.process_buffer
      expect { run(s, 'turn :"drums/kick/tune", 3.st') }.to raise_error(MB::Sound::Param::Error, /3\.st from its 50\.hz is turn :"drums\/kick\/tune", 59\.46\.hz/)
      expect { run(s, 'turn :"drums/kick/tune", 3') }.to raise_error(MB::Sound::Param::Error, /it is in Hz: 3 semitones up from 50\.hz is 59\.46\.hz/)
    end

    it '10: a with naming a panel knob\'s node names the panel knob' do
      s = session
      expect { run(s, 'track :keys, UXB_RIFF, L.inst.init.with(amp_env: { attack: 0.1 })') }.to raise_error(ArgumentError, /the panel's attack holds: give it by its panel name, with\(attack: 0\.1\)/)
    end

    it '11: a kit tune turn says it rebuilds there' do
      s = session
      run(s, 'track :drums, UXB_BEAT, L.kit.tr909; bg :drums, UXB_BEAT')
      s.process_buffer
      expect(run(s, 'turn :"drums/tune", -2').to_s).to match(/lands .*; rebuilds :drums there/)
    end

    it '13: ruby :name on a track of your own code keeps its param lines in its block' do
      s = session
      run(s, 'track(:mine, UXB_RIFF) { |midi| cut = param(:cut, (100..5000).at(400)); midi.synth { |v| v.hz.saw.lp4(cut) * v.env(0.01, 0.1, 0.5, 0.2) } }; bg :mine, UXB_RIFF')
      s.process_buffer
      run(s, 'turn :"mine/cut", 900')
      s.process_buffer
      text = printed(s, 'ruby :mine')
      expect(text).to include("track :mine do |midi|\n  cut = param(:cut, (100..5000).at(900))\n  midi.synth { |v|")
      expect(text).not_to include('knob(:"mine/cut")')
    end

    it '6: a clip several tracks play is named for none of them' do
      s = session
      shared = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3).n8.loop
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:bass, shared, MB::Sound::L.inst.house_bass)
        MB::Sound.track(:keys, shared, MB::Sound::L.inst.init)
      }
      text = MB::Sound::GraphIO.dump(s.arrangement)
      expect(text).to include('track :bass, clip, :house_bass')
      expect(text).to include('track :keys, clip, :init')
    end
  end
end
