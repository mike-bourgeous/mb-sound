require 'stringio'

# Port fuzz: random lines about a track whose sound is made inside `.oversample`,
# against the same sound without it (spec/lib/mb/sound/session/port_fuzz_spec.rb).
#
# Two sessions hear one history.  In the first the track's code has
# `.oversample(2)`, and a `wire` line is a wire.  In the second the code is plain
# and has every wire's source written in it, by an amount that is a knob at 0: a
# wire is a turn of that, an `unwire` a turn back.  Every other line is typed in
# both.  The tracks are made of sines, so what oversampling cleans up isn't there,
# and once a line has settled the two have to sound the same: whatever else reads
# what the container reads (a shared LFO, a stereo sound, a note's strike), when
# the track is typed again, stopped, or muted.
#
# - :raised a line raises, or the session stops
# - :gone   a player that plays outside has stopped
# - :sound  inside doesn't sound as outside does
#
#   FUZZ_SEED=12 bundle exec rspec spec/lib/mb/sound/session/port_fuzz_spec.rb
#   FUZZ=200 bundle exec rspec spec/lib/mb/sound/session/port_fuzz_spec.rb
module PortFuzz
  RATE = 48_000
  SIZES = [128, 367, 800].freeze
  # What the two may differ by, of the reference's peak.  (A wire or a turn begins
  # up to 0.4 ms later: what is inside has read the knob for its filter.)
  TOLERANCE = 1.5e-2
  # What a kind may differ by besides, for each time its line is typed again: what
  # goes on across the line (the chorus's LFO) had been read 0.4 ms ahead, and goes on
  # from there (graph_nodes.md, Open).  Measured: 0.004 a line.
  AGAIN_DRIFT = { chorus: 6e-3 }.freeze
  # How late (frames) what is inside may be once its track was muted: as that wakes,
  # it still has what it had read ahead, for its filter.
  LATE = 48
  # The seconds after a line (longer than what a reader that waits can keep), and
  # those compared at their end.
  SECONDS = 1.7
  HEARD = 1.0
  # And after the track's line again, which lands on the next bar: what is inside
  # starts with its filters empty there, a click under a held note.
  AGAIN = 3.2

  NOTES = 'events([0r, 3/16r, 60, 0.9], [1/4r, 1/4r, 67, 0.4], [5/8r, 1/8r, 55, 0.7], [7/8r, 1/16r, 62, 0.6], length: 1r).loop'.freeze
  ENV_ = 'v.amp_env(0.02, 0.1, 0.6, 0.1)'.freeze

  # { kind => the code of track :x }: OS is where `.oversample(2)` stands, G the
  # knob :g with what is wired to it.
  CODE = {
    # (the LFO and the knob are read inside)
    lfo: "c.synth(voices: 3, seed: 3) { |v| (v.hz.sine * ($l * 0.3 + 0.5) * G)OS * #{ENV_} }",
    # (in it: a whole synth, whose notes and controls come from outside)
    synth: "c.synth(voices: 3, seed: 3) { |v| v.hz.sine * ($l * 0.3 + 0.5) * G * #{ENV_} }OS",
    # (the LFO as it is, a second operand, and where it pans)
    bare: "c.synth(voices: 3, seed: 3) { |v| (v.hz.sine * $l * G)OS * #{ENV_} }",
    pan: "c.synth(voices: 3, seed: 3) { |v| v.hz.sine * #{ENV_} * G }.pan($l * 0.5)OS",
    # (a stereo sound beside its own copy)
    stereo: "z = c.synth(voices: 3, seed: 3) { |v| (v.hz.sine * #{ENV_} * G).pan(0.3) }; z * 0.5 + (z * 0.5)OS",
    # (with a gain between, which asks one side again before the other: ChannelFrames)
    gain: "z = c.synth(voices: 3, seed: 3) { |v| (v.hz.sine * #{ENV_} * G).pan(0.3) } * 0.5; z + zOS",
    # (one side inside, the other not)
    side: "z = c.synth(voices: 3, seed: 3) { |v| (v.hz.sine * #{ENV_} * G).pan(0.3) } * 0.5; z + channels(z.leftOS, z.right)",
    # (what an effect makes of one channel)
    echo: "z = c.synth(voices: 3, seed: 3) { |v| v.hz.sine * #{ENV_} * G }.ping_pong(0.11, feedback: 0.3) * 0.5; z + zOS",
    chorus: "z = c.synth(voices: 3, seed: 3) { |v| v.hz.sine * #{ENV_} * G }.chorus; z * 0.5 + (z * 0.5)OS",
    # (a strike is one frame long, whatever the rate)
    strike: 'c.trigger.ping(330.hz, decay: 0.2)OS * G',
    # (and is read outside too)
    strikes: 't = c.trigger; (t.ping(330.hz, decay: 0.2)OS + t.ping(550.hz, decay: 0.1) * 0.1) * G',
  }.freeze

  # { source => [in a `wire` line, in the code of voice v] }
  SOURCES = { lfo: ['$l', '$l'], velocity: [':velocity', 'v.velocity'] }.freeze
  # The kinds with voices that hold the knob, so that a note's value can move it.
  PER_NOTE = %i[lfo synth bare pan stereo gain side echo chorus].freeze
  # Those whose LFO nothing else reads at first.
  ALONE = %i[lfo synth bare pan].freeze

  # (Not more voices: when they join is up to another thread, and their phase
  # with it.  A wire's range stays inside the knob's.)
  OPS = { share: 4, unshare: 1, again: 3, mute: 2, unmute: 3, stop: 1, bg: 2, wire: 4, unwire: 2, turn: 2 }.freeze

  Step = Struct.new(:op, :arg)
  Failure = Struct.new(:seed, :kind, :size, :relation, :what, :lines, :steps) do
    def to_s = "#{"seed #{seed}, " if seed}#{kind}, #{size} frames: #{relation}: #{what}\n  lines:\n    #{lines.join("\n    ")}#{"\n  (FUZZ_SEED=#{seed} repeats it)" if seed}"
  end

  module_function

  def amount(source) = :"a_#{source}"

  def track_x(kind, inside)
    g = 'knob(:g)'
    unless inside
      list = PER_NOTE.include?(kind) ? SOURCES.keys : [:lfo]
      g = "(knob(:g) + #{list.map { |s| "#{SOURCES[s][1]} * knob(#{amount(s).inspect})" }.join(' + ')})"
    end
    "track(:x, #{NOTES}) { |c| #{CODE.fetch(kind).sub('OS', inside ? '.oversample(2)' : '').gsub('G', g)} }"
  end

  def start(kind, inside)
    [
      '$l = 2.hz.lfo; knob :g, 0.5, range: 0.0..2.0',
      *(SOURCES.keys.map { |s| "knob #{amount(s).inspect}, 0.0, range: 0.0..1.0" } unless inside),
      # (the wires' LFO runs in both, wired or not)
      'track(:y, seq(C2).n1.loop) { |c| 90.hz.sine * 1e-9 * ($l * 0.5 + 0.5) }' + (ALONE.include?(kind) ? '' : '; bg :y, on: :now'),
      track_x(kind, inside),
      'bg :x, on: :now',
    ]
  end

  def kind_of(seed) = CODE.keys[seed % CODE.length]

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
      @size = size
    end

    def type(line)
      out, err = $stdout, $stderr
      $stdout = $stderr = StringIO.new
      MB::Sound::Session.with_context(session: @session) { MB::Sound::Take.console_binding.eval(line) }
    ensure
      $stdout, $stderr = out, err
    end

    # Both channels of the last HEARD of +seconds+.
    def play(seconds)
      err = $stderr
      $stderr = StringIO.new # (a source sampled twice says so; that is heard here)
      left = (seconds * RATE).round
      out = []
      while left > 0
        n = [@size, left].min
        b = @session.process_buffer(n)
        out << [b[0].dup, b[1].dup] if left <= HEARD * RATE + @size
        left -= n
      end
      [0, 1].map { |c| Numo::DFloat.cast(SpecBuffers.join(out.map { |b| b[c] }))[-(HEARD * RATE).round..] }
    ensure
      $stderr = err
    end

    def players = @session.players.keys.sort

    def close = @session.close
  end

  # One history at one buffer size: inside first, then outside.
  class Run
    attr_reader :failure

    def initialize(steps, kind, seed, size, counts)
      @steps, @kind, @seed, @size, @counts = steps, kind, seed, size, counts
      default = MB::Sound::Session.instance_variable_get(:@default)
      @typed = [PortFuzz.track_x(kind, true)]
      @failure = catch(:failed) {
        script = plan
        heard = side(true, script.map { |l| l && l[0] })
        want = side(false, script.map { |l| l && l[1] })
        heard.zip(want).each_with_index { |((a, plays), (b, all)), i|
          fail!(:gone, "#{(all - plays).join(', ')} stopped after the last line", i) unless all == plays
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

    # [the line inside, the line outside] of each step that there is something to
    # do for, nil first (the sound as it starts).
    def plan
      wires = {}
      shared = muted = false
      plays = true
      # (without another reader the shared LFO would rest while :x does, and only
      # in the session whose wire doesn't read it)
      alone = -> { !shared && ALONE.include?(@kind) }
      @steps.filter_map { |st|
        both = ->(l) { [l, l] }
        l = case st.op
            when :share then (shared = true) && both.('bg :b, $l * 0.05, on: :now') unless shared
            when :unshare then (shared = false) || both.('stop :b, on: :now') if shared && plays && !muted
            when :again then [PortFuzz.track_x(@kind, true), PortFuzz.track_x(@kind, false)]
            when :mute then (muted = true) && both.('mute :x, on: :now') unless muted || !plays || alone.()
            when :unmute then (muted = false) || both.('unmute :x, on: :now') if muted
            when :stop then (plays = false) || both.('stop :x, on: :now') if plays && !muted && !alone.()
            when :bg then (plays = true) && both.('bg :x, on: :now') if !plays
            when :wire
              s = (SOURCES.keys - wires.keys - (PER_NOTE.include?(@kind) ? [] : [:velocity]))
              s = s[(st.arg * s.length).floor] or next
              wires[s] = true
              ["wire :g, #{SOURCES[s][0]}, 0.4", "turn #{PortFuzz.amount(s).inspect}, 0.4"]
            when :unwire
              s = wires.keys[(st.arg * wires.length).floor] or next
              wires.delete(s)
              ["unwire :\"g/#{s}\"", "turn #{PortFuzz.amount(s).inspect}, 0.0"]
            when :turn then both.("turn :g, #{(0.45 + st.arg * 0.5).round(2)}")
            end
        next unless l

        @counts[st.op] += 1
        @typed << l[0]
        l
      }.unshift(nil)
    end

    def side(inside, script)
      s = Side.new(@size)
      MB::Sound::Session.instance_variable_set(:@default, s.instance_variable_get(:@session))
      PortFuzz.start(@kind, inside).each { |l| s.type(l) }
      script.each_with_index.map do |l, i|
        s.type(l) if l
        [s.play(l&.start_with?('track') ? AGAIN : SECONDS), s.players]
      rescue StandardError => e
        raise if e.is_a?(NameError) || !inside

        fail!(:raised, "#{e.class}: #{e.message.lines.first.chomp} (#{e.backtrace.grep(%r{lib/mb}).first(3).map { |x| x[%r{[^/]+\z}] }.join(', ')})", i)
      end
    ensure
      s&.close
    end

    def compare(a, b, i)
      peak = [b.map { |c| c.abs.max }.max, 0.04].max
      late = @typed[0..i].any? { |l| l.start_with?('mute') } ? LATE : 0
      off = (0..late).map { |l| a.zip(b).map { |x, y| (x[l..] - y[0...(y.length - l)]).abs.max }.max }.min / peak
      @counts[:furthest] = [@counts[:furthest], off].max
      drift = AGAIN_DRIFT.fetch(@kind, 0) * @typed[1..i].count { |l| l.start_with?('track') }
      fail!(:sound, "#{off.round(4)} of the peak (#{peak.round(3)}) apart after the last line", i) if off > TOLERANCE + drift
    end
  end
end
