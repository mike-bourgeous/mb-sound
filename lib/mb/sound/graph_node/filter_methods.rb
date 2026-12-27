module MB
  module Sound
    module GraphNode
      # Methods that append filters to a graph (see MB::Sound::Filter).
      # Included in GraphNode.
      module FilterMethods
        # The filter structures #filter, #peq, and #bandpass_series build
        # cookbook responses with: :svf (MB::Sound::Filter::SVF, the
        # default; smooth when the cutoff, quality, or gain move) or :biquad
        # (MB::Sound::Filter::Cookbook, the direct form biquad graphs used
        # until 2026-10-08, which thumps when its cutoff dives quickly to low
        # values; kept for that sound, e.g. drums).
        FILTER_STRUCTURES = [:svf, :biquad].freeze

        # The default for +structure:+ (see FILTER_STRUCTURES).
        DEFAULT_FILTER_STRUCTURE = :svf

        # Applies the given filter (creating the filter if given a filter type)
        # to this sample source or sample chain.  If given a filter type, then a
        # dynamically updating filter is created where the cutoff, quality, and
        # gain are controlled by the given sample sources (e.g. numeric value,
        # tone generator, audio input, or ADSR envelope).
        #
        # Defaults to generating a low-pass filter if given a frequency in Hz.
        #
        # Filter types are the cookbook responses (:lowpass, :highpass,
        # :bandpass (0 dB peak), :bandpass_skirt (peak gain = quality),
        # :notch, :allpass, :peak, :lowshelf, :highshelf; +gain:+ is a gain
        # for the last three and an output gain for the bandpasses: `6.db`
        # exactly, a bare number linear, or a node of linear gains; see
        # Decibels.gain_of), the first-order types (6 dB/octave, no
        # quality: :lowpass1p, :highpass1p, and the shelves :lowshelf1p and
        # :highshelf1p with +gain:+; Filter::SVF::FIRST_ORDER_TYPES), and
        # the four-pole types (FOUR_POLE_TYPES, see #lp4).
        #
        # +response:+ picks the SVF's design (Filter::SVF::RESPONSES):
        # :bilinear (the default, the cookbook's bilinear transform) or
        # :matched (:lowpass, :highpass, the bandpasses, :notch, :allpass,
        # :lowpass1p, :highpass1p; Filter::SVF::MATCHED_TYPES), which keeps
        # the analog response up to Nyquist where the bilinear transform's
        # top octave falls too fast (at 48 kHz a lowpass near 10-15 kHz is
        # 5-15 dB low near 20 kHz; matched within about 1 dB up to 20 kHz).
        #
        # Cookbook responses (types, and Cookbook objects such as
        # `150.hz.highpass(quality: 4)`) run as a state-variable filter
        # (Filter::SVF) unless +structure: :biquad+ asks for the direct form
        # biquad (Filter::Cookbook) graphs used before 2026-10-08: the same
        # static response, but a cutoff that dives quickly toward 0 Hz makes
        # the biquad thump (a DC bump), which the SVF doesn't (see
        # FILTER_STRUCTURES).  With the biquad, +gain:+ must be a number.
        #
        # The cutoff and quality of a Cookbook or SVF object are read once,
        # here, and set again on every buffer, so `f.center_frequency = 900`
        # later (e.g. from a MIDI callback) changes nothing.  To move them,
        # give a node: `filter(f, cutoff: 0.2.hz.lfo.at(200..2000))`.
        #
        # Example:
        #     # Simple low-pass filter at 1200Hz center frequency
        #     MB::Sound.play 500.hz.saw.filter(1200.hz)
        #
        #     # Low-pass filter with center frequency sweeping between 500 and 1000 Hz
        #     MB::Sound.play 500.hz.saw.filter(cutoff: 0.2.hz.at(500), quality: 4)
        #
        #     # High-pass filter controlled by envelopes
        #     MB::Sound.play 500.hz.saw.filter(:highpass, frequency: adsr() * 1000 + 100, quality: adsr() * -5 + 6)
        #
        #     # A peaking EQ whose boost swells and fades
        #     MB::Sound.play 110.hz.saw.filter(:peak, cutoff: 900, quality: 3, gain: 0.25.hz.lfo.at(0.25..6))
        #
        #     # The old direct form biquad (thumps on fast dives, e.g. drums)
        #     MB::Sound.play 220.hz.saw.filter(:lowpass, cutoff: 0.5.hz.lfo.square.at(20..4000), structure: :biquad)
        #
        #     # CEM3379-style 4-pole lowpass (see #lp4); takes resonance: 0..1
        #     MB::Sound.play 110.hz.saw.filter(:lp4, cutoff: 0.2.hz.lfo.at(300..3000), resonance: 0.47)
        #
        #     # A lowpass taking lp4's resonance knob at 12 dB/octave (a 2-pole)
        #     # or 24 (lp4), chosen when the graph builds
        #     MB::Sound.play 55.hz.saw.filter(:lowpass, cutoff: 900, resonance: 0.25, slope: 12)
        #
        #     # A one-pole lowpass (6 dB/octave), its cutoff swept by an LFO
        #     MB::Sound.play 110.hz.saw.filter(:lowpass1p, cutoff: 0.25.hz.lfo.at(200..4000))
        #
        #     # A gentle 6 dB/octave treble boost of 6 dB from 3 kHz up
        #     MB::Sound.play 110.hz.saw.filter(:highshelf1p, cutoff: 3000, gain: 6.db)
        #
        #     # A resonant lowpass near the top of the spectrum without
        #     # the bilinear transform's cramping
        #     MB::Sound.play noise.filter(:lowpass, cutoff: 15000, quality: 4, response: :matched)
        #
        # :lowpass also takes lp4's +resonance:+ (0..1; reese-slope-1,
        # 2026-11-07): the 2-pole's quality is the one whose gain at the
        # cutoff is lp4's at that resonance (Filter::FourPole.resonance_to_quality:
        # 0 to about 0.1 gives Q 0.5, -6 dB at the cutoff like lp4 there; 0.25
        # gives 1.57, 0.5 gives 5.3), a number or a node (a param or knob
        # moves it live).  +slope:+ (12 or 24 dB/octave, :lowpass only; a
        # number, param, or knob read once while the graph builds, like
        # Tone#sync's +enabled:+: on a track, turning it rebuilds the track)
        # picks the 2-pole (12, the default) or lp4 (24: exactly
        # `lp4(cutoff, resonance:)`).
        #
        # TODO: support SampleWrapper inputs argument
        def filter(filter_or_type = :lowpass, cutoff: nil, quality: nil, gain: nil, resonance: nil, slope: nil, structure: nil, response: nil, in_place: false)
          f = filter_or_type

          unless response.nil?
            unless f.is_a?(Symbol) && MB::Sound::Filter::SVF::FILTER_TYPE_IDS.include?(f)
              raise ArgumentError, "response: is for the SVF filter types (#{MB::Sound::Filter::SVF::FILTER_TYPES.map(&:inspect).join(', ')}; got #{filter_or_type.inspect})"
            end
            if MB::Sound::Filter::SVF.check_response(response, f) == :matched
              raise ArgumentError, 'response: :matched is for the SVF (not structure: :biquad)' if structure == :biquad
              raise ArgumentError, 'response: :matched is for the 2-pole lowpass (not slope: 24)' if slope && GraphNode.build_value(slope) == 24
            end
          end

          if MB::Sound::Filter::SVF::FIRST_ORDER_TYPES.include?(f)
            raise ArgumentError, "First-order filters (#{f.inspect}) take no quality: or resonance:" if quality || resonance
            raise ArgumentError, "First-order filters (#{f.inspect}) run as an SVF (no structure: :biquad)" if structure == :biquad
          end

          unless slope.nil?
            raise ArgumentError, "slope: is for :lowpass (got #{filter_or_type.inspect})" unless f == :lowpass

            s = GraphNode.build_value(slope)
            raise ArgumentError, "slope: is 12 or 24 (dB/octave; got #{s.inspect})" unless s == 12 || s == 24
            f = :lp4 if s == 24
          end

          if FOUR_POLE_TYPES.include?(f)
            raise ArgumentError, 'Cutoff frequency must be given when creating a filter by type' if cutoff.nil?
            raise ArgumentError, "Four-pole filters take resonance: 0..1 or quality:, not gain:" if gain
            raise ArgumentError, 'Four-pole filters have no structure: option' if structure
            return lp4(cutoff, resonance: resonance, quality: quality, mode: f == :four_pole ? :lp4 : f)
          end

          if resonance
            raise ArgumentError, "Only four-pole filters (#{FOUR_POLE_TYPES.join(', ')}) and :lowpass take resonance:" unless f == :lowpass
            raise ArgumentError, 'Give :lowpass resonance: or quality:, not both' if quality

            quality = MB::Sound::GraphNode::FourPole.resonance_quality(resonance)
          end

          f = f.hz if f.is_a?(Numeric)
          f = f.lowpass if f.is_a?(Tone) || f.is_a?(Pitch)

          if structure && !(f.is_a?(Symbol) || f.is_a?(MB::Sound::Filter::Cookbook))
            raise ArgumentError, "structure: applies to filter types and Cookbook filters (got #{filter_or_type.inspect})"
          end
          structure = filter_structure(structure)

          if f.respond_to?(:sample_rate)
            if f.sample_rate != self.sample_rate
              if f.respond_to?(:sample_rate=)
                f.sample_rate = self.sample_rate
              elsif f.respond_to?(:at_rate)
                f = f.at_rate(self.sample_rate)
              else
                warn "Filter #{f} sample rate is #{f.sample_rate} while node #{self} sample rate is #{self.sample_rate}"
              end
            end
          end

          case
          when f.is_a?(Symbol)
            raise 'Cutoff frequency must be given when creating a filter by type' if cutoff.nil?

            quality = quality || (MB::Sound::Filter::SVF::FIRST_ORDER_TYPES.include?(f) ? MB::Sound::Filter::SVF::FIRST_ORDER_QUALITY : 0.5 ** 0.5)

            if structure == :biquad
              # (a param or knob is its number while building; other nodes
              # need the SVF)
              gain = GraphNode.build_setting(gain)
              raise ArgumentError, 'The biquad structure takes a numeric gain: (use the default SVF for gain nodes)' if gain && !gain.is_a?(Numeric)
              f = MB::Sound::Filter::Cookbook.new(filter_or_type, sample_rate, 1, quality: 1, db_gain: gain && Decibels.db_of(gain, 'gain'))
              MB::Sound::Filter::SampleWrapper.new(f, self, inputs: { cutoff: cutoff, quality: quality }, resonance: resonance)
            else
              raise ArgumentError, "Invalid filter type #{filter_or_type.inspect}" unless MB::Sound::Filter::SVF::FILTER_TYPE_IDS.include?(f)
              gain_node = gain.respond_to?(:sample) ? gain : nil
              f = MB::Sound::Filter::SVF.new(
                filter_or_type, sample_rate, 1, quality: 1,
                gain: gain_node ? 1.0 : gain && Decibels.gain_of(gain, 'gain'),
                response: response || :bilinear
              )
              inputs = { cutoff: cutoff, quality: quality }
              inputs[:gain] = gain_node if gain_node
              MB::Sound::Filter::SampleWrapper.new(f, self, inputs: inputs, resonance: resonance)
            end

          when f.is_a?(MB::Sound::Filter::Cookbook) || f.is_a?(MB::Sound::Filter::SVF)
            # TODO: Support graph node sources for filter gain
            raise 'Only specify gain when creating a new filter' if gain

            inputs = { cutoff: cutoff || f.cutoff, quality: quality || f.quality || 0.5 ** 0.5 }
            f = MB::Sound::Filter::SVF.from_cookbook(f) if f.is_a?(MB::Sound::Filter::Cookbook) && structure == :svf
            MB::Sound::Filter::SampleWrapper.new(f, self, inputs: inputs)

          when f.respond_to?(:wrap)
            if cutoff || quality || gain
              raise 'Cutoff, gain, and quality should only be specified when creating a new filter by type'
            end

            f.wrap(self, in_place: in_place)

          when f.respond_to?(:process)
            if cutoff || quality || gain
              raise 'Cutoff, gain, and quality should only be specified when creating a new filter by type'
            end

            MB::Sound::Filter::SampleWrapper.new(f, self, in_place: in_place)

          else
            raise "Unsupported filter type: #{filter_or_type.inspect}"
          end
        end

        # A 6 dB/octave one-pole lowpass, -3 dB at the cutoff.  The shorthand
        # for `filter(:lowpass1p, cutoff:, response:)`, a Filter::SVF
        # (filters-acd-1, 2026-11-07).  +cutoff+ is Hz (a number, Pitch, or node, read per
        # sample); +response:+ is :bilinear (default) or :matched (the analog
        # response up to Nyquist; see #filter).  Alias #lowpass1.
        #
        #     play 110.hz.saw.lp1(800)
        #     play noise.lp1(0.25.hz.lfo.at(200..8000))
        def lp1(cutoff, response: nil)
          filter(:lowpass1p, cutoff: one_pole_cutoff(cutoff), response: response)
        end
        alias lowpass1 lp1

        # A 6 dB/octave one-pole highpass, -3 dB at the cutoff.  #lp1's
        # counterpart, the shorthand for `filter(:highpass1p, cutoff:,
        # response:)`.  Alias #highpass1.
        #
        #     play 110.hz.saw.hp1(300)
        def hp1(cutoff, response: nil)
          filter(:highpass1p, cutoff: one_pole_cutoff(cutoff), response: response)
        end
        alias highpass1 hp1

        # A Pitch cutoff for #lp1 and #hp1 as its frequency, as #lp4 reads
        # one (a constant, or a node following the tuning for Notes; #filter
        # would play a Pitch node as a sine).
        private def one_pole_cutoff(cutoff)
          return cutoff unless cutoff.is_a?(MB::Sound::Pitch) && !cutoff.is_a?(MB::Sound::Tone)

          cutoff.constant? ? cutoff.frequency : cutoff.freq
        end

        # Filter types for #filter that make a four-pole filter (#lp4).
        FOUR_POLE_TYPES = [:four_pole, :lp4, :lp2, :bp2, :bp4, :hp2, :hp4, :diode].freeze # Filter::FourPole::MODES

        # A CEM3379-style 4-pole resonant lowpass (24 dB/octave;
        # GraphNode::FourPole).  The filter of the Ensoniq SQ-80 and many analog
        # polysynths (see MB::Sound::Filter::FourPole).
        #
        # +cutoff+ is in Hz (a number, a Pitch such as `800.hz`, or a node,
        # e.g. Notes#cutoff); +resonance+ is 0..1 (a number or node).  Both
        # are read per sample, so audio-rate filter FM works.
        #
        # The cutoff means the same at every resonance (+tuning: :musical+, the
        # default since 2026-10-17; Filter::FourPole::Tuning): without
        # resonance the filter is 6 dB down there, and once the resonant
        # peak stands 6 dB over the passband (resonance 0.29 up) the peak is
        # at the cutoff, so resonance sweeps keep their pitch and
        # self-oscillation is at the cutoff.  +tuning: :hardware+ is the
        # analog mapping (the stages' frequency at the cutoff: -12 dB there
        # without resonance, the peak below it until high resonance), the
        # behavior before 2026-10-17.  Every +mode:+ is tuned alike (hp2 and
        # hp4 6 dB down from the top, bp2 and bp4 peaking at the cutoff).
        #
        # Like the SQ-80 it never self-oscillates by default: full resonance
        # rings strongly and keeps most of the bass (about -6 dB, from the
        # CEM3379's passband compensation; +compensation: 0+ gives the
        # classic 12 dB loss).  +self_oscillate: true+ gives the resonance
        # its own curve, like a classic emphasis knob: the filter rings more
        # and more up to 0.9, oscillates above it, and the rest of the knob
        # sets how strongly (level growing about linearly to ~0.22 peak at 1;
        # Filter::FourPole.self_oscillate_gain), with the drive's saturation
        # (+drive:+ 1 unless given) setting the level.  +drive:+
        # (nil = linear) adds saturation at about the same level (a saw at
        # -6 dBFS stays within about 1 dB from 0 to 16; denser or quieter
        # sounds come out about as loud as that saw once saturated;
        # +drive_makeup: false+ lets the level fall as 1 / drive, as before
        # 2026-12-20), and +drive_mode:+ where it acts: :output (default
        # since 2026-12-23: after the filter, so the resonance survives and
        # the grit sits above the cutoff), :input (before the filter: a
        # rounder, squarer tone whose resonance fades as the drive rises;
        # the default before), :stages (every stage, OTA style), or
        # :feedback (only the resonance feedback, MS-20 style; +clip: :soft+
        # or :hard), those two with drive 1 unless given (a node drive, e.g.
        # a knob, is read per sample); :bias is a prototype (2026-12-20;
        # :input with an asymmetric saturator and the DC blocked after, so a
        # saw keeps its even harmonics instead of turning square).  +mode:+
        # picks another tap mix: :lp2, :bp2, :bp4, :hp2,
        # :hp4, or :diode (a TB-303-style diode ladder; see #diode).
        #
        # +resonance_curve: :db+ (default) makes the resonant peak rise
        # about linearly in dB with +resonance+ (about 4.5 dB per 0.1 above
        # 0.2, +14.5 dB at 0.5, +36.9 at 1; with the hardware tuning the
        # gain at the cutoff is exactly linear, -12 dB to +33.8 dB); :linear is the loop gain itself
        # (round 1: +7.5 dB at 0.5; Filter::FourPole.db_resonance converts
        # its values, e.g. 0.5 -> 0.33, 0.75 -> 0.51, 0.9 -> 0.68).
        # +quality:+ (a number or node, e.g. Notes#quality) instead of
        # +resonance:+ gives the gain at the cutoff of a 2-pole filter of
        # that Q, as Filter::SVF has it (0.5 or less: no resonance; see
        # Filter::FourPole.quality_to_resonance).  In synth voices,
        # Notes#reso follows CC 71 (resonance) like Notes#quality.
        #
        # Examples:
        #     play 110.hz.saw.lp4(800, resonance: 0.4)
        #     play 55.hz.saw.lp4(0.25.hz.lfo.at(100..4000), resonance: 0.68, drive: 3)
        #     # The drive before the filter: rounder, the resonance tamed
        #     play 55.hz.saw.lp4(0.25.hz.lfo.at(100..4000), resonance: 0.68, drive: 3, drive_mode: :input)
        #     # A synth voice (v from synth_script or midi.synth)
        #     v.hz.saw.lp4(v.cutoff(300, keytrack: 1), resonance: 0.33) * v.amp_env
        #     # Resonance on CC 71, centered on 0.6
        #     v.hz.saw.lp4(v.cutoff(300), resonance: v.reso(0.6)) * v.amp_env
        #     # MS-20-style clipped resonance on the 2-pole tap
        #     play 110.hz.saw.lp4(0.2.hz.lfo.at(200..3000), resonance: 0.9, mode: :lp2, drive_mode: :feedback, drive: 2) * 0.3
        #     # Self-oscillating sine at the cutoff
        #     play 0.constant.lp4(440, resonance: 1, self_oscillate: true)
        #     # Emphasis swept through the onset (0.9): ringing, then a growing whistle
        #     play 110.hz.saw.at(0.3).lp4(1200, resonance: 0.1.hz.lfo.triangle.at(0.7..1), self_oscillate: true)
        def lp4(
          cutoff, resonance: nil, quality: nil, mode: :lp4, drive: nil, self_oscillate: false, compensation: nil,
          resonance_curve: :db, drive_mode: nil, drive_makeup: true, clip: :soft, normalize: true, tuning: :musical
        )
          raise ArgumentError, 'Give lp4 resonance: or quality:, not both' if resonance && quality
          given = drive_mode
          drive_mode ||= MB::Sound::Filter::FourPole.default_drive_mode

          # A drive node (a knob; delays-2) is read per sample; the modes that
          # need saturation (self-oscillation, :stages, :feedback) keep it at
          # least Filter::FourPole::MIN_LIVE_DRIVE, where a number 0 means 1
          live_drive = drive.respond_to?(:sample) ? drive : nil
          if live_drive && MB::Sound::Filter::FourPole.needs_saturation?(drive_mode, self_oscillate)
            live_drive = live_drive.aclip(MB::Sound::Filter::FourPole::MIN_LIVE_DRIVE, Float::INFINITY)
          end
          drive = nil if live_drive

          f = MB::Sound::Filter::FourPole.new(
            mode: mode, drive: drive, self_oscillate: self_oscillate, compensation: compensation,
            resonance_curve: resonance_curve, drive_mode: drive_mode, clip: clip, normalize: normalize,
            tuning: tuning, drive_makeup: drive_makeup, sample_rate: sample_rate
          )
          # Musical tuning: each filter's own gain q at the cutoff.  Hardware
          # tuning: the normalized diode ladder takes lp4's knob for a Q (same
          # settings, similar sound)
          diode = mode == :diode && (tuning != :hardware || !normalize)
          resonance = MB::Sound::GraphNode::FourPole.quality_resonance(quality, resonance_curve, diode: diode, tuning: tuning) if quality
          resonance ||= 0.0
          node = MB::Sound::GraphNode::FourPole.new(self, f, cutoff: cutoff, resonance: resonance, drive: live_drive)
          node.implied_drive_mode = drive_mode unless given || drive_mode == MB::Sound::Filter::FourPole::DEFAULT_DRIVE_MODE
          node
        end
        alias four_pole lp4
        alias lowpass4 lp4

        # A TB-303-style diode ladder lowpass: #lp4 with `mode: :diode`.  See
        # #lp4 for the options and Filter::FourPole for the model.  It has lp4's
        # resonance scale and curves (the same knob positions sit the same
        # distance from oscillation), self-oscillation, compensation, and drive
        # (+drive_mode:+ :output, :input, or :feedback).  The coupled stages spread their
        # poles: a gentler, longer slope (without resonance about 6, 8, 11, and
        # 16 dB/octave over the first four octaves above the cutoff, against
        # lp4's 11, 18, 22, 24) and a peak that narrows and squelches as the
        # resonance rises.  Its cutoff means what lp4's does (+tuning:
        # :musical+: -6 dB there without resonance, the peak on it from
        # resonance 0.41 up).  +normalize: true+ (default) matches its bass and
        # saturation to lp4's (the same DC gain at every resonance,
        # self-oscillation at lp4's level); with +tuning: :hardware+ it also
        # matches its cutoff to hardware lp4's (-12 dB there without resonance,
        # +quality:+ giving lp4's knob), and +normalize: false, tuning:
        # :hardware+ is the unmatched ladder (resonant peak at the cutoff at
        # every resonance, so -25 dB there without resonance; quieter
        # self-oscillation).  Alias #diode_ladder.
        #
        #     play 55.hz.saw.diode(0.25.hz.lfo.at(150..2500), resonance: 0.8, drive: 2) * 0.5
        #     v.hz.saw.diode(v.cutoff(300), resonance: v.reso(0.7))
        def diode(cutoff, resonance: nil, **options)
          lp4(cutoff, resonance: resonance, mode: :diode, **options)
        end
        alias diode_ladder diode

        # A formant filter: a bright source "says" a vowel (Formant).
        # Five parallel resonant bandpasses sit at a sung vowel's formants.
        # +vowels+ are :a, :e, :i, :o, :u (sung formant tables for +voice+
        # :soprano, :alto, :countertenor, :tenor (default), or :bass) or custom
        # Arrays of five [Hz, dB, bandwidth] triples; with several, +morph+
        # (0..1, a number or node) glides across the list.  +shift+ moves every
        # formant by semitones (a number, Interval, or node: key tracking with
        # `v.number - 60`), +width+ scales the bandwidths (below 1 is more
        # resonant).  Level-normalized by default (see Formant).  Alias #vowel.
        #
        #     play 110.hz.saw.formant(:a)
        #     play 110.hz.pulse(0.1).formant(:a, :e, :i, :o, :u, morph: 0.25.hz.lfo.at(0..1))
        #     v.hz.saw.formant(:o, :a, morph: v.mod_wheel, shift: (v.number - 60) * 0.3)
        def formant(*vowels, voice: Formant::DEFAULT_VOICE, morph: 0, shift: 0, width: 1, normalize: true)
          vowels = [:a] if vowels.empty?
          Formant.new(self, vowels: vowels, voice: voice, morph: morph, shift: shift, width: width, normalize: normalize, sample_rate: sample_rate)
        end
        alias vowel formant

        # SVF bands in one node (FilterBank).  One band per
        # frequency in +frequencies+ (Hz, Pitches, or nodes), each an SVF
        # section of +type+ (:bandpass by default; any Filter::SVF
        # type, e.g. :peak or :notch for EQs) with its +width+, +gain+, and
        # +pan+.  The bands are summed (into two channels when any band has
        # a pan, returning a stereo bundle) or chained (+serial: true+).
        #
        # Every band setting is one value for every band, or per band: a
        # per_harmonic(...) value (a Range along a curve, or a list), a bare
        # Range (per_harmonic with the linear curve), an Array (one per band,
        # repeating), or a Proc of the band's index.  Settings may be nodes
        # (read every sample).
        #
        # +width+ is typed (MB::Sound::ArgTypes): an Interval (`30.cents`,
        # `0.25.oct`) is the same musical width on every band, a frequency
        # (`40.hz`) the same width in Hz, a plain number or node a Q
        # (+quality:+ is the same; default Q 0.7071).  +gain+ is linear
        # (Decibels read exactly).  +pan+ is a position -1..1 with
        # +pan_law+ (:equal_power, :linear, :minus_4_5db).
        # +normalize: true+ keeps pink noise's power through the bank
        # whatever the widths (bandpass bands; see GraphNode::FilterBank).
        #
        # Examples:
        #     play noise.at(0.5).filter_bank([300, 800, 2500], width: 40.cents, gain: [1, 0.5, 0.3], normalize: true)
        #     play 110.hz.saw.at(0.4).filter_bank([200, 600, 1800, 5400], width: 1.oct, pan: -0.9..0.9)
        #     play 220.hz.saw.at(0.4).filter_bank([100, 1000, 8000], type: [:lowshelf, :peak, :highshelf], quality: 0.7, gain: [3.db, -6.db, 4.db], serial: true)
        def filter_bank(frequencies, type: :bandpass, width: nil, quality: nil, gain: 1, pan: nil, response: :bilinear,
                        normalize: false, channels: nil, serial: false, pan_law: :equal_power)
          freqs = frequencies.is_a?(Array) ? frequencies : [frequencies]
          raise ArgumentError, 'filter_bank needs at least one frequency' if freqs.empty?
          width = bank_width(width, quality, nil)
          count = freqs.length
          bands = Array.new(count) { |i|
            band_settings(count, i, type: type, frequency: freqs[i], width: width, gain: gain, pan: pan, response: response)
          }
          FilterBank.new(self, bands: bands, channels: channels, serial: serial, normalize: normalize, pan_law: pan_law, sample_rate: sample_rate).output
        end

        # Parametric peaking EQ (a serial FilterBank).  Its bands are :peak; the +pairs+ parameter
        # should be a Hash mapping a frequency in Hz (or a Pitch) to a
        # linear gain (or Decibels), or an Array with the gain and a
        # bandwidth, or a Hash of gain: and width:.  Bandwidths are octaves
        # (plain numbers; default 1/3 octave), Intervals (`50.cents`), or
        # frequencies (`80.hz`).
        #
        # Example:
        #     # Reduce second harmonic (or first if you count from zero)
        #     100.hz.saw.peq(200.hz => -6.db)
        #
        #     # Cut mids
        #     100.hz.saw.peq(500.hz => [-10.db, 4])
        #
        # Ruby passes a Hash without braces as keywords, so +freq_pairs+
        # collects it.
        def peq(pairs = nil, **freq_pairs)
          pairs ||= freq_pairs
          raise "PEQ frequency/gain pairs must be a Hash from frequency to gain (got #{pairs.class})" unless pairs.is_a?(Hash)
          raise ArgumentError, 'peq needs at least one frequency' if pairs.empty?

          bands = pairs.map { |freq, gain|
            # (Kez, panel 3: an LFO as the frequency surfaced as `to_f` on a
            # TempoNode through Tee::Branch#method_missing, and an LFO Tone
            # quietly gave its own rate, 3 Hz, as the frequency)
            freq = freq.frequency if (freq.is_a?(Pitch) && freq.constant?) || freq.is_a?(Note)
            unless freq.is_a?(Numeric) && freq.real?
              raise ArgumentError, "peq takes fixed frequencies (numbers or pitches; got #{freq.respond_to?(:sample) ? 'a moving node' : freq.inspect}); " \
                'for a moving one use filter(:peak, cutoff: node, quality: 2, gain: 0.5) or filter(:notch, cutoff: node, quality: 2)'
            end

            case gain
            when Array
              gain, bandwidth = gain
            when Hash
              bandwidth = gain[:width]
              gain = gain[:gain] || 1.0
            end

            { type: :peak, frequency: freq.to_f, width: peq_width(bandwidth.nil? ? 1.0 / 3.0 : bandwidth), gain: peq_gain(gain) }
          }

          FilterBank.new(self, bands: bands, serial: true, sample_rate: sample_rate)
        end

        # Serial peaks at harmonics of +fundamental_hz+ (a serial
        # GraphNode::FilterBank of :peak bands at fundamental * (1 + ratio *
        # index)).
        #
        # +fundamental_hz+ - The first filter frequency (Hz, a Pitch, or a node).
        # +:count+ - The number of filters to create.
        # +:ratio+ - The increment between harmonics (1.0 for integer
        #            harmonics; a number or node).
        # +:gain+ - The gain of the peaking filters (linear or Decibels, or a
        #           node).
        # +:width+ - The bandwidth of the filters: octaves (plain numbers),
        #            an Interval (`20.cents`), or a frequency (`30.hz`).
        # Band settings may be per band (per_harmonic, a Range, an Array, or
        # a Proc of the index; see #filter_bank).
        def peq_series(fundamental_hz, count: 5, ratio: 1.0, gain: 0.db, width: 0.1)
          raise ArgumentError, "peq_series needs a count of at least 1 (got #{count.inspect})" unless count.is_a?(Integer) && count >= 1

          bands = Array.new(count) { |i|
            g = FilterBank.per_band(gain, i, count)
            {
              type: :peak, frequency: FilterBank.per_band(fundamental_hz, i, count), ratio: FilterBank.per_band(ratio, i, count), harmonic: i,
              width: peq_width(FilterBank.per_band(width, i, count)), gain: g.respond_to?(:sample) ? g : peq_gain(g),
            }
          }
          FilterBank.new(self, bands: bands, serial: true, sample_rate: sample_rate)
        end

        # Parallel bandpasses at harmonics of +fundamental_hz+ (a
        # GraphNode::FilterBank of :bandpass bands at fundamental * (1 +
        # ratio * index)).
        #
        # +fundamental_hz+ - The first filter frequency (Hz, a Pitch, or a node).
        # +:count+ - The number of filters to create (Integer).
        # +:ratio+ - The increment between harmonics (1.0 for integer
        #            harmonics; a number or node).
        # +:quality+ - The Q factor (higher is narrower; 0.001 octaves =>
        #              Q~=1414; 1 octave => Q~=1.414; a number or node;
        #              default 14.14).
        # +:width+ - Instead of +quality+: a typed width (`30.cents` the same
        #            musical width on every band, `40.hz` the same width in
        #            Hz, a number a Q).
        # +:gain+ - The linear gain of each band's peak (or Decibels, or a node).
        # +:pan+ - A position -1..1 per band (two output channels: returns a
        #          stereo bundle).
        # +:normalize+ - Keep pink noise's power through the bank whatever
        #                the widths and count (default false: each band's
        #                peak at +gain+).
        # Band settings may be per band: per_harmonic(...), a Range, an
        # Array, or a Proc of the index (see #filter_bank).
        #
        # Example:
        #     # Filter pinging bell ringing
        #     play 0.5.hz.saw.at(50).filter(:lowpass, cutoff: 1000, quality: 0.5).bandpass_series(440, quality: 1414, count: 20, ratio: 1.7).softclip(0.9)
        #
        #     # Wider bands up the series, spread across the stereo field
        #     play 0.5.hz.saw.at(20).bandpass_series(110, count: 24, width: per_harmonic(15.cents..90.cents, curve: :exp), pan: -1..1).softclip(0.9)
        #
        #     # MIDI controlled
        #     play (midi.env(0.0, 0.00005, 0, 0.00005) * 100).bandpass_series(midi.frequency, quality: 500, count: 16, ratio: midi.cc(1, range: 1..4)).softclip(0.9).oversample(4)
        def bandpass_series(fundamental_hz, count: 5, ratio: 1.0, quality: nil, width: nil, gain: 0.db, pan: nil, normalize: false,
                            channels: nil, pan_law: :equal_power)
          raise ArgumentError, "bandpass_series needs a count of at least 1 (got #{count.inspect})" unless count.is_a?(Integer) && count >= 1
          # TODO: figure out why lower frequencies ping softer with a single impulse
          width = bank_width(width, quality, 14.14)

          bands = Array.new(count) { |i|
            band_settings(count, i, type: :bandpass, frequency: fundamental_hz, ratio: ratio, harmonic: i, width: width, gain: gain, pan: pan)
          }
          FilterBank.new(self, bands: bands, channels: channels, normalize: normalize, pan_law: pan_law, sample_rate: sample_rate).output
        end

        # The width of a bank method from +width+ or +quality+ (not both),
        # or +default+.
        private def bank_width(width, quality, default)
          raise ArgumentError, 'Give width: or quality:, not both' if width && quality

          width || quality || default
        end

        # One band's settings for #filter_bank and #bandpass_series: each
        # setting read for band +index+ of +count+ (FilterBank.per_band).
        private def band_settings(count, index, **settings)
          b = settings.to_h { |k, v| [k, FilterBank.per_band(v, index, count)] }.compact
          b.delete(:width) if b[:width].nil?
          b
        end

        # A peq bandwidth: plain numbers are octaves (peq's meaning; a param
        # or knob is its number, read while the graph builds), other values
        # typed as for #filter_bank (Intervals, frequencies).
        private def peq_width(w)
          w = GraphNode.build_setting(w)
          w.is_a?(Numeric) && !w.is_a?(Decibels) ? FilterBank::Width.new(:octaves, w.to_f) : FilterBank.width_of(w, 'peq width')
        end

        # A peq gain as the linear gain its peak filter gets (10 ** (dB /
        # 20) of the gain's dB, as Filter::SVF computes it from db_gain:).
        private def peq_gain(g)
          10.0 ** (Decibels.db_of(g, 'gain') / 20.0)
        end

        # Checks a +structure:+ option (nil for DEFAULT_FILTER_STRUCTURE).
        private def filter_structure(structure)
          structure ||= DEFAULT_FILTER_STRUCTURE
          unless FILTER_STRUCTURES.include?(structure)
            raise ArgumentError, "Filter structure must be one of #{FILTER_STRUCTURES.map(&:inspect).join(', ')} (got #{structure.inspect})"
          end
          structure
        end

        # A complex analytic signal from an IIR Hilbert network.
        #
        # It removes negative frequencies: the real and imaginary parts are
        # 90 degrees apart, so `.abs` is the sound's envelope and `.arg` its
        # phase (#envelope has attack and release too).  No delay, but both
        # parts' phase differs from the input's, by frequency.
        #
        # See MB::Sound::Filter::HilbertIIR.
        def hilbert_iir(sample_rate: self.sample_rate)
          filter(MB::Sound::Filter::HilbertIIR.new(sample_rate: sample_rate))
        end
        alias hilbert hilbert_iir

        # Smooths this node over +length+ with an S-curve step (Filter::Smooth).
        # +length+ is seconds or any length (e.g. `60.samples`, `100.ms`,
        # `1.n16` at the current tempo); MB::Sound::Filter::Smooth is the MIDI
        # controllers' smoother: a linear filter whose step response is an
        # S-curve (a quadratic B-spline) over +length+, so a step glides over
        # +length+, a stream of steps (note numbers, a turned 7-bit knob)
        # becomes a smooth line, and a moving signal passes delayed by half the
        # length.  The output starts on this node's first value, or on +from+.
        #
        # With +reset:+ (a graph node of triggers, e.g. a note-on trigger), the
        # output jumps to the input at every nonzero sample of +reset+ instead
        # of gliding, so only changes without a reset glide (e.g. portamento
        # for legato notes only).
        #
        # With +curve:+ (an MB::Sound::Curve name such as :elastic, :bounce,
        # :back, :smoothstep, a Curve, or a Proc), the step response is that
        # curve instead: a jump follows it exactly, and overlapping changes
        # add up (a knob turned quickly overshoots more), e.g. a springy
        # knob.  A Range +length+ (5.ms..200.ms) smooths adaptively like
        # `smooth: :adaptive` controllers.
        #
        # With +keep_up: false+ it lags instead: a critically damped
        # two-pole low-pass, half-way at half the length like the default
        # but approaching exponentially (99% after about twice the length),
        # so a glide over fast notes blurs behind them instead of landing on
        # each, like an analog portamento (`midi.number.smooth(0.08,
        # keep_up: false)`).
        #
        # Examples:
        #     midi.number.smooth(0.1)
        #     120.hz.square.smooth(60.samples)
        #     clip.number.smooth(0.05, reset: clip.trigger)
        #     midi.cc(74).smooth(300.ms, curve: :elastic)   # an elastic knob
        #     4.hz.lfo.square.sample_hold.smooth(0.25, from: 0)   # a smooth walk from 0
        #     clip.number.smooth(0.08, keep_up: false)             # a glide that lags on fast notes
        def smooth(length, reset: nil, curve: nil, from: nil, keep_up: true)
          f = MB::Sound::Filter::Smooth.new(length, sample_rate: sample_rate, curve: curve, from: from, keep_up: keep_up)

          return filter(f) if reset.nil?

          raise ArgumentError, "Smooth reset must be a graph node of triggers (got #{reset.inspect})" unless reset.respond_to?(:sample)

          MB::Sound::Filter::SampleWrapper.new(f, self, inputs: { reset: reset })
        end

        # Limits this node's slope to +max_rise+ and +max_fall+ units per
        # second.  If only one value is specified, then the other value will be
        # set to its negative.
        #
        # A value of zero for +max_fall+ outputs a cumulative maximum value, and
        # similarly for +max_rise+.
        #
        # The +:reset+ parameter may be used to set an initial value for the
        # output before any slope limiting is applied.
        #
        # This method is useful for interpolating changes to constant values (see
        # also #smooth and #filter).
        #
        # Uses MB::Sound::Filter::LinearFollower.
        def clip_rate(max_rise, max_fall = nil, reset: nil, sample_rate: self.sample_rate)
          max_fall ||= -max_rise
          max_rise ||= -max_fall
          f = MB::Sound::Filter::LinearFollower.new(sample_rate: sample_rate, max_rise: max_rise, max_fall: max_fall)
          f.reset(reset) if reset
          self.filter(f)
        end

        # Follows this node with its acceleration limited (GraphNode::Inertia).
        # The change of velocity per substep is clamped to +-+rate+ (full
        # scale is 1; a number or a node), +substeps+ per sample: slow and
        # quiet signals pass exactly, fast loud ones overshoot into
        # fixed-size limit cycles ("squelchy chirps").  Not a slope limit
        # (#clip_rate).
        #
        # +mode+ :musical (default) gives each channel its own previous
        # sample as the first substep's input; :hardware (2 substeps) runs
        # the channels as one interleaved stream: each channel's
        # first substep reads the sample before it in L, R, L, R order (left:
        # the right channel's previous sample; right: the left's current
        # one), so mono material comes out slightly different left and
        # right.  Bundles are handled whole (one Inertia per channel).
        #
        #     play 1000.hz.sine.at(-6.db).inertia(0.005)            # chirps
        #     play drums.inertia(0.045, mode: :hardware)             # slew 90: rounded clicks
        def inertia(rate, substeps: 2, mode: :musical)
          Inertia.build(self, rate, substeps: substeps, mode: mode)
        end

        # The slope of this signal (GraphNode::Derivative): how fast it
        # changes, per second (+per+ :second, the default: a full-scale sine
        # at f Hz peaks at 2 pi f) or per sample (+per+ :sample: the
        # difference of neighboring samples, a 6 dB per octave tilt).
        # +mode+ :backward (default, x[n] - x[n - 1], half a sample late) or
        # :central ((x[n] - x[n - 2]) / 2, one sample late, nothing at the
        # Nyquist frequency).  Integrating it gives this signal back
        # (#integral).  Aliases #slope, #differentiate.
        #
        #     play 110.hz.saw.at(0.3) * (1 + 0.5.hz.lfo.derivative.aclip(0, 4) * 0.2)  # louder while the LFO rises
        #     play noise.slope(per: :sample).at(0.2)                                      # brighter noise
        def derivative(mode: :backward, per: :second)
          Derivative.new(self, mode: mode, per: per)
        end
        alias slope derivative
        alias differentiate derivative

        # The running sum of this signal (GraphNode::Integral): its area so
        # far, per second (+per+ :second, the default: a constant 1 climbs 1
        # per second, Hz integrate to cycles) or per sample (+per+ :sample).
        # Without +leak+ it is a true sum that holds and accumulates forever
        # (control signals); +leak+ (a time constant: seconds or a Length)
        # lets it fall back toward zero, so audio with DC stays bounded.
        # +reset+ (a node of triggers) restarts it at zero on each rising
        # edge; +range+ clamps it (`0..1`, `0..`).  Aliases #integrate,
        # #accumulate.
        #
        #     play 220.hz.sine.fm(0.3.hz.lfo.integral(leak: 2) * 300)                  # wandering vibrato
        #     play 110.hz.saw.lp4(200 + 1.constant.integral(reset: 2.hz.lfo.square, range: 0..1) * 3000)  # repeating sweep
        def integral(leak: nil, reset: nil, range: nil, per: :second)
          Integral.new(self, leak: leak, reset: reset, range: range, per: per)
        end
        alias integrate integral
        alias accumulate integral
      end
    end
  end
end
