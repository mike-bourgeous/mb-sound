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
    MB::Sound::Session::Containers.every_track = true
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

  # What a cell at rest must not change: the sound of the same code with no
  # cell anywhere (Containers.every_track off), patch by patch where a
  # shared cell could play the wrong number.
  M5_AT_REST = {
    **M5_PATCHES,
    'offsets inside a cable' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4((v.env(0.01, 0.1, 0.3, 0.2) + i * 0.1) * 900 + 300) } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'nested unisons' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(2, detune: 0.2) { |p| p.unison(3, detune: 0.1) { |q, i| q.saw.lp4(600 + i * 300) } } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'one name in every copy' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4(700 + i * 100).named('filt') } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'two unisons' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| (v.hz.unison(2, detune: 0.2) { |p| p.saw.lp4(700) } + v.hz.unison(2, detune: 0.1) { |p, i| p.square.lp4(900 + i * 100) }) * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'a bank with pans' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.filter_bank([300, 811], width: 2.0, pan: [-0.5, 0.5]) },
    'a builder given lengths, dB, and a pitch' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.flanger(:jet, rate: 2.bars, delay: 1.n64, noise: -40.db) },
  }.freeze

  M5_AT_REST.each do |what, patch|
    it "at rest plays the code's numbers bit for bit: #{what}" do
      s = playing(nil, blocks: 14, patch: patch)
      with = samples
      expect(s.container?(:x).entries).not_to be_empty
      MB::Sound::Session::Containers.every_track = false
      playing(nil, blocks: 14, patch: patch)
      expect((with - samples).abs.max).to eq(0)
      expect(with.abs.max).to be > 0.01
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

    # The knob copy +i+ reads for its filter's cutoff, or for its map node's
    # base where a cable drives it (the group's, for a copy that follows it).
    def cutoff_knob(s, i)
      c = s.container?(:x)
      n = c.synths.flat_map { |syn| syn.lane_graphs.flat_map { |g| c.keys_for(g.reverse) } }.find { |_, k| k == "unison[#{i}]/lp4" }[0]
      v = MB::Sound::GraphNode.climb_tee_tree(n.declared_value(:cutoff))
      v = MB::Sound::GraphNode.climb_tee_tree(v.base) if v.is_a?(MB::Sound::GraphNode::MapNode)
      v.knob.joined_group || v.knob
    end

    it 'turns one copy whose cutoff a cable drives, its amount, and its wire, and loads all three' do
      s = playing(nil, patch: M5_AT_REST['offsets inside a cable'].then { |_|
        ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p| p.saw.lp4(v.env(0.01, 0.1, 0.3, 0.2) * 1500 + 300) } * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
      })
      base = samples
      run(s) { turn :'x/unison[1]/lp4/cutoff', 4000; turn :'x/unison[1]/lp4/cutoff/env.amount', 200; turn :'x/unison[2]/lp4/input/saw.level', 0.2 }
      play(s, 10)
      expect(cutoff_knob(s, 1).latest_value).to eq(4000)
      expect(cutoff_knob(s, 0).name).to eq(:'x/unison/lp4/cutoff')
      expect(base).not_to be_nil
      l = reloaded(dump(s))
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to include('unison[1]/lp4/cutoff': 4000.0, 'unison[1]/lp4/cutoff/env.amount': 200.0, 'unison[2]/lp4/input/saw.level': 0.2)
      expect(cutoff_knob(l, 1).latest_value).to eq(4000)
    end

    it 'comes back to its group through any mix of undo, redo, and revert, and moves with it after' do
      steps = {
        'turn, revert, undo, undo' => %i[copy revert undo undo], 'turn, group, revert, undo x3' => %i[copy group revert undo undo undo],
        'turn, undo, redo, undo' => %i[copy undo redo! undo], 'turn, revert all' => %i[copy group revert_all],
      }
      steps.each do |what, list|
        s = playing(:unison)
        list.each do |step|
          run(s) {
            case step
            when :copy then turn :'x/unison[1]/lp4/cutoff', 5000
            when :group then turn :'x/unison/lp4/cutoff', 700
            when :revert then revert :'x/unison[1]/lp4/cutoff'
            when :revert_all then revert :x
            else public_send(step)
            end
          }
          play(s, 3)
        end
        expect(cutoff_knob(s, 1).name).to eq(:'x/unison/lp4/cutoff'), what
        expect(cutoff_knob(s, 1).latest_value).to eq(900), what
        run(s) { turn :'x/unison/lp4/cutoff', 2000 }
        play(s, 3)
        expect(s.knob_named(:'x/unison[1]/lp4/cutoff')&.latest_value || 2000).to eq(2000), what
      end
    end

    it 'is named by scenes and sections before anything turned it' do
      s = playing(:unison)
      run(s) { scene :bright, x: M5_RIFF, 'x/unison[1]/lp4/cutoff': 3000; go :bright, on: :now }
      play(s, 4)
      expect(cutoff_knob(s, 1).latest_value).to eq(3000)
      expect(cutoff_knob(s, 0).latest_value).to eq(900)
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

    it 'turns every setting its builder declares, or says why not' do
      s = playing(:flanger)
      MB::Sound::GraphNode::Flanger.preset_params.each_key do |n|
        k = s.cell_at(:"x/flanger/#{n}")
        expect(k).to be_a(MB::Sound::GraphNode::Knob), n.to_s
      rescue ArgumentError => e
        expect(e.message).to match(/flanger\/#{n}" doesn't turn as the code wrote it: \S/)
      end
    end

    it 'saves an untouched setting as the code wrote it' do
      s = playing(nil, patch: M5_AT_REST['a builder given lengths, dB, and a pitch'])
      expect(dump(s)).to match(/flanger\(:jet, rate: 2\.bars, delay: 1\.n64, noise: -40\.db/)
      run(s) { turn :'x/flanger/delay', 0.004 }
      play(s, 2)
      expect(s.container?(:x).to_ruby).to match(/delay: 0\.004/)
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

  describe 'sets written by format 37 code (spec/fixtures/graph_io/format37)' do
    def fixture(name) = File.read(File.expand_path("../../../../fixtures/graph_io/format37/#{name}.mbg.rb", __dir__))

    # (the listed lines print at the console too)
    def quietly_loaded(name)
      l = nil
      expect { l = reloaded(fixture(name)) }.to output(/.*/m).to_stdout
      l
    end

    def saved(name) = fixture(name).scan(/^knob :"x\/([^"]+)", .*?\.at\(([\d.e+-]+)/).to_h { |p, v| [p, v.to_f] }

    it 'puts every line of a unison with cables, and of an envelope into a bank, where it was' do
      { 'uni_env' => ->(p) { p.sub(/\Alp4(?:\[(\d)\])?/) { "unison[#{$1 || 0}]/lp4" } }, 'bank_env' => ->(p) { p } }.each do |name, _|
        l = quietly_loaded(name)
        expect(l.container?(:x).mismatches).to eq([]), name
        lost = l.knobs.values.select { |k| k.name.start_with?('x/') && k.cell.nil? && k.name !~ /\.amount\z/ }
        expect(lost).to eq([]), name
        expect((saved(name).values - cells(l).values.map(&:to_f)).select { |v| cells(l).values.none? { |w| (w - v).abs <= 1e-9 * [v.abs, 1].max } }).to eq([]), name
      end
    end

    it 'loads an instrument whose sum fed an envelope level, which no class declared then' do
      l = quietly_loaded('trailer')
      expect(l.container?(:x).mismatches).to eq([])
    end

    it 'lists what named a node inside a builder, and plays the rest' do
      %w[fl follow_fl scene_fl].each do |name|
        l = quietly_loaded(name)
        expect(l.container?(:x).mismatches).not_to be_empty, name
        expect(l.container?(:x).mismatches.map(&:to_s)).to all(include('not applied')), name
        expect(cells(l).keys.grep(/flanger/)).not_to be_empty, name
      end
    end

    it 'plays a scene and a section that name one copy' do
      l = quietly_loaded('scene_copy')
      run(l) { go :a, on: :now }
      play(l, 4)
      expect(l.knobs.keys.grep(/unison\[1\]/)).not_to be_empty
      expect(quietly_loaded('section_copy').container?(:x).mismatches).to eq([])
    end
  end

  it 'keeps a setting as it is, and everything playing, when what sets it raises or gets a NaN' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, raise_errors: false, buffer_size: 800).tap { |x| @sessions << x }
    run(s) { track(:x, M5_RIFF, &M5_PATCHES[:lp4]); bg :x, M5_RIFF }
    play(s, 4)
    k = s.knob_named(:'x/lp4/mode')
    allow_any_instance_of(MB::Sound::Filter::FourPole).to receive(:mode=).and_raise('boom')
    run(s) { turn :'x/lp4/mode', :hp4 }
    expect { play(s, 3) }.to output(/x\/lp4\/mode.*boom.*stays as it was/).to_stderr
    expect(k.spec.choice(Float::NAN)).to be_a(Symbol)
    expect { play(s, 3) }.not_to raise_error
  end

  it 'every declaration builds its Param, and every class says its settings by an address no other has' do
    addresses = MB::Sound::GraphNode::Declared.classes.flat_map { |c| c.declared.values + c.declared_families.values.map { |f| f.at(0) } }.map(&:address)
    expect(addresses.tally.select { |_, n| n > 1 }).to eq({})
    MB::Sound::GraphNode::Declared.classes.each do |c|
      (c.declared.values + c.declared_families.values.map { |f| f.at(0) }).reject(&:per_node?).each { |d| expect(d.param).to be_a(MB::Sound::Param), "#{c} #{d.name}" }
    end
  end
end
