RSpec.describe(MB::Sound::MIDI::Ports, :aggregate_failures) do
  around(:each) do |ex|
    saved = %w[MIDI_API MIDI_DEVICE JACK_CLIENT_NAME].to_h { |k| [k, ENV.delete(k)] }
    ex.run
  ensure
    saved.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
  end

  it 'refuses unknown directions and empty names' do
    expect { MB::Sound::MIDI::Ports.list(:sideways) }.to raise_error(ArgumentError, /:out .* or :in/)
    expect { MB::Sound::MIDI::Ports.find('', :out) }.to raise_error(ArgumentError, /part of a MIDI port name/)
  end

  # (fixes-24, the maintainer's console, 2026-12-06: "Want it to be a
  # little easier to wire things to MIDI"; his KRONOS on its own USB port
  # and on a DIN port of a USB MIDI interface named for it)
  describe 'matching names in synthetic port lists' do
    ports = MB::Sound::MIDI::Ports

    def bridge(card, path, n, port)
      name = "Midi-Bridge:#{card} at #{path}:(playback_#{n}) #{port}"
      MB::Sound::MIDI::Ports::Port.new(api: :jack, name: name, client: 'Midi-Bridge', port: name.split(':', 2)[1], direction: :out,
                                        connections: [], physical: true, own: false, index: nil)
    end

    def alsa(name, i)
      client, port = name.split(':', 2)
      MB::Sound::MIDI::Ports::Port.new(api: :alsa, name: name, client: client, port: port, direction: :out, connections: [], physical: false, own: false, index: i)
    end

    let(:kronos) { bridge('KORG INC- KRONOS', 'usb-0000:15:00-0-12- high speed', 0, 'KRONOS _ SOUND') }
    let(:mio_kronos) { bridge('iConnectivity mioXL', 'usb-0000:15:00-0-10-1- full speed', 1, 'mioXL Korg KRONOS') }
    let(:jack_list) { [kronos, mio_kronos, *(2..8).map { |i| bridge('iConnectivity mioXL', 'usb-0000:15:00-0-10-1- full speed', i, "mioXL DIN #{i}") }] }
    let(:alsa_list) { [alsa('KRONOS:KRONOS _ SOUND 36:0', 0), alsa('mioXL:mioXL Korg KRONOS 40:1', 1), *(2..8).map { |i| alsa("mioXL:mioXL DIN #{i} 40:#{i}", i) }] }

    it 'gives each port a short readable name' do
      expect([kronos.short_client, kronos.short_port, kronos.short_name]).to eq(['KORG INC- KRONOS', 'KRONOS _ SOUND', 'KORG INC- KRONOS: KRONOS _ SOUND'])
      expect(mio_kronos.short_name).to eq('iConnectivity mioXL: mioXL Korg KRONOS')
      expect([alsa_list[3].short_port, alsa_list[3].short_name]).to eq(['mioXL DIN 3', 'mioXL:mioXL DIN 3'])
    end

    it 'says which name finds each port alone when several match, and refuses to guess' do
      expect { ports.choose(jack_list, 'KRONOS', :out) }.to raise_error(ports::Ambiguous) { |e|
        expect(e.candidates).to eq([kronos, mio_kronos])
        expect(e.message).to eq(<<~TEXT.chomp)
          2 MIDI destinations match "KRONOS"; say more of the name, e.g.:
            "KRONOS _ SOUND"  (KORG INC- KRONOS: KRONOS _ SOUND)
            "mioXL Korg KRONOS"  (iConnectivity mioXL: mioXL Korg KRONOS)
        TEXT
      }
      # each suggestion finds its port alone
      expect(ports.choose(jack_list, 'KRONOS _ SOUND', :out)).to eq(kronos)
      expect(ports.choose(jack_list, 'mioXL Korg KRONOS', :out)).to eq(mio_kronos)
    end

    it 'matches a Regexp against the full names, as a Regexp' do
      expect(ports.choose(jack_list, /KORG.*KRONOS/, :out)).to eq(kronos) # (the mioXL's "Korg" differs in case)
      expect { ports.choose(jack_list, /korg.*kronos/i, :out) }.to raise_error(ports::Ambiguous)
      expect(ports.choose(jack_list, /DIN 4\z/, :out).short_port).to eq('mioXL DIN 4')
      expect(ports.choose(jack_list, /nothing/, :out)).to be_nil
    end

    it 'matches the text first, then every word in any order, ignoring case' do
      expect(ports.choose(jack_list, 'KORG KRONOS', :out)).to eq(mio_kronos) # (the text itself, as before: his working line)
      expect(ports.choose(jack_list, 'kronos sound', :out)).to eq(kronos)     # (every word, in any order)
      expect(ports.choose(jack_list, 'sound korg', :out)).to eq(kronos)
      expect(ports.choose(jack_list, 'din 5 mioxl', :out).short_port).to eq('mioXL DIN 5')
      expect(ports.choose(jack_list, 'kronos piano', :out)).to be_nil
    end

    it 'keeps a missing name\'s error short: the closest few devices, each once, by short name' do
      e = ports.send(:not_found, 'KRONOS DIN', :out, jack_list + alsa_list)
      expect(e).to be_a(ports::NotFound)
      lines = e.message.lines.map(&:chomp)
      expect(lines[0]).to start_with('No MIDI destination matches "KRONOS DIN"')
      expect(lines[0]).to end_with('Closest:')
      expect(lines.length).to eq(1 + ports::CLOSEST + 1)
      expect(lines[1..2]).to eq(['  KORG INC- KRONOS: KRONOS _ SOUND', '  iConnectivity mioXL: mioXL Korg KRONOS'])
      expect(lines.last).to eq('  (4 more: midi_ports :out lists them all)')
      expect(e.message).not_to include('40:', 'usb-') # (no ALSA numbers or bridge paths; ALSA's names of the same ports left out)
      expect(e.names.length).to eq(18) # (every port, for midi_ports and callers)

      short = ports.send(:not_found, /nope/, :out, jack_list.first(2))
      expect(short.message).to eq("No MIDI destination matches /nope/.  Destinations:\n  KORG INC- KRONOS: KRONOS _ SOUND\n  iConnectivity mioXL: mioXL Korg KRONOS")
    end

    it 'finds inputs by the same tiers, taking the first of several' do
      names = jack_list.map(&:name)
      expect(ports.index_in(names, /KORG.*KRONOS/, api: :jack, direction: :out)).to eq(0)
      expect(ports.index_in(names, 'kronos sound', api: :jack, direction: :out)).to eq(0)
      expect(ports.index_in(names, 'KRONOS', api: :jack, direction: :out)).to eq(0)
      expect(ports.index_in(names, 'mioXL DIN 3', api: :jack, direction: :out)).to eq(3)
      expect(ports.index_in(names, 'nothing', api: :jack, direction: :out)).to be_nil
    end

    # (midi(/.../), arm input: /.../, and wire /.../ resolve through it, so
    # what they print and save stays a String)
    it 'turns a Regexp given to a console command into a name that finds its port alone' do
      allow(ports).to receive(:list).and_return(jack_list)
      allow(ports).to receive(:find) { |name, _dir, **| ports.choose(jack_list, name, :out) or raise ports::NotFound.new('No MIDI source', []) }
      expect(MB::Sound::Internal.midi_port_text(/DIN 4\z/, :in)).to eq('mioXL DIN 4')
      expect(MB::Sound::Internal.midi_port_text('anything', :in)).to eq('anything')
      expect { MB::Sound::Internal.midi_port_text(/kronos/i, :in) }.to raise_error(ports::Ambiguous)
      MB::Sound.live = true
      expect {
        expect(MB::Sound::Internal.midi_port_text(/nothing/, :in)).to be_nil
      }.to output(/NotFound: No MIDI source.*\(live mode: ignored\)/).to_stderr
    ensure
      MB::Sound.live = false
    end
  end

  context 'with a JACK server' do
    before(:context) { @jack_error = JackDummy.start }
    after(:context) { JackDummy.stop }
    before(:each) do
      skip @jack_error if @jack_error
      ENV['MIDI_API'] = 'jack'
      ENV['JACK_CLIENT_NAME'] = 'mbspec_ports'
      # Two outside "synths" (their own JACK clients) and a keyboard
      @clients = [
        MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_kronos', nil, 'MIDI 1', 100),
        MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_sq80', nil, 'MIDI 1', 100),
        MB::Sound::FastMIDI::Output.new(:jack, 'mbspec_keys', nil, 'out'),
      ]
    end
    after(:each) do
      @clients&.each(&:close)
      @own&.close
      MB::Sound::Jack.close
    end

    it 'lists destinations and sources with their clients and connections' do
      outs = MB::Sound::MIDI::Ports.list(:out)
      expect(outs.map(&:name)).to include('mbspec_kronos:MIDI 1', 'mbspec_sq80:MIDI 1')
      k = outs.find { |p| p.name == 'mbspec_kronos:MIDI 1' }
      expect([k.client, k.port, k.direction, k.api, k.own]).to eq(['mbspec_kronos', 'MIDI 1', :out, :jack, false])
      expect(k.connections).to eq([])
      expect(k.to_s).to start_with('out  mbspec_kronos:MIDI 1')

      ins = MB::Sound::MIDI::Ports.list(:in)
      expect(ins.map(&:name)).to include('mbspec_keys:out')
      expect(MB::Sound::MIDI::Ports.list.map(&:direction).uniq).to eq([:out, :in])

      @own = MB::Sound::MIDI::Output.new(connect: 'mbspec_kronos')
      k = MB::Sound::MIDI::Ports.list(:out).find { |p| p.name == 'mbspec_kronos:MIDI 1' }
      expect(k.connections).to eq(['mbspec_ports:midi_out'])
    end

    it 'finds one port by part of its name, ignoring case' do
      expect(MB::Sound::MIDI::Ports.find('KRONOS', :out).name).to eq('mbspec_kronos:MIDI 1')
      expect(MB::Sound::MIDI::Ports.find('keys', :in).name).to eq('mbspec_keys:out')
    end

    it 'reports ambiguous names with the candidates' do
      expect { MB::Sound::MIDI::Ports.find('MIDI 1', :out) }.to raise_error(MB::Sound::MIDI::Ports::Ambiguous) { |e|
        expect(e.message).to match(/2 MIDI destinations match "MIDI 1"; say more of the name/)
        expect(e.candidates.map(&:name)).to contain_exactly('mbspec_kronos:MIDI 1', 'mbspec_sq80:MIDI 1')
      }
    end

    it 'prefers a whole-name match among several that contain the name' do
      extra = MB::Sound::FastMIDI::Input.new(:jack, 'mbspec_kronos2', nil, 'in', 100)
      @clients << extra
      expect(MB::Sound::MIDI::Ports.find('mbspec_kronos', :out).name).to eq('mbspec_kronos:MIDI 1')
    end

    it 'says what is there, with a did-you-mean, when nothing matches' do
      expect { MB::Sound::MIDI::Ports.find('mbspec_kronoss', :out) }.to raise_error(MB::Sound::MIDI::Ports::NotFound) { |e|
        expect(e.message).to match(/No MIDI destination matches "mbspec_kronoss" \(did you mean "mbspec_kronos"\?\)/)
        expect(e.message).to include('  mbspec_sq80:MIDI 1')
        expect(e.names).to include('mbspec_kronos:MIDI 1')
      }
    end

    it 'leaves our own ports out of finds unless asked' do
      @own = MB::Sound::MIDI::Input.new # mbspec_ports:midi_in
      expect { MB::Sound::MIDI::Ports.find('mbspec_ports', :out) }.to raise_error(MB::Sound::MIDI::Ports::NotFound)
      expect(MB::Sound::MIDI::Ports.find('mbspec_ports', :out, own: true).name).to eq('mbspec_ports:midi_in')
      expect(MB::Sound::MIDI::Ports.list(:out).find(&:own).name).to eq('mbspec_ports:midi_in')
    end
  end
end
