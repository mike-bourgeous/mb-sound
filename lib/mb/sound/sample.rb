require 'weakref'

module MB
  module Sound
    # A sound to play in a sampler (see design/notes/sampler.md): audio in
    # memory (one Numo::SFloat per channel at #sample_rate) with a #root
    # note, an optional loop, and the region of the audio it plays.  Samples
    # are values: every method returns a new Sample, and the views (#slices,
    # #at, #rev, #trim, #looped, #fade, #gain, #transpose) share the audio
    # and its band-limited playback tables, so cutting a break into slices
    # copies nothing.  Edits that change the sound (#bits, #lofi, #stretch,
    # #mono) make new audio from the region.
    #
    # Positions and lengths: Integers are samples, other numbers seconds,
    # and Lengths (`250.ms`, `96.samples`) or Durations (`7.n16`, counted at
    # the sample's #bpm when it has one, e.g. from #bounce, else the session
    # tempo) work too.
    #
    #     kick = Sample['sounds/kick.flac']                   # a file (root C4)
    #     pno  = Sample['piano_c4.flac', root: C4, loop: 0.5..1.2]
    #     rec  = bounce(2.bars, bpm: 138.75) { tr808(grid(16, kick: 'X...x...', snare: '....X...')) }
    #     brk  = rec.slices(16)                                # 16 equal slices (a Sample::Slices)
    #     rec.at(7.n16)                                        # play from the 8th sixteenth (tracker 9xx)
    #     rec.rev.bits(12)                                     # backwards, 12 bits
    #     synth(midi) { |v| pno.play(v) * v.env(0.002, 0.3, 0.8, 0.4) }
    class Sample
      # Loop modes: :one_shot plays to the end whatever the gate does (and
      # keeps a synth voice busy until then), :no_loop plays to the end or
      # until the voice's envelope releases, :forward loops while it plays,
      # :ping_pong loops back and forth, :release loops while the note is
      # held and then plays on to the end.
      LOOP_MODES = %i[no_loop one_shot forward ping_pong release].freeze

      # The audio data shared by a Sample and its views: the channels and the
      # playback tables built from them.
      class Audio
        attr_reader :channels, :sample_rate

        def initialize(channels, sample_rate)
          @channels = channels.map { |c| Numo::SFloat.cast(c).freeze }.freeze
          raise ArgumentError, 'A sample needs at least one channel' if @channels.empty?
          raise ArgumentError, 'Sample channels must be 1D' unless @channels.all? { |c| c.ndim == 1 }
          raise ArgumentError, 'Sample channels must be the same length' unless @channels.map(&:length).uniq.length == 1
          raise ArgumentError, 'A sample needs at least one sample of audio' if @channels[0].length < 1

          @sample_rate = sample_rate.to_f
          @tables = {}
          @edits = {}
          @mutex = Mutex.new
          @from_file = false
        end

        # True if this audio was read from a file (Sample.from_file).
        attr_accessor :from_file

        # The Sample made by an edit (see Sample#edit) of this audio named
        # by +key+, made by the block the first time (so the same edit of
        # the same sample, e.g. each `Sample["x.flac"].bits(12)` a graph
        # document prints, is one Sample sharing its playback tables).
        def edit(key)
          @mutex.synchronize { @edits[key] } || yield.tap { |s| @mutex.synchronize { @edits[key] ||= s } }
        end

        def length
          @channels[0].length
        end

        # True if #table(c, mips) is built.
        def table?(c, mips = :default)
          mips = false if mips == :raw
          @mutex.synchronize { @tables.key?([c % @channels.length, mips]) }
        end

        # The sample-mode Wavetable (no loop; the sampler loops) for channel
        # +c+ with level spacing +mips+, made on first use and kept.  Its
        # levels are built by its first kernel spec: only those a reach
        # needs, or all (Wavetable#kernel_spec's +reach+, sampler-reach-2).
        # +mips+ :raw (the raw frames: Wavetable#sinc_spec) is the table
        # without levels, `mips: false`.
        def table(c, mips = :default)
          mips = false if mips == :raw
          key = [c % @channels.length, mips]
          @mutex.synchronize {
            @tables[key] ||= Wavetable.new(
              mode: :sample, data: @channels[key[0]], root: 261.6255653005986, mips: mips, sample_rate: @sample_rate,
              name: 'sample', build_levels: false
            )
          }
        end
      end

      class << self
        # A Sample from +source+: a Sample (itself, or with +options+
        # changed), a String or Pathname (a sound file, see .from_file), a
        # Numo::NArray (1D: one channel; 2D: a row per channel), an Array of
        # NArrays (channels) or of numbers, or a sample-mode Wavetable.
        def [](source, **options)
          case source
          when Sample then options.empty? ? source : source.with(**options)
          when String, Pathname then from_file(source, **options)
          when Wavetable then from_wavetable(source, **options)
          else new(source, **options)
          end
        end

        # Reads a sound file (any format ffmpeg reads, resampled to 48 kHz).
        # Files saved by #save keep their settings (tags); +options+
        # override them.  In graph documents file names are relative to the
        # document (GraphIO::FileGuard).
        #
        # Loop files bring their metadata (see #bpm, #beats, #markers, and
        # Sample::LoopInfo): ACID chunks (tempo, beats, meter, root,
        # one-shot, stretch markers), `smpl` (root, loop), cue points (the
        # markers of a file without stretch markers), FLAC tags,
        # then tempo and key words in the file and folder names.  With
        # +detect+ true a sample whose tempo or key is still unknown gets
        # one from detection (#detect_tempo, #detect_key); +detect: :bpm+
        # or +:key+ (or an Array) detects only those.
        def from_file(path, detect: false, **options)
          path = path.to_s
          list = detect_list(detect)
          unless list.empty?
            s = from_file(path, **options)
            s = s.detect_tempo if list.include?(:bpm) && !s.bpm
            s = s.detect_key if list.include?(:key) && !s.key
            return s
          end

          key = cache_key(path, options)
          cached = key && @cache&.[](key)
          if cached
            begin
              return cached.__getobj__ if cached.weakref_alive?
            rescue WeakRef::RefError
              nil
            end
          end
          from_file_uncached(path, **options).tap { |s| (@cache ||= {})[key] = WeakRef.new(s) if key }
        end

        # A key for the file cache (the same file read again with the same
        # options is the same Sample, sharing its playback tables), or nil
        # for a file that can't be checked.
        def cache_key(path, options)
          real = defined?(GraphIO::FileGuard) ? GraphIO::FileGuard.resolve(path, 'reading a sample') : path
          st = File.stat(real.to_s)
          [File.expand_path(real.to_s), st.mtime.to_r, st.size, options.to_a]
        rescue SystemCallError
          nil
        end

        # The Samples read from files in this process and still in use
        # (the file cache's live entries; the tuner lists them as
        # references, hand-tune-3).
        def loaded
          (@cache || {}).values.filter_map do |w|
            w.weakref_alive? ? w.__getobj__ : nil
          rescue WeakRef::RefError
            nil
          end.uniq
        end

        def from_file_uncached(path, **options)
          # (graph documents: the file inside the document's directory)
          real = defined?(GraphIO::FileGuard) ? GraphIO::FileGuard.resolve(path, 'reading a sample') : path
          tags = {}
          channels = MB::Sound.read(path, metadata_out: tags)
          info = saved_tags(tags)
          if (rate = info.delete(:rate)) && rate != 48000
            # a Sample saved at its own rate (a SoundFont's 44.1 kHz) reads back at it
            channels = MB::Sound.read(path, sample_rate: rate)
            info[:sample_rate] = rate
          end
          scale = info.delete(:scale)
          channels = channels.map { |c| c * scale } if scale
          found = {}
          meta = info.empty? ? loop_metadata(real.to_s, tags, channels, found: found) : { provenance: saved_provenance(info) }
          # (the file's own provenance as meta[:source]: Sample::Source)
          settings = Source.add(meta.merge(info).merge(options), real.to_s, tags, found)
          new(channels, name: File.basename(path), file: options.empty? ? File.expand_path(real.to_s) : nil, **settings).tap { |s| s.audio.from_file = true }
        end

        # Sample options from a file's loop metadata (Sample::LoopInfo),
        # positions scaled from the file's rate to 48 kHz (the rate
        # MB::Sound.read gives) and kept inside the decoded +channels+.
        # Loops (ACID loops always over the whole file, whatever `smpl`
        # says; files LoopInfo calls loops) loop :forward over the whole
        # file unless a `smpl` loop applies; one-shots keep no name tempo.
        # Files LoopInfo couldn't call (or called loops only from a
        # fitting name tempo) are one-shots when they decay after one hit
        # (.decays?).
        def loop_metadata(path, tags, channels, sample_rate: 48000, found: nil)
          length = channels[0]&.length
          e = LoopInfo.read(path, seconds: length && length.to_f / sample_rate, riff_out: found)
          found[:entry] = e if found
          src = e.sources.dup
          why = e.why.dup
          unless e.bpm && e.key
            f = { bpm: e.bpm, key: e.key }
            s2 = {}
            LoopInfo.from_tags(tags, f, s2)
            e = e.with(bpm: f[:bpm], key: f[:key])
            src.merge!(s2)
          end
          if length && [nil, :tempo].include?(src[:one_shot]) && decays?(channels)
            src[:one_shot] = :decay
            why[:one_shot] = 'one hit decaying to silence'
            e = e.with(one_shot: true)
            if src[:bpm] == :name
              why[:bpm] = "#{why[:bpm]}; dropped: a one-shot"
              e = e.with(bpm: nil, beats: nil)
              src.delete(:bpm)
              src.delete(:beats)
            end
          end

          k = e.sample_rate && e.sample_rate > 0 ? sample_rate.to_f / e.sample_rate : 1.0
          scale = ->(pts) { pts.map { |a, b, mode| x = (a * k).round.clamp(0, length - 1); [x.to_f, (b * k).round.clamp(x + 1, length).to_f, mode] } }
          # (where each field came from: the interpreter's provenance; the
          # file's facts it didn't use become description, Sample::Source)
          facts = found && found[:riff] ? Facts.of_riff(found[:riff]) : nil
          out = { provenance: LoopInfo.provenance(src, why, facts, tags: tags, loop: e.loop) }
          out[:bpm] = e.bpm if e.bpm
          out[:beats] = e.beats if e.beats
          out[:meter] = e.meter if e.meter
          out[:key] = e.key if e.key
          out[:root] = e.root if e.root
          out[:declared_one_shot] = true if e.declared_one_shot
          if e.loop && length
            a, b, mode = scale.([e.loop])[0]
            out[:loop] = [a, b]
            out[:loop_mode] = mode
          elsif e.one_shot == false && length
            out[:loop] = [0.0, length.to_f]
            out[:loop_mode] = :forward
          end
          if length && !e.markers.empty?
            out[:markers] = e.markers.map { |pos, label| [(pos * k).round.clamp(0, length - 1), label] }.uniq(&:first)
          end
          out
        rescue SystemCallError, IOError, ArgumentError
          {}
        end

        # The tail of a one-shot: true if +channels+ hold one hit at the
        # start (at most one onset, within 10 ms of the start) whose last
        # tenth is DECAY_DB quieter than its loudest 10 ms.
        def decays?(channels)
          mix = Numo::DFloat.cast(channels.sum) / channels.length
          n = mix.length
          return false if n < 4800
          win = 480
          frames = n / win
          rms = Numo::NMath.sqrt((mix[0...(frames * win)].reshape(frames, win)**2).mean(axis: 1))
          peak = rms.max
          return false unless peak > 0
          tail = Math.sqrt((mix[(n - n / 10)..]**2).mean)
          return false unless tail <= peak * 10**(DECAY_DB / 20.0)
          on = Onsets.detect(Sample.new([mix]))
          on.length <= 1 && (on.empty? || on[0] < 480)
        end

        # How much quieter (dB) a one-shot's last tenth is than its peak.
        DECAY_DB = -30

        # A Sample of a sample-mode Wavetable's sound, root, and loop.
        def from_wavetable(table, **options)
          raise ArgumentError, 'Only sample-mode wavetables hold samples' unless table.mode == :sample
          root = MB::Sound.tuning.number_of(table.root)
          new(table.frames, root: root, loop: table.loop, sample_rate: table.sample_rate, name: table.name, **options)
        end

        # A level spacing (see #mips) from its tag.
        def saved_mips(text)
          case text
          when Numeric then text.to_f
          when 'false' then false
          when /\A[0-9.]+\z/ then Float(text)
          else text.to_sym
          end
        end

        # Fields whose provenance a saved file's tags give (Sample#save
        # wrote them; Sample.saved_tags read them back).
        SAVED_FIELDS = {
          bpm: 'bpm', beats: 'beats', meter: 'meter', key: 'key', root: 'root', loop: 'loop_start', markers: 'markers', declared_one_shot: 'declared_one_shot',
        }.freeze

        # The Provenance of the settings +info+ (.saved_tags) holds.
        def saved_provenance(info)
          SAVED_FIELDS.select { |f, _| info.key?(f) }.to_h { |f, tag|
            [f, Provenance.new(field: f, via: :saved, fact: "tag.#{TAG_PREFIX}#{tag}", record: 'tags', interpreter: 'Sample.saved_tags', why: 'saved by Sample#save')]
          }.freeze
        end

        # The settings read back from tags written by #save.
        def saved_tags(tags)
          t = tags.each_with_object({}) { |(k, v), h|
            k = k.to_s.downcase
            h[k.delete_prefix(TAG_PREFIX).to_sym] = v if k.start_with?(TAG_PREFIX)
          }
          return {} if t.empty?

          out = {}
          out[:root] = Float(t[:root]) if t[:root]
          out[:loop] = [Float(t[:loop_start]), Float(t[:loop_end])] if t[:loop_start] && t[:loop_end] # absolute
          out[:loop_mode] = t[:loop_mode].to_sym if t[:loop_mode]
          out[:start] = Integer(t[:start]) if t[:start]
          out[:stop] = Integer(t[:stop]) if t[:stop]
          out[:reverse] = t[:reverse] == 'true' if t[:reverse]
          out[:fade_in] = Float(t[:fade_in]) if t[:fade_in]
          out[:fade_out] = Float(t[:fade_out]) if t[:fade_out]
          out[:tune] = Float(t[:tune]) if t[:tune]
          out[:level] = Float(t[:level]) if t[:level]
          out[:bpm] = Float(t[:bpm]) if t[:bpm]
          out[:beats] = t[:beats].to_s =~ /\A\d+\z/ ? Integer(t[:beats].to_s) : Float(t[:beats]) if t[:beats]
          out[:meter] = t[:meter].to_s.split('/').map { |x| Integer(x) } if t[:meter]
          out[:key] = t[:key].to_sym if t[:key]
          out[:markers] = Sample.parse_markers(t[:markers]) if t[:markers] && !t[:markers].to_s.empty?
          out[:declared_one_shot] = true if t[:declared_one_shot].to_s == 'true'
          out[:interpolation] = t[:interpolation].to_sym if t[:interpolation]
          out[:mips] = saved_mips(t[:mips]) if t[:mips]
          out[:scale] = Float(t[:scale]) if t[:scale]
          out[:rate] = Float(t[:rate]) if t[:rate]
          out
        end
      end

      # Methods that make new audio (the others are views of the same
      # audio); bundles save their results as assets.
      EDITS = %i[bits lofi stretch mono].freeze

      # The prefix of the tags #save writes.
      TAG_PREFIX = 'mb_sample_'

      # The audio this sample plays a region of (a Sample::Audio).
      attr_reader :audio

      # The region of the audio, in source samples (#start inclusive, #stop
      # exclusive).
      attr_reader :start, :stop

      # The note number (Float) at which the sample plays at its own speed.
      attr_reader :root

      # The loop as [start, end] source samples (end exclusive), or nil.
      attr_reader :loop_points

      # See LOOP_MODES.
      attr_reader :loop_mode

      # Fade lengths at the region's start and end (source samples), applied
      # while playing (slices fade out over 2 ms so cuts don't click).
      attr_reader :fade_in, :fade_out

      # Semitones added to the pitch, and the linear gain.
      attr_reader :tune, :level

      # The tempo the sample was recorded at (BPM; #bounce sets it), for
      # Durations; nil if unknown.
      attr_reader :bpm

      # A name for listings.
      attr_reader :name

      # The loop's length in beats (an Integer from ACID chunks or tags, or
      # from #bpm and the length when that is within 2% of a whole number;
      # else a Float), or nil without a tempo.
      def beats
        return @beats if @beats && full_region?
        return nil unless @bpm
        b = seconds * @bpm / 60.0
        (b - b.round).abs <= LoopInfo::BEAT_TOLERANCE * b && b.round > 0 ? b.round : b
      end

      # True if the region is the whole audio (#beats from a file's
      # chunks describe the whole file).
      def full_region?
        @start == 0 && @stop == @audio.length
      end

      # The loop's length in bars of #meter (4/4 unless the file says), or
      # nil without #beats.
      def bars
        b = beats
        return nil unless b
        r = b.to_r / meter[0]
        r.denominator == 1 ? r.to_i : r.to_f
      end

      # The meter as [beats per bar, beat note] ([4, 4] unless the file
      # says otherwise).
      def meter
        @meter || [4, 4].freeze
      end

      # The musical key from the file name or tags (a Symbol like :Am,
      # :"F#", :Eb), or nil.
      attr_reader :key

      # Where each setting came from (Provenance::Readers): #provenance
      # (field) is a Provenance (the fact, its chunk or tag and offset, the
      # interpreter, why in words), #why(field) the words.  Description:
      # printers read it, nothing plays from it.
      include Provenance::Readers

      # Where each setting came from, in a word: { bpm: :acid | :tags |
      # :name | :detected, beats: ..., key: :name, markers: :strc | :cue, ... } (the
      # +via+ of each #provenance; empty for samples not read from files).
      def meta_source
        @provenance ? @provenance.transform_values(&:via).compact : Provenance::EMPTY
      end

      # The sample's metadata (a Meta::Value; Meta::Carrier, see
      # Sample::Source): the file's description (its title, comment,
      # author, ... and Ruby text: Meta::Formats), the file's own
      # `:source` with the facts no interpreter used under `fields:` (a
      # loop the file lists that the sample doesn't play, an encoder's
      # name), and anything given with #with_meta or #note (empty when
      # none).  Nothing plays from it: the loop, tempo, root, key, and
      # one-shot call a voice uses, and the file's one-shot declaration
      # #follow obeys, are the Sample's own settings (#loop_points, #bpm,
      # #root, #key, #declared_one_shot?), and where each came from is
      # #provenance (design/notes/metadata.md, the layers).
      def meta
        @meta || Meta::EMPTY
      end

      # A position in a sample (Sample#markers): source samples from the
      # region start in play order, and a label (or nil).
      Marker = Data.define(:position, :label) do
        def to_s = label ? "#{position} #{label.inspect}" : position.to_s
      end

      # The markers inside the region (a loop file's stretch markers, its
      # slice points, else its cue points; Markers given to #with), as
      # Markers with positions from the region start in play order.  They
      # are where `stretch(r, mode: :slice)` cuts and where
      # `stretch(r, mode: :spectral, transients: :markers)` keeps attacks.
      # Which of the two a file gave is `provenance(:markers)` (its +via+
      # and #why); the cue points of a file whose stretch markers are the
      # markers stay description (`meta[:source][:fields]`, facts nothing
      # used).
      def markers
        return [].freeze unless @markers
        @markers.filter_map { |pos, label|
          next unless pos >= @start && pos < @stop
          Marker.new(position: @reversed ? @stop - 1 - pos : pos - @start, label: label)
        }.sort_by(&:position).freeze
      end

      # Markers from their saved text ("pos:label;pos;...").
      def self.parse_markers(text)
        text.to_s.split(';').filter_map { |m|
          pos, label = m.split(':', 2)
          pos =~ /\A\d+\z/ ? [Integer(pos), label&.then { |l| l.gsub('%3B', ';').gsub('%25', '%') }] : nil
        }
      end

      # How voices read this sample unless told otherwise (see #read_as):
      # an interpolation (Wavetable::INTERPOLATIONS; :none is the classic
      # drop-sample read) and a level spacing (Wavetable mips; false for no
      # band-limited levels), each nil for the voice's own (:optimal and
      # band-limited).  The lofi presets read :none without levels.
      attr_reader :interpolation, :mips

      # Named read styles for #read_as: the classic drop-sample read with no
      # band-limited levels (aliasing as it pitches up, like the hardware),
      # or the voice's own clean read.
      READ_STYLES = {
        drop: { interpolation: :none, mips: false }.freeze,
        clean: { interpolation: nil, mips: nil }.freeze,
      }.freeze

      # How this sample was made from another: [parent, method, args,
      # kwargs], or nil for a sample made from audio.
      attr_reader :lineage

      # Creates a Sample from +data+ (see .[]) at +sample_rate+ (48 kHz by
      # default).  +root+ is a Note, note number, or Pitch (C4 by default);
      # +loop+ a Range of positions (see the class description) or nil;
      # +loop_mode+ one of LOOP_MODES (:forward with a loop, else
      # :one_shot).
      def initialize(data, root: 60, loop: nil, loop_mode: nil, start: nil, stop: nil, reverse: false, fade_in: 0, fade_out: 0, tune: 0, level: 1.0,
                     bpm: nil, name: nil, interpolation: nil, mips: nil, sample_rate: 48000, audio: nil, lineage: nil, file: nil,
                     beats: nil, meter: nil, key: nil, markers: nil, declared_one_shot: false, provenance: nil, meta: nil)
        @audio = audio || Audio.new(Sample.channels_of(data), sample_rate)
        @start = Integer(start || 0)
        @stop = Integer(stop || @audio.length)
        unless @start >= 0 && @stop <= @audio.length && @stop > @start
          raise ArgumentError, "A sample's region must lie inside its audio and not be empty (got #{@start}...#{@stop} of #{@audio.length})"
        end

        @root = Sample.note_number(root)
        @bpm = bpm&.to_f
        raise ArgumentError, "bpm: must be a positive number (got #{bpm.inspect})" if @bpm && !(@bpm > 0 && @bpm.finite?)
        @beats = beats.nil? ? nil : (beats.is_a?(Integer) ? beats : beats.to_f)
        raise ArgumentError, "beats: must be positive (got #{beats.inspect})" if @beats && !(@beats > 0)
        @meter = meter.nil? ? nil : meter.map { |m| Integer(m) }.freeze
        raise ArgumentError, "meter: is [beats per bar, beat note] (got #{meter.inspect})" if @meter && !(@meter.length == 2 && @meter.all?(&:positive?))
        @key = key&.to_sym
        unless [true, false, nil].include?(declared_one_shot)
          raise ArgumentError, "declared_one_shot: is true or false (got #{declared_one_shot.inspect})"
        end
        @declared_one_shot = declared_one_shot == true
        @markers = markers.nil? ? nil : Sample.marker_list(markers)
        @provenance = provenance.nil? || provenance.empty? ? nil : provenance.freeze
        @meta = meta.nil? || meta.empty? ? nil : Meta::Value.of(meta)
        @loop_points = loop.nil? ? nil : Sample.loop_points(loop, self)
        @loop_mode = (loop_mode || (@loop_points ? :forward : :one_shot)).to_sym
        raise ArgumentError, "Unknown loop mode #{@loop_mode.inspect} (#{LOOP_MODES.join(', ')})" unless LOOP_MODES.include?(@loop_mode)
        if [:forward, :ping_pong, :release].include?(@loop_mode) && @loop_points.nil?
          raise ArgumentError, "Loop mode #{@loop_mode.inspect} needs a loop (looped(range, mode: #{@loop_mode.inspect}))"
        end

        @reversed = !!reverse
        @fade_in = fade_in.to_f
        @fade_out = fade_out.to_f
        @tune = tune.to_f
        @level = level.to_f
        @name = name
        @interpolation = interpolation&.to_sym
        if @interpolation && !Wavetable::INTERPOLATIONS.key?(@interpolation)
          raise ArgumentError, "Unknown interpolation #{interpolation.inspect} (#{Wavetable::INTERPOLATIONS.keys.join(', ')}, or nil for the voice's)"
        end
        @mips = mips.is_a?(String) ? mips.to_sym : mips
        @lineage = lineage
        @file = file
        freeze
      end

      # The channels of +data+ as an Array of 1D arrays.
      def self.channels_of(data)
        case data
        when Numo::NArray
          case data.ndim
          when 1 then [data]
          when 2 then Array.new(data.shape[0]) { |c| data[c, true] }
          else raise ArgumentError, 'Sample data must be 1D (mono) or 2D (a row per channel)'
          end
        when Array
          if data.all? { |d| d.is_a?(Numo::NArray) }
            data
          elsif data.all?(Numeric)
            [Numo::SFloat.cast(data)]
          else
            raise ArgumentError, 'Give sample data as an NArray, an Array of NArrays (channels), or an Array of numbers'
          end
        else
          raise ArgumentError, "Cannot make a sample from #{data.class} (give a file name, NArray, Array, or Wavetable)"
        end
      end

      # Absolute markers [[position, label], ...] from +markers+ (pairs,
      # positions, or Markers), frozen and sorted.
      def self.marker_list(markers)
        markers.map { |m|
          case m
          when Marker then [m.position, m.label]
          when Array then [m[0], m[1]&.to_s]
          when Numeric then [m, nil]
          else raise ArgumentError, "Markers are positions or [position, label] pairs (got #{m.inspect})"
          end
        }.map { |p, l| [Integer(p.round), l&.freeze].freeze }.sort_by(&:first).freeze
      end

      # The note number of +root+ (a Note, Pitch, or number).
      def self.note_number(root)
        case root
        when Note then root.detune == 0 ? root.number.to_f : root.detuned_number.to_f
        when Pitch then MB::Sound.tuning.number_of(root.frequency).to_f
        when Numeric then root.to_f
        else raise ArgumentError, "A sample's root is a Note, Pitch, or note number (got #{root.inspect})"
        end
      end

      # Loop points [start, end] (absolute source samples) for +range+
      # (positions relative to the region of +sample+; Integers samples,
      # Floats seconds, Lengths) or an Array of absolute points.
      def self.loop_points(range, sample)
        return range.map(&:to_f).freeze if range.is_a?(Array) && range.length == 2
        raise ArgumentError, "A loop is a Range of positions (got #{range.inspect})" unless range.is_a?(Range)

        a = range.begin.nil? ? sample.start.to_f : sample.start + sample.position(range.begin)
        b = range.end.nil? ? sample.stop.to_f : sample.start + sample.position(range.end) + (range.exclude_end? || range.end.nil? ? 0 : 1)
        unless a >= sample.start && b <= sample.stop && b > a
          # (fixes-21: a persona read "relative positions" as fractions and
          # got no length to compare with)
          raise ArgumentError, "The loop must be inside the sample and not empty (got #{range.inspect}: positions from the region's start, " \
                               "Floats seconds, Integers samples, or Lengths; this one is #{format('%.3f', sample.seconds)} s, #{sample.length} samples)"
        end
        [a.to_f, b.to_f].freeze
      end

      # +x+ (an Integer of samples, other numbers seconds, a Length, or a
      # Duration at #bpm) as a number of source samples.
      def position(x)
        case x
        when Integer then x
        when Numeric then x * sample_rate
        when Length then Length.samples(x, sample_rate: sample_rate, transport: transport)
        else raise ArgumentError, "Expected a position (samples as an Integer, seconds, a Length, or a Duration; got #{x.inspect})"
        end
      end

      # The Transport Durations are counted at: the sample's #bpm, else the
      # session's.
      def transport
        @bpm ? Sequence::Transport.new(bpm: @bpm) : Sequence.current_transport
      end

      def sample_rate
        @audio.sample_rate
      end

      # The region's length in samples.
      def length
        @stop - @start
      end
      alias size length

      # The region's length in seconds.
      def seconds
        length / sample_rate
      end
      alias duration seconds

      def channel_count
        @audio.channels.length
      end

      def mono?
        channel_count == 1
      end

      # True if it plays backwards.
      def reversed?
        @reversed
      end

      # True if it has loop points.
      def looped?
        !@loop_points.nil?
      end

      # True if it loops forward over its whole region (a loop file, or
      # #looped with no range): what plays after its end is its start.
      def whole_loop?
        @loop_mode == :forward && !@loop_points.nil? && @loop_points[0] <= @start && @loop_points[1] >= @stop
      end

      # True if a synth voice stays busy until the sample ends (see
      # LOOP_MODES).
      def one_shot?
        @loop_mode == :one_shot
      end

      # True if the file this sample was read from declares itself a
      # one-shot in its loop info (Sample::LoopInfo's +declared_one_shot+;
      # `Sample[data, declared_one_shot: true]` and #with set it too):
      # such a sample is never stretched by #follow unless told to; it
      # plays as recorded.  A setting of the Sample like #bpm and #beats:
      # views and edits keep it, and #save writes it (a tag), so graph
      # documents that bundle the sample play the same.  Not #one_shot?
      # (how a voice plays the sample; LoopInfo's wider call from names,
      # lengths, and decays sets that).  Where the declaration came from
      # is `provenance(:declared_one_shot)`, which nothing plays from.
      def declared_one_shot?
        @declared_one_shot
      end

      # A copy with +changes+ (any of #initialize's keywords: root, loop,
      # loop_mode, start, stop, reverse, fade_in, fade_out, tune, level,
      # bpm, name, interpolation, mips) sharing the audio.
      def with(**changes)
        changes = { lineage: [self, :with, [], changes.dup].freeze, **changes } unless changes.key?(:lineage)
        mode = @loop_mode
        if changes.key?(:loop) && !changes.key?(:loop_mode)
          looping = %i[forward ping_pong release]
          if changes[:loop].nil?
            mode = :one_shot if looping.include?(mode)
          elsif !looping.include?(mode)
            mode = :forward
          end
        end
        kw = {
          root: @root, loop: @loop_points, loop_mode: mode, start: @start, stop: @stop,
          reverse: @reversed, fade_in: @fade_in, fade_out: @fade_out, tune: @tune, level: @level, bpm: @bpm, name: @name,
          interpolation: @interpolation, mips: @mips, audio: @audio, lineage: @lineage,
          beats: @beats, meter: @meter, key: @key, markers: @markers, declared_one_shot: @declared_one_shot, provenance: @provenance, meta: @meta,
        }
        Sample.new(nil, **kw.merge(changes))
      end

      # The region's audio for channel +c+ in play order (reversed if
      # #reversed?), scaled by #level, as a new SFloat: one channel at a
      # time (`data(1)` is a stereo sample's right; #channels has them all).
      def data(c = 0)
        d = @audio.channels[c % channel_count][@start...@stop]
        d = d.reverse if @reversed
        d = d * @level if @level != 1
        d.dup
      end

      # The region's audio as an Array of SFloats, one per channel (see
      # #data).
      def to_a
        Array.new(channel_count) { |c| data(c) }
      end
      alias channels to_a

      # The peak level of the region (all channels, after #level).
      def peak
        to_a.map { |d| d.abs.max.to_f }.max
      end

      # The part of the region from +range+'s begin to its end (positions
      # relative to the region start; see the class description).  Also
      # `sample[a...b]` with Integer samples.
      def trim(range)
        raise ArgumentError, "Trim takes a Range of positions (got #{range.inspect})" unless range.is_a?(Range)
        a = range.begin.nil? ? 0 : position(range.begin).round
        b = range.end.nil? ? length : position(range.end).round + (range.exclude_end? || range.end.nil? ? 0 : 1)
        a = a.clamp(0, length)
        b = b.clamp(0, length)
        raise ArgumentError, "The trimmed sample would be empty (#{range.inspect} of #{length} samples)" unless b > a
        if @reversed
          a, b = length - b, length - a
        end
        view(:trim, [range], start: @start + a, stop: @start + b, loop: clip_loop(@start + a, @start + b))
      end

      # Integer ranges trim (see #trim).
      def [](range)
        trim(range)
      end

      # The sample starting +offset+ into its region (a tracker's 9xx sample
      # offset), e.g. `rec.at(7.n16)`.
      def at(offset)
        o = position(offset).round
        raise ArgumentError, "The offset #{offset.inspect} is past the end of the sample" unless o >= 0 && o < length
        r = @reversed ? (@start...(@stop - o)) : ((@start + o)...@stop)
        view(:at, [offset], start: r.begin, stop: r.end, loop: clip_loop(r.begin, r.end))
      end

      # The sample backwards.  Alias #rev.
      def reverse
        view(:reverse, [], reverse: !@reversed)
      end
      alias rev reverse

      # The sample looping over +range+ (positions from the start of the
      # sample's region: Floats are seconds, Integers samples, or Lengths
      # like 2.n16; not fractions of the sample; the whole region if nil)
      # in +mode+ (:forward, :ping_pong, or :release, which loops while
      # the note is held).
      #
      #     rec.looped(0.25..0.5)                  # from 0.25 s to 0.5 s
      #     rec.looped(1.n8..3.n8, mode: :ping_pong)
      def looped(range = nil, mode: :forward)
        mode = mode.to_sym
        raise ArgumentError, "Loop modes are :forward, :ping_pong, and :release (got #{mode.inspect})" unless [:forward, :ping_pong, :release].include?(mode)
        points = Sample.loop_points(range || (0...length), self)
        args = range ? [range] : []
        view(:looped, args, { mode: mode }, loop: points, loop_mode: mode)
      end

      # The sample without a loop, playing to its end whatever the gate
      # does.
      def one_shot
        view(:one_shot, [], loop: nil, loop_mode: :one_shot)
      end

      # Fades over +in+ at the start and +out+ at the end of the region (in
      # play order), applied while playing.
      def fade(in: 0, out: 0)
        i = binding.local_variable_get(:in)
        view(:fade, [], { in: i, out: out }.reject { |_, v| v == 0 }, fade_in: position(i).to_f, fade_out: position(out).to_f)
      end

      # The sample +gain+ times louder (a number or Decibels: `gain(-6.db)`).
      def gain(gain)
        view(:gain, [gain], level: @level * gain.to_f)
      end

      # The sample scaled so its peak is +peak+ (1.0, or e.g. -1.db).
      def normalize(peak = 1.0)
        p = self.peak
        raise ArgumentError, 'Cannot normalize a silent sample' unless p > 0
        view(:normalize, peak == 1.0 ? [] : [peak], level: @level * peak.to_f / p)
      end

      # The sample +semitones+ higher (an Interval or a number; added to
      # #tune).
      def transpose(semitones)
        view(:transpose, [semitones], tune: @tune + Interval.semitones(semitones).to_f)
      end

      # Plays as a voice of a synth: see Sampler::Instrument#play (one
      # region over every key, tracking the keyboard from #root).
      #
      #     synth(midi) { |v| piano.play(v) * v.env(0.002, 0.3, 0.8, 0.4) }
      def play(source = nil, **options)
        to_instrument.play(source, **options)
      end

      # A Sampler::Instrument playing this sample on every key (keytrack 1),
      # or as given by +region+ options (see Sampler::Instrument#region),
      # each note to the end of the sample whatever the key does (a
      # one-shot; #instrument ends notes at their note-offs).
      def to_instrument(**region)
        s = self
        Sampler::Instrument.new { |i| i.region(s, **region) }
      end

      # How long the sample fades out after a note-off on #instrument
      # (seconds): 50 ms, a sampler's usual short release (ux-friction-11;
      # the maintainer, 2026-12-09: "Release on note off by default, option
      # for one-shot").
      KEY_RELEASE = 0.05

      # The sample on the keys: a Sampler::Instrument playing it on every
      # key, at its own pitch on its #root (C4 unless given) and moved by
      # the key from there (+region+ options as for
      # Sampler::Instrument#region).  A track given it plays clips on it
      # and can be armed (ux-friction-10: the maintainer's `z.sampler`,
      # `sampler(z)`, `track :q, z` then `arm :q`, wanting a recording on
      # the keys).
      #
      # A note plays the sample until its note-off, then fades out over
      # +release+ (KEY_RELEASE unless given: seconds, or a Length) and
      # ends; while the key is held the sample plays exactly as recorded.
      # With +one_shot+ true each note plays the sample to its end whatever
      # the key does (#to_instrument; what #sampler with a clip and
      # `sampler(clip, sample)` play).  Prints as written
      # (`Sample[...].instrument(one_shot: true)`).
      #
      #     rec = Sample['take.flac']
      #     track :keys, rec.instrument      # then arm :keys, or bg :keys, seq(C4, G4, C5).n4.loop
      #     track :back, rec.reverse.instrument(release: 0.3)
      #     track :hits, rec.instrument(one_shot: true)
      def instrument(one_shot: false, release: nil, **region)
        raise ArgumentError, "one_shot: is true or false (got #{one_shot.inspect})" unless [true, false].include?(one_shot)
        if one_shot && !release.nil?
          raise ArgumentError, 'release: is for notes that end at their note-off; one_shot: true plays each note to the end of the sample'
        end

        kw = {}
        kw[:one_shot] = true if one_shot
        kw[:release] = release unless release.nil?
        kw.merge!(region)
        lineage = [self, :instrument, [], kw.freeze].freeze
        s = self
        return Sampler::Instrument.new(lineage: lineage) { |i| i.region(s, **region) } if one_shot

        seconds = release.nil? ? KEY_RELEASE : Length.seconds(release).to_f
        raise ArgumentError, "release: is a length of 0 or more (got #{release.inspect})" unless seconds.finite? && seconds >= 0

        # (the level is exactly 1 until the note-off, so a held note plays
        # the samples #to_instrument plays, bit for bit; no velocity scaling)
        envelope = { segments: [[1, 0], [0, seconds]], release_at: 1, sensitivity: nil }
        Sampler::Instrument.new(envelope: envelope, lineage: lineage) { |i| i.region(s, **region) }
      end

      # A synth playing MIDI +source+ (a clip, stream, file, live MIDI) on
      # the sample, each note playing it to its end (#to_instrument, as
      # `sampler(clip, sample)` and Slices#sampler do: the classic chop);
      # `sample.instrument.sampler(clip)` ends notes at their note-offs.
      # Without a source, the #instrument itself (what `track :x,
      # sample.sampler` plays on the keys).
      #
      #     bg :rec, rec.sampler(seq(C4, E4, G4).n4.loop, voices: 4)
      def sampler(source = nil, **options, &block)
        if source.nil?
          raise ArgumentError, 'sample.sampler without a source takes no options (sample.sampler(clip, voices: 4) plays a clip)' unless options.empty? && block.nil?
          return instrument
        end
        to_instrument.sampler(source, **options, &block)
      end

      # A graph node playing the sample once from its start (then ending),
      # e.g. `play kick.node` or `kick.node.reverb(:room)`.  Alias #to_node.
      # With +follow+ (true, :stretch, or :resample) a loop following the
      # session tempo instead (see #follow).
      def node(follow: nil, **options)
        return follow(follow == true ? :stretch : follow, **options) if follow
        to_instrument(keytrack: 0).node(**options)
      end
      alias to_node node

      # The sample as a loop that follows the session tempo (a
      # GraphNode::LoopPlayer per channel; a Channels bundle for stereo):
      # its #beats fill the same span of the timeline at any tempo, lined up
      # with bar 1 (+align+ :timeline) or the launch (:launch), staying on
      # the bar through tempo changes.  +mode+ :stretch keeps the pitch
      # (stretched offline per tempo with +stretch+, a stretch mode or a
      # Hash of #stretch options; :auto by default: :slice for percussive
      # loops and :spectral for tonal ones, as #material says; :none for
      # files that declare themselves one-shots, #declared_one_shot?:
      # they play as recorded from each loop start, see #stretch);
      # :resample speeds the sample up and down (pitch follows, like a
      # varispeed).  Needs a tempo (#bpm: from the file, a name,
      # `Sample[path, bpm: 98]`, or `detect: true`).  The slice stretch
      # cuts at the sample's #markers (a loop file's stretch markers) when
      # it has them.
      #
      #     brk = Sample['Funk/break_98bpm.wav']
      #     bg :brk, brk.follow                     # stays in time at the session's tempo (drums: slices)
      #     bg :pad, pad.follow                     # tonal: the phase vocoder keeps notes whole
      #     bg :pad, pad.follow(stretch: :slice)    # say which
      #     bg :pad, pad.follow(stretch: { mode: :spectral, transients: :markers })  # the vocoder, attacks at the markers
      #     bg :pad, pad.follow(stretch: { mode: :spectral, lock: :peaks })  # plain vocoder phases, not the waveform lock (restretches in about half the time)
      #     bg :pad, pad.follow(stretch: { mode: :spectral, interim: :coarse })  # live tempo changes: a quick vocoder stretch first (by default the old stretch re-timed, pitch kept, until the new one is made)
      #     bg :hit, hit.follow(stretch: :none)     # as recorded, once per loop length
      #     bg :vinyl, brk.follow(:resample)         # pitch follows the tempo
      #     bpm 128                                  # every follower restretches (live: on a worker, see LoopPlayer::Restretch)
      #     bg :pad, pad.follow(stretch: { mode: :spectral, live: true })   # the vocoder runs as it plays: any tempo, nothing restretched
      #
      # +clock:+ plays it on a clock instead of the session tempo (see
      # #clocked).
      def follow(mode = :stretch, stretch: :auto, align: :timeline, clock: nil)
        mode = { true => :stretch, resample: :resample, varispeed: :resample, stretch: :stretch }.fetch(mode) {
          raise ArgumentError, "follow takes :stretch (pitch kept) or :resample (pitch follows) (got #{mode.inspect})"
        }
        reason = nil
        if stretch == :auto && mode == :stretch && @declared_one_shot
          stretch = :none
          reason = 'none: a one-shot by its file\'s loop info plays as recorded'
        elsif stretch == :auto
          m = mode == :stretch ? material : nil
          stretch = m&.kind == :tonal ? :spectral : :slice
          reason = m&.stretch_reason(stretch)
          marks = stretch == :slice ? markers.count { |k| k.position > 0 } : 0
          reason = "#{reason}, at #{marks} markers" if reason && marks > 0
        else
          reason = 'stretch: given'
        end
        opts = stretch.is_a?(Hash) ? stretch : { mode: stretch }
        clock = Sequence::Clocked.check_name(clock) if clock.is_a?(Symbol)
        # (live: one vocoder stream for every channel's player)
        stream = mode == :stretch && opts[:live] ? spectral_stream(**opts.except(:live)) : nil
        nodes = Array.new(channel_count) { |c| GraphNode::LoopPlayer.new(self, channel: c, mode: mode, stretch: opts, align: align, reason: reason, clock: clock, stream: stream) }
        nodes.length == 1 ? nodes[0] : GraphNode::Channels.new(nodes)
      end

      # The phase vocoder following this sample as a loop, live (a
      # Spectral::Stream, what `follow(stretch: { mode: :spectral, live:
      # true })` plays through): +window+, +overlap+, +shape+, +link+,
      # and +transients+ (true, false, or an amount) as #stretch takes
      # them.
      def spectral_stream(mode: :spectral, window: nil, overlap: Spectral::OVERLAP, shape: :hann, link: true, transients: true, noise: nil, seed: 0, **others)
        unless others.empty? && Spectral::MODE_ALIASES.fetch(mode.to_sym, mode.to_sym) == :spectral && (transients == true || transients == false || (transients.is_a?(Numeric) && transients >= 0 && transients <= 1))
          raise ArgumentError, 'live: follows with the phase vocoder (mode: :spectral, with window:, overlap:, shape:, link:, noise:, seed:, and transients: true, false, or an amount)'
        end
        transients = false if transients == 0
        n = position(window.nil? ? Spectral::WINDOW.samples : window).round
        n += 1 if n.odd?
        Spectral::Stream.new(to_a, onsets: transients ? onsets(wrap: true) : nil, window: n, overlap: overlap, shape: shape, link: link, span: transients == true ? 1.0 : (transients || 0).to_f, noise: noise == true ? 1 : (noise == false ? 0 : noise), seed: seed)
      end

      # What kind of sound this is, for choosing a stretch (Sample#follow's
      # default): :percussive (drums: the slice stretch keeps every hit
      # exact) or :tonal (notes and pads: the phase vocoder keeps notes
      # whole, where slices can cut a note at a soft onset).  A Material
      # with +kind+, +flatness+, and +why+ in words.  Name words decide
      # first (MATERIAL_WORDS; drum, kick, hat, perc, break... or pad,
      # arp, chord, bass, keys, vocal...), else the spectral flatness of
      # the region (energy-weighted mean over 2048-sample Hann frames,
      # 100 Hz-10 kHz): noise-like hats and snares make drum loops flat
      # (a 909 groove 0.12, an 808 groove 0.15), notes and chords don't
      # (saw arps, pads, basses under 0.001; a filtered noise pad 0.019);
      # PERCUSSIVE_FLATNESS (0.04) splits them.  Loops of pitched drums
      # only (an 808 kick alone measures 0.001) read as tonal: the
      # spectral stretch keeps their transients too.  Cached per audio.
      # Loop packs often run words together ("Deepbass 04",
      # "Clubhats", "Bigbeat"): when no whole word matches, a name word
      # that ends with a list word of COMPOUND_WORD_MIN letters or more
      # decides ("name 'bass' in 'deepbass'").
      def material
        words = (@name || '').to_s.gsub(/([a-z])([A-Z])/, '\\1 \\2').downcase.split(/[^a-z]+/)
        MATERIAL_WORDS.each do |kind, list|
          w = words.find { |x| list.include?(x) }
          return Material.new(kind: kind, flatness: nil, why: "name '#{w}'") if w
        end
        MATERIAL_WORDS.each do |kind, list|
          list.each do |part|
            next if part.length < COMPOUND_WORD_MIN
            w = words.find { |x| x.length > part.length && x.end_with?(part) }
            return Material.new(kind: kind, flatness: nil, why: "name '#{part}' in '#{w}'") if w
          end
        end
        f = @audio.edit([:flatness, @start, @stop]) { Sample.flatness(mono_mix, sample_rate) }
        kind = f >= PERCUSSIVE_FLATNESS ? :percussive : :tonal
        Material.new(kind: kind, flatness: f, why: "#{kind}, spectral flatness #{format('%.3f', f)}")
      end

      # What #material found.
      Material = Data.define(:kind, :flatness, :why) do
        # The printed reason #follow gives its LoopPlayer for choosing
        # +stretch+ ("spectral: name 'pad'"): the only place the material's
        # why is read (the metadata guard allows this printer, not #follow).
        def stretch_reason(stretch) = "#{stretch}: #{why}"
      end

      # Name words for #material (percussive words first).
      MATERIAL_WORDS = {
        percussive: %w[drum drums drm beat beats break breaks breakbeat breakbeats perc percs percussion kick kicks snare snares hat hats hihat hihats cymbal ride top tops shaker tamb conga congas bongo bongos],
        tonal: %w[pad pads arp arps chord chords keys piano rhodes organ synth synths lead leads melody melodic bass basses vocal vocals vox guitar gtr string strings brass horn horns bell bells pluck plucks choir],
      }.freeze

      # The shortest list word #material looks for at the end of a
      # compound name word ("bass" in "deepbass"; shorter ones like "hat"
      # or "arp" would match inside ordinary words).
      COMPOUND_WORD_MIN = 4

      # #material's flatness split (see there).
      PERCUSSIVE_FLATNESS = 0.04

      # The energy-weighted mean spectral flatness of +x+ (see #material).
      def self.flatness(x, sample_rate = 48000)
        x = Numo::DFloat.cast(x)
        n = 2048
        hop = 1024
        w = 0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(n).seq * (2 * Math::PI / n))
        lo = (100 * n / sample_rate.to_f).ceil
        hi = [(10000 * n / sample_rate.to_f).floor, n / 2].min
        fl = []
        en = []
        k = 0
        while k + n <= x.length
          p = (Numo::Pocketfft.rfft(x[k...(k + n)] * w).abs**2)[lo..hi] + 1e-20
          fl << Math.exp(Numo::NMath.log(p).mean) / p.mean
          en << p.sum
          k += hop
        end
        return 0.0 if en.empty?
        en = Numo::DFloat.cast(en)
        fl = Numo::DFloat.cast(fl)
        keep = en > en.max * 1e-3
        ((fl[keep] * en[keep]).sum / en[keep].sum).to_f
      end

      # A granular cloud of this sample: a stereo Channels bundle of a
      # GraphNode::Grains (see design/notes/granular.md).  Every option is a
      # number or a node (knobs too), read per sample; each grain keeps the
      # values of its onset:
      # - density: grains per second (20; a Pitch, or a Duration for one
      #   grain per note length at the current tempo)
      # - jitter: 0 regular onsets (a buzz at the density) to 1 (default)
      #   Poisson onsets, the classic cloud
      # - size: grain length (100 ms; seconds, a Length, or a node)
      # - position: grain centers as a 0..1 fraction of the sample (or a
      #   Length); a number freezes (`position: 0.42`), a node scrubs
      # - scan: a playhead added to position, moving at +scan+ times the
      #   sample's own speed and wrapping (0.25 = a 4x granular stretch);
      #   1 when no position is given (plays through, looping), else 0
      # - spread: ± random position (0..1 of the sample, or a Length)
      # - pitch: semitones (an Interval or number), or an Array of them to
      #   pick from at random per grain (`[0, 12, 19]`); pitch_spread: ±
      #   random semitones
      # - pan_spread: 0 (center) to 1 (each grain anywhere left to right;
      #   0.5 by default)
      # - reverse: the chance a grain plays backwards (0..1, or true)
      # - window: :hann (default), :triangle, :tukey, :gauss, :blackman,
      #   :rect, :expodec (percussive), :rexpodec, a Proc of 0..1, or an
      #   Array (Granular::WINDOWS)
      # - normalize: (true) scale grains by 1 / sqrt(overlap) so dense
      #   clouds keep the sample's level
      # - max_grains: (32; 16 through Notes#grains) the most grains at once (more onsets are
      #   skipped: a fixed worst-case cost)
      # - seed: the grains' random seed (MB::Sound.next_seed by default)
      # - read: :clean or :drop (lofi drop-sample reads), or
      #   interpolation:/mips: as for #read_as; default the sample's own
      # - freq:, trigger: (Notes#grains sets them) key tracking against
      #   #root and note-ons restarting the playhead
      #
      #     bg :drone, bowl.grains(position: 0.42, size: 120.ms, density: 30, spread: 0.02)
      #     bg :rain, rain.grains(scan: 0.25, size: 60.ms, density: 80, pitch_spread: 3, reverse: 0.3)
      #     bg :spray, pad.grains(pitch: [0, 12, 19], window: :expodec, density: 60)
      def grains(read: nil, **options)
        s = read.nil? ? self : read_as(read)
        g = GraphNode::Grains.new(s, **options)
        GraphNode::Channels.new(g.outputs)
      end
      alias granular grains
      alias cloud grains

      # Slices of the region (a Sample::Slices): +count+ equal slices, or at
      # +at+ (an Array of positions from the region start), or at detected
      # transients with `slices(:onsets)` (see Sample::Onsets; +threshold+
      # and +min_gap+ tune the detector).  Each slice fades out over +fade+
      # (2 ms) so cuts don't click.
      #
      #     brk = rec.slices(16)
      #     brk = rec.slices(at: [0, 2.n16, 7.n16, 12.n16])
      #     brk = rec.slices(:onsets)
      def slices(count = nil, at: nil, fade: Slices::DEFAULT_FADE, **onsets)
        Slices.build(self, count, at: at, fade: fade, **onsets)
      end
      alias slice slices
      alias chops slices

      # The transient times (source samples from the region start) found by
      # Sample::Onsets.
      def onsets(**options)
        Onsets.detect(self, **options)
      end

      # The sample reduced to +bits+ (rounded to 2^(bits-1) steps).
      def bits(bits)
        edit(:bits, [bits]) { |d| Lofi.bits(d, bits) }
      end

      # The sample through a classic sampler's converters (see Sample::Lofi):
      # a preset (:s950, :sp1200, :mpc60) or a +rate+ in Hz (first, or as
      # rate:), +bits+, and an output +filter+ (Hz, or nil).  Each preset
      # also says how voices read it (its read: setting): :mpc60, the
      # cleanest, reads clean; :s950 and :sp1200 read drop-sample with no
      # band-limited levels, like the hardware (aliasing as notes pitch
      # up).  +read+ (:clean, :drop, or a Hash as for #read_as) says
      # otherwise.
      #
      #     brk = rec.lofi(:mpc60).slices(16)              # 12-bit grit, read clean
      #     rec.lofi(rate: 18_900, bits: 12)               # your own rate and bits
      #     rec.lofi(18_900, bits: 12)                     # the same (printed as rate:)
      #     brk = rec.lofi(:sp1200).slices(16)             # dirty: drop-sample reads
      #     pad = rec.lofi(:s950, read: :clean)            # the converter, read clean
      #     hat = rec.lofi(:mpc60, read: :drop)            # the MPC60 read like an S950
      def lofi(preset = nil, read: nil, **options)
        # (a number first is the rate, as the doc reads; fixes-21: it raised
        # NoMethodError to_sym deep inside)
        if preset.is_a?(Numeric) || preset.is_a?(Pitch)
          raise ArgumentError, "lofi: a rate first and rate: #{options[:rate].inspect} too; give one" if options.key?(:rate)
          options = { rate: Lofi.rate_hz(preset), **options }
          preset = nil
        end
        settings = Lofi.settings(preset, **options)
        args = preset ? [preset] : []
        style = read.nil? && preset ? Lofi.preset_settings(preset.to_sym)[:read] : read
        kwargs = read.nil? ? options : options.merge(read: read)
        edit(:lofi, args, kwargs, read: read_settings(style)) { |d| Lofi.process(d, sample_rate: sample_rate, **settings) }
      end

      # The same sample read by voices as +style+ says unless the voice is
      # told otherwise: :drop (interpolation :none, no band-limited levels:
      # the classic sampler read, aliasing as it pitches up) or :clean (the
      # voice's own read: :optimal, band-limited), with +interpolation+
      # (Wavetable::INTERPOLATIONS, or nil) and +mips+ (a level spacing,
      # false, or nil) changed.  A view (no new audio).
      #
      #     rec.lofi(:sp1200).read_as(:clean)            # the converter without the aliasing read
      #     kick.read_as(:drop)                          # a clean sample read like an S950
      #     pad.read_as(interpolation: :cubic, mips: false)
      def read_as(style = nil, **changes)
        bad = changes.keys - [:interpolation, :mips]
        raise ArgumentError, "read_as takes a style (#{READ_STYLES.keys.join(', ')}) and interpolation:/mips: (got #{bad.inspect})" unless bad.empty?
        view(:read_as, style.nil? ? [] : [style], changes, **read_settings(style).merge(changes))
      end

      # The sample stretched to +ratio+ times its length at the same pitch,
      # S950-style cyclic timestretch: cycles of about +cycle+ (25 ms)
      # taken from the input in step and repeated or skipped, each
      # crossfading into the next over +crossfade+ (3 ms; raised-cosine
      # fades, equal-gain where the two sides match and equal-power where
      # they don't, Lofi.crossfade_gains; 0 for hard cuts).  +fit+
      # (Lofi::FITS) :auto, the default, fits each cycle to the sound: a
      # whole number of its local periods (autocorrelation, followed from
      # cycle to cycle so the count doesn't jump), each splice where the
      # sound matches what would have followed (the S950's "cycle
      # fudging"), so tones keep their pitch and breaks get smaller seams.
      #
      # :fixed is the plain cyclic stretch: cycles of exactly +cycle+, cut
      # anywhere (crossfaded like :auto's; `crossfade: 0` for the raw
      # splices); short cycles buzz at 1 / cycle (metallic), long ones
      # stutter, and tones whose period doesn't divide the cycle retune (a
      # 55 Hz bass at 2x with 30 ms cycles sounds about an octave low; see
      # Lofi::FITS).  Every channel cuts in the same places.
      #
      # +mode+ :spectral (aliases :pv, :vocoder) is a phase vocoder with
      # identity phase locking (each peak's neighbors keep its phase): Hann windows of +window+
      # (4096 samples) with +overlap+ (4) frames per window, every channel
      # rotated by the phases of their mix (a steady stereo image), and
      # with +transients+ (true) each detected onset (Sample::Onsets)
      # landing at +ratio+ times its time with its attack unstretched (the
      # decay between hits drawn out) and the phases of its rising bins
      # reset, so attacks stay sharp and breaks keep their groove; best on
      # pads, chords, voices, basses (pitch is kept exactly), and breaks.
      #
      # +transients+ also takes the positions itself, instead of
      # detecting them: :markers (the sample's #markers, a loop file's
      # stretch markers when it has them; detected onsets when the sample has
      # none), or a list of positions as +slices:+ takes them (samples,
      # Lengths, Durations at #bpm, Markers; from the region start in play
      # order).  A position without an attack in the audio still lands on
      # its stretched time with the sound around it unstretched (half a
      # window either side), the stretch between positions making up for
      # it; false leaves every position to the plain vocoder.  +confirm+
      # (true: within TRANSIENT_REACH, 15 ms; or a length) keeps only
      # the given positions (and the region's start) that have a detected
      # onset that near, each moved onto its onset: markers set by a
      # grid sit a few ms before their hits or on sound with no attack
      # (a held pad's grid markers then leave the plain vocoder).  With
      # mode: :slice, +confirm+ does the same for +slices+ (the markers
      # or positions given): cuts only at attacks, so a marker inside a
      # hit's decay does not cut the hit in two.  It is the same test as
      # `slices: :transients` makes by default (a detected onset with a
      # marker within TRANSIENT_REACH), which also cuts at the onsets no
      # marker stands for.
      #
      # :paul (:paulstretch) is long windows with random phases: windows of
      # +window+ (0.25 s), +overlap+ (4; 2 gives half as many phase
      # changes per second, so each partial spreads over half the
      # bandwidth, less chorus), every phase random (from +seed+, 0 by
      # default, so the same stretch gives the same audio): glacial washes
      # at extreme ratios (8x to 1000x); +transients+ (false for :paul)
      # keeps the attack bins at onsets unrandomized.
      #
      # The two are one algorithm: +randomize+ (0..1; 0 for :spectral, 1
      # for :paul) adds up to ± randomize × π of random phase to every bin
      # each frame, from the locked vocoder (0) through a smeared, diffuse
      # vocoder to fully random phases (1); the modes only choose the defaults
      # (window, randomize, transients).
      #
      # +transients+ also takes an amount from 0 to 1: how much of the
      # sound around each detected onset stays unstretched (1 is true: a window
      # and a hop before the attack, half a window after; 0 is false).
      # Less leaves more of the sound to share the stretch evenly: at
      # long ratios, where full spans can hold half the input and the
      # rest is stretched half again as far, the stretch is less
      # rhythmic and less buzzy (`pad.stretch(8, mode: :spectral,
      # transients: 0.25, randomize: 0.3)`).  For a long stretch that
      # keeps its hits, random phases in the vocoder's window:
      # `brk.stretch(8, mode: :spectral, randomize: 1)` (0.6 for less of
      # the wash); `mode: :paul, transients: true` does it in :paul's
      # quarter-second window, for hits further apart than that.
      #
      # +noise+ (0..1) keeps noise noise: at long ratios the vocoder
      # holds every bin as a steady partial on its grid of sample rate /
      # +window+ Hz, so whatever is not a partial (breath, hiss, a
      # cymbal, a shaker) turns into a buzz that repeats once a window
      # (4096 samples: 11.7 times a second).  With +noise+ the bins that
      # belong to no clear partial (their region's peak less than 8 to
      # 16 dB above its surroundings: Spectral::Vocoder#noisiness) get
      # random phases every frame (from +seed+), up to +noise+ × ±π,
      # their level kept; partials and attacks stay as they are.  By
      # default it follows the ratio (Spectral.noise_for): 0 up to 1.5x
      # (the plain vocoder: drums a little slower are what they were),
      # rising to 1 at 2x and beyond; `noise: 0` turns it off, `noise: 1`
      # on at any ratio.
      #
      # +link+ (true) gives every channel
      # the same random phases (the image keeps its level panning); false
      # draws them per channel (a wider,
      # decorrelated stereo image; a mono sample stays mono).  +shape+
      # (Spectral::SHAPES) is the window: :hann, or :paul, a
      # flatter (1 - x²)^1.25 (random phases smear partials less: a
      # randomized sine measured 6.6 Hz wide at -6 dB instead of 10.3).
      #
      # A sample that loops over its whole region (a loop file, or
      # #looped) is stretched as a loop by :spectral and :paul: read as
      # an endless stream (no frame sees an edge), its stretch flowing
      # from its end into its start with every partial on its starting
      # phase (Spectral.looped), and an onset at its start only where the
      # level rises across the loop point.  +wrap+ says otherwise: true
      # for any sample that will be looped (`brk.stretch(1.5, mode:
      # :spectral, wrap: true).looped`), false for a stretch with its own
      # start and end (a loop of it steps, in level and in tone, at every
      # pass).  A loop whose loop point is
      # an attack (a one-shot saved as a loop: Sample::Onsets finds an
      # onset at its start with wrap: true) is stretched by :paul (and
      # by `randomize: 1`) with its own start and end, as before loops
      # were read in a circle: random phases spread a frame's sound
      # over its whole quarter-second window, so read across the loop
      # point the attack also sounded up to 125 ms before itself (a
      # cymbal at 2.86x: a step at the loop point of 0.6 dB instead of
      # its 15.6, stretch-fixes-3); at the edge it starts on the loop
      # point and the decay before it fades out.  With transients: true
      # too: in the circle the frames before the loop point hold the
      # attack, so they stayed unrandomized and unstretched and the
      # stretch ended on 190 ms of the input's own tail, with a flutter
      # near 10.5 Hz in the tail before it (stretch-fixes-4).
      #
      # The vocoder keeps each partial's level, but its partials' phases
      # drift apart (the waveform changes shape while it sounds the
      # same), which a distortion or waveshaper after it hears.  +lock+
      # :shape (Spectral.shape_lock) keeps the partials that fit at the
      # input's relative phases, moved in time, so a tone keeps its
      # waveform; a loop then closes its phases over the last half
      # second or so (Spectral::SHAPE_CLOSING windows), where it runs
      # free.  It is the default for looped stretches (:spectral with
      # +wrap+, given or by the sample's loop; Spectral.loop_lock:
      # not with randomize: 1 or closure: :shift), about 1.2-2.1x the time
      # to make; :peaks (identity locking alone, unlooped stretches'
      # default) opts out.  How a loop's phases close: +closure+
      # :spread (default) spreads each partial's error evenly over the
      # loop (or the shape lock's closing span), :shift (with lock:
      # :peaks) closes a harmonic sound with a pitch change of up to
      # Spectral::SHIFT_CENTS (keeping its shape, but it dulls the
      # top above 2 kHz: the frames disagree by a few samples), and
      # +closure_length+ (seconds or a Length) closes only that long
      # before the loop point, the rest as with its own ends; :auto
      # (the default) leaves it to the material: with the shape lock,
      # 50 ms ending before the frames of an attack at the loop point,
      # else 0.51 s (Spectral::SHAPE_CLOSING_ATTACK, SHAPE_CLOSING).  (A
      # bass loop through its track's waveshaper lost 2.4 dB of sub
      # with the closed loop; lock: :shape gave it back,
      # stretch-fixes-6, and became the loops' default in
      # stretch-lock-default-1.)
      #
      # +mode+ :slice (SliceStretch; loops) cuts the sample at +slices+
      # (markers, else onsets, else sixteenths; :markers, :onsets,
      # :transients with +confirm+ and +threshold+, :grid, a Duration, a
      # count, positions, or Slices; markers and positions with
      # +confirm+ as above) and starts each slice at its
      # stretched time, its attack copied exactly.  Slowed down, a slice
      # fades out over +fade+ (4 ms) and leaves a gap, or is drawn out
      # to the next one (+fill+ :stretch, :even, :decay), or crossfades
      # into a second copy of itself that ends at the next slice (+fill+
      # :repeat: no gap, no stretch); sped up, it is
      # cut at the next slice's new time with the same fade, and the
      # +fade+ before each cut of the input fades in ahead of it.
      # +slot_fade+ (a share, 0 to 1) makes that a crossfade in
      # proportion to each slot (the time a cut slice has, to the next
      # slice's start): the slice plays as it is, then fades over that
      # share of its slot into the audio that led up to the next cut,
      # so a hit just before a cut keeps its distance to it; with
      # fill: :repeat it is the share of the slot, in its middle, that
      # the two copies crossfade over (nil: wherever both play).  An
      # Array gives each slice its own (nil too), in play order.
      # +fade_law+ :linear (default), :power (equal power), or
      # :parabola (1 - t^2 out) is how the fades add up.  `slot_fade:
      # 2/3r, fade_law: :power` is how a loop-based sequencer's renders
      # of sliced loops played faster measured, and `fill: :repeat,
      # fade_law: :parabola` with `slot_fade: 1/2r` for slots up to
      # about 128 ms (nil for longer ones) played slower.  +positions+ (one per cut that +slices+ gives, in
      # order: samples, seconds, Lengths, or Durations at the stretched
      # tempo) puts each slice where it says in the output instead of
      # at its stretched time (a groove; the length stays +ratio+ times
      # the sample's).
      #
      # Results longer than LONG_STRETCH (30 s) read with `mips: :octave`
      # unless this sample has its own mips (smaller playback tables for
      # long drones; voices' and grains' mips: still win).  Both are
      # offline (a new Sample, made once per audio and arguments; spectral
      # runs about 50x realtime per output channel).
      #
      # +mode+ :none (:unstretched, :as_recorded) doesn't stretch at all: the
      # sample at its own speed in +ratio+ times its length, silence after
      # it when that is longer and a fade-out over +fade+ (4 ms) at the cut
      # when it is shorter; what #follow plays for files that declare
      # themselves one-shots (#declared_one_shot?).
      #
      #     pad.stretch(2, cycle: 30.ms)               # cycles fitted to the sound
      #     brk.stretch(2, cycle: 30.ms, fit: :fixed)  # the plain cyclic stretch (stutter, buzz)
      #     pad.stretch(8, mode: :spectral)            # phase vocoder
      #     pad.stretch(8, mode: :spectral, randomize: 1)     # random phases in the vocoder's 4096-sample window
      #     bowl.stretch(100, mode: :paul, window: 0.5.seconds)  # an endless wash
      #     voice.stretch(8, mode: :paul, overlap: 2, shape: :paul, link: false)   # narrower partials, a wide image (voices)
      #     brk.stretch(1.25, mode: :slice)            # slices at the hits, attacks exact
      #     brk.stretch(0.8, mode: :slice, slot_fade: 2/3r, fade_law: :power)   # faster: each slice crossfades into the next hit's lead-in
      #     brk.stretch(1.2, mode: :slice, fill: :repeat, slot_fade: 1/2r, fade_law: :parabola)   # slower: each slice plays twice, crossfaded, no gaps
      #     brk.stretch(1.25, mode: :spectral, transients: :markers)               # attacks kept at the file's markers
      #     brk.stretch(1.25, mode: :spectral, transients: [0, 1.n8, 2.n8, 13230.samples])   # or at these positions
      #     brk.stretch(1.25, mode: :spectral, transients: :markers, confirm: true)   # only markers with an attack, on the attack
      #     brk.stretch(1.25, mode: :slice, confirm: true)                             # slices only at markers with an attack
      #     bass.looped.stretch(1.29, mode: :spectral)          # a loop: the waveform kept (for a distortion after it)
      #     bass.looped.stretch(1.29, mode: :spectral, lock: :peaks)  # the plain vocoder's phases (about half the time)
      #     bass.stretch(1.29, mode: :spectral, lock: :shape)  # unlooped, asking for the waveform lock
      #     hit.stretch(1.25, mode: :none)             # as recorded, then silence
      def stretch(ratio, mode: :cyclic, cycle: 25.ms, crossfade: CROSSFADE, fit: :auto, window: nil, overlap: Spectral::OVERLAP, transients: nil, seed: 0, randomize: nil, link: true, shape: :hann,
                  slices: nil, fade: nil, fill: nil, wrap: nil, noise: nil, confirm: nil, threshold: nil, slot_fade: nil, fade_law: nil, positions: nil, closure: nil, closure_length: nil, lock: nil)
        unless confirm.nil? && threshold.nil?
          # (confirm: for slices: :transients, or for given markers or
          # positions; threshold: only for slices: :transients)
          slicing = SLICE_MODES.include?(mode.to_sym)
          given = slicing ? slices : transients
          marked = given == :markers || given.is_a?(Array) || given.is_a?(Slices) || (slicing && given.nil?)
          unless (slicing && slices == :transients) || (threshold.nil? && (confirm == false || marked))
            raise ArgumentError, 'confirm: is for transients: :markers or positions (mode: :spectral and :paul) and slices: :transients, :markers, or positions (mode: :slice); threshold: is for mode: :slice with slices: :transients'
          end
        end
        if NONE_MODES.include?(mode.to_sym)
          unless fit == :auto && window.nil? && overlap == Spectral::OVERLAP && transients.nil? && seed == 0 && randomize.nil? && link == true && shape == :hann &&
                 slices.nil? && fill.nil? && cycle == 25.ms && crossfade == CROSSFADE && wrap.nil? && noise.nil? && slot_fade.nil? && fade_law.nil? && positions.nil?
            raise ArgumentError, 'mode: :none takes only fade:'
          end
          return unstretched(ratio, fade)
        end
        raise ArgumentError, "wrap: is true, false, or nil (by the sample's loop; got #{wrap.inspect})" unless wrap.nil? || wrap == true || wrap == false
        spectral = !SLICE_MODES.include?(mode.to_sym) && Spectral.mode_name(mode) != :cyclic
        raise ArgumentError, 'wrap: and noise: are for mode: :spectral and :paul' unless (wrap.nil? && noise.nil?) || spectral
        raise ArgumentError, 'closure:, closure_length:, and lock: are for mode: :spectral and :paul' unless (closure.nil? && closure_length.nil? && lock.nil?) || spectral
        # (Markers in lists are their positions: the edit then prints as plain Ruby)
        slices = slices.map { |x| x.is_a?(Marker) ? x.position : x } if slices.is_a?(Array)
        transients = transients.map { |x| x.is_a?(Marker) ? x.position : x } if transients.is_a?(Array)
        if SLICE_MODES.include?(mode.to_sym)
          unless fit == :auto && window.nil? && overlap == Spectral::OVERLAP && transients.nil? && seed == 0 && randomize.nil? && link == true && shape == :hann
            raise ArgumentError, 'mode: :slice takes slices:, positions:, fade:, slot_fade:, fade_law:, fill:, and (for fill: :stretch) cycle: and crossfade:'
          end
          return slice_stretch(ratio, slices, fade, fill || :gap, cycle, crossfade, confirm, threshold, slot_fade: slot_fade, fade_law: fade_law, positions: positions)
        end
        unless slices.nil? && fade.nil? && fill.nil? && slot_fade.nil? && fade_law.nil? && positions.nil?
          raise ArgumentError, 'slices:, positions:, fade:, slot_fade:, fade_law:, and fill: are for mode: :slice'
        end

        mode = Spectral.mode_name(mode)
        return spectral_stretch(ratio, mode, window, overlap, transients, seed, randomize, link, shape, wrap, noise, confirm, closure, closure_length, lock) unless mode == :cyclic
        unless window.nil? && overlap == Spectral::OVERLAP && transients.nil? && seed == 0 && randomize.nil? && link == true && shape == :hann
          raise ArgumentError, 'window:, overlap:, shape:, transients:, seed:, randomize:, and link: are for mode: :spectral and :paul'
        end

        fit = Lofi.fit_name(fit)
        c = position(cycle).round
        x = position(crossfade).round
        kw = { cycle: cycle, crossfade: crossfade, fit: fit }.reject { |k, v| k == :cycle ? v == 25.ms : (k == :fit ? v == :auto : v == CROSSFADE) }
        guide = nil
        edit(:stretch, [ratio], kw, read: stretch_read(ratio), bpm: @bpm && @bpm / ratio.to_f) { |d|
          guide ||= fit == :auto ? mono_mix : nil
          Lofi.stretch(d, ratio.to_f, c, x, fit: fit, guide: guide, sample_rate: sample_rate)
        }
      end

      # The cyclic stretch's default crossfade between cycles.
      CROSSFADE = 3.ms

      # Names of the slice stretch's mode (see #stretch).
      SLICE_MODES = %i[slice slices beat beats].freeze

      # Names of the mode that doesn't stretch (see #stretch).
      NONE_MODES = %i[none unstretched as_recorded].freeze

      # The sample at its own speed in +ratio+ times its length (see
      # #stretch, mode: :none), in play order: zeros after it, or cut
      # with a fade-out over +fade+.
      def unstretched(ratio, fade)
        raise ArgumentError, "Stretch ratios are positive (got #{ratio.inspect})" unless ratio.is_a?(Numeric) && ratio > 0
        f = position(fade.nil? ? SliceStretch::FADE : fade).round
        kw = { mode: :none }
        kw[:fade] = fade unless fade.nil?
        edit(:stretch, [ratio], kw, whole: true, read: stretch_read(ratio), bpm: @bpm && @bpm / ratio.to_f) { |chans|
          n = chans[0].length
          n_out = MB::M.max((n * ratio.to_f).round, 1)
          keep = MB::M.min(n, n_out)
          chans.map { |c|
            c = c.reverse if @reversed
            out = Numo::SFloat.zeros(n_out)
            out[0...keep] = c[0...keep]
            m = n_out < n ? MB::M.min(f, n_out) : 0
            out[(n_out - m)...n_out] *= Numo::SFloat.cast(SliceStretch.ramp(m, false)) if m > 0
            @reversed ? out.reverse : out
          }
        }
      end
      private :unstretched

      # The slice stretch (see #stretch and SliceStretch).
      def slice_stretch(ratio, slices, fade, fill, cycle, crossfade, confirm = nil, threshold = nil, slot_fade: nil, fade_law: nil, positions: nil)
        raise ArgumentError, "Stretch ratios are positive (got #{ratio.inspect})" unless ratio.is_a?(Numeric) && ratio > 0
        raise ArgumentError, "fill: is one of #{SliceStretch::FILLS.inspect} (got #{fill.inspect})" unless SliceStretch::FILLS.include?(fill)
        unless fade_law.nil? || SliceStretch::LAWS.include?(fade_law)
          raise ArgumentError, "fade_law: is one of #{SliceStretch::LAWS.inspect} (got #{fade_law.inspect})"
        end
        share = ->(v) { v.nil? || (v.is_a?(Numeric) && v >= 0 && v <= 1) }
        unless share.(slot_fade) || (slot_fade.is_a?(Array) && slot_fade.all?(&share))
          raise ArgumentError, "slot_fade: is a share of each slot, from 0 to 1, or an Array of them per slice (got #{slot_fade.inspect}; fade: takes a length)"
        end
        transients = slices == :transients
        cuts, = transients ? [transient_cuts(confirm, threshold), :onsets] : slice_cuts(slices)
        if confirm && !transients
          # (the marked positions that have an attack, each on its attack:
          # a marker inside a hit's decay no longer cuts the hit in two)
          reach = confirm_reach(confirm)
          cuts = onsets.select { |o| cuts.any? { |c| (c - o).abs <= reach } }
        end
        places = positions && slice_positions(positions, cuts, ratio)
        f = position(fade.nil? ? SliceStretch::FADE : fade).round
        kw = { mode: :slice }
        kw[:slices] = slices unless slices.nil?
        # (confirm: false changes only slices: :transients)
        kw[:confirm] = confirm unless confirm.nil? || (confirm == false && !transients)
        kw[:threshold] = threshold unless threshold.nil?
        kw[:positions] = positions unless positions.nil?
        kw[:fade] = fade unless fade.nil?
        kw[:slot_fade] = slot_fade unless slot_fade.nil?
        kw[:fade_law] = fade_law unless fade_law.nil? || fade_law == :linear
        kw[:fill] = fill unless fill == :gap
        kw[:cycle] = cycle unless cycle == 25.ms
        kw[:crossfade] = crossfade unless crossfade == CROSSFADE
        att = position(SliceStretch::ATTACK).round
        c = position(cycle).round
        x = position(crossfade).round
        edit(:stretch, [ratio], kw, whole: true, read: stretch_read(ratio), bpm: @bpm && @bpm / ratio.to_f) { |chans|
          chans = chans.map(&:reverse) if @reversed
          out = SliceStretch.stretch(chans, ratio.to_f, cuts, fade: f, fill: fill, attack: att, cycle: c, crossfade: x, sample_rate: sample_rate,
                                     slot_fade: slot_fade, fade_law: fade_law || :linear, positions: places)
          @reversed ? out.map(&:reverse) : out
        }
      end
      private :slice_stretch

      # The slice stretch's +positions+ in output samples, one per cut
      # of +cuts+: Integers are samples, other numbers seconds, Lengths
      # as they say, Durations counted at the stretched tempo (the
      # sample's #bpm divided by +ratio+; without one, the session's).
      def slice_positions(positions, cuts, ratio)
        unless positions.is_a?(Array) && positions.length == cuts.length
          raise ArgumentError, "positions: is an Array of one output position per cut (#{cuts.length} cuts here; got #{positions.is_a?(Array) ? "#{positions.length} positions" : positions.inspect})"
        end
        stretched = @bpm ? Sequence::Transport.new(bpm: @bpm / ratio.to_f) : Sequence.current_transport
        positions.map { |v|
          case v
          when Integer then v
          when Numeric then (v * sample_rate).round
          when Length then Length.samples(v, sample_rate: sample_rate, transport: stretched).round
          else raise ArgumentError, "positions: are output positions (samples as Integers, seconds, Lengths, or Durations; got #{v.inspect})"
          end
        }
      end
      private :slice_positions

      # The slice points (play order, from the region start) for the
      # slice stretch, and where they came from: +slices+ :markers,
      # :onsets, :transients (#transient_cuts), :grid (sixteenths at
      # #bpm), a Duration (a grid of it at #bpm), an Integer (equal
      # slices), an Array of positions, or a Sample::Slices; nil picks
      # markers, else onsets, else the grid.
      def slice_cuts(slices)
        case slices
        when nil
          m = markers.map(&:position).select(&:positive?)
          return [m, :markers] unless m.empty?
          o = slice_onsets.select(&:positive?)
          return [o, :onsets] unless o.empty? && @bpm
          slice_cuts(:grid)
        when :markers then [markers.map(&:position), :markers]
        when :onsets then [slice_onsets, :onsets]
        when :transients then [transient_cuts, :onsets]
        when :grid then slice_cuts(1.n16)
        when Sequence::Duration
          slices.check_length('A slice grid')
          raise ArgumentError, 'A grid of slices needs the sample\'s bpm (Sample[..., bpm: 98])' unless @bpm
          step = position(slices).to_f
          [Array.new((length / step).ceil) { |i| (i * step).round }, :grid]
        when Integer
          raise ArgumentError, "Slice counts are positive (got #{slices})" unless slices > 0
          [Array.new(slices) { |i| (i * length / slices.to_r).round }, :grid]
        when Array then [mark_positions(slices), :markers]
        when Slices then [slices.starts, :markers]
        else raise ArgumentError, "slices: is :markers, :onsets, :transients, :grid, a Duration, a count, positions, or Slices (got #{slices.inspect})"
        end
      end
      private :slice_cuts

      # The cuts of `slices: :transients`: only where a transient is, so
      # every hit stays whole and lands on its stretched time (the loop's
      # timing holds).  A sample with markers past its start (a loop
      # file's stretch markers) cuts at every detected onset (#onsets,
      # +threshold+ 9 dB by default) and at the softer ones (SOFT_ONSET,
      # 4 dB) that a marker (or the start) stands for within +confirm+
      # (nil or true: TRANSIENT_REACH, 15 ms; or a length), each on its
      # attack: a marker inside a hit's decay or on held sound does not
      # cut, and one set a few ms off its hit cuts on the attack (a
      # marker 7.5 ms after a kick's attack cut the attack off, and as a
      # slice's last samples it played 15.6 ms before the rest of the
      # kick at 1.18x: stretch-fixes-4).  With +threshold+ given, at the
      # onsets of that threshold that a marker confirms, plus none
      # softer.  Without markers, or with `confirm: false`, at every
      # detected onset.  A hit that gets no cut keeps its distance from
      # the cut before it: with `fill: :gap` it plays (ratio - 1) × that
      # distance early when slowing down (late when speeding up); the
      # even fill (`fill: :stretch`) puts it near its stretched time.
      # (stretch-fixes-3: the maintainer on slices at beats,
      # one a beat, of a texture pad: "By 'beats' I meant transients.
      # As is this just breaks the timing of the loop"; the notes
      # inside each beat played at their old spacing.)
      def transient_cuts(confirm = nil, threshold = nil)
        found = threshold.nil? ? onsets : onsets(threshold: threshold)
        marks = markers.map(&:position).select(&:positive?)
        return found if confirm == false || marks.empty?

        # Every attack the detector is sure of, and the softer ones a
        # marker stands for (a kick in a snare's tail rises 4 to 9 dB:
        # left uncut it plays at its old distance from the hit before it)
        reach = confirm_reach(confirm)
        marks = [0, *marks]
        soft = threshold.nil? ? onsets(threshold: SOFT_ONSET) : found
        soft = soft.select { |o| marks.any? { |m| (m - o).abs <= reach } }
        soft.reject! { |o| found.any? { |f| (f - o).abs <= reach } }
        (found + soft).sort
      end
      private :transient_cuts

      # +list+ (positions as #position takes them) as sample positions
      # from the region start.
      def mark_positions(list)
        list.map { |x| position(x).round }
      end
      private :mark_positions

      # The positions the spectral stretch treats as transients, in
      # stored order from the region start (what Spectral.vocoder reads),
      # or nil for none: +transients+ true or :onsets detects them
      # (Sample::Onsets), :markers takes the sample's markers (detected
      # onsets when it has none past its start), an Array (positions in
      # play order) or a Slices its positions.  +confirm+ (true, or a
      # reach as #position takes it) keeps of given positions only the
      # detected onsets near them (#confirmed_onsets).  Onsets are
      # detected with +wrap+ (Sample::Onsets: a loop read in a circle).
      def transient_positions(transients, confirm = nil, wrap = false)
        list =
          case transients
          when false then return nil
          when true, :onsets, :transients then return (@reversed ? reverse : self).onsets(wrap: wrap)
          when :markers
            m = markers.map(&:position)
            return transient_positions(true, nil, wrap) unless m.any?(&:positive?)
            m
          when Array then mark_positions(transients)
          when Slices then transients.starts
          else bad_transients(transients)
          end
        list = list.map { |p| length - p } if @reversed
        list = confirmed_onsets(list, confirm, wrap) if confirm
        list = list.select { |p| p >= 0 && p < length }.uniq.sort
        list.empty? ? nil : list
      end
      private :transient_positions

      # Raises the ArgumentError for a +transients+ value #stretch doesn't take.
      def bad_transients(transients)
        raise ArgumentError, "transients: is true, false, or an amount from 0 to 1 (detected onsets), :markers (the sample's markers; detected onsets when it has none), or positions (got #{transients.inspect})"
      end
      private :bad_transients

      # How near (seconds) a detected onset must be to a marker or a
      # given position for the marker to stand for it: what
      # `slices: :transients` cuts at besides the onsets the detector is
      # sure of, and what `confirm: true` keeps of given markers or
      # positions (see #stretch).
      TRANSIENT_REACH = 0.015

      # The reach (samples) of a +confirm+ value: nil or true for
      # TRANSIENT_REACH, or a length as #position takes it.
      def confirm_reach(confirm)
        raise ArgumentError, "confirm: is true, false, or a reach (a length; got #{confirm.inspect})" if confirm.is_a?(Symbol) || confirm.is_a?(String)
        position(confirm.nil? || confirm == true ? TRANSIENT_REACH : confirm)
      end
      private :confirm_reach

      # The detected onsets (Sample::Onsets, stored order) within +reach+
      # (true: TRANSIENT_REACH) of one of +positions+ (stored order) or
      # of the region's start: the positions that have an attack, each
      # on its attack.  On a generated drum loop four of thirteen grid
      # markers sat 5 to 9 ms before their hits, and the vocoder's
      # unstretched span and phase resets sat that much early with them:
      # the decay before three of those hits came out 13 to 18 dB
      # different for 40 to 100 ms (stretch-fixes-1).
      def confirmed_onsets(positions, reach, wrap = false)
        reach = confirm_reach(reach)
        marks = [0, *positions]
        (@reversed ? reverse : self).onsets(wrap: wrap).select { |o| marks.any? { |m| (m - o).abs <= reach } }
      end
      private :confirmed_onsets

      # The onsets the slice stretch cuts at: #onsets, plus softer ones
      # (SOFT_ONSET rises) within SOFT_ONSET_REACH of a sixteenth when the
      # sample has a #bpm.  A soft note on the grid (a lower note after a
      # higher one in a saw arp rose 6-9 dB) missed by #onsets left two
      # notes in one slice, which, sped up, played the first at its old
      # length and the second late and cut short (the "hesitation" of the
      # loops-1 Bench, 2026-10-16).
      def slice_onsets
        on = onsets
        return on unless @bpm
        step = 60.0 / @bpm / 4 * sample_rate
        reach = position(SOFT_ONSET_REACH)
        gap = position(0.04)
        soft = onsets(threshold: SOFT_ONSET).select { |o| (o - (o / step).round * step).abs <= reach }
        (on + soft).sort.each_with_object([]) { |o, out| out << o if out.empty? || o - out.last >= gap }
      end
      private :slice_onsets

      # The slice stretch's softer onset threshold near the grid, and how
      # near (see #slice_onsets).
      SOFT_ONSET = 4.db
      SOFT_ONSET_REACH = 0.015

      # The sample with a tempo from tempo detection (Structure.analyze on
      # the loop repeated to at least 8 s), rounded so the loop holds a
      # whole number of beats when it nearly does; cached per audio.
      # +options+ go to Structure.analyze (e.g. min_bpm:, max_bpm:).
      # `Sample[path, detect: true]` calls it for files without a tempo.
      #
      #     Sample['break.wav'].detect_tempo.bpm   # => 98.0
      def detect_tempo(**options)
        bpm = @audio.edit([:detect_tempo, @start, @stop, @reversed, options]) {
          mix = mono_mix
          mix = mix.reverse if @reversed
          reps = (8.0 * sample_rate / length).ceil.clamp(1, 64)
          tiled = Numo::DFloat.zeros(length * reps)
          reps.times { |i| tiled[(i * length)...((i + 1) * length)] = mix }
          Structure.analyze([tiled], sample_rate: sample_rate, **options).tempo.to_f
        }
        b = seconds * bpm / 60.0
        bpm = b.round * 60.0 / seconds if b.round > 0 && (b - b.round).abs <= 0.05 * b
        why = "detected #{format('%.2f', bpm).sub(/\.?0+\z/, '')} BPM in the audio"
        detected = %i[bpm beats].to_h { |f| [f, Provenance.new(field: f, via: :detected, interpreter: 'Sample#detect_tempo', why: why)] }
        with(bpm: bpm, provenance: provenance.merge(detected))
      end

      # The key of the sample's audio by the Krumhansl-Schmuckler method
      # (Analysis::Key: the chromagram folded over the whole region,
      # correlated with 24 key profiles): an Analysis::Key::Result with the
      # key, its correlation, the runner-up, and every score.  Cached per
      # audio and region.  +profile+ is :krumhansl (default) or :temperley;
      # +options+ go to Analysis::Chroma.new (n_fft:, hop:, range:,
      # tuning:).
      #
      #     Sample['pad.wav'].key_analysis   # => A minor (r 0.90, next C major 0.77)
      def key_analysis(profile: :krumhansl, **options)
        @audio.edit([:key_analysis, @start, @stop, profile, options]) {
          Analysis::Key.of(mono_mix, sample_rate: sample_rate, profile: profile, **options)
        }
      end

      # The sample with a key from key detection (#key_analysis) when the
      # pick is clear (Analysis::Key::Result#clear?: correlation at least
      # Analysis::Key::MIN_CORRELATION and a margin over the runner-up)
      # and the sound is tonal (#material: drum loops have no key, though
      # a tuned kick folds onto one); otherwise the sample as it is.  The
      # reason is `why(:key)` (its provenance) either way ("detected A minor (r
      # 0.90, next C major 0.77)", "no clear key: ...", "percussive ...: no
      # key ...").  +force+ takes the best pick whatever the material and
      # correlation.  `Sample[path, detect: true]` calls it for files
      # without a key.
      #
      #     Sample['pad_loop.wav'].detect_key.key   # => :Am
      def detect_key(force: false, **options)
        k = key_analysis(**options)
        m = force ? nil : material
        why, found = if m&.kind == :percussive
                       ["#{m.why}: no key (best #{k})", false]
                     elsif !force && !k.clear?
                       ["no clear key: #{k}", false]
                     else
                       ["detected #{k}", true]
                     end
        # (the reason either way: a key found, or why none)
        prov = provenance.merge(key: Provenance.new(field: :key, via: found ? :detected : provenance(:key)&.via, interpreter: 'Sample#detect_key', why: why))
        found ? with(key: k.key, provenance: prov) : with(provenance: prov)
      end

      # What Sample.from_file's +detect:+ may name.
      DETECT = %i[bpm key].freeze

      # The DETECT names of a +detect:+ value: true (both), false or nil
      # (none), :bpm, :key, or an Array of them.
      def self.detect_list(detect)
        list = case detect
               when true then DETECT
               when false, nil then []
               else Array(detect)
               end
        bad = list - DETECT
        unless bad.empty?
          raise ArgumentError, "detect: is true, :bpm, :key, or an Array of them (got #{bad[0].inspect})#{Form.suggest(bad[0], DETECT)}"
        end
        list
      end

      # Stretch results longer than this (seconds) read with :octave level
      # spacing unless the sample says otherwise (about 8x the audio for
      # the band-limited levels instead of about 14x: a 160 s :paul stretch
      # would take ~420 MB at the default spacing; maintainer, 2026-10-14).
      LONG_STRETCH = 30

      # The read settings for a stretch by +ratio+ (see LONG_STRETCH).
      def stretch_read(ratio)
        long = length * ratio.to_f / sample_rate > LONG_STRETCH
        { interpolation: @interpolation, mips: @mips.nil? && long ? :octave : @mips }
      end
      private :stretch_read

      # The :spectral and :paul stretches (see #stretch): one phase
      # vocoder whose +randomize+ goes from locked phases (0) to random
      # ones (1, Spectral.paul's magnitude-only frames when no onsets are
      # kept); the modes set the defaults.
      def spectral_stretch(ratio, mode, window, overlap, transients, seed, randomize, link, shape, wrap = nil, noise = nil, confirm = nil, closure = nil, closure_length = nil, lock = nil)
        paul = mode == :paul
        transients = !paul if transients.nil?
        transients = true if %i[onsets transients].include?(transients)
        transients = false if transients == 0
        # (an amount is a Numeric; positions are :markers, an Array, or Slices)
        bad_transients(transients) if transients.is_a?(Numeric) && !(transients > 0 && transients <= 1)
        span = transients.is_a?(Numeric) ? transients.to_f : (transients ? 1.0 : 0.0)
        transients = true if transients == 1
        randomize = paul ? 1 : 0 if randomize.nil?
        raise ArgumentError, "randomize: is 0..1 (got #{randomize.inspect})" unless randomize.is_a?(Numeric) && randomize >= 0 && randomize <= 1

        kw = { mode: mode }
        kw[:window] = window unless window.nil?
        kw[:overlap] = overlap unless overlap == Spectral::OVERLAP
        kw[:transients] = transients unless transients == !paul
        kw[:confirm] = confirm if confirm
        kw[:randomize] = randomize unless randomize == (paul ? 1 : 0)
        kw[:link] = link unless link == true
        kw[:shape] = shape unless shape == :hann
        Spectral.shaped_window(shape, 64) # (checks the name)
        noise = 0 if noise == false
        noise = 1 if noise == true
        raise ArgumentError, "noise: is 0..1 (got #{noise.inspect})" unless noise.nil? || (noise.is_a?(Numeric) && noise >= 0 && noise <= 1)
        kw[:noise] = noise unless noise.nil?
        # (by default by the ratio: none up to 1.5x, all of it from 2x)
        noise = paul ? 0 : Spectral.noise_for(ratio) if noise.nil?
        kw[:seed] = seed unless seed == 0 || (randomize == 0 && noise == 0)
        kw[:wrap] = wrap unless wrap.nil?
        wrap = whole_loop? if wrap.nil?
        unless closure.nil?
          raise ArgumentError, "closure: is one of #{Spectral::CLOSURES.map(&:inspect).join(', ')} (got #{closure.inspect})" unless Spectral::CLOSURES.include?(closure)
          kw[:closure] = closure
        end
        closure_length = nil if closure_length == :auto
        kw[:closure_length] = closure_length unless closure_length.nil?
        raise ArgumentError, "lock: is one of #{Spectral::LOCKS.map(&:inspect).join(', ')} (got #{lock.inspect})" unless lock.nil? || Spectral::LOCKS.include?(lock)
        kw[:lock] = lock unless lock.nil?
        close_n = closure_length.nil? ? nil : position(closure_length).round
        raise ArgumentError, "closure_length: is :auto or a length above zero (got #{closure_length.inspect})" unless close_n.nil? || close_n > 0

        n = position(window.nil? ? (paul ? Spectral::PAUL_WINDOW : Spectral::WINDOW.samples) : window).round
        n += 1 if n.odd?
        onsets = transient_positions(transients.is_a?(Numeric) ? true : transients, confirm, wrap)
        # (a hit on the loop point stays on it under random phases, with
        # or without transients: see #stretch)
        wrap = false if wrap && randomize >= 1 && attack_at_loop_point?
        edit(:stretch, [ratio], kw, whole: true, read: stretch_read(ratio), bpm: @bpm && @bpm / ratio.to_f) { |chans|
          if wrap
            Spectral.looped(chans, ratio.to_f, window: n, overlap: overlap, onsets: onsets, randomize: randomize, seed: seed, link: link, shape: shape, span: span, noise: noise,
                            closure: closure || :spread, closure_length: close_n, lock: lock, sample_rate: sample_rate)
          elsif randomize >= 1 && onsets.nil?
            Spectral.paul(chans, ratio.to_f, window: n, overlap: overlap, seed: seed, link: link, shape: shape)
          else
            Spectral.vocoder(chans, ratio.to_f, window: n, overlap: overlap, onsets: onsets, randomize: randomize, seed: seed, link: link, shape: shape, span: span, noise: noise, lock: lock || :peaks)
          end
        }
      end
      private :spectral_stretch

      # True if the sound rises into an attack across the loop point
      # (Sample::Onsets with wrap: true finds an onset at the start).
      def attack_at_loop_point?
        (@reversed ? reverse : self).onsets(wrap: true).first == 0
      end
      private :attack_at_loop_point?

      # The channels mixed to one.
      def mono
        return self if mono?
        mix = to_a.sum / channel_count
        edit(:mono, [], {}, channels: [mix])
      end

      # Saves the whole audio and this sample's settings as tags (see
      # .from_file) to +path+ (FLAC by default).
      def save(path, overwrite: false)
        chans = @audio.channels
        peak = chans.map { |c| c.abs.max.to_f }.max
        scale = peak > 1 ? peak : nil
        chans = chans.map { |c| c / scale } if scale
        # (the metadata in the file's tags and as Ruby text: Meta::Formats)
        MB::Sound.write(path, chans, sample_rate: sample_rate, overwrite: overwrite, metadata: tags.merge(scale ? { "#{TAG_PREFIX}scale": scale } : {}),
                        meta: meta, meta_title: name)
        path
      end

      # The tags #save writes.
      def tags
        t = {
          root: @root, start: @start, stop: @stop, loop_mode: @loop_mode, reverse: @reversed, fade_in: @fade_in, fade_out: @fade_out,
          tune: @tune, level: @level, bpm: @bpm, interpolation: @interpolation, mips: @mips.nil? ? nil : @mips.to_s,
          beats: @beats, meter: @meter&.join('/'), key: @key,
          markers: @markers&.map { |p, l| l ? "#{p}:#{l.gsub('%', '%25').gsub(';', '%3B')}" : p.to_s }&.join(';'),
          declared_one_shot: @declared_one_shot ? true : nil,
        }
        t.merge!(loop_start: @loop_points[0], loop_end: @loop_points[1]) if @loop_points
        t[:rate] = sample_rate if sample_rate != 48000 # (read back at this rate, so positions stay put)
        t.compact.to_h { |k, v| [:"#{TAG_PREFIX}#{k}", v.is_a?(Numeric) || v.is_a?(String) ? v : v.to_s] }
      end

      # The file this sample was read from without options (graph
      # documents copy it into bundles), or nil.
      def file
        @file
      end

      # The sample this one was cut or edited from (following #lineage to
      # the start), or itself.
      def origin
        @lineage ? @lineage[0].origin : self
      end

      # True if this sample's audio, or the audio it was cut or edited from,
      # was read from a file, whatever options it was read with.
      def from_file?
        origin.audio.from_file
      end

      def to_s
        parts = ["#{format('%.3f', seconds)} s"]
        parts << "#{channel_count} ch" unless mono?
        parts << "root #{Sample.note_name(@root)}"
        parts << "#{@bpm == @bpm.round ? @bpm.round : @bpm.round(2)} BPM" if @bpm
        parts << "key #{@key}" if @key
        parts << "loop #{@loop_mode}" if @loop_points
        parts << 'reversed' if @reversed
        parts << read_style_name if @interpolation || !@mips.nil?
        parts << "#{MB::M.sigfigs(@tune, 3)} st" if @tune != 0
        "#{@name || 'Sample'} (#{parts.join(', ')})"
      end

      def inspect
        "#<#{self.class.name} #{self}>"
      end

      # The sample in lines for people and agents: #to_s, where each
      # setting came from (#provenance, one line a field), and its
      # metadata (Meta.summary); text from files quoted.
      #
      #     puts Sample['loop.wav'].summary
      #     # loop.wav (2.000 s, root C4, 120 BPM, loop forward)
      #     #   bpm: acid "acid.tempo" (wav acid chunk at 0x24, Sample::LoopInfo): "the ACID chunk"
      #     #   ...
      #     #   metadata: from "loop.wav", 9.5 KB, 3 fields carried
      def summary
        lines = [to_s]
        lines.concat(Provenance.lines(provenance).map { |l| "  #{l}" })
        lines << "  metadata: #{Meta.summary(meta)}" unless meta.empty?
        lines.join("\n")
      end

      # A note name for note number +n+ (e.g. C4), or the number.
      def self.note_name(n)
        n == n.round ? Note.new(n.round).name : MB::M.sigfigs(n, 5).to_s
      rescue StandardError
        n.to_s
      end

      private

      # A view sharing the audio, remembering +method+ and +args+ for
      # printing.
      def view(method, args, kwargs = {}, **changes)
        with(lineage: [self, method, args, kwargs].freeze, **changes)
      end

      # A new sample from the region's audio in stored order, edited by the
      # block (called with each channel's SFloat, returning the new
      # channel), with the loop and settings kept (loop points scaled with
      # the length) and read as +read+ says (see #read_as).
      def edit(method, args, kwargs = {}, channels: nil, whole: false, read: { interpolation: @interpolation, mips: @mips }, bpm: @bpm, &block)
        key = [@start, @stop, @root, @loop_points, @loop_mode, @reversed, @fade_in, @fade_out, @tune, @level, @bpm, @interpolation, @mips,
               @beats, @meter, @key, @markers, @declared_one_shot, method, args, kwargs]
        @audio.edit(key) { edit_uncached(method, args, kwargs, channels: channels, whole: whole, read: read, bpm: bpm, &block) }
      end

      def edit_uncached(method, args, kwargs, channels: nil, whole: false, read: { interpolation: @interpolation, mips: @mips }, bpm: @bpm)
        src = Array.new(channel_count) { |c| @audio.channels[c][@start...@stop].dup }
        out = channels || (whole ? yield(src).map { |d| Numo::SFloat.cast(d) } : src.map { |d| Numo::SFloat.cast(yield(d)) })
        len = out[0].length
        loop = nil
        if @loop_points
          k = len.to_f / length
          a = ((@loop_points[0] - @start) * k).floor
          b = ((@loop_points[1] - @start) * k).ceil.clamp(a + 1, len)
          loop = [a.to_f, b.to_f] if a >= 0 && a < len
        end
        k = len.to_f / length
        markers = @markers&.filter_map { |pos, label| [((pos - @start) * k).round, label] if pos >= @start && pos < @stop }
        Sample.new(
          out, root: @root, loop: loop, loop_mode: loop ? @loop_mode : (@loop_points ? :one_shot : @loop_mode), reverse: @reversed,
          fade_in: @fade_in, fade_out: @fade_out, tune: @tune, level: @level, bpm: bpm, name: @name, sample_rate: sample_rate,
          interpolation: read[:interpolation], mips: read[:mips], lineage: [self, method, args, kwargs].freeze,
          beats: full_region? ? @beats : nil, meter: @meter, key: @key, markers: markers, declared_one_shot: @declared_one_shot,
          provenance: @provenance, meta: @meta
        )
      end

      # The region's channels mixed (stored order, before #level), as a
      # DFloat.
      def mono_mix
        chans = Array.new(channel_count) { |c| Numo::DFloat.cast(@audio.channels[c][@start...@stop]) }
        chans.sum / channel_count
      end

      # The read settings ({ interpolation:, mips: }) of +style+ (a
      # READ_STYLES name, a Hash of them, or nil for this sample's own).
      def read_settings(style)
        case style
        when nil then { interpolation: @interpolation, mips: @mips }
        when Hash then { interpolation: @interpolation, mips: @mips }.merge(style.slice(:interpolation, :mips))
        else READ_STYLES.fetch(style.to_sym) { raise ArgumentError, "Unknown read style #{style.inspect} (#{READ_STYLES.keys.join(', ')})" }
        end
      end

      # :drop, :clean, or the settings, for #to_s.
      def read_style_name
        style = READ_STYLES.key({ interpolation: @interpolation, mips: @mips })
        style ? "#{style} read" : "read #{@interpolation || 'default'}, mips #{@mips.inspect}"
      end

      # The loop clipped to a new region (nil if it falls outside).
      def clip_loop(a, b)
        return nil unless @loop_points
        la = MB::M.max(@loop_points[0], a.to_f)
        lb = MB::M.min(@loop_points[1], b.to_f)
        lb > la ? [la, lb] : nil
      end
    end
  end
end

require_relative 'sample/slices'
require_relative 'sample/onsets'
require_relative 'sample/lofi'
require_relative 'sample/spectral'
require_relative 'sample/riff'
require_relative 'sample/loop_info'
require_relative 'sample/slice_stretch'
require_relative 'sample/clocked'
require_relative 'sample/source'
