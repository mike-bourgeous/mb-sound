# Writes spec/test_data/control_names_exports.txt: every exported or
# printed form of the library's own controller specs (Notes::GM_CONTROLS,
# Notes::RESONANCE_AMOUNT, the sustain pedals, an unnamed v.cc), as ACID XML
# parameter maps, control lists, and the specs' names and params.  Made on
# the commit before control-names-1 moved those names into
# MIDI::ControlNames; spec/lib/mb/sound/midi/control_names_spec.rb checks
# the same text byte for byte, so the move changes no export.
#
# Run: bundle exec ruby spec/test_data/make_control_names_exports.rb
require 'bundler/setup'
require 'mb-sound'

module ControlNamesExports
  module_function

  def text
    s = MB::Sound
    specs = s::Notes::GM_CONTROLS.values + [s::Notes::RESONANCE_AMOUNT] + s::MIDI::Transform::Sustain::CONTROL_SPECS +
            [s::MIDI::ControlSpec.new(number: 74), s::MIDI::ControlSpec.new(number: 3)]
    map = s::MIDI::ControlMap.new(specs)
    out = +''
    out << "== specs\n"
    specs.each { |sp| out << [sp.number, sp.name, sp.param.name, sp.description].inspect << "\n" }
    out << "== GM_CONTROLS\n"
    s::Notes::GM_CONTROLS.each { |k, sp| out << "#{k} #{sp.number} #{sp.name}\n" }
    out << "== to_s\n" << map.to_s << "\n"
    out << "== inspect\n" << map.inspect << "\n"
    out << "== acid xml\n" << map.to_acid_xml(name: 'all_controls')
    out
  end
end

File.write(File.join(__dir__, 'control_names_exports.txt'), ControlNamesExports.text) if $PROGRAM_NAME == __FILE__
