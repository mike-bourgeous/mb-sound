require_relative '../../../../support/setting_states'

SettingStates.families

# (the states themselves run in setting_states/, a file for each part of a
# family, so a parallel run spreads them)
RSpec.describe('every declared setting, in every state a live number has', :aggregate_failures) do
  examples = SettingStates::EXAMPLES

  after { MB::Sound.rewind }

  # The classes a graph can hold whose settings are cells: those that declare,
  # and those that inherit declarations.
  def self.holders
    MB::Sound::GraphNode::Declared.classes.select { |c| c.is_a?(Class) && c != MB::Sound::GraphNode::BuilderSection::Setting }
      .flat_map { |c| [c, *ObjectSpace.each_object(c.singleton_class).to_a] }.uniq
      .select { |c| c.name&.start_with?('MB::Sound') && !(c.declared.empty? && c.declared_families.empty?) }.map(&:name).sort
  end

  it 'has an example of every class with declared settings, inherited ones too' do
    expect(holders = self.class.holders).to include('MB::Sound::GraphNode::FourPole', 'MB::Sound::Notes::NoteEnvelope')
    left = holders - examples.map(&:holder) - SettingStates::WITHOUT.keys
    expect(left).to eq([]), "#{left.inspect}: give each a SettingStates.example (a subclass inherits its parent's settings: check that each means the same there)"
  end

  SettingStates::WITHOUT.each do |holder, (e, why)|
    it "#{holder} has none: #{why}" do
      _, c = SettingStates.play(SettingStates.code(e), [[2, nil]])
      expect(c.entries.keys.grep(%r{\A#{e.key}/})).to eq([])
    end
  end

  it 'runs every family\'s examples in setting_states/, each once' do
    files = Dir[File.expand_path('setting_states/*_spec.rb', __dir__)].flat_map { |f| File.read(f).scan(/'every setting in every state', :(\w+), (\d+)/) }
    expect(files.map { |f, n| [f.to_sym, n.to_i] }).to match_array(SettingStates::PARTS.flat_map { |f, n| Array.new(n) { |i| [f, i] } })
    expect(SettingStates.families.keys).to match_array(SettingStates::PARTS.keys)
  end
end
