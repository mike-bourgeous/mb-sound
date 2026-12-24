#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Records sound card inputs.  The screen shows every input of the device
# with its waveform and level; arm the ones to record, and pause and resume
# into one file (MB::Sound::InputRecorder).
#
# Keys (? lists them): arrows move, Enter arms an input, p its pair, Space
# records, pauses, and resumes, s finishes the file (Space then starts
# another), k keeps the last 20 seconds of the armed inputs even if they
# weren't recorded, n names the next file
# (~/samples/ goes to that folder, and stays), a splits into a file per sound (< and > set the level
# that starts one; bin/split.rb does it to a finished file), - and + zoom the waveforms, c clears the held peaks, q
# quits.
#
# With a file name it records at once (--paused waits for Space); without
# one, files are named by input and time.  A .flac holds up to 8 channels
# (24 bits); a .wav or .w64 (32-bit float) any number, and a .w64 may pass
# 4 GB.
#
# Usage: $0 [options] [file]
#
# Examples:
#     $0 -d USB                        # look at every input of a USB interface, then arm and record
#     $0 -d USB -a 5,6 organ.flac      # record inputs 5 and 6
#     $0 -d USB -a 1-16 --paused all.w64
#     $0 -d USB -a 5,6 --split bass.flac   # bass_01.flac, bass_02.flac, ...: a file per sound
#     $0 --list                        # the inputs' names
#     $0 --no-ui -a 1,2 x.flac         # plain lines; Ctrl-C stops

require 'bundler/setup'
require 'mb-sound'

MB::Sound.script(
  args: 0..1,
  device: [nil, "Part of the device's (JACK: the ports') name; INPUT_DEVICE wins", '-d', String],
  arm: [nil, 'Inputs to record, from 1: 5,6 or 1-8 (default: the first two with a file, else none yet)', '-a', String],
  inputs: [nil, "Without JACK: the sound card's own number of inputs (another number mixes them)", '-i', Integer],
  paused: [false, 'With a file: wait for Space'],
  split: [false, 'Record by level: a file for each sound, numbered (a on the screen)', '-s'],
  threshold: [-50.0, 'With --split: the level in dB that starts a sound', '-t', Float],
  gap: [0.5, 'With --split: seconds of silence that end one', '-g', Float],
  list: [false, 'List the inputs and exit'],
  ui: [true, 'Show the screen on a terminal (--no-ui: plain lines)']
) { |(file), p|
  if p.list
    MB::Sound::InputRecorder.list_inputs(p.device).each_with_index { |n, i| puts "#{(i + 1).to_s.rjust(3)}  #{n}" }
    next
  end

  arm = p.arm && MB::Sound::InputRecorder.parse_inputs(p.arm)
  overwrite = false
  if file && File.exist?(file) && !p.split # (split files take numbers that are free)
    raise MB::Sound::ScriptRunner::InputError, "#{file} exists; choose another name" unless $stdin.tty?
    MB::U.prevent_overwrite(file, prompt: true)
    overwrite = true
  end
  begin
    MB::Sound::SoundSplitter.new(sample_rate: 48000, threshold: p.threshold, gap: p.gap)
  rescue ArgumentError => e
    raise MB::Sound::ScriptRunner::InputError, e.message
  end

  recorder = MB::Sound::InputRecorder.new(file, overwrite: overwrite, device: p.device, arm: arm, count: p.inputs, paused: p.paused,
                                           split: p.split, threshold: p.threshold, gap: p.gap, ui: p.ui ? :auto : false)
  recorder.run
  exit 1 if recorder.failed.any?
}
