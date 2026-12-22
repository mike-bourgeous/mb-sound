# Every pair of a voice's controllers in one planned region, in both orders,
# against the same patch without plans.  The nodes of a region on one stream
# read its events once and share the ones they filter by the same rule
# (Notes::PlanSupport::FeedGroup): pressure and pitch bend shared a rule that
# isn't the same, so in a one-voice synth, whose pitch reads the bend,
# aftertouch did nothing, and a patch that read pressure first lost the pitch
# wheel.  Two voices or more read channel controllers outside the voices, so
# only one voice puts them in one region.
RSpec.describe('controllers of a one-voice synth under plans', :aggregate_failures) do
  controllers = {
    bend: ->(v) { v.bend },
    bend_semitones: ->(v) { v.bend_semitones },
    pressure: ->(v) { v.pressure },
    aftertouch: ->(v) { v.aftertouch },
    poly_pressure: ->(v) { v.poly_pressure },
    mod: ->(v) { v.mod },
    cc20: ->(v) { v.cc(20) },
    velocity: ->(v) { v.velocity },
  }

  after do
    MB::Sound::Plan.enabled = @enabled
    MB::Sound.rewind
  end

  before { @enabled = MB::Sound::Plan.enabled }

  # Two notes; the wheel, pressure, CC 1, and CC 20 each move at a time of
  # their own.
  def clip
    MB::Sound.events(
      [0r, 1 / 4r, 60, 0.75], [1 / 4r, 1 / 4r, 64, 0.5], length: 1 / 2r,
      controls: {
        bend: { points: [[0r, 0.0], [1 / 16r, 0.5], [3 / 8r, -0.25]] },
        pressure: { points: [[0r, 0.0], [1 / 8r, 1.0], [5 / 16r, 0.25]] },
        cc1: { points: [[0r, 0.0], [3 / 16r, 0.7]] },
        cc20: { points: [[0r, 0.1], [7 / 32r, 0.9]] },
      }
    )
  end

  def render(plans, &patch)
    MB::Sound::Plan.enabled = plans
    MB::Sound.rewind
    g = MB::Sound.synth(clip, voices: 1, &patch)
    Numo::SFloat.hstack(Array.new(130) { g.sample(400).dup })
  end

  controllers.to_a.permutation(2) do |(an, a), (bn, b)|
    it "plays #{an} then #{bn} as without plans" do
      patch = proc { |v| a.(v) * 0.5 + b.(v) * 0.25 }
      out = render(true, &patch)
      expect((out - render(false, &patch)).abs.max).to be < 1e-6
      expect(out.max - out.min).to be > 0.01
    end
  end

  it 'moves a mono voice by aftertouch and the pitch wheel at once' do
    patch = proc { |v| v.hz.sine * (0.2 + 0.8 * v.pressure) }
    out = render(true, &patch)
    expect(out[0...4_000].abs.max).to be_within(0.01).of(0.2)
    expect(out[14_000...20_000].abs.max).to be_within(0.01).of(1.0)
    expect((out - render(false, &patch)).abs.max).to be < 1e-4
  end
end
