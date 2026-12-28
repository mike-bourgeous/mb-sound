require_relative 'fast_plan'
MB::Sound::StaleExtension.guard(MB::Sound::FastPlan) if defined?(MB::Sound::StaleExtension) # (a stale build: a clear load error)

module MB
  module Sound
    # The plan layer: fused execution of graph regions (optimizer stage 4,
    # phase 1).  A region is a connected part of a GraphNode graph whose
    # nodes can describe their per-sample work as ops (Multipliers, Mixers,
    # Constants, ComplexNode parts, GraphNode / and **, and Tones on the
    # naive and band-limited kernels, with frequency and phase modulation,
    # width, gain, and reset inputs).  Instead of one Ruby #sample call per
    # node and per Tee branch, a region runs as one op list in C
    # (MB::Sound::FastPlan), reading its boundary inputs (envelopes, MIDI
    # nodes, filters, anything without ops) through the handles its nodes
    # already hold.
    #
    # It is an as-if transformation: the same samples (every op is
    # bit-exact with its node; see Op), the user's graph untouched (plans
    # reference nodes and never rewire them; names, drawings, #sources, and
    # find_by_name see the original graph), and node state in the nodes
    # (Tone::State's Arrays are the registers' state), so a plan can be
    # dropped at any block boundary and the graph continues unfused.
    #
    # == Automatic plans
    #
    # Session#add and Synth (each lane) install plans on what they play
    # (Plan.install); nothing else changes.  Plans compile when their region
    # first plays, and rebuild after a structural change to a node they
    # cover (Plan.changed: Multiplier#add, Mixer#[]=, a new Tee branch, a
    # spy, ...).  A spied node (GraphNode#spy) stays fused: the region taps
    # its value (Op::Tap) and calls its spies after each block.  A node
    # marked with Plan.observe (e.g. a per-node profiler wrapping #sample)
    # becomes a region boundary, computed by its own #sample.
    #
    # Settings (environment variables, read at load; also writable):
    # - MB_SOUND_PLAN=0 turns plans off (Plan.enabled = false).  Programs
    #   run in C or with their Ruby mirrors as MB::Sound::Kernels chooses
    #   (the :plan and :plan_lanes kernels, group :fast_plan;
    #   MB_SOUND_KERNELS=fast_plan=ruby for debugging).
    # - MB_SOUND_PLAN_CHECK=1 (or raise / warn) runs every planned block
    #   both ways, planned and unfused (Plan.check = :raise or :warn), and
    #   compares samples and oscillator states: :raise in scripts and specs,
    #   :warn (and the region stops planning) in bin/sound.rb.
    #
    # == The node protocol
    #
    # A node takes part by including Plan::Describable and defining
    #
    # - #plan_describe(p): its per-sample work as ops, in a small DSL (see
    #   Builder): p[input] gives an input's Value (described in the same
    #   plan if the region owns that node, else a boundary input), and
    #   Values combine with Ruby operators:
    #
    #       # Multiplier: the constant times each input, in order
    #       def plan_describe(p)
    #         @multiplicands.keys.reduce(p.const(@constant, complex: plan_complex?)) { |product, m| product * p[m] }
    #       end
    #
    #       # Tone: one oscillator op on the Tone's own state
    #       p.tone(self, frequency: p[@frequency], phase_mod: p[@phase_mod || 0], reset: p.boundary(@reset, optional: true), ...)
    #
    # - #plan_inputs: the handles #plan_describe reads (for the region
    #   finder), and #plan_unsupported_reason: nil if the node's current
    #   settings can be described, else why not (listed by Plan.explain).
    # - #plan_snapshot / #plan_restore for state the check mode compares
    #   (Tone: its State; Constant: its change queue).
    #
    # Specs (spec/lib/mb/sound/plan/) run each node's ops in C and with the
    # Ruby mirror against the node's own #sample, sample for sample, over
    # block sizes from 1 to 800, parameter changes, and resets.
    #
    # == Feedback loops (later)
    #
    # The executor runs ops a block at a time.  Feedback regions (the
    # loop-region API sketched in proposals/feedback_loops.md:
    # `sig.delay(t, feedback: g) { |fb| ... }`, `sig.feedback { |fb, input| ... }`)
    # will add a per-sample mode: a Program flagged as a loop, whose ops
    # run in one per-sample loop (each op as a scalar step), with state
    # slots for one-sample histories (Value of the previous sample, a
    # delay line's ring) and a latency per op (Op#latency, 0 for every P1
    # op; a softclip's half sample, a delay's length) summed around the
    # loop.  The pieces are in place: ops are Ruby objects with explicit
    # operands, the C executor dispatches on opcodes over a register file,
    # and node state is already explicit (Tone::State).  See the design
    # notes in design/notes/plan_layer.md.
    module Plan
      # Raised by #plan_describe (or ops) for settings a plan can't run;
      # the region finder treats the node as a boundary.
      class Unsupported < StandardError
        attr_reader :node

        # +label: false+ leaves the node's label out of the message (for
        # messages that name the DSL method instead).
        def initialize(node, why, label: true)
          @node = node
          super(label ? "#{Plan.node_label(node)}: #{why}" : why)
        end
      end

      # Raised in check mode (Plan.check = :raise) when a planned block
      # differs from the unfused graph.
      class CheckFailed < RuntimeError; end

      @settings_generation = 0

      class << self
        # Whether Plan.install builds plans (MB_SOUND_PLAN=0 turns it off).
        attr_accessor :enabled

        # nil, :raise, or :warn: whether to check every planned block
        # against the unfused graph (see the module description).
        attr_accessor :check

        # MB::Sound.precision (see MB::Sound::Precision), which plans read
        # when a region compiles: at :fast (the default) naive real sines,
        # note frequencies, and powers of a Constant base use the same fast
        # math as the unfused kernels (so planned == unplanned); at :exact,
        # libm in both.
        def precision
          MB::Sound::Precision.precision
        end

        # Sets MB::Sound.precision (both paths).
        def precision=(value)
          MB::Sound::Precision.precision = value
        end

        # Where rebuilds happen (see Rebuild): +:auto+ (default) defers them
        # on a realtime Session's render thread and rebuilds at once
        # everywhere else (offline renders, specs, graphs sampled directly);
        # +:inline+ always rebuilds at once; +:background+ defers them in
        # every Session render (offline ones too: the build thread runs
        # while the render waits for it, so where rebuilds land depends on
        # timing; the samples don't); +:next_span+ defers them in every
        # Session render to the start of its next span (deterministic).
        # MB_SOUND_PLAN_REBUILDS sets it.
        attr_reader :rebuilds

        def rebuilds=(mode)
          mode = mode.to_sym
          raise ArgumentError, "Unknown Plan.rebuilds mode #{mode.inspect} (:auto, :inline, :background, :next_span)" unless %i[auto inline background next_span].include?(mode)

          @rebuilds = mode
        end

        # The Deferral of the Session rendering on this thread, if it defers
        # rebuilds (see Plan.rebuilds), else nil.
        def deferral
          Thread.current[:mb_sound_plan_deferral]
        end

        # Runs the block with +deferral+ as Plan.deferral on this thread.
        def with_deferral(deferral, &block)
          Internal.with_local(:mb_sound_plan_deferral, deferral, &block)
        end

        # Whether structurally identical regions (e.g. a Synth's lanes) run
        # together in LaneGroups (default true; MB_SOUND_PLAN_LANES=0 turns
        # it off).
        attr_accessor :lanes

        # The fewest graph nodes a region must cover to be planned
        # (single-node regions gain nothing).
        attr_accessor :min_nodes

        # Whether folding 0 * x to 0 (Plan::Fold) warns, once per kind of
        # node (default true; MB_SOUND_PLAN_FOLD_WARN=0 turns it off): true
        # warns about zeros the patch derived, :all
        # (MB_SOUND_PLAN_FOLD_WARN=all) also about zeros written as numbers
        # (Fold.report).
        attr_accessor :fold_warnings

        # Counts the changes of settings plans hold as numbers (see
        # .settings_changed!).
        attr_reader :settings_generation

        # A node's setting that its plan op passes to C as a number
        # (Op::Base#live_settings), or the knob a plan param reads, changed:
        # every region writes them again at the start of its next block,
        # with no compile and no rebuild (live knobs M5).  Called on the
        # thread that renders, between blocks, or before the nodes play.
        def settings_changed!
          @settings_generation += 1
        end

        # Labels a node for listings and messages: its name or class and id.
        def node_label(node)
          return node.to_s if node.is_a?(Numeric)
          return node.graph_node_name if node.respond_to?(:named?) && node.named?

          "#{class_label(node)}/#{node.__id__}"
        end

        # A node's class name without MB::Sound:: (or its superclass's for
        # anonymous classes).
        def class_label(node)
          cls = node.class
          cls = cls.superclass while cls.name.nil? && cls.superclass
          cls.name.to_s.sub('MB::Sound::', '')
        end

        # Installs plans on the graphs feeding +outputs+ (GraphNodes,
        # bundles, or Arrays of them): finds the regions, hooks their root
        # nodes, groups regions of the same shape (LaneGroups, with +lanes+;
        # a Synth passes false and groups its lanes' regions together), and
        # returns the Installation (nil when plans are off or nothing could
        # be planned).  +unread+ is a predicate for Tee branches that nothing
        # reads (see Installation#live_branches), +leaves+ nodes whose
        # sources the layout leaves alone, and +transient+ makes a plan
        # that other installations take its nodes from (see
        # Installation#transient).
        def install(*outputs, check: self.check, lanes: self.lanes, unread: nil, leaves: nil, transient: false)
          return nil unless enabled

          inst = Installation.new(outputs.flatten.flat_map { |o| o.respond_to?(:outputs) ? o.outputs.to_a : [o] }, engine: engine, check: check, unread: unread, leaves: leaves)
          inst.transient = transient
          inst.lane = !lanes
          inst.build
          inst.precompile
          return (inst.uninstall; nil) if inst.regions.empty?

          inst.lane_groups = LaneGroups.new([inst], roots_only: true) if lanes
          inst
        end

        # Called by nodes (and Tees) after a change: a structural change
        # (inputs added or removed, spies, configuration) makes the
        # installations covering +node+ rebuild their plans before their
        # next block; a settings change (+structure: false+: a sample rate,
        # a Multiplier's constant, a Mixer gain) only recompiles the region
        # computing +node+.  +structure: :follow+ says that an input of
        # +node+ changed to a node its old input now passes on
        # (Knob::Reader#follow!: a live member cable, live knobs M4), so the
        # region's program stays right until the rebuild lands: it keeps
        # running, fused, and only that region rebuilds, off the render
        # thread where one renders; and only +node+'s own #sources changed,
        # so Session::Strip's node sets follow it edge by edge
        # (GraphNode.structure_changed's +only+).  +structure: :ended+ says only that +node+
        # stopped reading inputs that ended (a ringing sum dropping a
        # summand, an envelope's ended parameter): installations rebuild
        # only the region computing +node+ (see Installation#inputs_ended).
        # +structure: :branch+ says that Tee +node+ (or a Tee's source)
        # gained a branch (Tee#add_branch): installations that read it only
        # at their boundary rebuild nothing
        # (see Installation#branch_added).  +structure: :inputs+ says that
        # +node+'s own inputs were replaced by nodes no plan holds yet (a
        # live cable written into a parameter the node keeps itself; see
        # .changes_as): installations rebuild only the regions
        # computing or reading it, which run unfused until then (see
        # Installation#inputs_replaced).  +structure: :port+ says that
        # +node+ got its first port (Ports#port), so no plan can compute it
        # any more: only the region that does rebuilds (see
        # Installation#port_opened).
        def changed(node, structure: true)
          if structure == true && (local = Thread.current[:mb_sound_plan_changes_as])
            # (gathered, announced as the caller says: .changes_as)
            local[node] = true
            return nil
          end

          # (a new branch changes no node's #sources: the node sets follow
          # it as they follow a :follow change)
          GraphNode.structure_changed(node, only: %i[follow branch inputs port].include?(structure)) if structure
          list = watch[node]
          return nil unless list

          list.keys.each do |inst|
            if structure == :ended
              inst.inputs_ended(node)
            elsif structure == :inputs
              inst.inputs_replaced(node)
            elsif structure == :port
              inst.port_opened(node)
            elsif structure == :follow
              inst.input_followed(node)
            elsif structure == :branch
              inst.branch_added(node)
            elsif structure
              inst.stale!
            else
              inst.settings_changed(node)
            end
          end
          nil
        end

        # Called by a Tee when its reader +branch+ stops reading at +tee+: it is
        # gone, or reads elsewhere from now on (a Port took its place).  That
        # matters to a plan that has this very branch in its graph and reads by it,
        # or computes what it reads; to all others on +tee+ nothing changed, however
        # many they are (`$l` with a voice of each track on it).  (Nor is the plan told
        # that computes a source which only others' readers have left: it could run it
        # with what follows again, and does from its next rebuild on.)  In a block of .changes_as
        # that plan is told as the block says.  A new reader is another matter
        # (+structure: :branch+).
        def reader_moved(branch, tee)
          GraphNode.structure_changed(branch, only: true)
          list = watch[branch] or return
          kind = Thread.current[:mb_sound_plan_change_kind]
          list.keys.each { |inst| inst.reader_moved(branch, tee, kind) }
          nil
        end

        # Runs the block, announcing the structural changes it makes
        # (Plan.changed with +structure: true+) as +kind+ changes instead,
        # once per node after it, with +node+'s (if given).  For a change
        # whose reach the caller knows better than a node does (a live
        # member cable written into a parameter, Knob::MemberCable):
        # - +:inputs+: the block replaced inputs of +node+ with new nodes
        #   (a map node written into an envelope time the envelope keeps
        #   itself and reads through nodes of its own), and the nodes it
        #   dropped lost a reader (a GM time controller's Tee its old
        #   scaling's branch): only the regions computing or reading them
        #   rebuild, held unfused until then (Installation#inputs_replaced);
        # - +:follow+: the same, with the old inputs still passing on the
        #   new ones (Knob::Reader#follow!) and the dropped branches kept
        #   until the plans stop reading them (Tee.keeping_destroyed), so
        #   the programs keep running fused while the worker rebuilds
        #   (Installation#input_followed);
        # New readers of planned nodes announce themselves as before
        # (Tee#add_branch, +structure: :branch+), but in a +:follow+ block
        # they are the change's own, read only once the worker's rebuild
        # lands (Installation#branch_added).
        #
        # Before (knobs fixes 3, the round's second adversarial review,
        # finding 13): such a cable announced a structural change for every
        # lane, so each lane's installation rebuilt and compiled every
        # region on the render thread (`wire :"lead/decay", :velocity,
        # 0.5` on the init voice: a 29 ms block, 440 urgent changes).
        def changes_as(kind, node = nil)
          outer = Thread.current[:mb_sound_plan_changes_as]
          outer_kind = Thread.current[:mb_sound_plan_change_kind]
          local = Thread.current[:mb_sound_plan_changes_as] = {}.compare_by_identity
          Thread.current[:mb_sound_plan_change_kind] = kind
          done = false
          begin
            result = yield
            done = true
            result
          ensure
            Thread.current[:mb_sound_plan_changes_as] = outer
            Thread.current[:mb_sound_plan_change_kind] = outer_kind
            local[node] = true if node
            # (a block that raised announces what it changed as before)
            local.each_key { |n| changed(n, structure: done ? kind : true) }
          end
        end

        # True in a +:follow+ block of .changes_as, on this thread.
        def following?
          Thread.current[:mb_sound_plan_change_kind] == :follow
        end

        # An installation one of whose installed regions reads Tee branch
        # +handle+ as a boundary input (its programs would read it next
        # block), or nil (see GraphNode::Knob::MemberCable::Retiring).
        def reading_installation(handle)
          [handle, handle.owner_tee].each do |key|
            list = watch[key] or next
            list.keys.each do |inst|
              return inst if inst.regions&.any? { |r| r.installed? && r.reads_handle?(handle) }
            end
          end
          nil
        end

        # The installed Region that computes +node+ (holds it as a member
        # or root), or nil.
        def holding_region(node)
          r = node.instance_variable_get(:@plan_member) || node.instance_variable_get(:@plan_region)
          r&.installed? ? r : nil
        end

        # Starts the rebuild installation +inst+ owes (a change it hasn't
        # followed yet) now, rather than when its graph next plays: on
        # +deferral+ (a Session's Plan::Deferral, the worker where it
        # renders in real time) if given, else at once.  For a live member
        # cable whose lane sleeps, or whose voice no Session plays
        # (Knob::MemberCable#fused?).  A rebuild already on its way, or a
        # change that must rebuild where the graph plays (Installation#stale?
        # true under a deferral), is left alone.  +later+: the worker builds
        # it after the builds of graphs that play now (a build no Session
        # plays).
        def start_rebuild(inst, deferral, later: false)
          return unless inst.stale_here?
          return if inst.job && deferral && inst.job.deferral.equal?(deferral)

          if deferral
            with_deferral(deferral) { inst.stale?(later: later) }
          else
            inst.rebuild
          end
          nil
        end

        # Marks +node+ as observed (true) or not (false): an observed node
        # is never fused into a region, so its #sample runs and anything
        # that wraps or spies on it sees every buffer (per-node plots,
        # visualizers, profilers).
        def observe(node, observed = true)
          node.instance_variable_set(:@plan_observed, observed)
          changed(node)
          node
        end

        # True if +node+ is observed (Plan.observe): never fused.  Spied
        # nodes are fused with a tap (see Plan.tapped? and Op::Tap).
        def observed?(node)
          !!node.instance_variable_get(:@plan_observed)
        end

        # True if +node+ is of a type plans can fuse in its current settings
        # (a Describing node without a #plan_unsupported_reason, or an
        # output of one, like a ChannelMixer's), whether or not plans are on
        # or have run.  Synth uses it to decide which lanes may be skipped
        # while idle without the plans changing that (see
        # Synth#lane_fusable?).
        def fusable_type?(node)
          node = node.plan_owner if !node.is_a?(Describing) && node.respond_to?(:plan_owner)
          node.is_a?(Describing) && node.plan_unsupported_reason.nil?
        end

        # True if +node+ has spies (GraphNode#spy): inside a region it gets
        # an Op::Tap, so the spies see every buffer while it stays fused.
        def tapped?(node)
          spies = node.instance_variable_get(:@handled_spies)
          !!spies && !spies.empty?
        end

        # For internal use: Installations covering each node, as a weak
        # set (an ObjectSpace::WeakMap of Installation => true) per node
        # (weak keys).  Both sides are weak: an Installation references
        # its graph, so a strong value would keep every node (and with
        # them every Synth, Notes, and buffer) alive forever (2026-10-09:
        # the plan specs grew by ~80 MB per synth).  Installations are kept
        # alive by their regions' hooks on the nodes and by their roots
        # (Installation#watch).
        def watch
          @watch ||= ObjectSpace::WeakKeyMap.new
        end

        # :c, or :ruby when the :plan kernel runs its Ruby mirror (see
        # MB::Sound::Kernels): new installations then skip lowering programs
        # and grouping lanes.
        def engine
          Kernels.mode_of(:plan) == :ruby ? :ruby : :c
        end

        # A listing of how +outputs+ would be planned (regions, ops, and
        # why each other node isn't fused), without installing anything.
        def explain(*outputs)
          inst = Installation.new(outputs.flatten.flat_map { |o| o.respond_to?(:outputs) ? o.outputs.to_a : [o] }, engine: :ruby, check: nil, dry_run: true)
          inst.build
          inst.explain
        end
      end

      self.enabled = ENV['MB_SOUND_PLAN'] != '0'
      self.rebuilds = (ENV['MB_SOUND_PLAN_REBUILDS'] || 'auto').to_sym
      self.check = case ENV['MB_SOUND_PLAN_CHECK']
                   when nil, '', '0' then nil
                   when 'warn' then :warn
                   else :raise
                   end
      self.min_nodes = 2
      self.lanes = ENV['MB_SOUND_PLAN_LANES'] != '0'
      self.fold_warnings = case ENV['MB_SOUND_PLAN_FOLD_WARN']
                           when '0' then false
                           when 'all' then :all
                           else true
                           end
    end
  end
end

require_relative 'plan/value'
require_relative 'plan/vec_sine'
require_relative 'plan/vec_exp2'
require_relative 'plan/ops'
require_relative 'plan/tone_op'
require_relative 'plan/events'
require_relative 'plan/envelope_op'
require_relative 'plan/snapshot'
require_relative 'plan/builder'
require_relative 'plan/ended_inputs'
require_relative 'plan/fold'
require_relative 'plan/filter_ops'
require_relative 'plan/hold_ops'
require_relative 'plan/tap_op'
require_relative 'plan/mix_ops'
require_relative 'plan/dynamics_op'
require_relative 'plan/lofi_ops'
require_relative 'plan/resonator_op'
require_relative 'plan/unison_op'
require_relative 'plan/calculus_ops'
require_relative 'plan/filter_bank_op'
require_relative 'plan/program'
require_relative 'plan/scale_match'
require_relative 'plan/describable'
require_relative 'plan/region'
require_relative 'plan/held_steps'
require_relative 'plan/installation'
require_relative 'plan/rebuild'
require_relative 'plan/block'
require_relative 'plan/lane_group'
require_relative 'plan/loop'
require_relative 'plan/loop_pitch'
