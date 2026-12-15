# A knob in a literal's place reads in the literal's unit (live-params-2):
# a bound `delay(40.samples)` was read as 40 seconds, a bound period
# `drift(3.ms)` as 0.003 Hz, and a bound reduction `tremolo(depth:
# 12.db)` as a trough gain of 3.98 (12.db's gain) instead of 0.25.  Each
# bound setting plays the same samples as its literal at the knob's
# starting value, then moves them when turned.
RSpec.describe(MB::Sound::Arrangement::LiteralBinding, :aggregate_failures) do
  after { MB::Sound.rewind }

  # Track :x's patch +patch+ from a looping clip, bound by +bind+ (a Hash
  # for MB::Sound.bind) before it plays, rendered +buffers+ 128-sample
  # buffers; +turn+ ([knob, value]) turns a knob after the first 20.
  def render(patch, bind: nil, turn: nil, buffers: 60)
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 128)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 128)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:x, &patch)
      expect(MB::Sound.bind(:x, bind)).to include('next launch') if bind
      MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3, MB::Sound::G3).n8.loop)
    end
    buffers.times do |i|
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(*turn) } if turn && i == 20
      s.process_buffer
    end
    [Numo::DFloat.cast(out.captured[0]), s]
  ensure
    s&.close
  end

  {
    'a delay time in samples' => [->(c) { c.synth(voices: 1) { |v| v.hz.saw.delay(40.samples, feedback: 0.3) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }, { delay: :time }, 80],
    'a drift rate given as a period' => [->(c) { c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) * MB::Sound.drift(3.ms, range: 0.5..1.0, seed: 6) } }, { drift: :rate }, 6.ms],
    'a tremolo depth in dB of reduction' => [->(c) { c.synth(voices: 1) { |v| v.hz.saw.tremolo(5, depth: 12.db) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }, { tremolo: :depth }, -3.db],
  }.each do |what, (patch, bind, to)|
    it "binds #{what}: the same samples at the knob's start, then the knob moves them" do
      plain, = render(patch)
      bound, = render(patch, bind: bind)
      expect(bound.length).to eq(plain.length)
      # (bit for bit, or float rounding: a tremolo's node depth runs its
      # gain law in float32; the start rule's -96 dB)
      expect((bound - plain).abs.max).to be <= 1e-6
      kn = :"x/#{bind.values.first}"
      turned, = render(patch, bind: bind, turn: [kn, to])
      expect((turned - plain).abs.max).to be > 1e-3
    end
  end
end
