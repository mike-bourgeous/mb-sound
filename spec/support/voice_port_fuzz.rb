require 'stringio'

# Voice port fuzz: random lines about a track whose voices read what isn't
# theirs, against the same track that reads it once, after the voices
# (spec/lib/mb/sound/session/voice_port_fuzz_spec.rb).
#
# The voices' sum times an LFO is the sum of each voice times that LFO, whatever
# the voices do meanwhile: `synth { |v| x * $l }` and `synth { |v| x } * $l` are
# the same sound as voices join (their number is a knob), leave, are stolen,
# sleep, and wake, and as the line is typed again under held notes.  So nothing
# is written twice, and any source will do: a shared LFO, one of the track's, a
# bus read in the voice block or before it, a knob, with a wire or without.
#
# - :raised a line raises, or the session stops
# - :gone   a player that plays in one has stopped in the other
# - :sound  they don't sound the same
#
#   FUZZ_SEED=12 bundle exec rspec spec/lib/mb/sound/session/voice_port_fuzz_spec.rb
#   FUZZ=200 bundle exec rspec spec/lib/mb/sound/session/voice_port_fuzz_spec.rb
module VoicePortFuzz
  RATE = 48_000
  SIZES = [128, 367, 800].freeze
  # What the two may differ by, of the reference's peak (single precision, and
  # a filter-free sum of a few voices).
  TOLERANCE = 1e-3
  # The seconds after a line.  All of them are compared.
  SECONDS = 1.3
  AGAIN = 2.6

  # (notes that overlap, so that voices are stolen, and a rest in which all sleep)
  NOTES = 'events([0r, 5/8r, 60, 0.9], [1/16r, 1/8r, 67, 0.4], [1/8r, 1/8r, 55, 0.7], [3/16r, 1/4r, 62, 0.6], [1/4r, 1/16r, 70, 0.8], [5/8r, 1/16r, 58, 0.5], length: 1r).loop'.freeze

  # { kind of voice => its code }.  The first runs in plans, all voices together;
  # the second sleeps between its notes; the third in part.
  VOICES = {
    fused: 'v.hz.sine * v.amp_env(0.01, 0.1, 0.6, 0.1)',
    sleeper: 'v.hz.sine.unison(2, detune: 0.1) * v.amp_env(0.01, 0.1, 0.6, 0.1)',
    delayed: '(v.hz.sine * v.amp_env(0.01, 0.1, 0.6, 0.1)).delay(0.003)',
  }.freeze

  # A kit's drums sleep between their hits, each by itself.
  HITS = "grid(16, kick: 'X.......X.......', snare: '....X...........', hat: 'x.x.x...........').loop".freeze
  DRUMS = { kick: '60.hz.sine * h.env(0.2)', snare: 'h.noise * h.env(0.05) * 0.3', hat: '900.hz.sine * h.env(0.03) * 0.3' }.freeze

  # { source => [before the synth, where it is read] }
  SOURCES = {
    lfo: ['', '($l * 0.3 + 0.5)'],
    own: ['l = 3.hz.lfo; ', '(l * 0.3 + 0.5)'],
    bus: ['', '(bus(:k).mono * 2 + 0.5)'],
    bus_before: ['b = bus(:k).mono; ', '(b * 2 + 0.5)'],
    knob: ['', 'knob(:g)'],
    lazy: ['q = nil; ', '((q ||= 3.hz.lfo) * 0.3 + 0.5)'],
    all: ['b = bus(:k).mono; l = 3.hz.lfo; ', '($l * 0.3 + b + l * 0.2 + knob(:g))'],
  }.freeze

  KINDS = [*VOICES.keys, :kit].product(SOURCES.keys).freeze

  # (what he does as he makes a track comes most: the number of voices, the
  # line again, knobs)
  OPS = { voices: 6, again: 4, turn: 3, undo: 1, share: 2, unshare: 1, mute: 1, unmute: 2, stop: 1, bg: 2, wire: 1, unwire: 1 }.freeze

  Step = Struct.new(:op, :arg)
  Failure = Struct.new(:seed, :kind, :size, :relation, :what, :lines, :steps) do
    def to_s = "#{"seed #{seed}, " if seed}#{kind.join(' ')}, #{size} frames: #{relation}: #{what}\n  lines:\n    #{lines.join("\n    ")}#{"\n  (FUZZ_SEED=#{seed} repeats it)" if seed}"
  end

  module_function

  def track_x(kind, inside)
    before, source = SOURCES.fetch(kind[1])
    read = " * #{source}"
    if kind[0] == :kit
      drums = DRUMS.map { |n, c| "voice(#{n.inspect}) { |h| #{c}#{read if inside} }" }.join('; ')
      return "track(:x, #{HITS}) { |c| #{before}kit(c, seed: 3) { #{drums} }#{read unless inside} }"
    end

    voice = VOICES.fetch(kind[0])
    "track(:x, #{NOTES}) { |c| #{before}c.synth(voices: 3, seed: 3) { |v| #{voice}#{read if inside} }#{read unless inside} }"
  end

  def start(kind, inside)
    [
      '$l = 2.hz.lfo; knob :g, 0.5, range: 0.0..2.0',
      'track(:k, seq(C2, R, G2, R).n8.loop) { |c| c.tone.sine * c.amp_env(0.01, 0.1, 0.5, 0.1) * 0.2 }; bg :k, on: :now; level :k, 0',
      'track(:y, seq(C2).n1.loop) { |c| 90.hz.sine * 1e-9 * ($l * 0.5 + 0.5) }; bg :y, on: :now',
      track_x(kind, inside),
      'bg :x, on: :now',
    ]
  end

  def kind_of(seed) = KINDS[seed % KINDS.length]

  def steps(seed, length: 8)
    rng = Random.new(seed)
    ops = OPS.flat_map { |k, n| [k] * n }
    Array.new(length) { Step.new(ops.sample(random: rng), rng.rand) }
  end

  # The first Failure of history +seed+, or nil.
  def run_seed(seed, counts: Hash.new(0), sizes: SIZES) = try(steps(seed), kind_of(seed), seed: seed, counts: counts, sizes: sizes)

  # As #run_seed, of +steps+ ([op, 0..1] each, or an op) on a track of +kind+.
  def try(steps, kind, seed: nil, counts: Hash.new(0), sizes: SIZES)
    steps = steps.map { |s| s.is_a?(Step) ? s : Step.new(*s, *(s.is_a?(Array) ? [] : [0.0])) }
    sizes.each { |z| (f = Run.new(steps, kind, seed, z, counts).failure) and return f }
    nil
  end

  # +f+ with the steps taken out that it doesn't need.
  def shrink(f)
    i = f.steps.length - 1
    while i >= 0
      g = try(f.steps[0...i] + f.steps[(i + 1)..], f.kind, seed: f.seed, sizes: [f.size])
      f = g if g && g.relation == f.relation
      i = [i, f.steps.length].min - 1
    end
    f
  end

  # A session and what it is told.
  class Side
    def initialize(size)
      MB::Sound.rewind
      MB::Sound.seed(1)
      @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true)
      MB::Sound::Session.instance_variable_set(:@default, @session)
      @size = size
    end

    def type(line)
      out, err = $stdout, $stderr
      $stdout = $stderr = StringIO.new
      MB::Sound::Session.with_context(session: @session) { MB::Sound::Take.console_binding.eval(line) }
    ensure
      $stdout, $stderr = out, err
    end

    # The left channel of the next +seconds+.
    def play(seconds)
      left = (seconds * RATE).round
      out = []
      while left > 0
        n = [@size, left].min
        out << @session.process_buffer(n)[0].dup
        left -= n
      end
      Numo::DFloat.cast(SpecBuffers.join(out))
    end

    def players = @session.players.keys.sort

    def close = @session.close
  end

  # One history at one buffer size: read in the voices, then after them.
  class Run
    attr_reader :failure

    def initialize(steps, kind, seed, size, counts)
      @steps, @kind, @seed, @size, @counts = steps, kind, seed, size, counts
      default = MB::Sound::Session.instance_variable_get(:@default)
      @typed = [VoicePortFuzz.track_x(kind, true)]
      @failure = catch(:failed) {
        script = plan
        heard = side(true, script)
        want = side(false, script)
        heard.zip(want).each_with_index { |((a, plays), (b, all)), i|
          fail!(:gone, "#{((all - plays) | (plays - all)).join(', ')} plays in one alone after the last line", i) unless all == plays
          compare(a, b, i)
        }
        nil
      }
    ensure
      MB::Sound::Session.instance_variable_set(:@default, default)
      MB::Sound.rewind
    end

    private

    def fail!(relation, what, upto = -1) = throw(:failed, Failure.new(@seed, @kind, @size, relation, what, @typed[0..upto], @steps))

    # The lines of the steps that there is something to do for, nil first (the
    # sound as it starts); :again for the track's own.
    def plan
      wired = shared = muted = false
      plays = true
      turned = 0
      @steps.filter_map { |st|
        l = case st.op
            when :voices # (a kit has the drums it has)
              (turned += 1) && "turn :\"x/voices\", #{1 + (st.arg * 7).floor}" unless @kind[0] == :kit
            when :turn then (turned += 1) && "turn :g, #{(0.3 + st.arg * 0.6).round(2)}"
            when :undo then (turned -= 1) && 'undo' if turned > 0
            when :again then :again
            when :share then (shared = true) && 'bg :b, $l * 0.05, on: :now' unless shared
            when :unshare then (shared = false) || 'stop :b, on: :now' if shared
            when :mute then (muted = true) && 'mute :x, on: :now' unless muted || !plays
            when :unmute then (muted = false) || 'unmute :x, on: :now' if muted
            when :stop then (plays = false) || 'stop :x, on: :now' if plays && !muted
            when :bg then (plays = true) && 'bg :x, on: :now' if !plays
            when :wire then (wired = true) && 'wire :g, $l, 0.2' unless wired
            when :unwire then (wired = false) || 'unwire :"g/lfo"' if wired
            end
        next unless l

        # (`undo` is for the line just before: turns only)
        turned = 0 unless %i[voices turn undo].include?(st.op)
        @counts[st.op] += 1
        @typed << (l == :again ? @typed[0] : l)
        l
      }.unshift(nil)
    end

    def side(inside, script)
      s = Side.new(@size)
      VoicePortFuzz.start(@kind, inside).each { |l| s.type(l) }
      script.each_with_index.map do |l, i|
        s.type(l == :again ? VoicePortFuzz.track_x(@kind, inside) : l) if l
        [s.play(l == :again ? AGAIN : SECONDS), s.players]
      rescue StandardError => e
        raise if e.is_a?(NameError)

        fail!(:raised, "#{'(read after the voices) ' unless inside}#{e.class}: #{e.message.lines.first.chomp} (#{e.backtrace.grep(%r{lib/mb}).first(3).map { |x| x[%r{[^/]+\z}] }.join(', ')})", i)
      end
    ensure
      s&.close
    end

    def compare(a, b, i)
      peak = [b.abs.max, 0.04].max
      d = (a - b).abs
      off = d.max / peak
      @counts[:furthest] = [@counts[:furthest], off].max
      fail!(:sound, "#{off.round(5)} of the peak (#{peak.round(3)}) apart, from #{(d.gt(TOLERANCE * peak).where[0] / RATE.to_f).round(3)} s after the last line", i) if off > TOLERANCE
    end
  end
end
