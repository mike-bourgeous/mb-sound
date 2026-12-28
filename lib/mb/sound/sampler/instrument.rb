module MB
  module Sound
    module Sampler
      # Samples mapped to keys, velocities, and round robins (SFZ's
      # regions), played by GraphNode::SamplerVoice: each note-on plays the
      # first region whose keys, velocities, and round-robin slot match,
      # pitched by its note's pitch mark too (Seq::Step#pitch: chop hits).
      # With a +split+ key, notes from it up play the region last played
      # below it, chromatically from the split key (a split keyboard:
      # slices on the low keys, the last slice played as an instrument
      # above; see Sample::Slices#keymap).
      #
      #     inst = Sampler::Instrument.new { |i|
      #       i.region soft, keys: C1..B3, vel: 0..63, root: C3
      #       i.region hard, keys: C1..B3, vel: 64..127, root: C3
      #       i.region snare1, keys: D2, seq: [1, 2]           # round robin 1 of 2
      #       i.region snare2, keys: D2, seq: [2, 2]
      #     }
      #     synth(midi) { |v| inst.play(v) * v.env(0.002, 0.2, 0.8, 0.3) }
      class Instrument
        # One region: a Sample with where and how it plays (see #region).
        Region = Struct.new(:sample, :keys, :vel, :seq, :rand, :root, :keytrack, :veltrack, :tune, :gain, :offset, :pan, :group, :off_by, keyword_init: true)

        # The regions, in match order.
        attr_reader :regions

        # The split key (a note number) or nil (see the class description).
        attr_reader :split

        # The level spacing voices read the samples' tables with by default
        # (Wavetable mips: :default, :octave, ...; sfz instruments :octave),
        # or :raw: the raw frames through a stretched sinc of #taps taps, with
        # no table to build (see #play).
        attr_reader :mips

        # The taps of the stretched sinc :raw reads use (nil: RAW_TAPS).
        attr_reader :taps

        # The stretched sinc's taps for `mips: :raw` unless an instrument or
        # a voice says otherwise: 44 at 44.1 kHz keeps images under -65 dB
        # with a passband flat to 18 kHz (the sampler-read study's E18-65).
        # Measured worst images over -24..+12 semitones (sampler-reader-1):
        # 44.1 kHz data 38 / 44 / 54 taps -57 / -68 / -86 dB; 48 kHz data
        # 30 / 34 / 42 taps -59 / -68 / -87 dB.
        RAW_TAPS = 44

        # The envelope #play multiplies in: [attack, decay, sustain,
        # release] (from SFZ ampeg_*), a Hash of Notes#env options (SF2
        # volume envelopes: segments:, release_at:, sensitivity:), or nil.
        attr_reader :envelope

        # A lowpass #play applies after the envelope ({ cutoff: Hz,
        # quality: }; SF2 initialFilterFc/Q), or nil.
        attr_reader :filter

        # The Instruments layered (each note plays a region of every layer;
        # see .layered), or nil.
        attr_reader :layers

        # Per-voice modulation for SoundFont-style instruments, or nil: a
        # Hash of +sources:+ ({ name => { env: Notes#env options } (0..1) or
        # { lfo: Hz, delay: s, depth: d, wheel: w, pressure: p } (a key-synced
        # triangle, -d..d, plus mod wheel × w and aftertouch × p) }), and
        # destinations +pitch:+ and +cutoff:+ ([[source name, cents per unit
        # of the source], ...]) and +volume:+ ([[source name, centibels of
        # attenuation per unit]]).  Any value may be a ZoneMap.  Cutoff
        # modulation needs a #filter.
        attr_reader :modulation

        attr_reader :name, :lineage

        # How long a reversed hit lasts (#reversed, #play's +reverse+): a
        # sixteenth note, like a reversed slice of a break cut in
        # sixteenths, so it rises into the next step.
        REVERSE_LENGTH = 1/16r

        # The fade-in (seconds) at a trimmed reversed hit's start (#reversed),
        # where the cut lands inside the sound.
        REVERSE_FADE = 0.002

        # This instrument with every region's sample reversed (views; keys,
        # velocities, tuning, envelope, and filter kept; start offsets
        # dropped), each first trimmed to +length+ (seconds or a Length; the
        # whole sample if nil or longer) with a REVERSE_FADE fade-in: what
        # #play plays reverse-marked notes on, the head of each hit
        # backwards (a snare's tail would take a second to rise).  Made once
        # per length.
        def reversed(length = nil)
          samples = length && (length.is_a?(Integer) ? length : Length.samples(length, sample_rate: 48000).round)
          @reversed ||= {}
          @reversed[samples] ||= if @layers
                                   Instrument.new(layers: @layers.map { |l| l.reversed(samples) }, mips: @mips, taps: @taps, name: @name && "#{@name} reversed", drum_map: @drum_map,
                                                  ends: @ends, dc: @dc)
                                 else
                                   regions = @regions.map { |r|
                                     s = r.sample
                                     s = s.trim(0...samples).fade(in: REVERSE_FADE) if samples && s.length > samples
                                     r.dup.tap { |c| c.sample = s.rev; c.offset = 0 }.freeze
                                   }
                                   Instrument.new(regions, split: @split, mips: @mips, taps: @taps, envelope: @envelope, filter: @filter, modulation: @modulation,
                                                           name: @name && "#{@name} reversed", drum_map: @drum_map, ends: @ends, dc: @dc)
                                 end
        end

        # The samples (at 48 kHz) of REVERSE_LENGTH at the build-time tempo
        # (Sequence.current_transport).
        def self.reverse_samples
          (Sequence.current_transport.seconds(Sequence::Duration.whole_notes(REVERSE_LENGTH)) * 48000).round
        end

        # The Drums::Roles::Map that moved this kit's keys (#remap_keys;
        # SoundFont drum kits), or nil.
        attr_reader :drum_map

        # When #play's voices end by default: :envelope (DEFAULT_ENDS; also
        # once the #envelope has finished, or a one-shot sample has ended
        # under it) or :sample (only when the sample ends; a looped one
        # never does).  See #play's +ends+.
        attr_reader :ends

        # Whether #sampler removes DC from the summed voices: :remove (a
        # one-pole highpass at DC_CUTOFF per output channel, after the
        # voices sum; SoundFont instruments by default) or :keep (no filter;
        # every other instrument by default).  See DC.
        attr_reader :dc

        # Creates an instrument from +regions+ (Regions), then calls the
        # block (if any) with the instrument to add regions (#region) before
        # it is frozen.  +split+: a key (Note or number) for a split
        # keyboard, or nil; +mips+: the voices' default table level spacing;
        # +dc+: :keep or :remove (see #dc).
        def initialize(regions = [], split: nil, mips: :default, taps: nil, envelope: nil, filter: nil, modulation: nil, name: nil, lineage: nil, layers: nil, drum_map: nil,
                       ends: DEFAULT_ENDS, dc: :keep)
          raise ArgumentError, "ends: is :sample or :envelope (got #{ends.inspect})" unless ENDS.include?(ends)

          @ends = ends
          @dc = Instrument.dc_option(dc, 'Sampler::Instrument')
          @drum_map = drum_map
          @reversed = nil # (#reversed)
          @layers = layers&.dup&.freeze
          raise ArgumentError, 'Layers are Sampler::Instruments' if @layers && !@layers.all?(Instrument)
          regions = @layers.flat_map(&:regions) if @layers
          @regions = regions.dup
          @split = split.nil? ? nil : Sample.note_number(split).round
          raise ArgumentError, "The split key must be 0 to 127 (got #{@split})" if @split && !@split.between?(0, 127)
          @mips = mips
          @taps = taps.nil? ? nil : Wavetable::StretchedSinc.check_taps(taps)
          @envelope = case envelope
                      when nil then nil
                      when Hash then envelope.dup.freeze
                      else envelope.map(&:to_f).freeze
                      end
          @filter = filter.nil? ? nil : { cutoff: setting(filter[:cutoff]), quality: setting(filter[:quality] || 0.7071067811865476) }.freeze
          @modulation = modulation.nil? ? nil : deep_freeze(modulation)
          @coverage = nil
          @choke_map = nil
          @wake_table = nil
          @coverage_share = nil
          if @modulation
            unknown = @modulation.keys - %i[sources pitch cutoff volume]
            raise ArgumentError, "Unknown modulation keys #{unknown.inspect} (sources, pitch, cutoff, volume)" unless unknown.empty?
            missing = %i[pitch cutoff volume].flat_map { |d| Array(@modulation[d]).map(&:first) } - (@modulation[:sources] || {}).keys
            raise ArgumentError, "Modulation names unknown sources #{missing.uniq.inspect}" unless missing.empty?
          end
          @name = name
          @lineage = lineage
          @building = true
          yield self if block_given?
          @building = false
          @regions.freeze
          raise ArgumentError, 'An instrument needs at least one region' if @regions.empty?
          rows = @regions.filter_map { |r| [*r.keys, *r.vel, r.group, r.off_by] if r.group || r.off_by }
          @choke_map = rows.empty? ? nil : ChokeMap.new(rows)
        end

        # Adds a region playing +sample+ (while building; see .new):
        # - keys: a Range of keys (Notes or numbers) or one key
        # - vel: a Range of MIDI velocities (0..127) or of 0..1 Floats
        # - seq: [position, count] sequential round robin (SFZ seq_position,
        #   seq_length; counted per key and voice)
        # - rand: a Range within 0...1 (SFZ lorand/hirand; one random draw
        #   per note-on, seeded per voice)
        # - root: the key playing the sample at its own pitch (the sample's
        #   #root by default)
        # - keytrack: semitones of pitch per key (1; 0 for drums and slices)
        # - veltrack: 0 (velocity doesn't change the level) to 1 (level
        #   (velocity)², SFZ's amp_veltrack 100)
        # - tune: semitones added; gain: linear gain; offset: a start
        #   position into the sample (see Sample#position)
        # - pan: -1 (left) to 1 (right), equal power with 0 dB in the
        #   middle for mono samples, a balance for stereo ones; any pan
        #   makes the instrument stereo
        # - choke: a choke group (a Symbol or Integer; 0 and nil are none):
        #   a note-on in the group cuts every other sounding note of the
        #   group on its MIDI channel (the SF2 exclusive class: an open hat
        #   cut by the closed and pedal hats), the same as +group:+ and
        #   +off_by:+ both set to it
        # - group: the choke group the region's note-ons belong to;
        #   off_by: the group whose note-ons cut the region's notes (SFZ's
        #   group= and off_by=)
        # Chokes take Envelope::CHOKE_TIME (3 ms, as for drum kits) from
        # the exact note-on sample, in synth voices (#play with a Synth
        # lane's Notes; the synth's allocator chokes the lanes, see
        # MIDI::Allocator#add_chokes).
        def region(sample, keys: 0..127, vel: 0..127, seq: nil, rand: nil, root: nil, keytrack: 1, veltrack: 0, tune: 0, gain: 1.0, offset: 0, pan: 0,
                   choke: nil, group: nil, off_by: nil)
          raise FrozenError, 'Add regions while building the instrument (in its block)' unless @building
          sample = Sample[sample]
          keys = keys..keys unless keys.is_a?(Range)
          lo = keys.begin.nil? ? 0 : Sample.note_number(keys.begin).round
          hi = keys.end.nil? ? 127 : Sample.note_number(keys.end).round - (keys.exclude_end? ? 1 : 0)
          vel = vel..vel unless vel.is_a?(Range)
          vlo, vhi = [vel.begin || 0, vel.end || 127].map { |v| v.is_a?(Float) && v <= 1 ? (v * 127).round : Integer(v) }
          vhi -= 1 if vel.exclude_end? && vel.end
          if seq
            seq = Array(seq).map { |x| Integer(x) }
            raise ArgumentError, "seq: is [position, count] with 1 <= position <= count (got #{seq.inspect})" unless seq.length == 2 && seq[0] >= 1 && seq[0] <= seq[1]
          end
          if rand
            raise ArgumentError, "rand: is a Range within 0..1 (got #{rand.inspect})" unless rand.is_a?(Range)
            rand = [(rand.begin || 0).to_f, (rand.end || 1).to_f]
          end
          group = choke_group(group.nil? ? choke : group, :group)
          off_by = choke_group(off_by.nil? ? choke : off_by, :off_by)
          @regions << Region.new(
            sample: sample, keys: [lo.clamp(0, 127), hi.clamp(0, 127)], vel: [vlo.clamp(0, 127), vhi.clamp(0, 127)], seq: seq, rand: rand,
            root: root.nil? ? nil : Sample.note_number(root), keytrack: keytrack.to_f, veltrack: veltrack.to_f,
            tune: Interval.semitones(tune).to_f, gain: Decibels.typed_gain(gain, "a region's gain").to_f, offset: sample.position(offset).to_f, pan: Float(pan).clamp(-1.0, 1.0),
            group: group, off_by: off_by
          ).freeze
          self
        end

        # Every Sample the instrument plays.
        def samples
          @regions.map(&:sample).uniq
        end

        # The most channels of any sample (2 if any region is panned).
        def channel_count
          n = samples.map(&:channel_count).max
          n < 2 && @regions.any? { |r| r.pan.to_f != 0 } ? 2 : n
        end

        # True if every sample is a one-shot (voices stay busy until the
        # sample ends; see Sample::LOOP_MODES).
        def one_shot?
          samples.all?(&:one_shot?)
        end

        # The choke groups of the regions as a ChokeMap, or nil when no
        # region has a group or off_by (see #region).
        attr_reader :choke_map

        # True if any sample loops only while its note is held.
        def release_loop?
          samples.any? { |s| s.loop_mode == :release }
        end

        # [specs, regions DFloat] for the kernel for channel +c+ at
        # +sample_rate+ (see FastSampler.play), with level spacing +mips+ and
        # +interpolation+ for every region, or (nil) each sample's own
        # (Sample#read_as: the lofi presets read drop-sample with no levels),
        # else #mips and Sampler::INTERPOLATION.
        #
        # With a Sampler::Reach (+reach+), only the tables of regions on its
        # keys are built; the other slots hold Reach.placeholder's spec (the
        # same slots and rows as without it).  +slots+ true returns, third,
        # each slot's [index, [regions], mips, interpolation, [region
        # indices], speed reach or nil] (Reach#cover fills the placeholders later).  A table built here gives the GVL
        # to other threads (Thread.pass) before the next one: building a
        # kit's tables takes seconds and holds it otherwise.
        #
        # +up+ (semitones, or nil for every level; sampler-reach-2) builds
        # only the levels each table's regions read up to +up+ semitones
        # above their highest key (#speed_reach; Wavetable#kernel_spec's
        # +reach+): the voice's transpose and its pitch inputs' bound.  An
        # instrument with a split key builds every level (the split region
        # plays at any key).
        def kernel_tables(c, sample_rate, mips: nil, interpolation: nil, taps: nil, reach: nil, slots: false, up: nil)
          raise ArgumentError, 'A layered instrument plays through its layers (see #play)' if @layers
          stereo = channel_count == 2
          # (one slot per sample table: an Audio's table per channel and
          # spacing, as Sample::Audio#table keeps them, and interpolation)
          index = {}
          list = []
          slot_of = ->(r, k, s, m, interp) {
            i = index[[s.audio.object_id, c % s.channel_count, m, interp]] ||= (list << [r.sample, m, interp, [], []]).length - 1
            list[i][3] << r
            list[i][4] << k
            i
          }

          taps = Wavetable::StretchedSinc.check_taps(taps || @taps || RAW_TAPS)
          rows = @regions.each_with_index.map { |r, k|
            s = r.sample
            m = mips.nil? ? (s.mips.nil? ? @mips : s.mips) : mips
            asked = interpolation || s.interpolation
            if m == :raw
              # (the raw frames through a stretched sinc of +taps+: the slot's
              # interpolation is its tap count; see .table_spec)
              raise ArgumentError, "#{s}: mips: :raw reads with its own sinc (taps:), not interpolation: #{asked.inspect}; give a level spacing (mips: :octave) with interpolation:" if asked
              interp = taps
              code = Wavetable::STRETCHED_SINC
            else
              interp = (asked || Sampler::INTERPOLATION).to_sym
              code = Wavetable::INTERPOLATIONS.fetch(interp) { raise ArgumentError, "Unknown interpolation #{interp.inspect}" }
            end
            row(s, slot_of.(r, k, s, m, interp), sample_rate, keys: r.keys, vel: r.vel, seq: r.seq, rand: r.rand, root: r.root || s.root, keytrack: r.keytrack,
                veltrack: r.veltrack, tune: r.tune, gain: r.gain * (stereo ? Instrument.pan_gain(r.pan.to_f, c, s.channel_count) : 1.0), offset: r.offset, interp: code)
          }
          rows = Numo::DFloat.cast(rows)
          speeds = up.nil? || @split ? [] : Instrument.speed_reach(rows, up)
          list.each_with_index { |(_, m, _), i| speeds[i] = nil if m == :raw } # (no levels to reach)
          tables = list.each_with_index.map { |(s, m, interp, regs, _), i|
            next Reach.placeholder_spec(sample_rate, interp) if reach && regs.none? { |r| reach.covers?(r) }
            Instrument.table_spec(s, c, m, sample_rate, interp, speeds[i])
          }
          out = [tables, rows]
          out << list.each_with_index.map { |(_, m, interp, regs, ks), i| [i, regs, m, interp, ks, speeds[i]] } if slots
          out
        end

        # The fastest speed (source samples per output sample) at which the
        # regions of each table (by the region rows' TABLE column; see
        # #kernel_tables) start a note, +up+ semitones above their highest
        # key: the kernel's base speed (Sampler::KernelRuby.note_on) for
        # the note number at the top of the key range (a number rounding
        # to the region's highest key, or to its lowest for a negative
        # keytrack), with a margin for rounding.  An Array by table index.
        def self.speed_reach(rows, up)
          k = KernelRuby
          out = []
          rows.shape[0].times do |j|
            r = rows[j, true].to_a
            kt = r[k::KEYTRACK]
            n = kt >= 0 ? r[k::HIKEY] + 0.5 : r[k::LOKEY] - 0.5
            sp = 2.0**(((n - r[k::ROOT]) * kt + r[k::TUNE] + up) / 12.0) * r[k::RATE] * (1 + 1e-9)
            t = r[k::TABLE].to_i
            out[t] = sp if out[t].nil? || sp > out[t]
          end
          out
        end

        # The kernel spec of sample +s+'s table for channel +c+ (see
        # #kernel_tables), with the levels a read up to +speed+ needs (nil:
        # every level; Wavetable#kernel_spec's +reach+), giving other
        # threads the GVL after building one.
        def self.table_spec(s, c, m, sample_rate, interp, speed = nil)
          audio = s.audio
          return audio.table(c % s.channel_count, :raw).sinc_spec(sample_rate, interp) if m == :raw # (+interp+: the taps)

          built = audio.table?(c % s.channel_count, m)
          spec = audio.table(c % s.channel_count, m).kernel_spec(sample_rate, interp, reach: speed)
          Thread.pass unless built
          spec
        end

        # A voice playing this instrument (GraphNode::SamplerVoice; a
        # Channels bundle of one per channel for stereo samples).  +source+
        # is a Notes (a synth's `v`), giving the trigger, note number,
        # frequency (bends and glides), gate, and pitch marks; or give
        # +trigger+ and +number+ (nodes or numbers) yourself.  A MIDI source that isn't a
        # Notes (a Clip, Stream, file) makes a synth (#sampler).
        #
        # Options: +transpose+ (semitones), +start+ (a 0..1 fraction of the
        # region, a number or node read at each note-on), +declick+ (samples
        # a re-struck note fades over; Sampler::DECLICK), +interpolation+
        # (Sampler::INTERPOLATION, :optimal6; :optimal for the earlier 4x
        # read; :none for the classic aliasing read), +mips+
        # (#mips by default; false for no band-limited levels), each nil
        # for each sample's own read (Sample#read_as; the lofi presets read
        # drop-sample with no levels, else Sampler::INTERPOLATION and
        # #mips), +seed+
        # (round robins), +freq+ (a node of Hz or a Pitch, instead of the
        # Notes' frequency), +gate+, +shift+ (semitones read at each
        # note-on, instead of the Notes' #pitch_mark).
        #
        # With an #envelope (SFZ, SF2), the voice is multiplied by
        # `source.env(*envelope)` (or `source.env(**envelope)`), then
        # lowpassed by the #filter, if any.  A layered instrument (.layered)
        # sums its layers' voices (the same seed for each).
        #
        # +steal_fade+ (on by default since 2026-10-16, after the
        # maintainer's A/B; false turns it off): fades a voice out over
        # Envelope::CHOKE_TIME (3 ms; or a length given instead of true) from
        # the exact sample its synth lane is choked: when the synth steals
        # the voice for a new note (the new note takes a spare lane; see
        # MIDI::Allocator), or at CC 120 (all sound off).  With false a
        # voice with no envelope (slices, plain samples, instruments without
        # SFZ/SF2 envelopes) rings on under the new notes until its sample
        # ends; voices with an envelope fade through the envelope's choke
        # either way (the fade also stops the voice afterwards, so a later
        # note on the lane has no declick tail of the old one).  A length
        # also sets how fast choke groups fade the voice.
        #
        # +lanes+ (tracker-1): the voice follows its MIDI channel's lanes
        # the way a tracker channel follows its effects, tick by tick: pitch
        # bend in semitones at the stream's bend range (a clip's bend lane
        # sends its range as RPN 0), CC 7 as a linear volume (0..1 of full;
        # velocity still picks velocity layers), CC 10 as the pan (stereo
        # out; balance for stereo samples), and CC 20 as the start of each
        # note (a 0..1 fraction of the region, read at the note-on: a
        # tracker's sample offset).  true steps on the exact event samples;
        # a length smooths each step over it (`lanes: 2.ms`); a Hash picks
        # some (`lanes: { pan: false, smooth: 2.ms }`; keys :bend, :volume,
        # :pan, :start, each true, false, or a CC number, :smooth, and :law,
        # the pan law: `law: :linear` is the trackers' -6 dB middle).
        # Tracker::Import's tracks play this way.
        #
        # +ends+ (piano-cost-1; the default since voice-ends-1: the
        # instrument's #ends, :envelope unless it was made with
        # `ends: :sample`, e.g. `sf2(path, preset: 0, ends: :sample)`):
        # :envelope ends a voice once its sound has finished (the volume
        # envelope idle at 0, or every sampler voice idle): where its synth
        # lane (or sub-lane) falls asleep after a cell of exact silence,
        # the sampler voices, the volume envelope, and the modulation
        # envelopes stop (Notes#end_voice_with), and the lane sleeps until
        # its next note.  The next note on that lane starts with its
        # envelopes from 0 (as a SoundFont player's new voice does), and,
        # since ended lanes are free again, the synth allocates notes to
        # them instead of stealing lanes that only looked busy (so a
        # re-struck key's release rings on its own lane rather than being
        # cut).  :sample, the behavior before voice-ends-1, keeps a voice
        # playing until its sample ends, and its synth lane awake while
        # any envelope moves: a looped sample (every zone of a SoundFont
        # piano) loops on at zero gain after the volume envelope has
        # finished, and a one-shot under a long release (SoundFont kits
        # release over 100 s) keeps its envelope releasing after the
        # sample has ended, so the lane renders silence for good (the next
        # note on it then starts under the old note's 64-sample declick
        # tail, and a kit hit attacks from the release level).
        # Instruments without an envelope ignore it.
        #
        # +resume+ (regions-1): at a content jump (a seek, `render(from:,
        # preroll: false)`, a looping clip launched or a form seeking
        # mid-section) inside a note that sounded before it in the content
        # playing now, the voice starts that note's sample where an
        # uninterrupted run would be (Notes#resumes?), instead of leaving it
        # silent and the old content's sample ringing on.  :auto (the
        # default) resumes for one-shot instruments without an envelope
        # (plain samples, slices, chop hits: an envelope wouldn't follow);
        # true for any instrument played from a voice, false for the old
        # behavior.  Only the newest note at the jump resumes (in a Synth,
        # on the lane its allocator gives it); a clip swap resumes nothing
        # from before the swap, and clips on their own clocks nothing.
        #
        # +reverse+ (chop-gen-2): notes with a reverse mark (Notes#reverse_mark:
        # a drummer chop's reversed step, or MIDI::Event::REVERSE_CC held on
        # live MIDI) play their region backwards: its first REVERSE_LENGTH
        # (a sixteenth at the tempo when the voice is built), reversed, so
        # it rises into the next step as a reversed slice does (#reversed:
        # the same regions with their samples trimmed and reversed, on a
        # second sampler voice taking those notes).  :auto (the default) reads marks when the
        # voice's source may carry them (MIDI.marked?: clips and generator
        # clips that make them), true always (live keyboards sending the
        # CC), false never.  A reversed note doesn't resume at a seek, and
        # a forward note doesn't cut a reversed one still ringing (they
        # play on separate voices).
        def play(source = nil, trigger: nil, number: nil, freq: :auto, gate: :auto, shift: :auto, start: nil, transpose: 0, declick: DECLICK,
                 interpolation: nil, mips: nil, taps: nil, seed: nil, steal_fade: true, lanes: false, resume: :auto, reach: nil, reverse: :auto, ends: nil)
          if source && !source.is_a?(MB::Sound::Notes)
            raise ArgumentError, "Play a sampler from a synth voice (v), trigger:/number:, or a MIDI source (got #{source.inspect})" unless midi_source?(source)
            return sampler(source, transpose: transpose, start: start, declick: declick, interpolation: interpolation, mips: mips, steal_fade: steal_fade, lanes: lanes,
                                   **(taps.nil? ? {} : { taps: taps }),
                                   **(resume == :auto ? {} : { resume: resume }), **(reverse == :auto ? {} : { reverse: reverse }), **(ends.nil? ? {} : { ends: ends }))
          end
          ends = @ends if ends.nil?
          raise ArgumentError, "ends: is :sample or :envelope (got #{ends.inspect})" unless ENDS.include?(ends)
          raise ArgumentError, "resume: is :auto, true, or false (got #{resume.inspect})" unless [:auto, true, false].include?(resume)
          raise ArgumentError, "reverse: is :auto, true, or false (got #{reverse.inspect})" unless [:auto, true, false].include?(reverse)
          resume = source && (resume == :auto ? resumes? : resume)
          if source && (reverse == true || (reverse == :auto && MIDI.marked?(source, :reverse)))
            # (forward notes on this voice, reversed ones on #reversed's)
            r = source.reverse_mark
            trig = trigger || source.trigger
            opts = { number: number, freq: freq, gate: gate, shift: shift, start: start, transpose: transpose, declick: declick, interpolation: interpolation,
                     mips: mips, taps: taps, seed: seed, steal_fade: steal_fade, lanes: lanes, reach: reach, reverse: false, ends: ends }
            fwd = play(source, trigger: trig * (1.0 - r), resume: resume, **opts)
            back = reversed(Instrument.reverse_samples).play(source, trigger: trig * r, resume: false, **opts)
            return fwd + back
          end

          if lanes
            raise ArgumentError, 'lanes: follows a synth voice\'s MIDI channel; play the instrument from a voice (v)' unless source
            lane = Instrument.lane_options(lanes)
            smooth = lane[:smooth]
            if lane[:bend] && freq == :auto
              # (the number of the latest note-on, not a chased one: a clip swap
              # mid-note leaves the sample's pitch alone, tracker-2)
              freq = Notes::Frequency.new(source.number(chase: resume ? :resume : false), offsets: [source.bend_semitones(nil, smooth: smooth)],
                                          sample_rate: source.sample_rate)
            end
            start ||= source.cc(lane[:start], smooth: false) if lane[:start]
            out = play(source, trigger: trigger, number: number, freq: freq, gate: gate, shift: shift, start: start, transpose: transpose, declick: declick,
                               interpolation: interpolation, mips: mips, taps: taps, seed: seed, steal_fade: steal_fade, resume: resume, reach: reach, ends: ends)
            out = out * source.cc(lane[:volume], default: 127, smooth: smooth) if lane[:volume]
            out = out.pan(source.cc(lane[:pan], range: -1.0..1.0, default: 64, smooth: smooth), law: lane[:law]) if lane[:pan]
            return out
          end

          if source
            trigger ||= source.trigger
            number ||= source.number
            freq = source.freq(marks: false, chase: resume ? :resume : false) if freq == :auto
            gate = release_loop? ? source.gate : nil if gate == :auto
            shift = source.pitch_mark if shift == :auto
          else
            raise ArgumentError, 'Give a synth voice (v) or trigger: and number:' unless trigger && number
            freq = nil if freq == :auto
            gate = nil if gate == :auto
            shift = nil if shift == :auto
          end
          freq = freq.oscillator_frequency if freq.is_a?(MB::Sound::Pitch)
          # A voice's own marked frequency (`freq: v.hz.glide(...)`) already
          # holds the pitch mark: don't add it again
          shift = nil if source && shift.equal?(source.pitch_mark) && freq.is_a?(MB::Sound::Notes::Frequency) && freq.number.respond_to?(:marks?) && freq.number.marks?

          seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)
          choke = source ? chokes_for(source) : nil
          choke ||= source.choke if steal_fade && source
          choke_time = steal_fade && steal_fade != true ? Length.seconds(steal_fade).to_f : nil
          raise ArgumentError, "steal_fade: is true, false, or a length above 0 (got #{steal_fade.inspect})" if choke_time && !(choke_time > 0)
          voice(source, trigger: trigger, number: number, freq: freq, gate: gate, shift: shift, start: start, transpose: transpose, declick: declick,
                        interpolation: interpolation, mips: mips, taps: taps, seed: seed, shared: {}, choke: choke, choke_time: choke_time, resume: resume, reach: reach,
                        ends: ends == :envelope && !source.nil?)
        end

        # The values of #play's +ends:+.
        ENDS = [:sample, :envelope].freeze

        # How voices end unless an instrument or a #play call says
        # otherwise (voice-ends-1, the maintainer's Bench verdict of
        # 2026-12-04: :envelope sounds the same or slightly smoother and
        # lets idle synth lanes sleep).  `ends: :sample` keeps the earlier
        # behavior.  Every default of the option (Instrument.new,
        # .layered, sf2, sfz) and the printing of instruments read this.
        DEFAULT_ENDS = :envelope

        # The values of the +dc:+ option (sf2-dc-1, the maintainer's
        # decision of 2026-12-06): :remove puts a one-pole highpass
        # (Filter::SVF :highpass1p, the filter of GraphNode#hp1) at
        # DC_CUTOFF on each output channel of #sampler's synth, after the
        # voices sum (one filter per channel, not per voice); :keep plays
        # the summed voices as they are.  SoundFont instruments remove DC by
        # default (many FluidR3 pads, leads, and synth strings carry an
        # offset in their samples); `sf2(..., dc: :keep)` plays them as
        # before.  +true+ and +false+ read as :remove and :keep.
        DC = [:remove, :keep].freeze

        # The corner (Hz) of the DC filter (see DC).  The maintainer's
        # criterion: summed with an unfiltered copy, the filter's phase may
        # cancel at most 1 dB at 25 Hz, aiming at 10 Hz.  At 10 Hz the sum
        # is 0.47 dB under two unfiltered copies at 25 Hz (the filter alone
        # -0.64 dB, leading by 21.8 degrees); the 1 dB limit is at about
        # 15.4 Hz (design/notes/sampler.md, "DC removal";
        # sampler_dc_spec.rb checks it).
        DC_CUTOFF = 10

        # +value+ as a DC value (:remove or :keep; true and false read as
        # those), raising for others with +what+ named.
        def self.dc_option(value, what)
          case value
          when :remove, true then :remove
          when :keep, false then :keep
          else raise ArgumentError, "#{what} dc: is :remove (a #{DC_CUTOFF} Hz highpass after the voices) or :keep (no filter), got #{value.inspect}"
          end
        end

        # True if #play resumes notes by default (+resume: :auto+): every
        # sample is a one-shot and no envelope would hold the voice back.
        def resumes?
          @layers ? @layers.all?(&:resumes?) : one_shot? && @envelope.nil?
        end

        # The voice for #play's resolved inputs; +shared+ keeps modulation
        # nodes that layers with the same settings share (one vibrato LFO
        # per note, not one per layer).
        #
        # A +layer+'s envelopes (the volume and modulation envelopes) ignore
        # notes its regions don't cover (gate and trigger masked by a
        # coverage ZoneValue), so an uncovered note-on doesn't attack again
        # over the last note's declick tail.
        #
        # +choke+ is the voice's Notes#choke when the instrument has choke
        # groups (see #chokes_for) or #play's +steal_fade+ is on, else nil;
        # +choke_time+ the seconds a choke fades the voice over (nil:
        # Envelope::CHOKE_TIME).
        #
        # In a Synth lane each layer is a GraphNode::SubLane, which sleeps
        # while it has nothing to play and wakes on the exact sample of a
        # note it plays (see #wake_check), with zone values of its own
        # (+scope+: a Hash holding the layer's ZoneValue::Index), so a
        # piano's second layer costs nothing on notes outside its keys.
        def voice(source, trigger:, number:, freq:, gate:, shift:, start:, transpose:, declick:, interpolation:, mips:, seed:, shared:, taps: nil, layer: false, choke: nil,
                  scope: nil, choke_time: nil, resume: false, reach: nil, ends: false)
          if @layers
            n = channel_count
            alloc = source && source.stream.respond_to?(:allocator) ? source.stream.allocator : nil
            outs = @layers.each_with_index.map { |l, li|
              o = l.send(:voice, source, trigger: trigger, number: number, freq: freq, gate: gate, shift: shift, start: start, transpose: transpose,
                                         declick: declick, interpolation: interpolation, mips: mips, taps: taps, seed: seed, shared: shared, layer: true, choke: choke,
                                         scope: part?(l, alloc) ? {} : nil, choke_time: choke_time, resume: resume, reach: reach, ends: ends)
              if part?(l, alloc)
                part = GraphNode::SubLane.new(o, notes: source, wake: l.wake_check(mono: alloc.mono?), name: l.name || "layer #{li + 1}")
                o = part.outputs.length == 1 ? part.outputs[0] : MB::Sound.channels(*part.outputs)
              end
              o.is_a?(GraphNode::Channels) ? o.to_a : [o]
            }
            sums = Array.new(n) { |c| outs.map { |o| o[c % o.length] }.reduce(:+) }
            return n == 1 ? sums[0] : MB::Sound.channels(*sums)
          end

          local = scope || shared
          # (what was registered before this voice: the rest ends with its
          # envelope, with +ends+)
          before = ends && @envelope ? source.envelopes : nil
          mask = layer && source ? per_note(coverage, source, local) : nil
          mods = @modulation && source ? modulators(source, shared, mask, local) : nil
          if mods && mods[:pitch]
            freq = shared[[:pitch, freq, mods[:keys][:pitch]]] ||= shift_by((freq || source.freq(marks: false, chase: false)).then { |f| f.respond_to?(:sample) ? f : f.constant }, mods, :pitch)
          end

          nodes = Array.new(channel_count) { |c|
            GraphNode::SamplerVoice.new(
              self, channel: c, trigger: trigger, number: number, freq: freq, gate: gate, shift: shift, start: start, transpose: transpose,
              declick: declick, interpolation: interpolation, mips: mips, taps: taps, seed: seed, choke: choke, choke_fade: @envelope.nil?, choke_time: choke_time,
              resume: resume ? source : nil, reach: reach
            )
          }
          nodes.each { |n| source.register(n) } if source && one_shot?
          out = nodes.length == 1 ? nodes[0] : MB::Sound.channels(*nodes)
          if source && @envelope
            # (every note starts a recording, perhaps another one, so its
            # envelopes and LFOs start over too, unless it says otherwise)
            opts = mask ? { mask: mask } : {}
            env = @envelope.is_a?(Hash) ? source.env(legato: false, **per_note(@envelope, source, local), **opts) : source.env(*@envelope, legato: false, **opts)
            out = out * env
            if before
              made = source.envelopes.reject { |e| e.equal?(env) || nodes.any? { |n| n.equal?(e) } || before.any? { |b| b.equal?(e) } }
              source.end_voice_with(env, nodes, made)
            end
          end
          if @filter
            f = per_note(@filter, source || { number: number, velocity: 1.constant }, local) # (ZoneMaps read velocity 127 without Notes)
            cutoff = f[:cutoff]
            cutoff = shift_by(cutoff.respond_to?(:sample) ? cutoff : cutoff.constant, mods, :cutoff).aclip(5, 20000) if mods && mods[:cutoff]
            out = out.filter(:lowpass, cutoff: cutoff, quality: f[:quality])
          end
          out = out * (10.constant ** (mods[:volume] * (-1 / 200.0))) if mods && mods[:volume]
          out
        end

        # A synth playing MIDI +source+ (a Clip, Stream, Notes, file) on
        # this instrument with +voices+ (1 by default: a new note cuts the
        # last, the classic chop); the block, if given, gets each voice's
        # Notes and sampler output and returns the voice (add an envelope,
        # a filter, ...).  Like Clip#synth, a synth playing a clip ends when
        # its last voice goes quiet (other sources keep Synth::TAIL_SECONDS
        # of silence).  With #dc :remove (SoundFont instruments by default)
        # the synth highpasses its mix at DC_CUTOFF (Synth's +highpass:+).
        #
        #     amen.sampler(brk) { |v, s| s * v.env(0.0005, 0.01, 1, 0.006) }
        #
        # A drum kit (an instrument with a #drum_map) playing a Clip builds
        # the playback tables of the regions on the clip's keys only (a
        # Sampler::Reach; swaps cover the new clip's keys before they land:
        # MIDI::ClipSource#prepare_clip).
        def sampler(source, voices: 1, **options, &block)
          # (a grid Kit plays its rows stacked, looping if they loop:
          # `bg :drums, grid(16, kick: 'x...', snare: '....x...')` on a
          # SoundFont kit track raised "Cannot make a MIDI stream from Kit")
          source = source.to_clip if source.is_a?(Sequence::Kit)
          inst = self
          tail = source.is_a?(Sequence::Clip) ? { tail: 0 } : {}
          reach = options.key?(:reach) ? options.delete(:reach) : Reach.for(self, source)
          dc = @dc == :remove ? { highpass: DC_CUTOFF } : {}
          build = -> {
            MB::Sound.synth(source, voices: voices, **tail, **dc) { |v|
              s = inst.play(v, **options, reach: reach)
              block ? block.call(v, s) : s
            }
          }
          # (tables to build: say so, and hand the GVL to the render thread)
          syn = Reach.notice(self, reach) ? Reach.yielding(&build) : build.call
          syn.clip_sources.each { |c| c.prepare_with(reach) } if reach
          syn
        end

        # Layers covering more than this share of the keyboard (keys 21..108
        # by velocities 1..127) play without a sub-lane: they would seldom
        # sleep, and a sub-lane splits the voice's plan regions, which costs
        # more than it saves at short buffers (GeneralUser GS Full
        # Orchestra's three wide layers cost ~15% more at 128 samples as
        # sub-lanes; its 0.16 and 0.11 layers and the piano's 0.05 one
        # save).
        SUB_LANE_COVERAGE = 0.5

        # The share of the keyboard (keys 21..108 by velocities 1..127) the
        # regions cover (see SUB_LANE_COVERAGE).
        def coverage_share
          @coverage_share ||= begin
            t = Array.new(128) { Array.new(128, false) }
            @regions.each { |r| (r.keys[0]..r.keys[1]).each { |k| (r.vel[0]..r.vel[1]).each { |v| t[k][v] = true } } }
            (21..108).sum { |k| (1..127).count { |v| t[k][v] } } / (88 * 127.0)
          end
        end

        # A Proc for GraphNode::SubLane's +wake:+ (each layer of a layered
        # instrument in a Synth lane): true for lane events that may change
        # what an idle voice of this instrument plays: note-ons with a region
        # for their key and velocity (velocities one step wider, as the
        # trigger's float rounding may land a note on a neighbor), every
        # note-on of a key with sequential round robins (they count every
        # note of the key) and, with random round robins (one draw per
        # note-on) or a split key, every note-on; in +mono+ lanes also
        # note-offs (releasing a note may return the lane to an older held
        # one).
        def wake_check(mono: false)
          every = !@split.nil? || @regions.any?(&:rand)
          table = @wake_table ||= begin
            t = Array.new(128) { Array.new(128, false) }
            @regions.each do |r|
              lo = r.seq ? 0 : MB::M.max(r.vel[0] - 1, 0)
              hi = r.seq ? 127 : MB::M.min(r.vel[1] + 1, 127)
              (r.keys[0]..r.keys[1]).each { |k| (lo..hi).each { |v| t[k][v] = true } }
            end
            t.each(&:freeze).freeze
          end
          ->(e) {
            next true if mono && e.note_off?
            next false unless e.note_on?
            next true if every

            k = e.note.to_i
            next true if k < 0 || k > 127
            v = (e.velocity.to_f * 127.0 + 0.5).floor.clamp(0, 127)
            table[k][v]
          }
        end

        # A node playing the instrument's first region once from its start
        # at its own pitch (see Sample#node).
        def node(**options)
          return @layers[0].node(**options) if @layers

          GraphNode::SamplerVoice.new(self, channel: 0, once: true, seed: 0, **options).then { |n|
            next n if channel_count == 1
            MB::Sound.channels(n, *Array.new(channel_count - 1) { |c| GraphNode::SamplerVoice.new(self, channel: c + 1, once: true, seed: 0, **options) })
          }
        end

        # This instrument with lineage +lineage+ (how it prints; see
        # GraphNode::Recipe::RubyWriter).
        def with_lineage(lineage, ends: @ends, dc: @dc)
          return Instrument.new(layers: @layers, mips: @mips, taps: @taps, name: @name, lineage: lineage, drum_map: @drum_map, ends: ends, dc: dc) if @layers
          Instrument.new(@regions, split: @split, mips: @mips, taps: @taps, envelope: @envelope, filter: @filter, modulation: @modulation, name: @name, lineage: lineage,
                                   drum_map: @drum_map, ends: ends, dc: dc)
        end

        # This instrument +semitones+ higher (an Interval such as -12.st, or
        # a number; sf2-friction-1, the maintainer's guesses `.transpose(-12)`
        # and `sf2(..., transpose: -12)`): every region's tune moves, so
        # every key plays its own regions pitched by the interval (a drum
        # kit's keys keep their drums, as the kits' tune knob does).  A
        # SoundFont or SFZ instrument prints and saves as its file call with
        # +transpose:+ (`sf2("FluidR3_GM", preset: "Choir", transpose: -12)`),
        # others as `<instrument>.transpose(n)`.
        #
        #     choir = sf2('FluidR3_GM', preset: 'Choir').transpose(-12)
        #     track :vox, sf2('FluidR3_GM', preset: 'Choir', transpose: -12)   # the same
        def transpose(semitones)
          st = Interval.semitones(semitones).to_f
          raise ArgumentError, "transpose takes a finite number of semitones (got #{semitones.inspect})" unless st.finite?
          return self if st == 0

          lineage = transposed_lineage(st)
          out = if @layers
                  Instrument.new(layers: @layers.map { |l| l.transpose(st) }, mips: @mips, taps: @taps, name: @name, lineage: lineage, drum_map: @drum_map, ends: @ends, dc: @dc)
                else
                  regions = @regions.map { |r| r.dup.tap { |c| c.tune = r.tune + st }.freeze }
                  Instrument.new(regions, split: @split, mips: @mips, taps: @taps, envelope: @envelope, filter: @filter, modulation: @modulation, name: @name,
                                          lineage: lineage, drum_map: @drum_map, ends: @ends, dc: @dc)
                end
          (font = SF2.owner_of(self)) ? SF2.keep(out, font) : out
        end
        # (the library kits call it tune: their knob :"drums/tune"; prints as transpose)
        alias tune transpose

        # The semitones #transpose added to this instrument's file call
        # (its lineage's +transpose:+), 0 for none.
        def transposed
          return 0 unless @lineage && %i[sf2 sfz].include?(@lineage[0])
          @lineage[3].fetch(:transpose, 0)
        end

        # The lineage of this instrument moved +st+ semitones (see
        # #transpose): a file call gets (or adds to) its +transpose:+.
        def transposed_lineage(st)
          return nil unless @lineage
          parent, name, args, kwargs = @lineage
          return [self, :transpose, [Instrument.semitone_value(st)], {}].freeze unless %i[sf2 sfz].include?(parent)
          total = transposed + st
          kw = kwargs.reject { |k, _| k == :transpose }
          kw[:transpose] = Instrument.semitone_value(total) unless total == 0
          [parent, name, args, kw.freeze].freeze
        end
        private :transposed_lineage

        # The widest level spacing ratio sf2/sfz take for +mips:+ (two
        # octaves of bandwidth between levels).
        MAX_MIPS_RATIO = 4.0

        # Raises unless +mips+ is a level spacing for +what+'s (sf2, sfz)
        # +mips:+: a name (Wavetable::SPACINGS, :default, :raw), false, or a
        # ratio above 1 up to MAX_MIPS_RATIO (sf2-friction-1: `mips: 200`,
        # typed while looking for a transpose, built one level and said
        # nothing).
        def self.check_mips(mips, what)
          ok = case mips
               when false, nil, :none, :default, :raw then true
               when Symbol then Wavetable::SPACINGS.key?(mips)
               when Numeric then mips > 1 && mips <= MAX_MIPS_RATIO
               else false
               end
          return if ok
          raise ArgumentError, "#{what}: mips: #{mips.inspect} isn't a level spacing: mips: chooses how the playback tables space their " \
                               "band-limited levels (#{Wavetable::SPACINGS.keys.map(&:inspect).join(', ')}, :raw, or a ratio above 1 up to " \
                               "#{RubyValue.text(MAX_MIPS_RATIO.round)}); pitch is transpose: (semitones: transpose: -12)"
        end

        # The +transpose:+ of +what+ (sf2, sfz) given +transpose+ and its
        # other name +tune+ (nil when not given), raising when both are.
        def self.tune_alias(what, transpose, tune)
          return transpose if tune.nil?
          raise ArgumentError, "#{what}: give transpose: or tune: (the same setting), not both" unless transpose == 0
          tune
        end

        # +st+ semitones as written: an Integer when whole.
        def self.semitone_value(st)
          st == st.round ? st.round : st
        end

        # This instrument with its keys moved by +map+ ({ key => key it
        # plays like, or nil for silence }; Drums::Roles::Map#remap): a key
        # mapped to another plays that key's regions exactly as they play
        # there (their pitch and every per-key setting, ZoneMaps included),
        # a key mapped to nil plays nothing, other keys as before.  Layers
        # are moved each.  +drum_map+ (a Drums::Roles::Map) is remembered
        # (#drum_map).
        def remap_keys(map, lineage: @lineage, drum_map: @drum_map)
          return self if map.empty? && drum_map.equal?(@drum_map)
          if @layers
            # (a layer left without regions, every key of it moved away, is dropped)
            # (each layer knows the kit's map too: the voices play layers, and
            # a sidechain notice asks a voice's instrument whether it is a kit)
            kept = @layers.reject { |l| l.remapped_regions(map).empty? }.map { |l| l.remap_keys(map, drum_map: drum_map) }
            return kept[0].remap_keys({}, lineage: lineage, drum_map: drum_map).with_lineage(lineage, ends: @ends, dc: @dc) if kept.length == 1
            return Instrument.new(layers: kept, mips: @mips, taps: @taps, name: @name, lineage: lineage, drum_map: drum_map, ends: @ends, dc: @dc)
          end
          moved = map.reject { |_, to| to.nil? }
          remap = ->(v) { Instrument.remap_value(v, moved) }
          Instrument.new(remapped_regions(map), split: @split, mips: @mips, taps: @taps, envelope: remap.(@envelope), filter: remap.(@filter),
                                                modulation: remap.(@modulation), name: @name, lineage: lineage, drum_map: drum_map, ends: @ends, dc: @dc)
        end

        # The regions #remap_keys gives for +map+ (one layer's): copies for
        # the moved keys first, then the regions left without the moved and
        # silenced keys.
        def remapped_regions(map)
          return @layers.flat_map { |l| l.remapped_regions(map) } if @layers
          moved = map.reject { |_, to| to.nil? }
          copies = moved.flat_map { |from, to|
            @regions.select { |r| to.between?(r.keys[0], r.keys[1]) }.map { |r|
              root = r.root || r.sample.root
              r.dup.tap { |c|
                c.keys = [from, from].freeze
                c.root = root + (from - to) if root && r.keytrack != 0
              }.freeze
            }
          }
          copies + @regions.flat_map { |r| without_keys(r, map.keys) }
        end

        # +value+ (an envelope, filter, or modulation setting) with every
        # ZoneMap in it moved as #remap_keys moves keys.
        def self.remap_value(value, moved)
          case value
          when ZoneMap then value.remap_keys(moved)
          when Hash then value.transform_values { |x| remap_value(x, moved) }
          when Array then value.map { |x| remap_value(x, moved) }
          else value
          end
        end

        # An instrument playing +instruments+ together: each note plays the
        # matching region of every layer (SF2 zones that overlap; a layer's
        # own envelope and filter apply to its voice).  Each layer costs a
        # sampler voice per note.
        def self.layered(*instruments, name: nil, mips: :default, taps: nil, lineage: nil, ends: DEFAULT_ENDS, dc: :keep)
          instruments = instruments.flatten
          return instruments[0].with_lineage(lineage, ends: ends, dc: dc) if instruments.length == 1 && lineage
          new(layers: instruments, mips: mips, taps: taps, name: name, lineage: lineage, ends: ends, dc: dc)
        end

        # The lanes #play follows by default with +lanes: true+ (CC
        # numbers; see #play).
        LANES = { bend: true, volume: 7, pan: 10, start: 20 }.freeze

        # Pan laws a pan lane may follow (GraphNode#pan's).
        LANE_LAWS = %i[equal_power minus_4_5db linear].freeze

        # #play's +lanes+ option as a Hash of LANES (CC numbers, true for
        # the bend, nil for lanes left out), :smooth (seconds, or false), and
        # :law (the pan lane's pan law; :equal_power by default).
        def self.lane_options(lanes)
          opts = case lanes
                 when true then {}
                 when Hash then lanes
                 when Numeric, Length then { smooth: lanes }
                 else raise ArgumentError, "lanes: is true, a smoothing length, or a Hash of #{LANES.keys.join(', ')}, smooth:, law: (got #{lanes.inspect})"
                 end
          unknown = opts.keys - LANES.keys - %i[smooth law]
          raise ArgumentError, "lanes: unknown keys #{unknown.map(&:inspect).join(', ')} (#{LANES.keys.join(', ')}, smooth, law)" unless unknown.empty?
          law = opts.fetch(:law, :equal_power)
          raise ArgumentError, "lanes: law: is one of #{LANE_LAWS.map(&:inspect).join(', ')} (got #{law.inspect})" unless LANE_LAWS.include?(law)
          result = LANES.to_h { |k, default|
            v = opts.fetch(k, true)
            v = default if v == true
            raise ArgumentError, "lanes: #{k}: is true, false, or a CC number 0..127 (got #{v.inspect})" unless v == false || v.nil? || v == true || (v.is_a?(Integer) && v.between?(0, 127))
            [k, v || nil]
          }
          smooth = opts[:smooth]
          smooth = smooth.nil? || smooth == false || smooth == 0 ? false : Length.seconds(smooth).to_f
          raise ArgumentError, "lanes: smooth: is a length above 0 or false (got #{opts[:smooth].inspect})" if smooth && !(smooth > 0)
          result.merge(smooth: smooth, law: law)
        end

        # The gain of channel +c+ (of 2) for a region panned to +pan+ (-1..1)
        # playing a sample of +sample_channels+: equal power with 0 dB in the
        # middle for mono samples (+3 dB at the side it's panned to), a
        # balance (the far channel turned down) for stereo samples.
        def self.pan_gain(pan, c, sample_channels)
          return 1.0 if pan == 0
          if sample_channels == 1
            angle = (pan + 1) * Math::PI / 4
            Math.sqrt(2) * (c == 0 ? Math.cos(angle) : Math.sin(angle))
          else
            c == 0 ? 1.0 - [pan, 0.0].max : 1.0 + [pan, 0.0].min
          end
        end

        def to_s
          "#{@name || 'Instrument'} (#{@regions.length} region#{'s' if @regions.length != 1}#{", #{@layers.length} layers" if @layers}#{", split at #{Sample.note_name(@split)}" if @split})"
        end

        def inspect
          "#<#{self.class.name} #{self}>"
        end

        private

        # True if layer +l+ plays in a sub-lane of the voice (in a Synth lane,
        # +alloc+ its allocator; see SUB_LANE_COVERAGE).
        def part?(l, alloc)
          !alloc.nil? && l.coverage_share <= SUB_LANE_COVERAGE
        end

        # The modulation sums for the notes of +source+: { pitch:, cutoff:,
        # volume: } nodes (cents, cents, centibels) for the destinations
        # #modulation names (see #modulation).
        # Sums and sources are made once per +shared+ Hash for the same
        # settings (ZoneMaps compare by their zones), so layers share them;
        # +keys+ holds each sum's settings for the caller's own sharing.
        # Nodes of the layer's own (masked envelopes and their sums) read
        # zone values through +local+'s index (see #voice).
        def modulators(source, shared = {}, mask = nil, local = shared)
          raw = @modulation
          node = ->(name) {
            spec = raw[:sources].fetch(name)
            # (masked envelopes belong to their layer)
            own = spec[:env] && mask
            shared[[:source, spec, own ? object_id : nil]] ||= begin
              s = per_note(spec, source, own ? local : shared)
              if s[:env]
                source.env(**{ sensitivity: nil, gm: false, legato: false }.merge(s[:env]), **(mask ? { mask: mask } : {}))
              else
                # (each layer strikes at every note it plays, and may have slept
                # through the last: its LFO starts over too)
                source.lfo(s[:lfo], depth: s[:depth] || 1.0, delay: s[:delay] || 0, wheel: s[:wheel], pressure: s[:pressure], legato: false)
              end
            end
          }
          keys = {}
          out = %i[pitch cutoff volume].each_with_object({}) { |dest, h|
            list = Array(raw[dest]).reject { |_, amount| amount == 0 }
            next if list.empty?
            key = list.map { |name, amount| [raw[:sources][name], amount] }
            keys[dest] = key
            own = mask && list.any? { |name, _| raw[:sources][name][:env] }
            key += [object_id] if own
            h[dest] = shared[[:sum, dest, key]] ||= list.map { |name, amount|
              a = per_note(amount, source, own ? local : shared)
              a == 1 ? node.(name) : node.(name) * a
            }.reduce(:+)
          }
          out.merge(keys: keys)
        end

        # +hz+ (a node) shifted by +mods+[+dest+] cents: hz × 2^(cents /
        # 1200), with a Constant base so the plan layer fuses it (its
        # vectorized 2^x; a SemitoneShift was a plan boundary in Ruby).
        def shift_by(hz, mods, dest)
          hz * (2.constant ** (mods[dest] * (1 / 1200.0)))
        end

        # The choke node for a voice playing the notes of +source+ (a
        # Notes): with choke groups and a Synth lane's Notes, the lane's
        # allocator learns the groups (MIDI::Allocator#add_chokes; it sends
        # the :choke events) and the voice reads Notes#choke; else nil (no
        # cost for instruments without groups).
        def chokes_for(source)
          map = choke_map or return nil
          stream = source.stream
          alloc = stream.allocator if stream.respond_to?(:allocator)
          return nil unless alloc.respond_to?(:add_chokes)
          alloc.add_chokes(map)
          source.choke
        end

        # A choke group value (see #region): nil for nil and 0, else a
        # Symbol or Integer.
        def choke_group(g, name)
          return nil if g.nil? || g == 0
          raise ArgumentError, "#{name}: is a Symbol or Integer choke group (got #{g.inspect})" unless g.is_a?(Symbol) || g.is_a?(Integer)
          g
        end

        def deep_freeze(v)
          case v
          when Hash then v.transform_values { |x| deep_freeze(x) }.freeze
          when Array then v.map { |x| deep_freeze(x) }.freeze
          else v
          end
        end

        # +region+ split around +keys+ (the parts of its key range that
        # leave them out; none when it covers only them).
        def without_keys(region, keys)
          lo, hi = region.keys
          cut = keys.select { |k| k.between?(lo, hi) }.uniq.sort
          return [region] if cut.empty?
          parts = []
          start = lo
          cut.each do |k|
            parts << [start, k - 1] if k - 1 >= start
            start = k + 1
          end
          parts << [start, hi] if hi >= start
          parts.map { |a, b| region.dup.tap { |c| c.keys = [a, b].freeze }.freeze }
        end

        # A ZoneMap of 1 where a region plays and 0 elsewhere (see #voice).
        def coverage
          @coverage ||= ZoneMap.new(@regions.map { |r| [r.keys, r.vel, 1.0] }, default: 0.0)
        end

        # A number, or a ZoneMap (a per-note value; see #per_note).
        def setting(v)
          v.is_a?(ZoneMap) ? v : Float(v)
        end

        # +value+ with every ZoneMap in it (Hashes and Arrays are searched)
        # made a GraphNode::ZoneValue for the notes of +source+ (a Notes, or
        # a Hash of number: and velocity: nodes).
        def per_note(value, source, shared)
          case value
          when ZoneMap
            # one index (number and velocity read once per buffer) for every
            # zone value of the voice, across layers
            index = shared[:zone_index] ||= source.is_a?(Hash) ? GraphNode::ZoneValue::Index.new(source[:number], source[:velocity]) :
                                                                   GraphNode::ZoneValue::Index.new(source.number(chase: false), source.velocity)
            value.node(index: index)
          when Hash then value.transform_values { |v| per_note(v, source, shared) }
          when Array then value.map { |v| per_note(v, source, shared) }
          else value
          end
        end

        def midi_source?(source)
          source.is_a?(Sequence::Clip) || source.is_a?(MIDI::Stream) || source.respond_to?(:to_midi_stream) || source.is_a?(String)
        end

        def row(s, table, sample_rate, keys:, vel:, root:, keytrack:, seq: nil, rand: nil, veltrack: 0.0, tune: 0.0, gain: 1.0, offset: 0.0, interp: -1)
          lp = s.loop_points || [0.0, 0.0]
          [
            table, keys[0], keys[1], vel[0], vel[1], seq ? seq[1] : 1, seq ? seq[0] : 1, rand ? rand[0] : 0.0, rand ? rand[1] : 1.0,
            root, keytrack, s.tune + tune, s.level * gain, s.start, s.stop, lp[0], lp[1], LOOP_MODES.fetch(s.loop_mode),
            s.reversed? ? 1 : 0, s.fade_in, s.fade_out, veltrack, s.sample_rate / sample_rate.to_f, offset, interp,
          ]
        end
      end
    end
  end
end
