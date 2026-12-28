require_relative '../../../../support/in_step_fuzz'

# Two tracks play a side each of one stereo sound.  Whatever one of them does (muted,
# waiting for its bar, stopped, typed again), its side has to come back in step with
# the other, as a shared mono sound does (GraphNode::ChannelFrames, Tee#readers).  The
# sides are the same signal, so where both sound they have to be equal.
RSpec.describe('the channels of a sound in more than one track') do
  # (never the same twice: a side that is late differs)
  let(:source) { '$y = (100.7.hz.sine * 0.1 + 0.05.hz.ramp).pan(0.0)' }

  def session(size)
    MB::Sound.seed(1)
    MB::Sound.rewind
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true)
  end

  after {
    @session&.close
    MB::Sound.rewind
  }

  def type(line) = MB::Sound::Session.with_context(session: @session) { MB::Sound::Take.console_binding.eval(line) }

  # Both channels of the last quarter of +seconds+.
  def play(seconds)
    n = (seconds * 48_000 / @session.buffer_size).ceil
    b = Array.new(n) { @session.process_buffer.map(&:dup) }.last((n / 4.0).ceil)
    [0, 1].map { |c| SpecBuffers.join(b.map { |x| x[c] }) }
  end

  # Fails unless the right side plays, and is the left one.
  def expect_in_step(what, within: 1e-6)
    l, r = play(2.6)
    expect(r.abs.max).to be > 0.01, "#{what}: the right side is silent"
    expect((l - r).abs.max).to be < within, "#{what}: #{(l - r).abs.max} apart in #{l.abs.max}"
  end

  left = 'bg :l, channels($y.left, 0.constant), on: :now'
  right = 'bg :r, channels(0.constant, $y.right)'
  now = "#{right}, on: :now"

  # what => [the lines before, the line that rests it, the line that brings it back]
  {
    'muted' => [[left, now], 'mute :r', 'unmute :r'],
    'silent as the other plays solo' => [[left, now], 'solo :l', 'unsolo :l'],
    'stopped, and resumed' => [[left, now], 'stop :r, on: :now', 'resume :r, on: :now'],
    'stopped, and typed again' => [[left, now], 'stop :r, on: :now', now],
    'waiting for its bar' => [[left], right, nil],
    'typed after a reader that never played' => [['$z = $y * 0.5', left], nil, now],
    'muted, where it plays both sides' => [['bg :l, channels($y.left * 1e-9, 0.constant), on: :now', 'bg :r, $y * 1, on: :now'], 'mute :r', 'unmute :r'],
  }.each do |what, (before, off, on)|
    it "comes back in step: #{what}" do
      # (less than a second, more than a second)
      [[0.27, 128], [0.8, 367], [1.5, 800]].each do |seconds, size|
        session(size)
        [source, *before].each { |l| type(l) }
        play(0.11)
        type(off) if off
        play(seconds)
        type(on) if on
        expect_in_step("#{what}, #{seconds} s, #{size} frames")
        @session.close
      end
    end
  end

  # (a track waits for its start again after a seek to before it.  Its side came back
  # late for good, and after more than a second of waiting the track stopped: also
  # where both read one mono sound)
  ['seek 0', 'rewind'].each do |line|
    { 'a side each' => now, 'the same side' => now.sub('right', 'left') }.each do |what, other|
      it "comes back in step after `#{line}` to before one track's start: #{what}" do
        [[0.27, 128], [0.8, 367], [1.9, 800]].each do |seconds, size|
          session(size)
          [source, left].each { |l| type(l) }
          play(seconds)
          type(other)
          play(0.3)
          type(line)
          play(seconds) # (it waits: silent)
          expect_in_step("#{what}, #{seconds} s, #{size} frames")
          @session.close
        end
      end
    end
  end

  it 'comes back in step where the other side is read ahead, or it is itself' do # (once `$y.left.oversample(2)` had taken `$y`, `$y.right` set its rate)
    [['$y.left.oversample(2)', '$y.right'], ['$y.left', '$y.right.oversample(2)'], ['$y.left.with_buffer(300)', '$y.right']].each do |l, r|
      session(256)
      [source, "bg :l, channels(#{l}, 0.constant), on: :now", "bg :r, channels(0.constant, #{r}), on: :now"].each { |x| type(x) }
      play(0.11)
      type('mute :r')
      play(0.6)
      type('unmute :r')
      expect_in_step("#{l}, #{r}", within: 2e-3)
      @session.close
    end
  end

  it 'keeps a voice that rests in step with a track that plays the other side' do
    # (the reference reads a right side of its own, awake all the time)
    out = ['$y.right', '$r.right'].map { |side|
      session(128)
      type('$y = (1.7.hz.sine * 0.5 + 0.5).pan(0.0); $r = (1.7.hz.sine * 0.5 + 0.5).pan(0.0)')
      type("track :l, channels(0.constant, $y.left), on: :now; track :k, channels(0.constant, $r.right), on: :now")
      type("track :s, channels(seq(C3, rest, rest, rest).n8.loop.synth(voices: 1) { |v| (v.hz.sine * v.amp_env(0.001, 0.05, 0.3, 0.02) * #{side}).proc { |x| x * 1 } }, 0.constant), on: :now")
      a = play(4)[0].dup
      @session.close
      a
    }
    expect(out[1].abs.max).to be > 0.05
    expect((out[0] - out[1]).abs.max).to be < 1e-6
  end

  # (the replaced player waited for its start with the graph that undo gave back to
  # the track: both read it, and the sound ran 1.6 times too fast)
  it 'is read by one player after `undo` of a line typed while its track waits for its start again' do
    [128, 512].each do |size|
      session(size)
      InStepFuzz.made = 0
      type('$y = (100.7.hz.sine * 0.1 + 0.05.hz.ramp).proc { |d| InStepFuzz.count(d) }.pan(0.0)')
      type('track :l, channels($y.left, 0.constant), on: :now')
      play(5.5)
      type('track :r, channels(0.constant, $y.right * 1), on: 1.bar')
      play(4.3)
      type('seek 1')
      play(0.3)
      type('track :r, channels(0.constant, $y.right * 0.5), on: :now')
      play(0.2)
      type('undo')
      before = InStepFuzz.made
      play(6)
      frames = 6 * 48_000 / size * size
      expect(InStepFuzz.made - before).to be_within(size).of(frames), "#{size} frames: made #{InStepFuzz.made - before} for #{frames}"
      expect_in_step("#{size} frames")
      @session.close
    end
  end

  # (its first three failed so; the rest are for FUZZ=N)
  it 'has what is shared make each frame once, and every player where it is, through random lines',
     render_budget: { seconds: 200 + Integer(ENV['FUZZ'] || 0) * 60, reason: 'histories of forty steps, in one session each' } do
    seeds = [1048, 3078, 6082, *(1..Integer(ENV['FUZZ'] || 0))]
    failures = seeds.filter_map { |s| InStepFuzz.run(s) }
    expect(failures).to eq([]), failures.join("\n\n")
  end

  it 'comes back in step through random lines', render_budget: { seconds: Integer(ENV['FUZZ'] || 6) * 50, reason: 'six histories of six lines, each heard for 2.6 s' } do
    (ENV['FUZZ'] ? 1..Integer(ENV['FUZZ']) : 1..6).each do |seed|
      rng = Random.new(seed)
      size = [128, 367, 800][seed / 3 % 3]
      session(size)
      # (not `$y.left.oversample(2)` first, which takes `$y`: typed again, it begins 0.4 ms further
      # on each time; graph_nodes.md, Open.  Inside, a sound may be 0.8 ms late after
      # a mute, and by a buffer inside `.with_buffer`, as a mono one is.)
      sides = [['$y.left', '$y.right'], ['$y.left', '$y.right.oversample(2)'], ['$y.left', '$y.left']][seed % 3]
      lines = { l: "bg :l, channels(#{sides[0]}, 0.constant), on: :now", r: "bg :r, channels(0.constant, #{sides[1]}), on: :now" }
      said = [source, *lines.values]
      said.each { |l| type(l) }
      6.times do
        t = %i[l r][rng.rand(2)]
        off, on = [["mute :#{t}", "unmute :#{t}"], ["stop :#{t}, on: :now", lines[t]], ["stop :#{t}, on: :now", "resume :#{t}, on: :now"], [nil, lines[t]], ["solo :#{t}", "unsolo :#{t}"], [:back, nil], [:back, lines[t]]][rng.rand(7)]
        [off, on].each do |line|
          # (back by up to half a bar, maybe to before a track's start)
          line = "seek #{[(@session.transport.position - rng.rand * 0.5).to_f, 0].max.round(3)}" if line == :back
          said << line if line
          type(line) if line
          play(0.05 + rng.rand * 1.3)
        end
        expect_in_step("seed #{seed}, #{size} frames:\n  #{said.join("\n  ")}\n", within: sides[1].include?('oversample') ? 0.06 : 1e-6)
      end
      @session.close
    end
  end
end
