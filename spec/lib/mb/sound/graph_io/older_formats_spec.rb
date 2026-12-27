# One form is read: a file of an older format is refused with one line that
# says who reads it and what converts it (old-forms-1; the maintainer,
# 2026-12-26: "breaking old files is fine if everything in-repo is updated").
RSpec.describe('files of older formats', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:lib) { MB::Sound::Library }
  let(:root) { File.expand_path('../../../../..', __dir__) }

  def said(what) = /this #{what}, older than mb-sound reads now \(commit #{io::LAST_READER} is the last that does\): bin\/convert_saved\.rb --to DIR/

  it 'refuses graphs, sets, racks, and what a set of today says of older reverbs' do
    ['graph 17, name: "s"', 'graph 1', 'graph 52, kind: :set', 'graph 4, rack: :arack'].each do |head|
      expect { io.load("#{head}\n1.constant\n") }.to raise_error(io::LoadError, said("is graph format #{head[/\d+/]}")), head
      expect { io.parse("# mine\n#{head}\n1.constant\n") }.to raise_error(io::LoadError, /:2: this is graph format/)
    end
    ['graph 53, name: "s", reverbs: 49', 'graph 53, kind: :set, reverbs: { pad: 49 }'].each do |head|
      expect { io.load("#{head}\n1.constant\n") }.to raise_error(io::LoadError, said('has reverbs of graph format 49 \(its reverbs: says so\)')), head
    end
    expect(io.load("1.constant\n")).to be_a(MB::Sound::GraphNode) # (no format is today's)
    expect(io.load("graph #{io::OLDEST}\n1.constant\n")).to be_a(MB::Sound::GraphNode)
  end

  it 'names the file, in one line' do
    path = tmp_path('night.mbg.rb')
    File.write(path, "graph 37, name: \"night\", kind: :set\n\nbpm 120\n")
    expect { io.load(path) }.to raise_error(io::LoadError) { |e| expect(e.message.lines.length).to eq(1); expect(e.message).to include("--to DIR #{path} ") }
  end

  it 'refuses library files, and adds no statement to one' do
    path = tmp_path('fx.rb')
    File.write(path, "library 9\nreverb :mine, room_size: 0.6\n")
    expect { lib::FileLoader.load(path, shelf: lib::Shelf.new(name: :user)) }.to raise_error(io::LoadError, said('is library format 9'))
    expect { lib::FileLoader.check_version(File.read(path), path) }.to raise_error(io::LoadError, said('is library format 9'))
    expect(lib::FileLoader.check_version("# mine\nlibrary #{lib::OLDEST}\n", path)).to be_nil
    expect(lib::FileLoader.check_version("reverb :mine, room_size: 0.6\n", path)).to be_nil
  end

  it 'holds no file of an older format itself' do
    files = Dir[File.join(root, '{presets,spec,docs,bin,lib}/**/*.rb')]
    old = files.select { |f|
      code = File.foreach(f).lazy.map(&:strip).reject { |l| l.empty? || l.start_with?('#') }.first.to_s
      (code =~ /\Agraph[\s(]\s*(\d+)/ && $1.to_i < io::OLDEST) || (code =~ /\Alibrary\s+(\d+)/ && $1.to_i < lib::OLDEST)
    }
    expect(old).to eq([])
  end

  it 'knows a commit of this repository that has the converter' do
    skip 'not a git checkout' unless File.exist?(File.join(root, '.git'))
    text = `git -C #{root.shellescape} show #{io::LAST_READER}:bin/convert_saved.rb 2>&1`
    skip 'its history is not here (a shallow clone)' if text.include?('fatal:')
    expect(text).to include('GraphIO::Converter')
    expect(system('git', '-C', root, 'merge-base', '--is-ancestor', io::LAST_READER, 'HEAD')).to eq(true)
  end

  # (the real thing: that commit checked out, compiled, and run)
  it 'converts a file by bin/convert_saved.rb', slow: true, render_budget: { seconds: 120, reason: 'compiles the reader once and runs it twice' } do
    skip 'not a git checkout' unless File.exist?(File.join(root, '.git'))
    path = tmp_path('old/hall.mbg.rb')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "graph 37, name: \"hall\", kind: :effect\ninputs input: :audio\n\ninput.lp4(900, drive: 2).delay(0.1, feedback: 0.4).reverb(:hall, mix: 0.3)\n")
    to = File.dirname(tmp_path('new/x'))
    env = { 'MB_SOUND_CHECKOUT_TMP' => ENV['MB_SOUND_CHECKOUT_TMP'] || File.dirname(tmp_path('reader/x')) }
    out, status = Open3.capture2e(env, File.join(root, 'bin/convert_saved.rb'), File.dirname(path), chdir: root)
    expect([status.success?, out]).to match([true, /graph 37: 1 file$/])
    out, status = Open3.capture2e(env, File.join(root, 'bin/convert_saved.rb'), '--seconds', '1', '--to', to, File.dirname(path), chdir: root)
    expect([status.success?, out]).to match([true, /hall\.mbg\.rb \(graph 37\): converted, /])
    text = File.read(File.join(to, 'hall.mbg.rb'))
    expect(text).to include("graph #{io::FORMAT},", 'drive: 2, drive_mode: :input', 'feedback: 0.4, dry: 0', 'level: -18.6068.db')
    expect(File.read(path)).to start_with('graph 37')
    expect(io.load(text, inputs: { input: 220.hz.saw })).to be_a(MB::Sound::GraphNode)
  end
end
