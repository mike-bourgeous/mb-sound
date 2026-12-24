# Live knobs M1b (plan.md section 5, "M1b: compare on every track"): every
# track is a container, so COMPARE, REVERT, and WRITE (`update!`) work on
# kits, genre patches, bound literals, library instruments, graphs, and a
# track's own code through one path (Session#compare_sound and friends), the
# track's knobs counting as its panel; a library track's edits save as
# `L.inst.x.with(...)` and reload bit for bit.
#
# The milestone's two flags are checks here (knobs-overnight.md: "flags are
# checks, not prose"):
# - any track kind needing its own compare code path (the first group);
# - a kit's or genre patch's `with` failing to reload bit for bit (the
#   second group).
RSpec.describe('every track a container (live knobs M1b)', :aggregate_failures) do
  EVERY_RIFF = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop
  EVERY_GRID = MB::Sound.grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', closed_hat: 'x.x.x.x.x.x.x.x.').loop

  # [track, the track line's Ruby (run in MB::Sound), a panel path, a value
  # to turn it to] for every kind of track.
  EVERY_KINDS = [
    [:own, 'track(:own, EVERY_RIFF) { |midi| cut = param(:cutoff, (200.0..4000.0).at(1200.0)); midi.synth { |v| v.hz.saw.lp4(cut).at(-12.db) * v.env(0.01, 0.1, 0.5, 0.2) } }', :"own/cutoff", 600.0],
    [:doc, 'track :doc, EVERY_RIFF, L.inst.init', :"doc/cutoff", 900.0],
    [:kit, 'track :kit, EVERY_GRID, L.kit.tr909', :"kit/kick/decay", 0.4],
    [:genre, 'track :genre, EVERY_RIFF, L.inst.house_bass', :"genre/cutoff", 300.0],
    [:struck, 'track :struck, EVERY_RIFF, L.inst.bar', :"struck/decay", 0.5],
  ].freeze

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(size: 800)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size)
    @sessions << s
    s
  end

  def run(s, code)
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.module_eval(code)
    }
  end

  def left(s) = Numo::DFloat.cast(s.output.captured[0])

  describe 'the first flag: one compare path for every kind of track' do
    EVERY_KINDS.each do |name, line, path, value|
      it "compares, reverts, and writes #{name} (#{line[/L\.\w+\.\w+|lp4|synth/]}) through its container" do
        s = session
        run(s, line)
        s.process_buffer
        c = s.container?(name)
        expect(c).to be_a(MB::Sound::Session::Container)
        k = s.param_knob(path)
        expect(k.cell).not_to be_nil, "#{path} is a cell of #{name}'s container"
        defined = k.cell.defined

        run(s, "turn #{path.inspect}, #{value}")
        s.process_buffer
        expect(k.edited?).to be(true)
        expect(run(s, "compare #{name.inspect}")).to include('1 edit at the definition')
        s.process_buffer
        expect(k.value).to be_within(1e-9).of(defined)
        expect(run(s, "compare #{name.inspect}")).to include('back to your edits')
        s.process_buffer
        expect(k.value).to be_within(1e-9).of(value)

        expect(run(s, "revert #{name.inspect}")).to include('1 back to the definition')
        s.process_buffer
        expect(k.value).to be_within(1e-9).of(defined)

        run(s, "turn #{path.inspect}, #{value}")
        s.process_buffer
        expect(run(s, "update! #{name.inspect}")).to include('1 parameter written')
        expect(k.cell.defined).to be_within(1e-9).of(value)
        expect(k.edited?).to be(false)

        # (the surface's DESIGN keys read the same container: no saved-sound
        # path of their own)
        side = MB::Sound::Surface::SessionSide.new(s)
        run(s, "turn #{path.inspect}, #{defined}")
        s.process_buffer
        expect(side.diff(name)).to eq(k.name => [value, k.latest_value])
        idle = side.idle_actions(name)&.first || []
        expect(idle & %i[revert reset revert_all compare ab save]).to eq([])
      end
    end

    it 'compares a graph track typed at the console, its declared numbers cells' do
      allow(MB::Sound).to receive(:live?).and_return(true)
      s = session
      run(s, 'track :graph, 220.hz.saw.lp4(900).at(-20.db)')
      s.process_buffer
      k = s.param_knob(:"graph/lp4/cutoff")
      expect(k.cell).to have_attributes(kind: :role, written: 900.0)
      run(s, 'turn :"graph/lp4/cutoff", 500.hz')
      s.process_buffer
      expect(run(s, 'compare :graph')).to include('1 edit at the definition')
      s.process_buffer
      expect(k.value).to eq(900.0)
      run(s, 'compare :graph')
      expect(run(s, 'update! :graph')).to include('1 parameter written')
    end

    it 'compares a bound literal (bind on a number nothing declares) as a panel knob' do
      s = session
      run(s, 'track(:lit, EVERY_RIFF) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.05, 0.2, 0.5, 0.3) }.at(0.5) }')
      s.process_buffer
      run(s, 'bind :lit, { at: :amplitude }, on: :now')
      4.times { s.process_buffer }
      k = s.param_knob(:"lit/amplitude")
      expect(k.cell).to have_attributes(kind: :panel, written: 0.5, defined: 0.5)
      run(s, 'turn :"lit/amplitude", 0.25')
      s.process_buffer
      expect(run(s, 'compare :lit')).to include('1 edit at the definition')
      s.process_buffer
      expect(k.value).to eq(0.5)
      run(s, 'compare :lit')
      run(s, 'update! :lit')
      expect(k.cell.defined).to eq(0.25)
    end

    it 'has no compare, diff, or revert of its own for library tracks (TrackSound keeps saving)' do
      expect(MB::Sound::Library::TrackSound).not_to respond_to(:diff)
      expect(MB::Sound::Library::TrackSound).not_to respond_to(:revert)
      src = File.read(File.expand_path('../../../../../lib/mb/sound/surface/session_side.rb', __dir__))
      expect(src).not_to match(/TrackSound\.(diff|revert|values)/)
      expect(src).not_to include('saved_values')
    end
  end

  describe 'the second flag: a library track\'s with reloads bit for bit' do
    # [track, its line, the edits ({ path => value }), the with it
    # prints, its clip] (the init voice designed first: its inner
    # parameters, :"doc/filter/drive", open with design)
    EVERY_WITHS = [
      [:kit, 'track :kit, EVERY_GRID, L.kit.tr909', { 'kick/decay': 0.4, 'snare/tone': 0.7 }, /L\.kit\.tr909\.with\(.*kick: \{ decay: 0\.4 \}/, 'EVERY_GRID'],
      [:genre, 'track :genre, EVERY_RIFF, L.inst.house_bass', { cutoff: 300.0, body: 1.5 }, /L\.inst\.house_bass\.with\(cutoff: 300\.0, body: 1\.5\)/, 'EVERY_RIFF'],
      [:doc, 'track :doc, EVERY_RIFF, L.inst.init; design :doc', { cutoff: 900.0, 'filter/drive': 6.db.to_f }, /L\.inst\.init\.with\(cutoff: 900\.0, filter: \{ drive: 6\.0\.db \}\)/, 'EVERY_RIFF'],
    ].freeze

    # Renders +s+ for +buffers+ buffers and closes it (Sessions share the
    # default transport: one renders, then the next is built), returning
    # its left channel.
    def render(s, buffers)
      buffers.times { s.process_buffer }
      left(s).tap { s.close }
    end

    EVERY_WITHS.each do |name, line, edits, printed, clip|
      it "saves #{name}'s written edits as its entry .with(...) and reloads them bit for bit" do
        a = session
        run(a, line)
        run(a, "bg #{name.inspect}, #{clip}")
        4.times { a.process_buffer }
        edits.each { |p, v| run(a, "turn #{:"#{name}/#{p}".inspect}, #{v}") }
        a.process_buffer
        run(a, "update! #{name.inspect}")
        text = MB::Sound::Session.with_context(session: a) { MB::Sound::GraphIO::SetWriter.new(a.arrangement).to_s }
        a.close
        expect(text).to match(printed)
        # (an inner cell at its definition is in the with, not a knob line)
        expect(text).not_to match(/^knob :"#{name}\/filter\//)

        # Loaded into a fresh Session: the same definition, no edits
        b = session
        MB::Sound::Session.with_context(session: b) { MB::Sound::GraphIO.load(text, session: b) }
        run(b, "bg #{name.inspect}, #{clip}")
        b.process_buffer
        edits.each do |p, v|
          k = b.param_knob(:"#{name}/#{p}")
          expect(k.cell&.defined).to be_within(1e-9).of(v), "#{name}/#{p} defined"
          expect(k.edited?).to be(false)
        end
        lb = render(b, 239)

        # The with typed as its line plays the same samples as the loaded set
        c = session
        typed = text[/^track #{Regexp.escape(name.inspect)}.*$/]
        run(c, typed.sub(/\Atrack #{Regexp.escape(name.inspect)}, \w+/, "track #{name.inspect}, #{clip}"))
        run(c, "bg #{name.inspect}, #{clip}")
        lc = render(c, 240)
        expect(lb.abs.max).to be > 0.01
        expect((lb - lc).abs.max).to eq(0.0)

        # ... and the session it was saved from, once its turns have landed
        # and the notes played while they glided have rung out (compared
        # from 3 s, 2 s after the turns)
        a2 = session
        run(a2, line)
        run(a2, "bg #{name.inspect}, #{clip}")
        a2.process_buffer
        edits.each { |p, v| run(a2, "turn #{:"#{name}/#{p}".inspect}, #{v}") }
        la = render(a2, 239)
        from = 3 * 48000
        expect(la.length).to be >= from + 48000
        expect((la[from...la.length] - lb[from...la.length]).abs.max).to eq(0.0)
      end
    end

    # (bamboo_flute: its panel's vibrato is a depth, and the shake itself is
    # a node of that name with settings of its own)
    it 'names a panel number and a setting inside a node of the same name together, and saves both' do
      flute = MB::Sound::L.inst.bamboo_flute
      typed = [
        flute.with(vibrato: 0.35, 'vibrato/aclip/max': 0.7),
        flute.with(vibrato: { aclip: { max: 0.7 } }).with(vibrato: 0.35),
        flute.with(vibrato: 0.35).with(vibrato: { aclip: { max: 0.7 } }),
      ]
      stub_const('EVERY_FLUTES', typed)
      typed.each_index do |i|
        s = session
        run(s, "track :t, EVERY_RIFF, EVERY_FLUTES[#{i}]; bg :t")
        s.process_buffer
        expect(%w[vibrato vibrato/aclip/max].map { |n| s.knob_named(:"t/#{n}").cell.defined }).to eq([0.35, 0.7])
        expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'flute')).to include('bamboo_flute.with(vibrato: 0.35, "vibrato/aclip/max": 0.7)')
      end

      # (an inner turn dropped the panel's number from the saved line)
      s = session
      run(s, 'track :t, EVERY_RIFF, L.inst.bamboo_flute.with(vibrato: 0.35); bg :t')
      s.process_buffer
      run(s, 'turn :"t/vibrato/aclip/max", 0.8, smooth: 0')
      s.process_buffer
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'flute')
      expect(text).to include('bamboo_flute.with(vibrato: 0.35, "vibrato/aclip/max": 1.0)')
      l = session
      MB::Sound::Session.with_context(session: l) { MB::Sound::GraphIO.load(text, session: l); MB::Sound.bg(:t) }
      l.process_buffer
      expect(l.knob_named(:'t/vibrato').cell.defined).to eq(0.35)
      expect(l.knob_named(:'t/vibrato/aclip/max').latest_value).to eq(0.8)
      expect(l.container?(:t).mismatches).to eq([])
    end

    it 'takes the path the inspector shows as the Hash that names it' do
      expect(MB::Sound::L.inst.init.with('filter/drive': 2).given).to eq(filter: { drive: 2 })
      both = { 'filter/drive': 2, filter: { resonance: 0.3 } }
      [both, both.to_a.reverse.to_h].each { |given| expect(MB::Sound::L.inst.init.with(**given).given).to eq(filter: { drive: 2, resonance: 0.3 }) }
      expect { run(session, "track :t, EVERY_RIFF, L.inst.init.with('filter/drve': 2)") }.to raise_error(ArgumentError, /did you mean filter: \{ drive: \}/)
    end

    it 'refuses a with naming a path the entry does not have, with the paths it has' do
      s = session
      expect { run(s, 'track :t, EVERY_RIFF, L.inst.init.with(filter: { drve: 6.db })') }.to raise_error(ArgumentError, /filter: \{ drve: \}.*did you mean filter: \{ drive: \}/m)
      expect { MB::Sound::L.inst.init.with(cutof: 900.hz) }.to raise_error(ArgumentError, /cutoff/)
      expect { MB::Sound::L.inst.init.with(filter: { drive: 6.db }).call(EVERY_RIFF) }.to raise_error(ArgumentError, /a track holds/)
    end
  end
end
