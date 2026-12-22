module MB
  module Sound
    class Session
      # One copy of a unison by itself (live knobs M5; the maintainer's
      # paths, 2026-12-19: `unison[3]`, counted from 0).  The copies of a
      # unison read one cell (:"lead/unison/lp4/cutoff").  Naming one copy
      # (`turn :"lead/unison[3]/lp4/cutoff", 900`, a scene's value, a cable)
      # makes a knob for it that *follows the group's*
      # (GraphNode::Knob#join) and has that copy's nodes read it
      # (GraphNode::Declared#rebind_cell: no re-plan), so nothing is heard
      # until something moves it.  A turn then sets it apart, and `revert`
      # has it follow the group again: both are ordinary knob changes, so
      # undo, takes, and snapshots need nothing of their own.
      class Container
        # The knob of the copy (or copies, one of a nested unison's indexes
        # given) that +path+ names, made on first use; nil if it names none.
        def member_knob(path)
          rel = relative(path).to_s
          return nil if (shared = Container.group_of(rel)) == rel

          name = Name.join(@name, rel)
          k = @session.knob_named(name)
          return k if k&.cell&.container.equal?(self)

          group = entry(shared)&.knob or return nil
          refs = member_refs(rel, group)
          return nil if refs.empty?

          c = group.cell
          k = @session.knob(name, nil, param: Container.widened(group.spec.param.with(name: name), group.latest_value)) or return nil
          k.start_at(group.latest_value)
          k.cell = GraphNode::Knob::Cell.new(container: self, path: name, kind: c && c.kind != :panel ? c.kind : :role,
                                             written: c&.written || group.latest_value, defined: c&.defined || group.latest_value)
          k.join(group, frame: @session.frame, glide: false)
          @session.with_render_lock { refs.each { |n, p| n.rebind_cell(p, group, k) } }
          refs.each { |n, p| note(@own_paths[n]&.[](p) || rel, k.cell.kind, k, n, n.declared[p], at: p) }
          k
        end

        # The knob copy knob +k+ follows when nothing sets it apart (the one
        # its copies share), or nil for any other knob.
        def group_knob(k)
          rel = k.name.to_s.delete_prefix("#{@name}/")
          shared = Container.group_of(rel)
          shared == rel ? nil : entry(shared)&.knob
        end

        # The number the printed code writes at copy knob +k+, whose unison's
        # block prints once, at the first copy's numbers
        # (`unison(3) { |p, i| p.saw.lp4(600 + i * 300) }`), where that isn't
        # +k+'s own; else nil.
        def printed_for(k)
          return nil if k.cell.nil? || k.joined_group
          first = group_knob(k)&.cell&.written
          first.is_a?(Numeric) && !same?(first, k.cell.written) ? first : nil
        end

        # Takes out the copies' knobs that only follow their group (a name
        # looked up, a `revert`): a build that starts has each copy read
        # the group's cell.  What plays reads them on until it is gone.
        def drop_joined
          names = @session.knobs.each_value.filter_map { |k| k.name if k.cell&.container.equal?(self) && k.joined_group && k.cables.empty? }
          return if names.empty?
          @session.forget_knobs(names)
          @lock.synchronize { names.each { |n| @entries.delete(relative(n)) } }
        end

        private

        # [[node, parameter name], ...] of the nodes +rel+ names that read
        # +group+ now.
        def member_refs(rel, group)
          want = rel.split('/')
          entry(Container.group_of(rel)).nodes.select { |n, p|
            own = p && @own_paths[n]&.[](p)
            own && n.cell_of(p) && own.split('/').zip(want).all? { |o, w| o == w || Container.group_of(o) == w } && reads?(n, p, group)
          }
        end

        def reads?(node, name, knob)
          slot = node.instance_variable_defined?(:@slot_cells) && node.instance_variable_get(:@slot_cells)&.[](name)
          slot ? slot[0].equal?(knob) : (node.cell_of(name).equal?(knob) || !GraphNode::Declared.readers_of(node.declared_value(name), knob).empty?)
        end
      end
    end
  end
end
