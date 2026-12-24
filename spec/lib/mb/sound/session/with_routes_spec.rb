# `with` paths (L.inst.x.with(env: { attack: 0.3 })) as routes and as the
# shortest ending of one: a path that is a route itself is always that
# route's, whichever the build adopts first, and an ending is placed as its
# full route would be (Session::Container#end_build).  Before, the first
# route adopted that a path ended took its value, so a saved set whose own
# envelope was turned didn't load, or loaded onto another knob (train 127).
RSpec.describe('with(...) paths: routes and endings', :aggregate_failures) do
  WITH_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions&.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2)
    (@sessions ||= []) << s
    s
  end

  def within(s, &block) = MB::Sound::Session.with_context(session: s, &block)

  def play(entry, s = session)
    within(s) { MB::Sound.track(:x, WITH_RIFF, entry); MB::Sound.bg(:x, WITH_RIFF) }
    3.times { s.process_buffer }
    s
  end

  def reload(s)
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'with_routes')
    l = session
    within(l) { MB::Sound::GraphIO.load(text, session: l); MB::Sound.bg(:x, WITH_RIFF) }
    3.times { l.process_buffer }
    l
  end

  # { path => [value, written, defined, the code's own number, range] } of
  # track :x's inner numbers.
  def cells(s)
    s.container?(:x).entries.each_with_object({}) { |(p, e), h|
      k = e.knob
      h[p.to_s] = [k.latest_value, k.cell.written, k.cell.defined, k.cell.base, k.range] if k&.cell&.literal?
    }
  end

  def lib = MB::Sound::L.inst

  it 'gives a path that is a route its value, though a longer route ends so' do
    c = cells(play(lib.house_bass.with(env: { attack: 0.3 })))
    expect(c['env/attack'].first(2)).to eq([0.3, 0.3])
    expect(c['lp4/cutoff/env/attack'].first(2)).to eq([0.001, 0.001])
  end

  it 'gives a path that is a route its value, though the panel holds the longer route' do
    c = cells(play(lib.ladder_lead.with(env: { decay: 0.7 })))
    expect(c['env/decay'].first(2)).to eq([0.7, 0.7])
  end

  it "gives a level's route its value, though a longer route ends so" do
    c = cells(play(lib.acid.with(mix: { 'accent_sweep.level': 0.5 })))
    expect(c['mix/accent_sweep.level'].first).to eq(0.5)
    expect(c['diode/cutoff/mix/accent_sweep.level'].first).to eq(4.2)
  end

  it 'places an ending as its full route: the same values, numbers, and ranges' do
    [0.3, 25].each do |v| # (25 s is past the attack's range, which widens)
      short = cells(play(lib.init.with(env: { attack: v })))
      full = cells(play(lib.init.with(filter: { cutoff: { env: { attack: v } } })))
      expect(short).to eq(full)
      expect(short['filter/cutoff/env/attack'].first).to eq(v)
    end
  end

  it 'places an ending as its full route on a track that plays another' do
    a, b = [{ env: { attack: 0.3 } }, { filter: { cutoff: { env: { attack: 0.3 } } } }].map { |given|
      s = play(lib.init)
      play(lib.init.with(**given), s)
      130.times { s.process_buffer } # (past the bar the new sound lands on)
      cells(s)
    }
    expect(a).to eq(b)
    expect(a['filter/cutoff/env/attack'].first).to eq(0.3)
  end

  it "keeps a knob's saved value over an ending's number, and lists no line" do
    s = play(lib.init.with(env: { attack: 0.3 }))
    within(s) { s.turn(:'x/filter/cutoff/env/attack', 0.21, smooth: 0) }
    s.process_buffer
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'with_routes').sub(/with\(filter: .*\)$/, 'with(env: { attack: 0.3 })')
    expect(text).to include('L.inst.init.with(env: { attack: 0.3 })').and include('written: 0.3')
    l = session
    within(l) { MB::Sound::GraphIO.load(text, session: l) }
    expect(l.container?(:x).mismatches).to eq([])
    v, written, = cells(l)['filter/cutoff/env/attack']
    expect(v).to be_within(1e-6).of(0.21)
    expect(written).to eq(0.3)
  end

  it "lists a saved line the ending's number doesn't match" do
    s = play(lib.init.with(env: { attack: 0.3 }))
    within(s) { s.turn(:'x/filter/cutoff/env/attack', 0.21, smooth: 0) }
    s.process_buffer
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'with_routes').sub(/with\(filter: .*\)$/, 'with(env: { attack: 0.4 })')
    l = session
    expect { within(l) { MB::Sound::GraphIO.load(text, session: l) } }.to output(/filter\/cutoff\/env\/attack/).to_stdout
    expect(l.container?(:x).mismatches.map(&:to_s)).to match([/saved where the code wrote 0\.3, and the code here writes 0\.4/])
    expect(cells(l)['filter/cutoff/env/attack'][1]).to eq(0.4)
  end

  it 'refuses an ending of two routes, naming both' do
    expect { play(lib.fm_ep.with(phase_mod: { 'tone.amount': 0.5 })) }
      .to raise_error(/names phase_mod: \{ tone\.amount: \}, the end of .* and of .*: give more of its route/)
  end

  it 'refuses an ending the panel holds, by its panel name' do
    expect { play(lib.init.with(env: { decay: 0.5 })) }.to raise_error(/which the panel's fdecay holds: give it by its panel name, with\(fdecay: 0\.5\)/)
  end

  it 'takes a value for a parameter written as a sum, and saves it' do
    s = play(lib.pulse_bass)
    k = s.knob_named(:'x/lp4/cutoff')
    within(s) { s.turn(k.name, 900, smooth: 0) }
    s.process_buffer
    expect(cells(reload(s))['lp4/cutoff'].first).to be_within(1e-6).of(900)
    given = cells(play(lib.pulse_bass.with(lp4: { cutoff: 700 })))['lp4/cutoff']
    expect(given.first(2)).to eq([700.0, 700.0])
  end

  it "turns no other route's knob by a path that is a route itself" do
    s = play(lib.scan_pad)
    # (env/release is the panel's release here, and so is the longer route's)
    expect(s.path_ending(:'x/env/release')).to be_nil
    expect(s.path_ending(:'x/scan/env/decay')).to eq(:'x/wavetable/scan/env/decay')
  end

  # { path => cell numbers } plus the track's line in the saved set.
  def sound(s) = [cells(s), MB::Sound::GraphIO.dump(s.arrangement, name: 'with_routes')[/^track.*/]]

  def swap(s, entry, blocks: 130) # (past the bar the new sound lands on)
    within(s) { MB::Sound.track(:x, WITH_RIFF, entry) }
    blocks.times { s.process_buffer }
    s
  end

  def heard(entry, frames: 24_000)
    s = session
    within(s) { MB::Sound.track(:x, WITH_RIFF, entry); MB::Sound.bg(:x, WITH_RIFF) }
    Numo::DFloat.hstack(Array.new(frames / 800) { s.process_buffer[0].dup })
  end

  it 'sounds the same by an ending as by its full route, from the first note' do
    a = heard(lib.init.with(env: { attack: 0.3 }))
    expect(a.abs.max).to be > 0.01
    expect(a).to eq(heard(lib.init.with(filter: { cutoff: { env: { attack: 0.3 } } })))
  end

  describe 'after another instrument' do
    it "forgets the old sound's routes: an ending finds the new one's, in turns and scenes" do
      s = session
      within(s) { MB::Sound.track(:x, WITH_RIFF) { |v| v.hz.saw * v.env(0.01, 0.1, 0.7, 0.2) * 0.3 }; MB::Sound.bg(:x) }
      3.times { s.process_buffer }
      expect(cells(s)).to include('env/attack')
      swap(s, lib.init)
      expect(cells(s)).not_to include('env/attack')
      within(s) { s.turn(:'x/env/attack', 0.2, smooth: 0); MB::Sound.scene(:b, x: WITH_RIFF, 'x/env/attack': 0.25) }
      s.process_buffer
      expect(cells(s)['filter/cutoff/env/attack'].first).to eq(0.2)
      expect(s.arrangement.scenes[:b].values.keys).to include(:'x/filter/cutoff/env/attack')
    end

    it "saves none of the old one's with" do
      s = play(lib.init.with(filter: { cutoff: { env: { attack: 0.3 } } }))
      swap(s, lib.house_bass)
      expect(sound(s).last).not_to include('filter')
      expect(cells(reload(s))).to eq(cells(s))
    end
  end

  describe 'a refused with' do
    {
      'an unknown path' => { env: { attack: 0.3 }, nothing: { here: 1 } },
      'an ending the panel holds' => { env: { attack: 0.3, decay: 0.5 } },
      'a full route and an unknown path' => { filter: { cutoff: { env: { attack: 0.3 } } }, nothing: { here: 1 } },
    }.each do |what, given|
      it "changes nothing, now or the next time the line runs: #{what}" do
        s = play(lib.init)
        was = sound(s)
        expect { swap(s, lib.init.with(**given), blocks: 3) }.to raise_error(/nothing was changed/)
        expect(sound(s)).to eq(was)
        expect(sound(swap(s, lib.init))).to eq(was)
      end
    end

    it 'changes nothing where a signal drives a path' do
      s = play(lib.ladder_lead)
      was = sound(s)
      expect { swap(s, lib.ladder_lead.with(env: { attack: 0.3 }, lp4: { cutoff: 900 }), blocks: 3) }.to raise_error(/which a signal drives in its code/)
      expect(sound(s)).to eq(was)
      expect(sound(swap(s, lib.ladder_lead))).to eq(was)
    end

    it 'leaves another instrument as it was, saved and loaded' do
      s = play(lib.house_bass)
      was = sound(s)
      expect { swap(s, lib.init.with(env: { attack: 0.3, decay: 0.5 }), blocks: 3) }.to raise_error(/nothing was changed/)
      expect(sound(s)).to eq(was)
      expect(cells(reload(s))).to eq(was.first)
    end
  end

  describe 'a tempo length' do
    it 'saves turned, and loads' do
      s = play(lib.house_bass)
      within(s) { s.turn(:'x/env/decay', 1.n8, smooth: 0) }
      s.process_buffer
      expect(sound(s).last).to include('with(env: { decay: 3.n16 })')
      expect(cells(reload(s))['env/decay'].first(2)).to eq([0.125, 0.1875])
    end

    it 'loads at any length, a triplet or between two where a fader left it' do
      { 1.n12 => 'at(1.n12)', (10 / 81r).n1 => 'at((10/81r).n1)' }.each do |v, text|
        s = play(lib.house_bass)
        within(s) { s.turn(:'x/env/decay', v, smooth: 0) }
        s.process_buffer
        expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'with_routes')).to include(text)
        expect(cells(reload(s))['env/decay'].first).to eq(v.whole_notes.to_f)
      end
    end

    it 'is a with value where the code wrote one, and only there' do
      expect(cells(play(lib.house_bass.with(env: { decay: 1.n8 })))['env/decay'].first(2)).to eq([0.125, 0.125])
      expect { play(lib.house_bass.with(env: { decay: 0.2 })) }.to raise_error(/takes lengths/)
      expect { play(lib.house_bass.with(env: { attack: 1.n8 })) }.to raise_error(/env: \{ attack: \} a tempo length \(1\.n8\); its code wrote a number/)
    end
  end

  describe 'undo of a new instrument' do
    { acid: :house_bass, house_bass: :acid, init: :ladder_lead }.each do |from, to|
      it "brings back #{from}'s numbers, units, and routes after #{to}, and redo #{to}'s" do
        s = play(lib.public_send(from))
        k = s.knob_named(:'x/cutoff')
        within(s) { s.turn(:'x/cutoff', 500, smooth: 0) } # (a turn made before it)
        s.process_buffer
        was = sound(s)
        line = k.spec.param
        swap(s, lib.public_send(to))
        now = sound(s)
        expect(now).not_to eq(was)
        within(s) { MB::Sound.undo }
        130.times { s.process_buffer }
        expect(sound(s)).to eq(was)
        expect(s.knob_named(:'x/cutoff').spec.param).to eq(line)
        expect(k.latest_value).to eq(500)
        expect(cells(reload(s))).to eq(was.first)
        within(s) { MB::Sound.redo! }
        130.times { s.process_buffer }
        expect(sound(s)).to eq(now)
      end
    end

    it 'takes seconds again where the undone sound had a tempo length' do
      s = swap(play(lib.acid), lib.house_bass)
      within(s) { MB::Sound.undo }
      130.times { s.process_buffer }
      within(s) { s.turn(:'x/env/decay', 0.5, smooth: 0) }
      s.process_buffer
      expect(cells(s)['env/decay'].first).to eq(0.5)
    end
  end

  it "names the panel's knob where a turned path is the panel's" do
    s = play(lib.scan_pad)
    expect { within(s) { s.turn(:'x/env/release', 0.9) } }.to raise_error(%r{:"x/env/release" is held by the panel's :"x/release"})
  end
end
