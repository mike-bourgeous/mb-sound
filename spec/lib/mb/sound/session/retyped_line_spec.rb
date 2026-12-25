# A track's line typed again while it plays hands over what is running (phases,
# envelopes, delay lines, the place in a clip or a tween), never what the line
# says: from the bar it lands on, the new line is what plays.
#
# The table types a line again with one thing changed and compares it with a
# session that had the new line from the start, three bars after the landing, once the
# running state it began with has died away: sample for sample.
RSpec.describe("A playing track's line typed again", :aggregate_failures) do
  after { MB::Sound.rewind }

  bar = 96_000

  # An offline Session that +steps+ (a Proc given a Player) plays; the mono mix.
  # Player#to(bars) renders up to there.
  player = Struct.new(:session, :sound) do
    def to(bars) = (session.process_buffer while session.frame < bars * 96_000)
    def source = sources.last
    def sources = session.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource)
    def notes(clip = source.clip) = clip.events.map { |e| e.value.to_i }
    def track = session.arrangement.tracks[:x]
  end

  define_method(:play) do |bars, size: 800, &steps|
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size, raise_errors: true)
    pl = player.new(s, MB::Sound)
    MB::Sound::Session.with_context(session: s) do
      instance_exec(pl, &steps)
      pl.to(bars)
    end
    Numo::DFloat.cast(out.captured[0])[0...bars * bar]
  ensure
    s&.close
    MB::Sound.rewind
  end

  s = MB::Sound
  a1, c2, d2, e2, r = s::A1, s::C2, s::D2, s::E2, s::R
  voice = ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(1500, resonance: 0.2) * v.amp_env(0.01, 0.2, 0.6, 0.1) } }
  riff = s.seq(a1, r, c2, !a1).n8.loop
  # (a line: its clip, instrument, or options, and its block)
  line = ->(*values, **options, &patch) { ->(_) { s.track(:x, *values, **options, &patch) } }
  notes = ->(clip) { line.(clip, &voice) }
  after_voice = ->(&fx) { line.(riff) { |c| fx.(voice.(c)) } }
  in_voice = ->(&v) { line.(riff) { |c| c.synth(voices: 1, mono: true, &v) } }
  cc = ->(number, *more) { riff.with_controls([s::Sequence::ControlLane.new(:cc, number, [[0, 0.7], *more])]) }
  mod = ->(clip, number, **options) { line.(clip) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(v.cc(number, **options)) * v.amp_env } } }
  chain = ->(low, high) { s::Filter::FilterChain.new(low.hz.lowpass, high.hz.highpass) }

  # { what changed => [the line, the line typed again] }
  retypes = {
    'a setting' => [in_voice.() { |v| v.hz.saw.lp4(1500) * v.amp_env }, in_voice.() { |v| v.hz.saw.lp4(700) * v.amp_env }],
    "a controller's smoothing" => [mod.(cc.(1, [1/4r, 0.1]), 1, range: 200..800), mod.(cc.(1, [1/4r, 0.1]), 1, range: 200..800, smooth: 0.3)],
  }
  more = {
    'legato: of a glide' => [in_voice.() { |v| v.hz.glide(100.ms).saw * v.amp_env }, in_voice.() { |v| v.hz.glide(100.ms, legato: true).saw * v.amp_env }],
    "a controller's range" => [mod.(cc.(1), 1, range: 200..800), mod.(cc.(1), 1, range: 200..4000)],
    'the controller' => [mod.(cc.(1), 1, range: 200..800), mod.(cc.(1), 74, range: 200..800)],
    'an adaptive smooth' => [after_voice.() { |x| x.smooth(1.ms..5.ms) }, after_voice.() { |x| x.smooth(3.ms..9.ms) }],
    'the filters of a chain' => [after_voice.() { |x| x.filter(chain.(800, 100)) }, after_voice.() { |x| x.filter(chain.(300, 50)) }],
  }
  slow = SlowTier.slow_tier(more.keys, keep: 0)

  retypes.merge(more.slice(*slow)).each do |what, (old, new)|
    it "plays the new line with #{what} changed" do
      kept = play(6) { |p| old.(p); s.bg(:x) }
      fresh = play(6) { |p| new.(p); s.bg(:x) }
      again = play(6) { |p| old.(p); s.bg(:x); p.to(1.5); new.(p) }
      last = 5 * bar...6 * bar
      # (-100 dB: what a filter's or a delay's old tail still leaves)
      expect((again[last] - fresh[last]).abs.max).to be < 1e-5 * [fresh[last].abs.max, 1e-2].max
      expect((again[last] - kept[last]).abs.max).to be > 1e-3
      expect(again[0...(1.8 * bar).to_i]).to eq(kept[0...(1.8 * bar).to_i]) unless what == 'level:' # (as a fader: at once)
    end
  end

  # A setting a node keeps in an instance variable is not state, whichever node
  # it is: a line typed again with another strike rule kept the old one, and a
  # bass went silent (a review of touching notes that strike).
  it "keeps each notes node's settings, and takes the state of the one before" do
    kind = Class.new(MB::Sound::Notes::Trigger) do
      def initialize(stream, legato:)
        super(stream)
        @legato = legato
        @count = 0
      end
      attr_accessor :legato, :count
    end
    stream = one.stream
    old = kind.new(stream, legato: true)
    old.count = 5
    new = kind.new(stream, legato: false)
    new.carry_restore(old.plan_snapshot)
    expect([new.legato, new.count]).to eq([false, 5])
  end
end
