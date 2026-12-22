# Synth lanes' shared controllers read once per block and handed to every
# lane's fused regions (MB::Sound::Plan::SharedInputs).
RSpec.describe(MB::Sound::Plan::SharedInputs) do
  around do |ex|
    old = MB::Sound::Plan.precision
    MB::Sound::Plan.precision = :exact
    ex.run
  ensure
    MB::Sound::Plan.precision = old
  end

  # A synth whose lanes read the mod wheel and bend in several places;
  # +extra+ adds to each lane's graph.
  def make_synth(file = 'spec/test_data/dense_modulated.mid', voices: 4, skip_idle: true, &extra)
    MB::Sound.seed(0)
    MB::Sound.synth(file, voices: voices, skip_idle: skip_idle) { |v|
      base = v.hz.glide(50.ms)
      mod = v.cc(1, range: 1.0..2.0)
      e = v.fm_env(0, 1, 0.5, 0.3) * base.transpose(12).sine.pm(mod * base.sine)
      out = v.amp_env * base.sine.pm(e * mod + v.bend) * 0.1
      extra ? extra.call(v, out) : out
    }
  end

  def render(synth, sizes, unshared: false, &each_block)
    synth.instance_variable_set(:@shared_inputs, nil) if unshared
    out = []
    sizes.each_with_index do |n, i|
      each_block&.call(synth, i)
      b = synth.sample(n)
      break if b.nil?

      out.concat(b.to_a)
    end
    out
  end

  let(:sizes) { [128, 1, 37, 512, 800, 128, 64] * 6 }

  it 'shares the controllers and bend read by several lanes' do
    s = make_synth
    s.sample(128)
    labels = s.shared_inputs.sources.map { |x| MB::Sound::Plan.class_label(x) }
    expect(labels).to include('Notes::Control', 'Notes::Bend')
    expect(s.shared_inputs.blocks).to eq(1)
  end

  it 'gives the same samples as reading every Tee branch, at any block sizes' do
    a = render(make_synth, sizes)
    b = render(make_synth, sizes, unshared: true)
    expect(a.length).to be > 10000
    expect(a).to eq(b)
  end

  it 'gives the same samples with idle lanes skipped and not' do
    %w[spec/test_data/c_major.mid spec/test_data/dense_modulated.mid].each do |f|
      [true, false].each do |skip|
        a = render(make_synth(f, skip_idle: skip), sizes)
        b = render(make_synth(f, skip_idle: skip), sizes, unshared: true)
        expect(a).to eq(b)
      end
    end
  end

  it "leaves a lane's own nodes with the lane (skipped lanes advance them)" do
    # A lane's trigger read by two regions (two key-synced tones and a
    # boundary shaper between them); c_major.mid leaves lanes idle, so
    # they are skipped (a double advance once changed the sound and kept
    # the synth from ending: bin/synths/fm_kick.rb)
    make = -> {
      MB::Sound.seed(0)
      MB::Sound.synth('spec/test_data/c_major.mid', voices: 4) { |v|
        a = (v.freq * 1.01).tone.sine.reset(v.trigger).filter(:lowpass, cutoff: 3000) * v.env(0, 0.2, 0, 0.1)
        b = v.freq.tone.saw.reset(v.trigger) * v.amp_env(0, 0.3, 0, 0.1)
        a * 0.3 + b * 0.2
      }
    }
    s = make.call
    s.sample(128)
    expect(s.shared_inputs.sources.grep(MB::Sound::Notes::Node).select { |n| n.notes }).to be_empty
    expect(render(make.call, [128] * 300)).to eq(render(make.call, [128] * 300, unshared: true))
  end

  it 'gives the same samples in check mode' do
    old = MB::Sound::Plan.check
    MB::Sound::Plan.check = :raise
    a = render(make_synth, sizes.first(12))
    MB::Sound::Plan.check = old
    b = render(make_synth, sizes.first(12), unshared: true)
    expect(a).to eq(b)
  end

  it 'leaves out a controller read by a node outside every region' do
    s = make_synth { |v, out| out * v.cc(1, range: 1.0..2.0).proc { |x| x } }
    s.sample(64)
    shared = s.shared_inputs.sources
    expect(shared.map { |x| MB::Sound::Plan.class_label(x) }).to include('Notes::Bend')
    mod = s.notes[0].cc(1, range: 1.0..2.0)
    expect(shared.select { |x| x.equal?(mod) }).to be_empty
    expect(shared.length).to be >= 2

    a = render(make_synth { |v, out| out * v.cc(1, range: 1.0..2.0).proc { |x| x } }, sizes.first(20))
    b = render(make_synth { |v, out| out * v.cc(1, range: 1.0..2.0).proc { |x| x } }, sizes.first(20), unshared: true)
    expect(a).to eq(b)
  end

  it 'stays exact when a region stops planning in the middle of a block' do
    stop = ->(s, i) { s.plans[2].regions.last.disable('spec') if i == 5 }
    a = render(make_synth, sizes.first(20), &stop)
    b = render(make_synth, sizes.first(20), unshared: true, &stop)
    expect(a).to eq(b)
  end

  it 'stays exact when a lane rebuilds its plans in the middle of a block' do
    rebuild = ->(s, i) { s.plans[1].stale! if i == 4 || i == 9 }
    a = render(make_synth, sizes.first(20), &rebuild)
    b = render(make_synth, sizes.first(20), unshared: true, &rebuild)
    expect(a).to eq(b)
  end

  it "hands a lane read in a window its part of a guarded block (protos-1: a whole block's replay for a 600-sample piece)" do
    # A shared Constant (a preset param) read in every lane, a boundary
    # (decimate) before the filter, and the stream's end running regions
    # unfused (SharedInputs#guard!) while other lanes read pieces
    make = -> {
      MB::Sound.seed(0)
      c = 150.constant.named('cutoff')
      MB::Sound.synth('spec/test_data/c2_sustain.mid', voices: 2) { |v|
        mix = v.hz.saw.decimate(38461.5)
        mix.lp4(c * 2 ** (v.number / 40.0), resonance: 0.4) * v.env(0, 0.1, 0.5, 0.1)
      }
    }
    blocks = [800] * 107 + [600] + [800] * 10
    a = render(make.call, blocks)
    expect(a.length).to be > 48000
    expect(render(make.call, blocks, unshared: true)).to eq(a)
  end

  # shared-input-end-1: the shared input ends inside a block, so each lane's
  # last block is short, and the Tee both channels read it through asks for
  # the rest.  The lanes got the same short buffer again: "Tried to truncate
  # inputs more than once" (which stopped the player), or up to 0.6 off.
  {
    'a unison' => ->(v, gate) { v.hz.unison(3, spread: 0.5) { |p| p.saw }.lp4(800) * (v.env(0.01, 0.2, 0.6, 0.3, gm: false) * gate) },
    'channels of one signal' => ->(v, gate) {
      x = (v.hz.saw * gate * v.env(0.01, 0.2, 0.6, 0.3, gm: false)).peq({ 400 => 6.db })
      [x * 0.5, x.filter(:highpass, cutoff: 300) * 0.4]
    },
  }.each do |name, voice|
    it "ends voices with a shared input that ends inside a block as unplanned (#{name})" do
      old = MB::Sound::Plan.enabled
      play = ->(planned, seconds, size) {
        MB::Sound::Plan.enabled = planned
        MB::Sound.rewind
        MB::Sound.with_seed(1) {
          gate = 0.7.constant.until(seconds)
          clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E4, [MB::Sound::C4, MB::Sound::G4]).n16.loop
          outs = clip.synth(voices: 4) { |v| instance_exec(v, gate, &voice) }.outputs
          blocks = []
          60.times do
            blocks << outs.map { |o| o.sample(size)&.to_a }
            break if blocks.last.any?(&:nil?)
          end
          [blocks, outs[0].graph.grep(MB::Sound::Synth).first]
        }
      }
      [[0.301, 800], [0.31, 333], [0.3, 800]].each do |seconds, size|
        ref, = play.(false, seconds, size)
        got, synth = play.(true, seconds, size)
        expect(synth.shared_inputs.blocks).to be > 0
        expect(ref.last).to eq([nil, nil])
        expect(got).to eq(ref), "#{seconds} s, blocks of #{size}"
      end
    ensure
      MB::Sound::Plan.enabled = old
      MB::Sound.rewind
    end
  end

  it 'shows a window the part of a short buffer in it, and nil past its end' do
    s = make_synth
    s.sample(128)
    shared = s.shared_inputs
    src = shared.sources.first
    allow(src).to receive(:sample).and_return(Numo::SFloat[1, 2, 3, 4, 5], nil)
    shared.begin_block(12)
    branches = shared.instance_variable_get(:@branches)[0]
    parts = [[0, 4], [4, 4], [8, 4]].map { |offset, count|
      shared.window(offset, count) { Array.new(2) { shared.read(src, branches.first(1))&.to_a } }
    }
    expect(parts).to eq([[[1, 2, 3, 4], [1, 2, 3, 4]], [[5], nil], [nil, nil]])

    # (a reader leaving the plans later in the block gets the rest too:
    # nothing for the branch that read it, the buffer for another)
    shared.guard!
    expect(branches[0].sample(12)).to be_nil
    expect(branches[1].sample(12).to_a).to eq([1, 2, 3, 4, 5])
  ensure
    shared&.end_block
  end

  # shared-input-end-1's review: each lane reads its own part of a block, and
  # readers that leave the plans (#guard!) read replays, in any order.
  it 'gives every lane its part after a guard, whatever windows came before' do
    s = make_synth
    s.sample(128)
    shared = s.shared_inputs
    src = shared.sources.first
    branches = shared.instance_variable_get(:@branches)[0]
    allow(src).to receive(:sample).and_return(Numo::SFloat[1, 2, 3, 4, 5], nil)
    shared.begin_block(12)
    shared.guard!
    # A lane unfused in its first window, planned in its second
    expect(shared.window(0, 3) { branches[0].sample(3).to_a }).to eq([1, 2, 3])
    expect(shared.window(3, 6) { Array.new(2) { shared.read(src, branches.first(1))&.to_a } }).to eq([[4, 5], nil])
    # A window past the end leaves the lanes after it theirs
    expect(shared.window(6, 6) { branches[0].sample(6) }).to be_nil
    expect(branches[1].sample(12).to_a).to eq([1, 2, 3, 4, 5])
    expect([4, 5].map { |offset| shared.over?(src, offset) }).to eq([false, true])
  ensure
    shared&.end_block
  end

  it 'fills the block from a source that gives a short buffer and goes on' do
    s = make_synth
    s.sample(128)
    shared = s.shared_inputs
    src = shared.sources.first
    allow(src).to receive(:sample).and_return(Numo::SFloat[1, 2], Numo::SFloat[3], Numo::SFloat[4, 5])
    shared.begin_block(5)
    expect(shared.buffers[src].to_a).to eq([1, 2, 3, 4, 5])
  ensure
    shared&.end_block
  end

  # Voices ending in a Ruby block may sleep and wake inside a block, which
  # they then read in windows; their envelopes' attack time ends with the
  # shared input or before it, which takes them off the plans.  (Inputs made
  # of samples: `.until` keeps every lane awake.)
  it 'ends sleeping and waking voices as unplanned when their shared inputs end' do
    old = MB::Sound::Plan.enabled
    ramp = ->(level, seconds) {
      n = (seconds * 48000).round
      MB::Sound::GraphNode::NodeSequence.new(Numo::SFloat.new(n).seq * (0.2 * level / n) + 0.8 * level)
    }
    play = ->(seed, planned, rebuilds = nil) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      r = Random.new(seed)
      MB::Sound.with_seed(1) {
        seconds = r.rand(0.1..1.0)
        level = ramp.(0.7, seconds)
        attack = ramp.(0.004, seconds - r.rand(0..3) * 0.02)
        notes = Array.new(r.rand(3..8)) { r.rand < 0.45 ? MB::Sound::R : [MB::Sound::C3, MB::Sound::G3, MB::Sound::C4].sample(random: r) }
        clip = MB::Sound.seq(MB::Sound::C3, *notes).public_send([:n16, :n8, :n4].sample(random: r))
        outs = clip.synth(voices: r.rand(2..4)) { |v|
          e = v.env(attack, 0.05, 0, 0.01, gm: false)
          [v.hz.saw * e, v.hz.saw.lp4(700) * level * e].map { |x| x.proc { |b| b } }
        }.outputs
        size = [800, 3000, 9000].sample(random: r)
        blocks = []
        (72000 / size).times do
          rebuilds&.apply
          blocks << outs.map { |o| o.sample(size)&.to_a }
          break if blocks.last.any?(&:nil?)
        end
        blocks
      }
    }
    bad = (0...40).select { |seed|
      ref = play.(seed, false)
      (play.(seed, true) rescue $!.message) != ref ||
        PlanSpecHelpers.late_rebuilds(seed) { |r| play.(seed, true, r) rescue $!.message } != ref
    }
    expect(bad).to eq([])
  ensure
    MB::Sound::Plan.enabled = old
    MB::Sound.rewind
  end

  # A level all voices share that itself moves with a riser they read too,
  # and that riser ending.  Rebuilt inline, or landing blocks later as on the
  # live worker (the level's region then runs unfused while the shared inputs
  # are being sampled).  Before: the level sampled first read the riser's
  # last block (from the first sample on), and a guard in the middle of the
  # sampling told the voices that inputs not sampled yet were over, so voices
  # or the whole synth ended for good, or raised.
  {
    'the level first' => ->(v, riser, level, e) { v.hz.saw * level * riser * e },
    'the riser first' => ->(v, riser, level, e) { v.hz.saw * riser * level * e },
    'the level as a cutoff' => ->(v, riser, level, e) { (v.hz.saw * 0.5).lp4(level * 2000 + 200) * riser * e },
    'two channels' => ->(v, riser, level, e) {
      x = (v.hz.saw * 0.5 + v.hz.sine * riser * 0.4) * e
      [x * level, x.lp4(900)]
    },
    'a filter in the voice' => ->(v, riser, level, e) { (v.hz.saw.lp4(1200) * 0.5 + v.hz.sine * riser * 0.5).lp4(level * 3000) * e * level },
  }.each do |name, voice|
    it "plays voices sharing a level and the riser it moves with as unplanned, rebuilt at once or later (#{name})" do
      old = MB::Sound::Plan.enabled
      landed = 0
      play = ->(seed, planned, late) {
        MB::Sound::Plan.enabled = planned
        MB::Sound.rewind
        r = Random.new(seed)
        PlanSpecHelpers.late_rebuilds(seed) do |rebuilds|
          Thread.current[:mb_sound_plan_deferral] = nil unless late
          MB::Sound.with_seed(1) {
            riser = (2.hz.lfo.sine * 0.3 + 0.5).until(r.rand(0.05..0.4))
            level = 3.hz.lfo.sine * 0.2 + 0.3 + riser * 0.3
            clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n16
            clip = clip.loop if r.rand < 0.5
            g = clip.synth(voices: r.rand(2..4)) { |v| instance_exec(v, riser, level, v.env(0.01, 0.1, 0.6, 0.1, gm: false), &voice) }
            outs = g.respond_to?(:outputs) ? g.outputs : [g]
            size = [128, 800, 512].sample(random: r)
            out = []
            (30000 / size).times do
              rebuilds.apply if late
              out << outs.map { |o| o.sample(size)&.to_a }
              break if out.last.any?(&:nil?)
            end
            landed += rebuilds.landed
            out
          }
        end
      }
      bad = (0...6).flat_map { |seed|
        ref = play.(seed, false, false)
        [false, true].reject { |late| (play.(seed, true, late) rescue $!.message) == ref }.map { |late| [seed, late ? :late : :inline] }
      }
      expect(bad).to eq([])
      expect(landed).to be > 0
    ensure
      MB::Sound::Plan.enabled = old
      MB::Sound.rewind
    end
  end

  it 'guarded while its sources are being sampled, gives each branch this block, never the last one or an end' do
    s = make_synth
    s.sample(128)
    shared = s.shared_inputs
    branches = shared.instance_variable_get(:@branches)
    expect(shared.sources.length).to be >= 2
    seen = []
    shared.sources.each_with_index do |src, i|
      allow(src).to receive(:sample) do |n|
        shared.guard! if i == 0
        seen << branches.map { |list| list[0].replay&.to_a&.first }
        Numo::SFloat.new(n).fill(i + 10)
      end
    end
    shared.begin_block(4)
    n = shared.sources.length
    expect(seen).to eq(Array.new(n) { |i| Array.new(n) { |j| j < i ? j + 10 : nil } })
    expect(branches.map { |list| list[0].sample(4).to_a }).to eq(Array.new(n) { |i| [i + 10] * 4 })
  ensure
    shared&.end_block
  end

  it 'is off with plans off' do
    old = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = false
    expect(make_synth.shared_inputs).to be_nil
  ensure
    MB::Sound::Plan.enabled = old
  end
end
