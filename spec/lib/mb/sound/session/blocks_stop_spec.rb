# How a block that repeats is stopped (the maintainer, 2026-12-27: "I cannot
# stop the every?", after `every(1.beat) { plot :bass }` raised twice a beat,
# and `undo`, `scheduled`, `unschedule`, and `unevery`).
RSpec.describe('Stopping an every', :aggregate_failures) do
  let(:s) { new_session }
  let(:take) { MB::Sound::Take.new(session: s) }

  after do
    s.close
    MB::Sound.rewind
  end

  # A bar is a second here.
  def new_session
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false, raise_errors: false,
      transport: MB::Sound::Sequence::Transport.new(bpm: 240)
    )
  end

  def type(text) = MB::Sound::Session.with_context(session: s) { take.line(text, MB::Sound::Take.console_binding) }
  def capture_stderr(&block) = String.new.tap { |said| expect(&block).to output(satisfy { |t| said << t }).to_stderr }
  def run(bars) = (bars * 60).to_i.times { s.process_buffer(800) }
  def waits = s.scheduled.map(&:label) + s.markers.waits.map(&:label)

  before { type('knob :k, 1, range: 0..2; bg :a, 0.25.constant * knob(:k), fade: 0') }

  it 'prints how to stop it, and cancel takes its number' do
    h = type('every(1.beat) { }')
    expect(h.inspect).to match(/\A#<Schedule 1: every 1\.beat runs next \S+ \(cancel 1 stops it\)>\z/)
    expect(type('at_bar(9) { }').inspect).to eq('#<Schedule 2: at_bar 9 runs 9:1 (cancel 2 takes it back)>')
    expect(type('scheduled').map(&:inspect).grep(/cancel [12] /).length).to eq(2)
    type('cancel 1')
    expect(waits).to eq(['at_bar 9'])
    expect(h.inspect).to eq('#<Schedule 1: every 1.beat cancelled>')
  end

  it 'answers unschedule, unevery, and master_level with what does it' do
    %w[unschedule unevery unat_bar].each { |w|
      expect(MB::Sound::ErrorFormat.summary((MB::Sound.module_eval(w) rescue $!))).to match(/did you mean cancel 2 .* or undo/)
    }
    expect(MB::Sound::ErrorFormat.summary((MB::Sound.module_eval('master_level 0.db') rescue $!))).to match(/did you mean master_gain\b/)
  end

  {
    'every' => 'every(1.beat) { }', 'at_bar' => 'at_bar(9) { }', 'after' => 'after(3) { }', 'at_marker' => 'at_marker(:drop) { }',
    'at_marker, reached ahead' => 'marker :drop, at: bar(9); at_marker(:drop) { }',
  }.each do |name, line|
    it "undo takes back #{name} where it was typed last, and redo! lets it wait again" do
      type('turn :k, 0.5')
      type(line)
      was = waits
      expect(type('changes').last).to include(was[0])
      2.times do
        expect(type('undo').to_s).to include(was[0])
        expect(waits).to eq([])
        type('redo!')
        expect(waits).to eq(was)
      end
      type('turn :k, 0.25')
      type('undo')
      expect([waits, s.knobs[:k].latest_value]).to eq([was, 0.5])
      type('undo 2')
      expect([waits, s.knobs[:k].latest_value]).to eq([[], 1])
    end
  end

  it 'takes back two in the order typed, and after a cancel what it canceled' do
    type('every(1.beat) { }')
    type('every(1.bar) { }')
    type('undo')
    expect(waits).to eq(['every 1.beat'])
    type('cancel; undo')
    expect(waits).to eq(['every 1.beat'])
    type('undo')
    expect(waits).to eq([])
  end

  it 'takes it back though it has done something since, and then what it did' do
    type('n = 0; every(1.beat) { n += 1; turn :k, 0.1 * n }')
    run(1)
    expect(s.knobs[:k].latest_value).to be > 0.3
    was = s.knobs[:k].latest_value
    type('undo')
    expect([waits, s.knobs[:k].latest_value]).to eq([[], was])
    expect(type('undo').to_s).to start_with('undo every 1/4 bars')
  end

  it 'takes back the newer of two while the older plays on, and a block that ran by its own place' do
    type('n = 0; every(1.beat) { n += 1; turn :k, 0.05 * n }')
    ['every(1.bar) { }', 'at_bar(20) { }'].each do |line|
      type(line)
      run(1)
      type('undo')
      expect(waits).to eq(['every 1.beat']), line
    end
    type('undo')
    expect(waits).to eq([])

    type('every(1.bar) { }')
    type('at_bar(6) { turn :k, 1.5 }')
    run(5)
    expect(s.knobs[:k].latest_value).to eq(1.5)
    expect(type('undo').to_s).to start_with('undo bar 6')
    expect(waits).to eq(['every 1.bar'])
    type('undo')
    expect(waits).to eq([])
  end

  # (Linux's whole run, 2026-12-27: `undo` in bar 3 of a playing song file
  # canceled its bar 20, and loop_church's own `undo` its bar 63)
  describe 'undo beside a song with a block at each bar' do
    let(:song) { "at_bar(3) { mute :a, on: :now }\nat_bar(20) { outro }\nevery(16) { }\nat_marker(:end) { }\n" }

    def undone = type('undo').to_s
    def muted? = s.muted?(:a)

    def play_file
      path = tmp_path('song.rb')
      File.write(path, "MB::Sound.instance_eval do\n#{song}end\n")
      type("load #{path.inspect}")
    end

    it 'takes back his own lines, then what its bar did, and never its bars to come, where it is a file' do
      play_file
      run(2.5)
      expect(muted?).to be(true)
      type('turn :k, 0.5')
      expect(undone).to include('turn :k')
      expect(undone).to include('bar 3')
      run(1)
      expect(muted?).to be(false)
      3.times { type('undo') }
      expect(waits).to contain_exactly('at_bar 20', 'every 16', 'at_marker :end')
    end

    it 'takes back what its bar did first where it was pasted' do
      song.lines.each { |l| type(l) }
      run(2.5)
      expect(undone).to include('bar 3')
      expect(waits.length).to eq(3)
      run(1)
      expect(muted?).to be(false)
    end

    { 'typed' => -> { type(song) }, 'a file' => -> { play_file } }.each do |how, start|
      it "stops his own every that plays on after a bar of the song, #{how}" do
        instance_exec(&start)
        type('every(1.beat) { turn :k, 0.5 }')
        run(2.8)
        expect(undone).to include('every 1.beat')
        expect(waits).not_to include('every 1.beat')
      end
    end

    it 'takes back his own block, not one of the file or of a block' do
      play_file
      type('at_bar(2) { at_bar(30) { } }')
      type('every(1.beat) { turn :k, 0.5 }')
      run(0.75)
      expect(undone).to include('every 1.beat')
      type('undo') while s.undo_steps.any?
      expect(waits).to contain_exactly('at_bar 20', 'every 16', 'at_marker :end', 'at_bar 30', 'at_bar 3')
    end
  end

  it 'stops one that raises three times in a row, printing its error once' do
    said = capture_stderr { type("every(1.beat) { raise 'no plot of that' }"); run(3) }
    expect(said.scan('no plot of that').length).to eq(1)
    expect(said).to match(/every 1\.beat raised 3 times in a row, so it stopped \(type its line again/)
    expect(waits).to eq([])
  end

  it 'stops one whose commands raise as they land' do
    said = capture_stderr { type('every(1.beat) { bg :b, 0.1.constant, fade: :never }'); run(3) }
    expect(said.scan('3 times in a row').length).to eq(1)
    expect(waits).to eq([])
  end

  it 'leaves one that raises now and then going, and says another error too' do
    said = capture_stderr {
      type("n = 0; every(1.beat) { n += 1; raise(n < 6 ? 'one' : 'two') if n.even? }")
      run(2.5)
    }
    expect([said.scan(/raised RuntimeError: one/).length, said.scan(/raised RuntimeError: two/).length]).to eq([1, 1])
    expect(waits).to eq(['every 1.beat'])
  end

  it 'says in a take that blocks count as typed' do
    expect(MB::Sound::Take.new.send(:start_state)).to include(typed_blocks: true)
  end

  it 'plays a take from before as it was: undo took back the turn, and the block went on' do
    type('turn :k, 0.5')
    type("every(1.beat) { $old_blocks += 1; raise 'x' }")
    type('undo')
    run(1)
    [true, false].each do |typed|
      $old_blocks = 0
      r = take.replay
      r.instance_variable_set(:@typed_blocks, typed)
      k = nil
      render = -> { r.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, finish: 1r, tail: nil) { |mix| k = mix[0][-1].round(4) } }
      typed ? render.call : expect(&render).to(output(/raised RuntimeError: x/).to_stderr)
      expect([$old_blocks.clamp(..4), k]).to eq(typed ? [0, 0.125] : [4, 0.25])
    end
  ensure
    $old_blocks = nil
  end
end
