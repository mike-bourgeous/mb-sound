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
  # is live already, though a synced oscillator doesn't read it)
  it "is the knob it was while the sound doesn't read it: osc2's phase in the init voice with sync on" do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, :init; bg :t'
    [1, 0].each do |sync|
      r.type "turn :\"t/sync\", #{sync}", 2.6
      r.page!(0, 1)
      expect(r.columns.first(3)).to eq(%i[t/glide t/osc1/phase t/osc2/phase])
      expect(r.misturned).to eq([])
    end
  end

  # (the first crusher's dither, untouched, was taken for the second's and
  # left the page)
  it "leaves every other's on the page: one dither of six alike" do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.overtone_dance; bg :t'
    dithers = lambda do
      r.here { r.side.sections(:t) }[:fx].select { |b| b.label.end_with?('dither') }.map { |b| b.knob || b.bind_knob }
    end
    expect(dithers.().length).to eq(6)
    r.page!(*r.pages.find { |title, *| title == 'FX' }.last(2))
    r.fader(r.labels.index('aquantize dither*') + 1, 0.4)
    r.bar
    expect(dithers.().uniq.length).to eq(6)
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
    r.type 'track :t, seq(C3).n1.loop, L.inst.house_bass; bg :t'
    r.type 'fx :t, ->(s) { s.delay(0.2, feedback: 0.3) }', 2.6
    _, i, j = r.pages.find { |title, *| title == 'TRACK FX' }
    r.page!(i, j)
    before = r.columns
    r.fader(2, 0.7)
    r.run(1.1) # (just past a bar)
    [0.7, 0.5, 0.3].each do |v|
      r.here { r.model.input(:fader3, :value, v) }
      r.run(0.3)
      expect(r.columns).to eq(before)
    end
    r.bar
    expect(r.columns).to eq(before)
    expect(r.value(:'t/fx/wet')).to be_within(0.01).of(0.3)
    expect(r.value(:'t/fx/feedback')).to be_within(0.01).of(0.4)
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

  describe 'in a chain of effects' do
    # The TRACK FX page of :t with effects +fx+ (Ruby).
    def effects(r, fx)
      r.type "fx :t, #{fx}", 2.6
      _, i, j = r.pages.find { |title, *| title == 'TRACK FX' }
      r.page!(i, j)
    end

    def touch(r, n, v)
      r.fader(n, v)
      r.bar
    end

    # (the one touched is :"t/fx/cutoff": the first one's column took it)
    it 'keeps two cutoffs on their columns, the second touched first' do
      r = rig
      r.type 'track :t, seq(C3).n1.loop, L.inst.house_bass; bg :t'
      effects(r, '->(s) { s.hp1(50).lp4(3000) }')
      expect(r.columns.first(2)).to eq(%i[t/fx/cutoff t/fx/cutoff])
      touch(r, 2, 0.6)
      expect(r.columns.first(2)).to eq(%i[t/fx/cutoff2 t/fx/cutoff])
      high = r.at(1)
      touch(r, 1, 0.3)
      expect(high).not_to be_within(0.05).of(0.3)
      expect(r.columns.first(2)).to eq(%i[t/fx/cutoff2 t/fx/cutoff])
      expect { r.type 'ruby :t' }.to output(%r{hp1\(knob\(:"t/fx/cutoff2"\)\)\.lp4\(knob\(:"t/fx/cutoff"\)}).to_stdout
      expect(r.misturned).to eq([])
    end

    # (a touched number was found by its effect's place when it was bound)
    it "goes with its effect when the chain changes, and is no other effect's" do
      r = rig
      r.type 'track :t, seq(C3).n1.loop, L.inst.house_bass; bg :t'
      effects(r, '[->(s) { s.delay(0.2, feedback: 0.3) }]')
      touch(r, 3, 0.4)
      expect(r.columns[2]).to eq(:'t/fx/wet')
      effects(r, '[->(s) { s.lp4(3000) }, *fx(:t).to_a]')
      expect(r.columns[2]).to eq(:'t/fx/wet')
      expect(r.columns.count(:'t/fx/wet')).to eq(1)
      touch(r, 3, 0.7)
      expect(r.values.select { |k, _| k.to_s.start_with?('t/fx/wet') }).to match(:'t/fx/wet' => be_within(0.01).of(0.7))
      r.type 'fx :t, :off', 2.6
      expect(r.places.keys.grep(%r{/fx/})).to eq([])
    end
  end
end
