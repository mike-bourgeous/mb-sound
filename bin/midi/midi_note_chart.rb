#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Shows the attack velocity of notes while they are held.
#
# A terminal screen (MB::Sound::MidiViewer): the 128 notes an octave to a
# row (-1 to 9) and a pitch class to a column (C to B), a held note's
# attack velocity bright, a released note's release velocity dim and
# negative, the last note and the number held under them, and the events
# coming in below, in a log of their own.  The chart is the terminal UI's
# :midi_notes pane and the log its :midi pane, so the console shows the
# same on its own MIDI input (`ui :tiles`, then `ui.show :midi_notes`).
# Without a terminal, or with --no-ui: a line per event, then the chart as
# a table.
#
# Reads live MIDI (JACK or RtMidi; see MB::Sound::MIDI::Input) or a MIDI file
# played in real time (see MB::Sound::MIDI::RealtimeReader).  Without an
# argument, connect a MIDI source to the port it creates.  All 16 channels
# are merged (the last event on any channel) unless --channel picks one,
# which the chart, the log, and the plain lines all show.
#
# Keys (? lists them): q or Esc quits (also Ctrl-C).  A file's end ends it;
# then one line says what was charted (--no-ui ends with the table).
#
# Usage: $0 [options] [part_of_a_midi_source_name_or_midi_filename]
#
# Examples:
#     $0 spec/test_data/c_major.mid
#     $0 --channel 10 spec/test_data/midi.mid
#     $0 --no-ui spec/test_data/note_velocity.mid    # plain lines
#     $0 Arturia                                   # live input from a source named like it

require 'bundler/setup'

require 'mb-sound'

MB::Sound.script(
  args: 0..1,
  ui: [true, 'Show the chart screen on a terminal (--no-ui: plain lines)'],
  channel: [nil, 'Chart one MIDI channel (1 to 16; default: all, merged)', '-c', Integer],
) { |(input), p|
  MB::Sound::MidiViewer.new(input, chart: :notes, channel: p.channel, ui: p.ui ? :auto : false).run
}
