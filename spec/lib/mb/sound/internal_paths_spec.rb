# Paths shown relative to the working directory (native-spec-fixes-1):
# Internal.relative_to_pwd sees through symbolic links, since Dir.pwd is
# resolved while paths given or built from a temporary folder may not be
# (macOS's /var/folders/... is /private/var/folders/...), and it is the one
# place in lib/ that shortens paths by the working directory.
RSpec.describe('MB::Sound::Internal.relative_to_pwd') do
  let(:internal) { MB::Sound::Internal }

  it 'shortens paths inside the working directory, spelled through a link or not, and keeps others' do
    real = File.dirname(tmp_path('real/x'))
    FileUtils.mkdir_p(File.join(real, 'songs'))
    File.write(File.join(real, 'songs/a.rb'), '')
    link = tmp_path('link')
    File.symlink(real, link)

    Dir.chdir(link) do
      expect(Dir.pwd).to eq(File.realpath(real)) # (the premise: Dir.pwd is resolved)
      expect(internal.relative_to_pwd(File.join(link, 'songs/a.rb'))).to eq('songs/a.rb')
      expect(internal.relative_to_pwd(File.join(File.realpath(real), 'songs/a.rb'))).to eq('songs/a.rb')
      expect(internal.relative_to_pwd(File.join(link, 'songs/new.rb'))).to eq('songs/new.rb') # (not written yet: its folder resolved)
      expect(internal.relative_to_pwd(File.join(link, 'gone/new.rb'))).to eq(File.join(link, 'gone/new.rb'))
      expect(internal.relative_to_pwd('/elsewhere/x.rb')).to eq('/elsewhere/x.rb')
      expect(internal.relative_to_pwd('(pry)')).to eq('(pry)')
      expect(internal.relative_to_pwd(Pathname(File.join(link, 'songs/a.rb')))).to eq('songs/a.rb')
    end
  end

  it 'is the only place lib/ shortens a path by Dir.pwd' do
    lib = File.expand_path('../../../../lib', __dir__)
    hits = Dir[File.join(lib, '**/*.rb')].flat_map { |f|
      next [] if f.end_with?('/mb/sound/internal.rb')

      File.foreach(f).with_index(1).filter_map { |line, n|
        "#{f.delete_prefix("#{lib}/")}:#{n}: #{line.strip}" if line.match?(/(delete_prefix|start_with\?|escape|sub)\W+.*Dir\.pwd|relative_path_from\(Dir\.pwd/)
      }
    }
    expect(hits).to eq([]), "use MB::Sound::Internal.relative_to_pwd (it sees through links):\n#{hits.join("\n")}"
  end
end
