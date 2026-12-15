RSpec.describe(MB::Sound::Surface::Model) do
  let(:now) { [0.0] }
  let(:sent) { [] }
  let(:controls) do
    c = MB::Sound::Surface::Control
    [c.new(id: :fader1, role: :fader, index: 1, kind: :fader, motor: true, bits: 10),
     c.new(id: :encoder1, role: :encoder, index: 1, kind: :encoder, ring: true, bits: 14),
     c.new(id: :upper1, role: :upper, index: 1, kind: :button, led: true),
     c.new(id: :push1, role: :push, index: 1, kind: :button),
     c.new(id: :shift, role: :user, index: 4, kind: :button, led: true)]
  end
  let(:model) { described_class.new(controls, shift: :shift, quiet: 0.45, guard: 0.25, clock: -> { now[0] }, sink: ->(c, w, v) { sent << [now[0], c.id, w, v] }) }
  let(:events) { [] }

  before { model.on_event { |e| events << e } }

  def at(t)
    now[0] = t
    model.tick(t)
  end

  it 'turns input into moves, presses, holds, and releases, marked while SHIFT is down' do
    model.input(:fader1, :value, 0.5)
    model.input(:upper1, :press)
    at(0.6)
    at(1.05)
    model.input(:upper1, :release)
    model.input(:shift, :press)
    model.input(:push1, :press)
    model.input(:encoder1, :step, -2)
    expect(events.map(&:to_s)).to eq(['move fader 1 0.5', 'press upper row 1', 'hold upper row 1 0.5 s', 'hold upper row 1 1.0 s',
                                      'release upper row 1 1.05 s', 'press user key 4', 'press push 1 SHIFT', 'step encoder 1 -2 SHIFT'])
    expect(model.shift?).to eq(true)
    expect(model.value(:fader1)).to eq(0.5)
  end

  it 'holds host values back during a control quiet period and sends the latest at its end' do
    model.input(:encoder1, :value, 0.2)
    now[0] = 0.1
    model.set(:encoder1, 0.3)
    model.set(:encoder1, 0.4)
    expect(sent).to eq([])
    at(0.3)
    expect(sent).to eq([])
    at(0.46)
    expect(sent).to eq([[0.46, :encoder1, :value, 0.4]])
    expect(model.counts[:deferred]).to eq(2)
  end

  it 'guards a motor fader after a host move, and keeps motors off until a jump' do
    model.set(:fader1, 1.0)
    now[0] = 0.1
    model.input(:fader1, :value, 0.98) # (the motor settling, not a hand)
    expect(events).to eq([])
    expect(model.counts[:guarded]).to eq(1)
    now[0] = 0.3
    model.input(:fader1, :value, 0.7)
    expect(events.map(&:to_s)).to eq(['move fader 1 0.7'])
    model.motors = false
    now[0] = 2.0 # (past the hand's HELD: a held fader takes no host value, jump or not)
    model.set(:fader1, 0.2)
    expect(sent.map { |s| s[1..] }).to eq([[:fader1, :value, 1.0]])
    model.set(:fader1, 0.2, jump: true)
    expect(sent.map { |s| s[1..] }.last).to eq([:fader1, :value, 0.2])
    # (a requested snapshot inside the guard: stored values, taken)
    model.expect_snapshot(0.2)
    model.input(:fader1, :value, 0.2)
    expect(model.counts[:guarded]).to eq(1)
  end

  it 'blinks LEDs on its own timer and lights a momentary button again after its release' do
    model.led(:upper1, :slow)
    at(0.34)
    at(0.68)
    model.led(:upper1, :on)
    model.input(:upper1, :press)
    model.input(:upper1, :release)
    expect(sent.map { |t, id, w, v| [t, id, w, v] }).to eq([[0.0, :upper1, :led, true], [0.34, :upper1, :led, false], [0.68, :upper1, :led, true],
                                                           [0.68, :upper1, :led, true], [0.68, :upper1, :led, true]])
    n = sent.length
    model.led(:push1, :fast) # (no light: the state is kept, nothing is sent, nothing blinks)
    expect(model.led_state(:push1)).to eq(:fast)
    model.tick(5.0)
    expect(sent.length).to eq(n)
    expect { model.led(:upper1, :dim) }.to raise_error(ArgumentError, /LED states/)
  end

  it 'takes a requested snapshot without moves, then says so once; resync sends everything again' do
    model.expect_snapshot(0.2)
    model.input(:fader1, :value, 0.25)
    model.input(:encoder1, :value, 0.75)
    at(0.3)
    expect(events.map(&:to_s)).to eq(['snapshot 2'])
    model.led(:shift, :on)
    sent.clear
    model.resync
    expect(sent.map { |s| s[1..] }).to contain_exactly([:fader1, :value, 0.25], [:encoder1, :value, 0.75], [:upper1, :led, false], [:shift, :led, true])
    model.forget_values
    expect(model.value(:fader1)).to be_nil
  end

  it 'counts strays and passes the hello on' do
    model.input(nil, :stray, [0xB0, 7, 1])
    model.input(nil, :hello)
    expect(events.map(&:type)).to eq([:stray, :hello])
    expect(model.counts[:stray]).to eq(1)
    expect(model.snapshot[:recent].length).to eq(2)
    expect { model.input(:fader1, :wiggle) }.to raise_error(ArgumentError, /input types/)
  end

  it 'tells a control under a hand, and sends the host value again after a redefinition that showed another' do
    model.set(:encoder1, 0.5)
    sent.clear
    expect(model.quiet?(:encoder1)).to eq(false)
    model.input(:encoder1, :value, 0.25)
    expect(model.quiet?(:encoder1)).to eq(true)
    at(0.5)
    expect(model.quiet?(:encoder1)).to eq(false)
    model.redefined(:encoder1, 0.25) # (shows what the host holds: nothing to send)
    expect(sent).to eq([])
    model.redefined(:encoder1, 0.0)
    expect(sent).to eq([[0.5, :encoder1, :value, 0.25]])

    model.guard_motors # (a partial upload: the motors' echoes are guarded)
    model.input(:fader1, :value, 0.7)
    expect(model.value(:fader1)).to be_nil
    expect(model.counts[:guarded]).to eq(1)
  end

  # (surface-hands-on-2, the maintainer's note: "The fader #2 moved under my
  # hand -- nothing should have been moving that parameter except myself so
  # why did the fader move?": a host value set while the hand moved it waited
  # out the unit's 0.45 s dead time and went out at the hand's first pause,
  # driving the motor back to where the hand had been)
  it 'never sends a held fader a host value: one waits until the hand has been still, is dropped by its next move, and goes out only past the grit' do
    held = described_class::HELD
    grit = model.grit(controls[0])
    expect(grit).to be_within(1e-9).of(4.0 / 1023)
    (0..10).each { |i| now[0] = i * 0.05; model.input(:fader1, :value, 0.2 + i * 0.01) } # (the hand, up to 0.3 at 0.5 s)
    now[0] = 0.3
    model.set(:fader1, 0.25, jump: true) # (a refresh in mid-gesture: where the hand was)
    at(0.5 + 0.5) # (a pause past the dead time, the hand still on it)
    expect(sent).to eq([])
    expect(model.held?(:fader1)).to eq(true)
    now[0] = 1.1
    model.input(:fader1, :value, 0.4) # (it moves again: the waiting value is older than the hand's)
    expect(model.counts[:dropped]).to eq(1)
    at(1.1 + held + 0.01)
    expect(sent).to eq([])
    expect(model.held?(:fader1)).to eq(false)

    now[0] = 5.0
    model.input(:fader1, :value, 0.5)
    now[0] = 5.1
    model.set(:fader1, 0.5 + grit * 0.9) # (within the grit of where the hand left it)
    at(5.0 + held + 0.01)
    expect(sent).to eq([])
    model.set(:fader1, 0.6) # (free now: sent at once)
    expect(sent.map { |x| x[1..] }).to eq([[:fader1, :value, 0.6]])

    sent.clear
    now[0] = 10.0
    model.input(:fader1, :value, 0.3)
    model.set(:fader1, 0.7)
    model.resync # (the unit came back: a held fader waits too, and the host's value waiting stays)
    at(10.0 + held - 0.01)
    expect(sent.reject { |x| x[2] == :led }).to eq([]) # (lights go out again at once)
    at(10.0 + held + 0.01)
    expect(sent.reject { |x| x[2] == :led }.map { |x| x[1..] }).to eq([[:fader1, :value, 0.7]])
  end
end

RSpec.describe(MB::Sound::Surface::Model, 'an unrequested snapshot') do
  let(:now) { [100.0] }
  let(:profile) { MB::Sound::BControl::Profile.new }
  let(:model) { described_class.new(profile.controls, shift: profile.shift, quiet: 0.1, guard: 0, clock: -> { now[0] }) }
  let(:events) { [] }

  before { model.on_event { |e| events << e } }

  def at(t, *input)
    now[0] = t
    model.tick(t)
    model.input(*input, time: t)
  end

  def finish(t)
    now[0] = t
    model.tick(t)
  end

  it "takes a unit's own burst of every control once, keys included, as a sync, and its unchanged first values as reports" do
    (1..8).each { |i| at(100.0 + i * 0.1, :"fader#{i}", :value, 0.5) }
    finish(101.0)
    events.clear
    # (the unit's values: back to back, one each; two unchanged)
    t = 102.0
    (1..8).each do |i|
      at(t += 0.002, :"fader#{i}", :value, i <= 2 ? 0.5 : 0.25)
    end
    at(t += 0.002, :page1, :press, nil)
    at(t += 0.002, :encoder1, :value, 0.75)
    finish(t + 0.5)
    moves = events.select { |e| e.type == :move }
    expect(moves.map { |e| e.control.id }).to eq(%i[fader3]) # (before the fourth still control told it apart)
    expect(events.select { |e| e.type == :press }).to eq([])
    snap = events.find { |e| e.type == :snapshot }
    expect([snap.raw, snap.value]).to eq([:unrequested, 6]) # (faders 4-8 and encoder 1)
    expect(model.value(:fader8)).to eq(0.25)
    expect(model.value(:encoder1)).to eq(0.75)
    expect(model.counts.slice(:reports, :unrequested_snapshots, :snapshot_keys)).to eq(reports: 2, unrequested_snapshots: 1, snapshot_keys: 1)
  end

  it 'moves a hand that lands on several faders at once: a second value from one ends the window' do
    t = 200.0
    6.times do |step|
      (1..5).each { |i| at(t += 0.004, :"fader#{i}", :value, 0.1 + step * 0.05 + i * 0.01) }
    end
    finish(t + 0.5)
    expect(events.count { |e| e.type == :move }).to eq(28) # (all but faders 4 and 5's first values)
    expect(events.none? { |e| e.type == :snapshot }).to eq(true)
    expect((1..5).map { |i| model.value(:"fader#{i}") }).to eq((1..5).map { |i| 0.1 + 5 * 0.05 + i * 0.01 })
    expect(model.counts[:burst_hands]).to eq(1)
  end

  it "takes keys inside a requested snapshot as their states, never presses (the unit's snapshot sends every key's state)" do
    now[0] = 400.0
    model.expect_snapshot(0.3)
    at(400.01, :page1, :press, nil)   # (a lit key: note-on 127)
    at(400.02, :page2, :release, nil) # (an unlit one: note-on 0)
    at(400.03, :encoder1, :value, 0.5)
    finish(401.0)
    expect(events.map(&:type)).to eq([:snapshot])
    expect(model.counts[:snapshot_keys]).to eq(2)
    expect(model.pressed?(:page1)).to eq(false)
    at(401.5, :page1, :press, nil) # (after the window: a press)
    expect(events.last.type).to eq(:press)
  end

  it 'never takes a slow walk over the controls for a burst' do
    (1..8).each { |i| at(300.0 + i * 0.1, :"fader#{i}", :value, 0.3) }
    finish(302.0)
    expect(events.count { |e| e.type == :move }).to eq(8)
  end
end
