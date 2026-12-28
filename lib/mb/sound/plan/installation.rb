module MB
  module Sound
    module Plan
      # Plans installed on the graphs feeding some outputs (a Session
      # player's channels, a Synth lane): finds the regions, hooks their
      # nodes, and rebuilds everything after a structural change.
      #
      # The region finder (greedy, consumers first): every node reachable
      # from the outputs is visited in an order where readers come before
      # the nodes they read.  A describable node (Describable, supported
      # settings, not observed, not planned by another installation) joins
      # the region of its readers if all of them are in one region, read it
      # through fusable inputs (#plan_inputs, not #plan_boundary_inputs),
      # and are all the readers it has (every branch of every Tee on it is
      # accounted for); otherwise it starts a region of its own as that
      # region's root.  Regions covering fewer than Plan.min_nodes nodes
      # are dropped.  Anything else is read by the regions as a boundary
      # input.
      class Installation
        attr_reader :roots, :regions, :engine, :check

        # The Plan::SharedInputs handing this installation's regions the
        # buffers of inputs shared with other installations (a Synth's
        # lanes), or nil.
        attr_accessor :shared

        # Counts builds (and region changes that affect shared inputs), so
        # SharedInputs can tell when to recompute.
        attr_reader :generation

        # Counts Tee branches added at this installation's boundary (see
        # #branch_added): only which inputs SharedInputs may share changed,
        # so it recomputes sharing without a rebuild or a regroup.
        attr_reader :branch_generation

        # How many times the installation rebuilt after it was first built
        # (for stats and specs; see #rebuild).
        attr_reader :rebuilds

        # The LaneGroups of this installation's own regions (see
        # Plan.install), regrouped after each rebuild; nil when a Synth
        # groups its lanes' regions itself, or with Plan.lanes off.
        attr_accessor :lane_groups

        # What this installation's rebuilds run together with on the plan
        # worker (a Synth, for its lanes: one job for every lane a change
        # touched, landing together; see Plan::Worker), or nil.
        attr_accessor :batch

        # True for one of several installations whose regions are grouped
        # together (a Synth's lanes): the layout notes what it reads of the
        # others' (#outside_roots).
        attr_accessor :lane

        # True for a plan that runs its nodes only until another
        # installation plans them (a live member cable's map node, in C,
        # while its lane's plan follows it; Knob::MemberCable#prepare!):
        # other installations plan those nodes as if it weren't there
        # (#planned_elsewhere?), and uninstall it when they install a region
        # holding one of them (#commit).
        attr_accessor :transient

        # Nodes the layout doesn't look behind (their sources aren't
        # traversed; see #sources_of), as a Hash, or nil.
        attr_reader :leaves

        # +unread+ (optional): a predicate telling Tee branches that nothing
        # reads (see #live_branches).  +leaves+ (optional): nodes whose
        # sources the layout leaves alone (a member cable's knobs, which
        # the cable's own plan reads but whose graphs are planned where
        # they play).
        def initialize(roots, engine:, check:, dry_run: false, unread: nil, leaves: nil)
          @roots = roots
          @engine = engine
          @check = check
          @dry_run = dry_run
          @unread = unread
          @leaves = leaves.is_a?(Hash) || leaves.nil? ? leaves : leaves.to_h { |n| [n, true] }.compare_by_identity
          @regions = []
          @excluded = {}
          @unsupported = {}.compare_by_identity
          @restart_watches = []
          @watched = {}.compare_by_identity
          @stale = false
          @generation = 0
          @branch_generation = 0
          @rebuilds = 0
          @shared = nil
          @retired = {}.compare_by_identity

          # The layout (see #find_layout)
          @readers = nil
          @tees_of = nil
          @seen = nil
          @order = nil
          @region_of = nil

          # Changes since the last build (see #note_change): changed nodes
          # with the number of their latest change, and the number of the
          # latest change to everything (a structural change), or nil
          @changes = 0
          @changed = {}.compare_by_identity
          @all_changed = nil
          # Rebuilds that must happen before the next block, whatever the
          # context (see #foreign_read)
          @urgent = nil
          # A rebuild in progress elsewhere (see #stale?, Plan::Deferral),
          # and the regions running unfused until it lands (see #held?)
          @job = nil
          @held = {}.compare_by_identity
          @hold_all = false
          # A build for another installation (see Plan::Rebuild): the live
          # installation, and its regions this build may keep
          @owner = nil
          @keep = nil
          # Called by #find_layout between steps (see Plan::Rebuild)
          @slicer = nil
          # Whether the layout has resamplers (see #resamples?)
          @resamples = nil
          # What LaneGroups asks of the layout (see #order_regions)
          @bits = nil
          @below = nil
          @outside = nil
          @waiting = nil
          @rebuffers = false
          @open_tees = nil
          @other_outputs = nil
          @branches_read = nil
          @lane = false
          # Nodes a build elsewhere found unsupported (see #commit)
          @found = nil
          @batch = nil
          @transient = false
          # plan_inputs per consumer while #assign runs (see #edge_inputs)
          @edge_inputs = nil
        end

        # Yields every node of the layout, each after the nodes it reads.
        def each_input_first(&block)
          @order&.reverse_each(&block)
        end

        # For internal use by LaneGroups: how many of +roots+ (region roots,
        # each after the ones it reads) lie on the longest path below each,
        # as a Hash.
        def levels_among(roots)
          levels = {}.compare_by_identity
          roots.each_with_index do |root, i|
            below = @below[root]
            level = 0
            i.times { |j|
              k = levels[roots[j]] + 1
              level = k if k > level && below[@bits[roots[j]]] == 1
            }
            levels[root] = level
          end
          levels
        end

        # For internal use by LaneGroups: where +root+ (a region's here, or one
        # of #outside_roots) comes in the layout, inputs first.
        def root_order(root)
          @bits[root]
        end

        # The Tees this layout reads with a branch it doesn't: a reader in
        # another lane, or outside (SharedInputs#drop_read_outside).
        def open_tees
          return EMPTY_LIST unless @open_tees

          @open_tees.filter_map { |t| t.is_a?(GraphNode::Tee) ? t : t.instance_variable_get(:@internal_tee) }.uniq(&:__id__)
        end

        # The Tee branches this layout reads, by Tee (a Hash).
        def branches_read
          @branches_read || EMPTY_READS
        end
        EMPTY_READS = {}.compare_by_identity.freeze
        private_constant :EMPTY_READS

        # The nodes this layout reads that other installations' regions may
        # compute, now or after a rebuild of theirs (inputs all voices of a
        # Synth share).
        def outside_roots
          @outside || EMPTY_LIST
        end

        # True if nothing reads +root+ until another part ends (the later
        # parts of a NodeSequence, #and_then).
        def waiting?(root)
          !!@waiting&.key?(root)
        end

        # Blocks run planned and unfused by every region this installation
        # has had (for stats and specs; see Region#planned_blocks): the
        # current regions, whose counts include those of the regions they
        # replaced, plus regions that went away in a rebuild without a
        # successor (#dropped_blocks).
        def planned_blocks
          @regions.sum(&:planned_blocks) + @retired.each_value.sum { |c| c[0] }
        end

        def unfused_blocks
          @regions.sum(&:unfused_blocks) + @retired.each_value.sum { |c| c[1] }
        end

        # The [planned, unfused] block counts of regions that went away in a
        # rebuild without a new region on the same root (or of every region
        # while uninstalled).
        def dropped_blocks
          [0, 1].map { |k| @retired.each_value.sum { |c| c[k] } }
        end

        # The branches of +tee+ that count as its readers: every branch,
        # less those the installation's +unread+ predicate leaves out (a
        # Synth's branches made while building its lanes and read by no lane,
        # e.g. a `band * 0.5` left unused in the voice block; see
        # Synth#unread_branch?).  Regions, fusing, direct sources, and
        # SharedInputs treat those as absent, so an unused node changes
        # nothing (a fused node's Tee isn't sampled, so they stay empty; a
        # read from one goes through Region#foreign_read).
        def live_branches(tee)
          return tee.branches unless @unread

          tee.branches.reject { |b| @unread.call(b) }
        end

        # The predicate telling Tee branches nothing reads (see
        # #live_branches), or nil.
        attr_reader :unread

        # True after a change the plans haven't followed yet, whatever the
        # thread (see #stale?).
        def stale_here?
          @stale
        end

        # True after a change the plans haven't followed yet; the next
        # block rebuilds.  While the thread renders with a Plan::Deferral (a
        # realtime Session's render thread, see Plan.rebuilds) this is false
        # and starts the rebuild there instead: the regions the changes
        # touch run unfused (see #held?) until the new layout lands at a
        # block boundary (see #adopt).  +later+ starts it behind the
        # worker's other builds (a build no Session plays now; see
        # Plan.start_rebuild).
        def stale?(later: false)
          return false unless @stale
          return true if @urgent

          d = Plan.deferral
          return true unless d

          defer(d, later)
          false
        end

        # True unless a change waits for its rebuild, or one runs.
        def settled? = !@stale && @job.nil?

        # Marks the plans for a rebuild before the next block (a structural
        # change: every region rebuilds; see #note_change).
        def stale!
          note_change(nil)
        end

        # Called by Plan.changed with +structure: :ended+: +node+ stopped
        # reading inputs that ended (a ringing sum dropping a summand, an
        # envelope's ended parameter input), and nothing else changed, so
        # only the region holding +node+ rebuilds.  An installation that
        # only reaches +node+ (planned by another installation, e.g. the
        # Session player's installation seeing a Synth lane's sum) has
        # nothing to rebuild.
        def inputs_ended(node)
          return if !@region_of&.key?(node) && planned_elsewhere?(node)

          note_change(node)
        end

        # Called by Plan.changed with +structure: :port+: +node+ computes in
        # frames its readers share from now on (Ports), so the region that
        # computes it rebuilds without it.  An installation that only reads
        # it (an LFO that all voices share) reads it as before, unless a
        # rebuild in progress may be taking it in.
        def port_opened(node)
          return unless @region_of&.key?(node) || @job

          note_change(node)
        end

        # Called by Plan.changed with +structure: :inputs+ (see
        # Plan.changes_as): +node+'s own inputs were replaced by new
        # nodes no plan holds (a live cable on an envelope time), or Tee
        # +node+ lost the branch a dropped input read.  Only the region
        # computing +node+, or the regions reading a branch of Tee +node+,
        # rebuild (elsewhere where a realtime render defers it), and they
        # run unfused until the new layout lands (#held?): the new inputs
        # are read by the nodes themselves, and no program reads the
        # dropped branch.  An installation that only reaches +node+ has
        # nothing to rebuild, as for #inputs_ended.
        def inputs_replaced(node)
          if node.is_a?(GraphNode::Tee) && @regions
            readers = @regions.select { |r| r.reads_tee?(node) }
            unless readers.empty?
              note_change(node)
              readers.each { |r| @held[r] = true }
              return nil
            end
          end
          return if !@region_of&.key?(node) && planned_elsewhere?(node)

          note_change(node)
        end

        # Called by Plan.changed with +structure: :follow+: an input of
        # +node+ was replaced by a node the old input passes on until the
        # plans follow (Knob::Reader#follow!), so the region holding +node+
        # rebuilds (elsewhere where a realtime render defers it) while its
        # program keeps running: it isn't held unfused (#held?).  A node no
        # region here holds changes as #note_change says.
        def input_followed(node)
          r = @region_of&.[](node)
          return note_change(node) unless r

          @stale = true
          @changes += 1
          @changed[node] = @changes
          (@soft ||= {}.compare_by_identity)[node] = @changes
          nil
        end

        # Called by Plan.changed with +structure: :branch+: Tee +node+ (or
        # the Tee's source +node+) gained a reader, a new branch.  Where no
        # region here computes +node+ (it is read at the boundary: a
        # channel-wide controller every lane reads, Notes#pressure), no
        # program changes; only the inputs SharedInputs may share do (the
        # new branch isn't a planned input of these lanes, so the source
        # stops being sampled once for them until a rebuild plans its
        # reader), and a region that read the source itself, skipping the
        # Tee, reads its branch again (Region#refresh_direct): this bumps
        # #branch_generation and nothing rebuilds.
        # Before (knobs-fixes-3, his second hardware test, cause D): a
        # second aftertouch cable on a knob made a new Notes#aftertouch
        # whose branches of the channel pressure Tee rebuilt and compiled
        # every lane's plans on the render thread (50 ms at 8 voices).
        #
        # A transient installation (a live cable's map node planned alone,
        # read through its knob reader's follow; see #transient) whose root
        # gains a branch keeps its plan too: the new branch belongs to the
        # node the cable was written into (GraphNode::FourPole's drive
        # writer takes a sampler), which reads it only in the layout that
        # fuses the map node and drops this installation; until then the
        # follow is the root's one reader.
        #
        # So does a node that a live change puts in another's place (the
        # inner of two cables on an envelope's time, read through a scaling
        # node of its own once the outer one is unwired): the old programs
        # pass it on until the rebuild that reads the new branch lands
        # (Plan.following?).  Before (two-cables-1), each such unwire
        # rebuilt every lane on the render thread: 10 ms at 8 voices.
        #
        # Otherwise a node computed inside a region (a member, or a root
        # elsewhere) gains a reader that reads it whether or not the region runs
        # (#note_change): a structural change, as before.
        def branch_added(node)
          r = @region_of&.[](node)
          if r.nil? || Plan.following? || (@transient && @roots.any? { |o| o.equal?(node) })
            @branch_generation += 1
            # (a node's first branch comes before its Tee is kept in it)
            tee = node.is_a?(GraphNode::Tee) ? node : node.instance_variable_get(:@internal_tee) || node
            (@open_tees ||= []) << tee unless @open_tees&.any? { |t| t.equal?(tee) }
            # (a region reading the source itself, the Tee skipped, reads
            # its branch again: Region#refresh_direct)
            @regions&.each { |reg| reg.refresh_direct(node) }
            return nil
          end

          note_change(nil)
        end

        # The changes noted since the last build (a counter; see
        # #note_change).
        attr_reader :changes

        # For internal use: notes a change to +node+ (nil: a structural
        # change, after which the layout is found again from scratch).  The
        # plans rebuild before the next block (see #stale?): regions whose
        # nodes didn't change keep their compiled programs (see
        # #find_layout).
        def note_change(node)
          @stale = true
          @changes += 1
          if node.nil?
            # A structural change may give a node fused in a region a new
            # reader (a Tee branch), which reads it whether or not the
            # region runs (e.g. a muted player's shared nodes kept in step,
            # Session::Strip#read_while_asleep): the plans rebuild before
            # the next block wherever they render, as before
            # render-rebuild-1 (found by master_spec's muted player with
            # Plan.rebuilds :background: its LFO read from outside the old
            # layout's region)
            @all_changed = @changes
            @hold_all = true
            @urgent = @changes
          else
            @changed[node] = @changes
            r = @region_of&.[](node)
            @held[r] = true if r
          end
          nil
        end

        # True if +region+ runs unfused until a rebuild in progress lands
        # (its nodes changed; see #stale?).
        def held?(region)
          return false unless @job

          @hold_all || (!@held.empty? && @held.key?(region))
        end

        # The rebuild in progress elsewhere (a Plan::Rebuild), or nil.
        attr_reader :job

        # Recompiles the region computing +node+ (if any) before its next
        # block (see Plan.changed).
        def settings_changed(node)
          @region_of&.[](node)&.recompile
        end

        # Finds and installs the regions, keeping the current ones whose
        # nodes didn't change (see #find_layout).
        def build
          since = @changes
          old = @regions
          find_layout(old)
          commit(self, since, old)
          self
        end

        # Compiles every region that hasn't played yet (see
        # Region#precompile), here and in the installations of nodes this
        # one found already planned (e.g. a Synth's lanes when a Session
        # adds the Synth), so playing starts without compiling.
        def precompile
          others = @seen.each_key.filter_map { |n|
            next unless n.is_a?(Describing)
            owner = n.instance_variable_get(:@plan_region) || n.instance_variable_get(:@plan_member)
            owner&.installation unless owner&.installation.equal?(self)
          }.uniq
          ([self] + others).each do |inst|
            inst.regions.each(&:precompile)
            # Nodes found unsupported while compiling (e.g. a shaper of a
            # complex signal) replan now rather than at the first block
            5.times do
              break unless inst.stale?

              inst.rebuild
              inst.regions.each(&:precompile)
            end
          end
          self
        end

        # Rebuilds after a structural change (see Plan.changed), and
        # regroups the new regions (see #lane_groups) unless +regroup+ is
        # false.
        def rebuild(regroup: true)
          @rebuilds += 1
          # A rebuild running elsewhere is superseded
          @job&.cancel
          @job = nil
          # Readers of shared inputs may change in the middle of a block
          @shared&.guard!
          build
          @lane_groups&.refresh if regroup
        end

        # For internal use by Plan::Deferral (at a block boundary, on the
        # thread that renders): installs the layout +job+ (a Plan::Rebuild)
        # found, unless a structural change came after it started or
        # something it kept changed meanwhile (then it starts again).
        # Changes noted while it ran hold their regions in the new layout
        # and start the next rebuild.
        def adopt(job)
          return false unless @job.equal?(job)

          @job = nil
          layout = job.layout
          if layout.nil? || (@all_changed && @all_changed > job.since) || !layout.kept_current?(self)
            # (stale stays set: the next #stale? starts another)
            warn "Plan: dropped a rebuild of #{Plan.node_label(@roots[0])}: #{job.error ? "#{job.error.class}: #{job.error.message}" : 'changed meanwhile'}" if ENV['MB_SOUND_PLAN_DEBUG']
            @urgent = @changes if job.error # (rebuild here, in the next block)
            return false
          end

          @rebuilds += 1
          @shared&.guard!
          commit(layout, job.since, @regions)
          @lane_groups&.refresh
          true
        end

        # Marks a change that affects which inputs may be shared (a region
        # stopped planning; see SharedInputs).
        def touch
          @generation += 1
        end

        # True if the planned graphs contain resamplers (nodes reading their
        # inputs at another count than they are read), so inputs aren't
        # shared with other installations (see SharedInputs).
        def resamples?
          return true if @seen.nil?

          @resamples = @seen.each_key.any? { |n| n.is_a?(GraphNode::Resample) || (n.is_a?(GraphNode::Tee::Branch) && n.resampled?) } if @resamples.nil?
          @resamples
        end

        # True if the planned graphs hold a BufferAdapter (#with_buffer), which
        # reads its input at its own size (see SharedInputs).
        def rebuffers?
          @rebuffers
        end

        # Removes every hook; the graph runs unfused from the next block.
        def uninstall
          @job&.cancel
          @job = nil
          @regions.each(&:uninstall)
          # Counts carry over to the regions on the same roots after a
          # rebuild (see #build)
          @regions.each do |r|
            c = (@retired[r.root] ||= [0, 0])
            c[0] += r.planned_blocks
            c[1] += r.unfused_blocks
          end
          @regions = []
          @watched.each_key do |obj|
            list = Plan.watch[obj]
            list&.delete(self)
          end
          @watched = {}.compare_by_identity
          @roots.each do |r|
            list = r.instance_variable_get(:@plan_installations) if r.respond_to?(:sample)
            list&.delete_if { |i| i.equal?(self) }
          end
        end

        # Called by Region#compile when a node turned out unsupported.
        def unsupported!(node, why)
          warn "Plan: unsupported #{Plan.node_label(node)}: #{why}" if ENV['MB_SOUND_PLAN_DEBUG']
          @excluded[node] = why
          @unsupported[node] = true
          (@found ||= []) << node if @owner # (see #commit)
          mark_excluded(node)
          note_change(node)
        end

        # True if this installation leaves +node+ out of its regions (see
        # #exclude, #unsupported!).
        def excludes?(node)
          @excluded.key?(node)
        end

        # Why +node+ is left out (nil if it isn't).
        def exclusion_reason(node)
          @excluded[node]
        end

        # The nodes left out of every region, with why (a Hash).
        def excluded
          @excluded.dup
        end

        # Leaves +node+ out of every region from the next block (it is read
        # as a boundary input), saying +why+ in listings.  With
        # +until_restart+ (an event-driven node whose event stream is over),
        # the node comes back when its stream's content jumps (a seek,
        # restart, or rewind: live sets loop and seek; see RestartWatch).
        def exclude(node, why, until_restart: false)
          return if @excluded.key?(node)

          warn "Plan: excluding #{Plan.node_label(node)}: #{why}" if ENV['MB_SOUND_PLAN_DEBUG']
          @excluded[node] = why
          mark_excluded(node)
          if until_restart && node.respond_to?(:plan_generation)
            watch = RestartWatch.new(self, node, node.plan_generation)
            node.instance_variable_set(:@plan_restart, watch)
            @restart_watches << watch
          end
          note_change(node)
        end

        # Takes back into planning every node left out because its stream
        # ended whose stream has jumped since (see #exclude; called by the
        # first such node to notice), all at once, since nodes on one
        # stream depend on each other (e.g. Notes::EnvelopeInputs and its
        # ports).  Nodes found unsupported meanwhile are looked at again
        # too (they may have been unsupported only because of an excluded
        # input).  The regions rebuild before their next block.
        def reinclude
          back = @restart_watches.select(&:restarted?)
          return if back.empty?

          @restart_watches -= back
          back.each do |w|
            w.node.instance_variable_set(:@plan_restart, nil)
            @excluded.delete(w.node)
            unmark_excluded(w.node)
            warn "Plan: replanning #{Plan.node_label(w.node)}: its MIDI stream jumped" if ENV['MB_SOUND_PLAN_DEBUG']
          end
          @unsupported.each_key { |n| @excluded.delete(n); unmark_excluded(n) }
          @unsupported.clear
          # (nothing to hold: the current regions stay right)
          @stale = true
          @changes += 1
        end

        # Leaves out, until their streams jump (see #exclude), the
        # event-driven nodes of every region that read a stream one of the
        # finished feeders in +feeders+ (a region's, see Region#prepare)
        # reads: nodes on one stream depend on each other, and the region
        # running unfused reads the others' Tee branches.
        def exclude_streams(feeders, why)
          streams = []
          feeders.each do |f|
            next unless @excluded.key?(f) || (f.respond_to?(:plan_nodes) && f.plan_nodes.any? { |x| @excluded.key?(x) })
            (f.respond_to?(:plan_nodes) ? f.plan_nodes : [f]).each do |x|
              st = x.respond_to?(:plan_stream) ? x.plan_stream : nil
              streams << st if st && streams.none? { |o| o.equal?(st) }
            end
          end
          return if streams.empty?

          @regions.each do |r|
            r.feeders&.each do |g|
              nodes = g.respond_to?(:plan_nodes) ? g.plan_nodes : [g]
              next unless nodes.any? { |x| x.respond_to?(:plan_stream) && (st = x.plan_stream) && streams.any? { |o| o.equal?(st) } }

              nodes.each do |x|
                next if @excluded.key?(x)

                exclude(x, why, until_restart: true)
                x.plan_direct_readers.each { |rd| exclude(rd, "reads a node whose #{why.delete_prefix('its ')}", until_restart: true) } if x.respond_to?(:plan_direct_readers)
              end
            end
          end
        end

        # Called by Region#foreign_read.
        def foreign_read(node)
          return if @excluded.key?(node)

          warn "Plan: #{Plan.node_label(node)} inside a fused region was read from outside it (an unseen reader); replanning with it as a boundary" if $VERBOSE || Plan.check
          @excluded[node] = 'read by a reader outside the planned graphs'
          note_change(node)
          # Its region can't run unfused for long (the node's two readers
          # would both advance it), so this rebuilds before the next block
          # even where rebuilds are deferred
          @urgent = @changes
        end

        # Why +node+ is read as a boundary input (for listings).
        def boundary_reason(node, forced)
          return 'boundary input of its reader' if forced
          return @excluded[node] if @excluded.key?(node)
          return 'planned separately' if @region_of && @region_of[node]

          r = candidate_reason(node)
          r || 'read outside the region'
        end

        # A listing of the regions (with their programs) and the reasons
        # other nodes aren't fused.
        def explain
          # Compile everything, replanning around nodes that turn out
          # unsupported when described
          10.times do
            @regions.each { |r| r.compile(start: false) }
            break unless stale?

            @stale = false
            traverse
            assign
          end

          lines = ["#{@regions.length} planned region#{@regions.length == 1 ? '' : 's'} covering #{@regions.sum { |r| r.members.length }} nodes"]
          @regions.each { |r| lines << r.to_s }
          folds = @regions.flat_map { |r| r.folds || [] }
          unless folds.empty?
            lines << "Folded 0 * x to 0 (Plan::Fold; x still computed every block): #{folds.length}"
            folds.group_by { |f| Plan.class_label(f.node) }.each do |label, fs|
              lines << "  #{label}: #{fs.map { |f| "#{Plan.node_label(f.node)} (0 * #{f.folded}#{(s = Fold.zero_site(f)) ? ", 0 at #{s}" : ''})" }.first(8).join(', ')}#{fs.length > 8 ? ", ... (#{fs.length})" : ''}"
            end
          end
          others = @order.select { |n| (n.is_a?(GraphNode) || n.is_a?(MultiDescribable)) && !n.is_a?(GraphNode::Tee::Branch) && !@region_of[n] }
          unless others.empty?
            lines << 'Unfused nodes:'
            others.group_by { |n| candidate_reason(n) || 'its region was too small' }.each do |why, nodes|
              lines << "  #{why}: #{nodes.map { |n| Plan.node_label(n) }.first(8).join(', ')}#{nodes.length > 8 ? ", ... (#{nodes.length})" : ''}"
            end
          end
          lines.join("\n")
        end

        # nil if +node+ may be fused, else why not.
        def candidate_reason(node)
          return @excluded[node] if @excluded.key?(node)
          if !node.is_a?(Describing) && node.respond_to?(:plan_owner) && @region_of&.[](node.plan_owner)
            # (A multi-output node's output: see MultiDescribable)
            return "an output of #{Plan.node_label(node.plan_owner)} (computed in its region)"
          end
          return "not a planned node type (#{Plan.class_label(node)})" unless node.is_a?(Describing)
          return 'observed (Plan.observe)' if Plan.observed?(node)

          return 'planned by another installation' if planned_elsewhere?(node)
          # Left out by the installation that planned it (e.g. a Synth
          # lane's envelope whose stream ended): another installation
          # reaching it (the Session player's, through the Synth) would
          # only find the same reason later, rebuilding its whole graph
          # for each such node (render-rebuild-1: fm_bass's player
          # installation took over 32 lane nodes the lanes had left out,
          # then rebuilt 18 times as their envelopes ended)
          ex = node.instance_variable_get(:@plan_excluded)
          return "left out by another installation (#{ex.exclusion_reason(node)})" if ex && !ex.equal?(@owner || self) && !ex.transient && ex.excludes?(node)

          node.plan_unsupported_reason
        end

        # True if +node+ belongs to a region of another installation (not a
        # transient one: see #transient).
        def planned_elsewhere?(node)
          owner = node.instance_variable_get(:@plan_region) || node.instance_variable_get(:@plan_member)
          !!owner && !owner.installation.equal?(@owner || self) && !owner.installation.transient
        end

        # For internal use by Plan::Rebuild: makes this (new, dry run)
        # installation a build of +live+'s layout from +snapshot+ (see
        # #snapshot) somewhere else, with +slicer+ called between steps.
        def shadow_of(live, snapshot, slicer)
          @owner = live
          @lane = live.lane
          @excluded = snapshot[:excluded]
          @unsupported = snapshot[:unsupported]
          @changed = snapshot[:changed]
          @all_changed = snapshot[:all_changed]
          @changes = snapshot[:changes]
          @slicer = slicer
          self
        end

        # For internal use by Plan::Rebuild: what a build elsewhere starts
        # from (copies, taken on the thread that renders).
        def snapshot
          {
            excluded: @excluded.dup, unsupported: @unsupported.dup, changed: @changed.dup,
            all_changed: @all_changed, changes: @changes, regions: @regions.dup,
          }
        end

        # For internal use by #adopt: true if the live regions this layout
        # (a build elsewhere) keeps are still +live+'s current regions.
        def kept_current?(live)
          current = live.regions.to_h { |r| [r, true] }.compare_by_identity
          @regions.all? { |r| !r.installation.equal?(live) || (current.key?(r) && r.installed? && !r.disabled && r.program && !r.recompile_requested?) }
        end

        # For internal use: finds the regions (into this installation's
        # layout: who reads what, the regions, which region computes each
        # node), keeping those of +current+ (the live installation's regions)
        # whose nodes are the same and didn't change since they were built,
        # so they keep their compiled programs (render-rebuild-1: when a
        # lane's envelopes end, only their region changes).  Nothing is
        # kept after a structural change (Plan.changed with +structure:
        # true+): Tee branches and readers may have changed anywhere.
        def find_layout(current)
          @stale = false
          traverse
          assign
          keep_regions(current) if current && !current.empty? && @all_changed.nil?
          resamples? # (found here, maybe on another thread; see Plan::Rebuild)
          order_regions
          self
        end

        private

        # Replaces the regions of the layout just found with those of
        # +current+ (see #find_layout) on the same roots whose nodes are the
        # same and haven't changed, are installed, and plan (compiled, not
        # disabled, no recompile asked for).
        def keep_regions(current)
          owner = @owner || self
          by_root = {}.compare_by_identity
          current.each do |r|
            next unless r.installation.equal?(owner) && r.installed? && !r.disabled && r.program && !r.recompile_requested?
            next if !@changed.empty? && r.members.any? { |m| @changed.key?(m) }

            by_root[r.root] = r
          end
          return if by_root.empty?

          @regions.map! do |r|
            old = by_root[r.root]
            next r unless old && old.members.length == r.members.length && r.members.all? { |m| old.member?(m) }

            old.members.each { |m| @region_of[m] = old }
            old
          end
        end

        # Installs the layout of +src+ (this installation, after #find_layout,
        # or a build elsewhere; see #adopt): the regions it didn't keep are
        # removed (their block counts kept for regions on the same roots),
        # the new ones installed.  +old+ is the regions before.  Changes
        # noted after change +since+ (while a build elsewhere ran) stay,
        # holding their regions.
        def commit(src, since, old)
          kept = {}.compare_by_identity
          src.regions.each { |r| kept[r] = true if r.installation.equal?(self) && r.installed? }

          old.each do |r|
            next if kept.key?(r)

            r.uninstall
            # Counts carry over to the regions on the same roots
            c = (@retired[r.root] ||= [0, 0])
            c[0] += r.planned_blocks
            c[1] += r.unfused_blocks
          end

          unless src.equal?(self)
            @readers = src.layout_part(:@readers)
            @tees_of = src.layout_part(:@tees_of)
            @seen = src.layout_part(:@seen)
            @order = src.layout_part(:@order)
            @region_of = src.layout_part(:@region_of)
            @resamples = src.layout_part(:@resamples)
            @bits = src.layout_part(:@bits)
            @below = src.layout_part(:@below)
            @outside = src.layout_part(:@outside)
            @waiting = src.layout_part(:@waiting)
            @rebuffers = src.layout_part(:@rebuffers)
            # (and those that gained a reader while the build ran)
            @other_outputs = src.layout_part(:@other_outputs)
            @branches_read = src.layout_part(:@branches_read)
            open = @open_tees&.select { |t|
              n = t.is_a?(GraphNode::Tee) ? t.sources[:input] : t
              @seen.key?(t) || @seen.key?(n) || @other_outputs&.any? { |o| o.equal?(n) }
            }
            @open_tees = [*src.layout_part(:@open_tees), *open].uniq(&:__id__)
            # Nodes the build found unsupported
            src.layout_part(:@found)&.each do |n|
              next if @excluded.key?(n)

              @excluded[n] = src.exclusion_reason(n)
              @unsupported[n] = true
              mark_excluded(n)
            end
            src.regions.each { |r| r.installation = self unless kept.key?(r) }
          end

          @regions = src.regions
          @regions.each do |r|
            next if kept.key?(r)

            planned, unfused = @retired.delete(r.root)
            r.carry_counts(planned, unfused) if planned
          end
          unless @dry_run
            # (transient plans whose nodes a new region takes go: #transient)
            yielded = nil
            @regions.each do |r|
              next if kept.key?(r)

              r.members.each do |m|
                owner = m.instance_variable_get(:@plan_region) || m.instance_variable_get(:@plan_member)
                inst = owner&.installation
                next unless inst&.transient && !inst.equal?(self)

                yielded ||= []
                yielded << inst unless yielded.any? { |y| y.equal?(inst) }
              end
            end
            @regions.each { |r| r.install unless kept.key?(r) }
            yielded&.each(&:uninstall)
            watch
          end
          @generation += 1

          # Changes after +since+ stay
          @changed.delete_if { |_, n| n <= since } unless @changed.empty?
          @soft&.delete_if { |_, n| n <= since }
          @all_changed = nil if @all_changed && @all_changed <= since
          @urgent = nil if @urgent && @urgent <= since
          @held.clear
          @hold_all = !@all_changed.nil?
          @changed.each_key { |n| (r = @region_of[n]) && !@soft&.key?(n) && (@held[r] = true) }
          @stale = @changes > since
        end

        # For internal use by #commit: a part of a layout found elsewhere.
        def layout_part(name)
          instance_variable_get(name)
        end
        protected :layout_part

        # Starts a rebuild for Plan::Deferral +d+ (see #stale?), unless one
        # is running there.
        def defer(d, later = false)
          if @job && @job.deferral.equal?(d)
            # (a build that plays now goes ahead of those that don't)
            @job.later = false unless later
            return
          end

          @job&.cancel
          @job = Rebuild.new(self, d)
          @job.later = later
          d.submit(@job)
        end

        # Marks +node+ as left out by this installation (see
        # #candidate_reason), unless another installation marked it first.
        def mark_excluded(node)
          return if @owner # (a build elsewhere: see #commit)
          return unless node.respond_to?(:sample) || node.is_a?(MultiDescribable)

          ex = node.instance_variable_get(:@plan_excluded)
          return if ex && !ex.equal?(self) && ex.excludes?(node)

          node.instance_variable_set(:@plan_excluded, self)
        end

        def unmark_excluded(node)
          node.instance_variable_set(:@plan_excluded, nil) if node.instance_variable_get(:@plan_excluded).equal?(self)
        end

        # Finds which region roots lie below which, and which nodes wait for a
        # part before them, for the lane groups.  Part of the layout, so that
        # a build on the worker does it and regrouping on the render thread
        # doesn't walk the graph.
        def order_regions
          bits = @bits = {}.compare_by_identity
          below = @below = {}.compare_by_identity
          @outside = nil
          @open_tees = nil
          @other_outputs = nil
          @branches_read = nil
          @regions.each { |r| bits[r.root] = -1 }
          masks = {}.compare_by_identity
          sequences = false
          @rebuffers = false
          steps = 0
          i = 0
          @order.reverse_each do |n|
            @slicer.call if @slicer && (steps += 1) % 32 == 0
            sequences ||= n.is_a?(GraphNode::NodeSequence)
            @rebuffers ||= n.is_a?(GraphNode::BufferAdapter)
            mask = masks[n] || 0
            own = bits.key?(n)
            if @lane
              note_open_tee(n)
              ((@branches_read ||= {}.compare_by_identity)[n.owner_tee] ||= []) << n if n.is_a?(GraphNode::Tee::Branch)
            end
            if own || (@lane && n.is_a?(Describing) && !@region_of.key?(n))
              (@outside ||= []) << n unless own
              bits[n] = i
              below[n] = mask
              mask |= 1 << i
              i += 1
            end
            next if mask == 0 || !@readers.key?(n)

            @readers[n].each { |r| masks[r] = (masks[r] || 0) | mask }
          end

          @waiting = sequences ? waiting_nodes : nil
        end

        # Adds +node+, or the Tee kept in it, to #open_tees if a branch of it
        # isn't read here.
        def note_open_tee(node)
          if node.is_a?(GraphNode::MultiOutput) && !node.is_a?(GraphNode::Tee)
            # (an output only others read isn't in this layout: #watch)
            node.outputs.each { |o|
              next if @seen.key?(o)

              (@other_outputs ||= []) << o
              note_open_tee(o)
            }
          end

          tee = node.is_a?(GraphNode::Tee) ? node : node.instance_variable_get(:@internal_tee)
          return if tee.nil? || tee.branches.all? { |b| @seen.key?(b) }

          (@open_tees ||= []) << tee unless @open_tees&.any? { |t| t.equal?(tee) }
        end

        # The nodes only the later parts of a NodeSequence read, as a Hash.
        def waiting_nodes
          now = {}.compare_by_identity
          stack = @roots.dup
          while (n = stack.pop)
            next if now.key?(n)

            now[n] = true
            srcs = sources_of(n)
            n.is_a?(GraphNode::NodeSequence) ? stack << srcs[0] : stack.concat(srcs)
          end
          @order.each_with_object({}.compare_by_identity) { |x, h| h[x] = true unless now.key?(x) }
        end

        # Visits every object reachable from the roots through #sources,
        # recording who reads what, in an order where readers come first.
        def traverse
          readers = @readers = Hash.new { |h, k| h[k] = [] }.compare_by_identity
          tees_of = @tees_of = Hash.new { |h, k| h[k] = [] }.compare_by_identity
          seen = @seen = {}.compare_by_identity
          @resamples = nil
          post = []

          # An explicit stack (long chains could overflow Ruby's): objects,
          # with whether each was expanded (its sources pushed) beside it
          stack = []
          expanded = []
          @roots.each { |r| stack.push(r); expanded.push(false) }
          slicer = @slicer
          steps = 0
          until stack.empty?
            if slicer && (steps += 1) % 32 == 0
              slicer.call
            end
            obj = stack.pop
            if expanded.pop
              post << obj
              next
            end
            next if seen.key?(obj)

            seen[obj] = true
            obj.open_ports if obj.is_a?(Drums::Voice) # (before anyone plans what it reads)
            srcs = sources_of(obj)
            srcs.each do |s|
              list = readers[s]
              # (each object's sources are gone through once, so one that reads
              # +s+ twice is the last there)
              list << obj unless list.last.equal?(obj)
              if s.is_a?(GraphNode::Tee)
                tl = tees_of[s.sources[:input]]
                tl << s unless tl.any? { |t| t.equal?(s) }
              end
            end
            stack.push(obj)
            expanded.push(true)
            srcs.reverse_each do |s|
              next if seen.key?(s)

              stack.push(s)
              expanded.push(false)
            end
          end

          @order = post.reverse

          # Oversample regions take their rates now that the graph exists
          # (consumers first, so nested regions multiply their outer rate;
          # see GraphNode::Resample#apply_oversample)
          pending = @order.select { |n| n.is_a?(GraphNode::Resample) && n.oversample_pending }
          return if pending.empty?

          pending.each(&:apply_oversample)
          traverse # (what those read from outside goes through ports now)
        end

        def sources_of(obj)
          return [] unless obj.respond_to?(:sources)

          # Nodes that run part of their graph themselves (a feedback loop's
          # body) show the plan only their inputs
          s = obj.respond_to?(:plan_sources) ? obj.plan_sources : obj.sources
          return [] unless s.respond_to?(:each_value)

          # (Multi-output nodes have no #sample of their own: their outputs
          # read them; see MultiDescribable)
          return EMPTY_LIST if @leaves&.key?(obj)

          list = []
          s.each_value { |v| list << v if !v.is_a?(Numeric) && (v.respond_to?(:sample) || v.is_a?(GraphNode::Tee) || v.is_a?(MultiDescribable)) }
          list
        end

        # The readers of +node+ that aren't Tees or branches, each with the
        # handle it reads, and whether every reader is accounted for.
        def consumers(node)
          result = []
          complete = true

          internal = node.instance_variable_get(:@internal_tee)
          tees = @tees_of[node].dup
          if internal && !tees.any? { |t| t.equal?(internal) } && !live_branches(internal).empty?
            complete = false # branches nobody here reads
          end

          @readers[node].each do |r|
            next if r.is_a?(GraphNode::Tee) # counted through its branches
            result << [r, node]
          end

          queue = tees
          until queue.empty?
            tee = queue.shift
            live_branches(tee).each do |b|
              readers = @seen.key?(b) ? @readers[b] : []
              more = @tees_of[b]
              complete = false if readers.empty? && more.empty?
              readers.each do |r|
                next if r.is_a?(GraphNode::Tee)
                result << [r, b]
              end
              queue.concat(more)
            end
          end

          [result, complete]
        end

        # True if +consumer+ may describe the node behind +handle+ inside
        # its own plan.
        def fusable_edge?(consumer, handle)
          return false unless consumer.is_a?(Describing)
          return false if handle.is_a?(GraphNode::Tee::Branch) && handle.ported?

          inputs, boundary = edge_inputs(consumer)
          inputs.any? { |h| h.equal?(handle) } && boundary.none? { |h| h.equal?(handle) }
        end

        # (+consumer+'s #plan_inputs and #plan_boundary_inputs, asked once
        # per #assign: many nodes build them from #sources each call)
        def edge_inputs(consumer)
          cache = @edge_inputs
          return [consumer.plan_inputs, consumer.plan_boundary_inputs] unless cache

          cache[consumer] ||= [consumer.plan_inputs, consumer.plan_boundary_inputs]
        end

        # True if +node+ may be fused: #candidate_reason is nil (the same
        # tests, without building the reason).
        def candidate?(node)
          return false if @excluded.key?(node)
          # (a multi-output node's output isn't Describing either: see
          # MultiDescribable)
          return false unless node.is_a?(Describing)
          return false if Plan.observed?(node)
          return false if planned_elsewhere?(node)

          ex = node.instance_variable_get(:@plan_excluded)
          return false if ex && !ex.equal?(@owner || self) && !ex.transient && ex.excludes?(node)

          node.plan_unsupported_reason.nil?
        end

        # The region of +node+'s readers when every reader is accounted for
        # and all of them are in one region, reading +node+ through
        # fusable edges (see #consumers and #fusable_edge?), else nil.
        def consumers_region(node)
          readers = @readers
          tees_of = @tees_of
          internal = node.instance_variable_get(:@internal_tee)
          tees = tees_of.key?(node) ? tees_of[node] : EMPTY_LIST
          if internal && !tees.any? { |t| t.equal?(internal) } && !live_branches(internal).empty?
            return nil # (branches nobody here reads)
          end

          region = nil
          readers[node].each do |r|
            next if r.is_a?(GraphNode::Tee) # counted through its branches

            reg = fusable_edge?(r, node) ? @region_of[r] : nil
            return nil unless reg && (region.nil? || reg.equal?(region))

            region = reg
          end

          queue = tees.dup
          seen = @seen
          until queue.empty?
            tee = queue.shift
            live_branches(tee).each do |b|
              rs = seen.key?(b) ? readers[b] : EMPTY_LIST
              more = tees_of.key?(b) ? tees_of[b] : EMPTY_LIST
              return nil if rs.empty? && more.empty?

              rs.each do |r|
                next if r.is_a?(GraphNode::Tee)

                reg = fusable_edge?(r, b) ? @region_of[r] : nil
                return nil unless reg && (region.nil? || reg.equal?(region))

                region = reg
              end
              queue.concat(more)
            end
          end

          region
        end

        EMPTY_LIST = [].freeze
        private_constant :EMPTY_LIST

        def assign
          @region_of = {}.compare_by_identity
          regions = []
          roots = @roots.to_h { |r| [r, true] }.compare_by_identity
          @edge_inputs = {}.compare_by_identity

          slicer = @slicer
          steps = 0
          @order.each do |node|
            slicer.call if slicer && (steps += 1) % 32 == 0
            next unless candidate?(node)

            region = roots.key?(node) ? nil : consumers_region(node)

            if region
              region.add_member(node)
            else
              region = Region.new(self, node, [node])
              regions << region
            end
            @region_of[node] = region
          end

          @regions = regions.select { |r| r.members.length >= Plan.min_nodes }
          (regions - @regions).each { |r| r.members.each { |n| @region_of.delete(n) } }
        ensure
          @edge_inputs = nil
        end

        # Registers this installation for Plan.changed on every node it
        # covers (weakly both ways, see Plan.watch), and keeps it alive from
        # its roots while the graph lives (so an installation left without
        # regions still rebuilds after a later change).  After a rebuild
        # only the nodes that came or went change their lists.
        def watch
          seen = @seen
          seen = seen.merge(@other_outputs.to_h { |o| [o, true] }).compare_by_identity if @other_outputs
          watched = @watched
          unless watched.empty?
            watched.each_key { |obj| Plan.watch[obj]&.delete(self) unless seen.key?(obj) }
            watched.keep_if { |obj, _| seen.key?(obj) }
          end
          seen.each_key do |obj|
            next if obj.is_a?(Numeric) || watched.key?(obj)

            list = (Plan.watch[obj] ||= ObjectSpace::WeakMap.new)
            list[self] = true
            watched[obj] = true
          end

          @roots.each do |r|
            next unless r.respond_to?(:sample) && !r.frozen?

            list = r.instance_variable_get(:@plan_installations) || r.instance_variable_set(:@plan_installations, [])
            list << self unless list.any? { |i| i.equal?(self) }
          end
        end
      end

      # Watches a node left out of planning because its MIDI stream was
      # over (Installation#exclude with +until_restart+): the node's
      # Planned hook asks #restarted? on each #sample (one ivar read while
      # nothing changed), and once the stream's generation moves (a seek,
      # restart, or rewind) the installation takes the node back.
      class RestartWatch
        # The node left out.
        attr_reader :node

        def initialize(installation, node, generation)
          @installation = installation
          @node = node
          @generation = generation
        end

        # True once the stream's content has jumped since the exclusion.
        def restarted?
          @node.plan_generation != @generation
        end

        # Replans with the node and every other node of its installation
        # whose stream jumped (see Installation#reinclude).
        def reinclude
          @installation.reinclude
        end
      end

      class << self
        # The node behind +handle+ (climbing Tee branches).
        def origin(handle)
          handle = handle.owner_tee.sources[:input] while handle.is_a?(GraphNode::Tee::Branch)
          handle
        end

        # The type a region expects from boundary input +node+ (checked
        # every block): Describable#plan_output_type, :complex for complex
        # tones, else :real.
        def output_type(node)
          return node.plan_output_type if node.respond_to?(:plan_output_type)

          :real
        end
      end
    end
  end
end
