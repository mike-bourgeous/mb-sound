require 'mb/sound/help'

# `untrack` clears the track's knobs (his answer before live knobs M4,
# 2026-12-19, from his Linux test note 3: a new track of the same name
# took the old one's knobs): the Session knobs named under it (its cells
# and panel knobs, not the strip's level and pan), its container, and the
# set bindings (learn, assign) moving them.  Undo of the untrack puts them
# all back with their values, one step as before.
RSpec.describe('MB::Sound::Arrangement#untrack and knobs', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    allow(MB::Sound).to receive(:live?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    allow($stdout).to receive(:puts)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    @sessions << s
    s
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }
  def render(s, seconds) = (seconds * 48000 / 800).ceil.times { s.process_buffer(800) }
  def value(s, path) = s.knob_named(path)&.value
  def lead_knobs(s) = s.knobs.keys.select { |k| k.to_s.start_with?('lead/') }.sort

  def lead_code = 'track :lead, seq(A2, C3).n8.loop do |v| v.hz.saw.lp4(900).named(:filter) * v.env(0.01, 0.2, 0.5, 0.1) * 0.3 end'

  def designed_lead(s)
    run(s, lead_code)
    run(s, 'design :lead')
    render(s, 0.2)
    run(s, 'turn :"lead/filter/cutoff", 1500')
    run(s, 'level :lead, -6.db')
    run(s, 'assign :"lead/filter/cutoff", cc: 74')
    render(s, 0.2)
    expect(value(s, :"lead/filter/cutoff")).to eq(1500)
  end

  it 'drops the track\'s knobs, container, and bindings; undo puts them back with their values' do
    s = session
    designed_lead(s)
    before = lead_knobs(s)
    expect(before).to include(:"lead/filter/cutoff", :"lead/env/attack", :"lead/level")
    container = s.container?(:lead)

    steps = s.undo_steps.length
    run(s, 'untrack :lead')
    render(s, 1)
    expect(s.undo_steps.length).to eq(steps + 1)
    expect(s.undo_steps.last.label).to eq('untrack :lead')
    # (the strip's level stays with the name, like its mute and routes)
    expect(lead_knobs(s)).to eq([:"lead/level"])
    expect(s.container?(:lead)).to be_nil
    expect(s.designed_track?(:lead)).to eq(false)
    expect(s.controls.bindings).to eq([])
    expect(s.names.to_h.keys.grep(/\Alead\//)).to eq([:"lead/level"])

    run(s, 'undo on: :now')
    render(s, 0.2)
    expect(lead_knobs(s)).to eq(before)
    expect(value(s, :"lead/filter/cutoff")).to eq(1500)
    expect(s.container?(:lead)).to equal(container)
    expect(s.designed_track?(:lead)).to eq(true)
    expect(s.controls.bindings.map(&:to_ruby)).to eq(['assign :"lead/filter/cutoff", cc: 74'])

    run(s, 'redo! on: :now')
    render(s, 0.2)
    expect(lead_knobs(s)).to eq([:"lead/level"])
    expect(s.controls.bindings).to eq([])
  end

  it 'gives a new track of the same name its own values, not the old knobs\' (note 3)' do
    s = session
    designed_lead(s)
    run(s, 'untrack :lead')
    render(s, 1)
    run(s, lead_code)
    run(s, 'design :lead')
    render(s, 0.5)
    expect(value(s, :"lead/filter/cutoff")).to eq(900)
    expect(s.controls.bindings).to eq([])
  end

  it 'keeps a knob under the track that another player reads' do
    s = session
    designed_lead(s)
    run(s, 'bg :other, knob(:"lead/filter/cutoff").tone.sine.at(0.1)')
    render(s, 0.2)
    expect(s.knob_readers[:other]).to eq([:"lead/filter/cutoff"])
    run(s, 'untrack :lead')
    render(s, 1)
    expect(lead_knobs(s)).to include(:"lead/filter/cutoff")
  end
end
