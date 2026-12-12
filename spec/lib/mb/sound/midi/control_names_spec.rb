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

# control-names-1: one table, with users' own names where their exports
# carry other names (the maintainer: "use a single shared control name
# table, with specific users allowed to set a custom name that preserves
# export").
RSpec.describe('MB::Sound::MIDI::ControlNames users', :aggregate_failures) do
  let(:names) { MB::Sound::MIDI::ControlNames }

  it "gives a user's own names where it declared them and the shared short names elsewhere" do
    view = names.with(:control_names_spec, 1 => 'Modulation', 3 => 'Thing')
    expect(view[1]).to eq('Modulation')
    expect(view[3]).to eq('Thing')
    expect(view[74]).to eq('Brightness')
    expect(view[9]).to be_nil
    expect(names.for(:control_names_spec)).to equal(view)
    expect(names.with(:control_names_spec, 1 => 'Modulation', 3 => 'Thing')).to equal(view) # (the same declaration again: a reloaded file)
    expect { names.with(:control_names_spec, 1 => 'Mod') }.to raise_error(ArgumentError, /already declared/)
    expect { names.with(:control_names_spec_2, 74 => 'Brightness') }.to raise_error(ArgumentError, /as the shared table does: leave it out/)
    expect { names.with(:control_names_spec_3, 128 => 'x') }.to raise_error(ArgumentError, /0 to 127/)
    expect { names.for(:nobody) }.to raise_error(KeyError, /No controller names declared for :nobody.*:notes/)
    expect(names::SHARED[1]).to eq('Mod Wheel')
    expect(names.for(:notes)[1]).to eq('Modulation')
  end

  it "gives the library's own controller specs the names of their table user" do
    s = MB::Sound
    s::Notes::GM_CONTROLS.each_value { |spec| expect(spec.name).to eq(names.for(:notes)[spec.number]) }
    expect(s::Notes::RESONANCE_AMOUNT.name).to eq(names.for(:notes)[71])
    s::MIDI::Transform::Sustain::CONTROL_SPECS.each { |spec| expect(spec.name).to eq(names::SHARED[spec.number]) }
  end

  # The proof that moving the names into the table changed no export: the
  # ACID XML parameter map, the control list, and the specs' names and
  # params of every built-in controller spec, as written on the commit
  # before the move (spec/test_data/make_control_names_exports.rb).
  it 'exports the built-in controller specs byte for byte as before the names moved into the table' do
    require_relative '../../../../test_data/make_control_names_exports'
    expect(ControlNamesExports.text).to eq(File.read('spec/test_data/control_names_exports.txt'))
  end

  # The guard: a controller's name is never written in lib/ beside its
  # number (a ControlSpec or a controller table entry with a literal
  # name), so every name reaching an export goes through the table.
  it 'finds no controller name written beside its number in lib/' do
    pair = /\bnumber: *\d+, *name: *['"]|\bname: *['"][^'"]*['"], *number: *\d+/
    expect("mod: { number: 1, name: 'Modulation' },").to match(pair) # (the forms the names had before)
    expect("ControlSpec.new(name: 'Sustain', number: 64)").to match(pair)
    found = Dir['lib/**/*.rb'].flat_map { |f|
      File.readlines(f).each_with_index.filter_map { |line, i| "#{f}:#{i + 1}: #{line.strip}" if line.match?(pair) && !line.lstrip.start_with?('#') }
    }
    expect(found).to eq([]), "Controller names belong in MIDI::ControlNames (a user's own names through ControlNames.with):\n#{found.join("\n")}"
  end
end
