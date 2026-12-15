# C reads of held params (live-params-4; the maintainer's "C reads
# first"): a plan reads a Session knob that holds for the span, or a
# Constant with no change queued, from its param state in C
# (FastPlan.gather_params), with no Ruby call; a moving knob or a changing
# Constant goes through #plan_param.  The samples are the same either way.
RSpec.describe('Plan held params', :aggregate_failures) do
  after { MB::Sound.rewind }

  # Counts Knob::Reader#plan_param calls.
  module ReaderCalls
    class << self
      attr_accessor :count
    end
    self.count = 0

    def plan_param(count)
      ReaderCalls.count += 1
      super
    end
  end
  MB::Sound::GraphNode::Knob::Reader.prepend(ReaderCalls)

  # A Session playing a 4-voice synth whose filter cutoff, resonance, and
  # envelope times are Session knobs, rendered +buffers+ 128-sample
  # buffers (+turn+ at buffer 20, [name, value, over seconds]).
  def render(buffers: 80, turn: nil)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 128)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 128)
    calls = []
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.knob(:hp_cut, (100.hz..8000.hz).at(1200.hz))
      MB::Sound.knob(:hp_res, (0.0..1.0).at(0.3))
      MB::Sound.knob(:hp_att, (0.001..1.0).at(0.01))
      MB::Sound.track(:x) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(MB::Sound.knob(:hp_cut), resonance: MB::Sound.knob(:hp_res)) * v.amp_env(MB::Sound.knob(:hp_att), 0.1, 0.5, 0.1) } }
      MB::Sound.bg(:x, MB::Sound.seq([MB::Sound::C3, MB::Sound::E3], [MB::Sound::G3, MB::Sound::B3]).n8.loop)
    end
    buffers.times do |i|
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(turn[0], turn[1], over: turn[2]) } if turn && i == 20
      ReaderCalls.count = 0
      s.process_buffer
      calls << ReaderCalls.count
    end
    [Numo::DFloat.cast(out.captured[0]), calls]
  ensure
    s&.close
  end

  it 'reads holding knobs in C: no Ruby call per block, the same samples as the Ruby path' do
    held, calls = render
    expect(calls.drop(10).max).to eq(0) # (every block planned, every knob holding)
    expect(MB::Sound::Kernels.with(:ruby) { render }.first).to eq(held) # (the mirror reads the states too)
    unfused = begin
      MB::Sound::Plan.enabled = false
      render.first
    ensure
      MB::Sound::Plan.enabled = true
    end
    expect(held).to eq(unfused) # (as if unplanned: the readers sampled per block)
  end

  it 'goes through Ruby while a knob moves, and back to C when it holds again' do
    moved, calls = render(turn: [:hp_cut, 3000.hz, 0.05])
    expect(calls[21..24].min).to be > 0 # (the ramp: per-block reads)
    expect(calls.last(10).max).to eq(0) # (holding again)
    ruby, = MB::Sound::Kernels.with(:ruby) { render(turn: [:hp_cut, 3000.hz, 0.05]) }
    expect(moved).to eq(ruby)
    expect { MB::Sound::Kernels.with(:check) { render(buffers: 30, turn: [:hp_cut, 3000.hz, 0.05]) } }.not_to raise_error
  end
end
