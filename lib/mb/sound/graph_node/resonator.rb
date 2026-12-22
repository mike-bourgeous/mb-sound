module MB
  module Sound
    module GraphNode
      # A struck resonator ("ping"): each impulse of the input rings as a
      # decaying sine at +freq+ Hz whose amplitude is the impulse's height
      # (so a trigger valued at its velocity rings at that level), falling
      # 60 dB in +decay+ seconds.  Strikes add to whatever is still ringing,
      # like a struck drum head or a bridged-T circuit.
      #
      # The frequency (and decay) may move every sample without changing the
      # ringing level: the state is a complex number that each sample
      # rotates by 2 pi f / fs and shrinks by the decay factor (a complex
      # one-pole filter; C kernel MB::Sound::FastResonator.ping, exact Ruby
      # mirror .process_ruby).  A resonant bandpass swept the same way rings
      # louder: a constant-Q filter's ring scales with its frequency at the
      # strike (+45% for an 808 kick's pitch sigh), and a direct-form biquad
      # adds about 1 dB more from coefficients changing under a ringing
      # state (measured 2026-10-08: peaks biquad 1.23, SVF 1.09, ping 0.74).
      # The ring height here is the strike's at any frequency.
      #
      # Any signal may be the input: impulses (Notes#trigger, Tone#wraps)
      # ping it; a continuous input is filtered by a resonance whose peak
      # gain is about 1 / (1 - r) (r = 1000 ** (-1 / (decay * fs))), so keep
      # continuous inputs quiet.  +phase+ (cycles, or a Phase) is where each
      # ring starts: 0 (default) a sine starting at zero, 0.25 a cosine
      # starting at its peak (clickier).
      #
      # When the input ends the resonator rings out, then ends once its
      # state has fallen below -120 dB.
      #
      # Examples (bin/sound.rb):
      #     clip = grid(16, 'x..x..x.').loop
      #     play clip.trigger.ping(55, decay: 0.6)                         # a plain 808-ish kick
      #     play clip.trigger.ping(55 * (clip.trigger.adsr(0, 0.03, 0, 0, curve: 0) * 0.5 + 1), decay: 0.6)  # with a pitch sigh
      #     play noise.at(0.01).ping(440, decay: 2)                        # a resonating noise "string"
      class Resonator
        include GraphNode
        include SampleRateHelper
        node_traits memory: :short

        # Declared parameters (live knobs M5; GraphNode::Declared).  A
        # ModalResonator has the first two.
        include Declared
        param :freq, -> { (20.0.hz..20000.0.hz).at(440.0.hz) }, role: :pitch, place: 0, description: 'Frequency it rings at',
          write: ->(n) { @freq = setting_node(n) }
        param :decay, -> { (0.001.seconds..60.0.seconds).at(0.5.seconds) }, role: :time, clamp: false, description: 'Time to -60 dB',
          read: -> { DeclaredTime.read(@decay, @sample_rate) || (@decay_source.node if @decay_source.node?) },
          write: ->(n) { @decay_source = Length::Source.new(@decay = setting_node(n)) }
        param :phase, -> { (0.0..1.0).at(0.0) }, role: :shape, deliver: true, description: 'Phase it starts a strike at, in cycles (0.25: at its peak)',
          read: -> { @phase unless is_a?(ModalResonator) }, write: ->(v) { turn_phase(v) }
        exempt :sample_rate, 'wiring'

        # ln(1000), as in the C kernel: the state falls 60 dB in +decay+.
        LN_1000 = 6.907755278982137

        # The kernel flushes states smaller than this (both parts) to zero.
        FLUSH = 1e-30

        # The node ends this quiet (-120 dB) once its input has ended.
        QUIET = 1e-6

        # The input node (a sampler branch).
        attr_reader :input

        # The decay as given (a Length::Source holds it).
        attr_reader :decay

        # The starting phase of each ring, in cycles.
        attr_reader :phase

        # Creates a resonator pinged by +input+ (see the class description).
        # +freq+ is Hz: a number, a node, or a Pitch/Note.  +decay+ is the
        # time to fall 60 dB: seconds, a Length, a Duration (follows the
        # tempo), or a node of seconds.
        def initialize(input, freq:, decay:, phase: 0, sample_rate: nil)
          raise ArgumentError, "Resonator input must be a graph node (got #{input.inspect})" unless input.respond_to?(:sample)

          @input = input.get_sampler
          freq = freq.oscillator_frequency if freq.is_a?(MB::Sound::Pitch)
          raise ArgumentError, "Resonator frequency must be a number, node, or Pitch (got #{freq.inspect})" unless freq.is_a?(Numeric) || freq.respond_to?(:sample)

          @freq = freq.is_a?(Numeric) ? freq.to_f : freq.get_sampler
          @decay = decay
          @decay_source = Length::Source.new(decay)
          raise ArgumentError, "Resonator phase must be a number of cycles or a Phase (got #{phase.inspect})" unless phase.is_a?(Numeric) || (phase.is_a?(Phase) && !phase.node?)

          @phase = nil
          turn_phase(phase)
          @sample_rate = (sample_rate || input.sample_rate).to_f
          @state = Numo::DFloat.zeros(2)
          @input_ended = false
          @rung_out = false
          @buf = nil
          @last = {} # (the last values of the frequency and decay nodes; see #read_param)
          @plan_ended = nil # (see #plan_input_ended)
          @node_type_name = 'Resonator'
        end

        # Returns +count+ samples of the ringing, or nil once the input has
        # ended and the ringing has died away.  A frequency or decay node
        # that ends holds its last value (omnibus17, Kaede's 22: a gong's
        # tension glide, a ping of its own, ended the resonator with it at
        # 4.9 s of a 20 s decay; a short last buffer is padded with its
        # last sample).  After the input ends, the last buffer stops on the
        # exact sample where the ringing falls below QUIET, so the end is
        # the same at any buffer size (2026-10-13; it used to end at the
        # first buffer start below QUIET).  A short input buffer is the
        # input's last (like nil after it; fixes-12, 2026-10-14: a Notes
        # trigger ends inside a buffer on its grid): the ringing goes on
        # after it in the same buffer.
        def sample(count)
          return nil if @rung_out

          x = @input_ended ? nil : @input.sample(count)
          head = nil
          if x.nil? || x.empty?
            @input_ended = true
            return nil if ringing_level < QUIET
            x = 0.0
          elsif x.length < count
            # The input's last samples, then the ring out
            head = x.length
            padded = x.class.zeros(count)
            padded[0...head] = x
            x = padded
            @input_ended = true
          else
            count = x.length
          end

          f = @freq.is_a?(Numeric) ? @freq : read_param(:freq, count, @freq) { @freq.sample(count) }
          return nil if f.nil?
          d = @decay_source.node? ? read_param(:decay, count, @decay_source.node, @decay_source) { @decay_source.samples(count, @sample_rate) } : @decay_source.samples(count, @sample_rate)
          return nil if d.nil?

          @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count
          return run_kernel(@buf, x, f, d) unless @input_ended

          # The ringing only decays now (after the input's last +head+
          # samples): find where it falls below QUIET
          saved = @state.dup
          out = run_kernel(@buf, x, f, d)
          return out if ringing_level >= QUIET

          lo = 0 # still at least QUIET after lo samples
          hi = count # below QUIET after hi samples
          scratch = Numo::SFloat.zeros(count)
          if head
            # Already below QUIET where the input ended: end there (as
            # when the input ends at a buffer start)
            @state[0..] = saved
            run_kernel(scratch[0...head], slice(x, head), slice(f, head), slice(d, head))
            if ringing_level < QUIET
              hi = head
            else
              lo = head
            end
          end
          while hi - lo > 1
            mid = (lo + hi) / 2
            @state[0..] = saved
            run_kernel(scratch[0...mid], slice(x, mid), slice(f, mid), slice(d, mid))
            if ringing_level < QUIET
              hi = mid
            else
              lo = mid
            end
          end

          @state[0..] = saved
          @rung_out = true
          return nil if hi == 0

          run_kernel(@buf[0...hi], slice(x, hi), slice(f, hi), slice(d, hi))
        end

        # Another phase (cycles, or a Phase), from the next block on.
        def turn_phase(phase)
          cycles = Phase.cycles(phase).to_f
          return if cycles == @phase
          @phase = cycles
          radians = Phase.to_radians(phase).to_f # exact for a radians Phase
          @cos_phase = Math.cos(radians)
          @sin_phase = Math.sin(radians)
        end
        private :turn_phase

        # Node +n+ for a setting: a cell's reader as it is (a plan reads it as
        # its number).
        def setting_node(n)
          n = n.get_sampler unless n.is_a?(Knob::Reader)
          n.sample_rate = @sample_rate if n.sample_rate != @sample_rate
          n
        end
        private :setting_node

        # A frequency or decay node's buffer (the block reads it) fitted to
        # +count+: padded with its last value when short, and its last value
        # (a Float) once it has ended; nil if it ended before giving any.
        #
        # A knob or Constant that held one number for the whole buffer
        # (+node+: GraphNode::Held.exact_value) gives that number, as the
        # number written in its place would (+length+, the decay's
        # Length::Source: in samples, snapped as #constant_samples snaps
        # it), as plans read it.
        def read_param(key, count, node = nil, length = nil)
          data = yield
          return @last[key] if data.nil? || data.empty?

          data = data.real if data.is_a?(Numo::SComplex) || data.is_a?(Numo::DComplex)
          @last[key] = data[-1].to_f
          if node && data.length >= count && (h = Held.exact_value(node))
            return length ? Length.snap(length.unit == :seconds ? h * @sample_rate : h.to_f) : h
          end
          return data if data.length == count
          return data[0...count] if data.length > count

          padded = Numo::SFloat.new(count).fill(@last[key])
          padded[0...data.length] = data
          padded
        end
        private :read_param

        # Runs the kernel into +out+ (see #sample).
        def run_kernel(out, x, f, d)
          Kernels.ping(out, x, f, d, @state, @sample_rate, @cos_phase, @sin_phase)
        end
        private :run_kernel

        # The first +n+ samples of a kernel input (a number or NArray).
        def slice(v, n)
          v.is_a?(Numo::NArray) && v.length != n ? v[0...n] : v
        end
        private :slice

        # The magnitude of the ringing state (the amplitude of the ring).
        def ringing_level
          Math.hypot(@state[0], @state[1])
        end

        # Silences the ringing.
        def reset
          @state.fill(0)
          @rung_out = false
          self
        end

        def sources
          s = { input: @input }
          s[:freq] = @freq unless @freq.is_a?(Numeric)
          s[:decay] = @decay_source.node if @decay_source.node?
          s
        end

        def to_s
          f = @freq.is_a?(Numeric) ? "#{MB::M.sigfigs(@freq, 4)} Hz" : 'node Hz'
          "Resonator #{f}, decay #{@decay_source}"
        end

        # Plan layer (see MB::Sound::Plan and Plan::Op::Resonator): the ping
        # (and a ModalResonator's bank) in C on this node's state, so drum
        # voices' bodies and struck textures fuse with what plays and
        # follows them (fuse-more-1).  The ring out after the input ends
        # runs unfused (#plan_tail?).
        include Plan::Describable

        def plan_describe(p)
          freq = @freq.is_a?(Numeric) ? @freq : plan_param(p, :freq, @freq)
          src = @decay_source
          decay =
            if src.node?
              plan_param(p, :decay, src.node) { |v| src.unit == :seconds ? p.seconds_to_samples(v, @sample_rate) : v }
            else
              src.constant_samples(@sample_rate)
            end
          p.resonator(self, p[@input], freq, decay)
        end

        # A frequency or decay node as an optional input (it may end without
        # ending the node: the block replays unfused, see #sample, and its
        # last value is a number from the next plan on), keeping its last
        # value (in samples for the decay) for #sample.  The block converts
        # the node's Value (seconds to samples).
        def plan_param(p, key, node)
          return @last.fetch(key) if @plan_ended&.key?(Plan.origin(node)) && @last.key?(key)

          v = p.optional(node)
          v = v.real if v.complex?
          v = yield v if block_given?
          p.keep_last(v, @last, key)
          v
        end
        private :plan_param

        def plan_inputs
          [@input, @freq, @decay_source.node].select { |v| v.respond_to?(:sample) }
        end

        # Called by a region when the optional input +source+ (the frequency
        # or decay node) ended: the block replays unfused, and the parameter
        # is its last value from the next plan on.
        def plan_input_ended(source)
          (@plan_ended ||= {}.compare_by_identity)[source] = true
          Plan.changed(self, structure: :ended)
          :replay
        end

        # True: short parameter buffers are padded with their last value
        # (see #read_param), so a block with one runs unfused.
        def plan_pads_inputs?
          true
        end

        def plan_unsupported_reason
          return 'ringing out after its input ended' if @input_ended || @rung_out

          nil
        end

        # When the input ends the node rings out on its own (finding the
        # exact end sample): the block runs unfused and the node stays
        # unfused afterwards (see Plan::Region#prepare).
        def plan_tail?
          true
        end

        def plan_snapshot
          [@state.to_a, @input_ended, @rung_out, @last.dup]
        end

        def plan_restore(snapshot)
          state, @input_ended, @rung_out, last = snapshot
          @state[0..] = state
          @last.replace(last)
        end

        # The exact Ruby mirror of MB::Sound::FastResonator.ping (same
        # arguments; see that kernel): the same double operations in the same
        # order, so specs compare the two for equality.  Inputs are read as
        # float32 values like the kernel's.
        def self.process_ruby(out, input, freq, decay, state, rate, cos_phi, sin_phi)
          n = out.length
          x_in = signal_values(input, n)
          f_in = signal_values(freq, n)
          d_in = signal_values(decay, n)
          fs = rate.to_f

          zr = state[0]
          zi = state[1]
          last_f = last_d = nil
          c = s = 0.0

          n.times do |i|
            x = x_in.is_a?(Array) ? x_in[i] : x_in
            f = f_in.is_a?(Array) ? f_in[i] : f_in
            d = d_in.is_a?(Array) ? d_in[i] : d_in

            if f != last_f || d != last_d
              w = 2.0 * Math::PI * f / fs
              r = d > 0 ? Math.exp(-LN_1000 / d) : 0.0
              c = r * Math.cos(w)
              s = r * Math.sin(w)
              last_f = f
              last_d = d
            end

            nr = c * zr - s * zi + x
            ni = s * zr + c * zi
            if nr.abs < FLUSH && ni.abs < FLUSH
              nr = 0.0
              ni = 0.0
            end
            zr = nr
            zi = ni

            out[i] = zi * cos_phi + zr * sin_phi
          end

          state[0] = zr
          state[1] = zi
          out
        end

        # A signal input as the kernel reads it: a Float, or an Array of
        # float32 values (real parts of complex inputs).
        def self.signal_values(value, n)
          case value
          when nil then 0.0
          when Numeric then value.to_f
          when Numo::NArray
            raise ArgumentError, 'array length does not match sample buffer length' unless value.length == n
            v = value.is_a?(Numo::SComplex) || value.is_a?(Numo::DComplex) ? value.real : value
            Numo::SFloat.cast(v).to_a
          else
            raise ArgumentError, "Expected a number or NArray (got #{value.class})"
          end
        end
        private_class_method :signal_values
      end

      Kernels.register :ping, c: FastResonator.method(:ping), ruby: Resonator.method(:process_ruby)
    end
  end
end
