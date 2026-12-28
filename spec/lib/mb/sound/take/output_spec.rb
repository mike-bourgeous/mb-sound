# What the console printed during a take (take-output-1): Take::Output keeps
# it, Take#save_debug writes it as comments, and Take#save stays as it was.
#
# Output hooks the IOs it is given (files standing in for $stdout and
# $stderr here), Warning.warn, and Pry's prompt; .uninstall! in `after`
# leaves the Warning and Pry hooks inert for the rest of the process.
RSpec.describe(MB::Sound::Take::Output) do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:session) { MB::Sound::Session.new(master_gain: 0.5, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: transport, channels: 2, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:take) { MB::Sound::Take.new(session: session) }
  let(:out) { File.open(tmp_path('stdout.txt'), 'w') }
  let(:err) { File.open(tmp_path('stderr.txt'), 'w') }
  let(:binding_) { MB::Sound::Take.console_binding }

  before do
    allow(MB::Sound::Take).to receive(:active).and_return(take)
    described_class.install!([out, err])
  end

  after do
    take.end_line # (an example may stop with its last line still running; take_line_guard.rb)
    described_class.uninstall!
    out.close
    err.close
    session.close
  end

  # A console line as bin/sound.rb runs it: the take's line, then Pry's
  # result line (and what the block prints), then the next prompt
  # (Output.idle).
  def console_line(code, result: true)
    v = MB::Sound::Session.with_context(session: session) { take.line(code, binding_) }
    out.puts "=> #{v.inspect}" if result
    yield if block_given?
    described_class.idle
    v
  end

  # Starts the timeline (a scene with a constant track, from now).
  def start_timeline
    console_line('track :pad, 0.1.constant')
    console_line('scene :a, pad: :on')
    console_line('go :a, at: :now')
  end

  def texts(line: :any)
    entries, _ = take.printed
    entries = entries.select { |e| line == :any || e.line == line }
    entries.map(&:text)
  end

  it 'keeps a line its output and result, and nothing the console thread prints at the prompt' do
    binding_.local_variable_set(:o, out)
    console_line("o.puts 'hello'; o.print 'a', 'b'; o.print \"c\\n\"; 6 * 7")
    out.write("sound.rb [2] MB::Sound(0) > ") # (Reline's prompt and echo)
    out.write("typed\n")
    id = take.lines.last.id
    expect(texts(line: id)).to eq(['hello', 'abc', '=> 42'])
    expect(texts).to eq(['hello', 'abc', '=> 42'])
  end

  it 'keeps what other threads print between lines, at the timeline position, and places it between the lines' do
    start_timeline
    console_line('1 + 1')
    5.times { session.process_buffer }
    Thread.new { err.puts 'Audio out: a notice' }.join
    console_line('2 + 2')
    entries, _ = take.printed
    notice = entries.find { |e| e.text == 'Audio out: a notice' }
    expect(notice.line).to be_nil
    expect(notice.pos).to eq(session.transport_record[:pos])
    expect(notice.pos).to be > 0
    expect(notice.epoch).to eq(0)

    text = take.to_ruby(printed: true)
    expect(text).to include("  # printed at #{MB::Sound::RubyValue.to_ruby(notice.pos)}: Audio out: a notice\n")
    expect(text.index('Audio out: a notice')).to be_between(text.index('1 + 1'), text.index('2 + 2'))
    expect(text).to match(/    1 \+ 1\n  RUBY\n  # typed at \d+\.\d\d s\n  # took (<1|\d+) ms\n  # printed: => 2\n/)
  end

  it 'removes escapes, carriage-return redraws, and control characters, and joins lines written in pieces' do
    console_line('nil', result: false) do
      out.write("\e[1;31mred\e[0m \e]8;;http://x\e\\link\e]8;;\e\\ \e[2K\e7done\e8\n")
      out.write("render 1\rrender 2\rrender 3")
      out.write("\n")
      out.write("tab\there\x07\n")
      out.write("par")
      out.write("tial") # (the line ends at the prompt: its unfinished line is kept)
    end
    id = take.lines.last.id
    out.write("\xff\xfe bytes\n".b) # (at the prompt: not kept)
    expect(texts(line: id)).to eq(['red link done', 'render 3', 'tab  here', 'partial'])
    expect(described_class.clean("\xffok".b)).to eq('?ok')
    expect(described_class.clean('x' * 400)).to eq("#{'x' * described_class::WIDTH}…")
    expect(described_class.clean("\e[2J\e[H")).to eq('')
  end

  it 'keeps at most LINE_LIMIT lines a console line, BETWEEN_LIMIT between lines, and LIMIT a take, counting the rest' do
    stub_const('MB::Sound::Take::Output::LINE_LIMIT', 3)
    stub_const('MB::Sound::Take::Output::BETWEEN_LIMIT', 2)
    console_line('nil', result: false) { 7.times { |i| out.puts "line #{i}" } }
    Thread.new { 5.times { |i| out.puts "thread #{i}" } }.join
    text = take.to_ruby(printed: true)
    expect(text).to include("  # printed: line 0\n  # printed: line 1\n  # printed: line 2\n  # printed: (4 more lines)\n")
    expect(text).to match(/# printed at 0r: thread 0\n  # printed at 0r: thread 1\n  # printed: \(3 more lines\)\n/)

    stub_const('MB::Sound::Take::Output::LIMIT', 4)
    console_line('nil', result: false) { 3.times { |i| out.puts "more #{i}" } } # (a new line: the between count starts again)
    entries, dropped = take.printed
    expect(entries.length).to eq(4)
    expect(dropped).to eq(4) # (5 kept before, 3 more, 4 left)
    expect(take.to_ruby(printed: true)).to include('# (the oldest 4 printed lines were dropped: a take keeps 4)')
  end

  it 'keeps a warning once, and nothing printed inside .quiet' do
    console_line('nil', result: false) do
      expect { warn 'careful' }.to output("careful\n").to_stderr
      described_class.quiet { out.puts 'a frame' }
      described_class.note('a message pane line')
    end
    expect(texts).to eq(['careful', 'a message pane line'])
  end

  # take-channel-counts-1: a monitor's failure printed at the prompt and
  # added to the UI's messages showed twice in the maintainer's take
  it 'keeps a line printed at the prompt and added to the UI messages once' do
    allow(MB::Sound::UI).to receive(:screen).and_return(Object.new)
    console_line('nil', result: false) do
      old = $stdout
      $stdout = out
      begin
        session.arrangement.send(:to_prompt, 'Track :pad cannot monitor live MIDI (an example)')
      ensure
        $stdout = old
      end
      MB::Sound::UI.messages.add('a message pane line')
    end
    expect(texts).to eq(['Track :pad cannot monitor live MIDI (an example)', 'a message pane line'])
    expect(MB::Sound::UI.messages.total).to eq(2)
  ensure
    MB::Sound::UI.messages.clear
  end

  it 'hooks an IO again after IO#reopen drops its singleton class (the tiles adopting the console)' do
    other = File.open(tmp_path('pty.txt'), 'w')
    out.reopen(other)
    expect(out.singleton_class.include?(described_class::Capture)).to eq(false)
    console_line('nil', result: false) { out.puts 'after reopen' }
    expect(texts).to eq(['after reopen'])
  ensure
    other&.close
  end

  it 'leaves the replay unchanged: save_debug writes the same script with comments, save leaves them out' do
    console_line('track :pad, 0.1.constant') { out.puts 'loud output' }
    console_line('scene :a, pad: :on')
    console_line('go :a, at: :now')
    10.times { session.process_buffer }
    Thread.new { out.puts 'between' }.join
    console_line('players') # (foreground: a comment, its output under it)

    allow(MB::Sound::Take).to receive(:tmp_dir).and_return(tmp_path('takes'))
    debug_path = nil
    expect { debug_path = take.save_debug(:tmp, 'a bug') }.to output(/Saved the take with \d+ printed lines \(a bug\) to/).to_stdout
    plain_path = nil
    expect { plain_path = take.save(tmp_path('plain.rb'), 'a bug') }.to output(/Saved the take \(a bug\) to/).to_stdout
    debug = File.read(debug_path)
    plain = File.read(plain_path)
    expect(debug).to eq(take.to_ruby(note: 'a bug', printed: true))
    expect(plain).to eq(take.to_ruby(note: 'a bug'))
    expect(plain).not_to include('# printed')
    expect(debug).to match(/  # skipped \(foreground\): players\n  # typed at \d+\.\d\d s\n  # took (<1|\d+) ms\n  # printed: => /)
    expect(debug).to match(/    track :pad, 0.1.constant\n  RUBY\n  # typed at \d+\.\d\d s\n  # took (<1|\d+) ms\n  # printed: => /)
    expect(plain).not_to include('# took')
    expect(debug).to include('  # printed at ')

    # Comments only: removing them gives the plain script back, which
    # Prism reads as the same program
    comments = /^  # (printed|typed at|took|raised|still running|Console output as comments|lines under the console line|lines other threads|began, in wall-clock|from its start|\(the oldest)/
    expect(debug.lines.grep_v(comments).join).to eq(plain)
    strip_locations = ->(src) { Prism.parse(src).value.inspect.gsub(/\(\d+,\d+\)-\(\d+,\d+\)/, '') }
    expect(strip_locations.(debug)).to eq(strip_locations.(plain))
  end

  # A console line's parts as bin/sound.rb's hooks call them, on a clock
  # the example moves: the line, its result printed, then the prompt.
  def timed_line(code, clock, eval_seconds, print_seconds)
    MB::Sound::Session.with_context(session: session) { take.begin_line(code) }
    clock[0] += eval_seconds
    take.end_line
    out.puts '=> nil'
    clock[0] += print_seconds
    described_class.idle
  end

  it "times each line from its start until the next prompt, and save_debug writes it (take-timing-1)" do
    clock = [100.0]
    allow(MB::U).to receive(:clock_now) { clock[0] }
    timed_line('sleep 0.3', clock, 1.5, 0.34) # (1.84 s: the result's printing counts)
    clock[0] += 30 # (typing the next line does not)
    timed_line('players', clock, 0.010, 0.002) # (foreground: skipped, timed too)
    MB::Sound::Session.with_context(session: session) { take.begin_line('take.save_debug :tmp') } # (still running)

    expect(take.lines.map(&:took)[0..1]).to match([be_within(1e-9).of(1.84), be_within(1e-9).of(0.012)])
    text = take.to_ruby(printed: true)
    typed = '  # typed at -?\d+\.\d\d s\n'
    expect(text).to match(/    sleep 0.3\n  RUBY\n#{typed}  # took 1.84 s\n  # printed: => nil\n/)
    expect(text).to match(/  # skipped \(foreground\): players\n#{typed}  # took 12 ms\n  # printed: => nil\n/)
    expect(text).to match(/  # skipped \(foreground\): take.save_debug :tmp\n#{typed}  # still running when saved\nend.main\(ARGV, __FILE__\)\n\z/)
    # (when each line began, from the take's start: 1.84 s + 30 s of
    # typing apart; the take began before the example's clock, so only
    # the difference is known, to the two decimals written)
    at = text.scan(/  # typed at (-?[\d.]+) s/).flatten.map(&:to_f)
    expect(at[1] - at[0]).to be_within(0.011).of(31.84)
    expect(at[2] - at[1]).to be_within(0.011).of(0.012)
    expect(take.to_ruby).not_to include('took', 'still running', 'typed at')

    # The line ends at its prompt: a later prompt changes nothing
    clock[0] += 5
    take.end_line
    described_class.idle
    expect(take.lines.last.took).to be_within(1e-9).of(5)
    described_class.idle
    expect(take.lines.last.took).to be_within(1e-9).of(5)
  end

  # ux-friction-12: the maintainer asked whether a debug take sees the
  # error a line raised; its trace was there as printed lines, cut after
  # LINE_LIMIT, and now a `# raised:` line names it and where it came from
  it "writes the error a line raised to the prompt as a debug take's `# raised:` line" do
    MB::Sound::Session.with_context(session: session) { take.begin_line('scale.note(D4)') }
    error = begin
      MB::Sound.scale(:minor, :a).note(MB::Sound::D4)
    rescue TypeError => e
      e
    end
    take.end_line
    described_class.raised(error) # (bin/sound.rb's exception handler)
    out.puts '#<TypeError: ...' # (its printed trace)
    described_class.idle
    console_line('1 + 1')

    expect(take.lines.first.raised).to match(%r{\ATypeError: can't convert MB::Sound::Note into Integer \(at lib/mb/sound/scale\.rb:\d+:in 'Kernel#Integer'\)\z})
    expect(take.lines.last.raised).to eq(nil)
    text = take.to_ruby(printed: true)
    expect(text).to match(/    scale.note\(D4\)\n  RUBY\n  # typed at \d+\.\d\d s\n  # took (<1|\d+) ms\n  # raised: TypeError: can't convert MB::Sound::Note into Integer \(at lib\/mb\/sound\/scale.rb:\d+:in 'Kernel#Integer'\)\n  # printed: #<TypeError/)
    expect(text.scan(/^  # raised: /).length).to eq(1)
    expect(take.to_ruby).not_to include('raised')

    # Only the console thread's running line keeps one; never raises
    Thread.new { described_class.raised(error) }.join
    expect { described_class.raised(Object.new) }.not_to raise_error
    expect(MB::Sound::Take.raised_text(RuntimeError.new(''))).to eq('RuntimeError')
    expect(MB::Sound::Take.raised_text(ArgumentError.new("two\nlines"))).to eq('ArgumentError: two')
  end

  it 'times a line run without Pry (Take#line) until its code returns' do
    clock = [0.0]
    allow(MB::U).to receive(:clock_now) { clock[0] }
    binding_.local_variable_set(:clock, clock)
    MB::Sound::Session.with_context(session: session) { take.line('clock[0] += 0.25', binding_) }
    clock[0] += 9 # (the prompt comes later: not counted)
    described_class.idle
    expect(take.lines.last.took).to eq(0.25)
  end

  it 'writes times in whole milliseconds under a second, seconds with two decimals above' do
    expect(MB::Sound::Take.took_text(nil)).to eq('still running when saved')
    expect(MB::Sound::Take.took_text(0.0004)).to eq('took <1 ms')
    expect(MB::Sound::Take.took_text(0.012)).to eq('took 12 ms')
    expect(MB::Sound::Take.took_text(0.9996)).to eq('took 1.00 s')
    expect(MB::Sound::Take.took_text(1.844)).to eq('took 1.84 s')
    expect(MB::Sound::Take.took_text(125.3)).to eq('took 125.30 s')
  end

  it 'leaves take.to_ruby as it was before take output (golden text)' do
    described_class.uninstall!
    MB::Sound.seed(3)
    t = MB::Sound::Take.new(session: session)
    t.start[:time] = '2026-12-06 12:00:00'
    lines = { 0 => ['track :pad, 0.1.constant', 'scene :a, pad: :on', 'go :a, at: :now'], 30 => ['players'], 60 => ['mute :pad, at: :bar'], 130 => ['unmute :pad'] }
    150.times do |i|
      lines.fetch(i, []).each { |c| MB::Sound::Session.with_context(session: session) { t.line(c, binding_) } }
      session.process_buffer
    end
    text = t.to_ruby(note: 'golden').gsub(MB::Sound::Internal.checkout_dir.to_s, '<checkout>').sub(/^  rng: .*\n  root_seed: 3,\n/, '').sub(/^  versions: .*\n/, '').sub("  hands: true,\n  named: true,\n  one_synth: true,\n", '')
    # (versions: differs per checkout; take/versions_spec.rb checks it.  hands:
    # is from 2026-12-22, session/sounds_spec.rb)
    # (made by master-ai's take.rb at eafe92cd4, before take output)
    expect(text).to eq(<<~'GOLDEN')
      #!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 ruby
      # Replay of a live mb-sound take started 2026-12-06 12:00:00: 6 console lines.
      # Note: golden
      # Each line runs again at the time it was typed, with every change it
      # made landing exactly where it landed live.
      #
      #     ruby this_file.rb -o take.flac     # renders it (-f overwrites)
      #     ruby this_file.rb                  # plays it
      #     ruby this_file.rb -o t.flac -b 367,368   # alternating buffer sizes
      ENV['BUNDLE_GEMFILE'] ||= "<checkout>/Gemfile"
      require 'bundler/setup'
      require 'mb-sound'

      MB::Sound::Take::Replay.new(
        bpm: 120,
        bar_length: 1r,
        meters: [],
        key: ["C", :major],
        master_gain: 0.5,
        master_gain_post: false,
        fade_in: nil,
        fade_out: nil,
        replace_declick: true,
        midi_one_based: true,
        drive_mode: :output,
        touching_strikes: true,
        reverb_makeup: true,
        echo_dry: 1,
        exact_points: true,
        typed_blocks: true,
        ends: 5/4r,
        seconds: 2.5,
      ) do |r|
        r.line 0r, [], <<~'RUBY'
          track :pad, 0.1.constant
        RUBY
        r.line 0r, [], <<~'RUBY'
          scene :a, pad: :on
        RUBY
        r.line 0r, [0r, 0r], <<~'RUBY'
          go :a, at: :now
        RUBY
        # skipped (foreground): players
        r.line 1/2r, [1r], <<~'RUBY'
          mute :pad, at: :bar
        RUBY
        r.line 13/12r, [13/12r], <<~'RUBY'
          unmute :pad
        RUBY
      end.main(ARGV, __FILE__)
    GOLDEN
  end
end
