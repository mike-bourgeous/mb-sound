# A holding knob in a number's place plays that number, bit for bit (live
# knobs M1a: a cell is a Session knob; GraphNode::Held.exact?): operands
# that take a number (the four-pole's cutoff, resonance, and drive; an
# envelope's times and levels) read a knob that holds for the block as its
# number, the double, planned (FastPlan's REG_HELD registers and the
# mirror's Op::HELD numbers) and unplanned (GraphNode::Held.exact_value),
# where they used to read its float32 buffer.  A turn lands at the next
# block with no re-plan, and a moving knob reads its buffer as before.
RSpec.describe('Plan held knobs as numbers', :aggregate_failures) do
  after { MB::Sound.rewind }

  # The voice's settings as numbers, each a float32 rounding away from its
  # float, so a register would differ (the envelope rounds times to whole
  # samples: these are just under half a sample at 48 kHz, 57.4999...,
  # 3002.4999..., 1921.4999..., where float32 gives x.5 and rounds up),
  # with each one's knob range and a value to turn it to.
  SETTINGS = {
    cutoff: [812.3, 20.0..20000.0, 1500.0],
    resonance: [0.37, 0.0..1.0, 0.8],
    drive: [1.7, 0.0..16.0, 6.0],
    attack: [57.5 / 48000, 0.0001..10.0, 0.05],
    decay: [3002.5 / 48000, 0.0001..30.0, 0.02],
    sustain: [0.43, 0.0..1.0, 0.9],
    release: [1921.5 / 48000, 0.0001..30.0, 0.2],
  }.freeze

  BUFFER = 256
  BUFFERS = 40
  TURN_AT = 20 # (frame 5120: before the second note, at 6000)

  # Renders a Session with a 4-voice synth track (lane groups:
  # FastPlan.run_lanes) and a plain player (FastPlan.run), each a sawtooth
  # through lp4 and an ADSR envelope, with setting +knob+ (or none) a
  # Session knob at its number.  +turn+ turns it at buffer TURN_AT.
  # Returns [the left channel, re-plans counted from the turn on].
  def render(knob = nil, turn: false)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: BUFFER)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: BUFFER)
    MB::Sound::Session.with_context(session: s) do
      if knob
        value, range, = SETTINGS.fetch(knob)
        MB::Sound.knob(:"held_#{knob}", range.at(value))
      end
      num = ->(name) { name == knob ? MB::Sound.knob(:"held_#{name}") : SETTINGS[name][0] }
      voice = ->(hz, env) {
        hz.saw.lp4(num.(:cutoff), resonance: num.(:resonance), drive: num.(:drive)) * env
      }
      MB::Sound.track(:x) { |c|
        # (gm: false: GM2 time scaling multiplies a time by its controller
        # in float32, a number and a knob alike)
        c.synth(voices: 4) { |v| voice.(v.hz, v.amp_env(num.(:attack), num.(:decay), num.(:sustain), num.(:release), gm: false)) }
      }
      MB::Sound.bg(:x, MB::Sound.seq([MB::Sound::C3, MB::Sound::E3], [MB::Sound::G3, MB::Sound::B3]).n16.loop)
      MB::Sound.bg(:y, voice.(110.hz, 0.3))
    end
    replans = 0
    BUFFERS.times do |i|
      if turn && i == TURN_AT
        allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| replans += 1; m.call(*a, **k) }
        allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| replans += 1; m.call(*a, **k) }
        MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"held_#{knob}", SETTINGS.fetch(knob)[2]) }
      end
      s.process_buffer
    end
    [Numo::DFloat.cast(out.captured[0]), replans]
  ensure
    s&.close
  end

  def unplanned
    MB::Sound::Plan.enabled = false
    yield
  ensure
    MB::Sound::Plan.enabled = true
  end

  def literal
    @literal ||= render.first
  end

  it 'renders the literals alike planned, in the mirror, and unplanned (the reference)' do
    expect(literal.abs.max).to be > 0.01
    expect(MB::Sound::Kernels.with(:ruby) { render.first }).to eq(literal)
    expect(unplanned { render.first }).to eq(literal)
  end

  SETTINGS.each_key do |name|
    it "plays a holding #{name} knob bit for bit as its number: planned, in the mirror, unplanned" do
      expect(render(name).first).to eq(literal)
      expect(MB::Sound::Kernels.with(:ruby) { render(name).first }).to eq(literal)
      expect(unplanned { render(name).first }).to eq(literal)
    end

    it "lands a turned #{name} with no re-plan" do
      turned, replans = render(name, turn: true)
      expect(replans).to eq(0)
      at = TURN_AT * BUFFER
      expect(turned[0...at]).to eq(literal[0...at])
      if %i[cutoff resonance drive].include?(name)
        # (the plain player's filter: the next block already)
        expect(turned[at...(at + BUFFER)]).not_to eq(literal[at...(at + BUFFER)])
      else
        expect(turned[at..]).not_to eq(literal[at..])
      end
      expect(MB::Sound::Kernels.with(:ruby) { render(name, turn: true).first }).to eq(turned)
      expect(unplanned { render(name, turn: true).first }).to eq(turned)
    end
  end

  it 'agrees with its mirrors in check mode while knobs hold and turn' do
    %i[cutoff drive decay sustain].each do |name|
      expect { MB::Sound::Kernels.with(:check) { render(name, turn: true) } }.not_to raise_error
    end
  end

  it 'marks knob params held in the listing, and only knobs' do
    s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: BUFFER), realtime: false, buffer_size: BUFFER)
    MB::Sound::Session.with_context(session: s) do
      k = MB::Sound.knob(:held_listing, (20.0..20000.0).at(800.0))
      g = 110.hz.saw.lp4(k, resonance: 0.5.constant)
      listing = MB::Sound::Plan.explain(g)
      expect(listing).to match(/param \d+: GraphNode::Knob::Reader\S* \(800\) held/)
      expect(listing).to match(/param \d+: GraphNode::Constant\S* \(500m\) +#/)
    end
  ensure
    s&.close
  end
end
