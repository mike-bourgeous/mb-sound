RSpec.describe(MB::Sound::BControl::Preset) do
  describe '.blank' do
    it 'starts an empty preset that a reader parses back to the same settings' do
      p = described_class.blank(name: 'built')
      expect(p.to_bcl).to eq(<<~BCL)
        $rev F1
        $preset
          .name 'built                   '
          .snapshot off
          .request off
          .egroups 4
          .fkeys on
          .lock off
          .init
        $end
      BCL
      expect(p.elements).to eq([])
      expect(p.model).to eq('BCF2000')
      expect(p.chain.lines.first.model).to eq(0x14)
      expect(described_class.blank(model: :bcr).model).to eq('BCR2000')
      expect { described_class.blank(model: :xyz) }.to raise_error(ArgumentError, /:bcf and :bcr/)
    end

    it 'keeps a LEARN output before .init, as the unit writes it, and reads it back' do
      p = described_class.blank
      p.learn_output = [0xF0, 0x7D, 1, 0xF7]
      p.learn_output = [0xF0, 0x7D, 2, 0xF7] # (replaces, one statement)
      rows = p.to_bcl.lines.map(&:strip)
      expect(rows.index('.tx $F0 $7D $02 $F7')).to eq(rows.index('.init') - 1)
      expect(rows.count { |r| r.start_with?('.tx') }).to eq(1)
      expect(described_class.parse(p.to_bcl).learn_output).to eq([0xF0, 0x7D, 2, 0xF7])
      p.learn_output = nil
      expect(p.learn_output).to be_nil
      expect { p.learn_output = [256] }.to raise_error(ArgumentError, /1 to 125 bytes/)
    end
  end

  describe 'NOTE buttons' do
    it 'makes momentary NOTE buttons with a velocity, channel, and mode, and reads them back' do
      p = described_class.blank
      b = p.button(33)
      b.note = 33
      b.channel = 16
      expect(b.to_s).to eq('button 33: note 33, channel 16, velocity 127, toggleoff (momentary)')
      expect(b.rows.map(&:strip)).to eq(['$button 33', '.easypar NOTE 16 33 127 toggleoff', '.showvalue on', '.default 0'])
      b.velocity = 100
      b.mode = 'toggleon'
      back = described_class.parse(p.to_bcl).button(33)
      expect([back.type, back.note, back.channel, back.velocity, back.mode]).to eq([:note, 33, 16, 100, 'toggleon'])
      expect { b.mode = 'increment' }.to raise_error(ArgumentError, /toggleoff \(momentary\) or toggleon/)
      expect { p.fader(1).note = 1 }.to raise_error(ArgumentError, /only buttons send notes/)
      expect { p.button(34).velocity = 1 }.to raise_error(ArgumentError, /isn't a NOTE button/)
    end
  end
end
