# MIDI::ControlNames (midi-charts-2): the standard controller names the
# controller history, the CC chart's footer, and the MIDI log print.
RSpec.describe(MB::Sound::MIDI::ControlNames, :aggregate_failures) do
  it 'names the standard controllers, short and in full, and the LSBs of 0 to 31' do
    expect(described_class.short(0)).to eq('Bank Select')
    expect(described_class.short(1)).to eq('Mod Wheel')
    expect(described_class.short(7)).to eq('Volume')
    expect(described_class.short(10)).to eq('Pan')
    expect(described_class.short(11)).to eq('Expression')
    expect(described_class.short(64)).to eq('Sustain')
    expect(described_class.short(74)).to eq('Brightness')
    expect(described_class.full(71)).to eq('Sound Controller 2 (resonance / timbre)')
    expect(described_class.full(74)).to eq('Sound Controller 5 (brightness / cutoff)')
    expect(described_class.short(33)).to eq('Mod Wheel LSB')
    expect(described_class.short(32)).to eq('Bank Select LSB')
    expect(described_class.short(3)).to be_nil
    expect(described_class.full(3)).to be_nil
    expect(described_class.label(74)).to eq('cc 74 Brightness')
    expect(described_class.label(3)).to eq('cc 3')
    expect(described_class.label(74)).to be_frozen
    expect(described_class::NAMES.keys).to all(be_between(0, 127))
  end

  it 'names every controller the voices read by a GM name (Notes::GM_CONTROLS)' do
    MB::Sound::Notes::GM_CONTROLS.each_value do |spec|
      expect(described_class.short(spec.number)).not_to be_nil, "cc #{spec.number} (#{spec.name}) has no name"
    end
  end
end
