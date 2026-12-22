module MB
  module Sound
    module Plan
      # Regions with the same program shape run together: a LaneGroup holds
      # regions whose programs lower to the same words (Program#signature:
      # the same ops, registers, and scalar layout; scalars and objects, the
      # nodes and states they run on, may differ), e.g. the same region in
      # every lane (voice and spare) of a Synth.  When any member is sampled
      # and the group hasn't run for this block, the group runs every member:
      # each member's Ruby side as usual (Region#prepare: fallbacks, boundary
      # inputs, feeds), then one call of FastPlan.run_lanes for all of them,
      # whose recursions (SVF filters, ...) run lane-major (every lane's
      # sample k before any lane's k + 1, so the lanes' independent
      # recursions fill the pipeline), then each member's Region#finish
      # (check mode).  Each member gets exactly what running alone gives it.
      #
      # Which block a read is for comes from the owner's Block number, and
      # what a run computed waits in each root's Kept until it is read, so a
      # second read, a read of another size, or a rebuild in the block takes
      # nothing twice and moves no other member.  A read the group can't
      # serve runs its member alone, which is always right.
      #
      # Members never read each other (LaneGroups#group_levels), so none is
      # asked for while it is gathering.
      #
      # With the :plan_lanes kernel in Ruby (MB::Sound::Kernels), each
      # member runs its program's mirror.
      class LaneGroup
        # The most members FastPlan.run_lanes takes (MB_PLAN_MAX_LANES in
        # fast_plan.c); larger buckets are split into groups of at most this
        # many (before synth-sublanes-1, a bucket of more regions raised
        # "Plan lanes must number 1 to 64": e.g. a 5-layer stereo SF2 preset
        # in an 8-lane synth gave 80 same-shape regions).
        MAX_LANES = 64

        # The member regions, in lane order.
        attr_reader :members

        # The Block this group's reads belong to.
        attr_reader :block

        # Blocks the group ran (for specs and stats), and lanes run together
        # in them.
        attr_reader :runs, :lane_runs

        # +waiting+: roots that nothing reads until another part ends
        # (LaneGroups#waiting_roots).
        def initialize(members, block = Block.new(told: false), waiting: nil)
          raise ArgumentError, 'A lane group needs at least two regions' if members.length < 2

          @members = members.freeze
          @block = block
          @kept = members.map { |r| Plan.kept(r.root) }
          @waits = members.map { |r| !!waiting&.key?(r.root) }
          @index = members.each_with_index.to_h.compare_by_identity
          @n = Array.new(members.length)
          @slots = members.each_index.map { |i| [self, i].freeze }
          @ready = []
          @count = nil
          @running = false
          @dissolved = false
          @runs = 0
          @lane_runs = 0
          @scratch = nil
          @lists = Array.new(5) { [] }
          members.each { |r| r.lane_group = self }
        end

        # Stops grouping: every member runs alone from now on (what was
        # computed and not read stays with the roots: Kept).
        def dissolve
          @dissolved = true
          @members.each { |r| r.lane_group = nil if r.lane_group.equal?(self) }
        end

        def dissolved?
          @dissolved
        end

        def running?
          @running
        end

        def to_s
          "Lane group of #{@members.length} regions (#{Plan.node_label(@members[0].root)}, ...)"
        end

        # Computes this block for member +region+ and for every member that
        # has nothing left to give, was read in the last block, and hasn't
        # been read in this one.  The results wait in each root's Kept.
        def run(region, count)
          lead = @index[region]
          return if lead.nil? || @running

          mine = @running = true
          @runs += 1
          @count = count
          number = @block.number
          ready = @ready
          ready.clear
          i = 0
          while i < @members.length
            r = @members[i]
            k = @kept[i]
            if (i == lead || joins?(i, number)) && !k.left? && !k.pending && r.installed? && !r.installation.stale?
              # (into the other output buffer: Region#swap_out!)
              r.swap_out!
              n = r.prepare(count, in_group: true)
              if n.is_a?(Integer)
                @n[i] = n
                k.pending = @slots[i]
                ready << i
              elsif !n.equal?(:skip)
                k.put(r.block_frame(r.result), count)
              end
            end
            i += 1
          end
          execute(ready, count)
        ensure
          ready&.each { |i| k = @kept[i]; k.pending = nil if k.pending && k.pending[0].equal?(self) }
          @running = false if mine
        end

        # Computes member +i+'s gathered block now (it is read while the
        # others are still gathering).
        def finish(i)
          k = @kept[i]
          k.pending = nil
          k.put(@members[i].block_frame(@members[i].finish(@n[i], @count)), @count)
        end

        private

        # True if member +i+ is likely to be read in block +number+: it was
        # in the last one, or it is new and nothing holds its reader back.
        # (One computed and never read would be a block ahead when its
        # reader comes: `a.until(1).and_then(b)`.)
        def joins?(i, number)
          k = @kept[i]
          return false if k.ended

          k.number.nil? ? !@waits[i] : k.number == number - 1
        end

        # Runs the ready members (indices +ready+): those with full blocks
        # and the leader's program shape together, the rest alone.
        def execute(ready, count)
          together = (@together ||= [])
          together.clear
          lead = nil
          ready.each do |i|
            next unless @kept[i].pending

            r = @members[i]
            prog = r.program
            if @n[i] == count && prog && r.installation.engine == :c
              sig = prog.signature
              lead ||= sig
              if sig.equal?(lead) || sig == lead
                together << i
                next
              end
            end
            finish(i)
          end
          return if together.empty?
          return finish(together[0]) if together.length == 1

          run_lanes(together, count)
          together.each do |i|
            r = @members[i]
            @kept[i].pending = nil
            @kept[i].put(r.block_frame(r.finish(count, count, r.out_view(count))), count)
          end
          @lane_runs += together.length
        end

        # One FastPlan.run_lanes call for members +lanes+ (indices); #run_lanes
        # is the :plan_lanes kernel (C, or #run_lanes_ruby, each lane's Ruby
        # mirror; see MB::Sound::Kernels).
        def run_lanes_c(lanes, count)
          scalars, objects, inputs, params, outs = @lists
          @lists.each(&:clear)
          words = nil
          nslots = 0
          k = 0
          while k < lanes.length
            r = @members[lanes[k]]
            taps = r.program.taps
            taps.each { |t| t.reserve(count) } unless taps.empty?
            low = r.program.lower
            words ||= low[0]
            nslots = low[3]
            scalars << low[1]
            objects << low[2]
            inputs << r.inputs
            params << r.params
            outs << r.out_view(count)
            k += 1
          end

          stride = 2 * count
          need = nslots * stride * lanes.length
          need = 1 if need < 1
          if @scratch.nil? || @scratch.length < need
            @scratch = Numo::SFloat.zeros(need)
            @scratch_views = {}
          end
          # The C side divides the scratch evenly among the lanes
          scratch = @scratch.length == need ? @scratch : (@scratch_views[need] ||= @scratch[0...need])
          MB::Sound::FastPlan.run_lanes(words, scalars, objects, inputs, params, scratch, outs, count)
          outs
        end

        # The Ruby mirror of #run_lanes_c: each lane's program mirror into
        # its output view.
        def run_lanes_ruby(lanes, count)
          lanes.map do |i|
            r = @members[i]
            r.program.taps.each { |t| t.reserve(count) }
            r.run_program_ruby(count)
          end
        end

        # The :plan_lanes kernel's check tolerance: the largest of its
        # members' (Region#kernel_tolerance).
        def kernel_tolerance
          @members.map(&:kernel_tolerance).max || 0
        end

        # The members' node states, for the :plan_lanes kernel's check mode.
        def kernel_state
          @members.map(&:kernel_state)
        end

        # Restores #kernel_state.
        def restore_kernel_state(states)
          @members.each_with_index { |r, i| r.restore_kernel_state(states[i]) }
        end
      end

      # Finds and keeps the LaneGroups of a set of installations (a Synth's
      # lanes, or one installation, e.g. a Session player's): every region
      # with the same program signature and output type is in one group,
      # across installations (a Synth's voices and spares, and each voice's
      # channels) and, for one installation, among the regions computing its
      # outputs (e.g. the left and right channels of a stereo patch; see
      # +roots_only+).  In installations with resamplers (whose regions may
      # run at different sample counts, inside and outside an oversampler)
      # only the n-th region of a shape of each installation share a group.
      # #check regroups after any installation rebuilt or a region stopped
      # planning.
      class LaneGroups
        # The current groups.
        attr_reader :groups

        # +installations+: the lanes' Installations (nil entries for lanes
        # without plans).  With +roots_only+ (Plan.install's grouping inside
        # one installation) only regions computing an output of their
        # installation are grouped: inside a graph, nodes like a drum
        # voice push buffers to their subgraphs (Drums::Voice::Tap) or skip
        # them while idle, so computing another region before its owner
        # asks for it isn't safe; an installation's outputs are read by its
        # owner (a Session) every block.
        def initialize(installations, roots_only: false)
          # (a Synth tells its blocks: #begin_block)
          @block = Block.new(told: !roots_only)
          @all = installations
          @roots_only = roots_only
          @installations = installations.compact
          @groups = []
          @generations = nil
          refresh
        end

        # The owner starts a block of +count+ samples, and ends it.
        def begin_block(count)
          @block.begin(count)
        end

        def end_block
          @block.end
        end

        # Regroups if an installation changed since the last grouping.
        # Returns true if it regrouped.
        def check
          return false unless @installations.any?(&:stale?) || generations_changed? || @groups.any?(&:dissolved?)

          refresh
          true
        end

        # The indices of the installations given to the constructor (nil
        # entries counted) with at least one grouped region.
        def grouped_lanes
          @all.each_index.select { |i| @all[i] && @groups.any? { |g| g.members.any? { |r| r.installation.equal?(@all[i]) } } }
        end

        # Dissolves every group and groups the current regions again.
        def refresh
          @groups.each(&:dissolve)
          @groups = []

          buckets = Hash.new { |h, k| h[k] = [] }
          listed = [] # [installation, region, program]
          @installations.each do |inst|
            inst.rebuild(regroup: false) if inst.stale?
            # Regions of an installation with resamplers may run at different
            # sample counts (inside and outside an oversampler), so there
            # only the n-th region of one shape in each installation group
            # (a Synth's lanes have the same graph: the same counts)
            seen = inst.resamples? ? Hash.new(0) : nil
            outputs = @roots_only ? inst.roots.map { |o| Plan.origin(o) } : nil
            inst.regions.each do |r|
              next if r.disabled
              next if outputs && outputs.none? { |o| o.equal?(r.root) }

              prog = r.program || r.precompile
              next unless prog

              listed << [inst, r, prog]
              shape = [prog.signature, prog.output_type]
              key = shape
              if seen
                key = shape + [seen[shape]]
                seen[shape] += 1
              end
              buckets[key] << r
            end
          end

          group_levels(buckets.each_value.select { |regions| regions.length > 1 })

          # Regions left alone may differ from others only by gains (x vs
          # x * c): their cores (ScaleMatch) share a bucket, and they are
          # padded to one shape (only these are looked at, so a Synth's
          # identical lanes cost nothing more)
          alone = buckets.each_value.select { |regions| regions.length == 1 }.map(&:first).to_h { |r| [r, true] }.compare_by_identity
          unless alone.length < 2
            loose = Hash.new { |h, k| h[k] = [] }
            cores = {}.compare_by_identity
            seen = {}.compare_by_identity
            listed.each do |inst, r, prog|
              next unless alone.key?(r)

              key, sites = prog.scale_core
              cores[r] = [key, sites]
              shape = [key, prog.output_type]
              if inst.resamples?
                counts = (seen[inst] ||= Hash.new(0))
                k = shape + [counts[shape]]
                counts[shape] += 1
                shape = k
              end
              loose[shape] << r
            end

            loose.each_value do |regions|
              next if regions.length < 2

              pad_to_shape(regions, cores)
              group_levels(regions.group_by { |r| r.program&.signature }.filter_map { |sig, same| same if sig && same.length > 1 })
            end
          end

          @generations = @installations.map(&:generation)
          self
        end

        private

        # Makes the groups of +shapes+ (lists of regions of one shape), split
        # by level, so no member of a group reads another through any path: a
        # region's level is how many regions of its own shape are in the
        # longest path below it.
        def group_levels(shapes)
          return if shapes.empty?

          shape_of = {}.compare_by_identity
          shapes.each_with_index { |list, k| list.each { |r| shape_of[r.root] = k } }
          level = {}.compare_by_identity
          @installations.each do |inst|
            seen = Array.new(shapes.length, 0)
            inst.each_input_first { |n| (k = shape_of[n]) && seen[k] += 1 }
            stacked = seen.map { |n| n > 1 }
            next if stacked.none?

            below = {}.compare_by_identity
            inst.each_input_first do |n|
              max = nil
              inst.layout_sources(n) do |src|
                b = below[src] or next
                if max.nil?
                  max = b
                elsif !max.equal?(b)
                  max = max.merge(b) { |_, x, y| x > y ? x : y }
                end
              end
              if (k = shape_of[n]) && stacked[k]
                l = (max && max[k]) || 0
                level[n] = l if l > (level[n] || 0)
                max = (max || {}).merge(k => l + 1)
              end
              below[n] = max if max
            end
          end

          waiting = waiting_roots
          shapes.each do |regions|
            regions.group_by { |r| [level[r.root] || 0, r.installation.resamples?] }.each do |(_, own), same|
              same.each_slice(LaneGroup::MAX_LANES) { |part|
                # (regions inside a resampler are read at other sizes than
                # the owner's block: they count their own)
                @groups << LaneGroup.new(part, own && @block.told? ? Block.new(told: false) : @block, waiting: waiting) if part.length > 1
              }
            end
          end
        end

        # The nodes only the later parts of a NodeSequence (#and_then) read, as
        # a Hash, or nil: nothing reads them until the part before ends.
        def waiting_roots
          later = nil
          @installations.each do |inst|
            seq = false
            inst.each_input_first { |n| seq ||= n.is_a?(GraphNode::NodeSequence) }
            next unless seq

            now = {}.compare_by_identity
            stack = inst.roots.to_a.dup
            while (n = stack.pop)
              next if now[n]

              now[n] = true
              first = n.is_a?(GraphNode::NodeSequence)
              inst.layout_sources(n) { |src|
                stack << src
                break if first
              }
            end
            inst.each_input_first { |x| (later ||= {}.compare_by_identity)[x] = true unless now[x] }
          end
          later
        end

        # Pads the programs of +regions+ (whose cores match; see
        # ScaleMatch) with `x * 1` where others have gains, so they lower to
        # the same words.  Each region's own sites count its earlier pads
        # too, so padding again is stable; if the padded signatures still
        # differ, the pads are removed again.
        def pad_to_shape(regions, cores)
          sigs = regions.map { |r| r.program.signature }
          return if sigs.uniq.length == 1

          own = regions.to_h { |r| [r, own_sites(r, cores[r][1])] }.compare_by_identity
          target = Hash.new(0)
          own.each_value { |s| s.each { |k, n| target[k] = n if n > target[k] } }
          regions.each do |r|
            pads = target.to_h { |k, n| [k, n - own[r][k]] }.reject { |_, n| n <= 0 }
            r.pad!(pads)
          end

          return if regions.map { |r| r.program&.signature }.compact.uniq.length == 1

          regions.each { |r| r.pad!(nil) }
        end

        # The gain sites of region +r+'s program without its own pads (the
        # program's sites count them).
        def own_sites(r, sites)
          s = Hash.new(0)
          sites.each { |k, n| s[k] = n - (r.pads&.[](k) || 0) }
          s
        end

        def generations_changed?
          return true if @generations.nil?

          i = 0
          while i < @installations.length
            return true unless @installations[i].generation == @generations[i]
            i += 1
          end
          false
        end
      end

      Kernels.register :plan_lanes, on: LaneGroup, as: :run_lanes, c: :run_lanes_c, ruby: :run_lanes_ruby,
        state: %i[kernel_state restore_kernel_state], tolerance: :kernel_tolerance, covers: %w[FastPlan.run_lanes]
    end
  end
end
