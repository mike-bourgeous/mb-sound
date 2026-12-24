#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Splits sound files at their silences: a file for each sound, numbered from
# _01, beside the original or in another folder (MB::Sound::SoundSplitter;
# bin/record.rb --split does the same while recording).  Channels, sample
# rate, and the samples stay as they are (a 16-bit .flac's pieces are 24-bit
# ones holding the same values), the original isn't changed, and no file is
# written over.
#
# Usage: $0 [options] file [...]
#
# Examples:
#     $0 --dry-run organ.flac             # where it would cut
#     $0 organ.flac                       # organ_01.flac, organ_02.flac, ...
#     $0 -t -60 -g 1 -o samples organ.flac   # quieter sounds, longer gaps, into samples/

require 'bundler/setup'
require 'mb-sound'

MB::Sound.script(
  args: 1..,
  threshold: [-50.0, 'The level in dB that starts a sound', '-t', Float],
  gap: [0.5, 'Seconds of silence that end one', '-g', Float],
  before: [0.05, 'Seconds kept ahead of each sound', Float],
  after: [0.1, 'Seconds kept after each sound', Float],
  output: [nil, 'The folder for the pieces (default: beside the file)', '-o', String],
  dry_run: [false, 'List the pieces without writing them', '-n']
) { |files, p|
  error = MB::Sound::ScriptRunner::InputError
  begin
    MB::Sound::SoundSplitter.new(sample_rate: 48000, threshold: p.threshold, gap: p.gap, before: p.before, after: p.after)
  rescue ArgumentError => e
    raise error, e.message
  end

  unread = 0
  files.each do |file|
    raise error, "There is no file #{file}" unless File.file?(file)
    raise error, "#{file} has no ending that says its format" if File.extname(file).empty?
    folder = p.output || File.dirname(file)
    raise error, "There is no folder #{folder}" unless File.directory?(folder)
    ext = File.extname(file)
    base = File.join(folder, File.basename(file, ext))
    numbered = /\A#{Regexp.escape(File.basename(base))}_\d\d+#{Regexp.escape(ext)}\z/
    old = Dir.children(folder).sort.find { |f| f.match?(numbered) } # (a folder lists its files in any order)
    raise error, "#{old} exists; choose another folder with -o" if old && !p.dry_run

    begin
      input = MB::Sound.file_input(file, resample: nil)
    rescue StandardError => e
      warn "Can't read #{file}: #{e.message.lines.first.strip}"
      unread += 1
      next
    end
    # (lossless samples as they were: ffmpeg would choose 16 bits for .aiff, and
    # AAC for .m4a)
    codec = input.info[:codec_name].to_s
    codec = nil unless codec.start_with?('pcm_') || codec == 'alac'
    rate = input.sample_rate
    splitter = MB::Sound::SoundSplitter.new(sample_rate: rate, threshold: p.threshold, gap: p.gap, before: p.before, after: p.after)
    count = 0
    out = nil
    from = peak = 0
    each = ->(event, value) {
      case event
      when :start
        count += 1
        from = value
        peak = 0.0
        out = MB::Sound.file_output(format('%s_%02d%s', base, count, ext), sample_rate: rate, channels: input.channels, codec: codec) unless p.dry_run
      when :data
        peak = [peak, *value.map { |c| c.abs.max }].max
        out&.write(value)
      when :stop
        out&.close
        puts format('%s_%02d%s  %8.2f s to %8.2f s  (%.2f s, peak %.1f dB)', base, count, ext, from / rate, value / rate, (value - from) / rate, 20 * Math.log10(peak))
      end
    }
    loop do
      data = input.read(65_536)
      break if data.nil? || data[0].nil? || data[0].empty?
      splitter.push(data, &each)
    end
    splitter.finish(&each)
    input.close
    puts "#{file}: no sound over #{p.threshold} dB (-t sets the level)" if count == 0
  end
  exit 1 if unread > 0
}
