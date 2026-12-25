RSpec.describe MB::Sound::Stage::Show do
  let(:session) { MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_size: 800) }
  let(:board) { MB::Sound::Stage::Board.of(session) }
  let(:keys) { IO.pipe }
  let(:screen) { StringIO.new }

  after do
    MB::Sound::Stage::Deck.all.delete(:t)
    keys.each { |io| io.close unless io.closed? }
    session.close
    MB::Sound.rewind
  end

  def deck(&) = MB::Sound::Stage::Deck.new(:t, &)

  def show(of, **opts) = described_class.new(of, session, input: keys[0], output: screen, mode: :none, **opts)

  # Waits for a slide's lines to have run.
  def settle(show)
    show.instance_variable_get(:@run).join(10) or raise 'the slide is still running'
    2.times { session.process_buffer }
  end

  def three
    deck do
      slide(:a) { big :title, 'One'; wire :"title/x", 1.hz.lfo, 20 }
      slide(:b) { big :other, 'Two' }
      slide(:c) { big :title, 'Three' }
    end
  end

  it 'puts up what each slide says and nothing else, whichever way it is come to' do
    s = show(three)
    seen = [0, 1, 2, 1, 0].map { |i|
      s.go(i)
      settle(s)
      [board.elements.transform_values(&:text), session.knob_named(:"title/x")&.cables&.length]
    }
    one = [{ title: 'One' }, 1]
    two = [{ other: 'Two' }, nil]
    expect(seen).to eq([one, two, [{ title: 'Three' }, 0], two, one])
  end

  it 'reads keys and a clicker, holds at the ends, and lets no other key do anything' do
    s = show(three, from: :b)
    at = ->(k) { s.key(k); s.at }
    expect(at[:page_down]).to eq(2)
    expect(at[:right]).to eq(2)
    expect(at['x']).to eq(2)
    expect(at[:escape]).to eq(2)
    expect(at[:page_up]).to eq(1)
    expect(at[:home]).to eq(0)
    expect(at[:left]).to eq(0)
    settle(s)
    expect(s.frame(60, 12).to_text(:none).strip).not_to be_empty
    s.key('b')
    expect(s.frame(60, 12).to_text(:none).strip).to be_empty
    expect(at[' ']).to eq(0) # (first the slide again)
    expect(s.frame(60, 12).to_text(:none).strip).not_to be_empty
    expect(s.key('q')).to be(true)
  end

  it 'goes on after a slide that raised, or that never ends, and keeps errors off the slide' do
    stuck = Thread::Queue.new
    s = show(deck {
      slide(:bad) { big :title, 'Bad'; raise 'no such thing' }
      slide(:stuck) { stuck.pop; big :title, 'Late' }
      slide(:good) { big :title, 'Good' }
    })
    s.go(0)
    settle(s)
    expect(board.elements[:title].text).to eq('Bad')
    s.go(1)
    late = s.instance_variable_get(:@run)
    s.go(2)
    settle(s)
    stuck << 1
    late.join(10)
    expect(board.elements[:title].text).to eq('Good')
    expect(s.log.string).to match(/slide :bad: RuntimeError: no such thing .*show_spec/)
    expect(s.log.string).not_to include('Late')
  end

  it 'types its lines, then runs them; what a slide started stops when it is left, unless the next plays on' do
    stub_const('MB::Sound::Stage::Show::MOST_TYPING', 0.05)
    s = show(deck {
      slide(:code) do
        type do
          bg :a, 110.hz.sine.at(-20.db)
        end
      end
      slide(:more, keep: true) { big_scope :wave }
      slide(:quiet) { big :title, 'Quiet' }
    })
    s.go(0)
    settle(s)
    expect(board.elements[:code].text).to eq('bg :a, 110.hz.sine.at(-20.db)')
    expect(session.playing_after_queue?(:a)).to be(true)
    s.go(1)
    settle(s)
    expect(session.playing_after_queue?(:a)).to be(true)
    s.go(2)
    settle(s)
    expect(session.playing_after_queue?(:a)).to be(false)
  end

  it 'goes on past a picture that can\'t be drawn, saying so once' do
    s = show(deck {
      slide(:nan) { big :t, "a\xFFb"; wire :"t/size", 100.hz.sine.proc { |d| d * Float::NAN }, 1 }
      slide(:boom) { big :t, 'x' }
      slide(:good) { big :t, 'Good' }
    })
    s.go(0)
    settle(s)
    expect(s.frame(60, 12).to_text(:none).strip).not_to be_empty
    s.go(1)
    settle(s)
    calls = 0
    allow(MB::Sound::Stage::Letters).to receive(:cover).and_wrap_original { |m, *a| a[0] == 'x' ? (calls += 1; raise 'boom') : m.call(*a) }
    3.times { expect(s.frame(60, 12).to_text(:none).strip).to be_empty }
    expect(calls).to eq(3)
    expect(s.log.string.scan('boom').length).to eq(2) # (the slide's name and the error, once)
    s.go(2)
    settle(s)
    expect(s.frame(60, 12).to_text(:none).strip).not_to be_empty
  end

  it 'stops what a slide started though it raised or never ended, and keeps what a slide come back to started again' do
    gate = Thread::Queue.new
    s = show(deck {
      slide(:a) { bg :a, 110.hz.sine.at(-20.db); gate.pop }
      slide(:b) { bg :b, 110.hz.sine.at(-20.db); raise 'oops' }
      slide(:c) { big :title, 'Quiet' }
    })
    run = -> { s.instance_variable_get(:@run) }
    playing = -> { %i[a b].select { |n| session.playing_after_queue?(n) } }
    s.go(0)
    first = run.()
    sleep 0.005 until playing.() == [:a]
    s.go(1)
    settle(s)
    expect(playing.()).to eq([:b])
    s.go(0)
    second = run.()
    sleep 0.005 until playing.().include?(:a)
    2.times { gate << 1 }
    [first, second].each { |r| r.join(10) }
    200.times { session.process_buffer }
    expect(playing.()).to eq([:a])
    s.go(2)
    settle(s)
    expect(playing.()).to eq([])
  end

  it 'takes a lambda in a slide' do
    s = show(deck { slide(:a) { f = lambda { |x| x * 2 }; big :title, 'ab' * f.(2) } })
    s.go(0)
    settle(s)
    expect(s.log.string).to eq('')
    expect(board.elements[:title].text).to eq('abababab')
  end

  it 'leaves no undo steps, and the stage and output as they were' do
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.big(:title, 'Mine', y: 12)
      MB::Sound.wire(:"title/x", 1.hz.lfo, 20)
    end
    session.process_buffer
    mine = board.elements
    steps = session.instance_variable_get(:@undo_stack).length
    out = $stdout
    s = show(three)
    shown = Thread.new { s.run }
    keys[1] << ' '
    sleep 0.01 until s.at == 1 || !shown.alive?
    keys[1] << 'q'
    expect(shown.join(10)).not_to be_nil
    expect($stdout).to equal(out)
    expect(board.elements).to eq(mine)
    expect(session.knobs.keys.grep(/other/)).to be_empty
    expect(session.knob_named(:"title/x").cables.length).to eq(1)
    expect(session.instance_variable_get(:@undo_stack).length).to eq(steps)
    expect(session.ui_feed).to be_nil
    expect(screen.string).to start_with("\e[?1049h").and include("\e[?1049l")
    s.instance_variable_get(:@run).join(10)
  end

  it 'ends for a slide that opens a screen, which opens once the terminal is free' do
    s = show(deck { slide(:end) { ui :tiles } })
    after = s.run
    expect(MB::Sound).to receive(:ui).with(:tiles)
    after.call
  end

  it 'has the slides checked as they are written' do
    expect { deck {} }.to raise_error(ArgumentError, /no slides/)
    expect { deck { big :title, 'x' } }.to raise_error(NoMethodError, /inside one/)
    expect { deck { slide(:a) { 1 }; slide(:a) { 2 } } }.to raise_error(ArgumentError, /two slides/)
    expect { show(three, from: :z) }.to raise_error(ArgumentError, /no slide :z/)
  end

  it 'shows every slide of the sample deck without an error' do
    stub_const('MB::Sound::Stage::Show::MOST_TYPING', 0.05)
    d = MB::Sound::Stage::Deck[:sample]
    s = show(d)
    pictures = d.slides.each_index.map { |i|
      s.go(i)
      settle(s)
      s.frame(100, 28).to_text(:none).delete(" \n").length
    }
    expect(s.log.string).to eq('')
    expect(pictures).to all(be > 60)
  end
end
