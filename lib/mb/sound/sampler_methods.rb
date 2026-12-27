module MB
  module Sound
    # Sampler commands (see design/notes/sampler.md and MB::Sound::Sample):
    # bouncing graphs into Samples, capturing live audio, SFZ instruments,
    # chop patterns, and sampler voices from MIDI.
    module SamplerMethods
      # Renders graphs offline into a Sample (resampling, pressing a break):
      # +graphs+ (or the graph the block returns; the block runs inside the
      # render's Session) for +length+ (a Duration like `2.bars`, a Length,
      # or a plain number of bars) at +bpm+ (by default the current tempo:
      # the rendering or scheduling session's, including a tempo a scheduled
      # block just queued; see Sequence.current_transport) on a private Transport, so the session's tempo never
      # changes.  The Sample is as wide as the graph (bounce-width-1, the
      # maintainer's pick, 2026-12-13: "bounce follows the graph"): a mono
      # graph gives a mono Sample, a stereo one a stereo Sample, a
      # 4-channel one four channels; +channels+ sets the width instead
      # (`channels: 1` mixes a stereo graph down, (L + R) / 2, as a mono
      # Session does; `channels: 2` puts a mono graph on both).  It is at
      # 0 dB master gain, exactly +length+ long, with +root+ (a Note; C4)
      # and the tempo kept for Durations (`rec.at(7.n16)`).  Also
      # GraphNode#bounce.
      #
      #     rec = bounce(2.bars, bpm: 138.75) { tr808(grid(16, kick: 'X.....x...X.....', snare: '....X.......X...')) }
      #     bass = reese.bounce(1.bar, root: F1)
      def bounce(*graphs, bpm: nil, channels: nil, root: 60, gain: 1.0, name: nil, key: Sequence::Keyed::UNSET, &block)
        # (ux-friction-12: the maintainer's `bounce :a` and `bounce :a,
        # 4.bars` for track :a, read as a preset name)
        if (n = graphs.find { |g| g.is_a?(Symbol) }) && Session.existing&.arrangement&.tracks&.key?(n)
          raise ArgumentError, "bounce renders graphs offline, not tracks: #{n.inspect} is a track; capture_audio(4.bars, on: :bar) records " \
            "what plays (the master bus) into a Sample, and bounce(graph, 4.bars) renders the graph you give it"
        end
        length = graphs.pop if graphs.last.is_a?(Numeric) || graphs.last.is_a?(Length)
        raise ArgumentError, 'Give bounce a length (bounce(graph, 2.bars) or bounce(2.bars) { graph })' if length.nil?
        raise ArgumentError, 'Give bounce graphs or a block, not both' if block && !graphs.empty?
        raise ArgumentError, 'Give bounce a graph or a block' if graphs.empty? && block.nil?

        current = Sequence.current_transport
        # (the key in effect plays on in the bounce, as the tempo does, so a
        # clip written in a key sounds as it does here, unless +key:+ gives
        # one, spelled as render's; Sequence::Keyed)
        key = key.equal?(Sequence::Keyed::UNSET) ? Generative::KeyFollow.key_at(Session.existing&.now || current.position) : MusicalKey.of(key)
        bpm = (bpm || current.bpm).to_f
        transport = Sequence::Transport.new(bpm: bpm, bar_length: current.bar_length)
        length = length.bars if length.is_a?(Numeric)
        frames = Length.samples(length, sample_rate: 48000, transport: transport).round
        raise ArgumentError, "A bounce needs a positive length (got #{length.inspect})" unless frames > 0

        width = channels || bounce_width(graphs)
        out = Sampler::CaptureOutput.new(channels: width)
        session = nil
        if block
          render(out, seconds: Rational(frames, 48000), bpm: bpm, channels: width, gain: gain) {
            session = Session.current
            session.transport.reset_key(key)
            g = block.call
            Session.current.add(g, on: :now) if g.respond_to?(:sample) || g.is_a?(GraphNode::MultiOutput)
          }
        else
          # (the block only names the render's Session; loudness: false
          # keeps the one pass a graph-only render has)
          render(out, *graphs, seconds: Rational(frames, 48000), bpm: bpm, channels: width, gain: gain, loudness: false) {
            session = Session.current
            session.transport.reset_key(key)
          }
        end
        data = out.captured(frames)
        data = bounce_keep(data, session.widest_graph) if channels.nil?
        Sample.new(data, root: root, bpm: bpm, name: name || 'bounce')
      end
      alias resample_to_sample bounce

      # The channels a default #bounce renders: stereo, or as many as the
      # widest graph given (read as Session#add reads it, Playable.graph),
      # so a 4-channel graph renders all four.  The Session then says how
      # wide what played was (#bounce_keep).
      private def bounce_width(graphs)
        widths = graphs.map { |g|
          case g
          when GraphNode, GraphNode::MultiOutput, Sample then Playable.graph(g).nodes.length
          when Array then g.all?(GraphNode) ? g.length : 1
          else 1
          end
        }
        MB::M.max(2, widths.max || 1)
      end

      # The channels of a default #bounce's +data+ to keep: as many as the
      # widest graph the render's Session played (Session#widest_graph), so
      # a stereo graph bounces to a stereo Sample and a mono one to a mono
      # Sample (a mono graph plays the same on every channel).  Mono graphs
      # whose channels still came out different (a stereo bus or master
      # effect in a bounce's block) keep them all.
      private def bounce_keep(data, widest)
        return data.first(widest) if widest >= 2
        data.all? { |c| c == data[0] } ? data.first(1) : data
      end

      # Lists the loop files in +dir+ (recursively) with their tempo,
      # beats, and key from ACID chunks, tags, and file and folder names,
      # without decoding any audio (Sample::LoopInfo); filters by +bpm+ (a
      # number within 1%, or a Range), +key+ (:Am, or an Array; any
      # spelling: :"A#m" finds :Bbm), and +beats+.  +detect: true+ (or
      # :bpm, :key) decodes the files whose tempo or key nothing gave and
      # detects them (Sample#detect_tempo, Sample#detect_key; slow on a big
      # folder the first time, remembered after).  Reads only: never writes
      # to the files.  Returns a Sample::LoopInfo::List: `list[3].sample`
      # reads one as a Sample.
      #
      #     loops '~/Loops/Funk'
      #     l = loops('~/Loops', bpm: 90..100, key: [:Am, :C])
      #     loops('~/Loops/Pads', key: :Am, detect: :key)   # keys from the audio too
      #     bg :brk, l[0].sample.follow
      def loops(dir = '.', bpm: nil, key: nil, beats: nil, recursive: true, detect: false)
        Sample::LoopInfo.list(dir, bpm: bpm, key: key, beats: beats, recursive: recursive, detect: detect)
      end

      # Records live audio into a Sample from a launch point (now by
      # default; `on: :bar`, `at: bar(9)`) for +length+ (a Duration, Length,
      # or bars): the master bus (+from+ :master), or any node (+from+ a
      # graph, e.g. `input` or a synth; it is played silently by a
      # background player).  Returns a Sampler::AudioCapture: `cap.sample`
      # is the Sample once it is done (`cap.done?`, `cap.wait`).
      #
      #     cap = capture_audio(4.bars, on: :bar)
      #     loop = cap.wait.sample.looped
      def capture_audio(length, from: :master, root: 60, at: nil, on: nil, in: nil)
        point = LaunchPoint.of(binding) or return nil
        session = Session.current
        length = length.bars if length.is_a?(Numeric)
        frames = Length.samples(length, sample_rate: session.sample_rate, transport: session.transport).round
        raise ArgumentError, "A capture needs a positive length (got #{length.inspect})" unless frames > 0

        cap = Sampler::AudioCapture.new(frames, root: root, bpm: session.transport.bpm, channels: from == :master ? session.channels : 1)
        if from == :master
          session.capture_audio(frames, output: cap, at: point, start_time: point.given? ? nil : Session.context&.time)
          session.ensure_running
        else
          raise ArgumentError, "capture_audio records :master or a graph node (got #{from.inspect})" unless from.respond_to?(:sample)
          bg(:"capture_#{cap.object_id}", GraphNode::CaptureTap.new(from, cap), at: point)
        end
        cap
      end

      # Breaks that ship with mb-sound: name => [file under mb-sound's
      # presets/ (GraphIO.library_presets_dir), what it is].  Synthesized
      # by the library (no records; safe to share).
      BREAKS = {
        jungle: [
          'jungle_breaks.mbg/assets/jungle_record.flac',
          'two bars of a funk break on a tuned-up TR-808, pressed at 138.75 BPM through a small room, ' \
          '12-bit (the record the jungle_breaks instrument plays; demo :memory_card)',
        ],
      }.freeze

      # The drummer each shipped break was played from (grid rows in
      # sixteenths; jungle: bin/synths/jungle.rb's .jungle_record), so
      # generators know where its kicks, snares, and ghosts are (#chops).
      BREAK_DRUMMERS = {
        jungle: {
          kick:     'X.....x...X.....|X.x.......X..x..',
          snare:    '....X..3.3..X..3|.3..X..3....X.3.',
          hat:      'x.x.x.x.x.xxx.x.|x.x.x.x.x.x.x.xx',
          open_hat: '..............x.|......x.........',
        }.freeze,
      }.freeze

      # The drummer rows (BREAK_DRUMMERS) of +slices+ when they are a
      # shipped break cut into its sixteenths (`breakbeat(:jungle).slices(32)`,
      # names allowed), else nil.
      def self.break_drummer(slices)
        s = slices.sample
        return nil unless s.lineage.nil? && s.file && (name = breakbeat_name(s.file))
        rows = BREAK_DRUMMERS[name] or return nil
        steps = rows.values.first.delete('|').length
        root = slices
        root = root.lineage[0] while root.lineage && root.lineage[1] == :name && root.lineage[0].is_a?(Sample::Slices)
        root.lineage && root.lineage[1] == :slices && root.lineage[2] == [steps] && root.lineage[3].empty? ? rows : nil
      end

      # A break that ships with mb-sound (see BREAKS): a Sample with its
      # tempo, to slice and chop (`breakbeat(:jungle).slices(32)`, then
      # `brk.chop(:k, T, [:s, 2], brk[:s].rev)`).  Prints as
      # `breakbeat(:jungle)` in graphs and documents.
      #
      #     brk = breakbeat.slices(32).name(k: 0..1, s: 4..5)
      #     play brk.chop(:k, T, :s, T).transpose(3).loop
      def breakbeat(name = :jungle)
        file, = BREAKS.fetch(name) {
          raise ArgumentError, "No break #{name.inspect} (breaks: #{BREAKS.keys.map(&:inspect).join(', ')})#{Form.suggest(name, BREAKS.keys)}"
        }
        Sample[File.join(GraphIO.library_presets_dir, file)]
      end

      # The BREAKS name of the file at +path+ (nil for other files), for
      # printing samples as `breakbeat(:name)`.
      def self.breakbeat_name(path)
        full = File.expand_path(path.to_s)
        BREAKS.find { |_, (file, _)| File.expand_path(file, GraphIO.library_presets_dir) == full }&.first
      end

      # An SFZ instrument (Sampler::Instrument) from +path+ (see
      # Sampler::SFZ), its voices reading tables at level spacing +mips+
      # (:octave by default, the lighter one for big sets; :raw with +taps+
      # as for #sf2).  +ends+ as for
      # #sf2: voices of a file with an amplitude envelope end once their
      # sound has finished (:envelope), or with their samples (:sample).
      #
      #     piano = sfz('piano/piano.sfz')
      #     synth(midi) { |v| piano.play(v) }
      def sfz(path, name: nil, mips: :octave, taps: nil, ends: Sampler::Instrument::DEFAULT_ENDS, transpose: 0, tune: nil)
        transpose = Sampler::Instrument.tune_alias('sfz', transpose, tune)
        Sampler::Instrument.check_mips(mips, 'sfz')
        Sampler::SFZ.load(path, name: name, mips: mips, taps: taps, ends: ends).transpose(transpose)
      end

      # A SoundFont 2 instrument (Sampler::Instrument) from +path+ (see
      # Sampler::SF2): +preset+ a GM program number in bank 0 (0 is the
      # piano), [bank, program] ([128, 0] the GM drum kit), or a name
      # ('Strings'; exact, else the one name containing it).  Without a
      # preset, the SF2::Font: `font.presets` lists them, `font[0]`,
      # `font['Pad']`, `font[128, 0]` choose one, and `font.play(v)` plays
      # the first.  Voices read tables at level spacing +mips+ (:octave by
      # default; :raw reads the raw frames through a stretched sinc of
      # +taps+ taps, with no tables to build: Instrument#play); +attenuation+ scales the font's initialAttenuation (0.4,
      # the factor of the original hardware and most players, by default; 1.0 for the
      # specification's own centibels); +wheel+ false leaves out the default
      # vibrato from the mod wheel and aftertouch (one LFO per voice).
      # +pairs+ :linked plays left and right zones whose stereo link the file
      # lost as two hard-panned mono layers, as before piano-cost-1 (the
      # default :all joins them into one stereo sample: the same samples
      # with half the voices).  +ends+ :envelope (the default since
      # voice-ends-1) ends voices once their sound has finished (the volume
      # envelope done, or a one-shot sample ended under a long release), so
      # idle synth lanes sleep; :sample keeps the earlier behavior, where a
      # looped piano's lanes render silence for good (Instrument#play's
      # +ends+ says what differs).
      #
      #     sf2('GM.sf2').presets
      #     piano = sf2('GM.sf2', preset: 0)
      #     synth(midi) { |v| piano.play(v) }
      #     bg :kit, beat.sampler(sf2('GM.sf2', preset: [128, 0]), voices: 8)
      #
      # A +path+ without a slash that isn't a file here is a font's name,
      # found on the SoundFont search path (Sampler::FontPath:
      # $MB_SOUND_SOUNDFONTS, then the system's SoundFont folders):
      # `sf2('Black_Pearl')` plays Black_Pearl_4_LV2.sf2 wherever it is
      # installed, and prints and saves as the name.  A drum kit preset
      # plays drum roles mapped to its keys (Drums::Roles; +roles+ false
      # plays the font's own keys).
      #
      #     sf2('Black_Pearl')                         # an acoustic kit by name
      #     sf2('FluidR3_GM', preset: [128, 8])        # GM's Room kit
      #
      # +dc+ :remove (the default since sf2-dc-1) puts a one-pole highpass
      # at 10 Hz (Sampler::Instrument::DC_CUTOFF) on the instrument's
      # output, after its voices sum (one per channel, ~2 µs a buffer), so
      # samples carrying an offset (many FluidR3 pads, leads, and synth
      # strings) play centered on zero and leave a driven master its
      # headroom; :keep plays the voices as they are, as before.  The
      # highpass is in the synths #sampler and tracks build; a voice block
      # calling `inst.play(v)` itself gets no filter (add `.hp1(10)` after
      # the synth).
      #
      #     sf2('FluidR3_GM', preset: 'Warm Pad', dc: :keep)   # the offset as the font has it
      #
      # +transpose+ (semitones, or an Interval: -12.st) pitches every note
      # (Sampler::Instrument#transpose; `sf2(...).transpose(-12)` is the
      # same); +tune+ is another name for it, the word the library kits'
      # tune knob uses, and prints as transpose:.
      #
      #     sf2('FluidR3_GM', preset: 'Choir', transpose: -12)   # an octave down
      #     sf2('FluidR3_GM').presets('pad')                    # the presets named with "pad"
      def sf2(path, selector = nil, preset: selector, name: nil, mips: :octave, taps: nil, attenuation: Sampler::SF2::EMU_ATTENUATION, wheel: true, roles: true,
              pairs: :all, ends: Sampler::Instrument::DEFAULT_ENDS, dc: :remove, transpose: 0, tune: nil)
        transpose = Sampler::Instrument.tune_alias('sf2', transpose, tune)
        dc = Sampler::Instrument.dc_option(dc, 'sf2')
        font = Sampler::SF2.open(path)
        return font if preset.nil? && name.nil? && mips == :octave && taps.nil? && attenuation == Sampler::SF2::EMU_ATTENUATION && wheel && roles && pairs == :all &&
                       ends == Sampler::Instrument::DEFAULT_ENDS && dc == :remove && transpose == 0
        font.instrument(preset, name: name, mips: mips, taps: taps, attenuation: attenuation, wheel: wheel, roles: roles, pairs: pairs, ends: ends, dc: dc,
                                transpose: transpose, path: path)
      end
      alias soundfont sf2

      # Lists the SoundFonts installed here (the folders Sampler::FontPath
      # searches), each with its size and folder; #sf2 loads one by its name.
      # Returns their names, an Array of what to give #sf2.
      #
      #     soundfonts                        # what is here
      #     sf2(soundfonts.first).presets     # the sounds in the first one
      def soundfonts
        Sampler::FontPath::Listing.new(Sampler::FontPath.installed, Sampler::FontPath.dirs)
      end

      # A chop pattern for +slices+ (see Sample::Slices#chop), or of a
      # drummer (a grid or drum clip: Sequence::Chop, Clip#chop), in the
      # same steps.  +reverse+ and +pitch+ are for drummers (Sequence::Chop).
      #
      #     amen = chop(brk, :k, T, :h, :g, [:s, 2], brk[:s].rev)
      #     tr909(chop(drummer, 0, T, 2, 7, 4, T, 6, 7, 8, 9, 10, T, 12, 13, [12, 0, rev: true], 15))
      def chop(slices, *steps, per: 1/16r, reverse: nil, pitch: nil)
        case slices
        when Sample::Slices
          raise ArgumentError, 'reverse: and pitch: are for drummer chops; slices play reversed and pitched steps for real' if reverse || !pitch.nil?
          slices.chop(*steps, per: per)
        when Sequence::Clip, Sequence::Kit
          slices.chop(*steps, per: per, reverse: reverse || :mark, pitch: pitch.nil? ? :mark : pitch)
        else
          # (ux-friction-10: the maintainer's `chop d` with d from #read; the
          # message printed both whole channels)
          hint = if slices.is_a?(Sample) then ' (a Sample: slice it first, chop(rec.slices(16), ...))'
                 elsif SamplerMethods.audio_channels?(slices) || slices.is_a?(String) then ' (a sound: slice it first, chop(Sample[it].slices(16), ...))'
                 end
          raise ArgumentError, "chop takes slices (rec.slices(16)) or a drummer (a grid or drum clip) first, got #{SamplerMethods.brief(slices)}#{hint}"
        end
      end

      # A synth playing MIDI +source+ (a clip, stream, file, live MIDI) on
      # +instrument+ (a Sampler::Instrument, Sample, Slices, SoundFont, a
      # sound file's path, or audio as #read gives it: an Array of
      # channels) with +voices+ (1 by default; see
      # Sampler::Instrument#sampler).
      #
      # With one argument, the instrument a track plays from the keys
      # (ux-friction-10: the maintainer's `sampler 'take.flac'`,
      # `sampler(rec)`, and `sampler(:q, rec)`): a Sample (or a path, or
      # #read's channels) on every key from its root (Sample#instrument),
      # Slices on their keymap.
      #
      #     bg :breaks, sampler(amen, brk)
      #     track :keys, sampler('take.flac')    # then arm :keys (or bg :keys, clip)
      def sampler(source, instrument = (one = true; nil), voices: 1, **options, &block)
        if one
          unless options.empty? && block.nil? && voices == 1
            raise ArgumentError, 'sampler(sound) is the instrument alone and takes no options; sampler(clip, sound, voices: 4) plays a clip on it'
          end
          return SamplerMethods.instrument_of(source) {
            'sampler takes a source and an instrument (sampler(clip, sample)), or one sound for its instrument on the keys ' \
              "(sampler(Sample['take.flac']), sampler('take.flac')); got #{SamplerMethods.brief(source)}"
          }
        end

        SamplerMethods.check_sampler_source(source)
        inst = SamplerMethods.instrument_of(instrument, keys: false) {
          "Give sampler an Instrument, Sample, Slices, or sound file second (got #{SamplerMethods.brief(instrument)})"
        }
        inst.sampler(source, voices: voices, **options, &block)
      end

      # The Sampler::Instrument for +sound+ (#sampler's instrument): an
      # Instrument, Slices (their keymap), a Sample, a SoundFont (its first
      # preset), a sound file's path, or audio data as #read gives it (an
      # Array of channels, or a Numo array).  A sound becomes
      # Sample#instrument (notes end at their note-offs) with +keys+ (the
      # instrument alone, for a track's keys), else Sample#to_instrument
      # (each note plays to the end, as `sampler(clip, sample)` always has).
      # Raises ArgumentError with the block's message for anything else.
      def self.instrument_of(sound, keys: true)
        case sound
        when Sampler::Instrument then sound
        when Sample::Slices then sound.instrument
        when Sampler::SF2::Font then sound.instrument
        else
          sample = case sound
                   when Sample then sound
                   when String, Pathname then Sample[sound]
                   else
                     raise ArgumentError, yield unless audio_channels?(sound)

                     Sample[sound]
                   end
          keys ? sample.instrument : sample.to_instrument
        end
      end

      # True for audio as #read gives it: a Numo array, or a nonempty Array
      # of them (one per channel).
      def self.audio_channels?(v)
        v.is_a?(Numo::NArray) || (v.is_a?(Array) && !v.empty? && v.all?(Numo::NArray))
      end

      # +v+ for a message: audio data by its size (the console printed whole
      # arrays before), anything else inspected and cut to a line.
      def self.brief(v)
        if audio_channels?(v)
          chans = v.is_a?(Array) ? v : [v]
          return "#{chans.length} channel#{'s' if chans.length != 1} of #{chans.first.size} samples (audio; Sample[it] makes a Sample)"
        end
        text = v.inspect
        text.length > 100 ? "#{text[0, 97]}..." : text
      end

      # Raises with the working form when #sampler's +source+ (what plays
      # the keys) is a sound or a name instead (ux-friction-10: the
      # maintainer's `sampler(z, z)`, `sampler(:q, z)`, and
      # `sampler(keys, z)` said "Cannot make a MIDI stream from ...").
      def self.check_sampler_source(source)
        sound = source.is_a?(Sample) || source.is_a?(Sample::Slices) || source.is_a?(Sampler::Instrument) || audio_channels?(source)
        keys = source.class.name.to_s.start_with?('MB::Sound::UI::')
        return unless sound || keys || source.is_a?(Symbol)

        name = source.is_a?(Symbol) ? source.inspect : ':keys'
        first = if sound then 'the first is what plays the sound (a clip, midi, a MIDI file), the second the sound'
                elsif keys then 'the screen\'s keyboard plays a track'
                else "the first is what plays the sound (a clip, midi, a MIDI file), not a name"
                end
        raise ArgumentError, "sampler(source, instrument): #{first}; for a sound on #{name}'s keys: " \
                             "track #{name}, sampler(sound) (or sound.instrument), then arm #{name} or bg #{name}, clip"
      end

      # A lane of audio regions on the timeline: sounds at a bar or at a
      # second (`regions([vox, 12.5.seconds])`) (regions-1;
      # GraphNode::RegionPlayer, one per channel in a Channels bundle for
      # stereo samples or +channels+): each row is [sample, at, length,
      # { offset:, gain:, transpose:, fade_in:, fade_out:, curve_in:,
      # curve_out: }] (see MB::Sound::Region; positions and lengths in
      # whole notes like `events(...)` rows, or Durations and Lengths;
      # length nil plays to the source's end; offset is source seconds),
      # or a Region.  Overlapping regions add (with fades, a crossfade).
      # Seeks and launches landing inside a region play it from the source
      # sample an uninterrupted run is on.  +align+ :timeline places
      # regions from bar 1, :launch from the graph's launch.  Plays as a
      # graph (`bg :vox, lane`, `track :vox, lane`); never ends (`until`).
      #
      #     vox = Sample['take3.flac']
      #     lane = regions(
      #       [vox, 0r, 2r, { offset: 1.5, fade_out: 1/4r, curve_out: :slow }],
      #       [vox, 7/4r, 2r, { offset: 8, gain: -3.db, fade_in: 1/4r, curve_in: :fast }],   # a crossfade
      #       [breakbeat(:jungle), 4r, nil],
      #     )
      #     bg :vox, lane
      def regions(*rows, channels: nil, align: :timeline)
        raise ArgumentError, 'regions takes one or more rows ([sample, at, length, { options }])' if rows.empty?
        list = rows.map { |r| Region.row(r) }
        n = channels.nil? ? list.map { |r| r.sample.channel_count }.max : Integer(channels)
        raise ArgumentError, "channels: is 1 or more (got #{channels.inspect})" unless n >= 1
        data = {}
        players = Array.new(n) { |c| GraphNode::RegionPlayer.new(list, channel: c, align: align, data: data) }
        n == 1 ? players[0] : MB::Sound.channels(*players)
      end
    end
  end
end
