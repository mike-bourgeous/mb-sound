module MB
  module Sound
    class FFMPEGOutput < IOOutput
      # Input options for realtime output (see the +:realtime+ parameter to
      # #initialize).  By default ffmpeg reads ahead several seconds of input
      # to analyze it, and its internal thread queues hold a few more seconds
      # of 4096-frame packets, so without these a writer can get over two
      # seconds ahead of the sound card.
      REALTIME_INPUT_ARGS = [
        '-probesize', '32',
        '-analyzeduration', '0',
        '-readrate', '1',
        '-readrate_initial_burst', '0.1',
      ].freeze

      attr_reader :filename

      # True: this output writes a file (Session::Cue keeps CUE out of
      # renders into one; render wrappers such as RenderPeak pass it on).
      def writes_file?
        true
      end

      # Starts an FFMPEG process to write audio to the given +filename+.  The
      # +filename+ must point to a writable directory, unless a +format+
      # override is specified (to allow using ffmpeg's virtual output formats,
      # such as alsa, pulse, dshow, and avfoundation).
      #
      # +sample_rate+ - The sample rate to write into the output file.  This
      #                 should normally match the sample rate of the input file
      #                 or generated sound, otherwise the audio will play at a
      #                 different speed.
      # +channels+ - The number of channels to write to the output file.
      # +codec+ - An optional audio codec string to pass to ffmpeg to override
      #           its detection based on file extension.
      # +bitrate+ - An optional audio bitrate to override the default value
      #             chosen by ffmpeg, if the codec in use supports a bitrate
      #             parameter.  This may be a number of bits per second, or a
      #             string with a scale suffix like '64k'.
      # +format+ - An optional output format to override ffmpeg's detection
      #            based on file extension.  Run `ffmpeg -formats` for a list
      #            of formats supported by your copy of ffmpeg.  This may, for
      #            example, allow playback of audio to a sound card.
      # +loglevel+ - A log level to pass to ffmpeg (e.g. 'warning', 'error').
      #              By default a file's ffmpeg prints nothing, and its errors
      #              go in what #close raises.
      # +buffer_size+ - The number of samples per channel per buffer to return
      #                 in #buffer_size.  This value is sometimes used as the
      #                 minimum quantity of writable data, and on Linux is also
      #                 used by IOInput to suggest a pipe buffer size to the
      #                 kernel to reduce latency.
      # +realtime+ - If true, ffmpeg reads its input no faster than realtime
      #              and skips its initial input analysis, so writes block at
      #              playback speed instead of running seconds ahead.  Use
      #              this for sound card outputs (e.g. audiotoolbox) whose
      #              own backpressure is hidden behind ffmpeg's internal
      #              queues.  Requires ffmpeg 6.1 or newer.
      def initialize(filename, sample_rate:, channels:, codec: nil, bitrate: nil, format: nil, loglevel: nil, buffer_size: nil, metadata: nil, realtime: false)
        if format
          @filename = filename
        else
          dirname = File.expand_path(File.dirname(filename))
          raise "#{dirname.inspect} isn't a directory" unless File.directory?(dirname)
          raise "Directory #{dirname.inspect} isn't writable" unless File.writable?(dirname)
          @filename = File.join(dirname, File.basename(filename))
          @extname = File.extname(@filename)
        end

        raise "Sample rate must be a positive Numeric" unless sample_rate.is_a?(Numeric) && sample_rate > 0
        @sample_rate = sample_rate.to_f

        raise "Channels must be a positive Integer" unless channels.is_a?(Integer) && channels > 0

        # Usually format is set when ffmpeg is being used for realtime output,
        # so set a smaller pipe size to reduce buffer lag and apply
        # backpressure to playback in that case.
        buffer_size ||= format ? 2048 : 32768

        # Default to 32-bit floating point samples in .wav and .w64 files if
        # no codec is specified (ffmpeg's own default is 16 bits).
        codec ||= 'pcm_f32le' if %w[.wav .w64].include?(@extname&.downcase)

        # What a file's ffmpeg says is kept for the error (see #close), unless
        # a loglevel lets it through to the terminal
        log = FFMPEGLog.new unless loglevel || format

        # One thread for the encoder and the filters: ffmpeg starts one a
        # core for them otherwise (21 threads in all on 16 cores, 6 with
        # this), which writes the same bytes no sooner than the song renders,
        # and a render with a stem for each of 60 tracks ran the machine out
        # of threads (carols-fixes-1)

        # no shellescape because no shell
        super(
          [
            'ffmpeg',
            '-nostdin',
            '-y',
            '-filter_threads', '1',
            '-loglevel', loglevel || (log ? 'error' : '8'),
            '-ar', @sample_rate.to_s,
            '-ac', channels.to_s,
            '-f', 'f32le',
            *(realtime ? REALTIME_INPUT_ARGS : []),
            '-i', 'pipe:',
            '-threads', '1',
            *(format ? ['-f', format.to_s] : []),
            *(codec ? ['-acodec', codec.to_s] : []),
            *(bitrate ? ['-b:a', bitrate.to_s] : []),
            *(metadata ? make_metadata(metadata) : []),
            @filename
          ],
          channels,
          buffer_size,
          sample_rate: @sample_rate,
          log: log
        )
      end

      # Closes the output stream and raises an error if ffmpeg returned an
      # error.
      def close
        super.tap { |result|
          # (an unknown status: the process starter died while ffmpeg ran)
          next if result.nil? || result.success? || result.unknown?
          raise "Writing to #{@filename} failed: #{failure(result)}"
        }
      ensure
        @log&.delete
      end

      # Ends an output that got no audio without making its file, or touching
      # one that is there: ffmpeg opens it only at the first samples, or, with
      # #close, at the end of its input (which left an unreadable file).
      def discard
        @child&.kill(:KILL)
        close
      rescue RuntimeError
        nil # (the kill)
      end

      # Writes +data+ (see IOOutput#write).  If ffmpeg has quit, raises an
      # error with its reason, not only the broken pipe.
      def write(data)
        super
      rescue Errno::EPIPE
        close
        raise
      end

      # Tell other classes that this output can accept writes of any size, not
      # just the specified buffer size.
      def strict_buffer_size?
        # TODO: return true for file formats with fixed-sized frames like MP3
        # or video files?
        false
      end
      alias strict_buffer_size strict_buffer_size?

      private

      # Used by the constructor to create metadata-related command-line
      # arguments to ffmpeg.
      def make_metadata(h)
        raise 'Metadata must be a Hash' unless h.is_a?(Hash)
        raise 'Metadata keys must not contain equals signs' if h.keys.any? { |k| k.to_s.include?('=') }
        raise 'Metadata keys must not be blank' if h.keys.any? { |k| k.to_s.strip.empty? }

        h.flat_map { |k, v|
          ['-metadata', "#{k.to_s.strip}=#{v.to_s}"]
        }
      end
    end
  end
end
