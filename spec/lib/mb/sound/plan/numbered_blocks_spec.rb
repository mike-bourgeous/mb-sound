# A voice group's blocks are numbered by its Synth, and what a run computed
# waits on each region's root until it is read (Plan::Block, Plan::Kept), so
# no read of one part moves another.  Each voice here once played wrong
# samples, or stopped its player, with lane groups on: a second read, or a
# read of another size, was taken for the next block.
RSpec.describe('Lane groups with numbered blocks', :aggregate_failures) do
  around do |ex|
    old = [MB::Sound::Plan.enabled, MB::Sound::Plan.lanes, MB::Sound::Plan.rebuilds]
    ex.run
  ensure
    MB::Sound::Plan.enabled, MB::Sound::Plan.lanes, MB::Sound::Plan.rebuilds = old
  end

  after { MB::Sound.rewind }

  # [the channels of +seconds+ of the synth the block builds, read in blocks
  # of +size+ (a number, or a list taken in turn), lanes run together].
  def render(planned, size, seconds)
    MB::Sound::Plan.enabled = planned
    MB::Sound::Plan.lanes = true
    MB::Sound.rewind
    MB::Sound.with_seed(1) {
      g = yield
      outs = g.respond_to?(:outputs) ? g.outputs : [g]
      synth = outs[0].graph.grep(MB::Sound::Synth).first
      got = outs.map { [] }
      sizes = Array(size).cycle
      together = 0
      while got[0].length < seconds * 48000
        n = sizes.next
        bufs = outs.map { |o| o.sample(n)&.to_a }
        break if bufs.any?(&:nil?)

        bufs.each_with_index { |b, c| got[c].concat(b) }
        # (a rebuild makes new groups, which start over)
        together = [together, synth.lane_groups&.groups.to_a.sum(&:lane_runs)].max
      end
      [got, together]
    }
  end

  def notes(*names, length: :n8)
    names = names.map { |n| n.is_a?(Array) ? n.map { |x| MB::Sound.const_get(x) } : MB::Sound.const_get(n) }
    MB::Sound.seq(*names).public_send(length)
  end

  env = ->(v, release) { v.env(0.005, 0.1, 0.6, release, gm: false) }

  # name => [seconds, the synth]
  synths = {
    # The second level ran in the first one's group, before what it reads
    'a level all voices share, made from another' => [0.6, -> {
      a = (2.hz.lfo.sine * 0.3 + 0.5).until(0.5) * 0.5 + 0.2
      b = a * 0.5 + 0.2
      notes(:C3, :E3, :G3, :B3).loop.synth(voices: 4) { |v| (v.hz.saw * 0.5 + a * 0.1) * env.(v, 0.3) * b }
    }],
    # The same: every voice ended within three blocks
    'a level made from another, with exact lanes' => [0.6, -> {
      a = (2.hz.lfo.sine * 0.3 + 0.5).until(0.5) * 0.5 + 0.2
      b = a * 0.5 + 0.2
      notes(:C3, :E3, :G3, :B3).loop.synth(voices: 4, exact_lanes: true) { |v| (v.hz.saw * 0.5 + a * 0.1) * env.(v, 0.3) * b }
    }],
    # Its end inside a block made the sum ask for a piece of the block
    'a part cut by #until inside a block' => [0.8, -> {
      notes(:C4, :E4, :G4, :C5, length: :n16).loop.synth(voices: 3) { |v| (v.hz.saw.lp4(900) + (v.hz.saw * 0.5).until(0.05)) * env.(v, 0.05) }
    }],
    # The same with the cut part's source heard on its own too: the rest of
    # the block was written over the piece the sum still held
    'a part cut by #until that is also played whole' => [0.8, -> {
      notes(:C4, :E4, :G4, :C5, length: :n16).loop.synth(voices: 3) { |v|
        x = v.hz.saw * 0.4
        x.until(0.05) + x * env.(v, 0.05)
      }
    }],
    # A voice that ended read the frequency again, moving the others' ahead
    'a vibrato that drives two bells' => [2, -> {
      notes(:C4, :E4, :G4, :C5).synth(voices: 3) { |v|
        f = v.freq * (5.hz.lfo.sine * 0.05 + 1)
        v.trigger.ping(f, decay: 0.1).lp4(f * 3).pan(-0.5) + v.trigger.ping(f, decay: 0.6).lp4(f * 3).pan(0.3)
      }
    }],
    # The last block's level was off
    'a panned voice times an LFO and a riser that ends' => [0.6, -> {
      riser = (2.hz.lfo.sine * 0.3 + 0.5).until(0.31)
      lfo = 5.hz.lfo.sine * 0.3 + 0.5
      notes(:C3, :E3, :G3).loop.synth(voices: 4) { |v| (v.hz.saw * 0.4).pan(lfo - 0.4) * env.(v, 0.2) * riser }
    }],
    # The second part ran with the first while nothing read it, and played
    # as far ahead as the first one was long
    'a part that starts when another of its shape ends' => [0.8, -> {
      notes(:C4, :E4, :G4).loop.synth(voices: 3) { |v|
        a, b = [4, 3].map { |k| v.hz.saw.lp4(v.freq * k * env.(v, 0.1)) }
        a.until(0.2).and_then(b) * env.(v, 0.05)
      }
    }],
    # A shared input gave the start of its block to every read
    'a shared level read through #with_buffer' => [0.8, -> {
      l = 2.hz.lfo.sine * 0.3 + 0.5
      notes(:C3, :E3, :G3).loop.synth(voices: 3) { |v| ((v.hz.saw * l).with_buffer(300) + v.hz.sine * l) * env.(v, 0.1) }
    }],
  }

  synths.each do |name, (seconds, synth)|
    it "plays the unplanned samples: #{name}" do
      [64, 128, 333, 512, 800, 1000, [1, 367, 800, 90]].each do |size|
        ref, = render(false, size, seconds) { instance_exec(&synth) }
        got = together = nil
        play = -> { got, together = render(true, size, seconds) { instance_exec(&synth) } }
        # (a planned voice ending inside a block warns, with lane groups off too)
        name.include?('bells') ? expect(&play).to(output(/more data than requested|\A\z/).to_stderr) : play.call
        expect(got.map(&:length)).to eq(ref.map(&:length)), "blocks of #{size}"
        expect(got == ref).to eq(true), "blocks of #{size}"
        # (voices with an adapter may sleep, so they form no groups)
        expect(together).to be > 0, "blocks of #{size}: nothing ran together" unless name.include?('#with_buffer')
      end
    end
  end

  # The left side of a voice whose clip had ended asked again, and the right
  # one got a whole block for the rest of one: RangeError, the player stopped.
  it 'plays a stereo unison with a knob for its cutoff and level past the end of its clip' do
    play = ->(planned, size) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      MB::Sound.seed(1)
      clip = notes(:E3, :G3, :B3, :C4, length: :n16)
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
      MB::Sound.render(out, bars: 1, buffer_size: size, channels: 2) {
        MB::Sound.track(:lead) { |c|
          level = MB::Sound.knob(:lv, 0.6, range: 0.0..1.0)
          c.synth(voices: 4) { |v|
            v.hz.unison(3, spread: 0.5) { |p| p.saw }.lp4(level * 1000 + 600) * env.(v, 0.03) * level
          }
        }
        MB::Sound.bg(:lead, clip)
      }
      out.captured.map(&:to_a)
    }
    MB::Sound::Plan.rebuilds = :inline
    [64, 128, 333, 512, 800].each { |size|
      got = play.(true, size)
      expect(got[1].map(&:abs).max).to be > 0.1
      expect(got == play.(false, size)).to eq(true), "blocks of #{size}"
    }
  end

  # A part that waits isn't computed until it starts, so it hears what it
  # reads as it is then.
  it 'computes a waiting part when it starts, not ahead' do
    play = ->(grouped) {
      MB::Sound::Plan.lanes = grouped
      cut = 300.constant
      MB::Sound.rewind
      g = notes(:C4, length: :n1).loop.synth(voices: 3) { |v|
        a, b = [1, 2].map { |k| v.hz.saw.lp4(cut * k) }
        a.until(0.1).and_then(b) * env.(v, 0.05)
      }
      Array.new(75) { |i|
        cut.constant = 3000 if i == 20
        g.sample(128).to_a
      }
    }
    MB::Sound::Plan.enabled = true
    expect(play.(true) == play.(false)).to eq(true)
  end

  # An LFO the voices share moved once for them and once more for a level
  # made from it that something else plays: double speed from the start.
  it 'moves an input the voices share once a block when a level made from it is heard outside too' do
    play = ->(planned, size) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      s = 3.hz.lfo.sine * 0.3 + 0.5
      level = s * 0.5 + 0.2
      synth = notes(:C3, :E3, :G3).loop.synth(voices: 3) { |v| v.hz.saw * 0.4 * env.(v, 0.1) * level * s }
      g = 200.hz.sine * level * 0.3 + synth
      MB::Sound::Plan.install(g)
      Array.new(24000 / size) { g.sample(size).to_a }
    }
    [128, 367, 800].each { |size| expect(play.(true, size) == play.(false, size)).to eq(true), "blocks of #{size}" }
  end

  # The same however the level is made, and however it is split.
  {
    'a block' => ->(l) { [l.proc { |b| b }] * 2 },
    'a delay' => ->(l) { [l.delay(0.004)] * 2 },
    '#tee' => ->(l) { l.tee(2) },
    'the sides of a pan' => ->(l) { l.pan(0.3).outputs },
  }.each do |name, split|
    it "moves a shared input once a block when a level made from it is heard outside through #{name}" do
      play = ->(planned) {
        MB::Sound::Plan.enabled = planned
        MB::Sound.rewind
        s = 3.hz.lfo.sine * 0.3 + 0.5
        inside, outside = split.(s * 0.5 + 0.2)
        synth = notes(:C3, :E3, :G3).loop.synth(voices: 3) { |v| v.hz.saw * 0.4 * env.(v, 0.1) * inside * s }
        g = 200.hz.sine * outside * 0.3 + synth
        MB::Sound::Plan.install(g)
        Array.new(30) { g.sample(367).to_a }
      }
      expect(play.(true) == play.(false)).to eq(true)
    end
  end

  # A shared level of the voices' own shape is computed before the voices
  # that read it, also after its lane left it out of the plans and took it
  # back: the other lanes, laid out meanwhile, kept a list without it.
  it 'keeps a shared level before the voices that read it, whoever was laid out when' do
    play = ->(planned) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      lfo = 3.hz.lfo.sine * 0.3 + 0.5
      level = (lfo * 0.5).lp4(900)
      outs = notes(:C3, :E3, :G3).loop.synth(voices: 3) { |v|
        # (read twice, so the filter is a region by itself, as the level is)
        x = (level * 0.5).lp4(700)
        e = env.(v, 0.1)
        [v.hz.saw * x * e * lfo, v.hz.sine * x * e]
      }.outputs
      s = outs[0].graph.grep(MB::Sound::Synth).first
      plans = planned ? s.plans.compact : []
      owner = plans.find { |i| i.regions.any? { |r| r.root.equal?(level) } }
      if planned
        shape = ->(root) { plans.flat_map(&:regions).find { |r| r.root.equal?(root) }.program.signature }
        same = plans.flat_map(&:regions).count { |r| r.program.signature == shape.(level) }
        expect(same).to be > 1 # (the voices' filters have the level's shape)
      end
      Array.new(40) { |b|
        if planned && b == 5
          owner.exclude(level, 'the spec')
        elsif planned && b == 8
          plans.each { |i| i.note_change(nil) unless i.equal?(owner) }
        elsif planned && b == 11
          owner.instance_variable_get(:@excluded).delete(level)
          owner.send(:unmark_excluded, level)
          owner.note_change(level)
        end
        outs.map { |o| o.sample(367).to_a }.tap {
          next unless planned && b >= 12

          group = s.lane_groups.groups.find { |g| g.members.any? { |r| r.root.equal?(level) } }
          expect(group).to be_nil, "block #{b}: the level is grouped with its readers"
        }
      }
    }
    expect(play.(true) == play.(false)).to eq(true)
  end

  # A level read before its synth's block had given that block already, and
  # counted as never read, so the group computed its next one with it: right
  # at one block size, wrong at changing ones.
  it 'leaves a level that another output read first out of the block' do
    play = ->(planned, sizes, exact) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      p0 = 3.hz.lfo.sine * 0.3 + 0.5
      left, right = (5.hz.lfo.ramp * 0.2 + 0.4).pan(0.3).outputs
      a = p0 * 0.5 + 0.1
      b = left * 0.5 + 0.2
      synth = notes(:C3, :E3, :G3, length: :n16).loop.synth(voices: 2, exact_lanes: exact) { |v| v.hz.saw * env.(v, 0.1) * a * b }
      outs = [right * 0.1, p0 * 0.1, b * 0.1, synth]
      sizes = sizes.cycle
      Array.new(40) { n = sizes.next; outs.map { |o| o.sample(n)&.to_a } }
    }
    [[[800], false], [[333, 900], false], [[256, 64], false], [[367], true], [[128], true]].each do |sizes, exact|
      expect(play.(true, sizes, exact) == play.(false, sizes, exact)).to eq(true), "blocks of #{sizes}, exact lanes #{exact}"
    end
  end

  # The shared inputs were sampled before the synth regrouped: one wrong
  # block at the start, when a reader joined, and at each rebuild.
  it 'regroups before it samples the shared inputs' do
    play = ->(planned, rebuilds) {
      MB::Sound::Plan.enabled = planned
      MB::Sound::Plan.rebuilds = rebuilds
      MB::Sound.rewind
      MB::Sound.seed(1)
      lfo = 3.hz.lfo.sine * 0.3 + 0.5
      a = lfo * 0.5 + 0.2
      b = lfo * 0.5 + 0.1
      synth = notes(:C3, :E3, :G3).loop.synth(voices: 3) { |v| v.hz.saw * a * env.(v, 0.1) * b * 0.4.constant }
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: 800), buffer_size: 800, realtime: false, raise_errors: true)
      session.add(synth)
      session.add(200.hz.sine * b * 0.3)
      kept = []
      Array.new(60) { |i|
        kept << b.get_sampler if i == 20
        MB::Sound::Plan.changed(synth.graph.grep(MB::Sound::GraphNode::Mixer).first) if i == 40
        session.process_buffer.map(&:to_a)
      }.tap { session.close }
    }
    ref = play.(false, :inline)
    %i[inline next_span].each { |r| 
      got = play.(true, r)
      expect(got.each_index.reject { |i| got[i] == ref[i] }).to eq([]), "rebuilds #{r}"
    }
  end

  # Regrouping runs in a block that plays.  Looking for outside readers once
  # asked every lane about every branch for every lane: 52 ms at 32 voices.
  it 'finds the inputs read outside with work that grows as the voices do' do
    calls = [4, 16].map { |voices|
      MB::Sound.rewind
      s = notes(:C3, :E3, :G3).loop.synth(voices: voices) { |v|
        k = (1..6).map { |n| v.cc(n, range: 0.2..1.0) }
        (v.hz.saw * k[0] + v.hz.square * k[1]).lp4(k[2] * 2000) * env.(v, 0.1) * k[3] * k[4] * k[5]
      }
      2.times { s.sample(256) }
      shared = s.shared_inputs
      expect(shared.sources.length).to be > 5
      candidates = shared.sources.to_h { |n| [n, []] }.compare_by_identity
      n = 0
      trace = TracePoint.new(:call, :c_call) { n += 1 }
      trace.enable(target_thread: Thread.current) { shared.send(:drop_read_outside, candidates, s.plans.compact) }
      expect(candidates.length).to eq(shared.sources.length) # (nothing outside reads them)
      n
    }
    expect(calls[1]).to be < calls[0] * 5, "#{calls[0]} calls at 4 voices, #{calls[1]} at 16"
  end

  it 'ends its block when a shared input raises, and plays on' do
    s = notes(:C3, :E3).loop.synth(voices: 2) { |v| v.hz.saw.lp4(900) * env.(v, 0.1) }
    s.sample(128)
    allow(s.shared_inputs).to receive(:begin_block).and_raise('the spec')
    expect { s.sample(128) }.to raise_error('the spec')
    expect(s.lane_groups.groups.map { |g| g.block.open? }).to all(eq(false))
    allow(s.shared_inputs).to receive(:begin_block).and_call_original
    expect(s.sample(128).length).to eq(128)
  end

  # A rebuild between two voices can take a root whose block is computed and
  # waiting into a bigger region, which computed that block again: the voice
  # played a block ahead from then on.
  it 'gives a waiting block before a new region computes past it' do
    play = ->(planned) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      hook = nil
      tops = []
      s = notes([:C3, :E3], length: :n1).loop.synth(voices: 2, skip_idle: false) { |v, i|
        top = v.hz.saw.lp4(900).softclip(0.2, 0.6)
        tops << top
        # (the second voice's end has a shape of its own, so only its filter
        # runs with the first one's)
        out = top * env.(v, 0.1)
        out = out.softclip(0.3, 0.9) if i == 1
        v.hz.sine.proc { |b| hook&.call(v); b } * 0.1 + out
      }
      plans = planned ? s.plans : []
      # (apart from its filter at first, in every voice)
      plans.each_with_index { |inst, i| inst.exclude(tops[i], 'the spec') }
      lane = -1
      waited = false
      Array.new(12) { |b|
        lane = -1
        hook = ->(_) {
          lane += 1
          next unless planned && b == 5 && lane == 1

          waited = MB::Sound::Plan.kept(plans[1].regions.find { |r| r.members.any? { |m| m.is_a?(MB::Sound::GraphNode::FourPole) } }.root).left?
          plans[1].instance_variable_get(:@excluded).delete(tops[1])
          plans[1].send(:unmark_excluded, tops[1])
          plans[1].note_change(tops[1])
        }
        s.sample(128).to_a
      }.tap { expect(waited).to eq(true) if planned }
    }
    expect(play.(true) == play.(false)).to eq(true)
  end

  describe MB::Sound::Plan::Kept do
    let(:kept) { described_class.new }
    let(:left) { Numo::SFloat[1, 2, 3, 4] }
    let(:right) { Numo::SFloat[5, 6, 7, 8] }

    it 'gives every output once, in order, in pieces of any size' do
      kept.put([left, right], 4)
      expect(kept.covers?(3)).to eq(true)
      expect(kept.take(3).map(&:to_a)).to eq([[1, 2, 3], [5, 6, 7]])
      expect(kept.covers?(2)).to eq(false)
      expect(kept.length).to eq(1)
      expect(kept.take(1).map(&:to_a)).to eq([[4], [8]])
      expect(kept.left?).to eq(false)
    end

    it 'is finished by what the node computes when a read wants more' do
      node = Object.new
      MB::Sound::Plan.kept(node).put([left, right], 4)
      asked = []
      more = ->(n) { asked << n; [Numo::SFloat.new(n).fill(9), Numo::SFloat.new(n).fill(10)] }
      expect(MB::Sound::Plan.take_kept(node, 3, &more).map(&:to_a)).to eq([[1, 2, 3], [5, 6, 7]])
      expect(MB::Sound::Plan.take_kept(node, 3, &more).map(&:to_a)).to eq([[4, 9, 9], [8, 10, 10]])
      expect(asked).to eq([2])
    end

    it 'gives a block that ended short as it is, and an end once' do
      kept.put([left], 6)
      expect(kept.covers?(6)).to eq(true)
      expect(kept.take(6)).to eq([left])
      kept.put(nil, 6)
      expect([kept.left?, kept.covers?(6), kept.take(6), kept.left?]).to eq([true, true, nil, false])
    end
  end
end
