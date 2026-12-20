# A cell plays the number it replaced, bit for bit (live knobs M1a: a number
# written at a declared parameter becomes a Session knob with a literal
# Knob::Cell; GraphNode::Held.exact?): operands that take a number (the
# four-pole's cutoff, resonance, and drive; an envelope's times and levels)
# read a cell that holds for the block as its number, the double, planned
# (FastPlan's REG_HELD registers, the mirror's Op::HELD numbers) and
# unplanned (GraphNode::Held.exact_value), where a knob's float32 buffer
# would differ.  A turn lands at the next block with no re-plan.  Since
# 2026-12-19 every knob and Constant reads so (held_constants_spec.rb).
RSpec.describe('Plan cells read as their numbers', :aggregate_failures) do
  after { MB::Sound.rewind }

  # The voice's numbers, each a float32 rounding away from its float, so a
  # register would differ (the envelope rounds times to whole samples:
  # these are just under half a sample at 48 kHz, 57.4999..., 3002.4999...,
  # 1921.4999..., where float32 gives x.5 and rounds up), with a value to
  # turn each cell to.
  HELD_SCALAR_SETTINGS = {
    cutoff: [812.3, 1500.0],
    resonance: [0.37, 0.8],
    drive: [1.7, 6.0],
    attack: [57.5 / 48000, 0.05],
    decay: [3002.5 / 48000, 0.02],
    sustain: [0.43, 0.9],
    release: [1921.5 / 48000, 0.2],
  }.freeze

  HELD_SCALAR_BUFFER = 256
  HELD_SCALAR_BUFFERS = 40
  HELD_SCALAR_TURN_AT = 20 # (frame 5120: before the second note, at 6000)

  # Renders a Session with a 4-voice synth track :x (lane groups:
  # FastPlan.run_lanes) and a plain player :y (FastPlan.run), each a
  # sawtooth through lp4 and the track's an ADSR envelope, every setting a
  # number in the code.  With +cells+, both are containers (a designed
  # track and a console player), so every number is a cell.  +turn+ (a
  # setting) turns the synth's cell (and the player's lp4 cell) at buffer
  # HELD_SCALAR_TURN_AT.  Returns [the left channel, re-plans from the
  # turn on, the Session's knob names].
  def render(cells: false, turn: nil)
    MB::Sound.rewind
    MB::Sound.seed(1)
    allow(MB::Sound).to receive(:live?).and_return(cells) # (console players are containers; song scripts' aren't)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: HELD_SCALAR_BUFFER)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: HELD_SCALAR_BUFFER)
    s.container_track!(:x) if cells
    n = HELD_SCALAR_SETTINGS.transform_values(&:first)
    MB::Sound::Session.with_context(session: s) do
      voice = ->(hz, env) { hz.saw.lp4(n[:cutoff], resonance: n[:resonance], drive: n[:drive]) * env }
      MB::Sound.track(:x) { |c|
        # (gm: false: GM2 time scaling multiplies a time by its controller
        # in float32, a number and a cell alike)
        c.synth(voices: 4) { |v| voice.(v.hz, v.amp_env(n[:attack], n[:decay], n[:sustain], n[:release], gm: false)) }
      }
      MB::Sound.bg(:x, MB::Sound.seq([MB::Sound::C3, MB::Sound::E3], [MB::Sound::G3, MB::Sound::B3]).n16.loop)
      MB::Sound.bg(:y, voice.(110.hz, 0.3))
    end
    replans = 0
    HELD_SCALAR_BUFFERS.times do |i|
      if turn && i == HELD_SCALAR_TURN_AT
        allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| replans += 1; m.call(*a, **k) }
        allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| replans += 1; m.call(*a, **k) }
        role = %i[attack decay sustain release].include?(turn) ? 'amp_env' : 'lp4'
        MB::Sound::Session.with_context(session: s) do
          MB::Sound.turn(:"x/#{role}/#{turn}", HELD_SCALAR_SETTINGS.fetch(turn)[1])
          MB::Sound.turn(:"y/lp4/#{turn}", HELD_SCALAR_SETTINGS.fetch(turn)[1]) if role == 'lp4'
        end
      end
      s.process_buffer
    end
    [Numo::DFloat.cast(out.captured[0]), replans, s.knobs.keys]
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

  it 'renders the numbers alike planned, in the mirror, and unplanned (the reference)' do
    expect(literal.abs.max).to be > 0.01
    expect(MB::Sound::Kernels.with(:ruby) { render.first }).to eq(literal)
    expect(unplanned { render.first }).to eq(literal)
  end

  it 'plays every holding cell bit for bit as its number: planned, in the mirror, unplanned' do
    got, _, names = render(cells: true)
    expect(names).to include(:"x/lp4/cutoff", :"x/lp4/resonance", :"x/lp4/drive", :"x/amp_env/attack", :"x/amp_env/decay",
                             :"x/amp_env/sustain", :"x/amp_env/release", :"y/lp4/cutoff")
    expect(got).to eq(literal)
    expect(MB::Sound::Kernels.with(:ruby) { render(cells: true).first }).to eq(literal)
    expect(unplanned { render(cells: true).first }).to eq(literal)
  end

  HELD_SCALAR_SETTINGS.each_key do |name|
    it "lands a turned #{name} cell with no re-plan, alike planned, in the mirror, and unplanned" do
      turned, replans = render(cells: true, turn: name)
      expect(replans).to eq(0)
      at = HELD_SCALAR_TURN_AT * HELD_SCALAR_BUFFER
      expect(turned[0...at]).to eq(literal[0...at])
      if %i[cutoff resonance drive].include?(name)
        # (the plain player's filter: the next block already)
        expect(turned[at...(at + HELD_SCALAR_BUFFER)]).not_to eq(literal[at...(at + HELD_SCALAR_BUFFER)])
      else
        expect(turned[at..]).not_to eq(literal[at..])
      end
      expect(MB::Sound::Kernels.with(:ruby) { render(cells: true, turn: name).first }).to eq(turned)
      expect(unplanned { render(cells: true, turn: name).first }).to eq(turned)
    end
  end

  it 'agrees with its mirrors in check mode while cells hold and turn' do
    %i[cutoff decay].each do |name|
      expect { MB::Sound::Kernels.with(:check) { render(cells: true, turn: name) } }.not_to raise_error
    end
  end

  # (every knob and Constant since 2026-12-19, held_constants_spec.rb;
  # GraphNode::Held.all false keeps the earlier rule, only literal cells)
  [[true, 'every knob\'s and Constant\'s params held in the listing'], [false, 'only literal cells\' params held under the earlier rule']].each do |all, what|
    it "marks #{what}" do
      MB::Sound::GraphNode::Held.all = all
      s = MB::Sound::Session.new(output: MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: HELD_SCALAR_BUFFER), realtime: false, buffer_size: HELD_SCALAR_BUFFER)
      MB::Sound::Session.with_context(session: s) do
        cell = MB::Sound.knob(:held_cell, (20.0..20000.0).at(800.0))
        cell.cell = MB::Sound::GraphNode::Knob::Cell.new(path: :held_cell, kind: :role, written: 800.0, defined: 800.0)
        plain = MB::Sound.knob(:held_plain, (0.0..1.0).at(0.3))
        listing = MB::Sound::Plan.explain(110.hz.saw.lp4(cell, resonance: plain, drive: 0.5.constant))
        expect(listing).to match(/param \d+: GraphNode::Knob::Reader\S* \(800\) held/)
        expect(listing).to match(all ? /param \d+: GraphNode::Knob::Reader\S* \(0\.3\) held/ : /param \d+: GraphNode::Knob::Reader\S* \(0\.3\) +#/)
        expect(listing).to match(all ? /param \d+: GraphNode::Constant\S* \(500m\) held/ : /param \d+: GraphNode::Constant\S* \(500m\) +#/)
      end
    ensure
      MB::Sound::GraphNode::Held.all = true
      s&.close
    end
  end
end
