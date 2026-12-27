require_relative '../../../../support/allocation_budget'

# What a DeviceOutput knows of each dropout without a probe, and a debug
# take's comments of them (ui-waves-2).
RSpec.describe(MB::Sound::DeviceOutput::DropoutLog, :aggregate_failures) do
  let(:entries) { described_class.instance_variable_get(:@entries) }

  around do |example|
    was = entries.dup
    entries.clear
    example.run
  ensure
    entries.replace(was)
  end

  it 'names the likely cause from where the time went' do
    q = { room: 0.05 }
    {
      gc: { away: 0.06, inside: 0.001, gc: 0.04, cpu: 0.055, others: 0.0 },
      render: { away: 0.06, inside: 0.001, gc: 0.004, cpu: 0.055, others: 0.03 },
      gvl: { away: 0.002, inside: 0.07, gc: 0.0, cpu: 0.002, others: 0.068 },
      waiting: { away: 0.06, inside: 0.001, gc: 0.0, cpu: 0.005, others: 0.001 },
      os_wake: { away: 0.002, inside: 0.07, gc: 0.0, cpu: 0.002, others: 0.001 },
      unknown: { away: 0.004, inside: 0.002, gc: 0.004, cpu: 0.004, others: 0.0 },
    }.each { |cause, t| expect(described_class.cause(**t, **q)).to eq(cause) }
  end

  it 'keeps a dropout between two writes, and nothing for a start, an idle output, or a write in time' do
    log = described_class.new
    log.wrote(10.0, 10.001, 2, 0.05)  # (the first write: whatever came before isn't known)
    log.wrote(10.005, 10.006, 2, 0.05)
    log.wrote(10.106, 10.107, 4, 0.05)
    log.wrote(20.0, 20.001, 5, 0.05)  # (ten seconds later: a new sound)
    log.pause
    log.wrote(20.7, 20.701, 6, 0.05)  # (the sound before ended on purpose)
    expect(entries.map { |e| [e.at, e.count] }).to eq([[10.107, 2]])
    expect(entries[0].away).to be_within(1e-9).of(0.1)
    expect(entries[0].text(10.0)).to match(/\A2 dropouts at 0\.11 s: \w+ \(100 ms outside of writes, 1 ms in them; GC \d+ ms, computing \d+ ms, other threads \d+ ms; queue 50 ms\)\z/)
    expect(described_class.since(11.0)).to eq([])
  end

  it 'counts from when the queue was last full, or ran dry' do
    log = described_class.new
    t = 10.0
    log.wrote(t, t + 0.005, 0, 0.05) # (waited for room: full)
    5.times { |i| log.wrote(t + 0.018 * (i + 1), t + 0.018 * (i + 1) + 0.00001, i == 4 ? 1 : 0, 0.05) }
    log.wrote(t + 0.108, t + 0.10801, 2, 0.05)
    expect(entries.map { |e| (e.away * 1000).round }).to eq([85, 18])
  end

  describe 'of a real output' do
    let(:grows) { false }
    let(:out) { grows ? MB::Sound::DeviceOutput.new(backends: [:null], profile: :default) : MB::Sound::DeviceOutput.new(backends: [:null], profile: :default, adaptive: false) }
    let(:block) { [Numo::SFloat.zeros(480)] * 2 }

    after { out.close }

    def spin(seconds)
      t = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID)
      nil while Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID) - t < seconds
    end

    # (each buffer a little too slow, none late by itself: the review of
    # ui-waves-2 found them all unknown)
    context 'whose queue grows' do
      let(:grows) { true } # (the cause goes by the queue as it was before that)

      it 'blames rendering when every buffer takes too long, against the queue that ran dry' do
        10.times { out.write(block) }
        queue = out.queue_limit / out.sample_rate
        expect { 60.times { (spin(0.014); out.write(block)) if entries.length < 3 } }.to output(/raising the output queue/).to_stderr
        expect(entries.length).to be >= 1
        expect(entries.map(&:cause).uniq).to eq([:render]), entries.map { |e| e.text(e.at) }.join("\n")
        expect(entries[0].queue).to be_within(1e-3).of(queue)
      end
    end

    it 'takes no marked end for a dropout' do
      10.times { out.write(block) }
      out.end_stream
      sleep 0.3
      out.write(block)
      expect(entries).to eq([])
    end
  end

  it 'sees a collection as the cause' do
    log = described_class.new
    t = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
    a = t.()
    log.wrote(a, a, 0, 0.001)
    3.times { GC.start }
    b = t.()
    log.wrote(b, t.(), 1, 0.001)
    expect(entries.map(&:cause)).to eq([:gc])
  end

  it 'allocates nothing on a write without a dropout' do
    log = described_class.new
    log.wrote(1.0, 1.0, 0, 0.05)
    m = AllocationBudget.measure(buffers: 100) { log.wrote(1.0, 1.0, 0, 0.05) }
    expect(m.objects_per_buffer).to be <= 0.1, m.report
  end

  it 'goes into a debug take under the line it came after, and not into a plain one' do
    clock = [1000.0]
    allow(MB::U).to receive(:clock_now) { clock[0] }
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false)
    take = MB::Sound::Take.new(session: session)
    e = ->(at, cause) { described_class.add(described_class::Entry.new(at: at, count: 1, cause: cause, away: 0.07, inside: 0.0, gc: 0.05, cpu: 0.06, others: 0.0, queue: 0.05)) }
    e.(999.0, :render) # (before the take)
    clock[0] = 1001.0
    take.line('1 + 1', binding)
    e.(1001.5, :gc)
    e.(1001.75, :os_wake)
    clock[0] = 1002.0
    take.line('2 + 2', binding)
    e.(1003.0, :waiting)
    clock[0] = 1004.0
    text = take.to_ruby(printed: true)
    expect(text.scan(/^    (\d \+ \d)$|^  # dropout at (\d\.\d\d s: \w+) \(/).map(&:compact).flatten).to eq(['1 + 1', '1.50 s: gc', '1.75 s: os_wake', '2 + 2', '3.00 s: waiting'])
    expect(text).to include('# Dropouts (DeviceOutput::DropoutLog)')
    path = tmp_path('take_dropouts.rb')
    File.write(path, text)
    expect(MB::Sound::Take::ConsoleReplay.entries(path).map(&:at)).to eq([0.0, 1.0])
    expect(take.to_ruby).not_to include('dropout')
  ensure
    session&.close
  end
end
