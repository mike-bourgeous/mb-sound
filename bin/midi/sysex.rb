#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Captures, shows, compares, and sends MIDI System Exclusive dumps (patches, banks, control surface presets).
#
# Usage: $0 COMMAND [options] [files]   (--help prints the commands, examples,
# and options by command: SYSEX_USAGE below; the script helpers have one flat
# option list, so this script prints its own help, the same text for
# --help and for no arguments)
#
# A few guesses work without a command word: `$0 --from NAME [NEW.syx]`
# captures from NAME (into NEW.syx), `$0 FILE.syx` shows the file; other
# words get "sysex.rb needs a command" with the line to type.
#
# In the console (bin/sound.rb): sysex.dump 'name', sysex.device('name'),
# sysex.load(path).hex, sysex.transmit (help :sysex).

require 'bundler/setup'
require 'shellwords'
require 'mb-sound'

# The commands: [arguments, what it does].
SYSEX_COMMANDS = {
  'capture' => ['[FILE]', 'receive dumps from a device into .syx files'],
  'send' => ['FILE...', 'send .syx or .bcl files to a device'],
  'show' => ['FILE...', 'print what a .syx file holds'],
  'diff' => ['A B', 'compare two .syx files byte by byte'],
  'ports' => ['', 'list MIDI sources and destinations (the names for --from and --to)'],
  'probe' => ['--to NAME', 'ask a device who it is: checks the route both ways'],
}.freeze

# The help: the same text for --help and for no arguments.
SYSEX_USAGE = <<~TEXT.freeze
  #{File.readlines(__FILE__)[1].delete_prefix('#').strip}

  Usage: sysex.rb COMMAND [options] [files]

  #{SYSEX_COMMANDS.map { |c, (a, what)| format('  %-16s %s', "#{c} #{a}".strip, what) }.join("\n")}

  Examples:
    sysex.rb ports
    sysex.rb capture --from BCF2000 preset.syx     then start the dump on the device
                                                   (BCF2000: hold EDIT, press PRESET <)
    sysex.rb show --bcl preset.syx > preset.bcl    edit preset.bcl, then:
    sysex.rb send --to BCF2000 --store 3 preset.bcl
    sysex.rb probe --to BCF2000 --api alsa           when a send gets no reply

  Options for sysex.rb, by command:
    capture [FILE]
      -F, --from NAME          part of a MIDI source's name, any case (default: every source)
      -T, --timeout SECONDS    how long to listen (default 60)
      -n, --count N            stop after N dumps (default: 1 with a FILE, else no limit)
      -d, --dir FOLDER         where files go without a FILE (default: tmp/sysex/ of the checkout)
      -r, --request WHAT       ask the device first: preset, a slot number, or hex "F0 ... F7"
      -t, --to NAME            where --request goes (part of a MIDI destination's name)
    send FILE...
      -t, --to NAME            part of a MIDI destination's name, any case (needed)
      -F, --from NAME          where the device's replies come from (default: the --to name)
      -g, --gap SECONDS        wait between messages (default 0.02; none when the device replies)
          --rate BYTES         bytes per second at most (3125 is a MIDI cable)
          --[no-]replies       wait for the device's reply to each message where it gives one
          --store N            a B-Control preset: also keep it in memory slot N (1-32)
    probe --to NAME
      -t, --to NAME            the device's MIDI destination (any part of its name)
      -F, --from NAME          where its answer comes from (default: the --to name)
      -T, --timeout SECONDS    how long to listen (default 2 for probe)
    show FILE...
      -x, --hex                every byte, 16 a row, with ASCII
          --text               what a reader decodes (a B-Control preset's text, SQ-80 programs)
          --bcl                only a B-Control preset's text (to edit and send back)
    every command
          --api API            MIDI API: alsa, jack, or core (default: as the console picks)
      -h, --help               this help
TEXT

# Says what to type instead (stderr), prints the usage, and exits 1.
def needs_command(why)
  $stderr.puts "sysex.rb needs a command: #{why}"
  $stderr.puts
  $stderr.puts SYSEX_USAGE
  exit 1
end

# A request for --request: hex bytes ("F0 00 20 32 7F 7F 40 7F F7"), a memory
# slot number, or a name the device's reader knows (preset, all, identity).
def request_of(text)
  return nil if text.nil?

  t = text.strip
  return t.split(/[\s,]+/).map { |h| Integer(h, 16) } if t.match?(/\AF0([\s,]+\h\h?)*\z/i)
  return Integer(t) if t.match?(/\A\d+\z/)

  t.to_sym
end

if ARGV.include?('-h') || ARGV.include?('--help')
  puts SYSEX_USAGE
  exit 0
end
if ARGV.empty?
  $stderr.puts 'sysex.rb needs a command (capture, send, show, diff, ports)'
  puts SYSEX_USAGE
  exit 1
end

SYSEX_PARAMS = {
  from: [nil, String, '-F', 'part of a MIDI source name (capture; send: where replies come from)'],
  to: [nil, String, '-t', 'part of a MIDI destination name (send; capture --request)'],
  timeout: [60.0, Float, '-T', 'capture: seconds to listen', 0.1..86_400.0],
  count: [nil, Integer, '-n', 'capture: stop after this many dumps', 1..100_000],
  request: [nil, String, '-r', 'capture: ask the device first'],
  dir: [nil, String, '-d', 'capture: the folder for files'],
  gap: [nil, Float, '-g', 'send: seconds between messages', 0.0..10.0],
  rate: [nil, Float, 'send: bytes per second at most', 1.0..1_000_000.0],
  replies: [true, 'send: wait for the device\'s replies'],
  store: [nil, Integer, 'send: keep a B-Control preset in this memory slot', 1..32],
  hex: [false, '-x', 'show: every byte'],
  text: [false, 'show: what a reader decodes'],
  bcl: [false, 'show: only a B-Control preset\'s text'],
  api: [nil, String, 'MIDI API: alsa, jack, or core'],
}.freeze

# Each option's default and the flag that sets it, for #typed.
SYSEX_DEFAULTS = SYSEX_PARAMS.transform_values(&:first).freeze
SYSEX_FLAGS = SYSEX_PARAMS.to_h { |k, spec| [k, spec.find { |s| s.is_a?(String) && s.match?(/\A-\w\z/) } || "--#{k}"] }.freeze

# The command line to type: +command+ with +files+ and the options the
# user gave (+p+), as changed by +over+ (e.g. to: 'NAME'), so every refusal
# ends with the corrected line built from what was typed.
def typed(p, command, files, **over)
  parts = ['sysex.rb', command]
  SYSEX_DEFAULTS.each do |k, default|
    v = over.key?(k) ? over[k] : p.send(k)
    next if v == default || v.nil?

    parts << if v == true then SYSEX_FLAGS[k]
             elsif v == false then "--no-#{k}"
             else "#{SYSEX_FLAGS[k]} #{(v.is_a?(Float) && v == v.to_i ? v.to_i : v).to_s.shellescape}"
             end
  end
  (parts + files.map(&:shellescape)).join(' ')
end

MB::Sound.script(**SYSEX_PARAMS) { |args, p|
  command, *files = args

  # Guesses without a command word (learned from how the tool was first
  # tried): --from alone, or with a new file, captures; existing files show
  unless SYSEX_COMMANDS.key?(command)
    words = args
    if words.empty?
      needs_command("to capture from a device, type: #{typed(p, 'capture', [], from: 'NAME')} (sysex.rb ports lists the names)") unless p.from
      command = 'capture'
      $stderr.puts "sysex.rb: no command given, so capturing (as #{typed(p, 'capture', [])})"
    elsif words.all? { |w| File.file?(w) }
      if p.to
        needs_command("to send #{words.join(' ')}, type: #{typed(p, 'send', words)}")
      end
      command = 'show'
      files = words
      $stderr.puts "sysex.rb: no command given, so showing (as #{typed(p, 'show', words)})"
    elsif p.from && words.length == 1 && !File.exist?(words.first)
      command = 'capture'
      files = words
      $stderr.puts "sysex.rb: no command given, so capturing into #{words.first} (as #{typed(p, 'capture', words)})"
    else
      w = words.first
      hint = DidYouMean::SpellChecker.new(dictionary: SYSEX_COMMANDS.keys).correct(w.to_s).first
      why = if hint
              "#{w.inspect} is not one; did you mean #{hint}?"
            elsif w.end_with?('.syx') && !File.exist?(w)
              "to capture into #{w}, type: #{typed(p, 'capture', [w], from: 'NAME')} (sysex.rb ports lists the names)"
            else
              "#{w.inspect} is not one (commands: #{SYSEX_COMMANDS.keys.join(', ')})"
            end
      needs_command(why)
    end
  end

  api = p.api&.to_sym
  sysex = MB::Sound::SysExMethods::Console.new
  status = 0
  begin
    case command
    when 'probe'
      raise ArgumentError, "needs --to NAME (sysex.rb ports lists the destinations): #{typed(p, 'probe', [], to: p.from || 'NAME', from: nil)}" if p.to.nil?

      got = sysex.probe(to: p.to, from: p.from, api: api, timeout: p.timeout == SYSEX_DEFAULTS[:timeout] ? 2 : p.timeout)
      status = 1 if got.empty?

    when 'ports'
      puts 'MIDI sources (capture --from NAME; any part of a name, any case):'
      sysex.ports(:in, api: api)
      puts 'MIDI destinations (send --to NAME):'
      sysex.ports(:out, api: api)

    when 'show'
      raise ArgumentError, "give a .syx file: #{typed(p, 'show', ['FILE.syx'])}" if files.empty?

      files.each_with_index do |f, i|
        dump = MB::Sound::MIDI::SysEx.load(f)
        if p.bcl
          texts = dump.programs.select { |o| o.respond_to?(:to_bcl) }
          raise ArgumentError, "#{f} has no B-Control dump (BCL text); to see what it holds: #{typed(p, 'show', [f], bcl: false, text: true)}" if texts.empty?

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
      raise ArgumentError, "give two files: #{typed(p, 'diff', (files + ['A.syx', 'B.syx']).first(2))}" unless files.length == 2

      d = MB::Sound::MIDI::SysEx.load(files[0]).diff(MB::Sound::MIDI::SysEx.load(files[1]))
      puts d
      status = 1 unless d.same?

    when 'capture'
      if files.length > 1
        raise ArgumentError, "capture takes one FILE (later dumps go to FILE-2.syx, ...), or --dir for a folder: #{typed(p, 'capture', [files.first])}"
      end

      path = files.first
      request = request_of(p.request)
      raise ArgumentError, "--request needs --to (the device to ask): #{typed(p, 'capture', files, to: p.from || 'NAME')}" if request && p.to.nil?

      count = p.count || (path ? 1 : nil)
      where = path || "#{p.dir || MB::Sound::MIDI::SysExCapture.default_dir}/"
      taken = path && File.exist?(path) ? " (#{path} exists: the dump goes to the next free name, #{File.basename(path, '.*')}-2...)" : ''
      limit = "for up to #{p.timeout.to_i == p.timeout ? p.timeout.to_i : p.timeout} s#{count ? ", #{count} dump#{'s' unless count == 1}" : ''}"
      start = request ? 'asking the device for it now' : 'start the dump on the device'
      announce = "sysex: capturing from %s into #{where.gsub('%', '%%')} #{limit}#{taken.gsub('%', '%%')}: #{start} (Ctrl-C stops)"
      sysex.capture(p.from, request: request, to: p.to, timeout: p.timeout, count: count, path: path, dir: p.dir, api: api, announce: announce)
      sysex.wait
      puts sysex.status.lines.first

    when 'send'
      raise ArgumentError, "give a file: #{typed(p, 'send', ['FILE.syx'], to: p.to || 'NAME')}" if files.empty?
      raise ArgumentError, "needs --to (sysex.rb ports lists the destinations): #{typed(p, 'send', files, to: p.from || 'NAME', from: nil)}" if p.to.nil?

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
    # (Ctrl-C is how a capture stops, as its line says: the bin/midi
    # scripts' one convention, a normal end with status 0; MB::Sound::CtrlC)
    sysex.stop
    puts sysex.status
    status = 0
  rescue MB::Sound::MIDI::Ports::NotFound => e
    $stderr.puts "sysex.rb #{command}: #{e.message}"
    $stderr.puts '(--from and --to take any part of a name, any case; sysex.rb ports lists them)'
    status = 1
  rescue MB::Sound::MIDI::SysEx::FormatError, ArgumentError, Errno::ENOENT, MB::Sound::FastMIDI::Error, MB::Sound::FastAudio::Error => e
    $stderr.puts "sysex.rb #{command}: #{e.message}"
    status = 1
  ensure
    sysex.close
  end
  exit status
}
