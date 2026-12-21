# A glide whose time is a node plans (Builder#feed_input): a track's glide
# time is a cell since live knobs M3b (every track's inner numbers are
# cells), and before this a time node left the Glide unplanned, so the lane
# wasn't plan-fusable and slept while idle (Synth#lane_fusable?): its
# free-running oscillators paused between notes and the track sounded
# different from the same voice with the number written in.  The Glide's
# feed reads its time input on each note-on's sample, a held cell as its
# number (the double, GraphNode::Held.exact_value) and anything else from
# the buffer, as the unplanned node does.
RSpec.describe('Plan: a glide time node', :aggregate_failures) do
  after { MB::Sound.rewind }

  # Glide times just under half a sample at 48 kHz, so a float32 buffer
  # would round to a sample more than the number written (3002 against
  # 3003 samples; 1921 against 1922 for the turn).
  GLIDE_TIME = 3002.5 / 48000
  GLIDE_TURNED = 1921.5 / 48000
  GLIDE_BUFFER = 256
  GLIDE_BUFFERS = 80
  GLIDE_TURN_AT = 30 # (frame 7680: during the second note, before the third at 12000)

  # Renders a Session with a 4-voice synth track :x (lane groups) whose
  # voice glides a sine for GLIDE_TIME seconds.  With +cells+ the glide
  # time is a cell (x/glide/time; every track's inner numbers are, M3b);
  # without, Containers.every_track is off (M1b's rule, the switch back) and
  # the time is the number written, the reference.  +turn+ turns
  # it to GLIDE_TURNED at buffer GLIDE_TURN_AT.  Returns [the left channel,
  # re-plans from the turn on, the Session's knob names, the Synth].
  def render(cells: false, turn: false)
    MB::Sound.rewind
    MB::Sound.seed(1)
    allow(MB::Sound).to receive(:live?).and_return(cells)
    every = MB::Sound::Session::Containers.every_track
    MB::Sound::Session::Containers.every_track = cells
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: GLIDE_BUFFER)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: GLIDE_BUFFER)
    s.container_track!(:x) if cells
    synth = nil
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:x) { |c|
        synth = c.synth(voices: 4) { |v| v.hz.glide(GLIDE_TIME).sine.free * v.amp_env(0.01, 0.05, 0.5, 0.05, gm: false) }
      }
      MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3, MB::Sound::G3, MB::Sound::E3, MB::Sound::C4).n16.loop)
    end
    replans = 0
    GLIDE_BUFFERS.times do |i|
      if turn && i == GLIDE_TURN_AT
        allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| replans += 1; m.call(*a, **k) }
        allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| replans += 1; m.call(*a, **k) }
        MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:'x/glide/time', GLIDE_TURNED) }
      end
      s.process_buffer
    end
    [Numo::DFloat.cast(out.captured[0]), replans, s.knobs.keys, synth]
  ensure
    MB::Sound::Session::Containers.every_track = every unless every.nil?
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

  it 'plans the glide with its time cell, so the lanes fuse and never sleep' do
    _, _, names, synth = render(cells: true)
    expect(names).to include(:'x/glide/time')
    glides = []
    ObjectSpace.each_object(MB::Sound::Notes::Glide) { |g| glides << g if g.time.is_a?(MB::Sound::GraphNode::Knob::Reader) }
    expect(glides).not_to be_empty
    glides.each { |g| expect(g.plan_unsupported_reason).to be_nil }
    expect(synth.instance_variable_get(:@skippable)).to all(eq(false))
    regions = glides.map { |g| g.instance_variable_get(:@plan_member) || g.instance_variable_get(:@plan_region) }.compact
    expect(regions).not_to be_empty
    expect(regions.map(&:planned_blocks).max).to be > 0
    expect(regions.first.to_s).to match(/input \d+: GraphNode::Knob::Reader\S* .*held/)
  end

  it 'plays the holding cell bit for bit as its number: planned, in the mirror, unplanned' do
    expect(literal.abs.max).to be > 0.1
    expect(render[2]).not_to include(:'x/glide/time')
    expect(unplanned { render.first }).to eq(literal)
    expect(render(cells: true).first).to eq(literal)
    expect(MB::Sound::Kernels.with(:ruby) { render(cells: true).first }).to eq(literal)
    expect(unplanned { render(cells: true).first }).to eq(literal)
  end

  it 'lands a turned time with no re-plan, alike planned, in the mirror, and unplanned' do
    turned, replans = render(cells: true, turn: true)
    expect(replans).to eq(0)
    at = GLIDE_TURN_AT * GLIDE_BUFFER
    expect(turned[0...at]).to eq(literal[0...at])
    expect(turned[at..]).not_to eq(literal[at..])
    expect(MB::Sound::Kernels.with(:ruby) { render(cells: true, turn: true).first }).to eq(turned)
    expect(unplanned { render(cells: true, turn: true).first }).to eq(turned)
  end

  it 'agrees with its mirror in check mode while the time holds and turns' do
    expect { MB::Sound::Kernels.with(:check) { render(cells: true, turn: true) } }.not_to raise_error
  end
end
