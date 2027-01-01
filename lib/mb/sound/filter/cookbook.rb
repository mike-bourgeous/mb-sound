require 'forwardable'

module MB
  module Sound
    class Filter
      # Implements a filter based on Robert Bristow-Johnson's Audio EQ Cookbook
      # formulae.
      #
      # See https://shepazu.github.io/Audio-EQ-Cookbook/audio-eq-cookbook.html
      # Or see https://webaudio.github.io/Audio-EQ-Cookbook/audio-eq-cookbook.html
      class Cookbook < Biquad
        # These must match the order in `enum filter_types` in
        # ext/mb/fast_sound/fast_sound.c
        FILTER_TYPES = [
          :lowpass,
          :highpass,
          :bandpass,
          :notch,
          :allpass,
          :peak,
          :lowshelf,
          :highshelf,
          :bandpass_skirt,
        ].freeze

        FILTER_TYPE_IDS = FILTER_TYPES.map.with_index.to_h.freeze

        # Information like units, SI formatting, etc. about extra parameters to
        # #dynamic_process, used by SampleWrapper.sample_or_narray.
        DYNAMIC_INPUTS = {
          cutoff: { si: true, unit: 'Hz', range: ->(filter) { 0..(filter.sample_rate * 0.49) } },
          quality: { si: false, unit: ' Q', range: 0..100 },
        }.freeze

        # Declared parameters (live knobs M5; read and written on the
        # SampleWrapper around it, as Filter::SVF's are): `filter(...,
        # structure: :biquad)`.  The cutoff and quality are read per sample,
        # the gain once a block.
        extend GraphNode::Declared::ClassMethods
        param :cutoff, -> { (20.0.hz..20000.0.hz).at(1000.0.hz) }, role: :tone, description: 'Cutoff or center frequency',
          read: -> { written_input(:cutoff) }, write: ->(n) { read_input(:cutoff, n) }
        param :quality, -> { (0.1..50.0).at(0.5 ** 0.5) }, role: :tone, curve: :exp, description: 'Quality (higher is narrower, or more resonant)',
          read: -> { written_input(:quality) unless written_resonance }, write: ->(n) { read_input(:quality, n) }
        param :resonance, -> { (0.0..1.0).at(0.0) }, role: :tone, description: "Resonance, on lp4's scale",
          read: -> { written_resonance }, write: ->(n) { read_resonance(n) }
        param :gain, -> { (-60.db..24.db).at(0.db) }, role: :level, clamp: false, deliver: true, description: 'Gain of the band, peak, or shelf',
          read: -> { @base_filter.gain }, write: ->(v) { @base_filter.gain = v }
        option :filter_type, ->(node) { node.base_filter.type_choices(resonance: node.written_resonance) }, role: :tone, place: [0], # (SampleWrapper#print_setting_call)
          description: 'What the filter passes', read: -> { @base_filter.filter_type }, write: ->(t) { @base_filter.filter_type = t }
        exempt :f_samp, 'wiring'
        exempt :f_center, :center_frequency, :db_gain, 'other names of the cutoff and the gain'
        exempt :bandwidth_oct, :shelf_slope, 'made into the quality'

        # The gain as a factor (nil without one).
        def gain = @db_gain && 10.0 ** (@db_gain / 20.0)

        # Another gain, from the next block on.
        def gain=(gain)
          return if gain == self.gain
          set_parameters(@filter_type, @sample_rate, @center_frequency, db_gain: 20.0 * Math.log10([gain, 1e-10].max), quality: kept_quality, bandwidth_oct: kept_bandwidth)
        end

        # The types it can turn to while it plays (Filter::SVF#type_choices).
        def type_choices(resonance: nil)
          return [@filter_type] if resonance
          @db_gain.nil? ? FILTER_TYPES - SVF::GAIN_REQUIRED : FILTER_TYPES
        end

        attr_reader :filter_type, :sample_rate, :center_frequency, :omega, :db_gain
        # The lowest cutoff in Hz of #dynamic_process (cutoffs from graph
        # nodes; NaN and negative values included), like
        # FourPole::MIN_CUTOFF.  It was 1e-10 Hz until 2026-10-07, where a
        # cookbook biquad's output grew without bound.
        DYNAMIC_MIN_CUTOFF = 1.0

        attr_reader :cutoff, :quality, :bandwidth_oct, :shelf_slope

        # Initializes a filter based on Robert Bristow-Johnson's filter cookbook.
        # +filter_type+ is one of :lowpass, :highpass, :bandpass (peak at db_gain or 0dB),
        # :notch, :allpass, :peak, :lowshelf, :highshelf, or :bandpass_skirt
        # (constant skirt gain: the peak gain is the quality, times db_gain).
        #
        # The +:shelf_slope+ should be 1.0 to have maximum slope without
        # overshoot.  See comments on https://www.musicdsp.org/en/latest/Filters/197-rbj-audio-eq-cookbook.html
        def initialize(filter_type, f_samp, f_center, db_gain: nil, quality: nil, bandwidth_oct: nil, shelf_slope: nil)
          # (every instance variable in one order: the filter types' branches
          # of #set_parameters set them in different orders, and dynamic
          # processing sets its buffers lazily; 8 shape variations made a
          # performance warning in a spec process, sampler-reach-2)
          @filter_type = @sample_rate = @center_frequency = @cutoff = @db_gain = @amp = @omega = nil
          @quality = @bandwidth_oct = @shelf_slope = @f0_max = nil
          @by_bandwidth = false
          @b0 = @b1 = @b2 = @a1 = @a2 = nil
          @dynamic_out = @dynamic_copy = @dynamic_coeffs = @dynamic_state = nil
          set_parameters(filter_type, f_samp, f_center, db_gain: db_gain, quality: quality, bandwidth_oct: bandwidth_oct, shelf_slope: shelf_slope)
          super(@b0, @b1, @b2, @a1, @a2, sample_rate: f_samp)
        end

        # See GraphNode#to_s
        def to_s
          s = "type: #{self.filter_type}"
          s << " quality: #{self.quality}" if self.quality
          s << " gain: #{self.db_gain}dB" if self.db_gain
          s << " slope: #{self.shelf_slope}" if self.shelf_slope
          s
        end

        # Sets the center/cutoff frequency of the filter.
        def center_frequency=(freq)
          if freq <= 0 || freq > @sample_rate * 0.5
            raise "Frequency #{freq.inspect} must be between 0 and sample_rate/2 (#{@sample_rate * 0.5})"
          end

          return if @center_frequency&.round(3) == freq.round(3)
          set_parameters(@filter_type, @sample_rate, freq, db_gain: @db_gain, quality: kept_quality, bandwidth_oct: kept_bandwidth)
        end

        # Sets the quality factor of the filter.
        def quality=(q)
          return if !@by_bandwidth && @quality&.round(3) == q.round(3)
          set_parameters(@filter_type, @sample_rate, @center_frequency, db_gain: @db_gain, quality: q)
        end

        # Sets the bandwidth in octaves of the filter, if this is a peaking or
        # bandpass filter.
        def bandwidth_oct=(oct)
          return if @by_bandwidth && @bandwidth_oct&.round(3) == oct.round(3)
          set_parameters(@filter_type, @sample_rate, @center_frequency, db_gain: @db_gain, bandwidth_oct: oct)
        end
        alias width= bandwidth_oct=

        # Sets the shelf slope in dB/octave of the filter, if this is a
        # shelving filter.
        def shelf_slope=(dboct)
          return if !@by_bandwidth && @shelf_slope&.round(3) == dboct.round(3)
          set_parameters(@filter_type, @sample_rate, @center_frequency, db_gain: @db_gain, shelf_slope: dboct)
        end

        # Sets the sample rate of the filter.
        def sample_rate=(rate)
          return if @sample_rate.round(3) == rate.round(3)
          @center_frequency = 0.5 * rate if @center_frequency > 0.5 * rate
          @cutoff = @center_frequency
          set_parameters(@filter_type, rate, @center_frequency, db_gain: @db_gain, quality: kept_quality, bandwidth_oct: kept_bandwidth)
          self
        end
        alias at_rate sample_rate=

        # Sets the filter type.
        def filter_type=(type)
          return if @filter_type == type
          set_parameters(type, @sample_rate, @center_frequency, db_gain: @db_gain, quality: kept_quality, bandwidth_oct: kept_bandwidth)
        end

        # +db_gain+ is a number of dB, as its name says, or a Decibels value
        # read as its exact dB (`db_gain: 6.db` is 6 dB).  The first of
        # +quality+, +bandwidth_oct+, and +shelf_slope+ given counts (see
        # #kept_quality for what stays when another setting changes).
        def set_parameters(filter_type, f_samp, f_center, db_gain: nil, quality: nil, bandwidth_oct: nil, shelf_slope: nil)
          db_gain = db_gain.db_value if db_gain.is_a?(Decibels)
          @by_bandwidth = !quality && !bandwidth_oct.nil?
          set_coefficients(filter_type, f_samp, f_center, db_gain: db_gain, quality: quality, bandwidth_oct: bandwidth_oct, shelf_slope: shelf_slope)
          self
        end

        # (#set_coefficients is the :cookbook kernel's dispatcher:
        # #set_parameters_c or #set_parameters_ruby.)

        def set_parameters_c(filter_type, f_samp, f_center, db_gain: nil, quality: nil, bandwidth_oct: nil, shelf_slope: nil)
          raise ArgumentError, "Invalid filter type #{filter_type.inspect}" unless FILTER_TYPE_IDS.include?(filter_type)
          type_id = FILTER_TYPE_IDS.fetch(filter_type)
          @filter_type = filter_type
          @sample_rate = f_samp
          @f0_max = 0.49 * @sample_rate
          f_center = 1e-10 if f_center < 1e-10 || !f_center.finite?
          f_center = @f0_max if f_center > @f0_max
          @center_frequency = f_center
          @cutoff = @center_frequency
          @db_gain = db_gain
          amp = 10.0 ** (db_gain / 40.0) if db_gain
          @amp = amp

          quality = 1e-10 if quality && quality < 1e-10
          @quality = quality
          @bandwidth_oct = bandwidth_oct
          @shelf_slope = shelf_slope

          @omega, @b0, @b1, @b2, @a1, @a2 = MB::FastSound.cookbook(
            type_id, f_samp, f_center,
            db_gain, quality, bandwidth_oct, shelf_slope
          )

          calc_quality
          nil
        end

        # Recalculates filter coefficients based on the given filter parameters.
        def set_parameters_ruby(filter_type, f_samp, f_center, db_gain: nil, quality: nil, bandwidth_oct: nil, shelf_slope: nil)
          raise ArgumentError, "Invalid filter type #{filter_type.inspect}" unless FILTER_TYPE_IDS.include?(filter_type)
          @filter_type = filter_type

          @sample_rate = f_samp
          @f0_max = 0.49 * @sample_rate
          f_center = 1e-10 if f_center < 1e-10 || !f_center.finite?
          f_center = @f0_max if f_center > @f0_max
          @center_frequency = f_center
          @cutoff = @center_frequency
          @db_gain = db_gain

          amp = 10.0 ** (db_gain / 40.0) if db_gain
          linear_gain = db_gain&.db || 1.0
          omega = 2.0 * Math::PI * f_center / f_samp
          @amp = amp
          @omega = omega

          cosine = Math.cos(omega)
          sine = Math.sin(omega)

          # (the same bookkeeping as #set_parameters_c; the kernel uses the
          # first of quality, bandwidth, and slope given, else a quality of 1)
          quality = 1e-10 if quality && quality < 1e-10
          @quality = quality
          @bandwidth_oct = bandwidth_oct
          @shelf_slope = shelf_slope
          if quality
            alpha = sine / (2.0 * quality)
          elsif bandwidth_oct
            alpha = sine * Math.sinh(Math.log(2.0) / 2.0 * bandwidth_oct * omega / sine)
          elsif shelf_slope
            alpha = sine * 0.5 * Math.sqrt((amp + 1.0 / amp) * (1.0 / shelf_slope - 1) + 2)
          else
            alpha = sine / 2.0
          end

          case filter_type
          when :lowpass
            a0_inv = 1.0 / (1.0 + alpha)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha) * a0_inv
            @b0 = 0.5 * (1.0 - cosine) * a0_inv
            @b1 = (1.0 - cosine) * a0_inv
            @b2 = 0.5 * (1.0 - cosine) * a0_inv

          when :highpass
            a0_inv = 1.0 / (1.0 + alpha)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha) * a0_inv
            @b0 = 0.5 * (1.0 + cosine) * a0_inv
            @b1 = -(1.0 + cosine) * a0_inv
            @b2 = 0.5 * (1.0 + cosine) * a0_inv

          when :bandpass
            a0_inv = 1.0 / (1.0 + alpha)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha) * a0_inv
            @b0 = alpha * a0_inv * linear_gain
            @b1 = 0
            @b2 = -alpha * a0_inv * linear_gain

          when :bandpass_skirt
            a0_inv = 1.0 / (1.0 + alpha)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha) * a0_inv
            @b0 = 0.5 * sine * a0_inv * linear_gain
            @b1 = 0
            @b2 = -0.5 * sine * a0_inv * linear_gain

          when :notch
            a0_inv = 1.0 / (1.0 + alpha)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha) * a0_inv
            @b0 = a0_inv
            @b1 = -2.0 * cosine * a0_inv
            @b2 = a0_inv

          when :allpass
            a0_inv = 1.0 / (1.0 + alpha)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha) * a0_inv
            @b0 = (1.0 - alpha) * a0_inv
            @b1 = -2.0 * cosine * a0_inv
            @b2 = (1.0 + alpha) * a0_inv

          when :peak
            raise 'Missing db_gain' unless amp

            a0_inv = 1.0 / (1.0 + alpha / amp)
            @a1 = -2.0 * cosine * a0_inv
            @a2 = (1.0 - alpha / amp) * a0_inv
            @b0 = (1.0 + alpha * amp) * a0_inv
            @b1 = -2.0 * cosine * a0_inv
            @b2 = (1.0 - alpha * amp) * a0_inv

          when :lowshelf
            raise 'Missing db_gain' unless amp

            ap1 = amp + 1
            am1 = amp - 1
            asq2al = 2.0 * Math.sqrt(amp) * alpha

            a0_inv = 1.0 / (ap1 + am1 * cosine + asq2al)
            @a1 = -2.0 * (am1 + ap1 * cosine) * a0_inv
            @a2 = (ap1 + am1 * cosine - asq2al) * a0_inv
            @b0 = amp * (ap1 - am1 * cosine + asq2al) * a0_inv
            @b1 = 2.0 * amp * (am1 - ap1 * cosine) * a0_inv
            @b2 = amp * (ap1 - am1 * cosine - asq2al) * a0_inv

          when :highshelf
            raise 'Missing db_gain' unless amp

            ap1 = amp + 1
            am1 = amp - 1
            asq2al = 2.0 * Math.sqrt(amp) * alpha

            a0_inv = 1.0 / (ap1 - am1 * cosine + asq2al)
            @a1 = 2.0 * (am1 - ap1 * cosine) * a0_inv
            @a2 = (ap1 - am1 * cosine - asq2al) * a0_inv
            @b0 = amp * (ap1 + am1 * cosine + asq2al) * a0_inv
            @b1 = -2.0 * amp * (am1 + ap1 * cosine) * a0_inv
            @b2 = amp * (ap1 + am1 * cosine - asq2al) * a0_inv

          else
            raise "Invalid filter type #{filter_type.inspect}"
          end

          calc_quality
          nil
        end

        # What keeps the filter's shape in #set_parameters when another setting
        # changes: the bandwidth, if it was given one, else the quality (a
        # shelf's slope makes the same quality at every frequency).  Never
        # both: #calc_quality works each out from the other at the present
        # frequency, and a bandwidth from 23.9 kHz made a quality of 0.7 into
        # 37 at 400 Hz.  (Two methods, for no Hash at every turn.)
        private def kept_quality = @by_bandwidth ? nil : @quality
        private def kept_bandwidth = @by_bandwidth ? @bandwidth_oct : nil

        # Updates @quality/@bandwidth_oct/@shelf_slope from each other
        private def calc_quality
          if @shelf_slope
            # "solve s/(2*q)=s*0.5*sqrt((a+1/a)*(1/l-1)+2) for q"
            @quality = 1.0 / Math.sqrt((@amp + 1.0 / @amp) * (1.0 / @shelf_slope - 1) + 2)
            @bandwidth_oct = 2 * Math.sin(@omega) * Math.asinh(0.5 / @quality) / (@omega * Math.log(2.0))
          elsif @bandwidth_oct
            # WolframAlpha "solve s/(2*q)=s*sinh(ln(2)/2*b*o/s) for q"
            @quality = 0.5 / Math.sinh(bandwidth_oct * @omega * Math.log(2.0) / (2 * Math.sin(@omega)))
          elsif @quality
            # "solve s/(2*q)=s*sinh(ln(2)/2*b*o/s) for b"
            @bandwidth_oct = 2 * Math.sin(@omega) * Math.asinh(0.5 / @quality) / (@omega * Math.log(2.0))

            # "solve s/(2*q)=s*0.5*sqrt((a+1/a)*(1/l-1)+2) for l"
            if @amp
              a2 = @amp * @amp
              q2 = @quality * @quality
              @shelf_slope = (a2 * q2 + q2) / (a2 * q2 - 2 * @amp * q2 + @amp + q2)
            end
          end
        end

        # Processes just like Biquad#process but changes the cutoff frequency
        # and quality to the values given for each sample processed.  Only
        # works with real data, not complex, and will perform best (no
        # duplication of data) with SFloat.
        # (#dynamic_process is the :cookbook_dynamic kernel's dispatcher:
        # #dynamic_process_c or #dynamic_process_ruby.)

        def dynamic_process_c(samples, cutoff:, quality:)
          raise 'Missing cutoff array' if cutoff.nil?
          raise 'Missing quality array' if quality.nil?

          samples = samples.real if samples.is_a?(Numo::SComplex) || samples.is_a?(Numo::DComplex)
          cutoff = cutoff.real if cutoff.is_a?(Numo::SComplex) || cutoff.is_a?(Numo::DComplex)
          quality = quality.real if quality.is_a?(Numo::SComplex) || quality.is_a?(Numo::DComplex)

          # The kernel reads NArrays only (a number crashed it until
          # 2026-10-08)
          cutoff = Numo::SFloat.new(samples.length).fill(cutoff) if cutoff.is_a?(Numeric)
          quality = Numo::SFloat.new(samples.length).fill(quality) if quality.is_a?(Numeric)

          # The kernel filters an inplace SFloat where it is and copies
          # anything else; copy a non-inplace SFloat into a reused buffer
          # instead of a new one (same kernel, same samples)
          copied = false
          if samples.is_a?(Numo::SFloat) && !samples.inplace?
            @dynamic_out = (@dynamic_copy ||= GraphNode::FrozenCopy.new).copy(samples)
            samples = @dynamic_out.inplace!
            copied = true
          end

          coeffs = (@dynamic_coeffs ||= Array.new(6))
          coeffs[0] = @omega
          coeffs[1] = @b0
          coeffs[2] = @b1
          coeffs[3] = @b2
          coeffs[4] = @a1
          coeffs[5] = @a2
          state = (@dynamic_state ||= Array.new(4))
          state[0] = @x1
          state[1] = @x2
          state[2] = @y1
          state[3] = @y2

          result = MB::FastSound.dynamic_biquad(
            samples,
            cutoff,
            quality,
            FILTER_TYPE_IDS.fetch(filter_type),
            @sample_rate,
            @db_gain,
            coeffs,
            state
          )

          @omega, @b0, @b1, @b2, @a1, @a2 = coeffs
          @x1, @x2, @y1, @y2 = state

          @quality = quality[-1]
          @quality = 1e-10 if @quality < 1e-10

          f0 = cutoff[-1]
          f0 = f0 >= DYNAMIC_MIN_CUTOFF ? [f0, @f0_max].min : DYNAMIC_MIN_CUTOFF
          @center_frequency = f0
          @cutoff = @center_frequency

          copied ? result.not_inplace! : result
        end

        # The Ruby mirror of #dynamic_process_c: per sample, the cookbook
        # coefficients (#set_coefficients) and one biquad step (Kernels.biquad),
        # filtering an inplace SFloat in place like the C kernel.
        def dynamic_process_ruby(samples, cutoff:, quality:)
          raise 'Missing cutoff array' if cutoff.nil?
          raise 'Missing quality array' if quality.nil?

          samples = samples.real if samples.is_a?(Numo::SComplex) || samples.is_a?(Numo::DComplex)
          cutoff = cutoff.real if cutoff.is_a?(Numo::SComplex) || cutoff.is_a?(Numo::DComplex)
          quality = quality.real if quality.is_a?(Numo::SComplex) || quality.is_a?(Numo::DComplex)
          cutoff = Numo::SFloat.new(samples.length).fill(cutoff) if cutoff.is_a?(Numeric)
          quality = Numo::SFloat.new(samples.length).fill(quality) if quality.is_a?(Numeric)

          y1 = Finite.value(@y1)
          y2 = Finite.value(@y2)
          x1 = Finite.value(@x1)
          x2 = Finite.value(@x2)

          given = [@bandwidth_oct, @shelf_slope] # (kept, as in C)
          out = samples.is_a?(Numo::SFloat) && samples.inplace? ? samples : Numo::SFloat.cast(samples).dup
          out.length.times do |idx|
            x0 = out[idx]
            f0 = cutoff[idx]
            f0 = DYNAMIC_MIN_CUTOFF unless f0 >= DYNAMIC_MIN_CUTOFF
            f0 = @f0_max if f0 > @f0_max
            q = quality[idx]
            q = 1e-10 unless q >= 1e-10 # (NaN too, as C's fmax)
            set_coefficients(@filter_type, @sample_rate, f0, db_gain: @db_gain, quality: q)
            y0 = Kernels.biquad(@b0, @b1, @b2, @a1, @a2, x0, x1, x2, y1, y2)
            out[idx] = y0
            y2 = y1
            y1 = y0
            x2 = x1
            x1 = x0
          end
          @bandwidth_oct, @shelf_slope = given
          @x1 = x1
          @x2 = x2
          @y1 = y1
          @y2 = y2
          out
        end
      end

      # (the tolerances below are registered for other platforms' libm and
      # compilers; measured on Linux, gcc 14 and glibc 2.41, 2026-12-14
      # (plan-check-tolerance-1): 0 differences over all 9 filter types,
      # 72000 samples of the dynamic loop with moving cutoffs and qualities
      # and 6000 coefficient sets each; macOS not measured)
      Kernels.register :cookbook, on: Cookbook, as: :set_coefficients, c: :set_parameters_c, ruby: :set_parameters_ruby,
        covers: %w[FastSound.cookbook], tolerance: 1e-9,
        state: %i[@filter_type @sample_rate @center_frequency @db_gain @amp @quality @bandwidth_oct @shelf_slope @omega @b0 @b1 @b2 @a1 @a2]
      Kernels.register :cookbook_dynamic, on: Cookbook, as: :dynamic_process, c: :dynamic_process_c, ruby: :dynamic_process_ruby,
        covers: %w[FastSound.dynamic_biquad], tolerance: 1e-6,
        state: %i[@center_frequency @quality @omega @b0 @b1 @b2 @a1 @a2 @x1 @x2 @y1 @y2]
    end
  end
end
