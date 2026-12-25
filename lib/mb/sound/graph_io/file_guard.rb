module MB
  module Sound
    module GraphIO
      # A file name from a graph document that breaks the file rules (an
      # absolute path, a `..` escape, a file outside the document's
      # directory, or a document without a directory).  The loader adds the
      # line.
      class FileError < LoadError; end

      # Keeps graph documents' file reads inside the document's directory,
      # whichever library method a file name reaches.
      #
      # The loader marks every String it makes from document text with the
      # document's Context (GraphIO::FileGuard.register; an instance
      # variable set before the string is frozen, which copies keep; a
      # WeakMap loses it: it holds its values weakly too, so a context
      # was collected once its loader was gone).  The library's lowest
      # file readers (Wavetable.from_file, FFMPEGInput (file_input,
      # MB::Sound.read), and MIDI::MIDIFile) pass their file names through .resolve, which
      # leaves names from anywhere else alone and turns a document's names
      # into paths inside its directory, or raises FileError.  So
      # `Wavetable['/etc/passwd']`, `440.hz.wavetable('../x.flac')`,
      # `phase_table`, `waveshape`, KeyMap zones, `Notes.new('x.mid')`, and
      # any later method that reads a file named by a document follow the
      # same rule as file_input and midi_file, including reads that happen
      # after the load.
      module FileGuard
        # Where a document's file names point: its directory (nil for text
        # loaded without base_dir:) and a label for messages; +tables+ holds
        # the Wavetables the document read (see WavetableFile).
        Context = Struct.new(:base_dir, :label, :assets, :tables) do
          # The Wavetable this document read from the file at absolute
          # +path+ with +options+, read once (while the file stays the same):
          # a synth's voice block naming a table file runs once per lane,
          # and each read spawned ffprobe and ffmpeg and rebuilt the levels
          # (test-speed-3: 58 reads in one bundles spec example).  Tables
          # are values (their levels frozen), so lanes share one.
          def table(path, options)
            st = File.stat(path)
            key = [path, st.mtime.to_r, st.size, options].freeze
            cache = (self.tables ||= {})
            cache[key] ||= yield
          rescue SystemCallError
            yield
          end
        end

        class << self
          # Marks +string+ (not frozen yet) as text of a document read in
          # +context+, and freezes it.  Returns the string.
          def register(string, context)
            string.instance_variable_set(:@graph_io_file_context, context)
            string.freeze
          end

          # True if +string+ came from a document.
          def document_string?(string)
            string.is_a?(String) && string.instance_variable_defined?(:@graph_io_file_context)
          end

          # +path+ unchanged unless it is a String from a document; then the
          # absolute path of the file inside the document's directory, after
          # checking the rules (see FileError).  +what+ names the reader for
          # messages.
          def resolve(path, what = 'reading a file')
            return path unless document_string?(path)

            check(path, path.instance_variable_get(:@graph_io_file_context), what)
          end

          # Checks +name+ (a file name from a document read in +ctx+) and
          # returns its absolute path.
          def check(name, ctx, what)
            unless ctx.base_dir
              raise FileError.new("#{what} (#{name.inspect}): only documents loaded from a file (or with base_dir:) may read files")
            end
            if name.start_with?('/', '~') || name.split(%r{[/\\]}).include?('..') || name.match?(/\A[a-zA-Z]:/) || name.include?("\0") || name.empty?
              raise FileError.new("#{what} (#{name.inspect}): files must be named relative to the document, inside its directory")
            end

            full = File.join(ctx.base_dir, name)
            if File.exist?(full)
              # Symbolic links may not lead outside the document's directory
              base = File.realpath(ctx.base_dir)
              real = File.realpath(full)
              unless real.start_with?(base.delete_suffix(File::SEPARATOR) + File::SEPARATOR) # (a base_dir of / holds everything)
                raise FileError.new("#{what} (#{name.inspect}): the file is a link to outside the document's directory")
              end
              ctx.assets&.verify(name, real)
            end
            full
          end
        end

        class << self
          # The file Sampler::SF2.open reads for +path+ (drum-gen-1): a path
          # as .resolve gives it, except that a bare name (no folder
          # separator; Sampler::FontPath.name?) that isn't a file there is
          # a font's name, found on the SoundFont search path
          # (Sampler::FontPath.find).  A document may so name an installed
          # font, never a path outside its directory or the search path.
          # Raises ArgumentError for a name no font has.
          def soundfont(path)
            s = path.to_s
            name = Sampler::FontPath.name?(s)
            if document_string?(path)
              ctx = path.instance_variable_get(:@graph_io_file_context)
              return check(s, ctx, 'reading a SoundFont') unless name
              full = ctx.base_dir && check(s, ctx, 'reading a SoundFont')
              return full if full && File.exist?(full)
            else
              return s if !name || File.exist?(s)
            end
            Sampler::FontPath.find(s) || raise(ArgumentError, Sampler::FontPath.missing(s))
          end

          # +path+ (a metadata sidecar, Meta::Formats.read_sidecar) if it
          # may be read: a plain file, not a link, at most
          # Meta::Formats::MAX_TEXT bytes.  nil when there is none; raises
          # ArgumentError for one that breaks a rule.  (Sidecars sit beside
          # a file the reader already checked, so they stay in its
          # directory unless they are links.)
          def sidecar(path)
            return nil unless File.exist?(path) || File.symlink?(path)
            raise ArgumentError, 'a link (sidecars are read only as plain files)' if File.symlink?(path)
            raise ArgumentError, 'not a plain file' unless File.file?(path)
            size = File.size(path)
            raise ArgumentError, "#{size} bytes, over the limit of #{MB::Sound::Meta::Formats::MAX_TEXT}" if size > MB::Sound::Meta::Formats::MAX_TEXT
            path
          end
        end

        # Wavetable.from_file
        module WavetableFile
          def from_file(path, **kwargs)
            resolved = FileGuard.resolve(path, 'Wavetable.from_file')
            read = -> {
              super(resolved, **kwargs).tap { |t|
                # Bundles copy the files of tables read with no options
                if kwargs.empty? && (resolved.is_a?(String) || resolved.is_a?(Pathname)) && !t.frozen?
                  t.instance_variable_set(:@graph_io_file, File.expand_path(resolved.to_s))
                end
              }
            }
            return read.call unless FileGuard.document_string?(path)

            path.instance_variable_get(:@graph_io_file_context).table(File.expand_path(resolved.to_s), kwargs.dup.freeze, &read)
          end
        end

        # FFMPEGInput (MB::Sound.file_input, MB::Sound.read)
        module SoundFile
          def initialize(filename, *args, **kwargs, &block)
            super(FileGuard.resolve(filename, 'reading a sound file'), *args, **kwargs, &block)
          end
        end

        # MIDI::MIDIFile.new (midi_file, Notes.new('x.mid'), MIDI streams)
        module MidiFile
          def initialize(filename, **kwargs)
            super(FileGuard.resolve(filename, 'reading a MIDI file'), **kwargs)
          end
        end

        # MIDI::EventLogSource.new (MIDI event logs, MIDI streams of .jsonl)
        module EventLogFile
          def initialize(path, **kwargs)
            super(FileGuard.resolve(path, 'reading a MIDI event log'), **kwargs)
          end
        end

        MB::Sound::MIDI::EventLogSource.prepend(EventLogFile)
        MB::Sound::Wavetable.singleton_class.prepend(WavetableFile)
        MB::Sound::FFMPEGInput.prepend(SoundFile)
        MB::Sound::MIDI::MIDIFile.prepend(MidiFile)
      end
    end
  end
end
