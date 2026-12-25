# Live per-note cables on voices that sleep (Synth's idle skipping): a
# cable lands after the voice is built, and its source must keep time while
# the voice sleeps between notes, as the same cable written in code does.
# When it stands still instead, it plays late by all the
# voice's sleep since the cable landed: the first press after `wire
# :"lead/drive", :aftertouch, 2` on L.inst.acid did nothing, and later ones
# answered an older press.  Compared with the written cable, bit for bit.
RSpec.describe('live cables on sleeping voices', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  def ev(bytes, time) = MB::Sound::MIDI::Event.parse(bytes, time: time.to_r)

  # +count+ notes of half a second, +rest+ seconds after each (the voice
  # sleeps once its 0.1 s release is over), and
  # +extra+ ([bytes, seconds after the note's start]; +key+ in the bytes is
  # the note's number).
  def notes(*extra, rest: 1, count: 2)
    count.times.flat_map { |i|
      t = 0.5r + i * (0.5r + rest.to_r)
      key = 45 + i
      [ev([0x90, key, 40 + 30 * i], t), ev([0x80, key, 0], t + 0.5r)] +
        extra.map { |bytes, at| ev(bytes.map { |b| b == :key ? key : b }, t + at) }
    }.sort_by(&:time)
  end

  # A track :lead playing +events+ on a voice that may sleep (a Ruby node
  # keeps it out of whole-voice plans), its cutoff moved by the block's
  # source when given (the cable written in code).
  def lead(events, voices:, size: 800, shape: nil, clip: nil, &source)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
    @sessions << s
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events)) unless clip
    run(s) {
      track(:lead, clip || seq(rest).loop) { |c|
        c.synth(voices: voices, seed: 3) { |v|
          cutoff = source ? source.call(v).around(400, 2.oct) : 400
          sound = v.hz.saw.lp4(cutoff) * v.amp_env(0.01, 0.1, 0.7, 0.1)
          sound = shape.call(v, sound) if shape
          sound.proc { |x| x }
        }
      }
      bg :lead
      arm :lead unless clip
    }
    s
  end

  # +count+ blocks of #lead, with +at+ { block index => proc(session) }.
  def render(events, count:, at: {}, **kw, &source)
    s = lead(events, **kw, &source)
    out = count.times.map { |i|
      at[i]&.call(s)
      s.process_buffer[0].dup
    }
    [out, s.knob_named(:"lead/lp4/cutoff").cables.flat_map(&:places).select(&:synth)]
  end

  # The largest difference from block +from+ on, and the written render's peak.
  def compare(written, live, from)
    w = written[from..]
    [w.zip(live[from..]).map { |a, b| (a - b).abs.max }.max, w.map { |b| b.abs.max }.max]
  end

  def wire_at(block, source) = { block => ->(s) { run(s) { wire :"lead/lp4/cutoff", source, 2.oct } } }

  sources = {
    'channel aftertouch' => [:aftertouch, ->(v) { v.aftertouch }, [[[0xd0, 127], 0.1], [[0xd0, 0], 0.3]]],
    'poly aftertouch' => [:aftertouch, ->(v) { v.aftertouch }, [[[0xa0, :key, 110], 0.1]]],
    'velocity' => [:velocity, ->(v) { v.velocity }, []],
    'key tracking' => [:keytrack, ->(v) { v.keytrack }, []],
  }

  sources.each do |name, (word, written, extra)|
    [1, 8].each do |voices|
      it "plays #{name} in time from the first note after wiring, on #{voices == 1 ? 'one voice' : "#{voices} voices"}", **(voices > 1 && name != 'channel aftertouch' ? { slow: true } : {}) do
        events = notes(*extra)
        w, = render(events, voices: voices, count: 170, &written)
        l, = render(events, voices: voices, count: 170, at: wire_at(20, word))
        diff, peak = compare(w, l, 21)
        expect(peak).to be > 0.02
        expect(diff).to eq(0)
      end
    end
  end

  [0.3, 1, 5].each do |rest|
    [1, 8].each do |voices|
      it "answers each press on time after #{rest} s of rest, on #{voices == 1 ? 'one voice' : "#{voices} voices"}", **(rest > 1 || voices > 1 ? { slow: true } : {}) do
        presses = rest > 1 ? 2 : 3
        events = notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3], rest: rest, count: presses)
        count = ((0.5 + presses * (0.5 + rest) - rest + 0.2) * 60).ceil
        w, = render(events, voices: voices, count: count) { |v| v.aftertouch }
        l, = render(events, voices: voices, count: count, at: wire_at(20, :aftertouch))
        late = presses.times.map { |i|
          from = ((0.5 + i * (0.5 + rest)) * 60).floor
          compare(w[0...(from + 30)], l, from)[0]
        }
        expect(late).to eq([0] * presses) # (each note's largest difference)
      end
    end
  end

  it 'keeps time through wakes inside a buffer, at any buffer size' do
    events = notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3])
    [128, 367, 1024].each do |size|
      count = 5 * 48_000 / 2 / size
      w, = render(events, voices: 2, size: size, count: count) { |v| v.aftertouch }
      l, = render(events, voices: 2, size: size, count: count, at: wire_at(5, :aftertouch))
      expect(compare(w, l, 6)[0]).to eq(0)
    end
  end

  # GC2 (undecided): today a new cable reads its source's starting value
  # until the source's next event.
  held = 'GC2: whether a new cable starts from the value held now is not decided'

  # (the smoothing of a press moved just before has settled by the wiring)
  { 'channel' => [0xd0, 100], 'poly' => [0xa0, 45, 100] }.each do |kind, press|
    [1, 8].each do |voices|
      it "takes a #{kind} press held as the cable lands from there on, on #{voices == 1 ? 'one voice' : "#{voices} voices"}", **(voices > 1 ? { slow: true } : {}) do
        pending held
        events = [ev([0x90, 45, 90], 0.1r), ev(press, 0.2r), ev([0x80, 45, 0], 3r)]
        w, = render(events, voices: voices, count: 120) { |v| v.aftertouch }
        l, = render(events, voices: voices, count: 120, at: wire_at(40, :aftertouch))
        plain, = render(events, voices: voices, count: 120)
        # (the filter remembers what it played before for a while)
        expect(compare(w, l, 60)[0]).to be < 1e-6
        expect(compare(w, plain, 60)[0]).to be > 0.01
      end
    end
  end

  it 'takes the channel press held as the cable lands where the voice reads the pressure itself' do
    events = [ev([0x90, 45, 90], 0.1r), ev([0xd0, 100], 0.2r), ev([0x80, 45, 0], 3r)]
    own = ->(v, sound) { sound * (v.pressure * 0.2 + 0.8) }
    [1, 3].each do |voices|
      w, = render(events, voices: voices, count: 120, shape: own) { |v| v.aftertouch }
      l, = render(events, voices: voices, count: 120, shape: own, at: wire_at(40, :aftertouch))
      # (the filter remembers what it played before for a while)
      expect(compare(w, l, 60)[0]).to be < 1e-6
    end
  end

  it 'takes the velocity and key of the note held as the cable lands' do
    pending held
    events = [ev([0x90, 40, 20], 0.1r), ev([0x80, 40, 0], 0.2r), ev([0x90, 57, 110], 0.3r), ev([0x80, 57, 0], 3r)]
    { velocity: ->(v) { v.velocity }, keytrack: ->(v) { v.keytrack } }.each do |word, written|
      w, = render(events, voices: 1, count: 120, &written)
      l, = render(events, voices: 1, count: 120, at: wire_at(40, word))
      expect(compare(w, l, 60)[0]).to be < 1e-6
    end
  end

  it 'takes no press that ended, was reset, or belonged to an older note' do
    [
      [ev([0xd0, 100], 0.1r), ev([0xd0, 0], 0.2r)],
      [ev([0xd0, 100], 0.1r), ev([0xb0, 121, 0], 0.2r)],
      [ev([0x90, 45, 90], 0.05r), ev([0xa0, 45, 100], 0.1r), ev([0x80, 45, 0], 0.2r)],
    ].each do |before|
      events = before + [ev([0x90, 50, 90], 0.4r), ev([0x80, 50, 0], 3r)]
      w, = render(events, voices: 1, count: 120) { |v| v.aftertouch }
      l, = render(events, voices: 1, count: 120, at: wire_at(40, :aftertouch))
      expect(compare(w, l, 60)[0]).to be < 1e-6
    end
  end

  it 'keeps time through stolen voices, and on voices first played long after the wiring' do
    stolen = 6.times.flat_map { |i|
      t = 0.5r + i * 0.4r
      [ev([0x90, 45 + 3 * i, 30 + 15 * i], t), ev([0x80, 45 + 3 * i, 0], t + 0.7r), ev([0xd0, 127], t + 0.1r), ev([0xd0, 0], t + 0.2r)]
    }.sort_by(&:time)
    chord = [45, 49, 52, 56].flat_map { |n| [ev([0x90, n, n + 20], 3r), ev([0x80, n, 0], 3.6r)] } + [ev([0xd0, 127], 3.2r)]
    late = (notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3]).first(4) + chord).sort_by(&:time)
    { [stolen, 2] => 210, [late, 8] => 230 }.each do |(events, voices), count|
      { aftertouch: ->(v) { v.aftertouch }, velocity: ->(v) { v.velocity } }.each do |word, written|
        w, = render(events, voices: voices, count: count, &written)
        l, = render(events, voices: voices, count: count, at: wire_at(20, word))
        expect(compare(w, l, 21)[0]).to eq(0), "#{word}, #{voices} voices"
      end
    end
  end

  it 'keeps time through clip loops and seeks' do
    clip = MB::Sound.events([0r, 1/8r, 45, 0.3], [1/2r, 1/8r, 52, 0.95], length: 1r).loop
    seeks = { 130 => ->(s) { run(s) { seek 1.55r } }, 200 => ->(s) { run(s) { seek 3 } } }
    w, = render([], voices: 1, count: 360, clip: clip, at: seeks) { |v| v.velocity }
    l, = render([], voices: 1, count: 360, clip: clip, at: seeks.merge(wire_at(20, :velocity)))
    expect(compare(w, l, 21)[0]).to eq(0)
  end

  it 'plays in time after an undo and a redo! while the voice sleeps' do
    events = notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3])
    w, = render(events, voices: 1, count: 170) { |v| v.aftertouch }
    at = wire_at(20, :aftertouch).merge(80 => ->(s) { run(s) { undo } }, 85 => ->(s) { run(s) { redo! } })
    l, = render(events, voices: 1, count: 170, at: at)
    expect(compare(w, l, 90)[0]).to eq(0)
  end

  it "leaves a voice's own pressure in time, and two cables on one source" do
    events = notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3])
    own = ->(v, sound) { sound * (0.5 + 0.5 * v.pressure) }
    [1, 4].each do |voices|
      w, = render(events, voices: voices, count: 170, shape: own) { |v| v.aftertouch }
      l, = render(events, voices: voices, count: 170, shape: own, at: wire_at(20, :aftertouch))
      expect(compare(w, l, 21)[0]).to eq(0)

      two = { 20 => ->(s) { 2.times { run(s) { wire :"lead/lp4/cutoff", :aftertouch, 1.oct } } } }
      l, = render(events, voices: voices, count: 170, shape: own, at: two)
      # (two of one octave play as one of two, but for rounding)
      expect(compare(w, l, 21)[0]).to be < 1e-3
    end
  end

  it 'lets an unwired cable go: the voice plays and reads as before it' do
    events = notes([[0xd0, 127], 0.1])
    plain, = render(events, voices: 2, count: 170)
    off = wire_at(20, :aftertouch).merge(26 => ->(s) { run(s) { unwire :"lead/lp4/cutoff/aftertouch" } })
    l, places = render(events, voices: 2, count: 170, at: off)
    expect(places).to be_empty
    expect(compare(plain, l, 28)[0]).to eq(0)
  end

  it 'keeps a muted cable in step, back on at once from a sleeping voice' do
    events = notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3])
    { aftertouch: ->(v) { v.aftertouch }, velocity: ->(v) { v.velocity } }.each do |word, written|
      w, = render(events, voices: 1, count: 170, &written)
      at = wire_at(20, word).merge(
        22 => ->(s) { run(s) { mute :"lead/lp4/cutoff/#{word}" } },
        110 => ->(s) { run(s) { unmute :"lead/lp4/cutoff/#{word}" } }
      )
      l, = render(events, voices: 1, count: 170, at: at)
      # (the second note starts at block 120; the filter remembers a
      # little of the first, which played without the cable)
      expect(compare(w, l, 120)[0]).to be < 1e-3, word.to_s
    end
  end

  # The first 180 blocks from a track that waits for its bar, with +ops+ run
  # at a block each while it waits.
  def waiting(ops = {}, &written)
    clip = MB::Sound.events([0r, 1/8r, 45, 0.3], [1/2r, 1/8r, 52, 0.95], length: 1r).loop
    s = lead([], voices: 2, clip: clip, &written)
    run(s) {
      stop :lead
      seek 1.2r
      track(:pad, seq(rest).loop) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.amp_env } }
      bg :pad
      bg :lead, at: :bar
    }
    200.times.map { |i|
      ops[i]&.then { |op| run(s, &op) }
      s.process_buffer[0].dup
    }
  end

  it 'is on from the first sample of a track that was waiting for its bar as the cable was wired' do
    wired = { 10 => proc { wire :"lead/lp4/cutoff", :velocity, 2.oct } }
    diff, peak = compare(waiting { |v| v.velocity }, waiting(wired), 0)
    expect(peak).to be > 0.02
    expect(diff).to eq(0)
  end

  it 'leaves nothing of a cable taken out again while its track waits for its bar' do
    plain = waiting
    { unwire: proc { unwire :"lead/lp4/cutoff/velocity" }, undo: proc { undo } }.each do |label, out|
      got = waiting({ 10 => proc { wire :"lead/lp4/cutoff", :velocity, 2.oct }, 30 => out })
      diff, peak = compare(plain, got, 0)
      expect(peak).to be > 0.02
      expect(diff).to eq(0), label.to_s
    end
  end

  # (the voice is built again, the cable with it: its pressure node was
  # both the lane's own and the cable's, and moved twice as fast asleep)
  it 'keeps time on a voice built with the cable, once the track is stopped and played again' do
    clip = MB::Sound.events([0r, 1/8r, 45, 0.3], [1/2r, 1/8r, 52, 0.95], length: 1r, controls: { pressure: { points: [[0r, 0.0], [1/16r, 1.0], [1/2r, 0.3], [9/16r, 0.0]] } }).loop
    [1, 3].each do |voices|
      again = { 150 => ->(s) { run(s) { stop :lead } }, 200 => ->(s) { run(s) { bg :lead } } }
      w, = render([], voices: voices, count: 480, clip: clip, at: again) { |v| v.aftertouch }
      l, = render([], voices: voices, count: 480, clip: clip, at: again.merge(wire_at(20, :aftertouch)))
      diff, peak = compare(w, l, 201)
      expect(peak).to be > 0.02
      expect(diff).to eq(0)
    end
  end

  it "keeps a cable's amount in step as an LFO moves it" do
    # (no oscillator, which would pause with the voice: an envelope through
    # the filter; its wakes are inside buffers)
    still = ->(asleep) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        track(:lead, events([0r, 1/16r, 45, 0.3], [5/16r, 1/16r, 52, 0.9], length: 5/8r).loop) { |c|
          c.synth(voices: 1, skip_idle: asleep) { |v| (v.amp_env(0.004, 0.08, 0.4, 0.05) * 0.3).lp4(100).proc { |x| x } }
        }
        bg :lead
      }
      slept = 0
      out = 900.times.map { |i|
        run(s) {
          wire :"lead/lp4/cutoff", :velocity, 0.6.oct
          wire :"lead/lp4/cutoff/velocity.amount", 3.hz.lfo, 0.3.oct
        } if i == 80
        slept += 1 if s.container_track(:lead).synths.any? { |y| y.skipped_lanes.length == 1 }
        s.process_buffer[0].dup
      }
      [out, slept]
    }
    asleep, awake = still.call(true), still.call(false)
    expect([asleep[1] > 300, awake[1]]).to eq([true, 0])
    expect(compare(awake[0], asleep[0], 82)[0]).to be < 1e-6
  end

  it 'keeps time in a layer that sleeps while its voice plays (a sub-lane)' do
    # The filter is in a layer that wakes for notes above 45 only; the rest
    # of the voice rings on
    layer = ->(v, sound) { MB::Sound::GraphNode::SubLane.new(sound, notes: v, wake: ->(e) { e.type != :note_on || e.note > 45 }).outputs[0] + v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 2.5) * 0.1 }
    events = notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3])
    { aftertouch: ->(v) { v.aftertouch }, velocity: ->(v) { v.velocity } }.each do |word, written|
      w, = render(events, voices: 1, count: 170, shape: layer, &written)
      # (a cable on the layer's envelope, which changes nothing, has the
      # layer look again at what it reads)
      looks = { 60 => ->(s) { run(s) { %w[amp_env amp_env[1]].each { |k| wire :"lead/#{k}/decay", :velocity, 0 } } } }
      l, places = render(events, voices: 1, count: 170, shape: layer, at: wire_at(100, word).merge(looks))
      slept = places.filter_map { |pl| pl.synth.lane_graphs[0].grep(MB::Sound::GraphNode::SubLane).first&.skipped_samples }.max
      expect(slept).to be > 10_000
      # (the second note, which the layer wakes for, starts at block 120)
      expect(compare(w, l, 101)[0]).to be < 1e-3, word.to_s
    end
  end

  # Whole-knob cables (a graph node as the source) are read by the knob
  # every span, whatever the voices do.
  { 'a controller' => [->(n) { n.cc(1) }, [0xb0, 1, 127], [0xb0, 1, 0]], 'the pitch wheel' => [->(n) { n.bend }, [0xe0, 127, 127], [0xe0, 0, 64]] }.each do |name, (source, up, down)|
    it "answers #{name} from the first move after wiring" do
      events = notes([up, 0.1], [down, 0.3])
      land = { 20 => ->(s) {
        # (the moves on a stream of their own that starts now)
        moves = events.reject { |e| e.note_on? || e.note_off? }.map { |e| e.at(e.time - 20 * 800 / 48_000r) }
        node = source.call(MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(MIDIListSource.new(*moves))))
        run(s) { wire :"lead/lp4/cutoff", node, 2.oct }
      } }
      still, = render(events, voices: 1, count: 170)
      l, = render(events, voices: 1, count: 170, at: land)
      2.times do |i|
        first = ((0.5 + i * 1.5 + 0.12) * 60).ceil
        expect(compare(still[0...(first + 6)], l, first)[0]).to be > 0.005, "note #{i + 1}"
      end
    end
  end

  it 'keeps the source in step on a library instrument that sleeps' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*notes([[0xd0, 127], 0.1], [[0xd0, 0], 0.3], count: 3)))
    run(s) {
      track :lead, seq(rest).loop, MB::Sound::L.inst.acid
      bg :lead
      arm :lead
    }
    20.times { s.process_buffer }
    run(s) { wire :"lead/drive", :aftertouch, 2 }
    places = s.knob_named(:"lead/drive").cables.first.places
    pressure = places.flat_map { |pl| [pl.source, *pl.source.graph(include_tees: true)].grep(MB::Sound::Notes::Pressure) }.uniq
    3.times do |i|
      (((0.5 + i * 1.5 - 0.05) * 60).round - s.frame / 800).times { s.process_buffer }
      expect(places.map { |pl| pl.synth.skipped_lanes.length }.max).to be > 0 # (it sleeps between notes)
      expect(pressure.map(&:value).max).to eq(0)
      15.times { s.process_buffer }
      expect(pressure.map(&:value).max).to eq(1.0), "press #{i + 1}"
    end
  end
end
