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
    expect(text).to match(/    1 \+ 1\n  RUBY\n  # printed: => 2\n/)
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
    expect(debug).to include("  # skipped (foreground): players\n  # printed: => ")
    expect(debug).to include('  # printed at ')

    # Comments only: removing them gives the plain script back, which
    # Prism reads as the same program
    comments = /^  # (printed|Console output as comments|lines under the console line|lines other threads|\(the oldest)/
    expect(debug.lines.grep_v(comments).join).to eq(plain)
    strip_locations = ->(src) { Prism.parse(src).value.inspect.gsub(/\(\d+,\d+\)-\(\d+,\d+\)/, '') }
    expect(strip_locations.(debug)).to eq(strip_locations.(plain))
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
    text = t.to_ruby(note: 'golden').gsub(MB::Sound::Internal.checkout_dir.to_s, '<checkout>').sub(/^  rng: .*\n/, '')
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
