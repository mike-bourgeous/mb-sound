RSpec.describe(MB::Sound::MIDI::Ports::Listing, :aggregate_failures) do
  ports = MB::Sound::MIDI::Ports

  # (invented device names, shaped like a desktop's PipeWire JACK bridge
  # list: a USB MIDI hub of 13 ports, a fader box, Midi Through, and a
  # program's own client; midi-port-list-1)
  hub_ports = ['Synth A', 'Workstation B', *(3..8).map { |i| "DIN #{i}" }, 'Pedals', 'HST 2', 'HST 3', 'Effects C', 'Selector']
  bridge_names = [
    *hub_ports.each_with_index.map { |n, i| "Midi-Bridge:Hub 3 20:(capture_#{i}) Hub 3 #{n}" },
    'Midi-Bridge:Faders 8 28:(capture_0) Faders 8 MIDI 1',
    'Midi-Bridge:Midi Through 14:(capture_0) Midi Through Port-0',
    'jack-keyboard:midi_out',
  ].freeze

  alsa_names = [
    'Midi Through:Midi Through Port-0 14:0',
    'Keys 61:Keys 61 MIDI 1 20:0',
    'Keys 61:Keys 61 DAW 20:1',
    'Faders 8:Faders 8 MIDI 1 24:0',
    'Piano App:out 128:0',
  ].freeze

  core_names = [
    'IAC Driver Bus 1',
    'Keystation 49 MIDI Port',
    'Keystation 49 DAW Port',
    'Network Session 1',
  ].freeze

  def plain(listing, width) = listing.lines(width: width, color: false)

  describe 'grouping by device' do
    it 'groups JACK bridge ports by card, hiding the prefix, client number, capture number, and repeated card name' do
      l = ports.grouped(bridge_names)
      expect(l.groups.map(&:device)).to eq(['Hub 3', 'Faders 8', 'Midi Through', 'jack-keyboard'])
      expect(l.groups[0].entries.map(&:first)).to eq(hub_ports)
      expect(l.groups[1..].map { |g| g.entries.map(&:first) }).to eq([['MIDI 1'], ['Port-0'], ['midi_out']])
      expect(l.length).to eq(bridge_names.length)
    end

    it 'groups the bridge shape with a USB path and the a2j shape the same way' do
      names = [
        'Midi-Bridge:Acme Hub at usb-0000:0a:00-1- full speed:(capture_0) Hub DIN 1',
        'Midi-Bridge:Acme Hub at usb-0000:0a:00-1- full speed:(capture_1) Hub DIN 2',
        'a2j:Faders 8 [28] (capture): Faders 8 MIDI 1',
        'system:midi_capture_1',
      ]
      l = ports.grouped(names)
      expect(plain(l, 80)).to eq([
        '  Acme Hub  DIN 1 · DIN 2',
        '  Faders 8  MIDI 1',
        '  system    midi_capture_1',
      ])
    end

    it 'groups ALSA sequencer names (RtMidi) by client, without their numbers' do
      l = ports.grouped(alsa_names, api: :alsa)
      expect(plain(l, 80)).to eq([
        '  Midi Through  Port-0',
        '  Keys 61       MIDI 1 · DAW',
        '  Faders 8      MIDI 1',
        '  Piano App     out',
      ])
      # (each API by shape when no api: is given)
      expect(plain(ports.grouped(alsa_names), 80)).to eq(plain(l, 80))
      expect(plain(ports.grouped(['Keys 61 20:0', 'Keys 61:Keys 61 DAW 20:1'], api: :alsa), 80)).to eq(['  Keys 61  Keys 61 · DAW'])
    end

    it 'groups CoreMIDI names by the first words they share; a name sharing none is shown whole' do
      l = ports.grouped(core_names, api: :core)
      expect(plain(l, 80)).to eq([
        '  IAC Driver Bus 1',
        '  Keystation 49  MIDI Port · DAW Port',
        '  Network Session 1',
      ])
    end

    it 'keeps a port whose name does not parse as its own group' do
      l = ports.grouped(['Midi-Bridge:odd name', 'plain'], api: :jack)
      expect(l.groups.map(&:device)).to eq(['Midi-Bridge', 'plain'])
      expect(plain(l, 80)).to eq(['  Midi-Bridge  odd name', '  plain'])
    end

    it 'leaves matching on the full names: hidden parts still find their port' do
      rows = ports.grouped(bridge_names).ports
      expect(ports.matching(rows, 'capture_3').map(&:name)).to eq([bridge_names[3]])
      expect(ports.matching(rows, 'Midi-Bridge:Faders').map(&:name)).to eq([bridge_names[13]])
      expect(ports.matching(rows, 'hub 3').length).to eq(13)
    end
  end

  describe 'layout' do
    it 'wraps ports under each other with a hanging indent at 80 and 120 columns' do
      l = ports.grouped(bridge_names)
      expect(plain(l, 80)).to eq([
        '  Hub 3          Synth A · Workstation B · DIN 3 · DIN 4 · DIN 5 · DIN 6 · DIN 7',
        '                 DIN 8 · Pedals · HST 2 · HST 3 · Effects C · Selector',
        '  Faders 8       MIDI 1',
        '  Midi Through   Port-0',
        '  jack-keyboard  midi_out',
      ])
      expect(plain(l, 120)).to eq([
        '  Hub 3          Synth A · Workstation B · DIN 3 · DIN 4 · DIN 5 · DIN 6 · DIN 7 · DIN 8 · Pedals · HST 2 · HST 3',
        '                 Effects C · Selector',
        '  Faders 8       MIDI 1',
        '  Midi Through   Port-0',
        '  jack-keyboard  midi_out',
      ])
    end

    it 'fits any width, keeping every port in order and the ports column aligned' do
      names = (1..30).map { |i| "Midi-Bridge:Big Box 30 40:(capture_#{i}) Big Box 30 Port #{i}" } + bridge_names
      l = ports.grouped(names)
      [40, 60, 80, 100, 120].each do |w|
        lines = plain(l, w)
        expect(lines.map(&:length).max).to be <= w
        column = lines[0].index('Port 1')
        box = lines.take_while { |t| !t.start_with?('  Hub 3') }
        expect(box.length).to be > 1
        expect(box.map { |t| t.index('Port') }.uniq).to eq([column])
        expect(box.join(' · ').scan(/Port \d+/)).to eq((1..30).map { |i| "Port #{i}" })
        expect(lines.select { |t| t.start_with?('  ') && t[2] != ' ' }.map { |t| t[column - 2, 2] }.uniq).to eq(['  '])
      end
    end

    it 'cuts a very long device name with an ellipsis so the ports column stays aligned' do
      names = ['Midi-Bridge:An Extremely Long Interface Name Indeed 30:(capture_0) An Extremely Long Interface Name Indeed MIDI 1', *bridge_names.last(2)]
      lines = plain(ports.grouped(names), 80)
      expect(lines[0]).to eq("  #{'An Extremely Long Inter…'}  MIDI 1")
      expect(lines.map { |t| t[2 + 24 + 2, 3] }).to eq(['MID', 'Por', 'mid'])
      expect(lines.map { |t| t.length }.max).to be <= 80
    end

    it 'colors device names in the theme name color and separators dim on a terminal, nothing when plain' do
      l = ports.grouped(bridge_names.last(3))
      colored = l.lines(width: 80, color: true)
      expect(colored[0]).to start_with("  #{MB::Sound::ColorPolicy.sgr('Faders 8', :name)}")
      expect(l.lines(width: 80, color: true, indent: 0).map { |t| MB::Sound::ColorPolicy.strip(t) }).to eq(l.lines(width: 80, color: false, indent: 0))
      expect(l.to_s(width: 80, color: false)).not_to include("\e")

      hub = ports.grouped(bridge_names.first(3)).lines(width: 80, color: true)
      expect(hub[0]).to include(MB::Sound::ColorPolicy.sgr(' · ', :dim))

      io = StringIO.new
      l.print(io)
      expect(io.string).not_to include("\e") # (not a terminal)
      expect(io.string.lines.length).to eq(3)
    end

    it 'fills the terminal width on one and 100 columns otherwise' do
      tty = StringIO.new
      def tty.tty? = true
      allow(MB::U).to receive(:width).and_return(57)
      expect(described_class.width(tty)).to eq(57)
      expect(described_class.width(StringIO.new)).to eq(100)
    end
  end

  describe '#example' do
    it 'picks the shortest text finding one hardware port alone, preferring a device name' do
      expect(ports.grouped(bridge_names).example).to eq('Faders')
      expect(ports.grouped(alsa_names, api: :alsa).example).to eq('Faders')
      expect(ports.grouped(core_names, api: :core).example).to eq('DAW')
    end

    it 'prefers hardware over Midi Through and programs' do
      names = ['Midi-Bridge:Midi Through 14:(capture_0) Midi Through Port-0', 'jack-keyboard:midi_out', 'Midi-Bridge:Hub 3 20:(capture_0) Hub 3 DIN 1', 'Midi-Bridge:Hub 3 20:(capture_1) Hub 3 DIN 2']
      expect(ports.grouped(names).example).to eq('DIN 1')
      expect(ports.grouped(names.first(2)).example).to eq('jack-keyboard')
      expect(ports.grouped(names.first(1)).example).to eq('Midi')
      expect(ports.grouped([]).example).to be_nil
    end

    it 'gives texts that find their port alone, quoted for a shell when they need it' do
      [bridge_names, alsa_names, core_names].each do |names|
        l = ports.grouped(names)
        hit = ports.matching(l.ports, l.example)
        expect(hit.length).to eq(1)
      end
      expect(described_class.shell_word('Faders')).to eq('Faders')
      expect(described_class.shell_word('DIN 1')).to eq("'DIN 1'")
      expect(described_class.shell_word("Bob's")).to eq(%q('Bob'\''s'))
    end
  end

  describe 'messages' do
    it 'lists the matches of an ambiguous name, grouped, with texts that find each alone' do
      rows = ports.grouped(bridge_names).ports
      expect { ports.choose(rows, 'DIN', :in) }.to raise_error(ports::Ambiguous) { |e|
        expect(e.message).to eq(<<~TEXT.chomp)
          6 MIDI sources match "DIN"; say more of the name:
            Hub 3  DIN 3 · DIN 4 · DIN 5 · DIN 6 · DIN 7 · DIN 8
            e.g. "DIN 3" or "DIN 4" or "DIN 5"
        TEXT
        expect(e.candidates.length).to eq(6)
      }
      expect { ports.choose(rows, 'Midi', :in) }.to raise_error(ports::Ambiguous, /\A16 MIDI sources match "Midi".*^  Midi Through   Port-0$/m)
    end

    it 'lists every source grouped when nothing matches' do
      rows = ports.grouped(bridge_names).ports
      e = ports.send(:not_found, 'Lead', :in, rows)
      expect(e.message.lines.first.chomp).to eq('No MIDI source matches "Lead".  Sources:')
      expect(e.message.lines[1..].map(&:chomp)).to eq(plain(ports.grouped(bridge_names), 100))
    end

    it 'says where to connect and gives an example line while waiting (MIDI::Input.open_live)' do
      sources = ports.grouped(bridge_names).ports
      text = MB::Sound::MIDI::Input.waiting_notice('midi_events:midi_in', :jack, sources, command: 'bin/midi/midi_events.rb', width: 80, color: false)
      expect(text).to eq(<<~TEXT.chomp)
        Waiting for MIDI on midi_events:midi_in (JACK)
        Connect a source to that port, or pass part of a name:

          Hub 3          Synth A · Workstation B · DIN 3 · DIN 4 · DIN 5 · DIN 6 · DIN 7
                         DIN 8 · Pedals · HST 2 · HST 3 · Effects C · Selector
          Faders 8       MIDI 1
          Midi Through   Port-0
          jack-keyboard  midi_out

          e.g. bin/midi/midi_events.rb Faders
      TEXT

      none = MB::Sound::MIDI::Input.waiting_notice('midi_roll:midi_in (virtual)', :alsa, [], command: 'x')
      expect(none).to eq("Waiting for MIDI on midi_roll:midi_in (ALSA, virtual)\nNo MIDI sources found; connect one to that port.")
    end
  end
end
