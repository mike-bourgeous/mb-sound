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
    expect(io.load("graph #{io::Step.oldest(:graph)}\n1.constant\n")).to be_a(MB::Sound::GraphNode)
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
    expect(lib::FileLoader.check_version("# mine\nlibrary #{io::Step.oldest(:library)}\n", path)).to be_nil
    expect(lib::FileLoader.check_version("reverb :mine, room_size: 0.6\n", path)).to be_nil
  end

  it 'holds no file of an older format itself' do
    files = Dir[File.join(root, '{presets,spec,docs,bin,lib}/**/*.rb')]
    old = files.select { |f|
      code = File.foreach(f).lazy.map(&:strip).reject { |l| l.empty? || l.start_with?('#') }.first.to_s
      (code =~ /\Agraph[\s(]\s*(\d+)/ && $1.to_i < io::Step.oldest(:graph)) || (code =~ /\Alibrary\s+(\d+)/ && $1.to_i < io::Step.oldest(:library))
    }
    expect(old).to eq([])
  end

  it 'knows a commit of this repository for each format it refuses, one that can play a file as it was' do
    skip 'not a git checkout' unless File.exist?(File.join(root, '.git'))
    [io::LAST_READER, *io::Step::LIST.map(&:reader)].each do |commit|
      text = `git -C #{root.shellescape} show #{commit}:lib/mb/sound/graph_io/converter.rb 2>&1`
      skip 'its history is not here (a shallow clone)' if text.include?('fatal:') && `git -C #{root.shellescape} rev-parse --is-shallow-repository`.strip == 'true'
      expect(text).to include('class Converter', 'def sound_of('), commit
      expect(system('git', '-C', root, 'merge-base', '--is-ancestor', commit, 'HEAD')).to eq(true), commit
    end
  end

  # (the real thing: that commit checked out, compiled, and run)
  it 'converts a file by bin/convert_saved.rb', slow: true, render_budget: { seconds: 120, reason: 'compiles the reader once and runs it twice' } do
    skip 'not a git checkout' unless File.exist?(File.join(root, '.git'))
    path = tmp_path('old/hall.mbg.rb')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, "graph 37, name: \"hall\", kind: :effect\ninputs input: :audio\n\ninput.lp4(900, drive: 2).delay(0.1, feedback: 0.4).reverb(:hall, mix: 0.3)\n")
    # (a set that the older mb-sound forgave, and this one doesn't load)
    gone = File.join(File.dirname(path), 'gone.mbg.rb')
    File.write(gone, "graph 47, name: \"gone\", kind: :set\n\nkey :c, :major\na = seq(C2, key: :c).n4.loop\ntrack :a, a, L.inst.clean_808.with(env: { sustain: 0.0 })\n")
    # (a fit that somebody tuned: without `tuned:`, `tune` writes over it)
    File.write(File.join(File.dirname(path), 'fit.mbg.rb'), "# mine, by ear\ngraph 9,\n  name: \"fit\",\n  kind: :graph,\n  tuned: \"2026-11-08T01:45:15Z\"\n\nparam :cut, (100.0..900.0).at(300.0), description: \"\u00b5\"\n\n220.hz.saw.at(0.1).filter(:lowpass, cutoff: cut, quality: 0.7)\n")
    to = File.dirname(tmp_path('new/x'))
    env = { 'MB_SOUND_CHECKOUT_TMP' => ENV['MB_SOUND_CHECKOUT_TMP'] || File.dirname(tmp_path('reader/x')) }
    out, status = Open3.capture2e(env, File.join(root, 'bin/convert_saved.rb'), File.dirname(path), chdir: root)
    expect([status.success?, out]).to match([true, /graph 9: 1 file\ngraph 37: 1 file\ngraph 47: 1 file$/])
    out, status = Open3.capture2e(env, File.join(root, 'bin/convert_saved.rb'), '--seconds', '1', '--to', to, File.dirname(path), chdir: root)
    expect([status.success?, out]).to match([false, /gone\.mbg\.rb \(set 47\): NOT CONVERTED: today's mb-sound doesn't load it: .*names env: \{ sustain: \}.*hall\.mbg\.rb \(graph 37\): converted, /m])
    expect(File.exist?(File.join(to, 'gone.mbg.rb'))).to eq(false)
    text = File.read(File.join(to, 'hall.mbg.rb'))
    expect(text).to include("graph #{io::FORMAT},", 'drive: 2, drive_mode: :input', 'feedback: 0.4, dry: 0', 'level: -18.6068.db')
    expect(File.read(path)).to start_with('graph 37')
    fit = File.read(File.join(to, 'fit.mbg.rb'))
    expect(fit).to include("# mine, by ear\ngraph #{io::FORMAT},").and include('.at(300.0)')
    expect(MB::Sound::FitPatch.tuned_at(fit)).to eq('2026-11-08T01:45:15Z')
    expect(io.load(text, inputs: { input: 220.hz.saw })).to be_a(MB::Sound::GraphNode)

    # (its own folder, and one with a newer file of that name: neither is
    # written over; the same again is fine)
    File.write(File.join(to, 'fit.mbg.rb'), "#{fit}# turned since\n")
    [File.dirname(path), to].each do |dir|
      was = Dir[File.join(dir, '*.rb')].to_h { |f| [f, File.read(f)] }
      out, status = Open3.capture2e(env, File.join(root, 'bin/convert_saved.rb'), '--seconds', '0', '--to', dir, File.dirname(path), chdir: root)
      expect([status.success?, out]).to match([false, /fit\.mbg\.rb \(graph 9\): NOT WRITTEN: \S+fit\.mbg\.rb is there and says something else/])
      expect(Dir[File.join(dir, '*.rb')].to_h { |f| [f, File.read(f)] }).to eq(was)
    end
  end

  it 'copies the sounds of a bundle, and never over another sound of that name' do
    bundle = File.dirname(tmp_path('b/x.mbg/x.mbg.rb'))
    doc = File.join(bundle, 'x.mbg.rb')
    FileUtils.mkdir_p(File.join(bundle, 'assets'))
    File.write(doc, "graph #{io::FORMAT}, name: \"x\"\n\n220.hz.sine.at(0.1)\n")
    File.binwrite(File.join(bundle, 'assets/a.flac'), 'mine')
    to = File.dirname(tmp_path('bto/x'))
    run = ->(dir) { Open3.capture2e(File.join(root, 'bin/convert_saved.rb'), '--seconds', '0', '--to', dir, doc, chdir: root) }
    expect(run.(to)[0]).to include('as it is written now')
    expect([File.read(File.join(to, 'x.mbg.rb')), File.binread(File.join(to, 'assets/a.flac'))]).to eq([File.read(doc), 'mine'])
    expect(run.(bundle)[0]).to include('as it is written now') # (its own folder: nothing to do)
    File.binwrite(File.join(to, 'assets/a.flac'), 'another')
    out, status = run.(to)
    expect([status.success?, out]).to match([false, /NOT WRITTEN: \S+a\.flac is there and is another sound/])
    expect([File.binread(File.join(to, 'assets/a.flac')), File.binread(File.join(bundle, 'assets/a.flac'))]).to eq(%w[another mine])
  end

  it 'names a file so that the line runs as it is, spaces and all' do
    expect(io.too_old('is graph format 9', '/tmp/Application Support/a.mbg.rb')).to include('--to DIR /tmp/Application\\ Support/a.mbg.rb writes')
  end
end
