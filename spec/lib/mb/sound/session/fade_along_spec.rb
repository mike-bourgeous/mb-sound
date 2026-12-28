require_relative '../../../../support/midi_list_source'

# A rebuild of a track (`fx`, its line typed again) inside its fade-in goes on
# along the fade, and so do its undo and redo!.  Before last-fixes-1 one that
# crossfades was at full level in 5 ms: +17 dB a second into `fade: 4`.
#
# The track plays a constant, so the output is its level.
RSpec.describe('Changes of a track inside its fade-in', :aggregate_failures) do
  after { MB::Sound.rewind }

  RATE_HZ = 48000
  FADE = 8.0 # (seconds: four bars)

  def play(steps, seconds:, size: 800, take: false)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: size, channels: 1,
                               output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    t = MB::Sound::Take.new(session: s) if take
    b = MB::Sound::Take.console_binding
    steps = steps.transform_keys { |sec| (sec * RATE_HZ / size).ceil }
    out = SpecBuffers.join(Array.new((seconds * RATE_HZ / size).ceil) { |i|
      MB::Sound::Session.with_context(session: s) { Array(steps[i]).each { |code| t ? t.line(code, b) : b.eval(code) } }
      s.process_buffer(size)[0].dup
    })
    take ? [out, t] : out
  ensure
    s&.close
  end

  track = 'track(:d) { |c| c.gate * 0.5 }'
  # (one note after another without a gap: the output is the level throughout)
  start = 'bg :d, seq(C3.n1).legato(1).loop, on: :now, fade: 4'
  fx = 'fx :d, ->(s) { s.lp1(2000) }, on: :now' # (crossfades: a filter that starts fresh)
  fx2 = 'fx :d, ->(s) { s.lp1(3000).lp1(5000) }, on: :now'
  cut = 'fx :d, ->(s) { s * 1 }, on: :now' # (cuts in)
  hall = 'fx :d, ->(s) { s.reverb(:hall, mix: 0.0) }, on: :now' # (undone, it rings out)
  line = 'track(:d, on: :now) { |c| (c.gate * 0.5).lp1(3000) }'
  undo = 'undo on: :now'
  redo_ = 'redo! on: :now'

  {
    'an fx that crossfades' => { 1 => fx },
    'one that cuts' => { 1 => cut },
    'the line typed again' => { 1 => line },
    'two together' => { 1 => [fx, fx2] },
    'an fx, and another' => { 1 => fx, 1.5 => fx2 },
    'an fx in the line that starts it' => { 0 => [track, start, fx] },
    'an fx, undone' => { 1 => fx, 2 => undo },
    'one that cuts, undone' => { 1 => cut, 2 => undo },
    'an fx, undone and redone' => { 1 => fx, 1.5 => undo, 2 => redo_ },
    'two, both undone, one redone' => { 1 => fx, 1.4 => fx2, 1.8 => undo, 2 => undo, 2.3 => redo_ },
    'two before one bar, the second undone' => { 1 => [fx.sub(', on: :now', ''), fx2.sub(', on: :now', '')], 2.5 => undo },
    'a reverb, undone and redone' => { 1 => hall, 1.5 => undo, 2 => redo_ },
    'an fx while it is muted' => { 0.5 => 'mute :d, on: :now', 1 => fx, 2 => 'unmute :d, on: :now' }, # (at a note: one muted starts fresh)
  }.each do |what, steps|
    it "goes on along the fade: #{what}" do
      [800, 367].each do |size|
        out = play({ 0 => [track, start] }.merge(steps), seconds: 9, size: size)
        muted = steps.key?(0.5) ? 0.5..2.01 : nil
        lands = steps.keys.map { |t| (t * RATE_HZ / size).ceil * size.fdiv(RATE_HZ) }
        (0.05..8.95).step(0.05) do |t|
          next if muted&.cover?(t) || lands.any? { |l| (l..l + 0.02).cover?(t) }
          want = 0.5 * [t / FADE, 1].min
          got = out[(t * RATE_HZ).round]
          expect(got).to be_within(want * 0.03 + 0.001).of(want), "#{size} frames, at #{t.round(2)} s: #{got}, the fade #{want}"
        end
        # (the two of a crossfade together are never louder than one and a bit:
        # nothing plays twice; but for redo!, whose graph still rang and is
        # back at once, while the other takes its 5 ms to go)
        steps.values.zip(lands).each { |typed, l|
          next if typed == redo_
          i = (l * RATE_HZ).round
          peak = out[i...i + 960].max
          expect(peak).to be <= 0.5 * (l + 0.02) / FADE * 1.3 + 0.001, "#{size} frames, landing at #{l.round(2)}: up to #{peak}"
        }
      end
    end
  end

  it 'has the fade of a start that still waits for its bar' do
    out = play({ 0 => [track, 'bg :z, 0.constant, on: :now'], 0.3 => start.sub(', on: :now', ''), 0.4 => fx.sub(', on: :now', '') }, seconds: 5)
    { 1.9 => 0, 2.01 => 0, 3 => 1 / FADE, 4.9 => 2.9 / FADE }.each { |t, level| expect(out[(t * RATE_HZ).to_i]).to be_within(0.002).of(level * 0.5) }
  end

  it 'has the level of the one before after the undo of a new sound that fades in' do
    out = play({ 0 => 'bg :d, 0.5.constant, on: :now', 1 => 'bg :d, 0.4.constant, fade: 4, on: :now', 2 => undo }, seconds: 3)
    expect(out[(2.02 * RATE_HZ).to_i..].minmax).to eq([0.5, 0.5])
  end

  # (the new graph's level was 0 where the stop's fade began, so it was over in 5 ms)
  it 'fades out over the whole fade of a stop typed with the fx' do
    out = play({ 0 => [track, start.sub(', fade: 4', '')], 1 => [fx, 'stop :d, fade: 1, on: :now'] }, seconds: 4)
    { 0.9 => 0.5, 1.1 => 0.475, 2 => 0.25, 2.9 => 0.025, 3.1 => 0 }.each { |t, level| expect(out[(t * RATE_HZ).to_i]).to be_within(0.005).of(level) }
  end

  it 'replays in a take as it sounded' do
    live, t = play({ 0 => [track, start], 1 => fx, 1.5 => undo, 2 => redo_ }, seconds: 3, take: true)
    out = []
    t.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
    out = SpecBuffers.join(out)
    n = [out.length, live.length].min
    expect(n).to be > 2.5 * RATE_HZ
    expect((out[0...n] - live[0...n]).abs.max).to be < 1e-6
  end
end
