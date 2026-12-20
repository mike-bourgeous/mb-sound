# Live knobs M2's flags as checks (plan.md section 5, M2: "an event
# reaching two bindings; a knob jumping without pickup; two devices' motors
# fighting; an event later than one block; a KRONOS control the roles can't
# hold"), written before the controller layer was built.  A failure here
# stops the milestone: write down the assumption it breaks and report.
RSpec.describe('live knobs M2 flags') do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:controls) { MB::Sound::Controls }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def new_session(buffer_size: 800)
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 1, buffer_size: buffer_size, realtime: false, raise_errors: true).tap { |s|
      sessions << s
      s.add(0.constant, name: :clock, on: :now)
    }
  end

  # Raw events for +address+ at +value+ (0..1) at +time+ seconds, as the
  # device sends them (an NRPN as its four controllers).
  def sent(address, value, time)
    address.messages(value).map { |bytes| ev.parse(bytes, time: time.to_r) }
  end

  # A stand-in for a device's input: events at stream times in seconds.
  def device_input(*events)
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.flatten))
  end

  def render(session, frames, sizes = [800])
    out = []
    left = frames
    sizes.cycle do |n|
      break if left <= 0
      n = [n, left].min
      out << session.process_buffer(n)[0].dup
      left -= n
    end
    SpecBuffers.join(out)
  end

  def kronos = controls::Profile.kronos

  def values(session, *names) = names.to_h { |n| [n, session.knobs[n].value] }

  # A device with a motor fader on NRPN 129 (channel 16) that echoes: what
  # the layer sends it is kept in #sent.
  class EchoOutput
    attr_reader :sent
    def initialize = @sent = []
    def write(bytes) = @sent << bytes.dup
  end

  def motor_profile(name)
    c = controls::Control.new(id: :fader1, role: :panel, kind: :fader, motor: true,
                              address: controls::Address.new(kind: :nrpn, number: 129, channel: 16))
    controls::Profile.new(name: name, controls: [c])
  end

  it 'flag 1: one event reaches one binding (set over sound over profile)' do
    s = new_session
    slider = kronos.control(:slider1)
    expect(slider.role).to eq(:panel)
    a = s.knob(:"lead/a", 0.5, smooth: 0)      # the profile's slot 0 on :lead (slider 1)
    b = s.knob(:"lead/b", 0.5, smooth: 0)      # the sound's: cc: slider 1's address
    c = s.knob(:"pad/c", 0.5, smooth: 0)       # the set's: assigned to slider 1 on the KRONOS
    s.bind_cc(:"lead/b", slider.address.number)
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    s.assign(:"pad/c", slider.address, input: 'KRONOS')

    input = s.midi_in('KRONOS')
    # (sweeps across 0.5, where every knob is: a control without a motor
    # picks a value up)
    sweep = ->(t, to) { [0.4, 0.6, to].each_with_index.map { |v, i| sent(slider.address, v, t + i * 0.01) } }
    input.input = device_input(sweep.(0.01, 0.9), sweep.(0.5, 0.8), sweep.(1.0, 0.7))
    before = values(s, :"lead/a", :"lead/b", :"pad/c")
    render(s, 4800 * 2)
    moved = values(s, :"lead/a", :"lead/b", :"pad/c").reject { |k, v| v == before[k] }.keys
    expect(moved).to eq([:"pad/c"])

    s.unassign(:"pad/c")
    before = values(s, :"lead/a", :"lead/b", :"pad/c")
    render(s, 24000 - 9600) # (to 0.5 s: the second move)
    render(s, 4800)
    moved = values(s, :"lead/a", :"lead/b", :"pad/c").reject { |k, v| v == before[k] }.keys
    expect(moved).to eq([:"lead/b"])

    s.unlearn(:"lead/b")
    before = values(s, :"lead/a", :"lead/b", :"pad/c")
    render(s, 48000 - 28800 + 4800)
    moved = values(s, :"lead/a", :"lead/b", :"pad/c").reject { |k, v| v == before[k] }.keys
    expect(moved).to eq([:"lead/a"])
    expect(a.value).to be_within(1 / 127.0).of(0.7)
    expect(b.value).to be_within(1 / 127.0).of(0.8) # (the sound's took the second move, nothing since)
    expect(c.value).to be_within(1 / 127.0).of(0.9) # (the set's took the first)
  end

  it 'flag 2: a control without a motor never jumps the value: it picks it up, and again after another hand moved it' do
    s = new_session
    knob = kronos.control(:knob1)
    expect(knob.motor).to be(false)
    k = s.knob(:"lead/a", 0.5, smooth: 0, takeover: :jump) # (the control's pickup wins over the knob's own takeover)
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    slot = s.controls.slot_of('KRONOS', :knob1)
    expect(slot).to eq(:"lead/a")

    seq = [[0.1, 0.01], [0.2, 0.05], [0.45, 0.1], [0.55, 0.15], [0.6, 0.18]]
    s.midi_in('KRONOS').input = device_input(*seq.map { |v, t| sent(knob.address, v, t) }, sent(knob.address, 0.3, 0.6), sent(knob.address, 0.15, 0.7), sent(knob.address, 0.1, 0.8))
    render(s, 4800 * 2) # (to 0.2 s: 0.1, 0.2, 0.45 left it; 0.55 crossed)
    expect(k.value).to be_within(1 / 127.0).of(0.6)
    render(s, 4800 * 2) # (0.4 s)
    s.turn(:"lead/a", 0.2) # (another hand)
    render(s, 4800 * 6) # (1 s: 0.3 doesn't take it; 0.15 crossed 0.2; then 0.1)
    expect(k.value).to be_within(1 / 127.0).of(0.1)
  end

  it 'flag 2b: no value lands before pickup (every rendered value of the knob was a turn or a value past the crossing)' do
    s = new_session(buffer_size: 64)
    knob = kronos.control(:knob2)
    k = s.knob(:"lead/a", 0.5, smooth: 0)
    s.knob(:"lead/b", 0.25, smooth: 0)
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    expect(s.controls.slot_of('KRONOS', :knob2)).to eq(:"lead/b")
    s.midi_in('KRONOS').input = device_input(sent(knob.address, 0.9, 0.01), sent(knob.address, 0.8, 0.02), sent(knob.address, 0.3, 0.03), sent(knob.address, 0.2, 0.04))
    render(s, 4800, [64])
    b = s.knobs[:"lead/b"]
    expect(b.value).to be_within(1 / 127.0).of(0.2)
    expect(k.value).to eq(0.5)
  end

  it 'flag 3: two motor devices on one parameter never fight: each gets the other hand\'s value once, never its own back, and an echo is not a move' do
    s = new_session
    k = s.knob(:"lead/a", 0.5, smooth: 0)
    oa = EchoOutput.new
    ob = EchoOutput.new
    pa = motor_profile('A')
    pb = motor_profile('B')
    s.controls.device('A', profile: pa, output: oa)
    s.controls.device('B', profile: pb, output: ob)
    addr = pa.control(:fader1).address
    s.assign(:"lead/a", addr, input: 'A')
    s.assign(:"lead/a", addr, input: 'B')
    expect(s.controls.bindings.count { |bd| bd.target == :"lead/a" }).to eq(2)

    s.midi_in('A').input = device_input(sent(addr, 0.25, 0.01), sent(addr, 0.3, 0.02))
    # B's motor echoes the value it is sent at 0.15 s (a fader reporting
    # where its motor took it), then a hand on B moves it at 0.4 s
    s.midi_in('B').input = device_input(sent(addr, 0.3, 0.15), sent(addr, 0.75, 0.4))
    render(s, 4800)          # 0.1 s
    s.controls.feedback!     # (the feedback poll)
    expect(oa.sent).to eq([]) # (A moved it: nothing goes back to A)
    expect(ob.sent).to eq(addr.messages(0.3))
    render(s, 4800 * 2)      # 0.3 s: B's echo came in
    s.controls.feedback!
    expect(oa.sent).to eq([]) # (an echo is not a move: A isn't driven by B's report of A's value)
    expect(k.value).to be_within(1e-3).of(0.3)
    render(s, 4800 * 2)      # 0.5 s: the hand on B
    s.controls.feedback!
    expect(oa.sent).to eq(addr.messages(0.75))
    expect(ob.sent).to eq(addr.messages(0.3)) # (never its own move back)
    expect(k.value).to be_within(1e-3).of(0.75)
  end

  it 'flag 4: a controller move lands on its own frame in the span it arrived in, at any buffer size' do
    knob = kronos.control(:slider3)
    results = [[800], [367, 368], [64], [1001, 13]].map { |sizes|
      s = new_session(buffer_size: sizes.max)
      k = s.knob(:"lead/c", 0.5, smooth: 0, takeover: :jump)
      s.knob(:"lead/a", 0.5)
      s.knob(:"lead/b", 0.5)
      s.controls.device('KRONOS', profile: kronos, follow: :lead)
      s.assign(:"lead/c", knob.address, input: 'KRONOS')
      s.controls.binding(:"lead/c").takeover = :jump
      s.midi_in('KRONOS').input = device_input(sent(knob.address, 13 / 127.0, 0.0101), sent(knob.address, 100 / 127.0, 0.0789))
      s.add(k * 1, name: :x, on: :now)
      render(s, 9600, sizes)
    }
    results.each { |d| expect(d).to eq(results[0]) }
    d = results[0].to_a
    edges = (1...d.length).select { |i| d[i] != d[i - 1] }
    expect(edges).to eq([(0.0101 * 48000).floor, (0.0789 * 48000).floor])
  end

  it 'flag 4b: dispatching a busy span costs well under a block' do
    s = new_session(buffer_size: 256)
    40.times { |i| s.knob(:"lead/p#{i}", 0.5, smooth: 0) }
    200.times { |i| s.knob(:"other/p#{i}", 0.5) }
    s.controls.device('KRONOS', profile: kronos, follow: :lead)
    s.assign(:"other/p3", kronos.control(:knob5).address, input: 'KRONOS')
    moves = (0...2000).flat_map { |i|
      c = kronos.control(%i[slider1 slider2 knob1 knob5][i % 4])
      sent(c.address, (i % 127) / 127.0, i * 0.0005)
    }
    s.midi_in('KRONOS').input = device_input(moves)
    spent = [0.0]
    layer = s.controls
    layer.singleton_class.prepend(Module.new {
      define_method(:dispatch) { |*a| t = MB::U.clock_now; super(*a).tap { spent[0] += MB::U.clock_now - t } }
    })
    render(s, 48000, [256])
    per_block = spent[0] / (48000 / 256.0)
    # (one block at 256 frames is 5.3 ms; 2000 moves a second, about 11 a
    # block, cost the layer under a tenth of it)
    expect(per_block).to be < 0.0053 / 10
    expect(s.knobs[:"other/p3"].value).not_to eq(0.5)
  end

  it 'flag 5: every KRONOS and BCF2000 control has a role and an address the layer holds' do
    [controls::Profile.kronos, controls::Profile.kronos_127, controls::Profile.bcf2000].each do |profile|
      expect(profile.controls).not_to be_empty
      # (one move turns one thing: no two controls on one address; a
      # device control on another's address is unassigned, with why)
      shared = profile.controls.group_by { |c| [c.address.key, c.address.channel] }.select { |_, cs| cs.length > 1 }
      expect(shared.values.map { |cs| cs.map(&:id) }).to eq([]), "#{profile.name}: controls sharing an address"
      profile.controls.each do |c|
        expect(%i[play panel]).to include(c.role), "#{profile.name} #{c.id}: role #{c.role.inspect}"
        expect(c.address).to be_a(controls::Address), "#{profile.name} #{c.id}: no address"

        s = new_session
        target = s.knob(:"t/x", 0.5, smooth: 0, takeover: :jump)
        s.controls.device(profile.name, profile: profile, follow: :t)
        played = []
        s.add_tap { played.concat(s.midi_in(profile.name).span.events.map(&:event)) if s.midi_in(profile.name).span }
        if c.role == :panel
          s.learn(:"t/x")
          # (a sweep across the knob's 0.5: without a motor it is picked up;
          # a button pressed and released)
          a, b = c.button ? [1.0, 0.0] : [0.4, 0.6]
          s.midi_in(profile.name).input = device_input(sent(c.address, a, 0.01), sent(c.address, b, 0.02))
          render(s, 4800)
          bd = s.controls.binding(:"t/x")
          expect(bd&.address).to eq(c.address), "#{profile.name} #{c.id}: learn took #{bd&.address.inspect}"
          expect(target.value).not_to eq(0.5), "#{profile.name} #{c.id}: a learned move didn't reach its target"
        else
          s.learn(:"t/x")
          s.midi_in(profile.name).input = device_input(sent(c.address, 0.6, 0.01))
          render(s, 4800)
          expect(s.controls.binding(:"t/x")).to be_nil, "#{profile.name} #{c.id}: a play control was learned"
          expect(target.value).to eq(0.5)
          expect(played).not_to be_empty, "#{profile.name} #{c.id}: the play control's events didn't reach the input's taps"
          expect(profile.control_for(played.last, nil)&.id).to eq(c.id)
        end
      end
    end
  end
end
