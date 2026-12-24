module MB
  module Sound
    class Param
      # Ranges for the numbers a DSL call takes (live-params-1, 2026-12-14):
      # the one source of a setting's range and curve when the code gives
      # only a number (a bound literal's knob, the patch inspector's and a
      # control surface's entries, a default the code left out), and of the
      # step an arrow key takes on it.
      #
      # Lookup order (.value_range): a range the caller declares; the
      # names table (Param.names: cutoff, attack, mix, ...); time names
      # (`sweep_time`, `upward_attack`: Param.time_entry, 0.1 ms..10 s and
      # more); this file's Settings for the DSL method's own setting, then
      # for its name alone; envelope point names (`:t2`, `:t2_level`,
      # `:release_curve`); else a guess around the value (0..4x), marked
      # :guess so a fader can say so.
      #
      # The DSL settings the names table doesn't cover were found by the
      # live-params-1 audit (93 continuous settings without range metadata);
      # counts, sample rates, and lists stay out (structural, not ranges).
      module Settings
        # { name => [range, curve or nil] } for a setting of any DSL method,
        # and { method => { name => [range, curve] } } for one method's own
        # (built on first use: unit values need their classes).
        def self.table
          @table ||= build
        end

        def self.build
          s = ->(x) { x.seconds }
          by_name = {
            # levels and amounts (0..1 unless noted)
            amplitude: [0.0..2.0], amount: [0.0..1.0], wet: [0.0..1.0], dry: [0.0..1.0], jitter: [0.0..1.0], dither: [0.0..1.0],
            scan: [0.0..1.0], keytrack: [0.0..1.0], attack_level: [0.0..1.0], impulse_width: [0.0..2.0],
            downward: [0.0..1.0], upward: [0.0..1.0],
            # phases in cycles
            phase: [0.0..1.0], stereo_phase: [0.0..1.0],
            # dynamics
            knee: [0.0..24.0], # (dB as plain numbers: knee: 6)
            makeup: [-24.db..24.db], ratio: [1.0..20.0, :exp], upward_ratio: [1.0..20.0, :exp],
            max_gain: [0.db..48.db], ceiling: [-24.db..0.db],
            # times (seconds; exp where they can't be zero)
            hold: [s.(0.0)..s.(2)], lookahead: [s.(0.0)..s.(0.05)], rms: [s.(0.0005)..s.(1), :exp],
            predelay: [s.(0.0)..s.(0.5)], holdoff: [s.(0.0)..s.(1)],
            max_delay: [s.(0.001)..s.(10), :exp], length: [s.(0.001)..s.(60), :exp], fade: [s.(0.0)..s.(10)],
            delay: [s.(0.0)..s.(10)],
            # pitch and frequency
            fundamental_hz: [20.hz..20000.hz], base: [20.hz..20000.hz], transpose: [-24.0..24.0], shift: [-24.0..24.0],
            stretch: [0.25..4.0, :exp], increment: [0.0001..1.0, :exp],
            # reverbs, voices, and shapes (the shipped instruments' literals)
            room_size: [0.0..1.0], damping: [0.0..1.0], position: [-1.0..1.0], pan_spread: [0.0..1.0], spread: [0.0..1.0],
            amplitude_at: [0.0..1.0], phase_with_phase: [0.0..1.0], width_pwm: [0.0..1.0], curve: [-60.0..60.0],
            skew: [0.01..0.99], # (Notes#lfo's triangle: the share of a cycle spent rising, 0 and 1 excluded)
            pitch_spread: [0.0..12.0], # (grains: semitones either way)
            beat: [0.0..20.0], glide: [0.0..24.0], highpass: [20.hz..20000.hz], min_gap: [s.(0.0001)..s.(2), :exp],
            h1: [-1.0..1.0], h2: [-1.0..1.0], h3: [-1.0..1.0], h4: [-1.0..1.0], h5: [-1.0..1.0], h6: [-1.0..1.0], h7: [-1.0..1.0], h8: [-1.0..1.0],
            # shapers
            limit: [0.05..2.0], min: [-2.0..2.0], max: [-2.0..2.0], floor: [-60.db..0.db], from: [-1.0..1.0],
          }
          by_method = {
            # a delay network's taps' mix and a series' spacing
            bandpass_series: { ratio: [0.25..4.0, :exp] }, peq_series: { ratio: [0.25..4.0, :exp] },
            # LUFS targets and riding speeds (dB, dB per second)
            # reductions (LiteralBinding::REDUCTIONS: a knob holds the
            # trough's gain)
            tremolo: { depth: [-60.db..0.db] }, trem: { depth: [-60.db..0.db] }, amplitude_modulation: { depth: [-60.db..0.db] },
            duck: { amount: [-60.db..0.db] }, sidechain_duck: { amount: [-60.db..0.db] },
            ride: { target: [-40.0..0.0], start: [-24.db..24.db], range: [0.db..24.db], down: [0.1..30.0, :exp], up: [0.1..30.0, :exp], gate: [0.0..40.0] },
            squeeze: { time: [0.1..10.0, :exp] },
            # a reverb's network (as ReverbSettings has them)
            reverb: { shimmer: [0.0..1.0], crush: [0.0..16.0], freeze: [0.0..1.0], drive: [0.0..10.0], level: [0.0..2.0] },
            # a voice LFO's offset (Notes#lfo: a unipolar one's 0.5)
            lfo: { constant: [-1.0..1.0] },
            # a compander's ceiling on gains above full scale (dB)
            compand: { over: [-100.0..12.0] },
          }
          { names: by_name.freeze, methods: by_method.transform_values(&:freeze).freeze }.freeze
        end
      end

      # Arrow-key steps on time and frequency values (live-params-1; his
      # 2026-12-13 note: "tune within 50ms or better at 750ms"): one press
      # multiplies by KEY_RATIO (a quarter tone, 2.9%: 22 ms at 750 ms; a
      # fine press, a tenth of that, 2.2 ms), so a step is the same share
      # of the value at any length.  A step of the knob's position was 26%
      # of the value along a 0.1 ms..10 s exp range (+194 ms at 750 ms) and
      # a fixed 40 ms along a linear 0.01..2 s one (measured on his bass's
      # envelope and filter decay, 2026-12-14).
      KEY_RATIO = 2.0 ** (1.0 / 24)

      class << self
        # The range entry ({ range:, curve: }) for setting +name+ of DSL
        # method +method+ (nil: any method), or nil: SETTINGS by method,
        # then by name.
        def setting_entry(name, method = nil)
          t = Settings.table
          row = (method && t[:methods][method.to_sym]&.[](name.to_sym)) || t[:names][name.to_sym]
          row && { range: row[0], curve: row[1] }.compact
        end

        # Ranges for envelope point names no names-table entry covers
        # (sound-design-2's envelope editor): a segment list's times (:t2,
        # an attack's range), levels (:t2_level, 0..1, widened to hold the
        # value), and curves (:t2_curve, :release_curve: -60..60 dB).
        def envelope_entry(name)
          case name.to_s
          when /\At\d+\z/ then name_entry(:attack)
          when /\At\d+_level\z/ then { range: 0.0..1.0 }
          when /_curve\z/ then { range: -60.0..60.0 }
          end
        end

        # A setting named +name+ at +value+ (a number, Pitch, or Length) as
        # a ranged default, `(lo..hi).at(value)`, and where its range came
        # from: [Param::Ranged, from], +from+ :samples (a length in samples),
        # :musical (a tempo length:
        # .musical_lengths' choices), :declared (+range+ given),
        # :names (the names table), :setting (SETTINGS, for +method+'s
        # setting or the name), :envelope (an envelope point), :time (named
        # as a time), or :guess (0..4x the value).  The range is widened to
        # hold the value.  The one rule for a literal's or default's range
        # (bind's knob, the inspector's entries; moved from
        # Arrangement::LiteralBinding.knob_default).
        def value_range(name, value, range = nil, method: nil)
          return [Ranged.new(range: musical_lengths(value), default: value), :musical] if range.nil? && value.is_a?(Sequence::Duration)

          v = value.is_a?(Pitch) ? value.frequency.to_f.hz : value
          v = v.to_f if v.is_a?(Length::Samples) || (v.is_a?(Numeric) && !v.is_a?(Length) && !v.is_a?(Decibels))
          return [fit_range(range, v), :declared] if range

          # (times by name before Settings: every time setting reaches 0.1
          # ms..10 s, tuner-fixes-2's rule; time_knob_ranges_spec.  A length
          # in samples counts in samples: no seconds range fits it)
          finds = [[:names, -> { name.to_s == 'frequency' && magnitude(v).to_f < 20 ? name_entry(:rate) : name_entry(name) }],
                   [:time, -> { time_entry(name) }], [:setting, -> { setting_entry(name, method) }], [:envelope, -> { envelope_entry(name) }]]
          unless value.is_a?(Length::Samples)
            finds.each do |src, find|
              entry = find.call or next
              # (an entry of another unit than the value's, a rate's Hz for
              # a rate given as a period, is passed over)
              ranged = begin
                fit_range(entry[:range], v)
              rescue Error, ArgumentError, TypeError
                nil
              end
              return [ranged, src] if ranged
            end
          end
          # (a length in samples: up to a second at 48 kHz, or four times it)
          return [fit_range(0.0..[48000.0, v.to_f * 4].max, v), :samples] if value.is_a?(Length::Samples)

          [fit_range(guess_range(v), v), :guess]
        end

        # (.value_range) Range +r+ with +v+ in its unit, widened to hold
        # it, as `(lo..hi).at(v)`.
        def fit_range(r, v)
          if !r.begin.is_a?(Float) && !r.begin.is_a?(Integer) && v.is_a?(Float)
            # (a typed range: the literal in its unit)
            v = retype(r.begin, v)
          end
          lo = magnitude(r.begin)
          hi = magnitude(r.end)
          m = magnitude(v)
          r = (m < lo ? retype(r.begin, m) : r.begin)..(m > hi ? retype(r.end, m) : r.end) if m < lo || m > hi
          r = r.begin.to_f..r.end.to_f if r.begin.is_a?(Integer) && v.is_a?(Float)
          r.at(v)
        end

        # (.value_range) A range around +v+ when nothing names one: -60 dB
        # to 0 dB for Decibels, a quarter to four times a frequency, zero to
        # four times a length or a number (from four times a negative one).
        def guess_range(v)
          case v
          when Decibels then -60.db..0.db
          when Pitch
            m = magnitude(v).to_f
            m > 0 ? retype(v, m / 4)..retype(v, m * 4) : 0.0.hz..20.hz
          when Length::Seconds
            m = magnitude(v).to_f
            retype(v, 0.0)..retype(v, m > 0 ? m * 4 : 1.0)
          else
            f = v.to_f
            f == 0 ? 0.0..1.0 : (f > 0 ? 0.0..(f * 4) : (f * 4)..0.0)
          end
        end

        # The musical lengths a tempo-synced setting steps through, one per
        # detent (the maintainer, 2026-12-14: "Stepped musical values: 1/64
        # to 1 bar, straight, dotted, triplet; one value per detent"):
        # straight, dotted, and triplet notes from 1/64 to a whole note (a
        # 4/4 bar), in order, with +value+ (a Sequence::Duration) added
        # where it isn't one of them.  A list of choices: .value_range's
        # :musical kind.
        def musical_lengths(value = nil)
          @musical_lengths ||= [1, 2, 4, 8, 16, 32, 64].flat_map { |d|
            r = Rational(1, d)
            [r, r * 3 / 2, r * 2 / 3]
          }.select { |x| x >= Rational(1, 64) && x <= 1 }.uniq.sort.map { |x| Sequence::Duration.new(x) }.freeze
          return @musical_lengths if value.nil? || @musical_lengths.include?(value)

          (@musical_lengths + [value]).sort_by { |d| Param.magnitude(d) }
        end

        # The ranged default of a knob holding tempo length +value+ (a
        # Sequence::Duration): the musical lengths' span, 1/64 to a bar
        # (`(1.n64..1.n1).at(3.n16)`, held in whole notes, :exp), widened to
        # hold the value.  Knobs hold numbers, so the range is continuous;
        # .musical_lengths' list is what a turn of one detent steps through
        # (UI::KnobTurns.turned).  A bound tempo literal's knob
        # (Arrangement::LiteralBinding.knob_ranged) and a designed sound's
        # tempo-length time (a cell, Session::Container) both use it.
        def musical_knob_range(value)
          lengths = musical_lengths
          lo = [lengths.first, value].min_by(&:whole_notes)
          hi = [lengths.last, value].max_by(&:whole_notes)
          Ranged.new(range: lo..hi, default: value)
        end

        # The ranged default of .value_range alone.
        def for_value(name, value, range = nil, method: nil)
          value_range(name, value, range, method: method).first
        end

        # True if a param of +param+ (a Param) on knob spec +spec+ (or nil)
        # named +name+ counts a time or a frequency (typed, or a plain
        # number its name implies Hz or seconds for): arrow keys step it by
        # a ratio of its value (KEY_RATIO).
        def ratio_kind?(param, spec = nil, name = nil)
          return true if param && %i[seconds frequency samples].include?(param.type)
          %w[Hz s].include?(implied_unit(spec, name || param&.name))
        rescue StandardError
          false
        end

        # The value +presses+ arrow-key presses (1 coarse, 0.1 fine,
        # negative down) take a time or frequency at +value+ to: +value+
        # times KEY_RATIO ** +presses+, or nil when the value is not above
        # zero (a ratio can't leave zero; callers step the position then).
        def key_step(value, presses)
          v = value.to_f
          return nil unless v > 0

          v * KEY_RATIO**presses
        end
      end
    end
  end
end
