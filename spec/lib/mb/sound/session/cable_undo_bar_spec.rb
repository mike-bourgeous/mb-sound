# Live cables around an undo, or another instrument, that waits for its bar
# (review of knobs-m5-build-1).  M5 wires the voices of the sounds that play
# or wait, and an undo that waits names no sound: the cable was listed and
# moved nothing.
RSpec.describe('live cables where another sound waits for its bar', :aggregate_failures) do
  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  path = :"x/env/sustain"
  amount = :"#{path}/velocity.amount"

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
  def play(s, n = 6) = n.times { s.process_buffer }

  def type(s, name)
    run(s) { track :x, seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop, MB::Sound::L.inst.public_send(name) }
  end

  def playing(name)
    MB::Sound.rewind
    MB::Sound.seed(2)
    @sessions << s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    type(s, name)
    run(s) { bg :x }
    play(s, 130)
    s
  end

  # The voices of the graph that plays, and those of them on +path+'s cables.
  def wired(s, path)
    player = s.instance_variable_get(:@players).each_value.find { |p| p.name == :x && p.current? }
    synths = s.send(:graph_nodes, player.input.nodes).grep(MB::Sound::Synth).uniq(&:__id__)
    lanes = s.knob_named(path).cables.flat_map(&:lanes)
    [synths.sum { |y| y.lanes.length }, lanes.count { |l| synths.any? { |y| y.equal?(l.synth) } }]
  end

  {
    'wired after an undo of the same line' => ->(t, s) { t.type(s, :acid); t.play(s); t.run(s) { undo }; t.play(s); t.run(s) { wire path, :velocity, 0.6 } },
    'wired after an undo of another instrument' => ->(t, s) { t.type(s, :house_bass); t.play(s, 130); t.run(s) { undo }; t.play(s); t.run(s) { wire path, :velocity, 0.6 } },
    'brought back by an undo in the same bar as another' => ->(t, s) {
      t.run(s) { wire path, :velocity, 0.6 }
      t.play(s)
      t.run(s) { unwire :"#{path}/velocity" }
      t.type(s, :acid)
      t.play(s, 130)
      2.times { t.run(s) { undo } }
    }
  }.each do |name, steps|
    it "moves every voice that plays: #{name}" do
      s = playing(:acid)
      steps.call(self, s)
      play(s, 260)
      expect(s.knob_named(path).cables.length).to eq(1)
      voices, on = wired(s, path)
      expect(voices).to be > 0
      expect(on).to eq(voices)
    end
  end

  # (the voices the undo brings back read the knob through the first cable,
  # which is in no list until they are here)
  it 'moves every voice of a sound that comes back with a cable of its own' do
    [
      ->(s) { run(s) { wire path, :velocity, 0.3 }; play(s); type(s, :ladder_lead); play(s, 130); run(s) { undo }; play(s); run(s) { wire path, :keytrack, 0.3 } },
      ->(s) { run(s) { wire path, :velocity, 0.3 }; play(s); s.wire_param(path, :keytrack, 0.3, start_time: s.now.floor + 2); type(s, :ladder_lead); play(s); run(s) { undo } }
    ].each do |steps|
      s = playing(:acid)
      steps.call(s)
      play(s, 390)
      expect(s.knob_named(path).cables.map(&:name)).to eq(%i[velocity keytrack])
      voices, on = wired(s, path)
      expect(on).to eq(2 * voices)
    end
  end

  # (undo issued the wire again and it landed; redo left it on the next sound)
  it 'leaves again with redo!, once it landed after the undo' do
    [:velocity, 2.hz.lfo].each do |source|
      s = playing(:acid)
      s.wire_param(path, source, 0.3, start_time: s.now.floor + 1)
      type(s, :ladder_lead)
      play(s, 130)
      3.times do
        run(s) { undo }
        play(s, 130)
        expect(s.knob_named(path).cables.length).to eq(1)
        run(s) { redo! }
        play(s, 130)
        expect(s.knobs.values.flat_map(&:cables)).to eq([])
        expect(s.knobs.keys.grep(/amount\z/).grep(/velocity|lfo/).grep(/sustain/)).to eq([])
      end
      2.times { run(s) { undo }; play(s, 130) }
      expect(s.knob_named(path).cables).to eq([])
    end
  end

  # (typed twice in the bar, the second build took the lanes of the cable that
  # was to leave: it played on, listed nowhere)
  it 'leaves with the sound where it lands first and the new line is typed twice' do
    s = playing(:acid)
    bar = s.now.floor + 1
    run(s) { quant 4 } # (the wire at bar 2, the instrument at 4)
    s.wire_param(path, :velocity, 0.3, start_time: bar)
    2.times { type(s, :ladder_lead) }
    play(s, 180)
    cable = (s.knob_named(path)&.cables || [])[0]
    expect(cable).not_to be_nil
    play(s, 270)
    expect(s.knobs.values.flat_map(&:cables)).to eq([])
    now = s.send(:graph_nodes, s.instance_variable_get(:@players).each_value.find { |p| p.name == :x && p.current? }.input.nodes)
    expect(now.grep(MB::Sound::GraphNode::MapNode).select(&:live_cable)).to eq([])
    expect(cable&.lanes.to_a.select { |l| now.any? { |n| n.equal?(l.synth) } }).to eq([])
  end

  # (it landed on the next sound: listed, no voice, and no amount to turn)
  it 'leaves with the sound another instrument replaces, while it waits, and comes back with undo' do
    [[:member, ->(s, t) { s.wire_param(path, :velocity, 0.6, start_time: t) }, amount],
     [:lfo, ->(s, t) { s.wire_param(path, 2.hz.lfo, 0.3, start_time: t) }, :"#{path}/lfo.amount"]].each do |kind, wire, knob|
      [0, 1].each do |later|
        s = playing(:acid)
        bar = s.now.floor + 1
        wire.call(s, bar + later)
        expect(s.knob_named(knob)).not_to be_nil
        type(s, :ladder_lead)
        expect(s.waiting_wires(:x)).to eq([])
        expect(s.knob_named(knob)).to be_nil
        play(s, 360)
        expect(s.knobs.values.flat_map(&:cables)).to eq([]), "#{kind}, #{later} bars later"

        run(s) { undo }
        play(s, 390)
        expect(s.knob_named(path).cables.length).to eq(1), "#{kind}, #{later} bars later, undone"
        expect(s.knob_named(knob)).not_to be_nil
        expect(wired(s, path).uniq.length).to eq(1) if kind == :member
      end
    end
  end

  it "keeps a waiting cable's amount where the same line is typed again" do
    s = playing(:acid)
    s.wire_param(path, 2.hz.lfo, 0.3, start_time: s.now.floor + 2)
    type(s, :acid)
    play(s, 390)
    expect(s.knob_named(path).cables.length).to eq(1)
    expect(s.knob_named(:"#{path}/lfo.amount")&.latest_value).to be_within(1e-6).of(0.3)
  end

  it 'keeps the amount of a cable that leaves at a later bar until then' do
    s = playing(:acid)
    run(s) { wire path, :velocity, 0.6 }
    play(s)
    s.unwire_param(:"#{path}/velocity", start_time: s.now.floor + 2)
    expect(s.knob_named(amount)&.latest_value).to be_within(1e-6).of(0.6)
    run(s) { unwire :"#{path}/velocity" }
    play(s)
    expect(s.knob_named(amount)).to be_nil
  end

  # (it walked the graphs again on the render thread, 3-5 ms at 8 voices)
  it 'looks for voices again, issued again, only if a build came meanwhile' do
    s = playing(:acid)
    looks = 0
    wire = lambda {
      s.wire_param(path, :velocity, 0.6, start_time: s.now.floor + 2)
      s.cancel_queued(path, kind: :wire_param)
      run(s) { undo }
      cable = s.knob_named(path).waiting_cables[0]
      allow(cable).to receive(:prepare_all).and_wrap_original { |m, *a, **k| looks += 1; m.call(*a, **k) }
    }
    wire.call
    play(s, 390)
    expect(looks).to eq(0)
    voices, on = wired(s, path)
    expect(on).to eq(voices)
  end
end
