require_relative '../../../support/pipewire_dummy'

# The period request against a real PipeWire daemon (live-low-1): a private
# daemon with its Dummy-Driver (no sound card, no session manager), and
# mb-sound in child processes on PipeWire's libjack, as pw-jack runs it.
# Skips where PipeWire or pipewire-jack isn't installed.  What it can't
# show: a real device's limits, WirePlumber's rules, other applications.
RSpec.describe('PipeWire period request', :aggregate_failures) do
  before(:context) { @pw_error = PipeWireDummy.start }
  after(:context) { PipeWireDummy.stop }
  before(:each) { skip @pw_error if @pw_error }

  # Prints one JSON line per step: the server's period, the outputs', the
  # request.
  CHILD = <<~'RUBY'
    require 'json'
    J = MB::Sound::Jack
    def step(name, o = nil)
      i = J.info
      puts JSON.generate(step: name, pipewire: J.pipewire?, server: i && i[:buffer_size], period: o&.period, queue: o&.queue_limit, asked: J.asked_period)
      $stdout.flush
    end
    def play(o, s)
      b = [Numo::SFloat.zeros(o.buffer_size)] * 2
      t = MB::U.clock_now
      o.write(b) while MB::U.clock_now - t < s
    end
    J.open
    step(:open)
    low = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :low)
    step(:low, low)
    play(low, 0.3)
    step(:low_played, low)
    default = MB::Sound::DeviceOutput.new(backends: [:jack], profile: :default)
    low.close
    play(default, 0.3)
    step(:default, default)
    default.close
    deadline = MB::U.clock_now + 2
    sleep 0.01 until J.info[:buffer_size] != 512 || MB::U.clock_now > deadline
    step(:closed)
    J.close
  RUBY

  def steps(out) = out.lines.map { |l| JSON.parse(l, symbolize_names: true) }.to_h { |s| [s[:step].to_sym, s] }

  it 'asks PipeWire for the write size and gets it, follows the outputs, and gives it back' do
    out, err, status = PipeWireDummy.run_ruby(CHILD, { 'JACK_CLIENT_NAME' => 'mbspec_pw' })
    expect(status.success?).to eq(true), err
    s = steps(out)
    expect(s[:open]).to include(pipewire: true, server: 1024, asked: nil)
    expect(s[:low]).to include(server: 256, period: 256, queue: 512, asked: 256)
    expect(s[:low_played]).to include(server: 256, period: 256)
    expect(s[:default]).to include(server: 512, period: 512, queue: 2400, asked: 512)
    expect(s[:closed]).to include(server: 1024, asked: nil)
    # Only the client's own node: the global settings stay as they were
    expect(PipeWireDummy.metadata('settings')).to include('clock.force-quantum' => '0')
  end

  it "asks nothing when the user set PIPEWIRE_QUANTUM: his setting wins" do
    out, err, status = PipeWireDummy.run_ruby(CHILD, { 'JACK_CLIENT_NAME' => 'mbspec_pw', 'PIPEWIRE_QUANTUM' => '512/48000' })
    expect(status.success?).to eq(true), err
    s = steps(out)
    expect(s[:open]).to include(server: 512, asked: nil)
    expect(s[:low]).to include(server: 512, period: 512, asked: nil)
  end
end
