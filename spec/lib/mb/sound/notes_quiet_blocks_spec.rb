require_relative '../../../support/midi_list_source'

# Blocks without events, right after one of the same length in which every note
# and controller node held its value, feed no node (Notes::FeedGroup): what the
# nodes recorded for the plan stands.  When does a block look like that and
# isn't one?  When something moved without an event in it.
RSpec.describe('blocks in which no note or controller moves', :aggregate_failures) do
  notes = MB::Sound::Notes
  event = MB::Sound::MIDI::Event

  before { @was = [MB::Sound::Plan.enabled, notes.bend_smoothing, notes.control_smoothing] }

  after do
    MB::Sound::Plan.enabled, notes.bend_smoothing, notes.control_smoothing = @was
    MB::Sound.rewind
  end

  # A group of a plan's nodes on +events+, fed +blocks+ blocks of 100 samples.
  def group(events, blocks: 5, realtime: false, &nodes)
    @source = MIDIListSource.new(events, realtime: realtime)
    v = MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(@source))
    MB::Sound::Notes::FeedGroup.new(nodes.(v)).tap { |g| blocks.times { g.plan_feed(100) } }
  end

  # What +node+ told its plan for the last block.
  def told(node) = node.plan_event_list.steady_value(100)

  # How many times the block feeds a node of +group+.
  def feeds(group)
    n = 0
    group.plan_nodes.each { |x| allow(x).to receive(:plan_feed_events).and_wrap_original { |m, *a| n += 1; m.call(*a) } }
    yield
    n
  end

  held = [event.note_on(60, 0.5, time: 0r), event.cc_raw(1, 64, time: 0r), event.note_off(60, time: 9r)]

  it 'feeds nothing there, and all of them again at the next event' do
    g = group([event.note_on(60, 0.5, time: 0r), event.note_on(64, 1.0, time: 1999/48000r), event.note_off(64, time: 9r)]) { |v| [v.number, v.velocity] }
    expect(feeds(g) { 14.times { g.plan_feed(100) } }).to eq(0) # (up to frame 1900)
    expect(feeds(g) { g.plan_feed(100) }).to eq(2)
    g.plan_feed(100)
    expect(g.plan_nodes.map { |n| told(n) }).to eq([64, 1])
  end

  it 'feeds a block of another length, and the one after a jump' do
    g = group(held) { |v| [v.number, v.velocity] }
    expect(feeds(g) { g.plan_feed(99) }).to eq(2)
    g.plan_feed(100)
    expect(feeds(g) { g.plan_feed(100) }).to eq(0)
    g.plan_nodes[0].stream.seek(0.001)
    expect(feeds(g) { g.plan_feed(100) }).to eq(2)
  end

  it 'takes the note of a jump that brings no event, also one that other readers met first' do
    [0, 550].each do |ahead|
      # (seconds: a bar of 4 at 240 bpm; between two notes, into the middle of the second)
      clip = MB::Sound.events([0r, 1/1000r, 60, 0.5], [1/2r, 1/2r, 72, 0.8], length: 1r)
      v = MB::Sound::Notes.new(MB::Sound::MIDI::Stream.for(clip))
      g = MB::Sound::Notes::FeedGroup.new([v.number, v.velocity])
      8.times { g.plan_feed(100) }
      stream = g.plan_nodes[0].stream
      stream.reader.events(800/48_000r, Rational(800 + ahead, 48_000)) if ahead > 0
      stream.seek(1.5)
      fed = feeds(g) { (ahead / 100).times { g.plan_feed(100) } }
      expect(told(g.plan_nodes[0])).to eq(60)
      expect(fed).to eq(ahead / 100 * 2)
      2.times { g.plan_feed(100) }
      expect(g.plan_nodes.map { |n| told(n).round(3) }).to eq([72, 0.8])
    end
  end

  # (an envelope's inputs alone in a group: the block that takes the jump has
  # no event in it, and two velocities)
  it 'takes a jump inside a block for envelopes too' do
    clip = MB::Sound.events([0r, 1/1000r, 60, 0.25], [1/2r, 1/2r, 72, 0.75], length: 1r)
    v = MB::Sound::Notes.new(MB::Sound::MIDI::Stream.for(clip))
    g = MB::Sound::Notes::FeedGroup.new([MB::Sound::Notes::EnvelopeInputs.new(v.note_stream, notes: v)])
    8.times { g.plan_feed(100) }
    node = g.plan_nodes[0]
    node.stream.reader.events(800/48_000r, 850/48_000r) # (the jump is met 50 samples into the next block)
    node.stream.seek(1.5)
    2.times { g.plan_feed(100) }
    expect(node.plan_event_list(:velocity).steady_value(100)).to eq(0.75)
    expect(feeds(g) { g.plan_feed(100) }).to eq(0)
  end

  it 'keeps a gliding controller on time when the sample rate changes' do
    moves = [event.bend(0.0, time: 0r), event.bend(1.0, time: 610/48_000r), event.cc_raw(99, 0, time: 10r)]
    outs = [true, false].map { |plans|
      MB::Sound::Plan.enabled = plans
      MB::Sound.rewind
      g = MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(MIDIListSource.new(moves))).then { |v| v.bend(smooth: 0.02) * 0.5 + v.velocity }
      MB::Sound::Plan.install([g]) if plans
      Numo::SFloat.hstack(Array.new(40) { |i| g.sample_rate = 96_000 if i == 8; g.sample(100).dup })
    }
    expect((outs[0] - outs[1]).abs.max).to eq(0)
  end

  it 'feeds a node alone in its region no more than the others' do
    g = MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(MIDIListSource.new(held))).then { |v| v.velocity * 0.5 + 1 }
    region = MB::Sound::Plan.install([g]).regions[0]
    5.times { g.sample(100) }
    expect(region.feeders.length).to eq(1)
    expect(feeds(region.feeders[0]) { 5.times { g.sample(100) } }).to eq(0)
  end

  it 'takes the events its nodes passed while their voice slept' do
    g = group([event.note_on(60, 0.5, time: 0r), event.note_on(64, 1.0, time: 550/48000r), event.note_off(64, time: 9r)]) { |v| [v.number, v.velocity] }
    g.plan_nodes.each { |n| n.advance(100) }
    g.plan_feed(100)
    expect(g.plan_nodes.map { |n| told(n) }).to eq([64, 1])
  end

  it 'takes what set a node from outside between two blocks' do
    a = group(held) { |v| [v.number, v.velocity] }
    b = group([event.note_on(67, 0.9, time: 0r), event.note_off(67, time: 9r)]) { |v| [v.number, v.velocity] }
    # (as Session::Carry gives a replaced graph its state back)
    a.plan_nodes.zip(b.plan_nodes) { |x, y| MB::Sound::Session::Carry.send(:restore_carried, x, y.plan_snapshot, chase: false) }
    a.plan_feed(100)
    expect(told(a.plan_nodes[0])).to eq(67)
    expect(told(a.plan_nodes[1])).to be_within(1e-6).of(0.9)

    # (a node that joins where it is, and one that is told to skip a chase)
    c = group([event.note_on(60, 0.5, time: 0r), event.note_off(60, time: 9r)]) { |v| [v.number] }
    c.plan_nodes[0].instance_variable_set(:@number, 50) # (what its first value replaces)
    c.plan_nodes[0].join(c.plan_nodes[0].cursor)
    expect(feeds(c) { c.plan_feed(100) }).to eq(1)
    expect(told(c.plan_nodes[0])).to eq(60)
    c.plan_nodes[0].skip_start_chase!
    expect(feeds(c) { c.plan_feed(100) }).to eq(1)

    p = group([event.channel_pressure(0.25, time: 0r), event.note_off(60, time: 9r)]) { |v| [v.pressure] }
    q = group([event.channel_pressure(0.75, time: 0r), event.note_off(60, time: 9r)]) { |v| [v.pressure] }
    p.plan_nodes[0].start_from(q.plan_nodes[0])
    p.plan_feed(100)
    expect(told(p.plan_nodes[0])).to eq(0.75)
  end

  # (a knob on the setting: `turn :"x/learn/high", 200`, no key or controller moving)
  it 'takes a setting that is turned between two blocks' do
    g = group([event.cc_raw(1, 127, time: 0r), event.note_off(60, time: 9r)]) { |v| [v.learn(range: 0..100)] }
    expect(told(g.plan_nodes[0])).to be_within(1e-3).of(100)
    g.plan_nodes[0].deliver_setting(:high, 200.0)
    expect(feeds(g) { g.plan_feed(100) }).to eq(1)
    expect(told(g.plan_nodes[0])).to be_within(1e-3).of(200)
    expect(feeds(g) { 5.times { g.plan_feed(100) } }).to eq(0)
  end

  it 'counts the frames of a stream that ends with no last event to see coming' do
    closed = false
    g = group(held) { |v| [v.gate] }
    allow(@source).to receive(:music_end).and_return(nil)
    allow(@source).to receive(:ended?) { closed }
    allow(g.plan_nodes[0]).to receive(:ended?) { closed }
    closed = true
    3.times { g.plan_feed(100) }
    expect(g.plan_nodes[0].instance_variable_get(:@tail)).to eq(300)
  end

  it 'plays events on the edges of a block, jumps, and new smoothing as without plans' do
    at = ->(frame) { Rational(frame, 48_000) }
    [64, 333].each do |n|
      edges = [0, n - 1, n, 7 * n, 7 * n + n - 1, 12 * n + 5, 20 * n]
      events = edges.each_with_index.flat_map { |f, i|
        [event.note_on(50 + i, 0.3 + i / 10.0, time: at.(f)), event.note_off(50 + i, 0.4, time: at.(f + 3 * n - 1 + i % 3)), event.bend(i / 7.0 - 0.4, time: at.(f + 30 * n)),
         event.cc_raw(1, 10 * i, time: at.(f + 40 * n - 1)), event.channel_pressure(i / 8.0, time: at.(f + 50 * n))]
      } + [event.choke(60, time: at.(80 * n)), event.cc_raw(121, 0, time: at.(90 * n - 1)), event.cc_raw(99, 0, time: 10r)]
      outs = [true, false].map { |plans|
        MB::Sound::Plan.enabled = plans
        MB::Sound.rewind
        MB::Sound.seed(1)
        notes.bend_smoothing, notes.control_smoothing = @was[1], @was[2]
        stream = MB::Sound::MIDI::Stream.new(MIDIListSource.new(events))
        # (two synths on one stream, one with a voice that sleeps)
        synths = [
          MB::Sound.synth(stream, voices: 2) { |v| v.hz.saw.lp4(v.velocity.around(700, 1.oct)) * v.amp_env(0.001, 0.02, 0.3, 0.01) + v.mod * 0.1 + v.trigger * 0.2 },
          MB::Sound.synth(stream, voices: 1) { |v| (v.hz.saw * v.amp_env(0.001, 0.01, 0.0, 0.01)).proc { |x| x } + v.aftertouch * 0.1 + v.lift * 0.1 },
        ]
        Numo::SFloat.hstack(Array.new(160) { |b|
          stream.seek(at.(5 * n + 1)) if b == 110
          notes.bend_smoothing = notes.control_smoothing = 0.02 if [33, 140].include?(b) # (33: quiet, and a bend still glides)
          synths.map { |s| s.sample(n).dup }
        }.flatten)
      }
      expect((outs[0] - outs[1]).abs.max).to eq(0)
      expect(outs[0].abs.max).to be > 0.1
    end
  end
end
