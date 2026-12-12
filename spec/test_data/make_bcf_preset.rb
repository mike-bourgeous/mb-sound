# Generates spec/test_data/bcf_preset.syx: a synthetic Behringer BCF2000
# preset dump built by hand from the documented format (Mark van den Berg,
# "B-Control MIDI Implementation" 1.2.9, sections 7.1 and 13-18), not from
# a real unit and not with MB::Sound::BControl (so it checks the library):
# one SysEx message per BCL line, F0 00 20 32 <device 0> <model 14> 20
# <index MSB> <index LSB> <ASCII text> F7, indexes from 0, $rev F1 to $end.
#
#     ruby spec/test_data/make_bcf_preset.rb

TEXT = <<~BCL.freeze
  $rev F1
  $preset
    .name 'synthetic spec preset   '
    .snapshot off
    .request off
    .egroups 4
    .fkeys on
    .lock off
    .init
  $encoder 1
    .easypar CC 1 1 0 127 absolute
    .showvalue on
    .mode 1dot
    .resolution 96 96 96 96
  $encoder 2
    .easypar NRPN 2 300 0 127 relative-2
    .showvalue on
    .mode bar
    .resolution 96 192 768 2304
  $button 33
    .easypar CC 1 64 127 0 toggleoff
    .showvalue on
  $button 34
    .showvalue off
    .mode down
    .minmax 0 0
    .tx $B0 $10 val
  $fader 1
    .easypar CC 1 7 0 127 absolute
    .showvalue on
    .motor on
    .override move
    .keyoverride off
  $fader 2
    .easypar CC 1 2 0 127 absolute
    .showvalue on
    .motor on
    .override move
    .keyoverride off
  $fader 3
    .easypar PB 3 127
    .showvalue on
    .motor off
    .override pickup
    .keyoverride off
  $end
BCL

bytes = TEXT.lines.map(&:chomp).each_with_index.flat_map do |line, i|
  [0xF0, 0x00, 0x20, 0x32, 0x00, 0x14, 0x20, i >> 7, i & 0x7F, *line.bytes, 0xF7]
end
File.binwrite(File.join(__dir__, 'bcf_preset.syx'), bytes.pack('C*'))
