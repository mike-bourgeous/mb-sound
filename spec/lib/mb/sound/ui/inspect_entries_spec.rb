require_relative '../../../../support/ui_helpers'

# The gatherer view (live-params-1): every setting of a track's rows as
# UI::Inspect::Entry records (kind, state, range, relevance, touched),
# defaults the code left out included, labels short and unique per
# section, names unique per track, and one write path (UI::Inspect.write:
# journaled console lines, so takes record them).
RSpec.describe(MB::Sound::UI::Inspect::Entry, :aggregate_failures) do
  let(:inspect) { MB::Sound::UI::Inspect }

  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A Session with instrument +inst+ on track :x (playing +clip+ when
  # given, else idle) and the track's entries.
  def setup(inst, clip: nil)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) do
      inst.is_a?(Proc) ? MB::Sound.track(:x, &inst) : MB::Sound.track(:x, inst)
      MB::Sound.bg(:x, clip) if clip
    end
    4.times { s.process_buffer } if clip
    g = inspect::Gatherer.new
    [s, g, g.entries(s, :x)]
  end

  def sections(g, s, entries)
    info = g.call(s, { track: :x })
    entries.group_by { |e| [info.nodes[e.row].section, info.nodes[e.row].voice] }
  end

  # (neon_poly had its LFO's 0.55 on two faders, one a knob and one to bind)
  it "shows a voice LFO's rate once, as the knob it is" do
    _, _, es = setup(->(c) { c.synth(voices: 1) { |v| v.hz.saw.lp4(v.lfo(0.55, depth: 0.28) * 500 + 900) * v.amp_env } }, clip: MB::Sound.seq(MB::Sound::C3).n4.loop)
    expect(es.select { |e| e.value == 0.55 }.map { |e| [e.name.to_s.end_with?('/tone/frequency'), e.state] }).to eq([[true, :live]])
  end

  # (five sounds of the library round a control: dither came before
  # overtone_dance's own steps)
  it 'puts a dither the code gives with the main settings, and one it leaves out behind them' do
    _, _, es = setup(->(c) { c.synth(voices: 1) { |v| v.hz.saw.crush(bits: 5, dither: 0.4) * v.amp_env }.quantize(0.1) }, clip: MB::Sound.seq(MB::Sound::C3).n4.loop)
    by = es.select { |e| e.label.end_with?('dither') }.to_h { |e| [e.state, e.relevance] }
    expect(by).to eq(live: 2, rebuild: inspect::Entries::DETAIL)
  end

  # (overtone_dance: `aclip 0..1`'s 22nd was the second `aclip 0..12`)
  it 'numbers rows named by a range so that none reads as another range' do
    entry = inspect::Entry.new(id: [1], name: nil, label: 'max', kind: :structural, state: :fixed, value: 1, param: nil, range_from: :guess, relevance: 3)
    rows = Array.new(22) { [:amp, 'aclip 0..1', nil, nil, entry] } + Array.new(3) { [:amp, 'aclip 0..12', nil, nil, entry] } + Array.new(2) { [:amp, 'env', nil, nil, entry] }
    labels = inspect::Entries.labels(rows).map(&:label)
    expect(labels.uniq.length).to eq(labels.length)
    expect(labels).to include('aclip 0..1 max', 'aclip 0..1 22 max', 'aclip 0..12 max', 'aclip 0..12 2 max', 'env max', 'env2 max')
  end

  it "lists an instrument's knobs, literals, defaults, and counts, each with a stable id, a range, and a short unique label", every_track: false do
    s, g, es = setup(:clean_reese)
    expect(es.map(&:kind).uniq).to contain_exactly(:declared, :written, :default, :structural)
    expect(es.map(&:id).uniq.length).to eq(es.length)
    named = es.filter_map(&:name)
    expect(named.uniq.length).to eq(named.length) # (the lowpass's and highpass's quality are two knobs)
    sections(g, s, es).each_value { |l| expect(l.map(&:label).uniq.length).to eq(l.length), l.map(&:label).inspect }

    by = es.to_h { |e| [e.label, e] }
    expect(es.find { |e| e.name == :"x/cutoff" }).to have_attributes(kind: :declared, state: :live, label: 'cutoff')
    expect(by['attack']).to have_attributes(kind: :written, state: :bind, name: :"x/attack", relevance: 1, range_from: :names)
    expect(by['attack'].line).to eq('bind :x, env: :attack')
    expect(by['count']).to have_attributes(kind: :structural, state: :fixed)
    expect(es.find { |e| e.label.end_with?('phase') }).to have_attributes(kind: :default, state: :rebuild, relevance: 3) # (a saw's phase the code left out)
    es.reject { |e| e.kind == :structural }.each do |e|
      expect(e.param).to be_a(MB::Sound::Param), "#{e.label}: #{e.param.inspect}"
      expect(e.range_from).not_to eq(:guess), e.label
    end
    expect(Ractor.shareable?(es)).to eq(true)

    # (the same Entries again while nothing changed)
    expect(g.entries(s, :x)).to eq(es)
  end

  it 'reads defaults a node does not show from its DSL method (a compressor\'s lookahead), and an effect\'s knobs (its knee), with ranges' do
    _s, _g, es = setup(->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.2) }.compress(threshold: -20.db) })
    knee = es.find { |e| e.label.end_with?('knee') }
    expect(knee).to have_attributes(name: :"x/compress/knee", state: :live, value: 6.0, line: nil) # (a knob: live knobs M5)
    expect(MB::Sound::Param.magnitude(knee.param.range.end).to_f).to eq(24.0)
    look = es.find { |e| e.label.end_with?('lookahead') }
    expect(look).to have_attributes(kind: :default, state: :rebuild)
    expect(look.param.range).not_to be_nil
    expect(look.line).to match(/\Abind :x, compress: :lookahead/)
  end

  # (a reverb's wet sat 8th on its FX page at relevance 2)
  it "ranks an effect's main amount (wet, dry, mix, feedback, depth) with the primary controls" do
    _s, _g, es = setup(:ambient_bowl)
    by = es.to_h { |e| [e.label, e] }
    expect(by.fetch('wet').relevance).to eq(1)
    expect(by.fetch('dry').relevance).to eq(1)
    expect(by.fetch('damping').relevance).to eq(2)
    _s, _g, es = setup(:dnb_pluck)
    expect(es.find { |e| e.label.end_with?('mix') }.relevance).to eq(1)
  end

  it "puts a kit voice's tune, decay, and level first, labeled without the voice's name" do
    _s, _g, es = setup(:funk_kit)
    kick = es.select { |e| e.name.to_s.start_with?('x/kick_') }
    expect(kick.map(&:label)).to include('tune', 'decay', 'level')
    expect(kick.select { |e| %w[tune decay level].include?(e.label) }.map(&:relevance).uniq).to eq([1])
    expect(kick.reject { |e| %w[tune decay level].include?(e.label) }.map(&:relevance).uniq).not_to include(1)
    expect(kick.map(&:voice).uniq).to eq([:kick])
    expect(kick.select(&:focus).map(&:label)).to contain_exactly('tune', 'decay', 'level')
  end

  it 'writes through one journaled line: a literal binds and turns, then is a live knob, marked touched', every_track: false do
    s, g, es = setup(:clean_reese, clip: MB::Sound.seq(MB::Sound::C3).n4.loop)
    attack = es.find { |e| e.label == 'attack' }
    take = MB::Sound::Take.new(session: s)
    before = MB::Sound::Take.active
    MB::Sound::Take.instance_variable_set(:@current, take)
    begin
      MB::Sound::Session.with_context(session: s) { inspect.write(s, attack, 0.02) }
    ensure
      MB::Sound::Take.instance_variable_set(:@current, before)
    end
    expect(take.lines.map(&:code)).to eq(['bind :x, env: :attack, on: :now; turn :"x/attack", 0.02'])
    4.times { s.process_buffer }
    expect(s.knob_named(:"x/attack").value).to be_within(1e-12).of(0.02)

    after = g.entries(s, :x).find { |e| e.name == :"x/attack" }
    expect(after).to have_attributes(kind: :written, state: :live, touched: true, value: 0.02, id: [:knob, :"x/attack"])
    expect(g.entries(s, :x).reject { |e| e.name == :"x/attack" }.map(&:touched).uniq).to eq([false])

    # (a knob turns with one turn line)
    MB::Sound::Session.with_context(session: s) { inspect.write(s, after, 0.03) }
    4.times { s.process_buffer }
    expect(s.knob_named(:"x/attack").value).to be_within(1e-12).of(0.03)

    fixed = g.entries(s, :x).find { |e| e.state == :fixed }
    expect { inspect.write(s, fixed, 1) }.to raise_error(ArgumentError, /is fixed/)
  end

  # (surface-friction-2: binding a house bass's sine phase took its saw
  # phase off the rows: the saw's would-be knob had the bound name, both
  # phases at 0, and the gatherer took it for the bound literal)
  it "keeps a literal whose bind would take a bound literal's name as a setting of its own (two free oscillators' phases)" do
    # (oscillators notes don't restart: a restarted one's phase is a cell)
    s, g, es = setup(->(c) { c.synth { |v| (v.hz.sine.free + v.hz.saw.free) * v.amp_env } }, clip: MB::Sound.seq(MB::Sound::D1.n8).loop)
    phases = es.select { |e| e.label.end_with?('phase') }
    # (the saw's row first since every track's inner numbers are cells:
    # the sine's level on the sum is a cell, its row after; live knobs M3b)
    expect(phases.map { |e| [e.label, e.name, e.state] }).to eq([['saw phase', :"x/phase", :rebuild], ['sine phase', :"x/sine_phase", :rebuild]])
    expect(s.knob_named(:"x/phase")).to be_nil # (a default bound while building: no knob until its bind)
    MB::Sound::Session.with_context(session: s) { inspect.write(s, phases[0], 0.25) }
    40.times { s.process_buffer }
    after = g.entries(s, :x).select { |e| e.label.end_with?('phase') }
    expect(after.map { |e| [e.label, e.name] }).to eq([['saw phase', :"x/phase"], ['sine phase', :"x/sine_phase"]])
    expect(after[1].line).to eq('bind :x, sine: :phase, as: :"x/sine_phase"')
  end

  # (surface-hands-on-2's sweep: braam's and sine_sub's graph documents
  # have a param named like their `saw` call; `bind :t, saw: :phase` read
  # as the param :saw following a knob :phase)
  it "binds a call named like a graph document's param (braam's saw phase)" do
    s, _g, es = setup(:braam)
    phase = es.find { |e| e.line == 'bind :x, saw: :phase' }
    expect(phase).not_to be_nil
    MB::Sound::Session.with_context(session: s) { inspect.write(s, phase, 0.25) }
    s.process_buffer
    expect(s.knob_named(phase.name).value).to be_within(1e-12).of(0.25)
    expect(s.knob_named(:phase)).to be_nil # (no knob :phase was made to follow)
  end

  # (draw-freeze-1: an instrument's node names come from its document, and
  # lead to what plays)
  it "reaches nothing live through an instrument's node names" do
    s, g, = setup(:init, clip: MB::Sound.seq(MB::Sound::A1).n1.loop)
    info = g.call(s, { track: :x })
    expect(info.nodes.map(&:label)).to include('osc1', 'filter')
    texts = info.nodes.flat_map { |n| [n.label, n.what, *n.dest, n.params.name, *n.params.values.values.flat_map { |v| [v.unit, v.label, v.detail] }] }.grep(String)
    expect(texts.reject { |x| Ractor.shareable?(x) }).to eq([])
    expect(Ractor.shareable?(info.slots)).to eq(true)
    expect(s.transport).not_to be_frozen
  end

  # (draw-freeze-1: a length knows what it was read from, and the frozen
  # copy of its range froze that oscillator)
  it 'freezes no oscillator a delay time was read from' do
    tone = nil
    _s, _g, es = setup(->(n) { tone = n.hz.saw; 110.hz.saw.delay(55.hz.saw.tap { |t| tone = t }.period, feedback: 0.5) })
    time = es.find { |e| e.line&.include?('delay') && e.label.include?('time') }
    expect(time&.param).not_to be_nil
    expect(tone).not_to be_frozen
    expect(Ractor.shareable?(time.param)).to eq(true)
  end

  # (the maintainer, 2026-12-14, for tempo knobs: "Stepped musical values:
  # 1/64 to 1 bar, straight, dotted, triplet; one value per detent")
  it 'gives a tempo length its musical lengths as choices, one per detent' do
    s = MB::Sound
    ranged, from = s::Param.value_range(:time, 3.n16)
    expect(from).to eq(:musical)
    list = ranged.range
    expect(list.first).to eq(1.n64)
    expect(list.last).to eq(1.n1)
    expect(list).to include(1.n16, 3.n32, 1.n12, 3.n16, 1.n6, 2.n3)
    expect(list.map { |d| s::Param.magnitude(d) }).to eq(list.map { |d| s::Param.magnitude(d) }.sort)
    param = s::Param.new(name: :time, default: ranged)
    i = list.index(3.n16)
    step = 1.0 / (list.length - 1)
    expect(param.value(param.position(3.n16) + step)).to eq(list[i + 1])
    expect(param.value(param.position(3.n16) - step)).to eq(list[i - 1])
    expect(s::Param.for_value(:time, 5.n16).range).to include(5.n16) # (a length off the list joins it)
  end

  # (his note: "tune within 50ms or better at 750ms"; a position step was
  # +194 ms on a 0.1 ms..10 s attack and 40 ms on a linear 0.01..2 s decay)
  it 'steps arrow keys on times and frequencies by a ratio of the value, under 50 ms a press at 750 ms' do
    turned = MB::Sound::UI::KnobTurns.method(:turned)
    step = MB::Sound::UI::KnobTurns::STEP
    {
      :"x/attack" => MB::Sound::Param.for_value(:attack, 0.75),
      :"x/release" => MB::Sound::Param.for_value(:release, 0.75),
      :"x/filter_decay" => (0.01..2.0).at(0.75), # (a preset's declared linear time)
    }.each do |name, default|
      spec = MB::Sound::GraphNode::Knob::Spec.new(name: name, default: default)
      up = turned.(spec, 0.75, step)
      down = turned.(spec, 0.75, -step)
      expect(up - 0.75).to be_between(0.001, 0.05), name.to_s
      expect(0.75 - down).to be_between(0.001, 0.05), name.to_s
      expect(up / 0.75).to be_within(1e-3).of(2**(1 / 24.0)), name.to_s
      fine = turned.(spec, 0.75, -MB::Sound::UI::KnobTurns::FINE)
      expect(0.75 / fine).to be_within(1e-3).of(2**(1 / 240.0)), name.to_s
    end
    cut = MB::Sound::GraphNode::Knob::Spec.new(name: :"x/cutoff", default: (20.0..20000.0).at(1000.0))
    expect(turned.(cut, 1000.0, step) / 1000.0).to be_within(1e-3).of(2**(1 / 24.0))
    spec = MB::Sound::GraphNode::Knob::Spec.new(name: :"x/attack", default: MB::Sound::Param.for_value(:attack, 0.75))
    # (a plain 0..1 knob still steps its position)
    mix = MB::Sound::GraphNode::Knob::Spec.new(name: :"x/mix", default: (0.0..1.0).at(0.5))
    expect(MB::Sound::UI::KnobTurns.turned(mix, 0.5, MB::Sound::UI::KnobTurns::STEP)).to be_within(1e-9).of(0.52)
    # (a time at zero steps its position, a ratio can't leave zero)
    expect(MB::Sound::UI::KnobTurns.turned(spec, 0.0, MB::Sound::UI::KnobTurns::STEP)).to be > 0
  end

  # (his take of 2026-12-27: Right held on an acid's attack, "a 56 second
  # attack"; an envelope's times may leave their range in code)
  it 'stops at the ends of a time that code may set past them, and leaves one beyond an end where it is' do
    turned = MB::Sound::UI::KnobTurns.method(:turned)
    step = MB::Sound::UI::KnobTurns::STEP
    spec = MB::Sound::GraphNode::Knob::Spec.new(name: :"x/env/attack", default: (0.0001..10.0).at(5.0), curve: :exp, clamp: false)
    expect([spec.clamp?, spec.range.end]).to eq([false, 10])
    up = down = 5.147
    500.times { up = turned.(spec, up, step); down = turned.(spec, down, -step) }
    expect([up, down]).to eq([10, spec.range.begin])
    expect([spec.end?(up), spec.end?(9.9)]).to eq([true, false])
    expect(turned.(spec, 12.0, step)).to eq(12)
    expect(turned.(spec, 12.0, -step)).to be_between(11, 12)
  end
end

# The entries sweep (live-params-1): every shipped instrument's entries
# (the first ones and the kits always; the rest in the slow tier) have
# unique ids and names, labels unique within a section and drum voice, a
# Param on every setting that turns, and a range that isn't a guess except
# for the listed internals.  A new DSL setting without a range, a label
# clash, or an error while gathering (the gatherer leaves a track without
# entries then) fails here.
RSpec.describe('Inspector entries sweep (live-params-1)', :aggregate_failures) do
  ALL_INSTRUMENTS = MB::Sound::Library.index.entries(kind: :instrument).map(&:name)
  KITS = %i[funk_kit clack_kit jungle_perc dnb_drums].freeze
  # Instruments whose idle graph doesn't build (nothing to list), with why.
  NO_ENTRIES = { funk_perc: 'its patch does not build from a test note (an idle track shows an error)' }.freeze
  # Entry labels whose range is a guess, with why.
  GUESSED = {}.freeze

  after { MB::Sound.rewind }

  (ALL_INSTRUMENTS.first(8) | KITS | SlowTier.slow_tier(ALL_INSTRUMENTS, keep: 0)).each do |inst|
    next if NO_ENTRIES.key?(inst)

    it "gathers #{inst}'s entries" do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false)
      begin
        MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, inst) }
        g = MB::Sound::UI::Inspect::Gatherer.new
        info = g.call(s, { track: :x })
        expect(info.error).to be_nil
        es = info.nodes.flat_map(&:entries)
        expect(es).not_to be_empty
        expect(es.map(&:id).uniq.length).to eq(es.length)
        named = es.filter_map(&:name)
        expect(named.uniq.length).to eq(named.length), named.tally.select { |_, v| v > 1 }.inspect
        # (a page: a section's settings without a voice beside one voice's)
        es.group_by { |e| info.nodes[e.row].section }.each do |sec, l|
          voices = l.map(&:voice).uniq
          (voices.compact.empty? ? [nil] : voices.compact).each do |v|
            page = l.select { |e| e.voice.nil? || e.voice == v }
            clash = page.map(&:label).tally.select { |_, c| c > 1 }
            expect(clash).to be_empty, "#{sec}/#{v.inspect}: #{clash.keys.join(', ')}"
          end
        end
        expect(es.map(&:voice)).to eq(es.map { |e| info.nodes[e.row].voice })
        expect(es.map(&:label)).not_to include('filter_or_type', 'in_place')
        es.each do |e|
          next if e.kind == :structural || !e.value.is_a?(Numeric)

          expect(e.param).not_to be_nil, "#{e.label} (#{e.kind}, #{e.state}) has no Param"
          expect(e.range_from == :guess && !GUESSED.key?(e.label)).to eq(false), "#{e.label}: its range is a guess (Param::Settings has no entry)"
        end
        expect(es.reject { |e| Ractor.shareable?(e) }.map(&:label)).to eq([])
      ensure
        s.close
      end
    end
  end
end
