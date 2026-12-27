require_relative '../../../../support/midi_list_source'

# A note that a track's clip and its keys (or a wire) both hold is one voice,
# until both let go (Session::Hands::Port).  A rebuild inside it took it for
# two, so the new synth struck it again: up to 25 dB louder on a note that had
# faded, until one of them let go (held-twice-1, SessionFuzz seed 80).
RSpec.describe('Rebuilds of a note that the clip and the keys both hold', :aggregate_failures) do
  after { MB::Sound.rewind }

  # What the track plays (blocks of 800 frames, 60 a second) with the console
  # lines +steps+ ({ seconds => lines }) and +keys+ ([note, on, off] in seconds;
  # [:pedal, on, off]).
  def render(steps, keys: [], seconds: 3)
    MB::Sound.rewind
    MB::Sound.seed(1)
    ev = MB::Sound::MIDI::Event
    events = keys.flat_map { |n, on, off|
      next [ev.cc(64, 127, time: on.to_r), ev.cc(64, 0, time: off.to_r)] if n == :pedal
      [ev.note_on(n, 0.8, time: on.to_r), ev.note_off(n, time: off.to_r)]
    }
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: 800, channels: 1,
                               output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.sort_by(&:time)))
    b = MB::Sound::Take.console_binding
    steps = steps.to_h { |t, lines| [(t * 60).round, lines] }
    SpecBuffers.join(Array.new((seconds * 60).to_i) { |i|
      MB::Sound::Session.with_context(session: s) { Array(steps[i]).each { |code| b.eval(code) } }
      s.process_buffer(800)[0].dup
    })
  ensure
    s&.close
  end

  # The value of +out+ in the middle of each tenth of a second.
  def tenths(out) = Array.new(out.length / 4800) { |i| out[i * 4800 + 2400].round(3) }

  def level(out, at) = Math.sqrt((out[(at * 48_000).to_i...(at * 48_000).to_i + 4800]**2).mean)

  # Every note that began has ended (the clip plays rests by then).
  def expect_ended(out, what = nil) = expect(out[-4800..].abs.max).to(be < 1e-3, "#{what}: a note stays on")

  fx = 'fx :x, ->(s) { s * 1 }, on: :now'
  rests = 'bg :x, seq(R).n1.loop, on: :now'
  arm = 'arm :x'
  tone = ->(voices) { "track(:x) { |c| c.synth(voices: #{voices}) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.4, 0.05) } }" }
  gates = ->(voices = 8) { "track(:x) { |c| c.synth(voices: #{voices}) { |v| v.gate } }" }
  whole = 'bg :x, seq(C4.n1).loop, on: :now' # (2 s)
  half = 'bg :x, seq(C4.n2, R.n2).loop, on: :now' # (1 s on, 1 s off)

  # (clip, keys, when the track is rebuilt)
  cases = {
    'the key goes down in the clip\'s note and is let go first, before the rebuild' => [whole, [[60, 0.3, 0.8]], [1.2]],
    'the key is let go first, after the rebuild' => [whole, [[60, 0.3, 1.4]], [0.9]],
    'the clip lets go first, before the rebuild' => [half, [[60, 0.3, 1.7]], [1.3]],
    'the clip lets go first, after the rebuild' => [half, [[60, 0.3, 1.7]], [0.6]],
    'the clip strikes a key that is down, and lets go first' => [half, [[60, 1.5, 3.4]], [2.4]],
    'the clip strikes a key that is down, and lets go last' => [whole, [[60, 1.5, 2.6]], [2.4]],
    'two rebuilds in one note' => [whole, [[60, 0.3, 1.6]], [0.7, 1.1]],
    'two rebuilds, the second once the key is up' => [whole, [[60, 0.3, 0.9]], [0.7, 1.1]],
    'the pedal holds the key' => [whole, [[:pedal, 0.2, 1.5], [60, 0.3, 0.6]], [0.9]],
    'the pedal holds the key past the clip\'s note' => [half, [[:pedal, 0.2, 1.7], [60, 0.3, 0.6]], [0.8, 1.3]],
    'a chord with one key the clip has' => [whole, [[60, 0.3, 1.5], [64, 0.35, 1.6], [67, 0.4, 1.4]], [0.9]],
    'a chord in both with two in common' => ['bg :x, seq([C4, E4]).n1.loop, on: :now', [[60, 0.3, 1.5], [64, 0.35, 2.6], [67, 0.4, 1.4]], [0.9]],
    'only the keys hold a note' => ['bg :x, seq(R).n1.loop, on: :now', [[60, 0.3, 1.5]], [0.9]],
    'they hold different notes' => [whole, [[64, 0.3, 1.5]], [0.9]],
  }

  cases.each do |what, (clip, keys, at)|
    it "play on as if nothing was rebuilt: #{what}" do
      [2, 8].each do |voices|
        lines = { 0 => [tone.(voices), clip, arm], 3.5 => rests }
        plain = render(lines, keys: keys, seconds: 4)
        expect(plain.abs.max).to be > 0.1
        got = render(lines.merge(at.to_h { |t| [t, fx] }), keys: keys, seconds: 4)
        expect((got - plain).abs.max).to be < 1e-6, "voices: #{voices}"
        expect_ended(got, "voices: #{voices}")
      end
    end
  end

  it 'play on in one voice, the last note played winning or the hands' do
    [true, false].each do |hands|
      win = "Session.current.arrangement.hands_win = #{hands}"
      lines = { 0 => [win, tone.(1), whole, arm] }
      keys = [[60, 0.3, 1.4]]
      expect((render(lines.merge(0.9 => fx), keys: keys) - render(lines, keys: keys)).abs.max).to be < 1e-6, "hands_win: #{hands}"
    end
  end

  it 'play on with a wire in place of the keys' do
    ['seq(C4.n1).loop', 'seq(C4.n2, R.n2).loop', 'seq(R.n4, C4.n2.dotted).loop'].each do |stream|
      lines = { 0 => [tone.(4), whole, "wire :x, #{stream}.stream, on: :now"] }
      plain = render(lines)
      [0.4, 0.9, 1.4].each { |t| expect((render(lines.merge(t => fx)) - plain).abs.max).to be < 1e-6, "#{stream} at #{t}" }
    end
  end

  # (the line's voices are built anew, so they fade over: which notes sound)
  {
    'its line typed again' => 'track(:x, on: :now) { |c| c.synth(voices: 8) { |v| v.gate * 1.0 } }',
    'fewer voices' => 'track(:x, on: :now) { |c| c.synth(voices: 3) { |v| v.gate } }',
    'more voices' => 'track(:x, on: :now) { |c| c.synth(voices: 12) { |v| v.gate } }',
    'the clip on the line' => 'track(:x, CLIP, on: :now) { |c| c.synth(voices: 8) { |v| v.gate } }',
    'a stream transform' => 'track(:x, on: :now) { |c| c.stream.transpose(0).synth(voices: 8) { |v| v.gate } }',
  }.each do |what, line|
    it "hold one voice until both let go: #{what}" do
      { 1.4 => whole, 1.7 => half }.each do |off, clip|
        lines = { 0 => [gates.(), clip, arm], 2.6 => rests }
        keys = [[60, 0.3, off]]
        plain = tenths(render(lines, keys: keys))
        expect(plain.max).to eq(1)
        got = render(lines.merge(0.9 => line.sub('CLIP', clip[/seq.*loop/])), keys: keys)
        expect(tenths(got)).to eq(plain), clip
        expect_ended(got, clip)
      end
    end
  end

  it 'hold one voice through an undo and a redo' do
    lines = { 0 => [gates.(), whole, arm], 2.6 => rests }
    keys = [[60, 0.3, 1.7]]
    plain = tenths(render(lines, keys: keys))
    redone = render(lines.merge(0.6 => fx, 0.9 => 'undo on: :now', 1.2 => 'redo! on: :now'), keys: keys)
    expect(tenths(redone).max).to eq(1)
    expect_ended(redone)
    expect(tenths(render(lines.merge(0.6 => fx, 0.9 => 'undo on: :now'), keys: keys)).last(10)).to eq(plain.last(10))
  end

  it 'end the key where the clip is on hold, and bring the clip back with its next note' do
    [{ 0.6 => 'hold :x, on: :now', 0.9 => fx }, { 0.6 => fx, 0.9 => 'hold :x, on: :now' }].each do |steps|
      lines = { 0 => [gates.(), whole, arm], 1.8 => 'unhold :x' }
      keys = [[60, 0.3, 1.4]]
      held = lines.merge(steps.select { |_, l| l != fx })
      expect(tenths(render(lines.merge(steps), keys: keys))).to eq(tenths(render(held, keys: keys)))
    end
  end

  # (a stream that looks back, an echo, was given the end of the clip's note
  # that the swap or the seek landed in, without its start: the count of what
  # held the note was one short from there, and it never ended)
  {
    'a clip was swapped in' => { 0 => ['bg :x, seq(E4.n1).loop, on: :now', arm], 0.25 => 'bg :x, seq(C4.n4.dotted, R.n8).loop, on: :now' },
    'a seek landed' => { 0 => ['bg :x, seq(C4.n4.dotted, R.n8).loop, on: :now', arm], 0.2 => 'seek 1, 2.5' },
  }.each do |what, start|
    it "end every note under an echo, wherever the rebuild lands after #{what} in the middle of the clip's",
       render_budget: { seconds: 170, reason: '25 songs of 6 s, a rebuild at another time in each (6 of them in the everyday run)' } do
      patch = 'track(:x) { |c| c.stream.echo(1.n4, 3).synth(voices: 8) { |v| v.gate * v.velocity } }'
      lines = { 0 => [] }.merge(start, { 3.5 => rests }).then { |l| l.merge(0 => [patch, *l[0]]) }
      keys = [[60, 1.2, 2.4]]
      expect_ended(render(lines, keys: keys, seconds: 6), 'without a rebuild')
      SlowTier.slow_tier((66..160).step(4).to_a.rotate(6), keep: 5).each { |b|
        expect_ended(render(lines.merge(b / 60.0 => fx), keys: keys, seconds: 6), "a rebuild at #{(b / 60.0).round(2)}")
      }
    end
  end

  it 'steal the same voices after it' do
    lines = { 0 => [tone.(3), whole, arm] }
    keys = [[60, 0.3, 1.9], [64, 0.4, 1.9], [67, 0.5, 1.9], [71, 1.2, 1.8], [74, 1.3, 1.7]]
    expect((render(lines.merge(0.9 => fx), keys: keys) - render(lines, keys: keys)).abs.max).to be < 1e-6
  end

  # (an organ's note was 1.5 dB louder, and an electric piano's that had faded
  # came back 25 dB louder)
  it 'keep the levels of library sounds' do
    %w[house_organ fm_ep].each do |name|
      lines = { 0 => ["track :x, seq(C4.n1).stretch(2).loop, L.inst.#{name}", 'bg :x, on: :now', arm] }
      keys = [[60, 0.5, 3.8]]
      plain = render(lines, keys: keys, seconds: 4)
      got = render(lines.merge(2.0 => fx), keys: keys, seconds: 4)
      [1.8, 2.0, 2.5, 3.5].each { |t| expect(level(got, t)).to be_within(0.1).percent_of(level(plain, t)), "#{name} at #{t}" }
    end
  end
end
