require_relative '../../../../support/fake_surface'

RSpec.describe(MB::Sound::Surface::Link) do
  before(:context) { @jack_error = JackDummy.start(period: 64) }
  after(:context) { JackDummy.stop }
  around(:each) do |ex|
    saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
    ENV['JACK_CLIENT_NAME'] = 'mbspec_surfacelink'
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end
  before(:each) do
    skip @jack_error if @jack_error
    @surface = FakeSurface.new('mbspec_unit')
    @profile = MB::Sound::BControl::Profile.new
    @link = described_class.new(@profile, 'mbspec_unit', api: :jack)
    @events = []
    @link.model.on_event { |e| @events << e }
  end
  after(:each) do
    @link&.close
    @surface&.close
    MB::Sound::Jack.close
  end

  it 'warms its reading path at connect without touching the device or its model' do
    # (the constructor warmed already; once more with every event counted)
    expect(@link.model.counts.values.sum).to eq(0)
    @link.warm(rounds: 2)
    expect(@events).to eq([])
    expect(@link.model.counts.values.sum).to eq(0)
    expect(@link.received).to eq(0)
    expect(@link.model.value(:fader1)).to be_nil
    expect(@surface.received).to eq([])
  end

  it 'passes every POLL instead of IDLE while a busy_while block says so (a motor follow ticks on its passes)' do
    passes = []
    tick = @link.on_tick { |t| passes << t }
    busy = false
    check = @link.busy_while { busy }
    count = lambda do
      passes.clear
      wait_until!('two passes', timeout: 5) { passes.length >= 2 }
      first = passes.last
      wait_until!('0.3 s of passes', timeout: 5) { passes.last - first >= 0.3 }
      passes.count { |t| t >= first } - 1
    end
    idle = count.call
    busy = true
    fast = count.call
    @link.off_busy(check)
    @link.off_tick(tick)
    expect(idle).to be <= 20 # (IDLE: 20 ms, 15 passes in 0.3 s)
    expect(fast).to be >= 50 # (POLL: 2 ms plus the pass; a motor follow sent 50 positions a second at IDLE)
  end

  it 'sets a fake unit up: global setup read, base preset uploaded line by line, values asked for' do
    line = @profile.setup(@link)
    expect(line).to match(/\Asysex: sent 235 messages .* every one acknowledged\z/)
    expect(@profile.dead_time).to eq(0.1)
    expect(@link.model.quiet).to be_within(1e-9).of(0.15)
    expect(@profile.differences(@surface.uploaded)).to eq([])
    back = @profile.read_preset(@link)
    expect(@profile.differences(back)).to eq([]) # (the fake dumps what it holds)
    expect(@profile.status.first).to include('dead time 100 ms')
  end

  describe 'answers of several lines, waited for per line (MIDI::ReplyWait)' do
    before do
      stub_const('MB::Sound::MIDI::ReplyWait::FIRST', 0.5)
      stub_const('MB::Sound::MIDI::ReplyWait::GAP', 0.25)
    end

    let(:dump) { ['$rev F1', '$preset', *(1..26).map { |i| "  .name 'line #{i}'" }, '$end'] }

    it 'reads a slow dump to its end, however long it takes in all' do
      @surface.dump_lines = dump
      @surface.dump_pace = 0.05 # (29 lines: ~1.45 s, past FIRST and GAP together several times)
      t = MB::U.clock_now
      texts = @link.request_lines(MB::Sound::BControl.request(:preset), what: 'the read back')
      expect(texts).to eq(dump)
      expect(MB::U.clock_now - t).to be > 1.0
    end

    it 'fails a dump that stalls mid-way after the gap, saying how many lines came and which was last' do
      @surface.dump_lines = dump
      @surface.dump_stop_after = 10
      expect { @profile.read_preset(@link) }
        .to raise_error(MB::Sound::MIDI::ReplyWait::Timeout, %r{\Athe unit's preset read back stopped after 10 messages \(the last: "\.name 'line 8'"\): nothing more for 0\.25 s\z})
    end

    it 'fails after the first-line wait when nothing answers' do
      @surface.dump_silent = true
      expect { @profile.read_preset(@link) }.to raise_error(MB::Sound::MIDI::ReplyWait::Timeout, "no answer to the unit's preset read back in 0.5 s")
    end
  end

  it 'stops an upload at a line the unit refuses, saying which, why, what the unit holds, and the way back' do
    @surface.errors[3] = 11
    line = @profile.upload(@link)
    expect(line).to eq("sysex: failed after 4 of 235 messages to mbspec_surfacelink:mbspec_unit_in: message 4 (line 3: .snapshot off): " \
                       'the unit answered error 11 (valoutofrange: argument value out of range).  ' \
                       "The unit's working preset holds the 3 lines it accepted before that (\".name 'mb-sound surface        '\" the last): " \
                       'a mix of the base preset and what was there; select a preset on the unit (PRESET < then >) to get its stored one back, ' \
                       'or surface.reload to try again.')
    expect(@surface.received.length).to eq(4)
  end

  # (his take, 2026-12-27: `learn` switched the latency while the unit was set
  # up, the output reopened, and message 113 of 235 got no reply)
  it 'sends the base preset once more where a message got lost on the way, and only once' do
    @surface.lost[112] = 1
    line = @profile.setup(@link)
    expect(line).to match(/\Asysex: sent 235 messages .* \(sent twice: message 113 got no reply the first time\)\z/)
    expect(@surface.received.length).to be > 235 + 113
    expect(@profile.differences(@surface.uploaded)).to eq([])

    @surface.lost[112] = 5
    expect(@profile.upload(@link)).to match(/\Asysex: failed after 113 of 235 .*surface\.reload to try again/)
    expect(@surface.lost[112]).to eq(3)
  end

  it 'turns what the unit sends into surface events, and feedback into its messages' do
    @surface.send_nrpn(131, 8192)
    @surface.send_note(33, true)
    wait_until!('the press', poll: 0.002) { @events.any? { |e| e.type == :press } }
    @surface.send_note(33, false)
    @surface.send_bytes([0xB0, 7, 1]) # (not the base preset's)
    @surface.send_bytes([0xB5, 123, 0]) # (EDIT + EXIT's panic: dropped)
    wait_until!('the stray', poll: 0.002) { @events.any? { |e| e.type == :stray } }
    expect(@events.map(&:to_s)).to eq(['move fader 3 0.5', 'press upper row 1', "release upper row 1 #{@events[2].duration} s", 'stray B0 07 01'])

    @link.model.set(:encoder4, 0.25)
    @link.model.led(:page2, :on)
    wait_until!('the values', poll: 0.002) { @surface.nrpn[[16, 260]] && @surface.leds[[16, 58]] }
    expect(@surface.nrpn).to eq({ [16, 260] => 4096 })
    @link.model.led(:page2, :off)
    wait_until!('the LED off', poll: 0.002) { @surface.leds[[16, 58]] == false }
  end

  it 'resyncs when the preset comes back (the hello), and takes a snapshot without moves' do
    @profile.upload(@link)
    @link.model.set(:fader2, 0.5)
    @link.model.set(:encoder1, 1.0)
    wait_until!('the values', poll: 0.002) { @surface.nrpn.length == 2 }
    @link.model.on_event { |e| @link.model.resync if e.type == :hello }
    n = @surface.received.length
    @surface.select_preset
    wait_until!('the resync', poll: 0.002) { @surface.received.length >= n + 8 }
    expect(@events.map(&:type)).to include(:hello)

    @link.model.forget_values
    @profile.sync(@link)
    wait_until!('the snapshot', timeout: 2, poll: 0.005) { @events.any? { |e| e.type == :snapshot } }
    expect(@events.map(&:type)).not_to include(:move)
    expect(@link.model.value(:fader2)).to be_within(1e-4).of(0.5)
    expect(@link.model.value(:encoder1)).to eq(1.0)
  end
end
