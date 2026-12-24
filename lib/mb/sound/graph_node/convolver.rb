require 'forwardable'

module MB
  module Sound
    module GraphNode
      # Convolves its input with an impulse response (a recorded room, hall,
      # plate, spring, or cabinet; any FIR filter): the wet half of a
      # convolution reverb.  GraphNode#convolve builds it and adds the dry
      # mix.  Zero latency: the impulse's first 128 samples run in the time
      # domain, the rest as non-uniformly partitioned FFT convolution (see
      # MB::Sound::Convolution and the :convolve_engine kernel), so the
      # first output sample already holds the impulse's first tap, and the
      # output is the same at any buffer size.
      #
      # Channels: one or two inputs; an impulse of one channel (the same on
      # every input), two (mono in: left and right, mono to stereo; stereo
      # in: left to left, right to right), or four (true stereo, in the
      # order left to left, left to right, right to left, right to right; a
      # mono input feeds both sides).  Outputs: one for a mono input and
      # impulse, else two (a Channels bundle from #convolve).
      #
      # When every input has ended, the outputs ring for the impulse's
      # length and end on the exact sample where the convolution does.
      class Convolver
        include GraphNode
        include MultiOutput
        include SampleRateHelper
        # (running state: the inputs of the last impulse length, held in the
        # engine; #carry_adopt swaps engines' state)
        node_traits memory: :long, idle_check: :sleep_ready?, carry: :adopt

        # One output of a two-output Convolver (see Convolver#outputs).
        class Output
          extend Forwardable
          include GraphNode
          include NodeOutput
          node_traits memory: :none

          def_delegators :@convolver, :sample_rate, :sample_rate=, :at_rate

          # The output channel index (0-based).
          attr_reader :index

          def initialize(convolver:, index:)
            @owner = convolver
            @convolver = convolver
            @index = index
          end

          def sample(count)
            @convolver.sample_internal(count, index: @index)
          end

          def sources
            { convolver: @convolver }
          end

          def to_s
            "Convolver output #{@index} of #{@convolver.outputs.length}"
          end
        end

        # Paths [input, output, impulse channel] by [inputs, impulse
        # channels].
        PATHS = {
          [1, 1] => [[0, 0, 0]],
          [2, 1] => [[0, 0, 0], [1, 1, 0]],
          [1, 2] => [[0, 0, 0], [0, 1, 1]],
          [2, 2] => [[0, 0, 0], [1, 1, 1]],
          [1, 4] => [[0, 0, 0], [0, 1, 1], [0, 0, 2], [0, 1, 3]],
          [2, 4] => [[0, 0, 0], [0, 1, 1], [1, 0, 2], [1, 1, 3]],
        }.freeze

        # Impulse samples below this fraction of the impulse's peak at its
        # end are dropped (their tail is under -120 dB).
        TRIM_FLOOR = 1e-6

        # Where a #brief? impulse starts and ends, of its peak.
        BRIEF_START = 0.05
        BRIEF_END = 1e-3

        # The longest #brief? impulse (a cell at 48 kHz).
        BRIEF_SECONDS = 1 / 60.0

        # The impulse as the engine runs it: an Array of DFloats (after
        # +gain+, normalization, +predelay+, and +length+).
        attr_reader :impulse

        # The block size of a uniform plan (the +partition:+ option), or nil
        # for the default non-uniform plan (see Convolution.plan).
        attr_reader :partition

        # The partition plan (Convolution::Plan).
        attr_reader :plan

        # The input nodes (sampler branches).
        attr_reader :inputs

        # Output nodes: [self] for one output, else Output nodes.
        attr_reader :outputs

        attr_reader :sample_rate

        # The linear gain applied to the impulse (after normalization).
        attr_reader :gain

        # Creates a convolver of +inputs+ (an Array of one or two nodes)
        # with +impulse+: an Array of one, two, or four DFloat/SFloat
        # channels at +sample_rate+, already read (GraphNode#convolve reads
        # Samples, files, and NArrays).  +gain+ (linear) scales it after
        # +normalize+ (true: the impulse's energy per output is 1, so
        # broadband sound comes out at about its input power), +predelay+
        # (samples) delays it, and +length+ (samples, or nil for all of it)
        # truncates it with a raised-cosine fade over its last +fade+
        # samples.  Then, before normalization: +reverse+ turns the kept
        # impulse around, +attack+ (samples) fades its start in from
        # +attack_level+ (a linear gain), linearly or along +attack_curve+ (a
        # Curve mapping the attack's progress, or nil), and +decay+ (a linear
        # gain in 0..1, or nil) turns its end down to that level along an
        # exponential across the kept length.  After normalization and
        # +gain+, +impulse_width+ scales the side of a two- or four-channel
        # impulse's output pairs (Convolver.widen).  +partition+ makes the plan
        # uniform with blocks of that many samples (nil: the default
        # non-uniform plan, Convolution.plan).
        def initialize(inputs:, impulse:, sample_rate:, gain: 1.0, normalize: true, predelay: 0, length: nil, fade: nil,
                       reverse: false, attack: 0, attack_level: 0.0, attack_curve: nil, decay: nil, impulse_width: 1.0, partition: nil)
          inputs = Array(inputs)
          raise ArgumentError, "A convolver takes one or two inputs (got #{inputs.length})" unless [1, 2].include?(inputs.length)
          inputs.each_with_index do |i, idx|
            raise ArgumentError, "Convolver input #{idx} must be a graph node (got #{i.inspect})" unless i.respond_to?(:sample)
          end
          impulse = [impulse] if impulse.is_a?(Numo::NArray) # (Array(narray) would make one channel per sample)
          channels = Array(impulse).map { |c| Numo::DFloat.cast(c).flatten }
          unless [1, 2, 4].include?(channels.length)
            raise ArgumentError, "An impulse has 1, 2, or 4 channels (got #{channels.length})"
          end
          raise ArgumentError, 'The impulse is empty' if channels.all? { |c| c.length == 0 }
          raise ArgumentError, 'The impulse holds a value that is not finite' unless channels.all? { |c| c.isfinite.all? }

          @sample_rate = sample_rate.to_f
          @inputs = inputs.map(&:get_sampler)
          @paths = PATHS.fetch([@inputs.length, channels.length])
          @output_count = @paths.map { |p| p[1] }.max + 1
          @gain = gain.to_f
          @impulse = shape_impulse(channels, normalize: normalize, predelay: Integer(predelay), length: length && Integer(length), fade: fade && Integer(fade),
                                   reverse: reverse, attack: Integer(attack || 0), attack_level: attack_level.to_f, attack_curve: attack_curve,
                                   decay: decay&.to_f, impulse_width: impulse_width.to_f)
          @measured = [@sample_rate, @impulse].freeze
          @partition = partition && Integer(partition)
          start_engine
          @ins = Array.new(@inputs.length)
          @pads = Array.new(@inputs.length)
          @out_sets = [nil, nil]
          @set = 0
          @results = nil
          @sampled = Array.new(@output_count, false)
          @sampled_count = 0
          @node_type_name = 'Convolver'
          @outputs = @output_count == 1 ? [self].freeze : Array.new(@output_count) { |i| Output.new(convolver: self, index: i) }.freeze
        end

        def sources
          @inputs.each_with_index.to_h { |inp, i| [:"input_#{i}", inp] }
        end

        # Changes the sample rate, the inputs' too.  The impulse is resampled
        # from the one given, keeping its gain at every frequency
        # (Resample::MinPhase.impulse), and the convolver restarts silent.
        # The resampled impulse comes a little late (8 samples from 48 to
        # 96 kHz), so a short impulse mixed with the dry signal combs at the
        # new rate; a reverb is too long to show it.
        def sample_rate=(rate)
          before = @sample_rate
          super
          return self if @sample_rate == before

          measured_rate, measured = @measured
          @impulse = measured
          unless @sample_rate == measured_rate
            @impulse = measured.map { |c| Resample::MinPhase.impulse(c, measured_rate, @sample_rate) }
          end
          start_engine
          self
        end
        alias at_rate sample_rate=

        # The impulse's length in samples (after trimming).
        def impulse_length
          @length
        end

        # Silence: forgets what the inputs played (the impulse stays).
        def reset
          @engine.reset
          self
        end

        # True when everything the inputs played has rung out (the engine is
        # silent until they sound again), or for a #brief? impulse, which
        # colors its input as a filter does: noise through one under an
        # envelope would keep a drum voice awake forever.
        def sleep_ready?
          @brief || @engine.quiet?
        end

        # True for an impulse that starts at once (at BRIEF_START of its peak
        # or more), is over (under BRIEF_END of it) in BRIEF_SECONDS, and has
        # no gap half a cell long of the grid sleepers fall asleep on
        # (Synth::SKIP_GRID).  A sleep follows a silent cell, and such an
        # impulse isn't silent for a cell before its end, so what it still
        # holds is silent too, or was silenced after the convolver, as by an
        # envelope.
        def brief?
          @brief
        end

        # Session::Carry: same impulse layout (the state must fit).
        def carry_fits?(old)
          old.class == self.class && old.engine_shape == engine_shape
        end

        # Swaps running state with +old+ (see NodeTraits' +carry+).
        def carry_adopt(old)
          @engine.swap_state(old.carry_engine)
          NodeTraits.swap_contents(@ended, old.instance_variable_get(:@ended))
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
        end

        ADOPT_IVARS = %i[@position @end_position @done].freeze

        # For #carry_fits?: [head taps, inputs, outputs, impulse channels,
        # paths, levels].
        def engine_shape
          @engine.shape
        end

        # For #carry_adopt.
        def carry_engine
          @engine
        end

        # The next +count+ samples of a one-output convolver.
        def sample(count)
          raise 'This convolver has several outputs: sample them (#outputs)' if @output_count != 1

          r = run(count)
          r && r[0]
        end

        # For Output#sample: runs every output when one is sampled again
        # (each output once per buffer, like Reverb's outputs).
        def sample_internal(count, index:)
          if @sampled[index] || @results.nil? && @sampled_count == 0
            if @sampled[index] && @sampled_count < @output_count
              warn "Convolver output #{index} sampled again before the others"
            end
            @sampled.fill(false)
            @sampled_count = 0
            @results = run(count)
          end
          @sampled[index] = true
          @sampled_count += 1
          @results&.[](index)
        end

        def to_s
          "Convolver (#{@impulse.length} ch, #{format('%.3f', @length / @sample_rate)} s, #{@plan})"
        end

        private

        # Makes the engine for the impulse, silent, at its first sample.
        def start_engine
          @length = @impulse.map(&:length).max
          @brief = brief_impulse?
          @runner = Convolution::Runner.new(@impulse, inputs: @inputs.length, outputs: @output_count, paths: @paths, partition: @partition)
          @plan = @runner.plan
          @engine = @runner.engine
          @position = 0
          @ended = Array.new(@inputs.length, false)
          @end_position = nil
          @done = false
        end

        # See #brief? (of the impulse as given, scaled to the rate it plays
        # at: resampling delays its start by a few samples).
        def brief_impulse?
          rate, given = @measured
          given.all? { |c|
            level = c.abs
            peak = level.max
            loud = level.gt(peak * BRIEF_END).where
            gap = loud.length > 1 ? (loud[1..] - loud[0...-1]).max : 0
            level[0] >= peak * BRIEF_START && ((loud[-1] || 0) + 1) <= BRIEF_SECONDS * rate && gap * @sample_rate / rate <= Synth::SKIP_GRID / 2
          }
        end

        # Applies the length, reverse, attack, decay, normalization, gain,
        # and predelay to the impulse channels, in that order.
        def shape_impulse(channels, normalize:, predelay:, length:, fade:, reverse: false, attack: 0, attack_level: 0.0, attack_curve: nil,
                          decay: nil, impulse_width: 1.0)
          raise ArgumentError, "Predelay can't be negative" if predelay < 0
          raise ArgumentError, "Attack can't be negative" if attack < 0
          raise ArgumentError, 'The attack level is a gain from 0 to 1' unless (0.0..1.0).cover?(attack_level)
          raise ArgumentError, 'Decay is a gain above 0, up to 1' unless decay.nil? || (decay > 0 && decay <= 1)
          raise ArgumentError, 'The impulse width is 0 or more' unless impulse_width >= 0 && impulse_width.finite?

          len = channels.map(&:length).max
          channels = channels.map { |c|
            c.length < len ? Numo::DFloat.zeros(len).tap { |z| z[0...c.length] = c } : c.dup
          }

          if length
            raise ArgumentError, 'The impulse length must be positive' if length <= 0
            if length < len
              channels = channels.map { |c| c[0...length].dup }
              f = (fade || length / 4).clamp(0, length)
              if f > 0
                ramp = Numo::DFloat.new(f).seq(0.5) / f # (sample centers)
                win = (Numo::NMath.cos(ramp * Math::PI) + 1) * 0.5
                channels.each { |c| c[(length - f)..] = c[(length - f)..] * win }
              end
            end
          end

          channels = channels.map { |c| c.reverse.dup } if reverse

          kept = channels[0].length
          if attack > 0 && attack_level < 1
            n = [attack, kept].min
            pos = Numo::DFloat.new(n).seq(0.5) / attack # (sample centers)
            pos = Numo::DFloat.cast(attack_curve.map(pos)) if attack_curve
            ramp = pos * (1 - attack_level) + attack_level
            channels.each { |c| c[0...n] = c[0...n] * ramp }
          end
          if decay && decay < 1 && kept > 1
            # decay ** (t / kept): an even fall in dB, the given level at the end
            env = Numo::NMath.exp(Numo::DFloat.new(kept).seq * (Math.log(decay) / kept))
            channels = channels.map { |c| c * env }
          end

          # Drop the quiet end (under -120 dB of the peak)
          peak = channels.map { |c| c.abs.max }.max
          if peak > 0
            last = channels.map { |c| (c.abs > peak * TRIM_FLOOR).where.to_a.last || 0 }.max
            channels = channels.map { |c| c[0..last].dup } if last + 1 < channels[0].length
          end

          scale = @gain
          if normalize && peak > 0
            energy = Array.new(@output_count, 0.0)
            @paths.each { |_, o, r| energy[o] += (channels[r]**2).sum }
            # (a mono input feeding a true-stereo impulse: both sides' paths
            # add coherently, but normalizing them as uncorrelated is close
            # enough for a level)
            mean = energy.sum / energy.length
            scale /= Math.sqrt(mean) if mean > 0
          end
          channels = channels.map { |c| c * scale } if scale != 1
          channels = Convolver.widen(channels, impulse_width) if impulse_width != 1 && channels.length > 1

          if predelay > 0
            channels = channels.map { |c| Numo::DFloat.zeros(predelay + c.length).tap { |z| z[predelay..] = c } }
          end
          channels
        end

        # The impulse +channels+ (2: left, right; 4: true stereo, each input's
        # pair to the left and right outputs) with the side of each output
        # pair scaled by +width+: (L + R) / 2 + width * (L - R) / 2 on the
        # left, minus on the right.
        def self.widen(channels, width)
          a = (1 + width) * 0.5
          b = (1 - width) * 0.5
          channels.each_slice(2).flat_map { |l, r| [l * a + r * b, l * b + r * a] }
        end

        # Convolves the next +count+ samples into this buffer's output set.
        def run(count)
          return nil if @done

          n = count
          alive = false
          bad = nil
          @inputs.each_with_index do |inp, i|
            if @ended[i]
              @ins[i] = nil
              next
            end
            buf = inp.sample(count)
            if buf.nil? || buf.empty?
              @ended[i] = true
              @end_position = [@end_position || 0, @position].max
              @ins[i] = nil
              next
            end

            buf = float_input(buf)
            unless Finite.all?(buf)
              # (the engine would play it back for the impulse's length)
              (bad ||= []).concat((~buf.isfinite).where.to_a)
              buf = Finite.clean(buf)
            end
            if buf.length < count
              @ended[i] = true
              @end_position = [@end_position || 0, @position + buf.length].max
              pad = @pads[i]
              pad = @pads[i] = Numo::SFloat.zeros(count) unless pad && pad.length == count
              BufferHelper.zero(pad)
              pad[0...buf.length] = buf
              @ins[i] = pad
            else
              alive = true
              @ins[i] = buf
            end
          end

          unless alive
            # every input has ended: ring for the impulse's length
            stop = (@end_position || @position) + @length - 1
            n = [count, stop - @position].min
            if n <= 0
              @done = true
              return nil
            end
          end

          outs = output_set(count)
          @runner.run(outs, @ins, n)
          # A bad number comes out where it came in, so its track is silent
          # for this buffer and named (Session::BadNumbers)
          bad&.each { |j| outs.each { |o| o[j] = Float::NAN } }
          @position += n
          return outs if n == count

          @done = true if @ended.all?
          outs.map { |o| o[0...n] }
        end

        # A float32 contiguous copy of +buf+ only if it isn't one already.
        def float_input(buf)
          buf = buf.real if buf.is_a?(Numo::SComplex) || buf.is_a?(Numo::DComplex)
          buf = Numo::SFloat.cast(buf) unless buf.is_a?(Numo::SFloat)
          buf = buf.dup unless buf.contiguous?
          buf
        end

        # Alternating sets of output buffers of +count+ samples, so a Tee
        # sharing one output's last buffer keeps it while another output
        # starts the next.
        def output_set(count)
          @set ^= 1
          s = @out_sets[@set]
          s = @out_sets[@set] = Array.new(@output_count) { Numo::SFloat.zeros(count) } unless s && s[0].length == count
          s
        end
      end
    end
  end
end
