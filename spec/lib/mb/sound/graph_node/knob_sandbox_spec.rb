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

  # The copies never write back: a knob another knob follows, a knob on an
  # LFO, a track knob a scene's track hash ramps, and a turn from another
  # thread while the warm-up runs (a MIDI callback or a scheduled block:
  # Session.context is per thread, so it turns the live knob) keep their
  # live frames and segments, and the form renders bit for bit as it does
  # without the warm-up, with the same knob values at its end.
  it 'leaves followed, LFO-following, scene-ramped, and turned knobs as they are live' do
    render = ->(warm) {
      s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
      a = s.arrangement
      MB::Sound.seed(7)
      knobs = MB::Sound::Session.with_context(session: s) {
        cut = s.knob(:cut, 900, range: 100..5000, curve: :exp)
        fol = s.knob(:fol, 700, range: 100..5000, curve: :exp)
        wob = s.knob(:wob, 0.5, range: 0.0..1.0)
        energy = s.knob(:'n/energy', 0.3, range: 0.0..1.0)
        s.turn(:fol, follow: :cut)
        s.turn(:wob, follow: 1.bars.lfo.sine.at(0.2..0.9))
        [cut, fol, wob, energy]
      }
      cut, fol, wob, energy = knobs
      s.process_buffer # (the follows land)
      a.track(:n) { |c|
        MB::Sound.synth(c, voices: 2) { |v|
          v.hz.saw.filter(:lowpass, cutoff: fol) * v.amp_env(0.01, 0.1, 0.5, 0.1) * (wob + energy)
        }
      }
      a.scene(:x, n: { clip: MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop, energy: [0.9, over: 1.bars] })
      turn = -> { Thread.new { MB::Sound::Session.with_context(session: s) { s.turn(:cut, 3000, over: 1.bars) } }.join }

      if warm
        before = knobs.map { |k| [k.next_frame, k.mode, k.following] }
        turned = false
        a.singleton_class.prepend(Module.new {
          define_method(:warm_build) { |*args, **kw|
            r = super(*args, **kw)
            unless turned
              turned = true
              turn.()
            end
            r
          }
        })
        expect(a.warm_up[:n].last).to eq(:played)
        expect(turned).to eq(true)
        expect(knobs.map { |k| [k.next_frame, k.mode, k.following] }).to eq(before)
        expect(fol.following.knob).to equal(cut)
      else
        turn.()
      end

      MB::Sound::Session.with_context(session: s) { a.play_form(MB::Sound::Form.build { x 2 }, warm_up: false) }
      data = SpecBuffers.join(Array.new(240) { s.process_buffer[0].dup })
      values = knobs.map(&:value)
      s.close
      [data, values]
    }
    plain, plain_values = render.(false)
    expect(plain.abs.max).to be > 0.05
    warm, warm_values = render.(true)
    expect(warm_values).to eq(plain_values)
    expect(warm).to eq(plain)
  end
end
