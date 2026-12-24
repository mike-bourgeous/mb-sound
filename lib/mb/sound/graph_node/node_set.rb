module MB
  module Sound
    module GraphNode
      # The nodes of a graph (with Tees) as GraphNode.graph lists them, for
      # caches of what a graph holds (Session::Strip#graph_node_set), that
      # can follow the structural changes announced for its nodes
      # (GraphNode.structure_changed_since) edge by edge instead of walking
      # the whole graph again.
      #
      # Why: in the maintainer's 2026-12-20 hardware test (notes 17-18),
      # every live cable landing on the init voice dropped out.  The
      # landing changed the structure of nodes in every lane, and the
      # render thread listed the nodes of every Session graph again to see
      # what a kept graph (design's stopped preview) must keep reading:
      # two walks of 1775 nodes, 14-16 ms of a 5.3 ms block on the Mac.
      # Following a cable's changes touches its few new nodes.
      #
      # It keeps each listed node's sources (as GraphNode.graph_source_list
      # gives them) and how many edges from listed nodes reach each node,
      # so a changed node's new sources add what they newly reach and its
      # dropped ones remove what nothing listed reaches anymore.  #follow
      # gives up (nil: walk again) where an edge would make #sources loop,
      # where finding that out would take a long walk, or for a graph whose
      # #sources looped when it was listed (GraphNode.graph_by_paths).
      # The structure check (Session::Strip.structure_check, on in every
      # spec) compares cached sets with fresh walks, so a wrong follow
      # fails the spec that makes it.
      class NodeSet
        # The most nodes #follow visits to see whether a new edge makes a
        # loop before it gives up.
        LOOP_CHECK_LIMIT = 4096

        EMPTY = [].freeze
        private_constant :EMPTY

        # The nodes, in .graph's order with later additions at the end
        # (listed again when asked after a #follow changed them, so a
        # follow costs what changed).
        def nodes
          if @stale_list
            seen = {}
            ids = @ids
            @nodes = (@nodes + @pending).select { |n| id = n.__id__; ids[id].equal?(n) && !seen.key?(id) && (seen[id] = true) }
            @pending = []
            @stale_list = false
          end
          @nodes
        end

        # The nodes by __id__ (__id__ => node).
        attr_reader :ids

        # The nodes the last #follow listed and those it took out (Arrays;
        # empty before one).
        attr_reader :added, :removed

        # Lists the nodes of the graph from +root+ (anything with #sources),
        # with +refs+ counting the edges into each node now (else at the
        # first #follow: on the thread that builds a graph, so the thread
        # that renders it doesn't).
        def self.of(root, refs: false)
          list, sources = GraphNode.graph_with_sources(root, true)
          set = new(root, list, sources)
          set.send(:refs) if refs
          set
        end

        # +nodes+ as GraphNode.graph lists them from +root+, and +sources+
        # the Hash of each one's sources the walk read (nil if the graph's
        # #sources looped: then #follow always gives up).
        def initialize(root, nodes, sources)
          @root = GraphNode.graph_key(root, true)
          @nodes = nodes
          @pending = []
          @stale_list = false
          @ids = {}
          nodes.each { |n| @ids[n.__id__] = n }
          @sources = sources
          @refs = nil
          @added = EMPTY
          @removed = EMPTY
          GraphNode.watch_structure(nodes)
        end

        # True if #follow can follow changes (the graph didn't loop).
        def followable?
          !@sources.nil?
        end

        # Brings the set up to date with structural changes to the nodes
        # with __ids__ +changed+ (GraphNode.structure_changed_since; those
        # not listed here don't change what the graph reaches).  Returns
        # self, or nil if it gave up (see the class description; the set
        # is then left half changed: walk the graph again).
        def follow(changed)
          return nil unless @sources

          @added = EMPTY
          @removed = EMPTY
          return self if changed.empty?

          refs = self.refs
          sources = @sources
          ids = @ids
          added = []
          removed = {}
          seen = {}
          changed.each do |id|
            next if seen.key?(id)

            seen[id] = true
            x = ids[id]
            next if x.nil? || !sources.key?(x) || removed.key?(x)

            old = sources[x]
            now = GraphNode.graph_source_list(x, true)
            next if same_list?(old, now)

            sources[x] = now
            now.each do |s|
              if sources.key?(s) && !removed.key?(s)
                refs[s] += 1
                # (a new edge to a node already listed: a loop if that node
                # reaches x)
                next if old.any? { |o| o.equal?(s) }
                return nil if reaches?(s, x)
              else
                return nil unless add(s, x, added, removed)
              end
            end
            old.each { |s| drop(s, removed) }
          end
          return self if added.empty? && removed.empty?

          # (a node may have gone and come back in one batch: it keeps its
          # place)
          unless removed.empty?
            # (not those listed and taken out again in this batch)
            @removed = removed.keys.select { |n| ids.key?(n.__id__) }
            removed.each_key { |n| ids.delete(n.__id__) }
            # (added by an earlier follow, gone again before anyone asked for the
            # list: a pad's reader on a lead's cutoff, which goes on to another
            # knob with every instrument the lead is given, kept them all)
            @pending.select! { |n| ids.key?(n.__id__) } unless @pending.empty?
            @stale_list = true
          end
          fresh = added.select { |n| sources.key?(n) && !ids.key?(n.__id__) }.uniq(&:__id__)
          unless fresh.empty?
            fresh.each { |n| ids[n.__id__] = n }
            GraphNode.watch_structure(fresh)
            @added = fresh
            @pending.concat(fresh)
            @stale_list = true
          end
          self
        end

        # Calls the block with every node listed upstream of listed node
        # +node+ (through its sources, +node+ not included), each once.
        def each_upstream(node)
          seen = { node => true }
          stack = [node]
          while (n = stack.pop)
            @sources[n]&.each do |s|
              next if seen.key?(s)

              seen[s] = true
              yield s
              stack << s
            end
          end
          nil
        end

        private

        # How many edges from listed nodes reach each node.
        def refs
          return @refs if @refs || @sources.nil?

          refs = Hash.new(0)
          @sources.each_value { |list| list.each { |s| refs[s] += 1 } }
          @refs = refs
        end

        def same_list?(a, b)
          return false unless a.length == b.length

          i = 0
          while i < a.length
            return false unless a[i].equal?(b[i])
            i += 1
          end
          true
        end

        # Lists +s+ (reached from changed node +x+ by a new edge) and
        # what it reaches that isn't listed; false where an edge loops
        # (see #follow).
        def add(s, x, added, removed)
          sources = @sources
          refs = @refs
          open = {}
          listed = ->(n) {
            sources[n] = GraphNode.graph_source_list(n, true)
            refs[n] = 1
            removed.delete(n)
            added << n
            open[n] = true
          }
          listed.(s)
          stack = [[s, 0]]
          until stack.empty?
            frame = stack.last
            list = sources[frame[0]]
            i = frame[1]
            if i < list.length
              frame[1] = i + 1
              c = list[i]
              if sources.key?(c) && !removed.key?(c)
                return false if open.key?(c)

                refs[c] += 1
                return false if reaches?(c, x)
              else
                listed.(c)
                stack << [c, 0]
              end
            else
              open.delete(frame[0])
              stack.pop
            end
          end
          true
        end

        # Takes one edge into +s+ away, removing +s+ (and what only it
        # reached) once no listed node reaches it.
        def drop(s, removed)
          sources = @sources
          refs = @refs
          stack = [s]
          while (n = stack.pop)
            next if removed.key?(n) || !sources.key?(n)

            r = refs[n] - 1
            if r > 0 || n.eql?(@root)
              refs[n] = r
              next
            end

            refs.delete(n)
            removed[n] = true
            sources.delete(n).each { |c| stack << c }
          end
        end

        # True if listed node +from+ reaches +to+ through sources, or if
        # finding out would visit more than LOOP_CHECK_LIMIT nodes.
        def reaches?(from, to)
          return true if from.eql?(to)

          seen = { from => true }
          stack = [from]
          while (n = stack.pop)
            list = @sources[n] or next
            list.each do |c|
              return true if c.eql?(to)
              next if seen.key?(c)

              seen[c] = true
              return true if seen.length > LOOP_CHECK_LIMIT

              stack << c
            end
          end
          false
        end
      end
    end
  end
end
