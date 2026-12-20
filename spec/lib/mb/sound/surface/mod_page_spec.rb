# The MOD page (live knobs M4, plan.md: "a MOD page lists the focused
# panel's cables on encoders; a push mutes, SHIFT + push removes; to patch,
# hold a source key (velocity, key, LFO 1-2) and move a target's fader"):
# SHIFT + page 3 in DESIGN puts the track's live cables on the encoders
# (each its amount), the faders keep the section page; push N mutes or
# unmutes cable N, SHIFT + push N unwires it, upper key N lights while it
# plays; holding a source key (lower 1-4) and moving a fader wires that
# source into the fader's param.  Every action a journaled console line.
# A real Session and SessionSide; the B-Control's model on a virtual clock
# (no device, no MIDI).
RSpec.describe('the MOD page', :aggregate_failures) do
  MOD_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4).n8.loop

  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:profile) { MB::Sound::BControl::Profile.new }
  let(:model) { MB::Sound::Surface::Model.new(profile.controls, shift: :user4, quiet: 0.5, guard: 0.25, clock: clock, sink: ->(*) {}) }

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def at(m, t)
    now[0] = t
    model.tick(t)
    m.tick(t)
  end

  def press(id, shift: false)
    model.input(:user4, :press) if shift
    model.input(id, :press)
    yield if block_given?
    model.input(id, :release)
    model.input(:user4, :release) if shift
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # The fader showing knob +name+, choosing DESIGN's pages in turn until
  # one shows it (the MOD page keeps its encoders); nil if none does.
  def fader_of(m, name)
    %i[page1 page2 page3 page4].each do |id|
      n, = m.bindings[:faders].find { |_, b| b.knob == name }
      return n if n

      press(id)
    end
    nil
  end

  # [session, side, mapper, lines said] with design :lead on the init
  # voice and an LFO on its cutoff.
  def setup
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false))
    @sessions << s
    run(s) { design :lead, MOD_RIFF }
    4.times { s.process_buffer }
    run(s) { wire :"lead/cutoff", 0.3.hz.lfo, 1.oct }
    s.process_buffer
    side = MB::Sound::Surface::SessionSide.new(s)
    out = []
    m = MB::Sound::Surface::Mapper.new(model, side, track: :lead, worker: false, clock: clock, out: ->(t) { out << t })
    [s, side, m, out]
  end

  it 'lists the track\'s live cables on the encoders, the faders keeping their page, and leaves on SHIFT + page 3 again' do
    s, side, m, out = setup
    faders = m.bindings[:faders].transform_values(&:knob)
    expect(m.mod?).to eq(false)
    press(:page3, shift: true)
    expect(m.mod?).to eq(true)
    expect(out.last).to include('MOD: 1 live cable on the encoders', 'hold VEL, KEY, LFO 1, LFO 2')
    expect(m.bindings[:faders].transform_values(&:knob)).to eq(faders)
    expect(m.bindings[:encoders].keys).to eq([1])
    expect(m.bindings[:encoders][1].knob).to eq(:"lead/cutoff/lfo.amount")
    expect(m.bindings[:encoders][1].label).to eq('cutoff lfo')
    expect(m.title).to include('MOD 1 cable')
    expect(m.ring_kinds[1]).to eq(%i[pan mod]) # (an amount: centered, either way)
    expect(m.texts[:encoders][1]).to eq('1.00 oct').or eq('1 oct').or include('oct')
    expect(model.led_state(:page3)).to eq(:fast)
    expect(model.led_state(:upper1)).to eq(:on) # (cable 1 plays)
    expect(m.role(:lower3)).to eq('LFO 1')
    expect(m.role(:push1)).to eq('MUTE')
    expect(side.cables(:lead).map(&:path)).to eq([:"lead/cutoff/lfo"])

    # (a cable wired at the console joins at the next poll)
    run(s) { wire :"lead/filter/drive", 1.hz.lfo, 0.5 }
    at(m, 10.6)
    expect(m.bindings[:encoders].transform_values(&:knob)).to eq({ 1 => :"lead/cutoff/lfo.amount", 2 => :"lead/filter/drive/lfo.amount" })

    press(:page3, shift: true)
    expect(m.mod?).to eq(false)
    expect(m.bindings[:encoders].transform_values(&:knob)).to eq(faders) # (DESIGN's columns again)
  end

  # (a restyle is a partial upload that engages the motors: under
  # ring_styles :design only when the faders move anyway)
  it 'reports its rings as an encoder change, not a page change' do
    s, _side, m, = setup
    reasons = []
    m.on_rings { |kinds, reason, _| reasons << [reason, kinds[1]] }
    press(:page3, shift: true)
    expect(reasons).to eq([[:encoders, %i[pan mod]]])
    run(s) { wire :"lead/filter/drive", 1.hz.lfo, 0.5 }
    at(m, 10.6)
    press(:page3, shift: true)
    expect(reasons.map(&:first)).to eq(%i[encoders encoders encoders])
    expect(reasons.last[1]).not_to eq(%i[pan mod])
    press(:page2)
    expect(reasons.last[0]).to eq(:page)
  end

  it 'turns a cable\'s amount from its encoder as one journaled turn' do
    s, _side, m, = setup
    press(:page3, shift: true)
    amount = s.knob_named(:"lead/cutoff/lfo.amount")
    pos = amount.spec.position(2.0).to_f
    at(m, 10.1)
    model.input(:encoder1, :value, pos)
    at(m, 10.2)
    at(m, 11.0) # (the gesture's line, GAP after it stopped)
    s.process_buffer
    expect(amount.value).to be_within(1e-3).of(2.0)
    expect(s.knob_named(:"lead/cutoff").value).to eq(s.knob_named(:"lead/cutoff").cell.defined) # (the fader's param didn't follow)
    expect(s.journal.changes.any? { |e| e.kind == :turn && e.subject == :"lead/cutoff/lfo.amount" }).to eq(true)
  end

  it 'mutes and unmutes a cable with its push, its upper key showing it, and unwires on SHIFT + push' do
    s, _side, m, out = setup
    press(:page3, shift: true)
    cb = s.knob_named(:"lead/cutoff").cable(:lfo)
    press(:push1)
    expect(cb.muted?).to eq(true)
    expect(out.last).to eq('surface: mute :"lead/cutoff/lfo": off, amount 1 oct kept')
    expect(model.led_state(:upper1)).to eq(:off)
    expect(m.texts[:encoders][1]).to start_with('off ')
    press(:upper1) # (the upper key toggles too)
    expect(cb.muted?).to eq(false)
    expect(model.led_state(:upper1)).to eq(:on)
    press(:push1)
    expect(cb.muted?).to eq(true)
    lines = s.journal.changes.select { |e| e.kind == :cable_on }
    expect(lines.length).to eq(3)

    press(:push1, shift: true)
    expect(s.knob_named(:"lead/cutoff").cables).to be_empty
    expect(out.last).to eq('surface: unwire :"lead/cutoff/lfo"')
    expect(m.bindings[:encoders]).to be_empty
    press(:push1)
    expect(out.last).to include('no cable on encoder 1')
    run(s) { undo on: :now } # (the unwire)
    expect(s.knob_named(:"lead/cutoff").cable(:lfo)&.muted?).to eq(true)
  end

  it 'patches LFO 1 into the param of the fader moved while its key is held, once a hold, at an octave on a frequency' do
    s, _side, m, out = setup
    run(s) { unwire :"lead/cutoff/lfo" }
    press(:page3, shift: true)
    expect(out.last).to include('no live cables yet')
    n = fader_of(m, :"lead/cutoff")
    expect(n).not_to be_nil
    cutoff = s.knob_named(:"lead/cutoff")
    before = cutoff.latest_value
    model.input(:lower3, :press)
    expect(model.led_state(:lower3)).to eq(:on)
    at(m, 11.0) # (past the motor guard of the page's faders)
    model.input(:"fader#{n}", :value, 0.9)
    model.input(:"fader#{n}", :value, 0.95)
    model.input(:lower3, :release)
    expect(model.led_state(:lower3)).to eq(:off)
    expect(cutoff.cables.map(&:name)).to eq([:lfo]) # (once, not once a step)
    expect(cutoff.cable(:lfo).amount_value).to eq(1.0)
    expect(cutoff.cable(:lfo).curve).to eq(:pitch)
    expect(out.last).to eq('surface: LFO 1 -> cutoff: wire :"lead/cutoff", 0.5.hz.lfo, 1.oct')
    at(m, 12.0)
    s.process_buffer
    expect(cutoff.latest_value).to eq(before) # (the fader picked the target; its param didn't turn)
    expect(m.bindings[:encoders][1].knob).to eq(:"lead/cutoff/lfo.amount") # (the encoder turns its amount next)

    # (LFO 2 on a linear param: a quarter of its range)
    run(s) { turn :"lead/filter/drive", 2.0 }
    drive = s.knob_named(:"lead/filter/drive")
    f = fader_of(m, :"lead/filter/drive")
    expect(f).not_to be_nil
    if f
      model.input(:lower4, :press)
      model.input(:"fader#{f}", :value, 0.2)
      model.input(:lower4, :release)
      r = drive.spec.range
      expect(drive.cable(:lfo).amount_value).to be_within(1e-9).of((r.end - r.begin) / 4.0)
      expect(drive.cable(:lfo).curve).to eq(:linear)
    end

    # (a moved fader with no key held turns its param again)
    n = fader_of(m, :"lead/cutoff")
    model.input(:"fader#{n}", :value, 0.3)
    at(m, 13.0)
    s.process_buffer
    expect(cutoff.latest_value).not_to eq(before)
  end

  it 'patches velocity and key from lower 1 and 2' do
    pending 'wire takes Symbol sources (:velocity, :keytrack) from knobs-m4 on; this branch refuses them'
    s, _side, m, = setup
    press(:page3, shift: true)
    n = fader_of(m, :"lead/cutoff")
    at(m, 11.0)
    model.input(:lower1, :press)
    model.input(:"fader#{n}", :value, 0.9)
    model.input(:lower1, :release)
    model.input(:lower2, :press)
    model.input(:"fader#{n}", :value, 0.8)
    model.input(:lower2, :release)
    expect(s.knob_named(:"lead/cutoff").cables.map(&:name)).to include(:velocity, :keytrack)
  end

  it 'leaves the MOD page on a focus change, and refuses the MOD key with no track' do
    s, _side, m, = setup
    press(:page3, shift: true)
    model.input(:lower4, :press) # (LFO 2 held as the focus changes)
    expect(model.led_state(:lower4)).to eq(:on)
    press(:user2) # (FOCUS right: PERFORM)
    expect(m.mod?).to eq(false)
    expect(model.led_state(:lower4)).to eq(:off)
    model.input(:lower4, :release)
    expect(s.knob_named(:"lead/cutoff").cable(:lfo).muted?).to eq(false)

    m2 = MB::Sound::Surface::Mapper.new(MB::Sound::Surface::Model.new(profile.controls, shift: :user4, clock: clock, sink: ->(*) {}),
                                        MB::Sound::Surface::SessionSide.new(MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false)).tap { |x| @sessions << x }),
                                        worker: false, clock: clock)
    m2.model.input(:user4, :press)
    m2.model.input(:page3, :press)
    expect(m2.mod?).to eq(false)
    expect(m2.message).to include('no track to design')
  end
end
