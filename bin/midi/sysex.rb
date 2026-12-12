#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Captures, shows, compares, and sends MIDI System Exclusive dumps (patches, banks, control surface presets).
#
# Usage: $0 COMMAND [options] [FILE...]
#
#   capture   listens on MIDI sources and saves each dump to a .syx file
#             (--from part of a source's name, --timeout, --count, --dir,
#             --request NAME_OR_HEX with --to: ask the device first)
#   send      sends .syx files to --to, paced (--gap, --rate), waiting for
#             the device's replies where it gives them (a Behringer
#             BCF2000/BCR2000 answers each line; --no-replies skips that;
#             --store N stores a B-Control preset in memory slot N); a
#             .bcl file is a B-Control preset's text, sent line by line
#   show      prints one line per dump in each file (--hex: every byte;
#             --text: what a reader decodes, e.g. a B-Control preset's text;
#             --bcl: only a B-Control preset's text, to edit and send back)
#   diff      prints the bytes that differ between two files
#   ports     lists the MIDI sources and destinations
#
# Plain lines only; exits when the job ends (Ctrl-C stops a capture or a
# send, keeping what arrived).  The same commands in the console
# (bin/sound.rb): sysex.capture, sysex.dump, sysex.request, sysex.transmit,
# sysex.load(path).hex, sysex.device('BCF') (help :sysex).
#
# Examples:
#     $0 ports
#     $0 capture --from BCF --count 1                  # then EDIT + PRESET < on the unit
#     $0 capture --from BCF --to BCF --request preset  # ask the unit for its preset
#     $0 show --text tmp/sysex/x.syx
#     $0 show --hex patch.syx
#     $0 diff a.syx b.syx
#     $0 send --to BCF preset.syx
#     $0 show --bcl tmp/sysex/x.syx > fader.bcl        # edit fader.bcl, then:
#     $0 send --to BCF --store 3 fader.bcl
#     $0 send --to 'USB MIDI' --gap 0.1 --rate 3125 bank.syx

require 'bundler/setup'
require 'mb-sound'

COMMANDS = %w[capture send show diff ports].freeze

# A request for --request: hex bytes ("F0 00 20 32 7F 7F 40 7F F7"), a memory
# slot number, or a name the device's reader knows (preset, all, identity).
def request_of(text)
  return nil if text.nil?

  t = text.strip
  return t.split(/[\s,]+/).map { |h| Integer(h, 16) } if t.match?(/\AF0([\s,]+\h\h?)*\z/i)
  return Integer(t) if t.match?(/\A\d+\z/)

  t.to_sym
end

MB::Sound.script(
  args: 1..,
  from: [nil, String, '-F', 'capture: part of the MIDI source names to listen on (default every source); send: the source replies come from (default --to)'],
  to: [nil, String, '-t', 'send, capture --request: part of the MIDI destination name'],
  timeout: [60.0, Float, '-T', 'capture: seconds to listen', 0.1..86_400.0],
  count: [nil, Integer, '-n', 'capture: stop after this many dumps', 1..100_000],
  request: [nil, String, '-r', 'capture: ask the device first (a request name like preset, a slot number, or hex bytes "F0 ... F7"; needs --to)'],
  dir: [nil, String, '-d', 'capture: the folder for files (default tmp/sysex/ of the checkout)'],
  gap: [nil, Float, '-g', 'send: seconds between messages (default 0.02, or none when the device replies)', 0.0..10.0],
  rate: [nil, Float, 'send: bytes per second at most (3125 is a MIDI cable)', 1.0..1_000_000.0],
  replies: [true, 'send: wait for the device\'s replies where its reader knows them (--no-replies skips)'],
  store: [nil, Integer, 'send: store a B-Control preset in this memory slot', 1..32],
  hex: [false, '-x', 'show: every byte, 16 a row with ASCII'],
  text: [false, 'show: what a reader decodes (a B-Control preset\'s BCL text, SQ-80 programs)'],
  bcl: [false, 'show: only the BCL text of B-Control dumps (to edit and send back as a .bcl file)'],
  api: [nil, String, 'MIDI API: alsa, jack, or core (default: as the console picks)'],
) { |args, p|
  command, *files = args
  unless COMMANDS.include?(command)
    hint = DidYouMean::SpellChecker.new(dictionary: COMMANDS).correct(command.to_s).first
    $stderr.puts "sysex.rb: unknown command #{command.inspect}#{"; did you mean #{hint}?" if hint} (commands: #{COMMANDS.join(', ')}; --help)"
    exit 1
  end

  api = p.api&.to_sym
  sysex = MB::Sound::SysExMethods::Console.new
  status = 0
  begin
    case command
    when 'ports'
      puts 'MIDI sources (capture --from):'
      sysex.ports(:in, api: api)
      puts 'MIDI destinations (send --to):'
      sysex.ports(:out, api: api)

    when 'show'
      abort 'sysex.rb show: give one or more .syx files' if files.empty?
      files.each_with_index do |f, i|
        dump = MB::Sound::MIDI::SysEx.load(f)
        if p.bcl
          texts = dump.programs.select { |o| o.respond_to?(:to_bcl) }
          raise ArgumentError, "#{f} has no B-Control dump (BCL text)" if texts.empty?

          texts.each { |o| print o.to_bcl }
          next
        end

        puts if i > 0
        puts dump
        if p.hex
          puts
          puts dump.hex
        end
        next unless p.text

        objects = dump.programs
        puts '  (no reader decodes these messages)' if objects.empty?
        objects.each do |o|
          puts
          puts(o.respond_to?(:to_bcl) ? o.to_bcl : o.to_s)
        end
      end

    when 'diff'
      abort 'sysex.rb diff: give two .syx files' unless files.length == 2
      d = MB::Sound::MIDI::SysEx.load(files[0]).diff(MB::Sound::MIDI::SysEx.load(files[1]))
      puts d
      status = 1 unless d.same?

    when 'capture'
      abort 'sysex.rb capture: files are not taken (--dir names the folder)' unless files.empty?
      request = request_of(p.request)
      abort 'sysex.rb capture: --request needs --to (the device to ask)' if request && p.to.nil?

      sysex.capture(p.from, request: request, to: p.to, timeout: p.timeout, count: p.count, dir: p.dir, api: api)
      sysex.wait
      puts sysex.status.lines.first

    when 'send'
      abort 'sysex.rb send: give one or more .syx files and --to' if files.empty? || p.to.nil?
      files.each do |f|
        # (a .bcl file: a B-Control preset's text, as show --bcl writes it)
        source = File.extname(f).casecmp?('.bcl') ? MB::Sound::BControl::Preset.parse(File.read(f)) : MB::Sound::MIDI::SysEx.load(f)
        puts "sysex: sending #{f}"
        s = sysex.transmit(source, to: p.to, from: p.from, api: api, gap: p.gap, rate: p.rate, replies: p.replies, store: p.store)
        s.wait
        unless s.sent?
          status = 1
          break
        end
      end
    end
  rescue Interrupt
    sysex.stop
    puts sysex.status
    status = 130
  rescue MB::Sound::MIDI::SysEx::FormatError, ArgumentError, Errno::ENOENT, MB::Sound::FastMIDI::Error, MB::Sound::FastAudio::Error => e
    $stderr.puts "sysex.rb #{command}: #{e.message}"
    status = 1
  ensure
    sysex.close
  end
  exit status
}
