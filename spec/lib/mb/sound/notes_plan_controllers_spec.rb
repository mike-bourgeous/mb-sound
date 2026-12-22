require_relative '../../../support/midi_list_source'

# Every pair of a voice's note and controller nodes in one planned region,
# in both orders, against the same patch without plans.  The nodes of a
# region on one stream read its events once and share the ones they filter
# by the same rule (Notes::PlanSupport::FeedGroup): pressure and pitch bend
# shared a rule that isn't the same, so in a one-voice synth, whose pitch
# reads the bend, aftertouch did nothing, and a patch that read pressure
# first lost the pitch wheel.  Two voices or more read channel controllers
# outside the voices, so only one voice puts them in one region.
RSpec.describe('nodes of a one-voice synth under plans', :aggregate_failures) do
  nodes = {
    bend: proc { |v| v.bend },
    bend_semitones: proc { |v| v.bend_semitones },
    pressure: proc { |v| v.pressure },
    aftertouch: proc { |v| v.aftertouch },
    poly_pressure: proc { |v| v.poly_pressure },
    mod: proc { |v| v.mod },
    cc20: proc { |v| v.cc(20) },
    velocity: proc { |v| v.velocity },
    number: proc { |v| v.number * 0.01 },
    lift: proc { |v| v.lift },
    trigger: proc { |v| v.trigger },
    legato_trigger: proc { |v| v.trigger(legato: true) },
    choke: proc { |v| v.choke },
    glide: proc { |v| v.hz.glide(0.02).freq * 0.001 },
    delayed_vibrato: proc { |v| v.vibrato(5, depth: 1, delay: 0.02) },
    envelope: proc { |v| v.amp_env(0.01, 0.05, 0.5, 0.05) },
  }

  before { @enabled = MB::Sound::Plan.enabled }

  after do
    MB::Sound::Plan.enabled = @enabled
    MB::Sound.rewind
  end

  # Overlapping notes with everything moving at a time of its own, all
  # controllers reset (CC 121), and everything moved again.
  def events
    e = MB::Sound::MIDI::Event
    at = ->(ms) { Rational(ms, 1000) }
    [
      e.note_on(60, 0.75, time: 0r), e.bend(0.5, time: at.(40)), e.channel_pressure(0.8, time: at.(70)), e.cc_raw(1, 90, time: at.(95)),
      e.poly_pressure(60, 0.6, time: at.(120)), e.cc_raw(20, 100, time: at.(145)), e.note_on(64, 0.4, time: at.(170)),
      e.note_off(60, 0.3, time: at.(200)), e.poly_pressure(64, 0.9, time: at.(225)), e.cc_raw(121, 0, time: at.(260)),
      e.bend(-0.25, time: at.(300)), e.channel_pressure(0.35, time: at.(330)), e.cc_raw(1, 30, time: at.(355)), e.cc_raw(20, 10, time: at.(380)),
      e.note_off(64, 0.7, time: at.(410)), e.note_on(67, 1.0, time: at.(440)), e.choke(67, time: at.(500)), e.cc_raw(99, 0, time: 10r),
    ]
  end

  def render(plans, buffers: 70, &patch)
    MB::Sound::Plan.enabled = plans
    MB::Sound.rewind
    MB::Sound.seed(1)
    g = MB::Sound.synth(MB::Sound::MIDI::Stream.new(MIDIListSource.new(events)), voices: 1, &patch)
    Numo::SFloat.hstack(Array.new(buffers) { g.sample(400).dup })
  end

  nodes.each do |name, a|
    it "moves #{name}" do
      out = render(true, &a)
      expect(out.max - out.min).to be > 0.05
    end

    it "plays #{name} then each other node as without plans" do
      nodes.each do |other, b|
        next if other == name

        patch = proc { |v| a.(v) * 0.5 + b.(v) * 0.25 }
        expect((render(true, &patch) - render(false, &patch)).abs.max).to be < 1e-5, "#{name} then #{other}"
      end
    end
  end

  it 'moves a mono voice by aftertouch and the pitch wheel at once' do
    patch = proc { |v| v.hz.sine * (0.2 + 0.8 * v.pressure) }
    out = render(true, &patch)
    expect(out[0...3_000].abs.max).to be_within(0.01).of(0.2)
    expect(out[6_000...12_000].abs.max).to be_within(0.01).of(0.84)
    expect((out - render(false, &patch)).abs.max).to be < 1e-4
  end
end
