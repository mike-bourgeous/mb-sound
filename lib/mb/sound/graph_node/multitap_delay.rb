require 'forwardable'

module MB
  module Sound
    module GraphNode
      # A delay object, simplified from the Filter::Delay class, plus support
      # for multiple delay taps from a single input stream.
      #
      # Use GraphNode#multitap_delay to create a multi-tap delay in a graph.
      class MultitapDelay
        include SampleRateHelper
        include MultiOutput
        # (it may sleep once its line holds only silence: #sleep_ready?; its
        # line and its taps' read states move to a rebuilt multitap:
        # #carry_adopt)
        node_traits memory: :long, idle_check: :sleep_ready?, carry: :adopt

        # One output tap from the multitap delay.
        class DelayTap
          extend Forwardable

          include GraphNode
          include SampleRateHelper
          include NodeOutput
          node_traits memory: :none

          # Graph nodes or numeric values that feed into this delay tap for
          # audio or delay time.
          attr_reader :sources

          # The index of this tap in the parent MultitapDelay.
          attr_reader :index

          def_delegators :@mtd, :sample_rate

          # Called by MultitapDelay to create an output node for each delay tap.
          #
          # +:mtd+ - The containing MultitapDelay object.
          # +:index+ - The index of this tap.
          # +:delay+ - The delay time for this tap (any time Filter::Delay#delay=
          #            accepts: seconds, lengths, Durations, graph nodes).
          # +:smoothing+ - Delay smoothing, as for Filter::Delay (false for
          #                none).
          def initialize(mtd:, index:, delay:, smoothing: false)
            @owner = mtd
            @mtd = mtd
            @index = index

            @graph_node_name = "Tap #{index}"

            @time = MB::Sound::Length::Source.new(delay)
            check_rate(@time.node, index) if @time.node?

            # TODO: Support per-tap feedback into all taps?
            # TODO: Support per-tap feedback just into that tap?

            @sources = {
              **(@time.node? ? { delay: @time.node } : {}),
              multitap_delay: @mtd,
            }.freeze

            # This tap's previous delay, for the read speed (sinc)
            @read_state = []

            # Starts at the first delay instead of gliding up from zero
            @smoothing = smoothing
            @smoother = MB::Sound::DelayLine.smoother(smoothing, mtd.sample_rate)
            @smoother_started = false
          end

          # The longest delay in samples at +sample_rate+, if known.
          def max_delay_samples(sample_rate)
            @time.max_samples(sample_rate)
          end

          # Reads another line's place on (MultitapDelay#carry_over): +state+,
          # of the tap that read it there.
          def carry_state(state)
            NodeTraits.swap_contents(@read_state, state)
          end

          # This tap's previous delay, for the read speed.
          attr_reader :read_state

          # The smoothing setting (see #initialize).
          attr_reader :smoothing

          # Swaps read states and smoothers with tap +old+ (for its
          # MultitapDelay's #carry_adopt).
          def carry_adopt(old)
            NodeTraits.swap_contents(@read_state, old.instance_variable_get(:@read_state))
            NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          end

          ADOPT_IVARS = %i[@smoother @smoother_started].freeze

          # Returns +count+ samples from this delay tap, based on the delay
          # that was given to MultitapDelay#initialize.
          def sample(count) = @mtd.internal_sample(self, count)

          # Do not use directly: the delays for the next +count+ frames (a Numeric or
          # a per-sample NArray in samples, smoothed if smoothing is on), or nil if
          # the delay time node ended.
          def next_delays(count)
            delays = @time.samples(count, sample_rate)
            return nil if delays.nil?
            # (a knob at rest as the number it holds: GraphNode::Held)
            held = @time.held_samples(sample_rate) if delays.is_a?(Numo::NArray) && delays.length >= count
            delays = held if held

            if @smoother
              delays = delays.real if delays.is_a?(Numo::SComplex) || delays.is_a?(Numo::DComplex)
              unless @smoother_started
                @smoother.reset(delays.is_a?(Numeric) ? delays : delays[0])
                @smoother_started = true
              end
              delays = Numo::SFloat.new(count).fill(delays) if delays.is_a?(Numeric)
              delays = MB::Sound::DelayLine.smooth(@smoother, delays)
            end
            delays
          end

          # Changes the sample rate of all taps on this multitap delay and all
          # upstream nodes.
          def sample_rate=(new_rate)
            old_rate = @mtd.sample_rate
            super
            @mtd.sample_rate = new_rate
            @smoother = MB::Sound::DelayLine.rescale_smoother(@smoother, @smoothing, old_rate, @mtd.sample_rate)
            self
          end
          alias at_rate sample_rate=
        end

        # An Array of the individual output nodes.
        attr_reader :taps

        # The input node whose audio is delayed.
        attr_reader :source

        # A Hash of sources that feed the parent multi-tap delay (for GraphNode
        # compatibility; just contains the source node).
        attr_reader :sources

        # The name of the overall delay parent object (for GraphNode
        # compatibility).  See #named.
        attr_reader :graph_node_name

        # Sample rate used for converting delay times to delays in samples.
        attr_reader :sample_rate

        # How fractional delays are interpolated (see
        # MB::Sound::DelayLine::INTERPOLATION).
        attr_reader :interpolation

        # Creates a MultitapDelay that samples audio from one +source+ graph
        # node and produces output tap nodes for each of the +delays+ (any
        # time Filter::Delay#delay= accepts: seconds, lengths like
        # `96.samples`, Durations, graph nodes), which keep their units when
        # the sample rate changes.  +:initial_buffer+ (any length) sizes the
        # starting buffer; it grows as needed.
        #
        # +:interpolation+ chooses how fractional delays are read: :linear,
        # :cubic, or :sinc (see MB::Sound::DelayLine).
        #
        # +:smoothing+ glides each tap's delay changes as for Filter::Delay
        # (true, a rate in seconds per second, or a Filter); off by default,
        # so delay jumps (e.g. a ramp restarting) stay jumps.
        def initialize(source, *delays, initial_buffer: 1, interpolation: MB::Sound::DelayLine::DEFAULT_INTERPOLATION, smoothing: false)
          unless MB::Sound::DelayLine::INTERPOLATION.include?(interpolation)
            raise ArgumentError, "Unknown interpolation #{interpolation.inspect} (use one of #{MB::Sound::DelayLine::INTERPOLATION.keys.join(', ')})"
          end
          @interpolation = interpolation

          raise 'Delay audio source must respond to :sample' unless source.respond_to?(:sample)

          @graph_node_name = nil
          @named = false

          @sample_rate = source.sample_rate.to_f
          @source = source.get_sampler
          @sources = { input: @source }.freeze

          if delays.empty?
            raise ArgumentError, 'No delay taps were provided; give delay times (seconds, lengths, Durations, or graph nodes)'
          end

          @taps = delays.map.with_index { |d, idx|
            DelayTap.new(mtd: self, index: idx, delay: d, smoothing: smoothing)
          }
          @channel_frames = ChannelFrames.new(@taps)
          @tap_bufs = Array.new(@taps.length) # (each tap's reused buffer)
          @frame = Array.new(@taps.length) # (reused by #read_taps)

          longest = @taps.filter_map { |t| t.max_delay_samples(@sample_rate) }.max
          initial = MB::Sound::Length.samples(initial_buffer, sample_rate: @sample_rate)
          initial = 1.1 * longest if longest && initial < 1.1 * longest
          @line = MB::Sound::DelayLine.new(initial.ceil)

          # The longest delay seen so far (sizes the ring-out after the
          # source ends; see #frame_input), and the samples left to ring
          @longest = longest.to_f
          @tail_left = nil

          @last_delays = Array.new(@taps.length) # (what each tap read last, in samples)
          @carry_level = 1.0
          @leaving = nil # (#carry_over)
          @joining = nil
          @carried = 0
          @held = 0
        end

        # How loud a tap that goes on from another multitap starts here, for
        # it to be as loud as it was (ChannelMixer::Mono#carry_from).
        attr_writer :carry_level

        # Reads fractional delays another way from the next block on.
        def interpolation=(mode)
          raise ArgumentError, "Unknown interpolation #{mode.inspect}" unless MB::Sound::DelayLine::INTERPOLATION.include?(mode)
          @interpolation = mode
        end

        # Sets the name of the overarching multi-tap delay node (kind of a
        # placeholder node in the graph to show the common parentage of the
        # individual delay tap nodes).
        def named(s)
          @graph_node_name = s&.to_s
          @named = true
          self
        end

        # Returns true if a custom name has been assigned to this parent delay
        # container.
        def named?
          @named
        end

        # NodeTraits' idle check: true when the line holds only silence
        # (below -90 dB) within the longest delay a tap has read, plus the
        # interpolation reach (see Filter::Delay#sleep_ready?).
        def sleep_ready?
          @line.holds_quiet?(@longest.ceil + MB::Sound::DelayLine::MARGIN)
        end

        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # multitap +old+ has as many taps, smoothed alike, and reads its line
        # the same way (the tap times may differ: smoothed taps glide), or
        # has another number of them (#carry_over).
        def carry_fits?(old)
          return false unless old.class == self.class && old.interpolation == @interpolation
          return Session::Carry.counts if old.taps.length != @taps.length

          old.taps.zip(@taps).all? { |a, b| a.smoothing == b.smoothing }
        end

        # Takes over multitap +old+'s line, its taps' read states and
        # smoothers, and its ring-out; the old one gets this one's fresh
        # state.  On the swap frame; O(1).
        def carry_adopt(old)
          @line.swap_state(old.instance_variable_get(:@line))
          NodeTraits.swap_ivars(self, old, ADOPT_IVARS)
          return @taps.zip(old.taps).each { |a, b| a.carry_adopt(b) } if old.taps.length == @taps.length

          last = old.instance_variable_get(:@last_delays)
          @leaving = old.taps.each_with_index.filter_map { |t, i| [last[i], t.read_state] if last[i] }
          @joining = Array.new(@taps.length)
          @carried = 0
          @held = @line.capacity
        end

        ADOPT_IVARS = %i[@tail_left @longest].freeze

        # Changes the sample rate of the delay and all upstream nodes.
        def sample_rate=(new_rate)
          super
          @sample_rate = sample_rate.to_f
          self
        end
        alias at_rate sample_rate=

        # Do not use directly.  Called by DelayTap#sample: the next +count+ frames of
        # tap +tap+.
        def internal_sample(tap, count) = @channel_frames.take(tap.index, count) { |n| read_taps(n) }

        private

        # The next piece of every tap (nil for one whose delay time has ended), or nil
        # at the end: the input goes into the shared delay line, which each tap then
        # reads at its own delays.
        def read_taps(count)
          audio = nil
          i = -1
          while (i += 1) < @taps.length
            tap = @taps[i]
            @frame[i] = nil
            delays = tap.next_delays(count)
            next if delays.nil?

            fresh = audio.nil?
            audio ||= frame_input(delays.is_a?(Numeric) ? count : delays.length)
            return nil if audio.nil?

            # Later taps may have longer delays (growing keeps the block)
            longest = delays.is_a?(Numeric) ? delays : delays_max(delays)
            @longest = longest if longest.finite? && longest > @longest
            @line.prepare(audio.length, longest, audio.class)
            @line.write(audio) if fresh

            length = delays.is_a?(Numeric) ? audio.length : MB::M.min(delays.length, audio.length)
            # Each tap reads into its own reused buffer
            out = @tap_bufs[i]
            out = @tap_bufs[i] = @line.buffer_class.zeros(length) unless out && out.class == @line.buffer_class && out.length == length
            @last_delays[i] = delays.is_a?(Numeric) ? delays : delays[-1]
            @frame[i] =
              if @joining
                carry_over(tap, length, delays, tap.read_state, out)
              else
                @line.read(length, delays, interpolation: @interpolation, state: tap.read_state, out: out)
              end
          end
          audio && @frame
        end

        # Seconds the taps cross over in when their number changed.
        CARRY_SECONDS = 0.005

        # #read_taps while this takes over from a multitap with another
        # number of taps (#carry_adopt): a tap at the delay of one there goes
        # on as it, a new one fades in (from where the line has something for
        # it), and those without one here fade out in the last tap's output.
        def carry_over(tap, length, delays, state, out)
          n = (CARRY_SECONDS * @sample_rate).round
          from, wait = @joining[tap.index] ||= join(tap, delays.is_a?(Numeric) ? delays : delays[0], length)
          out = @line.read(length, delays, interpolation: @interpolation, state: state, out: out)
          at = @carried
          out[true] = out * (from + (1 - from) * ((Numo::SFloat.new(length).seq(at + 1) - wait) / n).clip(0, 1)) if at < wait + n && from != 1

          if tap.index == @taps.length - 1 # (the piece's last)
            if at < n
              fade = (1 - Numo::SFloat.new(length).seq(at + 1) / n).clip(0, 1) * @carry_level
              @leaving.each { |d, s| out[true] = out + @line.read(length, d, interpolation: @interpolation, state: s) * fade }
            end
            @carried += length
            @joining = @leaving = nil if @carried >= n + @joining.map(&:last).max
          end
          out
        end

        # [the level tap +tap+, at +delay+ samples, starts at; how long it
        # waits] (this block of +length+ is written already, over the oldest)
        def join(tap, delay, length)
          i = @leaving.index { |d, _| (d - delay).abs < 1 }
          return [0.0, MB::M.max(delay.ceil + DelayLine::MARGIN + length - @held, 0)] if i.nil?

          tap.carry_state(@leaving.delete_at(i)[1])
          [@carry_level, 0]
        end

        # The input for a new graph frame of up to +n+ samples.  After the
        # source ends (nil or a short buffer), the taps ring out: silence
        # goes into the line until the longest delay (plus the
        # interpolation reach) has played every stored sample, ending on that
        # exact sample; then nil.
        def frame_input(n)
          if @tail_left.nil?
            buf = @source.sample(n)
            return buf if buf && buf.length == n

            start = buf ? buf.length : 0
            @tail_left = @longest.ceil + MB::Sound::DelayLine::MARGIN
          else
            buf = nil
            start = 0
          end
          return nil if @tail_left <= 0

          length = [n, start + @tail_left].min
          @tail_left -= length - start
          type = buf ? buf.class : @line.buffer_class
          out = type.zeros(length)
          out[0...start] = buf if start > 0
          out
        end

        # delays.max.real without allocating for real buffers
        # (Kernels.min_max gives Numo's max).
        def delays_max(delays)
          r = (@delay_range ||= [0.0, 0.0])
          MB::Sound::Kernels.min_max(delays, r) ? r[1] : delays.max.real
        end
      end
    end
  end
end
