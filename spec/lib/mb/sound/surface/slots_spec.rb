# One place for every control (live knobs M5, the thin layout): the slot
# table (UI::Inspect::Slots) and the three that read it, the inspector, the
# BCF2000's DESIGN pages, and the KRONOS's sliders and knobs, each against a
# table written by hand (spec/support/expected_slots.rb), so views that all
# read one wrong map still fail.
require_relative '../../../../support/expected_slots'
require_relative '../../../../support/expected_slot_names'

RSpec.describe('one slot table', :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:slots) { MB::Sound::UI::Inspect::Slots }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    MB::Sound::UI::Inspect.target = nil
  end

  # (fader 8 as the master turns the process's listening level)
  before { @monitor_gain = MB::Sound::Session.monitor_gain }

  after do
    MB::Sound::Session.monitor_gain = @monitor_gain
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.close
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

  def info(s, track = :lead, view: MB::Sound::UI::Inspect::Gatherer.new) = run(s) { view.call(MB::Sound::Session.current, { track: track }) }

  def bare(list) = list.map { |n| n&.to_s&.delete_prefix('lead/') }

  # { section => [[name or nil] * 8, ...] } of the table.
  def table(s, **view) = info(s, **view).slots.pages.transform_values { |ps| ps.map { |p| bare(p.slots.map { |x| x&.name }) } }

  # A BCF2000 (a fake one) with DESIGN on :lead.
  def surface(s)
    now = [100.0]
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
    side = MB::Sound::Surface::SessionSide.new(s)
    mapper = run(s) { MB::Sound::Surface::Mapper.new(model, side, track: :lead, worker: false, clock: -> { now[0] }) }
    tick = ->(dt = 1.0) { now[0] += dt; run(s) { model.tick(now[0]); mapper.tick(now[0]) } }
    tap = ->(id) { run(s) { model.input(id, :press); model.input(id, :release) }; tick.() }
    Struct.new(:model, :mapper, :side, :tick, :tap, :now).new(model, mapper, side, tick, tap, now)
  end

  # What the BCF's eight columns turn (or would, at the first touch).
  def columns(b) = bare(b.mapper.column_knobs.map { _2 })

  def kronos(s, follow = :lead) = run(s) { surface 'KRONOS', profile: :kronos, follow: follow }

  def sliders(s) = bare((1..8).map { |i| s.controls.slot_of('KRONOS', :"slider#{i}") })
  def knobs(s) = bare((1..8).map { |i| s.controls.slot_of('KRONOS', :"knob#{i}") })

  # The table's +name+ of a setting of +inst+ as it is called now.
  def now(inst, name) = name && ExpectedSlots::NAMES.dig(inst, name) || name

  # The settings of +i+ that are detail (inner numbers, Inspect::Settings).
  def detail(i) = bare(i.nodes.flat_map(&:entries).select { |e| e.relevance == MB::Sound::UI::Inspect::Entries::DETAIL }.map(&:name))

  PAGE_KEYS = { source: :page1, filter: :page2, amp: :page3 }.freeze

  ExpectedSlots::SYNTHS.each do |inst, want|
    it "has #{inst}'s controls where they belong, in the table, the inspector, the BCF2000, and the KRONOS" do
      s = session
      run(s) { track(:lead, MB::Sound::L.inst.public_send(inst)) }
      want = want.transform_values { |pages| pages.map { |page| page.map { |n| now(inst, n) } } }
      got = table(s)
      i = info(s)
      # (a section with nothing but detail is no part of the table: AMP, for how
      # many voices a sound without an amp envelope has)
      expect(got.reject { |_, pages| (pages.flatten.compact - detail(i)).empty? }.keys).to match_array(want.keys)
      want.each do |sec, pages|
        expect(got[sec].first(pages.length)).to eq(pages), "#{sec}: #{got[sec].inspect}"
        # (pages after the table's hold what is inside the sound, never one
        # of the settings it has)
        expect(got[sec].drop(pages.length).flatten.compact - detail(i)).to eq([]), "#{sec}: #{got[sec].inspect}"
        expect(pages.flatten.compact & detail(i)).to eq([])
      end

      # The inspector: each param beside its column, in the columns' order.
      want.each do |sec, pages|
        rows = i.section_rows(sec)
        seen = rows.flat_map { |r| i.nodes[r].columns.map { |p, (page, col)| [page, col, p] } }
        seen.each do |page, col, p|
          next if page > pages.length

          name = pages[page - 1][col - 1]
          expect(name).not_to be_nil, "#{inst} #{sec}: the inspector has #{p} on #{page}.#{col}, an empty column"
        end
        expect(rows.filter_map { |r| i.nodes[r].columns.values.min }).to eq(rows.filter_map { |r| i.nodes[r].columns.values.min }.sort)
      end

      # The BCF2000: every page by the menu, two presses; the KRONOS beside it.
      b = surface(s)
      kronos(s)
      want.each do |sec, pages|
        pages.each_with_index do |page, n|
          next if page.none?

          key = PAGE_KEYS.fetch(sec, :page4)
          row = sec == :fx ? 'lower' : 'upper'
          run(s) do
            b.model.input(key, :press)
            b.model.input(:"#{row}#{n + 1}", :press)
            b.model.input(:"#{row}#{n + 1}", :release)
            b.model.input(key, :release)
          end
          b.tick.()
          expect(columns(b)).to eq(page), "#{inst} #{sec} #{n + 1}: BCF #{columns(b).inspect}"
          live = page.map { |k| k && s.knob_named(:"lead/#{k}") ? k : nil } # (one its first touch would make: the BCF's alone)
          expect(sliders(s)).to eq(live)
          expect(knobs(s)).to eq(live)
        end
      end
    end
  end

  ExpectedSlots::KITS.each do |kit, voices|
    it "gives each voice of the #{kit} its own key and page, whichever pattern plays" do
      patterns = [nil, { kick: 'x...' }, { snare: 'x...', closed_hat: 'x.x.' }]
      patterns << voices.keys.to_h { |v| [v, 'x...'] }
      patterns.each do |rows|
        s = session
        run(s) { rows ? track(:lead, grid(**rows), MB::Sound::L.kit.public_send(kit)) : track(:lead, MB::Sound::L.kit.public_send(kit)) }
        t = info(s).slots
        voices.each do |v, (seat, cols)|
          p = t.section(:source).find { |x| x.voice == v }
          first = cols - [:rest]
          expect(p&.seat).to eq(seat), "#{kit} #{v} with #{rows.inspect}: seat #{p&.seat.inspect}"
          expect(bare(p.slots.map { |x| x&.name }).first(first.length)).to eq(first), "#{kit} #{v} with #{rows.inspect}"
        end
        # (and a page of the kit's: the oscillators an 808's hats and cymbal share)
        expect(t.section(:source).reject(&:part).map(&:voice).uniq).to match_array(voices.keys)
        expect(t.section(:source).filter_map(&:part)).to eq(kit == :tr808 && rows&.key?(:closed_hat) ? %i[metal] : [])
      end
    end
  end

  # (what is inside a drum is on pages after every drum's: its key again)
  it "steps through a drum's inner pages by its own key while the page key is held, and back to its first" do
    s = session
    run(s) { track(:lead, grid(kick: 'x...', snare: '..x.').loop, MB::Sound::L.kit.tr808) }
    b = surface(s)
    press = lambda do |key|
      run(s) { %i[press release].each { |a| b.model.input(key, a) } }
      b.tick.(0.1)
      [b.mapper.voice, columns(b).first(3)]
    end
    run(s) { b.model.input(:page1, :press) }
    first = [:snare, %w[snare/tune snare/decay snare/level]]
    expect(press.(:upper2)).to eq(first)
    pages = info(s).slots.section(:source).select { |p| p.voice == :snare }.map { |p| bare(p.slots.map { |x| x&.name }).first(3) }
    expect(pages.length).to be > 2
    expect(pages.drop(1).map { press.(:upper2) }).to eq(pages.drop(1).map { |c| [:snare, c] })
    expect(press.(:upper2)).to eq(first)
    expect(press.(:upper2)[1]).to eq(pages[1])
    expect(press.(:upper1)[0]).to eq(:kick) # (another drum: its first page)
    run(s) { b.model.input(:page1, :release) }
  end

  it 'gives two kits the same key for a voice both have, and other voices the keys left' do
    a, b = ExpectedSlots::KITS.values.map { |v| v.transform_values(&:first) }
    (a.keys & b.keys).each { |v| expect(a[v]).to eq(b[v]) }
    expect(slots.seats(%i[zap kick bell snare])).to eq(kick: 1, snare: 2, zap: 3, bell: 4)
    many = slots.seats((1..20).map { |i| :"v#{i}" })
    expect(many.values).to eq((1..20).to_a)
  end

  # His words, 2026-12-20: "The first slider changed decay, not attack, on
  # this instrument"; "I have no idea where the attack slider is".
  it 'has the attack on fader 5 and slider 5, and says so, on jungle_keys, init, and acid in turn' do
    s = session
    run(s) { track(:lead, MB::Sound::L.inst.jungle_keys) }
    kronos(s)
    expect(sliders(s)[4]).to eq('amp_env/attack') # (ENV, with no surface and nothing picked)
    b = surface(s)
    { jungle_keys: 'amp_env/attack', init: 'attack', acid: 'env/attack' }.each do |inst, attack|
      run(s) { track(:lead, MB::Sound::L.inst.public_send(inst)) }
      b.tick.()
      b.tap.(:page3) unless b.mapper.page.section == :amp
      expect(b.mapper.title).to match(/\ADESIGN  AMP ENV( 1\/\d)? \(lead/)
      expect(b.mapper.columns[4][1]).to eq('attack')
      expect([columns(b)[4], sliders(s)[4], knobs(s)[4]]).to eq([attack] * 3)
      expect(s.controls.lines.join("\n")).to include('knobs and sliders 1-8: lead AMP ENV: ', " 5 #{attack}, 6 ")
      expect(MB::Sound::Surface::PanelMap.text(b.mapper)).to end_with("\nKRONOS: knobs and sliders 1-8 as the columns above")
      row = info(s).nodes.find { |n| n.what == 'amp env' }
      expect(row.columns.first(4)).to eq([[:attack, [1, 5]], [:decay, [1, 6]], [:sustain, [1, 7]], [:release, [1, 8]]])
    end
  end

  # Table +t+ of the init voice with osc 2's phase by the name it has with
  # sync off (a synced oscillator starts where its master says: its phase is
  # no knob, but a number its first turn binds, on the same column).
  def synced(t) = t.merge(source: t[:source].map { |p| p.map { |n| n == 'phase' ? 'osc2/phase' : n } })

  # His words: "The sync issue was partly that I didn't know which fader it
  # mapped to, and partly that the controls kept changing their ordering";
  # "control order in the inspector kept changing for osc2".
  it "keeps every control of the init voice in place, osc 2's in the inspector too, when its sync turns on and off" do
    s = session
    run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.init); bg :lead }
    2.times { s.process_buffer }
    b = surface(s)
    kronos(s)
    osc2 = -> { i = info(s); r = i.section_rows(:source).find { |x| i.nodes[x].label == 'osc2' }; i.nodes[r].columns.sort_by(&:last) }
    before = [table(s), osc2.(), columns(b), sliders(s)]
    expect(before[2][4]).to eq('sync')
    [1, 0, 1].each do |v|
      run(s) { turn :"lead/sync", v }
      130.times { s.process_buffer }
      expect(s.knob_named(:"lead/sync").value).to eq(v)
      b.tick.()
      expect([synced(table(s)), osc2.(), columns(b), sliders(s)]).to eq(before), "sync #{v}"
    end
  end

  # (partial_keys: two mod envelopes with one `decay` between them; both rows
  # moved beside the amp envelope, "mod attack" twice)
  it 'has one row beside the amp envelope, another that shares its knob staying where it was' do
    s = session
    run(s) { track(:lead, MB::Sound::L.inst.partial_keys) }
    i = info(s)
    envs = i.nodes.select { |n| n.what == 'mod env' }
    expect(envs.length).to be > 1
    expect(envs.map(&:section).tally).to eq(amp: 1, envs.map(&:section).find { |x| x != :amp } => envs.length - 1)
    expect(i.nodes[i.slots.second].section).to eq(:amp)
  end

  # A param on two columns (nine shipped presets share a release between
  # their envelopes): both turn it, both follow it.
  it "puts the init voice's shared release under the same finger on FILTER and ENV, as the filter's and the amp's" do
    s = session
    run(s) { track(:lead, MB::Sound::L.inst.init) }
    b = surface(s)
    k = s.knob_named(:"lead/release")
    %i[page2 page3].zip([0.9, 0.3]) do |page, to|
      b.tap.(page)
      expect(columns(b)[7]).to eq('release')
      expect(b.mapper.columns[7].last).to eq('release')
      run(s) { b.model.input(:fader8, :value, to) }
      150.times { b.tick.(0.02) }
      expect(k.spec.position(k.latest_value)).to be_within(0.01).of(to)
    end
    run(s) { turn :"lead/release", 0.05 }
    %i[page2 page3].each do |page|
      b.tap.(page)
      150.times { b.tick.(0.02) } # (the motor glides there: MotorFollower)
      expect(b.model.value(:fader8)).to be_within(0.01).of(k.spec.position(0.05))
    end
    i = info(s)
    expect(i.nodes.select { |n| n.what.to_s.end_with?(' env') }.to_h { |n| [n.what, [n.section, n.columns[:release]]] }).to eq('filter env' => [:filter, [1, 8]], 'amp env' => [:amp, [1, 8]])
  end

  # (a patch typed again without its filter envelope, then with it: nothing
  # else on the page moves)
  it "keeps FILTER's envelope columns empty while the envelope is gone, and gives them back" do
    s = session
    patch = lambda { |env|
      run(s) do
        track(:lead) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(env ? v.env(0.01, 0.2, 0.3, 0.1) * 2000 + 300 : 900, resonance: 0.4, drive: 1.5) * v.amp_env } }
      end
      table(s)[:filter][0]
    }
    first = patch.(true)
    expect(first.first(2)).to match([/cutoff/, /resonance/])
    expect(first.last(4).map { |n| n[%r{[^/]+\z}] }).to eq(%w[attack decay sustain release])
    without = patch.(false)
    expect(without.last(4)).to eq([nil] * 4)
    expect(without[1]).to eq(first[1])
    expect(patch.(true)).to eq(first)
  end

  # His words: "If e.g. envelope decay is bound to something else, the
  # control that appears in that position should still control the decay by
  # the end of this project."
  it 'keeps a parameter on its column when cables and another control drive it, and turns its own value' do
    s = session
    run(s) { track(:lead, seq(MB::Sound::C3).n8.loop, MB::Sound::L.inst.init); bg :lead }
    3.times { s.process_buffer }
    b = surface(s)
    kronos(s)
    b.tap.(:page3)
    before = table(s)
    expect(columns(b)[5]).to eq('decay')
    run(s) { wire :"lead/decay", :aftertouch, 0.5; wire :"lead/decay", 3.hz.lfo, 0.1; assign :"lead/decay", cc: 24, input: 'KRONOS' }
    20.times { s.process_buffer }
    run(s) { turn :"lead/sync", 1 } # (built again with the cables in)
    130.times { s.process_buffer }
    b.tick.()
    expect(synced(table(s))).to eq(before)
    expect(columns(b)[5]).to eq('decay')
    expect(sliders(s)[5]).to eq('decay')
    k = s.knob_named(:"lead/decay")
    run(s) { b.model.input(:fader6, :value, 0.3) }
    8.times { b.tick.(0.5); s.process_buffer }
    expect(k.spec.position(k.target)).to be_within(0.01).of(0.3)
    expect(k.cables.length).to eq(2)
  end

  # Column 8 is a column like the others in DESIGN: `learn` and `assign`
  # take it (and leave the listening level alone).
  # What a sound's own knobs do to the front pages (written by hand).
  describe "a sound's own knobs" do
    # Each column of page +nth+ of +section+: [name, label].
    def front(inst, section, nth = 0)
      s = session
      run(s) { track(:lead, MB::Sound::L.inst.public_send(inst)); bg(:lead, seq(MB::Sound::C3).n4.loop) }
      2.times { s.process_buffer }
      info(s).slots.pages[section][nth].slots.map { |x| x && [bare([x.name]).first, x.label] }
    end

    # (after the amp: string_clav's lowpass follows its damper; notch_reese's
    # and talking_sub's were on FX with no FILTER page at all)
    %i[string_clav notch_reese talking_sub clean_reese].each do |inst|
      it "has #{inst}'s own cutoff on FILTER 1's first column, though its filter comes after the amp" do
        expect(front(inst, :filter).first).to eq(%w[cutoff cutoff])
      end
    end

    it "has roller's cutoff there before its tone, which sets another filter's" do
      columns = front(:roller, :filter)
      expect(columns.first).to eq(%w[cutoff cutoff])
      expect(columns.compact.map(&:first)).to include('tone')
    end

    it "calls the first column by the knob on it where that is no cutoff: brass_section's blare, felt_piano's felt" do
      expect(front(:brass_section, :filter).first).to eq(%w[blare blare])
      expect(front(:felt_piano, :filter).first).to eq(%w[felt felt])
    end

    # (a bind names its knob :"lead/cutoff", as an instrument's param is)
    it 'moves no filter to another fader when a bind or a typed knob is called cutoff' do
      s = session
      saw = proc { |v| v.hz.unison(3, spread: 1).saw.lp4(2000) * v.amp_env }
      run(s) { track(:lead) { |c| c.synth(voices: 2, &saw).hp1(100) }; bg(:lead, seq(MB::Sound::C3).n4.loop) }
      3.times { s.process_buffer }
      before = table(s)
      expect(before[:filter][0].first(2)).to eq(%w[lp4/cutoff lp4/resonance])
      expect(before[:fx][0][0]).to end_with('/cutoff')

      run(s) { bind(:lead, hp1: :cutoff) }
      130.times { s.process_buffer }
      expect(table(s)[:filter]).to eq(before[:filter])
      expect(table(s)[:fx][0][0]).to eq('cutoff')

      run(s) { track(:lead) { |c| c.synth(voices: 2, &saw).hp1(knob(:"lead/cutoff", 120, range: 20..5000)) } }
      130.times { s.process_buffer }
      expect(table(s)[:filter]).to eq(before[:filter])
    end

    it "leaves a filter after the amp that another track's cutoff turns on FX" do
      s = session
      run(s) { track(:lead) { |c| (c.synth(voices: 2) { |v| v.hz.saw * v.amp_env }).lp4(knob(:"bass/cutoff", 800, range: 100..5000)) }; bg(:lead, seq(MB::Sound::C3).n4.loop) }
      3.times { s.process_buffer }
      expect(table(s)).not_to include(:filter)
      expect(table(s)[:fx][0][0]).to eq('bass/cutoff')
    end

    # The section of each lowpass of a document whose `cutoff` is +use+d so.
    def lowpass_sections(use)
      s = session
      doc = "graph 37, kind: :synth, name: \"d\"\ninputs midi: :notes\nparam :cutoff, (100.0..5000.0).at(800.0)\n#{use}\n"
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'd.mbg.rb')
        File.write(path, doc)
        run(s) { track(:lead) { |c| MB::Sound.preset(path, midi: c) }; bg(:lead, seq(MB::Sound::C3).n4.loop) }
        3.times { s.process_buffer }
        info(s).nodes.filter_map { |n| [n.label, n.section] if n.label.match?(/lp4|lowpass/) }
      end
    end

    it "finds the filter an instrument's cutoff sets through smoothing, and one before the amp before an echo's" do
      expect(lowpass_sections('synth(Notes.new(midi), voices: 2) { |v| v.hz.saw * v.amp_env }.lp4(cutoff.smooth(0.1))')).to eq([['lp4', :filter]])
      echo = lowpass_sections('synth(Notes.new(midi), voices: 2) { |v| v.hz.saw.lp4(v.env(0.01, 0.1, 0.5, 0.1) * cutoff + 100) * v.amp_env }.delay(0.2, feedback: 0.4) { |x| x.lp1(cutoff) }')
      expect(echo).to contain_exactly(['lp4', :filter], [a_string_including('lowpass'), :fx])
    end

    it "has an instrument's cutoff there however the track uses it, in a block or with more after it" do
      [->(c) { MB::Sound.preset('string_clav', midi: c) }, ->(c) { MB::Sound.preset('string_clav', midi: c).at(-3.db) }, ->(c) { MB::Sound::L.inst.string_clav.call(c) },
       ->(c) { k = MB::Sound.knob(:'lead/both', 800, range: 100..5000); MB::Sound.preset('string_clav', midi: c, drive: 2, wah: k, cutoff: k) }].each do |patch|
        s = session
        run(s) { track(:lead, &patch); bg(:lead, seq(MB::Sound::C3).n4.loop) }
        2.times { s.process_buffer }
        expect(table(s)[:filter][0][0]).to eq('cutoff').or eq('both')
      end
    end

    # (the mark stayed on the knob after the instrument was built, so whatever
    # read it next was taken for the instrument's own)
    it "moves no filter that reads an instrument's cutoff from outside it, live or loaded, nor an effect document's" do
      voice = proc { |v| v.hz.saw.lp4(2000) * v.amp_env }
      s = session
      run(s) do
        clip = seq(MB::Sound::C3).n4.loop
        k = knob(:"bass/cutoff", 120, range: 20..5000)
        track(:bass, MB::Sound::L.inst.clean_reese)
        bg(:bass, clip)
        track(:lead, clip) { |c| c.synth(voices: 2, &voice).hp1(k) }
        track(:pad, clip) { |c| c.synth(voices: 2, &voice).hp1(knob(:"bass/cutoff")) }
        bg(:lead)
        bg(:pad)
      end
      3.times { s.process_buffer }
      firsts = ->(x) { %i[lead pad].map { |t| info(x, t).slots.pages[:filter][0].slots[0].name.to_s } }
      expect(firsts.(s)).to eq(%w[lead/lp4/cutoff pad/lp4/cutoff])

      Dir.mktmpdir do |dir|
        set = File.join(dir, 's.mbg.rb')
        run(s) { MB::Sound::GraphIO.save(set, s.arrangement) }
        o = session
        MB::Sound::GraphIO.load(set, session: o, trust: :code)
        run(o) { %i[lead pad].each { |t| bg(t) unless o.ui_graph(t) } }
        130.times { o.process_buffer }
        expect(firsts.(o)).to eq(%w[lead/lp4/cutoff pad/lp4/cutoff])

        fx = File.join(dir, 'low.mbg.rb')
        File.write(fx, "graph 37, kind: :effect, name: \"low\"\ninputs input: :audio\nparam :cutoff, (100.0..5000.0).at(800.0)\ninput.lp4(cutoff)\n")
        x = session
        run(x) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| MB::Sound.preset(fx, input: c.synth(voices: 2, &voice)) }; bg(:lead) }
        3.times { x.process_buffer }
        expect(info(x).slots.pages[:filter][0].slots[0].name).to eq(:"lead/lp4/cutoff")
      end
    end

    it 'marks a knob for the thread that builds the instrument, for every param it is, and only while it builds' do
      k = MB::Sound::GraphNode::Knob.new(:x, 0.5)
      declaring = MB::Sound::Arrangement::TrackKnobs.method(:declaring)
      declaring.call({ wah: k, cutoff: k, level: 1 }) do
        expect(k.get_sampler.declares).to eq(%i[wah cutoff])
        expect(Thread.new { k.get_sampler.declares }.value).to be_nil
        expect(Thread.new { declaring.call({ tone: k }) { k.get_sampler.declares } }.value).to eq([:tone])
        expect { declaring.call({ tone: k }) { raise 'no' } }.to raise_error('no')
        expect(k.get_sampler.declares).to eq(%i[wah cutoff])
      end
      expect(k.get_sampler.declares).to be_nil
    end

    # (the waiting sound has no cutoff, so the playing one's knob has left the
    # Session already)
    it 'has it there in a view opened while another sound waits, and after that one is undone' do
      s = session
      run(s) { track(:lead, MB::Sound::L.inst.clean_reese); bg(:lead, seq(MB::Sound::C3).n4.loop) }
      3.times { s.process_buffer }
      run(s) { track(:lead, MB::Sound::L.inst.marimba) }
      view = MB::Sound::UI::Inspect::Gatherer.new
      expect(table(s, view: view)[:filter][0][0]).to eq('cutoff')
      run(s) { undo }
      130.times { s.process_buffer }
      expect(table(s, view: view)[:filter][0][0]).to eq('cutoff')
    end

    it "says release, not decay twice, where the decay's knob is in both" do
      s = session
      run(s) do
        kn = ->(n, v, r) { knob(:"lead/#{n}", v, range: r) }
        track(:lead) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.env(0.01, kn[:decay, 0.3, 0.1..2] * kn[:bite, 1.0, 0.1..3], 0.3, kn[:decay, 0.3, 0.1..2] * kn[:bite, 1.0, 0.1..3]) } }
        bg(:lead, seq(MB::Sound::C3).n4.loop)
      end
      3.times { s.process_buffer }
      expect(info(s).slots.pages[:amp][0].slots.values_at(5, 7).map { |x| [bare([x.name])[0], x.label] }).to eq([%w[decay decay], %w[decay release]])
    end

    it 'keeps a stage on its column, called by its knob, when the code multiplies that by another' do
      s = session
      run(s) do
        kn = ->(n, v, r) { knob(:"lead/#{n}", v, range: r) }
        track(:lead) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.env(0.01, kn[:length, 0.3, 0.1..2] * kn[:bite, 1.0, 0.1..3], 0.3, kn[:tail, 0.3, 0.1..2] * kn[:bite, 1.0, 0.1..3]) } }
        bg(:lead, seq(MB::Sound::C3).n4.loop)
      end
      3.times { s.process_buffer }
      expect(info(s).slots.pages[:amp][0].slots.values_at(5, 7).map(&:label)).to eq(%w[length tail])
    end

    it "calls an envelope's column so too: ghost_voice's variant, in its attack and its release" do
      columns = front(:ghost_voice, :amp)
      expect(columns.values_at(4, 7)).to eq([%w[variant variant]] * 2)
      expect(columns[5].last).to eq('decay')
    end
  end

  it 'learns and shows a knob on fader 8 in DESIGN, not under SHIFT and not where column 8 is the master' do
    s = session
    run(s) { track(:lead, MB::Sound::L.inst.init); knob(:x, 0.5, smooth: 0) }
    b = surface(s)
    b.tap.(:page3)
    s.controls.device('BCF2000', profile: :bcf2000, surface: true)
    b.mapper.claim = ->(e, master = false) { s.controls.surface_event('BCF2000', e, master) }
    b.mapper.overlay = ->(id) { s.controls.surface_target('BCF2000', id) }
    allow(s).to receive(:controls_say)
    s.controls.learn(:x)
    run(s) { b.model.input(:user4, :press); b.model.input(:fader8, :value, 0.6); b.model.input(:user4, :release) }
    expect(s.controls.learning).not_to be_nil
    b.tick.(5.0)
    run(s) { b.model.input(:fader8, :value, 0.3) }
    expect(s.controls.learning).to be_nil
    b.tick.()
    expect(b.mapper.column_knobs[7]).to eq([8, :x, :"lead/release"]) # (its encoder keeps the column's)
    run(s) { b.mapper.focus = :mix }
    s.controls.learn(:x)
    run(s) { b.model.input(:fader8, :value, 0.4) }
    expect(s.controls.learning).not_to be_nil
    s.controls.stop_learning
  end

  describe 'stability' do
    # The places of every setting that was there before are the same after.
    def moved(before, after)
      place = ->(t) { t.flat_map { |sec, ps| ps.each_with_index.flat_map { |p, i| p.each_with_index.filter_map { |n, c| [[sec, i, c], n] if n } } }.to_h }
      a = place.(before)
      b = place.(after)
      names = b.values
      a.select { |at, n| names.include?(n) && b[at] != n }
    end

    names = ExpectedSlots::SYNTHS.keys + ExpectedSlots::KITS.keys
    names.each do |inst|
      it "moves no slot of #{inst} over turns, build knobs, cables, bindings, undo, and a swap away and back" do
        s = session
        lib = MB::Sound::L
        entry = ExpectedSlots::KITS.key?(inst) ? lib.kit.public_send(inst) : lib.inst.public_send(inst)
        play = ->(e) { run(s) { track(:lead, ExpectedSlots::KITS.key?(inst) && e == entry ? grid(kick: 'x...', snare: '..x.').loop : seq(MB::Sound::C3).n4.loop, e) } }
        s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new) # (what `learn` listens to)
        play.(entry)
        run(s) { bg :lead }
        2.times { s.process_buffer }
        before = table(s)
        live = before.values.flatten.compact.uniq.map { |n| s.knob_named(:"lead/#{n}") }.compact
        expect(live).not_to be_empty
        step = lambda do |what, &act|
          act.()
          130.times { s.process_buffer }
          expect(moved(before, table(s))).to eq({}), "#{inst} after #{what}: #{moved(before, table(s)).inspect}"
        end
        build, plain = live.partition { |k| s.arrangement.build_knob?(k.name) }
        build.first(3).each { |k| step.("turn #{k.name}") { run(s) { turn k.name, k.spec.value(0.7) } } }
        step.('three turns') { plain.first(3).each { |k| run(s) { turn k.name, k.spec.value(0.3) } } }
        k = plain.find { |x| x.name.end_with?('decay') } || plain.first
        step.("wire #{k.name}") { run(s) { wire k.name, 2.hz.lfo, 0.05 } }
        step.('undo twice') { run(s) { undo; undo } }
        step.('redo') { run(s) { redo!; redo! } }
        step.("assign #{k.name}") { run(s) { assign k.name, cc: 74 } }
        step.("learn #{k.name}") { run(s) { learn k.name } }
        step.('design') { run(s) { design :lead } }
        other = inst == :acid ? lib.inst.init : lib.inst.acid
        play.(other)
        130.times { s.process_buffer }
        shared = %w[attack decay sustain release]
        env = table(s)[:amp].first
        expect(env[4..].compact.map { |n| n.split(%r{[/_]}).last }).to eq(shared) # (the swap's own envelope, on the same columns)
        away = table(s)
        # (the sound playing keeps its places while another waits for its
        # bar, in a view that is open: a surface, the inspector)
        view = MB::Sound::UI::Inspect::Gatherer.new
        wait = lambda do |what, places, &act|
          graph = s.ui_graph(:lead)
          table(s, view: view)
          act.()
          s.process_buffer
          expect(s.ui_graph(:lead)).to equal(graph), "#{what} didn't wait"
          expect(moved(places, table(s, view: view))).to eq({}), "#{inst} while #{what} waits: #{moved(places, table(s, view: view)).inspect}"
        end
        step.('the swap back') { wait.('the swap back', away) { play.(entry) } }
        wait.('its undo', before) { run(s) { undo } }
        130.times { s.process_buffer }
        expect(moved(away, table(s))).to eq({}), "#{inst} after undo of the swap back: #{moved(away, table(s)).inspect}"
        step.('its redo') { wait.('its redo', away) { run(s) { redo! } } }
      end
    end

    # (review 4: an undo queues the player as a restore, not a start, so the
    # sound playing was laid out as the one coming back, and the places kept
    # for that one were changed for good)
    %w[jungle_keys init].each do |other|
      it "keeps an edited patch's places over a swap to #{other} and its undo, looked at while the undo waits" do
        s = session
        patch = lambda do |*names|
          run(s) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth { |v| names.sum { |l| v.hz.ramp.lp4(knob(:"lead/#{l}", 500.0, range: 100.0..5000.0)) } * v.amp_env } } }
          130.times { s.process_buffer }
          table(s)
        end
        patch.(:a, :b, :c)
        run(s) { bg :lead }
        130.times { s.process_buffer }
        before = patch.(:d, :a, :b, :c)
        run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.public_send(other)) }
        130.times { s.process_buffer }
        away = table(s)
        run(s) { undo }
        s.process_buffer
        # (an envelope's curve shows once it isn't the one its sound has: the
        # sound coming back has another, so it is on a page of detail meanwhile)
        here = table(s)
        expect(moved(away, here)).to eq({})
        expect(away.values.flatten - here.values.flatten).to eq([])
        expect((here.values.flatten - away.values.flatten).grep_v(/curve/)).to eq([])
        130.times { s.process_buffer }
        expect(table(s)).to eq(before)
      end
    end

    it 'keeps to one page over many edits of a patch that each bring one knob and drop another' do
      s = session
      sizes = 30.times.map do |n|
        run(s) { track(:lead) { |c| c.synth { |v| v.hz.saw * knob(:"lead/keep", 0.5) * knob(:"lead/g#{n}", 0.5) * v.amp_env } } }
        t = table(s)[:source]
        expect(t.flatten).to include('keep', "g#{n}")
        [t.length, t.flatten.index('keep')]
      end
      expect(sizes.uniq.length).to eq(1), sizes.uniq.inspect # (one page count, and `keep` never moved)
      expect(sizes.first.first).to eq(1)
    end

    it 'starts no page while an earlier one has the column of a setting that is gone' do
      b = slots::Builder.allocate
      kept = (1..9).to_a
      here = (kept - [3, 9] + [10]).to_h { |n| [n, true] }
      expect(b.send(:keep, kept, [10], here, 0)).to eq([1, 2, 10, 4, 5, 6, 7, 8, 9])
      expect(b.send(:keep, (1..5).to_a, [6], { 1 => true, 6 => true }, 0)).to eq([1, 2, 3, 4, 5, 6]) # (room on this page: holes stay)
      rng = Random.new(4)
      200.times do
        kept = []
        now = []
        40.times do |i|
          now -= now.sample(rng.rand(0..2), random: rng)
          new = Array.new(rng.rand(0..2)) { |j| "#{i}.#{j}" }
          was = now.to_h { |n| [n, kept.index(n)] }
          now += new
          kept = b.send(:keep, kept, new, now.to_h { |n| [n, true] }, 3)
          expect(was.all? { |n, at| kept.index(n) == at }).to be(true)
          expect(now - kept).to eq([])
        end
      end
    end

    it 'gives a setting that comes with an edit of the patch a column after the others, and leaves a gone one\'s empty' do
      s = session
      patch = lambda { |levels|
        run(s) do
          track(:lead) { |c| c.synth { |v| levels.sum { |l| v.hz.saw * knob(:"lead/#{l}", 0.3) } * v.amp_env } }
        end
      }
      own = -> { table(s)[:source].flatten.compact.grep(/\A(a|b|c|d)\z/) }
      col = -> { table(s)[:source].flatten.each_with_index.filter_map { |n, i| [n, i] if n&.match?(/\A(a|b|c|d)\z/) }.to_h }
      patch.(%w[a b c])
      first = col.()
      expect(own.()).to eq(%w[a b c])
      patch.(%w[d a b c])
      after = col.()
      expect(after.slice('a', 'b', 'c')).to eq(first)
      expect(after['d']).to be > first.values.max
    end
  end

  # (the shipped library but the SQ-80 patches: 57 instruments had an amp
  # attack that turns when this was written; most of the others have no amp
  # envelope, a few one written in points or with its attack built in)
  it 'has the amp attack on ENV 5 and every setting that turns on one column, over the library', :slow, render_budget: { seconds: 60, reason: 'builds every instrument once' } do
    list = MB::Sound::Library.index.entries(kind: :instrument).reject { |e| e.head_path.to_s.match?(/sq80/i) }
    at5 = list.count do |e|
      s = session
      begin
        run(s) { track(:lead, e) }
      rescue MB::Sound::Arrangement::PatchCheck::PatchError
        next false
      end
      i = info(s)
      next false if i.error

      t = i.slots
      turns = i.nodes.flat_map(&:entries).reject { |x| x.state == :fixed || x.name.nil? }
      off = turns.map(&:name).uniq - t.index.keys
      expect(off).to eq([]), "#{e.head_path}: on no column: #{off.inspect}"
      twice = t.index.select { |_, at| at.length > 1 && !at.all? { |sec, page, _| %i[amp filter].include?(sec) && page.zero? } }
      expect(twice).to eq({}), e.head_path.to_s
      env = t.section(:amp).first
      attack = i.nodes.any? { |n| n.what == 'amp env' && n.entries.any? { |x| x.state != :fixed && x.label.split.last == 'attack' } }
      expect(env.slots.compact.map(&:label).grep(/filter/)).to eq([]), e.head_path.to_s unless env.nil?
      expect(env.slots[4]&.label).to eq('attack'), "#{e.head_path}: #{env.slots.map { |x| x&.label }.inspect}" if attack
      !env.nil? && !env.slots[4].nil?
    ensure
      s&.close
      @sessions.delete(s)
    end
    expect(at5).to be >= 57
  end

  describe 'the KRONOS' do
    let(:ev) { MB::Sound::MIDI::Event }

    # Sends slider (or knob) +id+ to each of +values+ (0..1), 10 ms apart.
    def slide(s, id, values)
      a = MB::Sound::Controls::Profile.kronos.control(id).address
      t = s.midi_in('KRONOS').input ? 0.001r : 0r
      events = values.each_with_index.flat_map { |v, i| a.messages(v).map { |m| ev.parse(m, time: t + 0.005r + i * 0.01r) } }
      s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      (values.length + 1).times { s.process_buffer }
    end

    def pos(s, name) = s.knob_named(name).then { |k| k.spec.position(k.latest_value).to_f }

    it 'follows the page the BCF2000 shows, and picks a value up again on a page it comes back to' do
      s = session
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.acid); bg :lead }
      2.times { s.process_buffer }
      kronos(s)
      b = surface(s)
      b.tap.(:page2)
      expect(sliders(s).first(2)).to eq(%w[cutoff diode/resonance])
      slide(s, :slider1, (0..20).map { |i| i / 20.0 }) # (past where it is: picked up)
      5.times { s.process_buffer }
      expect(pos(s, :"lead/cutoff")).to be_within(0.02).of(1.0)

      b.tap.(:page3) # (ENV: slider 1 turns nothing there)
      was = pos(s, :"lead/cutoff")
      slide(s, :slider1, [0.9, 0.5, 0.0, 0.1, 0.2])
      expect(pos(s, :"lead/cutoff")).to eq(was)

      b.tap.(:page2)
      slide(s, :slider1, [0.21, 0.25]) # (far from the cutoff: it must pass it first, never jump)
      5.times { s.process_buffer }
      expect(pos(s, :"lead/cutoff")).to eq(was)
    end

    # (looked at while the new sound waited, the sliders kept the old one's
    # page after it launched: its knobs had all come before)
    it 'moves on when a swap launches, though it was looked at while the swap waited' do
      s = session
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.init); bg :lead, on: :now }
      5.times { s.process_buffer }
      kronos(s)
      now = -> { bare(s.controls.send(:columns_now, s.controls.devices['KRONOS']).names) }
      expect(now.()[4]).to eq('attack')
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.jungle_keys) }
      s.process_buffer
      expect(s.queued(:lead).map(&:kind)).to eq([:bg])
      expect(now.()[4]).to eq('attack') # (what plays)
      130.times { s.process_buffer }
      expect(s.queued(:lead)).to eq([])
      expect(now.()[4]).to eq('amp_env/attack')
    end

    it 'keeps the page when the surface leaves DESIGN, and follows a row picked in the inspector' do
      s = session
      run(s) { track(:lead, MB::Sound::L.inst.acid) }
      kronos(s)
      b = surface(s)
      b.tap.(:page2)
      run(s) { b.mapper.focus = :mix }
      expect(sliders(s).first).to eq('cutoff')
      i = info(s)
      glide = i.nodes.index { |n| n.label == 'glide' }
      run(s) { MB::Sound::UI::Inspect.target = { track: :lead, node: glide }.freeze }
      expect(s.controls.columns_of('KRONOS').title).to eq('SOURCE') # (before a slider moves)
      expect(sliders(s).first).to eq('glide')
    end

    # (a bank of envelopes, no AMP page: "filter env is on amp page; this is
    # wrong" took it off AMP, and must not leave four sliders dead)
    it 'has both envelopes on ENV, after a swap of instrument too, while AMP\'s page has the amp\'s alone' do
      s = session
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.jungle_keys); bg :lead, on: :now }
      2.times { s.process_buffer }
      kronos(s)
      expect(sliders(s).first).to eq(now(:jungle_keys, 'env[1]/attack')) # (a modulator's: AMP's own)
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.acid) }
      130.times { s.process_buffer }
      both = %w[attack decay sustain release].then { |st| st.map { |x| "diode/cutoff/acid_env/#{x}" } + st.map { |x| "env/#{x}" } }
      names = -> { bare(s.controls.send(:columns_now, s.controls.devices['KRONOS']).names) }
      expect(names.()).to eq(both)
      expect(s.controls.send(:columns_now, s.controls.devices['KRONOS']).title).to eq('ENV')
      expect(table(s)[:amp][0]).to eq([nil] * 4 + both.last(4))
      expect(table(s)[:filter][0].last(4)).to eq(both.first(4))
      slide(s, :slider1, (0..20).map { |i| i / 20.0 })
      expect(pos(s, :"lead/diode/cutoff/acid_env/attack")).to be_within(0.02).of(1.0)

      # (a surface on AMP shows it with four empty faders: the sliders are those)
      b = surface(s)
      b.tap.(:page3)
      expect(sliders(s)).to eq([nil] * 4 + both.last(4))
      run(s) { b.mapper.focus = :mix }
      expect(sliders(s).first(4)).to eq(both.first(4))
    end

    # "a voice he plays always lands on the sliders"
    it 'brings the page of the drum played on it to the sliders, not under a hand on them' do
      s = session
      run(s) { track(:lead, grid(kick: 'x...', snare: '..x.').loop, MB::Sound::L.kit.tr808); bg :lead }
      2.times { s.process_buffer }
      kronos(s)
      play = lambda { |n|
        s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0x90, n, 100], time: 0.001r), ev.parse([0x80, n, 0], time: 0.01r)))
        2.times { s.process_buffer }
      }
      play.(38)
      expect(s.controls.columns_of('KRONOS').names.first(3)).to eq(%i[lead/snare/tune lead/snare/decay lead/snare/level])
      play.(36)
      expect(sliders(s)[1]).to eq('kick/decay')
      slide(s, :slider2, [0.3, 0.35])
      play.(49)
      expect(sliders(s)[1]).to eq('kick/decay') # (a hand was just on the kick's decay)
      100.times { s.process_buffer }
      play.(49)
      expect(sliders(s)[1]).to eq('cymbal/decay') # (one the pattern doesn't play)
    end

    # (the columns are found on a worker while the render thread plays, and
    # land as a line of the take: its replay has no surface, no inspector,
    # and no worker, and turns the same knobs on the same frames)
    it 'turns on replay of a take what its sliders turned, whatever the surface showed' do
      s = session
      finder = s.controls.instance_variable_get(:@finder)
      allow(finder).to receive(:live?).and_return(true)
      take = MB::Sound::Take.new(session: s)
      before = MB::Sound::Take.active
      MB::Sound::Take.instance_variable_set(:@current, take)
      b = MB::Sound::Take.console_binding
      lines = ['track :lead, seq(C3).n4.loop, L.inst.acid', 'bg :lead, on: :now', "surface 'KRONOS', profile: :kronos, follow: :lead"]
      a, a5 = %i[slider1 slider5].map { |n| MB::Sound::Controls::Profile.kronos.control(n).address }
      at = ->(t, vs, a) { vs.each_with_index.flat_map { |v, i| a.messages(v).map { |m| ev.parse(m, time: Rational(t) + i * 0.02r) } } }
      up = (0..20).map { |i| i / 20.0 }
      s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*at.(0.1, [0.0], a5), *at.(0.5, up, a5), *at.(1.2, up.reverse, a), *at.(2.0, up, a)))
      names = %i[lead/cutoff lead/env/attack lead/glide]
      look = -> (x) { names.map { |n| x.knob_named(n)&.value } }
      live = 160.times.map do |i|
        lines.each { |l| MB::Sound::Session.with_context(session: s) { take.line(l, b) } } if i == 0
        # (the BCF2000 goes to FILTER at 1.1 s, to SOURCE at 1.9 s)
        s.controls.show_page(:lead, [:filter, nil, 0], 'FILTER', [:"lead/cutoff", *[nil] * 7]) if i == 66
        s.controls.show_page(:lead, [:source, nil, 0], 'SOURCE', [:"lead/glide", *[nil] * 7]) if i == 114
        s.process_buffer
        expect(wait_until { s.controls.columns_of('KRONOS') }).to be_truthy if i == 8 # (the first move at 0.1 s asked for them)
        look.(s)
      end
      names.each_index { |i| expect(live.map { |v| v[i] }.uniq.length).to be > 3, names[i].to_s }
      cols = take.lines.map(&:code).grep(/columns/)
      expect(cols.length).to eq(3)
      expect(cols.first).to include('controls.columns("KRONOS", :lead, "ENV", [:"lead/diode/cutoff/acid_env/attack"')

      again = []
      other = nil
      allow(MB::Sound::Session).to receive(:new).and_wrap_original { |m, *x, **k| other = m.call(*x, **k) }
      take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |_| again << look.(other) }
      n = [again.length, live.length].min
      expect(n).to be > 150
      expect(again.first(n)).to eq(live.first(n))
    ensure
      MB::Sound::Take.instance_variable_set(:@current, before)
    end

    # A take from before live knobs M5 has no line saying what the columns
    # were: its sliders turn the track's declared knobs in code order again.
    # And nothing watching a replay (a pane, a surface) changes its columns.
    it 'turns the knobs of then when an older take replays, and keeps a take\'s own columns whatever watches it' do
      s = session
      take = MB::Sound::Take.new(session: s)
      before = MB::Sound::Take.active
      MB::Sound::Take.instance_variable_set(:@current, take)
      b = MB::Sound::Take.console_binding
      lines = ['track :lead, seq(C3).n4.loop, L.inst.acid', 'bg :lead, on: :now', "surface 'KRONOS', profile: :kronos, follow: :lead"]
      a = MB::Sound::Controls::Profile.kronos.control(:slider1).address
      s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new((0..20).flat_map { |i| a.messages(i / 20.0).map { |m| ev.parse(m, time: 0.3r + i * 0.02r) } }))
      60.times do |i|
        lines.each { |l| MB::Sound::Session.with_context(session: s) { take.line(l, b) } } if i == 0
        s.process_buffer
      end
      other = nil
      allow(MB::Sound::Session).to receive(:new).and_wrap_original { |m, *x, **k| other = m.call(*x, **k) }
      play = lambda { |r, watch: false|
        r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) do |_|
          next unless watch

          other.controls.column_lines
          other.controls.show_page(:lead, [:source, nil, 0], 'SOURCE', [:"lead/glide", *[nil] * 7])
        end
        %i[lead/cutoff lead/diode/cutoff/acid_env/attack lead/glide].to_h { |n| [n, other.knob_named(n)&.then { |k| k.spec.position(k.latest_value).to_f.round(2) }] }
      }
      old = play.(take.replay) # (an offline Session: no columns line)
      expect(take.lines.map(&:code).grep(/controls\.columns/)).to eq([])
      expect(old[:"lead/cutoff"]).to eq(1.0) # (acid's first declared knob)
      expect(old[:"lead/diode/cutoff/acid_env/attack"]).not_to eq(1.0)

      now = take.replay
      list = now.instance_variable_get(:@lines)
      l = list.last.dup
      names = [:"lead/diode/cutoff/acid_env/attack", *[nil] * 7]
      l.code = "MB::Sound::Session.current.controls.columns('KRONOS', :lead, 'AMP ENV', #{names.inspect})"
      now.instance_variable_set(:@lines, [*list, l])
      got = nil # (a line written here, so no landing recorded with it)
      expect { got = play.(now, watch: true) }.to output(/columns :KRONOS wasn't in the take/).to_stderr
      expect(got[:"lead/diode/cutoff/acid_env/attack"]).to eq(1.0)
      expect(got.values_at(:"lead/cutoff", :"lead/glide")).not_to include(1.0)
    ensure
      MB::Sound::Take.instance_variable_set(:@current, before)
    end

    # (the columns outlived the take they were found in: the next one had no
    # line of them and replayed as one from before live knobs M5)
    it 'says its columns again in a take begun after they landed' do
      s = session
      finder = s.controls.instance_variable_get(:@finder)
      allow(finder).to receive(:live?).and_return(true)
      before = MB::Sound::Take.active
      b = MB::Sound::Take.console_binding
      lines = ['track :lead, seq(C3).n4.loop, L.inst.acid', 'bg :lead, on: :now', "surface 'KRONOS', profile: :kronos, follow: :lead"]
      takes = 2.times.map do
        run(s) { clear_set }
        5.times { s.process_buffer }
        take = MB::Sound::Take.new(session: s)
        MB::Sound::Take.instance_variable_set(:@current, take)
        lines.each { |l| MB::Sound::Session.with_context(session: s) { take.line(l, b) } }
        s.process_buffer
        s.controls.look_again
        expect(wait_until { s.process_buffer; s.controls.columns_of('KRONOS') }).to be_truthy
        take
      end
      expect(takes.map { |t| t.lines.map(&:code).grep(/controls\.columns/).length }).to eq([1, 1])
    ensure
      MB::Sound::Take.instance_variable_set(:@current, before)
    end

    it 'keeps the page the surface shows when an older one was still being found' do
      s = session
      run(s) { track(:lead, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.acid) }
      kronos(s)
      finder = s.controls.instance_variable_get(:@finder)
      allow(finder).to receive(:pick).and_wrap_original do |m, *a|
        m.call(*a).tap { s.controls.show_page(:lead, [:filter, nil, 0], 'FILTER', [:"lead/cutoff", *[nil] * 7]) } # (the mapper's thread, meanwhile)
      end
      finder.look(s.controls.devices['KRONOS'])
      expect(s.controls.columns_of('KRONOS').title).to eq('FILTER')
    end

    it 'looks for a page on a thread that gives way to the render thread' do
      s = session
      run(s) { track(:lead, MB::Sound::L.inst.acid) }
      kronos(s)
      finder = s.controls.instance_variable_get(:@finder)
      allow(finder).to receive(:live?).and_return(true)
      seen = []
      allow(MB::Sound::Internal).to receive(:yielding_to_render).and_wrap_original { |m, *x, &blk| seen << [x, Thread.current.priority]; m.call(*x, &blk) }
      t = Thread.new { Thread.current.priority = 3; finder.look(s.controls.devices['KRONOS']) } # (as the render thread)
      t.join
      expect(wait_until { s.controls.columns_of('KRONOS') || (s.process_buffer; false) }).to be_truthy
      expect(seen).to eq([[[s], 0]])
    end

    it "starts on a kit's first drum, not on the kit's own settings" do
      s = session
      run(s) { track(:lead, grid(kick: 'x...').loop, MB::Sound::L.kit.tr808) }
      kronos(s)
      expect(sliders(s).first(3)).to eq(%w[kick/tune kick/decay kick/level])
    end

    it 'turns a panel of knobs that is no track, in the order they were made' do
      s = session
      run(s) { knob :"pad/b", 0.5; knob :"pad/a", 0.5 }
      kronos(s, :pad)
      expect(sliders(s).first(3)).to eq([:"pad/b", :"pad/a", nil].map { |n| n&.to_s })
    end
  end
end
