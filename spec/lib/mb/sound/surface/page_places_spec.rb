# Where a setting stands after something changed: a first touch, an edit of
# the patch, a save and a load, a scene that brings or drops a drum, an
# insert (UI::Inspect::Slots; what stands where in the first place:
# slots_spec, pages_spec).
require 'tmpdir'

RSpec.describe('the place of a setting, kept', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    MB::Sound::UI::Inspect.target = nil
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  def step(s, n = 130) = n.times { s.process_buffer }

  def info(s, view: MB::Sound::UI::Inspect::Gatherer.new) = run(s) { view.call(MB::Sound::Session.current, { track: :lead }) }

  def bare(name) = name&.to_s&.delete_prefix('lead/')

  # { knob => [[section, drum, part, or nil, which of its (or the section's)
  # pages, column], ...] }: where each setting is, whatever number its page
  # has.
  def places(s, **view)
    info(s, **view).slots.pages.each_with_object({}) do |(sec, pages), out|
      seen = Hash.new(0)
      pages.each do |p|
        n = (seen[p.voice || p.part] += 1)
        p.slots.each_with_index { |x, c| (out[bare(x.name)] ||= []) << [sec, p.voice || p.part, n, c + 1] if x }
      end
    end
  end

  # A Session with what +s+ saves.
  def reloaded(s)
    Dir.mktmpdir do |dir|
      file = run(s) { MB::Sound::GraphIO.save(File.join(dir, 'set.mbg.rb'), MB::Sound::Session.current.arrangement) }
      other = session
      run(other) { MB::Sound::GraphIO.load(file, session: other, trust: :code); bg :lead if other.ui_graph(:lead).nil? }
      step(other, 3)
      other
    end
  end

  # The settings in both +a+ and +b+ (#places) that moved.
  def moved(a, b) = a.filter_map { |n, at| [n, at, b[n]] if b[n] && b[n] != at }

  # A BCF2000 (a fake one) with DESIGN on :lead.
  def surface(s)
    now = [100.0]
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
    side = MB::Sound::Surface::SessionSide.new(s)
    mapper = run(s) { MB::Sound::Surface::Mapper.new(model, side, track: :lead, worker: false, clock: -> { now[0] }) }
    tick = ->(dt = 1.0) { now[0] += dt; run(s) { model.tick(now[0]); mapper.tick(now[0]) } }
    tap = ->(id) { run(s) { model.input(id, :press); model.input(id, :release) }; tick.() }
    Struct.new(:model, :mapper, :tick, :tap).new(model, mapper, tick, tap)
  end

  def columns(b) = b.mapper.column_knobs.map { bare(_2) }
  def labels(b) = b.mapper.columns.map { _2 }

  def kronos(s) = run(s) { surface 'KRONOS', profile: :kronos, follow: :lead }

  # [the page's title, its knobs] on the KRONOS's sliders, looked for and
  # landed.
  def sliders(s)
    s.controls.look_again
    step(s, 1)
    knobs = (1..8).map { |i| bare(s.controls.slot_of('KRONOS', :"slider#{i}")) }
    [s.controls.columns_of('KRONOS').title, knobs]
  end

  # Page +n+ (1: the first) of the drum on row key +key+.
  def drum_page(s, b, key, n)
    run(s) do
      b.model.input(:page1, :press)
      n.times { b.model.input(key, :press); b.model.input(key, :release) }
      b.model.input(:page1, :release)
    end
    b.tick.()
  end

  def kits
    lib = MB::Sound::L
    { tr808: lib.kit.tr808, dnb_drums: lib.inst.dnb_drums }
  end

  describe 'a number of the code its first touch makes a knob' do
    # (a kit's knob is named after its call's word, :"lead/cymbal_tune", and
    # the hats read the cymbal's oscillators too)
    %i[tr808 dnb_drums].each do |kit|
      it "stays under the fader that touched it, a drum's of #{kit} too" do
        s = session
        entry = kits[kit]
        run(s) { track(:lead, grid(kick: 'x...', snare: '..x.', cymbal: '...x').loop, entry); bg :lead }
        step(s, 5)
        b = surface(s)
        drum_page(s, b, :upper7, 1)
        at = labels(b).index('tune*')
        expect(at).not_to be_nil
        before = places(s)
        title = b.mapper.title
        run(s) { b.model.input(:"fader#{at + 1}", :value, 0.7) }
        b.tick.(0.3)
        step(s, 260)
        b.tick.()
        expect(s.knob_named(:"lead/cymbal_tune")).not_to be_nil
        expect(b.mapper.title).to eq(title)
        expect(columns(b)[at]).to eq('cymbal_tune')
        expect(labels(b)[at]).to eq('tune')
        expect(moved(before, places(s))).to eq([])
      end
    end
  end

  # #places after the line in the block is typed and :lead has played it.
  def typed(s, &line)
    run(s, &line)
    run(s) { bg :lead } if s.ui_graph(:lead).nil?
    step(s)
    places(s)
  end

  describe 'an edit of the patch' do
    it "leaves a typed kit's tune and decay on 1-2 when its level becomes a knob, and names two levels apart" do
      s = session
      kick = lambda do |level|
        typed(s) do
          track(:lead, grid(kick: 'x...').loop) do |k|
            kit(k) { voice(:kick, tune: 50, decay: 0.3) { |h| h.body(h.tune, decay: h.decay).then { |x| level ? x * MB::Sound.knob(:"lead/kick/level", 0.8) : x } } }
          end
        end
      end
      first = %w[kick_tune kick_decay]
      before = kick.(false)
      expect(before.slice(*first).values).to eq([[[:source, :kick, 1, 1]], [[:source, :kick, 1, 2]]])
      after = kick.(true)
      expect(after.slice(*first)).to eq(before.slice(*first))
      expect(after['kick/level']).to eq([[:source, :kick, 1, 3]])
      expect(info(s).slots.section(:source)[0].slots.compact.map(&:label)).to eq(['tune', 'decay', 'level', 'kick level'])
    end
  end

  # (his hands know where things are while it plays; a sound built fresh, a
  # saved set too, has the panel's knobs first)
  it "keeps every place while a sound plays, a new panel knob after them all, and a set saved then loads with the panel's first" do
    s = session
    line = lambda do |names|
      proc { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 1) { |v| names.sum { |n| v.hz.saw * knob(:"lead/#{n}", 0.3) } * v.amp_env } } }
    end
    before = typed(s, &line.(%w[a b c d e f g]))
    expect(before.values_at('a', 'g')).to eq([[[:source, nil, 1, 1]], [[:source, nil, 1, 7]]])
    after = typed(s, &line.(%w[a b c d e f g h i]))
    expect(moved(before.slice(*%w[a b c d e f g]), after)).to eq([])
    last = before.values.flatten(1).select { |sec, *| sec == :source }.max
    expect(after['h'].first <=> last).to eq(1)
    expect(after['i'].first <=> after['h'].first).to eq(1)

    other = session
    fresh = typed(other, &line.(%w[a b c d e f g h i]))
    expect(fresh.values_at('h', 'i')).to eq([[[:source, nil, 1, 8]], [[:source, nil, 2, 1]]])
    expect(places(reloaded(s))).to eq(fresh)
  end

  it "names two filters' cutoffs apart on one page" do
    s = session
    typed(s) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth { |v| v.hz.saw.lp4(800).lp4(knob(:"lead/cut", 500.0, range: 100.0..5000.0)) * v.amp_env } } }
    labels = info(s).slots.section(:filter)[0].slots.compact.map(&:label)
    expect(labels.uniq).to eq(labels)
    expect(labels).to include('cutoff', 'lp4 cutoff')
  end

  describe 'a save and a load' do
    # Numbers inside the sound that turn (no panel's), +n+ of them spread
    # over the pages; no tempo length, which takes lengths.
    def inner(s, n)
      list = info(s).nodes.flat_map(&:entries).select { |e| e.state == :live && e.name && (k = s.knob_named(e.name)) && MB::Sound::UI::Inspect::Settings.inner?(k) && k.value.instance_of?(Float) && k.spec.param&.type != :duration }.map(&:name).uniq
      n >= list.length ? list : Array.new(n) { |i| list[i * (list.length - 1) / [n - 1, 1].max] }
    end

    # What moves when +count+ numbers inside +entry+ are turned, and when that
    # set is saved and loaded, as text.
    def moves(clip, entry, count)
      s = session
      run(s) { track(:lead, clip, entry); bg :lead }
      step(s, 3)
      fresh = places(s)
      names = inner(s, count)
      run(s) { names.each { |n| k = s.knob_named(n); turn n, k.spec.value(k.spec.position(k.value) > 0.5 ? 0.3 : 0.7) } }
      step(s, 5)
      turned = places(s)
      loaded = places(reloaded(s))
      out = { turned: moved(fresh, turned), loaded: moved(turned, loaded), lost: turned.keys - loaded.keys }
      out.reject { |_, l| l.empty? }.map { |what, l| "#{entry.name} #{names.inspect} #{what}: #{l.length} #{l.first(3).inspect}" }
    ensure
      @sessions.each(&:close).clear
    end

    # (a saved set makes the numbers he turned before all others, and a
    # turned envelope was no longer like the one before it)
    it 'has every setting where it was, numbers inside a kit turned' do
      clip = MB::Sound.grid(kick: 'x...', snare: '..x.', cymbal: '...x').loop
      expect(kits.values.flat_map { |e| moves(clip, e, 4) }).to eq([])
    end

    it 'has every setting where it was, numbers inside an instrument turned' do
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop
      expect(%i[partial_keys ambient_drone init dnb_pad].flat_map { |n| moves(clip, MB::Sound::L.inst.public_send(n), 3) }).to eq([])
    end

    # (a sample of it in the slow tier: SweepSample)
    it 'has every setting where it was, over the library', :slow, :swept, render_budget: { seconds: 120, reason: 'plays, saves, and loads every instrument' } do
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop
      drums = MB::Sound.seq(*(35..81).to_a).n16.loop
      list = MB::Sound::Library.index.entries(kind: :instrument).reject { |e| "#{e.head_path} #{e.location}".match?(/sq80/i) }
      broken = SweepSample.take(list, 12).flat_map do |e|
        moves(clip, e, 3)
      rescue MB::Sound::Arrangement::PatchCheck::PatchError, MB::Sound::GraphIO::LoadError # (a kit takes drum notes)
        moves(drums, e, 3)
      end
      expect(broken).to eq([])
    end
  end

  describe 'a scene change' do
    # A tr808 with scenes of these drums, the first playing.
    def scenes(**list)
      s = session
      grids = list.transform_values { |drums| MB::Sound.grid(**drums.to_h { |d| [d, 'x...'] }).loop }
      entry = MB::Sound::L.kit.tr808
      run(s) { track(:lead, grids.values.first, entry); grids.each { |n, g| scene(n, lead: g) }; go grids.keys.first }
      step(s, 260)
      s
    end

    def go(s, b, name)
      run(s) { go name }
      step(s, 260)
      b&.tick&.call
    end

    # Kit +name+ on the track, playing its kick, snare, and cymbal or crash.
    # (a scene, or a grid, without a drum keeps the numbers it had, so a page
    # goes with its kit)
    def kit(s, b, name)
      run(s) { track(:lead, clip = grid(kick: 'x...', snare: '..x.', (name == :tr808 ? :cymbal : :crash) => '...x').loop, MB::Sound::L.kit.public_send(name)); bg :lead, clip }
      step(s, 260)
      b&.tick&.call
    end

    # (a drum's inner pages are numbered after those of the drums before it,
    # so a snare that joins renumbers the cymbal's)
    it "leaves a drum's inner page under the hands when a scene brings another drum, and when it goes" do
      s = scenes(a: %i[kick cymbal], b: %i[kick snare cymbal])
      kronos(s)
      b = surface(s)
      drum_page(s, b, :upper7, 2)
      expect(b.mapper.title).to match(/\ADESIGN  SOURCE CYMBAL 2 /)
      was = columns(b)
      expect(was.compact).to all(start_with('cymbal/'))
      %i[b a].each do |name|
        go(s, b, name)
        expect(b.mapper.title).to match(/\ADESIGN  SOURCE CYMBAL 2 /), "scene #{name}: #{b.mapper.title}"
        expect(columns(b)).to eq(was), "scene #{name}"
        expect(sliders(s)).to eq(['SOURCE CYMBAL 2', was]), "scene #{name}"
      end
    end

    it "keeps a keyboard's page alone too" do
      s = scenes(a: %i[kick cymbal], b: %i[kick snare cymbal])
      kronos(s)
      i = info(s)
      row = i.nodes.index { |n| n.voice == :cymbal && n.columns.each_value.min&.first.to_i > 16 }
      run(s) { MB::Sound::UI::Inspect.target = { track: :lead, node: row }.freeze }
      step(s, 3)
      was = sliders(s)
      expect(was[0]).to eq('SOURCE CYMBAL 2')
      go(s, nil, :b)
      expect(sliders(s)).to eq(was)
      # (a kit with no cymbal, and the first one again)
      kit(s, nil, :tr909)
      expect(sliders(s)[0]).to eq('SOURCE KICK')
      kit(s, nil, :tr808)
      expect(sliders(s)).to eq(was)
    end

    it 'shows the first page while the one he was on is gone, and that one again, unless he played the first' do
      s = session
      kit(s, nil, :tr808)
      b = surface(s)
      drum_page(s, b, :upper7, 2)
      was = columns(b)
      kit(s, b, :tr909)
      first = columns(b)
      expect(first.first(3)).to eq(%w[kick/tune kick/decay kick/level])
      kit(s, b, :tr808)
      expect(columns(b)).to eq(was)

      kit(s, b, :tr909)
      b.tick.(2.0) # (the motors are there)
      run(s) { b.model.input(:fader2, :value, 0.4) }
      b.tick.(2.0)
      kit(s, b, :tr808)
      expect(columns(b).first(3)).to eq(first.first(3))
    end

    it "goes to the drum's first page before the section's" do
      slots = MB::Sound::UI::Inspect::Slots
      page = ->(voice, nth, name) { slots::Page.new(title: '', seat: nil, voice: voice, nth: nth, slots: [name, *[nil] * 7]) }
      pages = { source: [page.(:kick, 0, :a), page.(:cymbal, 0, :b), page.(:kick, 1, :c)] }
      expect(slots.find(pages, [:source, :kick, 1])).to eq([:source, 2])
      expect(slots.find(pages, [:source, :cymbal, 1])).to be_nil
      expect(slots.near(pages, [:source, :cymbal, 1])).to eq([:source, 1])
      expect(slots.near(pages, [:source, :snare, 1])).to eq([:source, 0])
      expect(slots.near(pages, [:filter, nil, 0])).to be_nil
    end

    it 'puts nothing else under a hand on a fader when the page goes, and the next one once it lets go' do
      s = session
      kit(s, nil, :tr808)
      kronos(s)
      b = surface(s)
      drum_page(s, b, :upper7, 2)
      run(s) { track(:lead, clip = grid(kick: 'x...', crash: '...x').loop, MB::Sound::L.kit.tr909); bg :lead, clip }
      values = nil
      260.times do |i|
        run(s) { b.model.input(:fader2, :value, 0.3 + i * 0.001) }
        b.tick.(0.05)
        s.process_buffer
        values ||= s.knobs.transform_values(&:latest_value) if columns(b).none?
      end
      expect(b.mapper.title).to start_with('DESIGN  SOURCE CYMBAL 2')
      expect(columns(b)).to eq([nil] * 8)
      expect(sliders(s)).to eq(['SOURCE CYMBAL 2', [nil] * 8])
      expect(s.knobs.transform_values(&:latest_value)).to eq(values) # (the hand turned nothing)
      b.tick.(2.0)
      b.tick.()
      expect(columns(b).first(3)).to eq(%w[kick/tune kick/decay kick/level])
      expect(sliders(s)[0]).to eq('SOURCE KICK')
    end

    it "shows another track's page at once, a hand on a fader or not" do
      s = session
      kit(s, nil, :tr808)
      run(s) { track(:bass, seq(MB::Sound::C2).n4.loop, MB::Sound::L.inst.acid) }
      b = surface(s)
      drum_page(s, b, :upper7, 2)
      run(s) { b.model.input(:fader2, :value, 0.4) }
      run(s) { b.mapper.track = :bass }
      b.tick.(0.05)
      expect(b.mapper.title).to start_with('DESIGN  SOURCE').and include('(bass')
      expect(b.mapper.column_knobs.filter_map { _2 }).to all(start_with('bass/'))
      expect(columns(b).compact).not_to be_empty
    end

    # (an 808's hats and cymbal play six oscillators of the kit's)
    it "gives what several drums share a page of the kit's, a cymbal's the same with and without hats, by either's key" do
      pages = [%i[cymbal], %i[closed_hat cymbal], %i[kick closed_hat open_hat cymbal]].map do |drums|
        info(scenes(a: drums)).slots.section(:source).select { |p| p.voice == :cymbal || p.part }.map { |p| [p.title, p.slots.map { |x| x && bare(x.name) }] }
      end
      expect(pages.uniq.length).to eq(1)
      expect(pages[0].last).to match(['METAL', include('metal/tone[2]/frequency')])

      s = scenes(a: %i[kick cymbal])
      b = surface(s)
      n = pages[0].length
      drum_page(s, b, :upper7, n)
      expect(columns(b)).to eq(pages[0].last[1])
      drum_page(s, b, :upper1, info(s).slots.section(:source).count { |p| p.voice == :kick } + 1)
      expect(b.mapper.voice).to eq(:kick) # (which has none of it: its first page again)
    end
  end

  describe 'an effect insert' do
    # (his pages: the patch's own effects, all of them, then the insert's)
    it "leaves the page of the patch's effects showing, with the number the inspector gives it, on every device" do
      s = session
      typed(s) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth { |v| v.hz.saw * v.amp_env }.delay(0.3, feedback: 0.4).reverb(mix: 0.2) } }
      kronos(s)
      b = surface(s)
      2.times { b.tap.(:page4) }
      number = -> { info(s).nodes.flat_map { |n| n.section == :fx ? n.columns.to_a : [] }.to_h[:shift].first }
      expect(b.mapper.title).to eq("DESIGN  FX #{number.()}/3 (lead)")
      was = columns(b)
      expect(was).to include('reverb/shift')
      [-> { fx :lead, ->(x) { x.lp4(2000) } }, -> { fx :lead, nil }].each do |line|
        run(s) { instance_exec(&line) }
        step(s)
        b.tick.()
        expect(columns(b)).to eq(was)
        expect(b.mapper.title).to eq("DESIGN  FX #{number.()}/3 (lead)")
        expect(sliders(s)).to eq(["FX #{number.()}", was])
      end
    end

    it "is numbered from one, after the patch's own pages" do
      s = session
      typed(s) { track(:lead, seq(MB::Sound::C3).n4.loop, fx: ->(x) { x.lp4(2000) }) { |c| c.synth { |v| v.hz.saw * v.amp_env }.reverb(mix: 0.2) } }
      b = surface(s)
      seen = 4.times.map { b.tap.(:page4); [b.mapper.title[/FX.*(?= \()/], columns(b).compact.first] }
      expect(seen).to eq([['FX 1/2', 'reverb/decay'], ['FX 2/2', 'reverb/shift'], ['FX TRACK FX', 'fx/cutoff'], ['FX 1/2', 'reverb/decay']])
    end

    # (an amp; one with envelopes of its own, on a filter and on the level; a
    # reverb, two outputs of one node)
    INSERTS = {
      amp: ->(x) { ((x.hp1(70) * 2.1).softclip(0.15, 0.8).chebyshev(h1: 1, h2: 0.12).filter(:lowpass, cutoff: 4500, quality: 0.7) / 2) },
      envelopes: ->(x) { x.lp4(MB::Sound.env(0.01, 0.2, 0.3, 0.1) * 900 + 200, resonance: 0.4) * MB::Sound.env(0.01, 0.1, 0.5, 0.2) },
      reverb: ->(x) { x.reverb(mix: 0.2) },
    }.freeze

    # What each of +inserts+ moves of the sound +make+ (called in a session)
    # plays, as a session has it that the insert comes to and as one that
    # starts with it.
    def moved_by_inserts(name, inserts = INSERTS, &make)
      s = session
      run(s, &make)
      step(s, 2)
      was = places(s)
      inserts.flat_map do |word, effect|
        run(s) { fx :lead, effect, on: :now }
        step(s, 4)
        other = session
        run(other, &make)
        run(other) { fx :lead, effect, on: :now }
        step(other, 4)
        { added: places(s), there: places(other) }.flat_map do |how, now|
          none = now.values.flatten(1).any? { |sec, *| sec == :track_fx } ? [] : ["#{name}: #{word} (#{how}) is on no TRACK FX page"]
          none + was.filter_map { |k, at| "#{name}: #{word} (#{how}) moved #{k} from #{at.inspect} to #{now[k].inspect}" if now[k] != at }
        end
      end
    end

    # (his house organ: `perc`, on SOURCE as a knob on no row, went to FILTER 4
    # once an amp was on the track: page-hold-1)
    it 'moves no knob of a sound whose last level is a knob before its filters, or of one with a reverb' do
      broken = moved_by_inserts('organ') do
        track(:lead, seq(MB::Sound::C3).n4.loop) { |c|
          c.synth(voices: 2) { |v|
            click = knob(:"lead/click", (0.0..1.7).at(0.8))
            ping = v.hz.sine.chebyshev(h6: 0.7) * v.env(0, 0.1, 0, 0.01) * knob(:"lead/perc", (0.0..2.0).at(1.0))
            (v.hz.sine + ping) * v.amp_env(0.001, 0.01, 1, 0.012) + (noise * click).hp1(1000).lp4(3000) * v.env(0, 0.012, 0, 0.005)
          }
        }
      end
      broken += moved_by_inserts('hall') { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(800) * v.amp_env }.reverb(mix: 0.3) } }
      expect(broken).to eq([])
    end

    # (an effect that hands on its input, or a side of it, was taken for what
    # made it: the review of page-hold-1)
    it 'moves no knob of a panned or stereo sound under effects that hand on their input, or work on one side' do
      amp = INSERTS[:amp]
      same = ->(x) { x }
      list = { handed_on: [same, INSERTS[:reverb]], named: [->(x) { x.named(:whole) }, amp], after: [amp, same],
               one_side: ->(x) { MB::Sound.stereo(x.left.lp4(500), x.right) }, other_side: [->(x) { MB::Sound.stereo(x.left, x.right.lp4(500)) }, amp], right_first: ->(x) { (x.right + x.left).lp4(300) } }
      sounds = {
        mono: ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(800) * v.amp_env } * MB::Sound.knob(:"lead/lvl", (0.0..1.0).at(0.5)) },
        panned: ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(800) * v.amp_env }.pan(MB::Sound.knob(:"lead/pos", (-1.0..1.0).at(0.2))) },
        sides: ->(c) { x = c.synth(voices: 2) { |v| v.hz.saw * v.amp_env }; MB::Sound.stereo(x.lp4(MB::Sound.knob(:"lead/lcut", (100.0..4000.0).at(700))), x.hp1(MB::Sound.knob(:"lead/rcut", (100.0..4000.0).at(300))).chebyshev(h1: 1, h2: 0.1)) },
      }
      broken = sounds.flat_map { |name, patch| moved_by_inserts(name, (name == :mono ? list.reject { |w, _| w.match?(/side|right/) } : list)) { track(:lead, seq(MB::Sound::C3).n4.loop, &patch) } }
      expect(broken).to eq([])
    end

    # (a sample of it: SweepSample; the whole library, 66 of 100 sounds of
    # which moved before page-hold-1, in rake spec:sweeps)
    it 'moves no knob of the sounds in the library', :slow, :swept, render_budget: { seconds: 60, reason: 'builds each of its instruments seven times' } do
      beat = MB::Sound.seq(*(35..81).to_a).n16.loop
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop
      list = MB::Sound::Library.index.entries(kind: :instrument).reject { |e| "#{e.head_path} #{e.location}".match?(/sq80/i) }
      list += %i[tr808 tr909].map { |k| MB::Sound::L.kit.public_send(k) }
      broken = SweepSample.take(list, 8).flat_map do |e|
        moved_by_inserts(e.name) { track(:lead, e); bg :lead, clip }
      rescue MB::Sound::Arrangement::PatchCheck::PatchError, MB::Sound::GraphIO::LoadError # (a kit takes drum notes)
        moved_by_inserts(e.name) { track(:lead, e); bg :lead, beat }
      end
      expect(broken).to eq([])
    end
  end

  # (the surface plugged in, or the inspector opened, in the bar before a
  # swap lands: it laid the sound playing out anew)
  { fm_ep: :house_bass, tr808: :tr909 }.each do |playing, coming|
    it "is the same in a view opened while #{coming} waits for its bar as in one that was open on #{playing}" do
      play = lambda do |s, name|
        kit = %i[tr808 tr909].include?(name)
        clip = kit ? MB::Sound.grid(kick: 'x...', (name == :tr808 ? :cymbal : :crash) => '...x').loop : MB::Sound.seq(MB::Sound::C3).n4.loop
        run(s) { track(:lead, clip, (kit ? MB::Sound::L.kit : MB::Sound::L.inst).public_send(name)); bg :lead, clip }
      end
      s = session
      play.(s, playing)
      step(s)
      open = MB::Sound::UI::Inspect::Gatherer.new
      places(s, view: open)
      build = info(s).nodes.flat_map(&:entries).find { |e| e.state == :live && e.name && s.knob_named(e.name) }.name
      run(s) { turn build, s.knob_named(build).spec.value(0.7) }
      step(s)
      before = places(s, view: open)
      play.(s, coming)
      step(s, 2)
      expect(s.queued(:lead)).not_to be_empty
      expect(moved(places(s, view: open), places(s))).to eq([])
      expect(moved(before, places(s))).to eq([]) # (looked at twice: nothing was remembered of the one waiting)
      # (and what lands is laid out by the rule, with nothing of the one before)
      step(s, 260)
      landed = places(s)
      other = session
      play.(other, coming)
      step(other)
      expect(landed).to eq(places(other))
    end
  end
end
