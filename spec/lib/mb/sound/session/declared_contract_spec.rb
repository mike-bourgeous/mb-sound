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

  before { @sessions = []; @planned = MB::Sound::Plan.enabled }

  after do
    MB::Sound::Plan.enabled = @planned
    MB::Sound::Session::Containers.every_track = true
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(block = 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: block)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: block).tap { |s| @sessions << s }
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
    'an option (lp4 mode)' => [:lp4, 'lp4/mode', :hp4, 5.0, /lp4\(800, resonance: 0\.4, mode: :hp4, compensation: 0\.375\)/, /knob :"x\/lp4\/mode", :hp4, range: \[:lp4, .*\], .*written: :lp4$/],
    'a segment time' => [:segments, 'lp4/cutoff/env/segment[2]/time', 0.03, 0.03, /\[0\.8, 0\.03\]/, /segment\[2\]\/time", .*written: 0\.1$/],
    'a segment shape' => [:segments, 'lp4/cutoff/env/segment[1]/shape', :s, 1.0, /\[0\.3, 0\.05, nil, :s\]/, /segment\[1\]\/shape", :s, range: \[:exp, :s\], .*written: :exp$/],
    'an ADSR curve' => [:lp4, 'amp_env/segment[1]/curve', 30, 30.0, /amp_env\(0\.01, 0\.2, 0\.5, 0\.2, curve: \[12\.0, 30\.0, 40\.0\]/, /segment\[1\]\/curve", .*written: 60\.0$/],
    'a band' => [:bank, 'filter_bank/band[0]/frequency', 250.hz, 250.0, /filter_bank\(\[250, 800, 2000\]/, /band\[0\]\/frequency", .*written: 300\.0$/],
    'one copy of a unison' => [:unison, 'lp4[3]/resonance', 0.1, 0.1, /^turn :"x\/lp4\[3\]\/resonance", 0\.1$/, /lp4\[3\]\/resonance", .*written: 0\.4$/],
    'a builder setting' => [:flanger, 'flanger/depth', 0.4, 0.4, /\.flanger\(:jet, depth: 0\.4\)/, /flanger\/depth", .*written: 0\.8$/],
    'a builder setting its preset gave' => [:flanger, 'flanger/rate', 0.5, 0.5, /\.flanger\(:jet, depth: 0\.8, rate: 0\.5\)/, /flanger\/rate", .*written: 0\.08$/],
  }.freeze

  M5_TURNS.each do |what, (patch, path, value, held, code, line)|
    it "#{what}: turned with no compile, heard, printed, saved, loaded, undone" do
      name = :"x/#{path}"
      plain = playing(patch, blocks: 22)
      still = samples
      was = cells(plain)[path.to_sym]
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
  # cell could play the wrong number.
  M5_AT_REST = {
    **M5_PATCHES,
    'offsets inside a cable' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4((v.env(0.01, 0.1, 0.3, 0.2) + i * 0.1) * 900 + 300) } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'nested unisons' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(2, detune: 0.2) { |p| p.unison(3, detune: 0.1) { |q, i| q.saw.lp4(600 + i * 300) } } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'one name in every copy' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p, i| p.saw.lp4(700 + i * 100).named('filt') } * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'two unisons' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| (v.hz.unison(2, detune: 0.2) { |p| p.saw.lp4(700) } + v.hz.unison(2, detune: 0.1) { |p, i| p.square.lp4(900 + i * 100) }) * v.amp_env(0.01, 0.2, 0.5, 0.2) } },
    'a bank with pans' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.filter_bank([300, 811], width: 2.0, pan: [-0.5, 0.5]) },
    'a builder that works a number out from a setting (1 - mix)' => ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.flanger(:jet, mix: 0.6) },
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

  # (one knob for all of a unison's copies waits for his answer: REVIEW K90)
  describe 'a unison' do
    it 'has a cell of its own for every copy, at the number the code gave it' do
      s = playing(:apart)
      expect(cells(s)).to include('lp4/cutoff': 600.0, 'lp4[1]/cutoff': 900.0, 'lp4[2]/cutoff': 1200.0)
      run(s) { turn :'x/lp4/cutoff', 2000 }
      play(s, 2)
      expect(cells(s)).to include('lp4/cutoff': 2000.0, 'lp4[1]/cutoff': 900.0, 'lp4[2]/cutoff': 1200.0)
    end

    it 'keeps numbers its copies differ in as written where they share one name, and turns the rest' do
      patch = ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p, i| (p.saw * (0.5 + i * 0.1)).lp4(700 + i * 100, resonance: 0.4).named('filt') } * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
      s = playing(nil, patch: patch)
      expect(cells(s).keys.grep(/filt/)).to include(:'filt/resonance', :'filt/drive', :'filt/mode')
      expect(cells(s).keys).not_to include(:'filt/cutoff')
      run(s) { turn :'x/filt/resonance', 0.8 }
      play(s, 4)
      expect(cells(s)[:'filt/resonance']).to eq(0.8)
    end

    it 'turns one copy whose cutoff a cable drives, its amount, and its wire, and loads all three' do
      s = playing(nil, patch: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.unison(3, detune: 0.2) { |p| p.saw.lp4(v.env(0.01, 0.1, 0.3, 0.2) * 1500 + 300) } * v.amp_env(0.01, 0.2, 0.5, 0.2) } })
      turns = { 'lp4[1]/cutoff': 4000.0, 'lp4[1]/cutoff/env.amount': 200.0, 'lp4[2]/input/saw.level': 0.2 }
      run(s) { turns.each { |k, v| turn :"x/#{k}", v } }
      play(s, 10)
      l = reloaded(dump(s))
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to include(**turns)
    end
  end

  describe 'a builder section' do
    it 'names nothing inside the builder, and says why a setting it left out does not turn' do
      s = playing(:flanger, patch: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.flanger(:sweep) })
      expect(s.container?(:x).entries.keys.grep_v(/amp_env|\Asynth/)).to all(start_with('flanger/').or(match(/\Amix|saw/)))
      expect { run(s) { turn :'x/flanger/noise', 0.2 } }.to raise_error(ArgumentError, /flanger\/noise" doesn't turn as the code wrote it: noise: 0 adds no hiss/)
    end

    it 'says why a setting has no knob, by the class or the call that has it' do
      s = playing(:room, patch: ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.reverb(:room, mix: 0.2) })
      expect { run(s) { turn :'x/reverb/output_channels', 4 } }.to raise_error(ArgumentError, /has no knob: reverb reads output_channels: once, as the sound is built/)
      expect { run(s) { turn :'x/synth/spares', 4 } }.to raise_error(ArgumentError, /has no knob: how many voices are built beside the count/)
      expect { run(s) { turn :'x/reverb/sise', 4 } }.to raise_error(ArgumentError, /No knob :"x\/reverb\/sise"/)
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

    it 'works a number out from two settings, at rest, turned, over a length, and with a signal on one' do
      builder = Module.new { extend MB::Sound::Presettable }
      builder.module_eval do
        param :a, 0.6, range: 0.0..2.0
        param :b, 3.0, range: 1.0..10.0
        def self.build(input, a, b)
          cells = MB::Sound::GraphNode::BuilderSection.new(self, :two, input)
          a = cells.live(:a, a)
          b = cells.live(:b, b)
          cells.built(input * cells.derive(a, b) { |x, y| x * 0.7 / y })
        end
      end
      patch = ->(a, b) { ->(c) { builder.build(MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }, a, b) } }
      MB::Sound::Session::Containers.every_track = false
      playing(nil, blocks: 40, patch: patch.(0.6, 3.0))
      still = samples
      playing(nil, blocks: 40, patch: patch.(1.1, 5.0))
      ref = samples
      MB::Sound::Session::Containers.every_track = true
      [true, false].each do |planned|
        MB::Sound::Plan.enabled = planned
        s = playing(nil, blocks: 10, patch: patch.(0.6, 3.0))
        expect((samples - still[0...8000]).abs.max).to eq(0)
        run(s) { turn :'x/two/a', 1.1, over: 1.n16; turn :'x/two/b', 5.0 }
        play(s, 30)
        expect((samples[-8000..] - ref[-8000..]).abs.max).to eq(0)
        run(s) { wire :'x/two/a', 3.hz.lfo, 0.3 }
        play(s, 8)
        expect(samples[-4800..].isfinite.all?).to be(true)
      end
    end

    it 'works a number out from several resting settings once, not once a block' do
      calls = 0
      derived = nil
      builder = Module.new do
        extend MB::Sound::Presettable
        param :a, 0.5, range: 0.0..2.0, description: 'a number'
        param :b, 0.5, range: 0.0..8.0, description: 'another'
        define_singleton_method(:build) do |input|
          cells = MB::Sound::GraphNode::BuilderSection.new(self, :two, input)
          a = cells.live(:a, 0.6)
          b = cells.live(:b, 3.0)
          derived = cells.derive(a, b) { |x, y| calls += 1; x * 0.7 / y }
          cells.built(input * derived)
        end
      end
      s = playing(nil, blocks: 10, patch: ->(c) { builder.build(MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }) })
      expect(derived.plan_param_state.to_a).to eq([1, 0.6 * 0.7 / 3.0])
      expect { play(s, 10) }.not_to(change { calls })
      run(s) { turn :'x/two/b', 5.0 }
      play(s, 4)
      expect(derived.plan_param_state.to_a).to eq([1, 0.6 * 0.7 / 5.0])
      expect { play(s, 10) }.not_to(change { calls })
      run(s) { wire :'x/two/a', 3.hz.lfo, 0.3 }
      play(s, 2)
      expect(derived.plan_param_state[0]).to eq(0)
      run(s) { unwire :'x/two/a/lfo' }
      play(s, 8)
      expect(derived.plan_param_state.to_a).to eq([1, 0.6 * 0.7 / 5.0])
    end

    it 'reads a resting setting in C where a node and a worked-out number both take it' do
      s = playing(nil, blocks: 10, patch: ->(c) { MB::Sound.boom(c, :impact, vel_depth: 0.5, shape: 0.31).mono })
      read = Hash.new(0)
      setting = MB::Sound::GraphNode::BuilderSection::Setting
      trace = TracePoint.new(:call) { |t| read[t.self.setting] += 1 if t.method_id == :sample && setting === t.self && t.self.section.word == :boom }
      trace.enable { play(s, 10) }
      expect(read.keys & %i[vel_depth vel_bright shape drive]).to eq([])
    end

    it 'moves what it works out from a setting with it: turned, over a length, wired, and unwired, planned as unplanned' do
      nodes_only = MB::Sound::GraphNode::BuilderSection.instance_method(:derive)
      run_of = ->(planned, derived) {
        MB::Sound::Plan.enabled = planned
        allow_any_instance_of(MB::Sound::GraphNode::BuilderSection).to(receive(:derive) { |sec, v, &b| derived ? nodes_only.bind_call(sec, v, &b) : b.call(v) })
        s = playing(nil, patch: M5_AT_REST['a builder that works a number out from a setting (1 - mix)'])
        n = replans { run(s) { turn :'x/flanger/mix', 0.3 }; play(s, 4) }
        expect(n).to eq(0) if planned
        run(s) { turn :'x/flanger/mix', 0.9, over: 1.n4 }
        play(s, 12)
        run(s) { wire :'x/flanger/mix', 3.hz.lfo, 0.2 }
        play(s, 8)
        run(s) { unwire :'x/flanger/mix/lfo' }
        play(s, 8)
        run(s) { turn :'x/flanger/mix', 0.0 }
        play(s, 6)
        samples
      }
      ref = run_of.(false, false)
      expect((run_of.(false, true) - ref).abs.max).to be < 1e-6
      expect((run_of.(true, true) - ref).abs.max).to be < 1e-5
      expect((run_of.(true, false) - ref).abs.max).to be < 1e-5
    end

    it 'saves a node\'s untouched settings as the code wrote them, by another word too' do
      s = playing(nil, patch: ->(c) { MB::Sound.synth(c) { |v| v.hz.saw.lp4(v.filter_env(0.1, 0.2, 0.3, 0.2, depth: 1.5) * 300) * 0.4 } + MB::Sound.dust(20, min_gap: 100.ms) * 0.01 })
      expect(dump(s)).to include('depth: 1.5', 'min_gap: 100.ms')
      expect(dump(s)).not_to include('octaves: 1.5')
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

  # (`.sensitivity(0.3..2.7)`, a sound of the library pack, was refused: its
  # declaration put the code's number in a range that stopped at 2)
  it "reaches an envelope's velocity peaks wherever the code wrote them" do
    # (in dB, a peak under -60 dB plays as -60)
    [[0..1, :db, -60.0..12.0], [-1.0..1.0, :linear, -1.0..4.0], [0.3..2.7, :linear, 0.0..4.0], [0.3..6.0, :linear, 0.0..6.0], [-12.db..3.db, :db, -60.0..12.0], [-70.db..20.db, :db, -60.0..20.0]].each do |range, scale, reach|
      s = playing(nil, patch: ->(v) { v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.5, 0.1).sensitivity(range, scale: scale) })
      %i[low high].zip([range.begin, range.end]).each do |name, wrote|
        k = s.knob_named(:"x/amp_env/velocity_#{name}")
        wrote = scale == :db ? [wrote.to_f, 0.001].max : wrote.to_f
        expect(k.latest_value).to be_within(1e-6).of(wrote), "#{range} #{name}: #{k.latest_value}"
        ends = [k.spec.range.begin, k.spec.range.end].map { |x| scale == :db ? 20 * Math.log10(x) : x }
        expect(ends[0]).to be_within(1e-3).of(reach.begin)
        expect(ends[1]).to be_within(1e-3).of(reach.end)
      end
    end
  end

  it 'loads a format 37 set of a unison with every copy where it was' do
    s = playing(:unison)
    run(s) { turn :'x/lp4[3]/resonance', 0.1 }
    play(s, 2)
    l = reloaded(dump(s).sub(/^graph \d+,/, 'graph 37,'))
    expect(l.container?(:x).mismatches).to eq([])
    expect(cells(l)).to include('lp4[3]/resonance': 0.1, 'lp4/resonance': 0.4)
  end

  it 'lists a saved line that nothing the sound builds takes, and keeps its knob' do
    s = playing(:lp4)
    run(s) { turn :'x/lp4/resonance', 0.7 }
    play(s, 2)
    text = dump(s).gsub('x/lp4/resonance', 'x/lp9/resonance')
    l = nil
    expect { l = reloaded(text) }.to output(%r{x/lp9/resonance.*names nothing the sound has built}).to_stdout
    expect(l.container?(:x).mismatches.map(&:path)).to eq([:'x/lp9/resonance'])
    expect(l.knob_named(:'x/lp9/resonance')).not_to be_nil
  end

  it 'lists nothing for a knob the code reads by a long name, or a live cable' do
    s = session
    run(s) { knob :'x/deep/one', 0.5; track(:x, M5_RIFF) { |c| synth(c, voices: 2) { |v| v.hz.saw.lp4(800) * v.amp_env(0.01, 0.2, 0.5, 0.2) } * knob(:'x/deep/one') }; bg :x, M5_RIFF }
    play(s, 2)
    run(s) { wire :'x/lp4/cutoff', 3.hz.lfo, 1.oct; turn :'x/deep/one', 0.7 }
    play(s, 2)
    expect(reloaded(dump(s)).container?(:x).mismatches).to eq([])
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
      %w[uni_env bank_env].each do |name|
        l = quietly_loaded(name)
        expect(l.container?(:x).mismatches).to eq([]), name
        lost = l.knobs.values.select { |k| k.name.start_with?('x/') && k.cell.nil? && k.name !~ /\.amount\z/ }
        expect(lost).to eq([]), name
        expect((saved(name).values - cells(l).values.map(&:to_f)).select { |v| cells(l).values.none? { |w| (w - v).abs <= 1e-9 * [v.abs, 1].max } }).to eq([]), name
      end
    end

    # (saved so by every format before 38, and refused by lp4)
    it 'loads a filter saved with its quality and its resonance' do
      l = reloaded(<<~SET)
        graph 37, name: "q", kind: :set
        knob :"x/lp4/resonance", (0.0..1.0).at(0.7), written: 0.44330448235323305
        riff = seq(A3).n8.loop
        track :x, riff do |midi|
          synth(midi, voices: 1) { |v|
            v.hz.saw.lp4(800, quality: 4, resonance: 0.44330448235323305) * v.amp_env(0.005, 0.2)
          }
        end
      SET
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)[:'lp4/resonance']).to eq(0.7)
    end

    it 'loads an instrument with a stereo filter call, whose word was its class then' do
      l = quietly_loaded('dnb_reese')
      expect(l.container?(:x).mismatches).to eq([])
      expect(l.knobs.values.select { |k| k.name.start_with?('x/') && k.cell.nil? }.map(&:name)).to eq([])
    end

    it 'loads an instrument whose sum fed an envelope level, which no class declared then' do
      # (a boom's settings are the boom's now, live knobs M5: the number the
      # set turned, how far its punch falls, is inside it, and is listed)
      l = quietly_loaded('trailer')
      expect(l.container?(:x).mismatches.map(&:path).uniq).to eq([:"x/env[1]/t2_level/punch.level"])
      expect(cells(l).keys.grep(%r{\Aboom/})).to include('boom/punch').or include(:'boom/punch')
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
      expect(cells(l).keys.grep(/lp4\[1\]/)).not_to be_empty
      expect(quietly_loaded('section_copy').container?(:x).mismatches).to eq([])
    end
  end

  # Two classes whose switches at one path have other lists.
  def switched(list)
    Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper
      include MB::Sound::GraphNode::Declared
      node_traits memory: :none
      option :kind, -> { list }, role: :tone, read: -> { @kind }, write: ->(k) { list.include?(k) ? @kind = k : raise("#{k} isn't in #{list}") }
      attr_reader :kind, :sample_rate

      define_method(:initialize) { |input, kind| @input = input.get_sampler; @kind = kind; @sample_rate = input.sample_rate; @node_type_name = 'Switched' }
      def sources = { input: @input }
      define_method(:sample) { |n| (x = @input.sample(n)) && x * (0.2 + 0.2 * list.index(@kind)) }
    end
  end

  it "gives a switch another class's list at its path: by the word, undone and refused builds too" do
    a = switched(%i[a b c d])
    b = switched(%i[c b a])
    patch = ->(k, v) { ->(c) { MB::Sound.synth(c, voices: 1) { |n| k.new(n.hz.saw, v).named('f') } } }
    s = playing(nil, patch: patch.(a, :b))
    knob = -> { s.knob_named(:'x/f/kind').then { |k| [k.spec.choice(k.latest_value), k.spec.param.range.length] } }
    plays = -> { s.container?(:x).entries[:'f/kind'].nodes.map { |n, _| n.kind }.last }
    run(s) { turn :'x/f/kind', :d }
    play(s, 2)
    expect { run(s) { track(:x, M5_RIFF) { |c| patch.(b, :a).(c); raise 'no' } } }.to raise_error(/no/)
    play(s, 2)
    expect([knob.(), s.container?(:x).entries[:'f/kind'].nodes.filter_map { |n, _| n.kind if n.is_a?(a) }.uniq]).to eq([[:d, 4], [:d]])
    run(s) { track(:x, M5_RIFF, &patch.(b, :a)) }
    play(s, 150)
    expect([knob.(), plays.()]).to eq([[:a, 3], :a])
    run(s) { undo }
    play(s, 150)
    expect(knob.()).to eq([:d, 4])
    run(s) { turn :'x/f/kind', :c }
    play(s, 3)
    expect(knob.()).to eq([:c, 4])
  end

  it 'keeps the knobs of a sum into a declared input that is no setting on this node' do
    klass = Class.new do
      include MB::Sound::GraphNode
      include MB::Sound::GraphNode::SampleRateHelper
      include MB::Sound::GraphNode::Declared
      node_traits memory: :none
      param :pull, -> { (0.0..1.0).at(0.5) }, role: :mod, read: -> { nil }, write: ->(n) { @pull = n }
      attr_reader :sample_rate

      def initialize(input, pull)
        @input = input.get_sampler
        @pull = pull.get_sampler
        @sample_rate = input.sample_rate
        @node_type_name = 'Pulled'
      end

      def sources = { input: @input, pull: @pull }
      def sample(n) = (x = @input.sample(n)) && (y = @pull.sample(n)) && x * y
    end
    s = playing(nil, patch: ->(c) { MB::Sound.synth(c, voices: 1) { |v| klass.new(v.hz.saw, v.env(0.01, 0.1, 0.4, 0.1) * 0.6 + v.hz.sine * 0.2).named('p') } })
    expect(cells(s).keys.map(&:to_s).grep(/pull.*amount/)).to contain_exactly('p/pull/env.amount', 'p/pull/sine.amount')
  end

  it 'keeps the switch heard working in its own list while the other waits for its bar' do
    a = switched(%i[a b c d])
    b = switched(%i[c b a])
    patch = ->(k, v) { ->(c) { MB::Sound.synth(c, voices: 1) { |n| k.new(n.hz.saw, v).named('f') } } }
    s = playing(nil, patch: patch.(a, :b))
    kinds = ->(k) { s.container?(:x).entries[:'f/kind'].nodes.filter_map { |n, _| n.kind if n.is_a?(k) }.uniq }
    run(s) { track(:x, M5_RIFF, &patch.(b, :a)) }
    play(s, 2)
    run(s) { turn :'x/f/kind', :d }
    play(s, 2)
    expect(kinds.(a)).to eq([:d])
    expect(kinds.(b)).to eq([:a])
    play(s, 150)
    expect(kinds.(b)).to eq([:a])
    knob = s.knob_named(:'x/f/kind')
    expect([knob.spec.param.range.length, knob.spec.choice(knob.latest_value)]).to eq([3, :a])
  end

  # (on trunk before live knobs M5 the new line's numbers came at once, under
  # the old sound: a filter at 0 Hz until the bar, and after an undo too)
  it 'lands a retyped line\'s numbers with its sound: an LFO in the cutoff, halved, undone, and redone' do
    [->(l) { l * 0.5 }, ->(l) { l + 300 }].each do |change|
      riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)
      patch = ->(v) { v.hz.saw.lp4(2.hz.lfo.at(400..1200)) * v.amp_env(0.01, 0.1, 0.5, 0.05) }
      again = ->(v) { v.hz.saw.lp4(change.(2.hz.lfo.at(400..1200))) * v.amp_env(0.01, 0.1, 0.5, 0.05) }
      levels = [true, false].map { |cells|
        MB::Sound::Session::Containers.every_track = cells
        MB::Sound.rewind
        MB::Sound.seed(1)
        out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
        s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
        steps = [-> { MB::Sound.track(:x, riff, &patch); MB::Sound.bg(:x) }, -> { MB::Sound.track(:x, riff, &again) }, -> { MB::Sound.undo }, -> { MB::Sound.redo! }]
        steps.each { |f| MB::Sound::Session.with_context(session: s, &f); 40.times { s.process_buffer } }
        s.close
        x = Numo::DFloat.cast(out.captured[0])
        (0...8).map { |i| 10 * Math.log10((x[i * 16000...(i + 1) * 16000]**2).mean) }
      }
      levels[0].zip(levels[1]).each_with_index { |(a, b), i| expect(a).to be_within(0.5).of(b), "part #{i}: #{a.round(1)} dB on a track, #{b.round(1)} in a script" }
    end
  end

  it 'plays an LFO made outside the voices with its range in every voice, and in an effect after them' do
    lp4 = ->(v, l) { v.hz.saw.lp4(l) }
    { 'lp4' => [lp4, 400..1200], 'its resonance' => [->(v, l) { v.hz.saw.lp4(900, resonance: l) }, 0.2..0.9],
      'filter' => [->(v, l) { v.hz.saw.filter(:lowpass, cutoff: l) }, 400..1200], 'pwm' => [->(v, l) { v.hz.saw.pwm(l) }, 0.2..0.6] }.each do |what, (f, range)|
      [false, true].each do |after|
        patch = ->(c) {
          l = 2.hz.lfo.at(range)
          x = MB::Sound.synth(c, voices: 2) { |v| f.(v, l) * v.amp_env(0.001, 0.05, 1, 0.001) }
          after ? x.filter(:highpass, cutoff: l) : x
        }
        renders = [true, false].map { |cells|
          MB::Sound::Session::Containers.every_track = cells
          [true, false].map { |planned| MB::Sound::Plan.enabled = planned; playing(nil, blocks: 60, patch: patch); samples }
        }
        renders[0].each { |x| expect((x - renders[1][0]).abs.max).to be < 1e-3, "#{what}#{' and an effect' if after}: a track differs from a script by #{(x - renders[1][0]).abs.max}" }
      end
    end
  end

  it 'gives a number worked out from a build knob when it turns, but keeps one a hand turned, and undoes both' do
    s = playing(nil, patch: ->(c) {
      hz = MB::Sound::GraphNode.build_value(MB::Sound.knob(:nn, 200, range: 50..900))
      MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.lp4(hz, resonance: 0.3) * v.amp_env(0.01, 0.2, 0.5, 0.2) }
    })
    cut = -> { k = s.knob_named(:'x/lp4/cutoff'); [k.latest_value, k.cell.written] }
    line = ->(&b) { run(s, &b); play(s, 130) } # (past the next bar)
    expect(cut.()).to eq([200.0, 200.0])
    line.() { turn :nn, 500 }
    expect(cut.()).to eq([500.0, 500.0])
    line.() { turn :'x/lp4/cutoff', 333 }
    line.() { turn :nn, 700 }
    expect(cut.()).to eq([333.0, 700.0])
    3.times { line.() { undo } }
    expect(cut.()).to eq([200.0, 200.0])
    line.() { stop :x }
    line.() { turn :nn, 600 }
    line.() { bg :x }
    expect(cut.()).to eq([600.0, 600.0])
  end

  it 'plays, saves, and loads sums and blends before a builder, and names shared by unlike nodes' do
    env = ->(v) { v.amp_env(0.01, 0.2, 0.5, 0.2) }
    {
      'a sum into a flanger' => ->(v) { (v.hz.saw * 0.6 + v.hz.square * 0.3).flanger(:steel) * env.(v) },
      'a blend into a flanger' => ->(v) { v.hz.saw.blend(0.4) { |x| x.lp4(600) }.flanger(:steel) * env.(v) },
      'a filter by its slope' => ->(v) { v.hz.saw.filter(:lowpass, cutoff: 700, slope: 24) * env.(v) },
      'one name, two modes' => ->(v) { (v.hz.saw.lp4(900).named('f') + v.hz.square.lp4(900, mode: :hp4).named('f')) * env.(v) },
      'one name, two tempo lengths' => ->(v) { v.hz.saw * v.env(0.01, 1.n8, 0.2, 0.1).named('e') + v.hz.square * v.env(0.01, 1.n32, 0.2, 0.1).named('e') },
      'one name, a filter and a flanger' => ->(v) { v.hz.saw.lp4(900).named('fx').flanger(:steel).named('fx') * env.(v) },
    }.each do |what, voice|
      patch = ->(c) { MB::Sound.synth(c, voices: 2) { |v| voice.(v) } }
      s = playing(nil, blocks: 14, patch: patch)
      ref = samples
      MB::Sound::Session::Containers.every_track = false
      playing(nil, blocks: 14, patch: patch)
      expect((ref - samples).abs.max).to eq(0), what
      MB::Sound::Session::Containers.every_track = true
      s.container?(:x).knobs.select { |k| k.cell&.literal? }.each_with_index do |k, i|
        v = k.spec.value(0.3 + 0.05 * (i % 9))
        run(s) { turn k.name, (k.spec.choices? ? k.spec.choice(v) : v) } unless k.spec.param.type == :duration
      end
      play(s, 4)
      l = reloaded(dump(s))
      expect(l.container?(:x).mismatches).to eq([]), what
      cells(s).each { |p, v| expect(cells(l)[p]).to be_within(1e-6 * [v.abs, 1].max).of(v), "#{what} #{p}" }
    end
  end

  it 'turns what is inside .oversample, planned as unplanned' do
    patch = ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.lp4(733).oversample(2) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    sounds = [true, false].map { |on|
      MB::Sound::Plan.enabled = on
      s = playing(nil, patch: patch)
      still = samples
      run(s) { turn :'x/lp4/cutoff', 2000 }
      play(s, 4)
      run(s) { wire :'x/lp4/cutoff', 3.hz.lfo, 1.oct }
      play(s, 6)
      expect(s.players.keys).to include(:x)
      expect((samples[-4800..] - still[-4800..]).abs.max).to be > 0.01
      samples
    }
    expect((sounds[0] - sounds[1]).abs.max).to be < 1e-5
  end

  # (a loop compiled at the code's numbers before its cells came: every knob
  # in it, an echo's feedback too, turned and changed nothing)
  it 'turns every number inside a feedback loop, and plays the code\'s at rest' do
    {
      'a loop' => [->(v) { v.hz.saw.feedback { |fb, x| x + fb.lp4(900.7, resonance: 0.3, drive: 1.3) * 0.33 } }, %w[lp4/cutoff lp4/resonance lp4/drive lp4/mode mix/saw.level mix/lp4.level]],
      'an echo with an insert' => [->(v) { v.hz.saw.delay(0.01, feedback: 0.37) { |d| d.lp4(900.7) } }, %w[delay/lp4/cutoff delay/lp4/mode delay/feedback delay/delay]],
    }.each do |what, (voice, paths)|
      patch = ->(c) { MB::Sound.synth(c, voices: 2) { |v| voice.(v) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
      MB::Sound::Session::Containers.every_track = false
      playing(nil, blocks: 14, patch: patch)
      ref = samples
      MB::Sound::Session::Containers.every_track = true
      playing(nil, blocks: 14, patch: patch)
      expect((samples - ref).abs.max).to eq(0), what
      paths.each do |path|
        s = playing(nil, blocks: 4, patch: patch)
        k = s.knob_named(:"x/#{path}")
        expect(k).not_to be_nil, "#{what} #{path} has no knob: #{cells(s).keys}"
        expect(replans { run(s) { turn k.name, (k.spec.choices? ? :hp4 : k.latest_value * 0.5) }; play(s, 10) }).to eq(0)
        expect((samples - ref).abs.max).to be > 1e-3, "#{what} #{path}"
      end
    end
  end

  it 'keeps a loop from growing without end: levels on it go to 1 together, or the code\'s' do
    patch = ->(c) { MB::Sound.synth(c, voices: 1) { |v| v.hz.saw.feedback { |fb, x| x * 0.8 + fb.delay(0.004) * 0.3 + fb.delay(0.005) * 0.45 } * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    s = playing(nil, patch: patch)
    ranges = s.container?(:x).entries.filter_map { |p, e| [p, e.knob.range.end] if e.knob&.cell && p.start_with?('mix/') }.to_h
    expect(ranges.transform_values { |v| v.round(6) }).to eq('mix/saw.level': 2.0, 'mix/delay.level': 0.425, 'mix/delay[1].level': 0.575)
    run(s) { turn :'x/mix/delay.level', 0.425; turn :'x/mix/delay[1].level', 0.575 }
    play(s, 200)
    expect(samples.abs.max).to be < 10
    expect(samples.isfinite.all?).to be(true)
  end

  # (each grew to infinity in one small turn, and took the whole mix along:
  # review 4)
  it 'stays finite whatever is turned in a loop, and dies away when it is turned back' do
    {
      'a gain after the sum' => ['mix/variable.level', 1.0, ->(v) { v.hz.saw.feedback { |fb, x| (x + fb * 0.5).delay(0.004) * 1.8 } }],
      'a resonance' => ['lp4/resonance', 1.0, ->(v) { v.hz.saw.feedback { |fb, x| x + fb.delay(0.004).lp4(2000) * 0.5 } }],
      "an echo's insert" => ['delay/lp4/resonance', 1.0, ->(v) { v.hz.saw.delay(0.05, feedback: 0.7) { |f| f.lp4(1500, resonance: 0.3) } }],
    }.each do |what, (path, to, voice)|
      s = playing(nil, blocks: 6, patch: ->(c) { MB::Sound.synth(c, voices: 1) { |v| voice.(v) * v.amp_env(0.01, 0.2, 0.8, 0.2) } })
      from = s.param_knob(:"x/#{path}").latest_value
      run(s) { turn :"x/#{path}", to }
      play(s, 260)
      expect(samples.isfinite.all?).to be(true), what
      run(s) { turn :"x/#{path}", from }
      play(s, 200)
      expect(samples[-24000..].abs.max).to be < 1.5, what
    end
  end

  it 'gives a level that a re-run put in a loop back on undo, and says it was limited' do
    plain = ->(c) { MB::Sound.synth(c, voices: 1) { |v| (v.hz.saw * 0.3 + v.hz.square.lp4(900) * 0.4).named('m') * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    loop_ = ->(c) { MB::Sound.synth(c, voices: 1) { |v| v.hz.saw.feedback { |fb, x| (x * 0.3 + fb.lp4(900) * 0.4).named('m') } * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    s = playing(nil, patch: plain)
    run(s) { turn :'x/m/lp4.level', 1.7 }
    play(s, 2)
    expect { run(s) { track(:x, M5_RIFF, &loop_) } }.to output(/1\.7 is a level inside a feedback loop now/).to_stdout
    play(s, 130)
    expect(s.knob_named(:'x/m/lp4.level').latest_value).to eq(1.0)
    run(s) { undo }
    play(s, 130)
    expect(s.knob_named(:'x/m/lp4.level').latest_value).to eq(1.7)
  end

  it 'reads a builder\'s settings at its rate inside .oversample, cables too' do
    s = playing(nil, patch: ->(c) { (MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) }.flanger(:steel, mix: 0.6, depth: 0.5)).oversample(2) })
    rates = -> { s.container?(:x).entries[:'flanger/mix'].nodes.map { |sec, _| sec.setting(:mix) }.map { |x| [x.sample_rate, x.declared_value.sample_rate] }.uniq }
    expect(rates.()).to include([96000.0, 96000.0])
    run(s) { turn :'x/flanger/mix', 0.2, over: 1.n8 }
    play(s, 20)
    run(s) { wire :'x/flanger/mix', 3.hz.lfo, 0.1 }
    play(s, 10)
    expect(rates.()).to include([96000.0, 96000.0])
    expect(s.players.keys).to include(:x)
  end

  it 'prints the channels of a stereo effect as the code picked them, with a turned setting on a line' do
    s = playing(nil, patch: ->(c) {
      fx = MB::Sound.synth(c, voices: 1) { |v| v.hz.saw * v.amp_env }.pan(0.3).filter(:lowpass, cutoff: 500, slope: 24)
      fx[0].softclip(0.5, 0.9) + fx[1] * 0.3
    })
    run(s) { turn :'x/filter/cutoff', 700 }
    play(s, 2)
    text = s.container?(:x).to_ruby
    expect(text).to match(/fx\[0\]\.softclip.*fx\[1\]/).and match(%r{^turn :"x/filter/cutoff", 700})
  end

  it 'turns a bank with pans, whose outputs are behind a router' do
    s = playing(nil, patch: M5_AT_REST['a bank with pans'])
    before = samples
    run(s) { turn :'x/filter_bank/band[0]/gain', 4 }
    play(s, 6)
    expect(cells(s)).to include('filter_bank/band[0]/gain': 4.0)
    expect(samples[-4800..].abs.max).to be > before.abs.max
  end

  it 'gives every node its choice when one of them raises, and says each error once' do
    k = MB::Sound::GraphNode::Knob.new(:mode, param: MB::Sound::Param.new(name: :mode, range: [true, false], default: false))
    expect(k.spec.choice(Float::NAN)).to eq(false)
    nodes = Array.new(3) { |i|
      Object.new.tap { |n|
        n.define_singleton_method(:got) { @got }
        n.define_singleton_method(:deliver_setting) { |_, v, wait: true|
          raise 'no' if i == 1 && @got == false
          @got = v
          self # (nil: another thread is setting it)
        }
      }
    }
    nodes.each { |n| k.deliver_to(n, :mode) }
    expect { [0.0, 1.0, 0.0].each { |v| k.send(:deliver, v) } }.to output(/no; what it sets stays as it was\n\z/).to_stderr
    expect(nodes.map(&:got)).to eq([true, false, true])
  end

  # (each value of an overshoot is a curve worked out again: 10 ms of the
  # render thread's time a block, before)
  it "gives a paced setting a moving knob's value now and then, and where it lands at once" do
    s = session(80)
    run(s) { track(:x, M5_RIFF) { |c| c.synth(voices: 1) { |v| v.hz.saw.ease(:elastic, in: -1..1, overshoot: 0.1) } }; bg :x, M5_RIFF }
    play(s, 6)
    got = Hash.new { |h, k| h[k] = [] }
    allow_any_instance_of(MB::Sound::GraphNode::CurveShaper).to receive(:turn_curve).and_wrap_original { |m, *a| got[m.receiver] << a[1]; m.call(*a) }
    run(s) { turn :'x/ease/overshoot', 0.6, over: 1.n4 }
    play(s, 320) # (300 blocks of the ramp, 10 ms being 6)
    expect(got.values.map(&:last).uniq).to eq([0.6])
    expect(got.values.map(&:length)).to all(be_between(40, 53))
    # (a spring that can't swing so far with so few cycles goes as far as it can)
    run(s) { turn :'x/ease/overshoot', 1.0 }
    expect { play(s, 4) }.not_to output.to_stderr
  end

  it 'keeps a setting as it is, and everything playing, when what sets it raises or gets a NaN' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, raise_errors: false, buffer_size: 800).tap { |x| @sessions << x }
    run(s) { track(:x, M5_RIFF, &M5_PATCHES[:lp4]); bg :x, M5_RIFF }
    play(s, 4)
    k = s.knob_named(:'x/lp4/mode')
    allow_any_instance_of(MB::Sound::Filter::FourPole).to receive(:mode=).and_raise('boom')
    run(s) { turn :'x/lp4/mode', :hp4 }
    expect { play(s, 3) }.to output(/x\/lp4\/mode.*boom.*stays as it was/).to_stderr
    expect(k.spec.choice(k.latest_value)).to eq(:lp4) # (the choice it had, so a saved set builds)
    expect(k.spec.choice(Float::NAN)).to be_a(Symbol)
    expect { play(s, 3) }.not_to raise_error
  end

  # (`turn :"x/integral/high", -0.0012` was refused: with the low already in
  # the printed call the knob went -0.001..0.001; SWEEP_SEED=4711)
  it 'prints both of two settings the call would refuse together as turns, each within its range in the printed code' do
    code = ->(c) { MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.integral(range: -0.0006..0.0005) * 500 * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    s = session
    run(s) { track(:x, M5_RIFF, &code); bg :x, M5_RIFF }
    play(s, 4)
    run(s) { turn :'x/integral/low', 0.0002; turn :'x/integral/high', -0.0012 }
    play(s, 4)
    text = MB::Sound::GraphIO::SetWriter.new(s.arrangement).piece(:x)
    expect(text).to include('range: -0.0006..0.0005', 'turn :"x/integral/low", 0.0002', 'turn :"x/integral/high", -0.0012')

    again = session
    run(again) { riff = M5_RIFF; track(:x, riff, &code); bg :x, riff }
    play(again, 4)
    run(again) { text.lines.grep(/\Aturn/).each { |l| instance_eval(l) } } # (raises for a turn past its range)
    play(again, 4)
    expect(%w[low high].map { |n| again.knob_named(:"x/integral/#{n}").value.round(6) }).to eq([0.0002, -0.0012])
  end

  it 'every declaration builds its Param, and every class says its settings by an address no other has' do
    addresses = MB::Sound::GraphNode::Declared.classes.flat_map { |c| c.declared.values + c.declared_families.values.map { |f| f.at(0) } }.uniq(&:__id__).map(&:address) # (a subclass has its parent's)
    expect(addresses.tally.select { |_, n| n > 1 }).to eq({})
    MB::Sound::GraphNode::Declared.classes.each do |c|
      (c.declared.values + c.declared_families.values.map { |f| f.at(0) }).reject(&:per_node?).each { |d| expect(d.param).to be_a(MB::Sound::Param), "#{c} #{d.name}" }
    end
  end
end
