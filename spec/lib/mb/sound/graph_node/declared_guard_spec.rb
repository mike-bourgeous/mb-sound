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
  KNOB_SETTINGS = YAML.load_file(File.expand_path('../../../../support/knob_settings.yml', __dir__)).freeze

  # The census's holder for a class, where its name isn't the class's own.
  HOLDERS = {
    'MB::Sound::Tone' => 'Tone', 'MB::Sound::Envelope' => 'Envelope', 'MB::Sound::Notes::Glide' => 'Notes::Glide',
    'MB::Sound::Filter::SVF' => 'Filter DSL (Filter::SVF via SampleWrapper)',
    **%w[Pan Balance Width Position Matrix].to_h { |c| ["MB::Sound::GraphNode::ChannelMixer::#{c}", 'Mixing (ChannelMixer kinds)'] },
  }.freeze

  # Constructor arguments that are wiring in any class.
  PLUMBING = %i[input source sample_rate].freeze

  # Settings the census knows by another name in the class: { class => {
  # name there or in the constructor => declared name, or nil for the
  # plumbing it isn't a setting }}.
  ALIASES = {
    'MB::Sound::GraphNode::FourPole' => { filter: nil },
    # (one census entry for all: each has some of these)
    **{ Pan: %i[position law], Balance: %i[position law], Width: %i[amount], Position: %i[x y law], Matrix: %i[matrix_cell.gain] }.to_h { |c, own|
      ["MB::Sound::GraphNode::ChannelMixer::#{c}", (%i[inputs matrix complex position x y amount law matrix_cell.gain] - own).to_h { |n| [n, nil] }.merge('matrix_cell.gain': (:'cell.gain' if c == :Matrix))]
    },
    'MB::Sound::GraphNode::MapNode' => { spelling: nil, arithmetic: nil, branch: nil },
    'MB::Sound::GraphNode::FilterBank' => { bands: nil },
    'MB::Sound::GraphNode::Integral' => { range: :low },
    'MB::Sound::GraphNode::Within' => { range: :low },
    'MB::Sound::GraphNode::SampleHold' => { range: :low },
    'MB::Sound::Envelope' => { segments: nil, curve: :'segment.curve', shape: :'segment.shape' },
    'MB::Sound::Notes::Glide' => { stream: nil, notes: nil },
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
    census = KNOB_SETTINGS.fetch(HOLDERS.fetch(klass.name) { klass.name.delete_prefix('MB::Sound::') }, {}).keys.map(&:to_sym)
    (args + census).uniq - PLUMBING
  end

  it 'reads real constructors (this guard once read a wrapper that takes anything, and passed on nothing)' do
    expect(self.class.settings(MB::Sound::Envelope)).to include(:attack, :retrigger, :'segment.time')
    expect(self.class.settings(MB::Sound::GraphNode::FourPole)).to include(:cutoff, :drive_mode)
    self.class.declaring.each { |c| expect(self.class.settings(c).length).to be >= 1, c.name }
  end

  declaring.each do |klass|
    it klass.name do
      done = klass.declared.keys + klass.declared_families.keys.map { |word, n| :"#{word}.#{n}" } + klass.exempt_settings.keys
      names = ALIASES.fetch(klass.name, {})
      pending = PENDING.fetch(klass.name, [])
      left = self.class.settings(klass).filter_map { |n| names.key?(n) ? names[n] : n }.uniq - done
      expect(left - pending).to eq([]), "#{klass}: #{(left - pending).inspect} neither declared (param, option) nor exempt (exempt :name, 'why')"
      expect(pending - left).to eq([]), "#{klass}: #{(pending - left).inspect} done now: take out of PENDING"
    end
  end

  # A constructor that takes `**options` hides its settings from this guard,
  # so its class must be in the census, which lists them.
  it 'finds the census entry of a class whose constructor takes any keyword' do
    open = self.class.declaring.select { |c| self.class.constructor(c).parameters.any? { |kind, _| kind == :keyrest } }
    expect(open.reject { |c| KNOB_SETTINGS.key?(HOLDERS.fetch(c.name) { c.name.delete_prefix('MB::Sound::') }) }).to eq([])
  end

  # Builders (Presettable modules that wire nodes) whose settings aren't live
  # yet: no BuilderSection.  One that has it turns each of its `param` lines or
  # says why not (declared_contract_spec does it for the flanger; each
  # family's sweep spec for its own).  Builders with no `param` lines at all
  # (chorus, compress, ping_pong ...) are in the census only: the sweep
  # writes their lines, which brings them here.
  PENDING_BUILDERS = %w[
    MB::Sound::Bass808
    MB::Sound::Boom
    MB::Sound::GraphNode::Chebyshev
    MB::Sound::GraphNode::DbShaper
    MB::Sound::GraphNode::Phaser
    MB::Sound::GraphNode::Reverb
    MB::Sound::GraphNode::RoomSmash
    MB::Sound::GraphNode::Rotary
    MB::Sound::GraphNode::TapeEcho
    MB::Sound::GraphNode::TornWoofer
    MB::Sound::Sample::Lofi
    MB::Sound::Struck
  ].freeze

  def self.builders
    ObjectSpace.each_object(Module).select { |m|
      m.name&.start_with?('MB::Sound') && m.singleton_class.include?(MB::Sound::Presettable) && m.preset_family_name && !m.preset_params.empty?
    }.to_h { |m|
      file = m.singleton_methods(false).filter_map { |n| m.method(n).source_location&.first }.concat([Object.const_source_location(m.name)&.first]).compact.uniq
      [m.name, file.any? { |f| File.file?(f) && File.read(f).include?('BuilderSection.new(') }]
    }
  end

  it 'every builder with declared settings makes them live, or is pending' do
    left = self.class.builders.reject { |_, live| live }.keys.sort
    expect(left - PENDING_BUILDERS).to eq([]), "#{(left - PENDING_BUILDERS).inspect}: give their settings a BuilderSection"
    expect(PENDING_BUILDERS - left).to eq([]), "#{(PENDING_BUILDERS - left).inspect}: live now, take them out of PENDING_BUILDERS"
  end
end
