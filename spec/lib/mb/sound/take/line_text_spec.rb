# What a take's file does with the text of a line, and a line that can't
# load what it names (takes-keep-1).
RSpec.describe(MB::Sound::Take, 'lines') do
  let(:session) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:take) { MB::Sound::Take.new(session: session) }
  after { session.close; MB::Sound.rewind }

  def reads_back(text)
    MB::Sound::Take.read(text).lines
  end

  it 'reads back lines with heredocs, words that end one, backslashes, and indentation as they were typed' do
    codes = [
      "x = <<~RUBY\n  C4\nRUBY",
      "y = <<~'RUBY_'\n  C4 \\\n    RUBY\n  D4\nRUBY_\nRUBY = 3",
      "z = \"a\\tb\\\\\#{1}\"\n\n  z.to_s",
      "  w = 'one\n  two\n    three'",
      "v = <<-RUBY\n\tC4\n  RUBY",
    ]
    codes.each { |c| MB::Sound::Session.with_context(session: session) { take.line(c, MB::Sound::Take.console_binding) } }
    text = take.to_ruby
    expect(RubyVM::InstructionSequence.compile(text)).to be_truthy
    expect(reads_back(text).map(&:chomp)).to eq(codes.map(&:lstrip))
  end

  def replay_of(*codes)
    MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: 0, fade_out: 0, rng: nil, ends: 1/2r, seconds: 1, versions: MB::Sound::Take::Versions.current(dirty: false)) do |r|
      codes.each_with_index { |c, i| r.line Rational(i, 8), (c.start_with?('bg') ? [Rational(i, 8)] : []), c }
    end
  end

  it 'goes on after a line whose load, require, or syntax failed, as the console did' do
    heard = nil
    expect {
      replay_of("load 'nope_takes_keep.rb'", 'eval("1 +")', 'raise NotImplementedError, "no"', 'bg :a, 0.25.constant')
        .render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, tail: 0) { |mix| heard = mix[0][-1] }
    }.to output(/Take line 1 raised LoadError.*Take line 2 raised SyntaxError.*Take line 3 raised NotImplementedError/m).to_stderr
    expect(heard).to be_within(1e-6).of(0.25)
  end

  it 'says why when the thread that renders ends with a ScriptError (it died without a word to whoever waited)' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: :virtual), channels: 2, buffer_size: 800)
    allow(s).to receive(:process_buffer).and_raise(LoadError, 'cannot load such file')
    expect {
      s.add(0.1.constant)
      wait_until!('the render thread to end') { s.render_error }
    }.to output(/Background session stopped with an error: LoadError/).to_stderr
  ensure
    s&.close
  end

  it 'goes on after a scheduled block that could not load a file' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false)
    s.add(0.1.constant)
    s.schedule(1/16r) { load 'nope_takes_keep.rb' }
    expect { 20.times { s.process_buffer } }.to output(/Scheduled block for .* raised LoadError/).to_stderr
  ensure
    s&.close
  end
end
