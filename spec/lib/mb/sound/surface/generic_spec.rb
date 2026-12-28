require_relative '../../../../support/surface_side'
require_relative '../../../../support/fake_surface'

# A learned controller (surface-5) on synthetic devices: what plain MIDI
# controllers send (7-bit controllers, 14-bit pairs, NRPNs, notes, the
# pitch bend), learned in order, then the three default focuses on it
# with the model and the mapping as they are.
RSpec.describe(MB::Sound::Surface::Generic) do
  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:profile) { described_class.new(name: 'synthetic controller') }
  let(:model) { MB::Sound::Surface::Model.new(profile.controls, shift: profile.shift, quiet: profile.quiet, guard: profile.guard, clock: clock) }
  let(:decoder) { MB::Sound::MIDI::ParamDecoder.new(**profile.decoder_options).tap { |d| profile.decoder = d } } # (as the link makes it)
  let(:said) { [] }

  # What the link does with a message (Link#take's event path).
  def send_bytes(*bytes, dt: 0.003)
    now[0] += dt
    t = now[0]
    events = MB::Sound::MIDI::Event.parse_all(bytes.flatten.pack('C*'), time: Rational((t * 1_000_000).round, 1_000_000))
    out = decoder.decode(events, Rational((t * 1_000_000).round, 1_000_000))
    out.each do |e|
      next if e.type == :cc && decoder.claims?(e.channel, e.note)
      next if profile.drop?(e)

      r = profile.decode(e)
      r ? model.input(r[0], r[1], r[2], raw: r[3], time: t) : model.input(nil, :stray, e.bytes, raw: e.type, time: t)
    end
    model.tick(t)
  end

  def fader_cc(n, v, ch: 0) = send_bytes([0xB0 | ch, n, v])
  def note(n, on, ch: 0) = send_bytes([(on ? 0x90 : 0x80) | ch, n, on ? 127 : 0])

  # A 14-bit pair: CC n then n + 32, as a scanning controller sends them.
  def pair(n, v14) = send_bytes([0xB0, n, v14 >> 7, 0xB0, n + 32, v14 & 127])

  def nrpn(num, v14) = send_bytes([0xB0, 99, num >> 7, 0xB0, 98, num & 127, 0xB0, 6, v14 >> 7, 0xB0, 38, v14 & 127])

  it 'learns the controls in order from what each sends, skipping repeats, releases, and what the device lacks' do
    events = []
    model.on_event { |e| events << e }
    expect(profile.learn(out: ->(t) { said << t })).to eq(:fader1)
    3.times { |i| fader_cc(7, 10 + i) }   # fader 1: CC 7 (still moving: once)
    pair(1, 4000)                          # fader 2: a 14-bit pair, by its high half (its low half never a control)
    pair(1, 4100)
    send_bytes([0xE0, 0, 64])              # fader 3: the pitch bend
    profile.learn_skip                     # (no fader 4..8)
    4.times { profile.learn_skip }
    nrpn(300, 9000)                        # encoder 1: NRPN 300
    7.times { profile.learn_skip }
    note(36, true)                         # upper 1: note 36
    note(36, false)
    fader_cc(7, 90)                        # (fader 1 again: bound already)
    note(37, true)                         # upper 2
    expect(profile.learning).to eq(:upper3)
    profile.learn_done
    expect(profile.learning).to be_nil
    expect(events.reject { |e| e.type == :stray }).to eq([]) # (learning moves nothing)

    expect(profile.map).to eq(
      [:cc, 0, 7] => :fader1, [:cc, 0, 1] => :fader2, [:bend, 0, nil] => :fader3, [:nrpn, 0, 300] => :encoder1,
      [:note, 0, 36] => :upper1, [:note, 0, 37] => :upper2
    )
    expect(said.first(3)).to eq(['surface: learning: fader 1 (surface.learn :skip, :done)', 'surface: fader 1: CC 7 on channel 1', 'surface: now: fader 2 (surface.learn :skip, :done)'])
    expect(said.last).to eq('surface: learned 6 controls (surface.save_learned :name keeps them)')

    events.clear
    stray = model.counts[:stray] # (what learning read: stray to the model)
    # (a hand: one control at a time, never four within the model's BURST_WINDOW)
    now[0] += 1
    fader_cc(7, 127)
    now[0] += 0.1
    pair(1, 16_383)
    now[0] += 0.1
    send_bytes([0xE0, 0, 0])
    now[0] += 0.1
    nrpn(300, 8192)
    note(36, true)
    note(36, false)
    fader_cc(40, 5) # (unlearned: stray)
    moves = events.select { |e| e.type == :move }.to_h { |e| [e.control.id, e.value.round(4)] }
    expect(moves).to eq(fader1: 1.0, fader2: 1.0, fader3: 0.0, encoder1: 0.5) # (fader 2: 127 / 127)
    expect(events.select { |e| %i[press release].include?(e.type) }.map { |e| [e.type, e.control.id] }).to eq([%i[press upper1], %i[release upper1]])
    expect(model.counts[:stray]).to eq(stray + 1)
  end

  it 'reads a 14-bit controller pair at 7 bits until the decoder has seen it is one, then at 14' do
    events = []
    model.on_event { |e| events << e }
    profile.bind(:fader1, [:cc, 0, 1])
    pair(1, 4000)
    first = events.select { |e| e.type == :move }.map { |e| e.value.round(6) }
    expect(first).to eq([(4000 >> 7) / 127.0].map { |v| v.round(6) }) # (its high half alone so far)
    # (the high half re-sent beside a changed low half: the decoder's evidence of a pair)
    pair(1, 4001)
    pair(1, 4002)
    events.clear
    now[0] += 1
    pair(1, 9000)
    moves = events.select { |e| e.type == :move }
    expect(moves.map { |e| e.value.round(6) }).to eq([(9000 / 16_383.0).round(6)])
    expect(model.counts[:stray]).to eq(0)
  end

  it 'reads Data Increment and Decrement as steps of its 7-bit size' do
    events = []
    model.on_event { |e| events << e }
    profile.bind(:encoder1, [:nrpn, 0, 300])
    send_bytes([0xB0, 99, 2, 0xB0, 98, 44, 0xB0, 96, 1, 0xB0, 96, 1, 0xB0, 97, 1])
    expect(events.map { |e| [e.type, e.control.id, e.value] }).to eq([[:step, :encoder1, 1], [:step, :encoder1, 1], [:step, :encoder1, -1]])
  end

  it 'reads and writes its learned controls as Ruby data, never run' do
    profile.bind(:fader1, [:cc, 0, 7]).bind(:upper1, [:note, 9, 36]).bind(:encoder2, [:nrpn, 1, 300]).bind(:fader3, [:bend, 0, nil])
    text = profile.to_ruby
    expect(text).to eq(<<~RUBY)
      controller "synthetic controller"
      control :fader1, cc: 7, channel: 1
      control :fader3, bend: true, channel: 1
      control :encoder2, nrpn: 300, channel: 2
      control :upper1, note: 36, channel: 10
    RUBY
    back = described_class.parse(text)
    expect(back.map).to eq(profile.map)
    expect(back.name).to eq('synthetic controller')
    expect(described_class.parse("controller 'x', echo: true\ncontrol :fader1, cc14: 3\n").map).to eq([:cc, 0, 3] => :fader1)
    expect { described_class.parse("control :fader1, cc: 7, channel: 17\n") }.to raise_error(MB::Term::DataFile::LoadError, /MIDI channels are 1 to 16/)
    expect { described_class.parse("control :fader1, sysex: 7\n") }.to raise_error(MB::Term::DataFile::LoadError, /takes one of cc:/)
    expect { described_class.parse("system 'true'\n") }.to raise_error(MB::Term::DataFile::LoadError, /system/)
    expect { profile.bind(:fader9, [:cc, 0, 1]) }.to raise_error(ArgumentError, /no control :fader9/)
  end

  it 'echoes values and lights in the form each control sends only when asked to' do
    out = []
    fb = MB::Sound::MIDI::Feedback.new(Struct.new(:out) { def write(b) = out << b.to_a }.new(out), clock: -> { now[0] += 1 })
    profile.bind(:encoder1, [:cc, 2, 20]).bind(:upper1, [:note, 2, 36])
    profile.transmit(fb, profile.control(:encoder1), :value, 0.5)
    fb.flush
    expect(out).to eq([])
    echo = described_class.new(map: profile.map, echo: true)
    expect(echo.control(:encoder1).ring).to eq(true)
    echo.transmit(fb, echo.control(:encoder1), :value, 0.5)
    echo.transmit(fb, echo.control(:upper1), :led, true)
    fb.flush
    expect(out).to contain_exactly([0xB2, 20, 64], [0x92, 36, 127])
  end

  context 'with the default focuses' do
    let(:side) { TracksMapperSpec::Side.new }
    let(:mapper) { MB::Sound::Surface::Mapper.new(model, side, track: :bass, worker: false, clock: clock) }

    before do
      {
        fader1: [:cc, 0, 0], fader2: [:cc, 0, 1], encoder1: [:cc, 0, 16], encoder2: [:cc, 0, 17],
        upper1: [:note, 0, 32], lower1: [:note, 0, 48], page2: [:note, 0, 61], user1: [:note, 0, 70], user2: [:note, 0, 71],
        user4: [:note, 0, 73], user3: [:note, 0, 72],
      }.each { |id, k| profile.bind(id, k) }
      mapper
    end

    def tick(dt = 0.01)
      now[0] += dt
      model.tick(now[0])
      mapper.tick(now[0])
    end

    def push(n, shift: false)
      note(73, true) if shift
      note(n, true)
      note(n, false)
      note(73, false) if shift
      tick
    end

    it 'runs DESIGN, PERFORM, and MIX on a controller without motors or lights' do
      # DESIGN: fader 1 jumps its param to where the hand put it
      fader_cc(0, 127)
      tick(0.7)
      expect(side.calls).to include([:preview, :"bass/p1", 1.0], [:commit, :"bass/p1"])
      push(61) # (page 2)
      expect(mapper.page_index).to eq(1)

      push(71) # (the focus keys: on to PERFORM)
      expect(mapper.focus.name).to eq(:perform)
      fader_cc(1, 100)
      tick(0.7)
      expect(side.calls.select { |c| c[1] == :"bass/level" }.first).to eq([:preview, :"bass/level", 0.787])
      push(48) # (lower 1: mute the bank's first track)
      expect(side.lines.last).to eq('mute :drums')

      push(71) # (on to MIX)
      expect(mapper.focus.name).to eq(:mix)
      push(32) # (upper 1: cue)
      expect(side.lines.last).to eq('cue :drums')
      push(72) # (PLAY)
      expect(side.lines.last).to eq('start')
      expect(model.counts[:stray]).to eq(0)
    end
  end

  context 'on a link' do
    before(:context) { @jack_error = JackDummy.start(period: 64) }
    after(:context) { JackDummy.stop }
    around(:each) do |ex|
      saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
      ENV['JACK_CLIENT_NAME'] = 'mbspec_generic'
      ex.run
    ensure
      saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    end
    before(:each) do
      skip @jack_error if @jack_error
      @device = FakeSurface.new('mbspec_controller')
    end
    after(:each) do
      MB::Sound::SurfaceMethods.reset
      @device&.close
      MB::Sound::Jack.close
    end

    it 'connects by name with profile: :generic, learns through the console, and keeps what it learned' do
      ENV['MB_SOUND_UI_DIR'] = File.dirname(tmp_path('ui/x'))
      s = MB::Sound.surface('mbspec_controller', api: :jack, profile: :generic)
      expect(s.status).to include('MIDI controller: 0 learned controls')
      expect(s.learn).to eq(:fader1)
      @device.out.write([0xB0, 7, 100])
      wait_until!('fader 1', poll: 0.005) { s.profile.learning == :fader2 }
      s.learn(:done)
      path = s.save_learned(:mine)
      expect(File.read(path)).to include("control :fader1, cc: 7, channel: 1\n")
      # (fit-keep-1: a file that can't be read is never written over)
      text = File.read(path)
      ["#{text}(((", text[0, text.rindex(',') + 1], "#{text}hologram :x\n"].each do |bad|
        File.write(path, bad)
        expect { s.save_learned(:mine) }.to raise_error(ArgumentError, /#{Regexp.escape(path)} can't be read, so nothing was written: line \d+: /)
        expect(File.read(path)).to eq(bad)
      end
      File.write(path, text)
      s.save_learned(:mine)
      s.off

      s = MB::Sound.surface('mbspec_controller', api: :jack, profile: :generic, learned: :mine)
      wait_until!('the mapper', poll: 0.005) { s.mapper }
      @device.out.write([0xB0, 7, 64])
      wait_until!('the move', poll: 0.005) { (s.model.value(:fader1).to_f - 64 / 127.0).abs < 1e-9 }
      expect(@device.received).to eq([]) # (no echo: nothing sent)
      expect { MB::Sound.surface('mbspec_controller', api: :jack, profile: :generic, learned: :other) }
        .to raise_error(ArgumentError, /no learned controller :other \(saved: :mine\)/)
    end
  end
end
