#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Brings saved sets, graph documents, and library files of older formats to
# the form that mb-sound writes now, and compares how each sounds before and
# after.
#
# Usage: $0 PATH [...]                    how many files there are of each format
#        $0 --to DIR PATH [...]           converted copies in DIR; PATH is left alone
#        $0 --in-place PATH [...]         the files themselves
#
# PATH is a file or a folder (searched for .mbg.rb and .rb files that begin
# with a `graph N` or `library N` line).  A document of one graph keeps its
# text, comments too, with what later formats changed written out (a delay's
# `dry: 0`, a reverb's `level: -18.6.db`); a set is loaded and saved again.
# A bundle (NAME.mbg/) comes with its assets.
#
# Each document is played before and after, --seconds of it and of each scene
# (graphs by a few notes, or saws for an effect).  The line of each says how
# far apart they are, in dB below the peak; a file further apart than --apart
# is not written, nor is one that can't be converted.
#
# Examples:
#     $0 presets
#     $0 --in-place presets
#     $0 --to /tmp/converted ~/my_sets

require 'bundler/setup'
require 'mb-sound'
require 'fileutils'

MB::Sound.script(
  args: 1..,
  to: [nil, String, 'Write converted copies into this folder'],
  in_place: [false, 'Write the converted text into the files themselves'],
  seconds: [4.0, 'How much of each document, and of each scene, is compared (0: nothing)', 0.0..60.0],
  apart: [-80.0, 'The most a converted document may differ, in dB below its peak', -200.0..0.0],
) { |paths, p|
  raise MB::Sound::ScriptRunner::InputError, '--to and --in-place are two ways to write: pick one' if p.to && p.in_place
  converter = MB::Sound::GraphIO::Converter

  # ([file, where it goes below --to] each)
  files = paths.flat_map { |path|
    raise MB::Sound::ScriptRunner::InputError, "#{path} isn't there" unless File.exist?(path)
    next [[path, File.basename(path)]] if File.file?(path)
    Dir.glob('**/*.rb', base: path).sort.map { |f| [File.join(path, f), f] }
  }
  files = files.filter_map { |f, below| (kind = converter.kind_of(File.read(f).scrub)) && [f, below, *kind] }

  unless p.to || p.in_place
    puts 'No saved documents or library files there' if files.empty?
    files.group_by { |_, _, kind, format| [kind == :library ? :library : :graph, format] }.sort.each do |(kind, format), list|
      now = kind == :library ? MB::Sound::Library::FORMAT : MB::Sound::GraphIO::FORMAT
      puts "#{kind} #{format}: #{list.length} file#{'s' unless list.length == 1}#{' (as it is written now)' if format == now}"
    end
    next
  end

  convert = converter.new(seconds: p.seconds, apart: p.apart)
  counts = Hash.new(0)
  files.each do |file, below, _|
    r = convert.convert(file)
    how = if r.problem then "NOT CONVERTED: #{r.problem}"
          elsif !r.changed? then 'as it is written now'
          elsif r.apart && r.apart > p.apart then "NOT WRITTEN: #{r.apart.round(1)} dB apart"
          elsif r.apart.nil? then 'converted, not compared'
          else r.same? ? 'converted, the same samples' : "converted, #{r.apart.round(1)} dB apart"
          end
    how += '; saved once more it reads otherwise' if r.changed? && r.steady == false
    counts[how.sub(/[:,] .*/, '').sub(/;.*/, '')] += 1
    puts "#{file} (#{r.kind} #{r.format}): #{how}"
    next if how.start_with?('NOT')

    target = p.in_place ? file : File.join(p.to, below)
    if p.to
      FileUtils.mkdir_p(File.dirname(target))
      assets = File.join(File.dirname(file), 'assets')
      FileUtils.cp_r(assets, File.dirname(target)) if File.dirname(file).end_with?('.mbg') && File.directory?(assets)
    end
    text = r.converted || (File.read(file) if p.to)
    File.write(target, text) if text
  end
  puts counts.map { |k, n| "#{n} #{k}" }.join(', ')
  raise MB::Sound::ScriptRunner::InputError, 'Some files were left as they are' if counts.keys.any? { |k| k.start_with?('NOT') }
}
