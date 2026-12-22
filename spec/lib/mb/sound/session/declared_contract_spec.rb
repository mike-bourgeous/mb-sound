# Live knobs M5, the declaration contract (slice 2): families, options,
# envelope segments with their aliases, builder sections, and unison
# groups, each proved on one class end to end: declared, turned at the
# console, printed, saved, loaded, undone, and carried through a re-run, with
# no compile on the render thread and the render bit for bit what numbers
# written in the code give.
RSpec.describe('live knobs M5: the declaration contract', :aggregate_failures) do
  M5_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.named(:riff)

  M5_PATCHES = {
    lp4: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.lp4(800, resonance: 0.4) * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    segments: ->(c) {
      MB::Sound.synth(c, voices: 2) { |v|
        v.hz.saw.lp4(v.env([[1, 0.01], [0.3, 0.05], [0.8, 0.1], [0, 0.2]], release_at: 3) * 2000 + 200) * v.amp_env(0.01, 0.2, 0.5, 0.2)
      }
    },
    bank: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.filter_bank([300, 800, 2000], width: 2.0, gain: [1, 0.5, 0.25]) * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    unison: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(5, detune: 0.2) { |p| p.saw.lp4(900, resonance: 0.4) } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    apart: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4(600 + i * 300, resonance: 0.4) } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    flanger: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.flanger(:jet, depth: 0.8) },
  }.freeze

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
  def play(s, n) = n.times { s.process_buffer }
  def samples = Numo::DFloat.cast(@out.captured[0])

  # A Session playing patch +name+ on track :x for +blocks+ blocks.
  def playing(name, blocks: 6, patch: M5_PATCHES.fetch(name))
    s = session
    run(s) { track(:x, M5_RIFF, &patch); bg :x, M5_RIFF }
    play(s, blocks)
    s
  end

  def cells(s) = s.container?(:x).entries.filter_map { |p, e| [p, e.knob.latest_value] if e.knob&.cell }.to_h
  def dump(s) = MB::Sound::GraphIO.dump(s.arrangement, name: 'm5')

  # The set of +s+ loaded in a fresh Session, playing.
  def reloaded(text)
    l = session
    run(l) { MB::Sound::GraphIO.load(text, session: l) }
    run(l) { bg :x }
    play(l, 4)
    l
  end

  # Regions compiled and installations marked stale while the block runs.
  def replans
    count = 0
    allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    yield
    count
  end

  # What each kind turns: [patch, path, value, the value the cell holds,
  # what its printed code says, its saved line].
  M5_TURNS = {
    'an option (lp4 mode)' => [:lp4, 'lp4/mode', :hp4, 5.0, /lp4\(800, resonance: 0\.4, mode: :hp4\)/, /knob :"x\/lp4\/mode", :hp4, range: \[:lp4, .*\], .*written: :lp4$/],
    'a segment time' => [:segments, 'lp4/cutoff/env/segment[2]/time', 0.03, 0.03, /\[0\.8, 0\.03\]/, /segment\[2\]\/time", .*written: 0\.1$/],
    'a segment shape' => [:segments, 'lp4/cutoff/env/segment[1]/shape', :s, 1.0, /\[0\.3, 0\.05, nil, :s\]/, /segment\[1\]\/shape", :s, range: \[:exp, :s\], .*written: :exp$/],
    'an ADSR curve' => [:lp4, 'amp_env/segment[1]/curve', 30, 30.0, /amp_env\(0\.01, 0\.2, 0\.5, 0\.2, curve: \[12\.0, 30\.0, 40\.0\]/, /segment\[1\]\/curve", .*written: 60\.0$/],
    'a band' => [:bank, 'filter_bank/band[0]/frequency', 250.hz, 250.0, /filter_bank\(\[250, 800, 2000\]/, /band\[0\]\/frequency", .*written: 300\.0$/],
    'a unison group' => [:unison, 'unison/lp4/resonance', 0.7, 0.7, /lp4\(900, resonance: 0\.7\)/, /unison\/lp4\/resonance", .*written: 0\.4$/],
    'one copy of a unison' => [:unison, 'unison[3]/lp4/resonance', 0.1, 0.1, /^turn :"x\/unison\[3\]\/lp4\/resonance", 0\.1$/, /unison\[3\]\/lp4\/resonance", .*written: 0\.4$/],
    'a builder setting' => [:flanger, 'flanger/depth', 0.4, 0.4, /\.flanger\(:jet, depth: 0\.4\)/, /flanger\/depth", .*written: 0\.8$/],
    'a builder setting its preset gave' => [:flanger, 'flanger/rate', 0.5, 0.5, /\.flanger\(:jet, depth: 0\.8, rate: 0\.5\)/, /flanger\/rate", .*written: 0\.08$/],
  }.freeze

  M5_TURNS.each do |what, (patch, path, value, held, code, line)|
    it "#{what}: turned with no compile, heard, printed, saved, loaded, undone" do
      name = :"x/#{path}"
      plain = playing(patch, blocks: 22)
      still = samples
      was = cells(plain)[path.to_sym] || cells(plain)[path.sub(/\[\d\]/, '').to_sym]
      expect(was).not_to be_nil

      s = playing(patch)
      n = replans { run(s) { turn name, value }; play(s, 16) }
      expect(n).to eq(0)
      expect(s.knob_named(name).latest_value).to eq(held)
      from = 6 * 800
      expect(samples[0...from]).to eq(still[0...from])
      expect((samples[from..] - still[from..]).abs.max).to be > 1e-4

      expect(s.container?(:x).to_ruby).to match(code)
      text = dump(s)
      expect(text).to match(line)
      turned = cells(s)
      l = reloaded(text)
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to eq(turned)

      run(s) { undo }
      play(s, 3)
      expect(s.knob_named(name)&.latest_value || was).to eq(was)
      run(s) { redo! }
      play(s, 3)
      expect(s.knob_named(name).latest_value).to eq(held)
    end
  end

  describe 'aliases (his K62 a)' do
    it 'answers to segment names on an ADSR and to ADSR names on a list, one cell each' do
      s = playing(:segments)
      k = ->(p) { s.param_knob(:"x/#{p}") }
      expect(k.('amp_env/segment[0]/time')).to equal(k.('amp_env/attack'))
      expect(k.('amp_env/segment[1]/level')).to equal(k.('amp_env/sustain'))
      expect(k.('lp4/cutoff/env/attack')).to equal(k.('lp4/cutoff/env/segment[0]/time'))
      expect(k.('lp4/cutoff/env/decay')).to equal(k.('lp4/cutoff/env/segment[1]/time'))
      expect(k.('lp4/cutoff/env/sustain')).to equal(k.('lp4/cutoff/env/segment[2]/level'))
      expect(k.('lp4/cutoff/env/release')).to equal(k.('lp4/cutoff/env/segment[3]/time'))
      expect(s.container?(:x).entries.keys).not_to include(:'amp_env/segment[0]/time', :'lp4/cutoff/env/attack')
    end

    it 'has no decay on an attack-release list' do
      e = MB::Sound.env([[1, 0.01], [0, 0.5]], gate: 1.constant)
      expect(e.declared_aliases.keys).to contain_exactly(:attack, :sustain, :release)
      expect(e[:release].declaration.name).to eq(:'segment[1]/time')
    end
  end

  describe 'a unison' do
    it 'leaves a copy turned on its own where it is when the group turns, and revert hands it back' do
      s = playing(:unison)
      run(s) { turn :'x/unison[3]/lp4/resonance', 0.1 }
      play(s, 2)
      run(s) { turn :'x/unison/lp4/resonance', 0.6 }
      play(s, 2)
      expect(s.knob_named(:'x/unison[3]/lp4/resonance').latest_value).to eq(0.1)
      read = ->(i) {
        c = s.container?(:x)
        lp4s = c.synths.flat_map { |syn| syn.lane_graphs.flat_map { |g| c.keys_for(g.reverse) } }.select { |_, k| k == "unison[#{i}]/lp4" }
        lp4s.map { |n, _| n.declared_value(:resonance).then { |v| v.knob.joined_group || v.knob }.name }.uniq
      }
      expect(read.(2)).to eq([:'x/unison/lp4/resonance'])
      expect(read.(3)).to eq([:'x/unison[3]/lp4/resonance'])
      run(s) { revert :'x/unison[3]/lp4/resonance' }
      play(s, 4)
      expect(read.(3)).to eq([:'x/unison/lp4/resonance'])
      # (and stays with it: his next turn of the group moves every copy)
      run(s) { turn :'x/unison/lp4/resonance', 0.3 }
      play(s, 2)
      expect(s.knob_named(:'x/unison[3]/lp4/resonance').latest_value).to eq(0.3)
    end

    it 'sets nothing apart by looking a copy up' do
      s = playing(:unison)
      s.param_knob(:'x/unison[2]/lp4/resonance')
      run(s) { turn :'x/unison/lp4/resonance', 0.6 }
      play(s, 2)
      expect(s.knob_named(:'x/unison[2]/lp4/resonance').latest_value).to eq(0.6)
      expect(s.listed_knobs(:all).keys).not_to include(:'x/unison[2]/lp4/resonance')
      expect(dump(s)).not_to include('unison[2]')
    end

    it 'gives copies the code told apart a cell each, and keeps their numbers through a save' do
      s = playing(:apart)
      expect(cells(s)).to include('unison/lp4/cutoff': 600.0, 'unison[1]/lp4/cutoff': 900.0, 'unison[2]/lp4/cutoff': 1200.0, 'unison/lp4/resonance': 0.4)
      text = dump(s)
      l = reloaded(text)
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to include('unison[1]/lp4/cutoff': 900.0, 'unison[2]/lp4/cutoff': 1200.0)
    end
  end

  describe 'a builder section' do
    it 'names nothing inside the builder, and says why a setting it left out does not turn' do
      s = playing(:flanger, patch: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.flanger(:sweep) })
      expect(s.container?(:x).entries.keys.grep_v(/amp_env/)).to all(start_with('flanger/').or(match(/\Amix|saw/)))
      expect { run(s) { turn :'x/flanger/noise', 0.2 } }.to raise_error(ArgumentError, /flanger\/noise" doesn't turn as the code wrote it: noise: 0 adds no hiss/)
    end

    it 'takes a cable per voice (wire with a per-note source) and a written one' do
      s = playing(:flanger, patch: ->(c) { MB::Sound.synth(c, voices: 2) { |v| (v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2)).flanger(:sweep, mix: 1.hz.lfo.at(0.2..0.6)) } })
      expect(cells(s)).to include('flanger/mix': be_within(1e-9).of(0.4), 'flanger/mix/lfo.amount': be_within(1e-9).of(0.2))
      run(s) { wire :'x/flanger/depth', :velocity, 0.2 }
      play(s, 6)
      expect(s.knob_named(:'x/flanger/depth').cables.map(&:name)).to eq([:velocity])
    end

    it 'gives numbers back outside a track and the console, so scripts build the graph they did' do
      g = 110.hz.saw.flanger(:jet)
      expect(g.graph.grep(MB::Sound::GraphNode::BuilderSection::Setting)).to eq([])
      expect(g.builder_section).to be_nil
    end
  end

  it 'loads a format 37 set: a copy by its old name gets a cell of its own, and a line for a node inside a builder is listed' do
    s = playing(:unison)
    run(s) { turn :'x/unison[3]/lp4/resonance', 0.1 }
    play(s, 2)
    old = dump(s).sub(/^graph \d+,/, 'graph 37,').gsub('x/unison[3]/lp4', 'x/lp4[3]')
    l = reloaded(old)
    expect(l.container?(:x).mismatches).to eq([])
    expect(cells(l)).to include('unison[3]/lp4/resonance': 0.1, 'unison/lp4/resonance': 0.4)
    expect(l.knobs.keys.grep(/lp4\[3\]/)).to eq([])
  end

  it 'every declaration builds its Param, and every class says its settings by an address no other has' do
    addresses = MB::Sound::GraphNode::Declared.classes.flat_map { |c| c.declared.values + c.declared_families.values.map { |f| f.at(0) } }.map(&:address)
    expect(addresses.tally.select { |_, n| n > 1 }).to eq({})
    MB::Sound::GraphNode::Declared.classes.each do |c|
      (c.declared.values + c.declared_families.values.map { |f| f.at(0) }).reject(&:per_node?).each { |d| expect(d.param).to be_a(MB::Sound::Param), "#{c} #{d.name}" }
    end
  end
end
