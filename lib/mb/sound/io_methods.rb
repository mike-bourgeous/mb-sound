require 'logger'

module MB
  module Sound
    # IO-related methods to include in the sound command-line interface.
    #
    # See the modules MB::Sound extends itself with to find all command-line
    # interface methods.
    module IOMethods
      # Reads an entire sound file into an array of Numo::NArrays, one per
      # channel.  Resamples to 48kHz unless a different +:sample_rate+ is
      # specified.  Pass nil for +:sample_rate+ to disable resampling.
      #
      # If +:metadata_out+ is an unfrozen Hash, then metadata from the file
      # will be written into the Hash.
      #
      # For sampling, `Sample['file']` reads a file as a Sample instead (it
      # plays with `play`, and `.reverse`, `.slices(16)`, and `.instrument`
      # make it play backward, cut it, or put it on a track's keys);
      # `Sample[channels]` makes one from what this returns.
      #
      # See MB::Sound::FFMPEGInput for more flexible sound input.
      def read(filename, max_frames: nil, sample_rate: 48000, metadata_out: nil, channels: nil)
        input = file_input(filename, resample: sample_rate, channels: channels)
        metadata_out.merge!(input.metadata) if metadata_out.is_a?(Hash)
        frames = max_frames || input.frames
        frames > 0 || max_frames ? input.read(frames) : IOMethods.read_unknown(input)
      ensure
        input&.close
      end

      # What an FFMPEGInput whose file doesn't say its length has (a FLAC whose
      # writer was stopped before it could: everything written until then).
      # Raises if that is nothing.
      def self.read_unknown(input)
        parts = []
        while !(data = input.read(input.sample_rate.to_i)).first.empty?
          parts << data
        end
        input.no_audio! if parts.empty?
        parts.transpose.map { |c| c[0].concatenate(*c.drop(1)) }
      end

      # Writes an Array of Numo::NArrays (one per channel) into the given
      # sound file, exactly as given (no master gain).  If the sound file
      # already exists and +:overwrite+ is false, an error will be raised.
      #
      # Anything else #play takes (see Playable.graph: graphs, bundles,
      # files, Samples, Clips, ...) is rendered sample by sample, also
      # without the master gain, for at most +:max_length+ seconds
      # (PlaybackMethods::MAX_RENDER_SECONDS by default, since oscillators
      # never end).  See also PlaybackMethods#render, which plays through
      # a Session (tempo, master effects and gain).
      #
      # The +:sample_rate+ defaults to 48kHz to match the default resampling of
      # #read, and the default sample rate of #input and #output.
      #
      # +:meta+ (a Meta::Value or Hash; +:meta_title+ the title when it
      # has none) is written in the file's own tags and as Ruby text
      # (Meta::Formats: a WAV's LIST INFO and `mbmt` chunk, other formats'
      # TITLE/COMMENT/ARTIST/COPYRIGHT and MB_SOUND_META); Sample.from_file
      # and Meta::Formats read it back.
      #
      # See MB::Sound::FFMPEGOutput for more flexible sound output.
      def write(filename, data, sample_rate: 48000, overwrite: false, max_length: nil, metadata: nil, meta: nil, meta_title: nil)
        meta = Meta::Value.of(meta)
        wav = %w[.wav .wave .rf64 .bwf].include?(File.extname(filename.to_s).downcase)
        unless meta.empty? && meta_title.nil?
          metadata = (metadata || {}).merge(Meta::Formats.ffmpeg_tags(meta, title: meta_title, what: File.basename(filename.to_s))) unless wav
        end
        written = false
        if Playable.audio_data?(data)
          data = Internal.any_sound_to_array(data)
          output = file_output(filename, sample_rate: sample_rate, channels: data.length, overwrite: overwrite, metadata: metadata)
          output.write(data)
        else
          nodes = Playable.nodes(data)
          max_length = max_length ? Length.seconds(max_length, sample_rate: sample_rate) : PlaybackMethods::MAX_RENDER_SECONDS
          buffer_size = nodes.map(&:graph_buffer_size).compact.min || 800

          output = file_output(
            filename,
            sample_rate: sample_rate,
            channels: nodes.length,
            overwrite: overwrite,
            buffer_size: buffer_size,
            metadata: metadata
          )

          input = nodes.as_input

          t = 0
          loop do
            buf = input.read(buffer_size)
            break if buf.nil? || buf.empty? || buf.any? { |d| d.nil? || d.empty? }

            output.write(buf)

            t += buffer_size.to_f / sample_rate
            break if max_length && t >= max_length
          end
        end
        written = true
      ensure
        output&.close
        Meta::Formats.append_wav(filename.to_s, meta, title: meta_title, what: File.basename(filename.to_s)) if written && wav && !(meta.empty? && meta_title.nil?)
      end

      # Lists all files under the given directory, or under a 'sounds' directory
      # if no path is given.
      def list(dir=nil)
        # TODO: use Pathname instead of relying on YARD's core extension to File
        path = dir || File.join(Dir.pwd, 'sounds')
        files = Dir[File.join(path, '**', '*.*')].map { |f|
          Pathname(f).relative_path_from(dir || Dir.pwd)
        }
        puts files
      end

      # Opens the given file as an input stream with a :read method.  Resamples
      # to 48k by default.  Other keyword arguments are passed to
      # MB::Sound::FFMPEGInput#initialize.
      #
      # See MB::Sound::FFMPEGInput.
      def file_input(filename, resample: 48000, **kwargs)
        MB::Sound::FFMPEGInput.new(filename, resample: resample, **kwargs)
      end

      # Raised for an output file that exists, unless overwrite: says to
      # replace it: says how (ux-fix-1 item 20: renders in a loop failed
      # with only "File x.flac already exists").  A FileExistsError.
      class FileExists < MB::Util::FileMethods::FileExistsError
        # +how+ says how to replace it.
        #
        # (fixes-21: -f is song_script's option; a plain song file renders
        # with overwrite: true)
        def initialize(filename, how: "overwrite: true replaces it (a song_script's -f)")
          super(filename)
          @filename = filename
          @how = how
        end

        def to_s = "#{@filename} exists; #{@how}"

        # Asks on the terminal whether to replace +filename+, if it exists
        # (MB::Util::FileMethods#prevent_overwrite).  Where nobody can answer
        # (a job, an agent: no terminal, the input at its end), raises saying
        # +how+.
        def self.ask(filename, how: 'add -f to replace it')
          MB::U.prevent_overwrite(filename, prompt: true)
        rescue EOFError
          $stdout.puts # (after the question)
          raise new(filename, how: how)
        end
      end

      # Opens the given file as an output stream with a :write method.  The
      # number of +:channels+ must be provided.  Sample rate defaults to 48k.
      # Existing files will not be overwritten, and an error will be raised,
      # unless +:overwrite+ is true or :prompt.  Other keyword arguments are
      # passed to MB::Sound::FFMPEGOutput#initialize.
      #
      # See MB::Sound::FFMPEGOutput.
      # See MB::Util::FileMethods#prevent_overwrite.
      def file_output(filename, sample_rate: 48000, channels:, overwrite: false, **kwargs)
        if overwrite == false && File.exist?(filename)
          raise FileExists.new(filename)
        end
        FileExists.ask(filename) unless overwrite == true

        MB::Sound::FFMPEGOutput.new(filename, channels: channels, sample_rate: sample_rate, **kwargs)
      end

      # Opens sound input for recording (cached and reused for the same
      # options).  Returns a sound input stream with a :read method for
      # reading all channels, and :split and :sample methods for use with node
      # graphs (see GraphNode and GraphNode::IOSampleMixin).
      #
      # The INPUT_DEVICE environment variable, the DEVICE environment
      # variable, or the +:device+ parameter (a device index or part of its
      # name) chooses the sound card; environment variables take precedence.
      #
      # The input type may be changed using the INPUT_TYPE environment
      # variable: :device (the default; sound cards through miniaudio, see
      # DeviceInput for its environment variables) or :null.
      #
      # See FFMPEGInput for recording through ffmpeg.
      def input(sample_rate: 48000, channels: 2, device: nil, buffer_size: nil)
        @inputs ||= {}

        input_type = Internal.detect_input(device)
        info = {input_type: input_type, sample_rate: sample_rate, channels: channels, device: device, buffer_size: buffer_size}

        inp = @inputs[info]
        return inp if inp && !(inp.respond_to?(:closed?) && inp.closed?)

        case input_type
        when :device
          inp = MB::Sound::DeviceInput.new(channels: channels, sample_rate: sample_rate, device: device, buffer_size: buffer_size)

        when :null
          # TODO: Allow changing the duration of the null input using environment variables
          inp = MB::Sound::NullInput.new(sample_rate: sample_rate, channels: channels)

        else
          raise ArgumentError, "Unsupported input type: #{input_type.inspect} (use device or null)"
        end

        inp = MB::Sound::InputBufferWrapper.new(inp)
        @inputs[info] = inp

        inp
      end


      # Opens sound output for playing sound.  Returns a sound output stream
      # with a :write method.
      #
      # The OUTPUT_DEVICE environment variable, the DEVICE environment
      # variable, or the +:device+ parameter chooses the device; environment
      # variables take precedence.  For :device outputs it's a device index
      # or part of its name; for :ffmpeg, the ffmpeg output name (an
      # audiotoolbox device index on macOS, or e.g. a URL when OUTPUT_FORMAT
      # is a streaming format).
      #
      # The output type may be changed using the OUTPUT_TYPE environment
      # variable: :device (the default; sound cards through miniaudio, see
      # DeviceOutput for its own environment variables), :ffmpeg (any live
      # ffmpeg output: OUTPUT_FORMAT sets ffmpeg's -f, default audiotoolbox on
      # macOS and pulse elsewhere, and OUTPUT_CODEC the codec, default
      # pcm_f32le), or :null.  The +:output_type+ parameter overrides both.
      #
      # See FFMPEGOutput for writing files.
      #
      # +:profile+ is a latency profile for :device outputs (see
      # DeviceOutput::PROFILES); other output types ignore it.
      #
      # Pass either true or a Hash of options for MB::Sound::PlotOutput in
      # +:plot+ to show what's written (a band of meters and a scope on a
      # terminal; +graphical: true+ for inline-image plots).
      #
      # Outputs are cached and reused by later calls with the same parameters,
      # unless +:shared+ is false.  An unshared output is always new and is
      # never returned to other callers, so the caller should close it (e.g.
      # for playing several sounds at once; see PlaybackMethods#bg).
      #
      # +:cue+ is how many of the +:channels+ are CUE (headphones) channels,
      # the last ones (see Session::Cue): `output(channels: 4, cue: 2)` is
      # MAIN 1-2 and CUE 3-4, JACK ports out_1, out_2, cue_1, cue_2.
      def output(sample_rate: 48000, channels: 2, device: nil, buffer_size: nil, plot: nil, output_type: nil, shared: true, profile: nil, cue: 0)
        info = {sample_rate: sample_rate, channels: channels, device: device, buffer_size: buffer_size, plot: plot, output_type: output_type, profile: profile}
        info[:cue] = cue if cue != 0

        if plot
          graphical = plot.is_a?(Hash) && plot[:graphical] || false
          p = graphical ? { plot: plotter(graphical: true) } : {} # (else a band of the terminal UI; see PlotOutput)
          p.merge!(plot) if plot.is_a?(Hash)

          return MB::Sound::PlotOutput.new(output(**info.merge(plot: nil), shared: false), **p) unless shared

          @plot_outputs ||= {}
          o = @plot_outputs[[plot, info]]
          o = nil if o&.closed?
          o ||= MB::Sound::PlotOutput.new(output(**info.merge(plot: nil)), **p)
          @plot_outputs[[plot, info]] ||= o

          return o
        end

        @outputs ||= {}
        if shared
          o = @outputs[info]
          return o if o && !(o.respond_to?(:closed?) && o.closed?)
        end

        o = nil
        output_type ||= Internal.detect_output
        case output_type
        when :ffmpeg
          # Any live ffmpeg output: OUTPUT_FORMAT is ffmpeg's -f (default
          # audiotoolbox on macOS, pulse elsewhere), OUTPUT_DEVICE/DEVICE the
          # output name (a device, or e.g. a URL for streaming formats), and
          # OUTPUT_CODEC the codec (default 32-bit float PCM).
          #
          # ffmpeg's audiotoolbox device parses the output name as a device
          # index (list them with `ffmpeg -f lavfi -i sine=d=0.5 -f audiotoolbox
          # -list_devices true -`); a non-numeric name selects the system
          # default output.  The codec keeps samples as float instead of
          # ffmpeg's default of 16-bit integer.
          #
          # realtime: true keeps ffmpeg from buffering seconds of audio ahead
          # of the sound card, and BackgroundOutput keeps the output fed with
          # silence between sounds so it never runs dry.
          format = ENV['OUTPUT_FORMAT'] || (RUBY_PLATFORM =~ /darwin/ ? 'audiotoolbox' : 'pulse')
          codec = ENV['OUTPUT_CODEC'] || 'pcm_f32le'
          at_device = ENV['OUTPUT_DEVICE'] || ENV['DEVICE'] || device || 'default'
          o = MB::Sound::BackgroundOutput.new(
            MB::Sound::FFMPEGOutput.new(at_device.to_s, sample_rate: sample_rate, channels: channels, buffer_size: buffer_size, format: format, codec: codec, realtime: true)
          )

        when :device
          o = MB::Sound::DeviceOutput.new(channels: channels, sample_rate: sample_rate, buffer_size: buffer_size, device: device, profile: profile, cue: cue)

        when :null
          o = MB::Sound::NullOutput.new(channels: channels, sample_rate: sample_rate, buffer_size: buffer_size)

        else
          raise ArgumentError, "Unsupported output type: #{output_type.inspect} (use device, ffmpeg, or null)"
        end

        @outputs[info] = o if shared

        o
      end

      # Closes and forgets the outputs cached by #output (including plot
      # outputs), so later calls create new ones (e.g. after changing
      # OUTPUT_TYPE or devices).  The specs call this before each example so
      # one example's output state (like NullOutput's pacing) can't slow down
      # or change another.
      def close_outputs
        [*@plot_outputs&.values, *@outputs&.values].each do |o|
          o.close if o.respond_to?(:close) && !(o.respond_to?(:closed?) && o.closed?)
        end
        @plot_outputs = {}
        @outputs = {}
        nil
      end

      # Endlessly streams audio in non-overlapping +:block_size+ chunks from
      # MB::Sound.input to MB::Sound.output.
      #
      # If a block is given, the audio read will be yielded to the block as an
      # Array of Numo::NArrays.
      #
      # Press Ctrl-C to interrupt, or call break in the block.
      def loopback(sample_rate: 48000, channels: 2, block_size: nil, plot: true)
        puts "\e[H\e[J"

        inp = input(sample_rate: sample_rate, channels: channels, buffer_size: block_size)
        inp.read(1)
        outp = output(sample_rate: sample_rate, channels: channels, buffer_size: block_size, plot: plot)
        block_size = outp.buffer_size if outp.respond_to?(:buffer_size)

        loop do
          data = inp.read(block_size)
          data = yield data if block_given?
          outp.write(data)
        end
      ensure
        inp&.close
        outp&.close
      end
    end
  end
end
