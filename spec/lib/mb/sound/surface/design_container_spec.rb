# DESIGN's keys on a designed track (live knobs M1a, plan.md section 4 "On
# the unit"): hold COMPARE flips the sound's edits to its definition and
# back, A/B latches it, REVERT on a column and REV ALL revert, SAVE held
# writes the edits into the definition (update!), each a journaled console
# line.  A real Session and SessionSide; the model on a virtual clock.
RSpec.describe('DESIGN keys on a designed track', :aggregate_failures) do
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

  def press(id)
    model.input(id, :press)
    yield if block_given?
    model.input(id, :release)
  end

  # (COMPARE let go after WRITE or REV ALL had ended it compared again, and
  # stayed so with no key down)
  it 'writes and reverts the edits while COMPARE is held, and is over when it is let go' do
    { lower7: [900.0, 900.0], lower5: [1200.0, 1200.0] }.each do |key, (value, defined)|
      MB::Sound.rewind
      now[0] = 10.0
      s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false))
      @sessions << s
      MB::Sound::Session.with_context(session: s) { MB::Sound.design(:lead, MB::Sound.seq(MB::Sound::A3).n8.loop) }
      4.times { s.process_buffer }
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"lead/cutoff", 900.hz) }
      2.times { s.process_buffer }
      m = MB::Sound::Surface::Mapper.new(model, MB::Sound::Surface::SessionSide.new(s), track: :lead, worker: false, clock: clock, out: ->(_) {})
      cutoff = s.knob_named(:"lead/cutoff")
      model.input(:lower3, :press)
      s.process_buffer
      expect(cutoff.value).to eq(1200.0)
      model.input(key, :press)
      at(m, 11.5) # (SAVE on a hold)
      model.input(key, :release)
      s.process_buffer
      model.input(:lower3, :release)
      2.times { s.process_buffer }
      expect([cutoff.value, cutoff.cell.defined, s.comparing?(:lead)]).to eq([value, defined, false]), key.to_s
    end
  end

  # A track whose line was typed again: its cutoff was 300, and is 6000.
  def retyped
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false))
    @sessions << s
    line = ->(cut) { ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(cut) * v.amp_env } } }
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::A3).n8.loop, &line.(300))
      MB::Sound.bg(:lead)
      s.process_buffer
      MB::Sound.track(:lead, on: :now, &line.(6000))
    }
    2.times { s.process_buffer }
    @said = []
    [s, MB::Sound::Surface::Mapper.new(model, MB::Sound::Surface::SessionSide.new(s), track: :lead, worker: false, clock: clock, out: ->(t) { @said << t })]
  end

  it 'flips to the version before with SHIFT + A/B, blinking while it is heard' do
    s, m = retyped
    cutoff = -> { s.process_buffer; s.knob_named(:"lead/lp4/cutoff").value.to_f }
    lights = -> { at(m, now[0] + 1); model.led_state(:lower6) }
    [300, 6000].each_with_index { |v, i|
      model.input(:user4, :press)
      press(:lower6)
      model.input(:user4, :release)
      expect(cutoff.()).to eq(v)
      expect(@said.last).to include(i == 0 ? 'BEFORE is heard' : 'AFTER is heard')
      expect(lights.()).to(i == 0 ? eq(:fast) : eq(:off))
    }
  end

  it 'plays the version before while COMPARE is held where the sound has no edits' do
    s, = retyped
    cutoff = -> { s.process_buffer; s.knob_named(:"lead/lp4/cutoff").value.to_f }
    press(:lower3) { expect(cutoff.()).to eq(300) }
    expect(cutoff.()).to eq(6000)
    2.times { |i| press(:lower6); expect(cutoff.()).to eq([300, 6000][i]) } # (A/B)
  end

  # (the key compares the sound heard, and asked the newest if it was on)
  it 'ends COMPARE on the sound it began on where another waits, has landed, or is given' do
    mb = MB::Sound
    ends = { before: [2, nil], after: [800, nil], third: [2, -> { mb.track(:lead, mb::L.inst.acid) }] }
    ends.each do |how, (blocks, line)|
      mb.rewind
      now[0] = 10.0
      s = mb::Session.new(realtime: false, buffer_size: 256, output: mb::NullOutput.new(channels: 2, sleep: false))
      @sessions << s
      type = ->(&b) { mb::Session.with_context(session: s, &b) }
      type.() { mb.track(:lead, mb.seq(mb::C3, mb::E3).n8.loop, mb::L.inst.init); mb.bg(:lead) }
      2.times { s.process_buffer }
      type.() { mb.turn(:"lead/cutoff", 600); mb.wire(:"lead/resonance", 3.hz.lfo, 0.1) }
      2.times { s.process_buffer }
      cutoff = s.knob_named(:"lead/cutoff")
      cable = s.knob_named(:"lead/resonance").cables[0]
      mb::Surface::Mapper.new(model, mb::Surface::SessionSide.new(s), track: :lead, worker: false, clock: clock, out: ->(_) {})
      type.() { mb.track(:lead, mb::L.inst.house_bass) }
      2.times { s.process_buffer }
      model.input(:lower3, :press)
      2.times { s.process_buffer }
      expect([cutoff.latest_value, cable.on?]).to eq([1200, false]), how.to_s
      type.(&line) if line
      blocks.times { s.process_buffer }
      model.input(:lower3, :release)
      2.times { s.process_buffer }
      expect([cutoff.latest_value, cable.on?]).to eq([600, true]) if how == :before
      800.times { s.process_buffer }
      type.() { mb.undo(line ? 2 : 1, on: :now) }
      400.times { s.process_buffer }
      expect(s.knob_named(:"lead/cutoff")).to equal(cutoff)
      expect([cutoff.latest_value, cable.on?, s.comparing?(:lead)]).to eq([600, true, false]), how.to_s
    end
  end

  it 'compares, reverts, and writes through the container' do
    MB::Sound.rewind
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false))
    @sessions << s
    MB::Sound::Session.with_context(session: s) { MB::Sound.design(:lead, MB::Sound.seq(MB::Sound::A3).n8.loop) }
    4.times { s.process_buffer }
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"lead/cutoff", 900.hz); MB::Sound.turn(:"lead/filter/drive", 2.0) }
    2.times { s.process_buffer }
    side = MB::Sound::Surface::SessionSide.new(s)
    out = []
    m = MB::Sound::Surface::Mapper.new(model, side, track: :lead, worker: false, clock: clock, out: ->(t) { out << t })
    cutoff = s.knob_named(:"lead/cutoff")
    drive = s.knob_named(:"lead/filter/drive")
    expect(side.diff(:lead).keys).to include(:"lead/cutoff", :"lead/filter/drive")
    expect(side.idle_actions(:lead)).to be_nil

    press(:lower3) do
      s.process_buffer
      expect(cutoff.value).to eq(1200.0)
      expect(drive.value).to eq(0.0)
      expect(model.led_state(:lower3)).to eq(:on)
    end
    s.process_buffer
    expect(cutoff.value).to eq(900.0)
    expect(drive.value).to eq(2.0)

    press(:lower6) # (A/B latched)
    s.process_buffer
    expect(cutoff.value).to eq(1200.0)
    press(:lower6)
    s.process_buffer
    expect(cutoff.value).to eq(900.0)

    model.input(:lower7, :press) # (SAVE held: WRITE)
    at(m, 10.6)
    at(m, 11.05)
    model.input(:lower7, :release)
    expect(drive.cell.defined).to eq(2.0)
    expect(drive.edited?).to eq(false)
    expect(m.message.to_s).to include('update! :lead')

    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"lead/filter/drive", 4.0) }
    s.process_buffer
    press(:lower5) # (REV ALL)
    s.process_buffer
    expect(drive.value).to eq(2.0)
    lines = s.journal.changes.map(&:line).compact
    expect(s.journal.changes.count { |e| e.kind == :turn && e.data.is_a?(Hash) && e.data[:compare] }).to be >= 8
    expect(lines).not_to be_nil
  end
end
