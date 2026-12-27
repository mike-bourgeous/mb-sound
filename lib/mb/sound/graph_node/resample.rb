module MB
  module Sound
    module GraphNode
      # This graph node converts from one sample rate to another.  The upstream
      # sample rate is detected from the source node.
      #
      # TODO: should this be a Filter, and/or should we add a Filter variant?
      class Resample
        include GraphNode
        include BufferHelper
        # (long: it reads ahead of its voice, at another rate, so a voice that
        # slept missed the next note's trigger inside, and with an envelope
        # there fell behind its note stream until the player stopped.  The
        # cost: silent voices run too; see design/notes/graph_nodes.md)
        node_traits memory: :long, fresh: 'a resampler\'s filter history (not moved yet)'

        # Resampling modes supported by the class (pass to constructor's
        # +:mode+ parameter).
        #
        # Note that some modes may add considerable latency, and the
        # :libsamplerate_best mode will not return any data at all for very
        # short inputs.
        MODES = [
          :ruby_zoh,
          :ruby_linear,
          :libsamplerate_zoh,
          :libsamplerate_linear,
          :libsamplerate_fastest,
          :libsamplerate_best,
          :min_phase,
        ].freeze

        # The default mode if no mode is given to the constructor.
        DEFAULT_MODE = :libsamplerate_best

        # The mode of the edges of an `.oversample` given none, its way out and its
        # ports: it reads 0.4 ms ahead, not 3 as DEFAULT_MODE, and passes all but
        # the last 2 kHz (-1 dB at 18 kHz, -12.5 at 20).
        EDGE_MODE = :libsamplerate_fastest

        # The output sample rate.
        attr_reader :sample_rate

        # The output sample rate ratio (output rate divided by input rate).
        attr_reader :ratio

        # The input sample rate ratio (input rate divided by output rate).
        attr_reader :inv_ratio

        # The resampling mode given to the constructor.
        attr_reader :mode

        # Creates a resampling graph node with the given +:upstream+ node and
        # +:sample_rate+.  The +:mode+ parameter may be one of the supported
        # MODES listed above to change the resampling algorithm.  The default
        # is libsamplerate's best sinc converter.
        def initialize(upstream:, sample_rate:, mode: nil)
          raise 'Upstream must respond to :sample' unless upstream.respond_to?(:sample)
          raise 'Upstream must respond to :sample_rate' unless upstream.respond_to?(:sample_rate)

          raise "Unsupported mode #{mode.inspect}" unless mode.nil? || MODES.include?(mode)
          @mode = mode || DEFAULT_MODE
          @mode_given = !mode.nil?
          @mp_buf = nil # (the :min_phase input: history, then new frames)
          @mp_spare = nil
          @mp_len = 0
          @mp_base = 0
          @mp_produced = 0
          @mp_num = nil
          @mp_den = nil
          @mp_out = nil
          @mp_ended = false

          @upstream = upstream.get_sampler
          Tee.read_at(self, @upstream)

          @fast_resample = nil
          @fed = 0 # Upstream frames given to libsamplerate (see #sample)
          @produced = 0 # Frames libsamplerate returned
          @want = 0 # Upstream frames the next read's first callback asks for
          @lookahead = nil # libsamplerate's read-ahead (see #read_ahead)
          @oversampling = @oversample_pending = @oversample_multiplier = nil

          self.sample_rate = sample_rate

          @startpoint = 0.0 # Fractional sample index of start of buffer, minus discards
          @circbuf_size = 0 # Desired capacity of circular buffer

          setup_buffer(length: 1024, double: true)
        end

        # True if the mode was given to the constructor (or #mode=), false
        # for the default.
        def mode_given?
          @mode_given
        end

        # Changes the resampling mode before the first #sample (a Session
        # switches bus and master chains' default-mode resamplers to
        # :min_phase, live and offline; see GraphNode::ReadAhead.prepare).
        # Raises once resampling has started.
        def mode=(mode)
          raise "Unsupported mode #{mode.inspect}" unless MODES.include?(mode)
          return if mode == @mode
          raise "Cannot change the resampling mode after resampling has started (#{@mode})" if @fast_resample || @mp_buf || @circbuf

          @mode = mode
          @mode_given = true
          @lookahead = nil
        end

        # Changes the target sample rate of this resampling node, if possible.
        #
        # Raises an error if resampling has started using a mode that cannot
        # change rates.
        def sample_rate=(sample_rate)
          if @fast_resample && sample_rate != @sample_rate
            raise "Cannot change sample rate when resampling has already started in mode #{@mode}"
          end

          @sample_rate = sample_rate.to_f
          @oversampling&.rate_changed(self)
          @inv_ratio = @upstream.sample_rate.to_f / @sample_rate
          @ratio = @sample_rate / @upstream.sample_rate.to_f

          # TODO: identify a better fix or workaround for unfortunate integer
          # alignment than just adding a "random" starting offset.  The
          # zero-order hold interpolator could still have output glitches due
          # to a fractional sample index falling just slightly before an
          # integer.
          @zoh_offset = @inv_ratio * 0.00012345678

          self
        end
        alias at_rate sample_rate=

        # Oversample regions made by GraphNode#oversample whose rates are
        # still pending (see #oversampling).
        PENDING = ObjectSpace::WeakMap.new

        # The pending oversampling multiplier (see #oversampling), or nil.
        attr_reader :oversample_pending

        # The oversampling multiplier this node was made with by
        # GraphNode#oversample (applied or pending), or nil.
        attr_reader :oversample_multiplier

        # For GraphNode#oversample: runs the upstream at +multiplier+ times
        # this node's output rate, from the graph's first #sample (or plan;
        # see #apply_oversample).  Returns self.
        def oversampling(multiplier)
          @mode = EDGE_MODE unless @mode_given
          @oversample_multiplier = multiplier
          @oversample_pending = multiplier
          self
        end

        # Applies a pending #oversampling, with every other pending region
        # sharing a node with it (see .apply_pending).  Called by #sample
        # and by the plan layer before it reads the graph.
        def apply_oversample
          return unless @oversample_pending

          Oversampling.new((channel_group&.members || [self]).grep(Resample).select(&:oversample_pending)).take
        end

        # The seconds it has read ahead of what it gave, for its filter.
        def ahead = @mode == :min_phase ? 0.0 : MB::M.max(@fed / @upstream.sample_rate.to_f - @produced / @sample_rate, 0.0)

        # For internal use by Oversampling.
        def taken_by(oversampling)
          @oversampling = oversampling
          @oversample_pending = nil
        end

        # Applies the pending oversample regions +regions+ and every other
        # pending region connected to them through shared nodes (Tees
        # reached from both), outermost regions first (nested regions
        # multiply the rate their outer region gives them): regions with
        # the same target rate together, so a node read only by them (a
        # Constant shared by two channels' regions) moves to that rate,
        # and the region's branches of nodes also read elsewhere are pinned
        # (see Tee.pin_rates).
        def self.apply_pending(regions)
          group = regions.select(&:oversample_pending)
          return if group.empty?

          others = []
          PENDING.each_key { |r| others << r if r.oversample_pending && group.none? { |g| g.equal?(r) } }
          walks = {}.compare_by_identity
          walk = ->(r) { walks[r] ||= region_walk(r.upstream_branch) }
          unless others.empty?
            tees = {}.compare_by_identity
            group.each { |r| walk.(r)[0].each_key { |t| tees[t] = true } }
            loop do
              joined = others.select { |o| walk.(o)[0].each_key.any? { |t| tees[t] } }
              break if joined.empty?

              joined.each { |o| walk.(o)[0].each_key { |t| tees[t] = true } }
              group.concat(joined)
              others -= joined
            end
          end

          loop do
            pending = group.select(&:oversample_pending)
            break if pending.empty?

            outer = pending.reject { |r| pending.any? { |o| !o.equal?(r) && walk.(o)[1][r] } }
            outer.group_by { |r| r.sample_rate * r.oversample_pending }.each_value do |rs|
              Tee.pin_rates(rs.map(&:upstream_branch)) { rs.each { |r| r.send(:apply_rate) } }
            end
          end
        end

        # Walks the graph upstream of +start+ through #sources (through
        # Tees and Resamples), returning [Tees, Resamples] as identity
        # Hashes.
        def self.region_walk(start)
          tees = {}.compare_by_identity
          resamples = {}.compare_by_identity
          seen = {}.compare_by_identity
          stack = [start]
          while (node = stack.pop)
            next if seen[node]

            seen[node] = true
            tees[node] = true if node.is_a?(Tee)
            resamples[node] = true if node.is_a?(Resample)
            next unless node.respond_to?(:sources)

            srcs = node.sources
            next unless srcs.respond_to?(:each_value)

            srcs.each_value { |v| (v.is_a?(Array) ? v : [v]).each { |n| stack << n if n.respond_to?(:sample) || n.is_a?(Tee) } }
          end
          [tees, resamples]
        end

        # For .apply_pending: the Tee branch this node reads.
        def upstream_branch
          @upstream
        end

        # Returns the upstream as the only source for this node.
        def sources
          { input: @upstream }
        end

        # Returns +count+ samples at the new sample rate, while requesting
        # sufficient samples from the upstream node to fulfill the request.
        #
        # Note that buffers may be reused from call to call, so call #dup on
        # the returned buffer if you need to keep it outside of a normal node
        # graph or beyond one cycle of a downstream node.
        def sample(count)
          apply_oversample if @oversample_pending

          case @mode
          when :ruby_zoh, :ruby_linear
            sample_interpolated(count, @mode)

          when :min_phase
            sample_min_phase(count)

          when :libsamplerate_best, :libsamplerate_fastest, :libsamplerate_zoh, :libsamplerate_linear
            @lookahead ||= Resample.lookahead(@mode, @ratio)

            # The first callback of a read asks for what this read
            # consumes plus libsamplerate's lookahead, less what it already
            # has; any further callback (rounding) asks for TOP_UP frames.
            # So reads never run more than #read_ahead frames ahead of the
            # output at any buffer size, which span-fed sources (bus and
            # master chains' MixSource, bus taps) rely on: reading a whole
            # chunk more each time libsamplerate needed a few frames put
            # the reads up to a buffer ahead (fix-bus-resample-1).
            @want = MB::M.max(((@produced + count) * @inv_ratio).ceil + @lookahead - @fed, MIN_READ)

            @fast_resample ||= MB::Sound::FastResample.new(@ratio, @mode) do |_size|
              n = @want
              @want = TOP_UP
              d = @upstream.sample(n)
              @fed += d.length if d

              # TODO: handle complex by resampling real and imaginary separately?
              d = d.real if d.respond_to?(:real)

              d = Numo::SFloat.cast(d) unless d.is_a?(Numo::SFloat)

              # (FastResample copies it: libsamplerate never holds a
              # pointer into an upstream buffer)
              d
            end

            sample_libsamplerate(count)

          else
            raise NotImplementedError, "Unsupported sample mode: #{@mode.inspect}"
          end
        end

        # For .apply_pending: sets the upstream to the multiplied rate and
        # recomputes the conversion ratio.
        def apply_rate
          m = @oversample_pending or return
          @oversample_pending = nil
          PENDING.delete(self)
          @upstream.sample_rate = @sample_rate * m
          self.sample_rate = @sample_rate
        end
        private :apply_rate

        # Zero-order hold and linear interpolator in Ruby.  See #sample.
        def sample_interpolated(count, mode)
          discard_samples(@startpoint.floor)

          exact_required = @inv_ratio * count
          endpoint = @startpoint + exact_required

          first_sample = @startpoint.floor
          last_sample = endpoint.ceil
          samples_needed = last_sample - first_sample + 1

          setup_circular_buffer(samples_needed)

          data = next_samples(samples_needed)
          return nil if data.nil?

          if data.length != samples_needed
            missing_ratio = data.length.to_f / samples_needed
            exact_required *= missing_ratio
            last_sample = first_sample + data.length
            endpoint = @startpoint + data.length
            count = (count * missing_ratio).floor
            return nil if count == 0
          end

          # TODO: Support promoting to complex values?
          promote_buffer(length: count * 2)

          # TODO: reuse the existing buffer instead of regenerating a linspace
          # every time, or maybe keep a buffer for each possible required size
          case @mode
          when :ruby_zoh
            ret = (@buf[0...count].inplace.indgen * @inv_ratio + @startpoint + @zoh_offset).map_with_index { |v, idx|
              data[v.real].real
            }.not_inplace!

          when :ruby_linear
            ret = (@buf[0...count].inplace.indgen * @inv_ratio + @startpoint).map_with_index { |v, idx|
              v = v.real

              idx1 = v.floor
              idx2 = v.ceil
              delta = v - idx1

              # TODO: avoid this with better math in data.length != samples_needed above
              idx2 = data.length - 1 if idx2 >= data.length

              d1 = data[idx1]
              d2 = data[idx2]
              d_out = d1 * (1.0 - delta) + d2 * delta

              d_out.real
            }

          else
            raise "BUG: unsupported mode #{mode}"
          end

          @startpoint = endpoint

          ret
        end

        # Libsamplerate resampler.  See #sample.
        def sample_libsamplerate(count)
          # TODO: handle complex by resampling real and imaginary separately?
          raise "call #sample first to initialize libsamplerate" unless @fast_resample
          d = @fast_resample.read(count)
          return nil if d.nil?

          @produced += d.length
          d.not_inplace! # TODO: can we return inplace?
        end

        # The :min_phase resampler (see MinPhase): reads exactly the input
        # frames up to the last output's position, runs the kernel, and
        # keeps the filter's reach of history.  Returns a short read, then
        # nil, once the upstream ends.
        def sample_min_phase(count)
          scale = @ratio < 1 ? @ratio : 1.0
          reach = (MinPhase::TAPS / scale).ceil
          if @mp_buf.nil?
            # Input frames per output frame, exactly (positions computed
            # from it don't depend on how reads split the stream)
            step = @upstream.sample_rate.to_r / @sample_rate.to_r
            step = step.rationalize(Rational(1, 10**9)) if step.denominator > 1_000_000
            @mp_num = step.numerator
            @mp_den = step.denominator
            @mp_buf = Numo::SFloat.zeros(reach - 1 + 4096)
            @mp_spare = Numo::SFloat.zeros(@mp_buf.length)
            @mp_len = reach - 1 # zeros before the first frame
            @mp_base = -(reach - 1) # (the input frame @mp_buf[0] holds)
            @mp_produced = 0
          end

          last = (@mp_produced + count - 1) * @mp_num / @mp_den - @mp_base
          need = last + 1 - @mp_len
          if need > 0 && !@mp_ended
            d = @upstream.sample(need)
            if d.nil? || d.empty?
              @mp_ended = true
            else
              d = d.real if d.respond_to?(:real) && !d.is_a?(Numo::SFloat)
              d = Numo::SFloat.cast(d) unless d.is_a?(Numo::SFloat)
              min_phase_append(d)
            end
          end

          if last >= @mp_len
            # (the upstream ended: the outputs its frames cover)
            # (output m is covered while m * num / den < the input frames)
            avail = @mp_len + @mp_base # input frames from frame 0
            count = (avail * @mp_den - 1) / @mp_num + 1 - @mp_produced
            return nil if count <= 0
          end

          out = @mp_out
          out = @mp_out = Numo::SFloat.zeros(count) if out.nil? || out.length != count
          Kernels.min_phase_resample(out, @mp_buf, MinPhase.table, MinPhase::PHASES, MinPhase::TAPS, scale, @mp_produced, @mp_num, @mp_den, @mp_base)
          @mp_produced += count

          drop = (@mp_produced * @mp_num / @mp_den - @mp_base) - (reach - 1)
          drop = @mp_len if drop > @mp_len
          if drop > 0
            rest = @mp_len - drop
            @mp_spare[0...rest] = @mp_buf[drop...@mp_len] if rest > 0 && !Kernels.copy_range(@mp_spare, 0, @mp_buf, drop, rest)
            @mp_buf, @mp_spare = @mp_spare, @mp_buf
            @mp_len = rest
            @mp_base += drop
          end

          out
        end
        private :sample_min_phase

        # Appends upstream frames +d+ to the :min_phase input.
        def min_phase_append(d)
          n = d.length
          if @mp_len + n > @mp_buf.length
            grown = Numo::SFloat.zeros((@mp_len + n) * 2)
            grown[0...@mp_len] = @mp_buf[0...@mp_len] if @mp_len > 0
            @mp_buf = grown
            @mp_spare = Numo::SFloat.zeros(grown.length)
          end
          @mp_buf[@mp_len...(@mp_len + n)] = d unless Kernels.copy_range(@mp_buf, @mp_len, d, 0, n)
          @mp_len += n
        end
        private :min_phase_append

        # Upstream frames a libsamplerate read asks for after its first
        # callback, when the lookahead estimate fell short (see #sample).
        TOP_UP = 16

        # The fewest upstream frames a libsamplerate callback asks for:
        # libsamplerate's linear converter gave wrong samples when fed one
        # frame at a time (measured: up to 0.64 off at one-frame reads of
        # output, other converters bit-identical at any chunking), reading
        # the frame before the block.  Since fix-batch22 FastResample hands
        # it a copy after the previous block's last frame, so one-frame
        # blocks are exact too; the minimum stays.
        MIN_READ = 2

        # libsamplerate's read-ahead per [mode, ratio] (see .lookahead).
        LOOKAHEADS = {}

        # The most input frames libsamplerate converter +mode+ reads beyond
        # the input its output so far covers, at +ratio+ (output rate over
        # input rate): its sinc filter's half length (0 for zoh and
        # linear).  Measured once per mode and ratio by feeding a converter
        # one frame per callback (libsamplerate doesn't report it).
        def self.lookahead(mode, ratio)
          LOOKAHEADS[[mode, ratio]] ||= begin
            fed = 0
            one = Numo::SFloat.zeros(1)
            fr = MB::Sound::FastResample.new(ratio, mode) { |_| fed += 1; one }
            ahead = 0
            256.times do |i|
              fr.read(1)
              ahead = MB::M.max(ahead, fed - ((i + 1) / ratio).ceil)
            end
            ahead
          end
        end

        # The most frames this node reads from its upstream beyond the
        # frames its output so far covers (at the upstream's rate), at any
        # buffer size: libsamplerate's filter lookahead plus rounding, or
        # two frames for the Ruby interpolators.  Used to give span-fed
        # sources (bus and master chains' MixSource, bus taps) enough
        # frames of delay (see GraphNode::ReadAhead).
        def read_ahead
          case @mode
          when :min_phase
            0
          when :ruby_zoh, :ruby_linear
            2
          else
            (@lookahead || Resample.lookahead(@mode, @ratio)) + TOP_UP + 2
          end
        end

        private

        # Tells the circular buffer to advance its read pointer by +count+
        # samples, thus changing where #next_samples will read from.  This is
        # called only for samples that cannot possibly be referenced by the
        # playback range.
        def discard_samples(count)
          raise "BUG: negative discard count #{count}" if count < 0
          @circbuf.discard(count) if count > 0
          @startpoint -= count
        end

        # Retrieve the oldest +count+ samples from the circular buffer.
        # Coupled with #discard_samples, this should provide exactly the span
        # needed for interpolation above.
        #
        # Returns a short read if the upstream ends before providing +count+
        # samples.  Returns nil once the upstream has ended and the buffer is
        # empty.
        def next_samples(count)
          if @circbuf.length < count
            d = @upstream.sample(count - @circbuf.length)
            @circbuf.write(d) if d && !d.empty?
          end

          while @circbuf.length < count
            d = @upstream.sample(count)
            break if d.nil? || d.empty?
            @circbuf.write(d)
          end

          return nil if @circbuf.empty?

          @circbuf.peek(MB::M.min(count, @circbuf.length))
        end

        # (Re)creates the circular buffer with sufficient capacity to handle
        # two upstream reads of +count+ samples plus a little wiggle room (or
        # larger, if it was previously larger).
        def setup_circular_buffer(count)
          capacity = count * 2 + 4
          @circbuf_size = capacity if @circbuf_size < capacity
          @circbuf ||= MB::Sound::CircularBuffer.new(buffer_size: @circbuf_size)

          if @circbuf_size > @circbuf.length
            @circbuf = @circbuf.dup(@circbuf_size)
          end
        end
      end
    end
  end
end

require_relative 'resample_min_phase'
