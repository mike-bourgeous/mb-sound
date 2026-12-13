require 'json'

# MIDI event logs (midi-port-list-1): bin/midi/midi_events.rb --save writes
# them, and replays read them back as a Source with the same bytes at the
# same times.
RSpec.describe(MB::Sound::MIDI::EventLog, :aggregate_failures) do
  def log = MB::Sound::MIDI::EventLog
  def midi = MB::Sound::MIDI

  # One of every kind of message, at times with JACK-frame and microsecond
  # denominators (and an Integer second).
  def every_kind
    [
      [[0x90, 60, 100], Rational(4800, 48_000)],
      [[0x80, 60, 64], Rational(9601, 48_000)],
      [[0x99, 36, 120], Rational(250_001, 1_000_000)],
      [[0xA0, 61, 33], Rational(3, 10)],
      [[0xB0, 74, 100], Rational(1, 3)],
      [[0xC2, 4], Rational(1, 2)],
      [[0xD0, 77], Rational(7, 12)],
      [[0xE0, 0, 0x40], Rational(2, 3)],
      [[0xE1, 0, 0], Rational(3, 4)],
      [[0xF0, 0x7E, 0x7F, 0x06, 0x01, *Array.new(40) { |i| i }, 0xF7], 1r],
      [[0xF1, 0x23], Rational(41, 40)],
      [[0xF2, 0x10, 0x01], Rational(21, 20)],
      [[0xF3, 5], Rational(43, 40)],
      [[0xF6], Rational(11, 10)],
      [[0xF8], Rational(9, 8)],
      [[0xFA], Rational(23, 20)],
      [[0xFE], Rational(47, 40)],
      [[0xFC], Rational(6, 5)],
    ].map { |b, t| midi::Event.parse(b, time: t) }
  end

  def write_log(path, events, **header)
    w = log::Writer.create(path, script: 'spec', timing: :exact, rate: 48_000, sources: ['Pad Box:Pads Out'], **header)
    events.each { |e| e.type == :param ? w.derived(e) : w.event(e, frame: 1000 + (e.time * 48_000).floor) }
    w.notice('clock stopped', 1.25)
    w.close
    w.path
  end

  def lines(path) = File.readlines(path).map { |l| JSON.parse(l) }

  it 'writes every kind of event and reads the same bytes at the same times back' do
    events = every_kind
    path = write_log(tmp_path('all.jsonl'), events)
    rows = lines(path)
    expect(rows[0]).to include('type' => 'header', 'format' => log::FORMAT, 'version' => 1, 'timing' => 'exact', 'rate' => 48_000, 'sources' => ['Pad Box:Pads Out'], 'mb_sound' => MB::Sound::VERSION)
    expect(rows[0]['start']).to match(/\A\d{4}-\d\d-\d\dT/)
    expect(rows.length).to eq(1 + events.length + 1)
    expect(rows.last).to eq('notice' => 'clock stopped', 'time' => 1.25)

    note_on, note_off, drum, poly, cc, program, pressure, bend_up, bend_down, sysex, mtc, spp, song = rows[1..13]
    expect(note_on).to eq('time' => 0.1, 'frame' => 5800, 'port' => 0, 'bytes' => '90 3C 64', 'ch' => 1, 'kind' => 'note on', 'number' => 60, 'value' => 100, 'name' => 'C4')
    expect(note_off).to include('bytes' => '80 3C 40', 'kind' => 'note off', 'exact' => '9601/48000')
    expect(Rational(note_off['time'].to_s)).not_to eq(Rational(9601, 48_000)) # (why exact is there)
    expect(drum).not_to include('exact') # (microseconds read back from the decimal)
    expect(drum).to include('ch' => 10, 'number' => 36, 'value' => 120)
    expect(poly).to include('kind' => 'poly pres', 'number' => 61, 'value' => 33)
    expect(cc).to include('kind' => 'cc', 'number' => 74, 'value' => 100, 'name' => 'Brightness', 'exact' => '1/3')
    expect(program).to include('ch' => 3, 'kind' => 'program', 'number' => 5) # (counted from 1)
    expect(pressure).to include('kind' => 'pressure', 'value' => 77)
    expect([bend_up['value'], bend_down['value']]).to eq([0, -8192])
    expect(sysex).to include('kind' => 'sysex', 'length' => 46, 'time' => 1.0)
    expect(sysex['bytes']).to eq("F0 7E 7F 06 01 #{(0...40).map { |i| format('%02X', i) }.join(' ')} F7") # (the whole message)
    expect(sysex).not_to include('ch')
    expect([mtc['value'], spp['value'], song['value']]).to eq([0x23, 0x90, 5])

    src = midi::EventLogSource.new(path)
    expect(src.header['sources']).to eq(['Pad Box:Pads Out'])
    expect(src.cut?).to eq(false)
    got = src.events
    expect(got.map(&:bytes)).to eq(events.map(&:bytes))
    expect(got.map(&:time)).to eq(events.map(&:time)) # (exact Rationals)
    expect(got.map(&:time)).to all(be_a(Rational))
  end

  it 'leaves names out with names: false and never replaces a file' do
    path = tmp_path('n.jsonl')
    first = write_log(path, every_kind.first(2), names: false)
    second = write_log(path, every_kind.first(1))
    expect(first).to eq(path)
    expect(second).to eq(path.sub(/\.jsonl\z/, '-2.jsonl'))
    expect(lines(first)[0]).to include('sources' => nil, 'source_count' => 1, 'names' => false)
    expect(File.read(first)).not_to include('Pad Box')
    expect(lines(second).length).to eq(3)
  end

  it 'reads a log cut short up to its last whole line, and refuses other text' do
    path = write_log(tmp_path('cut.jsonl'), every_kind)
    text = File.read(path)
    File.write(path, text[0...(text.rindex('{"time"') + 20)]) # (cut inside the last event line)
    src = midi::EventLogSource.new(path)
    expect(src.cut?).to eq(true)
    expect(src.events.length).to eq(every_kind.length - 1)

    bad = tmp_path('bad.jsonl')
    File.write(bad, text.lines.first + "nonsense\n" + text.lines[1])
    expect { midi::EventLogSource.new(bad) }.to raise_error(ArgumentError, /bad\.jsonl:2: not a line of an event log/)
    other = tmp_path('other.jsonl')
    File.write(other, %({"a":1}\n))
    expect { midi::EventLogSource.new(other) }.to raise_error(ArgumentError, /isn't an mb-sound MIDI event log/)
  end

  it 'is a Stream source for Stream.for and RealtimeReader, and a file to graph documents' do
    path = write_log(tmp_path('s.jsonl'), every_kind)
    expect(midi::Stream.for(path).source).to be_a(midi::EventLogSource)
    expect(midi::RealtimeReader.file?(path)).to eq(true)
    reader = midi::RealtimeReader.new(path, fast: true)
    expect(reader.file?).to eq(true)
    got = []
    while (events = reader.read(realtime: true))
      got.concat(events)
    end
    expect(got.map(&:bytes)).to eq(every_kind.map(&:bytes))

    ctx = MB::Sound::GraphIO::FileGuard::Context.new(File.dirname(path), 'a document', nil, nil)
    outside = MB::Sound::GraphIO::FileGuard.register(+'../s.jsonl', ctx)
    expect { midi::EventLogSource.new(outside) }.to raise_error(MB::Sound::GraphIO::FileError)
  end

  # (an NRPN, a 14-bit pair, and notes: what a Stream decodes from them)
  def param_events
    t = ->(ms) { Rational(ms, 1000) }
    [
      [[0xB0, 99, 1], t.(10)], [[0xB0, 98, 23], t.(10)], [[0xB0, 6, 64], t.(11)], [[0xB0, 38, 0], t.(11)],
      [[0x90, 60, 100], t.(20)],
      [[0xB0, 6, 65], t.(30)], [[0xB0, 38, 5], t.(30)],
      [[0xB1, 1, 10], t.(40)], [[0xB1, 33, 20], t.(40)],
      [[0x80, 60, 0], t.(50)],
      [[0xB0, 96, 1], t.(60)],
    ].map { |b, time| midi::Event.parse(b, time: time) }
  end

  # Reads +source+ through a Stream (CC 1 paired with 33) in +frames+-frame
  # reads at 48 kHz; every event, raw and decoded.
  def stream_events(source, frames)
    stream = midi::Stream.new(source)
    stream.param_decoder.pair(1)
    r = stream.reader
    out = []
    out.concat(r.next(Rational(frames, 48_000))) until r.ended?
    out
  end

  def log_stream(path, events)
    w = log::Writer.create(path, script: 'spec', timing: :exact, rate: 48_000, sources: ['Pad Box:Pads Out'])
    events.each { |e| e.type == :param ? w.derived(e) : w.event(e) }
    w.close
    w.path
  end

  it 'replays the same events at any read size, and decodes the same parameters its derived lines recorded' do
    original = midi::EventLogSource.new(log_stream(tmp_path('raw.jsonl'), param_events))
    live = stream_events(original, 800)
    expect(live.count { |e| e.type == :param }).to eq(4) # (two NRPN values, the pair, the step)
    path = log_stream(tmp_path('live.jsonl'), live)
    derived = lines(path).select { |h| h['derived'] }
    expect(derived.map { |h| [h['kind'], h['number'], h['value'], h['from']] }).to eq([
      ['nrpn', 151, 8192, [1, 2, 3, 4]],
      ['nrpn', 151, 8325, [7, 8]],
      ['cc14', 1, 1300, [10, 11]],
      ['nrpn', 151, 8326, [14]],
    ])
    expect(derived.last['step']).to eq(1)

    [64, 256, 800].each do |frames|
      replay = stream_events(midi::EventLogSource.new(path), frames)
      expect(replay.map { |e| [e.time, e.type, e.bytes, e.param] }).to eq(live.map { |e| [e.time, e.type, e.bytes, e.param] }), "#{frames}-frame reads"
      again = log_stream(tmp_path("again#{frames}.jsonl"), replay)
      expect(lines(again).drop(1)).to eq(lines(path).drop(1)) # (derived lines included)
    end
  end

  it 'gives live JACK events their frames when asked to keep them' do
    input = Struct.new(:raw) {
      def read_raw = raw.shift(raw.length)
      def frame_times? = true
      def frame_rate = 48_000
      def close = nil
    }.new([[100, "\x90<d".b], [228, "\xB0\x07\x10".b], [229, "\xB0\x07\x10".b]])
    src = midi::LiveSource.new(input, latency: 0.01).keep_frames!
    events = src.read(0, 1)
    expect(events.length).to eq(3)
    expect(events.map { |e| src.take_frame(e.bytes) }).to eq([100, 228, 229]) # (equal messages in order)
    expect(src.take_frame("\xB0\x07\x10".b)).to be_nil
    expect(midi::LiveSource.new(input).take_frame("\x90<d".b)).to be_nil # (not kept)
  end
end
