require_relative 'run_dirs'

RSpec.describe(RunDirs) do
  let(:base) { File.dirname(tmp_path('runs/x')) }

  it 'gives each run its own folder, points latest at the newest, and keeps the newest KEEP' do
    t = Time.new(2026, 12, 14, 22, 45, 0)
    dirs = 4.times.map { |i| described_class.fresh(base, keep: 3, now: t + i, pid: 100 + i) }
    expect(dirs.map { |d| File.basename(d) }).to eq(%w[20261214-224500-100 20261214-224501-101 20261214-224502-102 20261214-224503-103])
    expect(described_class.runs(base)).to eq(dirs.last(3).map { |d| File.basename(d) }) # (the oldest went)
    expect(File.readlink(File.join(base, 'latest'))).to eq('20261214-224503-103')
    expect(File.directory?(File.join(base, 'latest'))).to eq(true)
  end

  it 'orders runs started in one second by process id and removes loose logs older runners left' do
    FileUtils.mkdir_p(base)
    File.write(File.join(base, '3.log'), 'old')
    File.write(File.join(base, '3.rss.json'), '[]')
    File.write(File.join(base, 'notes.txt'), 'kept')
    t = Time.new(2026, 12, 14, 22, 45, 0)
    described_class.fresh(base, now: t, pid: 99)
    described_class.fresh(base, now: t, pid: 1000)
    expect(described_class.runs(base)).to eq(%w[20261214-224500-99 20261214-224500-1000])
    expect(Dir.children(base).sort).to eq(%w[20261214-224500-1000 20261214-224500-99 latest notes.txt])
  end
end
