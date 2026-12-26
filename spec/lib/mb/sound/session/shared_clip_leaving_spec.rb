# One of two tracks that play a clip's notes (`$n = clip.notes`) leaves it, by
# whatever a player types: the other plays on as if alone.  Letting a track ring
# out silenced the clip itself, for everybody, until the tail was over
# (graph-start-3).
RSpec.describe('a track that leaves a clip others play', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  voice = 'synth(voices: 6, seed: 1) { |v| v.number * v.amp_env(0.001, 0.05, 0.6, 0.15) * 0.005 }'
  sources = {
    'a clip' => 'seq(60, 64, 67, 71).n8.loop.notes', 'an arpeggio' => 'seq(60, 64, 67).n8.loop.notes.arp(:up, 16)',
    'a pad' => 'events([0r, 3/2r, 48, 1.0], [3/2r, 1/2r, 50, 1.0], length: 2r).loop.notes'
  }
  # How tracks x and y play the notes ($notes): a graph, or a patch block beside
  # a clip of the track's own.
  shapes = {
    'graphs' => ->(name, after = '') { "track(:#{name}, $notes.#{voice}#{after}.pan(#{name == :x ? -1 : 1}))" },
    'patch blocks' => ->(name, after = '') { "track(:#{name}, seq(rest).n1.loop) { |c| $notes.#{voice}#{after}.pan(#{name == :x ? -1 : 1}) }" }
  }
  echo = '.delay(0.21, feedback: 0.6)' # (a tail of a second or two)
  ways = {
    'stop' => 'stop :y', 'stop, now' => 'stop :y, at: :now', 'stop with ring:' => 'stop :y, ring: true', 'stop with ring:, now' => 'stop :y, ring: true, at: :now',
    'fadeout' => 'fadeout :y, over: 1.bar', 'another sound' => 'bg :y, 220.hz.sine.at(0)', 'another instrument' => 'track(:y, seq(48).n1.loop, L.inst.init); bg :y',
    'another line' => 'track(:y, seq(48, 50).n4.loop) { |c| c.synth(voices: 2) { |v| v.hz.sine * v.amp_env * 0.1 }.pan(1) }; bg :y',
    'untrack' => 'untrack :y', 'a clip of its own' => 'bg :y, seq(48, 50).n4.loop', 'a scene without it' => 'scene(:b, x: true); go :b',
    'an effect' => 'fx :y, ->(m) { m.reverb(:room) }', 'an effect taken off' => 'fx :y, :off'
  }

  # Track x's samples (left), and y's, with +acts+ ([seconds, code]).
  def heard(notes, acts, size, seconds: 7)
    MB::Sound.rewind
    MB::Sound.bpm(120)
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true, master_gain: 1)
    @sessions << s
    acts = [[0, "$notes = #{notes}"], *acts]
    out = (seconds * 48_000 / size).to_i.times.map { |i|
      while acts[0] && acts[0][0] * 48_000 <= i * size
        code = acts.shift[1]
        expect { expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) } }.to output(/.*/).to_stdout }.to output(/.*/).to_stderr
      end
      s.process_buffer(size).map(&:dup)
    }
    s.close
    out.transpose.map { |x| Numo::SFloat.concatenate(x) }
  end

  i = -1
  sources.each do |what, notes|
    shapes.each do |shape, line|
      ways.each do |way, code|
        next if shape == 'graphs' && ['a clip of its own', 'an effect', 'an effect taken off'].include?(way) # (a patch's)
        i += 1
        it "plays #{what} on in the other track after #{way} (#{shape})", **(what == 'a clip' && way.include?('ring:, now') || i % 13 == 2 ? {} : { slow: true }) do
          both = "#{line.(:x)}; bg :x, at: :now"
          size = i.even? ? 367 : 800
          alone, = heard(notes, [[0, both]], size)
          x, y = heard(notes, [[0, both], [0, "#{line.(:y, echo)}; bg :y, at: :now; pan :y, 1"], [2.6, code]], size)
          expect(alone.abs.max).to be > 0.1
          expect(y[(2 * 48_000)...(2.5 * 48_000).to_i].abs.max).to be > 0.05
          expect(y[-24_000..].abs.max).to be < 0.01, "y plays on" if way.include?("ring:") || way.include?("scene")
          off = (x - alone).abs.gt(1e-4).where
          expect(off.length).to eq(0), "x differs for #{off.length} samples from #{off.length > 0 && (off[0] / 48_000.0).round(3)} s on"
        end
      end
    end
  end

  # (y stops in the bar from 4 s on, and its echo is still there at 5)
  { 'comes back' => ['resume :y, on: :now', :y], 'comes back by undo' => ['undo at: :now', :y] }.each do |how, (code, _)|
    it "is in time again when it #{how} while it rings" do
      [367, 800].each do |size|
        line = shapes['patch blocks']
        both = "#{line.(:x)}; bg :x, at: :now; #{line.(:y)}; bg :y, at: :now"
        x, y = heard(sources['a clip'], [[0, both], [2.6, 'stop :y, ring: true'], [4.06, code]], size)
        alone, = heard(sources['a clip'], [[0, "#{line.(:x)}; bg :x, at: :now"]], size)
        expect((x - alone).abs.gt(1e-4).count).to eq(0)
        later = (5 * 48_000)...x.length
        expect((x[later] - y[later]).abs.max).to be < 1e-4
      end
    end
  end

  it 'gives the clip back to a track that starts while the only one that played it rings' do
    line = shapes['graphs']
    alone, = heard(sources['a clip'], [[0, "#{line.(:x)}; bg :x, at: :now"]], 800)
    x, y = heard(sources['a clip'], [[0, "#{line.(:y, echo)}; bg :y, at: :now"], [2.6, 'stop :y, ring: true'], [4.5, "#{line.(:x)}; bg :x, at: :now"]], 800)
    later = (5 * 48_000)...x.length
    expect((x[later] - alone[later]).abs.max).to be < 1e-4
    expect(y[(6.5 * 48_000).to_i..].abs.max).to be < y[(2 * 48_000)...(3 * 48_000)].abs.max / 3
  end

  it 'has the first note of a track that starts on the bar while the only one that played the clip rings' do
    line = shapes['graphs']
    [['a clip', 367], ['a clip', 800], ['a pad', 800]].each do |kind, size|
      acts = [[0, "#{line.(:y, echo)}; bg :y, at: :now"], [2.6, "#{line.(:x)}; bg :x, on: :bar"]]
      want, = heard(sources[kind], acts, size)
      x, = heard(sources[kind], [acts[0], [2.2, 'stop :y, ring: true, at: :now'], acts[1]], size)
      from = (3.5 * 48_000).to_i
      expect(want[from..].abs.max).to be > 0.1
      # (the clip jumps there, so a voice that has ended may rest at another moment)
      expect((x[from..] - want[from..]).abs.max).to be < 0.01, "#{kind}, #{size} frames"
    end
  end

  it 'has a held note sound again at once where an undo takes the ringing stop back' do
    line = shapes['graphs']
    both = "#{line.(:x)}; bg :x, at: :now; #{line.(:y)}; bg :y, at: :now"
    [2.5, 3.6].each do |back| # (in the tail, and once it sleeps)
      x, y = heard(sources['a pad'], [[0, both], [2.2, 'stop :y, ring: true, at: :now'], [back, 'undo at: :now']], 800, seconds: 6)
      expect(y[((back - 0.02) * 48_000).to_i].abs).to be < 0.05
      later = ((back + 0.15) * 48_000).to_i...x.length
      expect(y[later].abs.max).to be > 0.1
      expect((x[later] - y[later]).abs.max).to be < 1e-4, "undo at #{back}"
    end
  end

  it 'stops a track of notes nodes that is told to ring in a pause' do
    line = ->(n) { "track(:#{n}, ($notes.number * $notes.env(0.001, 0.05, 0.6, 0.15) * 0.005).pan(#{n == :x ? -1 : 1})); bg :#{n}, at: :now" }
    _, y = heard(sources['a clip'], [[0, line.(:x)], [0, line.(:y)], [2.1, 'pause'], [2.6, 'stop :y, ring: true, at: :now'], [3, 'unpause']], 800)
    expect(y[(1.5 * 48_000).to_i...(2 * 48_000)].abs.max).to be > 0.1
    expect(y[(5 * 48_000)..].abs.max).to be < 1e-4
  end

  # (nothing between the clip and them tells them to stop)
  it 'fades out a track of notes nodes that is to ring' do
    line = ->(n) { "track(:#{n}, ($notes.number * $notes.env(0.001, 0.05, 0.6, 0.15) * 0.005).pan(#{n == :x ? -1 : 1})); bg :#{n}, at: :now" }
    alone, = heard(sources['a clip'], [[0, line.(:x)]], 800)
    x, y = heard(sources['a clip'], [[0, line.(:x)], [0, line.(:y)], [2.6, 'stop :y, ring: true']], 800)
    expect((x - alone).abs.max).to be < 1e-4
    expect(y[(4.6 * 48_000).to_i..].abs.max).to be < 1e-4
  end
end
