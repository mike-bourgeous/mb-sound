module MB
  module Sound
    class Session
      # Wires in the one order of a span (a spike, with Container::Run.enabled
      # alone): a `wire` line whose source reads a track or bus makes that
      # source, and the knob it moves, run after what it reads and before the
      # tracks that read the knob:
      #
      #     wire :"lead/lp4/cutoff", bus(:k).mono.abs, 4.oct   # :k, the source, the cutoff, :lead
      #
      # Nothing here is kept by hand: the rows and edges (Order) are read off
      # the wires listed on the knobs, and off the graphs that play, whenever
      # either changes (#order_wires), so `undo`, a new instrument, and a sound
      # that rings out need no word of their own.  Buses#bus_ranks orders them
      # with every other row, and Buses#render_routed runs them in its list
      # (#run_waiting).  Everything else, sources and knobs that wait for no
      # track, comes first, as before (Knobs#advance_knobs).
      module WireOrder
        # +waiting+ the Sources and Knobs that run in Buses' list, +edges+
        # [before, after] of each (a track or bus by name), +rows+ which
        # name's graph hears which through a wire (Rows::Row), +set+
        # { waiting => true } by identity.
        Order = Struct.new(:waiting, :edges, :rows, :set)

        # Every row by which something reads a track or bus.
        def heard_rows = @wire_order ? read_rows + @wire_order.rows : read_rows

        # True if +x+ (a Knob or a Source) waits for a track or bus.
        def waits?(x) = !@wire_order.nil? && @wire_order.set.key?(x)

        private

        def init_wire_order
          @wire_order = nil
          @wire_taps = false # (true once a source held here read a tap)
          @wire_order_key = [nil, nil, []]
        end

        # A reader of each knob that +graph+ (a player's input, a chain) reads:
        # looked up once, as it is added or as the first such wire is typed,
        # since going through a voice's graph takes milliseconds.  The graph
        # keeps the list.  (Readers, not their knobs: one that reads by name
        # goes on to the knob of another sound, Knob::Reader#go_on_to.)
        def knob_readers_of(graph, found = nil)
          graph.knob_readers ||= (found || graph_nodes(graph.nodes || [])).grep(GraphNode::Knob::Reader).uniq { |x| x.knob.__id__ }
        end

        # Gives the taps in the graph of a source held here the Session's sound.
        def hear_taps(graph)
          taps = graph.grep(GraphNode::BusTap::Channel).map(&:original_source).uniq
          return if taps.empty?

          # (a tap at another rate gets it before the Session's sound)
          GraphNode::Resample.apply_pending(graph.grep(GraphNode::Resample).select(&:oversample_pending))
          give_taps(taps, [graph[0]])
          @mutex.synchronize { taps.each { |t| @bus_only[t.source_name] << t.only if t.only } }
          spy_for(taps)
          @wire_taps = true
          playing_graphs.each_slice(2) { |_, g| knob_readers_of(g) }
          # (a slot's new content waits in a graph of its own; what it reads is its track's)
          with_render_lock { @changes.filter_map(&:graph) }.each { |g| knob_readers_of(g) if g.respond_to?(:knob_readers) }
        end

        # Brings the Order up to date, once the changes of a span have landed.
        def order_wires
          return unless @wire_taps

          key = @wire_order_key
          return if key[0] == Container::Run.wire_changes && key[1] == @walked_generation && plays_as?(key[2])

          @wire_order_key = [Container::Run.wire_changes, @walked_generation, playing_graphs]
          @wire_order = make_wire_order(@wire_order_key[2])
          cut_leaving_wires if @wire_order
          @running_version = nil
          @mutex.synchronize { @bus_order = nil }
        end

        # Where a wire that was taken out and still fades closes a loop with one
        # that came for it (`wire` the other way around), it goes at once.
        def cut_leaving_wires
          leaving = @wire_order.waiting.select { |x| x.is_a?(GraphNode::Knob) && x.moving_cables.length > x.cables.length }
          return if leaving.empty? || @mutex.synchronize { bus_ranks_for(bus_edges) }

          leaving.each(&:let_go)
          @wire_order = make_wire_order(@wire_order_key[2])
        end

        # (no knobs, no wires)
        def drop_wire_order
          @wire_order = nil
          @wire_order_key = [nil, nil, []]
          @mutex.synchronize { @bus_order = nil }
        end

        # [name, graph] of all that plays, flat.
        def playing_graphs
          @mutex.synchronize {
            @players.each_value.flat_map { |p| [p.name, p.input] } + @buses.each_value.flat_map { |b| b.chains.flat_map { |c| [b.name, c] } }
          }
        end

        def plays_as?(list)
          i = 0
          @mutex.synchronize {
            @players.each_value { |p|
              return false unless list[i].equal?(p.name) && list[i + 1].equal?(p.input)
              i += 2
            }
            @buses.each_value { |b| b.chains.each { |c|
              return false unless list[i].equal?(b.name) && list[i + 1].equal?(c)
              i += 2
            } }
          }
          i == list.length
        end

        def make_wire_order(graphs)
          # (Only a knob with a wire, or one that follows another, can wait.
          # The rest, thousands in a big set, are passed over without making an
          # object: this runs between two blocks, where the collector's work
          # for what it made took up to 72 ms.)
          can_wait = {}.compare_by_identity
          note = ->(k, _ = nil) { can_wait[k] = true if k.moved_by_another? }
          @awake_knobs.each(&note)
          i = 1
          while i < graphs.length
            knob_readers_of(graphs[i]).each { |r| note.(r.knob) }
            i += 2
          end
          readers = ->(k) { graphs.each_slice(2).filter_map { |name, g| name if knob_readers_of(g).any? { |r| r.knob.equal?(k) } }.uniq }
          edges = []
          waiting = {}.compare_by_identity # (thing => true, false while it is looked at)
          look = ->(x) {
            return waiting[x] if waiting.key?(x)
            waiting[x] = false
            before = wire_upstream(x).select { |b| b.is_a?(Symbol) || look.(b) }
            before.each { |b| edges << [b, x] }
            waiting[x] = before.any?
          }
          can_wait.each_key { |k|
            look.(k)
            names = nil
            k.wires_through_voices.each { |s| (names ||= names_moved_by(k, readers.(k))).each { |n| edges << [s, n] } if look.(s) }
            (names || names_moved_by(k, readers.(k))).each { |n| edges << [k, n] } if waiting[k]
          }
          waiting.select! { |_, v| v }
          return nil if waiting.empty?

          Order.new(waiting.keys.select { |x| x.is_a?(Container::Source) || @awake_knobs.any? { |k| k.equal?(x) } }, edges, heard_through(edges), waiting)
        end

        # What Source or Knob +x+ reads: Sources, Knobs, and tracks and buses
        # (by name).
        def wire_upstream(x)
          if x.is_a?(Container::Source)
            x.listens_to + x.graph.filter_map { |n|
              case n
              when GraphNode::BusTap::Channel then n.original_source.source_name
              when GraphNode::Knob::Reader then n.knob
              end
            }.uniq
          else
            wires = x.wires_in(self)
            [*wires.map { |w| placed(w).held }, *wires.map(&:amount).grep(GraphNode::Knob), *x.followed_knobs]
          end
        end

        # The names of the tracks and buses that knob +k+ moves: those reading
        # it as they play (+readers+), and the one it belongs to (a voice yet
        # to be built, a level, a send).
        def names_moved_by(k, readers = [])
          own = (row = send_named(k.name)) ? row.from : (sound_owner(k.name) if k.name.is_a?(Symbol))
          own ? readers | [own] : readers
        end

        # The rows of +edges+ from one name to another through what waits.
        def heard_through(edges)
          after = edges.group_by(&:first)
          edges.select { |a, _| a.is_a?(Symbol) }.flat_map { |from, first|
            seen = {}.compare_by_identity
            stack = [first]
            while (x = stack.pop)
              next if seen[x]
              seen[x] = true
              (after[x] || []).each { |_, y| stack << y } unless x.is_a?(Symbol)
            end
            points = first.graph.grep(GraphNode::BusTap::Channel).map(&:original_source).select { |t| t.source_name == from }.map(&:only).uniq
            seen.keys.grep(Symbol).product(points).map { |to, only| Rows::Row.new(from: from, to: to, point: only) }
          }
        end

        # Runs +x+, which waits, for this span: as #advance_knobs does.
        def run_waiting(x, frame, count)
          return x.begin_span(frame, count) unless x.is_a?(Container::Source)

          begin_bus_read(0)
          x.run(frame, count)
        end

        # [track or bus, name moved] of every wire there will be once what is
        # queued has landed: what a line typed now is checked against.
        def typed_wire_edges
          return [] unless @wire_taps

          cables_to_come.flat_map { |k, c, _| c.is_a?(Container::Wire) ? wire_taps(c.source).product(names_moved_by(k)) : [] }
        end

        # The names of the tracks and buses that a wire's +source+ reads.
        def wire_taps(source)
          graph_nodes(source.is_a?(Container::PerVoice) ? source.outside : [source]).grep(GraphNode::BusTap::Channel).map { |c| c.original_source.source_name }.uniq
        end

        # Raises if +source+ on knob +k+ would have a track wait for itself.
        def refuse_wire_loop(path, k, source)
          taps = wire_taps(source)
          return if taps.empty?

          names = names_moved_by(k)
          bad = taps.find { |t| !bus_acyclic?(names.map { |n| [t, n] }) }
          raise ArgumentError, "wire #{path.inspect}: #{names.map(&:inspect).join(', ')} would wait for #{bad.inspect}, which #{names.include?(bad) ? 'is itself' : "depends on #{names.map(&:inspect).join(', ')}"} (a loop)" if bad
        end
      end
    end
  end
end
