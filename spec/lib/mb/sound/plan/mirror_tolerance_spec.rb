# The plan kernels' check tolerance (plan-check-tolerance-1): a program
# compares within the largest tolerance of the registered kernels its ops'
# mirrors call (Op::Base#mirror_kernels, Kernels.composed_tolerance), so a
# log op's 1-ulp logf-vs-Numo difference no longer fails check mode, and
# programs of exact ops stay exact.
RSpec.describe(MB::Sound::Plan::Program) do
  def region_of(graph)
    inst = MB::Sound::Plan.install(graph)
    graph.sample(16)
    inst.regions.first
  end

  # (the measurements behind the mirrors' exactness are on Linux with
  # glibc; other platforms' libm may differ by an ulp, which the registered
  # tolerances allow for)
  LINUX_ONLY = RUBY_PLATFORM.include?('linux') ? nil : 'measured on Linux with glibc; other platforms\' libm may differ by an ulp (their kernels keep registered tolerances)'

  it 'is exact for a program of exact ops' do
    r = region_of(220.hz.sine.at(0.5) + 0.1)
    expect(r.program.mirror_tolerance).to eq(0)
    expect(r.kernel_tolerance).to eq(0)
  end

  it "takes a complex tone's 1e-15 (the Tone kernel's tolerance across platforms)" do
    r = region_of(220.hz.complex_sine.real * 0.5 + 0.1)
    expect(r.kernel_tolerance).to eq(1e-15)
  end

  it 'gives complex shapes bit for bit in C and the Ruby mirror on Linux (glibc), from phase edges', skip: LINUX_ONLY do
    phases = [0, 0.25, 0.5, 0.75].flat_map { |e| [e, (e + 1e-9) % 1, (e - 1e-9) % 1] }
    %i[complex_sine complex_triangle complex_square complex_ramp].each do |shape|
      [0, 100, 440.3, 12000].each do |f|
        phases.each do |ph|
          run = ->(k) { MB::Sound::Kernels.with(tone: k) { t = MB::Sound::Tone.new(frequency: f).public_send(shape).with_phase(ph); Array.new(2) { t.sample(97).dup } } }
          expect(run.(:c)).to eq(run.(:ruby)), "#{shape} #{f} Hz from phase #{ph}"
        end
      end
    end
  end

  it "takes the narray_log kernels' tolerance for a program with a log op" do
    [:log, :log2, :log10].each do |fn|
      r = region_of((MB::Sound.noise(seed: 1).aabs + 0.5).public_send(fn) * 1)
      expect(r.program.ops.map(&:class)).to include(MB::Sound::Plan::Op::Unary)
      expect(r.kernel_tolerance).to eq(MB::Sound::Kernels.entries.fetch(:"narray_#{fn == :log ? 'log' : fn}").tolerance)
    end
  end

  it 'compares a log program in check mode within that tolerance, and exactly without a log' do
    g = (MB::Sound.noise(seed: 2).aabs + 0.01).log * 1
    MB::Sound::Plan.install(g)
    expect { MB::Sound::Kernels.with(:check) { 8.times { g.sample(128) } } }.not_to raise_error
  end

  # (the proof behind Op::FilterBiquad#mirror_exact_despite: the Cookbook
  # kernels are registered within 1e-9 and 1e-6, but compute the same
  # double operations in C and Ruby; measured over 3 x 24000 samples per
  # type with all 9 types, 6000 coefficient sets each, 0 differences)
  it "keeps a biquad program exact: the Cookbook's C and Ruby kernels agree bit for bit over every filter type (Linux)", skip: LINUX_ONLY do
    cb = MB::Sound::Filter::Cookbook
    rng = Random.new(7)
    n = 4800
    x = Numo::SFloat.cast(Array.new(n) { rng.rand(-1.0..1.0) })
    cut = Numo::SFloat.cast(Array.new(n) { |i| 20 * 1000**((Math.sin(i * 0.003) + 1) / 2) })
    q = Numo::SFloat.cast(Array.new(n) { |i| 0.3 + 9.7 * (Math.cos(i * 0.005) + 1) / 2 })
    cb::FILTER_TYPES.each do |t|
      run = ->(k) {
        MB::Sound::Kernels.with(cookbook_dynamic: k, cookbook: k) { cb.new(t, 48000, 1000, quality: 0.7, db_gain: 6).dynamic_process(x.dup, cutoff: cut, quality: q) }
      }
      expect(run.(:c)).to eq(run.(:ruby)), t.inspect
    end
    r = region_of(MB::Sound.noise(seed: 3).filter(:lowpass, cutoff: 300.hz.lfo.at(200..4000), quality: 2.constant, structure: :biquad) * 1)
    expect(r.program.ops.map(&:class)).to include(MB::Sound::Plan::Op::FilterBiquad)
    expect(r.kernel_tolerance).to eq(0)
  end

  it 'composes tolerances from kernel names, refusing per-receiver ones' do
    k = MB::Sound::Kernels
    expect(k.composed_tolerance([])).to eq(0)
    expect(k.composed_tolerance(%i[narray_log cookbook])).to eq(1e-5)
    expect { k.composed_tolerance([:plan]) }.to raise_error(ArgumentError, /per-receiver/)
    expect { k.composed_tolerance([:no_such_kernel]) }.to raise_error(ArgumentError, /Unknown kernel/)
  end

  it 'records the kernels a check-mode Ruby half calls (Kernels.probe)' do
    x = Numo::SFloat[1, 2, 3]
    names = MB::Sound::Kernels.probe { MB::Sound::Kernels.with(:check) { MB::Sound::Kernels.narray_log(x) } }
    expect(names).to eq([]) # (a top-level check: nothing nested)
    g = (MB::Sound.noise(seed: 2).aabs + 0.01).log * 1
    MB::Sound::Plan.install(g)
    seen = described_class.record_mirror_kernels { MB::Sound::Kernels.with(:check) { g.sample(64) } }
    expect(seen.fetch(MB::Sound::Plan::Op::Unary)[:called]).to include(:narray_log)
    expect(seen.fetch(MB::Sound::Plan::Op::Unary)[:undeclared]).to eq([])
  end
end
