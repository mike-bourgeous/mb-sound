# Writes spec/test_data/control_names_exports.txt: every exported or
# printed form of the library's own controller specs (Notes::GM_CONTROLS,
# Notes::RESONANCE_AMOUNT, the sustain pedals, unnamed ControlSpecs, a
# voice's and transforms' unnamed controllers), as ACID XML
# parameter maps, control lists, and the specs' names and params.  First
# made on the commit before control-names-1 moved those names into
# MIDI::ControlNames (the move changed no byte), rewritten once on purpose
# for the names of unnamed controllers (derived from context, else the
# shared table's); spec/lib/mb/sound/midi/control_names_spec.rb checks
# the same text byte for byte, so any other change to an export shows.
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
    # (unnamed controllers in a voice and in transforms' moving params;
    # added with control-names-1's derived names)
    notes = s::Notes.new(s.seq(s::C4).n4.loop)
    notes.cc(74)
    notes.cc(1)
    notes.cc(20, name: 'Cutoff')
    specs += notes.control_specs
    stream = s.seq(s::C4).n4.loop.stream.humanize(s.cc(21, 0..0.03), velocity: s.cc(22, 0..0.4)).swing(s.cc(23, 0.5..0.7))
      .chance(s.cc(24, 0.3..1)).swing(s.cc(25, 0.5..0.7, name: 'Groove') + s.cc(26))
    specs += stream.param_control_specs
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
