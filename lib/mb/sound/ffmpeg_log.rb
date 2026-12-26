require 'tempfile'

module MB
  module Sound
    # What one ffmpeg or ffprobe says when something goes wrong, for the error
    # that a failed read or write raises (carols-fixes-1: they said only
    # "failed with status 245", or "Broken pipe").  The process writes into a
    # file, which holds no open descriptor here and can't fill up and block it
    # as a pipe would.
    class FFMPEGLog
      # What ffmpeg says when it can't start one of its threads.
      NO_THREADS = /Resource temporarily unavailable/

      # The most lines an error quotes.
      MOST = 3

      # What ffmpeg (or ffprobe) wrote, as an error quotes it: its first
      # lines, without the "[flac @ 0x5581]" in front of each.
      def self.quote(text)
        lines = text.to_s.scrub('?').lines.map { |l| l.gsub(/^(\[[^\]]* @ 0x\h+\] )+/, '').strip }.reject(&:empty?).uniq
        said = lines.first(MOST).join('; ')
        said += ' (too many threads or processes are running: ffmpeg needs a few of each)' if text.to_s.scrub('?').match?(NO_THREADS)
        said
      end

      def initialize
        @file = Tempfile.new('mb-sound-ffmpeg')
        @file.close
      end

      # Where the process writes (its stderr).
      def path = @file.path

      # What it said (see .quote); '' if nothing.
      def text
        path ? self.class.quote(File.read(path)) : ''
      rescue SystemCallError
        ''
      end

      # Removes the file.
      def delete = @file.unlink
    end
  end
end
