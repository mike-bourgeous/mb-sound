# Guard (control-names-1): a module's own methods (module_function, or
# `def self.x`) never take the name of a Module method that other code
# calls on every module to identify or compare it (#name, #to_s, #hash,
# ...).  midi-charts-2's MIDI::ControlNames.name(number) once replaced
# Module#name, and everything asking modules for their names (the graph
# document registry, help's method lists) raised: 90 failures.  Hooks
# meant to be overridden (const_missing, included, ...) are not covered.
RSpec.describe('Module method names (guard)') do
  let(:identity) { %i[name to_s inspect hash eql? == === equal? class is_a? kind_of? instance_of? respond_to? method methods frozen? freeze dup clone] }

  # Modules that had such a method before this guard, with why it stays.
  let(:allowed) {
    { 'MB::Sound::RubyValue.hash' => 'formats a Hash as Ruby (module_function); RubyValue is never a Hash key; predates the guard' }
  }

  it 'finds no module function named like a Module identity method outside the allowed ones' do
    mods = ObjectSpace.each_object(Module).select { |m| !m.is_a?(Class) && (Module.instance_method(:name).bind_call(m) || '').start_with?('MB::') }
    found = mods.flat_map { |m|
      (m.singleton_class.instance_methods(false) & identity).map { |x| "#{Module.instance_method(:name).bind_call(m)}.#{x}" }
    }
    bad = found.sort - allowed.keys
    expect(bad).to eq([]), "#{bad.join(', ')}: a module function shadows the Module method other code calls to identify modules; rename it (MIDI::ControlNames.short, not .name)"
  end
end
