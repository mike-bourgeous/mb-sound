require_relative '../../../../support/fake_surface'

# The control surface as a device of the controller layer (live knobs M2):
# a learn takes a fader (Surface::Mapper#claim), the learned knob shows on
# its column (Surface::Mapper#overlay) and turns from it, and a keyboard
# registered beside it doesn't take the surface's place.  A fake BCF2000
# on the JACK dummy.
RSpec.describe('the control surface in the controller layer', :aggregate_failures) do
  before(:context) { @jack_error = JackDummy.start(period: 64) }
  after(:context) { JackDummy.stop }
  around(:each) do |ex|
    saved = %w[MIDI_API JACK_CLIENT_NAME MIDI_DEVICE].to_h { |k| [k, ENV.delete(k)] }
    ENV['JACK_CLIENT_NAME'] = 'mbspec_controls_surface'
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end
  before(:each) do
    skip @jack_error if @jack_error
    @unit = FakeSurface.new('mbspec_bcf')
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    MB::Sound::Session.instance_variable_set(:@default, @session) # (the surface's threads read the default Session, as at the console)
  end
  after(:each) do
    MB::Sound::SurfaceMethods.reset
    MB::Sound.close_midi # (the keyboard's live input: left open, a later file's output change reached the default Session through it)
    @unit&.close
    MB::Sound::Jack.close
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @session&.close
  end

  def spin(n = 2) = n.times { sleep 0.01; @session.process_buffer(800) }

  def wait_for(what, timeout: 3)
    t = MB::U.clock_now
    until yield
      raise "timed out waiting for #{what}" if MB::U.clock_now - t > timeout
      spin(1)
    end
  end

  it 'learns a fader, shows the learned knob on its column, and turns it from there; a keyboard joins beside it' do
    s = @session
    s.knob(:"pad/x", 0.5, smooth: 0)
    con = MB::Sound.surface('mbspec_bcf', api: :jack, profile: :bcf, setup: false)
    wait_for('the mapper') { con.mapper }
    d = s.controls.devices['mbspec_bcf']
    expect([d.surface, d.profile.name]).to eq([true, 'BCF2000'])

    MB::Sound::Session.with_context(session: s) { MB::Sound.learn(:"pad/x") }
    spin
    @unit.send_nrpn(130, 4000) # (fader 2)
    wait_for('the learn') { s.controls.binding(:"pad/x") }
    b = s.controls.binding(:"pad/x")
    expect([b.device, b.address.to_ruby, b.takeover, b.control.id]).to eq(['mbspec_bcf', 'nrpn: 130, channel: 16', :jump, :fader2])
    wait_for('the column') { con.mapper.instance_variable_get(:@bindings)[:faders][2]&.knob == :"pad/x" }

    @unit.send_nrpn(130, 12_000)
    wait_for('the turn') { (s.knobs[:"pad/x"].latest_value - 12_000 / 16_383.0).abs < 0.002 }

    # (a keyboard beside it: a device of its own, the surface stays)
    expect { MB::Sound.surface('KB', profile: MB::Sound::Controls::Profile.kronos_127, follow: :pad) }
      .to output(/No MIDI source matches "KB"/).to_stderr # (no such port here: its input opens unconnected)
    expect(s.controls.devices.keys).to contain_exactly('mbspec_bcf', 'KB')
    expect(con.link).not_to be_nil
    expect(con.status).to include('controllers:', 'KB: keyboard, 28 panel, 12 play controls', 'mbspec_bcf: motor surface, 48 panel', 'knob 8: unassigned (collides with the damper (CC 64))', 'assign :"pad/x", nrpn: 130, channel: 16, input: "mbspec_bcf"')
  end
end
