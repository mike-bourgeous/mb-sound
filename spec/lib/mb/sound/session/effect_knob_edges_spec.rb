require_relative '../../../../support/setting_states'

# Effects' knobs where a turn meets another setting, the end of a range, or a
# number written in another form (live knobs M5, review 6): what a turn plays,
# prints, and saves is what the code written that way plays.  (Every setting
# alone, at its ends and in every state: setting_ends, setting_states.)
RSpec.describe('live knobs M5: effects where settings meet', :aggregate_failures) do
  after { MB::Sound.rewind }

  # The effect +patch+ gives after a two-voice synth, as a track's block.
  def effect(&patch)
    ->(c) { patch.call(MB::Sound.synth(c, voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.05, 0.6, 0.05) }) }
  end

  Heard = Data.define(:left, :right, :out) unless const_defined?(:Heard)

  # +code+ (a track's block, Ruby as printed, or { doc: a saved set }) played
  # for +blocks+ of 800 samples, +turns+ ({ path => number }, or an Array of
  # such Hashes, a block apart) turned after the second; +out+ is what the
  # block gives with the Session at the end.
  def heard(code, turns = {}, blocks: 40, block: 800, planned: true, **how)
    console = $stdout
    $stdout = StringIO.new
    was = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = planned
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: block)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: block)
    within = ->(&b) { MB::Sound::Session.with_context(session: s, &b) }
    within.() {
      case code
      when Hash then MB::Sound::GraphIO.load(code[:doc], session: s)
      when String then MB::Sound.instance_eval(code.sub('track :x do', 'track :x, SettingStates::RIFF.call do'))
      else MB::Sound.track(:x, SettingStates::RIFF.call, &code)
      end
      MB::Sound.bg(:x)
    }
    2.times { s.process_buffer }
    list = turns.is_a?(Hash) ? [turns] : turns
    list.each do |t|
      within.() { t.each { |path, v| s.turn(:"x/#{path}", v, smooth: 0, **how) } }
      s.process_buffer
    end
    (blocks - 2 - list.length).times { s.process_buffer }
    r = within.() { yield s } if block_given?
    Heard.new(*out.captured.map { |c| Numo::DFloat.cast(c) }, r)
  ensure
    $stdout = console
    s&.close
    MB::Sound::Plan.enabled = was
  end

  def printed(s) = s.container?(:x).to_ruby
  def saved(s) = MB::Sound::GraphIO.dump(s.arrangement, name: 'edges')
  def knob(s, path) = s.container?(:x).entries.find { |p, _| p.to_s == path }&.last&.knob
  # The largest difference over the last +n+ samples.
  def apart(a, b, n = 16000) = [(a.left[-n..] - b.left[-n..]).abs.max, (a.right[-n..] - b.right[-n..]).abs.max].max

  # Turns +turns+ in +code+, and expects what is heard to be what the code
  # printed plays, what the set saved plays, and (given) what +written+ plays.
  def expect_kept(code, turns, written: nil, within: 1e-6, **opts)
    a = heard(code, turns, **opts) { |s| [printed(s), saved(s)] }
    expect(a.left.isfinite.all?).to be(true)
    expect(apart(heard(a.out[0], **opts), a)).to be < within, "printed: #{a.out[0]}"
    expect(apart(heard({ doc: a.out[1] }, **opts), a)).to be < within, 'saved'
    expect(apart(heard(written, **opts), a)).to be < within, 'written' if written
    a
  end

  describe 'a multitap whose taps feed back' do
    it 'gives each gain its share of the room up to 1, so no hand makes the loop grow' do
      code = effect { |x| x.multitap(0.0323, 0.0213, feedback: [0.3, 0.2]).mono }
      a = heard(code, blocks: 4) { |s| [0, 1].map { |i| knob(s, "multitap/tap[#{i}]/gain").spec.range } }
      expect(a.out.sum(&:end)).to be_within(1e-9).of(1)
      full = heard(code, { 'multitap/tap[0]/gain' => a.out[0].end, 'multitap/tap[1]/gain' => a.out[1].end }, blocks: 400)
      expect(full.left[-48000..].abs.max).to be < 2
      minus = heard(effect { |x| x.multitap(0.0323, 0.0213, feedback: [-0.3, 0.2]).mono }, blocks: 4) { |s| knob(s, 'multitap/tap[0]/gain').spec.range }
      expect(minus.out.begin).to be_within(1e-9).of(-0.55)
      expect(minus.out.end).to eq(0)
      # (a tap that isn't fed back has no gain to turn, and takes no share)
      none = heard(effect { |x| x.multitap(0.0323, 0.0213, 0.01, feedback: [0.3, 0, nil]).mono }, blocks: 4) { |s| [0, 1, 2].map { |i| knob(s, "multitap/tap[#{i}]/gain")&.spec&.range } }
      expect(none.out).to eq([0.0..1.0, nil, nil])
    end

    it 'saturates where the code gives more than 1, and dies away once turned back' do
      code = effect { |x| x.multitap(0.0323, 0.0213, feedback: [1, 1]).mono }
      loud = heard(code, blocks: 400)
      expect(loud.left.isfinite.all?).to be(true)
      expect(loud.left.abs.max).to be < 16
      back = heard(code, [*Array.new(200) { {} }, { 'multitap/tap[0]/gain' => 0.1, 'multitap/tap[1]/gain' => 0.1 }], blocks: 400)
      expect(back.left[-8000..].abs.max).to be < 1
    end
  end

  it "turns a tape echo's drive to 0 without a spike" do
    [1.5, 0.05].each do |from|
      code = ->(_) { 110.hz.sine.at(0.3).tape_echo(time: 0.05, seed: 2, wow: 0, flutter: 0, feedback: 0.3, mix: 1, drive: from) }
      a = heard(code, [*Array.new(60) { {} }, { 'tape_echo/drive' => 0 }], blocks: 100, smooth: nil).left # (as a hand turns it, gliding)
      t = 62 * 800
      expect((a[t..][1..] - a[t..][0..-2]).abs.max).to be < 0.004, "from #{from}"
    end
  end

  describe 'a level handed over once a block' do
    # The largest step between samples of a steady 110 Hz sine through
    # +patch+: at rest just before +turn+, and in the half second from it.
    def steps(path, to, block:, &patch)
      n = 48000 / block
      a = heard(->(_) { patch.call(110.hz.sine.at(0.3)) }, [*Array.new(n) { {} }, { path => to }], blocks: 2 * n, block: block).left
      t = (n + 2) * block
      step = ->(r) { (a[r][1..] - a[r][0..-2]).abs.max }
      [step.(t - 4800...t - 1), step.(t - 1...t + 24000 - 2 * block), step.(t + 24000...a.length)]
    end

    { 'compress/makeup' => [6.db, ->(x) { x.compress(threshold: -20.db) }],
      'expand/makeup' => [6.db, ->(x) { x.expand(threshold: -40.db) }],
      'compand/makeup' => [6.db, ->(x) { x.compand([[-60.db, -40.db], [0.db, -10.db]]) }],
      'room_smash/smash' => [0.5, ->(x) { x.room_smash }],
      'squeeze/downward' => [0.5, ->(x) { x.squeeze }],
      'limit/ceiling' => [-18.db, ->(x) { x.limit(ceiling: -12.db) }] }.each do |path, (to, patch)|
      it "ramps across the block: #{path}" do
        [800, 128].each do |b|
          before, around, after = steps(path, to, block: b, &patch)
          expect(around).to be < 1.6 * [before, after].max, "#{b}: a step of #{around} in the turn, #{before} before it, #{after} after"
        end
      end
    end
  end

  describe 'a change in dB that either sign says' do
    sine = -> { 3.hz.lfo.at(0..1) }
    { 'duck/amount' => [->(x, v) { x.duck(sine.(), amount: v) }, 12.db, -12.db, -6.db],
      'swell/amount' => [->(x, v) { x.swell(sine.(), amount: v) }, -12.db, 12.db, 6.db],
      'reverb/duck' => [->(x, v) { x.reverb(room_size: 0.3, duck: v, threshold: -50.db) }, 12.db, -12.db, -6.db],
      'tremolo/floor' => [->(x, v) { x.tremolo(6, depth: 60.db, floor: v) }, 30.db, -30.db, -20.db],
      'ride/range' => [->(x, v) { x.ride(-14, range: v, up: 0.1, down: 0.1) }, -9.db, 9.db, 3.db] }.each do |path, (patch, one, other, to)|
      it "has one knob, that turns, prints, and loads: #{path}" do
        a, b = [one, other].map { |v| heard(effect { |x| patch.call(x, v) }) { |s| [knob(s, path).spec.range, knob(s, path).latest_value] } }
        expect(apart(a, b)).to eq(0)
        expect(a.out[0]).to eq(b.out[0])
        expect(a.out[1]).to be_within(1e-12).of(b.out[1])
        turned = expect_kept(effect { |x| patch.call(x, one) }, { path => to }, written: effect { |x| patch.call(x, to) }, blocks: 160, within: 2e-4)
        expect(apart(turned, heard(effect { |x| patch.call(x, one) }, blocks: 160))).to be > 1e-3
      end
    end

    it "keeps a compander's lower limit under the one turned below it" do
      points = [[-60.db, -40.db], [-20.db, -18.db], [0.db, -10.db]]
      expect_kept(effect { |x| x.compand(points, min_gain: 3.db, max_gain: 10.db) }, { 'compand/max_gain' => 0.db }, blocks: 60)
    end
  end

  it 'gives an infinite number a knob at the top of its range, that prints, saves, and loads once turned' do
    top = effect { |x| x.compress(threshold: -20.db, ratio: Float::INFINITY) }
    a = heard(top) { |s| [knob(s, 'compress/ratio').spec.range, knob(s, 'compress/ratio').latest_value, printed(s), saved(s)] }
    expect(a.out[0..1]).to eq([1.0..100.0, 100.0])
    expect(a.out[2]).to include('ratio: Float::INFINITY')
    expect(apart(heard({ doc: a.out[3] }), a)).to eq(0)
    expect_kept(top, { 'compress/ratio' => 8 }, written: effect { |x| x.compress(threshold: -20.db, ratio: 8) }, blocks: 60)
    # (turned away and back: the flat top again)
    expect(apart(heard(top, [{ 'compress/ratio' => 3 }, { 'compress/ratio' => 100 }], blocks: 80), heard(top, blocks: 80))).to be < 1e-6
    up = effect { |x| x.compress(threshold: -20.db, upward_threshold: -40.db, upward_ratio: Float::INFINITY) }
    expect_kept(up, { 'compress/upward_ratio' => 3 }, blocks: 60)
    points = [[-60.db, -40.db], [-20.db, -18.db], [0.db, -10.db]]
    expect_kept(effect { |x| x.compand(points, max_gain: Float::INFINITY) }, { 'compand/max_gain' => 3.db }, blocks: 60)
  end

  describe 'a number beside a knob or an LFO in a compander' do
    { 'compress/ratio' => [20, ->(x, v) { x.compress(threshold: MB::Sound.knob(:t, -30.db, range: -60.db..0.db), ratio: v) }, 1.5],
      'compress/threshold' => [-50.db, ->(x, v) { x.compress(threshold: v, ratio: MB::Sound.knob(:t, 8, range: 1..20)) }, -20.db],
      'expand/ratio' => [20, ->(x, v) { x.expand(threshold: 1.hz.lfo.at(0.05..0.3), ratio: v) }, 1.5],
      'noise_gate/threshold' => [-6.db, ->(x, v) { x.noise_gate(threshold: v, ratio: MB::Sound.knob(:t, 8, range: 1..20)) }, -30.db] }.each do |path, (to, patch, from)|
      it "turns as one written there: #{path}" do
        turned = heard(effect { |x| patch.call(x, from) }, { path => to }, blocks: 60)
        expect(apart(turned, heard(effect { |x| patch.call(x, to) }, blocks: 60))).to be < 1e-5
        expect(apart(turned, heard(effect { |x| patch.call(x, from) }, blocks: 60))).to be > 1e-3
      end
    end
  end

  describe 'crossovers turned past each other' do
    { 'bands' => ['bands/edge[%d]/frequency', ->(x, a, b) { x.bands(a, b) { |lo, mid, hi| lo + mid * 0.1 + hi } }, [200, 2000]],
      'squeeze' => ['squeeze/split[%d]/frequency', ->(x, a, b) { x.squeeze(split: [a, b]) }, [120, 2500]] }.each do |word, (path, patch, from)|
      it "sounds the same whichever moved first, printed and saved too: #{word}" do
        code = effect { |x| patch.call(x, *from) }
        low, high = [0, 1].map { |i| format(path, i) }
        [[5000, 9000], [9000, 3000], [400, 100], [700, 700]].each do |a, b|
          first = expect_kept(code, [{ low => a }, { high => b }], written: effect { |x| patch.call(x, a, b) }, blocks: 90, within: 2e-5)
          expect(apart(first, heard(code, [{ high => b }, { low => a }], blocks: 90))).to be < 2e-5
        end
        # (the knobs hold what was turned)
        r = heard(code, [{ low => 9000 }, { high => 3000 }], blocks: 6) { |s| [low, high].map { |p| knob(s, p).latest_value } }
        expect(r.out).to eq([9000, 3000])
      end
    end

    it 'still refuses falling frequencies in a script, and takes a note' do
      expect { 110.hz.saw.bands(2000, 200) }.to raise_error(ArgumentError, /must increase/)
      expect(110.hz.saw.bands(MB::Sound::C5)[0].sample(100).length).to eq(100)
    end
  end

  it "turns a reverb's duck: written as 0 dB or a full cut" do
    [0.db, 1.0, 0].each do |d|
      patch = ->(x, v) { x.reverb(room_size: 0.4, decay: 1, duck: v, threshold: -40.db) }
      turned = expect_kept(effect { |x| patch.call(x, d) }, { 'reverb/duck' => -30.db }, blocks: 160, within: 2e-4)
      expect(apart(turned, heard(effect { |x| patch.call(x, d) }, blocks: 160))).to be > 0.003
    end
    expect { heard(effect { |x| x.reverb(room_size: 0.4) }, { 'reverb/duck' => 0.5 }) }.to raise_error(ArgumentError, /without duck: it has none/)
  end

  it 'turns a freq_shift there and back apart where the code gives both the same number' do
    # (where a 1000 Hz sine comes out)
    peak = ->(h) { x = h.left[-48000..]; Numo::Pocketfft.rfft(x).abs.max_index }
    code = ->(**o) { ->(_) { 1000.hz.sine.at(0.3).freq_shift(300, **o) { |s| s * 0.5 } } }
    a = heard(code.(back: 300), { 'freq_shift/hz' => 100 }, blocks: 90) { |s| [printed(s), saved(s), *%w[hz back].map { |n| knob(s, "freq_shift/#{n}").latest_value }] }
    expect(a.out[2..]).to eq([100, 300])
    expect([a, heard(a.out[0], blocks: 90), heard({ doc: a.out[1] }, blocks: 90), heard(code.(back: 300), blocks: 90)].map(&peak)).to eq([800, 800, 800, 1000])
    expect(peak.(heard(code.(back: 300), { 'freq_shift/back' => 100 }, blocks: 90))).to eq(1200)
    expect(peak.(heard(code.(), { 'freq_shift/hz' => 100 }, blocks: 90))).to eq(1000)
    expect { heard(code.(), { 'freq_shift/back' => 100 }) }.to raise_error(ArgumentError, /without back: it shifts back by hz/)
  end

  describe 'a setting that turns nothing as the code wrote it' do
    { 'compress/makeup' => [->(x) { x.compress(makeup: :auto) }, /:auto isn't a number it can turn from/],
      'compress/auto_makeup' => [->(x) { x.compress(auto_makeup: -10.db) }, /-10\.db isn't one of false, true/],
      'reverb/modulation' => [->(x) { x.reverb }, /another one is a new reverb/],
      'flanger/dry' => [->(x) { x.flanger }, /turn mix:/],
      'flanger/wet' => [->(x) { x.flanger }, /turn mix:/],
      'flanger/interpolation' => [->(x) { x.flanger }, /another one is a new flanger/],
      'phaser/dry' => [->(x) { x.phaser }, /turn mix:/],
      'phaser/wet' => [->(x) { x.phaser }, /turn mix:/],
      'phaser/center' => [->(x) { x.phaser(center: MB::Sound::C5) }, /it is a note, which follows the tuning: write Hz/],
      **%w[drive crush shimmer lowpass highpass stretch shift].to_h { |n|
        ["reverb/#{n}", [->(x) { x.reverb(:room, feedback_enabled: false, damping: nil, lowpass: 5000) }, /without feedback there are no loops for it/]]
      } }.each do |path, (patch, why)|
      it "says why: #{path}" do
        expect { heard(effect(&patch), { path => 0.5 }, blocks: 3) }.to raise_error(ArgumentError, why)
      end
    end

    it "still fades a reverb's input with freeze: where it has no feedback" do
      code = effect { |x| x.reverb(:room, feedback_enabled: false) }
      expect(apart(heard(code, { 'reverb/freeze' => 1 }), heard(code))).to be > 0.01
    end
  end

  describe 'code printed after a turn' do
    it "runs with a phaser's mode at the top its stages have, whatever the feedback's sign" do
      code = effect { |x| x.phaser(oscillate: 0, stages: 6, feedback: -1.05) }
      a = heard(code, blocks: 3) { |s| knob(s, 'phaser/oscillate').spec.range }
      expect(a.out).to eq(0.0..2.0)
      expect_kept(code, { 'phaser/oscillate' => 2 }, blocks: 120, within: 0.01)
      [2, 4].each { |n| expect { heard(heard(effect { |x| x.phaser(oscillate: true, stages: n, feedback: -1.05) }, { 'phaser/feedback' => 0.5 }) { |s| printed(s) }.out) }.not_to raise_error }
      expect { heard(effect { |x| x.phaser(oscillate: true, stages: 2, feedback: -1.05) }, { 'phaser/oscillate' => 1 }) }.to raise_error(ArgumentError, /2 stages have one mode/)
      expect { heard(effect { |x| x.phaser(oscillate: 5, stages: 6, feedback: -1.05) }) }.to raise_error(/6 stages have 3 modes/)
    end

    it "runs with a flanger's feedback at 0 where it has noise" do
      expect_kept(effect { |x| x.flanger(:jet, seed: 3) }, { 'flanger/feedback' => 0 }, blocks: 60, within: 0.02)
      expect { 110.hz.saw.flanger(:jet, feedback: 0) }.to raise_error(ArgumentError, /rides the feedback loop/)
    end
  end

  it "plays a tape ping-pong's last echo with a knob for its spread, as with the number" do
    ends = [true, false].map { |cells|
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 800)
      MB::Sound.rewind
      MB::Sound::Session.with_context(session: s) {
        # (settings turn in a track's build and at the console only)
        allow(MB::Sound::GraphNode::BuilderSection).to receive(:live?).and_return(cells)
        MB::Sound.bg(:x, 110.hz.saw.at(0.3).for(0.2123).tape_echo(:ping_pong, time: 0.0213, seed: 5))
      }
      80.times { s.process_buffer }
      s.close
      out.captured.map { |c| c.ne(0).where[-1] }.max
    }
    expect(ends[0]).to eq(ends[1])
    allow(MB::Sound::GraphNode::BuilderSection).to receive(:live?).and_call_original
    wide = effect { |x| x.tape_echo(:ping_pong, time: 0.0213, seed: 5) }
    expect_kept(wide, { 'tape_echo/spread' => 0.4 }, written: effect { |x| x.tape_echo(:ping_pong, time: 0.0213, seed: 5, spread: 0.4) }, blocks: 80, within: 1e-4)
  end

  describe "a reverb's shimmer" do
    it 'keeps its loop from growing wherever a hand turns it, and comes back with undo' do
      plate = effect { |x| x.reverb(:plate) }
      rest = heard(plate, blocks: 120).left.abs.max
      [{ 'reverb/shimmer' => 0.05 }, { 'reverb/shimmer' => 0.2 }, { 'reverb/shimmer' => 0.5, 'reverb/stretch' => 2 }].each do |turns|
        code = turns.key?('reverb/stretch') ? effect { |x| x.reverb(:plate, stretch: 1, max_stretch: 2) } : plate
        a = heard(code, turns, blocks: 480).left
        expect(a.abs.max).to be < 3 * rest, "#{turns}: #{a.abs.max}"
      end
      frozen = heard(effect { |x| x.reverb(:shimmer) }, { 'reverb/freeze' => 1 }, blocks: 480).left
      expect(frozen[-48000..].abs.max).to be < 2 * rest

      back = heard(plate, [{ 'reverb/shimmer' => 0.5 }, *Array.new(180) { {} }, { 'reverb/shimmer' => 0 }], blocks: 480).left
      expect(back[-48000..].abs.max).to be < 1.5 * rest
    end

    ends = { shimmer: [0.2, 1.0], freeze: [1.0], shift: [0.5, 100.0], stretch: [0.25, 2.0] }
    # (one preset of them and three pairs in the slow tier: SweepSample)
    SweepSample.rows(MB::Sound::GraphNode::Reverb.presets.keys, daily: 0, full: 1) do |preset, i, tier|
      it "grows in :#{preset} with no two of its loop's knobs at their ends", **tier, render_budget: { seconds: 200, reason: 'growth takes seconds to show, 18 pairs of 8 s' } do
        code = effect { |x| x.reverb(preset, stretch: 1, max_stretch: 2, decay: 20) }
        rest = heard(code, blocks: 240).left.abs.max
        # (a Range of shifts, one a line, doesn't turn)
        pairs = ends.keys.combination(2).reject { |ab| ab.include?(:shift) && %i[rise fall].include?(preset) }
        SweepSample.take(pairs.flat_map { |a, b| ends[a].product(ends[b]).map { |x, y| [a, x, b, y] } }, 3, i).each do |a, x, b, y|
          l = heard(code, { "reverb/#{a}" => x, "reverb/#{b}" => y }, blocks: 480).left
          early, late = l[96000...192000].abs.max, l[-96000..].abs.max
          expect(late).to be < [2 * early, 4 * rest, 1].max, "#{a} #{x} #{b} #{y}: #{early} then #{late}"
        end
      end
    end
  end

  describe 'a loud input to a delay whose echoes feed back' do
    it 'plays as a quiet one does, louder, and a loop past 1 still stays bounded' do
      play = ->(node) { Array.new(40) { (node.respond_to?(:outputs) ? node.outputs : [node]).map { |c| c.sample(800).dup }.first }.reduce(:append) }
      loops = {
        delay: ->(x) { x.delay(0.1, feedback: 0.6) },
        insert: ->(x) { x.delay(0.1, feedback: 0.6) { |d| d.lp1(3000) } },
        loop: ->(x) { x.feedback { |fb, i| i + fb.delay(0.1) * 0.6 } },
        dual: ->(x) { x.dual_delay(0.1, 0.13, feedback: 0.6) },
        ping_pong: ->(x) { x.ping_pong(0.1, feedback: 0.6) },
        multitap: ->(x) { x.multitap(0.1, 0.17, feedback: 0.6) },
      }
      loops.each do |name, fx|
        quiet, loud = [1, 128].map { |g| play.(fx.(220.hz.sine.at(g))) }
        expect(quiet.abs.max).to be > 0.9
        expect((loud / 128 - quiet).abs.max).to be < 1e-5, "#{name}: #{loud.abs.max} for #{quiet.abs.max * 128}"
      end

      grows = play.(220.hz.sine.at(2).feedback { |fb, i| i + fb.delay(0.01) * 1.5 })
      expect(grows.abs.max).to be_between(16, 16 * 1.5 + 2)
    end
  end

  it "moves a crossover's edge without a step" do
    code = ->(c) { MB::Sound.synth(c, voices: 1) { |v| v.hz.sine * 0.3 * v.amp_env(0.01, 0.01, 1, 0.1) }.bands(200, 3000) { |a, b, d| a + b * 0.5 + d * 0.8 } }
    steps = [{}, { 'bands/edge[0]/frequency' => 4000 }].map { |turn|
      l = heard(code, [{}, {}, turn], blocks: 8).left[4 * 800 - 1..5 * 800]
      (l[1..] - l[0..-2]).abs.max
    }
    expect(steps[1]).to be < 2.5 * steps[0]
  end

  describe 'a turn made while a voice sleeps' do
    { 'limit/ceiling' => [->(x) { x.limit(ceiling: -30.db) }, 0.316], 'compress/makeup' => [->(x) { x.compress(threshold: -20.db, makeup: 0.db) }, 4],
      'bands/edge[0]/frequency' => [->(x) { x.bands(200, 3000) { |a, b, c| a + b * 0.5 + c * 0.8 } }, 1500] }.each do |path, (fx, to)|
      it "is there from the next note's first sample: #{path}" do
        ends = [true, false].map { |skip|
          # (a note, silence for seconds, a note)
          code = ->(c) { MB::Sound.synth(MB::Sound.seq(MB::Sound::A3, *[nil] * 31).n8.loop, voices: 1, skip_idle: skip) { |v| fx.(v.hz.saw.at(0.2) * v.amp_env(0.001, 0.05, 0.0, 0.01)) } }
          heard(code, [*Array.new(200) { {} }, { path => to }], blocks: 490).left
        }
        expect(ends[0][-60000..].abs.max).to be > 0.01
        # (a limiter's gain was still letting go when the voice fell asleep:
        # 0.0004 without a turn)
        expect((ends[0] - ends[1]).abs.max).to be < 2e-3, "#{(ends[0] - ends[1]).abs.max}"
      end
    end
  end

  # (his K101: `turn :"x/duck/amount", 6.db` said "limited to 0 dB", no
  # ducking, where `amount: 6.db` is 6 dB down)
  describe 'a change in dB that only goes one way' do
    settings = { 'duck/amount' => [6, -6], 'swell/amount' => [-6, 6], 'tremolo/floor' => [40, -40], 'tremolo/depth' => [20, -20], 'reverb/duck' => [12, -12], 'ride/range' => [-5, 5] }

    def played
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
      @either_sign = s
      MB::Sound::Session.with_context(session: s) {
        riff = MB::Sound.seq(MB::Sound::A3).n4.loop
        MB::Sound.track(:x, riff) { |c|
          k = c.synth(voices: 1) { |v| v.hz.saw * v.amp_env }
          k.duck(k, amount: 12.db).swell(k, amount: -3.db).tremolo(4, floor: 30.db).reverb(:room, duck: 6.db).ride(-20, range: -4.db)
        }
        MB::Sound.bg(:x)
        3.times { s.process_buffer }
        yield s
      }
    end

    after do
      @either_sign&.close
      MB::Sound.rewind
    end

    it 'turns the same way for either sign, as the code reads it' do
      played { |s|
        at = ->(n) { 2.times { s.process_buffer }; s.knobs.fetch(n).latest_value.to_f.to_db.round(3) }
        expect(settings.keys.map { |n| at.(:"x/#{n}") }).to eq([-12, 3, -30, -12, -6, 4])
        settings.each do |n, (typed, means)|
          MB::Sound.turn(:"x/#{n}", typed.db)
          expect(at.(:"x/#{n}")).to be_within(0.01).of(means), n
          MB::Sound.turn(:"x/#{n}", (means / 2.0).db) if n != 'tremolo/floor'
          expect(at.(:"x/#{n}")).to be_within(0.01).of(means / 2.0), n if n != 'tremolo/floor'
        end
      }
    end

    it 'reads keyframes and a ramp\'s start so too, and still limits a setting whose sign means something' do
      played { |s|
        k = s.knobs.fetch(:'x/duck/amount')
        MB::Sound.turn(k.name, 0 => 3.db, 1.n16 => 20.db)
        20.times { s.process_buffer }
        expect(k.latest_value.to_f.to_db).to be_within(0.01).of(-20)
        MB::Sound.turn(k.name, 10.db, over: 1.n16, from: 2.db)
        s.process_buffer
        expect(k.latest_value.to_f.to_db).to be_between(-4, -2)
        20.times { s.process_buffer }
        expect(k.latest_value.to_f.to_db).to be_within(0.01).of(-10)
        expect { MB::Sound.turn(:'x/duck/threshold', 6.db) }.to raise_error(MB::Sound::Param::Error, /limited to/)
      }
    end
  end
end
