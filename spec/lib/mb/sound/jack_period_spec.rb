# The JACK server's period and our outputs (live-low-1, the maintainer,
# 2026-12-03: "I'd like to update the Jack client to ask for a lower
# quantum and, if necessary, make it pipewire-aware").  A dummy jackd at
# 1024-frame periods: our outputs follow a period change made while they
# play, and the period request (Jack.ask_period) is made only under
# PipeWire's JACK (stubbed here: on jackd, jack_set_buffer_size changes the
# period of every client, which is what these examples use as the outside
# change).  spec/lib/mb/sound/pipewire_period_spec.rb runs the request
# against a real PipeWire daemon where one is installed.
RSpec.describe('JACK periods', :aggregate_failures) do
  JACK_PERIOD_ENV_NAMES = %w[AUDIO_BACKEND OUTPUT_DEVICE DEVICE JACK_CLIENT_NAME AUDIO_PROFILE AUDIO_ASK_PERIOD AUDIO_ADAPTIVE
                 PIPEWIRE_QUANTUM PIPEWIRE_LATENCY PIPEWIRE_PROPS].freeze

  around(:each) do |ex|
    saved = JACK_PERIOD_ENV_NAMES.to_h { |k| [k, ENV.delete(k)] }
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  before(:context) { @jack_error = JackDummy.start(period: 1024) }
  after(:context) { JackDummy.stop }

  before(:each) do
    skip @jack_error if @jack_error
    ENV['JACK_CLIENT_NAME'] = "mbspec_period#{rand(1 << 20)}"
    @opened = []
  end

  after(:each) do
    @opened.each(&:close)
    MB::Sound::Jack.close
    # (the next example's server starts at 1024 again; a negative message
    # expectation of the example would refuse the call)
    RSpec::Mocks.space.proxy_for(MB::Sound::FastAudio).reset
    MB::Sound::Jack.open
    MB::Sound::FastAudio.jack_set_buffer_size(1024)
    MB::Sound::Jack.close
  end

  def output(**kw)
    MB::Sound::DeviceOutput.new(backends: [:jack], **kw).tap { |o| @opened << o }
  end

  def server_period = MB::Sound::Jack.info[:buffer_size]

  # Writes silence until the block is true (or the wait times out).
  def write_until(o, timeout: 5)
    buf = [Numo::SFloat.zeros(o.buffer_size)] * 2
    deadline = MB::U.clock_now + timeout
    o.write(buf) until yield || MB::U.clock_now > deadline
    yield
  end

  it 'follows a period change while playing: the playback, the latency, and the queue' do
    o = output(profile: :low)
    # (the growth to 1024 can run the 512-frame queue dry once before the
    # writer hears of it: a held queue's dim line)
    allow(o).to receive(:say)
    expect(o.period).to eq(1024)
    expect(o.queue_limit).to eq(2048) # (two periods, more than :low's 512)
    expect(o.base_queue).to eq(2048)
    expect(o.asked_period).to be_nil # (not PipeWire: nothing asked)

    played = o.frames_played
    expect(MB::Sound::FastAudio.jack_set_buffer_size(256)).to eq(0)
    expect(write_until(o) { o.period == 256 }).to eq(true)
    expect(o.queue_limit).to eq(512)
    expect(o.base_queue).to eq(512)
    expect(o.adapt_state[:ceiling]).to eq(1024)
    expect(o.latency).to be < 0.02
    expect(write_until(o) { o.frames_played > played + 9600 }).to eq(true) # (still playing)

    MB::Sound::FastAudio.jack_set_buffer_size(1024)
    expect(write_until(o) { o.period == 1024 }).to eq(true)
    expect(o.queue_limit).to eq(2048)
    played = o.frames_played
    expect(write_until(o) { o.frames_played > played + 9600 }).to eq(true)
    expect(MB::Sound::Jack.info[:period_changes]).to be >= 2
  end

  it 'asks nothing of a real jackd' do
    expect(MB::Sound::Jack).not_to receive(:apply_period)
    o = output(profile: :low)
    expect(MB::Sound::Jack.pipewire?).to eq(false)
    expect(MB::Sound::Jack.asking?).to eq(false)
    expect(o.asked_period).to be_nil
    expect(server_period).to eq(1024)
  end

  context 'under PipeWire (stubbed)' do
    before(:each) { allow(MB::Sound::Jack).to receive(:pipewire?).and_return(true) }

    it 'asks for its write size when the server period is larger, and follows the outputs open' do
      low = output(profile: :low)
      expect(server_period).to eq(256) # (asked before the playback opened)
      expect(low.period).to eq(256)
      expect(low.queue_limit).to eq(512)
      expect(low.asked_period).to eq(256)

      # latency :default after :low: the new output opens before the old
      # one closes, so the server never goes back to 1024 in between
      default = output(profile: :default)
      expect(server_period).to eq(256)
      low.close
      expect(MB::Sound::Jack.asked_period).to eq(512)
      expect(write_until(default) { default.period == 512 }).to eq(true)
      expect(default.queue_limit).to eq(2400)

      # the last output takes the request back (0: PipeWire's way; jackd
      # refuses it, so the server is put back in the after block)
      allow(MB::Sound::FastAudio).to receive(:jack_set_buffer_size).and_call_original
      default.close
      expect(MB::Sound::FastAudio).to have_received(:jack_set_buffer_size).with(0)
      expect(MB::Sound::Jack.asked_period).to be_nil
    end

    it 'leaves the period alone when the server already pulls no more than the writes' do
      MB::Sound::Jack.open
      MB::Sound::FastAudio.jack_set_buffer_size(256)
      expect(MB::Sound::FastAudio).not_to receive(:jack_set_buffer_size)
      o = output(profile: :default)
      expect(o.asked_period).to be_nil
    end

    # (the maintainer, 2026-12-06: "So yes I would like every profile to
    # ask"; until then only :low asked)
    it 'asks for every profile, and nothing with ask_period: false or AUDIO_ASK_PERIOD=0' do
      expect(MB::Sound::DeviceOutput::PROFILES.keys).to eq(%i[low default video safe])
      { default: 512, video: 400, safe: 800 }.each do |profile, frames|
        o = output(profile: profile)
        expect(o.ask_period?).to eq(true)
        expect(o.asked_period).to eq(frames), profile.inspect
        expect(server_period).to eq(frames)
        o.close
        MB::Sound::FastAudio.jack_set_buffer_size(1024) # (the release asked for 0, which jackd refuses)
        expect(server_period).to eq(1024)
      end
      expect(output(profile: :low).ask_period?).to eq(true)
      expect(output(profile: :safe, ask_period: false).ask_period?).to eq(false)
      ENV['AUDIO_ASK_PERIOD'] = '0'
      expect(output(profile: :low, ask_period: true).ask_period?).to eq(false)
      ENV['AUDIO_ASK_PERIOD'] = '1' # (no longer means anything: every profile asks)
      expect(output(profile: :video).ask_period?).to eq(true)
    end

    it "leaves an environment quantum of the same size or smaller alone, and turns off with ask_period: false or AUDIO_ASK_PERIOD=0" do
      expect(MB::Sound::FastAudio).not_to receive(:jack_set_buffer_size)
      ENV['PIPEWIRE_QUANTUM'] = '256/48000'
      expect(output(profile: :low).asked_period).to be_nil
      ENV['PIPEWIRE_QUANTUM'] = '128/48000'
      expect(output(profile: :low).asked_period).to be_nil
      ENV['PIPEWIRE_QUANTUM'] = 'lots' # (not frames/rate: the user's choice)
      expect(output(profile: :low).asked_period).to be_nil
      ENV.delete('PIPEWIRE_QUANTUM')
      ENV['PIPEWIRE_LATENCY'] = '128/48000'
      expect(output(profile: :low).asked_period).to be_nil
      ENV.delete('PIPEWIRE_LATENCY')
      ENV['PIPEWIRE_PROPS'] = '{ node.force-quantum = 2048 }' # (always the user's choice)
      expect(output(profile: :low).asked_period).to be_nil
      ENV.delete('PIPEWIRE_PROPS')

      expect(output(profile: :low, ask_period: false).asked_period).to be_nil
      ENV['AUDIO_ASK_PERIOD'] = '0'
      expect(output(profile: :low).asked_period).to be_nil
      expect(server_period).to eq(1024)
    end

    # (pw-quantum-1, the maintainer's pick of 2026-12-06: an inherited
    # PIPEWIRE_QUANTUM, e.g. Ubuntu Studio's from /etc/profile.d, no longer
    # stops `latency :low`)
    it 'asks over an environment quantum that names more frames, and gives its force back on release' do
      ENV['PIPEWIRE_QUANTUM'] = '1024/48000'
      allow(MB::Sound::FastAudio).to receive(:jack_set_buffer_size).and_call_original
      low = output(profile: :low)
      expect(low.asked_period).to eq(256)
      expect(server_period).to eq(256)
      low.close
      # (back to what PIPEWIRE_QUANTUM forced, not 0, which would drop it)
      expect(MB::Sound::FastAudio).to have_received(:jack_set_buffer_size).with(1024)
      expect(MB::Sound::FastAudio).not_to have_received(:jack_set_buffer_size).with(0)
      expect(server_period).to eq(1024)

      ENV.delete('PIPEWIRE_QUANTUM')
      ENV['PIPEWIRE_LATENCY'] = '1024/48000'
      low = output(profile: :low)
      expect(low.asked_period).to eq(256)
      low.close
      expect(MB::Sound::FastAudio).to have_received(:jack_set_buffer_size).with(0) # (a request has no force to give back)
    end

    it 'keeps the policy in one constant: :respect asks nothing while a variable is set, :ignore asks anyway' do
      MB::Sound::Jack.open
      ENV['PIPEWIRE_QUANTUM'] = '128/48000'
      expect(MB::Sound::Jack.asking?(256)).to eq(false)
      expect(MB::Sound::Jack.asking?(64)).to eq(true)
      stub_const('MB::Sound::Jack::USER_PERIOD_POLICY', :respect)
      expect(MB::Sound::Jack.asking?(64)).to eq(false)
      stub_const('MB::Sound::Jack::USER_PERIOD_POLICY', :ignore)
      expect(MB::Sound::Jack.asking?(256)).to eq(true)
      ENV['PIPEWIRE_PROPS'] = 'node.latency = 64/48000'
      expect(MB::Sound::Jack.asking?(32)).to eq(false)
    end
  end
end
