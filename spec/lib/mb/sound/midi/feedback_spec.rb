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
    expect { fb.nrpn(0, 1, 1) }.to raise_error(ArgumentError, /count from 1/)
    expect { fb.nrpn(1, 16_384, 1) }.to raise_error(ArgumentError, /NRPN numbers/)
    expect { fb.cc14(1, 32, 1) }.to raise_error(ArgumentError, /14-bit controller numbers are 0..31/)
    expect { fb.note(1, 60, 128) }.to raise_error(ArgumentError, /Velocities/)
  end
end

# A timed output (as MIDI::Output on JACK) whose frame clock runs with the
# spec's virtual clock at 48 kHz.
module FeedbackSpec
  class TimedOutput < Output
    attr_reader :timed
    attr_accessor :refuse

    # (as the C queue: a group goes all or none)

    def initialize(clock, period: 1024)
      super(clock)
      @timed = []
      @period = period
      @refuse = false
    end

    def timed? = true
    def frame_time = (@clock.call * 48_000).round & 0xffff_ffff
    def frame_rate = 48_000
    def period = @period

    def write_group_at(frame, msgs)
      return false if @refuse

      msgs.each { |m| @timed << [frame, m.dup] }
      true
    end
  end
end

RSpec.describe(MB::Sound::MIDI::Feedback, 'on a timed output (JACK)') do
  let(:now) { [10.0] }
  let(:clock) { -> { now[0] } }
  let(:out) { FeedbackSpec::TimedOutput.new(clock) }
  let(:fb) { described_class.new(out, rates: { motor: 200 }, clock: clock) }

  def frame(t) = (t * 48_000).round

  it 'sends each value on the frame of the moment it was due plus one period, an NRPN on one frame in order' do
    # (a follow at 200 a second: a value every 5 ms, each flushed as queued)
    8.times do |i|
      now[0] = 10.0 + i * 0.005
      fb.nrpn(16, 129, 1000 + i, kind: :motor)
    end
    expect(out.messages).to eq([])
    expect(out.timed.length).to eq(32)
    groups = out.timed.each_slice(4).to_a
    expect(groups.map { |g| g.map(&:first).uniq.length }).to all(eq(1))
    expect(groups.map { |g| g.map { |_, b| b[1] } }).to all(eq([99, 98, 6, 38]))
    expect(groups.map { |g| g[0][0] }).to eq(8.times.map { |i| frame(10.0 + i * 0.005) + 1024 })
    expect(groups.map { |g| (g[2][1][2] << 7) | g[3][1][2] }).to eq((1000..1007).to_a)
    expect(fb.untimed).to eq(0)
  end

  it 'keeps the spacing of values held back by their rate, whenever the flush runs' do
    fb.nrpn(16, 129, 1, kind: :motor) # (out at 10.0)
    now[0] = 10.001
    fb.nrpn(16, 129, 2, kind: :motor) # (due at 10.005)
    now[0] = 10.0073 # (a late pass)
    expect(fb.flush).to eq(4)
    now[0] = 10.0101
    fb.nrpn(16, 129, 3, kind: :motor) # (due at 10.0101: 5.1 ms after the last went)
    frames = out.timed.each_slice(4).map { |g| g[0][0] - 1024 }
    expect(frames).to eq([frame(10.0), frame(10.005), frame(10.0101)])
  end

  it 'keeps a value the full timed queue refused for the next flush, whole, unless a newer one came' do
    out.refuse = true
    fb.nrpn(16, 129, 5, kind: :motor)
    fb.nrpn(16, 130, 7, kind: :motor)
    expect([out.timed, out.messages, fb.refused, fb.untimed]).to eq([[], [], 2, 0])
    expect(fb.pending?).to eq(true)
    now[0] = 10.002
    fb.nrpn(16, 130, 8, kind: :motor) # (a newer value for the second fader: it replaces the refused one)
    out.refuse = false
    now[0] = 10.006
    expect(fb.flush).to eq(8)
    values = out.timed.each_slice(4).map { |g| [g[1][1][2], (g[2][1][2] << 7) | g[3][1][2]] }
    expect(values).to contain_exactly([1, 5], [2, 8])
    expect(out.timed.each_slice(4).map { |g| g.map { |_, b| b[1] } }.uniq).to eq([[99, 98, 6, 38]])
    expect(out.messages).to eq([])
  end

  it 'writes plainly while JACK has no clock (the client closed)' do
    out.define_singleton_method(:frame_time) { nil }
    fb.note(16, 33, true)
    expect(out.timed).to eq([])
    expect(out.messages.map(&:last)).to eq([[0x9F, 33, 127]])
  end

  it 'counts the lead in periods of the server (LEAD)' do
    out256 = FeedbackSpec::TimedOutput.new(clock, period: 256)
    described_class.new(out256, clock: clock).cc(1, 7, 100)
    expect(out256.timed).to eq([[frame(10.0) + 256 * described_class::LEAD, [0xB0, 7, 100]]])
  end
end
