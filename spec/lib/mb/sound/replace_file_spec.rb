# A save that is cut off leaves the document that was there (takes-keep-1).
RSpec.describe('Saving over a file') do
  let(:path) { tmp_path('keep/x.mbg.rb') }
  let(:tone) { 110.hz.saw.at(-20.db) }

  # A full disk, wherever the bytes go: half of each File written lands.
  def full_disk
    allow_any_instance_of(File).to receive(:write).and_wrap_original { |m, t| m.call(t[0, t.length / 2]); raise Errno::ENOSPC }
    allow(File).to receive(:write).and_wrap_original { |m, f, t, *a| m.call(f, t[0, t.length / 2], *a); raise Errno::ENOSPC }
  end

  it 'keeps the old document when the disk fills, and leaves nothing beside it' do
    MB::Sound::GraphIO.save(path, tone)
    before = File.read(path)
    full_disk
    expect { MB::Sound::GraphIO.save(path, 220.hz.triangle) }.to raise_error(Errno::ENOSPC)
    RSpec::Mocks.space.proxy_for(File).reset
    expect(File.read(path)).to eq(before)
    expect(Dir.children(File.dirname(path))).to eq(['x.mbg.rb'])
  end

  it 'keeps the old bundle when the new one cannot take its place' do
    MB::Sound::GraphIO.save(path, 330.hz.triangle, bundle: true)
    dir = MB::Sound::GraphIO.bundle_dir(path)
    before = File.read(File.join(dir, 'x.mbg.rb'))
    allow(File).to receive(:rename).and_wrap_original { |m, from, to| from.include?('.saving-') ? raise(Errno::EIO) : m.call(from, to) }
    expect { MB::Sound::GraphIO.save(path, tone, bundle: true) }.to raise_error(Errno::EIO)
    expect(File.read(File.join(dir, 'x.mbg.rb'))).to eq(before)
    expect(Dir.children(File.dirname(dir))).to eq(['x.mbg'])
    allow(File).to receive(:rename).and_call_original
    MB::Sound::GraphIO.save(path, tone, bundle: true)
    expect(File.read(File.join(dir, 'x.mbg.rb'))).to include('saw')
    expect(Dir.children(File.dirname(dir))).to eq(['x.mbg'])
  end

  it 'keeps the mode of the file it replaces, and a symlink pointing where it did' do
    real = tmp_path('elsewhere/real.mbg.rb')
    FileUtils.mkdir_p([File.dirname(real), File.dirname(path)])
    File.write(real, 'old')
    File.chmod(0o640, real)
    File.symlink(real, path)
    MB::Sound::GraphIO.save(path, tone)
    expect(File.symlink?(path)).to eq(true)
    expect(File.read(real)).to include('saw')
    expect(File.stat(real).mode & 0o777).to eq(0o640)
  end

  it 'writes a new file with the usual mode' do
    file = tmp_path('new.txt')
    other = tmp_path('other.txt')
    File.write(other, 'x')
    expect(MB::Sound::Internal.replace_file(file, "é\n")).to eq(file)
    expect(File.read(file)).to eq("é\n")
    expect(File.stat(file).mode).to eq(File.stat(other).mode)
  end

  it 'raises for a write-protected file, and for a full disk that shows only as the file is synced' do
    file = tmp_path('set.txt')
    File.write(file, 'old')
    allow_any_instance_of(File::Stat).to receive(:writable?).and_return(false) # (root may write anything)
    expect { MB::Sound::Internal.replace_file(file, 'new') }.to raise_error(Errno::EACCES)
    allow_any_instance_of(File::Stat).to receive(:writable?).and_return(true)
    allow_any_instance_of(File).to receive(:fsync).and_raise(Errno::ENOSPC)
    expect { MB::Sound::Internal.replace_file(file, 'new') }.to raise_error(Errno::ENOSPC)
    expect(File.read(file)).to eq('old')
    allow_any_instance_of(File).to receive(:fsync).and_raise(Errno::EINVAL)
    MB::Sound::Internal.replace_file(file, 'new')
    expect(File.read(file)).to eq('new')
  end

  it 'replaces a library bundle that holds other files too' do
    old, stage = tmp_path('b.mbg'), tmp_path('b.mbg.saving')
    [old, stage].each { |d| FileUtils.mkdir_p(d) }
    File.write(File.join(old, '.DS_Store'), '')
    File.write(File.join(stage, 'new'), '')
    MB::Sound::GraphIO.swap_bundle(stage, old, any: true)
    expect(Dir.children(old)).to eq(['new'])
  end
end
