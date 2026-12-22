#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Prints MIDI events as they arrive, one line each, from live MIDI or a MIDI
# file played in real time: a MIDI monitor in the terminal's own scrolling
# output, so the terminal's scrollback, search, and copy work.  Can forward
# every event to a MIDI destination.
#
# Each line (MB::Sound::MIDI::EventFormat, the same rows as the console's
# `ui.show :midi_events` pane) has the event's time in seconds to the
# millisecond, the time since the line before it (+0.000 for events that
# came together, such as two faders moved at once), the channel (counted
# from 1), the kind, the number in a column of its own (a controller's, a
# note's with C4 = 60, a program's, a decoded NRPN's 14-bit "151", its MSB:LSB "(1:23)" beside it), the
# value, the name (the controller's or parameter's standard name, the
# note's "C4" with ↓ pressed or ↑ released), and the bytes in hex:
#
#      time    since ch   kind       number value name                bytes
#     0.104   +0.054 ch1  cc              7   100 Volume              B0 07 64
#     0.130   +0.026 ch1  cc             74    64 Brightness          B0 4A 40
#     0.250   +0.000 ch10 note on        36  v120 C2 ↓                99 24 78
#     0.271   +0.000 ch1  ↳ cc14       1+33  8201 Mod Wheel
#
# On a terminal the lines fit its width (the bytes go first, then long
# names are cut, then the name column; the number column always stays)
# and are colored in the UI's theme; piped, every line has every column
# (so captures diff cleanly) and no colors.
#
# RPNs, NRPNs, and 14-bit controller pairs (MB::Sound::MIDI::ParamDecoder)
# print as the controllers that came in, then one "↳ nrpn  151  8192
# (1:23)" line with the decoded value (a step: its signed change, "+1";
# an encoder's burst of steps one line, "+20 (20 steps)"); a value from a
# lone half or a 7-bit one names its controller ("= 0 7-bit cc 6");
# --no-param-ccs leaves those controllers out.  Saved logs keep one line
# per step.
#
# Clock ticks, active sensing, and MIDI time code quarter frames would
# flood the lines, so they are summarized as a note when they start, stop,
# or the clock's tempo moves ("-- clock running, about 120.0 BPM", "--
# active sensing stopped"; MB::Sound::MIDI::RealtimeSummary); --realtime
# prints every one.  Start, continue, stop, and song position messages are
# always printed.
#
# Events come from a MIDI::Stream (see MB::Sound::MIDI::RealtimeReader):
# live MIDI through JACK or RtMidi (see MB::Sound::MIDI::Input), or a MIDI
# file played in real time, which ends the program at its end.  Without an
# input argument, connect a MIDI source to the port it creates.  --forward
# sends every event, as it arrived, from a MIDI source named after this
# script; --forward-to connects that source to a destination by part of
# its name.  Ctrl-C quits.
#
# --save FILE.jsonl also writes what arrives to a MIDI event log for people,
# scripts, and agents to analyze (MB::Sound::MIDI::EventLog): a header line,
# then one JSON object per line: each raw event with its exact time in
# seconds (and JACK frame on JACK), the bytes in hex (a SysEx message
# whole), and the row's fields (channel from 1, kind, number, value, name);
# each decoded parameter marked "derived" with the lines it came from;
# each notice.  Realtime messages are written with --realtime.  The header
# holds the MIDI sources' names (they can be private: --no-names leaves
# them out).  A file of that name is never replaced (FILE-2.jsonl instead),
# and a log cut by Ctrl-C is valid up to its last line.  Give the log
# instead of a source to replay it with the same bytes at the same times
# (--fast: without waiting).
#
# Usage: $0 [options] [part_of_a_midi_source_name_or_midi_filename_or_log.jsonl]
#
# Examples:
#     $0                                       # a port to connect a source to
#     $0 Arturia                               # live input from a source named like it
#     $0 spec/test_data/midi.mid               # a file, in real time
#     $0 --forward-to Synth Arturia            # a monitor between a controller and a synth
#     $0 Arturia | tee faders.txt              # every column, no colors
#     $0 --save faders.jsonl Arturia           # also a log to analyze
#     $0 --fast faders.jsonl                   # the log replayed at once

require 'bundler/setup'

require 'mb-sound'

MB::Sound.script(
  args: 0..1,
  forward: [false, 'Forward events from a virtual MIDI source'],
  forward_to: [nil, String, 'Forward events to the MIDI destination whose name contains this (implies --forward)'],
  realtime: [false, 'Print every clock, active sensing, and MIDI time code message (default: a note when they start or stop)'],
  color: [true, 'Color the lines on a terminal (--no-color: plain; also NO_COLOR, or a pipe)'],
  param_ccs: [true, 'Print the controllers that make up RPNs, NRPNs, and 14-bit pairs as well as their decoded value (--no-param-ccs: the decoded value only)'],
  save: [nil, String, 'Also write the events to this MIDI event log (.jsonl; never replaces a file)'],
  names: [true, 'Write the MIDI sources\' names in a --save log (--no-names: leave them out)'],
  fast: [false, 'Read a file or log as fast as possible instead of in real time'],
) { |(input), p|
  out = $stdout
  out.sync = true # (each line as it arrives, also through a pipe: `| tee`)
  color = p.color && MB::Sound::ColorPolicy.color?(out)
  fmt = MB::Sound::MIDI::EventFormat.new(width: out.tty? ? MB::U.width : nil)
  show = ->(row) { out.puts fmt.ansi(row, color: color) }
  log = nil
  # (+logged+: the notice's text in a --save log; nil leaves it out)
  note = lambda { |text, time, role = :dim, logged: text|
    show.(fmt.notice(text, time: time, role: role))
    log&.notice(logged, time) if logged
  }

  # (Ctrl-C quits from the moment the first line says so: the setup runs
  # inside MB::Sound::CtrlC.quits, which is what lets opening live input
  # print "Ctrl-C quits")
  MB::Sound::CtrlC.quits do
    # (live input prints its own lines: where to connect, the sources, and
    # "Reading live MIDI ..."; MIDI::Input.open_live)
    midi_in = MB::Sound::MIDI::RealtimeReader.new(input, color: color, fast: p.fast, realtime: true)
    out.puts MB::Sound::MIDI::Input.reading_text(nil, file: input) if midi_in.file?
    if p.save
      log = midi_in.log_to(p.save, script: File.basename($PROGRAM_NAME), names: p.names)
      note.("saving events to #{log.path}", 0, :warn, logged: nil)
    end

    if p.forward || p.forward_to
      # (:raw: forwarded as they arrived; the default restrikes overlapping
      # notes on one key)
      midi_out = MB::Sound::MIDI::Output.new(connect: p.forward_to, same_key: :raw)
      to = midi_out.connections.join(', ')
      text = "forwarding to #{to.empty? ? midi_out.port : to} (#{midi_out.api})"
      note.(text, 0, :warn, logged: p.names ? text : 'forwarding')
    end
    sent = 0
    failed = 0

    show.(fmt.header)
    summary = MB::Sound::MIDI::RealtimeSummary.new
    # (--no-param-ccs: a decoder like the stream's tells which controllers
    # its parameters were made of)
    sdec = midi_in.stream.param_decoder
    hider = MB::Sound::MIDI::ParamDecoder.new(window: sdec.window, pairs: sdec.pairs, detect: sdec.detect) if sdec && !p.param_ccs
    count = 0
    last = 0.0
    bursts = MB::Sound::MIDI::EventFormat::StepBursts.new
    row = ->(item) {
      burst = item.is_a?(MB::Sound::MIDI::EventFormat::StepBurst)
      show.(fmt.row(item, time: (burst ? item.event : item).time))
      count += burst ? item.count : 1 # (events, as before: a burst's steps each)
    }
    while (events = midi_in.read(wait: false, realtime: true))
      bursts.flush { |item| row.(item) } # (a burst arrives in one read)
      if events.empty?
        summary.tick(midi_in.elapsed) { |n| note.(n, midi_in.elapsed) }
        sleep 0.002
        next
      end

      events.each do |e|
        bytes = e.bytes&.bytes
        last = e.time.to_f
        timing = bytes && summary.feed(bytes[0], e.time) { |n| note.(n, e.time) }
        if log
          if e.type == :param && e.param
            log.derived(e)
          elsif e.bytes && (p.realtime || !timing)
            log.event(e, frame: midi_in.frame_of(e))
          end
        end
        if hider && e.type == :cc
          hider.expire(e.time)
          hidden = hider.reads?(e) && hider.feed(e)
        end
        if (p.realtime || !timing) && !hidden
          # (a decoded parameter, after the controllers that made it: a
          # "↳ nrpn" row; MIDI::EventFormat; an encoder's burst of steps one
          # summed row after them, EventFormat::StepBursts)
          if e.type == :param
            bursts.param(e) { |item| row.(item) }
          else
            bursts.raw(e.channel, e.type == :cc ? e.note : nil, e.time) { |item| row.(item) }
            show.(fmt.row(e, time: e.time))
            count += 1
          end
        end
        next unless midi_out && e.bytes

        begin
          midi_out.write(e.bytes)
          sent += 1
        rescue StandardError => ex
          failed += 1
          note.("forwarding failed: #{ex.message}", e.time, :bad) if failed == 1
        end
      end
    end
    bursts.flush { |item| row.(item) }
    note.("end of #{File.basename(input)}: #{count} event#{count == 1 ? '' : 's'} in #{format('%.3f', last)} s", last, :warn) if midi_in.file?
  ensure
    midi_in&.close
    log&.close
    if midi_out
      midi_out.drain # (JACK sends queued messages next cycle: the file's last ones too)
      note.("forwarded #{sent} message#{sent == 1 ? '' : 's'}#{failed > 0 ? ", #{failed} failed" : ''}", midi_in.elapsed, failed > 0 ? :bad : :warn)
      midi_out.close
    end
  end
}
