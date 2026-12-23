module MB
  module Sound
    # The plan layer side of envelopes (see MB::Sound::Plan and
    # Plan::Op::Envelope): an envelope describes itself as one envelope op
    # with its node parameters and inputs as Values.
    #
    # Inputs that aren't in the envelope's region are read as optional
    # boundary inputs: when one ends, the block replays unfused (the
    # envelope then reads the input's ended value as #sample does: 0 for
    # gates, triggers, and chokes, else its last value, which the plan keeps
    # up to date for boundary inputs), and the input is a constant at its
    # ended value from the next plan on.
    class Envelope
      include Plan::Describable

      # The kernel's state (an Array of STATE_* values in a DFloat).
      def plan_state
        @state
      end

      # The kernel's segment shapes (FastEnvelope numbers).
      def plan_shapes
        @names.map { |s| SHAPES.fetch(@shapes[s]) }
      end

      # Per-block Ruby (see Plan::EventList): nothing for plain envelopes
      # (Notes::NoteEnvelope counts stream time).
      def plan_feed(count)
      end

      # True once a one-shot has ended (#sample returns nil from then on;
      # never with #hold_last, whose one-shots keep their last level).
      def plan_finished?(count)
        ended? && !@hold_last
      end

      def plan_inputs
        sources.each_value.select { |v| v.respond_to?(:sample) }
      end

      def plan_describe(p)
        times = @names.map { |s| plan_length(p, s, @times[s]) }
        curves = @names.map { |s| plan_param(p, curve_key(s), @curves[s]) }
        levels = @names.map { |s| plan_param(p, level_key(s), @levels[s]) }
        hold_source = @hold == false ? nil : (@hold || default_hold)
        hold = hold_source.nil? ? p.const(Float::INFINITY) : plan_length(p, :hold, hold_source)

        p.envelope(
          self, times: times, curves: curves, levels: levels, hold: hold,
          gate: plan_param(p, :gate, @gate), trigger: plan_param(p, :trigger, @trigger),
          velocity: plan_param(p, :velocity, @velocity), choke: plan_param(p, :choke, @choke),
          lift: plan_param(p, :lift, @lift), octaves: plan_param(p, :octaves, @octaves)
        )
      end

      # Called by a region when the optional boundary input +source+ ended:
      # the block replays unfused, and the input is a constant from the next
      # plan on (see the description above).
      def plan_input_ended(source)
        (@plan_ended ||= {}.compare_by_identity)[source] = true
        Plan.changed(self, structure: :ended)
        :replay
      end

      # True: short buffers from inputs are padded (see #fit), so a block
      # with one runs unfused (see Plan::Region#gather).
      def plan_pads_inputs?
        true
      end

      # The kernel state with the segment layout it indexes (#state_layout,
      # the snapshot's extra), so a restore into an envelope of another
      # layout translates it (#restore_state).
      def plan_snapshot
        Plan::Snapshot.capture(self, [:@state], state_layout)
      end

      def plan_restore(snapshot)
        restore_state(snapshot.data[:@state], Envelope.snapshot_layout(snapshot))
      end

      # The segment layout a kernel state's segment index refers to:
      # [segment count, release node, loop node or -1].
      def state_layout
        [@names.length, @release_node, @loop_node || -1]
      end

      # The layout of an envelope snapshot (#plan_snapshot's extra; nil
      # for a snapshot without one, read as this envelope's own).
      def self.snapshot_layout(snapshot)
        x = snapshot.plain[1]
        x.is_a?(Array) && x.length == 3 && x[0].is_a?(Integer) ? x : nil
      end

      # Puts kernel state +state+ (STATE_SIZE values), taken from an
      # envelope whose segments had +layout+ (#state_layout; nil for this
      # envelope's own), into this envelope.  The one place state enters
      # an envelope from outside (plan check mode, Session::Carry, the
      # render pane's copies), so the kernel never sees a segment index
      # outside its own segment list (swap-envelope-1: a SoundFont preset
      # with a hold segment swapped for one without left idle voices at
      # segment 3 of 3, and the next note in such a lane raised "Segment
      # index 3 out of range in envelope state", stopping the player).
      #
      # The same layout copies the state as it is (sample for sample).
      # Another layout carries what the state means, not its index (see
      # #translate_state!): a note in a segment before the release goes on
      # in the segment as far before the new release (a decay stays a
      # decay), a releasing note goes on releasing, both from the level it
      # has, over the new segment's whole time; a sustained note glides to
      # the new sustain level over the new decay; idle, ended, choking,
      # and pending envelopes stay so.
      #
      # +rate+ is the sample rate of the envelope it was taken from (one
      # inside `.oversample`, one not): its positions count samples.
      def restore_state(state, layout = nil, rate: @sample_rate)
        @state[0..] = state
        rescale_state(rate) if rate != @sample_rate
        own = state_layout
        translate_state!(layout) if layout && layout != own
        seg = @state[STATE_SEGMENT]
        @state[STATE_SEGMENT] = seg.finite? ? seg.to_i.clamp(0, own[0] - 1) : 0
        self
      end

      private

      # Moves the state's positions from +old_rate+ to this envelope's rate.
      def rescale_state(old_rate)
        @state[STATE_POSITION] = (@state[STATE_POSITION] * @sample_rate / old_rate).round
        @state[STATE_NOTE_POSITION] = (@state[STATE_NOTE_POSITION] * @sample_rate / old_rate).round
        @state[STATE_PLANNED] = 0
      end

      # Moves the copied state's segment from +layout+ (the old envelope's
      # [segments, release node, loop node]) to this envelope's segments
      # by meaning (see #restore_state).
      def translate_state!(layout)
        _, old_release, _ = layout
        nseg, release, _ = state_layout
        stage = @state[STATE_STAGE].to_i
        seg = @state[STATE_SEGMENT].to_i
        case stage
        when STAGE_SEGMENT
          @state[STATE_SEGMENT] = if seg >= old_release
                                    (release + seg - old_release).clamp(release, nseg - 1)
                                  else
                                    (release - (old_release - seg)).clamp(0, release - 1)
                                  end
        when STAGE_SUSTAIN
          @state[STATE_STAGE] = STAGE_SEGMENT
          @state[STATE_SEGMENT] = release - 1
        else
          # (idle, ended, choke, pending: the index isn't read until a note
          # starts at segment 0; an idle envelope stays "after its last")
          @state[STATE_SEGMENT] = stage == STAGE_PENDING ? 0 : nseg - 1
          return
        end
        @state[STATE_POSITION] = 0
        @state[STATE_PLANNED] = 0
      end


      # The value #sample reads for input or parameter +key+ after its node
      # ended (see #read_input, #fit).
      def plan_ended_value(key)
        case key
        when :gate, :trigger, :choke then 0.0
        when :velocity then @last.fetch(:velocity, 1.0)
        when :lift then @last.fetch(:lift, 0.5)
        else @last.fetch(key, 0.0)
        end
      end

      # A node parameter or input as a Value (its real part), nil, or a
      # number (see the description above).
      def plan_param(p, key, value)
        return nil if value.nil?
        return value.to_f if value.is_a?(Numeric)

        node = Plan.origin(value)
        return plan_ended_value(key) if @plan_ended&.key?(node)

        v = p.optional(value)
        v = v.real if v.complex?
        p.keep_last(v, @last, key) if v.op.is_a?(Plan::Op::Input) || v.op.is_a?(Plan::Op::Part) && v.op.a.op.is_a?(Plan::Op::Input)
        v
      end

      # A length (Length::Source) in samples as a Value or number.
      def plan_length(p, key, source)
        return source.constant_samples(@sample_rate) unless source.node?

        node = Plan.origin(source.node)
        return plan_ended_value(key) if @plan_ended&.key?(node)

        v = p.optional(source.node)
        boundary = v.op.is_a?(Plan::Op::Input)
        v = v.real if v.complex?
        # (a knob's or Constant's held seconds as exact samples, as
        # #read_length reads them; any other node's product as before)
        v = p.seconds_to_samples(v, @sample_rate) if source.unit == :seconds
        p.keep_last(v, @last, key) if boundary
        v
      end
    end
  end
end
