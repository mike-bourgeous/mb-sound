# One port per MIDI source in a process (midi-clock-flood-1): during a
# clock flood the maintainer's console had three JACK input ports, two on
# the same source, because `surface 'mioXL Korg KRONOS'`, `arm ...,
# input: 'mioXL Korg KRONOS'`, and an earlier `midi('KRONOS')` each opened
# one.  Openers of a source by name now share one port (Input::Share),
# each with a reader of its own.
RSpec.describe(MB::Sound::MIDI::Input::Share, :aggregate_failures) do
  before(:context) { @jack_error = JackDummy.start }
  after(:context) { JackDummy.stop }
  before(:each) { skip @jack_error if @jack_error }

  let(:fa) { MB::Sound::FastAudio }

  before(:each) do
    @opened = []
    @sender = MB::Sound::MIDI::Output.new(api: :jack, port_name: "kronos#{rand(1 << 16)}_out", same_key: :raw)
    @opened << @sender
  end

  after(:each) do
    @opened.reverse_each { |x| x.close rescue nil }
    MB::Sound::MIDI::Input::Share.ports.each_value { |p| p.readers.each(&:close) }
  end

  # The sender's port as sources list it
  def source = @sender.port

  def open_reader(words, **opts)
    MB::Sound::MIDI::Input.shared(connect: words, api: :jack, from_env: false, **opts).tap { |r| @opened << r }
  end

  def read_until(reader, count, seconds = 3)
    got = []
    deadline = MB::U.clock_now + seconds
    while got.length < count && MB::U.clock_now < deadline
      got.concat(reader.read_raw.map { |t, b| [t, b.bytes] })
      sleep 0.005
    end
    got
  end

  # Sends until both readers have heard the connection (the first
  # messages after connecting can go before JACK links the ports)
  def wait_linked(*readers)
    deadline = MB::U.clock_now + 5
    until readers.all? { |r| !read_until(r, 1, 0.05).empty? } || MB::U.clock_now > deadline
      @sender.write([0xB0, 119, 0])
    end
    sleep 0.05
    readers.each(&:read_raw)
  end

  it 'opens one port for every name of a source, each reader getting every message' do
    short = source.split(':').last
    a = open_reader(short)
    b = open_reader(source)
    expect(a).to be_a(described_class::Reader)
    expect(b.input).to equal(a.input)
    expect(described_class.ports.length).to eq(1)
    expect(MB::Sound::Jack.connections(source).length).to eq(1) # (one of our ports, not two)
    wait_linked(a, b)

    msgs = [[0x90, 60, 100], [0xF8], [0xB0, 1, 64], [0xFE], [0x80, 60, 0]]
    msgs.each { |m| @sender.write(m) }
    kept = msgs.reject { |m| MB::Sound::MIDI::Input.timing_message?(m) }
    ga = read_until(a, kept.length)
    gb = read_until(b, kept.length)
    expect(ga.map(&:last)).to eq(kept)
    expect(gb).to eq(ga) # (the same messages on the same frames)
    expect(a.timing_dropped).to eq(2)
  end

  it 'keeps timing messages for a reader that asks, and drops them for the others' do
    plain = open_reader(source)
    rt = open_reader(source, realtime: true)
    expect(plain.input.realtime?).to eq(true) # (kept at the port while a reader wants them)
    wait_linked(plain, rt)
    msgs = [[0xF8], [0x90, 60, 100], [0xF8], [0xFE], [0x80, 60, 0]]
    msgs.each { |m| @sender.write(m) }
    expect(read_until(rt, msgs.length).map(&:last)).to eq(msgs)
    expect(read_until(plain, 2).map(&:last)).to eq([[0x90, 60, 100], [0x80, 60, 0]])
    expect(plain.timing_dropped).to eq(3)
    rt.close
    expect(plain.input.realtime?).to eq(false) # (back to dropping in C)
  end

  it 'wakes a waiting reader when another reader\'s read took its messages, and closes the port with its last reader' do
    a = open_reader(source)
    b = open_reader(source)
    wait_linked(a, b)
    expect(b.wait_readable(0.02)).to eq(false)
    @sender.write([0x90, 64, 90])
    expect(read_until(a, 1).map(&:last)).to eq([[0x90, 64, 90]]) # (a's read takes b's copy off the port)
    t = MB::U.clock_now
    expect(b.wait_readable(1)).to eq(true)
    expect(MB::U.clock_now - t).to be < 0.1
    expect(b.read_raw.map { |_, s| s.bytes }).to eq([[0x90, 64, 90]])

    input = a.input
    a.close
    expect(input.closed?).to eq(false)
    @sender.write([0x80, 64, 0])
    expect(read_until(b, 1).map(&:last)).to eq([[0x80, 64, 0]])
    b.close
    expect(input.closed?).to eq(true)
    expect(described_class.ports).to be_empty

    # A new opener gets a new port
    c = open_reader(source)
    expect(c.input).not_to equal(input)
  end

  it 'gives words that match no source, and no words, an input of their own' do
    expect { @lonely = open_reader('no such port anywhere') }.to output(/No MIDI source matches/).to_stderr
    expect(@lonely).to be_a(MB::Sound::MIDI::Input)
    expect(@lonely.connected_to).to be_nil
    virtual = open_reader(nil)
    expect(virtual).to be_a(MB::Sound::MIDI::Input)
    expect(described_class.ports).to be_empty
  end

  it 'shares the port between live sources opened by different words' do
    s1 = MB::Sound::MIDI::LiveSource.new(connect: source.split(':').last, api: :jack, from_env: false, timing: :asap)
    s2 = MB::Sound::MIDI::LiveSource.new(connect: source, api: :jack, from_env: false, timing: :asap)
    @opened.push(s1, s2)
    expect(s2.input.input).to equal(s1.input.input)
    wait_linked(s1.input, s2.input)
    @sender.write([0x90, 62, 80])
    got = [s1, s2].map { |s|
      deadline = MB::U.clock_now + 3
      ev = []
      n = 0
      while ev.empty? && MB::U.clock_now < deadline
        ev = s.read(Rational(n, 100), Rational(n + 1, 100))
        n += 1
        sleep 0.005
      end
      ev.map { |e| e.bytes.bytes }
    }
    expect(got).to eq([[[0x90, 62, 80]], [[0x90, 62, 80]]])
  end
end
