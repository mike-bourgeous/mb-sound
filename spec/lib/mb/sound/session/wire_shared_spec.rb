# Cables of the notes' (`:modwheel`, `:velocity`, ...) on a setting that the
# code computes with (`lp4(cutoff * env)`: acid, house_bass), and on one after
# the voices, which all the notes share (the maintainer's GK3, 2026-12-24).
RSpec.describe('wiring what the notes play into any setting', :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.live = false
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  def session(size = 256)
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size).tap { |s| @sessions << s }
  end

  WHEEL = { cc1: { points: [[1/16r, 0.0], [1/4r, 0.9], [3/4r, 0.2]] } }.freeze
  # A line of single notes, and two held notes of a chord then a third.
  LINE = [[0r, 3/16r, 36, 0.9], [1/4r, 3/16r, 48, 0.3], [1/2r, 1/4r, 43, 0.7]].freeze
  WIRED_CHORD = [[0r, 1r, 48, 0.9], [0r, 1r, 55, 0.4], [1/2r, 1/8r, 60, 0.2]].freeze

  def clip(notes = LINE) = MB::Sound.events(*notes, length: 1r, controls: WHEEL).loop

  # The blocks of track :x of +code+ (given its notes), +wire+ lines typed
  # before the first; the first channel in one piece.
  def played(code, wire = nil, notes: LINE, blocks: 200, size: 256, before: 0)
    s = session(size)
    c = clip(notes)
    run(s) { knob :cut, 500.0, range: 20.0..20000.0, curve: :exp; track(:x, c, &code); bg :x }
    before.times { s.process_buffer }
    run(s, &wire) if wire
    out = Array.new(blocks) { s.process_buffer[0].dup }
    [Numo::SFloat.hstack(out), s]
  end

  # { what is computed => [a voice of a knob of 500 Hz, the same with +mod+ of the knob written] }
  IN_VOICES = {
    'a product' => ->(v, c) { v.hz.saw.lp4(c * (v.filter_env(0.01, 0.2, 0.3, 0.1) * 2 + 1)) * v.amp_env },
    'a sum' => ->(v, c) { v.hz.saw.lp4(v.filter_env(0.01, 0.2, 0.3, 0.1) * 900 + c) * v.amp_env },
    'a power' => ->(v, c) { v.hz.saw.lp4((c / 100.0) ** (v.velocity + 1.5)) * v.amp_env },
    'a number' => ->(v, c) { v.hz.saw.lp4(c * 2) * v.amp_env },
    'several places at once' => ->(v, c) { r = c.get_sampler; v.hz.saw.lp4(r).hp1(r * 0.25) * v.amp_env },
  }.freeze

  IN_VOICES.each do |what, voice|
    # (each kind by the velocity, one by the wheel and by the key too)
    { velocity: ->(v) { v.velocity }, **(what == 'a product' ? { modwheel: ->(v) { v.cc(1) }, key: ->(v) { v.keytrack } } : {}) }.each do |word, source|
      it "moves a knob in #{what} by #{word.inspect} in each voice, as written in the code" do
        code, = played(->(c) { c.synth(voices: 3, seed: 3) { |v| voice.(v, source.(v).around(MB::Sound.knob(:cut), 1.5.oct)) } }, notes: WIRED_CHORD)
        plain, = played(->(c) { c.synth(voices: 3, seed: 3) { |v| voice.(v, MB::Sound.knob(:cut)) } }, notes: WIRED_CHORD)
        wired, s = played(->(c) { c.synth(voices: 3, seed: 3) { |v| voice.(v, MB::Sound.knob(:cut)) } },
                          -> { wire :cut, word, 1.5.oct }, notes: WIRED_CHORD)
        expect((wired - code).abs.max).to be < 2e-4
        expect((wired - plain).abs.max).to be > 0.01
        expect(s.knob_named(:cut).cables.map(&:name)).to eq([word])
      end
    end
  end

  # One filter after the voices, and a sound without a synth.
  AFTER_VOICES = {
    'one voice' => [->(c, k) { c.synth(voices: 1, seed: 3) { |v| v.hz.saw * v.amp_env }.lp4(k) }, LINE],
    'several voices' => [->(c, k) { c.synth(voices: 3, seed: 3) { |v| v.hz.saw * v.amp_env }.lp4(k) }, WIRED_CHORD],
    'several voices, in arithmetic' => [->(c, k) { c.synth(voices: 3, seed: 3) { |v| v.hz.saw * v.amp_env }.lp4(k * 2 + 50) }, WIRED_CHORD],
    'no synth' => [->(c, k) { n = c.notes; (n.hz.saw * n.amp_env).lp4(k) }, LINE],
  }.freeze

  AFTER_VOICES.each do |what, (sound, notes)|
    it "moves a filter after #{what} by the wheel, as written in the code, and by the notes" do
      code, = played(->(c) { sound.(c, c.notes.cc(1).around(MB::Sound.knob(:cut), 1.5.oct)) }, notes: notes)
      plain, = played(->(c) { sound.(c, MB::Sound.knob(:cut)) }, notes: notes)
      wired, = played(->(c) { sound.(c, MB::Sound.knob(:cut)) }, -> { wire :cut, :modwheel, 1.5.oct }, notes: notes)
      expect((wired - code).abs.max).to be < 2e-4
      expect((wired - plain).abs.max).to be > 0.01
      # (nothing is in the graph but the cable: at any buffer size alike)
      small, = played(->(c) { sound.(c, MB::Sound.knob(:cut)) }, -> { wire :cut, :modwheel, 1.5.oct }, notes: notes, size: 100, blocks: 512)
      expect((wired - small).abs.max).to be < 2e-4

      %i[velocity key gate].each do |word|
        moved, s = played(->(c) { sound.(c, MB::Sound.knob(:cut)) }, -> { wire :cut, word, 1.5.oct }, notes: notes)
        expect((moved - plain).abs.max).to be > 0.01, "#{word} moved nothing"
        expect(s.knob_named(:cut).cables[0].lanes.length).to eq(1)
        next unless word == :velocity
        again, = played(->(c) { sound.(c, MB::Sound.knob(:cut)) }, -> { wire :cut, word, 1.5.oct }, notes: notes, size: 100, blocks: 512)
        expect((moved - again).abs.max).to be < 2e-4
      end
    end
  end

  it 'lands while it plays with no jump, comes out again, and undo and redo! have it back' do
    code = ->(c) { AFTER_VOICES['several voices'][0].(c, MB::Sound.knob(:cut)) }
    plain, = played(code, notes: WIRED_CHORD, before: 40, blocks: 400)
    wired, s = played(code, -> { wire :cut, :gate, 1.oct }, notes: WIRED_CHORD, before: 40, blocks: 100)
    expect((wired - plain[0...wired.length]).abs[0...16].max).to be < 0.01
    # (the gate is open: brighter, and no step as it opens)
    expect(wired[0...2560].diff.abs.max).to be < wired[2560..].diff.abs.max * 1.2
    expect(s.knob_named(:cut).cables.map(&:name)).to eq([:gate])
    run(s) { undo }
    more = Numo::SFloat.hstack(Array.new(300) { s.process_buffer[0].dup })
    expect((more[-9600..] - plain[-9600..]).abs.max).to be < 1e-3
    run(s) { redo! }
    s.process_buffer
    expect(s.knob_named(:cut).cables[0].lanes.length).to eq(1)
    run(s) { unwire :cut }
    s.process_buffer
    expect(s.knob_named(:cut).cables).to be_empty
  end

  it 'runs in the plan of the filter once it has landed' do
    code = ->(c) { AFTER_VOICES['several voices'][0].(c, MB::Sound.knob(:cut)) }
    _, s = played(code, -> { wire :cut, :velocity, 1.oct }, notes: WIRED_CHORD, before: 40, blocks: 100)
    l = s.knob_named(:cut).cables[0].lanes[0]
    expect(l.old.follow).to be_nil
    region = MB::Sound::Plan.holding_region(l.map)
    expect(region).not_to be_nil
    expect(region).to equal(MB::Sound::Plan.holding_region(l.node))
  end

  # (what a landing may not do on the render thread, counted as in
  # member_cables_spec: 88 ms at digibrass's 10 voices when it did)
  { 'in arithmetic in the voices' => -> { MB::Sound::L.inst.house_bass }, 'after the voices' => ->{ ->(c) { AFTER_VOICES['several voices'][0].(c, MB::Sound.param(:cutoff, 500.0, range: 20.0..20000.0)) } } }.each do |what, sound|
    it "lands and leaves #{what} with the plans running, rebuilt elsewhere, and no walk of a graph" do
      rebuilds = MB::Sound::Plan.rebuilds
      MB::Sound::Plan.rebuilds = :next_span
      s = session
      c = clip(WIRED_CHORD)
      code = sound.call
      run(s) { code.is_a?(Proc) ? track(:x, c, &code) : track(:x, c, code); bg :x }
      60.times { s.process_buffer }
      counts = Hash.new(0)
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:note_change).and_wrap_original { |m, node| counts[:structural] += 1 if node.nil?; m.call(node) }
      allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:held?).and_wrap_original { |m, *a| m.call(*a).tap { |r| counts[:held] += 1 if r } }
      allow(MB::Sound::GraphNode).to receive(:structure_changed_since).and_wrap_original { |m, *a| m.call(*a).tap { |r| counts[:walks] += 1 if r.nil? } }
      run(s) { wire :'x/cutoff', :velocity, 1.oct }
      40.times { s.process_buffer }
      expect(counts).to eq({})
      run(s) { unwire :'x/cutoff' }
      40.times { s.process_buffer }
      expect(counts).to eq({})
      expect(s.knob_named(:'x/cutoff').resting?).to be(true)
    ensure
      MB::Sound::Plan.rebuilds = rebuilds
    end
  end

  it 'goes with the track as its code is run again, one lane for each filter that plays' do
    code = ->(c) { AFTER_VOICES['several voices'][0].(c, MB::Sound.knob(:cut)) }
    _, s = played(code, -> { wire :cut, :velocity, 1.oct }, notes: WIRED_CHORD, blocks: 30)
    3.times do |i|
      c = clip(WIRED_CHORD)
      run(s) { track(:x, c) { |n| code.(n) * (0.5 + i * 0.1) } }
      800.times { s.process_buffer }
    end
    cable = s.knob_named(:cut).cables[0]
    expect(cable.lanes.length).to be_between(1, 4)
    # (the one that plays has it)
    node = s.instance_exec { @players.values.flat_map { |p| graph_nodes(p.input.nodes) }.grep(MB::Sound::GraphNode::FourPole) }
    expect(node.any? { |f| cable.lanes.any? { |l| l.node.equal?(f) } }).to be(true)
  end

  it 'takes two cables and an LFO on one knob, each of them out again in any order' do
    code = ->(c) { AFTER_VOICES['several voices'][0].(c, MB::Sound.knob(:cut)) }
    plain, = played(code, notes: WIRED_CHORD, before: 20, blocks: 500)
    _, s = played(code, -> { wire :cut, :velocity, 1.oct; wire :cut, :modwheel, 0.5.oct; wire :cut, 0.5.hz.lfo, 0.3.oct }, notes: WIRED_CHORD, before: 20, blocks: 100)
    expect(s.knob_named(:cut).cables.map(&:name)).to eq(%i[velocity modwheel lfo])
    run(s) { unwire :'cut/velocity' }
    50.times { s.process_buffer }
    run(s) { unwire :cut }
    rest = Numo::SFloat.hstack(Array.new(350) { s.process_buffer[0].dup })
    expect((rest[-12800..] - plain[-12800..]).abs.max).to be < 1e-3
  end

  it 'moves a track\'s effect, and says why it can move no bus or drum kit' do
    s = session
    c = clip
    run(s) do
      track(:x, c, fx: ->(x) { x.lp4(knob(:wah, 900, range: 100..5000)) }) { |n| n.synth(voices: 2) { |v| v.hz.saw * v.amp_env } }
      track(:d, seq(MB::Sound::C2).n4.loop) { |k| tr808(k).lp4(knob(:tone, 900, range: 100..5000)) }
      bus(:b) { |x| x.lp4(knob(:room, 900, range: 100..5000)) }
      bg :x
      bg :d
    end
    4.times { s.process_buffer }
    run(s) { wire :wah, :velocity, 1.oct }
    expect(s.knob_named(:wah).cables[0].lanes.map { |l| l.synth.class }).to eq([MB::Sound::GraphNode::Knob::SharedPlace])
    expect { run(s) { wire :tone, :velocity, 1.oct } }.to raise_error(ArgumentError, /no notes play what reads it \(a drum kit/)
    expect { run(s) { wire :room, :modwheel, 1.oct } }.to raise_error(ArgumentError, /no notes play what reads it/)
    expect(s.knobs.keys.grep(/velocity\.amount\z/)).to eq([:'wah/velocity.amount'])
  end

  it 'saves as its line, and a set of it loads and plays as it did' do
    code = ->(c) { c.synth(voices: 2, seed: 4) { |v| v.hz.saw.lp4(MB::Sound.knob(:cut) * (v.filter_env(0.01, 0.2, 0.3, 0.1) + 1)) * v.amp_env }.lp4(MB::Sound.knob(:cut)) }
    _, s = played(code, -> { wire :cut, :gate, 1.oct; wire :cut, :velocity, 0.5.oct }, notes: WIRED_CHORD, blocks: 4)
    text = run(s) { MB::Sound::GraphIO.dump(s.arrangement) }
    expect(text).to match(/^wire :cut, :gate, 1\.0\.oct$/).and match(/^wire :cut, :velocity, 0\.5\.oct$/)
    t = session
    run(t) { MB::Sound::GraphIO.load(text, session: t); play }
    got = Numo::SFloat.hstack(Array.new(200) { t.process_buffer[0].dup })
    want, = played(code, -> { wire :cut, :gate, 1.oct; wire :cut, :velocity, 0.5.oct }, notes: WIRED_CHORD, blocks: 200)
    plain, = played(code, notes: WIRED_CHORD, blocks: 200)
    expect((got - want).abs.max).to be < 2e-4
    expect((got - plain).abs.max).to be > 0.01
  end

  # (each voice's own arithmetic follows its own note; this is one number for
  # them all, and followed the first voice's)
  it 'moves arithmetic that all the voices read by the newest note, in time through rests' do
    code = ->(c) { m = MB::Sound.knob(:cut) * 2; c.synth(voices: 3, seed: 3) { |v| v.hz.saw.lp4(m) * v.amp_env } }
    inside = ->(c) { c.synth(voices: 3, seed: 3) { |v| v.hz.saw.lp4(MB::Sound.knob(:cut) * 2) * v.amp_env } }
    out, s = played(code, -> { wire :cut, :velocity, 1.5.oct }, notes: WIRED_CHORD)
    lanes = s.knob_named(:cut).cables[0].lanes
    expect(lanes.map { |l| l.synth.class }).to eq([MB::Sound::GraphNode::Knob::SharedPlace])
    # (the last note, at 0.2, is the newest from 1 s on)
    expect(lanes[0].map.source_node.cursor).to eq(200 * 256 / 48000r)
    expect(lanes[0].map.source_node.value).to be_within(0.01).of(0.2)
    # (the wheel is one for the keyboard: the same wherever the `* 2` is)
    wheel = [code, inside].map { |c| played(c, -> { wire :cut, :modwheel, 1.5.oct }, notes: WIRED_CHORD)[0] }
    expect((wheel[0] - wheel[1]).abs.max).to be < 2e-4
    small, = played(code, -> { wire :cut, :velocity, 1.5.oct }, notes: WIRED_CHORD, size: 100, blocks: 512)
    expect((small - out).abs.max).to be < 2e-4

    # (every voice asleep for most of a bar)
    _, s = played(code, -> { wire :cut, :velocity, 1.5.oct }, notes: [[0r, 1/8r, 48, 0.9]], blocks: 1500)
    expect(s.knob_named(:cut).cables[0].lanes[0].map.source_node.cursor).to be_within(0.2).of(1500 * 256 / 48000r)
  end

  it 'starts from the notes held as it is typed: their gate, the newest one\'s velocity and key' do
    code = ->(c) { AFTER_VOICES['several voices'][0].(c, MB::Sound.knob(:cut)) }
    held = [[0r, 1r, 48, 0.9], [1/8r, 7/8r, 55, 0.4]]
    { gate: 1.0, velocity: 0.4, key: -5 / 12.0 }.each do |word, value|
      _, s = played(code, -> { wire :cut, word, 1.oct }, notes: held, before: 100, blocks: 30)
      expect(s.knob_named(:cut).cables[0].lanes[0].map.source_node.value).to be_within(0.01).of(value), word.to_s
    end
    # (the same as wired from the start, once it has faded in)
    late, = played(code, -> { wire :cut, :gate, 1.oct }, notes: held, before: 100, blocks: 200)
    early, = played(code, -> { wire :cut, :gate, 1.oct }, notes: held, blocks: 300)
    expect((late[-12800..] - early[-12800..]).abs.max).to be < 2e-3
    # (one voice keeps its held note another way)
    mono = ->(c) { AFTER_VOICES['one voice'][0].(c, MB::Sound.knob(:cut)) }
    { [[0r, 1r, 48, 0.9]] => 100, held => 100 }.each do |notes, before|
      _, s = played(mono, -> { wire :cut, :gate, 1.oct }, notes: notes, before: before, blocks: 30)
      expect(s.knob_named(:cut).cables[0].lanes[0].map.source_node.value).to be_within(0.01).of(1.0)
      from_start, = played(mono, -> { wire :cut, :gate, 1.oct }, notes: notes, blocks: 450)
      typed, = played(mono, -> { wire :cut, :gate, 1.oct }, notes: notes, before: before, blocks: 350)
      expect((typed[-25600..] - from_start[-25600..]).abs.max).to be < 2e-3 # (past the notes' ends)
    end
    # (a key still down whose voice was taken)
    stolen = [[0r, 1r, 48, 0.9], [1/16r, 1/8r, 55, 0.4], [1/8r, 1/16r, 60, 0.4], [3/16r, 1/16r, 64, 0.4]]
    two = ->(c) { c.synth(voices: 2, spares: 0, seed: 3) { |v| v.hz.saw * v.amp_env }.lp4(MB::Sound.knob(:cut)) }
    ends = [0, 100].map { |b| played(two, -> { wire :cut, :gate, 1.oct }, notes: stolen, before: b, blocks: 160 - b)[1].knob_named(:cut).cables[0].lanes[0].map.source_node.value }
    expect(ends).to match([be_within(0.01).of(1.0), be_within(0.01).of(1.0)])
    # (in a voice too)
    voice = ->(c) { c.synth(voices: 3, seed: 3) { |v| v.hz.saw.lp4(MB::Sound.knob(:cut)) * v.amp_env } }
    _, s = played(voice, -> { wire :cut, :gate, 1.oct }, notes: held, before: 100, blocks: 30)
    expect(s.knob_named(:cut).cables[0].lanes.map { |l| l.map.source_node.value }.max(2)).to eq([1.0, 1.0])
  end

  # (a stage's time is read by the parameter and by its GM scaling; both were
  # places, so the cable moved it twice, and both let go of one branch: the
  # second stopped the render, seed 186 of knobs-next-3's fuzz)
  it "moves the time of a stage of digibrass's envelope" do
    s = session(800)
    run(s) { track(:x, seq(36, [48, 52, 55], nil, 55).n8.loop, MB::Sound::L.inst.digibrass); bg :x }
    10.times { s.process_buffer }
    %i[modwheel velocity].each { |src| run(s) { wire :"x/env[3]/segment[3]/time", src, 1.0 }; 60.times { s.process_buffer } }
    expect(run(s) { wires.length }).to eq(2)
    cables = s.param_knob(:"x/env[3]/segment[3]/time").cables
    expect(cables.map { |c| c.lanes.map { |l| l.root[1] }.tally }).to eq([{ 'segment[3]/time': 10 }] * 2)
    expect(5.times.map { s.process_buffer[0].abs.max }.max).to be > 0.001
  end

  # (the cable was listed and moved nothing)
  it 'moves a rack\'s filter after the voices, also as the track\'s code is run again and after a load' do
    line = ->(seed) {
      proc {
        dub = arack(:dub) { |x| x.lp4(knob(:cut, 700.0, range: 100.0..8000.0, curve: :exp)) }
        track(:x, events(*LINE, length: 1r).loop) { |c| dub.(c.synth(voices: 3, seed: seed) { |v| v.hz.saw * v.amp_env }) }
      }
    }
    moved = ->(s) {
      node = s.instance_exec { @players.values.select(&:current?).flat_map { |p| graph_nodes(p.input.nodes) }.grep(MB::Sound::GraphNode::FourPole) }
      k = s.knobs.values.find { |x| x.name.to_s.end_with?('dub/cut') }
      node.length == 1 && MB::Sound::GraphNode.climb_tee_tree(node[0].declared_value(:cutoff)).then { |m| k.cables[0].lanes.any? { |l| l.node.equal?(node[0]) && l.map.equal?(m) } }
    }
    s = session
    run(s, &line.(3))
    run(s) { bg :x }
    20.times { s.process_buffer }
    run(s) { wire :'dub/cut', :velocity, 2.oct }
    20.times { s.process_buffer }
    expect(moved.(s)).to be(true)
    text = run(s) { MB::Sound::GraphIO.dump(s.arrangement) }
    run(s, &line.(4))
    600.times { s.process_buffer }
    expect(moved.(s)).to be(true)

    t = session
    run(t) { arack(:dub) { |x| x.lp4(knob(:cut, 700.0, range: 100.0..8000.0, curve: :exp)) }; MB::Sound::GraphIO.load(text, session: t); play }
    20.times { t.process_buffer }
    expect(moved.(t)).to be(true)
  end

  # Every library sound with a cutoff on its panel (the ones that can't would be
  # named here with why; none are).  Before, 19 of 37 refused the wheel.
  describe 'on a library sound' do
    names = MB::Sound::L.inst.entries.select { |e| e.params.key?(:cutoff) }.map(&:name)
    always = %i[acid breaks pulse_bass] # (one of each kind that refused)

    it 'has sounds with a cutoff' do
      expect(names.length).to be >= 37
      expect(names).to include(*always, :house_bass)
    end

    def library(name, word = nil)
      s = session
      c = MB::Sound.events(*LINE, length: 1r, controls: { cc1: { points: [[0r, 1.0]] } }).loop
      run(s) { track(:x, c, MB::Sound::L.inst[name]); bg :x; wire :'x/cutoff', word, -1.5.oct if word }
      Numo::SFloat.hstack(Array.new(60) { s.process_buffer[0].dup })
    end

    def rms(x) = Math.sqrt((Numo::DFloat.cast(x)**2).mean)

    SweepSample.rows(names, daily: 1, full: 8) do |name, i, tier|
      tier = { swept: true } if always.include?(name)
      it "moves #{name}'s cutoff by the wheel and the notes", **tier, render_budget: { seconds: 60, reason: 'an instrument played with and without its cables' } do
        plain = library(name)
        [:modwheel, *SweepSample.take(%i[velocity key gate], 1, i)].each do |word|
          expect(rms(library(name, word) - plain) / rms(plain)).to be > 0.001, "#{word} doesn't move #{name}"
        end
      end
    end
  end

  # The insert is put on once the patch's own nodes have their cables: one on
  # its settings went dead, still listed, as the track was built again.
  describe 'on a setting of the track\'s effect insert' do
    chains = {
      'a library effect\'s' => [-> { MB::Sound::L.fx.bass_echo_bus }, :"x/fx/drive", 0.5],
      'a knob of the set\'s in a block' => [-> { ->(x) { x.lp4(MB::Sound.knob(:wah, 900, range: 100..5000)) } }, :wah, 1.5.oct],
    }
    ways = { 'plays from its next `bg`' => :bg, 'is typed again' => :line }

    # Largest difference that the cable makes after +way+ (nil: wired before
    # the track plays), and its session.
    def cable_moves(chain, name, amount, way)
      last = nil
      outs = [true, false].map { |wired|
        s = last = session(256)
        c = clip
        line = -> { track(:x, c, MB::Sound::L.inst.acid, fx: chain.call) }
        run(s, &line)
        run(s) { bg :x } if way
        40.times { s.process_buffer }
        run(s) { wire name, :velocity, amount } if wired
        case way
        when :line then run(s, &line); 400.times { s.process_buffer }
        when :bg then run(s) { stop :x }; 60.times { s.process_buffer }; run(s) { bg :x, on: :now }
        else run(s) { bg :x }
        end
        60.times { s.process_buffer }
        out = Numo::SFloat.hstack(Array.new(200) { s.process_buffer[0].dup })
        next out unless wired
        yield s if block_given?
        out
      }
      (outs[0] - outs[1]).abs.max
    end

    chains.each do |what, (chain, name, amount)|
      ways.each { |how, way| it("goes on moving #{what} as the track #{how}") { expect(cable_moves(chain, name, amount, way)).to be > 0.005 } }
      it("moves #{what} where it was wired before the track played") { expect(cable_moves(chain, name, amount, nil)).to be > 0.005 }
    end

    it 'is saved with the set' do
      chain, name, amount = chains.values[0]
      text = nil
      cable_moves(chain, name, amount, ways.values[0]) { |s| text = run(s) { MB::Sound::GraphIO.dump(s.arrangement) } }
      expect(text).to match(%r{^wire :"x/fx/drive", :velocity})
      expect(text).not_to include("isn't saved")
    end
  end
end
