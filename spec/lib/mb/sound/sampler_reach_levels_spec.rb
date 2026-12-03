require_relative '../../../support/sf2_writer'

# Playback levels by pitch reach (sampler-reach-2; study research-sampler-read,
# its variant B): a sampler voice's tables keep only the band-limited levels
# its notes can read, and grow inside a buffer when a bend, glide, tuning,
# legato move, or pitch mark reaches past them.  Everything here must play
# byte for byte what every level plays.
RSpec.describe('sampler levels by pitch reach', :aggregate_failures) do
  let(:m) { MB::Sound }
  let(:seq) { MB::Sound::Sequence }

  # Broadband noise bursts (deterministic), so every level differs.
  def burst(n, seed, decay: 3000.0)
    r = Random.new(seed)
    Array.new(n) { |i| (r.rand * 2 - 1) * 0.6 * Math.exp(-i / decay) }
  end

  # A melodic font: three zones with different roots and rates (one
  # pitched far up, one pitched down and looping, one at 32 kHz).
  def piano_path
    path = tmp_path('piano.sf2')
    samples = [
      { name: 'low', data: burst(6000, 1), rate: 44_100, pitch: 36 },
      { name: 'mid', data: burst(5000, 2, decay: 1e9), rate: 32_000, pitch: 76, loop: [1000, 4000] },
      { name: 'high', data: burst(4000, 3), rate: 44_100, pitch: 74 },
    ]
    zones = [
      { key_range: [21, 47], sample_id: 0 },
      { key_range: [48, 71], sample_id: 1, sample_modes: 1 },
      { key_range: [72, 108], sample_id: 2 },
    ]
    SF2Writer.write(path, samples: samples, instruments: [{ name: 'Piano', global: { release_vol_env: -2000 }, zones: zones }],
                          presets: [{ name: 'Piano', program: 0, zones: [{ instrument: 0 }] }])
  end

  # A drum kit font: one-key noise hits at 44.1 kHz, each at its key's pitch.
  def kit_path
    path = tmp_path('kit.sf2')
    keys = [36, 38, 42]
    samples = keys.each_with_index.map { |k, i| { name: "k#{k}", data: burst(3000, 10 + i, decay: 600.0), rate: 44_100, pitch: k } }
    zones = keys.each_with_index.map { |k, i| { key_range: [k, k], sample_id: i } }
    SF2Writer.write(path, samples: samples, instruments: [{ name: 'Kit', zones: zones }],
                          presets: [{ name: 'Kit', program: 0, bank: 128, zones: [{ instrument: 0 }] }])
  end

  def note(start, length, key, vel = 0.8)
    seq::Event.new(start: start, length: length, value: key, velocity: vel)
  end

  # Renders +frames+ of track :x (built by +build+, given the Session's
  # clip) at +size+-frame buffers in a non-realtime Session, calling
  # +at+'s Procs (by buffer index) in the Session's context; returns the
  # float output's bytes, both channels, and the voices.
  def render(build, clip, size:, frames: 48_000, plans: true, at: {}, setup: nil)
    m.rewind
    m.seed(5)
    was = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = plans
    s = m::Session.new(output: m::NullOutput.new(channels: 2, buffer_size: size, sleep: false), realtime: false)
    out = []
    m::Session.with_context(session: s) {
      m.bpm 120
      setup&.call
      m.track(:x, &build)
      m.bg(:x, clip)
    }
    (frames / size).times do |i|
      m::Session.with_context(session: s, &at[i]) if at[i]
      out << s.process_buffer.map(&:dup)
    end
    voices = ObjectSpace.each_object(m::GraphNode::SamplerVoice).to_a
    [out.transpose.map { |c| SpecBuffers.join(c).to_binary }, voices]
  ensure
    MB::Sound::Plan.enabled = was
    s&.close
    m.tuning(a4: 440)
    m.rewind
  end

  # Renders with tables by reach (the default in specs: no realtime
  # Session, not live) and with every level (as a realtime Session builds
  # them), from fresh fonts; expects the same bytes and returns the reach
  # run's voices.
  def expect_identical(font, build_of, clip, sizes: [128, 256, 800], **opts)
    sizes.each do |size|
      [true, false].each do |plans|
        reach, voices = render(build_of.(m.sf2(font.call, preset: 0)), clip, size: size, plans: plans, **opts)
        full = begin
          allow(m::Sampler::Reach).to receive(:growable?).and_return(false)
          render(build_of.(m.sf2(font.call, preset: 0)), clip, size: size, plans: plans, **opts)[0]
        ensure
          allow(m::Sampler::Reach).to receive(:growable?).and_call_original
        end
        expect(reach.map(&:bytesize)).to eq(full.map(&:bytesize))
        expect(reach == full).to eq(true), "#{size}-frame buffers, plans #{plans}: the reach render differs from every level"
        yield voices, size, plans if block_given?
      end
    end
  end

  let(:piano_font) { -> { piano_path } }
  let(:kit_font) { -> { kit_path } }

  # Bytes of level data behind +specs+.
  def spec_bytes(specs)
    specs.flat_map { |sp| sp[2] }.uniq(&:__id__).sum(&:byte_size)
  end

  it 'builds only the levels the regions reach, and stops a kernel call that would read past them (C and Ruby alike)' do
    inst = m.sf2(piano_path, preset: 0)
    inst = inst.layers[0] if inst.layers
    full, = inst.kernel_tables(0, 48_000)
    fresh = m.sf2(piano_path, preset: 0)
    fresh = fresh.layers[0] if fresh.layers
    reach, rows = fresh.kernel_tables(0, 48_000, up: 0.0)
    expect(reach.grep(m::Wavetable::PartialSpec).length).to be >= 2
    expect(spec_bytes(reach)).to be < spec_bytes(full) * 0.8

    # A note on key 60 (the 32 kHz zone rooted at 76) bent up three octaves
    # passes its table's reach: both kernels stop with the table and speed,
    # leaving the state, counters, and random state as they were
    [m::FastSampler.method(:play), m::Sampler::KernelRuby.method(:play)].each do |k|
      state = Numo::DFloat.zeros(m::Sampler::KernelRuby::STATE_LENGTH)
      state[m::Sampler::KernelRuby::LAST_REGION] = -1
      counters = Numo::DFloat.zeros(128)
      rng = Numo::UInt64[7]
      trig = Numo::SFloat.zeros(64)
      trig[3] = 1
      hz = m.tuning.frequency_of(96).to_f
      cfg = [440.0, 64, -1, 3, nil, 0.0, 144, 1]
      out = k.call(Numo::SFloat.zeros(64), reach, rows, state, counters, rng, [trig, 60.0, hz, nil, 0.0, 0.0, nil], cfg)
      t = rows[1, m::Sampler::KernelRuby::TABLE].to_i
      expect(out).to eq([t, out[1]])
      expect(out[1]).to be > reach[t].reach_limit
      expect(state.to_a).to eq([*Array.new(20, 0.0), 0.0, -1.0, 0.0])
      expect(counters.sum).to eq(0)
      expect(rng[0]).to eq(7)
      ok = k.call(Numo::SFloat.zeros(64), reach, rows, state, counters, rng, [trig, 60.0, nil, nil, 0.0, 0.0, nil], cfg)
      expect(ok).to be_a(Numo::SFloat)
    end
  end

  it 'builds every level for a carrying rebuild whose tables reach less than the voice it takes over' do
    inst = m.sf2(piano_path, preset: 0)
    inst = inst.layers[0] if inst.layers
    old = m::GraphNode::SamplerVoice.new(inst, trigger: 0.0, number: 40, transpose: 12)
    same = m::GraphNode::SamplerVoice.new(inst, trigger: 0.0, number: 40, transpose: 12)
    lower = m::GraphNode::SamplerVoice.new(inst, trigger: 0.0, number: 40, transpose: -5)
    expect([old.up, lower.up]).to eq([12.0, -5.0]) # (nothing moves their pitch: exact reaches)
    expect(same.carry_fits?(old)).to eq(true)
    expect(same.up).to eq(12.0)
    expect(lower.carry_fits?(old)).to eq(true)
    expect(lower.up).to be_nil
    expect(lower.instance_variable_get(:@specs).grep(m::Wavetable::PartialSpec)).to be_empty
  end

  it 'plays a piano with a wheel sweep to the edges of its range, then a 24-semitone bend past the reach, exactly as every level' do
    clip = seq::Clip.new([note(0r, 1/4r, 36), note(1/4r, 1/4r, 60), note(1/2r, 1/4r, 84), note(3/4r, 1/4r, 47)], length: 1r, loop: true, align: :launch,
                         controls: [seq::ControlLane.new(:bend, nil, [[0r, 0.0], [1/16r, 1.0], [1/8r, -1.0], [3/16r, 0.5], [5/16r, 1.0], [9/16r, -1.0]], range: 2)])
    expect_identical(piano_font, ->(inst) { ->(c) { inst.sampler(c, voices: 4) } }, clip, frames: 96_000)

    # (24 semitones up: past the low zone's reach from key 40, and the high
    # zone's from key 90)
    wide = seq::Clip.new([note(0r, 1/2r, 40), note(1/2r, 1/2r, 90)], length: 1r, loop: true, align: :launch,
                         controls: [seq::ControlLane.new(:bend, nil, [[0r, 0.0], [1/8r, 1.0], [5/8r, 1.0]], range: 24)])
    expect_identical(piano_font, ->(inst) { ->(c) { inst.sampler(c, voices: 2) } }, wide, frames: 96_000) do |voices|
      expect(voices.sum(&:grows)).to be > 0 # (a bend 12 semitones up grew the tables inside a buffer)
    end
  end

  it 'plays a glide, a legato move in a mono synth, and a tuning change mid-note exactly as every level' do
    # (gliding down from 88 to 64 and 40, so the old pitch reads the new
    # note's zone two octaves up; then the tuning up an octave, mid-note)
    clip = seq::Clip.new([note(0r, 3/8r, 88), note(1/4r, 3/8r, 64), note(5/8r, 3/8r, 40)], length: 1r, loop: true, align: :launch)
    glide = ->(inst) { ->(c) { c.synth(voices: 1, mono: true) { |v| inst.play(v, freq: v.hz.glide(0.1)) } } }
    retune = { 330 => -> { m.tuning(a4: 880) } }
    expect_identical(piano_font, glide, clip, sizes: [256, 800], at: retune, frames: 96_000) do |voices|
      expect(voices.sum(&:grows)).to be > 0
    end
  end

  it 'plays a kit with its tune knob swept across -24..+24 semitones while it renders exactly as every level' do
    beat = seq::Clip.new([note(0r, 1/8r, 36), note(1/8r, 1/8r, 42), note(1/4r, 1/8r, 38), note(3/8r, 1/8r, 42)], length: 1/2r, loop: true, align: :launch)
    tune = ->(inst) {
      ->(c) { inst.sampler(c, voices: 4, transpose: m::GraphNode.build_value(m.knob(:tune)).to_f) }
    }
    turns = {}
    [[10, -12], [25, 0], [40, 7], [55, 24], [70, -3]].each { |b, v| turns[b] = -> { m.turn(:tune, v) } }
    expect_identical(kit_font, tune, beat, sizes: [128, 800], at: turns, frames: 48_000, setup: -> { m.knob(:tune, -24, range: -24..24) }) do |voices|
      # (each turn rebuilt the track: voices at each transpose, their
      # tables reaching it)
      expect(voices.map(&:up).compact.uniq).to include(-21.0, 27.0)
    end
  end
end
