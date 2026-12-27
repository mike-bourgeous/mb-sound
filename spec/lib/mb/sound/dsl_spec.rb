require 'open3'
require 'rbconfig'

# The top-level DSL (lib/mb/sound/dsl.rb) changes the process's top level, so
# every case runs a song file as a real process (never required here: specs'
# top-level blocks would then resolve C4 and friends).
RSpec.describe('mb/sound/dsl') do
  let(:lib) { File.expand_path('../../../../lib', __dir__) }

  # Runs Ruby +code+ as a file in a temporary directory, returning
  # [stdout + stderr, status].
  def run_song(code, name: 'song.rb', args: [])
    path = tmp_path(name)
    File.write(path, code)
    Open3.capture2e({ 'OUTPUT_TYPE' => 'null' }, RbConfig.ruby, '-I', lib, path, *args, chdir: File.dirname(path))
  end

  it 'gives a plain song file the console commands and constants, waiting for the background session at its end' do
    out, status = run_song(<<~RUBY)
      # (registered before the DSL's wait: runs after it)
      at_exit { puts "frames \#{$frames}" }

      require 'mb/sound/dsl'

      $frames = 0
      bpm 150
      bg :bass, seq(A1, R, C2, E2).n16.loop.synth(voices: 1) { |v| v.hz.saw.lp4(800) * v.amp_env }.until(0.25)
      MB::Sound::Session.current.add_tap { |mix| $frames += mix[0].length }
      puts [C4.class, R.equal?(MB::Sound::R), Session.name, respond_to?(:play), Object.respond_to?(:bg)].inspect

      # Other classes and modules are unchanged
      class Foo
        def self.note = C4
        def bg = :mine
      end
      begin
        Foo.note
      rescue NameError => e
        puts "class: \#{e.class}"
      end
      module Bar
        def self.x = C4
      end
      begin
        Bar.x
      rescue NameError => e
        puts "module: \#{e.class}"
      end
      puts "foo bg: \#{Foo.new.bg}"
      puts "object: \#{Object.new.respond_to?(:seq)}"
      puts "note: \#{Ab3.number} \#{Object.const_defined?(:C4)}"

      # Commands added later are forwarded
      module MB::Sound::LaterMethods
        def later_command(x, y: 2) = x + y
      end
      MB::Sound.extend(MB::Sound::LaterMethods)
      puts "later: \#{later_command(1, y: 3)} \#{respond_to?(:later_command)}"
    RUBY

    expect(status).to be_success, out
    expect(out).to include('[MB::Sound::Note, true, "MB::Sound::Session", true, false]')
    expect(out).to include('class: NameError', 'module: NameError', 'foo bg: mine', 'object: false')
    expect(out).to include('later: 4 true', 'note: 56 false')
    # The 0.25 s part and its quiet second (QuietRun::QUIET_SECONDS)
    # played before the program ended
    expect(Integer(out[/frames (\d+)/, 1])).to be >= 1.25 * 48000
  end

  it "lets a file's own helper win over the command of its name, and says so once" do
    helper = tmp_path('helper.rb')
    File.write(helper, "def spectrum(x) = \"spectrum \#{x}\"\n")
    out, status = run_song(<<~RUBY)
      require_relative 'helper'
      require 'mb/sound/dsl'

      puts "before: \#{bar(2)}"
      def tune(a, b) = a + b
      def play(x) = "played \#{x}"
      def tune(a, b) = a * b
      def bpm(x = nil) = x ? super(x * 2) : super()
      def bar = :mine
      def my_own(x) = x + 1
      def self.key(a, b) = a + b
      class Reel
        def snap(x) = x
      end

      def chord_of(x) = key(x, 2) + my_own(3)
      puts "own: \#{chord_of(1)} \#{tune(3, 4)} \#{[1].map { |x| play(x) }[0]} \#{spectrum(2)} \#{bar}"
      bpm 60
      puts "ours: \#{bpm} \#{MB::Sound.bpm} \#{MB::Sound.bar(3)}"

      # (the library calls its own, and one it gains later doesn't win)
      def later_word = :mine
      module MB::Sound::LaterMethods
        def later_word = :ours
        def another_word = :ours
      end
      MB::Sound.extend(MB::Sound::LaterMethods)
      puts "later: \#{another_word} \#{later_word}"
    RUBY
    expect(status).to be_success, out
    expect_script_warnings(/is also a word of mb-sound's/)
    expect(out.lines.grep(/word of mb-sound's/)).to eq([
      ['helper.rb:1', :spectrum], ['song.rb:5', :tune], ['song.rb:6', :play], ['song.rb:8', :bpm], ['song.rb:9', :bar], ['song.rb:22', :later_word],
    ].map { |at, name|
      "#{at}: `#{name}` is also a word of mb-sound's; from here on it is yours (mb-sound's: `MB::Sound.#{name}`, or `super` inside yours)\n"
    })
    expect(out).to include("before: bar(2)\n", "own: 7 12 played 1 spectrum 2 mine\n", "later: ours mine\n").and match(/^ours: 120(\.0)? 120(\.0)? bar\(3\)$/)
  end

  # (the review of carols-answers-1: a top-level def is a private method of
  # every object, so `def grid(...)` in a song broke `genre :techno`, whose
  # block calls grid on its builder)
  it "keeps the library's own blocks on its own words, whatever a song defines, and gives a song's block the song's" do
    report = <<~'RUBY'
      require 'digest'
      MB::Sound::Genre.names.each { |g| puts "#{g} #{Digest::SHA1.hexdigest(MB::Sound.genre(g).to_ruby)}" }
      MB::Sound.genre(:techno).setup
      puts "tracks #{MB::Sound::Session.current.arrangement.tracks.keys.sort.inspect}"
      kits = MB::Sound::Library.index.entries.select { |e| e.kind == :kit } - %i[acoustic jazz hand_percussion gm].map { |k| MB::Sound::L.kit.public_send(k) } # (those need a SoundFont)
      kits.each { |k| puts "#{k.name} #{k.call(MB::Sound.grid(16, kick: 'x...').loop).class}" }
      MB::Sound::DSL.wait_at_exit = false
    RUBY
    ours, status = run_song("require 'mb/sound/dsl'\n#{report}")
    expect(status).to be_success, ours
    expect(ours).to include('techno ', 'dnb ', 'tr808 MB::Sound::Drums::Kit')

    out, status = run_song(<<~'RUBY' + report + <<~'REST')
      require 'mb/sound/dsl'
      MB::Sound::DSL.commands.each { |name| eval("def #{name}(*, **) = raise('the song has its own #{name}')", binding, __FILE__, 2) }
    RUBY
      begin
        MB::Sound.kit(MB::Sound.seq(MB::Sound::C2).n4) { voice(:x) { |h| h.sine }; tween([0, 1], 1) }
      rescue RuntimeError => e
        puts "his block: #{e.message}"
      end

      # (his def gone, the word is ours again; and another def of it works)
      undef tween
      puts "undef: #{tween([0, 1]).class}"
      def tween(x) = "mine #{x}"
      puts tween(3)
      singleton_class.send(:remove_method, :tween)
      def tween(x) = "mine again #{x}"
      puts tween(4)
    REST
    expect_script_warnings(/is also a word of mb-sound's/)
    said = out.lines.grep_v(/word of mb-sound's/).join
    expect(status).to be_success, said
    expect(said).to eq("#{ours}his block: the song has its own tween\nundef: MB::Sound::Sequence::Tween\nmine 3\nmine again 4\n")
  end

  it "doesn't wait again after an explicit wait, and ends right away on an exception" do
    out, status = run_song(<<~RUBY)
      require 'mb-sound/dsl'

      MB::Sound::DSL::ExitWait.singleton_class.prepend(Module.new {
        def close = super.tap { |w| puts "exit wait \#{w}" }
      })

      bg :tone, 220.hz.saw.at(-20.db).until(0.05)
      wait
      puts "waited"
    RUBY
    expect(status).to be_success, out
    expect(out).to include("waited\nexit wait false")

    t = MB::U.clock_now
    out, status = run_song(<<~RUBY)
      require 'mb/sound/dsl'
      bg :tone, 220.hz.saw.at(-20.db)
      raise 'oops'
    RUBY
    expect(status).not_to be_success
    expect(out).to include('oops')
    expect(MB::U.clock_now - t).to be < 30 # (a forever tone: the wait would never end)
  end

  it 'warns at the end when looping clips will play until Ctrl-C' do
    out, status = run_song(<<~RUBY)
      require 'mb/sound/dsl'
      # (the exit's wait returns at once here: the loop would never end)
      MB::Sound.singleton_class.prepend(Module.new { def wait(...) = puts('waited') })

      bpm 140
      bg :hat, tr909(grid(16, hat: 'x.x.x.x.').loop)
      bg :bass, seq(A1, C2).n8.loop.synth(voices: 1) { |v| v.hz.saw * v.amp_env }
      bg :lead, seq(A3, C4).n8.loop.synth(voices: 1) { |v| v.hz.saw * v.amp_env }.until(2.bars)
      bg :once, seq(A3, C4).n8.synth(voices: 1) { |v| v.hz.saw * v.amp_env }
    RUBY
    expect(status).to be_success, out
    expect(out).to include('song.rb: :hat, :bass play looping clips, so this plays until Ctrl-C')
    expect(out).to include('stop :hat, at: bar(9)')
    expect(out).to include('waited')
    expect(out).not_to include(':lead')
    expect_script_warnings(/play looping clips, so this plays until Ctrl-C/)

    out, status = run_song(<<~RUBY)
      require 'mb/sound/dsl'
      bg :lead, seq(A3, C4).n32.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.001, 0.01, 0.5, 0.01) }
    RUBY
    expect(status).to be_success, out
    expect(out).not_to include('Ctrl-C')
  end

  it 'runs a script helper at the top level' do
    out, status = run_song(<<~RUBY, name: 'helper_song.rb', args: %w[-o out.flac])
      require 'mb/sound/dsl'

      song_script(bars: 1) do |p|
        bpm 140
        track :bass, seq(A1, R, C2, E2).n8.loop do |clip|
          clip.synth(voices: 1) { |v| v.hz.saw.lp4(900) * v.amp_env }
        end
        scene :a, bass: :on
        flow { a 1 }
        start
      end
    RUBY
    expect(status).to be_success, out
    data = MB::Sound.read(File.join(File.dirname(tmp_path('helper_song.rb')), 'out.flac'))
    expect(data[0].abs.max).to be > 0.01
  end

  # (fixes-21: a persona's song files printed Ruby's backtrace through
  # mb-sound's internals, 55 lines with the message on the first; the
  # maintainer, 2026-12-02: "Default to traces ..., but hide trace by
  # default in persona sessions", so persona rooms set MB_SOUND_SHORT_ERRORS)
  it 'prints an error ending the song file as Ruby does, or short with MB_SOUND_SHORT_ERRORS=1 unless MB_SOUND_TRACE=1' do
    run = ->(code, name, env = {}) {
      path = tmp_path(name)
      File.write(path, code)
      Open3.capture2e({ 'OUTPUT_TYPE' => 'null', 'MB_SOUND_SHORT_ERRORS' => nil, 'MB_SOUND_TRACE' => nil }.merge(env), RbConfig.ruby, '-I', lib, path, chdir: File.dirname(path))
    }
    deliberate = <<~RUBY
      require 'mb/sound/dsl'
      rec = MB::Sound::Sample.new(Numo::SFloat.new(4800).fill(0.1))
      rec.looped(0.35..0.95)
    RUBY
    out, status = run.(deliberate, 'loop_song.rb')
    expect(status.exitstatus).to eq(1)
    expect(out).to include('sample.rb:', '(ArgumentError)', 'loop_song.rb:3') # (Ruby's trace, by default)

    out, status = run.(deliberate, 'loop_short.rb', 'MB_SOUND_SHORT_ERRORS' => '1')
    expect(status.exitstatus).to eq(1)
    expect(out.lines.length).to eq(1), out
    expect(out).to start_with('loop_short.rb:3: ArgumentError: The loop must be inside the sample')

    bug = <<~RUBY
      require 'mb/sound/dsl'
      MB::Sound::GraphNode::Mixer.new([[1.constant, :oops]]).sample(10)
    RUBY
    out, status = run.(bug, 'bug_song.rb', 'MB_SOUND_SHORT_ERRORS' => '1')
    expect(status.exitstatus).to eq(1)
    expect(out.lines.first).to start_with('bug_song.rb:2: TypeError:')
    expect(out).to match(/raised inside mb-sound: \d+ lines of trace left out; MB_SOUND_TRACE=1 prints them/)
    expect(out).not_to include('buffer_helper.rb')

    out, status = run.(bug, 'bug_trace.rb', 'MB_SOUND_SHORT_ERRORS' => '1', 'MB_SOUND_TRACE' => '1')
    expect(status.exitstatus).to eq(1)
    expect(out).to include('buffer_helper.rb', '(TypeError)')

    # bin/ scripts on the script helpers take the same switch
    helper = "require 'mb/sound'\nMB::Sound.script(args: 0) { |_a, _p| MB::Sound::Sample.new(Numo::SFloat.new(4800).fill(0.1)).looped(0.35..0.95) }\n"
    out, status = run.(helper, 'helper_err.rb', 'MB_SOUND_SHORT_ERRORS' => '1')
    expect(status.exitstatus).to eq(1)
    expect(out).to start_with('helper_err.rb:2: ArgumentError: The loop must be inside the sample')
    expect(run.(helper, 'helper_trace.rb')[0]).to include('(ArgumentError)', 'sample.rb:')
  end
end
