require 'numo/pocketfft'

module MB
  module Sound
    # A wavetable: single-cycle waveforms (frames) to morph between, or a
    # sampled sound with a root note, stored as band-limited levels
    # (mipmaps) so it plays without aliasing at any pitch.  Play one with a
    # Tone (`440.hz.wavetable(table, scan: node)`, see Tone#wavetable), or
    # look one up with any phase signal (`phase.wavetable(table)`, see
    # GraphNode::Wavetable).
    #
    # == Making tables
    #
    #     Wavetable.from_harmonics([1, 0.5, 0.25])       # sine harmonics
    #     Wavetable.from_harmonics([[1], [1, 0.5, 0.33]]) # two frames
    #     Wavetable.from_samples(frames)                  # 2D NArray, a cycle per row
    #     Wavetable.from_function(frames: 8) { |phase, scan| ... }
    #     Wavetable.from_file('sounds/synth0.flac')       # sliced into cycles
    #     Wavetable.from_file('sounds/piano_120hz_b2.flac', mode: :sample, root: B2)
    #     Wavetable[:saw]                                 # the named library
    #     Wavetable['sounds/drums_wavetable.flac']        # a file
    #     Wavetable[array]                                # samples
    #
    # == Modes
    #
    # - :cycle (default): each frame is one period; the tone's phase reads
    #   it, and +scan+ (0..1) morphs linearly across the frames (frame
    #   phases are aligned at build time, so morphs don't comb-filter).
    #   Frame k of N sits at k / (N - 1).  Scans outside 0..1 clamp, or
    #   with +scan_wrap: true+ (Tone#wavetable, GraphNode::Wavetable) wrap
    #   around every N / (N - 1): from 1 to 1 + 1 / (N - 1) the last frame
    #   morphs into the first, at the same rate per unit of scan as every
    #   other frame step, so a steady ramp of scan morphs through all
    #   frames in a loop with no seam and no duplicated frame.
    # - :sample: one sound of any length played at the tone's pitch relative
    #   to its +root+ (Hz, a Pitch, or a Note), with +loop:+ (a Range of
    #   source samples, or of Lengths such as `0.5.seconds`) or as a one-shot
    #   that ends (unless the tone has a reset input, which restarts it).
    #   Several samples across the keyboard: see KeyMap.
    #
    # == Levels (mipmaps)
    #
    # Each level keeps fewer harmonics (cycle mode) or a lower band (sample
    # mode), +mips:+ apart: :default (DEFAULT_MIPS, :half_octave; a ratio
    # of the square root of 2), :half_octave, :octave, :third_octave, any ratio above 1, an Array of harmonic counts (cycle
    # mode), or false for one level from the samples as given (the classic
    # aliasing sound, read with :cubic by default).  Levels are stored
    # OVERSAMPLE (4) times above their highest harmonic, so the
    # default :optimal interpolator (below) is accurate.
    #
    # A tone picks levels by its phase increment per sample (including
    # phase modulation and the fastest part of a phase warp): the brightest
    # level whose highest harmonic stays below #ceiling (the highest
    # frequency that can't alias into the audible band: harmonics above
    # Nyquist fold back above AUDIBLE_LIMIT, 20 kHz), crossfaded linearly
    # (by increment) into the next level over the last LEVEL_FADE octave
    # (a fifth of an octave) before that limit, so brightness doesn't step
    # between levels.  At 48 kHz with half-octave levels, every harmonic
    # below about 19.8 kHz plays at full level at any pitch, and the top
    # harmonic sits between 19.8 and 28 kHz (above 24 kHz only folding
    # back above 20 kHz); with octave levels the band dips to 14 kHz, an
    # audible brightness change as a sweep crosses levels.  A sample plays
    # its own level, unfiltered, up to its root pitch.
    #
    # Synced tones (Tone#sync) read separate sync levels (#sync_levels):
    # every harmonic count up to 8, then a quarter octave apart, with every
    # harmonic below 20 kHz (#sync_ceiling; sync spreads each harmonic's
    # spectrum, so none may fold back from above Nyquist), always
    # crossfading into the next level, so brightness follows the pitch
    # smoothly instead of stepping every octave.
    #
    # == Interpolation
    #
    # +interpolation:+ :none (drop-sample, lo-fi), :linear, :cubic
    # (Catmull-Rom), :optimal, or :sinc.  :optimal (the default for
    # band-limited levels) is Olli Niemitalo's 4-point, 4th-order optimal
    # interpolator for 4x oversampled data ("Polynomial Interpolators for
    # High-Quality Resampling of Oversampled Audio", 2001): 101 dB modified
    # SNR at 4x, against 89 dB for the 4-point 3rd-order design, 66-70 dB
    # for the 2x designs, and 44 dB for cubic Hermite at 4x; 4x
    # oversampling doubles the table memory of 2x but puts interpolation
    # errors below the PolyBLEP oscillators' aliasing.  Its passband
    # droop (11% at the top of a level's band) is undone by storing
    # emphasized levels for it (see Emphasis), which leaves errors about
    # 100 dB down.  :sinc is a 24-tap Kaiser-windowed sinc (see
    # SINC_KERNEL), about 112 dB down, for sample mode at the highest
    # quality (about 6 times the cost of :optimal).
    #
    # == Complex tables
    #
    # With +complex: true+ the levels are analytic (no negative
    # frequencies; the imaginary part is the Hilbert transform of the real
    # part) and tones output SComplex samples.
    #
    # Lookups run in C (MB::Sound::FastWavetable) with exact Ruby mirrors
    # (#oscillate_ruby, #lookup_ruby, #play_ruby).
    class Wavetable
      # Levels are stored this many times above their highest harmonic.
      OVERSAMPLE = 4

      # Sample-mode levels read by these interpolators are stored this many
      # times above their band instead of OVERSAMPLE (see
      # .level_oversample): :optimal6, Niemitalo's 6-point, 5th-order
      # design for 2x data, reads 2x levels as accurately as :optimal reads
      # 4x ones (sampler-reader-1).  Cycle-mode levels stay at OVERSAMPLE.
      SAMPLE_OVERSAMPLE = { optimal6: 2 }.freeze

      # Extra samples stored before and after each level row (wrapped
      # around in cycle mode), so interpolators read without wrapping.
      GUARD = 16

      # The shortest cycle-mode level, in samples.
      MIN_LENGTH = 32

      # Harmonics may pass Nyquist as long as they fold back above this
      # frequency (Hz); see #ceiling.
      AUDIBLE_LIMIT = 20000.0

      # Levels crossfade into the next over this many octaves of pitch
      # below the #ceiling (where their highest harmonic would alias into
      # the audible band).
      LEVEL_FADE = 0.2

      # Sample-mode levels roll off over this fraction of their band (a
      # raised cosine), so filtering doesn't ring for long.
      SAMPLE_TRANSITION = 0.25

      # Sample mode stops adding levels below this band (Hz).
      MIN_SAMPLE_BAND = 40.0

      # Named level spacings (ratios of bandwidth between levels).
      SPACINGS = {
        octave: 2.0,
        half_octave: Math.sqrt(2.0),
        third_octave: 2.0**(1.0 / 3.0),
      }.freeze

      # The default level spacing (+mips:+) in both modes: half an octave
      # (user's choice, 2026-10-07), so brightness barely changes as a
      # tone's pitch moves across levels.  In a slow saw sweep the 10-20 kHz
      # band dips at most 0.7 dB below the unfiltered saw (octave levels:
      # 2.8 dB) and the brightness (mean harmonic) at most 3.5% (11%); a
      # piano sample swept above its root dips 2.5 dB (5.6 dB).  Twice as
      # many pitches crossfade two levels (40% instead of 20%); the kernels
      # read two levels at every pitch anyway (the same cost for every
      # note), and levels take 1.5-1.9 times the memory.
      DEFAULT_MIPS = :half_octave

      # Interpolators (see the class description) and their kernel codes.
      INTERPOLATIONS = { none: 0, linear: 1, cubic: 2, optimal: 3, sinc: 4, optimal6: 5 }.freeze

      # The kernel code of the stretched sinc read (StretchedSinc,
      # #sinc_spec): not an interpolation name, since its kernel comes with
      # each table (the sampler's `mips: :raw`).
      STRETCHED_SINC = 6

      # Wrapping modes for phases outside 0...1 in GraphNode::Wavetable.
      WRAP_MODES = [:wrap, :bounce, :clamp, :zero, :shape].freeze

      MODES = [:cycle, :sample].freeze

      # The kernel of the :sinc interpolator: [table, half width, table
      # entries per sample, max rate] as for DelayLine::SINC_KERNEL, from
      # the same builder, but with a Kaiser beta of 12 instead of 6: levels
      # are 4x oversampled, so they need a deep stopband (images 112 dB
      # down) rather than a passband flat to Nyquist (the delay line's
      # kernel leaves images about 65 dB down).
      SINC_KERNEL = [DelayLine.sinc_table(beta: 12).freeze, DelayLine::SINC_HALF, DelayLine::SINC_RESOLUTION, 1.0].freeze

      # The registry of named tables (see .register).
      @registry = {}

      # Tables made by .of, kept to copy (see .of and OF_KEPT).
      @of_made = {}
      @curve_parts = {} # (see .curve_parts)
      @of_lock = Mutex.new

      class << self
        # How many times above their band the sample-mode levels with
        # +emphasis+ (an interpolator's name, or nil for unemphasized levels)
        # are stored (see SAMPLE_OVERSAMPLE).
        def level_oversample(emphasis)
          SAMPLE_OVERSAMPLE.fetch(emphasis, OVERSAMPLE)
        end

        # A table of sine harmonics: +amplitudes+ (first for harmonic 1) with
        # +phases+ (cycles or Phases, e.g. 0.25 for a cosine; nil for all 0,
        # every harmonic a sine starting at 0), each an Array or 1D NArray,
        # or an Array of them for several frames (scanned in order).  Amplitudes are kept exactly (no
        # normalizing), so e.g. the Fourier series of a ramp plays at the
        # same level as Tone#ramp, Gibbs overshoot included.  +size+ is the
        # length of #frames (and caps the harmonics at size / 2 - 1).  See
        # the class description for +complex+, +mips+, +interpolation+;
        # +align+ lines up frames in time (off by default, since the phases
        # are given).  +normalize: :loudness+ scales each frame to the same
        # perceived loudness as the library saw (see Loudness).
        def from_harmonics(amplitudes, phases = nil, size: 2048, complex: false, mips: :default, interpolation: nil, align: false, normalize: nil, name: nil)
          spectra = Builder.spectra_from_harmonics(amplitudes, Builder.phases_to_radians(phases))
          max = (size - 1) / 2
          spectra = spectra[true, 0..max] if spectra.shape[1] - 1 > max
          spectra = Builder.align(spectra) if align && spectra.shape[0] > 1

          new(spectra: spectra, size: size, complex: complex, mips: mips, interpolation: interpolation, normalize: normalize, name: name)
        end

        # A table from samples.  In cycle mode (default), +data+ is one
        # cycle per row (a 2D NArray, an Array of rows, or one 1D cycle);
        # +align+ lines frames up in time (see the class description) and
        # +normalize+ removes DC and scales each frame to a peak of 1 (true or
        # :peak), or scales each frame to the library saw's perceived
        # loudness (:loudness; see Loudness).  In
        # sample mode, +data+ is the sound (1D; +root+, +loop+, and
        # +sample_rate+ apply).  +harmonics+ limits a cycle table's
        # harmonics (default: all that fit the frame size).
        def from_samples(data, mode: :cycle, complex: false, mips: :default, interpolation: nil, align: true, aligned: false, normalize: false, harmonics: nil, root: nil, loop: nil, sample_rate: 48000, name: nil, source_info: nil)
          data = to_narray(data)

          case mode
          when :cycle
            data = data.reshape(1, data.length) if data.ndim == 1
            raise ArgumentError, 'Cycle frames must be a 1D or 2D NArray' unless data.ndim == 2

            data = data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex) ? Numo::SComplex.cast(data) : Numo::SFloat.cast(data)
            data = Wavetable.normalize(data.dup) if normalize == true || normalize == :peak
            new(
              frames: data, complex: complex, mips: mips, interpolation: interpolation, align: align, aligned: aligned, harmonics: harmonics,
              normalize: normalize == :loudness ? :loudness : nil, name: name, source_info: source_info
            )

          when :sample
            raise ArgumentError, 'A sample must be a 1D NArray' unless data.ndim == 1
            raise ArgumentError, 'A sample needs a root: (Hz, a Pitch, or a Note)' if root.nil?

            new(mode: :sample, data: data, complex: complex, mips: mips, interpolation: interpolation,
              root: root, loop: loop, sample_rate: sample_rate, name: name, source_info: source_info)

          else
            raise ArgumentError, "Unknown wavetable mode #{mode.inspect} (#{MODES.join(', ')})"
          end
        end

        # A cycle-mode table from a block called for each of +frames+ frames
        # with the phase of each sample in cycles (a DFloat of +size+ values
        # from 0 to just under 1) and the frame's scan position (0..1),
        # returning +size+ samples (an NArray or Array).  Other options as
        # for .from_samples.
        #
        #     Wavetable.from_function(frames: 8) { |ph, s| Numo::NMath.sin(ph * 2 * Math::PI) ** (1 + 8 * s) }
        def from_function(frames: 1, size: 2048, **options)
          phase = Numo::DFloat.new(size).seq / size
          rows = Array.new(frames) { |f|
            row = yield phase, frames > 1 ? f.to_f / (frames - 1) : 0.0
            row = to_narray(row)
            raise ArgumentError, "Frame #{f} has #{row.length} samples instead of #{size}" unless row.length == size
            row
          }

          from_samples(Numo::NArray.concatenate(rows.map { |r| Numo::DFloat.cast(r).reshape(1, size) }), **options)
        end

        # A table from a sound file.  In cycle mode, a file saved by #save,
        # .save_frames, or bin/make_wavetable.rb loads its frames, and any
        # other sound is sliced into +slices+ cycles (see .load_frames).  In
        # sample mode, the sound (mixed to mono) with +root+ (estimated
        # from the sound if nil) and +loop+.  Other options as for
        # .from_samples.
        #
        # Settings saved by #save (see #metadata) are the defaults: the mode,
        # level spacing, interpolation, name, root, and loop; frames
        # saved aligned aren't aligned again.  Files hold the frames (or the
        # sound), not the levels: levels are always rebuilt on load.  A
        # spacing chosen explicitly when the table was made (+mips:+ other
        # than :default) is kept; a table made with the default spacing gets
        # today's DEFAULT_MIPS, as do files without a spacing tag; +mips:+
        # given here always wins (e.g. to re-mipmap a saved table).  Files
        # saved before the spacing_explicit tag existed keep only 'none' and
        # harmonic-count lists (never defaults); their ratios get the default.
        # Files saved with a taper tag (the Lanczos sigma taper, removed
        # 2026-10-08; such files hold the exact series) load untapered, with
        # a warning.
        def from_file(path, mode: nil, slices: 10, ratio: 1.0, root: nil, loop: nil, **options)
          path = path.path if path.respond_to?(:path)

          tags = {}
          channels = MB::Sound.read(path.to_s, metadata_out: tags)
          info = table_metadata(tags)
          mode ||= info[:mode]&.to_sym || :cycle
          options[:name] ||= info[:name] || File.basename(path.to_s)
          if !options.include?(:mips) && saved_spacing_explicit?(info)
            options[:mips] = parse_saved_spacing(info[:spacing])
          end
          if info[:taper] && info[:taper] != ''
            warn "Wavetable #{options[:name]}: ignoring the saved #{info[:taper]} taper (removed); playing the exact series"
          end
          options[:interpolation] ||= info[:interpolation]&.to_sym
          options[:harmonics] ||= info[:harmonics].to_i if mode == :cycle && info[:harmonics]
          options.delete(:interpolation) if options[:interpolation].nil?

          case mode
          when :cycle
            source = {}
            frames = frames_from_channels(channels, tags, slices: slices, ratio: ratio, metadata_out: source)
            if source[:aligned].to_s == 'true' && !options.include?(:align)
              options[:align] = false
              options[:aligned] = true
            end
            from_samples(frames, source_info: source, **options)

          when :sample
            data = channels.sum / channels.length
            data = data * info[:scale].to_f if info[:scale]
            root ||= info[:root]&.to_f || MB::Sound.freq_estimate(data, sample_rate: 48000)
            loop ||= parse_saved_loop(info[:loop])
            from_samples(data, mode: :sample, root: root, loop: loop, sample_rate: 48000, source_info: info, **options)

          else
            raise ArgumentError, "Unknown wavetable mode #{mode.inspect} (#{MODES.join(', ')})"
          end
        end

        # A table from +source+: a Wavetable (itself), a Symbol (a named
        # table; see .register and .names), a String, Pathname, or File (a
        # sound file; see .from_file), an Array or NArray (samples; see
        # .from_samples), or a Curve (one cycle; see .from_curve).
        def [](source)
          case source
          when Wavetable
            source
          when Symbol
            named(source)
          when String, File
            from_file(source)
          when Numo::NArray, Array
            from_samples(source)
          when Curve
            from_curve(source)
          else
            return from_file(source.to_s) if defined?(Pathname) && source.is_a?(Pathname)

            raise ArgumentError, "Can't make a wavetable from #{source.inspect}"
          end
        end

        # True if saved table metadata +info+ (see #metadata) holds a level
        # spacing that was chosen explicitly (see .from_file).
        def saved_spacing_explicit?(info)
          return false unless info.include?(:spacing)

          case info[:spacing_explicit].to_s
          when 'true' then true
          when 'false' then false
          else
            # Older files: only 'none' and harmonic counts were surely chosen
            v = info[:spacing].to_s
            v == 'none' || v.include?(',')
          end
        end

        # Level spacing from a saved tag (see #metadata).
        def parse_saved_spacing(v)
          case v
          when nil, '', 'none' then false
          when Numeric then v.to_f
          when /\A[\d.]+\z/ then v.to_f
          else v.to_s.split(',').map(&:to_i)
          end
        end

        # A loop Range from a saved "begin...end" tag.
        def parse_saved_loop(v)
          return nil if v.nil? || v == ''

          a, b = v.to_s.split('...').map(&:to_i)
          a...b
        end

        # Like .[], but passing a KeyMap through (for Tone#wavetable).
        def for(source)
          source.is_a?(KeyMap) ? source : self[source]
        end

        # Adds a named table to the library (see .[]): +table+ (anything
        # .[] accepts), or a block that builds it when first used.
        def register(name, table = nil, &block)
          raise ArgumentError, 'Give a table or a block, not both' if table && block
          raise ArgumentError, 'Give a table or a block' unless table || block

          @registry[name.to_sym] = block || table
          @cache&.delete(name.to_sym)
          name.to_sym
        end

        # The names of the library's tables.
        def names
          @registry.keys.sort
        end

        # The named table +name+ (built and cached on first use).
        def named(name)
          entry = @registry.fetch(name.to_sym) {
            raise ArgumentError, "No wavetable named #{name.inspect} (try #{names.map(&:inspect).join(', ')})"
          }

          @cache ||= {}
          @cache[name.to_sym] ||= begin
            t = entry.respond_to?(:call) ? entry.call : self[entry]
            t.name ||= name.to_s
            t
          end
        end

        private

        def to_narray(data)
          return data if data.is_a?(Numo::NArray)

          if data.is_a?(Array) && data.any? { |r| r.is_a?(Array) || r.is_a?(Numo::NArray) }
            rows = data.map { |r| r.is_a?(Numo::NArray) ? r.to_a : r }
            return (rows.flatten.any?(Complex) ? Numo::DComplex : Numo::DFloat).cast(rows)
          end

          (data.any?(Complex) ? Numo::DComplex : Numo::DFloat).cast(data)
        end
      end

      # One band-limited level: +data+ (a 2D SFloat or SComplex, [frames,
      # count + 2 * GUARD]), +count+ samples (cycle mode: per cycle),
      # +rate+ (stored samples per cycle or per source sample), and the
      # highest +bandwidth+ (harmonics, or cycles per source sample).
      Level = Struct.new(:data, :count, :rate, :bandwidth)

      # :cycle or :sample.
      attr_reader :mode

      # The number of frames (scan positions) in cycle mode; 1 in sample
      # mode.
      attr_reader :frame_count

      # Cycle mode: samples per frame in #frames.  Sample mode: the sound's
      # length in samples.
      attr_reader :size

      # The level spacing (a ratio), an Array of harmonic counts, or nil
      # without levels (see #mipped?).
      attr_reader :spacing

      # True if the level spacing was chosen with +mips:+ (anything but
      # :default), so #save records it for .from_file to keep.
      def spacing_explicit?
        @spacing_explicit
      end

      # The default interpolation (see INTERPOLATIONS).
      attr_reader :interpolation


      # Sample mode: the root frequency in Hz, the loop as a Range of source
      # samples (begin...end; nil for a one-shot), and the sound's sample
      # rate.
      attr_reader :root, :loop, :sample_rate

      # Cycle mode: the harmonic spectra (DComplex [frames, harmonics + 1];
      # see Builder.spectra_from_frames), or nil for unmipped tables.
      attr_reader :spectra

      # True if the frames were aligned in time (see .from_samples).
      def aligned?
        @aligned
      end

      # What the table was made from, as saved by #save and loaded by
      # .from_file (e.g. the detected frequency and note of a sliced sound;
      # see .slice_frames).
      attr_reader :source_info

      # A name for displays (the library name or file name), or nil.
      attr_accessor :name

      # :loudness if the frames were scaled to a matching perceived loudness
      # (see .from_harmonics), else nil.
      attr_reader :normalize

      # Cycle mode: the perceived loudness of each frame in dB (an Array),
      # averaged over +pitches+ (Hz; default C2-C6), see Loudness.  Sample
      # mode: the loudness of the sound with its root at the first of
      # +pitches+ (default the root).
      def loudness(pitches = nil)
        if @mode == :cycle
          Loudness.spectra_db(derivative_spectra, pitches || Loudness::PITCHES)
        else
          [Loudness.sample_db(@data, @sample_rate, @root, (pitches || [@root])[0])]
        end
      end

      # A copy of this table scaled by +gain+ (every setting kept; KeyMap
      # uses it to match zones' loudness).
      def scaled(gain)
        return self if gain == 1

        mips = @spacing_explicit ? (@spacing.nil? ? false : @spacing) : :default
        common = { complex: @complex, mips: mips, interpolation: @interpolation, name: @name, source_info: @source_info }
        if @mode == :sample
          Wavetable.new(mode: :sample, data: @data * gain, root: @root, loop: @loop, sample_rate: @sample_rate, **common)
        elsif @spectra
          Wavetable.new(spectra: @spectra * gain, size: @size, aligned: @aligned, **common)
        else
          Wavetable.new(frames: @frames * gain, aligned: @aligned, **common)
        end
      end

      # Use the class methods (.from_harmonics, .from_samples, ...).
      #
      # +build_levels+ false (Sample::Audio#table) leaves a sample table's
      # levels to its first #kernel_spec, which may build only the levels a
      # reach needs (see #kernel_spec's +reach+).
      # +levels+: a cycle table's levels, made already (Cycle).
      def initialize(mode: :cycle, spectra: nil, frames: nil, data: nil, size: nil, complex: false, mips: :default, interpolation: nil, align: false, aligned: false, harmonics: nil, normalize: nil, root: nil, loop: nil, sample_rate: 48000, name: nil, source_info: nil, build_levels: true, levels: nil)
        raise ArgumentError, "Unknown wavetable mode #{mode.inspect} (#{MODES.join(', ')})" unless MODES.include?(mode)
        raise ArgumentError, "Unknown normalize #{normalize.inspect} (nil or :loudness)" unless normalize.nil? || normalize == :loudness
        raise ArgumentError, 'Only cycle tables can be normalized by loudness (see KeyMap for samples)' if normalize && mode != :cycle

        @mode = mode
        @complex = !!complex
        @spacing_explicit = mips != :default
        @spacing = parse_spacing(mips == :default ? DEFAULT_MIPS : mips)
        @aligned = !!aligned
        @harmonic_limit = harmonics
        @source_info = (source_info || {}).reject { |k, _| SAVED_KEYS.include?(k) }.freeze
        @name = name
        @kernel_specs = {}
        @interpolation = interpolation || (@spacing ? :optimal : :cubic)
        raise ArgumentError, "Unknown interpolation #{@interpolation.inspect} (#{INTERPOLATIONS.keys.join(', ')})" unless INTERPOLATIONS.include?(@interpolation)

        @normalize = normalize

        # The builders and lazy readers set the rest; preset them all so cycle
        # and sample tables keep one shape (batch 34: "reached 8 shape
        # variations" in a suite run).
        @frames = @data = @size = @frame_count = @spectra = @half_means = nil
        @root = @loop = @sample_rate = @level_sets = @derivative_spectra = @sync_levels = nil
        @level_prefix = nil # (sample levels built so far by emphasis, while not all are; see #prefix_levels)
        @sample_bandwidths = nil
        @level_mutex = Mutex.new

        if mode == :cycle
          build_cycle(spectra, frames, size, align)
        else
          build_sample(data, root, loop, sample_rate)
        end

        @level_sets = levels ? { emphasis?(nil) => [levels.freeze, nil].freeze } : {}
        @level_prefix = {}
        freeze_contents
        level_set(emphasis?(nil)) if build_levels || !partial_levels?
      end

      # The band-limited levels (Level structs), brightest first, read by
      # +interpolation+ (default #interpolation; the :optimal interpolator
      # reads levels with its pre-emphasis, see Emphasis; built on first
      # use).
      def levels(interpolation = nil)
        level_set(emphasis?(interpolation))[0]
      end

      # Sample mode with a loop: the loop's levels (one period each, wrapped
      # around), as for #levels.
      def loop_levels(interpolation = nil)
        level_set(emphasis?(interpolation))[1]
      end

      # True for analytic (complex) tables.
      def complex?
        @complex
      end

      # True if the table has band-limited levels (see the class
      # description).
      def mipped?
        !@spacing.nil?
      end

      # True in sample mode without a loop (a one-shot ends).
      def one_shot?
        @mode == :sample && @loop.nil?
      end

      # Cycle mode: the frames as a 2D NArray (a cycle per row, #size
      # samples; resynthesized from the spectra for harmonic tables).  Sample
      # mode: the sound as a 1D NArray.
      def frames
        return @data unless @mode == :cycle

        # Tables made from spectra synthesize their frames on first use (the
        # kernels read the levels; HarmonicTable rebuilds tables often)
        @frames ||= Builder.synthesize(@spectra, @size, complex: @complex).freeze
      end

      # Cycle mode: the number of harmonics of the brightest level.
      def harmonics
        @spectra ? @spectra.shape[1] - 1 : nil
      end

      # The highest frequency, in cycles per sample at +sample_rate+, that
      # levels may reach: harmonics above Nyquist fold back to 1 minus their
      # frequency, so up to 1 - AUDIBLE_LIMIT / sample_rate they land above
      # AUDIBLE_LIMIT (at least 0.5: Nyquist).
      def ceiling(sample_rate)
        [0.5, 1.0 - AUDIBLE_LIMIT / sample_rate].max
      end

      # The tables and thresholds the C kernels read (see
      # FastWavetable.oscillate), for +sample_rate+ (cached).  An Array of:
      # 0 mode (0 cycle, 1 sample), 1 frames, 2 level datas, 3 level counts,
      # 4 level rates (DFloat), 5 hi and 6 lo thresholds (DFloat: a level is
      # used alone up to lo, then crossfaded into the next until hi, in
      # increments per sample), 7 half means (DFloat per frame; see
      # Builder.half_means), 8 loop datas, 9 loop counts, 10 loop rates, 11
      # loop start, 12 loop end, 13 end (source samples), 14 GUARD, 15 the
      # harmonic spectra for exact derivatives (cycle mode; see
      # #derivative_spectra), 16 the harmonic count of each level, 17
      # +scan_wrap+ (1 if scan positions
      # wrap around instead of clamping, see Tone#wavetable, else 0).  With
      # +sync+ (band-limited cycle tables), the levels and thresholds are
      # the sync levels' (see #sync_levels and FastWavetable.sync).
      #
      # +reach+ (sample mode without a loop, with levels; the sampler,
      # sampler-reach-2): the fastest speed (source samples per output
      # sample) the spec will be read at.  Only the levels a read at that
      # speed or slower selects are built and given (a PartialSpec, whose
      # #reach_limit is the fastest speed it reads exactly as all levels
      # would): reads up to it select the same levels with the same weights
      # (see #reach_levels), so they give the same values.  The levels
      # grow when a faster reach asks for more.  A reach needing every
      # level, or a table whose levels are all built, gives the full spec.
      def kernel_spec(sample_rate, interpolation = nil, sync: false, scan_wrap: false, reach: nil)
        emphasis = emphasis?(interpolation)
        if reach && partial_levels? && !@level_sets.key?(emphasis)
          n = reach_levels(sample_rate, reach)
          return partial_spec(sample_rate, interpolation, n) if n
        end
        sync = false unless sync && @mode == :cycle && @spacing
        scan_wrap = !!scan_wrap && @mode == :cycle && @frame_count > 1
        by_rate = @kernel_specs[sample_rate] ||= {}
        # (an Integer key: an Array key allocated one per buffer of every
        # wavetable tone)
        by_rate[(emphasis_key(emphasis) << 2) | (sync ? 2 : 0) | (scan_wrap ? 1 : 0)] ||= begin
          # (a table whose levels grow knows their bandwidths unbuilt: the
          # default interpolation's levels aren't built for another's)
          hi, lo = thresholds(sample_rate, sync: sync, bandwidths: partial_levels? ? sample_bandwidths : nil)
          levels, loop_levels = sync ? [sync_level_set(emphasis), nil] : level_set(emphasis)
          [
            @mode == :cycle ? 0 : 1,
            @frame_count,
            levels.map(&:data).freeze,
            levels.map(&:count).freeze,
            Numo::DFloat.cast(levels.map(&:rate)).freeze,
            hi.freeze, lo.freeze,
            @half_means.freeze,
            loop_levels&.map(&:data)&.freeze,
            loop_levels&.map(&:count)&.freeze,
            loop_levels && Numo::DFloat.cast(loop_levels.map(&:rate)).freeze,
            @loop ? @loop.begin.to_f : 0.0,
            @loop ? @loop.end.to_f : 0.0,
            @mode == :sample ? @size.to_f : 0.0,
            GUARD,
            derivative_spectra,
            @mode == :cycle ? levels.map { |l| l.bandwidth.finite? ? l.bandwidth.to_i : derivative_spectra.shape[1] - 1 }.freeze : nil,
            scan_wrap ? 1 : 0,
          ].freeze
        end
      end

      # A kernel spec (see #kernel_spec) holding only the first levels of
      # a sample table, those a read up to #reach_limit (source samples per
      # output sample) selects: reads up to it give exactly what the full
      # spec gives.  #table and #interpolation make a spec of more levels
      # (`spec.table.kernel_spec(rate, spec.interpolation, reach: faster)`;
      # sampler-reach-2).
      class PartialSpec < Array
        attr_reader :reach_limit, :table, :sample_rate, :interpolation

        def initialize(entries, reach_limit, table, sample_rate, interpolation)
          super(entries)
          @reach_limit = reach_limit
          @table = table
          @sample_rate = sample_rate
          @interpolation = interpolation
          freeze
        end

        # (immutable: kernel checks share it; Kernels.deep_copy)
        def kernel_copy
          self
        end
      end

      # A kernel spec (see #kernel_spec) of a sample table's raw frames that
      # carries its stretched sinc kernel (#sinc, StretchedSinc's [table,
      # half, resolution, scale]; the sampler kernel reads it for regions
      # coded STRETCHED_SINC).
      class SincSpec < Array
        attr_reader :sinc, :taps

        def initialize(entries, sinc, taps)
          super(entries)
          @sinc = sinc
          @taps = taps
          freeze
        end

        # (immutable: kernel checks share it; Kernels.deep_copy)
        def kernel_copy
          self
        end
      end

      # The spec of this sample table's raw frames (a table without
      # band-limited levels, `mips: false`) read through a stretched sinc
      # of +taps+ taps designed from the table's sample rate for playback at
      # +sample_rate+ (StretchedSinc.raw; cached): no levels are built.
      def sinc_spec(sample_rate, taps)
        raise ArgumentError, 'Stretched sinc reads take a sample table without levels (mips: false)' unless @mode == :sample && @spacing.nil? && @loop.nil?

        by_rate = @kernel_specs[sample_rate] ||= {}
        key = -StretchedSinc.check_taps(taps) # (negative: apart from #kernel_spec's keys)
        by_rate[key] || begin
          entries = kernel_spec(sample_rate, :none)
          by_rate[key] ||= SincSpec.new(entries, StretchedSinc.raw(taps, @sample_rate, sample_rate.to_f), taps)
        end
      end

      # True for a sample table whose levels may be built a few at a time
      # (sample mode with levels and no loop: Sample::Audio#table; see
      # #kernel_spec's +reach+).
      def partial_levels?
        @mode == :sample && !@spacing.nil? && !@spacing.is_a?(Array) && @loop.nil?
      end

      # Sample mode with levels: the bandwidths of all of the table's levels
      # (cycles per source sample), known without building them.
      def sample_bandwidths
        @sample_bandwidths ||= Builder.sample_bands(@spacing, @sample_rate).freeze
      end

      # The number of levels (brightest first) a read at +speed+ (source
      # samples per output sample, at +sample_rate+) or slower can select
      # with a weight, or nil if that is every level: the level the speed
      # falls in, and the next one if the speed is inside its crossfade
      # (the thresholds of #thresholds; a read alone in its level still
      # reads the next with weight 0, which a table without it reads as
      # the level itself: the same value).
      def reach_levels(sample_rate, speed)
        return nil unless speed.finite?
        bw = sample_bandwidths
        hi, lo = thresholds(sample_rate, bandwidths: bw)
        n = bw.length
        k = 0
        k += 1 while k < n - 1 && speed > hi[k]
        need = k + 1
        need += 1 if k < n - 1 && speed > lo[k]
        need < n ? need : nil
      end

      # Bytes of level data built so far (every interpolation's levels).
      def built_level_bytes
        @level_mutex.synchronize {
          sets = @level_sets.values.flat_map { |levels, loops| levels + (loops || []) }
          (sets + @level_prefix.values.flatten).uniq { |l| l.data.__id__ }.sum { |l| l.data.byte_size }
        }
      end

      # Cycle mode: the spectra (a contiguous DComplex [frames, harmonics +
      # 1]; from the frames for tables made without them) that the kernels
      # use for exact derivatives of the table (sync events and phase warp
      # corners: the interpolated table has no smooth higher derivatives at
      # its sample points).
      def derivative_spectra
        return nil unless @mode == :cycle

        @derivative_spectra ||= Numo::DComplex.cast(@spectra || Builder.spectra_from_frames(@frames)).dup.freeze
      end

      # [hi, lo] level thresholds (DFloat, increments per sample) for
      # +sample_rate+ (see #kernel_spec and the class description).  With
      # +sync+, for the sync levels: under #sync_ceiling, each level
      # crossfading into the next all the way from the level above's
      # threshold (see #sync_levels).
      def thresholds(sample_rate, sync: false, bandwidths: nil)
        top = sync ? sync_ceiling(sample_rate) : ceiling(sample_rate)
        bw = bandwidths || (sync ? sync_levels : levels).map(&:bandwidth)
        hi = bw.map { |b| b.finite? ? top / b : Float::INFINITY }
        lo = hi.each_with_index.map { |h, k|
          next h if k == hi.length - 1

          below = k > 0 ? hi[k - 1] : 0.0
          sync ? below : [below, h * 2.0**-LEVEL_FADE, h * bw[k + 1] / bw[k]].max
        }
        [Numo::DFloat.cast(hi), Numo::DFloat.cast(lo)]
      end

      # The highest frequency, in cycles per sample at +sample_rate+, of the
      # harmonics of a synced tone's levels: AUDIBLE_LIMIT, at most
      # SYNC_BAND (inside the minBLEP's passband, which FastWavetable.sync
      # filters every harmonic by).  Sync spreads every harmonic's spectrum,
      # so harmonics may not fold back from above Nyquist as in #ceiling.
      def sync_ceiling(sample_rate)
        [AUDIBLE_LIMIT / sample_rate, SYNC_BAND].min
      end

      # Cycle mode with levels: the levels synced tones read (built on first
      # use, for +interpolation+ as for #levels): every harmonic count up to
      # SYNC_ALL_COUNTS, then SYNC_SPACING apart, so a synced tone's
      # brightness, crossfaded continuously between them, doesn't step as
      # its pitch moves (sync usually runs a tone high, where octave levels
      # have only a few harmonics each).
      def sync_levels(interpolation = nil)
        sync_level_set(emphasis?(interpolation))
      end

      # The sync levels with or without +emphasis+ (see #sync_levels).
      def sync_level_set(emphasis)
        raise ArgumentError, 'Only band-limited cycle tables have sync levels' unless @mode == :cycle && @spacing

        @sync_levels ||= {}
        @sync_levels[emphasis] ||= begin
          counts_for = ->(spacing) { (Builder.level_harmonics(harmonics, spacing) | (1..[SYNC_ALL_COUNTS, harmonics].min).to_a).sort.reverse }
          spacing = SYNC_SPACING
          counts = counts_for.(spacing)
          while counts.length > MAX_LEVELS
            spacing *= 1.1 # very long frames: wider spacing to stay within the kernels' level limit
            counts = counts_for.(spacing)
          end
          datas, lengths, bandwidths = Builder.cycle_levels(@spectra, counts, @complex, emphasis)
          datas.each_with_index.map { |d, k| d.freeze; Level.new(d, lengths[k], lengths[k].to_f, bandwidths[k]) }.freeze
        end
      end

      # Cycle mode: the value at +phase+ (cycles) and +scan+ (0..1, or
      # wrapping with +scan_wrap+; see the class description) for a
      # tone moving +increment+ cycles per sample at +sample_rate+, with
      # +interpolation+ (default #interpolation).  Sample mode: +phase+ is
      # the position in source samples and +increment+ the speed.
      def value_at(phase, scan: 0, increment: 0, sample_rate: 48000, interpolation: nil, scan_wrap: false)
        KernelRuby.value(kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap), phase.to_f, increment.to_f.abs, scan.to_f, interpolation_code(interpolation))
      end

      # Cycle mode: [value, slope per cycle] at +phase+ (as #value_at), the
      # slope exact from the table's harmonics: what a band-limited phase
      # jump of a tone playing the table needs (Tone#table_shape, on every
      # key-synced reset).  In C (FastWavetable.shape; ~170 us per 128
      # samples of dense MIDI were these in Ruby, found by sound-design-1);
      # #shape_at_ruby is the mirror.  Complex tables give Complexes.
      def shape_at_c(phase, scan: 0, increment: 0, sample_rate: 48000, interpolation: nil, scan_wrap: false)
        raise ArgumentError, 'Only cycle-mode tables have a shape' unless @mode == :cycle

        o = (Thread.current[:mb_wavetable_shape] ||= Numo::DFloat.zeros(4))
        MB::Sound::FastWavetable.shape(
          o, kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap), phase.to_f, increment.to_f, scan.to_f,
          interpolation_code(interpolation), sinc_kernel(interpolation)
        )
        @complex ? [Complex(o[0], o[1]), Complex(o[2], o[3])] : [o[0], o[2]]
      end

      # The Ruby mirror of #shape_at (Wavetable::KernelRuby).
      def shape_at_ruby(phase, scan: 0, increment: 0, sample_rate: 48000, interpolation: nil, scan_wrap: false)
        raise ArgumentError, 'Only cycle-mode tables have a shape' unless @mode == :cycle

        spec = kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap)
        m = increment.to_f.abs
        value = KernelRuby.value(spec, phase.to_f, m, scan.to_f, interpolation_code(interpolation))
        dre = [0.0, 0.0]
        dim = [0.0, 0.0]
        KernelRuby.spectral_derivs(spec, phase.to_f, KernelRuby.select(spec, m, scan.to_f), 2, dre, dim)
        [@complex ? Complex(value) : value.real.to_f, @complex ? Complex(dre[1], dim[1]) : dre[1]]
      end

      # The kernel code of +interpolation+ (nil for #interpolation).
      def interpolation_code(interpolation = nil)
        interpolation ||= @interpolation
        INTERPOLATIONS.fetch(interpolation) {
          raise ArgumentError, "Unknown interpolation #{interpolation.inspect} (#{INTERPOLATIONS.keys.join(', ')})"
        }
      end

      # Cycle mode oscillator kernel in C: fills +out+ (a 1D SFloat, or
      # SComplex for complex tables) at +freq+ (Hz, Numeric or NArray), with
      # the phase accumulator +state+ ([phase in cycles]) advancing by freq *
      # +advance+ per sample, +tstate+ ([position, last phase modulation,
      # primed]), +phase_mod+ (cycles), +width+ (phase warp, nil for none),
      # +scan+ (0..1, or wrapping with +scan_wrap+; see the class
      # description), and output gain and offset; +remove_dc+ removes the
      # warp's DC offset; a nonzero +random_advance+ (cycles per Hz) adds
      # noise to each increment from the generator state +noise+ (see
      # Tone#noise).  See Tone#wavetable.
      def oscillate_c(out, freq, advance, gain, offset, state, tstate, phase_mod, width, scan, interpolation, sample_rate, remove_dc, random_advance = 0.0, noise = nil, scan_wrap: false)
        MB::Sound::FastWavetable.oscillate(
          out, kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap), freq, advance.to_f, gain.to_f, offset.to_f, state, tstate,
          phase_mod, width, scan, interpolation_code(interpolation), !!remove_dc, sinc_kernel(interpolation),
          random_advance.to_f, noise
        )
      end

      # Ruby mirror of #oscillate (the same samples), returning +out+.
      def oscillate_ruby(out, freq, advance, gain, offset, state, tstate, phase_mod, width, scan, interpolation, sample_rate, remove_dc, random_advance = 0.0, noise = nil, scan_wrap: false)
        KernelRuby.oscillate(
          Kernels.inplace_buffer(out, @complex ? Numo::SComplex : Numo::SFloat), kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap), freq, advance.to_f, gain.to_f, offset.to_f, state, tstate,
          phase_mod, width, scan, interpolation_code(interpolation), !!remove_dc, random_advance.to_f, noise
        )
      end

      # Hard (or +soft+) synced cycle-mode oscillator in C: like #oscillate,
      # with +sync_state+ and +pulses+ as for FastSynth.oscillate_sync and
      # +ring+ a DFloat of BandLimit::SYNC_TAPS pending corrections (twice
      # that for complex tables).  Unless +band_limit+ is false, the tone
      # plays the sync levels' harmonics (#sync_levels) through the minBLEP's
      # filter, each harmonic switched with its exact minimum-phase residual
      # at every sync event and phase warp corner (see FastWavetable.sync).
      # +reset_phase+ (cycles) is where hard sync events put the phase (0
      # by default).  See Tone#sync.
      def sync_c(out, freq, advance, gain, offset, sync_state, ring, pulses, soft, width, scan, interpolation, sample_rate, remove_dc, band_limit = true, scan_wrap: false, reset_phase: nil)
        MB::Sound::FastWavetable.sync(
          out, kernel_spec(sample_rate, interpolation, sync: band_limit, scan_wrap: scan_wrap), freq, advance.to_f, gain.to_f, offset.to_f, sync_state, ring,
          pulses, !!soft, width, scan, interpolation_code(interpolation), !!remove_dc, *Wavetable.sync_filter,
          BandLimit::SYNC_OVERSAMPLE, BandLimit::SYNC_TAPS, !!band_limit, sinc_kernel(interpolation), reset_phase
        )
      end

      # Ruby mirror of #sync.
      def sync_ruby(out, freq, advance, gain, offset, sync_state, ring, pulses, soft, width, scan, interpolation, sample_rate, remove_dc, band_limit = true, scan_wrap: false, reset_phase: nil)
        KernelRuby.sync(
          Kernels.inplace_buffer(out, @complex ? Numo::SComplex : Numo::SFloat), kernel_spec(sample_rate, interpolation, sync: band_limit, scan_wrap: scan_wrap), freq, advance.to_f, gain.to_f, offset.to_f, sync_state, ring,
          pulses, !!soft, width, scan, interpolation_code(interpolation), !!remove_dc, *Wavetable.sync_filter,
          BandLimit::SYNC_OVERSAMPLE, BandLimit::SYNC_TAPS, !!band_limit, reset_phase
        )
      end

      # [residual table, m1] for FastWavetable.sync: the synced sines'
      # unnormalized residuals of switching a complex exponential on
      # (BandLimit.sync_sine_table; also its H(G) at t = 0) and the
      # minBLEP's delay at low frequencies they are rotated by (see
      # BandLimit.sync_tables).
      def self.sync_filter
        tables = BandLimit.sync_tables(:sine)
        [tables[5], tables[3]]
      end

      # The most levels a table may have (WT_MAX_LEVELS in the kernels).
      MAX_LEVELS = 64

      # Synced tones' levels: every harmonic count up to this one...
      SYNC_ALL_COUNTS = 8

      # ...then this ratio apart (a quarter octave; see #sync_levels).
      SYNC_SPACING = 2.0**0.25

      # The highest harmonic frequency of synced tones' levels in cycles per
      # sample (see #sync_ceiling): the minBLEP passes 0.89 there.
      SYNC_BAND = 0.42

      # Phase-driven lookup in C: fills +out+ from +phase+ (cycles, an
      # NArray) with +increments+ (cycles per sample for picking levels: an
      # NArray or number, false for the brightest level, or nil to estimate
      # the speed from the phase changes, holding their peak, with the
      # lookup state +lstate+ ([last phase, primed, peak, hold])), +scan+,
      # and the +wrap+ mode for phases outside 0...1 (see WRAP_MODES; :shape
      # spreads -1..1 across the cycle).  See GraphNode::Wavetable.
      def lookup_c(out, phase, increments, scan, interpolation, sample_rate, wrap, lstate = nil, scan_wrap: false)
        MB::Sound::FastWavetable.lookup(
          out, kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap), phase, increments, scan, interpolation_code(interpolation),
          wrap_code(wrap), sinc_kernel(interpolation), lstate
        )
      end

      # Ruby mirror of #lookup.
      def lookup_ruby(out, phase, increments, scan, interpolation, sample_rate, wrap, lstate = nil, scan_wrap: false)
        KernelRuby.lookup(Kernels.inplace_buffer(out, @complex ? Numo::SComplex : Numo::SFloat), kernel_spec(sample_rate, interpolation, scan_wrap: scan_wrap), phase, increments, scan, interpolation_code(interpolation), wrap_code(wrap), lstate)
      end

      # Sample mode player in C: fills +out+ at +freq+ (Hz), advancing the
      # phase in +state+ like #oscillate (for ports and resets) and the
      # position in source samples (+tstate+[0]) by freq * +speed+ per
      # sample (see #speed), wrapping in the loop.
      def play_c(out, freq, advance, speed, gain, offset, state, tstate, interpolation, sample_rate)
        MB::Sound::FastWavetable.play(
          out, kernel_spec(sample_rate, interpolation), freq, advance.to_f, speed.to_f, gain.to_f, offset.to_f, state, tstate,
          interpolation_code(interpolation), sinc_kernel(interpolation)
        )
      end

      # Ruby mirror of #play.
      def play_ruby(out, freq, advance, speed, gain, offset, state, tstate, interpolation, sample_rate)
        KernelRuby.play(
          Kernels.inplace_buffer(out, @complex ? Numo::SComplex : Numo::SFloat), kernel_spec(sample_rate, interpolation), freq, advance.to_f, speed.to_f, gain.to_f, offset.to_f, state, tstate,
          interpolation_code(interpolation)
        )
      end

      # Sample mode: source samples per output sample per Hz at
      # +sample_rate+.
      def speed(sample_rate)
        @sample_rate.to_f / (@root * sample_rate)
      end

      # Saves the frames (cycle mode) or the sound (sample mode) to
      # +filename+ (see .save_frames).
      #
      # Everything derived while making the table is saved as tags (see
      # #metadata), so .from_file makes the same table again: frames saved
      # aligned aren't aligned again.  Complex tables save their real parts.
      def save(filename, overwrite: false)
        if @mode == :cycle
          frames = self.frames
          frames = frames.real if @complex
          Wavetable.save_frames(filename, frames, overwrite: overwrite, metadata: metadata)
        else
          data, scale = Wavetable.fit_for_file(@complex ? @data.real : @data)
          MB::Sound.write(filename, data, sample_rate: @sample_rate, overwrite: overwrite, metadata: Wavetable.metadata_tags(metadata.merge(scale: scale)))
        end
      end

      # Tags saved by #save that describe the table (others in #source_info
      # are saved too).
      SAVED_KEYS = [:mode, :name, :frames, :period, :size, :aligned, :spacing, :spacing_explicit, :taper, :normalize, :interpolation, :complex, :root, :loop, :sample_rate, :scale, :harmonics].freeze

      # The table's settings and derived values, as saved by #save (with
      # #source_info): mode, name, frame count, period (cycle mode samples
      # per frame), whether the frames are aligned, level spacing (and
      # whether it was chosen explicitly, see .from_file),
      # interpolation, complex, harmonics (cycle mode), and in sample mode
      # the root (Hz), loop
      # ("begin...end" source samples), size, and sample rate.
      def metadata
        spacing = case @spacing
                  when nil then 'none'
                  when Array then @spacing.join(',')
                  else @spacing
                  end
        m = @source_info.merge(
          mode: @mode.to_s, name: @name, frames: @frame_count, aligned: @aligned.to_s, spacing: spacing,
          spacing_explicit: @spacing_explicit.to_s,
          interpolation: @interpolation.to_s, complex: @complex.to_s, normalize: @normalize&.to_s
        )
        if @mode == :cycle
          m[:period] = @size
          m[:harmonics] = harmonics
        else
          m.merge!(root: @root, loop: @loop && "#{@loop.begin}...#{@loop.end}", size: @size, sample_rate: @sample_rate)
        end
        m.compact
      end

      def to_s
        desc = @mode == :cycle ? "#{@frame_count} frame#{'s' if @frame_count != 1}" : "#{@size} samples, root #{format('%.2f', @root)} Hz#{@loop ? ", loop #{@loop}" : ''}"
        mips = @spacing ? "#{levels.length} levels" : 'no levels'
        "#{@name || 'Wavetable'} (#{@mode}, #{desc}, #{mips}#{', complex' if @complex})"
      end

      def inspect
        "#<#{self.class.name} #{self}>"
      end

      private

      def parse_spacing(mips)
        case mips
        when false, nil, :none
          nil
        when Symbol
          SPACINGS.fetch(mips) { raise ArgumentError, "Unknown level spacing #{mips.inspect} (#{SPACINGS.keys.join(', ')}, a ratio, or false)" }
        when Numeric
          raise ArgumentError, 'Level spacing must be a ratio above 1' unless mips > 1

          mips.to_f
        when Array
          raise ArgumentError, 'Level harmonics must be positive Integers' unless mips.all? { |m| m.is_a?(Integer) && m > 0 }

          mips.sort.reverse.freeze
        else
          raise ArgumentError, "Invalid level spacing #{mips.inspect}"
        end
      end

      def build_cycle(spectra, frames, size, align)
        if spectra.nil?
          raise ArgumentError, 'Give cycle frames or spectra' if frames.nil?

          @frames = frames
          @frames = Numo::SComplex.cast(@frames) if @complex
          size = frames.shape[1]
          spectra = Builder.spectra_from_frames(frames) if @spacing || align || @harmonic_limit
          spectra = spectra[true, 0..@harmonic_limit] if @harmonic_limit && spectra.shape[1] - 1 > @harmonic_limit
          if align && frames.shape[0] > 1
            spectra = Builder.align(spectra)
            @frames = Builder.synthesize(spectra, size, complex: @complex)
            @aligned = true
          end
        else
          @frames = nil # see #frames
        end

        @size = size
        if @normalize == :loudness
          spectra ||= Builder.spectra_from_frames(@frames)
          gains = Loudness.normalizing_gains(spectra)
          spectra = spectra * Numo::DFloat.cast(gains).reshape(gains.length, 1)
          if @frames
            @frames = (@frames * Numo::DFloat.cast(gains).reshape(gains.length, 1)).then { |f| @complex ? Numo::SComplex.cast(f) : Numo::SFloat.cast(f) }
          end
        end
        @frame_count = spectra ? spectra.shape[0] : @frames.shape[0]
        @spectra = spectra
        @half_means = spectra ? Builder.half_means(spectra) : half_means_of(@frames)

      end

      # The emphasis of the levels +interpolation+ (nil for #interpolation)
      # reads: the interpolation for those in Emphasis::INTERPOLATORS, else
      # nil (see Emphasis).
      def emphasis?(interpolation)
        interpolation ||= @interpolation
        Emphasis::INTERPOLATORS.include?(interpolation) ? interpolation : nil
      end

      # A small Integer for +emphasis+ in the kernel spec cache's keys (an
      # Integer key: an Array allocated one per buffer of every wavetable
      # tone; nil 0, then Emphasis::INTERPOLATORS in order from 1).
      def emphasis_key(emphasis)
        emphasis ? Emphasis::INTERPOLATORS.index(emphasis) + 1 : 0
      end

      # [levels, loop levels] with or without +emphasis+ (built on first use;
      # see #levels).
      def level_set(emphasis)
        set = @level_sets[emphasis]
        return set if set
        return @level_mutex.synchronize { @level_sets[emphasis] ||= full_from_prefix(emphasis) } if partial_levels?

        @level_sets[emphasis] ||= begin
          levels, loop_levels = @mode == :cycle ? build_cycle_levels(emphasis) : build_sample_levels(emphasis)
          levels.each { |l| l.data.freeze }
          loop_levels&.each { |l| l.data.freeze }
          [levels.freeze, loop_levels&.freeze].freeze
        end
      end

      # A growing sample table's every level (under @level_mutex): the
      # levels built so far, then the rest.
      def full_from_prefix(emphasis)
        have = @level_prefix.delete(emphasis) || []
        rest, = Builder.sample_levels(@data, @spacing, @complex, nil, @sample_rate, emphasis, levels: have.length..)
        levels = have + rest.map { |l| Level.new(l[:data].freeze, l[:count], l[:rate], l[:bandwidth]) }
        [levels.freeze, nil].freeze
      end

      # The first +n+ levels of a growing sample table, building those not
      # built yet (see #kernel_spec's +reach+).
      def prefix_levels(emphasis, n)
        @level_mutex.synchronize {
          full = @level_sets[emphasis]
          next full[0][0...n] if full

          have = (@level_prefix[emphasis] ||= [])
          if have.length < n
            built, = Builder.sample_levels(@data, @spacing, @complex, nil, @sample_rate, emphasis, levels: have.length...n)
            built.each { |l| have << Level.new(l[:data].freeze, l[:count], l[:rate], l[:bandwidth]) }
          end
          have[0...n]
        }
      end

      # The PartialSpec of the first +n+ levels at +sample_rate+ for
      # +interpolation+ (cached; see #kernel_spec's +reach+).
      def partial_spec(sample_rate, interpolation, n)
        emphasis = emphasis?(interpolation)
        by_rate = @kernel_specs[sample_rate] ||= {}
        key = (n << 4) | (emphasis_key(emphasis) << 2) # (full specs' keys are under 16)
        by_rate[key] || begin
          levels = prefix_levels(emphasis, n)
          bw = sample_bandwidths
          hi, lo = thresholds(sample_rate, bandwidths: bw[0...n])
          limit = thresholds(sample_rate, bandwidths: bw)[1][n - 1]
          entries = [
            1, @frame_count,
            levels.map(&:data).freeze, levels.map(&:count).freeze, Numo::DFloat.cast(levels.map(&:rate)).freeze,
            hi.freeze, lo.freeze, @half_means.freeze,
            nil, nil, nil, 0.0, 0.0, @size.to_f, GUARD, nil, nil, 0,
          ]
          by_rate[key] ||= PartialSpec.new(entries, limit, self, sample_rate, interpolation)
        end
      end

      def build_cycle_levels(emphasis)
        if @spacing
          datas, counts, bandwidths = Builder.cycle_levels(@spectra, @spacing, @complex, emphasis)
          levels = datas.each_with_index.map { |d, k| Level.new(d, counts[k], counts[k].to_f, bandwidths[k]) }
        else
          frames = self.frames
          if emphasis
            spectra = @spectra || Builder.spectra_from_frames(@frames)
            frames = Builder.synthesize(spectra, @size, complex: @complex, emphasis: emphasis)
          end
          levels = [Level.new(Builder.wrap_guard(frames), @size, @size.to_f, Float::INFINITY)]
        end

        [levels, nil]
      end

      # Half means of frames without spectra (see Builder.half_means).
      def half_means_of(frames)
        rows, n = frames.shape
        half = n / 2
        Numo::DFloat.cast(Array.new(rows) { |r|
          row = frames[r, nil]
          row = row.real if row.respond_to?(:real) && !row.is_a?(Numo::SFloat)
          (row[0...half].mean - row[half..].mean) / 2.0
        })
      end

      def build_sample(data, root, loop, sample_rate)
        @data = @complex ? Numo::SComplex.cast(data) : (data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex) ? Numo::SComplex.cast(data) : Numo::SFloat.cast(data))
        @complex ||= @data.is_a?(Numo::SComplex)
        @size = @data.length
        @frame_count = 1
        @sample_rate = sample_rate.to_f
        @root = root.respond_to?(:frequency) ? root.frequency.to_f : root.to_f
        raise ArgumentError, "Root frequency must be positive (got #{root.inspect})" unless @root > 0

        @loop = parse_loop(loop)
        @half_means = Numo::DFloat.zeros(1)
        @spectra = nil

        raise ArgumentError, 'Sample mode levels take a spacing ratio, not harmonic counts' if @spacing.is_a?(Array)
      end

      def build_sample_levels(emphasis)
        if @spacing
          levels, loop_levels = Builder.sample_levels(@data, @spacing, @complex, @loop, @sample_rate, emphasis)
          return [
            levels.map { |l| Level.new(l[:data], l[:count], l[:rate], l[:bandwidth]) },
            loop_levels&.map { |l| Level.new(l[:data], l[:count], l[:rate], l[:bandwidth]) },
          ]
        end

        data = @data
        period = @loop && @data[@loop.begin...@loop.end]
        if emphasis
          # Emphasis by FFT of the whole sound (padded) and of the loop
          pad = data.class.zeros(data.length + 4096)
          pad[0...data.length] = data
          data = Builder.resample_band(pad, 0.5, pad.length + pad.length % 2, @complex, emphasis)
          period = Builder.resample_band(period, 0.5, period.length + period.length % 2, @complex, emphasis)[0...period.length] if period
        end

        valid = @loop ? @loop.begin : @size
        row = data.class.zeros(valid + 2 * GUARD)
        row[GUARD...(GUARD + valid)] = data[0...valid] if valid > 0
        if @loop
          # Continue into the loop past its start
          GUARD.times { |g| row[GUARD + valid + g] = data[@loop.begin + g % (@loop.end - @loop.begin)] }
        end
        levels = [Level.new(row.reshape(1, row.length), valid, 1.0, Float::INFINITY)]
        loop_levels = @loop && [Level.new(Builder.wrap_guard(period.reshape(1, period.length)), period.length, 1.0, Float::INFINITY)]

        [levels, loop_levels]
      end

      # A loop as begin...end in whole source samples (end exclusive), from a
      # Range of sample counts or Lengths.
      def parse_loop(loop)
        return nil if loop.nil? || loop == false
        raise ArgumentError, "Loop must be a Range (got #{loop.inspect})" unless loop.is_a?(Range)

        first = loop_point(loop.begin || 0)
        last = loop.end.nil? ? @size : loop_point(loop.end)
        last += 1 if loop.end && !loop.exclude_end?
        last = @size if last > @size
        raise ArgumentError, "Loop #{loop} must be inside the sample (0...#{@size}) and not empty" unless first >= 0 && last > first

        first...last
      end

      def loop_point(v)
        v = v.to_samples(sample_rate: @sample_rate) if v.respond_to?(:to_samples)
        v.round
      end

      def freeze_contents
        @frames&.freeze
        @data&.freeze
        @spectra&.freeze
        @half_means.freeze
      end

      def wrap_code(wrap)
        WRAP_MODES.index(wrap) || raise(ArgumentError, "Unknown wrapping mode #{wrap.inspect} (#{WRAP_MODES.join(', ')})")
      end

      def sinc_kernel(interpolation)
        (interpolation || @interpolation) == :sinc ? SINC_KERNEL : nil
      end

      # The table kernels: #shape_at, #oscillate, #sync, #lookup, and #play
      # dispatch to their C methods (FastWavetable) or Ruby mirrors
      # (Wavetable::KernelRuby; see MB::Sound::Kernels).
      %i[shape_at oscillate sync lookup play].each do |m|
        Kernels.register :"wavetable_#{m}", on: Wavetable, as: m, c: :"#{m}_c", ruby: :"#{m}_ruby",
          covers: ["FastWavetable.#{m == :shape_at ? :shape : m}"]
      end
    end
  end
end

require_relative 'wavetable/builder'
require_relative 'wavetable/tools'
require_relative 'wavetable/kernel_ruby'
require_relative 'wavetable/emphasis'
require_relative 'wavetable/stretched_sinc'
require_relative 'wavetable/key_map'
require_relative 'wavetable/library'
require_relative 'wavetable/loudness'
require_relative 'wavetable/of'
require_relative 'wavetable/cycle'
