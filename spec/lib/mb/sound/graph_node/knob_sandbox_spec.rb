# A set document's knobs are local variables its tracks' blocks capture
# (`cut = knob :cut, ...`, then `.lp4(cut)` in a patch), so every build of
# such a patch, in a warm-up sandbox too, read the live session's knob: the
# warm-ups found the shared node and only built those tracks, never playing
# them (playing them would have moved the live knob ahead of its session).
# Every built-only track in the demos was one (tunnel_vision 2 of 8,
# night_bus 4 of 12, n109 13 of 18), so their first live buffers compiled
# on the render thread at a cold `start` (demo-cold-start-1).  A Knob's
# readers made while a sandbox builds read the sandbox's copy now.
RSpec.describe(MB::Sound::GraphNode::Knob, 'in a warm-up sandbox') do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:set) { session.arrangement }

  after { session.close }

  def within(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  it "reads the sandbox's copy of a captured session knob, so the warm-up plays the patch and leaves the knob alone" do
    cut = within { session.knob(:cut, 500, range: 100..5000, curve: :exp) }
    set.track(:captured) { |c| c.tone.saw.filter(:lowpass, cutoff: cut) }
    set.scene(:one, captured: MB::Sound.seq(MB::Sound::C3).n1.loop)

    result = set.warm_up(:captured)
    expect(result[:captured].last).to eq(:played)
    expect(cut.next_frame).to eq(0)

    box = session.warm_sandbox
    reader = MB::Sound::Session.with_context(session: box) { cut.get_sampler }
    expect(reader.knob).to equal(box.knobs[:cut])
    expect(reader.knob).not_to equal(cut)
    box.close
  end

  it 'reads the knob itself outside sandboxes' do
    cut = within { session.knob(:cut, 500, range: 100..5000, curve: :exp) }
    expect(within { cut.get_sampler }.knob).to equal(cut)
    expect(cut.get_sampler.knob).to equal(cut)
    other = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    expect(MB::Sound::Session.with_context(session: other) { cut.get_sampler }.knob).to equal(cut)
    other.close
  end

  it 'renders a form the same with the warm-up as without it' do
    render = ->(warm) {
      s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
      a = s.arrangement
      MB::Sound.seed(7)
      cut = MB::Sound::Session.with_context(session: s) { s.knob(:cut, 900, range: 100..5000, curve: :exp) }
      a.track(:n) { |c| MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.filter(:lowpass, cutoff: cut) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
      a.scene(:x, n: MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop)
      expect(a.warm_up[:n].last).to eq(:played) if warm
      MB::Sound::Session.with_context(session: s) {
        s.turn(:cut, 3000, over: 1.bars)
        a.play_form(MB::Sound::Form.build { x 2 }, warm_up: false)
      }
      data = SpecBuffers.join(Array.new(240) { s.process_buffer[0].dup })
      s.close
      data
    }
    plain = render.(false)
    expect(plain.abs.max).to be > 0.05
    expect(render.(true)).to eq(plain)
  end
end
