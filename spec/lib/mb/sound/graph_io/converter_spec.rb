require 'mb/sound/graph_io/converter'

# Files of an older format brought to today's by GraphIO::Step (none so far),
# tried with a format that doesn't exist (old-forms-1; the maintainer,
# 2026-12-27: "as long as we keep the mechanism to support it in the future").
RSpec.describe(MB::Sound::GraphIO::Converter, :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:step) { MB::Sound::GraphIO::Step }
  let(:root) { File.expand_path('../../../../..', __dir__) }

  # The next format, in which `lp4(900)` is written `lp4(900.hz)`.
  def pretend!(steps: nil)
    from = [io::FORMAT, MB::Sound::Library::FORMAT]
    stub_const('MB::Sound::GraphIO::FORMATS', { **io::FORMATS, (from[0] + 1) => :pretended }.freeze)
    stub_const('MB::Sound::GraphIO::FORMAT', from[0] + 1)
    stub_const('MB::Sound::Library::FORMAT', from[1] + 1)
    steps ||= [step.new(graph: from[0], library: from[1], reader: 'abc123def', about: 'cutoffs say hz', change: ->(text, _) { text.gsub(/lp4\((\d+)\)/, 'lp4(\1.hz)') })]
    stub_const('MB::Sound::GraphIO::Step::LIST', [*step::LIST, *steps].freeze)
    from
  end

  def write(name, text) = tmp_path(name).tap { |f| FileUtils.mkdir_p(File.dirname(f)); File.write(f, text) }

  # (this checkout, in a process of its own, is the mb-sound that still reads
  # the format before)
  def converter(**o) = described_class.new(seconds: 0.5, readers: Hash.new { |h, c| h[c] = described_class::Reader.new(c, dir: root) }, **o)

  it 'takes a graph, a set, and a library file one format old through a step, and says how they sound here' do
    graph, library = [io::FORMAT, MB::Sound::Library::FORMAT]
    texts = {
      'g.mbg.rb' => "# mine\ngraph #{graph}, name: \"g\", kind: :effect\ninputs input: :audio\n\ninput.lp4(900) # wet\n",
      's.mbg.rb' => "graph #{graph}, name: \"s\", kind: :set\n\nbpm 120\nkey :c, :major\na = seq(A3, C4, key: :c).n4.loop\ntrack(:a, a) { |c| c.tone.saw.at(0.2).lp4(900) }\n",
      'l.rb' => "library #{library}\nchain :mine do |sig|\n  sig.lp4(900)\nend\n",
      'other.mbg.rb' => "graph #{graph}, name: \"o\"\n\n220.hz.sine.at(0.1)\n",
    }
    files = texts.map { |n, t| write(n, t) }
    expect(converter.convert(files)).to all(have_attributes(changed?: false, problem: nil))
    pretend!
    expect { io.load(files[0]) }.to raise_error(io::LoadError, /is graph format #{graph}, older .*\(commit abc123def is the last that does\)/)
    expect { MB::Sound::Library::FileLoader.load(files[2], shelf: MB::Sound::Library.shelf(:user)) }.to raise_error(io::LoadError, /is library format #{library}.*abc123def/)

    done = converter.convert(files)
    expect(done.map(&:problem)).to eq([nil] * 4)
    expect(done.map(&:kind)).to eq(%i[graph set library graph])
    expect(done.map(&:same?)).to eq([true, true, false, true])
    expect(done.map(&:apart)).to match([-Float::INFINITY, -Float::INFINITY, nil, -Float::INFINITY]) # (a library file isn't played)
    done.zip(texts.values) do |r, was|
      expect(r.converted).to eq(was.sub("graph #{graph}", "graph #{graph + 1}").sub("library #{library}", "library #{library + 1}").sub('lp4(900)', 'lp4(900.hz)'))
    end
    done.zip(files) { |r, f| File.write(f, r.converted) }
    expect(io.load(files[0], inputs: { input: 220.hz.saw })).to be_a(MB::Sound::GraphNode)
    expect(converter.convert(files)).to all(have_attributes(changed?: false, problem: nil))
  end

  it 'says how far apart a step takes a sound, and what this mb-sound does not load' do
    text = "graph #{io::FORMAT}, name: \"g\"\n\n220.hz.saw.at(0.1)\n"
    files = [write('g.mbg.rb', text), write('h.mbg.rb', text.sub('0.1', '0.2'))]
    pretend!(steps: [step.new(graph: io::FORMAT, library: MB::Sound::Library::FORMAT, reader: 'abc123def', about: 'x', change: ->(t, _) { t.sub('at(0.1)', 'at(0.11)').sub('at(0.2)', 'att(0.2)') })])
    a, b = converter.convert(files)
    expect(a).to have_attributes(apart: be_within(0.1).of(-20), problem: nil)
    expect(b).to have_attributes(converted: nil, problem: /\Atoday's mb-sound doesn't load it: .*att/)
  end

  it 'asks for a step when a format rises, and for none where it only gained words' do
    expect(step.problems).to eq([])
    from, library = pretend!(steps: [])
    expect(step.problems).to match([/\Agraph format #{from} has no step to the next: add a GraphIO::Step/, /\Alibrary format #{library} has no step/])
    expect(step.oldest(:set)).to be <= from
    words = step.new(graph: from, library: library, reader: 'abc123def', about: 'a new word', change: nil)
    stub_const('MB::Sound::GraphIO::Step::LIST', [*step::LIST, words].freeze)
    expect(step.problems).to eq([])
    expect(io.load("graph #{from}\n220.hz.sine\n")).to be_a(MB::Sound::GraphNode)
    stub_const('MB::Sound::GraphIO::Step::LIST', [*step::LIST, words.with(graph: from + 1)].freeze)
    expect(step.problems).to include(/a step starts from graph format #{from + 1}, and no format follows it/)
  end

  it 'goes through several steps in order, a file of the second format through the last alone' do
    a = io::FORMAT
    list = [[a, 'one'], [a + 1, 'two']].map { |f, w| step.new(graph: f, library: nil, reader: w, about: w, change: ->(t, _) { "#{t}# #{w}\n" }) }
    stub_const('MB::Sound::GraphIO::FORMATS', { **io::FORMATS, (a + 1) => :one, (a + 2) => :two })
    stub_const('MB::Sound::GraphIO::FORMAT', a + 2)
    stub_const('MB::Sound::GraphIO::Step::LIST', [*step::LIST, *list])
    expect(step.problems).to eq([])
    expect(step.bring("graph #{a}\n1\n", :graph, a)).to eq("graph #{a + 2}\n1\n# one\n# two\n")
    expect(step.bring("graph #{a + 1}\n1\n", :set, a + 1)).to eq("graph #{a + 2}\n1\n# two\n")
    expect([step.oldest(:graph), step.oldest(:library)]).to eq([a + 2, MB::Sound::Library::FORMAT])
    expect([a, a + 1, a - 1].map { |f| step.reader(:graph, f) }).to eq(['one', 'two', step::LIST[-3]&.reader || io::LAST_READER])
  end
end
