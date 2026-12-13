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
    expect(events.map(&:to_s)).to eq(['move fader 1 0.5', 'press upper 1', 'hold upper 1 0.5 s', 'hold upper 1 1.0 s',
                                      'release upper 1 1.05 s', 'press user 4', 'press push 1 SHIFT', 'step encoder 1 -2 SHIFT'])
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
    now[0] = 1.0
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
    expect { model.led(:push1, :on) }.to raise_error(ArgumentError, /has no LED/)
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
end
