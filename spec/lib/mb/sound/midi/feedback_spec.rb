# Collects written messages with the virtual time they went out.
module FeedbackSpec
  class Output
    attr_reader :messages

    def initialize(clock)
      @clock = clock
      @messages = []
    end

    def write(m) = @messages << [@clock.call, m.to_a]
  end
end

RSpec.describe(MB::Sound::MIDI::Feedback) do
  let(:now) { [0.0] }
  let(:clock) { -> { now[0] } }
  let(:out) { FeedbackSpec::Output.new(clock) }
  let(:fb) { described_class.new(out, rates: { ring: 10 }, clock: clock) }

  def hex(list) = list.map { |_, m| m.map { |b| format('%02X', b) }.join(' ') }

  it 'writes NRPNs as four messages, pairs MSB first, controllers, and note-on LEDs' do
    fb.nrpn(16, 257, 8193)
    fb.nrpn(1, [1, 23], 0)
    fb.cc14(2, 7, 16_383)
    fb.cc(3, 74, 64)
    fb.note(16, 33, true)
    fb.note(16, 33, false)
    expect(hex(out.messages)).to eq([
      'BF 63 02', 'BF 62 01', 'BF 06 40', 'BF 26 01',
      'B0 63 01', 'B0 62 17', 'B0 06 00', 'B0 26 00',
      'B1 07 7F', 'B1 27 7F', 'B2 4A 40', '9F 21 7F', '9F 21 00',
    ])
    expect(fb.sent).to eq(13)
  end

  it 'holds a rate-limited value back and sends only the latest one when it is due' do
    fb.nrpn(16, 257, 1, kind: :ring)
    fb.nrpn(16, 257, 2, kind: :ring)
    fb.nrpn(16, 257, 3, kind: :ring)
    fb.nrpn(16, 258, 9, kind: :ring) # (another control: its own rate)
    expect(out.messages.length).to eq(8)
    expect(fb.coalesced).to eq(1)
    expect(fb.next_due).to be_within(1e-9).of(0.1)
    now[0] = 0.05
    expect(fb.flush).to eq(0)
    now[0] = 0.1
    expect(fb.flush).to eq(4)
    expect(hex(out.messages.last(4))).to eq(['BF 63 02', 'BF 62 01', 'BF 06 00', 'BF 26 03'])
    expect(fb.pending?).to eq(false)
  end

  it 'never splits an NRPN when two threads send at once' do
    out2 = Class.new { attr_reader :m; def initialize = @m = Queue.new; def write(x) = (@m << x.to_a; sleep(0.0001)) }.new
    f = described_class.new(out2)
    threads = 4.times.map { |t| Thread.new { 50.times { |i| f.nrpn(1, 256 + t, i) } } }
    threads.each(&:join)
    list = []
    list << out2.m.pop until out2.m.empty?
    expect(list.length).to eq(800)
    expect(list.each_slice(4).map { |g| g.map { |m| m[1] } }.uniq).to eq([[99, 98, 6, 38]])
  end

  it 'flushes on its own thread, and checks its arguments' do
    f = described_class.new(out, rates: { ring: 100 }).start
    f.nrpn(16, 257, 1, kind: :ring)
    f.nrpn(16, 257, 2, kind: :ring)
    # (the second value goes out, as the first or 10 ms after it)
    expect(wait_until(timeout: 2, poll: 0.005) { out.messages.last&.last == [0xBF, 38, 2] }).to eq(true)
    f.stop
    expect { fb.nrpn(0, 1, 1) }.to raise_error(ArgumentError, /channels are 1..16/)
    expect { fb.nrpn(1, 16_384, 1) }.to raise_error(ArgumentError, /NRPN numbers/)
    expect { fb.cc14(1, 32, 1) }.to raise_error(ArgumentError, /14-bit controller numbers are 0..31/)
    expect { fb.note(1, 60, 128) }.to raise_error(ArgumentError, /Velocities/)
  end
end
