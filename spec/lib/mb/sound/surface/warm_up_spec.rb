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
end
