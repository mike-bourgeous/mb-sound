# The surface warm-up at connect (surface-6): its gestures run on a
# sandbox session of their own, so nothing reaches the session playing,
# a take, or a device.
RSpec.describe(MB::Sound::Surface::WarmUp) do
  around(:each) do |ex|
    described_class.instance_variable_set(:@warmed, nil)
    ex.run
  ensure
    described_class.instance_variable_set(:@warmed, nil)
  end

  it 'does nothing without YJIT' do
    allow(MB::Sound::JIT).to receive(:compiling?).and_return(false)
    expect(described_class.run(MB::Sound::BControl::Profile.new)).to be_nil
    expect(described_class).not_to be_warmed
  end

  it 'runs every focus\'s gestures on a sandbox once, leaving the current session and take as they were' do
    allow(MB::Sound::JIT).to receive(:compiling?).and_return(true)
    lines = []
    allow_any_instance_of(MB::Sound::Surface::SessionSide).to receive(:run).and_wrap_original { |m, code| lines << code; m.call(code) }
    current = MB::Sound::Session.current
    take = MB::Sound::Take.current
    expect(described_class.run(MB::Sound::Surface::Generic.new, rounds: 1)).to be_a(Float)
    expect(described_class).to be_warmed
    expect(described_class.run(MB::Sound::Surface::Generic.new, rounds: 1)).to be_nil # (once per process)
    expect(lines).to include('mute :a', 'unmute :a')
    expect(MB::Sound::Session.current).to be(current)
    expect(current.arrangement.tracks).to be_empty
    expect(MB::Sound::Take.current).to be(take)
  end

  # (SHIFT + fader 8 is among its gestures, and the listening level is the
  # process's: connecting a surface while a song plays must not change it)
  it 'runs the page menu, the level, and a keyboard\'s columns without touching the listening level' do
    allow(MB::Sound::JIT).to receive(:compiling?).and_return(true)
    levels = []
    allow(MB::Sound::Session).to receive(:monitor_gain=) { |v| levels << v }
    seen = Hash.new(0)
    allow_any_instance_of(MB::Sound::Surface::Mapper).to receive(:menu_press).and_wrap_original { |m, id| m.call(id).tap { |r| seen[:jump] += 1 if r } }
    allow_any_instance_of(MB::Sound::Surface::Mapper).to receive(:level_turn).and_wrap_original { |m, e| seen[:level] += 1; m.call(e) }
    allow_any_instance_of(MB::Sound::Controls::Layer).to receive(:set_columns).and_wrap_original { |m, *a| seen[:columns] += 1; m.call(*a) }
    described_class.run(MB::Sound::BControl::Profile.new, rounds: 1)
    expect(levels).to eq([])
    expect(seen.values_at(:jump, :level, :columns)).to all(be > 0), seen.inspect
  end
end
