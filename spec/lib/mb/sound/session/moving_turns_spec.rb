# Turns into something that moves, and back to it: `turn` with a node, `over:`
# with one, `snap` and `recall` of a knob that follows one, and unit values
# wherever a turn takes a number.
RSpec.describe('turns that move', :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(size = 128)
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true).tap { |s| @sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # Knob :k of 200..8000 on a log scale, heard as it is (over 8000).
  def heard(size = 128, range: 200..8000, curve: :exp)
    s = session(size)
    run(s) {
      knob(:k, 800.hz, range: range, curve: curve)
      bg :x, knob(:k) / 8000
    }
    play(s, 4800)
    s
  end

  def play(s, frames)
    out = []
    while frames > 0
      n = [s.buffer_size, frames].min
      out << s.process_buffer(n)[0].dup
      frames -= n
    end
    Numo::DFloat.cast(Numo::SFloat.zeros(0).concatenate(*out)) * 8000
  end

  def step(x) = (x[1..] - x[0..-2]).abs.max

  describe 'a turn to a node' do
    it 'eases from the number it had over 5 ms, on the knob\'s scale, at any block size' do
      out = [64, 800].map { |size|
        s = heard(size)
        run(s) { turn(:k, 3200.constant) }
        play(s, 2400)
      }
      expect(out[0]).to eq(out[1])
      expect(out[0][0]).to be_within(1).of(800 * 4**(1 / 240.0))
      expect(out[0][119]).to be_within(2).of(1600)
      expect(out[0][239..].minmax).to all(be_within(0.01).of(3200))
    end

    it 'eases into an LFO, which starts where the turn lands' do
      s = heard
      run(s) { turn(:k, 1.bar.lfo.at(300..3000)) }
      moving = play(s, 96_000)
      expect(step(moving)).to be < 10
      plain = heard
      run(plain) { turn(:k, 1.bar.lfo.at(300..3000), smooth: 0) }
      expect(play(plain, 96_000)[240..]).to eq(moving[240..])
    end

    it 'blends for as long as over: says, evenly in octaves on a cutoff' do
      s = heard
      run(s) { turn(:k, 3200.constant, over: 0.5) }
      x = play(s, 96_000)
      expect(x[23_999]).to be_within(2).of(1600)
      expect(x[11_999]).to be_within(2).of(800 * Math.sqrt(2))
      expect(x[48_000..].minmax).to all(be_within(0.01).of(3200))

      s = heard
      run(s) { turn(:k, 3200.constant, over: 0.5, from: 200, curve: :smooth) }
      x = play(s, 48_000)
      expect(x[0]).to be_within(1).of(200)
      expect(x[4800]).to be < 200 * 16**0.1
      expect(x[23_999]).to be_within(2).of(800)
    end

    it 'goes on to where a source that ends on the way was' do
      { 0.25 => 0.5, 0.002 => nil }.each do |seconds, over|
        s = heard
        run(s) { turn(:k, 3200.constant.until(seconds.seconds), over: over) }
        x = play(s, 60_000)
        expect(step(x)).to be < 25
        expect(x[-1]).to be_within(0.01).of(3200)
      end
    end

    it 'is what a note on its first frame reads, unless it takes over:' do
      s = heard
      run(s) { turn(:k, 1.bar.lfo.square.at(3000..5000), on: 1.bar) }
      play(s, 110_000)
      expect(s.knobs[:k].value_at(1r)).to eq(5000)
      s = heard
      run(s) { turn(:k, 1.bar.lfo.square.at(3000..5000), on: 1.bar, over: 1) }
      play(s, 110_000)
      expect(s.knobs[:k].value_at(1r)).to be < 2000
    end

    it 'is there from the first sample of what plays from now' do
      s = session
      run(s) {
        knob(:k, 800, range: 200..8000, curve: :exp)
        turn(:k, 3200.constant)
        bg :x, knob(:k) / 8000
      }
      expect(play(s, 480).minmax).to all(be_within(0.01).of(3200))
    end

    it 'eases an xfade that a node moves, over: too' do
      [[{}, 119], [{ over: 0.5 }, 23_999]].each do |options, half|
        s = heard
        run(s) {
          snap :a, k: 200
          snap :b, k: 3200
          xfade :a, :b, 1.constant, **options
        }
        x = play(s, 96_000)
        expect(x[half]).to be_within(2).of(1600)
        expect(x[-1]).to be_within(0.01).of(3200)
      end
    end
  end

  describe 'a snapshot of a knob that moves' do
    it 'has the movement: recall takes it up again as its turn did, easing in' do
      s = heard
      run(s) { turn(:k, 1.bar.lfo.at(300..3000)) }
      first = play(s, 24_000)
      run(s) { snap(:verse); turn(:k, 500) }
      play(s, 30_000)
      run(s) { recall(:verse) }
      again = play(s, 24_000)
      expect(s.knobs[:k].mode).to eq(:follow)
      expect(again[240..]).to eq(first[240..])
      expect(again[0]).to be_within(10).of(500)
      expect(step(again)).to be < 25
      run(s) { undo }
      play(s, 4800)
      expect(play(s, 100).to_a.uniq).to eq([500])
    end

    # (what it reads filled up unread for a second, and playback stopped)
    it 'comes back with undo too, in step with what else reads its LFO' do
      s = heard
      run(s) {
        l = 3.hz.lfo
        knob(:other, 0, range: -1..1)
        turn(:other, l)
        turn(:k, l * 1000 + 2000)
      }
      play(s, 9600)
      run(s) { turn(:k, 500) }
      play(s, 96_000)
      run(s) { undo }
      play(s, 9600)
      expect(s.knobs[:k].value).to be_within(0.1).of(s.knobs[:other].value * 1000 + 2000)
    end

    it 'leaves one that still moves so alone' do
      out = [true, false].map { |recalled|
        s = heard
        run(s) { turn(:k, 1.bar.lfo.at(300..3000)); snap(:verse) }
        play(s, 10_000)
        run(s) { recall(:verse) } if recalled
        play(s, 10_000)
      }
      expect(out[0]).to eq(out[1])
    end

    it 'has a free LFO, one that others read, and a knob followed by name' do
      s = heard
      run(s) {
        l = 3.hz.lfo
        knob(:other, 0, range: -1..1)
        turn(:other, l)
        turn(:k, l * 1000 + 2000)
        snap(:verse)
      }
      play(s, 9600)
      run(s) { turn(:k, 500) }
      play(s, 96_000)
      run(s) { recall(:verse) }
      play(s, 480)
      play(s, 9600).then { |x| expect(x.max - x.min).to be > 500 }
      expect(s.knobs[:k].value).to be_within(0.1).of(s.knobs[:other].value * 1000 + 2000)

      run(s) { knob(:lead, 1000, range: 200..8000); turn(:k, :lead); snap(:chorus); turn(:k, 400) }
      play(s, 4800)
      run(s) { recall(:chorus); turn(:lead, 2500) }
      play(s, 4800)
      expect(s.knobs[:k].value).to eq(2500)
    end

    it 'eases over: too, and keeps the movement as its knob is renamed or snapped alone' do
      s = heard
      run(s) { turn(:k, 3200.constant); snap(:verse, knobs: [:k]); turn(:k, 800) }
      play(s, 4800)
      run(s) { recall(:verse, over: 0.5) }
      expect(play(s, 48_000)[23_999]).to be_within(2).of(1600)
      expect(s.knobs[:k].mode).to eq(:follow)
      s.rename_knob(s.knobs[:k], :cut)
      run(s) { turn(:cut, 800) }
      play(s, 4800)
      run(s) { recall(:verse) }
      play(s, 4800)
      expect(s.knobs[:cut].mode).to eq(:follow)
      expect(run(s) { snaps.to_s }).to match(/cut /)
    end

    it 'takes up one output of a node with several, and the rest of the snapshot with it' do
      s = heard
      expect {
        run(s) {
          knob(:z, 1, range: 0..10)
          turn(:k, (2.hz.lfo * 1000 + 2000).pan(0.8).right)
          snap(:verse)
          turn(:z, 5)
          turn(:k, 500)
        }
        play(s, 4800)
        run(s) { recall(:verse) }
        play(s, 4800)
      }.to output(/output 1 sampled again/).to_stderr # (its left is read by nobody)
      expect([s.knobs[:k].mode, s.knobs[:z].value]).to eq([:follow, 1])
    end

    it 'has one reader of its LFO, however often it is recalled' do
      s = heard
      lfo = 2.hz.lfo
      run(s) { turn(:k, lfo * 1000 + 2000); snap(:verse) }
      node = s.knobs[:k].follow_source[0]
      play(s, 4800)
      counts = Array.new(20) {
        run(s) { turn(:k, 500) }
        play(s, 512)
        run(s) { recall(:verse) }
        play(s, 512)
        node.get_sampler.owner_tee.branches.length # (one more itself)
      }
      expect(s.knobs[:k].mode).to eq(:follow)
      expect(counts.each_cons(2).map { |a, b| b - a }.max).to be <= 1
    end

    it 'goes to the number where what moved it has ended' do
      s = heard
      run(s) { turn(:k, 3200.constant.until(0.1.seconds)); snap(:verse) }
      play(s, 9600)
      run(s) { turn(:k, 500) }
      play(s, 4800)
      run(s) { recall(:verse) }
      x = play(s, 9600)
      expect(x[-1]).to be_within(0.01).of(800)
      expect(step(x)).to be < 10
    end

    it 'saves the number, as before, and says so' do
      s = heard
      run(s) { turn(:k, 1.bar.lfo.at(300..3000)); snap(:verse); turn(:k, 500) }
      play(s, 4800)
      text = nil
      expect { text = MB::Sound::GraphIO.dump(s.arrangement) }.to output(/can't hold yet/).to_stderr
      expect(text).to match(/^snap :verse, "k" => [\d.]+/)
      expect(text).to match(/snap :verse: :k moves by .*sine.*the number it was at/)
    end
  end

  describe 'unit values' do
    it 'work as keyframes, as from:, and with over:' do
      s = heard
      run(s) { turn(:k, 0 => 400.hz, 0.5.bars => 3200.hz) }
      x = play(s, 60_000)
      expect([x[0], x[-1]]).to match([be_within(1).of(400), be_within(0.01).of(3200)])
      run(s) { turn(:k, 3200.hz, from: 400.hz, over: 0.5) }
      x = play(s, 60_000)
      expect([x[0], x[-1]]).to match([be_within(1).of(400), be_within(0.01).of(3200)])
      run(s) { turn(:k, MB::Sound::A4, from: MB::Sound::A3, over: 0.5) }
      expect(play(s, 60_000)[-1]).to be_within(0.01).of(440)
    end

    it 'work so on a level, and refuse what a knob can\'t read by its name' do
      s = session
      run(s) { track(:x, seq(MB::Sound::C3).n1.loop) { |_| 1.constant * 1 }; bg :x }
      play(s, 4800)
      run(s) { turn(:"x/level", 0 => -12.db, 0.25.bars => -6.db); turn(:"x/level", -6.db, from: -12.db, over: 0.25) }
      play(s, 48_000)
      expect(s.knobs[:"x/level"].value).to be_within(1e-4).of(-6.db.to_f)
      h = heard
      expect { run(h) { turn(:k, 400, from: -6.seconds, over: 1) } }.to raise_error(ArgumentError)
      expect { run(h) { turn(:k, 0 => 1.second, 1 => 400) } }.to raise_error(ArgumentError, /holds/)
      expect { run(h) { turn(:k, 400, from: 2.hz.lfo, over: 1) } }.to raise_error(ArgumentError, /from: must be a number/)
    end
  end
end
