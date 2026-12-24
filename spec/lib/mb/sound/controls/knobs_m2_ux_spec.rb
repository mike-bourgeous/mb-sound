require 'mb/sound/help'

# The UX test of live knobs M2 (one controller layer): one example per bug
# and friction item fixed, each failing before its fix.  Offline Sessions,
# no MIDI ports: a device's input is a list of events.
RSpec.describe('live knobs M2: the UX fixes', :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:kronos) { MB::Sound::Controls::Profile.kronos_127 } # (the numbers below are Setup 127's)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
    MB::Sound::UI::Design.instance_variable_set(:@before, nil)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    # (no MIDI ports here: a device's live input never opens)
    allow(MB::Sound).to receive(:attach_live_midi).and_raise(RuntimeError, 'no port here')
  end

  after do
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    MB::Sound::SurfaceMethods.reset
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
  def sent(address, value, time) = address.messages(value).map { |bytes| ev.parse(bytes, time: time.to_r) }
  def device_input(*events) = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.flatten))
  def render(s, frames) = (frames / 800).times { s.process_buffer(800) }

  it 'bug 1: the same device named again in another case is the same device, so one move turns one parameter' do
    s = session
    run(s, "surface 'kronos', profile: :kronos_127; surface 'KRONOS', profile: :kronos_127")
    expect(s.controls.devices.keys).to eq(['kronos'])
    s.knob(:"pad/cutoff", 0.0, range: 0.0..1.0, smooth: 0)
    lead = s.knob(:"lead/tune2", 0.0, range: 0.0..1.0, smooth: 0)
    run(s, "surface 'KRONOS', follow: :lead") # (column 1 would turn lead/tune2 from knob 1)
    run(s, "assign :\"pad/cutoff\", cc: 74, input: 'KRONOS'") # (knob 1's)
    expect(s.controls.bindings.map(&:device)).to eq(['kronos'])
    s.midi_in('kronos').input = device_input((0..10).map { |i| sent(kronos.control(:knob1).address, i / 10.0, i / 100r) })
    render(s, 9600)
    expect(s.knobs[:"pad/cutoff"].value).to be_within(0.01).of(1.0)
    expect(lead.value).to eq(0.0)
  end

  it 'bug 2: assign refuses a button: that is no switch mode' do
    s = session
    s.knob(:"lead/am", 0.0, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    [:latch, true, 'toggle'].each do |bad|
      expect { run(s, "assign :\"lead/am\", cc: 111, input: 'KRONOS', button: #{bad.inspect}") }
        .to raise_error(ArgumentError, /button: is :momentary .* :toggle .* or :unit_toggle/)
    end
    expect(s.controls.bindings).to eq([])
  end

  it 'bug 3: assign refuses a play control or a key, naming the re-role' do
    s = session
    s.knob(:"lead/fm", 0.0, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    expect { run(s, "assign :\"lead/fm\", cc: 1, input: 'KRONOS'") }
      .to raise_error(ArgumentError, /cc 1 is KRONOS's joystick \+Y, a play control.*roles: \{ joystick_up: :panel \}/)
    expect { run(s, "assign :\"lead/fm\", note: 36, input: 'KRONOS'") }.to raise_error(ArgumentError, /note 36 on KRONOS is a key/)
    expect { run(s, "assign :\"lead/fm\", note: 36") }.to raise_error(ArgumentError, /the default input is a key/)
    expect(s.controls.bindings).to eq([])
    # (re-roled, it is a panel control and assign takes it)
    run(s, "surface 'KRONOS', roles: { joystick_up: :panel }")
    expect(run(s, "assign :\"lead/fm\", cc: 1, input: 'KRONOS'").control.id).to eq(:joystick_up)
  end

  it 'bug 4: assign refuses a misspelled device, waits for an unknown one with a note, and a retry replaces the last binding' do
    s = session
    s.knob(:"lead/fm", 0.0, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    expect { run(s, "assign :\"lead/fm\", cc: 112, input: 'KRONSO'") }
      .to raise_error(ArgumentError, /no device "KRONSO" \(devices: "KRONOS"\); did you mean "KRONOS"\?/)
    said = []
    allow(s).to receive(:controls_say) { |t| said << t }
    run(s, "assign :\"lead/fm\", cc: 20, input: 'Minilab'")
    expect(said.join).to include('"Minilab" isn\'t here yet (devices: "KRONOS"); the binding waits for it')
    run(s, "assign :\"lead/fm\", cc: 27, input: 'KRONOS'")
    run(s, "assign :\"lead/fm\", cc: 28, input: 'KRONOS'")
    expect(s.controls.bindings.map(&:to_ruby)).to eq(['assign :"lead/fm", cc: 20, input: "Minilab"', 'assign :"lead/fm", cc: 28, input: "KRONOS"'])
    expect(s.control_lines).to include('assign :"lead/fm", cc: 20, input: "Minilab"   (waiting for Minilab)')
  end

  # (his load of a set on 2026-12-23: "isn't here yet; the binding waits for
  # it", while that keyboard played the armed pad)
  it 'moves the knob from an input a track is armed on, no device of its own, and says nothing of waiting' do
    s = session
    s.knob(:bright, 0.0, smooth: 0)
    ev = MB::Sound::MIDI::Event
    s.midi_in('Stage').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.cc_raw(14, 0, channel: 0, time: 0.005r), ev.cc_raw(14, 127, channel: 0, time: 0.01r)))
    said = []
    allow(s).to receive(:controls_say) { |t| said << t }
    run(s, "assign :bright, cc: 14, channel: 1, input: 'Stage'")
    3.times { s.process_buffer }
    expect(s.knob_named(:bright).value).to eq(1.0)
    expect(said).to eq([])
    expect(s.control_lines).to eq(['assign :bright, cc: 14, channel: 1, input: "Stage"'])
    run(s, "assign :bright, cc: 15, input: 'Other'")
    expect(said.join).to include('"Other" isn\'t here yet (devices: "Stage"); the binding waits for it')
  end

  it 'bug 5: undo right after bindings undoes nothing and says so; the next undo reaches the turn' do
    s = session
    run(s, 'knob :res, 0.2; knob :sus, 0.2')
    s.controls.device('KRONOS', profile: kronos)
    run(s, 'turn :res, 0.5, on: :now')
    render(s, 1600)
    run(s, "assign :sus, cc: 26, input: 'KRONOS'")
    expect { run(s, 'undo on: :now') }
      .to raise_error(ArgumentError, /undo: undone nothing: the last changes were bindings \(assign :sus, cc: 26, input: "KRONOS"\).*undo again undoes turn :res/)
    expect(s.controls.binding(:sus)).not_to be_nil
    expect(run(s, 'undo on: :now').to_s).to include('turn :res')
    render(s, 1600)
    expect(s.knobs[:res].value).to be_within(1e-9).of(0.2)
  end

  it 'bug 6: the profile lists name :kronos, and a port named KRONOS picks it' do
    s = session
    expect { run(s, "surface 'Mystery'") }.to raise_error(ArgumentError, /profile: :bcf, :generic, :kronos/)
    expect { run(s, "surface 'X', profile: :korg") }.to raise_error(ArgumentError, /surface profiles are :bcf, :generic, :kronos/)
    run(s, "surface 'KRONOS'")
    expect(s.controls.devices['KRONOS'].profile.name).to eq('KRONOS')
  end

  it 'bug 7: design on a playing track opens its inner parameters now, not at its next build', every_track: false do
    s = session
    run(s, <<~RUBY)
      riff = seq(A2, C3).n8.loop.named(:riff)
      track :bass, riff, L.inst.house_bass; bg :bass, riff, on: :now
    RUBY
    render(s, 1600)
    expect { run(s, 'turn :"bass/lp4/drive", 6.db') }.to raise_error(ArgumentError, /design :bass opens its inner parameters/)
    run(s, 'design :bass')
    render(s, 1600)
    expect(s.knobs.keys).to include(:"bass/lp4/drive", :"bass/env/attack")
    expect { run(s, 'turn :"bass/lp4/drive", 6.db, on: :now') }.not_to raise_error
  end

  it 'bug 8: surface.off forgets the surface as a device, and surface name, off: true takes a keyboard out' do
    s = session
    con = MB::Sound::SurfaceMethods.console
    s.controls.device('BCF2000', profile: MB::Sound::Controls::Profile.bcf2000, surface: true)
    con.instance_variable_set(:@link, double('link', close: nil, closed?: true, ended?: true))
    con.instance_variable_set(:@args, { name: 'BCF2000' })
    MB::Sound::Session.with_context(session: s) { con.off }
    expect(s.controls.devices).to be_empty

    run(s, "surface 'KRONOS', profile: :kronos")
    run(s, "knob :x, 0.5; assign :x, cc: 22, input: 'KRONOS'")
    run(s, "surface 'kronos', off: true")
    expect(s.controls.devices).to be_empty
    expect(s.control_lines).to eq(['assign :x, cc: 22, input: "KRONOS"   (waiting for KRONOS)'])
    expect { run(s, "surface 'KRONOS', off: true") }.to raise_error(ArgumentError, /no device "KRONOS"/)
  end

  it 'help :knobs gives a controller example that runs at the console' do
    text = MB::U.remove_ansi(MB::Sound.help(:knobs).to_s)
    expect(text).not_to include('bind_cc')
    expect(text).to include('knob :cut, cc: 74')
  end

  it 'friction 8: assign shows its line; unassign of nothing says so' do
    s = session
    run(s, 'knob :x, 0.5')
    expect(run(s, 'assign :x, cc: 30').inspect).to eq('#<assign :x, cc: 30>')
    expect { run(s, 'unassign :x, input: "KRONOS"') }.to raise_error(ArgumentError, /unassign :x: nothing assigned or learned moves it on "KRONOS"/)
    expect(run(s, 'unassign :x').map(&:to_ruby)).to eq(['assign :x, cc: 30'])
  end
  it 'friction 1, 3, 4: learn says what to move, what a track name became, and the learn it replaced' do
    s = session
    said = []
    allow(MB::Sound).to receive(:live?).and_return(true)
    allow(MB::Sound::Internal).to receive(:console_puts) { |t| said << t }
    run(s, "knob :\"lead/glide\", 0.5; track :pad, seq(C3).n4.loop, L.inst.tape_pad")
    s.controls.device('KRONOS', profile: kronos)
    s.controls.device('BCF2000', profile: MB::Sound::Controls::Profile.bcf2000, surface: true)
    expect { run(s, 'learn :"lead/glide"') }.to output(/no live MIDI input/).to_stderr
    expect(said.last).to eq('learn :"lead/glide": move a panel control (KRONOS knobs, sliders, switches; BCF2000 faders and encoders 1-7)')
    expect { run(s, 'learn :pad') }.to output.to_stderr
    expect(said.last).to end_with('; :pad is the track\'s level, :"pad/level"; stopped learning :"lead/glide"')
  end

  it 'friction 2: a play control moved while a learn waits says once how to make it learnable' do
    s = session
    said = []
    allow(s).to receive(:controls_say) { |t| said << t }
    s.knob(:x, 0.5, smooth: 0)
    s.controls.device('KRONOS', profile: kronos)
    s.learn(:x)
    sw1 = kronos.control(:sw1).address
    s.midi_in('KRONOS').input = device_input(sent(sw1, 1.0, 0.01), sent(sw1, 0.0, 0.02), sent(sw1, 1.0, 0.03))
    render(s, 4800)
    expect(said).to eq(['SW1 is a play control on KRONOS, so learn passes it by; surface "KRONOS", roles: { sw1: :panel } makes it learnable'])
    expect(s.controls.learning).to eq(:x)
  end

  it 'K8: the :kronos_127 profile is his External Setup 127, and its status names the controls that turn nothing, and why' do
    s = session
    run(s, "surface 'KRONOS', profile: :kronos_127")
    expect(%i[knob1 knob2 knob3 knob4 knob5].map { |id| kronos.control(id).address.number }).to eq([74, 71, 79, 76, 83])
    expect(%i[slider1 slider2 slider3 slider4 slider6 slider7 slider8].map { |id| kronos.control(id).address.number }).to eq([73, 75, 70, 72, 12, 11, 4])
    expect((1..16).map { |i| kronos.control(:"switch#{i}").address.number }).to eq((102..117).to_a)
    expect(kronos.panel + [kronos.control(:keys)]).to all(have_attributes(verified: true))
    expect { kronos.control(:knob8) }.to raise_error(ArgumentError, /KRONOS's knob 8 is unassigned: collides with the damper \(CC 64\)/)
    expect { kronos.control(:foot_pedal) }.to raise_error(ArgumentError, /foot pedal is unassigned: address unknown: CC 4.*slider 8/)
    expect(kronos.control(:damper).address.number).to eq(64)
    expect(s.control_lines).to include('  knob 8: unassigned (collides with the damper (CC 64))',
                                       '  foot pedal: unassigned (address unknown: CC 4, its usual controller, is slider 8)')
    expect(run(s, 'surface.status')).to include('knob 8: unassigned (collides with the damper (CC 64))')
  end

  it 'friction 6, 7: the panel names the track it follows, and follow: a typo is refused' do
    s = session
    run(s, <<~RUBY)
      track :pad, seq(C3).n4.loop, L.inst.tape_pad
      surface 'KRONOS', profile: :kronos
    RUBY
    expect(s.control_lines.first).to end_with('panel follows :notes (no track armed on it)')
    expect { run(s, "arm :pad, input: 'KRONOS'") }.to output(/No live MIDI input/).to_stderr
    expect(s.control_lines.first).to end_with('panel follows :notes (:pad)')
    expect { run(s, "surface 'KRONOS', follow: :padd") }.to raise_error(ArgumentError, /follow: :padd is no track .*did you mean :pad\?/)
  ensure
    run(s, 'disarm :pad') rescue nil
  end

  it 'friction 5: the status lists the controllers before the surface' do
    s = session
    s.controls.device('KRONOS', profile: kronos)
    st = MB::Sound::Session.with_context(session: s) { MB::Sound.surface.status }
    expect(st).to start_with("controllers:\n  KRONOS: ")
    expect(st).not_to include('none connected') # (no surface asked for: none said; knobs-fixes-1)
  end

  it 'friction 9: help keeps the space before a Symbol in its prose' do
    t = MB::U.remove_ansi(MB::Sound.help(:assign).to_s)
    expect(t.gsub(/\s+/, ' ')).to include('button :momentary (on while held), :toggle (each press flips), or :unit_toggle')
    expect(MB::U.remove_ansi(MB::Sound.help(:learn).to_s)).to include('(assign :"pad/filter/cutoff"')
    expect(MB::U.remove_ansi(MB::Sound.help(:learn).to_s)).not_to include('M2')
  end

  it 'friction 11: knobs names the device of a key or button binding' do
    s = session
    s.knob(:x, 0.5, smooth: 0)
    s.controls.device('BCF2000', profile: MB::Sound::Controls::Profile.bcf2000, surface: true)
    s.assign(:x, note: 0x41, channel: 16, input: 'BCF2000')
    expect(s.knob_info[:x]).to include('BCF2000 note 65 (ch 16)')
  end
  it 'K9: :kronos is his External Setup 126: eight knobs, nine sliders, sixteen switches on the panel, and every other controller plays' do
    s = session
    k = MB::Sound::Controls::Profile.kronos
    run(s, "surface 'KRONOS'")
    expect(s.controls.devices['KRONOS'].profile).to equal(k)
    expect((1..8).map { |i| k.control(:"knob#{i}").address.number }).to eq((22..29).to_a)
    expect((1..8).map { |i| k.control(:"slider#{i}").address.number }).to eq([14, 15, 30, 31, 85, 86, 87, 89])
    expect([k.control(:master_slider).address.number, k.control(:master_slider).slot]).to eq([90, 8])
    expect((1..16).map { |i| k.control(:"switch#{i}") }).to all(have_attributes(kind: :button, button: :unit_toggle)) # (his word, 2026-12-20: toggles; each alternates by itself)
    expect((1..16).map { |i| k.control(:"switch#{i}").address.number }).to eq((102..117).to_a)
    expect(k.panel.length).to eq(8 + 9 + 16)
    expect(k.play.map(&:id)).to eq(%i[keys bend aftertouch sustain sostenuto soft expression])
    expect(k.play.select { |c| c.kind == :pedal }.map { |c| c.address.number }).to eq([64, 66, 67, 4])
    # (from his setup, not yet seen in a take: everything but the keys)
    expect(k.controls.reject { |c| c.id == :keys }).to all(have_attributes(verified: false))
    expect([k.rest, k.unassigned, k.notes]).to eq([:play, {}, []])
    # (no two controls on one address)
    expect(k.controls.map { |c| c.address.key }.tally.select { |_, n| n > 1 }).to eq({})
    # (saved and read back, rest included)
    back = MB::Sound::Controls::Profile.parse(k.to_ruby)
    expect([back.rest, back.controls.map { |c| [c.id, c.role, c.address, c.slot, c.verified] }])
      .to eq([:play, k.controls.map { |c| [c.id, c.role, c.address, c.slot, c.verified] }])
    expect(MB::Sound::Controls::Profile.parse(MB::Sound::Controls::Profile.kronos_127.to_ruby).rest).to eq(:panel)
  end

  it 'K9: on :kronos a controller none of its panel controls has plays (a joystick, whatever it sends): learn passes it, assign refuses it' do
    s = session
    x = s.knob(:x, 0.5, smooth: 0)
    k = MB::Sound::Controls::Profile.kronos
    s.controls.device('KRONOS', profile: k)
    expect { run(s, "assign :x, cc: 1, input: 'KRONOS'") }
      .to raise_error(ArgumentError, /cc 1 is none of KRONOS's panel controls \(knobs, sliders, buttons\): the rest of what it sends plays the armed track/)
    expect { run(s, "assign :x, cc: 64, input: 'KRONOS'") }.to raise_error(ArgumentError, /cc 64 is KRONOS's sustain pedal \(continuous\), a play control/)
    s.learn(:x)
    joystick = MB::Sound::Controls::Address.new(kind: :cc, number: 1)
    vector = MB::Sound::Controls::Address.new(kind: :cc, number: 118)
    nrpn = MB::Sound::Controls::Address.new(kind: :nrpn, number: 300)
    s.midi_in('KRONOS').input = device_input(sent(joystick, 0.9, 0.01), sent(vector, 0.2, 0.02), sent(nrpn, 0.7, 0.03),
                                             sent(k.control(:knob3).address, 0.4, 0.05), sent(k.control(:knob3).address, 0.6, 0.06))
    render(s, 9600)
    b = s.controls.binding(:x)
    expect([b&.control&.id, b&.address&.to_ruby]).to eq([:knob3, 'cc: 24'])
    expect(x.value).to be_within(0.01).of(0.6)

    # (a profile without rest: :play takes an unknown controller as a panel control, as before)
    t = session
    t.knob(:y, 0.5, smooth: 0)
    t.controls.device('KRONOS', profile: MB::Sound::Controls::Profile.kronos_127)
    t.learn(:y)
    t.midi_in('KRONOS').input = device_input(sent(MB::Sound::Controls::Address.new(kind: :cc, number: 20), 0.9, 0.01))
    render(t, 4800)
    expect(t.controls.binding(:y)&.address&.to_ruby).to eq('cc: 20, channel: 1')
  end

  it 'K9: the KRONOS profile goes with any port by name (pedals merged in on a MIDI interface), and the port is matched by part of its name' do
    s = session
    run(s, "surface 'mioXL', profile: :kronos")
    d = s.controls.devices['mioXL']
    expect(d.profile).to equal(MB::Sound::Controls::Profile.kronos)
    expect(s.controls.device_name('mioxl')).to eq('mioXL')
    run(s, "surface 'mioXL2', profile: :kronos_127")
    expect(s.controls.devices['mioXL2'].profile).to equal(MB::Sound::Controls::Profile.kronos_127)
    # (a name alone never guesses a keyboard profile it doesn't carry)
    expect { run(s, "surface 'mioXL3'") }.to raise_error(ArgumentError, /no surface profile for "mioXL3": name one \(profile: .*:kronos, :kronos_127\)/)
    expect { MB::Sound::Controls::Profile.named(:kronos126) }.to raise_error(ArgumentError, /shipped: :kronos, :kronos_127, :bcf2000/)
  end
end
