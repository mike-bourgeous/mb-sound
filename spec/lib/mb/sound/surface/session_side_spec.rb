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
    expect(side.diff(:bass).keys).to eq([:glide])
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
    MB::Sound::Session.with_context(session: s) { side.revert(:bass, :glide) }
    run(s)
    expect(side.diff(:bass)).to eq({})
  end

  it 'refuses to save a track playing its own patch, with the reason' do
    s = session do
      MB::Sound.track(:pad) { |c| c.synth { |v| v.hz.sine * v.amp_env } }
    end
    side = described_class.new(s)
    expect(side.diff(:pad)).to be_nil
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
    own = s.knobs.keys.select { |k| MB::Sound::Session::Name[k].owner == :bass && !described_class::STRIP_LEAVES.include?(MB::Sound::Session::Name[k].leaf) }
    expect(own).not_to be_empty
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
end
