module MB
  module Sound
    class Curve
      # What reads a drawn curve (Points), and how its x are taken there.  A
      # curve is a function and knows no place; each of these answers for one:
      #
      # | Word | plain x | x with units | past the ends |
      # |---|---|---|---|
      # | `tween(curve)` | bars | bars, note lengths, seconds | holds; with `loop:` goes round, by a length back to its first value |
      # | `curve.lfo` | seconds | the same | goes round |
      # | `curve.lfo(1.bar)` | a cycle, 0 to 1 | - | goes round |
      # | `pitch.wavetable(curve)` | a cycle, 0 to 1 | - | goes round |
      # | `sig.ease(curve)`, `around(curve:)` | the signal's own numbers | notes, Hz, octaves (a key) | holds (`edges:`) |
      # | `tremolo(shape: curve)` | a cycle, 0 to 1 | - | goes round |
      # | `compand(curve)`, `shape_db(curve)` | - | dB | goes on along its lines |
      #
      # What a word can't read it refuses (Misread), or with Points#fit takes
      # stretched over all it has.
      module Reading
        # What reads each kind of x (Points#x_unit).
        READERS = {
          bars: 'bars, which the song reads: tween(curve), or curve.lfo',
          seconds: 'seconds, which the song reads: tween(curve), or curve.lfo',
          key: 'notes (or Hz, or octaves), which a key reads: v.keytrack or v.freq',
          db: 'levels in dB, which compand and shape_db read',
        }.freeze

        # A curve as a signal reads it (.signal): the curve, the input range it
        # is stretched over (nil: its own x), and how the signal's numbers become
        # its x: nil as they are, :hz octaves from C4 of a frequency, :number
        # those of a note number, or a knob's Spec holder (#spec), where in its
        # travel it is, 0 to 1, whatever range it has by then.  +whole+ is Curve#lfo's, whose call says all
        # there is to set.
        Signal = Data.define(:curve, :input, :convert, :middle, :whole) do
          def initialize(curve:, input:, convert: nil, middle: nil, whole: false) = super

          # What a knob's travel is over (nil for anything else), which a line may
          # change under a held value.
          def travel = (convert.spec if convert.respond_to?(:spec))

          # The x of signal values +x+ (a Numo::DFloat of the caller's, which it
          # overwrites).
          def convert!(x)
            case convert
            when :hz
              x.inplace.clip(1e-9, Float::MAX)
              x[0..] = Numo::NMath.log2(x)
              x.inplace - Math.log2(middle)
            when :number
              x.inplace - 60.0
              x.inplace / 12.0
            when nil
            else x[0..] = convert.spec.position(Numo::DFloat.cast(x))
            end
            x
          end
        end

        module_function

        # What is said of a curve that +reads+ can't read.
        def refusal(curve, reads) = "This curve's x are #{READERS.fetch(curve.x_unit, 'plain numbers')}; #{reads}"

        # +curve+ as +source+ reads it in +call+ (:ease, :aease, :around; the
        # curve its argument +at+), +input+ the range given for it.
        def signal(curve, source, input: nil, call: :ease, at: 0)
          return Signal.new(curve: curve, input: input) if curve.points.nil?

          node = GraphNode.climb_tee_tree(source)
          kind = kind_of(node)
          keyed = curve.x_unit == :key && !kind.nil?
          middle = Points.middle_c if kind == :hz
          if curve.fit?
            # (a knob by its travel: all of the curve over all of the knob)
            knob = knob_of(node)
            return Signal.new(curve: curve.progress, input: 0.0..1.0, convert: knob) if knob && input.nil?
            range = input || range_of(node)
            return Signal.new(curve.progress, converted(range, kind == :hz ? :hz : nil, middle), (:hz if kind == :hz), middle) if range
            unless keyed
              raise ArgumentError, "#{refusal(curve, "#{call} can't tell how far #{named(node)} goes, to stretch it over that")}#{'.  Say it: in: 0..1' if at == 0}"
            end
          elsif curve.x_unit && !keyed
            what = refusal(curve, "#{call} reads #{named(node)}")
            range = input.nil? ? range_of(node) : nil
            if range.nil? && input.nil? && at != 0
              raise ArgumentError, "#{what}, and .fit can't tell how far that goes, to stretch the curve over it"
            end
            over = if input then 'the range given'
                   elsif range then "#{named(node)} (#{number(range.begin)} to #{number(range.end)})"
                   else 'its range, which only you know'
                   end
            raise Misread.new(what, curve: curve, call: call, at: at, over: over, add: ('in: 0..1' if input.nil? && range.nil?))
          end
          return Signal.new(curve: curve, input: input) unless keyed

          convert = kind unless kind == :key
          Signal.new(curve, converted(input, convert, middle), convert, middle)
        end

        # +range+ in the x that +convert+ makes, or nil for none.
        def converted(range, convert, middle)
          return range if range.nil? || convert.nil?
          range = GraphNode::CurveShaper.range(range, 'input')
          x = Signal.new(nil, nil, convert, middle).convert!(Numo::DFloat[range.begin, range.end])
          x[0]..x[1]
        end

        # What the values of +node+ are to a curve of notes: :hz, :number (note
        # numbers), :key (octaves from C4), or nil for something else.
        def kind_of(node)
          return node.instance_variable_get(:@curve_kind) if node.instance_variable_defined?(:@curve_kind)
          case node
          when Notes::Number then return :number
          when Notes::Frequency then return :hz
          end
          case GraphNode::MapNode.unit_of(node)
          when 'Hz' then :hz
          when 'oct', 'octaves' then :key
          end
        end

        # Says that +node+'s values are +kind+ (.kind_of).  Returns it.
        def mark(node, kind)
          node.instance_variable_set(:@curve_kind, kind)
          node
        end

        # The knob +node+ reads, or nil.
        def knob_of(node) = node.is_a?(GraphNode::Knob) ? node : (node.knob if node.is_a?(GraphNode::Knob::Reader))

        # The range +node+ moves in, where it is known: a knob's, a phase's
        # cycle, an oscillator's, a velocity's or envelope's 0 to 1, or a cable's
        # around one of these.
        def range_of(node)
          case node
          when GraphNode::Knob then node.spec.range
          when GraphNode::Knob::Reader then node.knob.spec.range
          when MB::Sound::Tone
            return 0.0..1.0 if node.phasor?
            r = node.range
            r if r.is_a?(Range) && r.begin.is_a?(Numeric) && r.end.is_a?(Numeric) && r.begin != r.end
          when MB::Sound::Envelope, Notes::Velocity then 0.0..1.0
          when GraphNode::MapNode
            r = node.linear_range { |source| range_of(GraphNode.climb_tee_tree(source)) }
            r unless r.nil? || r.begin == r.end
          end
        end

        # What +node+ is called in messages.
        def named(node)
          case node
          when GraphNode::Knob then "the knob #{node.spec.name.inspect}"
          when GraphNode::Knob::Reader then "the knob #{node.knob.spec.name.inspect}"
          when MB::Sound::Tone then node.phasor? ? 'a phase' : 'an oscillator'
          when Notes::Number then 'note numbers'
          when Notes::Frequency then 'a frequency'
          else kind_of(node) == :key ? 'a key' : 'a signal'
          end
        end

        def number(v) = v == v.round ? v.round.to_s : MB::M.sigfigs(v, 4).to_s

        # One cycle of +curve+ for +call+ (a wavetable, an LFO at a rate, a
        # tremolo), x from 0 to 1.  +values+ (a Range) is what its values have to
        # be: plain numbers, or with Points#fit stretched over it; nil for
        # any.
        def cycle(curve, call:, at: 0, values: nil, add: nil)
          return curve if curve.points.nil?
          unless curve.fit?
            what = if curve.x_unit then refusal(curve, "#{call} reads a cycle, 0 to 1")
                   elsif curve.domain.begin < 0 || curve.domain.end > 1
                     "#{call} reads a cycle, x from 0 to 1 (this curve's go from #{number(curve.domain.begin)} to #{number(curve.domain.end)})"
                   elsif values && curve.unit
                     "#{call} takes plain numbers, #{number(values.begin)} to #{number(values.end)}; this curve gives #{Points::UNITS[curve.unit]}"
                   end
            raise Misread.new(what, curve: curve, call: call, at: at, add: add, over: "a cycle#{" and #{number(values.begin)} to #{number(values.end)}" if values && curve.unit}") if what
            return curve.cycle
          end
          return curve.progress.closed if values.nil?
          (curve.leveled(values.begin, values.end) || raise(ArgumentError, "#{call}: this curve is flat (#{curve.inspect}), so there is nothing to stretch over #{number(values.begin)} to #{number(values.end)}")).closed
        end

        # +curve+ (with units, or Points#fit) as the way from one value to
        # another, over 0 to 1 both ways (Curve.from).
        def way(curve)
          unless curve.fit?
            what = curve.x_unit ? refusal(curve, 'here a curve goes from 0 to 1')
                                : "A curve with values in #{Points::UNITS[curve.unit]} says where a signal goes (node.ease(#{curve.to_ruby || curve})); here a curve goes from 0 to 1"
            raise Misread.new(what, curve: curve, over: '0 to 1')
          end
          curve.leveled(0.0, 1.0) || raise(ArgumentError, "This curve is flat (#{curve.inspect}), and here a curve goes from 0 to 1")
        end

        # What Curve#lfo plays: the cycle and its rate.
        def round(curve, rate)
          return [cycle(curve, call: :lfo, at: :receiver), rate] unless rate.nil?
          raise ArgumentError, "An LFO along a named curve needs a rate: #{curve.to_ruby || 'curve'}.lfo(1.bar)" if curve.points.nil?

          unless [nil, :bars, :seconds].include?(curve.x_unit)
            raise ArgumentError, "#{refusal(curve, 'an LFO needs to know how long that is')}: #{curve.fit.inspect}.lfo(1.bar)" if curve.fit?
            raise Misread.new(refusal(curve, 'an LFO reads seconds or bars'), curve: curve, call: :lfo, at: :receiver, over: 'a cycle', add: '1.bar')
          end
          length = curve.domain.end
          raise ArgumentError, "An LFO's curve goes from 0 to how long it takes (this one's x are #{number(curve.domain.begin)} to #{number(length)})" if curve.domain.begin < 0 || length <= 0
          [curve.from_zero, curve.x_unit == :bars ? GraphNode.build_setting(curve.points.last[0]) : Length::Seconds.new(length)]
        end

        # A phase from 0 to 1 at LFO rate +rate+ (GraphNode::ModulationLfo's
        # rates).
        def phase(rate)
          rate = GraphNode.build_setting(rate) unless rate.respond_to?(:sample)
          case rate
          when Sequence::Duration, Sequence::NodeDuration then rate.hz.phasor
          when Pitch then rate.phasor
          when Length then (1.0 / rate.to_seconds(sample_rate: 48000)).hz.phasor
          when Numeric
            raise ArgumentError, "An LFO's rate is more than 0 Hz (got #{rate.inspect})" unless rate.real? && rate > 0 && rate.to_f.finite?
            rate.to_f.hz.phasor
          when GraphNode then rate.tone.phasor
          else raise ArgumentError, "An LFO's rate is Hz, a pitch, a length (1.bar, 3.seconds), or a node of Hz (got #{rate.inspect})"
          end
        end

        # The rows of Dynamics::Transfer.points for +curve+ in +call+ (compand,
        # shape_db): levels in dB both ways.
        def levels(curve, call)
          raise ArgumentError, "#{call} takes a curve drawn by its points: Curve[-60.db => -60.db, 0.db => -12.db]" if curve.points.nil?
          return curve.level_rows if curve.x_unit == :db && curve.unit == :db
          has = [curve.x_unit ? "its x are #{Points::X_UNITS[curve.x_unit]}" : 'its x have no unit', curve.unit ? "its values are #{Points::UNITS[curve.unit]}" : 'its values have none']
          raise ArgumentError, "#{call} reads levels in dB both ways, Curve[-60.db => -60.db, 0.db => -12.db], from #{curve.inspect}: #{has.join(' and ')}" \
                               "#{', and levels have no ends to stretch it over' if curve.fit?}"
        end
      end
    end
  end
end
