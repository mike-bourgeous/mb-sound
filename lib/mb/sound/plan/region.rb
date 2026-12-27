module MB
  module Sound
    module Plan
      # A planned part of a graph at run time: its root node (whose #sample
      # runs the region through the Planned hook), the nodes inside it, and
      # the compiled Program.  Each block it reads the boundary inputs
      # through the handles the region's nodes hold, reads the Constants'
      # values, and runs the program (in C, or with the Ruby mirror).
      #
      # Fallbacks: a block whose inputs don't fit the program (a boundary
      # input of another type, a Constant turning complex) runs unfused,
      # replaying the inputs already read (Tee::Branch#replay), and the
      # program is rebuilt for the next block.  A structural change
      # (Plan.changed) rebuilds the whole installation before the next
      # block.
      class Region
        # The node whose output this region computes.
        attr_reader :root

        # Every node computed by the region (the root included).
        attr_reader :members

        # The Installation this region belongs to.
        attr_reader :installation

        # For internal use by Installation#commit: a region found by a
        # build elsewhere joins the live installation.
        attr_writer :installation

        # True while the region's nodes run their own #sample (a fallback
        # or check mode's reference run).
        attr_reader :unfused

        # The compiled program (nil before the region first plays).
        attr_reader :program

        # The event-driven nodes (or feed groups) the compiled program runs
        # per block (nil before it compiles; see EventList).
        attr_reader :feeders

        # The products folded to zero in the program (Op::ZeroFold; see
        # Plan::Fold), after it compiled.
        attr_reader :folds

        # Why the region stopped planning (nil while it plans).
        attr_reader :disabled

        # Blocks run planned and unfused (for stats and specs), counted
        # since the region's root was first planned: a rebuild (see
        # Installation#rebuild) carries the counts of the region it
        # replaces over to the new region with the same root (see
        # #carry_counts), so blocks that ran unfused before a rebuild still
        # count.
        def planned_blocks
          @planned_blocks + @carried_planned
        end

        def unfused_blocks
          @unfused_blocks + @carried_unfused
        end

        # For internal use by Installation: adds +planned+ and +unfused+
        # blocks counted by the regions this one replaces.
        def carry_counts(planned, unfused)
          @carried_planned += planned
          @carried_unfused += unfused
        end

        def initialize(installation, root, members)
          @installation = installation
          @root = root
          @members = []
          @member_set = {}.compare_by_identity
          members.each { |m| add_member(m) }
          @unfused = false
          @program = nil
          @kernel_stateful = nil
          @disabled = nil
          @types = {}
          @planned_blocks = 0
          @unfused_blocks = 0
          @carried_planned = 0
          @carried_unfused = 0
          @out_views = {}

          # Set by #install, #compile, #prepare, and LaneGroup (here so every
          # region has one instance variable layout; see
          # GraphNode::IvarPreset)
          @installed = nil
          @described = nil
          @non_tee = nil
          @boundaries = nil
          @consumers = nil
          @inside_reads = nil # node => [[reader, optional], ...] of the nodes computed inside
          @input_ops = nil
          @replay_views = nil # (see #replay_unfused)
          @param_ops = nil
          @pace = @pace_clock = @pace_read = nil # (see #watch_pace)
          @folds = nil
          @inputs = nil
          @params = nil
          @param_states = nil # (see #gather_params)
          @param_todo = nil
          @settings_seen = nil # (Plan.settings_generation the program holds)
          @ended = nil
          @read = nil
          @want = nil
          @direct = nil
          @direct_stale = false # (see #refresh_direct)
          @holder = nil # (whose list the program has the steps of: held_steps.rb)
          @other = nil
          @by_steps = @on_steps = false # (which program the holder asks for, and which is in)
          @via_shared = nil
          @out_class = nil
          @out = nil
          @out_alt = nil
          @out_views_alt = nil
          @feeders = nil
          @feed_inputs = nil # (see Builder#feed_input)
          @started = nil
          @pads = nil
          @recompile = nil
          @result = nil
          @check_stateful = nil
          @check_before = nil
          @lane_group = nil
          @kept = Plan.kept(root)
          @one = [nil]
          @check_kept = false # (see #prepare)
          @ringing = nil

          # A multi-output root (see MultiDescribable): its other outputs'
          # ops, the last frame its own code computed, and a reused frame
          @multi = root.is_a?(MultiDescribable)
          @extras = nil
          @frame = nil
          @frame_list = nil
        end

        # For internal use by Installation: adds a node to the region.
        def add_member(node)
          return if @member_set.key?(node)

          @members << node
          @member_set[node] = true
        end

        # True if +node+ is computed by this region.
        def member?(node)
          @member_set.key?(node)
        end

        # True while the region is installed on its nodes.
        def installed?
          @installed
        end

        # Hooks the nodes (see Planned).
        def install
          @installed = true
          @check_kept = true
          @members.each do |n|
            if n.equal?(@root)
              n.instance_variable_set(:@plan_region, self)
            else
              n.instance_variable_set(:@plan_member, self)
            end
          end
        end

        # Removes the hooks; the nodes run unfused from the next block.
        def uninstall
          @installed = false
          @members.each do |n|
            n.instance_variable_set(:@plan_region, nil) if n.instance_variable_get(:@plan_region).equal?(self)
            n.instance_variable_set(:@plan_member, nil) if n.instance_variable_get(:@plan_member).equal?(self)
          end
        end

        # Compiles the program now (normally done when the region first
        # plays), returning it, or nil if a node turned out unsupported.
        # +start+ starts the region's tones (as playing them would).
        def compile(start: true)
          return @program if @program

          # (taken first: a setting changed while this compiles is written
          # again before the next block)
          @settings_seen = Plan.settings_generation
          b = Builder.new(method(:resolve))
          @non_tee = []
          @described = {}
          @boundaries = {}
          @consumers = {}
          @inside_reads = {}.compare_by_identity
          @holder&.sources&.each { |x| resolve(b, x, @root, false) } # (its list first, in order)
          if @multi
            outputs = b.describe_outputs(@root)
            output = outputs[0]
          else
            output = b.describe(@root)
          end
          @described[@root] = output
          # Every consumer of an input that isn't a Tee branch at once, so
          # the installation rebuilds once rather than once per consumer
          # (omnibus13: a lane whose envelope inputs' streams ended found
          # its 12 port readers one compile at a time, 72 rebuilds of a
          # whole fm_bass lane set in one buffer, 0.25-0.55 M objects)
          unless @non_tee.empty?
            first, *rest = @non_tee
            raise Unsupported.new(*first) if @holder
            rest.each { |n, why| @installation.unsupported!(n, why) }
            raise Unsupported.new(*first)
          end
          # Sums that ring past an input's end (GraphNode::Mixer without
          # stop_early): a block where a required input ends or gives a
          # short buffer runs unfused, and the sum rebuilds without it
          @ringing = @described.each_key.any? { |n| n.is_a?(GraphNode::Mixer) && !n.stop_early? }
          # The output is computed into the output buffer, so a boundary
          # input or param passed through is copied there
          output = b.copy(output) if output.op.is_a?(Op::Input) || output.op.is_a?(Op::Param)
          # A multi-output root's other outputs are copied out (Op::Output)
          outputs.drop(1).each_with_index { |v, k| b.output(v, k + 1) } if @multi

          @input_ops = b.inputs
          @replay_views = nil
          @param_ops = b.params
          ops, @folds = Fold.zero_products(b.ops)
          Fold.report(@folds)
          @program = Program.new(ops: ops, inputs: b.inputs, params: b.params, output: output, title: Plan.node_label(@root))
          @program = ScaleMatch.pad(@program, @pads) if @pads
          @program.lower if @installation.engine == :c
          @extras = @multi ? @program.ops.grep(Op::Output).sort_by(&:index).freeze : nil
          @frame_list = @multi ? Array.new(@extras.length + 1) : nil
          @inputs = Array.new(@input_ops.length)
          @params = Array.new(@program.param_slots)
          # (the params' C-readable states: a holding knob's or Constant's
          # value is read in C each block, no Ruby call; #gather_params)
          @param_states = @param_ops.map { |op| !op.dst.complex? && op.constant.respond_to?(:plan_param_state) ? op.constant.plan_param_state : nil }
          @param_todo = Numo::Int32.zeros(@param_ops.length)
          watch_pace
          @ended = Array.new(@input_ops.length, false)
          @read = Array.new(@input_ops.length) { [] }
          @want = @input_ops.map { |op| op.dst.complex? ? Numo::SComplex : Numo::SFloat }
          @direct = @input_ops.map { |op| direct_source(op) }
          @via_shared = Array.new(@input_ops.length, false)
          @out_class = output.complex? ? Numo::SComplex : Numo::SFloat
          @out = nil
          @out_views.clear
          @out_alt = nil
          @out_views_alt = nil

          # Event-driven nodes run their per-block Ruby (see EventList),
          # each once, in op order
          @feeders = []
          @program.ops.each do |op|
            f = op.respond_to?(:feeder) ? op.feeder : nil
            @feeders << f if f && @feeders.none? { |x| x.equal?(f) }
          end
          @feeders = Plan.group_feeders(@feeders)
          @feed_inputs = b.feed_inputs.empty? ? nil : b.feed_inputs.freeze

          @started = false
          start_tones if start
          @program

        rescue Unsupported => e
          return @program = nil if @holder # (its holder runs it from Ruby)

          @program = nil
          @kernel_stateful = nil
          @installation.unsupported!(e.node, e.message)
          nil
        end

        # Gains `x * 1` to insert so the program has the shape of other
        # regions it differs from only by gains (a Hash of core op index =>
        # count, or nil; see ScaleMatch and LaneGroups#refresh).
        attr_reader :pads

        # Sets #pads and recompiles now (returning the program, or nil).
        # The region's tones start as usual when it next plays.
        def pad!(pads)
          pads = nil if pads&.empty?
          return @program if pads == @pads && @program

          @pads = pads
          @program = nil
          @kernel_stateful = nil
          @recompile = false
          compile(start: false)
        end

        # Asks for a recompile before the next block (a node's settings
        # changed; see Plan.changed).  Safe to call from another thread.
        def recompile
          @other = nil unless @on_steps # (its steps' settings may be old)
          @recompile = true
        end

        # True if a recompile was asked for and hasn't happened yet.
        def recompile_requested?
          !!@recompile
        end

        # Compiles a region that hasn't played yet ahead of time (from
        # Plan.install, so a live graph's first block doesn't compile;
        # its tones start when it plays).  Returns the program or nil.
        def precompile
          return @program unless @planned_blocks == 0 && @unfused_blocks == 0

          if @recompile
            @recompile = false
            @program = nil
          @kernel_stateful = nil
          end
          compile(start: false)
        end

        # The Plan::LaneGroup running this region's program together with
        # structurally identical regions (e.g. the same region in every lane
        # of a Synth), or nil.
        attr_accessor :lane_group

        # Runs one block (called by the root's Planned hook).
        def sample(count)
          return read(count)&.[](0) if @lane_group || @kept.left? || @kept.pending

          @kept.number = :outside # (a group made later didn't see this read)
          sample_alone(count)
        end

        # Every output's next +count+ samples for a multi-output region (see
        # MultiDescribable; an Array reused each block), or nil once the
        # region's graph ended.
        def sample_outputs(count)
          read(count)
        end

        # Every output's next +count+ samples: what a lane group computed and
        # nobody read yet, then this block's group run, then this region run
        # alone.
        def read(count)
          k = @kept
          told = false
          k.pending[0].finish(k.pending[1]) if k.pending
          # (before the block's number is asked: the root's region, maybe a
          # new one, asks for itself)
          @installation.rebuild if !k.left? && @installation.stale?
          return read_alone(count) unless installed? || k.left?

          if (group = @lane_group)
            block = group.block
            told = block.told?
            group.run(self, count) if !k.left? && block.lead?(k, count)
            k.number = block.current
          else
            k.number = :outside
          end
          out = k.covers?(count) ? k.take(count) : read_past(k, count)
          k.ended = out.nil? || out[0].length < count || (k.ended && !told)
          out
        end

        # #read for more than was kept: what is left, then the rest alone.
        def read_past(k, count)
          return read_alone(count) unless k.left?

          first = k.take(count).map(&:dup)
          rest = read_alone(count - first[0].length)
          rest ? first.each_with_index.map { |b, c| b.concatenate(rest[c]) } : first
        end

        # A block of this region run by itself, every output.
        def read_alone(count)
          # (replaced in this block: its root has another region, or none)
          return block_frame(root_sample(count)) unless installed?

          # Alternate the output buffers, as the readers may share the last
          swap_out! if @lane_group || @multi
          block_frame(sample_alone(count))
        end

        # For internal use: every output's buffer (see #sample_outputs) of
        # the block whose output 0 is +out+, or nil if +out+ is nil.  A
        # block that ran unfused has them in the frame the root computed
        # (#root_sample), a planned one in the program's copies
        # (Op::Output), which an unfused block leaves holding an earlier
        # block, or nothing in a region that never ran planned.  So anyone
        # given just +out+ (a LaneGroup's hand-off keeps only that) gets
        # the other outputs here, not from the copies.
        def block_frame(out)
          frame = @frame
          @frame = nil
          return frame if frame && out && frame[0].equal?(out)
          unless @multi
            return nil if out.nil?

            # (reused: what a reader takes is the buffer in it)
            @one[0] = out
            return @one
          end

          planned_frame(out)
        end

        # Samples the root as unfused code would (or through the plan now
        # installed on it, after a rebuild): its #sample, or for a
        # multi-output root its #plan_frame, keeping the frame for
        # #sample_outputs and returning output 0.
        def root_sample(count)
          return @root.sample(count) unless @multi

          frame = @root.plan_frame(count)
          @frame = frame
          frame && frame[0]
        end

        # Runs one block of this region by itself (see #sample).
        def sample_alone(count)
          n = prepare(count)
          return @result unless n.is_a?(Integer)

          finish(n, count)
        end

        # For internal use by #sample_alone and LaneGroup: everything a
        # block does before the program runs (rebuilds, compiles, fallbacks,
        # reading the boundary inputs, and the feeds).  Returns the sample
        # count to run, or :done with the block's result in #result (an
        # unfused block, a rebuilt installation's output, or nil once the
        # region's graph ended).
        #
        # +in_group+: called by a LaneGroup running the block for its
        # members; returns :skip if the installation rebuilt (the root's new
        # region computes the block when it is asked for).
        def prepare(count, in_group: false)
          # (an unfused block's frame nobody read: a lane that ended)
          @frame = nil

          if @installation.stale?
            @installation.rebuild
            return :skip if in_group

            @result = root_sample(count)
            return :done
          end

          # Changed while a rebuild runs elsewhere (see Installation#stale?)
          if @installation.held?(self)
            @result = run_unfused(count)
            return :done
          end

          if @disabled || count <= 0
            @result = run_unfused(count)
            return :done
          end

          # A member that was a root when its block was computed, and still
          # has it: the nodes run themselves and that one gives what it has
          if @check_kept
            @check_kept = false
            if @members.any? { |m| kept_inside?(m) }
              @check_kept = true
              @result = run_unfused(count)
              return :done
            end
          end

          if @recompile
            @recompile = false
            use_steps(false) if @on_steps
            @program = nil
          @kernel_stateful = nil
          end
          use_steps(@by_steps) unless @by_steps == @on_steps

          unless @program || compile
            @result = @installation.stale? ? root_sample(count) : run_unfused(count)
            return :done
          end
          start_tones unless @started
          refresh_settings unless @settings_seen == Plan.settings_generation

          # A feeder whose stream is over may start ending (returning nil)
          # in an order that depends on the graph: run this block unfused
          # and replan with it as a boundary (see EventList)
          feeders = @feeders
          unless feeders.empty?
            finished = false
            k = 0
            while k < feeders.length
              f = feeders[k]
              k += 1
              next unless f.plan_finished?(count)

              if @holder
                # (an end is the holder's own to handle, from Ruby)
                drop_steps
                return prepare(count, in_group: in_group)
              end

              # Every feeder finished in this block leaves at once, in one
              # rebuild (render-rebuild-1: the four envelopes of an fm_bass
              # lane, on one stream, were found one per block, each block
              # unfused and each a rebuild of the lane)
              finished = true
              (f.respond_to?(:plan_nodes) ? f.plan_nodes : [f]).each { |x|
                @installation.exclude(x, 'its event stream is over', until_restart: true)
                # Nodes reading it directly (not through a Tee) leave
                # with it, in the same rebuild (omnibus13: an
                # EnvelopeInputs' three Ports, found one region compile
                # at a time, rebuilt fm_bass's lanes 24-78 times in one
                # buffer)
                x.plan_direct_readers.each { |r| @installation.exclude(r, 'reads a node whose event stream is over', until_restart: true) } if x.respond_to?(:plan_direct_readers)
              }
            end
            if finished
              # Their streams' nodes in other regions leave too: this block
              # runs unfused, and its nodes read theirs through Tees before
              # those regions run (an unseen reader otherwise; SessionFuzz
              # seed 370295: a synth lane's GM time controllers, fused with
              # another lane after an unmute restarted the stream)
              @installation.exclude_streams(feeders, 'its event stream is over')
              @result = run_unfused(count)
              return :done
            end
          end

          if @installation.check
            @check_stateful = @members.select { |m| m.respond_to?(:plan_snapshot) }
            @check_before = @check_stateful.map(&:plan_snapshot)
          end

          gathered = gather(count)
          if @holder && !gathered.is_a?(Integer)
            # (this block from Ruby, on the inputs already read, and those to come)
            @result = replay_unfused(count)
            drop_steps
            return :done
          end
          if gathered.equal?(:ended)
            tails = @members.select { |m| m.respond_to?(:plan_tail?) && m.plan_tail? }
            unless tails.empty?
              # Nodes holding delayed samples (a lookahead compressor) flush
              # them after their input ends: this block runs unfused on the
              # inputs already read, and those nodes stay unfused while
              # they flush
              tails.each { |m| @installation.exclude(m, 'flushing its delayed tail after its input ended') }
              @result = replay_unfused(count)
              return :done
            end

            # Spies see the end as the nodes' own #sample shows it (nil)
            @program.taps.each { |t| t.deliver(nil) } unless @installation.check
            @result = nil
            return :done
          end
          if gathered.equal?(:mismatch) || gathered.equal?(:short)
            @result = replay_unfused(count)
            return :done
          end

          give_feed_inputs if @feed_inputs

          k = 0
          while k < feeders.length
            feeders[k].plan_feed(count)
            k += 1
          end

          gathered
        end

        # Takes the nodes' changed settings into the compiled program (see
        # Plan.settings_changed!): the numbers its ops pass to C, and the
        # knobs its params read (a reader bound to another).
        def refresh_settings
          @settings_seen = Plan.settings_generation
          @program.refresh_settings
          i = 0
          while i < @param_ops.length
            c = @param_ops[i].constant
            @param_states[i] = c.plan_param_state if !@param_ops[i].dst.complex? && c.respond_to?(:plan_param_state)
            i += 1
          end
        end
        private :refresh_settings

        # Containers keep what moves a knob by frame (Knob::ByFrame), so its
        # readers know how far they have read.  C reads a knob that holds
        # without them, which is right while the region plays the frames of
        # each block; one that a resampler reads ahead (`.oversample`, some 3
        # ms), or `.with_buffer`, takes more.  Its readers are told once by how
        # much, and asked in Ruby from then on (#keep_pace), as without a plan.
        # Else a cable that landed on such a knob later came 3 ms off.
        def watch_pace
          @pace = nil
          return unless Session::Container::Run.enabled

          readers = @param_ops.flat_map { |op| op.constant.respond_to?(:knob_readers) ? op.constant.knob_readers : [] }
          return if readers.empty? || readers.any?(&:reads_ahead?)

          @pace = readers
          @pace_clock = nil # (the Session's frame at the block being read)
          @pace_read = 0    # (the knob's frames asked for since)
        end
        private :watch_pace

        # Notes that the region asks for +count+ samples (see #watch_pace).
        def keep_pace(count)
          first = @pace[0]
          clock = first.knob.clock_frame or return
          unless clock == @pace_clock
            over = @pace_clock ? @pace_read - (clock - @pace_clock) : 0
            if over > 0
              @pace.each { |r| r.read_ahead!(@pace_clock, clock + over) }
              @pace = nil
              @param_ops.each_with_index { |op, i| @param_states[i] = nil if op.constant.respond_to?(:knob_readers) }
              return
            end
            @pace_clock = clock
            @pace_read = 0
          end
          @pace_read += first.knob_frames(count)
        end
        private :keep_pace

        # The result of a block #prepare finished (see there).
        attr_reader :result

        # For internal use by #sample_alone and LaneGroup: runs the program
        # for +n+ samples of a +count+-sample block that #prepare made ready
        # (or, with +planned+, takes the output a LaneGroup computed into
        # #out_view), checking it in check mode.  Returns the output.
        def finish(n, count, planned = nil)
          if @installation.check
            stateful = @check_stateful
            before = @check_before
            @check_stateful = @check_before = nil
            return check_block(n, count, stateful, before, planned)
          end

          @planned_blocks += 1
          out = planned || execute(n)
          taps = @program.taps
          unless taps.empty?
            k = 0
            while k < taps.length
              taps[k].deliver(n)
              k += 1
            end
          end
          out
        end

        # For internal use by LaneGroup: the boundary input buffers and
        # params of the gathered block, as FastPlan.run takes them.
        attr_reader :inputs, :params

        # Called by a node inside this region that was read from outside
        # the plan (a reader the region finder didn't see, e.g. a Tee made
        # outside every installed graph): the installation rebuilds with
        # that node as a boundary.  The read itself runs unfused, so this
        # one block may hear the node advance twice.
        def foreign_read(node)
          @installation.foreign_read(node)
        end

        # The listing of the compiled program (compiling it if needed).
        def to_s
          compile
          @program ? @program.to_s : "Region #{Plan.node_label(@root)} (not compiled: #{@disabled})"
        end

        # Stops planning this region (its nodes run unfused from now on).
        def disable(why)
          @disabled = why
          @installation.shared&.guard!
          @installation.touch
        end

        private

        # The frame of a planned block whose program
        # output is +out+ (see #block_frame).
        def planned_frame(out)
          return nil if out.nil?

          list = @frame_list
          list[0] = out
          n = out.length
          k = 0
          while k < @extras.length
            list[k + 1] = @extras[k].view(n)
            k += 1
          end
          list
        end

        # Hands each node that reads a boundary input in its feed
        # (Builder#feed_input) the block's buffer and, while it holds, its
        # number (the double Region#gather passes held operands), before
        # the feeds run.
        def give_feed_inputs
          inputs = @inputs
          params = @params
          list = @feed_inputs
          k = 0
          while k < list.length
            node, op = list[k]
            node.plan_feed_input(op.source, inputs[op.index], op.held? ? params[op.held_index] : nil)
            k += 1
          end
        end

        # Called (Installation#branch_added) when Tee +node+, or the
        # source of a Tee, gained a branch: an input read directly (its
        # source sampled, the Tee skipped: #direct_source) whose Tee now
        # has a reader outside this region goes back to reading its branch,
        # so the Tee samples the source once for both (before, the source
        # ran twice a block until a rebuild; found by the adversarial
        # review of knobs fixes 3).  No rebuild, no compile.  The reads
        # change at the start of the region's next block (#gather), on the
        # thread that renders: a change from another thread in the middle
        # of a block left the unfused replay of the inputs already read
        # (#replay_unfused) without the read of a direct source, so the
        # other branches sampled it again through the Tee (the round's
        # second review, finding 12).
        def refresh_direct(node)
          d = @direct or return
          src = node.is_a?(GraphNode::Tee) ? node.sources[:input] : node
          return unless d.any? { |x| x && (x.equal?(src) || x.equal?(node)) }

          @direct_stale = true
          nil
        end
        public :refresh_direct

        # True if a boundary input of this region's program reads a branch
        # of +tee+ (see Installation#inputs_replaced).
        def reads_tee?(tee)
          ops = @input_ops or return false
          ops.any? { |op| op.handles.any? { |h| h.is_a?(GraphNode::Tee::Branch) && h.owner_tee.equal?(tee) } }
        end
        public :reads_tee?

        # True if a boundary input of this region's program reads +handle+
        # (a Tee branch; see GraphNode::Knob::MemberCable::Retiring).
        def reads_handle?(handle)
          ops = @input_ops or return false
          ops.any? { |op| op.handles.any? { |h| h.equal?(handle) } }
        end
        public :reads_handle?

        # The node a region may read directly for boundary input +op+:
        # its handles are every branch of one Tee on that node (so nothing
        # else reads the Tee; unread branches don't count, see
        # Installation#live_branches), else nil.
        def direct_source(op)
          tees = op.handles.map { |h| h.is_a?(GraphNode::Tee::Branch) ? h.owner_tee : nil }.uniq
          return nil unless tees.length == 1 && tees[0]
          return nil if op.handles.any?(&:resampled?) # (a resampler stands between)

          tee = tees[0]
          src = tee.sources[:input]
          return nil if src.is_a?(GraphNode::Tee::Branch) || !src.equal?(op.source)
          live = @installation.live_branches(tee)
          return nil unless live.length == op.handles.length && live.all? { |b| op.handles.any? { |h| h.equal?(b) } }

          src
        end

        # Starts the region's tones as their first #sample would.
        def start_tones
          @program.tones.each { |op| op.tone.plan_start }
          @started = true
        end

        # Builder resolver: describes members inside the plan, reads
        # everything else as boundary inputs.
        def resolve(b, handle, consumer, force_boundary, optional = false)
          node = Plan.origin(handle)
          node = @holder.node_here(node) if @holder
          if !force_boundary && @member_set.key?(node) && !node.equal?(@root)
            v = @described[node]
            unless v
              v = b.describe(node)
              @described[node] = v
              b.tap_value(v, node) if Plan.tapped?(node)
            end
            (@inside_reads[node] ||= []) << [consumer, optional]
            return v
          end

          key = [node, optional]
          op = @boundaries[key]
          if op
            op.handles << handle unless op.handles.any? { |h| h.equal?(handle) }
            @consumers[op] << consumer unless @consumers[op].any? { |c| c.equal?(consumer) }
            return op.dst
          end

          unless handle.is_a?(GraphNode::Tee::Branch)
            # (noted, and read as a boundary so the description goes on;
            # see #compile)
            why = "an input that isn't a Tee branch (#{Plan.node_label(node)})"
            @non_tee << [consumer, why] unless @non_tee.any? { |c, _| c.equal?(consumer) }
          end

          type = @types[node] || Plan.output_type(node)
          reason = @installation.boundary_reason(node, force_boundary)
          v = b.input(type, source: node, handles: [handle], reason: reason, optional: optional)
          @boundaries[key] = v.op
          @consumers[v.op] = [consumer]
          v
        end

        # The nodes of the region that end with required input +op+ below a
        # parameter that then holds its last value (EndedInputs), so that the
        # region plays on: `lp4(lfo.until(1).at(300..3000))`.  Left out of the
        # plan, each is an optional input that ended.  Nil if the end reaches
        # the region's root.
        def held_where(op)
          held = nil
          queue = @consumers[op].dup
          seen = {}.compare_by_identity
          while (n = queue.pop)
            next if seen[n]
            return nil if n.equal?(@root)

            seen[n] = true
            reads = @inside_reads[n] or return nil
            reads.each do |consumer, optional|
              if optional && consumer.is_a?(EndedInputs)
                (held ||= []) << n
              else
                queue << consumer
              end
            end
          end
          held&.uniq(&:__id__)
        end

        # Reads every boundary input and Constant for one block.  Returns
        # the sample count to run, :ended if a required input ended, :mismatch if a
        # buffer doesn't fit the program, or :short if an input gave a short
        # buffer (the block runs unfused).
        def gather(count)
          if @direct_stale
            # (see #refresh_direct)
            @direct_stale = false
            @direct = @input_ops.map { |op| direct_source(op) }
          end
          min = count
          ended = false
          mismatch = false
          inputs = @inputs
          ops = @input_ops
          params = @params
          shared = @installation.shared
          shared = nil unless shared&.active?

          i = 0
          while i < ops.length
            op = ops[i]
            read = @read[i]
            read.clear
            if @ended[i]
              inputs[i] = nil
              i += 1
              next
            end

            handles = op.handles
            if shared && shared.fetch(op.source)
              # Read once for every installation sharing it (a Synth's
              # lanes; see SharedInputs)
              buf = shared.read(op.source, op.handles, count)
              read << buf
              @via_shared[i] = true
            elsif (direct = @direct[i])
              # Every branch of the source's Tee is ours: read the source
              # itself (the Tee is skipped like a fused node's)
              buf = direct.sample(count)
              read << buf
              @via_shared[i] = false
            else
              @via_shared[i] = false
              buf = handles[0].sample(count)
              read << buf
              j = 1
              while j < handles.length
                read << handles[j].sample(count)
                j += 1
              end
            end

            # (a knob's or Constant's number while it held for the block,
            # for operands that take one: Op::Input#held?, read right after
            # the buffer, as Held.exact_value reads it unplanned; a Tee
            # branch gives nil unless it read in lockstep)
            if op.held?
              held = if @via_shared[i]
                       @installation.shared.held(op.source)
                     else
                       (@direct[i] ? op.source : handles[0]).held_value
                     end
              params[op.held_index] = buf && buf.length >= count ? held : nil
            end

            if buf.nil? || buf.empty?
              inputs[i] = nil
              if op.optional
                # (one that a node has as ended is read on: it may come back)
                @ended[i] = op.ended_for.empty?
                @consumers[op].each do |c|
                  next if op.ended_for.any? { |n| n.equal?(c) }

                  # A consumer may ask for the block to run unfused (it reads
                  # the ended input itself; see Envelope#plan_input_ended)
                  if c.respond_to?(:plan_input_ended) && c.plan_input_ended(op.source) == :replay
                    mismatch = true
                  end
                end
              elsif (held = held_where(op))
                held.each { |n| @installation.exclude(n, 'an input of it ended') }
                # (as reading its end through the Tee does, for several readers)
                tee = handles[0].owner_tee if handles[0].is_a?(GraphNode::Tee::Branch)
                tee.end_branches if tee && tee.branches.length > 1
                mismatch = true
              else
                ended = true
              end
            else
              unless op.ended_for.empty?
                op.ended_for.each { |n| n.plan_input_back(op.source) }
                mismatch = true
              end
              unless buf.class == @want[i]
                if buf.is_a?(Numo::SFloat) || buf.is_a?(Numo::SComplex)
                  @types[op.source] = buf.is_a?(Numo::SComplex) ? :complex : :real
                else
                  # Double precision inputs make the nodes compute in double
                  disable("a #{buf.class.name} input from #{Plan.node_label(op.source)}")
                end
                mismatch = true
              end
              buf = buf.dup unless buf.contiguous?
              if buf.length < count && op.optional && @consumers[op].any? { |c| c.respond_to?(:plan_pads_inputs?) && c.plan_pads_inputs? }
                # A consumer that pads short inputs (Envelope) runs this
                # block itself
                mismatch = true
              end
              min = buf.length if buf.length < min
              inputs[i] = buf
            end

            i += 1
          end

          # In a region with a sum that rings, an input's end may end only
          # part of the sum: the block runs unfused, where the sum pads the
          # ended input and drops it (see GraphNode::Mixer#sample_ended)
          return :short if ended && @ringing
          return :ended if ended

          if mismatch
            @program = nil
          @kernel_stateful = nil
            return :mismatch
          end

          # A short input (one ending in this block): the block runs
          # unfused, as the graph would run it (arithmetic samples its other
          # inputs for the whole block and cuts the result), so the nodes
          # keep the states the unfused graph gives them.  fixes-13 did this
          # for Notes envelopes and note nodes ending their graphs on their
          # grids (a planned tone ran only up to the end, and check mode
          # found its phase different); omnibus12 for every input (the
          # graph sweep's `noise * sig.until(t).sounding`: the noise tone
          # advanced only up to the Sounding's end when planned)
          return :short if min < count

          pops = @param_ops
          # (holding knobs and Constants in C, live-params-4; the rest, and
          # anything moving, through #plan_param)
          todo = @param_todo
          keep_pace(count) if @pace
          n = gather_params(@param_states, params, todo)
          j = 0
          while j < n
            k = todo[j]
            op = pops[k]
            c = op.constant
            if c.plan_complex? && !op.dst.complex?
              @program = nil
          @kernel_stateful = nil
              return :mismatch
            end
            params[k] = c.plan_param(count) # as its readers would sample it
            j += 1
          end

          min
        end

        public

        # The :plan_params kernel (FastPlan.gather_params, or this mirror):
        # each held state's value into +params+, the other params' indices
        # into +todo+; returns how many went into +todo+.
        def gather_params_ruby(states, params, todo)
          n = 0
          k = 0
          while k < states.length
            st = states[k]
            if st.is_a?(Numo::DFloat) && st[0] == 1
              params[k] = st[1]
            else
              todo[n] = k
              n += 1
            end
            k += 1
          end
          n
        end

        def gather_params_c(states, params, todo)
          MB::Sound::FastPlan.gather_params(states, params, todo)
        end

        private

        public

        # Runs the program on gathered inputs for +n+ samples (for internal
        # use by LaneGroup too).
        def execute(n)
          taps = @program.taps
          k = 0
          while k < taps.length
            taps[k].reserve(n)
            k += 1
          end

          run_program(n)
        end

        # The program in C (FastPlan.run) for +n+ samples into #out_view;
        # #run_program is the :plan kernel (C, or #run_program_ruby, its
        # Ruby mirror; see MB::Sound::Kernels).
        def run_program_c(n)
          @program.run_c(n, @inputs, @params, out_view(n))
        end

        # The Ruby mirror of #run_program_c (each op's #run_ruby).
        def run_program_ruby(n)
          result = @program.run_ruby(n, @inputs, @params)
          out = out_view(n)
          out[true] = result
          out
        end

        # The :plan kernel's check tolerance: its program's
        # (Program#mirror_tolerance: what its ops' mirrors may differ by).
        def kernel_tolerance
          @program ? @program.mirror_tolerance : 0
        end

        # The region's node states, for the :plan kernel's check mode.
        def kernel_state
          @kernel_stateful ||= @members.select { |m| m.respond_to?(:plan_snapshot) }
          @kernel_stateful.map(&:plan_snapshot)
        end

        # Restores #kernel_state.
        def restore_kernel_state(states)
          @kernel_stateful.each_with_index { |m, i| m.plan_restore(states[i]) }
        end

        # The output buffer's first +n+ samples (a view reused while +n+
        # stays the same).
        def out_view(n)
          if @out.nil? || @out.length < n
            @out = @out_class.zeros(n)
            @out_views.clear
          end
          @out_views[n] ||= @out[0...n]
        end

        # For internal use by LaneGroup: switches to the other of two output
        # buffers.  A group computes every member when any member is read,
        # so a member's next block is written before the member's own
        # readers (a Tee sharing its last buffer as a frozen frame) have
        # asked for it; with two buffers the block they hold stays intact
        # until they read again.
        def swap_out!
          @out, @out_alt = @out_alt, @out
          @out_views, @out_views_alt = (@out_views_alt || {}), @out_views
          self
        end

        private

        # Runs the region's nodes themselves for this block, replaying the
        # boundary inputs the region already read.
        def replay_unfused(count)
          @input_ops.each_with_index do |op, i|
            read = @read[i]
            next if read.empty?

            if @direct[i] || @via_shared[i]
              # One read of the source for every branch, shared read-only
              # as the Tee would share it
              buf = read[0]
              buf = ((@replay_views ||= {}.compare_by_identity)[op] ||= GraphNode::FrozenView.new).of(buf) if buf && !buf.frozen? && op.handles.length > 1
              buf = GraphNode::Tee::Branch::ENDED if buf.nil?
              op.handles.each { |h| h.replay = buf }
            else
              op.handles.each_with_index do |h, j|
                h.replay = read[j].nil? ? GraphNode::Tee::Branch::ENDED : read[j] if j < read.length
              end
            end
            # (a held input's number as gathered, so the nodes read it as
            # the program did: Op::Input#held?)
            if op.held?
              held = @params[op.held_index] || false
              op.handles.each { |h| h.replay_held = held if h.respond_to?(:replay_held=) }
            end
          end
          run_unfused(count, replaying: true)
        ensure
          @input_ops&.each { |op| op.handles.each { |h| h.replay = nil; h.replay_held = nil if h.respond_to?(:replay_held=) } }
        end

        # Runs the region's nodes themselves for this block (see
        # #replay_unfused; without +replaying+, inputs shared with other
        # installations are put on every branch first, see
        # SharedInputs#guard!).
        def run_unfused(count, replaying: false)
          unless replaying
            # (shared inputs this block hasn't sampled yet: their branches)
            if (shared = @installation.shared)&.active?
              @input_ops&.each { |op| shared.fetch(op.source) }
              shared.guard!
            end
          end
          @unfused_blocks += 1
          @unfused = true
          @members.each { |m| m.instance_variable_set(:@plan_bypass, true) unless @check_kept && kept_inside?(m) }
          root_sample(count)
        ensure
          @unfused = false
          @members.each { |m| m.instance_variable_set(:@plan_bypass, false) }
        end

        # True if member +node+, not the root, has samples a lane group
        # computed while it was one.
        def kept_inside?(node)
          !node.equal?(@root) && !!node.instance_variable_get(:@plan_kept)&.left?
        end

        # Check mode's comparison of a planned block with the unfused
        # +reference+: nil if they match, else what differs.
        def compare_block(planned, reference)
          if reference.length != planned.length
            return "lengths differ (planned #{planned.length}, unfused #{reference.length})"
          end

          diff = (Numo::DComplex.cast(planned) - Numo::DComplex.cast(reference)).abs
          nan_ok = planned.isnan.eq(reference.isnan).all?
          finite = diff[~(diff.isnan)]
          worst = finite.empty? ? 0.0 : finite.max # (every sample NaN on one side only: nan_ok reports it)
          # Every op is bit-exact with its node (since fast-sine-1)
          return nil if nan_ok && worst == 0

          idx = diff.isnan.where.to_a.first || diff.max_index
          "samples differ by up to #{worst} (first at #{idx}: planned #{planned[idx]}, unfused #{reference[idx]})"
        end

        # Check mode: runs the block planned, then unfused from the same
        # state with the same inputs, and compares the samples and the
        # nodes' states.  Returns the unfused samples.
        def check_block(n, count, stateful, before, planned = nil)
          planned ||= execute(n)
          planned = planned.dup
          planned_states = stateful.map(&:plan_snapshot)

          stateful.each_with_index { |m, i| m.plan_restore(before[i]) }
          reference = replay_unfused(count)
          @unfused_blocks -= 1
          @planned_blocks += 1

          problem = nil
          if reference.nil?
            problem = 'the unfused graph ended'
          else
            problem = compare_block(planned, reference)
          end

          if problem.nil? && @multi
            # The other outputs, against the frame the root computed
            frame = @frame
            @extras.each do |op|
              ref = frame && frame[op.index]
              problem = ref.nil? ? "output #{op.index} ended unfused" : compare_block(op.view(planned.length), ref)
              if problem
                problem = "output #{op.index}: #{problem}"
                break
              end
            end
          end

          after = stateful.map(&:plan_snapshot)
          if problem.nil?
            stateful.each_with_index do |m, i|
              next if after[i] == planned_states[i]
              detail = planned_states[i].is_a?(Snapshot) && after[i].is_a?(Snapshot) ? planned_states[i].diff(after[i]) : "planned #{planned_states[i].inspect[0, 300]}, unfused #{after[i].inspect[0, 300]}"
              problem = "the state of #{Plan.node_label(m)} differs: #{detail}"
              break
            end
          end

          if problem
            message = "Plan check failed for #{Plan.node_label(@root)}: #{problem}\n#{@program}"
            raise CheckFailed, message if @installation.check == :raise

            warn "#{message}\nRunning this region unfused from now on."
            disable(problem)
          end

          reference
        end
      end

      Kernels.register :plan_params, on: Region, as: :gather_params, c: :gather_params_c, ruby: :gather_params_ruby,
        covers: %w[FastPlan.gather_params], about: "a region's held knob and Constant params for a block, read without a Ruby call"
      Kernels.register :plan, on: Region, as: :run_program, c: :run_program_c, ruby: :run_program_ruby,
        state: %i[kernel_state restore_kernel_state], tolerance: :kernel_tolerance, covers: %w[FastPlan.run], about: "a fused region's op list (Plan::Program)"
    end
  end
end
