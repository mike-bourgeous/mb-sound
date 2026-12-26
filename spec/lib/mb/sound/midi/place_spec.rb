require_relative '../../../../support/midi_list_source'

# A synth's own place in a stream that others read too: one that rested goes on
# from the present, not from where it stopped (graph-start-1).
RSpec.describe(MB::Sound::MIDI::Transform::Place, :aggregate_failures) do
  before do
    @sessions = []
    MB::Sound.rewind
    MB::Sound.bpm(120)
    MB::Sound.seed(1)
  end

  after do
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  def session(channels: 2)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: channels, sleep: false), realtime: false, buffer_size: 800, raise_errors: true, master_gain: 1).tap { |s| @sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&code) }

  # A key every quarter second, 40 and up, each held for +length+ seconds;
  # +extra+ are more events.
  def keys(s, length: 1/5r, extra: [], count: 40)
    ev = MB::Sound::MIDI::Event
    list = (0...count).flat_map { |i|
      [ev.parse([0x90, 40 + i, 100], time: Rational(i, 4) + 1/100r), ev.parse([0x80, 40 + i, 0], time: Rational(i, 4) + 1/100r + length)]
    }
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(list + extra, realtime: true))
    MB::Sound::Notes.new(s.midi_in.stream)
  end

  # A synth whose output is its notes' numbers / 10000 while they are held.
  def numbers(notes, pan: nil, over: 1)
    y = notes.synth(voices: 3, seed: 4) { |v|
      x = v.number * v.gate * 0.0001
      over > 1 ? x.oversample(over) : x
    }
    pan ? y.pan(pan) : y
  end

  def play(s, seconds, channel = 0)
    out = []
    ((seconds * 48_000) / 800).round.times { out << s.process_buffer(800)[channel].dup }
    Numo::SFloat.concatenate(out)
  end

  # The notes in +data+, in order.
  def notes_in(data) = data.to_a.each_slice(100).map { |x| (x[50] * 10_000).round }.select(&:positive?).chunk_while { |a, b| a == b }.map(&:first)

  chains = {
    'the input' => ->(n) { n }, 'one arpeggio' => ->(n) { n.arp(:random, 16, latch: true) }, 'one humanize' => ->(n) { n.humanize(0.02, seed: 5) },
    'one chance' => ->(n) { n.chance(0.6, seed: 5) }, 'one divide' => ->(n) { n.divide(3) }, 'one echo' => ->(n) { n.echo(1/16r, 3) }
  }
  rests = {
    'muted' => [-> { mute :a, fade: 0 }, -> { unmute :a, fade: 0 }],
    'stopped' => [-> { stop :a, fade: 0 }, -> { resume :a, on: :now, fade: 0 }],
    'muted over a tempo change and a seek' => [-> { mute :a, fade: 0; bpm 97; seek 2 }, -> { unmute :a, fade: 0 }]
  }
  chains.each do |chain, from|
    rests.each do |name, (rest, back)|
      it "plays #{chain} the same in two synths after one was #{name}" do
        [1, 2].each do |over|
          MB::Sound.rewind
          MB::Sound.bpm(120)
          s = session
          notes = from.(over == 1 ? keys(s) : MB::Sound.seq(60, 62, 64, 65, 67, 69).n8.loop.notes)
          a = numbers(notes, pan: -1, over: over)
          b = numbers(notes, pan: 1)
          run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
          play(s, 1)
          run(s, rest)
          play(s, 1.3)
          run(s, back)
          play(s, 0.6)
          left = []
          right = []
          90.times { s.process_buffer(800).then { |l, r| left << l.dup; right << r.dup } }
          l, r = [left, right].map { |x| Numo::SFloat.concatenate(x) }
          expect(r.gt(5e-5).count).to be > 1000
          # (an edge inside .oversample rings for a few samples)
          expect((l - r).abs.gt(5e-4).count / l.length.to_f).to be < 0.004, "x#{over}"
          s.close
        end
      end
    end
  end

  # (it began at the slowest reader of the stream, with its missed notes)
  it 'starts a new synth at the present, whatever stopped ones have not read' do
    s = session
    n = keys(s)
    a, b, c = Array.new(3) { numbers(n) }
    run(s, -> { bg :a, a, at: :now; bg :b, b * 0, at: :now })
    play(s, 1)
    run(s, -> { stop :a, fade: 0 })
    play(s, 1.25)
    run(s, -> { bg :c, c, at: :now })
    expect(notes_in(play(s, 1))).to eq([49, 50, 51, 52])
  end

  it 'ends a note whose key was let go meanwhile, plays none that was pressed then, and keeps the last controller' do
    ev = MB::Sound::MIDI::Event
    s = session
    list = [ev.parse([0x90, 60, 100], time: 0.1r), ev.parse([0x80, 60, 0], time: 1r), # (held as it is muted)
            ev.parse([0x90, 70, 100], time: 1.2r), ev.parse([0xb0, 1, 20], time: 1.1r), ev.parse([0xb0, 1, 90], time: 1.3r),
            ev.parse([0x80, 70, 0], time: 2.4r), # (of a note it never had)
            ev.parse([0x90, 72, 100], time: 2.6r), ev.parse([0x80, 72, 0], time: 2.8r)]
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(list, realtime: true))
    n = MB::Sound::Notes.new(s.midi_in.stream)
    wheel = nil
    a = n.synth(voices: 2) { |v| v.number * v.gate * 0.0001 + v.cc(1).proc { |x| wheel = x[0]; x * 0 } }
    run(s, -> { bg :a, a, at: :now; bg :b, numbers(n) * 0, at: :now }.then { |c| nn = numbers(n) * 0; -> { bg :a, a, at: :now; bg :b, nn, at: :now } })
    expect(notes_in(play(s, 0.5))).to eq([60])
    run(s, -> { mute :a, fade: 0 })
    play(s, 1.5)
    run(s, -> { unmute :a, fade: 0 })
    expect(notes_in(play(s, 1))).to eq([72])
    expect(wheel).to be_within(0.02).of(90 / 127.0)
  end

  # (its private stream stands still while it rests: the present is that of the
  # one they share, further up)
  {
    'transpose' => ->(n) { n.transpose(12) }, 'humanize' => ->(n) { n.humanize(0.001, seed: 2) }, 'echo' => ->(n) { n.echo(1/16r, 1) },
    'velocity_curve' => ->(n) { n.velocity_curve(2) }, 'channel' => ->(n) { n.channel(1) },
    'merge' => ->(n) { MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(MB::Sound::MIDI::Transform::Merge.new([n.stream, n.stream.channel(2)]))) }
  }.each do |name, own|
    it "brings a synth with its own #{name} of what others play back to the present, and starts one there" do
      s = session
      n = keys(s)
      late = own.(n)
      a, b, c = numbers(own.(n), pan: -1), numbers(n, pan: 1), numbers(late, pan: -1)
      run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
      play(s, 1)
      run(s, -> { mute :a, fade: 0 })
      play(s, 1.25)
      now = 49 + (name == 'transpose' ? 12 : 0)
      run(s, -> { unmute :a, fade: 0 })
      heard = notes_in(play(s, 0.9)).select { |x| x >= 40 && x < 80 }.uniq
      expect(heard).to include(now + 1, now + 2)
      expect(heard.min).to be >= now - 1
      run(s, -> { stop :a, fade: 0; bg :c, c, at: :now })
      heard = notes_in(play(s, 0.9)).select { |x| x >= 40 && x < 80 }.uniq
      expect(heard).to include(now + 5)
      expect(heard.min).to be >= now + 3
    end
  end

  # (tied to the timeline where it has been read to: skipping what it missed
  # moved its grid by as much.  It reads on from there: late, as before places)
  it 'leaves an arpeggio of its own on the grid after a rest' do
    s = session
    ev = MB::Sound::MIDI::Event
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new([ev.parse([0x90, 60, 100], time: 0.01r)], realtime: true))
    n = MB::Sound::Notes.new(s.midi_in.stream)
    a = n.arp(:up, 16).synth(voices: 1) { |v| v.trigger }.pan(-1)
    b = numbers(n, pan: 1)
    run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
    play(s, 1)
    run(s, -> { mute :a, fade: 0 })
    play(s, 0.7333)
    run(s, -> { unmute :a, fade: 0 })
    steps = play(s, 2).gt(0.5).where.to_a.map { |i| i + ((1 + (0.7333 * 60).round / 60.0) * 48_000).round }
    expect(steps.length).to be_between(12, 17)
    expect(steps.map { |f| ((f + 3000) % 6000) - 3000 }).to all(be_within(1).of(0))
  end

  # (its grid is tied to the present, wherever it was read to: it plays what it
  # would have played without the rest)
  it 'brings an arpeggio of its own back in time, and a shared one stays where it is for the other track' do
    steps = ->(own, rest) {
      MB::Sound.rewind
      s = session
      ev = MB::Sound::MIDI::Event
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new([60, 64, 67].map { |n| ev.parse([0x90, n, 100], time: 0.01r) }, realtime: true))
      n = MB::Sound::Notes.new(s.midi_in.stream)
      n = n.arp(:up, 16) unless own
      a, b = [-1, 1].map { |side| numbers(own ? n.arp(:up, 16) : n, pan: side) }
      run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
      play(s, 1)
      run(s, -> { mute :b, fade: 0 }) if rest
      both = 121.times.map { s.process_buffer(800).map(&:dup) }
      run(s, -> { unmute :b, fade: 0 }) if rest
      both.concat(90.times.map { s.process_buffer(800).map(&:dup) })
      both.transpose.map { |x| Numo::SFloat.concatenate(x) }
    }
    [true, false].each do |own|
      a, b = steps.(own, true)
      a2, b2 = steps.(own, false)
      expect((a - a2).abs.max).to be < 1e-6
      expect((b[(127 * 800)..] - b2[(127 * 800)..]).abs.max).to be < 1e-6
      expect(b[(127 * 800)..].max).to be > 0.005
    end
  end

  # (166 ms after five minutes: every step it missed was made)
  it 'counts the steps an arpeggio of its own missed in a long rest' do
    s = session
    n = keys(s, length: 2000r, count: 1)
    arp = MB::Sound::MIDI::Transform::Arp
    steps = 0
    allow_any_instance_of(arp).to receive(:play_step).and_wrap_original { |m, *args| steps += 1; m.call(*args) }
    a, b = numbers(n.arp(:up, 16, octaves: 3), pan: -1), numbers(n.arp(:up, 16, octaves: 3), pan: 1)
    run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
    play(s, 1)
    run(s, -> { mute :b, fade: 0 })
    play(s, 20)
    run(s, -> { unmute :b, fade: 0 })
    before = steps
    l, r = s.process_buffer(800).map(&:dup)
    expect(steps - before).to be < 8
    l, r = 60.times.map { s.process_buffer(800).map(&:dup) }.transpose.map { |x| Numo::SFloat.concatenate(x) }
    expect(notes_in(l).length).to be > 5
    expect(notes_in(r)).to eq(notes_in(l))
  end

  it 'is not there for a synth that nobody shares anything with' do
    stream = nil
    play_alone = ->(place) {
      MB::Sound.rewind
      MB::Sound.bpm(120)
      MB::Sound.seed(1)
      allow(described_class).to receive(:for?).and_return(false) unless place
      s = session
      stream = keys(s)
      y = stream.arp(:random, 16, latch: true).synth(voices: 3, seed: 4) { |v| (v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1)).oversample(2) }
      run(s, -> { bg :a, y, at: :now })
      out = [play(s, 1)]
      [-> { mute :a }, -> { unmute :a }, -> { seek 3 }, -> { stop :a }, -> { resume :a }, -> { bpm 97 }].each { |c| run(s, c); out << play(s, 0.7) }
      Numo::SFloat.concatenate(out)
    }
    with = play_alone.(true)
    expect(with.abs.max).to be > 0.05
    expect(with).to eq(play_alone.(false))
  end

  it 'makes nothing a block for a synth that came back behind others' do
    s = session
    n = keys(s, count: 1)
    a, b = numbers(n), numbers(n)
    run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
    count = -> {
      play(s, 1)
      20.times.map { x = GC.stat(:total_allocated_objects); s.process_buffer(800); GC.stat(:total_allocated_objects) - x }.min
    }
    before = count.()
    run(s, -> { mute :b, fade: 0 })
    play(s, 1)
    run(s, -> { unmute :b, fade: 0 })
    expect(count.()).to be <= before + 2
  end

  it 'plays no key it left out when its line is typed again' do
    ev = MB::Sound::MIDI::Event
    s = session
    list = [ev.parse([0x90, 60, 100], time: 1.2r), ev.parse([0x80, 60, 0], time: 3r), ev.parse([0x90, 62, 100], time: 3.2r), ev.parse([0x80, 62, 0], time: 3.4r)]
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(list, realtime: true))
    n = MB::Sound::Notes.new(s.midi_in.stream)
    a, b, c = Array.new(3) { |i| numbers(n, pan: i == 0 ? 1 : -1) }
    run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
    play(s, 1)
    run(s, -> { mute :b, fade: 0 })
    play(s, 1)
    run(s, -> { unmute :b, fade: 0 })
    expect(notes_in(play(s, 0.5))).to eq([])
    s.add(c, name: :b, on: :now, carry: true)
    expect(notes_in(play(s, 1.5))).to eq([62])
  end

  # (a slot's content counts its stream time from its swap)
  it "brings a slot's instrument back to the present, before and after a swap" do
    s = session
    n = keys(s)
    inst = ->(i) { i.synth(voices: 3, seed: 4) { |v| v.number * v.gate * 0.0001 } }
    a, b = n.slot(:inst, &inst).pan(-1), numbers(n, pan: 1)
    run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
    [49, 58].each do |now|
      play(s, 1)
      run(s, -> { mute :a, fade: 0 })
      play(s, 0.8)
      run(s, -> { unmute :a, fade: 0 })
      l, r = 27.times.map { s.process_buffer(800).map(&:dup) }.transpose.map { |x| Numo::SFloat.concatenate(x) }
      expect(notes_in(l).last).to eq(notes_in(r).last)
      expect(notes_in(r).last).to be_between(now - 1, now + 1)
      s.swap_slot(:"a/inst", inst) if now == 49
    end
  end

  # (each track with nodes of its own on one stream: no Synth reads for them)
  { 'gates' => ->(n) { n.gate }, 'envelopes' => ->(n) { n.env(0.01, 0.1, 0.6, 0.05) } }.each do |shape, by|
    rests.each do |name, (rest, back)|
      it "plays notes nodes with #{shape} the same in two tracks after one was #{name}" do
        s = session
        notes = keys(s)
        a, b = [-1, 1].map { |side| MB::Sound::Notes.new(notes.stream).then { |n| (n.number * by.(n) * 0.0001).pan(side) } }
        run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
        play(s, 1)
        run(s, rest)
        play(s, 1.3)
        run(s, back)
        play(s, 0.6)
        l, r = 90.times.map { s.process_buffer(800).map(&:dup) }.transpose.map { |x| Numo::SFloat.concatenate(x) }
        expect(r.gt(5e-5).count).to be > 1000
        expect((l - r).abs.max).to be < 1e-6
      end
    end
  end

  describe 'what is held as a graph starts (GC2)' do
    def e(bytes, time) = MB::Sound::MIDI::Event.parse(bytes, time: time)

    # The wheel, a bend, and a pressure, moved before anything plays, and a key
    # held from 0.2 to 1.6 s, then another at 1.8.
    let(:held) {
      [e([0xb0, 1, 90], 0.1r), e([0xe0, 0, 96], 0.15r), e([0x90, 60, 100], 0.2r), e([0xd0, 70], 0.3r), e([0x80, 60, 0], 1.6r),
       e([0x90, 64, 80], 1.8r), e([0x80, 64, 0], 2.4r)]
    }

    # The value of the block's node in a graph that starts at 1 s: at 1.1 and
    # 2 s, by the track's +kind+, with or without others on the input.
    def late(kind, others, events = held)
      s = session
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(events, realtime: true))
      n = MB::Sound::Notes.new(s.midi_in.stream)
      if others
        y, z = Array.new(2) { n.synth(voices: 1) { |v| v.gate * 0 } }
        run(s, -> { bg :y, y, at: :now; bg :z, z, at: :now })
      end
      play(s, 0.2)
      run(s, -> { stop :y, fade: 0 }) if others
      play(s, 0.8)
      x = kind == :synth ? n.synth(voices: 1) { |v| yield(v) * 0.5 } : yield(MB::Sound::Notes.new(n.stream)) * 0.5
      run(s, -> { bg :a, x, at: :now })
      play(s, 1.1).then { |d| [d[4800], d[48_000]] }.map { |v| v.round(3) }
    end

    [:synth, :nodes].product([false, true]).each do |kind, others|
      it "gives a new track of #{kind} the controllers, not the key, #{others ? 'beside others' : 'alone'}" do
        expect(late(kind, others) { |v| v.cc(1) }).to eq([0.354, 0.354])
        expect(late(kind, others, &:bend)).to eq([0.25, 0.25])
        expect(late(kind, others, &:pressure)).to eq([0.276, 0.276])
        expect(late(kind, others, &:gate)).to eq([0, 0.5])
      end
    end

    it 'starts no arpeggio from a key held before it, and holds with a pedal that is down' do
      expect(late(:synth, true) { |v| v.gate }).to eq([0, 0.5])
      s = session
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new([e([0xb0, 64, 127], 0.1r), *held], realtime: true))
      n = MB::Sound::Notes.new(s.midi_in.stream)
      a = numbers(n.arp(:up, 16), pan: -1)
      b = numbers(n, pan: 1)
      play(s, 1)
      run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
      l, r = 120.times.map { s.process_buffer(800).map(&:dup) }.transpose.map { |x| Numo::SFloat.concatenate(x) }
      expect(notes_in(l)).to all(eq(64))
      expect(notes_in(l)).not_to be_empty
      expect(notes_in(r)).to eq([64])
      expect(r[-1]).to be > 0 # (let go at 2.4 s, under the pedal)
    end

    # (GC6 and GC7, the other way: questions for the maintainer)
    it 'can take a key that is down, or a chord for an arpeggio of its own' do
      standing = MB::Sound::MIDI::Stream::Standing
      [[%i[synths], 0.5, []], [%i[arps], 0, [60]], [[], 0, []]].each do |who, gate, arp|
        allow(standing).to receive(:held_keys).and_return(who)
        expect(late(:synth, true, &:gate)[0]).to eq(gate)
        s = session
        s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new([e([0x90, 60, 100], 0.2r)], realtime: true))
        play(s, 1)
        n = MB::Sound::Notes.new(s.midi_in.stream)
        a = numbers(n.arp(:up, 16))
        run(s, -> { bg :a, a, at: :now })
        expect(notes_in(play(s, 1)).uniq).to eq(arp)
      end
    end

    it 'leaves out an encoder step, and lets "reset controllers" act in its place' do
      stream = MB::Sound::MIDI::Stream::Standing.new
      stream.note([e([0xb0, 1, 90], 0.1r), e([0xb0, 96, 1], 0.2r), e([0xb0, 6, 3], 0.2r), e([0xb0, 121, 0], 0.3r), e([0xb0, 1, 20], 0.4r), e([0xb0, 7, 80], 0.5r)])
      expect(stream.controls.map { |x| [x.note, x.raw] }).to eq([[121, 0], [1, 20], [7, 80]])
      expect(late(:synth, true, [e([0xb0, 1, 90], 0.1r), e([0xb0, 121, 0], 0.3r)]) { |v| v.cc(1) }).to eq([0, 0])
    end
  end

  # (the new graph's place took no note over, so it dropped the note-off)
  it 'ends a key held over a rebuild of its track when it is let go' do
    ev = MB::Sound::MIDI::Event
    s = session
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new([ev.parse([0x90, 60, 100], time: 0.2r), ev.parse([0x80, 60, 0], time: 1.5r)], realtime: true))
    n = MB::Sound::Notes.new(s.midi_in.stream)
    a, b = Array.new(2) { n.synth(voices: 2, seed: 1) { |v| v.gate * 0.5 } }
    run(s, -> { bg :a, a, at: :now })
    play(s, 1)
    s.add(b, name: :a, on: :now, carry: true)
    out = play(s, 1)
    expect(out[4800]).to eq(0.5) # (held on)
    expect(out[26_400]).to eq(0)
  end

  describe 'what moved while it rested' do
    def e(bytes, time) = MB::Sound::MIDI::Event.parse(bytes, time: time)

    # The channels of two synths of the block's voice, one muted from 0.5 to
    # 1 s, at each of +at+ (seconds).
    def rested(events, at, &voice)
      s = session
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(events.sort_by(&:time), realtime: true))
      n = MB::Sound::Notes.new(s.midi_in.stream)
      a, b = [-1, 1].map { |side| n.synth(voices: 2, seed: 1, &voice).pan(side) }
      run(s, -> { bg :a, a, at: :now; bg :b, b, at: :now })
      out = [[], []]
      120.times do |i|
        run(s, -> { mute :a, fade: 0 }) if i == 30
        run(s, -> { unmute :a, fade: 0 }) if i == 60
        s.process_buffer(800).each_with_index { |c, j| out[j] << c.dup }
      end
      l, r = out.map { |x| Numo::SFloat.concatenate(x) }
      at.map { |t| [l[(t * 48_000).round].round(3), r[(t * 48_000).round].round(3)] }
    end

    # (the pedal's last move alone held the notes let go before it)
    it 'ends a chord let go before the pedal went down, or that a lifted pedal ended' do
      key = [e([0x90, 60, 100], 0.1r), e([0x90, 64, 100], 0.12r)]
      [
        [*key, e([0x80, 60, 0], 0.6r), e([0x80, 64, 0], 0.6r), e([0xb0, 64, 127], 0.8r)],
        [e([0xb0, 64, 127], 0.05r), *key, e([0x80, 60, 0], 0.3r), e([0x80, 64, 0], 0.3r), e([0xb0, 64, 0], 0.6r), e([0xb0, 64, 127], 0.8r)],
      ].each do |events|
        expect(rested(events, [0.4, 1.2]) { |v| v.gate * 0.5 }).to eq([[1, 1], [0, 0]])
      end
    end

    it 'ends a key pressed in the rest and again after it, its first note-off lost' do
      events = [e([0x90, 60, 100], 0.7r), e([0x90, 60, 100], 1.2r), e([0x80, 60, 0], 1.4r)]
      expect(rested(events, [1.3, 1.6]) { |v| v.gate * 0.5 }).to eq([[0.5, 0.5], [0, 0]])
    end

    it 'keeps an NRPN beside an RPN of the same number, and the pressure on a held key' do
      nrpn = [[99, 0], [98, 5], [6, 70], [38, 0]].map { |n, v| e([0xb0, n, v], 0.6r) }
      rpn = [[101, 0], [100, 5], [6, 10], [38, 0]].map { |n, v| e([0xb0, n, v], 0.7r) }
      a, b = rested([e([0x90, 60, 100], 0.1r), *nrpn, *rpn], [1.2]) { |v| v.nrpn(5) * v.gate * 0.5 }[0]
      expect(b).to be > 0.2
      expect(a).to eq(b)
      a, b = rested([e([0x90, 60, 100], 0.1r), e([0xa0, 60, 40], 0.2r), e([0xa0, 60, 120], 0.7r)], [1.3]) { |v| v.poly_pressure * 0.5 }[0]
      expect(b).to be > 0.4
      expect(a).to eq(b)
    end
  end

  it 'counts the frames of each Session by itself' do
    s = session
    n = keys(s)
    other = session
    a, b = Array.new(2) { numbers(n) }
    run(s, -> { bg :a, a, at: :now })
    play(s, 1)
    run(other, -> { bg :b, b, at: :now })
    both = [[], []]
    60.times { [s, other].each_with_index { |x, i| both[i] << x.process_buffer(800)[0].dup } }
    # (the other's starts where the stream was read to, after a note; each then
    # goes on by its own frames)
    first, second = both.map { |x| notes_in(Numo::SFloat.concatenate(x)) }
    expect(first).to eq([44, 45, 46, 47])
    expect(second).to eq([45, 46, 47])
  end

  it 'passes everything through outside a Session, one reader behind the other' do
    ev = MB::Sound::MIDI::Event
    stream = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0x90, 60, 100], time: 0.1r), ev.parse([0x80, 60, 0], time: 0.2r)))
    one, two = Array.new(2) { MB::Sound::MIDI::Stream.new(MB::Sound::MIDI::Transform::Place.new(stream)).reader }
    a = 10.times.flat_map { one.next(1/20r) }
    b = 10.times.flat_map { two.next(1/20r) }
    expect(a.map { |e| [e.type, e.time] }).to eq([[:note_on, 0.1r], [:note_off, 0.2r]])
    expect(b).to eq(a)
  end
end
