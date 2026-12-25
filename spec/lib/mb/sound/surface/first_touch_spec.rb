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

  # Touches column +n+ of page +title+ from the first, and lets it land.
  def touch_on(r, title, n, v)
    _, i, j = r.pages.find { |t, *| t == title }
    r.page!(i, j)
    r.fader(n, v)
    r.bar
  end

  describe 'a setting whose row changes with another\'s first touch' do
    # (a drone's oscillators alike are one row, until one's phase is a knob:
    # the row is the other's then, and the first one's numbers were on none)
    it 'keeps its column: a drone\'s drift and frequency amounts' do
      r = rig
      r.type 'track :t, seq(C3).n1.loop, L.inst.overtone_drone; bg :t'
      before = r.places
      n = before[:'t/phase'][2]
      touch_on(r, 'SOURCE', n, 0.7)
      expect(before.keys).to include(:'t/tone/frequency/drift.amount', :'t/tone/frequency/freq.amount')
      expect(r.places.slice(*before.keys)).to eq(before)
      expect(r.misturned).to eq([])
    end

    # (its knob is read by the pulse wave it moves, whose row is on SOURCE)
    it 'keeps its page: the depth of an LFO' do
      r = rig
      r.type 'track :t, seq(C3).n1.loop, L.inst.neon_poly; bg :t'
      at = r.places[:'t/depth']
      touch_on(r, at[1], at[2], 0.66)
      expect(r.places[:'t/depth']).to eq(at)
      expect(r.columns[at[2] - 1]).to eq(:'t/depth')
      expect(r.at(at[2])).to be_within(0.01).of(0.66)
    end

    # (the crusher shows its dither once the code gives it, and the bound
    # knob, read as the patch builds, stood on SOURCE beside it)
    it 'is one setting, on its column: a dither that the code leaves out' do
      r = rig
      r.type 'track :t, seq(C3).n1.loop, L.inst.hypno_pluck; bg :t'
      at = r.places[:'t/dither']
      touch_on(r, at[1], at[2], 0.7)
      dithers = r.places.select { |k, _| k.end_with?('dither') }
      expect(dithers.values).to eq([at])
      expect(r.value(dithers.keys[0])).to be_within(0.01).of(0.7)
      expect(r.misturned).to eq([])
    end
  end

  # (the one not touched took the name of the one that was, and its fader
  # turned that; both changed columns)
  it 'is its own of two alike, each on its column: the dithers of two crushers' do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.chip_lead; bg :t'
    first, second = r.places.values_at(:'t/dither', :'t/aquantize_dither')
    touch_on(r, first[1], first[2], 0.7)
    one = r.columns[first[2] - 1]
    touch_on(r, second[1], second[2], 0.3)
    two = r.columns[second[2] - 1]
    expect([one, two].uniq.length).to eq(2)
    expect(r.columns[first[2] - 1]).to eq(one)
    expect([r.value(one), r.value(two)]).to match([be_within(0.01).of(0.7), be_within(0.01).of(0.3)])
    expect(r.places.select { |k, _| k.end_with?('dither') }.values).to contain_exactly(first, second)
  end

  # (bound, its graph not landed yet, it was offered as the other's knob: the
  # rest of the move turned that)
  it 'is its own while its bind waits to land, the pages gathered meanwhile' do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.chip_lead; bg :t'
    first, second = r.places.values_at(:'t/dither', :'t/aquantize_dither')
    touch_on(r, first[1], first[2], 0.7)
    r.run(0.1) until r.here { r.session.transport.beat } == 1 # (early in a bar: the bind waits)
    r.type 'bind :t, aquantize: :dither, nth: 1, as: :"t/other"'
    r.here { r.mapper.send(:refresh) }
    expect(r.columns.values_at(first[2] - 1, second[2] - 1)).to match([/dither/, :'t/other'])
    expect(r.columns[first[2] - 1]).not_to eq(:'t/other')
  end

  # (a felt piano is 8000 nodes, 2 s a build: a first touch built it five
  # times, two of them only to see whether it would)
  it 'builds the sound once for the bind and once for the turn' do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.chip_lead; bg :t', 1
    _, title, n = r.places[:'t/dither']
    _, i, j = r.pages.find { |t, *| t == title }
    r.page!(i, j)
    built = 0
    allow(MB::Sound::Arrangement).to receive(:building_sound).and_wrap_original { |m, *a, **k, &b| built += 1; m.call(*a, **k, &b) }
    r.fader(n, 0.7, wait: 5)
    expect(r.value(:'t/dither')).to be_within(0.01).of(0.7)
    expect(built).to eq(2)
  end

  # (a unison of a stereo sound takes no spread, four channels: "binding" at
  # every move, and a knob that nothing read)
  it 'leaves the controls when it turns out that it can\'t be a knob, saying why once' do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.velvet_keys; bg :t'
    _, title, n = r.places[:'t/spread']
    touch_on(r, title, n, 0.3)
    expect(r.places).not_to include(:'t/spread')
    expect(r.knob(:'t/spread')).to be_nil
    expect(r.said.grep(/binding/).length).to eq(1)
    r.fader(n, 0.8)
    expect(r.said.grep(/binding/).length).to eq(1)
    r.type 'turn :"t/bark", 0.5', 2.6
    expect(r.run(1)).to be > 0
  end

  # (a bind asked for as the track is about to start is refused for then)
  it 'stays on the controls after a refusal that passes' do
    r = rig
    r.type 'track :t, seq(C3).n1.loop, L.inst.chip_lead'
    r.type 'bg :o, 55.hz.sine.at(-60.db)', 0.3
    MB::Sound::UI::Inspect.target = { track: :t }.freeze # (as `design :t` does)
    r.run(1.2)
    at = r.places[:'t/dither']
    r.type 'bg :t, on: :bar', 0.02
    b = r.here { r.side.sections(:t) }.values.flatten.find { |x| x.bind_knob == :'t/dither' }
    expect { r.here { r.side.bind(b) } }.to raise_error(/about to start/)
    r.bar
    expect(r.places[:'t/dither']).to eq(at)
  end

  it 'takes no place of another patch with a knob of that name' do
    r = rig
    r.type "track(:t, grid(snare: 'x.x.', kick: 'x...').loop) { |c| tr808(c, snare: { snappy: knob(:\"t/x\", 0.5, range: 0.0..1.0) }) }; bg :t"
    expect(r.places[:'t/x'][1]).to eq('SNARE')
    r.type 'track(:t, seq(C3).n1.loop) { |c| c.hz.saw.delay(0.2, feedback: knob(:"t/x", 0.5, range: 0.0..1.0)) }', 2.6
    expect(r.places[:'t/x'][0]).to eq(:fx)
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
