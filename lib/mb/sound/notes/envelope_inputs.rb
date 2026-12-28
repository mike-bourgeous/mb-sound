module MB
  module Sound
    class Notes
      # The gate, trigger, velocity, and choke inputs of one NoteEnvelope,
      # computed together from one stream reader and one NoteStack, with
      # exactly the samples of Notes#gate, #trigger, #velocity, and #choke
      # (see Gate, Trigger, Velocity, and Choke).  The node's own output is
      # the gate; #trigger, #velocity, and #choke are Port nodes giving the
      # other buffers of the node's latest frame, so the envelope reads its
      # gate first (as Envelope#run does) and then the ports.  This
      # replaces four nodes, four readers, and their Tees per envelope.
      #
      # Like the separate nodes, buffers without events (or whose events
      # leave an output unchanged) are constant frozen buffers with
      # Kernels.notes_fast? on.
      #
      # They say how each note meets the last (Strikes): a legato note the
      # envelope goes on through gives no trigger; one that strikes while the
      # last still sounds, and starts lower than that is, gives a choke at the
      # note and the gate and trigger once it has fallen that far (#later).
      class EnvelopeInputs < NoteNode
        include Joins

        # One of the extra outputs of an EnvelopeInputs (see there).
        class Port
          include GraphNode
          include GraphNode::SampleRateHelper
          node_traits memory: :none

          # The output's name: :trigger, :velocity, or :choke.
          attr_reader :output

          def initialize(inputs, output)
            @inputs = inputs
            @output = output
            @node_type_name = "Notes envelope #{output}"
          end

          # The buffer of the inputs node's latest frame (sample the inputs
          # node first), or nil once it has ended (velocity keeps its last
          # value, like Notes#velocity).
          def sample(count)
            @inputs.output_buffer(@output, count.round)
          end

          def sample_rate
            @inputs.sample_rate
          end

          def sample_rate=(rate)
            @inputs.sample_rate = rate
            self
          end

          def sources
            { inputs: @inputs }
          end
        end

        # The Port nodes for the trigger, velocity, and choke outputs.
        attr_reader :trigger, :velocity, :choke

        # The envelope these are for (NoteEnvelope sets it).
        attr_writer :envelope

        settings :@strikes, :@of_times

        def initialize(stream, notes: nil, sample_rate: 48000)
          super
          @velocity_value = stream.first_note&.velocity.to_f
          @trigger = Port.new(self, :trigger)
          @velocity = Port.new(self, :velocity)
          @choke = Port.new(self, :choke)
          @outs = {}
          @bufs = {}
          @ended = false
          @envelope = nil
          @strikes = @of_times = nil
          @strike_times = Strikes.none
          @later = @later_value = nil # (the sample where a note strikes after its fade, and its velocity)
          @ended_at = @from = nil
          @node_type_name = 'Notes envelope inputs'
        end

        # Ends the graph like Notes#gate (see Node).
        def ends_graph?
          true
        end

        # Used by Port: the +output+ buffer of the latest frame.
        def output_buffer(output, count)
          if @ended
            return output == :velocity ? constant_buffer(count, @velocity_value, :velocity) : nil
          end

          buf = @outs[output]
          raise ArgumentError, "#{self} #{output} read before its gate, or with another count (#{count})" if buf.nil? || buf.length != count
          buf
        end

        def sample(count)
          @from = @reader.cursor
          out = super
          @from = nil
          @ended = out.nil?
          out
        end

        private

        def level
          @stack.held? && @later.nil? ? 1.0 : 0.0
        end

        # How +item+ at offset +off+ meets the note before (see the class
        # description), and #handle: yields the output, offset, and value of
        # each impulse it gives in this block.  +first+ is the sample the block
        # starts at.
        def meet(item, off, first)
          at = first + off
          case item.type
          when :note_on
            joined = joined?(item)
            handle(item)
            fade = strikes ? strikes.note_on(item, at, joined) : 0
            if fade == 0
              @later = nil
              yield :trigger, off, item.velocity.to_f
            elsif fade
              @later = at + fade
              @later_value = item.velocity.to_f
              yield :choke, off, 1.0
            end
          when :note_off
            held = @stack.held?
            handle(item)
            @later = nil if held && !@stack.held? && strikes&.let_go(at, item.velocity)
          else
            handle(item)
            if item.type == :choke || item.all_sound_off?
              @later = nil
              strikes&.choke(at)
              yield :choke, off, 1.0
            end
          end
        end

        # The offset before +to+ where a note that faded strikes, or nil.
        def due(first, to)
          @later && @later < first + to ? MB::M.max(@later - first, 0) : nil
        end

        def note_off(event)
          note_ended(event)
        end

        def strikes
          return @strikes if @of_times.equal?(@strike_times) && @strikes
          return nil if @envelope.nil?
          @of_times = @strike_times
          @strikes = Strikes.new(@envelope, @sample_rate, @strike_times)
        end

        def note_on(event)
          @velocity_value = event.velocity.to_f
        end

        def chase(event)
          @velocity_value = event.velocity.to_f
        end

        # No events: constant buffers for every output.
        def steady_buffer(count)
          return nil if @later
          @outs[:trigger] = constant_buffer(count, 0.0, :trigger)
          @outs[:velocity] = constant_buffer(count, @velocity_value, :velocity)
          @outs[:choke] = constant_buffer(count, 0.0, :choke)
          constant_buffer(count, level)
        end

        # Fills the gate +buf+ and the other outputs' buffers like Held (gate
        # and velocity) and Impulse (trigger and choke) nodes do.  Returns
        # the gate's uniform value, if any (see Node#render).
        def render(buf, items)
          count = buf.length
          trig = BufferHelper.zero(writable(:trigger, count))
          vel = writable(:velocity, count)
          chk = BufferHelper.zero(writable(:choke, count))

          gate_first = vel_first = nil
          gate_uniform = vel_uniform = true
          quiet_trigger = quiet_choke = true

          fill = ->(from, to) {
            g = level
            v = @velocity_value
            if gate_first.nil?
              gate_first = g
              vel_first = v
            else
              gate_uniform = false if g != gate_first
              vel_uniform = false if v != vel_first
            end
            buf[from...to] = g
            vel[from...to] = v
          }

          start = 0
          give = ->(output, off, v) {
            if output == :trigger
              trig[off] = v if v > trig[off]
              quiet_trigger = false
            else
              chk[off] = v if v > chk[off]
              quiet_choke = false
            end
          }
          first = sample_at(@from, 0)
          each_due(items, first, count) do |off, item|
            if off > start
              fill.(start, off)
              start = off
            end

            if item.nil?
              give.(:trigger, off, @later_value)
              @later = nil
            elsif item.is_a?(MIDI::Source::Chase)
              chase(item.event)
            else
              meet(item, off, first, &give)
            end
          end

          fill.(start, count) if start < count

          fast = Kernels.notes_fast?
          @outs[:trigger] = fast && quiet_trigger ? constant_buffer(count, 0.0, :trigger) : trig
          @outs[:velocity] = fast && vel_uniform && vel_first.is_a?(Float) ? constant_buffer(count, vel_first, :velocity) : vel
          @outs[:choke] = fast && quiet_choke ? constant_buffer(count, 0.0, :choke) : chk

          gate_uniform ? gate_first : nil
        end

        # +items+ in order (each offset and item), with an offset and nil where
        # a note that faded strikes between them.
        def each_due(items, first, count)
          items.each do |off, item|
            # (one due where the next event comes may be let go there)
            d = due(first, off)
            yield d, nil if d
            yield off, item
          end
          d = due(first, count)
          yield d, nil if d
        end

        # The writable buffer of +output+ for rendering.
        def writable(output, count)
          b = @bufs[output]
          b = @bufs[output] = Numo::SFloat.zeros(count) if b.nil? || b.length != count
          b
        end
      end
    end
  end
end
