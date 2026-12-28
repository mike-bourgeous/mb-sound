#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Brings saved sets, graph documents, and library files of older formats to
# the form that mb-sound reads and writes now, and says how far each sounds
# from what it was.
#
# Usage: $0 PATH [...]                    how many files there are of each format
#        $0 --to DIR PATH [...]           converted copies in DIR; PATH is left alone
#        $0 --in-place PATH [...]         the files themselves
#        $0 --reader                      the folder of the mb-sound that reads all older ones
#
# PATH is a file or a folder (searched for .rb files that begin with a `graph
# N` or `library N` line).
#
# mb-sound reads one format, and its history has the versions that read the
# others.  This script checks the one that a file needs out into a folder
# (tmp/reader-COMMIT of the checkout, or of $MB_SOUND_CHECKOUT_TMP) and compiles
# it there the first time (a minute or two), so it needs a checkout of mb-sound
# with its git history, not an installed gem.  An older file can also be played
# there as it is:
#
#     cd $(bin/convert_saved.rb --reader) && bin/sound.rb
#
# A document of one graph keeps its text, comments too, with what later
# formats changed written out (a delay's `dry: 0`, a reverb's `level:
# -18.6.db`); a set from format 46 on too if it sounds the same so, and any
# other set is loaded and saved again.  The old mb-sound plays each as it was,
# and this one as it is now, --seconds of it (4) and of each scene of a set.  The
# line says how far apart they are, in dB below the peak; one further apart than
# --apart (-80) is not written, nor is one that this mb-sound doesn't load.
# --to never writes over a file that says something else.
#
# Examples:
#     $0 ~/my_sets
#     $0 --to /tmp/converted ~/my_sets

require 'bundler/setup'
require 'mb-sound'
require 'mb/sound/graph_io/converter'

MB::Sound.script(
  args: 0..,
  to: [nil, String, 'Write converted copies into this folder'],
  in_place: [false, 'Write the converted text into the files themselves'],
  seconds: [4.0, 'How much of each document, and of each scene, is compared (0: nothing)', 0.0..60.0],
  apart: [-80.0, 'The most a converted document may differ, in dB below its peak', -200.0..40.0],
  reader: [false, 'Only make the mb-sound that reads every older file, and print its folder'],
) { |paths, p|
  converter = MB::Sound::GraphIO::Converter
  stop = ->(why) { raise MB::Sound::ScriptRunner::InputError, why }
  next puts(converter::Reader.new(MB::Sound::GraphIO::LAST_READER).dir) if p.reader
  stop.('Pass the files or folders to convert') if paths.empty?

  # ({ file => where it goes below --to })
  files = paths.flat_map { |path|
    stop.("#{path} isn't there") unless File.exist?(path)
    next [[path, File.basename(path)]] if File.file?(path)
    Dir.glob('**/*.rb', base: path).sort.map { |f| [File.join(path, f), paths.length > 1 ? File.join(File.basename(File.expand_path(path)), f) : f] }
  }.to_h.select { |f, _| converter.kind_of(File.read(f).scrub) }

  unless p.to || p.in_place
    puts 'No saved documents or library files there' if files.empty?
    kinds = files.keys.map { |f| converter.kind_of(File.read(f).scrub) }.map { |kind, format| [kind == :library ? :library : :graph, format] }
    kinds.tally.sort.each do |(kind, format), n|
      puts "#{kind} #{format}: #{n} file#{'s' unless n == 1}#{' (as it is written now)' if format == MB::Sound::GraphIO::Step.current(kind)}"
    end
    next
  end
  twice = files.group_by(&:last).find { |_, list| list.length > 1 }
  stop.("#{twice[1].map(&:first).join(' and ')} would both be #{twice[0]} in #{p.to}: convert them one at a time") if p.to && twice

  counts = Hash.new(0)
  converter.new(seconds: p.seconds, apart: p.apart).convert(files.keys).each do |r|
    target = p.in_place ? r.path : File.join(p.to, files[r.path])
    text = r.converted || (File.read(r.path) if p.to)
    # (a bundle's sounds go with it: { file => where })
    assets = p.to && File.dirname(r.path).end_with?('.mbg') ? File.join(File.dirname(r.path), 'assets') : nil
    sounds = assets ? Dir.glob('**/*', base: assets).select { |f| File.file?(File.join(assets, f)) }.to_h { |f| [File.join(assets, f), File.join(File.dirname(target), 'assets', f)] } : {}
    other = sounds.find { |from, to| File.exist?(to) && !FileUtils.identical?(from, to) }&.last
    how = if r.problem then "NOT CONVERTED: #{r.problem}"
          elsif p.to && text && File.exist?(target) && File.read(target) != text
            # (the file itself, where --to is its own folder, or a newer one)
            "NOT WRITTEN: #{target} is there and says something else (give --to another folder, or move it away)"
          elsif other then "NOT WRITTEN: #{other} is there and is another sound (give --to another folder, or move it away)"
          elsif !r.changed? then 'as it is written now'
          elsif r.apart && r.apart > p.apart then "NOT WRITTEN: #{r.apart.round(1)} dB apart (--apart #{r.apart.ceil} writes it)"
          elsif r.apart.nil? then 'converted, not compared'
          else r.same? ? 'converted, the same samples' : "converted, #{r.apart.round(1)} dB apart"
          end
    counts[how.sub(/[:,] .*/, '')] += 1
    puts "#{r.path} (#{r.kind} #{r.format}): #{how}"
    next if how.start_with?('NOT')

    FileUtils.mkdir_p(File.dirname(target)) if p.to
    sounds.each do |from, to|
      next if File.exist?(to)
      FileUtils.mkdir_p(File.dirname(to))
      FileUtils.cp(from, to)
    end
    MB::Sound::Internal.replace_file(target, text) if text
  end
  puts counts.map { |k, n| "#{n} #{k}" }.join(', ')
  stop.('Some files were left as they are') if counts.keys.any? { |k| k.start_with?('NOT') }
}
