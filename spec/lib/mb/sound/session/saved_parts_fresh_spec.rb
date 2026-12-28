require 'open3'

# A sound with one numbered part turned (`squeeze/split[0]/frequency`), saved,
# and loaded in a process that has built nothing.  A name that a load knows only
# because something was built first loads in the process that saved it and not in
# the next one: "names split, which the sound doesn't have" (fixes-1228).
RSpec.describe('numbered parts of a saved sound, loaded in a fresh process') do
  root = File.expand_path('../../../../..', __dir__)

  # Loads each file in a child of its own of a process that only loaded
  # mb-sound, and prints what each said.
  loader = <<~'LOAD'
    require 'json'
    require 'mb-sound'
    require 'mb/sound/dsl'
    said = ARGV.to_h { |f|
      r, w = IO.pipe
      pid = fork {
        $stderr.reopen(File::NULL)
        $stdout.reopen(File::NULL)
        begin
          s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true)
          MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.load(File.read(f), session: s) }
          3.times { s.process_buffer }
          w.print 'loads'
        rescue StandardError => e
          w.print e.message
        end
        w.close
        exit!
      }
      w.close
      m = r.read
      Process.wait(pid)
      [File.basename(f, '.txt'), m]
    }
    puts JSON.dump(said)
  LOAD

  after { MB::Sound.rewind }

  def session(entry)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true)
    MB::Sound::Session.with_context(session: s) do
      effect = entry.kind == :effect
      MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C2, MB::Sound::E3).n8.loop.named(:riff), effect ? MB::Sound::L.inst.sine_sub : entry)
      MB::Sound.fx(:x, entry) if effect
      MB::Sound.bg(:x, on: :now)
    end
    3.times { s.process_buffer }
    s
  end

  # One path of each numbered word of the entry's (the first member and another
  # apart, since only the first can be written without its number).
  def parts(entry)
    s = session(entry)
    s.container?(:x).entries.select { |p, e| p.to_s.match?(/\[\d+\]/) && e.knob }.keys.map(&:to_s)
      .group_by { |p| p.scan(/([a-z_]\w*)\[(\d+)\]/i).map { |w, i| [w, i == '0'] } }.values.map(&:first)
  ensure
    s&.close
  end

  # The document of a set where path +path+ of +entry+ was turned, or nil where
  # it has nowhere to go.
  def turned(entry, path)
    s = session(entry)
    k = s.param_knob(:"x/#{path}") || s.knob_named(:"x/#{path}")
    v = k.latest_value
    to = v.is_a?(Numeric) ? [v * 0.8, v * 1.2 + 0.01, k.range.begin].find { |t| t != v && k.range.cover?(t) } : (k.range.to_a - [v]).first
    return nil if to.nil?
    MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"x/#{path}", to, smooth: 0) }
    3.times { s.process_buffer }
    MB::Sound::GraphIO.dump(s.arrangement, name: 'parts')
  ensure
    s&.close
  end

  define_method(:load_fresh) do |documents|
    files = documents.map { |name, text| tmp_path("#{name.tr('/', '~')}.txt").tap { |f| File.write(f, text) } }
    script = tmp_path('load.rb')
    File.write(script, loader)
    text, status = Open3.capture2(RbConfig.ruby, '-r', 'bundler/setup', "-I#{root}/lib", script, *files, chdir: root, err: File::NULL)
    raise "#{status}: #{text}" unless status.success?
    JSON.parse(text.lines.last)
  end

  it 'loads the first part of a list, turned alone' do
    entries = MB::Sound::L.inst
    documents = { 'split' => [entries.dnb_neuro, 'squeeze/split[0]/frequency'], 'edge' => [entries.foghorn, 'bands/edge[0]/frequency'], 'band' => [entries.foghorn, 'peq/band[0]/frequency'] }
      .transform_values { |entry, path| turned(entry, path) }
    documents.each { |word, text| expect(text).to match(/with\(.*"#{word}\[0\]"/) }
    expect(load_fresh(documents).values).to all(eq('loads'))
  end

  it 'knows the words of the lists before any is built' do
    words = JSON.parse(Open3.capture2(RbConfig.ruby, '-r', 'bundler/setup', "-I#{root}/lib", '-r', 'json', '-r', 'mb-sound', '-e', 'puts JSON.dump(MB::Sound::GraphNode::Declared.family_words.to_a)', chdir: root).first.lines.last)
    expect(words).to include('split', 'edge', 'tap')
  end

  rows = MB::Sound::Library.index.entries.select { |e| %i[instrument kit effect].include?(e.kind) && e.shelf.shipped? && e.builder && e.family != :sq80 && !e.name.start_with?('sq80') }.uniq(&:head_path)
  SweepSample.rows(rows, daily: 0, full: 5) do |entry, _i, tier|
    it "#{entry.head_path}: each kind of numbered part", **tier do
      begin
        paths = parts(entry)
      rescue MB::Sound::Arrangement::PatchCheck::PatchError
        skip "#{entry.head_path} plays drum voices a note clip can't reach"
      end
      next if paths.empty?
      documents = paths.to_h { |p| [p, turned(entry, p)] }.compact
      expect(load_fresh(documents).reject { |_, m| m == 'loads' }).to eq({})
    end
  end
end
