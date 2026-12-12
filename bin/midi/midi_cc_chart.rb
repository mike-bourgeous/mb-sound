#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Shows the last-received value of MIDI CCs in a table layout.
#
# A terminal screen (MB::Sound::MidiViewer): the 128 controllers ten to a
# row (the row label plus the column is the controller number), the ones
# that moved in the last second drawn reversed, the last one named under
# them, and the events coming in below, in a log of their own.  The chart
# is the terminal UI's :midi_ccs pane and the log its :midi pane, so the
# console shows the same on its own MIDI input (`ui :tiles`, then
# `ui.show :midi_ccs`).  Without a terminal, or with --no-ui: a line per
# event, then the chart as a table.
#
# Reads live MIDI (JACK or RtMidi; see MB::Sound::MIDI::Input) or a MIDI file
# played in real time (see MB::Sound::MIDI::RealtimeReader).  Without an
# argument, connect a MIDI source to the port it creates.  All 16 channels
# are merged (the last value on any channel) unless --channel picks one.
#
# Keys (? lists them): q or Esc quits (also Ctrl-C).  A file's end ends it;
# the chart is printed as a table when it ends.
#
# Usage: $0 [options] [part_of_a_midi_source_name_or_midi_filename]
#
# Examples:
#     $0 spec/test_data/mod_wheel.mid
#     $0 --channel 2 spec/test_data/dense_modulated.mid
#     $0 --no-ui spec/test_data/midi.mid    # plain lines
#     $0 Arturia                          # live input from a source named like it

require 'bundler/setup'

require 'mb-sound'

MB::Sound.script(
  args: 0..1,
  ui: [true, 'Show the chart screen on a terminal (--no-ui: plain lines)'],
  channel: [nil, 'Chart one MIDI channel (1 to 16; default: all, merged)', '-c', Integer],
) { |(input), p|
  MB::Sound::MidiViewer.new(input, chart: :ccs, channel: p.channel, ui: p.ui ? :auto : false).run
}
