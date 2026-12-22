# Where a setting stands after something changed: a first touch, an edit of
# the patch, a save and a load, a scene that brings or drops a drum, an
# insert (UI::Inspect::Slots; what stands where in the first place:
# slots_spec, pages_spec).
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

  # { knob => [[section, drum or nil, which of the drum's (or section's)
  # pages, column], ...] }: where each setting is, whatever number its page
  # has.
  def places(s, **view)
    info(s, **view).slots.pages.each_with_object({}) do |(sec, pages), out|
      seen = Hash.new(0)
      pages.each do |p|
        n = (seen[p.voice] += 1)
        p.slots.each_with_index { |x, c| (out[bare(x.name)] ||= []) << [sec, p.voice, n, c + 1] if x }
      end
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

  it "names two filters' cutoffs apart on one page" do
    s = session
    typed(s) { track(:lead, seq(MB::Sound::C3).n4.loop) { |c| c.synth { |v| v.hz.saw.lp4(800).lp4(knob(:"lead/cut", 500.0, range: 100.0..5000.0)) * v.amp_env } } }
    labels = info(s).slots.section(:filter)[0].slots.compact.map(&:label)
    expect(labels.uniq).to eq(labels)
    expect(labels).to include('cutoff', 'lp4 cutoff')
  end
end
