# Hex views and byte diffs of SysEx messages (MIDI::SysEx::Hex, ::Diff), on
# synthetic messages.
RSpec.describe(MB::Sound::MIDI::SysEx::Hex, :aggregate_failures) do
  let(:sysex) { MB::Sound::MIDI::SysEx }
  let(:korg) { sysex::Message.new(bytes: [0xF0, 0x42, 0x30, 0x68, *'Hello, SysEx!'.bytes, 0x01, 0xF7].pack('C*')) }

  it 'prints a description, the header fields, then rows of 16 bytes with ASCII' do
    expect(korg.hex.to_s).to eq(<<~HEX.chomp)
      Korg, 19 bytes
      F0 | 42 Korg | 16 data bytes | F7
      0000  F0 42 30 68 48 65 6C 6C  6F 2C 20 53 79 73 45 78  |.B0hHello, SysEx|
      0010  21 01 F7                                          |!..|
    HEX
    expect(korg.hex.inspect).to eq(korg.hex.to_s)
  end

  it 'shows three-byte manufacturer IDs and incomplete messages' do
    m = sysex.messages([0xF0, 0x00, 0x20, 0x29, 0x01, 0x02])
    expect(m.first.hex.to_s).to eq(<<~HEX.chomp)
      Novation, 6 bytes (INCOMPLETE: no F7)
      F0 | 00 20 29 Novation | 2 data bytes
      0000  F0 00 20 29 01 02                                 |.. )..|
    HEX
  end

  it 'numbers the messages of a dump' do
    dump = sysex::Dump.new(messages: [korg, korg], path: nil)
    text = dump.hex.to_s
    expect(text.lines.grep(/\A\d\. Korg/).length).to eq(2)
    expect(text).to include("\n\n2. Korg, 19 bytes\n")
  end

  describe MB::Sound::MIDI::SysEx::Diff do
    it 'marks the differing bytes under both rows and folds identical rows' do
      a = [0x7D, *(1..39)]
      b = a.dup
      b[33] = 0x7F
      d = sysex::Message.new(bytes: [0xF0, *a, 0xF7].pack('C*')).diff([0xF0, *b, 0xF7])
      expect(d.count).to eq(1)
      expect(d.offsets).to eq([34])
      expect(d.same?).to eq(false)
      expect(d.to_s).to eq(<<~DIFF.chomp)
        1 byte differs (0x0022); a 42 bytes, b 42 bytes
          a: non-commercial
          (2 identical rows)
        a 0020  1F 20 21 22 23 24 25 26  27 F7                    |. !"#$%&'.|
        b 0020  1F 20 7F 22 23 24 25 26  27 F7                    |. ."#$%&'.|
                      ^^
      DIFF
    end

    it 'counts bytes past the shorter side as differing, and says when all match' do
      d = korg.diff(korg.bytes + "\xF0\x7D\xF7".b)
      expect(d.count).to eq(3)
      expect(d.to_s).to include('message 2: 3 bytes differ (0x0000, 0x0001, 0x0002); a 0 bytes, b 3 bytes', 'a 0000  -- -- --')
      expect(korg.diff(korg).same?).to eq(true)
      expect(korg.diff(korg).to_s).to eq("identical; a 19 bytes, b 19 bytes\n  a: Korg")
    end

    it 'compares B-Control lines whose text changed' do
      path = 'spec/test_data/bcf_preset.syx'
      dump = sysex.load(path)
      p = dump.preset
      p.fader(2).nrpn = [1, 23]
      d = sysex::Dump.new(messages: p.messages, path: nil).diff(dump)
      expect(d.to_s.lines.first).to start_with('22 bytes differ in 1 of 46 messages')
      expect(d.to_s).to include('message 35: ', 'b: Behringer B-Control BCL line 34: "  .easypar CC 1 2 0 127 absolute" (BCF2000, device 1)')
    end
  end
end
