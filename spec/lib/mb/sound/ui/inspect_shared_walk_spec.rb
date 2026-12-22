# UI::Inspect.shared_walk: `design :x` reads the track for its answer, its
# screen reads it again, and a control surface's DESIGN once more (50-60 ms
# each for jungle_keys).
RSpec.describe('MB::Sound::UI::Inspect.shared_walk', :aggregate_failures) do
  inspect = MB::Sound::UI::Inspect

  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    MB::Sound::Session.with_context(session: s) { yield }
    2.times { s.process_buffer }
    s
  end

  def playing = session { MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.init); MB::Sound.bg(:x) }

  it 'gives a second reader of the same graph the first one\'s walk, and the same rows' do
    s = playing
    allow(inspect).to receive(:walk).and_call_original
    a, b = Array.new(2) { inspect::Gatherer.new.call(s, { track: :x }) }
    expect(inspect).to have_received(:walk).once
    expect(a.error).to be_nil
    expect(b.nodes.map { |n| [n.label, n.section, n.entries.map(&:label)] }).to eq(a.nodes.map { |n| [n.label, n.section, n.entries.map(&:label)] })
    expect([b.code, b.knobs, b.hidden]).to eq([a.code, a.knobs, a.hidden])
  end

  it 'shows a second reader the numbers as they are now, on rows it has not picked too' do
    s = playing
    shown = -> { inspect::Gatherer.new.call(s, { track: :x }).nodes.flat_map { |n| n.params.values.map { |p, v| [n.label, p, v.value.is_a?(Numeric) ? v.value.round(4) : nil] } } }
    before = shown.()
    knobs = s.knobs.values.select { |k| k.cell&.literal? && !k.spec.choices? && k.range.end > k.range.begin }.first(12)
    MB::Sound::Session.with_context(session: s) { knobs.each { |k| s.turn(k.name, k.spec.value(0.37), smooth: 0) } }
    3.times { s.process_buffer }
    after = shown.()
    allow(inspect).to receive(:shared_walk) { |roots, **opts| inspect.walk(roots, **opts) }
    expect(after).to eq(shown.())
    expect(after).not_to eq(before)
  end

  it 'walks again for another graph, a changed one, and after a second' do
    s = playing
    allow(inspect).to receive(:walk).and_call_original
    look = -> { inspect::Gatherer.new.call(s, { track: :x }) }
    look.()
    MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, MB::Sound::L.inst.acid) }
    130.times { s.process_buffer }
    expect(look.().instrument.to_s).to include('acid')
    expect(inspect).to have_received(:walk).twice

    allow(MB::Sound::GraphNode).to receive(:structure_changes).and_return(-1)
    look.()
    expect(inspect).to have_received(:walk).exactly(3).times

    now = MB::U.clock_now
    allow(MB::U).to receive(:clock_now).and_return(now + 5)
    look.()
    expect(inspect).to have_received(:walk).exactly(4).times
  end
end
