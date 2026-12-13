require_relative 'support/source_watch'

# A run whose tree changed under it says so (support/source_watch.rb).
RSpec.describe(SourceWatch) do
  it 'lists the Ruby files changed, added, or removed since a snapshot, and says what that means for the run' do
    root = File.dirname(tmp_path('tree/x'))
    FileUtils.mkdir_p(File.join(root, 'lib/mb'))
    a = File.join(root, 'lib/mb/a.rb')
    b = File.join(root, 'lib/mb/b.rb')
    File.write(a, "# a\n")
    File.write(b, "# b\n")
    before = described_class.snapshot(root)
    expect(before.keys.sort).to eq([a, b])
    expect(described_class.changed(before, described_class.snapshot(root), root)).to eq([])
    expect(described_class.message([])).to eq([])

    File.utime(Time.now + 5, Time.now + 5, a) # (edited during the run)
    File.delete(b)
    File.write(File.join(root, 'lib/mb/c.rb'), "# c\n")
    changed = described_class.changed(before, described_class.snapshot(root), root)
    expect(changed).to eq(%w[lib/mb/a.rb lib/mb/b.rb lib/mb/c.rb])
    text = described_class.message(changed)
    expect(text.first).to start_with('spec run: 3 source files changed while it ran (an edit in this tree during the run)')
    expect(text.drop(1)).to eq(['  lib/mb/a.rb', '  lib/mb/b.rb', '  lib/mb/c.rb'])
  end
end
