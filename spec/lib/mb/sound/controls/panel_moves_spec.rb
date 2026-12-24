# A keyboard's panel follows a track that can change anywhere (an arrow key
# in the inspector, `design`, `arm`): its take has each move, on its frame,
# so a replay's sliders turn the knobs they turned, whatever the screen
# shows then (a take turned the pad live and the bass on replay).  The
# tracks play their knobs as levels.
RSpec.describe(MB::Sound::Controls::Layer, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:slider) { MB::Sound::Controls::Profile.kronos.controls.find { |c| c.role == :panel && c.slot == 0 }.address.number }

  before do
    allow(MB::Sound::UI).to receive_messages(show: nil, off: nil)
    allow(MB::Sound).to receive(:attach_session_midi)
    # (pages found on a worker and landing as lines of the take, as in a
    # session that plays; each found before the next buffer here)
    allow_any_instance_of(MB::Sound::Controls::ColumnFinder).to receive(:live?).and_return(true)
    @session = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, raise_errors: true,
                                      transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    @take = MB::Sound::Take.new(session: @session)
    @was = MB::Sound::Take.instance_variable_get(:@current)
    MB::Sound::Take.instance_variable_set(:@current, @take)
  end

  after do
    settle
    MB::Sound::Take.instance_variable_set(:@current, @was)
    MB::Sound::UI::Inspect.target = nil
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    MB::Sound::UI::Design.instance_variable_set(:@last, nil)
    @session.close
    MB::Sound.rewind
  end

  def settle = Thread.list.each { |t| t.join(5) if t.name == 'panel columns' }

  def line(code) = MB::Sound::Session.with_context(session: @session) { @take.line(code, MB::Sound::Take.console_binding) }

  def track(name, side)
    "track(:#{name}) { |c| k = knob(:\"#{name}/cut\", 0.5, range: 0..1) * 1 + c.synth(voices: 2) { |v| v.gate * 0.0 }; MB::Sound::GraphNode::Channels.new([#{side == 0 ? 'k, 0.constant' : '0.constant, k'}]) }"
  end

  # Plays +moves+ ({ buffer => line or inspector target }) under a slider
  # that sweeps all the time.
  def perform(follow, moves, buffers: 200)
    sweep = (0..(buffers * 800 / 480)).map { |i| ev.parse([0xb0, slider, (i % 254 - 127).abs], time: i / 100r) }
    @session.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*sweep, realtime: true))
    out = [[], []]
    MB::Sound::UI::Inspect.target = { track: :pad, node: nil }.freeze
    [track(:pad, 0), track(:bass, 1), 'bg :pad, seq(R).n1.loop, on: :now', 'bg :bass, seq(R).n1.loop, on: :now', "arm :pad, input: 'K'",
     "MB::Sound::Session.current.controls.device('K', profile: :kronos#{follow})"].each { |c| line(c) }
    buffers.times do |i|
      if (m = moves[i])
        m.is_a?(String) ? line(m) : MB::Sound::Session.with_context(session: @session) { MB::Sound::UI::Inspect.target = m }
      end
      settle
      @session.process_buffer.each_with_index { |c, ch| out[ch] << c.dup }
    end
    out.map { |c| SpecBuffers.join(c) }
  end

  def expect_replays(data, sizes)
    sizes.each do |z|
      got = [[], []]
      @take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: z, tail: 0) { |m| m.each_with_index { |c, i| got[i] << c.dup } }
      got.each_with_index do |c, i|
        c = SpecBuffers.join(c)
        n = [c.length, data[i].length].min
        expect((c[0...n] - data[i][0...n]).abs.max).to be < 1e-6, "channel #{i} differs in the replay at #{z}"
      end
    end
  end

  # Where channel +c+ moves, in buffers.
  def moving(c) = (0...(c.length / 800)).select { |i| b = c[i * 800...(i + 1) * 800]; b.max - b.min > 1e-4 }

  it 'replays an inspector selection moved by a key onto the track it turned, whatever the screen shows' do
    pad = { track: :pad, node: nil }.freeze
    bass = { track: :bass, node: nil }.freeze
    data = perform(', follow: :design', { 70 => bass, 130 => pad })
    expect(moving(data[0]).select { |i| i.between?(73, 129) }).to eq([])
    expect(moving(data[1]).minmax).to satisfy { |a, b| a >= 70 && b <= 133 }
    expect(moving(data[1]).length).to be > 10
    [pad, bass].each do |t|
      MB::Sound::UI::Inspect.target = t
      expect_replays(data, [[800], [367, 368], [64]])
    end
    moved = @take.lines.select { |l| l.from == 'panel columns' }.map { |l| [l.code[/columns\("K", :(\w+)/, 1], l.code.include?('"", [nil')] }
    expect(moved).to eq([['pad', false], ['bass', true], ['bass', false], ['pad', true], ['pad', false]])
  end

  it 'takes a panel where design moves its keys, and back, and replays it' do
    data = perform('', { 70 => 'design :bass', 130 => 'design off' })
    expect(moving(data[0]).select { |i| i.between?(73, 129) }).to eq([])
    expect(moving(data[1]).minmax).to satisfy { |a, b| a >= 70 && b <= 133 }
    MB::Sound::UI::Inspect.target = nil
    expect_replays(data, [[800], [367, 368]])
  end
end
