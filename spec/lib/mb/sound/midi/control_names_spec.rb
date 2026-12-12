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
    expect(described_class::SHORT.keys).to all(be_between(0, 127))
    expect(described_class::FULL.keys).to eq(described_class::SHORT.keys)
    expect(described_class::SHORT).to be_frozen.and be_a(Hash)
    expect(described_class::SHORT.values).to all(be_a(String).and(be_frozen))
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

  it "makes a user's own table with Hash#merge, its names over the shared ones" do
    own = names::SHORT.merge(1 => 'Modulation', 3 => 'Thing').freeze
    expect(own[1]).to eq('Modulation')
    expect(own[3]).to eq('Thing')
    expect(own[74]).to eq('Brightness')
    expect(own[9]).to be_nil
    expect(names::SHORT[1]).to eq('Mod Wheel')
    expect(MB::Sound::Notes::CONTROL_NAMES[1]).to eq('Modulation')
  end

  # What a registry of users checked, kept where a spec can: every user's
  # own table in lib/ is listed here (with what it is for), each made once
  # with SHORT.merge, and none repeats a shared name as its own.
  it "lists every user's own table in lib/, each naming only what differs from the shared names" do
    users = { 'lib/mb/sound/notes.rb' => 'Notes::CONTROL_NAMES: the voices\' names, "Modulation" in ACID XML maps and control lists' }
    sites = Dir['lib/**/*.rb'].flat_map { |f| File.readlines(f).reject { |l| l.lstrip.start_with?('#') }.grep(/ControlNames::SHORT\.merge\(/).map { f } }
    expect(sites.sort).to eq(users.keys.sort), "A new table user? List it here with what it is for: #{sites.inspect}"
    own = MB::Sound::Notes::CONTROL_NAMES.reject { |n, name| names::SHORT[n] == name }
    expect(own).to eq(1 => 'Modulation')
  end

  it "gives the library's own controller specs their user's names" do
    s = MB::Sound
    s::Notes::GM_CONTROLS.each_value { |spec| expect(spec.name).to eq(s::Notes::CONTROL_NAMES[spec.number]) }
    expect(s::Notes::RESONANCE_AMOUNT.name).to eq(s::Notes::CONTROL_NAMES[71])
    s::MIDI::Transform::Sustain::CONTROL_SPECS.each { |spec| expect(spec.name).to eq(names::SHORT[spec.number]) }
  end

  # The exports of every built-in controller spec: the ACID XML parameter
  # map, the control list, and the specs' names and params
  # (spec/test_data/make_control_names_exports.rb), written on the commit
  # before the names moved into the table and checked byte for byte then;
  # rewritten once on purpose since (control-names-1's derived names, the
  # maintainer's "If a name can be derived from context, use the derived
  # name.  Otherwise use the shared name"; the report lists the lines).
  it 'exports the built-in controller specs as the fixture has them' do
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
    expect(found).to eq([]), "Controller names belong in MIDI::ControlNames (a user's own names: ControlNames::SHORT.merge(n => 'Name')):\n#{found.join("\n")}"
  end
end
