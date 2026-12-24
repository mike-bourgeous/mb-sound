# A player's words in the names of the numbers inside a sound (his K104,
# 2026-12-23): `filter`, where the code had made a name of its class
# (:"pad/sample_wrapper/cutoff").  The fixtures are sets of format 42, saved by
# the build he played, each with inner numbers turned, a cable, a link, a
# controller, and a scene by the old names (spec/fixtures/graph_io/format42).
RSpec.describe(MB::Sound::Session::Container::PlayerWords, :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }
  def track(s, inst) = run(s) { track(:x, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.public_send(inst)) }
  def names(s) = s.container?(:x).paths.map(&:to_s)
  def fixture(name) = File.read(File.expand_path("../../../../fixtures/graph_io/format42/#{name}.mbg.rb", __dir__))

  it 'calls a filter on a stereo sound filter, and keeps every other name where it was' do
    s = session
    track(s, :ambient_harp)
    c = s.container?(:x)
    was = names(s).grep(%r{\Afilter(\[\d+\])?/quality\z}).to_h { |p| [p, c.old_path(p)] }
    expect(was).to eq('filter/quality' => 'filter/quality', 'filter[1]/quality' => 'filter[1]/quality', 'filter[2]/quality' => 'filter[2]/quality', 'filter[3]/quality' => 'sample_wrapper/quality')
    expect(names(s).uniq.length).to eq(names(s).length)
  end

  it 'reads an old name in a scene and a section, as a take has them' do
    s = session
    track(s, :dnb_reese)
    run(s) do
      bg :x, on: :now
      scene :late, x: { 'sample_wrapper/quality': 2.5 }
      section :a, 1, 'x/sample_wrapper/quality': 1.5
      go :late, on: :now
    end
    3.times { s.process_buffer }
    k = s.knob_named(:'x/filter/quality')
    expect(k.target || k.value).to eq(2.5)
  end

  it 'reads an old name in a line, a section, a `with`, and a snapshot, by its ending too' do
    s = session
    track(s, :dnb_reese)
    k = s.knob_named(:'x/filter/quality')
    run(s) { turn :'x/sample_wrapper/quality', 2.5 }
    s.process_buffer
    expect(k.target || k.value).to eq(2.5)
    expect(s.param_knob(:'x/sample_wrapper/quality')).to equal(k)
    expect(s.path_knobs(:'x/sample_wrapper')).to include(:'x/filter/quality')
    run(s) { snap :'x/sample_wrapper', :here }
    s.process_buffer
    expect(s.snapshots[:here].keys).to include(:'x/filter/quality')
    expect { s.param_knob(:'x/shaper/cutoff') }.to raise_error(ArgumentError, /no parameter/)
    run(s) { track(:x, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.dnb_reese.with('sample_wrapper[1]': { quality: 1.5 })) }
    c = s.container?(:x)
    expect(s.knob_named(:"x/#{c.current('sample_wrapper[1]/quality')}").value).to eq(1.5)
  end

  %w[tr909 window_rain].each do |name|
    it "loads a set of format 42 (#{name}) with every line on the number it was for, and saves it by the new names" do
      s = session
      text = fixture(name)
      run(s) { MB::Sound::GraphIO.load(text, session: s) }
      c = s.container?(:x)
      expect(c.mismatches).to eq([])
      lines = text.scan(/^knob :"x\/([^"]+)".*?\.at\(([-\d.e]+)/)
      expect(lines.map(&:first).grep(described_class::ANY)).not_to be_empty
      lines.each { |path, v| expect(s.param_knob(:"x/#{c.current(path) || path}").value).to be_within(1e-6 * v.to_f.abs + 1e-9).of(v.to_f), path }
      saved = run(s) { MB::Sound::GraphIO.dump(s.arrangement) }
      expect(saved).to match(/^graph #{MB::Sound::GraphIO::FORMAT},/)
      # (what `with` was given too)
      expect(saved.lines.grep(%r{sample_wrapper|shaper})).to eq([])
      again = session
      run(again) { MB::Sound::GraphIO.load(saved, session: again) }
      expect(again.container?(:x).entries.transform_values { |e| e.knob&.value }).to eq(c.entries.transform_values { |e| e.knob&.value })
    end
  end
end
