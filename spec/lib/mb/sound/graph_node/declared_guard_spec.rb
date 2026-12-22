require 'yaml'

# The guard over live knobs M5 ("really things should be fully tunable"):
# every setting of a class that declares parameters (GraphNode::Declared) is
# declared, exempt in the class with a reason (`exempt :seed, 'a new seed is
# a new take'`), or listed in PENDING below as not done yet.  Two sources say
# what the settings are, since neither has them all: the class's own
# constructor, and the census (spec/support/knob_settings.yml), which also
# has those a DSL call hands to an object inside (lp4's drive_mode).
#
# A new constructor argument of such a class fails here until it is one of
# the three.  Declaring a pending setting fails too, until it leaves PENDING.
RSpec.describe('declared parameters: every setting is declared, exempt, or pending', :aggregate_failures) do
  SETTINGS = YAML.load_file(File.expand_path('../../../../support/knob_settings.yml', __dir__)).freeze

  # The census's holder for a class, where its name isn't the class's own.
  HOLDERS = { 'MB::Sound::Tone' => 'Tone', 'MB::Sound::Envelope' => 'Envelope', 'MB::Sound::Notes::Glide' => 'Notes::Glide' }.freeze

  # Settings the census knows by another name in the class: { class => {
  # name there or in the constructor => declared name, or nil for the
  # plumbing it isn't a setting }}.
  ALIASES = {
    'MB::Sound::GraphNode::FourPole' => { source: nil, filter: nil },
    'MB::Sound::GraphNode::MapNode' => { source: nil, spelling: nil, arithmetic: nil, branch: nil },
    'MB::Sound::GraphNode::FilterBank' => { input: nil, bands: nil, sample_rate: nil },
    'MB::Sound::Envelope' => { segments: nil, sample_rate: nil, curve: :'segment.curve', shape: :'segment.shape' },
    'MB::Sound::Notes::Glide' => { stream: nil, notes: nil, sample_rate: nil },
    'MB::Sound::Tone' => { sample_rate: nil },
    'MB::Sound::GraphNode::Strip' => { wires: nil, offset_at: nil, sample_rate: nil, stop_early: nil, branches: nil, lone: nil },
  }.freeze

  # Not declared yet, by class (live knobs M5's sweep empties this).
  PENDING = YAML.load(<<~YAML).transform_values { |v| v.split.map(&:to_sym) }.freeze
    MB::Sound::GraphNode::FourPole: drive_mode clip normalize self_oscillate compensation resonance_curve tuning drive_makeup
    MB::Sound::GraphNode::MapNode: curve
    MB::Sound::GraphNode::FilterBank: band.ratio band.type band.response band.harmonic band.gains serial normalize pan_law morph channels count fundamental_hz
    MB::Sound::Envelope: release_at loop hold sensitivity velocity_range velocity_scale legato octaves retrigger hold_last gate trigger velocity choke lift
    MB::Sound::Notes::Glide: from overshoot shape cycles legato resume marks
    MB::Sound::Tone: wave_type frequency amplitude phase width phase_mod feedback feedback_gain gain reset noise sync sync_ratio soft_sync keep_dc clean free keep_feedback feedback_dc pivot interpolation scan_wrap random_phase start_cycles fm_index seed noise_seed table lock
  YAML

  def self.declaring = MB::Sound::GraphNode::Declared.classes.select { |c| c.is_a?(Class) && c.name && c.name.start_with?('MB::Sound') }

  # The class's own constructor: GraphNode prepends one that takes anything
  # (GraphNode::IvarPreset::Init), whose parameters say nothing.
  def self.constructor(klass)
    m = klass.instance_method(:initialize)
    m = m.super_method while m && !m.owner.equal?(klass) && m.super_method
    m
  end

  def self.settings(klass)
    args = constructor(klass).parameters.filter_map { |kind, n| n if %i[key keyreq opt req].include?(kind) }
    census = SETTINGS.fetch(HOLDERS.fetch(klass.name) { klass.name.delete_prefix('MB::Sound::') }, {}).keys.map(&:to_sym)
    (args + census).uniq
  end

  it 'reads real constructors (this guard once read a wrapper that takes anything, and passed on nothing)' do
    expect(self.class.settings(MB::Sound::Envelope)).to include(:attack, :retrigger, :'segment.time')
    expect(self.class.settings(MB::Sound::GraphNode::FourPole)).to include(:cutoff, :drive_mode)
    self.class.declaring.each { |c| expect(self.class.settings(c).length).to be >= 1, c.name }
  end

  declaring.each do |klass|
    it klass.name do
      done = klass.declared.keys + klass.declared_families.keys.map { |word, n| :"#{word}.#{n}" } + klass.exempt_settings.keys
      done += klass.allocate.then { |x| x.is_a?(MB::Sound::GraphNode::Strip) ? %i[offset wire.level] : [] }
      names = ALIASES.fetch(klass.name, {})
      pending = PENDING.fetch(klass.name, [])
      left = self.class.settings(klass).filter_map { |n| names.key?(n) ? names[n] : n }.uniq - done
      expect(left - pending).to eq([]), "#{klass}: #{(left - pending).inspect} neither declared (param, option) nor exempt (exempt :name, 'why')"
      expect(pending - left).to eq([]), "#{klass}: #{(pending - left).inspect} done now: take out of PENDING"
    end
  end
end
