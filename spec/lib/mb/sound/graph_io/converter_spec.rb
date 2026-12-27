# Files of older formats in today's words, by bin/convert_saved.rb
# (old-forms-1).
RSpec.describe(MB::Sound::GraphIO::Converter, :aggregate_failures) do
  let(:now) { MB::Sound::GraphIO::FORMAT }

  # What converting +text+ gives.
  def converted(text, **options)
    Dir.mktmpdir do |d|
      path = File.join(d, 'x.mbg.rb').tap { |f| File.write(f, text) }
      described_class.new(seconds: 1, **options).convert(path).tap { expect(File.read(path)).to eq(text) }
    end
  end

  it 'keeps the text of a graph, with what later formats changed written out' do
    text = <<~TEXT
      # mine
      graph 30, name: "s", kind: :effect,
        saved: "2026-12-13T00:00:00Z"
      inputs input: :audio

      input.lp4(900, drive: 2).delay(0.1, feedback: 0.4).reverb(:hall, mix: 0.3) # wet
    TEXT
    r = converted(text)
    expect(r.converted).to eq(
      text.sub('graph 30', "graph #{now}").sub('drive: 2', 'drive: 2, drive_mode: :input').sub('feedback: 0.4', 'feedback: 0.4, dry: 0').sub('mix: 0.3', 'mix: 0.3, level: -18.6068.db')
    )
    expect(r).to have_attributes(kind: :graph, format: 30, steady: true, problem: nil, apart: be < -90)
    expect(converted(r.converted)).to have_attributes(changed?: false)
  end

  it 'has a level fine enough for a bit crusher after it' do
    text = "graph 49, name: \"s\", kind: :synth\ninputs midi: :notes\n\nmidi.tone.saw.at(0.3).reverb(:hall, mix: 0.5).quantize(0.01)\n"
    r = converted(text)
    expect(r.converted).to match(/level: -18\.\d{4,8}\.db/)
    expect(r.apart).to be < -80
  end

  it 'takes the mark for older reverbs out of a newer document' do
    graph = "graph 53, name: \"s\", reverbs: 49\ninputs :input\ninput.delay(0.05, feedback: 0.4).reverb(:hall, mix: 1)\n"
    expect(converted(graph).converted).to eq("graph 53, name: \"s\"\ninputs :input\ninput.delay(0.05, feedback: 0.4).reverb(:hall, mix: 1, level: -18.6068.db)\n")
    set = "graph 53, kind: :set, reverbs: { a: 49 }\n\ntrack :a, seq(A3, key: :c).n4.loop do |c|\n  c.hz.sine.at(0.2).reverb(:room, mix: 0.3)\nend\nmaster { |x| x.reverb(:room, mix: 0.1) }\n"
    r = converted(set)
    expect(r.converted).to include('reverb(:room, mix: 0.3, level: -15.0959.db)', 'reverb(:room, mix: 0.1)')
    expect(r.converted).not_to include('reverbs:')
    expect(r).to have_attributes(steady: true, apart: be < -90)
  end

  it 'loads and saves an old set, whose names of numbers and whose scenes have others now' do
    text = <<~TEXT
      graph 37, name: "s", kind: :set, saved: "2026-12-21T00:00:00Z"
      knob :"a/lp4/cutoff", (20.hz..20000.hz).at(500.hz), written: 900.0

      bpm 120
      key :c, :major
      a = seq(A3, C4, key: :c).n4.loop
      track :a, a, fx: :hall do |c|
        c.tone.saw.at(0.2).lp4(900)
      end
      scene(:x) { bg :b, seq(E4, key: :c).n4.loop.tone.at(0.1).reverb(:plate, mix: 1) }
    TEXT
    r = converted(text)
    expect(r.converted).to start_with('# mb-sound set document').and include("graph #{now},", 'saved: "2026-12-21T00:00:00Z"', 'fx: L.fx.hall.with(wet: -20.db, level: 1.3932.db)', 'reverb(:plate, mix: 1, level: 5.09.db)')
    expect(r).to have_attributes(kind: :set, steady: true, problem: nil, apart: be < -90)
  end

  it 'says how far apart a set is whose turned mix nothing says now, and what stops a file' do
    set = "graph 49, name: \"s\", kind: :set\nknob :\"a/fx/mix\", 0.6\n\ntrack :a, seq(A3).n4.loop, fx: :hall do |c|\n  c.hz.sine.at(0.2)\nend\n"
    expect(converted(set).apart).to be > -80
    expect(converted("graph 37, name: \"s\"\nnothing_like_this\n").problem).to match(/nothing_like_this/)
  end

  it 'converts library files, and leaves what says no format' do
    r = converted("library 9\nchain(:x) { |s| s.delay(0.1, feedback: 0.3) }\n")
    expect(r).to have_attributes(kind: :library, converted: "library #{MB::Sound::Library::FORMAT}\nchain(:x) { |s| s.delay(0.1, feedback: 0.3, dry: 0) }\n")
    expect(converted("puts 1\n")).to have_attributes(kind: nil, changed?: false)
  end

  it 'counts, copies, and stops at one that sounds otherwise' do
    Dir.mktmpdir do |d|
      File.write(File.join(d, 'a.mbg.rb'), "graph 49, name: \"a\"\n220.hz.saw.reverb(:hall, mix: 1)\n")
      File.write(File.join(d, 'b.mbg.rb'), "graph 49, name: \"b\", kind: :set\nknob :\"a/fx/mix\", 0.6\n\ntrack :a, seq(A3).n4.loop, fx: :hall do |c|\n  c.hz.sine\nend\n")
      text, status = fork_script('bin/convert_saved.rb', d)
      expect([text, status.exitstatus]).to match([/graph 49: 2 files/, 0])
      to = File.join(d, 'new')
      text, status = fork_script('bin/convert_saved.rb', '--seconds', '1', '--to', to, d)
      expect(status.exitstatus).not_to eq(0), text
      expect(text).to match(/a\.mbg\.rb \(graph 49\): converted, -\d+\.\d dB apart/).and match(/b\.mbg\.rb \(set 49\): NOT WRITTEN: -\d+\.\d dB apart/)
      expect(Dir.children(to)).to eq(['a.mbg.rb'])
      expect(File.read(File.join(d, 'a.mbg.rb'))).to start_with('graph 49')
    end
  end
end
