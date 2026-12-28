require_relative '../../../../support/surface_first_touch'

# The DESIGN mapping on a real (non-realtime) Session: a track playing a
# library instrument, its params by inspector section, live moves that
# become one journaled line, differences from the saved sound, revert, and
# saving a new preset or a refusal (surface-2; Library::TrackSound).
RSpec.describe(MB::Sound::Surface::SessionSide) do
  let(:lib) { MB::Sound::Library }
  let(:user) { File.dirname(tmp_path('user/x')) }

  around do |ex|
    old = ENV.to_h.slice('MB_SOUND_USER_PRESETS', 'MB_SOUND_PRESETS')
    ENV.delete('MB_SOUND_PRESETS')
    ENV['MB_SOUND_USER_PRESETS'] = user
    lib.reload!
    ex.run
  ensure
    ENV.delete('MB_SOUND_PRESETS')
    old.each { |k, v| ENV[k] = v }
    lib.reload!
  end

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(&block)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
    @sessions << s
    MB::Sound::Session.with_context(session: s) do
      block.call
      4.times { s.process_buffer }
    end
    s
  end

  def run(s, n = 2) = MB::Sound::Session.with_context(session: s) { n.times { s.process_buffer } }

  it 'maps a library instrument track: live moves, one journaled line, differences, revert, and a saved new preset' do
    s = session do
      MB::Sound.track(:bass, MB::Sound::L.inst.clean_reese)
      MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::F1.n4).loop)
    end
    side = described_class.new(s)
    sections = side.sections(:bass)
    expect(sections.keys - MB::Sound::UI::Inspect::SECTIONS).to eq([])
    expect(sections).not_to be_empty
    b = sections.values.flatten.find { |x| x.label == 'glide' }
    expect(b.knob).to eq(:"bass/glide")
    expect(b.param).to eq(:glide)

    now = [100.0]
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
    out = []
    mapper = MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: -> { now[0] }, out: ->(t) { out << t })
    page = mapper.focus.pages.index { |p| p.section == sections.keys.find { |k| sections[k].include?(b) } }
    mapper.page = page
    col = mapper.columns.find { |_, f, _| f == 'glide' }.first

    now[0] = 101.0
    model.input(:"fader#{col}", :value, 0.75)
    run(s)
    expect(side.position(:"bass/glide")).to be_within(1e-3).of(0.75)
    lines = s.journal.entries.length
    now[0] = 102.0
    MB::Sound::Session.with_context(session: s) { mapper.tick(102.0) }
    run(s)
    expect(s.journal.entries.length).to eq(lines + 2) # (one turn line: queued, then landed)
    expect(s.journal.entries.last.to_s).to start_with('turn :"bass/glide"')
    expect(side.diff(:bass).keys).to eq([:"bass/glide"])
    expect(model.led_state(:"upper#{col}")).to eq(:on)

    path = MB::Sound::Session.with_context(session: s) { side.save(:bass) }
    # (save as new: always a new name, never the shipped preset's own name
    # on the user shelf, which would change what L.inst.clean_reese plays)
    expect(File.basename(path)).to eq('clean_reese_v2.mbg.rb')
    expect(path).to start_with(user)
    run(s)
    MB::Sound::Session.with_context(session: s) { model.input(:"fader#{col}", :value, 0.6) }
    run(s)
    path2 = MB::Sound::Session.with_context(session: s) { side.save(:bass) }
    expect(File.basename(path2)).to eq('clean_reese_v3.mbg.rb')
    run(s)
    expect(side.diff(:bass)).to eq({})

    MB::Sound::Session.with_context(session: s) { model.input(:"fader#{col}", :value, 0.1) }
    run(s)
    MB::Sound::Session.with_context(session: s) { side.run('revert :"bass/glide"') }
    run(s)
    expect(side.diff(:bass)).to eq({})
  end

  it 'refuses to save a track playing its own patch, with the reason' do
    s = session do
      MB::Sound.track(:pad) { |c| c.synth { |v| v.hz.sine * v.amp_env } }
    end
    side = described_class.new(s)
    expect(side.diff(:pad)).to eq({}) # (a container: nothing on its panel; live knobs M1b)
    expect { MB::Sound::Session.with_context(session: s) { side.save(:pad) } }
      .to raise_error(ArgumentError, /plays its own patch, not a library instrument/)
    expect { side.step(:pad, 1) }.to raise_error(ArgumentError, /no library instrument to step from/)
  end

  it "names a track's macros from its knobs, never its strip's, and keeps its sections until its graph changes" do
    s = session do
      MB::Sound.track(:bass, MB::Sound::L.inst.clean_reese)
      MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::F1.n4).loop)
      MB::Sound.level(:bass, -6.db)
    end
    side = described_class.new(s)
    own = s.listed_knobs.keys.select { |k| MB::Sound::Session::Name[k].owner == :bass && !described_class::STRIP_LEAVES.include?(MB::Sound::Session::Name[k].leaf) }
    expect(own).not_to be_empty
    # (not its inner numbers, cells, every track's since live knobs M3b:
    # macro N stays the panel's Nth knob)
    expect(s.knobs.keys.grep(%r{\Abass/\w+(\[\d+\])?/})).not_to be_empty
    expect((0...own.length).map { |i| side.macro_knob(:bass, i) }).to eq(own)
    expect(side.macro_knob(:bass, own.length)).to be_nil
    expect(side.macro_knob(:nothing, 0)).to be_nil

    first = side.sections(:bass)
    expect(side.sections(:bass)).to be(first)
    # (another graph playing on the track: gathered again)
    graphs = s.ui_graphs
    allow(s).to receive(:ui_graphs).and_return(graphs.merge(bass: Object.new))
    expect(side.sections(:bass)).not_to be(first)
  end

  # (surface-friction-3: the maintainer's PLAY key said "pause" twice on a
  # paused transport, and its light never blinked: the state read the old
  # freeze, Session#paused?, never the transport's pause)
  it 'reads a paused transport as paused, so PLAY sends unpause and blinks' do
    s = session do
      MB::Sound.track(:bass, MB::Sound::L.inst.clean_reese)
      MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::F1.n4).loop)
    end
    side = described_class.new(s)
    expect(side.transport_state).to eq(:playing)
    MB::Sound::Session.with_context(session: s) { MB::Sound.pause }
    run(s)
    expect(s.transport_paused?).to eq(true)
    expect(side.transport_state).to eq(:paused)

    lines = []
    side.define_singleton_method(:run) { |code| lines << code }
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { 100.0 })
    mapper = MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: -> { 100.0 })
    mapper.focus = :perform
    expect(model.led_state(:user3)).to eq(:slow)
    model.input(:user3, :press)
    model.input(:user3, :release)
    expect(lines).to eq(['unpause'])
    MB::Sound::Session.with_context(session: s) { MB::Sound.unpause }
    run(s)
    expect(side.transport_state).to eq(:playing)
  end

  # (surface-friction-3, the maintainer's take: `design :kick`, then
  # `untrack :kick`, `track :bass, L.inst.acid`, `bg :bass, ...`: "The
  # inspector had already switched to the bass track but the surface was
  # still blank until I typed design :bass")
  context 'following what is designed and played' do
    around do |ex|
      old = MB::Sound::UI::Inspect.target
      ex.run
    ensure
      MB::Sound::UI::Inspect.target = old
    end

    def follow_mapper(s, now, track: nil)
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      side = described_class.new(s)
      mapper = MB::Sound::Session.with_context(session: s) do
        MB::Sound::Surface::Mapper.new(model, side, track: track, worker: false, clock: -> { now[0] })
      end
      [model, mapper]
    end

    def poll(s, model, mapper, now)
      MB::Sound::Session.with_context(session: s) do
        now[0] += MB::Sound::Surface::Mapper::DIFF_POLL + 0.01
        model.tick(now[0])
        mapper.tick(now[0])
      end
    end

    it "shows the inspector's track after the designed one is untracked, and a track on connecting before any design" do
      MB::Sound::UI::Inspect.target = nil # (nothing designed yet)
      s = session do
        MB::Sound.track(:kick, MB::Sound::L.kit.fit909_kick)
        MB::Sound.bg(:kick, MB::Sound.grid(kick: 'x...x...').loop, on: :now)
      end
      now = [100.0]
      model, mapper = follow_mapper(s, now)
      expect(mapper.track).to eq(:kick) # (connected before any `design`: the track the inspector shows)
      expect(mapper.columns.first[1]).not_to be_nil

      MB::Sound::UI::Inspect.target = { track: :kick, node: nil }.freeze # (`design :kick`)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.untrack(:kick)
        MB::Sound.track(:bass, MB::Sound::L.inst.acid)
        MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::D1.n8).loop, on: :now)
      end
      run(s, 80) # (untrack stops on the next beat)
      expect(MB::Sound::UI::Inspect.target[:track]).to eq(:kick) # (the target still names the gone track)
      expect(MB::Sound::UI::Inspect.shown_track(s)).to eq(:bass) # (what the inspector shows)
      poll(s, model, mapper, now)
      expect(mapper.track).to eq(:bass)
      expect(mapper.title).to start_with('DESIGN  SOURCE')
      expect(mapper.title).to include('(bass)')
      expect(mapper.columns.first[1]).not_to be_nil
    end

    it 'lets go of a track given to show once it is gone, and shows no track when none is left' do
      MB::Sound::UI::Inspect.target = nil
      s = session do
        MB::Sound.track(:kick, MB::Sound::L.kit.fit909_kick)
        MB::Sound.track(:bass, MB::Sound::L.inst.acid)
      end
      now = [100.0]
      model, mapper = follow_mapper(s, now, track: :kick) # (`surface.focus :design, track: :kick`)
      expect(mapper.fixed_track).to eq(:kick)
      # (a name no track ever had stays: a free page's mapping may name
      # knobs under it)
      other_model, other = follow_mapper(s, now, track: :t1)
      poll(s, other_model, other, now)
      expect(other.fixed_track).to eq(:t1)
      MB::Sound::Session.with_context(session: s) { MB::Sound.untrack(:kick) }
      run(s, 80)
      poll(s, model, mapper, now)
      expect(mapper.fixed_track).to be_nil
      expect(mapper.track).to eq(:bass)
      expect(mapper.message).to eq("kick is gone: DESIGN follows the inspector's track")

      MB::Sound::Session.with_context(session: s) { MB::Sound.untrack(:bass) }
      run(s, 80)
      poll(s, model, mapper, now)
      expect(mapper.track).to be_nil
      expect(mapper.title).to include('(no track: design :name')
    end

    # (one mechanism: whatever was made, designed, launched, or untracked,
    # DESIGN shows the track the inspector's gatherer shows)
    it "shows the inspector's track through a walk of tracks made, designed, played, and untracked" do
      MB::Sound::UI::Inspect.target = nil
      s = session {}
      now = [100.0]
      model, mapper = follow_mapper(s, now)
      kit = MB::Sound::L.kit.fit909_kick
      steps = [
        -> { MB::Sound.track(:kick, kit) }, -> { MB::Sound.track(:bass, MB::Sound::L.inst.acid) },
        -> { MB::Sound::UI::Inspect.target = { track: :bass, node: nil }.freeze }, -> { MB::Sound.bg(:kick, MB::Sound.grid(kick: 'x...').loop, on: :now) },
        -> { MB::Sound.untrack(:bass) }, -> { MB::Sound.track(:pad, MB::Sound::L.inst.clean_reese) },
        -> { MB::Sound::UI::Inspect.target = { track: :pad, node: nil }.freeze }, -> { MB::Sound.untrack(:pad) },
        -> { MB::Sound.untrack(:kick) }, -> { MB::Sound.track(:bass, MB::Sound::L.inst.acid) },
      ]
      seen = steps.map do |st|
        MB::Sound::Session.with_context(session: s) { st.call }
        run(s, 40)
        poll(s, model, mapper, now)
        shown = MB::Sound::UI::Inspect::Gatherer.new.call(s).track
        expect(mapper.track).to eq(shown)
        shown
      end
      expect(seen).to eq(%i[kick kick bass bass kick kick pad kick] + [nil, :bass])
    end
  end

  it 'reads and sets the listening level as a position' do
    old = MB::Sound::Session.monitor_gain
    side = described_class.new(session {})
    side.level_position = 1.0
    expect(MB::Sound::Session.monitor_gain).to eq(1.0)
    side.level_position = 0.5
    expect(20 * Math.log10(MB::Sound::Session.monitor_gain)).to be_within(1e-9).of(-24.0)
    expect(side.level_position).to be_within(1e-9).of(0.5)
    side.level_position = 0
    expect(side.level_position).to eq(0.0)
  ensure
    MB::Sound::Session.monitor_gain = old
  end

  it 'reads and sets the preview gain as a position' do
    side = described_class.new(session {})
    expect(side.preview_gain_position).to be_within(1e-9).of(0.75) # (0 dB)
    side.preview_gain_position = 0.5
    expect(MB::Sound::Session.preview_gain.to_db).to be_within(1e-9).of(-10)
    side.preview_gain_position = 0
    expect(MB::Sound::Session.preview_gain).to eq(0)
    side.preview_gain_position = (0.75 * 16383).round / 16383.0 # (the encoder's step nearest 0 dB)
    expect(MB::Sound::Session.preview_gain_text).to eq(nil)
    side.preview_gain_position = 1
    expect(MB::Sound::Session.preview_gain.to_db).to be_within(1e-9).of(10)
  ensure
    MB::Sound::Session.preview_gain = 1
  end

  # (a console where nothing has played: a Session renders nothing, so
  # its knobs' changes wait for its next frame; Knob#value is the last
  # rendered value, and a control reading it was pulled back by the
  # mapper's poll ~1.5 s after its move, measured on a pty console)
  it 'keeps a move in a Session that renders nothing yet: read back, journaled, undone, the values landing once it plays' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
    @sessions << s
    side = described_class.new(s)
    now = [100.0]
    model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
    focuses = MB::Sound::Surface::Mappings.parse(<<~RUBY) + MB::Sound::Surface::Mappings.parse(MB::Sound::Surface::Mappings::TRACKS)
      focus :design do
        page :p do
          fader 1, :x
          encoder 2, :y
        end
        key :lower2, :next
      end
    RUBY
    mapper = nil
    tick = ->(t) { now[0] = t; MB::Sound::Session.with_context(session: s) { model.tick(t); mapper.tick(t) } }
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:bass, MB::Sound::L.inst.clean_reese)
      MB::Sound.knob(:x, 0.2, range: 0.0..1.0)
      MB::Sound.knob(:y, 0.5, range: 0.0..1.0)
      mapper = MB::Sound::Surface::Mapper.new(model, side, focuses: focuses, track: :bass, worker: false, clock: -> { now[0] })
    end
    expect(model.value(:fader1)).to eq(0.2)

    tick.(101.0) # (past the motor guard of the page's own fader move)
    model.input(:fader1, :value, 0.8)
    model.input(:encoder2, :value, 0.3)
    tick.(101.7) # (the gestures end: their lines)
    tick.(104.0) # (past SETTLE: the polls read the knobs again)
    expect(s.knob_named(:x).value).to eq(0.2) # (nothing rendered)
    expect(side.position(:x)).to be_within(1e-3).of(0.8)
    expect(model.value(:fader1)).to be_within(1e-3).of(0.8) # (before: pulled back to 0.2)
    expect(model.value(:encoder2)).to be_within(1e-3).of(0.3)
    expect(s.journal.entries.map(&:to_s).grep(/\Aturn :[xy] landed/).length).to eq(2) # (one line a gesture)

    MB::Sound::Session.with_context(session: s) { MB::Sound.undo }
    tick.(104.5)
    expect(model.value(:encoder2)).to eq(0.5)

    first = MB::Sound::Session.with_context(session: s) { side.entry(:bass).name }
    model.input(:lower2, :press) # (DESIGN: the next preset of the shelf)
    model.input(:lower2, :release)
    expect(MB::Sound::Session.with_context(session: s) { side.entry(:bass).name }).not_to eq(first)

    mapper.focus = :perform # (fader 1 the track's level, lower 1 its mute)
    model.input(:lower1, :press)
    model.input(:lower1, :release)
    expect(s.muted?(:bass)).to eq(true)
    tick.(106.0)
    model.input(:fader1, :value, 0.25)
    tick.(106.7)
    tick.(109.0)
    expect(model.value(:fader1)).to be_within(1e-3).of(0.25)

    run(s) # (it plays: what was set lands)
    expect(s.knob_named(:x).value).to be_within(1e-3).of(0.8)
    expect(s.knob_named(:y).value).to eq(0.5)
    expect(side.position(s.fader(:bass).name)).to be_within(1e-3).of(0.25)
    expect(s.muted?(:bass)).to eq(true)
  end

  # (the first minute with a surface: `track :bass, L.inst.clean_reese`,
  # then DESIGN before anything plays; before, its pages were empty: the
  # inspector gathered from playing graphs only)
  context 'with a track that is not playing' do
    def idle_session
      MB::Sound.rewind
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
      @sessions << s
      s
    end

    def labels(side, track) = side.sections(track).transform_values { |v| v.map(&:label) }

    it 'shows a library instrument nothing played as it will play: its pages, moves, diff, revert, a step, and key 44 playing it' do
      s = idle_session
      side = described_class.new(s)
      MB::Sound::Session.with_context(session: s) { MB::Sound.track(:bass, MB::Sound::L.inst.clean_reese) }
      idle = labels(side, :bass)
      expect(idle.values.flatten).to include('sweep', 'glide')
      expect(idle[:filter]).to include('cutoff') # (the sound's own, on FILTER though its lowpass is after the amp)
      info = MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :bass })
      expect([info.track, info.idle, info.error]).to eq([:bass, true, nil])

      now = [100.0]
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      mapper = nil
      tick = ->(t) { now[0] = t; MB::Sound::Session.with_context(session: s) { model.tick(t); mapper.tick(t) } }
      MB::Sound::Session.with_context(session: s) do
        mapper = MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: -> { now[0] })
        mapper.page = mapper.focus.pages.index { |p| p.section == :filter }
      end
      expect(mapper.title).to include('(bass, not playing)')
      col = mapper.columns.find { |_, f, _| f == 'cutoff' }.first

      tick.(101.0)
      model.input(:"fader#{col}", :value, 0.9)
      tick.(101.7)
      tick.(104.0)
      expect(model.value(:"fader#{col}")).to be_within(1e-3).of(0.9)
      moved = s.knob_named(:"bass/cutoff").latest_value
      expect(side.diff(:bass).keys).to eq([:"bass/cutoff"])
      expect(model.led_state(:"upper#{col}")).to eq(:on)
      MB::Sound::Session.with_context(session: s) { side.run('revert :bass') }
      expect(side.diff(:bass)).to eq({})
      MB::Sound::Session.with_context(session: s) { MB::Sound.undo } # (the revert undone: the move again)
      expect(s.knob_named(:"bass/cutoff").latest_value).to eq(moved)

      model.input(:lower4, :press) # (key 44: a track not playing plays, as `design` plays it)
      model.input(:lower4, :release)
      expect(mapper.message).to match(/\Abass plays .* on MAIN \(it was not playing/)
      run(s)
      expect(s.knob_named(:"bass/cutoff").value).to eq(moved) # (what was set is what plays)
      expect(labels(side, :bass)).to eq(idle) # (the same pages from the playing graph)
      expect(MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :bass }).idle).to eq(false)

      MB::Sound::Session.with_context(session: s) { MB::Sound.stop(:bass, fade: 0) }
      run(s, 4)
      expect(s.ui_graphs).not_to have_key(:bass)
      expect(labels(side, :bass)).to eq(idle) # (played and stopped: still what it plays)

      first = MB::Sound::Session.with_context(session: s) { side.entry(:bass).name }
      MB::Sound::Session.with_context(session: s) { side.step(:bass, 1) }
      expect(MB::Sound::Session.with_context(session: s) { side.entry(:bass).name }).not_to eq(first)
      expect(labels(side, :bass)).not_to be_empty # (the next preset's pages, built for looking)
    end

    it 'shows a graph track that is not playing' do
      s = idle_session
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.knob(:pad_amp, 0.5, range: 0.0..1.0)
        MB::Sound.track(:pad, 220.hz.sine * MB::Sound.knob(:pad_amp))
      end
      info = MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :pad })
      expect([info.track, info.idle]).to eq([:pad, true])
      expect(info.nodes.map(&:label)).to include(a_string_matching(/sine|tone/i))
    end
  end

  # (the maintainer's note on his first minutes with the surface: DESIGN
  # offered one control where the inspector offered every param)
  context 'with every editable param' do
    def bare_session
      MB::Sound.rewind
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
      @sessions << s
      s
    end

    def labels(side, track) = side.sections(track).transform_values { |v| v.map { |b| b.bound? ? "#{b.label}#{'~' if b.rebuild}" : "#{b.label}#{b.bind ? '*' : '#'}" } }

    # (surface-entries-1: the pages are the inspector's entries, every
    # setting the code wrote or left at its default, by relevance (1 first)
    # then the inspector's order; ~ marks a knob each turn of which
    # rebuilds the track)
    it 'puts every param the inspector offers on the pages, unbound ones placed at their value, and binds one on its first touch' do
      s = bare_session
      side = described_class.new(s)
      MB::Sound::Session.with_context(session: s) { MB::Sound.track(:pad, MB::Sound::L.inst.clean_reese) }
      expect(labels(side, :pad)).to eq(
        # (surface-friction-2: a :rebuild literal without its knob yet binds
        # on its first touch, *; phases last on their page; live knobs M5:
        # what turns on its pages' columns, then the fixed)
        # (legato-1: what each part does where notes meet, on the page after)
        source: ['mix*', 'detune*', 'glide', 'spread*', 'saw phase*', *(['saw'] + (2..6).map { |i| "saw#{i}" }).map { |w| "#{w} retrigger" }, 'glide retrigger', 'legato', 'count#', 'layout#', 'normalize#', 'detune_mode#', 'unison phase#'],
        amp: %w[attack decay sustain release retrigger legato gm#], # (cells, live without a bind: every track's inner numbers are, live knobs M3b)
        # (live-params-2: filter types and in-place switches are plumbing,
        # no longer entries)
        filter: %w[cutoff quality sweep], # (the sound's own cutoff, after the amp)
        fx: %w[cutoff quality amount] # (its highpass; knobs: live knobs M5)
      )
      spread = side.sections(:pad)[:source][3]
      expect(spread.bind).to eq('bind :pad, unison: :spread')
      expect(side.binding_position(spread)).to be_within(1e-6).of(spread.default.position(0.5).to_f) # (its entry's Param)
      expect(side.sections(:pad)[:source].find { |b| b.label == 'count' }.fixed).to start_with('count of unison is a count')

      now = [100.0]
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      said = []
      mapper = nil
      tick = ->(t) { now[0] = t; MB::Sound::Session.with_context(session: s) { model.tick(t); mapper.tick(t) } }
      MB::Sound::Session.with_context(session: s) do
        mapper = MB::Sound::Surface::Mapper.new(model, side, track: :pad, worker: false, clock: -> { now[0] }, out: ->(t) { said << t })
      end
      # (only params that turn: fixed ones leave the controls and are
      # listed on one line; surface-friction-2, the maintainer: "If I can't
      # change something it shouldn't be on the surface")
      expect(mapper.columns.first(7).map { _2 }).to eq(['mix*', 'detune*', 'glide', 'spread*', 'saw phase*', nil, nil])
      expect(MB::Sound::Surface::PanelMap.text(mapper)).to include('* no knob yet: the first touch binds it',
                                                                   "fixed: count, layout, normalize, detune_mode, uni pha\n")
      expect(model.value(:fader4)).to be_within(1e-6).of(side.binding_position(spread))

      tick.(101.0)
      model.input(:fader6, :value, 0.9) # (an empty column: nothing to say, nothing bound)
      expect(mapper.message).to be_nil
      expect(said).to eq([])
      MB::Sound::Session.with_context(session: s) { model.input(:fader4, :value, 0.8) }
      expect(said.first).to eq('surface: binding spread: bind :pad, unison: :spread')
      expect(said.last).to start_with('surface: spread is knob :"pad/spread" (')
      expect(mapper.columns[3][1]).to eq('spread')
      tick.(101.7)
      tick.(104.0)
      expect(model.value(:fader4)).to be_within(1e-3).of(0.8)
      expect(s.knob_named(:"pad/spread").latest_value).to be_within(1e-6).of(spread.default.value(0.8).to_f)
      expect(s.touched_knobs).to include(:"pad/spread") # (the entries' touched flag)
      # (one turn, the gesture's line: the bind lands by itself, and a sound
      # that is built again for each turn is built once)
      expect(s.journal.entries.map(&:to_s).grep(/turn :"pad\/spread" landed/).length).to eq(1)

      MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:pad, MB::Sound.seq(MB::Sound::F1.n4).loop) }
      run(s, 4) # (it plays: the bound patch, reading the knob)
      expect(labels(side, :pad)[:source]).to include('spread')
      expect(s.knob_named(:"pad/spread").value).to be_within(1e-6).of(s.knob_named(:"pad/spread").latest_value)
    end

    it 'binds a param of a playing track on its first touch: the track rebuilds at its launch point, the surface follows' do
      s = bare_session
      side = described_class.new(s)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:pad, MB::Sound::L.inst.clean_reese)
        MB::Sound.bg(:pad, MB::Sound.seq(MB::Sound::F1.n4).loop)
      end
      run(s, 4)
      now = [100.0]
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      said = []
      mapper = nil
      MB::Sound::Session.with_context(session: s) do
        mapper = MB::Sound::Surface::Mapper.new(model, side, track: :pad, worker: false, clock: -> { now[0] }, out: ->(t) { said << t })
        now[0] = 101.0
        model.tick(101.0)
        model.input(:fader2, :value, 0.25) # (detune)
      end
      expect(said.last).to match(/\Asurface: detune is knob :"pad\/detune" \(\d+ ms; .*\)\z/)
      expect(mapper.designing?(:pad)).to eq(true) # (DESIGN on the track: its rebuilds land on the next beat)
      run(s, 40) # (past the beat)
      expect(side.sections_changed?(:pad)).to eq(true)
      expect(labels(side, :pad)[:source]).to include('detune')
    end

    it 'binds a literal of a track that is not playing from the console, as the inspector and the surface do' do
      s = bare_session
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:pad, MB::Sound::L.inst.clean_reese)
        expect(MB::Sound.bind(:pad, unison: :spread)).to eq("bind :pad: spread is knob :\"pad/spread\" (pad isn't playing: its next launch plays it)")
        expect(s.arrangement.tracks[:pad].patch.literal_bindings.map(&:last)).to eq([:"pad/spread"])
        expect(s.players).to be_empty
        MB::Sound.undo
        expect(s.arrangement.tracks[:pad].patch.respond_to?(:literal_bindings) && s.arrangement.tracks[:pad].patch.literal_bindings.to_a).to be_falsey.or eq([])
      end
    end
  end

  # (surface-design-params-1: a track's effect insert, `fx :pad, ...`, on the
  # FX page after the instrument's own effects)
  context 'with a track effect insert' do
    def insert_session(fx = [MB::Sound::L.fx.dub_echo, ->(g) { g.lp1(3000) }, ->(g) { g.lp1(5000) }])
      MB::Sound.rewind
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
      @sessions << s
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:pad) { |c| c.synth { |v| v.hz.saw.lp1(1200) * v.amp_env }.delay(0.1, feedback: 0.3) }
        MB::Sound.fx(:pad, fx)
      end
      s
    end

    def labels(side, track) = side.sections(track).transform_values { |v| v.map { |b| b.bound? ? "#{b.label}#{'~' if b.rebuild}" : "#{b.label}#{b.bind ? '*' : '#'}" } }

    def fx_mapper(s, side, said, now)
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      mapper = MB::Sound::Session.with_context(session: s) do
        MB::Sound::Surface::Mapper.new(model, side, track: :pad, worker: false, clock: -> { now[0] }, out: ->(t) { said << t })
      end
      MB::Sound::Session.with_context(session: s) { mapper.page = mapper.focus.pages.index { |pg| pg.section == :fx } }
      [model, mapper]
    end

    it "shows the insert after the patch's effects, apart by effect number, its blocks' literals bindable, a library effect's read-only and its knob turning" do
      s = insert_session
      side = described_class.new(s)
      got = labels(side, :pad)
      # (surface-entries-1: the entries, defaults included, by relevance;
      # ~ a knob each turn of which rebuilds the track)
      # (max_delay: a default bound while building, binding on its first
      # touch until its knob exists; surface-friction-2.  The echo's own
      # settings are knobs, smooth, no main one, on a page behind; live
      # knobs M5)
      expect(got[:fx]).to eq(%w[delay feedback wet dry max_delay* smooth ring_out#])
      # (space: the effect's knob read only through its delay's feedback
      # arithmetic, a loose knob, after its effect's params)
      # (the blocks' literals bind on a touch, fx-recipes-1; the library
      # effect's own settings are read-only; TRACK FX by effect)
      # (live-params-2: a filter call's type and in-place switch are
      # plumbing, no longer entries)
      expect(got[:track_fx]).to eq(['tone', 'space', '2 cutoff*', '3 cutoff*', 'frequency#', '1 quality#', 'phase#', '2 quality#', '3 quality#'])
      expect(side.sections(:pad)[:track_fx][5].fixed).to eq(MB::Sound::UI::Inspect::Gatherer::INSERT_UNBOUND)

      now = [100.0]
      said = []
      model, mapper = fx_mapper(s, side, said, now)
      # (the insert on a page of its own after the patch's effects, so it
      # moves none of their columns: live knobs M5)
      expect(mapper.columns.map { _2 }).to eq(['delay', 'feedback', 'wet', 'dry', 'max_delay*', nil, nil, nil])
      # (after every page of the patch's own, whose numbers are the
      # inspector's: with an insert or without, FX 2 is its second)
      MB::Sound::Session.with_context(session: s) { %i[press release].each { |a| model.input(:page4, a) } }
      expect(mapper.title).to eq('DESIGN  FX 2/2 (pad, not playing)')
      MB::Sound::Session.with_context(session: s) { %i[press release].each { |a| model.input(:page4, a) } }
      expect(mapper.title).to eq('DESIGN  FX TRACK FX (pad, not playing)')
      expect(mapper.columns.map { _2 }).to eq(['tone', 'space', '2 cutoff*', '3 cutoff*', nil, nil, nil, nil])
      now[0] = 101.0
      model.tick(101.0)
      expect(s.arrangement.tracks[:pad].fx.length).to eq(3)

      # (the effect's declared knobs turn)
      tone = s.knob_named(:"pad/fx/tone")
      space = s.knob_named(:"pad/fx/space")
      MB::Sound::Session.with_context(session: s) do
        model.input(:fader1, :value, 0.25)
        model.input(:fader2, :value, 0.75)
      end
      MB::Sound::Session.with_context(session: s) { 3.times { |i| now[0] = 101.5 + i; model.tick(now[0]); mapper.tick(now[0]) } }
      expect(tone.latest_value).to be_within(0.01).of(tone.spec.value(0.25).to_f) # (the landed turn is rounded for its line)
      expect(space.latest_value).to be_within(0.01).of(space.spec.value(0.75).to_f)
    end

    # (reverb-mix-1: a classic hall plays wet:/dry: levels, so its mix knob
    # starts at the mix that plays them, about 0.09, and the TRACK FX page's
    # control sits there, not at the family's 0.5)
    it "puts a hall insert's mix control at the mix its wet and dry levels give" do
      s = insert_session([MB::Sound::L.fx.reverb.hall])
      side = described_class.new(s)
      now = [100.0]
      said = []
      model, mapper = fx_mapper(s, side, said, now)
      mix = s.knob_named(:"pad/fx/mix")
      m0 = MB::Sound::GraphNode::BlendMethods.mix_of(1.0, 1.0, :linear)[0]
      expect(mix.latest_value).to be_within(1e-9).of(m0)
      # (on TRACK FX, after the patch's own two FX pages)
      MB::Sound::Session.with_context(session: s) { (%i[press release] * 2).each { |a| model.input(:page4, a) } }
      col = mapper.columns.index { _3.to_s.start_with?("mix") }
      expect(col).not_to be_nil
      MB::Sound::Session.with_context(session: s) { 2.times { |i| now[0] = 101.0 + i; model.tick(now[0]); mapper.tick(now[0]) } }
      encoder = MB::Sound::Surface::Mapper::ENCODER_IDS[mapper.columns[col][0]]
      expect(model.value(encoder)).to be_within(0.02).of(mix.spec.position(m0).to_f)
    end

    # (a guard over the shipped effects: an insert never moves the patch's
    # own params, and every knob it reads turns on the FX page)
    it 'shows every shipped effect as an insert: the patch pages unchanged, every knob the insert reads on TRACK FX' do
      plain = nil
      problems = MB::Sound::Library.index.entries(kind: :effect).filter_map do |e|
        s = insert_session(e)
        side = described_class.new(s)
        secs = side.sections(:pad)
        plain ||= secs.except(:track_fx).transform_values { |v| v.map(&:label) }
        info = MB::Sound::UI::Inspect::Gatherer.new.call(s, { track: :pad })
        missing = info.knobs - secs.fetch(:track_fx, []).filter_map(&:knob)
        moved = secs.except(:track_fx).transform_values { |v| v.map(&:label) } != plain
        "#{e.head_path}: #{"knobs not on TRACK FX #{missing.inspect} " unless missing.empty?}#{'moved patch params' if moved}" if moved || !missing.empty?
      ensure
        s&.close
        @sessions.delete(s)
      end
      expect(problems).to eq([])
    end

    # (the example with a stubbed insert bind line is gone with
    # surface-entries-1: fx-recipes-1 hands out real lines, tested below,
    # and the write path (UI::Inspect.write) runs a bind line with `on:
    # :now` before its turn, which a stubbed `knob` line can't take)

    # (fx-recipes-1: the gatherer's own line, no stub; the block is
    # rewritten to read the knob, the track idle)
    it "binds an effect block's literal on its first touch with the gatherer's line" do
      s = insert_session([->(g) { g.lp1(3000) }, ->(g) { g.lp1(5000) }])
      side = described_class.new(s)
      expect(labels(side, :pad)[:track_fx]).to eq(['1 cutoff*', '2 cutoff*', '1 quality#', '2 quality#'])
      now = [100.0]
      said = []
      model, mapper = fx_mapper(s, side, said, now)
      MB::Sound::Session.with_context(session: s) do
        (%i[press release] * 2).each { |a| model.input(:page4, a) } # (TRACK FX, after the patch's two FX pages)
        now[0] = 101.0
        model.tick(101.0)
        model.input(:fader1, :value, 0.8)
      end
      expect(said.first).to eq('surface: binding 1 cutoff: bind :pad, lp1: :cutoff, nth: 1')
      expect(mapper.columns.first(2).map { _2 }).to eq(['1 cutoff', '2 cutoff*'])
      k = s.knob_named(:"pad/fx/cutoff")
      expect(k.latest_value).to be_within(0.01).of(k.spec.value(0.8).to_f) # (to the knob's step)
      expect(MB::Sound::Session.with_context(session: s) { MB::Sound.fx(:pad) }.inspect).to eq('[->(g) { g.lp1(knob(:"pad/fx/cutoff")) }, ->(g) { g.lp1(5000) }]')
    end
  end

  # (surface-hands-on-2, the maintainer's notes on a kit kick: "The fader #2
  # moved under my hand ..." and "Fader 3 just moved under my hand as well".
  # Replayed from his take before the fix: 10 host values reached faders
  # within 1.5 s of his hand on them, the first 0.45 s into a pause, sending
  # fader 2 from the top back to where his hand had been when a bind's
  # rebuild landed.)
  #
  # Kit voices became knobs since (kit-tune-1), and live-params-1 makes
  # every literal a knob: first touches that bind will be gone.  The rule
  # is tested through paths that stay: the Model's sweep in mapper_spec.rb
  # (HELD_PATHS: page, regather, read-back, revert, preset, compare, follow,
  # resync, focus, WATCH), and here on real Sessions the second example
  # (knob turns on other faders, a page change and back, console turns)
  # stays meaningful after live-params-1; the first (binds and their
  # rebuilds) holds while unbound literals exist.
  context 'with a hand on a fader' do
    # Runs +s+ with a mapper on +track+ from 100 s to +until_t+: +moves+
    # ([[time, fader, position]]) as hands, +acts+ ({ time => Proc }) at
    # their times; renders in step.  Returns [sends to a fader within HELD
    # of its own hand, what the mapper said].
    def hand_run(s, track, moves, acts = {}, until_t: 108.0, page: 0)
      now = [100.0]
      sent = []
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, quiet: 0.45, guard: 0.25, clock: -> { now[0] },
                                            sink: ->(c, w, v) { sent << [now[0], c.id, v] if w == :value && c.fader? })
      side = described_class.new(s)
      said = []
      mapper = MB::Sound::Session.with_context(session: s) do
        MB::Sound::Surface::Mapper.new(model, side, track: track, worker: false, clock: -> { now[0] }, out: ->(t) { said << t })
      end
      MB::Sound::Session.with_context(session: s) { mapper.page = page }
      yield mapper if block_given?
      sent.clear
      hand = {}
      moves = moves.sort_by(&:first)
      acts = acts.sort_by(&:first)
      rendered = 0.0
      under = []
      MB::Sound::Session.with_context(session: s) do
        while now[0] < until_t
          now[0] = (now[0] + 0.002).round(6)
          while (m = moves.first) && m[0] <= now[0]
            moves.shift
            model.input(:"fader#{m[1]}", :value, m[2])
            hand[m[1]] = now[0]
          end
          acts.shift[1].call(mapper) while (a = acts.first) && a[0] <= now[0]
          n0 = sent.length
          model.tick(now[0])
          mapper.tick(now[0])
          sent[n0..].each { |t, id, _| (h = hand[id.to_s.delete_prefix('fader').to_i]) && t - h < MB::Sound::Surface::Model::HELD && under << [t, id, t - h] }
          while rendered < now[0] - 100.0
            s.process_buffer
            rendered += 800 / 48000.0
          end
        end
      end
      [under, said]
    end

    # (a hand on +fader+ for 6 s, moving every 40 ms with a 0.5 s pause each second)
    def held_moves(fader)
      (0...600).filter_map { |i| [100.5 + i * 0.01, fader, 0.3 + 0.4 * (i / 600.0)] if i % 4 == 0 && (i % 100) < 50 }
    end

    def playing_session(track, entry, clip)
      MB::Sound.rewind
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
      @sessions << s
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(track, entry)
        MB::Sound.bg(track, clip)
      end
      run(s, 4)
      s
    end

    it 'never moves a fader the hand is on while first touches bind params one after another and their rebuilds land' do
      s = playing_session(:pad, MB::Sound::L.inst.clean_reese, MB::Sound.seq(MB::Sound::F1.n4).loop)
      # (SOURCE, by the entries' relevance: mix* detune* glide spread* saw
      # phase* (phases last, fixed ones off the controls); the hand on glide;
      # first touches binding detune, mix, spread, and saw phase, the
      # track rebuilding at each: 0.3 s each, one a second.  Mix and saw
      # phase showed as knobs (~) before surface-friction-2 and printed "No
      # knob" at every gesture, which this example's /Error/ check missed)
      moves = held_moves(3)
      [2, 1, 4, 5].each_with_index { |n, j| (0..7).each { |k| moves << [101.0 + j + k * 0.04, n, 0.3 + 0.02 * k] } }
      under, said = hand_run(s, :pad, moves) { |m| expect(m.columns.first(6).map { _2 }).to eq(['mix*', 'detune*', 'glide', 'spread*', 'saw phase*', nil]) }
      expect(said.grep(/is knob :"pad\//).length).to eq(4) # (every first touch bound its param)
      expect(said.grep(/Error|No knob|plain values/)).to eq([])
      expect(under).to eq([])
    end

    it "never moves a fader the hand is on while a kit voice's knobs turn on others, the page changes and back, and the console turns knobs" do
      s = playing_session(:kick, MB::Sound::L.kit.fit909_kick, MB::Sound.grid(kick: '6...5...6...7.2.').loop)
      # (SOURCE, the kick's page: tune, decay, level, punch, drop, drive; the
      # hand on its level)
      moves = held_moves(3)
      [2, 4, 5, 6].each_with_index { |n, j| (0..7).each { |k| moves << [101.0 + j + k * 0.04, n, 0.3 + 0.02 * k] } }
      acts = {
        102.6 => ->(m) { m.page = 1 }, # (FILTER, then SOURCE again: a refresh of every fader)
        102.9 => ->(m) { m.page = 0 },
        104.2 => ->(_) { MB::Sound.turn(:"kick/kick/level", 0.5) }, # (the console turns the held fader's knob)
        105.3 => ->(_) { MB::Sound.turn(:"kick/kick/decay", 0.8) },
      }
      under, said = hand_run(s, :kick, moves, acts) { |m| expect(m.columns.first(7).map { _2 }).to eq(%w[tune decay level punch drop drive attack]) }
      expect(said.grep(/Error/)).to eq([])
      expect(under).to eq([])
    end
  end

  # (surface-friction-3, the maintainer at COMPARE on a track he had tuned
  # a lot: "what do you mean there is nothing to compare?"; and REVERT on a
  # kit kick saying "kit tune is not a saved param of kick's preset" nine
  # times.  Saved values exist only for a graph document preset; whether
  # other tracks keep a baseline is his decision.  Until then the keys that
  # have nothing to act on are dim on the pane with one line saying why,
  # their lights off, and a press says that line once.)
  context 'keys with nothing to act on' do
    def keys_mapper(s, track, said)
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { 100.0 })
      side = described_class.new(s)
      mapper = MB::Sound::Session.with_context(session: s) do
        MB::Sound::Surface::Mapper.new(model, side, track: track, worker: false, clock: -> { 100.0 }, out: ->(t) { said << t })
      end
      [model, side, mapper]
    end

    def press(s, model, id)
      MB::Sound::Session.with_context(session: s) do
        model.input(id, :press)
        model.input(id, :release)
      end
    end

    # (live knobs M1b: COMPARE, REVERT, and WRITE act on every track; a
    # press with nothing to act on says so once, as a refusal)
    it "dims what can't act on a track playing its own patch, says why once, and lights COMPARE while a track has edits" do
      s = session do
        MB::Sound.track(:bass) { |c| c.synth { |v| MB::Sound::L.inst.house_bass(v) } }
        MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::D1.n8).loop, on: :now)
        MB::Sound.track(:kick, MB::Sound::L.kit.fit909_kick)
        MB::Sound.track(:pad, MB::Sound::L.inst.clean_reese)
        MB::Sound.bg(:pad, MB::Sound.seq(MB::Sound::F1.n4).loop, on: :now)
      end
      run(s, 4)
      said = []

      model, _side, mapper = keys_mapper(s, :bass, said)
      note = 'PREV NEXT AUDITION: nothing to act on (bass plays its own patch, not a library preset)'
      expect(mapper.keys_note).to eq(note)
      expect(%i[upper1 upper7 lower3 lower6 lower7].map { |id| mapper.idle_key?(id) }.uniq).to eq([false]) # (REVERT, COMPARE, A/B, SAVE act)
      expect(%i[lower1 lower2].map { |id| mapper.idle_key?(id) }.uniq).to eq([true])
      expect(mapper.idle_key?(:lower8)).to eq(false) # (DIM always acts)
      rows = MB::Sound::Surface::PanelMap.rows(mapper)
      expect(rows.map { |r| r.map(&:first).join }).to include(note)
      lower = rows.find { |r| r.first.first.start_with?('lower row') }
      expect(lower[3][0].strip).to eq('COMPARE')
      expect(lower[3][1]).not_to eq(:dim)
      3.times { press(s, model, :lower3) }
      expect(said.length).to eq(1)
      expect(said.first).to include('compare :bass: nothing to compare')
      expect(%i[lower3 lower5 lower6].map { |id| model.led_state(id) }).to eq(%i[off off off])

      # (a kit: every key acts; its knobs are its panel)
      _, _, kit = keys_mapper(s, :kick, [])
      expect(kit.keys_note).to be_nil
      expect(kit.idle_key?(:lower2)).to eq(false)

      # (a graph document preset: every key acts; COMPARE, REV ALL, and A/B
      # light while it differs from its saved sound, as the REVERT keys do)
      pmodel, _, pad = keys_mapper(s, :pad, [])
      expect(pad.keys_note).to be_nil
      expect(pad.idle_key?(:lower3)).to eq(false)
      expect(pmodel.led_state(:lower3)).to eq(:off)
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"pad/glide", 0.3) }
      run(s)
      pad.send(:poll_diff)
      expect(%i[lower3 lower5 lower6].map { |id| pmodel.led_state(id) }).to eq(%i[on on on])
      MB::Sound::Session.with_context(session: s) { described_class.new(s).run('revert :pad') }
      run(s)
      pad.send(:poll_diff)
      expect(%i[lower3 lower5 lower6].map { |id| pmodel.led_state(id) }).to eq(%i[off off off])
    end
  end

  # (surface-friction-2, the maintainer's take at the unit: a house bass's
  # SOURCE page showed its two oscillator phases as knobs that did not
  # exist, "No knob :"bass/phase"" at every gesture ("it is not working");
  # a kit's FILTER page was seven params that can't turn ("If I can't
  # change something it shouldn't be on the surface"); the kit's own tune
  # printed "takes plain values" at every gesture)
  context 'with params that cannot turn yet' do
    def design_mapper(s, track, said, now)
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      side = described_class.new(s)
      mapper = MB::Sound::Session.with_context(session: s) do
        MB::Sound::Surface::Mapper.new(model, side, track: track, worker: false, clock: -> { now[0] }, out: ->(t) { said << t })
      end
      [model, side, mapper]
    end

    # One fader gesture: moves to each of +values+ 50 ms apart, then ticks
    # past the gesture's end, rendering in step.
    def gesture(s, model, mapper, now, fader, values)
      MB::Sound::Session.with_context(session: s) do
        values.each do |v|
          model.input(:"fader#{fader}", :value, v)
          now[0] += 0.05
          model.tick(now[0])
          mapper.tick(now[0])
          s.process_buffer
        end
        [1.0, 2.0].each do |dt|
          now[0] += dt
          model.tick(now[0])
          mapper.tick(now[0])
        end
      end
    end

    # (a house bass's, until live knobs M5 made the phase notes start at a
    # knob: a tone that never restarts has a starting phase only its build
    # reads)
    it "binds two free oscillators' phases on their first touches, keeps both on the page, and turns them by rebuilding" do
      s = session do
        MB::Sound.track(:bass) { |c| c.synth { |v| (v.hz.sine.free + v.hz.saw.free) * v.amp_env } }
        MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::D1.n8).loop, on: :now)
      end
      run(s, 4)
      expect(s.player_current?(:bass)).to eq(true)
      now = [100.0]
      said = []
      model, _side, mapper = design_mapper(s, :bass, said, now)
      # (the saw's row first since every track's inner numbers are cells:
      # the sine's level on the sum is a cell, its row after; live knobs M3b)
      expect(mapper.columns.first(3).map { _2 }).to eq(['saw phase*', 'sine phase*', nil])

      gesture(s, model, mapper, now, 1, [0.3])
      expect(said.grep(/is knob :"bass\/phase"/).length).to eq(1)
      run(s, 40) # (the rebuild lands)
      mapper.send(:refresh)
      # (the sine's phase stays: its would-be knob's name was the bound one's)
      expect(mapper.columns.first(3).map { _2 }).to eq(['saw phase~', 'sine phase*', nil])
      gesture(s, model, mapper, now, 2, [0.6])
      expect(said.grep(/is knob :"bass\/sine_phase"/).length).to eq(1)
      run(s, 40)
      mapper.send(:refresh)
      expect(mapper.columns.first(2).map { _2 }).to eq(['saw phase~', 'sine phase~'])

      # (a bound phase is read while the track builds: a gesture is one
      # plain turn at its end, a rebuild, never a ramp it can't take)
      k = s.knob_named(:"bass/phase")
      gesture(s, model, mapper, now, 1, [0.4, 0.5, 0.7])
      run(s, 40)
      expect(k.value).to be_within(1e-3).of(k.spec.value(0.7).to_f)
      expect(s.knob_gestures).to be_empty # (no live gesture, whose line would be a ramp)
      expect(said.grep(/Error|No knob|plain values/)).to eq([])
    end

    # (surface-friction-3, the maintainer at the unit: "these track rebuild
    # knobs are engaging the fader motors when they land".  Measured before
    # the fix with this example's moves: when the sine phase's rebuild
    # landed, the re-gathered page sent fader 2 0.3996, the saw phase's
    # turn line value, where the hand had left it at 0.39962: a motor move
    # under one step; and encoder 1 its value again)
    it "moves no motor when a rebuild knob's turn lands at the launch point" do
      s = session do
        MB::Sound.track(:bass) { |c| c.synth { |v| (v.hz.sine.free + v.hz.saw.free) * v.amp_env } }
        MB::Sound.bg(:bass, MB::Sound.seq(MB::Sound::D1.n8).loop, on: :now)
      end
      run(s, 4)
      now = [100.0]
      sent = []
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, quiet: 0.45, guard: 0.25, clock: -> { now[0] },
                                            sink: ->(c, w, v) { sent << [c.id, v] if w == :value })
      mapper = MB::Sound::Session.with_context(session: s) do
        MB::Sound::Surface::Mapper.new(model, described_class.new(s), track: :bass, worker: false, clock: -> { now[0] })
      end
      rendered = [0.0]
      step = lambda do |dt|
        MB::Sound::Session.with_context(session: s) do
          stop = now[0] + dt
          while now[0] < stop
            now[0] = (now[0] + 0.002).round(6)
            model.tick(now[0])
            mapper.tick(now[0])
            (s.process_buffer; rendered[0] += 800 / 48_000.0) while rendered[0] < now[0] - 100.0
          end
        end
      end
      gesture = lambda do |fader, raws|
        raws.each do |raw|
          MB::Sound::Session.with_context(session: s) { model.input(:"fader#{fader}", :value, raw / 16_383.0) }
          step.(0.05)
        end
        step.(4.0) # (the gesture's line, then its launch point)
      end
      gesture.(1, [4915]) # (first touches: both phases bound, rebuilt)
      gesture.(2, [9830])
      gesture.(2, [6547]) # (the sine phase, second since live knobs M3b, left at 0.39962 by the hand; its knob 0.3996)
      expect(s.knob_named(:"bass/sine_phase").value).to eq(0.3996)
      sent.clear
      gesture.(1, [6554, 7537, 8547]) # (the saw phase: its rebuild lands within the 4 s)
      expect(s.knob_named(:"bass/phase").value).to eq(0.5217)
      expect(sent.select { |id, _| id.to_s.start_with?('fader') }).to eq([])
      expect(sent.map(&:first).uniq).to eq([:encoder1]) # (only the ring following the hand's fader)
    end

    it "keeps a kit's fixed params off the controls, skips its pages with nothing that turns, lists them, and turns the kit's tune", every_track: false do
      s = session do
        MB::Sound.track(:drums, MB::Sound::L.kit.fit909_kick.tune(-4))
        MB::Sound.bg(:drums, MB::Sound.grid(kick: 'x...x...').loop, on: :now)
      end
      run(s, 4)
      expect(s.player_current?(:drums)).to eq(true)
      now = [100.0]
      said = []
      model, _side, mapper = design_mapper(s, :drums, said, now)
      expect(mapper.columns.first(7).map { _2 }).to eq(%w[tune decay level punch drop drive attack])
      expect(mapper.left_off).to eq('fixed: name; nothing turns on FILTER (14 fixed)')
      expect(MB::Sound::Surface::PanelMap.text(mapper)).to include("\nfixed: name; nothing turns on FILTER (14 fixed)\n")

      # (page key 2, FILTER: skipped, the frame stays on SOURCE)
      model.input(:page2, :press)
      model.input(:page2, :release)
      expect(mapper.page.section).to eq(:source)
      expect(mapper.message).to eq('FILTER: nothing on it turns (14 fixed)')
      expect(said).to eq([]) # (the pane's message line, not the console)
      # (a page chosen otherwise lands on the first page that has something)
      MB::Sound::Session.with_context(session: s) { mapper.page = 1 }
      expect(mapper.page.section).to eq(:source)
      MB::Sound::Session.with_context(session: s) { mapper.page = 2 } # (AMP: the kit's own settings)
      expect(mapper.columns.first(2).map { _2 }).to eq(['kit tune~', nil])

      # (the kit's tune is read while the kit builds: one plain turn at the
      # gesture's end, a rebuild; it printed "takes plain values" before)
      k = s.knob_named(:"drums/tune")
      gesture(s, model, mapper, now, 1, [0.4, 0.45, 0.55])
      run(s, 130) # (past the launch point)
      expect(k.value).to be_within(1e-6).of(k.spec.clamp(k.spec.value(0.55)).to_f)
      expect(said.grep(/Error|No knob|plain values/)).to eq([])
    end
  end

  # (surface-hands-on-2: after every first touch on a kit kick the surface
  # printed "NoMethodError: undefined method 'choices?' for an instance of
  # MB::Sound::Param::Ranged": an unbound param's ring kind read its
  # would-be knob's Param::Ranged as a Param.  The instrument sweep before
  # ran without rings.  Every shipped kit and instrument, each DESIGN page:
  # gathered, refreshed with rings, the first unbound param bound by a first
  # touch, refreshed again; no error, and the bound knob maps the control's
  # position to the value the unbound display did.)
  context 'every shipped kit and instrument' do
    include SurfaceFirstTouch

    it 'binds a first touch on every DESIGN page of every shipped kit, with no error and the same mapping' do
      kits = MB::Sound::Library.index.entries(kind: :kit)
      expect(kits.length).to be >= 7
      expect(kits.to_h { |e| [e.head_path, first_touches(e)] }.reject { |_, v| v.empty? }).to eq({})
    end

    it 'binds a first touch on every DESIGN page of the first shipped instruments, with no error and the same mapping' do
      # (the first 8 here; the rest in first_touch_sweep_slow_spec.rb)
      insts = MB::Sound::Library.index.entries(kind: :instrument).first(8)
      expect(insts.to_h { |e| [e.head_path, first_touches(e)] }.reject { |_, v| v.empty? }).to eq({})
    end
  end

  # (surface-kit-find-1, the maintainer: "In addition to zoom levels, we
  # might need some kind of search or filter given the number of params on
  # a drum kit": a tr808 track has 355 settings over 16 voices)
  context 'finding settings' do
    def kit_session
      MB::Sound.rewind
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800))
      @sessions << s
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:drums, MB::Sound::L.kit.tr808)
        MB::Sound.bg(:drums, MB::Sound.seq(*(35..81).to_a).n16.loop) # (every GM drum note: every voice builds)
      end
      run(s, 20)
      s
    end

    def mapper_on(s, track)
      now = [100.0]
      model = MB::Sound::Surface::Model.new(MB::Sound::BControl::Profile.new.controls, shift: :user4, clock: -> { now[0] })
      side = described_class.new(s)
      m = MB::Sound::Session.with_context(session: s) { MB::Sound::Surface::Mapper.new(model, side, track: track, worker: false, clock: -> { now[0] }) }
      tick = ->(t) { now[0] = t; MB::Sound::Session.with_context(session: s) { model.tick(t); m.tick(t) } }
      [model, side, m, tick]
    end

    # (a live note as the Session's MIDI inputs read it: the chart)
    def play_note(s, note, frame)
      s.midi_chart.event(MB::Sound::MIDI::Event.parse_all([0x99, note, 100]).first, frame)
    end

    after { MB::Sound::UI::Inspect.filter = nil }

    it 'narrows the pages to the shared filter, a Symbol or a Regexp, on a kit and an instrument, and says so in the map' do
      s = kit_session
      _model, side, m, tick = mapper_on(s, :drums)
      expect(side.voices(:drums).length).to eq(16)
      MB::Sound::UI::Inspect.filter = :tune
      tick.(101.0) # (the poll sees the filter changed: the pages again)
      expect(m.columns.first(7).map { _2.to_s.delete_suffix('*') }.uniq).to eq(['tune'])
      text = MB::Sound::Surface::PanelMap.text(m, width: 118)
      expect(text.lines.first).to end_with("only :tune\n")
      enc = text.lines.find { |l| l.start_with?('encoders') }
      labels = m.columns.first(7).each_index.map { |i| enc[10 + i * 9, 9].strip }
      expect(labels.uniq.length).to eq(7) # (alike labels on one page made different: their voices first, else their columns)
      expect(labels).to include('sna tune')

      s2 = MB::Sound::Session.new(realtime: false)
      @sessions << s2
      MB::Sound::Session.with_context(session: s2) { MB::Sound.track(:pad, MB::Sound::L.inst.clean_reese) }
      _m2, _s2, m2, tick2 = mapper_on(s2, :pad)
      MB::Sound::UI::Inspect.filter = /cut/
      tick2.(101.0)
      MB::Sound::Session.with_context(session: s2) { m2.page = m2.focus.pages.index { |pg| pg.section == :fx } }
      expect(m2.columns.filter_map { _2 }).to eq(['cutoff']) # (the highpass's; the sound's own is on FILTER)
      MB::Sound::UI::Inspect.filter = nil
      tick2.(102.0)
      expect(m2.columns.filter_map { _2 }).to eq(%w[cutoff quality amount]) # (the whole FX page again)
    end

    it 'shows one setting across the voices, a column a voice in the kits\' one order, eight a page' do
      s = kit_session
      _model, _side, m, tick = mapper_on(s, :drums)
      MB::Sound::Session.with_context(session: s) { m.across = :decay }
      tick.(101.0)
      expect(m.title).to eq('DESIGN  ACROSS 1/2 (drums)  across :decay')
      expect(m.columns.map { _2 }).to eq(['kick', 'snare', 'clap', 'rimshot', 'closed hat', 'open hat', 'cymbal', 'cowbell'])
      expect(m.column_knobs.first(2).map { _2 }).to eq([:"drums/kick/decay", :"drums/snare/decay"])
      MB::Sound::Session.with_context(session: s) { %i[press release].each { |a| m.model.input(:page1, a) } } # (the lit page key: the next eight)
      expect(m.columns.map { _2 }).to eq(['low tom', 'mid tom', 'high tom', 'low conga', 'mid conga', 'high conga', 'claves', 'maracas'])
      expect { m.across = 'decay' }.to raise_error(ArgumentError, /a setting's name as a Symbol \(:decay\)/)
      MB::Sound::Session.with_context(session: s) { m.across = nil }
      expect(m.title).not_to include('ACROSS')
    end

    it "follows the drum a live note plays, not under a hand, not within the settle time, and not when turned off" do
      s = kit_session
      model, _side, m, tick = mapper_on(s, :drums)
      tick.(101.0)
      play_note(s, 38, 1000) # (a snare)
      tick.(101.01)
      expect(m.voice).to eq(:snare)
      expect(m.title).to eq('DESIGN  SOURCE SNARE 2/16 (drums)')
      expect(m.columns.first(3).map { _2 }).to eq(%w[tune decay level])

      play_note(s, 36, 2000) # (a kick at once: inside FOLLOW_SETTLE)
      tick.(101.2)
      expect(m.voice).to eq(:snare)

      tick.(101.6) # (past the motor guard of the page's own move)
      model.input(:fader2, :value, 0.4) # (a hand on a fader)
      play_note(s, 39, 3000) # (a clap)
      tick.(102.0)
      expect(m.voice).to eq(:snare) # (never while a hand holds one)
      tick.(104.0)
      play_note(s, 39, 4000)
      tick.(104.01)
      expect(m.voice).to eq(:clap) # (after the hand let go)

      m.follow_notes = false
      play_note(s, 36, 5000)
      tick.(106.0)
      expect(m.voice).to eq(:clap)
    end
  end
end
