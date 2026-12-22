require 'weakref'

# The region finder, hooks, rebuilds, fallbacks, introspection, and check
# mode of the plan layer.
RSpec.describe(MB::Sound::Plan::Installation) do
  around do |ex|
    old = MB::Sound::Plan.precision
    ex.run
  ensure
    MB::Sound::Plan.precision = old
  end

  let(:src) { PlanSpecHelpers::Source }

  # Knobs fixes 3 (the round's adversarial review): a Tee gaining a branch
  # rebuilds nothing where no region computes its source
  # (Installation#branch_added), but a region reading that source itself
  # (the Tee skipped: Region#direct_source) must go back to its branch, or
  # the source runs twice a block
  describe 'a boundary source gaining a reader' do
    def build
      s = src.new(seed: 3)
      [s, ((s * 0.5 + 0.25) * 0.7 - 0.1).softclip(0.5, 1.0) * 0.9]
    end

    it 'keeps planned and unplanned alike, sample for sample, without a rebuild' do
      s1, r1 = build
      s2, r2 = build
      inst = MB::Sound::Plan.install(r1)
      expect(inst.regions.flat_map { |r| r.instance_variable_get(:@direct) }.compact).to eq([s1])
      3.times { expect(r1.sample(256)).to eq(r2.sample(256)) }
      b1 = s1.get_sampler
      b2 = s2.get_sampler
      expect(inst.stale_here?).to eq(false)
      4.times do
        expect(r1.sample(256)).to eq(r2.sample(256))
        expect(b1.sample(256)).to eq(b2.sample(256))
      end
      # (from the block after the branch came; see Region#refresh_direct)
      expect(inst.regions.flat_map { |r| r.instance_variable_get(:@direct) }.compact).to eq([])
      expect(s1.position).to eq(s2.position)
    end

    # (the round's second review, finding 12: the swap ran on the thread
    # adding the branch, so a block between its read and its unfused
    # replay replayed one read to only the first branch, and the others
    # sampled the source again through the Tee)
    it 'swaps its direct reads at the top of a block, never between a block\'s read and its replay' do
      build = lambda {
        s = src.new(seed: 3)
        [s, ((s * 0.5) + (s * 0.25 - 0.1)).softclip(0.5, 1.0) * 0.9]
      }
      s1, r1 = build.()
      s2, r2 = build.()
      inst = MB::Sound::Plan.install(r1, check: true)
      expect(inst.regions.flat_map { |r| r.instance_variable_get(:@direct) }.compact).to eq([s1])
      2.times { expect(r1.sample(256)).to eq(r2.sample(256)) }
      # (a reader added while the region's block runs, between its read and
      # check mode's unfused replay of it, as another thread could)
      b1 = nil
      allow_any_instance_of(MB::Sound::Plan::Region).to receive(:gather).and_wrap_original { |m, *a| r = m.call(*a); b1 ||= s1.get_sampler; r }
      expect(r1.sample(256)).to eq(r2.sample(256))
      b2 = s2.get_sampler
      3.times do
        expect(r1.sample(256)).to eq(r2.sample(256))
        expect(b1.sample(256)).to eq(b2.sample(256))
      end
      expect(s1.position).to eq(s2.position)
    end

    it 'keeps a Session player\'s source in step when a second player reads it' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                                 channels: 1, master_gain: 1, realtime: false, buffer_size: 512, raise_errors: true)
      a = src.new(seed: 3)
      s.add(((a * 0.5 + 0.25) * 0.7 - 0.1).softclip(0.5, 1.0) * 0.9, name: :a, on: :now)
      10.times { s.process_buffer(512) }
      before = a.position
      s.add(a * 0.1, name: :b, on: :now)
      10.times { s.process_buffer(512) }
      expect(a.position - before).to eq(10 * 512)
    ensure
      s&.close
    end
  end

  # Knobs fixes 3 (the round's second adversarial review, finding 11): a
  # Tee whose source is a branch (`y.get_sampler` for a branch y) told
  # only y and its own Tee that it gained a reader; no installation holds a
  # branch, so a fused source behind y kept its region (read from outside
  # it, replanned, samples off)
  describe 'a branch gaining a reader of its own' do
    it 'rebuilds the region computing the source behind it, sample for sample with the unplanned twin' do
      build = lambda {
        s = src.new(seed: 3)
        x = (s * 0.5 + 0.25) * 0.7
        y = x.get_sampler
        [s, y, ((y * 0.7) + (y * 0.3 - 0.1)).softclip(0.5, 1.0) * 0.9]
      }
      s1, y1, r1 = build.()
      s2, y2, r2 = build.()
      inst = MB::Sound::Plan.install(r1)
      3.times { expect(r1.sample(256)).to eq(r2.sample(256)) }
      z1 = y1.get_sampler
      z2 = y2.get_sampler
      expect(inst.stale_here?).to eq(true)
      expect {
        4.times do
          expect(r1.sample(256)).to eq(r2.sample(256))
          expect(z1.sample(256)).to eq(z2.sample(256))
        end
      }.not_to output.to_stderr
      expect(s1.position).to eq(s2.position)
    end
  end

  describe 'region finding' do
    it 'fuses a chain into one region whose root is the output' do
      g = (src.new(seed: 1) * 2 + src.new(seed: 2) * 3) * 0.5
      inst = MB::Sound::Plan.install(g)
      expect(inst.regions.length).to eq(1)
      expect(inst.regions[0].root).to equal(g)
      expect(inst.regions[0].members.length).to eq(4)
    end

    it 'fuses fan-out inside a region (a node read twice through its Tee)' do
      a = 220.hz.sine
      g = a * src.new(seed: 1) + a * 0.5
      inst = MB::Sound::Plan.install(g)
      expect(inst.regions.length).to eq(1)
      expect(inst.regions[0].members).to include(a)
      expect(inst.regions[0].program.tones.length).to eq(1) # compiled by Plan.install
      expect(a.instance_variable_get(:@started)).to be_falsey # until it plays
      g.sample(64)
      expect(a.instance_variable_get(:@started)).to eq(true)
    end

    it 'makes a node read from outside the region the root of its own region' do
      MB::Sound::Plan.precision = :exact # bit-exact sines
      shared = 110.hz.sine * src.new(seed: 1) * 2
      g1 = shared * 330.hz.sine
      other = shared.proc { |v| v } # an unfused reader outside g1
      inst = MB::Sound::Plan.install(g1)
      expect(inst.regions.map(&:root)).to include(shared)
      expect(inst.regions.find { |r| r.root.equal?(g1) }.members).not_to include(shared)

      ref_shared = 110.hz.sine * src.new(seed: 1) * 2
      ref = [ref_shared * 330.hz.sine, ref_shared.proc { |v| v }]
      [64, 1, 300].each do |n|
        expect(g1.sample(n).to_a).to eq(ref[0].sample(n).to_a)
        expect(other.sample(n).to_a).to eq(ref[1].sample(n).to_a)
      end
    end

    it 'keeps a node with an unread Tee branch out of other regions' do
      a = 330.hz.sine * 1
      a.get_sampler # a branch nobody reads
      g = a * 2 * src.new(seed: 1)
      inst = MB::Sound::Plan.install(g)
      expect(inst.regions.find { |r| r.root.equal?(g) }.members).not_to include(a)
    end

    it 'reads reset triggers as boundary inputs' do
      trig = src.new(kind: :impulses, at: [5]) * 1
      g = 220.hz.sine.reset(trig) * 2
      inst = MB::Sound::Plan.install(g)
      region = inst.regions.find { |r| r.root.equal?(g) }
      expect(region.members).not_to include(trig)
      g.sample(32)
      expect(region.program.inputs.map(&:optional)).to include(true)
    end

    it 'drops regions smaller than Plan.min_nodes' do
      expect(MB::Sound::Plan.install(src.new(seed: 1) * src.new(seed: 2))).to be_nil
    end

    it 'leaves nodes planned by another installation alone' do
      g = 220.hz.sine * 2 * src.new(seed: 1)
      a = MB::Sound::Plan.install(g)
      b = MB::Sound::Plan.install(g.proc { |v| v })
      expect(a.regions.length).to eq(1)
      expect(b).to be_nil
    end

    it 'explains regions and unfused nodes' do
      g = (220.hz.sine * src.new(seed: 1)).proc { |v| v } * 2
      text = MB::Sound::Plan.explain(g)
      expect(text).to include('Unfused nodes', 'a Ruby block', 'PlanSpecHelpers::Source')
    end
  end

  describe 'introspection' do
    it 'fuses a spied node with a tap (Op::Tap), and the spy sees every buffer' do
      seen = {}
      pre = {}
      inners = {}
      r = plan_compare(sizes: [64, 1, 300]) { |c|
        inner = 220.hz.saw * src.new(seed: 1) # (exact; fast sines differ within -124 dB)
        inners[c.engine] = inner
        seen[c.engine] = []
        pre[c.engine] = []
        inner.spy { |v| seen[c.engine] << v.dup }
        inner.spy(phase: :pre) { |n| pre[c.engine] << n }
        inner * 2 + 440.hz.sine
      }
      expect(plan_op_names(r)).to include(:Tap)
      [:c, :ruby].each do |e|
        expect(r.installations[e].regions.flat_map(&:members)).to include(inners[e])
        expect(pre[e]).to eq([64, 1, 300])
        expect(seen[e].map(&:length)).to eq([64, 1, 300])
        expect(seen[e].map(&:to_binary)).to eq(seen[:unfused].map(&:to_binary))
      end
    end

    it 'calls a tapped node\'s spies once per block in check mode (from the unfused reference)' do
      seen = []
      inner = 220.hz.saw * src.new(seed: 1)
      inner.spy { |v| seen << v.length }
      g = inner * 2 + 440.hz.saw
      inst = MB::Sound::Plan.install(g, check: :raise)
      [10, 20, 30].each { |n| g.sample(n) }
      expect(seen).to eq([10, 20, 30])
      expect(inst.regions.flat_map(&:members)).to include(inner)
    end

    it 'taps a spied node of every lane of a lane group, and a complex one' do
      seen = Hash.new { |h, k| h[k] = [] }
      build = ->(key) {
        MB::Sound::GraphNode::Channels.new([0, 1].map { |i|
          x = 220.hz.complex_sine * (1 + i)
          x.spy { |v| seen[[key, i]] << v.dup }
          x.real * 2
        })
      }
      g = build.(:planned)
      u = build.(:unplanned)
      inst = MB::Sound::Plan.install(g.outputs)
      expect(inst.lane_groups.groups.length).to eq(1)
      3.times do
        bufs = g.outputs.map { |o| o.sample(100) }
        ref = u.outputs.map { |o| o.sample(100) }
        bufs.each_with_index { |b, i| expect(b.to_binary).to eq(ref[i].to_binary) }
      end
      [0, 1].each do |i|
        expect(seen[[:planned, i]].length).to eq(3)
        expect(seen[[:planned, i]].map(&:to_binary)).to eq(seen[[:unplanned, i]].map(&:to_binary))
      end
      expect(inst.lane_groups.groups[0].lane_runs).to eq(6)
    end

    it 'unfuses a node marked with Plan.observe (after a rebuild)' do
      inner = 220.hz.sine * src.new(seed: 1)
      g = inner * 2 + 440.hz.sine
      inst = MB::Sound::Plan.install(g)
      g.sample(10)
      expect(inst.regions.find { |r| r.root.equal?(g) }.members).to include(inner)
      MB::Sound::Plan.observe(inner)
      expect(inst).to be_stale
      g.sample(10)
      expect(inst.regions.find { |r| r.root.equal?(g) }.members).not_to include(inner)
    end

    it 'replans when a new reader takes a branch of a fused node' do
      inner = 220.hz.sine * src.new(seed: 1)
      g = inner * 2 + 440.hz.sine
      inst = MB::Sound::Plan.install(g)
      g.sample(10)
      other = inner * 5
      expect(inst).to be_stale
      g.sample(10)
      expect(inst.regions.map(&:root)).to include(inner)
      expect(other.sample(10)).not_to be_nil
    end
  end

  describe 'check mode' do
    it 'passes for a correct plan' do
      plan_compare(check: :raise) {
        trig = src.new(kind: :impulses, at: [3, 100, 1000])
        (220.hz.saw.reset(trig) * src.new(seed: 1) + 1.constant * 330.hz.complex_sine.pm(src.new(seed: 2) * 1).real) * 0.5
      }
    end

    it 'compares against the unfused nodes even when the plan is rebuilt during the block' do
      # A boundary input that adds a reader to a fused node while it is
      # read (a structural change in the middle of a block)
      # (read first), so a region read later in the same block (+shared+,
      # rooted separately) rebuilds the installation in the middle of the
      # outer region's block
      shared = 110.hz.sine * 2
      other = shared.proc { |v| v } # an unplanned reader makes +shared+ a root
      grower = Class.new(src) {
        define_method(:sample) { |n| shared.get_sampler if position == 64; super(n) }
      }
      g = (grower.new(seed: 1) * 3 + shared * 0.5 + 330.hz.sine) * 2
      inst = MB::Sound::Plan.install(g, check: :raise)
      expect { [64, 64, 64, 64].each { |n| g.sample(n); other.sample(n) } }.not_to raise_error
      expect(inst.regions.map(&:root)).to include(shared)
    end

    it 'raises when a planned block differs from the unfused graph' do
      g = 220.hz.sine * src.new(seed: 1) * 2
      inst = MB::Sound::Plan.install(g, check: :raise)
      g.sample(16)
      bad = Class.new(MB::Sound::Plan::Op::Mul) { def run_ruby(env, count) = super.tap { env[dst].inplace + 1e-3 } }
      prog = inst.regions[0].program
      mul = prog.ops.grep(MB::Sound::Plan::Op::Mul).last
      # A program with one op off by 1e-3, run by the Ruby mirror
      ops = prog.ops.map { |op| op.equal?(mul) ? bad.new(op.dst, op.node, op.a, op.b) : op }
      tampered = MB::Sound::Plan::Program.new(ops: ops, inputs: prog.inputs, params: prog.params, output: prog.output)
      inst.regions[0].instance_variable_set(:@program, tampered)
      MB::Sound::Kernels.set(plan: :ruby)
      expect { g.sample(16) }.to raise_error(MB::Sound::Plan::CheckFailed, /samples differ/)
    end

    it 'warns and stops planning the region with :warn' do
      g = 220.hz.sine * src.new(seed: 1) * 2
      MB::Sound::Kernels.set(plan: :ruby)
      inst = MB::Sound::Plan.install(g, check: :warn)
      g.sample(16)
      prog = inst.regions[0].program
      mul = prog.ops.grep(MB::Sound::Plan::Op::Mul).last
      bad = Class.new(MB::Sound::Plan::Op::Mul) { def run_ruby(env, count) = super.tap { env[dst].inplace + 1e-3 } }
      ops = prog.ops.map { |op| op.equal?(mul) ? bad.new(op.dst, op.node, op.a, op.b) : op }
      inst.regions[0].instance_variable_set(:@program, MB::Sound::Plan::Program.new(ops: ops, inputs: prog.inputs, params: prog.params, output: prog.output))
      expect { g.sample(16) }.to output(/Plan check failed/).to_stderr
      expect(inst.regions[0].disabled).to match(/samples differ/)
      expect(g.sample(16)).not_to be_nil
    end
  end

  describe 'fallbacks' do
    it 'replays a block unfused when a boundary input changes type, then recompiles' do
      kinds = [false, false, true, true, false]
      r = plan_compare(sizes: [64, 64, 64, 64, 64], fallbacks: true) { |c|
        s = Class.new(src) {
          define_method(:sample) { |n| v = super(n); kinds[(position / 64) - 1] ? Numo::SComplex.cast(v) * 1i : v }
        }.new(seed: 1)
        s * 3 * 220.hz.sine
      }
      expect(r.regions.first.unfused_blocks).to eq(2) # the two type changes
    end

    it 'can be turned off (Plan.enabled = false)' do
      MB::Sound::Plan.enabled = false
      expect(MB::Sound::Plan.install(220.hz.sine * 2 * src.new(seed: 1))).to be_nil
    ensure
      MB::Sound::Plan.enabled = true
    end
  end

  describe 'Synth and Session' do
    def render_synth(plan)
      MB::Sound::Plan.enabled = plan
      MB::Sound.with_seed(7) {
        s = MB::Sound::Synth.new(MB::Sound.seq(MB::Sound::C3, MB::Sound::E3.n8, MB::Sound::G3, MB::Sound::C4.n2).n4.loop, voices: 3) { |v|
          env = v.amp_env(0.01, 0.1, 0.5, 0.1)
          mod = v.hz.transpose(12).sine.at(1)
          env * v.hz.complex_sine.pm(mod * v.fm_env(0, 0.2, 0.2, 0.1) * 2).real * 0.3 + env * v.hz.saw * 0.1
        }
        [s, Array.new(40) { |i| s.sample([128, 1, 333, 512][i % 4]).dup }]
      }
    ensure
      MB::Sound::Plan.enabled = true
    end

    it 'gives a Synth the same samples with and without plans' do
      MB::Sound::Plan.precision = :exact
      s, planned = render_synth(true)
      expect(s.plans.compact.length).to eq(s.lanes.length)
      expect(s.plans.compact.flat_map(&:regions).sum(&:planned_blocks)).to be > 0
      _, unplanned = render_synth(false)
      expect(planned.map(&:to_binary)).to eq(unplanned.map(&:to_binary))
    end

    it 'gives a Synth samples within -100 dB with fast sines (the default precision)' do
      MB::Sound::Plan.precision = :fast
      _, planned = render_synth(true)
      _, unplanned = render_synth(false)
      worst = planned.zip(unplanned).map { |a, b| (a - b).abs.max }.max
      expect(worst).to be <= 1e-5
    end

    it 'gives a rendered song the same samples with and without plans' do
      MB::Sound::Plan.precision = :exact
      render = lambda do |plan|
        MB::Sound::Plan.enabled = plan
        MB::Sound.with_seed(3) {
          g = (110.hz.complex_sine.pm(220.hz.sine.at(2) * 0.5.hz.lfo.at(0..1)).real * 0.3 + 10 ** (0.2.hz.triangle.lfo.at(-30..-6) / 20) * 165.hz.saw).softclip
          path = tmp_path("plan_#{plan}.flac")
          MB::Sound.render(path, g, seconds: 0.5, buffer_size: 333)
          MB::Sound.read(path)
        }
      ensure
        MB::Sound::Plan.enabled = true
      end
      a = render.call(true)
      b = render.call(false)
      expect(a.map(&:to_a)).to eq(b.map(&:to_a))
    end

    it 'lets dropped Synths and their plans be garbage collected' do
      # Plan.watch once held its Installations strongly, and they hold
      # their graphs, so every planned Synth (with ~80 MB of Tee buffers
      # for a 6-lane synth) stayed alive forever (the plan specs reached
      # 3 GB under Valgrind).
      #
      # Counts only this example's Synths (WeakRefs): a process-wide count
      # also counted Synths other examples left reachable (see ExitClose;
      # exit_close_spec.rb checks closed Sessions).
      make = lambda do
        s = MB::Sound::Synth.new(MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop, voices: 2) { |v| v.hz.sine.at(0.2) * v.amp_env }
        s.sample(128)
        expect(s.plans.compact.empty?).to eq(false) # (a be_empty matcher kept the last plans alive)
        WeakRef.new(s)
      end
      refs = 10.times.map { make.call }
      GC.start(full_mark: true, immediate_sweep: true)
      GC.start
      # A few may stay on the machine stack (conservative scanning)
      expect(refs.count(&:weakref_alive?)).to be <= 3

      # Plans still follow changes on a graph that is alive
      g = (src.new(seed: 1) * 2 + src.new(seed: 2) * 3) * 0.5
      inst = MB::Sound::Plan.install(g)
      GC.start
      MB::Sound::Plan.changed(g)
      expect(inst.stale?).to eq(true)
    end
  end
end
