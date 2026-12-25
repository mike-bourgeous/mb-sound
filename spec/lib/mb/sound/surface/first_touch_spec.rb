require_relative '../../../../support/surface_rehearsal'

# What the first touch of a number that no knob drives yet turns, on the
# control surface's pages (UI::Inspect::FirstTouch, Slots); both units
# pretended (spec/support/surface_rehearsal.rb).
RSpec.describe MB::Sound::UI::Inspect::FirstTouch, :aggregate_failures, render_budget: { seconds: 120, reason: 'waits for the bars that first touches land on' } do
  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    allow(MB::Sound).to receive(:attach_live_midi).and_return(nil)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    @gain = MB::Sound::Session.monitor_gain
  end

  after do
    @rig&.close
    MB::Sound::Session.monitor_gain = @gain
  end

  def rig = @rig = SurfaceRehearsal.new

  # (its fader said "binding" at every move: bind refuses a parameter that
  # is live already, and the oscillator that osc1 syncs has no use for it)
  it "leaves the page while the sound doesn't read it: osc2's phase in the init voice with sync on" do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, :init; bg :t'
    phases = lambda do
      r.page!(0, 1)
      r.columns.first(3)
    end
    expect(phases.()).to eq(%i[t/glide t/osc1/phase t/osc2/phase])
    r.type 'turn :"t/sync", 1', 2.6
    expect(phases.()).to eq([:'t/glide', :'t/osc1/phase', nil])
    expect(r.misturned).to eq([])
    expect(r.mapper.left_off).to include('osc2 pha')
    r.type 'turn :"t/sync", 0', 2.6
    expect(phases.()).to eq(%i[t/glide t/osc1/phase t/osc2/phase])
    expect(r.misturned).to eq([])
  end

  # (the wet's fader made :"t/fx/wet" and :"t/fx/wet2", stayed on neither,
  # and the first stood on SOURCE)
  it "is its effect's knob from the first touch, on the column that was touched, a second delay's apart" do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.house_bass; bg :t'
    r.type 'fx :t, ->(s) { s.delay(0.2, feedback: 0.3).delay(0.1) }', 2.6
    _, i, j = r.pages.find { |title, *| title == 'TRACK FX' }
    r.page!(i, j)
    first = %i[t/fx/time t/fx/feedback t/fx/wet t/fx/max_delay]
    expect(r.columns.first(4)).to eq(first)
    before = r.places
    expect(r.misturned).to eq([])
    expect(r.columns.first(4)).to eq(first)
    expect(r.places.slice(*before.keys)).to eq(before)
    expect(r.values.keys.grep(%r{\At/fx/}) - first).to eq([])

    second = r.columns.index { |k| k.to_s.start_with?('t/fx/wet') && k != :'t/fx/wet' } + 1
    wet = r.value(:'t/fx/wet')
    r.fader(second, 0.25)
    r.bar
    expect(r.value(:'t/fx/wet')).to eq(wet)
    expect(r.value(:'t/fx/wet2')).to be_within(0.01).of(0.25)
    expect(r.columns.first(4)).to eq(first)
  end

  # (the bind lands at once and its turn waits for the bar: the graph
  # between them had its page laid out anew, so the rest of one move
  # turned another setting)
  it 'keeps its page under the hand while its first turn waits for the bar' do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.jungle_keys; bg :t'
    r.run(0.5)
    r.page!(0, 1)
    before = r.columns
    n = before.index(:'t/sine_phase') + 1
    [0.7, 0.5, 0.3].each do |v|
      r.here { r.model.input(:"fader#{n}", :value, v) }
      r.run(0.3)
      expect(r.columns.first(before.compact.length)).to eq(before.compact)
    end
    r.bar
    expect(r.columns.first(before.compact.length)).to eq(before.compact)
    expect(r.value(:'t/sine_phase')).to be_within(0.01).of(0.3)
  end

  it "has its column in the inspector's row too, before its first touch and after" do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.house_bass; bg :t'
    r.type 'fx :t, ->(s) { s.delay(0.2, feedback: 0.3) }', 2.6
    _, i, j = r.pages.find { |title, *| title == 'TRACK FX' }
    row = -> { r.here { MB::Sound::UI::Inspect::Gatherer.new.call(r.session, { track: :t }) }.nodes.find { |x| x.section == :track_fx && !x.columns.empty? } }
    expect(row.().columns).to include(time: [1, 1], feedback: [1, 2])
    r.page!(i, j)
    r.fader(3, 0.4)
    r.bar
    expect(row.().columns).to include(time: [1, 1], feedback: [1, 2], wet: [1, 3])
  end
end
