module MB
  module Sound
    module Plan
      # Boundary inputs shared by the regions of several installations
      # (a Synth's lanes): channel-wide controller nodes (Notes#cc, #bend,
      # #pressure, ...; see Notes.control_stream) that every lane reads
      # through its own Tee branches.  Without this, every consumer in every
      # lane reads its branch every block (about 100 branch reads per
      # fm_bass buffer).  With it, the owner (Synth) calls #begin_block
      # before sampling its lanes: each shared source is sampled once and
      # its buffer handed to every region that reads it (Region#gather), and
      # the Tee is skipped, like a region's direct source.
      #
      # A source is shared this way only if every branch of its one Tee is a
      # boundary input of a planned region in these installations (so no
      # unfused node reads a branch, and every reader reads the owner's
      # count; lanes containing resamplers are left out).  Regions that run
      # unfused replay the buffer to their nodes (Region#replay_unfused); if
      # something unusual happens mid-block (a rebuild, a disabled region),
      # #guard! puts the buffer on every branch of every shared source
      # (Tee::Branch#replay) until #end_block, so no reader advances a
      # source twice.  Sharing is recomputed whenever an installation
      # rebuilds.
      class SharedInputs
        # The sources sampled once per block (in order).
        attr_reader :sources

        # Blocks run with shared inputs (for specs and stats).
        attr_reader :blocks

        # +installations+: the lanes' Installations (nil entries for lanes
        # without plans).
        def initialize(installations)
          @installations = installations.compact
          @installations.each { |inst| inst.shared = self }
          @buffers = {}.compare_by_identity
          @held = {}.compare_by_identity # source => the number it held this block, or false (GraphNode::Held)
          @views = {}.compare_by_identity # source => GraphNode::FrozenView
          @sources = []
          @branches = []
          @generations = nil
          @active = false
          @guarded = false
          @blocks = 0
          @count = 0
          @index = {}.compare_by_identity # source => its place in #sources
          @sampling = {}.compare_by_identity # sources sampled, or being sampled, in this block
          @read_to = {}.compare_by_identity # how far a branch read a whole buffer (#read)
          @taken = {}.compare_by_identity # branches that read a short buffer this block (#read)
        end

        # The number shared source +src+ held for this block (a Float), or
        # nil (it moved, or holds no number; GraphNode::Held), as its lanes'
        # regions read it (Op::Input#held?).
        def held(src)
          @held[src] || nil
        end

        # The current block's (or #window's) buffer of shared source +src+
        # for a region reading it through +handles+ (Tee branches).  A buffer
        # is short only where the source ended (#begin_block), and a branch
        # gets a short one once, then nil, as from the source: a Tee past the
        # region asks again to fill the short block the region made of it,
        # and given the short buffer twice, the region played past the end or
        # raised.
        # A second read in the block goes on where the first stopped.
        def read(src, handles, count = @count)
          buf = @buffers[src]
          if buf && buf.length >= @count
            pos = @read_to[handles[0]] || 0
            return buf if pos == 0 && count >= buf.length && (@read_to[handles[0]] = buf.length)

            # (a reader that ended asks for more than the block: what it
            # gets isn't heard)
            pos = 0 if pos + count > buf.length
            @read_to[handles[0]] = pos + count
            return buf[pos...MB::M.min(pos + count, buf.length)].freeze
          end
          return buf if buf.nil?

          # (replayed already, by a node reading it unfused: #guard!)
          first = handles[0]
          return nil if @taken.key?(first) || (@guarded && first.replay.nil?)

          handles.each do |h|
            @taken[h] = true
            h.replay = GraphNode::Tee::Branch::ENDED if @guarded
          end
          buf
        end

        # True if shared source +src+ has nothing left +offset+ samples into
        # the current block (or #window).
        def over?(src, offset)
          buf = @buffers[src]
          buf.nil? || offset >= buf.length
        end

        # The samples asked for in the current block or #window.
        attr_reader :count

        # The buffers of the current block (source => buffer) while a block
        # is active, else nil (read by Region#gather).
        def buffers
          @active ? @buffers : nil
        end

        # True between #begin_block and #end_block.
        def active?
          @active
        end

        # True if +node+ is sampled here in the current block.
        def shared_node?(node)
          @active && @buffers.key?(node)
        end

        # True if +tee+'s source is shared in the current block (Synth's
        # skipped lanes don't read its branches).
        def shared_tee?(tee)
          @active && @buffers.key?(tee.sources[:input])
        end

        # Samples every shared source once for +count+ samples (refreshing
        # the list first if an installation changed), each after the shared
        # sources it reads.  Its region may leave the usual path
        # here (#guard!): each buffer goes on its branches as it is sampled.
        def begin_block(count)
          refresh if @installations.any?(&:stale?) || generations_changed?
          return if @sources.empty?

          @active = true
          @count = count
          @taken.clear unless @taken.empty?
          @read_to.clear
          @blocks += 1
          @buffers.clear
          @sampling.clear
          @sources.each { |src| fetch(src) }
        end

        # True if +src+ is shared in the current block, sampling it now if
        # the block hasn't yet (a region of the lanes that a lane group runs
        # while another shared input is sampled may read it first).
        def fetch(src)
          return true if @buffers.key?(src)

          i = @index[src]
          return false if i.nil? || @sampling[src]

          @sampling[src] = true
          buf = sample_whole(src, @count)
          # Shared read-only, as the Tee would share it
          buf = (@views[src] ||= GraphNode::FrozenView.new).of(buf) if buf && !buf.frozen?
          @buffers[src] = buf
          @held[src] = (src.respond_to?(:held_value) && src.held_value) || false
          arm_replay(i) if @guarded
          true
        end

        # Calls the block with #buffers showing +count+ samples from
        # +offset+ of the current block's buffers (read-only views), for a
        # Synth lane rendering part of a block (one woken mid-block or
        # split where it may fall asleep; see Synth#sample_skippable_lane).
        def window(offset, count)
          return yield if !@active || @buffers.empty?

          outer = @buffers
          views = {}.compare_by_identity
          outer.each { |src, buf| views[src] = window_of(buf, offset, count) }
          outer_count = @count
          outer_read = @read_to
          @read_to = {}.compare_by_identity
          @buffers = views
          @count = count
          # Replays #guard! left on branches hold the outer buffers: the
          # lane reads this window's part of them instead (protos-1: a lane
          # woken mid-block read a whole block's replay for its 600-sample
          # piece), whether or not it read its part of an earlier window,
          # and the lanes after it get the outer ones back.
          arm_replays if @guarded
          begin
            yield
          ensure
            @buffers = outer
            @count = outer_count
            @read_to = outer_read
            arm_replays if @guarded
          end
        end

        # Ends the block (clears any replays #guard! left unread).
        def end_block
          return unless @active

          if @guarded
            @branches.each { |list| list.each { |b| b.replay = nil; b.replay_held = nil } }
            @guarded = false
          end
          @active = false
        end

        # Puts the current block's buffer on every branch of every shared
        # source, so any reader this block (a region rebuilt or disabled
        # mid-block, an unfused node) reads it without sampling the source
        # again.  Called by Region and Installation when a block leaves the
        # usual path.
        def guard!
          return unless @active && !@guarded

          @guarded = true
          # (an open window's parts, then the outer buffers again: #window)
          arm_replays
        end

        # Puts the current buffers (the block's, or the open #window's) on
        # every branch of the sources sampled so far:
        # ENDED where the source is over, or for a branch that took its short
        # buffer (#read).
        def arm_replays
          @sources.each_index { |i| arm_replay(i) if @buffers.key?(@sources[i]) }
        end

        def arm_replay(i)
          src = @sources[i]
          buf = @buffers[src]
          held = @held[src]
          @branches[i].each { |b|
            b.replay = buf.nil? || @taken.key?(b) ? GraphNode::Tee::Branch::ENDED : buf
            b.replay_held = held
          }
        end
        private :arm_replays, :arm_replay

        # Recomputes which sources are shared (see the class description).
        def refresh
          @buffers.clear
          @held.clear
          @views.clear
          @sources = []
          @branches = []

          handles = Hash.new { |h, k| h[k] = [] }.compare_by_identity
          insts_of = Hash.new { |h, k| h[k] = {}.compare_by_identity }.compare_by_identity
          usable = @installations.reject { |inst| inst.resamples? || inst.rebuffers? }
          usable.each do |inst|
            inst.rebuild if inst.stale?
            inst.regions.each do |r|
              next if r.disabled
              prog = r.program || r.precompile
              next unless prog

              prog.inputs.each do |op|
                op.handles.each { |h| handles[op.source] << h unless handles[op.source].any? { |x| x.equal?(h) } }
                insts_of[op.source][inst] = true
              end
            end
          end

          shared = {}.compare_by_identity
          handles.each do |src, list|
            # Several installations (lanes) read it: channel-wide nodes.
            # A lane's own nodes stay with the lane (skipped lanes advance
            # them themselves; see Synth#skip_lane)
            next if insts_of[src].length < 2

            tees = list.map { |h| h.is_a?(GraphNode::Tee::Branch) ? h.owner_tee : nil }.uniq
            next unless tees.length == 1 && tees[0]

            tee = tees[0]
            next unless tee.sources[:input].equal?(src)
            # Unread branches (Installation#live_branches) don't count
            live = @installations[0].live_branches(tee)
            next unless live.length == list.length && live.all? { |b| list.any? { |h| h.equal?(b) } }

            shared[src] = live.dup
          end

          drop_read_outside(shared, usable)

          # A shared source may read another (a level moved by a riser the
          # voices read too): inputs first, as the layouts list them
          usable.each do |inst|
            break if shared.empty?

            inst.each_input_first do |n|
              next unless (live = shared.delete(n))

              @sources << n
              @branches << live
            end
          end

          @index.clear
          @sources.each_with_index { |src, i| @index[src] = i }
          @generations = @installations.map { |inst| inst.generation + inst.branch_generation }
          self
        end

        private

        # Takes out of +shared+ what something is made from that these lanes
        # read and something else reads too (a level made from the LFO, heard
        # in another track): that reader makes the source move outside this
        # block, through its Tee, and sampling it here once more ran it at
        # twice its speed.  Whatever kind of node the level is, and however it
        # was split (#tee, a multi-output node's outputs), it shows as a Tee
        # with a branch no lane reads.
        def drop_read_outside(shared, insts)
          return if shared.empty?

          tees = {}.compare_by_identity
          insts.each { |inst| inst.open_tees.each { |tee| tees[tee] = true } }
          return if tees.empty?

          # (each branch looked at once, however many lanes there are)
          read = {}.compare_by_identity
          insts.each { |inst| tees.each_key { |tee| inst.branches_read[tee]&.each { |b| read[b] = true } } }
          unread = insts.map(&:unread).compact.uniq
          reached = tees.keys.reject { |tee| tee.branches.all? { |b| read[b] || unread.any? { |u| u.call(b) } } }
          return if reached.empty?

          seen = {}.compare_by_identity
          while (n = reached.pop)
            next if seen.key?(n)

            seen[n] = true
            n.sources.each_value { |v| (v.is_a?(Array) ? v : [v]).each { |s| reached << s if s.respond_to?(:sources) } } if n.respond_to?(:sources)
            shared.delete(n)
          end
        end

        # +src+'s next +count+ samples: fewer only if it ended in them.  (A
        # node may give a short buffer and go on, and a Tee fills its reads
        # from the next ones.)
        def sample_whole(src, count)
          buf = src.sample(count)
          return buf if buf.nil? || buf.length >= count

          parts = [buf.dup]
          n = buf.length
          while n < count && (more = src.sample(count - n)) && !more.empty?
            parts << more.dup
            n += more.length
          end
          parts.length == 1 ? parts[0] : parts[0].concatenate(*parts[1..])
        end

        # The part of +buf+ a #window of +count+ samples from +offset+ shows:
        # short where the source ended in it, nil after that.
        def window_of(buf, offset, count)
          return buf if buf.nil? || (offset == 0 && buf.length <= count)
          return nil if offset >= buf.length

          buf[offset...MB::M.min(offset + count, buf.length)].freeze
        end

        def generations_changed?
          return true if @generations.nil?

          i = 0
          while i < @installations.length
            inst = @installations[i]
            return true unless inst.generation + inst.branch_generation == @generations[i]
            i += 1
          end
          false
        end
      end
    end
  end
end
