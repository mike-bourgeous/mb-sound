module MB
  module Sound
    module GraphNode
      # A signal generator (with a #sample method; see GraphNode and Tone)
      # that returns a constant numeric value.
      class Constant
        include GraphNode
        include BufferHelper
        node_traits memory: :none

        module NumericConstantMethods
          # Converts this numeric value into a MB::Sound::GraphNode::Constant
          # constant-value signal generator.  See the Constant constructor for
          # parameter details.
          def constant(*args, sample_rate: 48000, **kwargs)
            MB::Sound::GraphNode::Constant.new(self, *args, sample_rate: sample_rate, **kwargs)
          end
        end
        Numeric.include(NumericConstantMethods)

        # The steady-state value this graph node will output.
        attr_reader :constant

        # If nil (the default) or truthy, then changes to the constant value
        # will be interpolated over the duration one output sampling frame,
        # instead of changing suddenly at the start of the frame.
        #
        # nil (the default) behaves like true; it leaves the choice open for
        # code that changes the value from outside (e.g. to make frequency
        # constants change instantly instead of being interpolated).
        attr_accessor :smoothing

        # The sample rate given to the constructor, used for timed changes.
        attr_reader :sample_rate

        # An optional allowed range for this constant.  May be used for
        # limiting input ranges or controlling display ranges.
        attr_reader :range

        # An optional unit string for this constant.  Used in to_s and other
        # display settings.
        attr_reader :unit

        # Whether the to_s method will include an SI prefix when showing the
        # value.
        attr_reader :si

        # Initializes a constant-output signal generator.
        #
        # If +:smoothing+ is true or nil, then when the constant is changed,
        # the output value will change smoothly over the interval to the next
        # update (see #timed_change), or until the end of the buffer.
        # (TODO: use a constant-length FIR filter?  consider using or merging
        # with filter/smoothstep.rb?).
        def initialize(constant, smoothing: nil, sample_rate:, unit: nil, range: nil, si: true)
          raise 'The constant value must be a numeric' unless constant.is_a?(Numeric)
          @constant = constant
          @complex = @constant.is_a?(Complex)
          @old_constant = @constant
          @smoothing = smoothing
          @buf = nil
          @unit = unit
          @range = range
          @si = si

          @sample_rate = sample_rate.to_f

          @changes = []

          # Set by BufferHelper#setup_buffer and #steady_buffer (here so
          # every Constant has one instance variable layout; see
          # GraphNode::IvarPreset)
          @buflen = nil
          @bufcomplex = nil
          @buftemp = nil
          @bufdouble = nil
          @bufclass = nil
          @steady_value = nil
          @steady = nil

          @follow = nil # (a Knob::Reader while following a knob: #follow)
          @build_read = false
          @param_of = nil
          @held = nil # (see #held_value)
          # (see #plan_param_state)
          @param_state = Numo::DFloat[0, 0]
          update_param_state
        end

        # The state a plan reads this constant's value from in C without a
        # Ruby call while it holds (Plan::Region#gather, FastPlan
        # .gather_params; live-params-4): [1, value] while no change is
        # queued and it follows no knob, else [0, value] (the region calls
        # #plan_param).  A following constant answers with its knob's.
        def plan_param_state
          @follow ? @follow.plan_param_state : @param_state
        end

        # The number this constant held for the whole of the last buffer
        # read (#sample), or nil when a change landed in it (GraphNode::Held:
        # nodes with a number path read it as that number, exactly).
        def held_value
          return @follow.held_value if @follow

          @held
        end

        # The GraphIO::Document whose param this constant plays (set by the
        # loader for each use of a param), or nil.
        attr_accessor :param_of

        # Prevent @changes or @buf from causing problems due to duplicated
        # copies of one node.
        def dup
          super.tap { |o|
            o.instance_variable_set(:@changes, [])
            o.instance_variable_set(:@buf, nil)
            o.instance_variable_set(:@param_state, @param_state.dup)
          }
        end

        # Sets the constant value at the start of the next sample buffer
        # (while following a knob, turns the knob at its next frame).
        def constant=(value)
          return @follow.knob.set(value, frame: @follow.knob.next_frame) if @follow
          timed_change(value, 0)
        end

        # The value while the graph builds (GraphNode.build_value): the
        # constant, noting it was read, so a knob made later for it can
        # tell turning it would do nothing (see #build_read?).
        def build_value
          @build_read = true
          @constant
        end

        # True if the graph read this constant's value while it built
        # (#build_value): a knob following it couldn't change that.
        def build_read?
          @build_read
        end

        # Plays knob +knob+'s values from now on instead of its own (a
        # graph document's param that a named player's knob takes over:
        # Arrangement::TrackKnobs.follow_params, `bg :pad, preset(...)`),
        # through a Knob::Reader of its own, also in plans (the same param
        # op, read every block).  The knob at the constant's value plays the
        # same samples (both fill float32 buffers).  Returns self.
        def follow(knob)
          @follow = knob.get_sampler
          @param_state[0] = 0 # (a region that read this state before: the Ruby path)
          self
        end

        # The knob this constant follows (see #follow), or nil.
        def following
          @follow&.knob
        end

        # What has the state plans read while it follows a knob
        # (Knob::Reader#state_source), or nil.
        def follow_state = @follow&.state_source

        # Allows queuing changes at specific time offsets within a buffer,
        # regardless of sample rate.  See #indexed_change.
        def timed_change(value, timestamp)
          indexed_change(value, (timestamp * @sample_rate).floor)
        end

        # Allows queuing multiple changes at specific sample indices within a
        # single buffer.  Each call to this method queues a change to the
        # constant value at the given sample index within the buffer.  The
        # #sample method will apply these changes to the next buffer, with
        # indices clamped to the end of the buffer.
        def indexed_change(value, index)
          @complex = true if value.is_a?(Complex)
          @changes << [index, value]
          @param_state[0] = 0
        end

        # Returns +count+ samples of the constant value.
        #
        # While no change is queued, this is one frozen buffer, returned
        # again (without refilling it) as long as the value, type, and count
        # stay the same, so steady constants allocate nothing and consumers
        # may cache results by the buffer's identity (as with the Notes
        # nodes' constant buffers).  Consumers must copy a frozen input
        # before changing it (Numo refuses writes to a frozen NArray that
        # isn't a view, even in-place arithmetic, so a consumer that forgets
        # raises instead of changing the constant).
        def sample(count)
          return nil if count == 0

          return @follow.sample(count) if @follow

          if @changes.empty?
            @old_constant = @constant
            @held = @complex ? nil : @constant.to_f
            return steady_buffer(count)
          end

          @held = nil
          setup_buffer(length: count, complex: @complex)

          smoothing = @smoothing || @smoothing.nil?

          if @changes.any?
            # Per-sample updates
            @buf.inplace!

            @changes.sort_by!(&:first)

            first_sample = @changes[0][0]

            # Compensate for buffer size change at end of timed playback and MIDI clock jitter
            first_sample = 0 if first_sample < 0
            first_sample = count - 1 if first_sample >= count

            if first_sample > 0
              BufferHelper.fill(@buf, @old_constant, 0, first_sample)
            end

            # Per-sample updates
            @changes.each_with_index do |(sample, value), idx|
              next_sample = @changes[idx + 1]&.first || count

              # Clamp sample index in case buffer size changed (e.g. at end of duration)
              next_sample = 0 if next_sample < 0
              next_sample = count if next_sample > count
              sample = 0 if sample < 0
              sample = count - 1 if sample >= count - 1

              @constant = value

              # Coalesce multiple updates at the same time
              next if next_sample == sample

              local_buf = @buf[sample...next_sample]

              if smoothing && @constant != @old_constant
                local_buf[] = MB::Sound::Kernels.smoothstep_buf(local_buf)
                local_buf.inplace! * (@constant - @old_constant)
                local_buf.inplace! + @old_constant
              else
                BufferHelper.fill(@buf, @constant, sample, next_sample)
              end

              @old_constant = value
            end

            @changes.clear
            update_param_state

          else
            BufferHelper.fill(@buf, @constant)
          end

          @old_constant = @constant

          @buf.not_inplace!
        end

        # Port type of the output (see GraphNode::Traversable#port_type).
        def port_type
          :control
        end

        def sources
          { value: @constant }
        end

        private

        # Returns the frozen buffer of +count+ samples of the current value
        # for #sample, reusing the last one while it still matches.
        def steady_buffer(count)
          cls = @complex ? Numo::SComplex : Numo::SFloat
          buf = @steady
          if buf && buf.length == count && buf.class == cls && same_value?(@steady_value, @constant)
            return buf
          end

          @steady_value = @constant
          @steady = cls.new(count).fill(@constant).freeze
        end

        # True if +a+ and +b+ fill a buffer with the same bits (the same
        # object, or equal values of one class other than signed zeros).
        def same_value?(a, b)
          return true if a.equal?(b)
          a.class == b.class && a == b && !a.zero?
        end

        public

        # Changes the sample rate of this constant value, used for timed
        # changes.
        def at_rate(sample_rate)
          new_rate = sample_rate.to_f

          @sample_rate = new_rate

          self
        end
        alias sample_rate= at_rate


        # Plan layer (see MB::Sound::Plan): a Constant is a param, read
        # live every block (see #plan_param).
        include Plan::Describable

        def plan_describe(p)
          p.param(self, complex: plan_complex?)
        end

        def plan_inputs
          []
        end

        def plan_output_type
          plan_complex? ? :complex : :real
        end

        # True if this constant's buffers are complex (a complex value, now
        # or queued).
        def plan_complex?
          @complex || @constant.is_a?(Complex)
        end

        # Everything #sample does for +count+ samples except filling a
        # buffer: returns the value (a Numeric) while it holds, or this
        # block's buffer (from #sample) while changes are queued.
        def plan_param(count)
          if @follow
              return @follow.plan_param(count)
          end
          unless @changes.empty?
            # #sample without Plan::Planned's hook, which would take this
            # read by the constant's own region for a reader outside the
            # plan and replan with the constant as a boundary (until
            # 2026-10-14 every change made the constant a boundary for good)
            bypass = @plan_bypass
            @plan_bypass = true
            begin
              return sample(count)
            ensure
              @plan_bypass = bypass
            end
          end

          @old_constant = @constant
          @constant
        end

        def plan_snapshot
          [@constant, @old_constant, @changes.map(&:dup), @complex, @follow&.plan_snapshot]
        end

        def plan_restore(snapshot)
          @constant, @old_constant, changes, @complex, follow = snapshot
          @changes.replace(changes.map(&:dup))
          @follow&.plan_restore(follow) if follow
          update_param_state
        end

        private

        # [1, value] while the value holds (no queued change, real, not
        # following), else [0, 0] (see #plan_param_state).
        def update_param_state
          held = @changes.empty? && @follow.nil? && !@complex && @constant.is_a?(Numeric) && !@constant.is_a?(Complex)
          @param_state[0] = held ? 1 : 0
          @param_state[1] = held ? @constant.to_f : 0.0
        end

        public

        # See GraphNode#to_s
        def to_s
          "#{super} -- value=#{value_string}"
        end

        # Returns a String display of the constant value, with unit and SI
        # prefixes if specified.
        def value_string
          if @constant.is_a?(Complex)
            s = @constant.to_s
          elsif @si
            s = MB::M.sigformat(@constant, 5)
          else
            s = @constant.to_nice_s(4)
          end

          "#{s}#{unit}"
        end

        # Same as #value_string for compatibility with other arithmetic nodes.
        #
        # Named nodes will show up as their names, so you can name this node to
        # show that instead of the value.
        def arithmetic_string(_separator = ' ')
          value_string
        end
      end
    end
  end
end
