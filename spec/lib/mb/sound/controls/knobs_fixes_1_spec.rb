# Knobs fix round 1, the devices half (his Linux test of M2/M3,
# 2026-12-19, and what M2's UX test left): the status lists every device
# with its kind and says "none connected" only for a surface asked for;
# `surface 'KRONOS', ...` shows that device alone; `learn ..., input:`
# says what learn does.  Offline Sessions, no MIDI ports.
RSpec.describe('knobs fix round 1: devices', :aggregate_failures) do
  let(:kronos) { MB::Sound::Controls::Profile.kronos }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound).to receive(:attach_live_midi).and_raise(RuntimeError, 'no port here') # (no MIDI ports here)
  end

  after do
    MB::Sound::SurfaceMethods.reset
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  # (M2 UX friction 5 and his "Why does it say 'none connected'?")
  it 'lists every device with its kind, and no "none connected" when no surface was asked for' do
    s = session
    expect(run(s, 'surface.status')).to eq('surface: none connected (surface "BCF2000" connects one; help :surface)') # (nothing here at all)
    run(s, "surface 'KRONOS', profile: :kronos")
    s.controls.device('nano', profile: MB::Sound::Controls::Profile.parse("control :fader1, role: :panel, kind: :slider, cc: 2\n"))
    st = run(s, 'surface.status')
    expect(st).to start_with("controllers:\n  KRONOS: keyboard, #{kronos.panel.length} panel, #{kronos.play.length} play controls; panel follows :notes (no track armed on it)")
    expect(st).to include("\n  nano: controller, 1 panel, 0 play controls; panel follows :notes")
    expect(st).not_to include('none connected', 'surface:')
  end

  # (M2 UX: `surface 'KRONOS', follow: ...` printed the BCF2000's whole status)
  it "shows only that device's lines from surface 'KRONOS', ..., still answering as the console" do
    s = session
    run(s, 'track :lead, seq(C3).n4.loop')
    v = run(s, "surface 'KRONOS', profile: :kronos, follow: :lead")
    expect(v.inspect).to start_with("KRONOS: keyboard, #{kronos.panel.length} panel, #{kronos.play.length} play controls; panel follows :lead")
    expect(v.inspect).not_to include('controllers:')
    expect(v.inspect.lines.last).to match(/\A  knobs and sliders 1-8: lead /) # (what they hold: live knobs M5)
    expect(v.inspect.lines.length).to eq(2 + kronos.notes.length)
    expect(v.status).to eq(v.inspect)
    expect(v).to respond_to(:reload, :off, :model)
  end

  # (his take: `learn :'lead/filter/resonance', input: 'KRONOS'` raised
  # "unknown keyword: :input")
  it 'says what learn does when given input:, and binds nothing' do
    s = session
    run(s, 'knob :x, 0.5')
    expect { run(s, "learn :x, input: 'KRONOS'") }
      .to raise_error(ArgumentError, "learn takes the next panel control moved on any device, so it has no input: (learn :x, then move one on KRONOS); " \
                                     "to bind on KRONOS alone by its address: assign :x, cc: 71, input: \"KRONOS\" (surface \"KRONOS\" lists its controls)")
    expect { run(s, 'learn :x, channel: 2') }.to raise_error(ArgumentError, /unknown keyword: :channel \(learn takes bits: 7 or 14\)/)
    expect(s.controls.learning).to be_nil
  end
end
