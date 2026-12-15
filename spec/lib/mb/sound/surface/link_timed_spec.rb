require_relative '../../../../support/fake_surface'

# A surface's feedback on JACK goes timed (MIDI::Feedback, #write_at): a
# motor follow's positions reach the unit spaced as they were made instead
# of in one burst at the start of each cycle (the maintainer's choice,
# 2026-12-14), at a 1024-frame period, where plain writes gave ~47 bursts
# a second.
RSpec.describe(MB::Sound::Surface::Link, 'on JACK at a 1024-frame period') do
  before(:context) { @jack_error = JackDummy.start(period: 1024) }
  after(:context) { JackDummy.stop }
  around(:each) do |ex|
    saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
    ENV['JACK_CLIENT_NAME'] = 'mbspec_surfacetimed'
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end
  before(:each) do
    skip @jack_error if @jack_error
    @surface = FakeSurface.new('mbspec_unit')
    @profile = MB::Sound::BControl::Profile.new
    @link = described_class.new(@profile, 'mbspec_unit', api: :jack)
  end
  after(:each) do
    @link&.close
    @surface&.close
    MB::Sound::Jack.close
  end

  # Frames +b+ - +a+ on JACK's wrapping 32-bit clock
  def delta(a, b) = ((b - a + 0x8000_0000) & 0xffff_ffff) - 0x8000_0000

  # The fake unit's fader 1 positions: [[frame, [the four controllers]], ...]
  def positions
    @surface.frames.select { |_, b| b[0] == 0xBF && [99, 98, 6, 38].include?(b[1]) }.each_slice(4).to_a
  end

  it 'sends a 200-a-second follow spread across each cycle at the frames it chose, each NRPN on one frame in order' do
    rate = MB::Sound::Surface::MotorFollower::RATE
    @link.feedback.set_rate(:motor, rate)
    follower = MB::Sound::Surface::MotorFollower.new(@link.model)
    written = []
    out = @link.feedback.output
    allow(out).to receive(:write_at).and_wrap_original { |m, *a| written << a.first if a[2] == 99; m.call(*a) }

    t0 = nil
    done = false
    @link.busy_while { follower.active? } # (as the console's mapper does)
    @link.on_tick do |t|
      t0 ||= t
      next if done

      # (a target that keeps moving, as a held key or a scene fade)
      follower.target(:fader1, 0.1 + (t - t0) * 0.5)
      follower.tick(t)
      done = true if t - t0 > 1.0
    end
    expect(wait_until(timeout: 10) { done && positions.length >= 100 && positions.length == written.length }).to eq(true)

    groups = positions
    expect(groups.map { |g| g.map { |_, b| b[1] } }.uniq).to eq([[99, 98, 6, 38]])
    # (an NRPN's four are written for one frame; when the flush runs later
    # than the lead, as under a loaded suite, JACK's thread can place the
    # first ones in this cycle and the rest at the next one's start: still
    # in order, which is all a receiver needs; train 96 saw [1, 2] at load)
    spans = groups.map { |g| delta(g.first[0], g.last[0]) }
    expect(spans.min).to be >= 0
    expect(spans.max).to be <= 1024
    expect(spans.count(&:zero?)).to be >= groups.length * 0.9

    # (where each arrived: the frame it was written for, less the loopback's
    # own delay inside this client, 0 or a period)
    lag = delta(written[0], groups[0][0][0])
    expect([0, 1024]).to include(lag)
    expect(groups.map { |g| delta(lag, g[0][0]) & 0xffff_ffff }).to eq(written.map { |f| f & 0xffff_ffff })
    stats = @link.output.stats
    expect(stats[:timed_dropped]).to eq(0)
    expect(@link.feedback.untimed).to eq(0)

    # (spread: no two positions on one frame, most cycles holding several
    # at their own offsets; plain writes put every one at offset 0)
    gaps = groups.each_cons(2).map { |a, b| delta(a[0][0], b[0][0]) }
    expect(gaps.min).to be > 0
    offsets = groups.map { |g| delta(groups[0][0][0], g[0][0]) % 1024 }
    expect(offsets.uniq.length).to be > groups.length / 2
    expect(gaps.sort[gaps.length / 2]).to be_between(48_000 / rate, 3 * 48_000 / rate) # (5 ms or a little more: the link's passes)
  end

  it 'writes a SysEx after the timed values written before it, never ahead of them' do
    8.times { |i| @link.feedback.nrpn(16, 129, 1000 + i) }
    @link.write_sysex([0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]) # (the identity request: the fake unit answers it)
    expect(wait_until(timeout: 5) { @surface.frames.length >= 33 }).to eq(true)
    kinds = @surface.frames.map { |_, b| b[0] == 0xF0 ? :sysex : :value }
    expect(kinds).to eq([:value] * 32 + [:sysex])
  end
end
