require 'pry'

# ux-friction-12: typing a line at `latency :low` made dropouts natively on
# macOS: the console's thread ran Reline's editing and Pry's highlighting
# without handing the GVL to the render thread.
RSpec.describe(MB::Sound::UI::ConsoleYield) do
  let(:gy) { MB::Sound::FastUI::GVLYield }

  after { MB::Sound::UI::Yielding.close }

  # A Pry input whose #readline (one argument, as Pry asks) records whether
  # the reading thread yields to the render thread, then returns +line+.
  def recording_input(line, seen)
    g = gy
    Object.new.tap { |o|
      o.define_singleton_method(:readline) { |_prompt|
        seen << g.yielders.include?(Thread.current)
        line
      }
    }
  end

  # One line read as Pry::REPL#read does (holding Pry's input lock).
  def read_line(repl)
    Pry::InputLock.for(:all).with_ownership { repl.send(:read_line, '> ') }
  end

  it 'makes the console thread yield to the render thread while a line is read, and not after' do
    expect(described_class.install!).to eq(true)
    expect(described_class.install!).to eq(true) # (once)
    expect(Pry::REPL.ancestors.count(described_class)).to eq(1)

    out = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    session = MB::Sound::Session.new(output: out, realtime: true)
    MB::Sound::Session.with_context(session: session) { MB::Sound.module_eval('bg :hum, 110.hz.at(-30.db)') }
    pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
    expect(wait_until { session.running? }).to eq(true)

    seen = []
    pry = Pry.new(input: recording_input("1 + 1\n", seen), output: StringIO.new, color: false, pager: false)
    repl = Pry::REPL.new(pry)
    line = MB::Sound::Session.with_context(session: session) { read_line(repl) }
    expect(line).to eq("1 + 1\n")
    expect(seen).to eq([true])
    expect(gy.yielders).not_to include(Thread.current)

    # (no render thread: the line is read as before)
    session.close
    seen.clear
    read_line(Pry::REPL.new(Pry.new(input: recording_input("2\n", seen), output: StringIO.new, color: false, pager: false)))
    expect(seen).to eq([false])
  ensure
    pump&.kill&.join
    session&.close
    MB::Sound.rewind
  end

  it 'evaluates lines yielding too (ConsoleYield::Evaluation), unless MB_SOUND_CONSOLE_YIELD=typing' do
    expect([{}, { 'MB_SOUND_CONSOLE_YIELD' => 'all' }].map { |e| described_class.evaluation?(e) }).to eq([true, true])
    expect(%w[typing 0].map { |v| described_class.evaluation?({ 'MB_SOUND_CONSOLE_YIELD' => v }) }).to eq([false, false])

    out = MB::Sound::NullOutput.new(channels: 2, sleep: :virtual, buffer_size: 256)
    session = MB::Sound::Session.new(output: out, realtime: true)
    MB::Sound::Session.with_context(session: session) { MB::Sound.module_eval('bg :hum, 110.hz.at(-30.db)') }
    pump = Thread.new { loop { out.consume(0.02); sleep 0.01 } }
    expect(wait_until { session.running? }).to eq(true)

    # (on one Pry's singleton class: the process's Pry stays as it is)
    pry = Pry.new(output: StringIO.new, color: false, pager: false, target: binding)
    pry.singleton_class.prepend(MB::Sound::UI::ConsoleYield::Evaluation)
    MB::Sound::Session.with_context(session: session) { pry.eval('$console_yield_seen = MB::Sound::FastUI::GVLYield.yielders.include?(Thread.current)') }
    expect($console_yield_seen).to eq(true)
    expect(gy.yielders).not_to include(Thread.current)
  ensure
    $console_yield_seen = nil
    pump&.kill&.join
    session&.close
    MB::Sound.rewind
  end

  it 'stays out with MB_SOUND_CONSOLE_YIELD=0' do
    expect(described_class.enabled?({ 'MB_SOUND_CONSOLE_YIELD' => '0' })).to eq(false)
    expect(described_class.enabled?({})).to eq(true)
    ENV['MB_SOUND_CONSOLE_YIELD'] = '0'
    expect(described_class.install!).to eq(false)
  ensure
    ENV.delete('MB_SOUND_CONSOLE_YIELD')
  end
end
