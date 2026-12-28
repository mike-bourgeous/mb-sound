# A track given another instrument (or a line that is refused) and the sound
# still playing: what each may touch.  While the two shared the track's knobs
# by name, four things leaked from one to the other (the study of 151 knob
# bugs, 2026-12-21): a refused line's numbers into COMPARE, the old panel's
# paths into the new sound, the voices of builds nobody plays into a live
# cable, and the waiting instrument's kinds and ranges into the knobs under
# the hands.  Since 2026-12-22 each sound owns its knobs (Session::Sounds; the
# maintainer: "Each sound owns its knobs"): #knob is what a typed name means,
# the newest sound's, and #heard what a hand is on.  His answers: a fader
# moved while a new instrument waits for its bar turns the sound heard, and
# the new one starts at its own numbers; a live cable goes with the instrument
# it was wired on, and `undo` brings both back.
RSpec.describe('a track line, and the sound that plays until it lands', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # (a bar is 30 buffers)
  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true,
                               transport: MB::Sound::Sequence::Transport.new(bpm: 480))
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  # Runs each line (a word is that instrument on the track), +blocks+ buffers
  # after each (past the next bar by default).  Returns what they printed.
  def run(s, *lines, blocks: 36)
    said = StringIO.new
    lines.each do |l|
      l = "track :x, seq(A2, C3, E3).n8.loop, L.inst.#{l}" if l.match?(/\A[a-z_]+\z/) && !%w[undo].include?(l)
      out = $stdout
      begin
        $stdout = said
        MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(l) }
      ensure
        $stdout = out
      end
      blocks.times { s.process_buffer }
    end
    said.string
  end

  def playing(instrument) = session.tap { |s| run(s, instrument, 'bg :x') }
  def knob(s, path) = s.knob_named(:"x/#{path}")
  def heard(s, path) = s.heard_view { s.knob_named(:"x/#{path}") }
  def compare(s) = MB::Sound::Session.with_context(session: s) { MB::Sound.compare(:x) }

  REFUSED_LINE = 'track :x, seq(A2, C3, E3).n8.loop, L.inst.jungle_keys.with(nothing: { here: 1 })'.freeze

  describe 'a refused line' do
    it "leaves COMPARE the sound's own numbers, then and after the good line" do
      s = playing('init')
      expect { run(s, REFUSED_LINE) }.to raise_error(/nothing: \{ here: \}/)
      expect(compare(s)).to include('nothing to compare')
      run(s, 'jungle_keys')
      expect(knob(s, 'decay').latest_value).to eq(4.5)
      # (no edits: what there is to compare is the instrument before)
      expect(compare(s)).to include('BEFORE is heard: init')
      expect(compare(s)).to include('AFTER is heard: jungle_keys')
      expect(knob(s, 'decay').latest_value).to eq(4.5)
    end

    it "leaves a knob of the user's under the track's name the user's" do
      s = playing('acid')
      run(s, 'knob :"x/decay", 1.0, range: 0.1..8.0')
      k = knob(s, 'decay')
      expect { run(s, REFUSED_LINE) }.to raise_error(/nothing: \{ here: \}/)
      expect(MB::Sound::Arrangement::TrackKnobs.written_value(k)).to be_nil
      run(s, 'acid')
      expect(k.cell).to be_nil
      expect(k.latest_value).to eq(1.0)
    end

    it 'takes out what it built when it is refused after its build' do
      s = playing('acid')
      before = [s.knobs.keys, s.container?(:x).paths.sort]
      ["track :x, seq(C3).n8.loop, L.inst.house_bass, to: :nobus", "track :x, seq(C3).n8.loop, L.inst.house_bass, send: { 3 => 4 }",
       "track :x, seq(C3).n8.loop, L.inst.house_bass, trigger: true, to: :verb"].each do |l|
        expect { run(s, l) }.to raise_error(StandardError)
        expect([s.knobs.keys, s.container?(:x).paths.sort]).to eq(before), l
        expect(compare(s)).to include('nothing to compare')
      end
    end

    it "wires no more voices to a live cable, nor does the instrument's line again" do
      s = playing('init')
      run(s, 'wire :"x/cutoff", :velocity, 1.oct')
      cable = knob(s, 'cutoff').cables.first
      voices = cable.places.length
      expect(voices).to be > 0
      3.times do
        expect { run(s, REFUSED_LINE) }.to raise_error(/nothing: \{ here: \}/)
        expect(cable.places.length).to eq(voices)
      end
      # (the graph a line replaces stays wired while undo holds it; the
      # line's check, which nothing plays, doesn't)
      run(s, 'init')
      expect(cable.places.length).to eq(voices * 2)
      run(s, 'undo')
      heard = s.instance_variable_get(:@players).values.last.input.nodes.flat_map { |n| [n, *n.graph] }.grep(MB::Sound::Synth)
      expect(cable.places.map(&:synth)).to include(*heard)
    end
  end

  it "has none of the last instrument's paths, and undo brings that sound back" do
    s = playing('init')
    old = s.container?(:x)
    was = old.paths.sort
    run(s, 'acid')
    new = s.container?(:x)
    expect(new).not_to equal(old)
    expect(new.paths).not_to include(:fdecay, :wave1)
    expect(s.knobs.values.select { |k| k.sound.equal?(old) }).to eq([])
    after = new.paths.sort
    run(s, 'undo')
    expect(s.container?(:x)).to equal(old)
    expect(old.paths.sort).to eq(was)
    run(s, 'redo!')
    expect(s.container?(:x)).to equal(new)
    expect(new.paths.sort).to eq(after)
  end

  describe 'while the new instrument waits for its bar' do
    it 'keeps the kinds and ranges of the sound heard, and a typed line means the new one' do
      s = playing('acid')
      k = knob(s, 'env/decay')
      seconds = k.spec
      run(s, 'house_bass', blocks: 2)
      expect(heard(s, 'env/decay')).to equal(k)
      expect([k.spec, k.value]).to eq([seconds, 0.671])
      n = knob(s, 'env/decay')
      expect([n.spec.param.type, n.latest_value]).to eq([:duration, 0.1875])
      # (typed: heard when it lands; by a hand: heard now)
      run(s, 'turn :"x/env/decay", 1.n8', blocks: 2)
      MB::Sound::UI.run_line('turn :"x/env/decay", 0.5', s)
      2.times { s.process_buffer }
      expect([k.value, n.latest_value]).to eq([0.5, 0.125])
      36.times { s.process_buffer }
      expect(heard(s, 'env/decay')).to equal(n)
      expect(n.value).to eq(0.125)
      run(s, 'undo', 'undo', 'undo')
      expect([knob(s, 'env/decay'), k.value]).to eq([k, 0.671])
    end

    it 'and the same while an undo of it waits' do
      s = playing('acid')
      k = knob(s, 'env/decay')
      run(s, 'house_bass')
      n = knob(s, 'env/decay')
      run(s, 'undo', blocks: 2)
      expect([heard(s, 'env/decay'), knob(s, 'env/decay')]).to eq([n, k])
      expect([n.spec.param.type, n.value]).to eq([:duration, 0.1875])
      36.times { s.process_buffer }
      expect(heard(s, 'env/decay')).to equal(k)
      expect([k.spec.param.type, k.value]).to eq([:seconds, 0.671])
    end

    it 'comes back by one undo as the hands left it, and the next takes their turns back, the last first' do
      s = playing('acid')
      old = %w[cutoff env_mod].map { |n| knob(s, n) }
      run(s, 'house_bass', blocks: 2)
      ['turn :"x/cutoff", 900', 'turn :"x/env_mod", 1.5', 'turn :"x/cutoff", 1200'].each { |l| MB::Sound::UI.run_line(l, s) }
      play = -> { 36.times { s.process_buffer } }
      play.()
      run(s, 'turn :"x/cutoff", 700') # (house_bass's)
      values = -> { [heard(s, 'cutoff').equal?(old[0]), *old.map(&:latest_value)] }
      expect([values.(), knob(s, 'cutoff').latest_value]).to eq([[false, 1200.0, 1.5], 700.0])
      run(s, 'undo')
      expect([values.(), knob(s, 'cutoff').latest_value]).to eq([[false, 1200.0, 1.5], 200.0])
      run(s, 'undo')
      expect(values.()).to eq([true, 1200.0, 1.5])
      run(s, 'undo')
      expect(values.()).to eq([true, 900.0, 1.5])
      run(s, 'undo')
      expect(values.()).to eq([true, 900.0, 3.0])
      run(s, 'redo!', 'redo!', 'redo!')
      expect([values.(), knob(s, 'cutoff').latest_value]).to eq([[false, 1200.0, 1.5], 200.0])
      # (while the other one waits, the turn goes first)
      s = playing('acid')
      k = knob(s, 'cutoff')
      run(s, 'house_bass', blocks: 2)
      MB::Sound::UI.run_line('turn :"x/cutoff", 900', s)
      run(s, 'undo', blocks: 2)
      expect([k.latest_value, s.queued.map(&:kind)]).to eq([300.0, [:bg]])
    end

    it 'comes back whole where the hands wired and unwired too, each taken back after it, the last first' do
      s = playing('acid')
      run(s, 'wire :"x/cutoff", 0.5.hz.lfo, 0.2.oct')
      k = knob(s, 'cutoff')
      run(s, 'house_bass', blocks: 2)
      ['turn :"x/cutoff/lfo.amount", 0.5', 'unwire :"x/cutoff/lfo"', 'turn :"x/cutoff", 444'].each { |l| MB::Sound::UI.run_line(l, s) }
      36.times { s.process_buffer }
      now = -> { [heard(s, 'cutoff').equal?(k), k.latest_value, k.cables.map { |c| c.amount.latest_value.round(6) }] }
      seen = Array.new(5) { run(s, 'undo'); now.() }
      expect(seen).to eq([[true, 444.0, []], [true, 300.0, []], [true, 300.0, [0.5]], [true, 300.0, [0.2]], [true, 300.0, []]])
    end

    it 'begins a ramp typed at it where it lands' do
      s = playing('acid')
      run(s, 'house_bass', 'turn :"x/cutoff", 1800, over: 1', blocks: 2)
      n = knob(s, 'cutoff')
      expect(n.latest_value).to eq(200.0)
      29.times { s.process_buffer while heard(s, 'cutoff').equal?(n) == false }
      expect(n.value).to be_between(200.0, 300.0)
      36.times { s.process_buffer }
      expect(n.value).to eq(1800.0)
    end

    it 'turns the knob of the sound that plays by then, of a turn for later whose sound left' do
      s = playing('acid')
      run(s, "turn :\"x/cutoff\", 900, at: bar(#{(s.now + 3).ceil})", 'house_bass', blocks: 40)
      expect(heard(s, 'cutoff').value).to eq(200.0)
      120.times { s.process_buffer }
      expect(heard(s, 'cutoff').value).to eq(900.0)
    end

    it 'saves the set with the ranges and numbers it will play, and while an undo waits with those it brings back' do
      s = playing('init')
      run(s, 'pulse_bass', blocks: 2)
      expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'waits')).to match(/^knob :"x\/fenv", \(0\.0\.\.8000\.0\)\.at\(1400\.0\)/)
      s = playing('acid')
      run(s, 'turn :"x/env/decay", 0.7', 'house_bass')
      run(s, 'undo', blocks: 2)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'waits')
      expect(text).to match(/^knob :"x\/env\/decay", .*at\(700\.ms\)/)
      l = session
      MB::Sound::Session.with_context(session: l) { expect { MB::Sound::GraphIO.load(text, session: l) }.not_to raise_error }
      expect([knob(l, 'env/decay').spec.param.type, knob(l, 'env/decay').latest_value]).to eq([:seconds, 0.7])
    end

    it "gives the waiting sound's envelope a tempo length, and the one heard its seconds" do
      s = playing('acid')
      tempo = ->(env) { env.declared_value(:decay).then { |v| v.respond_to?(:graph) && v.graph.any?(MB::Sound::Sequence::TempoNode) } }
      envs = -> { s.container?(:x).entries[:'env/decay'].nodes.map(&:first) }
      heard = envs.()
      run(s, 'house_bass', blocks: 2)
      expect(heard.map(&tempo).uniq).to eq([false])
      expect((envs.() - heard).map(&tempo).uniq).to eq([true])
      36.times { s.process_buffer }
      new = envs.() - heard
      run(s, 'acid', blocks: 2)
      expect((envs.() - heard - new).map(&tempo).uniq).to eq([false])
    end

    it 'brings the old kinds and ranges back after undo and redo inside the bar' do
      s = playing('acid')
      run(s, 'house_bass', 'undo', 'redo!', blocks: 2)
      36.times { s.process_buffer }
      expect([knob(s, 'env/decay').spec.param.type, knob(s, 'cutoff').latest_value]).to eq([:duration, 200.0])
      run(s, 'undo')
      expect([knob(s, 'env/decay').spec.param.type, knob(s, 'env/decay').latest_value]).to eq([:seconds, 0.671])
      run(s, 'turn :"x/env/decay", 0.5')
      expect(knob(s, 'env/decay').latest_value).to eq(0.5)
    end

    it 'brings each sound back where two were tried in one bar, the second without the first one\'s knobs' do
      s = playing('jungle_keys')
      run(s, 'init', "track :x, grid(16, kick: 'x...').loop, L.kit.tr909", blocks: 2)
      36.times { s.process_buffer }
      run(s, 'undo')
      expect([knob(s, 'decay').latest_value, knob(s, 'decay').range]).to eq([0.3, 0.001..10.0])
      run(s, 'undo')
      expect([knob(s, 'decay').latest_value, knob(s, 'decay').range]).to eq([4.5, 0.1..20.0])
    end

    it 'reads a turn in a scheduled block as the instrument the block gave the track' do
      { ['acid', 'house_bass', 'turn :"x/env/decay", 1.n8'] => ['env/decay', 0.125], ['acid', 'init', 'turn :"x/cutoff", 15000.hz'] => ['cutoff', 15_000.0],
        ['init', 'pulse_bass', 'turn :"x/fenv", 3000'] => ['fenv', 3000.0] }.each do |(from, to, turn), (path, want)|
        s = playing(from)
        run(s, "at_bar(#{(s.now + 3).ceil}) { track :x, seq(A2, C3, E3).n8.loop, L.inst.#{to}; #{turn} }", blocks: 130)
        expect(knob(s, path).latest_value).to eq(want), turn
        # (turned twice in the block, too)
        run(s, from, blocks: 40)
        run(s, "at_bar(#{(s.now + 3).ceil}) { track :x, seq(A2, C3, E3).n8.loop, L.inst.#{to}; 2.times { #{turn} } }", blocks: 130)
        expect(knob(s, path).latest_value).to eq(want), "#{turn} twice"
      end
    end

    it 'builds with the number a scheduled block turns a build knob to after its line' do
      s = playing('init')
      run(s, 'turn :"x/sync", 1', blocks: 40)
      synced = s.player_graph(:x).flat_map { |n| n.graph.map(&:class) }.tally
      run(s, "at_bar(#{(s.now + 3).ceil}) { track :x, seq(A2, C3, E3).n8.loop, L.inst.init.with(resonance: 0.3); turn :\"x/sync\", 1 }", blocks: 130)
      expect(knob(s, 'sync').latest_value).to eq(1)
      expect(s.player_graph(:x).flat_map { |n| n.graph.map(&:class) }.tally).to eq(synced)
      run(s, 'turn :"x/sync", 0', blocks: 40)
      expect(s.player_graph(:x).flat_map { |n| n.graph.map(&:class) }.tally).not_to eq(synced)
    end

    it "lands a superseded edit's number with the graph that takes its place, on a later or a sooner frame" do
      block = ->(cutoff, more = '') { "track(:x, seq(A2, C3, E3).n8.loop) { |c| c.synth { |v| (v.hz.saw.lp4(#{cutoff}) * v.env(0.01, 0.2, 0.7, 0.2))#{more} } }" }
      s = session
      run(s, block.(800), 'bg :x', blocks: 4)
      run(s, block.(900, '.softclip(0.5)'), block.(900, '.softclip(0.6)'), blocks: 2)
      expect(knob(s, 'lp4/cutoff').value).to eq(800.0)
      36.times { s.process_buffer }
      expect([knob(s, 'lp4/cutoff').latest_value, knob(s, 'lp4/cutoff').edited?]).to eq([900.0, false])
      run(s, block.(1000, '.softclip(0.6)'))
      run(s, 'fx :x, ->(n) { n.softclip(0.7) }, on: :now', blocks: 2)
      expect(s.queued).to eq([])
      expect(knob(s, 'lp4/cutoff').latest_value).to eq(1000.0)
      run(s, 'undo', 'undo', blocks: 40)
      expect(knob(s, 'lp4/cutoff').latest_value).to eq(900.0)
    end

    it 'cancels with its start' do
      s = playing('init')
      run(s, 'wire :"x/cutoff", :velocity, 1.oct', 'ladder_lead', blocks: 2)
      expect(s.cancel_queued(:x).first.map(&:kind)).to eq([:bg])
      expect(s.queued).to eq([])
      expect([heard(s, 'cutoff').latest_value, heard(s, 'cutoff').cables.length]).to eq([1200.0, 1])
    end

    it "takes the routes of an instrument away with it when a block's code comes, and keeps those of a kit's voices left out" do
      s = playing('init')
      expect(s.container?(:x).paths).to include(:'filter/cutoff', :'filter/drive')
      run(s, 'track(:x, seq(A2, C3, E3).n8.loop) { |c| L.inst.pulse_bass.(c) }', blocks: 40)
      # (pulse_bass has a filter of its own, a plain highpass)
      expect(s.container?(:x).paths).to include(:'filter/filter_type')
      expect(s.container?(:x).paths.grep(/\Afilter\/(drive|resonance|mode)/)).to eq([])
      s = session
      run(s, "track :x, grid(16, kick: 'x...', snare: '..x.').loop, L.kit.tr808", 'bg :x')
      snare = s.container?(:x).entries.select { |q, e| q.start_with?('snare') && e.knob }
      run(s, "bg :x, grid(16, kick: 'x...').loop", 'track :x, L.kit.tr808', blocks: 40)
      still = snare.select { |_, e| s.knob_named(e.knob.name).equal?(e.knob) }
      expect(still).not_to be_empty
      expect(s.container?(:x).paths).to include(*still.keys)
    end

    it "lands the numbers of an instrument a patch block plays with the block's graph, in its ranges" do
      block = ->(name) { "track(:x, seq(A2, C3, E3).n8.loop) { |c| L.inst.#{name}.(c) }" }
      s = session
      run(s, block.('init'), 'bg :x')
      run(s, block.('pulse_bass'), blocks: 2)
      expect([knob(s, 'fenv').value, knob(s, 'cutoff').value]).to eq([2.0, 1200.0])
      36.times { s.process_buffer }
      expect([knob(s, 'fenv').latest_value, knob(s, 'fenv').range, knob(s, 'fenv').edited?]).to eq([1400.0, 0.0..8000.0, false])
    end

    it 'waits with the start of its graph, which a warm-up may hold past the bar' do
      s = playing('init')
      run(s, 'wire :"x/cutoff", :velocity, 1.oct')
      hold = MB::Sound::Session::Warming::WarmHold.new
      allow(s).to receive(:warm_graph).and_return(hold)
      run(s, 'ladder_lead', blocks: 40)
      expect([heard(s, 'cutoff').value, heard(s, 'cutoff').range.end, heard(s, 'cutoff').cables.length]).to eq([1200.0, 20_000.0, 1])
      # (undone while it is held: nothing of it lands)
      run(s, 'undo', blocks: 2)
      expect(s.queued).to eq([])
      expect([knob(s, 'cutoff').value, knob(s, 'cutoff').range.end, knob(s, 'cutoff').cables.length]).to eq([1200.0, 20_000.0, 1])
      # (released, its start lands at once, and the rest on that frame)
      hold = MB::Sound::Session::Warming::WarmHold.new
      allow(s).to receive(:warm_graph).and_return(hold)
      run(s, 'ladder_lead', blocks: 40)
      s.send(:release_warm_hold, hold)
      s.process_buffer
      expect(s.queued).to eq([])
      landed = s.journal.changes.select { |e| e.status == :landed }
      expect(landed.last.kind).to eq(:bg)
      expect(heard(s, 'cutoff')).to equal(knob(s, 'cutoff'))
      expect([knob(s, 'cutoff').latest_value, knob(s, 'cutoff').range.end, knob(s, 'cutoff').cables.length]).to eq([700.0, 12_000.0, 0])
    end

    it 'waits for a stop on its way: the sound still heard keeps its numbers' do
      s = playing('acid')
      run(s, 'stop :x, at: :bar', 'house_bass', blocks: 2)
      expect([heard(s, 'env/decay').value, heard(s, 'env/decay').spec.param.type]).to eq([0.671, :seconds])
      36.times { s.process_buffer }
      expect([knob(s, 'env/decay').latest_value, knob(s, 'env/decay').spec.param.type]).to eq([0.1875, :duration])
      # (or for its next start, where that comes first)
      s = playing('acid')
      run(s, 'stop :x, at: bar(20)', 'house_bass', 'bg :x', blocks: 40)
      expect([knob(s, 'env/decay').latest_value, knob(s, 'env/decay').spec.param.type]).to eq([0.1875, :duration])
    end

    it "keeps the sound's ranges until another document's graph (bg) or effect (fx) lands" do
      s = session
      run(s, 'bg :p, L.inst.init.(seq(C3).n8.loop)', blocks: 40)
      was = s.knob_named(:'p/fenv').range
      run(s, 'bg :p, L.inst.pulse_bass.(seq(C3).n8.loop)', blocks: 2)
      expect(s.knob_named(:'p/fenv').range).to eq(was)
      40.times { s.process_buffer }
      expect(s.knob_named(:'p/fenv').range).to eq(0.0..8000.0)
    end

    it 'builds a kit for the tune it lands with, not the last one\'s' do
      kit = ->(name) { "track :x, grid(16, kick: 'x...').loop, L.kit.#{name}" }
      s = session
      reads = []
      allow(MB::Sound::Arrangement::TrackKnobs).to receive(:build_number).and_wrap_original { |m, k| m.call(k).tap { |v| reads << v if k.name == :'x/tune' } }
      run(s, kit.('tr909'), 'bg :x', 'turn :"x/tune", -6')
      expect(reads.last).to eq(-6)
      run(s, kit.('tr808'))
      expect(reads.last).to eq(0)
      expect(knob(s, 'tune').latest_value).to eq(0)
    end

    it 'turns the sound heard under a hand, and starts the new one at its own number, also where the two were the same' do
      want = playing('ladder_lead')
      s = playing('acid')
      # (both at 0.7 before the hand moves it)
      run(s, "turn :\"x/cutoff\", #{knob(want, 'cutoff').latest_value}")
      run(s, 'ladder_lead', blocks: 2)
      name = :'x/cutoff'
      s.preview_turn(name, 1500.0)
      3.times { s.process_buffer }
      expect(heard(s, 'cutoff').value).to eq(1500.0)
      MB::Sound::UI.run_line(s.gesture_line(name), s)
      36.times { s.process_buffer }
      expect(knob(s, 'cutoff').latest_value).to eq(knob(want, 'cutoff').latest_value)
      expect(knob(s, 'cutoff').edited?).to eq(false)
      # (an inner number too, and undo brings the hand's back)
      inner = :'x/env/sustain'
      s = playing('scan_pad')
      k = s.knob_named(inner)
      own = k.latest_value
      expect(own).to eq(s.tap { run(want, 'scan_pad', 'ladder_lead') } && want.knob_named(inner).latest_value)
      run(s, 'ladder_lead', blocks: 2)
      s.preview_turn(inner, own * 0.5)
      3.times { s.process_buffer }
      36.times { s.process_buffer }
      expect([heard(s, 'env/sustain'), heard(s, 'env/sustain').latest_value]).to eq([knob(s, 'env/sustain'), own])
      run(s, 'undo')
      expect(heard(s, 'env/sustain')).to equal(k)
      expect(k.latest_value).to be_within(1e-6).of(own * 0.5)
    end

    it "lands a redefined block's numbers with its graph" do
      block = ->(cut) { "track(:x, seq(A2, C3, E3).n8.loop) { |c| c.synth { |v| v.hz.saw.lp4(#{cut}) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }" }
      s = session
      run(s, block.(800), 'bg :x')
      run(s, block.(900), blocks: 2)
      expect(knob(s, 'lp4/cutoff').value).to eq(800)
      36.times { s.process_buffer }
      expect(knob(s, 'lp4/cutoff').value).to eq(900)
    end
  end

  describe 'lines typed close together' do
    it 'sees a turn typed in the same gap between blocks, on a knob that rested' do
      s = playing('init')
      run(s, 'turn :"x/cutoff", 900.0', blocks: 0)
      expect(knob(s, 'cutoff').latest_value).to eq(900.0)
      expect(knob(s, 'cutoff').moves_after_next_frame?).to eq(false)
    end

    it 'starts the last of two instruments given while nothing plays at its own numbers' do
      s = session
      run(s, 'init')
      run(s, 'ladder_lead', 'init', blocks: 0)
      s.process_buffer
      expect(%w[cutoff resonance fenv].map { |n| knob(s, n).latest_value }).to eq([1200.0, 0.2, 2.0])
    end

    it "builds an instrument for the clip its line gave, typed twice over a playing kit, and a block over one" do
      kit = "track :x, grid(16, kick: 'x...').loop, L.kit.tr909"
      s = session
      run(s, kit, 'bg :x')
      run(s, 'pulse_bass', 'pulse_bass', blocks: 2)
      36.times { s.process_buffer }
      expect(s.container?(:x).paths).to include(:cutoff)
      s = session
      run(s, kit, 'bg :x')
      run(s, 'track(:x, seq(C3).n8.loop) { |c| c.synth { |v| v.hz.saw.lp4(800) * v.amp_env } }')
      expect(s.container?(:x).paths).to include(:'lp4/cutoff')
      expect(s.arrangement.tracks[:x].clip).to be_a(MB::Sound::Sequence::Clip)
    end
  end

  describe 'live cables' do
    { ':velocity' => :velocity, '0.5.hz.lfo' => :lfo }.each do |source, name|
      it "leave with the instrument at its bar (#{source}), and come back with it at the undo's" do
        s = playing('init')
        run(s, "wire :\"x/cutoff\", #{source}, 1.oct")
        k = knob(s, 'cutoff')
        cable = k.cables.first
        amount = :"cutoff/#{name}.amount"
        said = run(s, 'ladder_lead', blocks: 2)
        expect(said).to include("its live cable :\"x/cutoff/#{name}\" goes with the instrument before")
        expect(said).to include('undo brings')
        expect([heard(s, 'cutoff'), k.cables]).to eq([k, [cable]])
        36.times { s.process_buffer }
        expect([heard(s, 'cutoff').cables, knob(s, 'cutoff').cables, knob(s, amount)]).to eq([[], [], nil])
        run(s, 'undo', blocks: 2)
        expect(heard(s, 'cutoff').cables).to eq([])
        36.times { s.process_buffer }
        expect([heard(s, 'cutoff'), k.cables]).to eq([k, [cable]])
        expect(knob(s, amount).latest_value).to eq(1.0)
        run(s, 'redo!')
        expect([heard(s, 'cutoff').cables, knob(s, amount)]).to eq([[], nil])
      end
    end

    it 'stay through an undo of an instrument that never landed' do
      s = playing('init')
      run(s, 'wire :"x/cutoff", :velocity, 1.oct')
      cable = knob(s, 'cutoff').cables.first
      run(s, 'ladder_lead', 'undo', blocks: 2)
      36.times { s.process_buffer }
      expect(knob(s, 'cutoff').cables).to eq([cable])
      expect(cable.places).not_to be_empty
    end

    it "stay through the same instrument's line again, with other settings too" do
      ['init', 'track :x, seq(A2, C3, E3).n8.loop, L.inst.init.with(resonance: 0.3)'].each do |l|
        s = playing('init')
        run(s, 'wire :"x/cutoff", :velocity, 1.oct', l)
        expect(knob(s, 'cutoff').cables.length).to eq(1), l
      end
    end

    it "aren't wired into the voices of the instrument they leave for, its line typed once or twice" do
      [1, 2].each do |times|
        s = playing('init')
        run(s, 'wire :"x/cutoff", :velocity, 1.oct')
        cable = knob(s, 'cutoff').cables.first
        old = cable.places.map(&:synth).uniq(&:__id__)
        run(s, *(['ladder_lead'] * times), blocks: 2)
        36.times { s.process_buffer }
        expect(cable.places.map(&:synth).uniq(&:__id__) - old).to eq([])
      end
    end

    it 'come back in their places, a muted one muted' do
      s = playing('init')
      run(s, 'wire :"x/cutoff", :velocity, 1.oct', 'wire :"x/cutoff", 0.5.hz.lfo, 0.5.oct', 'mute :"x/cutoff/velocity"')
      state = -> { knob(s, 'cutoff').cables.map { |c| [c, c.on?, c.defined, c.muted?] } }
      was = state.()
      run(s, 'ladder_lead')
      expect(knob(s, 'cutoff').cables).to eq([])
      run(s, 'undo')
      expect(state.()).to match_array(was)
      expect(knob(s, 'cutoff').cables.map(&:name)).to eq(%i[velocity lfo])
    end

    # (the cable's undo, waiting on the same knob, hid the number that the other
    # undo brings: the line typed again took 2000 for what was there)
    it 'leave the number a block typed again writes, where the undo of one waits for the bar too' do
      s = session
      line = ->(hz) { "track(:x, seq(C3, G3).n8.loop) { |c| c.tone.saw.lp4(#{hz}) * c.amp_env(0.01, 0.1, 0.5, 0.1) }" }
      run(s, line.(800), 'bg :x', 'wire :"x/lp4/cutoff", 2.hz.lfo, 1.oct', line.(2000))
      run(s, 'undo', 'MB::Sound::Session.current.undo(on: :bar)', blocks: 1)
      run(s, line.(2000))
      expect(knob(s, 'lp4/cutoff').latest_value).to eq(2000)
    end

    it 'come back at once by an undo while nothing plays, stopped inside a bar' do
      s = playing('init')
      run(s, 'wire :"x/cutoff", :velocity, 1.oct')
      run(s, 'stop :x, at: :now', blocks: 7)
      run(s, 'ladder_lead', 'undo', blocks: 3)
      expect(s.queued).to eq([])
      expect([knob(s, 'cutoff').latest_value, knob(s, 'cutoff').cables.length]).to eq([1200.0, 1])
      run(s, 'turn :"x/cutoff", 900', 'revert :x', 'undo', blocks: 3)
      expect(s.queued).to eq([])
      expect([knob(s, 'cutoff').latest_value, knob(s, 'cutoff').cables.length]).to eq([900.0, 1])
    end

    it 'take their amount knobs with them: undo of `wire`, `unwire`, and `revert`' do
      s = playing('init')
      before = s.knobs.keys
      run(s, 'wire :"x/cutoff", :velocity, 1.oct')
      amount = :'x/cutoff/velocity.amount'
      expect(s.knobs.keys - before).to eq([amount])
      %w[undo redo!].each { |l| run(s, l) }
      expect(s.knobs.keys - before).to eq([amount])
      run(s, 'undo')
      expect(s.knobs.keys).to match_array(before)
      ['unwire :"x/cutoff/velocity"', 'revert :x'].each do |l|
        run(s, 'wire :"x/cutoff", :velocity, 1.oct', l)
        expect(s.knobs.keys).to match_array(before), l
        run(s, 'undo')
        expect(s.knobs.keys).to include(amount), l
        run(s, 'undo')
      end
    end
  end
end
