require_relative '../../../../support/midi_list_source'

# Several changes of one track that land on one frame (lines pasted together,
# or typed before one bar): the player that the first starts hasn't played when
# the second takes its place.  Before two-changes-1 a rebuild that cut in after
# one that crossfaded kept the crossfade's first level, so the track was
# silent until an undo.
#
# The sources are constants, so the output is the track's level.
RSpec.describe('Changes of one track that land together', :aggregate_failures) do
  after { MB::Sound.rewind }

  rate = 48000
  at = 1.0
  clip = 'bg :d, seq(C3.n1).loop, on: :now'
  track = ['track(:d) { |c| c.gate * 0.5 }', clip]
  # A rebuild that crossfades (a filter that starts fresh), and one that cuts
  # where it comes after the first (nothing in it is new)
  fx = 'fx :d, ->(s) { s.lp1(2000) }, on: :now'
  plain = ['bg :d, 0.5.constant, on: :now']
  a = 'bg :d, 0.4.constant, on: :now'
  b = 'bg :d, 0.45.constant, on: :now'
  undo = 'undo on: :now'
  redo_ = 'redo! on: :now'
  slow = ->(line, fade = '1/4r') { "#{line}, fade: #{fade}" }
  console = { fade_in: MB::Sound::Session::DEFAULT_FADE_IN, fade_out: MB::Sound::Session::DEFAULT_FADE_OUT }

  def session(size: 800, **opts)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: size, channels: 1,
                               output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), **opts)
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    s
  end

  # The samples of +seconds+ of the console lines +steps+ ({ seconds => lines }).
  def play(steps, seconds: 2.5, size: 800, take: false, **opts)
    s = session(size: size, **opts)
    t = MB::Sound::Take.new(session: s) if take
    b = MB::Sound::Take.console_binding
    steps = steps.transform_keys { |sec| (sec * 48000 / size).ceil }
    out = Array.new((seconds * 48000 / size).ceil) { |i|
      MB::Sound::Session.with_context(session: s) { Array(steps[i]).each { |code| t ? t.line(code, b) : b.eval(code) } }
      s.process_buffer(size)[0].dup
    }
    out = SpecBuffers.join(out)
    take ? [out, t] : out
  ensure
    s&.close
  end

  # Expects +got+ to sound as +want+ does (the last change alone) from frame
  # +from+ on: as loud within 1 dB once a declick is over, no deeper gap, and
  # no larger step.
  def expect_same_landing(got, want, from:, what: nil)
    settled = from + 48000 * 8 / 1000
    [settled, settled + 960, settled + 9600, got.length - 4000, got.length - 1].each { |i|
      expect(got[i].abs).to be_between(want[i].abs * -1.db - 0.001, want[i].abs * 1.db + 0.001), "#{what} at #{i - from}: #{got[i]}, alone #{want[i]}"
    }
    g, w = [got, want].map { |x| x[(from - 10)..-1] }
    expect(g.min).to be >= w.min - 0.03, "#{what}: down to #{g.min}, alone #{w.min}"
    expect(g.max).to be <= w.max + 0.03, "#{what}: up to #{g.max}, alone #{w.max}"
    steps = [g, w].map { |x| (x[1..-1] - x[0...-1]).abs.max }
    expect(steps[0]).to be <= steps[1] * 1.3 + 0.001, "#{what}: a step of #{steps[0]}, alone #{steps[1]}"
  end

  {
    'two rebuilds' => [track, [fx, fx], [fx]],
    'three rebuilds' => [track, [fx, fx, fx], [fx]],
    'five rebuilds' => [track, [fx] * 5, [fx]],
    'two rebuilds inside a fade-in' => [[track[0], slow[clip, 1]], [fx, fx], [fx]],
    'two rebuilds of a track soloed' => [[*track, 'solo :d'], [fx, fx], [fx]],
    'two rebuilds of a track muted and unmuted' => [track, ['mute :d', fx, fx, 'unmute :d'], ['mute :d', fx, 'unmute :d']],
    'two rebuilds that ring the old sound out' => [['track(:d) { |c| c.gate.lp1(300) * 0.5 }', clip], [fx, fx], [fx]],
    # (a stop on the frame of a rebuild that crossfades ends the track within
    # the crossfade, whatever its own fade: so it does after one)
    'two rebuilds, then a stop with a fade' => [track, [fx, fx, 'stop :d, fade: 1/2r'], [fx, 'stop :d, fade: 1/2r']],
    'two rebuilds as a stop fades it out' => [track, ['stop :d, fade: 1/2r', fx, fx], ['stop :d, fade: 1/2r']],
    'two rebuilds, both undone, one redone' => [track, [fx, fx, undo, undo, redo_], [fx]],
    'two rebuilds, the second undone and redone' => [track, [fx, fx, undo, redo_], [fx]],
    'two new graphs after a stop' => [plain, ['stop :d, fade: 1/2r', a, b], ['stop :d, fade: 1/2r', b]],
    'two new graphs, then a stop' => [plain, [a, b, 'stop :d, fade: 1/2r'], ['stop :d, fade: 1/2r']],
    'two new graphs of a muted track' => [[*plain, 'mute :d'], [a, b], [b]],
    'two first starts' => [[], [a, b], [b]],
    'a new graph, undone, then another' => [plain, [a, undo, b], [b]],
    'two new graphs, undone and redone' => [plain, [a, b, undo, undo, redo_, redo_], [b]],
  }.each do |what, (before, changes, alone)|
    it "sound as the last one alone does: #{what}" do
      [{}, console].each do |fades|
        got, want = [changes, alone].map { |lines| play({ 0 => before, at => lines }, **fades) }
        expect_same_landing(got, want, from: (at * rate).to_i, what: fades.empty? ? 'no fades' : 'the console\'s fades')
      end
    end
  end

  it 'leave an armed kit as loud as one change does' do
    kit = ['track(:d) { |k| tr808(k) }', "bg :d, grid(16, kick: 'X...X...').loop, on: :now", 'arm :d']
    line = 'fx :d, ->(s) { s * 1 }, on: :now'
    one, two = [[line], [line, line]].map { |lines| play({ 0 => kit, at => lines })[(1.4 * rate).to_i..-1].abs.max }
    expect(one).to be > 0.1
    expect(two).to be_between(one * -1.db, one * 1.db)
  end

  it 'leave a bus and the master as one change does' do
    bus = ['bus(:b) { |x| x * 1 }', 'bg :d, 0.5.constant, on: :now, to: :b']
    {
      ['bus(:b) { |x| x.lp1(2000) * 0.8 }'] * 3 => bus,
      ['bus(:b, fade: 1/4r) { |x| x * 0.3 }', 'bus(:b) { |x| x * 0.6 }'] => bus,
      ['bus(:b) { |x| x * 0.3 }', 'bus(:b, fade: 1/4r) { |x| x * 0.6 }'] => bus,
      ['master { |m| m.lp1(2000) * 0.8 }'] * 3 => plain,
      ['master(fade: 1/4r) { |m| m * 0.3 }', 'master { |m| m * 0.6 }'] => plain,
      ['master { |m| m * 0.3 }', 'master(fade: 1/4r) { |m| m * 0.6 }'] => plain,
    }.each do |lines, before|
      got, want = [lines, lines.last(1)].map { |l| play({ 0 => before, at => l }, seconds: 3.5) }
      expect(want[-1]).to be_between(0.2, 0.45)
      expect_same_landing(got, want, from: (at * rate).to_i, what: lines.first)
    end
  end

  it 'replay in a take as they sounded' do
    [[track, [fx, fx]], [plain, [a, b]]].each do |before, lines|
      live, t = play({ 0 => before, at => lines }, take: true, **console)
      expect(live[-1]).to be > 0.4
      out = []
      t.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_sizes: [800], tail: 0) { |mix| out << mix[0].dup }
      out = SpecBuffers.join(out)
      n = [out.length, live.length].min
      expect(n).to be > 1.5 * rate
      expect((out[0...n] - live[0...n]).abs.max).to be < 1e-6
    end
  end
end
