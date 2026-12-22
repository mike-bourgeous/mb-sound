require_relative '../../../../support/fake_surface'

# His Linux test (knobs-fixes-1, notes 13 and 9): the KRONOS on its own USB
# port and again through the mioXL interface, named by different texts in
# `surface` and `arm`.  Before midi-clock-flood-1 each text opened another
# JACK port (qpwgraph showed the mioXL port on midi_in and midi_in_3); now
# each source opens once (MIDI::Input::Share), and the pedals, which reach
# only the mioXL port, play the track armed on it.  Fake ports named as
# his on the JACK dummy; an offline Session.
RSpec.describe('a keyboard on two ports, named by surface and arm', :aggregate_failures) do
  before(:context) { @jack_error = JackDummy.start(period: 64) }
  after(:context) { JackDummy.stop }
  around(:each) do |ex|
    saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
    ENV['MIDI_API'] = 'jack'
    ENV['JACK_CLIENT_NAME'] = 'mbspec_shared_ports'
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end
  before(:each) do
    skip @jack_error if @jack_error
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    @session = MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800)
    MB::Sound::Session.instance_variable_set(:@default, @session) # (the console's Session: devices and live inputs attach to it)
    @units = []
  end
  after(:each) do
    MB::Sound::SurfaceMethods.reset
    MB::Sound.close_midi
    @units.each(&:close)
    MB::Sound::Jack.close
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @session&.close
    MB::Sound.rewind
  end

  def unit(name) = FakeSurface.new(name).tap { |u| @units << u }
  def run(code) = MB::Sound::Session.with_context(session: @session) { MB::Sound.module_eval(code) }.tap { spin }
  def spin(n = 4) = n.times { sleep 0.004; @session.process_buffer }
  def connections(u) = MB::Sound::Jack.connections(u.source)
  def readers = MB::Sound::MIDI::Input::Share.ports.transform_keys(&:last).transform_values { |p| p.readers.length }

  def his_lines
    run 'track :lead, seq(R).loop, L.inst.jungle_keys'
    run 'track :pad, seq(R).loop, L.inst.tape_pad'
    run "surface 'KRONOS', profile: :kronos"
    run "arm :lead, input: 'KRONOS'"
    run "surface 'mioXL Korg KRONOS'"
    run "arm :pad, input: 'mioXL Korg KRONOS'"
  end

  it "opens each real port once: 'KRONOS' takes the first source its text is in, the mioXL's full name its own" do
    sound = unit('KRONOS _ SOUND')
    mio = unit('mioXL Korg KRONOS')
    his_lines
    expect(readers).to eq(sound.source => 1, mio.source => 1) # (surface and arm by one text share a Session input: one reader)
    expect(connections(sound).length).to eq(1)
    expect(connections(mio).length).to eq(1)
    expect(@session.controls.devices.keys).to eq(['KRONOS', 'mioXL Korg KRONOS'])
    expect(@session.controls.devices['mioXL Korg KRONOS'].profile.name).to eq('KRONOS') # (a port named KRONOS picks the profile)
  end

  it "shares one port when 'KRONOS' finds the mioXL first (the order its sources are listed in), the KRONOS's own port unopened" do
    mio = unit('mioXL Korg KRONOS')
    sound = unit('KRONOS _ SOUND')
    his_lines
    expect(readers).to eq(mio.source => 2) # (two texts, two Session inputs, one port)
    expect(connections(mio).length).to eq(1)
    expect(connections(sound)).to eq([])
  end

  # (note 9: the M2 UX test measured the damper on the KRONOS's own port;
  # the pedals reach only the mioXL's)
  it "holds the pad's released note while the damper on the mioXL port is down" do
    unit('KRONOS _ SOUND')
    mio = unit('mioXL Korg KRONOS')
    his_lines
    spin(20)
    level = ->(pedal) {
      mio.send_bytes([0xB0, 64, 127]) if pedal
      mio.send_bytes([0x90, 57, 100])
      spin(30)
      mio.send_bytes([0x80, 57, 0])
      spin(90) # (1.5 s after the release)
      from = @session.frame
      spin(30)
      c = @out.captured[0][from..]
      mio.send_bytes([0xB0, 64, 0]) if pedal
      spin(300) # (the release rings out)
      Math.sqrt((c**2).mean)
    }
    down = level.(true)
    up = level.(false)
    expect(down).to be > 0.005
    expect(up).to be < down / 10
  end
end
