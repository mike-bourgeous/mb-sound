# Every held knob and Constant reads as its number (the maintainer,
# 2026-12-19: "holding = constant" everywhere, GraphNode::Held.exact?):
# where a number written in the code reaches a kernel as a double (a tone's
# frequency, a resonator's frequency and decay, a decimator's rate and mix,
# a compander's times, the four-pole's settings, an envelope's times and
# levels, a unison copy's base frequency), a Constant holding that number
# plays bit for bit as the number, unplanned, planned in C, and in the
# mirror; an SVF's cutoff and quality (always Constants, made by
# SampleWrapper from the numbers) reach the kernel as the doubles too.  A
# Constant read through a Tee by a Synth's lanes (a boundary input, shared)
# passes its number beside its buffer (Op::Input#held?), so one Constant
# for every lane plays as a Constant per lane and as the number
# (save_presets' "a document plays like its script").
RSpec.describe('Plan: held Constants read as their numbers', :aggregate_failures) do
  let(:src) { PlanSpecHelpers::Source }

  after do
    MB::Sound.rewind
  end

  # Each value a float32 rounding away from its double.
  HELD_CONSTANT_CASES = {
    'a tone frequency' => ->(k) { f = k.(812.3); (f.is_a?(Numeric) ? f.hz : f.tone).sine * 0.5 },
    'a resonator frequency and decay' => ->(k) { (PlanSpecHelpers::Source.new(seed: 1) * 0.01).ping(k.(812.3), decay: k.(0.0371)) * 1 },
    'a decimator rate' => ->(k) { (PlanSpecHelpers::Source.new(seed: 1) * 1).decimate(k.(12345.6), mix: k.(0.37)) * 1 },
    'compressor times' => ->(k) {
      (PlanSpecHelpers::Source.new(seed: 1, scale: 0.9) * 1.5).compress(threshold: -18.db, ratio: 4, attack: k.(0.00137), release: k.(0.0213)) * 0.5
    },
    'four-pole settings' => ->(k) { (PlanSpecHelpers::Source.new(seed: 1) * 1).lp4(k.(812.3), resonance: k.(0.37), drive: k.(1.7)) * 1 },
    'envelope times and levels' => ->(k) {
      (PlanSpecHelpers::Source.new(seed: 1) * 1).adsr(k.(57.5 / 48000), k.(3002.5 / 48000), k.(0.43), k.(1921.5 / 48000))
    },
    'a unison base frequency' => ->(k) {
      det = MB::Sound::Unison::Detune.new(k.(220.123), MB::Sound::GraphNode::Constant.new(0.3, smoothing: false, sample_rate: 48000), fractions: [-1, 0.2, 1])
      det.outputs[0] + det.outputs[1] * 0.5 - det.outputs[2] * 0.25
    },
  }.freeze

  # The graph's samples unplanned, 12 blocks of 256 joined.
  def unplanned(graph)
    out = Numo::SFloat.zeros(12 * 256)
    12.times { |i| out[(i * 256)...((i + 1) * 256)] = graph.sample(256) }
    out
  end

  def number = ->(v) { v }
  def constant = ->(v) { v.constant }
  # (the number as a float32 register held it before every Constant read
  # as its double: what the old rule played)
  def float32 = ->(v) { Numo::SFloat[v][0] }

  HELD_CONSTANT_CASES.each do |name, build|
    it "plays #{name} from Constants as the numbers: unplanned, in C, and in the mirror" do
      literal = MB::Sound.with_seed(1) { unplanned(build.(number)) }
      expect(literal.abs.max).to be > 1e-4
      expect(MB::Sound.with_seed(1) { unplanned(build.(constant)) }).to eq(literal)
      r = plan_compare { build.(constant) }
      expect(r.regions.map { |reg| reg.program.to_s }.join("\n")).to match(/param \d+: GraphNode::Constant.* held/)
    end
  end

  it 'differs from the numbers by float32 rounding, as the old rule played them (the cases bite)' do
    differ = HELD_CONSTANT_CASES.count { |_, build|
      MB::Sound.with_seed(1) { unplanned(build.(number)) } != MB::Sound.with_seed(1) { unplanned(build.(float32)) }
    }
    expect(differ).to be >= HELD_CONSTANT_CASES.length - 2 # (a decimator's rate and mix and a compressor's times may round alike)
  end

  it 'filters with an SVF at the cutoff and quality doubles, planned and unplanned' do
    # (longer than plan:full's block sweep, 5166 samples: an input that ends
    # mid-sweep leaves a block unfused)
    input = Numo::SFloat.cast(Numo::DFloat.new(8192).rand(-1, 1))
    graph = -> { MB::Sound::ArrayInput.new(data: [input], sample_rate: 48000).filter(:lowpass, cutoff: 812.3, quality: 0.37) }
    g = graph.()
    f = g.instance_variable_get(:@base_filter)
    expect(f).to be_a(MB::Sound::Filter::SVF)
    expect(f).to receive(:dynamic_process).with(anything, cutoff: 812.3, quality: 0.37).exactly(12).times.and_call_original
    exact = unplanned(g)
    f32 = MB::Sound::ArrayInput.new(data: [input], sample_rate: 48000).filter(:lowpass, cutoff: float32.(812.3), quality: float32.(0.37))
    expect(unplanned(f32)).not_to eq(exact) # (the float32 numbers the old rule read)
    plan_compare { (MB::Sound::ArrayInput.new(data: [input], sample_rate: 48000) * 1).filter(:lowpass, cutoff: 812.3, quality: 0.37) * 1 }
  end

  it 'reads a Constant changing mid-run as its buffer that block, alike planned and unplanned' do
    plan_compare { |ctx|
      c = 812.3.constant
      ctx.before_block(3) { c.constant = 1500.7 }
      (src.new(seed: 1) * 1).lp4(c, resonance: 0.37) * 1
    }
  end

  describe 'a Constant every lane of a Synth shares (a boundary input)' do
    # A 4-voice synth on a Session track, its cutoff and resonance +kind+:
    # :number (written in the voice), :shared (one Constant read by every
    # lane through a Tee: SharedInputs), or :per_lane (a Constant made in
    # the voice).  Returns the left channel and the listing of a lane.
    def render(kind)
      MB::Sound.rewind
      MB::Sound.seed(1)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 256)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 256)
      shared = [812.3.constant, 0.37.constant]
      setting = ->(i, v) { kind == :number ? v : (kind == :shared ? shared[i] : v.constant) }
      synths = []
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:x) { |c|
          c.synth(voices: 4) { |v| v.hz.saw.lp4(setting.(0, 812.3), resonance: setting.(1, 0.37)) * v.amp_env(0.01, 0.1, 0.5, 0.05, gm: false) }.tap { |sy| synths << sy }
        }
        MB::Sound.bg(:x, MB::Sound.seq([MB::Sound::C3, MB::Sound::E3], [MB::Sound::G3, MB::Sound::B3]).n16.loop)
      end
      30.times { s.process_buffer }
      listing = synths.last&.plans&.compact&.flat_map(&:regions)&.map(&:to_s)&.join("\n")
      [Numo::DFloat.cast(out.captured[0]), listing]
    ensure
      s&.close
    end

    it 'plays as the numbers and as a Constant per lane, in C, in the mirror, and unplanned' do
      literal, = render(:number)
      expect(literal.abs.max).to be > 0.01
      shared, listing = render(:shared)
      expect(listing).to match(/input \d+.*: GraphNode::Constant.* held/)
      expect(shared).to eq(literal)
      expect(render(:per_lane).first).to eq(literal)
      expect(MB::Sound::Kernels.with(fast_plan: :ruby) { render(:shared).first }).to eq(literal)
      MB::Sound::Plan.enabled = false
      expect(render(:shared).first).to eq(literal)
    ensure
      MB::Sound::Plan.enabled = true
    end

    it 'agrees with its mirrors in check mode' do
      expect { MB::Sound::Kernels.with(:check) { render(:shared) } }.not_to raise_error
    end
  end
end
