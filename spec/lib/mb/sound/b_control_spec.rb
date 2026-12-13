# Behringer B-Control (BCF2000/BCR2000) presets as BCL text over SysEx, on a
# synthetic dump built by hand from the documented format
# (spec/test_data/make_bcf_preset.rb), never a real unit's.
RSpec.describe(MB::Sound::BControl, :aggregate_failures) do
  let(:path) { 'spec/test_data/bcf_preset.syx' }
  let(:bytes) { File.binread(path) }
  let(:messages) { MB::Sound::MIDI::SysEx.messages(bytes) }
  let(:dump) { MB::Sound::MIDI::SysEx.load(path) }
  let(:preset) { dump.preset }
  let(:sysex) { MB::Sound::MIDI::SysEx }

  # A BCL line message by hand (the documented layout)
  def line(text, index, device: 0, model: 0x14)
    [0xF0, 0x00, 0x20, 0x32, device, model, 0x20, index >> 7, index & 0x7F, *text.bytes, 0xF7]
  end

  def reply(index, code)
    [0xF0, 0x00, 0x20, 0x32, 0x00, 0x14, 0x21, index >> 7, index & 0x7F, code, 0xF7]
  end

  describe 'recognition' do
    it 'names lines, replies, requests, and identities' do
      expect(sysex.describe(line('$fader 2', 3))).to eq('Behringer B-Control BCL line 3: "$fader 2" (BCF2000, device 1)')
      expect(sysex.describe(line('$rev R1', 0, device: 0x7F, model: 0x15))).to eq('Behringer B-Control BCL line 0: "$rev R1" (BCR2000, any device)')
      expect(sysex.describe(reply(200, 0))).to eq('Behringer B-Control BCL reply to line 200: OK (BCF2000, device 1)')
      expect(sysex.describe(reply(5, 11))).to eq('Behringer B-Control BCL reply to line 5: error 11 (valoutofrange: argument value out of range) (BCF2000, device 1)')
      expect(sysex.describe(described_class.request(:preset))).to eq('Behringer B-Control data request (B-Control, any device)')
      expect(sysex.describe([0xF0, 0, 0x20, 0x32, 0, 0x14, 0x02, *'BCF2000 1.10'.bytes, 0xF7])).to eq('Behringer B-Control identity "BCF2000 1.10"')
      # Other Behringer gear (no B-Control model byte) stays generic
      expect(sysex.describe([0xF0, 0, 0x20, 0x32, 0, 0x01, 0x02, 0xF7])).to eq('Behringer')
    end

    it 'keeps a preset dump together as one dump with one line' do
      expect(dump.size).to eq(46)
      expect(dump.chains.map(&:length)).to eq([46])
      expect(dump.lines).to eq(['1. Behringer B-Control BCF2000 preset "synthetic spec preset" (7 elements), 46 lines, 46 messages, 1196 bytes'])
      # A chain cut short still groups, and a stray line stands alone
      cut = MB::Sound::MIDI::SysEx::Dump.new(messages: messages.first(5) + messages.first(5) + [messages[10]], path: nil)
      expect(cut.chains.map(&:length)).to eq([5, 6])
      lone = MB::Sound::MIDI::SysEx::Dump.new(messages: [messages[10], messages[11]], path: nil)
      expect(lone.chains.map(&:length)).to eq([1, 1])
    end

    it 'shows header fields in hex views' do
      hex = messages[27].hex.to_s
      expect(hex.lines.first).to eq(%Q{Behringer B-Control BCL line 27: "$fader 1" (BCF2000, device 1), 18 bytes\n})
      expect(hex.lines[1]).to eq("F0 | 00 20 32 Behringer | 00 device 1 | 14 BCF2000 | 20 BCL line | 00 1B index 27 | 8 text bytes | F7\n")
      expect(hex.lines[2]).to eq("0000  F0 00 20 32 00 14 20 00  1B 24 66 61 64 65 72 20  |.. 2.. ..$fader |\n")
      req = MB::Sound::MIDI::SysEx::Hex.new(described_class.request(3)).to_s
      expect(req).to include('40 data request | 02 memory preset 3 | F7')
    end
  end

  describe 'text round trip' do
    it 'reads the lines and writes the same bytes back, indexes and header bytes included' do
      chain = described_class::Chain.from_messages(messages)
      expect(chain.lines.length).to eq(46)
      expect(chain.lines.map(&:index)).to eq((0..45).to_a)
      expect(chain.texts.first(3)).to eq(['$rev F1', '$preset', "  .name 'synthetic spec preset   '"])
      expect(chain.to_sysex).to eq(bytes)
      expect(chain.model_name).to eq('BCF2000')
      expect(preset.to_sysex).to eq(bytes)
      expect(preset.changed?).to eq(false)

      # Text -> bytes with the dump's header bytes is the same as the file
      again = described_class::Chain.parse(chain.text, device: 0, model: 0x14).to_sysex
      expect(again).to eq(bytes)
    end

    it 'keeps odd indexes and header bytes exactly (a wrapped chain, another device)' do
      list = [line('$rev F1', 16_383, device: 3), line('$preset', 0, device: 3), line('$end', 1, device: 3)]
      raw = list.flatten.pack('C*')
      chain = described_class::Chain.from_messages(sysex.messages(raw))
      expect(chain.lines.map(&:index)).to eq([16_383, 0, 1])
      expect(chain.to_sysex).to eq(raw)
    end

    it 'adds $store before $end, renumbering the lines from 0' do
      out = preset.to_sysex(store: 3)
      lines = described_class::Chain.from_messages(sysex.messages(out))
      expect(lines.texts.last(2)).to eq(['$store 3', '$end'])
      expect(lines.lines.map(&:index)).to eq((0..46).to_a)
      expect(lines.lines.map(&:device).uniq).to eq([0])
      expect(preset.to_bcl(store: 32)).to end_with("$store 32\n$end\n")
      expect { preset.to_sysex(store: 33) }.to raise_error(ArgumentError, /1\.\.32/)
    end
  end

  describe 'elements' do
    it 'reads names, assignments, and statements' do
      expect(preset.name).to eq('synthetic spec preset')
      expect(preset.model).to eq('BCF2000')
      expect(preset[:egroups]).to eq('4')
      expect(preset.element_names).to eq(['encoder 1', 'encoder 2', 'button 33', 'button 34', 'fader 1', 'fader 2', 'fader 3'])

      f1 = preset.fader(1)
      expect([f1.type, f1.channel, f1.cc, f1.nrpn, f1.range, f1.mode, f1.bits]).to eq([:cc, 1, 7, nil, 0..127, 'absolute', 7])
      expect(f1[:motor]).to eq('on')
      e2 = preset.encoder(2)
      expect([e2.type, e2.channel, e2.nrpn, e2.nrpn_pair, e2.mode]).to eq([:nrpn, 2, 300, [2, 44], 'relative-2'])
      expect(e2[:resolution]).to eq('96 192 768 2304')
      expect(preset.fader(3).to_s).to eq('fader 3: PB 3 127')
      expect(preset.button(34).to_s).to eq('button 34: custom output (.tx $B0 $10 val)')
      expect(preset.fader(5).to_s).to eq('fader 5: (not in the preset: no output)')
      expect(preset.to_s.lines.first).to eq(%Q{B-Control BCF2000 preset "synthetic spec preset", 46 lines, 7 elements\n})
      expect(preset.to_s).to include('  fader 1: CC 7, channel 1, 0..127, absolute', '  encoder 2: NRPN 300 (MSB 2, LSB 44), channel 2, 0..127, relative-2')
    end

    it 'turns fader 2 into a 14-bit NRPN, changing only its .easypar line' do
      f = preset.fader(2)
      f.nrpn = [1, 23]
      f.bits = 14
      expect(f.to_s).to eq('fader 2: NRPN 151 (MSB 1, LSB 23), channel 1, 0..16383, absolute/14 (14-bit)')
      before = described_class::Chain.from_messages(messages).texts
      after = preset.rows
      changed = before.each_index.reject { |i| before[i] == after[i] }
      expect(changed.map { |i| [before[i], after[i]] }).to eq([['  .easypar CC 1 2 0 127 absolute', '  .easypar NRPN 1 151 0 16383 absolute/14']])
      expect(preset.changed?).to eq(true)

      # And back to 7 bits, a CC, another channel and range
      f.bits = 7
      f.cc = 74
      f.channel = 16
      f.range = 10..100
      expect(preset.fader(2).easypar).to eq(%w[CC 16 74 10 100 absolute])
      f.mode = :relative_1
      expect(f.mode).to eq('relative-1')
    end

    it 'adds a section for an element the dump left out, where the unit puts it' do
      preset.fader(5).cc = 20
      preset.encoder(3).nrpn = 1000
      rows = preset.rows
      expect(rows[rows.index('$fader 5'), 6]).to eq(['$fader 5', '  .easypar CC 1 20 0 127 absolute', '  .showvalue on', '  .motor on', '  .override move', '  .keyoverride off'])
      expect(rows.index('$encoder 3')).to be > rows.index('$encoder 2')
      expect(rows.index('$encoder 3')).to be < rows.index('$button 33')
      expect(rows.last).to eq('$end')
      expect(preset.encoder(3).to_s).to eq('encoder 3: NRPN 1000 (MSB 7, LSB 104), channel 1, 0..127, absolute')
      preset.fader(5)[:motor] = false
      expect(preset.fader(5)[:motor]).to eq('off')
    end

    it 'refuses what the unit would refuse, saying what works' do
      expect { preset.fader(10) }.to raise_error(ArgumentError, 'BCF2000 faders are 1..9 (got 10)')
      expect { preset.fader(1).cc = 128 }.to raise_error(ArgumentError, /0\.\.127/)
      expect { preset.fader(1).nrpn = [1, 200] }.to raise_error(ArgumentError, /\[MSB, LSB\]/)
      expect { preset.fader(1).channel = 0 }.to raise_error(ArgumentError, /1\.\.16/)
      preset.fader(1).cc = 74
      expect { preset.fader(1).bits = 14 }.to raise_error(ArgumentError, /14-bit CC needs controller 0\.\.31 .*sends CC 74\): use \.nrpn/)
      preset.fader(1).cc = 7
      preset.fader(1).bits = 14 # (CC 7 with its LSB on CC 39)
      expect(preset.fader(1).mode).to eq('absolute/14')
      preset.fader(2).bits = 14
      expect { preset.fader(2).cc = 74 }.to raise_error(ArgumentError, /14-bit CC needs controller 0\.\.31/)
      expect { preset.fader(1).mode = 'absolut' }.to raise_error(ArgumentError, /did you mean "absolute"/)
      expect { preset.fader(3).range = 0..10 }.to raise_error(ArgumentError, /no CC or NRPN assignment/)
      expect { preset.button(33).bits = 14 }.to raise_error(ArgumentError, /buttons send 7-bit/)
      expect { preset.name = "it's" }.to raise_error(ArgumentError, /apostrophe/)
      expect { preset.name = 'x' * 25 }.to raise_error(ArgumentError, /24 characters/)
      preset.name = 'NRPN test'
      expect(preset.rows[2]).to eq("  .name 'NRPN test               '")
      expect(preset.name).to eq('NRPN test')
    end

    it 'works on the BCR2000 by its $rev letter' do
      text = "$rev R1\n$preset\n  .name 'r'\n$encoder 56\n  .easypar CC 1 1 0 127 absolute\n$end\n"
      p = described_class::Preset.parse(text)
      expect(p.model).to eq('BCR2000')
      expect(p.encoder(56).cc).to eq(1)
      expect { p.fader(1) }.to raise_error(ArgumentError, 'The BCR2000 has no faders')
      expect { p.encoder(57) }.to raise_error(ArgumentError, /1\.\.56/)
    end
  end

  # The forms a unit writes in its own dumps (sections in this order, .default
  # on encoders and buttons, 14-bit ranges short of 16383, an inc/dec NRPN,
  # the foot controller as fader 9), written here by hand with made-up values
  describe 'forms a unit writes' do
    let(:unit_text) do
      <<~BCL
        $rev F1
        $preset
          .name 'forms                   '
          .snapshot off
          .request off
          .egroups 4
          .fkeys on
          .lock off
          .init
        $encoder 1
          .easypar NRPN 1 2 0 127 inc/dec
          .showvalue on
          .mode 12dot
          .resolution 96 96 96 96
          .default 0
        $encoder 2
          .easypar CC 1 20 5 100 absolute
          .showvalue on
          .mode 12dot
          .resolution 96 96 96 96
          .default 5
        $button 1
          .easypar CC 1 80 127 0 toggleon
          .showvalue on
          .default 0
        $fader 1
          .easypar CC 1 1 0 2000 absolute/14
          .showvalue on
          .motor on
          .override move
          .keyoverride off
        $fader 3
          .easypar NRPN 1 300 0 3000 absolute/14
          .showvalue on
          .motor on
          .override move
          .keyoverride off
        $fader 9
          .easypar CC 1 4 0 127 absolute
          .showvalue off
          .motor off
          .override move
          .keyoverride off
        $end
      BCL
    end
    let(:unit) { described_class::Preset.parse(unit_text, device: 0, model: 0x14) }

    it 'reads them, saying what an inc/dec NRPN sends and naming the foot controller' do
      expect(unit.to_sysex).to eq(described_class::Chain.parse(unit_text, device: 0, model: 0x14).to_sysex)
      expect(unit.encoder(1).to_s).to eq('encoder 1: NRPN 2 (MSB 0, LSB 2), channel 1, 0..127, inc/dec (data increment/decrement, CC 96/97 per step)')
      expect(unit.fader(1).to_s).to eq('fader 1: CC 1+33, channel 1, 0..2000, absolute/14 (14-bit)')
      expect(unit.fader(9).to_s).to eq('fader 9 (foot controller): CC 4, channel 1, 0..127, absolute')
      expect(unit.button(1).range).to eq(127..0)
      expect(unit.elements(:fader).map(&:number)).to eq([1, 3, 9])
      expect { unit.elements(:knob) }.to raise_error(ArgumentError, /:encoder, :button, :fader/)
    end

    it 'sets every 14-bit range to the full 0..16383 in one line, changing only those lines' do
      before = unit.rows.dup
      unit.elements.select { _1.bits == 14 }.each { _1.range = 0..16383 }
      changed = before.each_index.reject { |i| before[i] == unit.rows[i] }.map { |i| [before[i].strip, unit.rows[i].strip] }
      expect(changed).to eq([
        ['.easypar CC 1 1 0 2000 absolute/14', '.easypar CC 1 1 0 16383 absolute/14'],
        ['.easypar NRPN 1 300 0 3000 absolute/14', '.easypar NRPN 1 300 0 16383 absolute/14'],
      ])
      expect(unit.rows.length).to eq(before.length)
    end

    it 'moves a .default that was the start value with the range, and clamps one left outside' do
      unit.encoder(2).range = 10..90 # (the default was the low end, 5)
      expect(unit.encoder(2)[:default]).to eq('10')
      unit.encoder(2)[:default] = 50
      unit.encoder(2).range = 0..20 # (50 is outside: clamped)
      expect(unit.encoder(2)[:default]).to eq('20')
      unit.button(1).range = 100..1 # (a button's default is its off value, Value2)
      expect(unit.button(1)[:default]).to eq('1')
      expect { unit.fader(9).range = 0..1000 }.to raise_error(ArgumentError, /7-bit values \(absolute\).*\.bits = 14 first/)
      expect { unit.encoder(1).bits = 14 }.to raise_error(ArgumentError, /inc\/dec.*no 14-bit form.*\.mode = 'absolute'/)
    end

    it 'gives a new element the sections a unit writes' do
      unit.encoder(3).nrpn = 400
      unit.button(2).cc = 81
      p = described_class::Preset.parse("$rev F1\n$preset\n$end\n")
      p.fader(9).cc = 11
      rows = ->(pr, sel) { i = pr.rows.index(sel); pr.rows[i..].take_while.with_index { |r, k| k == 0 || !r.start_with?('$') } }
      expect(rows.(unit, '$encoder 3')).to eq(['$encoder 3', '  .easypar NRPN 1 400 0 127 absolute', '  .showvalue on', '  .mode 12dot', '  .resolution 96 96 96 96', '  .default 0'])
      expect(rows.(unit, '$button 2')).to eq(['$button 2', '  .easypar CC 1 81 127 0 toggleon', '  .showvalue on', '  .default 0'])
      expect(rows.(p, '$fader 9')).to eq(['$fader 9', '  .easypar CC 1 11 0 127 absolute', '  .showvalue on', '  .motor off', '  .override move', '  .keyoverride off'])
      expect(unit.rows.index('$encoder 3')).to be < unit.rows.index('$button 1')
      expect(unit.rows.index('$button 2')).to be < unit.rows.index('$fader 1')
    end
  end

  describe 'requests and replies' do
    it 'builds the documented requests' do
      expect(described_class.request(:preset)).to eq([0xF0, 0, 0x20, 0x32, 0x7F, 0x7F, 0x40, 0x7F, 0xF7])
      expect(described_class.request(1, device: 2, model: :bcf)).to eq([0xF0, 0, 0x20, 0x32, 1, 0x14, 0x40, 0, 0xF7])
      expect(described_class.request(:all, model: :bcr)).to eq([0xF0, 0, 0x20, 0x32, 0x7F, 0x15, 0x40, 0x7E, 0xF7])
      expect(described_class.request(:identity)).to eq([0xF0, 0, 0x20, 0x32, 0x7F, 0x7F, 0x01, 0xF7])
      expect(described_class.request(:global)).to eq([0xF0, 0, 0x20, 0x32, 0x7F, 0x7F, 0x41, 0xF7])
      expect(described_class.select(3)).to eq([0xF0, 0, 0x20, 0x32, 0x7F, 0x7F, 0x22, 2, 0xF7])
      expect { described_class.request(:nope) }.to raise_error(ArgumentError, /:preset, 1\.\.32/)
      expect(sysex.request('BCF2000 Port 1', :preset)).to eq(described_class.request(:preset))
      expect { sysex.request('Some Synth', :preset) }.to raise_error(ArgumentError, /B-Control.*give the request's bytes/)
    end

    it 'matches replies to lines by index and names errors' do
      hs = described_class::Handshake
      sent = line('$fader 2', 7)
      expect(hs.expects_reply?(sent)).to eq(true)
      expect(hs.expects_reply?(described_class.request(:preset))).to eq(false)
      expect(hs.reply?(sent, reply(7, 0))).to eq(true)
      expect(hs.reply?(sent, reply(8, 0))).to eq(false)
      expect(hs.error(sent, reply(7, 0))).to be_nil
      expect(hs.error(sent, reply(7, 9))).to eq('the unit answered error 9 (baditemindex: element number out of range)')
      expect(hs.label(sent)).to eq('line 7: $fader 2')
      # The preset name message shares command 21 but is longer
      expect(described_class.reply([0xF0, 0, 0x20, 0x32, 0, 0x14, 0x21, 0, 3, *'x'.ljust(24).bytes, 0xF7])).to be_nil
    end

    it 'finds its reader by port name or kind' do
      expect(sysex.reader_for_port('BCF2000:BCF2000 MIDI 1 20:0')&.name).to eq('B-Control')
      expect(sysex.reader_for_port('BCR2000 Port 1')&.name).to eq('B-Control')
      expect(sysex.reader_for_port(:b_control)&.name).to eq('B-Control')
      expect(sysex.reader_for_port('USB MIDI Interface')).to be_nil
    end
  end
end
