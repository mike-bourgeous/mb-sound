require_relative '../../../../support/allocation_budget'

RSpec.describe(MB::Sound::Controls::Layer) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:controls) { MB::Sound::Controls }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def new_session
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true).tap { |s|
      sessions << s
      s.add(0.constant, name: :clock, on: :now)
    }
  end

  def sent(address, value, time) = address.messages(value).map { |bytes| ev.parse(bytes, time: time.to_r) }
  def device_input(*events) = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.flatten))
  def render(s, frames) = (frames / 800).times { s.process_buffer(800) }
  def kronos = controls::Profile.kronos_127 # (the addresses below are Setup 127's)

  describe MB::Sound::Controls::Address do
    it 'names every kind as people type it and sends values the Session decodes back on the same address' do
      forms = {
        { cc: 74 } => 'cc: 74, channel: 3', { cc: [1, 33] } => 'cc: [1, 33], channel: 3', { nrpn: 129 } => 'nrpn: 129, channel: 3',
        { rpn: 0 } => 'rpn: 0, channel: 3', { note: 36 } => 'note: 36, channel: 3', { bend: true } => 'bend: true, channel: 3',
        { pressure: true } => 'pressure: true, channel: 3',
      }
      forms.each do |kw, text|
        a = controls::Address.from(channel: 3, **kw)
        expect(a.to_ruby).to eq(text)
        s = new_session
        s.midi_in('dev').param_decoder.pair(1) if a.kind == :cc14
        seen = []
        s.add_tap { (sp = s.midi_in('dev').span) and seen.concat(sp.events.map(&:event)) }
        s.midi_in('dev').input = device_input(sent(a, 0.75, 0.01))
        render(s, 1600)
        got = seen.select { |e| a.match?(e) }
        expect(got).not_to be_empty, "#{a.label}: nothing came back on the address"
        expect(a.value_of(got.last)).to be_within(a.kind == :note ? 0 : 1.0 / 127).of(a.kind == :note ? 1.0 : 0.75)
      end
    end

    it 'counts channels from 1' do
      expect { controls::Address.new(kind: :cc, number: 1, channel: 0) }.to raise_error(ArgumentError, /count from 1/)
      expect(controls::Address.new(kind: :nrpn, number: 129, channel: 16).label).to eq('nrpn 129 (ch 16)')
    end
  end

  describe MB::Sound::Controls::Profile do
    it 'saves roles as Ruby data and reads them back' do
      text = kronos.to_ruby
      expect(text).to include('control :knob1, role: :panel, kind: :knob, cc: 74, slot: 0')
      expect(text).to include('unassigned :knob8, "collides with the damper (CC 64)"')
      expect(text).to include('control :joystick_x, role: :play, kind: :axis, bend: true, verified: false')
      back = controls::Profile.parse(text)
      expect(back.controls.map { |c| [c.id, c.role, c.kind, c.address, c.motor, c.button, c.slot, c.verified] })
        .to eq(kronos.controls.map { |c| [c.id, c.role, c.kind, c.address, c.motor, c.button, c.slot, c.verified] })
      expect(back.unassigned).to eq(kronos.unassigned)
      expect(back.notes).to eq(kronos.notes)
      expect { controls::Profile.parse("knob :x\n") }.to raise_error(StandardError) # (only profile and control calls)
    end

    it 're-roles a control for a set: the ribbon learned as a panel control' do
      s = new_session
      k = s.knob(:x, 0.5, smooth: 0)
      s.controls.device('KRONOS', profile: kronos)
      s.learn(:x)
      s.midi_in('KRONOS').input = device_input(sent(kronos.control(:ribbon).address, 0.4, 0.01), sent(kronos.control(:knob1).address, 0.4, 0.05))
      render(s, 4800)
      expect(s.controls.binding(:x).control.id).to eq(:knob1) # (the ribbon plays: not learned)

      s2 = new_session
      s2.knob(:x, 0.5, smooth: 0)
      s2.controls.device('KRONOS', profile: kronos, roles: { ribbon: :panel })
      s2.learn(:x)
      s2.midi_in('KRONOS').input = device_input(sent(kronos.control(:ribbon).address, 0.4, 0.01))
      render(s2, 4800)
      expect(s2.controls.binding(:x).control.id).to eq(:ribbon)
      expect(k.value).to eq(0.5)
    end
  end

  describe 'device focus' do
    it 'turns the panel of the track its notes play (arm ..., input:), or a named track\'s' do
      s = new_session
      %i[lead pad].each { |t| %i[a b].each { |p| s.knob(:"#{t}/#{p}", 0.5, smooth: 0) } }
      s.knob(:"lead/level", 1.0) # (a strip knob: never a column)
      s.controls.device('KRONOS', profile: kronos)
      expect(s.controls.slot_of('KRONOS', :slider1)).to be_nil # (nothing armed on it)
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C4).n4.loop) { |m| MB::Sound::Notes.new(m).gate }
        s.arrangement.arm(:lead, input: 'KRONOS')
      }
      expect(s.controls.slot_of('KRONOS', :slider1)).to eq(:"lead/a")
      expect(s.controls.slot_of('KRONOS', :knob2)).to eq(:"lead/b")
      expect(s.controls.slot_of('KRONOS', :slider3)).to be_nil
      s.controls.device('KRONOS', follow: :pad)
      expect(s.controls.slot_of('KRONOS', :slider1)).to eq(:"pad/a")
      expect(s.controls.slot_of('KRONOS', :switch1)).to be_nil # (switches have no column: learn them)
    end

    it 'keeps its columns on the panel when the track\'s inner numbers are cells (live knobs M3b)' do
      s = new_session
      s.knob(:"lead/a", 0.5, smooth: 0)
      s.controls.device('KRONOS', profile: kronos)
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C4).n4.loop) { |m|
          MB::Sound::Notes.new(m).hz.saw.lp4(900, resonance: 0.3) * MB::Sound.knob(:"lead/b", 0.5) * 0.5
        }
        s.arrangement.arm(:lead, input: 'KRONOS')
      }
      render(s, 4800)
      expect(s.knob_named(:"lead/lp4/cutoff")&.cell).not_to be_nil # (an inner number, a cell)
      # (`a`, which nothing in the graph reads, after the one it does)
      expect(s.controls.slot_of('KRONOS', :slider1)).to eq(:"lead/b")
      expect(s.controls.slot_of('KRONOS', :knob2)).to eq(:"lead/a")
      # (the oscillator's phase, a main setting, after the panel's; what is
      # no main one, the filter's passband compensation, on no page here)
      expect(s.controls.slot_of('KRONOS', :slider3)).to eq(:"lead/saw/phase")
      expect((4..8).map { |i| s.controls.slot_of('KRONOS', i == 5 ? :knob5 : :"slider#{i}") }).to eq([nil] * 5)
    end
  end

  describe 'switch bindings' do
    it 'are on while a momentary switch is held, and flip at each press of a toggle' do
      s = new_session
      m = s.knob(:"t/m", 0.0, range: 0.0..1.0, smooth: 0)
      t = s.knob(:"t/t", 0.0, range: 0.0..1.0, smooth: 0)
      s.controls.device('KRONOS', profile: kronos)
      sw1 = kronos.control(:switch1).address
      sw2 = kronos.control(:switch2).address
      s.assign(:"t/m", sw1, input: 'KRONOS', button: :momentary)
      s.assign(:"t/t", sw2, input: 'KRONOS', button: :toggle)
      expect(s.controls.binding(:"t/t").button).to eq(:toggle)
      s.midi_in('KRONOS').input = device_input(sent(sw1, 1.0, 0.01), sent(sw2, 1.0, 0.01), sent(sw2, 0.0, 0.02),
                                               sent(sw1, 0.0, 0.06), sent(sw2, 1.0, 0.07), sent(sw2, 0.0, 0.08))
      render(s, 2400) # 0.05 s
      expect([m.value, t.value]).to eq([1.0, 1.0])
      render(s, 4800)
      expect([m.value, t.value]).to eq([0.0, 0.0])
    end
  end

  # Knobs fixes 3 (his word, 2026-12-20: "just toggle for the two rows of
  # 8 on the kronos panel"): each KRONOS panel switch alternates by
  # itself, one press sending 127 and the next 0, nothing at a release
  # (his take of 2026-12-19, CC 102-109), so both profiles bind them as
  # :unit_toggle: every message is a press.
  describe 'the KRONOS panel switches' do
    %i[kronos kronos_127].each do |name|
      it "flip a knob at every message, 127, 0, 127 being three presses (#{name})" do
        prof = controls::Profile.public_send(name)
        expect((1..16).map { |i| prof.control(:"switch#{i}").button }.uniq).to eq([:unit_toggle])
        expect(prof.control(:sw1)&.button).to eq(:momentary) if name == :kronos_127
        s = new_session
        k = s.knob(:"t/sw", 0.0, range: 0.0..1.0, smooth: 0)
        s.controls.device('KRONOS', profile: prof)
        a = prof.control(:switch9).address
        s.assign(:"t/sw", a, input: 'KRONOS')
        expect(s.controls.binding(:"t/sw").button).to eq(:unit_toggle) # (the profile's)
        s.midi_in('KRONOS').input = device_input(sent(a, 1.0, 0.01), sent(a, 0.0, 0.11), sent(a, 1.0, 0.21))
        render(s, 2400) # 0.05 s: the first press (127)
        expect(k.value).to eq(1.0)
        render(s, 4800) # 0.15 s: the second press (0)
        expect(k.value).to eq(0.0)
        render(s, 4800) # 0.25 s: the third press (127)
        expect(k.value).to eq(1.0)
      end
    end

    it 'saves and loads button: :unit_toggle on an assign line' do
      s = new_session
      s.knob(:"t/sw", 0.0, range: 0.0..1.0, smooth: 0)
      s.controls.device('KRONOS', profile: kronos)
      b = s.assign(:"t/sw", kronos.control(:switch3).address, input: 'KRONOS', button: :unit_toggle)
      expect(b.to_ruby).to eq('assign :"t/sw", cc: 104, input: "KRONOS", button: :unit_toggle')
    end

    it 'keeps :toggle for a switch that sends on at the press and off at the release' do
      s = new_session
      k = s.knob(:"t/sw", 0.0, range: 0.0..1.0, smooth: 0)
      s.controls.device('KRONOS', profile: kronos)
      a = kronos.control(:switch9).address
      s.assign(:"t/sw", a, input: 'KRONOS', button: :toggle)
      s.midi_in('KRONOS').input = device_input(sent(a, 1.0, 0.01), sent(a, 0.0, 0.03), sent(a, 1.0, 0.11), sent(a, 0.0, 0.13))
      render(s, 2400) # 0.05 s: pressed and released once
      expect(k.value).to eq(1.0)
      render(s, 7200) # 0.20 s: the second press and release
      expect(k.value).to eq(0.0)
    end
  end

  # (the round's adversarial review: the toggle's state was kept apart
  # from the knob, so after a console turn or a rebind a press did nothing)
  describe 'a toggle switch after the knob moved another way' do
    def press(a, *times) = times.flat_map { |t| [sent(a, 1.0, t), sent(a, 0.0, t + 0.002)] }

    it 'flips from where the knob is: after a console turn, and twice within one block' do
      prof = controls::Profile.kronos
      s = new_session
      k = s.knob(:"t/sw", 0.0, range: 0.0..1.0, smooth: 0)
      s.controls.device('KRONOS', profile: prof)
      a = prof.control(:switch9).address
      s.assign(:"t/sw", a, input: 'KRONOS', button: :toggle)
      s.midi_in('KRONOS').input = device_input(press(a, 0.01, 0.31, 0.61, 0.6105))
      render(s, 4800) # 0.1 s: the first press
      expect(k.value).to eq(1.0)
      s.turn(:"t/sw", 0.0)
      render(s, 14400) # 0.4 s: the second press (0.31 s), after the knob went back to 0
      expect(k.value).to eq(1.0)
      render(s, 19200) # 0.8 s: two presses within one block (0.61 s)
      expect(k.value).to eq(1.0)
    end

    # (the second review, finding 23: with two presses after the rebind,
    # this step passed with the toggle's state kept apart from the knob too;
    # one press reads the new knob's 0, where the switch's last press set 1)
    it 'flips the knob it is bound to now after a rebind' do
      prof = controls::Profile.kronos
      s = new_session
      k = s.knob(:"t/sw", 0.0, range: 0.0..1.0, smooth: 0)
      k2 = s.knob(:"t/b", 0.0, range: 0.0..1.0, smooth: 0)
      s.controls.device('KRONOS', profile: prof)
      a = prof.control(:switch9).address
      s.assign(:"t/sw", a, input: 'KRONOS', button: :toggle)
      s.midi_in('KRONOS').input = device_input(press(a, 0.01, 0.31))
      render(s, 4800) # 0.1 s: the first press
      expect(k.value).to eq(1.0)
      s.assign(:"t/b", a, input: 'KRONOS', button: :toggle)
      render(s, 14400) # 0.4 s: one press on the new knob
      expect(k2.value).to eq(1.0)
      expect(k.value).to eq(1.0)
    end

    # (the second review, finding 21: the last press was kept per switch,
    # so a second switch's press in the same block read the knob, which
    # the first hadn't reached yet, and flipped it the same way)
    it 'flips a knob twice when two switches bound to it are pressed in one block' do
      prof = controls::Profile.kronos
      s = new_session
      k = s.knob(:"t/sw", 0.0, range: 0.0..1.0, smooth: 0)
      s.controls.device('KRONOS', profile: prof)
      a = prof.control(:switch9).address
      b = controls::Address.from(cc: 20, channel: 1)
      s.assign(:"t/sw", a, input: 'KRONOS', button: :toggle)
      s.assign(:"t/sw", b, input: 'pads', button: :toggle)
      s.midi_in('KRONOS').input = device_input(press(a, 0.21, 0.61))
      s.midi_in('pads').input = device_input(press(b, 0.6105))
      render(s, 14400) # 0.3 s: one press
      expect(k.value).to eq(1.0)
      render(s, 19200) # 0.7 s: one press on each switch, in one block
      expect(k.value).to eq(1.0)
    end
  end

  describe 'learn, unlearn, and the journal' do
    it 'learns on the default input, names the binding in the :cc journal entry, and unlearn forgets it and the knob\'s cc:' do
      s = new_session
      k = s.knob(:cut, 0.5, smooth: 0, takeover: :jump, cc: 20)
      s.learn(:cut)
      sweep = (0..10).map { |i| ev.cc_raw(74, 10 * i, time: Rational(i, 100)) }
      s.midi_in.input = device_input(*sweep)
      render(s, 96000)
      expect(s.controls.binding(:cut).to_ruby).to eq('assign :cut, cc: 74, channel: 1')
      expect(k.value).to be_within(1e-6).of(100 / 127.0)
      entry = s.journal.changes.find { |e| e.kind == :cc }
      expect(entry.subject).to eq(:cut)
      expect(s.knob_info[:cut]).to include('cc74', 'cc20')
      s.unlearn(:cut)
      render(s, 1600)
      expect(s.controls.bindings).to eq([])
      expect(k.cc).to be_nil
    end

    # (knobs-fixes-1, his note 6: the sound pane's l key started `learn
    # :"lead/env/attack"`, which waited unseen and bound a KRONOS slider
    # moved 44 s later: "env attack seemed to auto-bind")
    it 'stops a learn nothing took within LEARN_WAIT seconds of frames, saying so, and binds nothing after' do
      s = new_session
      said = []
      s.define_singleton_method(:controls_say) { |t| said << t }
      expect(MB::Sound::Controls::Layer::LEARN_WAIT).to eq(30)
      stub_const('MB::Sound::Controls::Layer::LEARN_WAIT', 2) # (the wait, short enough to render)
      wait = MB::Sound::Controls::Layer::LEARN_WAIT
      s.knob(:cut, 0.5, smooth: 0)
      s.learn(:cut)
      s.midi_in.input = device_input(ev.cc_raw(74, 100, time: Rational(wait + 2)))
      render(s, ((wait + 1) * 48000).round)
      expect(s.controls.learning).to be_nil
      expect(said.grep(/learn :cut: no panel control moved within #{wait} s, so it stopped/).length).to eq(1)
      render(s, 2 * 48000)
      expect(s.controls.binding(:cut)).to be_nil # (the slider moved after the wait binds nothing)

      t = new_session
      t.knob(:cut, 0.5, smooth: 0)
      t.learn(:cut)
      t.midi_in.input = device_input(ev.cc_raw(74, 100, time: Rational(wait - 1)))
      render(t, ((wait + 1) * 48000).round)
      expect(t.controls.binding(:cut).to_ruby).to eq('assign :cut, cc: 74, channel: 1') # (within the wait: learned)
    end

    it 'shows the learn waiting on the status row (the transport pane)' do
      draw = ->(**f) {
        grid = MB::Term::Cells.new(100, 1)
        MB::Sound::UI::Panes::Transport.new.draw(MB::Sound::UI::Canvas.new(grid, 0, 0, 100, 1), MB::Sound::UI::Snapshot.fake(**f), {})
        grid.to_text(:none).lines.first.to_s
      }
      expect(draw.(learning: :"lead/env/attack")).to include('learning lead/env/attack')
      expect(draw.()).not_to include('learning')
      s = new_session
      s.knob(:cut, 0.5)
      s.learn(:cut)
      render(s, 1600)
      expect(s.controls.learning).to eq(:cut) # (what the snapshot reads)
    end
  end

  describe 'set documents' do
    it 'save the set bindings as assign lines and load them back, the device giving them its controls when it comes' do
      s = new_session
      text = MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:pad, MB::Sound.seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.tape_pad)
        s.controls.device('KRONOS', profile: kronos)
        s.assign(:"pad/cutoff", kronos.control(:knob3).address, input: 'KRONOS')
        s.assign(:"pad/attack", cc: 7, channel: 2)
        MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s
      }
      expect(text).to include("assign :\"pad/cutoff\", cc: 79, input: \"KRONOS\"\n", "assign :\"pad/attack\", cc: 7, channel: 2\n")

      t = new_session
      MB::Sound::Session.with_context(session: t) { MB::Sound::GraphIO.load(text, session: t) }
      b = t.controls.binding(:"pad/cutoff")
      expect([b.device, b.address.to_ruby, b.control, b.takeover]).to eq(['KRONOS', 'cc: 79', nil, nil])
      t.controls.device('KRONOS', profile: kronos)
      b = t.controls.binding(:"pad/cutoff")
      expect([b.control.id, b.takeover]).to eq([:knob3, :pickup])
      expect(t.controls.binding(:"pad/attack").to_ruby).to eq('assign :"pad/attack", cc: 7, channel: 2')
    end
  end

  # (knob-cost-1: 2,000 moves a second took a third longer since live knobs M5,
  # and 21 objects each)
  describe 'what a move costs' do
    it 'makes nothing once a move like it has landed, by its column, a line, and its own cc' do
      reason = AllocationBudget.unmeasurable and skip(reason)
      s = new_session
      k = kronos
      8.times { |i| s.knob(:"lead/p#{i}", 0.5, smooth: 0) }
      s.knob(:"o/x", 0.5, smooth: 0)
      s.knob(:"o/y", 0.5, smooth: 0, cc: 119)
      s.controls.device('KRONOS', profile: k, follow: :lead)
      s.assign(:"o/x", k.control(:knob5).address, input: 'KRONOS')
      render(s, 1600)
      sends = {
        k.control(:slider1).address => :"lead/p0",
        k.control(:knob5).address => :"o/x",
        controls::Address.new(kind: :cc, number: 119, channel: 1) => :"o/y",
      }
      s.controls.instance_variable_set(:@dispatching, true) # (as in a span)
      sends.each do |a, target|
        e = sent(a, 0.5, 0).first
        name = 'KRONOS' unless target == :"o/y" # (its cc comes on the default input)
        d = s.controls.devices[name]
        one = ->(_ = nil) { s.controls.send(:event, d, name, e, s.frame, nil) }
        waiting = s.knob_named(target).instance_variable_get(:@pending)
        expect(&one).to change(waiting, :length).by(1), a.label
        render(s, 800)
        10.times(&one) # (a busy block's)
        render(s, 800)
        expect(AllocationBudget.objects_per_call(calls: 9, warm: 1, &one)).to be <= AllocationBudget::PER_CALL_MARGIN, a.label
        render(s, 800)
      end
    end

    it 'gives one Address for each address, on its own channel' do
      a = controls::Address.new(kind: :cc, number: 7, channel: 2)
      seen = [a, a.with(channel: 3), a.with(number: 8), controls::Address.new(kind: :note, number: 7, channel: 2),
              controls::Address.new(kind: :bend, channel: 1), controls::Address.new(kind: :pressure, channel: 1)]
             .map { |x| [x, controls::Address.of(sent(x, 0.5, 0).first)] }
      seen.each { |x, got| expect(got).to eq(x) }
      expect(controls::Address.of(sent(a, 0.9, 1).first)).to equal(seen[0][1])
      expect(a.key).to eq([:cc, 7])
      expect(a.with(number: 8).key).to eq([:cc, 8])
      # (a take from when channels counted from 0 counts so, before and after)
      e = sent(a, 0.5, 0).first
      old = MB::Sound::MIDI::Channel.zero_based { controls::Address.of(e) }
      expect(old).to eq(MB::Sound::MIDI::Channel.zero_based { controls::Address.new(kind: :cc, number: 7, channel: 2) })
      expect(controls::Address.of(e)).to eq(a)
    end

    it 'looks for the knobs with a cc of their own once a landing, not once a cell' do
      s = new_session
      s.knob(:cut, 0.5, cc: 20)
      s.knob(:"t/x", 0.5, cc: 21)
      names = -> { s.controls.send(:sound_list).map(&:name) }
      expect(names.()).to eq(%i[cut t/x])
      expect(s).not_to receive(:controller_knobs)
      s.knobs_changed!
      names.()
      RSpec::Mocks.space.proxy_for(s).reset
      s.knob(:res, 0.5, cc: 22)
      expect(names.()).to eq(%i[cut t/x res])
      s.drop_knobs([:cut])
      expect(names.()).to eq(%i[t/x res])
      s.knob_named(:res).cc = nil
      expect(names.()).to eq(%i[t/x])
    end

    it 'has the knobs with a cc that a list of all has, a sound\'s before the Session\'s own' do
      s = new_session
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.acid)
        MB::Sound.bg(:lead, on: :now)
        render(s, 1600)
        s.knob_named(:"lead/cutoff").cc = 30
        s.knob(:loose, 0.1, cc: 31)
        all = -> { s.heard_view { s.knobs }.values.select(&:cc).map(&:name) }
        expect(s.controller_knobs.map(&:name)).to eq(all.()).and(contain_exactly(:"lead/cutoff", :loose))
        MB::Sound.track(:lead, MB::Sound::L.inst.house_bass) # (waits for its bar)
        expect(s.controller_knobs.map(&:name)).to eq(all.())
        render(s, 48000 * 3)
        expect(s.controller_knobs.map(&:name)).to eq(all.())
      }
    end

    it 'moves the same of two knobs on one cc where a sound hides a knob of the Session\'s own' do
      s = new_session
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:a, MB::Sound.seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.house_bass)
        s.knob(:"a/env_mod", 0.2)
        s.knob(:z, 0.5, cc: 30)
        MB::Sound.track(:a, MB::Sound::L.inst.acid)
        MB::Sound.bg(:a, on: :now)
        render(s, 1600)
        k = s.knob_named(:"a/env_mod")
        expect(k.sound).not_to be_nil
        expect(k.serial).to be > s.knob_named(:z).serial
        k.cc = 30
        expect(s.controller_knobs.map(&:name)).to eq(%i[a/env_mod z])
        expect(s.controller_knobs).to eq(s.heard_view { s.knobs }.values.select(&:cc))
      }
    end
  end
end
