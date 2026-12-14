# Check mode over the graph sweep (kernels-1): every GraphNode type in the
# sweep's small graphs, planned and unplanned, with every kernel in
# MB::Sound::Kernels' :check mode, so each C kernel the graphs reach runs
# beside its Ruby mirror on the same inputs and state and the two are
# compared (exactly, or within the entry's tolerance).  A mismatch raises
# Kernels::Mismatch naming the kernel and the first difference.
#
# The kernels the sweep doesn't reach are compared by their own specs;
# kernels_guard_spec.rb lists where (KernelsGuard::COMPARED_ELSEWHERE).
require_relative '../../../support/graph_sweep'
require_relative '../../../support/kernels_guard'
require 'mb/sound/ui'

# Scenes beyond the graph sweep that reach the other kernels (plots,
# sessions with buses, meters, dice, wavetable modes, ...), run in check
# mode too.  Each returns nothing in particular; a mismatch raises.
module KernelCheckExtras
  module_function

  def session
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1,
                           buffer_size: 128, realtime: false, raise_errors: true)
  end

  SCENES = {
    'a session with a bus, a send, a reader, and tails' => lambda do
      s = session
      s.bus(:half) { |sig| sig * 0.5 }
      s.add(220.hz.saw.at(0.3).until(300.samples), name: :x, send: { half: 0.5 })
      s.add(0.5.constant.duck(:half), name: :pad)
      12.times { s.process_buffer(128) }
    ensure
      s&.close
    end,
    'plots of every mark kind, decimated' => -> {
      wave = Numo::DFloat.new(5000).seq.map { |i| Math.sin(i * 0.01) }
      chart = MB::Sound::Plot.chart { line wave, label: 'a'; area wave.abs, label: 'b'; points [1, 3, 2], label: 'c' }
      MB::Sound::Plot::Text.render(chart, width: 60, height: 12, color: :none)
      MB::Sound::Plot::Text.render(MB::Sound::Plot.waveform(wave), width: 40, height: 8, color: :none)
    },
    'the master and bus meters' => -> {
      m = MB::Sound::UI::MasterMeter.new(2, 48000)
      buf = Numo::SFloat.new(800).rand(-1, 1)
      3.times { m.process([buf, buf]) }
      MB::Sound::Kernels.peak_sumsq(buf, 1.0)
      MB::Sound::Kernels.sum_squares(Numo::DFloat.cast(buf))
    },
    'dice' => -> {
      d = MB::Sound::Generative::Dice.new(3)
      [d.rand(:a, 2), d.rands(4), d.int(1..6, :b), d.pick({ a: 1, b: 2 }, :c), d[:x].state, MB::Sound::Generative::Dice.key(:x)]
    },
    'shape values, unison detune modes, and biquad steps' => -> {
      MB::Sound::Tone.value_at(:triangle, 0.3)
      [110.hz.unison(3, detune: 2.hz.lfo.at(0..0.3), detune_mode: :interp) { |p| p.saw },
       110.hz.unison(3, detune: 0.2.constant, detune_mode: :exact) { |p| p.saw }].each { |u| 3.times { u.sample(128) } }
      MB::Sound::Kernels.biquad(0.2, 0.1, 0.05, -0.3, 0.1, 0.5, 0.1, 0.0, 0.2, 0.1)
      MB::Sound::Kernels.biquad_complex(0.2, 0.1, 0.05, -0.3, 0.1, Complex(0.5, 0.1), 0.1, 0.0, 0.2, 0.1)
    },
    'wavetable sync, sample playback, and key-synced resets' => -> {
      samples = Numo::SFloat.new(4800).seq.map { |i| Math.sin(2 * Math::PI * 1000 * i / 48000) }
      trig = MB::Sound.seq(MB::Sound::C4.n64, MB::Sound::E4.n64).loop.notes.trigger
      graphs = [
        220.hz.wavetable(:basic_norm, scan: 0.5).sync(110.hz.saw.fm(5.hz.lfo.at(20))),
        220.3.hz.wavetable(MB::Sound::Wavetable.from_samples(samples, mode: :sample, root: 200, loop: 1000...4000)),
        220.hz.wavetable(:basic_norm).reset(trig),
        220.hz.saw.reset(MB::Sound.seq(MB::Sound::C4.n64, MB::Sound::E4.n64).loop.notes.trigger), # (phase jump steps)
      ]
      graphs.each { |g| 16.times { g.sample(128) } } # (past the second note: resets after playing queue jump steps)
    },
    'smoothstep fills' => -> {
      MB::Sound::Kernels.smoothstep_buf(Numo::SFloat.zeros(16))
      MB::Sound::Kernels.smootherstep_buf(Numo::SFloat.zeros(16).inplace!)
    },
    # (fixes-23: buffers from Numo::SFloat.new have no memory until written;
    # the C kernels' write pointer gives them some, and the mirrors of the
    # kernels that only write their output must too: a range store into one
    # raised in the mirror, so every display tone of the wave view failed in
    # check mode.  Partial writes compare too: the untouched values are the
    # check's zeros on both sides.  Each call must write, not decline.)
    'write-only kernels into fresh buffers' => -> {
      k = MB::Sound::Kernels
      f = -> { Numo::SFloat.new(8) }
      src = Numo::SFloat.new(8).seq(1)
      results = [
        k.fill_range(f.(), 2, 6, 1.0), k.copy(f.(), src), k.copy_range(f.(), 1, src, 0, 4),
        k.cast_copy(f.(), Numo::DFloat.new(8).seq), k.complex_part(f.(), Numo::SComplex.new(8).seq, true),
        k.mix(f.(), 0.5, [[src, 1.0]]), k.product(f.(), 0.5, [[src, nil]]), k.circular_read(src, 5, 6, f.()),
        k.ease_plain(f.(), src, 0.0, 0.1, 0, true, 1.0, 0.0), k.knob_ramp(f.(), 2, 4, 0, 16, 0, 1.0, 1.0, 0.0, 0.0, 1.0),
        k.knob_ramp_fader(f.(), 2, 4, 0, 16, 1, 0.5, 0.25, 0.0, 2.0, 2.0),
        k.wet_dry(f.(), src, 0.5, src, 0.5), k.pan(0, Numo::SFloat.new(8).fill(0.2), src, [f.(), f.()], [f.(), f.()]),
        k.matrix_mix(Numo::DFloat[[1.0, 0.5]], [src, src], [f.()]),
      ]
      raise "a kernel declined: #{results.map(&:nil?).inspect}" if results.any?(&:nil?)
    },
    'the wave view\'s display tones (inputs from fresh buffers)' => -> {
      d = MB::Sound::UI::WaveView::ToneDisplay.new(MB::Sound::Tone.new(wave_type: :square, frequency: 110).pwm(0.5.constant))
      w = MB::Sound::UI::WaveView::ToneDisplay.new(MB::Sound::Tone.new(wave_type: :sine, frequency: 110).wavetable(:basic_norm, scan: 0.5.constant))
      l = MB::Sound::UI::WaveView::ToneDisplay.new(2.hz.lfo.triangle)
      [d, w, l].each { |v| raise v.why if v.why }
      [d.cycle(110.0, 0.2, Float::NAN), w.cycle(220.0, Float::NAN, 0.7), l.cycle(2.0, Float::NAN, Float::NAN)]
    },
  }.freeze

  # What each plan op kind's mirror called in the planned passes (see
  # Plan::Program.record_mirror_kernels), merged over the factories, for
  # the mirror-kernels guard.
  MIRRORS = {}

  # The factories whose planned passes MIRRORS holds.
  MIRRORED = Set.new

  # Runs the block, merging what the plan ops' mirrors called into MIRRORS.
  def recording_mirrors(&block)
    seen = MB::Sound::Plan::Program.record_mirror_kernels(&block)
    seen.each do |klass, rec|
      m = (MIRRORS[klass] ||= { called: [], undeclared: [] })
      m[:called] |= rec[:called]
      m[:undeclared] |= rec[:undeclared]
    end
  end

  # The kernel names each factory and scene reached in check mode in this
  # process, by [:factory or :scene, name] (see .reaching), for the
  # coverage example, which reuses them instead of running the sweep a
  # second time (it was 10 of the file's 25 s; fix-batch-1101).
  REACHED = {}

  # Runs the block (check mode work for +key+), noting the kernels it
  # checked, declined, or nested (whose counts went up) in REACHED.
  def reaching(key)
    k = MB::Sound::Kernels
    before = [k.checked, k.declined, k.nested].map(&:dup)
    r = yield
    REACHED[key] = [k.checked, k.declined, k.nested].zip(before).flat_map { |now, was| now.select { |name, n| n > was[name] }.keys }.uniq
    r
  end
end

RSpec.describe('kernel check mode over the graph sweep', :check_shared) do
  around(:each) do |example|
    old = MB::Sound::Plan.enabled
    example.run
  ensure
    MB::Sound::Plan.enabled = old
  end

  # Tables made once per process from seconds of audio (the TR-909's ROM
  # samples, 0.25-2.8 s each; NoiseColor's 2 s impulse energies) through
  # kernels the sweep compares on its own buffers anyway: made in :c mode
  # first, so check mode doesn't run their Ruby mirrors over all of it
  # (fix-batch23: 2.9 s of biquad mirrors in the first TR-909 example,
  # 1.4 s in NoiseColor pink's, measured alone)
  before(:context) do
    MB::Sound::Kernels.with(:c) do
      MB::Sound::Drums::TR909::ROM.each_key { |name| MB::Sound::Drums::TR909.rom(name) }
      %i[pink brown].each { |color| MB::Sound::Filter::NoiseColor.new(color) }
    end
  end

  # Buffer sizes and counts: the everyday size, then (slow tier) short
  # buffers over the edges and a long buffer.  (One long buffer since
  # fix-batch23, not two: the feedback loops' per-sample mirror (:loop)
  # was 21.6 of the sweep's 38 s of Ruby mirrors with the slow tier, most
  # of it in the 800-sample buffers; the 128- and 7-sample buffers check
  # state carried across buffers.)
  sizes = [[128, 3], *SlowTier.slow_tier([[7, 4], [800, 1]], keep: 0)]

  # Kernels the unplanned pass runs in C: a feedback loop runs the same
  # per-sample program planned or not (it is a plan boundary, and planned
  # == unplanned bit for bit), so its mirror is compared once, in the
  # planned pass (omnibus19: :loop was 14.8 of the file's 37.8 s of check
  # mode with the slow tier, measured per kernel; this halves it).
  ONCE = { loop: :c, loop_pitch: :c }.freeze

  GraphSweep.factories.each do |name, factory|
    it "matches the C kernels' Ruby mirrors for #{name}, planned and unplanned" do
      KernelCheckExtras.reaching([:factory, name]) do
        [true, false].each do |planned|
          sizes.each do |size, buffers|
            MB::Sound::Plan.enabled = planned
            MB::Sound.seed(1)
            graph = MB::Sound::Kernels.with(:check) { factory.call(GraphSweep::Context.new) }
            MB::Sound::Plan.install(graph) if planned
            begin
              KernelCheckExtras.recording_mirrors do
                MB::Sound::Kernels.with(:check, **(planned ? {} : ONCE)) { GraphSweep.run(graph, size, buffers) }
              end
              KernelCheckExtras::MIRRORED << name if planned
            rescue => e
              raise e.class, "#{name} (#{planned ? 'planned' : 'unplanned'}, #{size}-sample buffers): #{e.message}", e.backtrace
            end
          end
        end
      end
    end
  end

  # (check-mode-fixes-1: a rebuilt Convolver's #carry_adopt handed its
  # engine's swap_state the check-mode wrapper of the other engine instead
  # of the same half's engine.  Every node the sweep builds whose traits
  # adopt state (NodeTraits carry: :adopt) adopts a twin's here, in check
  # mode, between two sampled buffers: Kernels.unwrap gives each half its
  # own object.)
  it 'adopts running state between rebuilt nodes in check mode (every carry: :adopt node the sweep builds)' do
    nodes_of = ->(g) { (g.respond_to?(:graph) ? [g] : g.to_a).flat_map { |n| n.respond_to?(:graph) ? n.graph : [] }.uniq }
    adopted = Hash.new(0)
    MB::Sound::Plan.enabled = false
    GraphSweep.factories.each do |name, factory|
      MB::Sound::Kernels.with(:check) do
        MB::Sound.seed(1)
        old = factory.call(GraphSweep::Context.new)
        MB::Sound.seed(1)
        new = factory.call(GraphSweep::Context.new)
        GraphSweep.run(old, 128, 1)
        GraphSweep.run(new, 128, 1)
        nodes_of.(old).zip(nodes_of.(new)).each do |o, n|
          next unless o && n && o.class == n.class && !o.equal?(n) && MB::Sound::NodeTraits.of(n).adopt?
          next if n.respond_to?(:carry_fits?) && !n.carry_fits?(o)

          n.carry_adopt(o)
          adopted[n.class] += 1
        end
        GraphSweep.run(new, 128, 1)
      rescue => e
        raise e.class, "#{name}: #{e.message}", e.backtrace
      end
    end
    expect(adopted.keys).to include(MB::Sound::GraphNode::Convolver, MB::Sound::GraphNode::Reverb)
  end

  KernelCheckExtras::SCENES.each do |name, scene|
    it "matches the C kernels' Ruby mirrors for #{name}" do
      MB::Sound.seed(1)
      KernelCheckExtras.reaching([:scene, name]) { MB::Sound::Kernels.with(:check) { scene.call } }
    end
  end

  # (a child group: RSpec runs a group's own examples before its children,
  # so in a whole-file run the sweep examples above have noted what they
  # reached; run alone, it runs whatever they haven't, one 128-sample
  # buffer each)
  describe 'coverage' do
    it 'compares the kernels the sweep reaches, and every other kernel has a compare spec' do
      KernelCheckExtras::SCENES.each do |name, scene|
        next if KernelCheckExtras::REACHED.key?([:scene, name])
        MB::Sound.seed(1)
        KernelCheckExtras.reaching([:scene, name]) { MB::Sound::Kernels.with(:check) { scene.call } }
      end
      GraphSweep.factories.each do |name, factory|
        next if KernelCheckExtras::REACHED.key?([:factory, name])
        KernelCheckExtras.reaching([:factory, name]) do
          [true, false].each do |planned|
            MB::Sound::Plan.enabled = planned
            MB::Sound.seed(1)
            graph = MB::Sound::Kernels.with(:check) { factory.call(GraphSweep::Context.new) }
            MB::Sound::Plan.install(graph) if planned
            KernelCheckExtras.recording_mirrors { MB::Sound::Kernels.with(:check) { GraphSweep.run(graph, 128, 1) } }
          end
        end
      end
      keys = KernelCheckExtras::SCENES.keys.map { |n| [:scene, n] } + GraphSweep.factories.map { |n, _| [:factory, n] }
      checked = keys.flat_map { |k| KernelCheckExtras::REACHED.fetch(k) }.uniq
      expect(checked.length).to be > 40

      missing = KernelsGuard.checkable_entries.map(&:name) - checked - KernelsGuard::COMPARED_ELSEWHERE.keys
      expect(missing).to eq([]), "kernels neither the check-mode sweep reaches nor COMPARED_ELSEWHERE lists: #{missing.join(', ')}"

      # (an entry listed as compared elsewhere that the sweep now reaches is
      # fine: the list says where else it is compared)
    end

    # (plan-check-tolerance-1: the plan kernels compared their programs
    # exactly while ops' mirrors called the Tone's complex shapes, within
    # 1e-15, and the narray_log kernels, within 1e-5, so nine plan specs
    # failed in check mode for six weeks unseen.  A plan program now
    # compares within its ops' declared kernels' tolerances, or exactly
    # where an op declares it is exact despite a toleranced kernel (with a
    # spec proving it); this fails for an op kind whose mirror reached a
    # toleranced kernel it declares neither way.  It sees what the sweep's planned check-mode runs reach: an
    # op kind or function the sweep never plans, or a kernel called only
    # outside check mode's Ruby half, goes unseen.)
    it 'finds every toleranced kernel a plan op mirror calls declared by its op (Op::Base#mirror_kernels or #mirror_exact_despite)' do
      # (factories the examples above didn't run in this process: planned,
      # one 128-sample buffer each)
      GraphSweep.factories.each do |name, factory|
        next if KernelCheckExtras::MIRRORED.include?(name)

        MB::Sound::Plan.enabled = true
        MB::Sound.seed(1)
        graph = MB::Sound::Kernels.with(:check) { factory.call(GraphSweep::Context.new) }
        MB::Sound::Plan.install(graph)
        KernelCheckExtras.recording_mirrors { MB::Sound::Kernels.with(:check) { GraphSweep.run(graph, 128, 1) } }
        KernelCheckExtras::MIRRORED << name
      end
      mirrors = KernelCheckExtras::MIRRORS
      expect(mirrors.keys).to include(MB::Sound::Plan::Op::Tone, MB::Sound::Plan::Op::Unary)
      expect(mirrors[MB::Sound::Plan::Op::Unary][:called]).to include(:narray_log, :narray_log2, :narray_log10)
      expect(mirrors[MB::Sound::Plan::Op::FilterBiquad][:called]).to include(:cookbook_dynamic)
      undeclared = mirrors.select { |_, rec| rec[:undeclared].any? }.map { |k, rec| "#{k.name}: #{rec[:undeclared].join(', ')}" }
      expect(undeclared).to eq([]), "plan op mirrors calling toleranced kernels they don't declare: #{undeclared.join('; ')}"
    end
  end
end
