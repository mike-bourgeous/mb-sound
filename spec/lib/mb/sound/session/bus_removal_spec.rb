# Taking sends and buses out: console `unfeed` and `unbus` (the maintainer,
# 2026-12-23: he tried `unfeed :pad`, `unbus :echo`, `bus :echo, nil`, and
# `untrack :echo`).
RSpec.describe(MB::Sound::Session::BusRemoval, :aggregate_failures) do
  let(:s) do
    MB::Sound.rewind
    MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
  end

  after do
    s.close
    MB::Sound.rewind
  end

  def run(frames, size: 800) = SpecBuffers.join((frames / size).times.map { s.process_buffer(size)[0].dup })
  def line(&block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
  def last(data) = data[-1].to_f.round(5)

  # What the set holds of its buses, and what each name's rows are.
  def state = [s.bus_names, s.bus_definitions.keys, s.route_definitions, s.bus_sends, s.names.kind(:echo), s.knobs.keys.sort]

  # :pad (1) and :lead (2) send to :echo, :hat (4) plays into it, :pre (8) is
  # a bus that sends to it; :echo (x 0.5) plays into :verb (x 0.1), and sends
  # there too.
  def build
    line do
      bus(:verb) { |x| x * 0.1 }
      bus(:echo, to: :verb) { |x| x * 0.5 }
      bus(:pre) { |x| x * 1 }
    end
    s.add(1.constant, name: :pad, send: { echo: 1.0, verb: 1.0 })
    s.add(2.constant, name: :lead, pre_send: { echo: 0.5 })
    s.add(4.constant, name: :hat, to: :echo)
    s.add(8.constant, name: :before, to: :pre)
    line { feed :pre, :echo, 0.25; feed :echo, :verb, 0.5 }
    run(4800)
  end

  it 'takes a bus out with what feeds it, its own sends, and its name; one undo brings all of it back, redo! takes it again' do
    build
    was = state
    full = last(run(800))
    #    the players and :pre   + (:pad's verb send + the echo, whole and half) x 0.1
    expect(full).to be_within(1e-4).of(1 + 2 + 8 + 0.1 * (1 + (1 + 1 + 4 + 2) * 0.5 * 1.5))
    expect(line { unbus :echo }.kind).to eq(:unbus)
    expect(s.bus_names).to eq(%i[verb pre])
    expect(s.bus_definitions.keys).to eq(%i[verb pre])
    expect(s.names.kind(:echo)).to be_nil
    expect(s.route_definitions).to eq(pad: { to: nil, send: { verb: 1.0 } }, lead: { to: nil, send: {} }, hat: { to: :verb, send: {} }, before: { to: :pre, send: {} })
    expect(s.bus_sends).to eq({})
    expect(last(run(4800))).to be_within(1e-4).of(1 + 2 + 8 + 0.1 * (1 + 4))
    expect(s.instance_variable_get(:@leaving_buses)).to eq([])
    expect(s.knobs.keys.grep(/echo/)).to eq([])

    expect(s.undo.length).to eq(1)
    expect(s.bus_definitions.keys).to contain_exactly(:verb, :echo, :pre) # (a save before its bar)
    run(96000 + 4800)
    expect(s.bus_names).to eq(%i[verb echo pre])
    expect(state).to eq(was)
    expect(last(run(800))).to be_within(1e-4).of(full)

    s.redo(on: :now)
    expect(last(run(4800))).to be_within(1e-4).of(1 + 2 + 8 + 0.1 * (1 + 4))
    expect(s.bus_names).to eq(%i[verb pre])
    s.undo(on: :now)
    run(4800)
    expect(state).to eq(was)
    expect(last(run(800))).to be_within(1e-4).of(full)
    # (undone and done again before the undo's bar)
    s.redo(on: :now)
    run(4800)
    s.undo
    s.redo
    run(96000 + 4800)
    expect([s.bus_names, last(run(800))]).to match([%i[verb pre], be_within(1e-4).of(1 + 2 + 8 + 0.1 * (1 + 4))])
  end

  it 'glides: no step over 5 ms, the same at any buffer size' do
    outs = [800, 160].map do |size|
      s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: size, realtime: false, raise_errors: true,
                                 transport: MB::Sound::Sequence::Transport.new(bpm: 120))
      s.bus(:echo) { |x| x.delay(0.01, feedback: 0.9) }
      s.add(1.constant, name: :pad, send: { echo: 1.0 })
      out = [*(8000 / size).times.map { s.process_buffer(size)[0].dup }]
      s.unbus(:echo)
      out += (4800 / size).times.map { s.process_buffer(size)[0].dup }
      SpecBuffers.join(out)
    ensure
      s&.close
    end
    expect(outs[0]).to eq(outs[1])
    after = outs[0][8000..].to_a
    expect(after.each_cons(2).map { |a, b| (a - b).abs }.max).to be < 0.05
    expect(after[400..].uniq).to eq([1.0]) # (no echo rings on)
  end

  it "takes the bus's mute and solo with it, and a new bus of the name starts from its own" do
    s.add(1.constant, name: :pad)
    line { bus(:echo) { |x| x * 0.5 }; feed :pad, :echo, 1.0; mute :echo }
    run(1600)
    line { unbus :echo }
    expect(s.muted?(:echo)).to eq(false)
    line { bus(:echo) { |x| x * 3 }; feed :pad, :echo, 1.0; solo :echo }
    run(96000)
    expect(last(run(4800))).to eq(4.0) # (what feeds it is heard too)
    line { unbus :echo }
    expect([s.soloed?(:echo), last(run(4800))]).to eq([false, 1.0])
  end

  it 'drops a chain and a send that wait for their bar, which undo issues again' do
    s.add(1.constant, name: :pad)
    line { bus(:echo) { |x| x * 0.5 }; feed :pad, :echo, 1.0 }
    run(9600)
    line { bus(:echo) { |x| x * 0.25 }; feed :pad, :echo, 2.0, on: :bar }
    line { unbus :echo }
    expect(s.queued).to eq([])
    expect(last(run(96000 + 9600))).to eq(1.0)
    expect(s.bus_names).to eq([])
    line { undo on: :now }
    expect(last(run(9600))).to eq(1.5)
    expect(s.bus_names).to eq([:echo])
  end

  it 'comes off a track whose line waits for its bar with that bus in it' do
    s.add(1.constant, name: :pad)
    line { bus(:echo) { |x| x * 0.5 } }
    run(4800)
    s.route(:pad, to: :echo, start_time: 1r)
    line { unbus :echo }
    expect(s.route_definitions[:pad]).to eq(to: nil, send: {})
    expect(last(run(96000 + 4800))).to eq(1.0)
    expect(s.routes[:pad]).to eq(to: :master, send: {})
  end

  it 'says who hears silence where a graph reads the bus, and names a real bus for one that is not there' do
    s.add(1.constant, name: :pad)
    line { bus(:echo, to: :master); bus(:verb) { |x| x * bus(:echo) } }
    run(1600)
    expect { line { unbus :echo } }.to output(/unbus :echo: :verb reads it .*silence/).to_stderr
    expect { line { unbus :ecko } }.to raise_error(ArgumentError, /unbus: no bus :ecko \(buses: :verb\)/)
    expect { line { bus :verb, nil } }.to raise_error(ArgumentError, /unbus :verb takes the bus out/)
    expect { line { untrack :verb } }.to raise_error(ArgumentError, /it is a bus: unbus :verb/)
  end

  it 'is gone from the saved set, a track, a mute, and a send with it' do
    text = -> { MB::Sound::GraphIO.dump(s.arrangement) }
    line do
      bus(:verb) { |x| x * 0.1 }
      track(:pad, send: { verb: -6.db }) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.amp_env } }
    end
    clean = text.()
    line do
      bus(:echo) { |x| x * 0.5 }
      feed :pad, :echo, -3.db
      mute :echo
    end
    expect(text.()).to match(/echo/)
    line { unbus :echo }
    expect(text.()).to eq(clean)
  end

  describe 'unfeed' do
    before do
      line { bus(:verb) { |x| x * 0.1 }; bus(:echo) { |x| x * 0.5 } }
      s.add(1.constant, name: :pad, send: { echo: 1.0, verb: 1.0 })
      run(1600)
    end

    it 'takes one send out, or all, each one undo step with its level' do
      expect(line { unfeed :pad, :echo }).to eq([:echo])
      expect(last(run(4800))).to eq(1.1)
      expect(s.routes[:pad][:send]).to eq(verb: 1.0)
      line { undo on: :now }
      expect(last(run(4800))).to eq(1.6)
      expect(line { unfeed :pad }).to contain_exactly(:echo, :verb)
      expect(last(run(4800))).to eq(1.0)
      expect(s.routes[:pad][:send]).to eq({})
      line { undo on: :now }
      expect(last(run(4800))).to eq(1.6)
      expect(s.routes[:pad][:send]).to eq(echo: 1.0, verb: 1.0)
    end

    it 'waits for a launch point, and says what a name feeds' do
      line { unfeed :pad, on: :bar }
      expect(last(run(4800))).to eq(1.6)
      expect(last(run(96000))).to eq(1.0)
      expect { line { unfeed :pad } }.to raise_error(ArgumentError, /unfeed :pad: it has no sends/)
      line { feed :pad, :echo, 1.0 }
      expect { line { unfeed :pad, :verb } }.to raise_error(ArgumentError, /unfeed :pad, :verb: its sends: :echo/)
      expect { line { unfeed :pad, :bus } }.to raise_error(ArgumentError, /unfeed: no bus :bus \(buses: :verb, :echo\)/)
    end
  end
end
