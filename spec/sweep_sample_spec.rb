# The sample every suite runs of the big sweeps (spec/support/sweep_sample.rb).
RSpec.describe('SweepSample', :aggregate_failures) do
  sample = SweepSample

  def rows(list, **k) = [].tap { |out| SweepSample.rows(list, **k) { |e, _i, tier| out << [e, tier] } }

  it 'reaches every place of a list with seeds in turn, never one twice' do
    seen = (0...10).flat_map { |s|
      stub_const('SweepSample::SEED', s)
      sample.places(10, 3).tap { |p| expect(p.uniq.length).to eq(3) }
    }
    expect(seen.uniq).to match_array(0...10)
    expect(sample.places(2, 5)).to match_array([0, 1])
    expect(sample.places(0, 5)).to eq([])
  end

  it 'draws every setting of every row, whatever their lengths have in common' do
    rows = 12
    cells = (0...6).to_a
    seen = (0...400).flat_map { |s|
      stub_const('SweepSample::SEED', s)
      sample.places(rows, 2).flat_map { |r| sample.take(cells, 2, r).map { |c| [r, c] } }
    }
    expect(seen.uniq.length).to eq(rows * cells.length)
  end

  it 'tags what each tier runs: some every day, more under SLOW=1, the rest in the whole sweep' do
    list = ('a'..'l').to_a
    tiers = rows(list, daily: 2, full: 6).map(&:last)
    expect(tiers).to all(include(swept: true))
    expect(tiers.count { |t| !t[:slow] && !t[:whole_sweep] }).to eq(2)
    expect(tiers.count { |t| !t[:whole_sweep] }).to be_between(6, 8)
    expect(rows(list, daily: 2, full: nil).count { |_, t| t[:whole_sweep] }).to eq(0)
  end

  it 'names files that exist, and every one that asks for a sample' do
    files = sample::FILES.flat_map { |f| File.directory?(f) ? Dir["#{f}/*_spec.rb"] : f }
    expect(files.map { |f| File.file?(f) }).to all(be(true))
    direct = Dir['spec/lib/**/*_spec.rb'].select { |f| File.read(f).include?('SweepSample.') }
    expect(direct - files).to eq([])
  end
end
