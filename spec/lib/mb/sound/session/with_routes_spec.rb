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
    expect { play(lib.fm_ep.with(phase_mod: { 'tone.level': 0.5 })) }
      .to raise_error(/names phase_mod: \{ tone\.level: \}, the end of .* and of .*: give more of its route/)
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
end
