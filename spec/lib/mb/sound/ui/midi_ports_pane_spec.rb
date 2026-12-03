require_relative '../../../../support/ui_helpers'

# The MIDI device browser pane (midi-out-1): destinations and sources from
# MIDI::Ports, the tracks playing to them, and its mode keys.
RSpec.describe(MB::Sound::UI::Panes::MidiPorts, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }
  let(:pane) { ui.panes.fetch(:midi_ports) }

  around(:each) do |ex|
    saved = %w[MIDI_API MIDI_DEVICE JACK_CLIENT_NAME].to_h { |k| [k, ENV.delete(k)] }
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  def draw(state, w = 70, h = 8)
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), ui_fake_snapshot, state.merge!(title_in_rule: true))
    grid.to_text(:none).lines.map(&:rstrip)
  end

  it 'is found by its aliases' do
    expect(ui.pane_name(:midi_devices)).to eq(:midi_ports)
    expect(ui.pane_name(:ports)).to eq(:midi_ports)
  end

  it 'guesses track names from port names' do
    port = ->(name) { c, p = name.split(':', 2); MB::Sound::MIDI::Ports::Port.new(api: :jack, name: name, client: c, port: p, direction: :out, connections: [], physical: false, own: false, index: nil) }
    expect(described_class.track_name(port['Midi-Bridge:KRONOS 1:(playback_0) KRONOS MIDI 1'])).to eq(:kronos)
    expect(described_class.track_name(port['system:midi_playback_1'])).to eq(:synth)
    expect(described_class.track_name(port['Surge XT:MIDI In'])).to eq(:surge)
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    before(:each) do
      skip @jack_error if @jack_error
      ENV['MIDI_API'] = 'jack'
      ENV['JACK_CLIENT_NAME'] = 'mbspec_pp'
      @synth = MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_kronos', nil, 'in', 100)
      @keys = MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_keys', nil, 'out')
    end
    after(:each) do
      @synth&.close
      @keys&.close
      MB::Sound::MIDI::Destination.close
      MB::Sound::Jack.close
    end

    it 'lists destinations then sources, picks with the arrows, and puts a track line on the console with Enter' do
      state = {}
      text = draw(state).join("\n")
      expect(text).to include('→ mbspec_kronos:in', '← mbspec_keys:out')
      expect(text.index('mbspec_kronos:in')).to be < text.index('mbspec_keys:out')

      state[:mode] = true
      ports = state[:ports]
      i = ports.index { |p| p.name == 'mbspec_kronos:in' }
      i.times { pane.key_pick_port(state, 1) }
      msg = pane.key_action(:pick_port, state, 0)
      expect(msg).to include('destination mbspec_kronos:in')
      r = pane.key_action(:track_line, state)
      expect(r).to be_a(MB::Sound::UI::PaneKeys::Paste)
      expect(r.code).to eq('track :mbspec_kronos, midi_out("mbspec_kronos:in")')
      expect(pane.key_action(:edit_line, state).code).to eq(r.code)

      x = pane.key_action(:port_panic, state)
      expect(x.code).to eq('midi_out("mbspec_kronos:in").panic(:all)')

      expect(pane.key_action(:test_note, state)).to eq('test note (C4) on mbspec_kronos:in')
      got = []
      deadline = MB::U.clock_now + 2
      while got.length < 2 && MB::U.clock_now < deadline
        got.concat(@synth.read.map { |_, b| b.bytes })
        sleep 0.01
      end
      expect(got).to eq([[0x90, 60, 100], [0x80, 60, 0]])

      # a source: Enter wires it into the keyboard's input (next example)
      j = state[:ports].index { |p| p.name == 'mbspec_keys:out' }
      state[:pick] = [:jack, 'mbspec_keys:out', :in]
      expect(j).not_to be_nil
      expect(pane.key_action(:track_line, state).code).to eq('wire midi("mbspec_keys")')
    end

    # ux-friction-5 (the maintainer: "pressing enter on a midi port should
    # bind it to the keyboard even if no track is armed"; "just wire the
    # existing JACK MIDI port")
    it "wires a source into the keyboard's input port with Enter (a JACK connection), and unwires it with Enter again" do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, channels: 1)
      allow(MB::Sound::Session).to receive(:existing).and_return(s)
      b = MB::Sound::Take.console_binding
      state = { mode: true }
      draw(state)
      state[:pick] = [:jack, 'mbspec_keys:out', :in]
      r = pane.key_action(:track_line, state)
      expect(r).to be_a(MB::Sound::UI::PaneKeys::Run)
      expect(r.code).to eq('wire midi("mbspec_keys")')
      expect {
        MB::Sound::Session.with_context(session: s) { b.eval(r.code) }
      }.to output(/wire midi\("mbspec_keys"\): mbspec_keys:out now plays into mbspec_pp:midi_in\S*, the keyboard's input: nothing yet: arm :name plays a track; unwire midi\("mbspec_keys"\) takes it out/).to_stdout
      port = MB::Sound::Session::DeviceWires.for(s).input_port
      expect(MB::Sound::FastAudio.jack_connections(port)).to eq(['mbspec_keys:out'])
      expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }).to eq('mbspec_keys' => %q{midi("mbspec_keys") into the keyboard's input})
      # no second input stays open for the source
      expect(MB::Sound::FastAudio.jack_connections('mbspec_keys:out')).to eq([port])

      # the notes arrive on the default input (what armed tracks and the keyboard's default patch hear)
      @keys.send_bytes([0x90, 61, 90].pack('C*'))
      deadline = MB::U.clock_now + 3
      s.process_buffer(800) until s.midi_log.any? { |i, *, bytes| i.nil? && bytes == [0x90, 61, 90] } || MB::U.clock_now > deadline
      expect(s.midi_log.select { |i, *| i.nil? }.map(&:last)).to include([0x90, 61, 90])

      state[:at] = -10
      text = draw(state).join("\n")
      expect(text).to match(/mbspec_keys:out.*→ keys/)
      expect(MB::Sound.midi_ports(:in).to_s).to match(/mbspec_keys:out.*into the keyboard's input/)

      r2 = pane.key_action(:track_line, state)
      expect(r2.code).to eq('unwire midi("mbspec_keys")')
      MB::Sound::Session.with_context(session: s) { b.eval(r2.code) }
      expect(MB::Sound::FastAudio.jack_connections(port)).to eq([])
      expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }).to eq({})

      # undo puts the connection back
      MB::Sound::Session.with_context(session: s) { s.undo }
      expect(MB::Sound::FastAudio.jack_connections(port)).to eq(['mbspec_keys:out'])
    ensure
      MB::Sound.close_midi
      s&.close
      MB::Sound::Session.default.close
      MB::Sound.rewind
    end

    it 'shows the tracks playing to a port' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false, channels: 1)
      allow(MB::Sound::Session).to receive(:existing).and_return(s)
      s.arrangement.track(:kronos, MB::Sound.midi_out('mbspec_kronos'))
      text = draw({}).join("\n")
      expect(text).to match(/mbspec_kronos:in.*:kronos/)
      expect(MB::Sound.midi_ports(:out).to_s).to match(/out  mbspec_kronos:in.*tracks: :kronos/)
    ensure
      s&.close
    end
  end
end
