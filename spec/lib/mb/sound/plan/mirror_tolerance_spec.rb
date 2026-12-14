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

  it 'is exact for a program of exact ops' do
    r = region_of(220.hz.complex_sine.real * 0.5 + 0.1)
    expect(r.program.mirror_tolerance).to eq(0)
    expect(r.kernel_tolerance).to eq(0)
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
