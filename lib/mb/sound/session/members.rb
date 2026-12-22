module MB
  module Sound
    class Session
      # One copy of a unison turned on its own (live knobs M5; the
      # maintainer's paths, 2026-12-19: `unison[3]`, counted from 0).  The
      # copies of a unison read one cell (:"lead/unison/lp4/cutoff"), so one
      # turn moves all of them; the first command naming one copy
      # (`turn :"lead/unison[3]/lp4/cutoff", 900`) gives it a cell of its
      # own at the group's value, which that copy's nodes then read
      # (GraphNode::Declared#rebind_cell: no re-plan).  From then on turns
      # of the group leave that copy where it is, until a `revert` of it
      # hands it back.  The cell saves and prints as any other
      # (`knob :"lead/unison[3]/lp4/cutoff", ...`).
      class Container
        # The knob of member path +path+ (relative), made on first use: nil
        # if it names no copy of a group's parameter.
        def member_knob(path)
          rel = relative(path).to_s
          name = Name.join(@name, rel)
          k = @session.knob_named(name)
          return k if k&.cell&.container.equal?(self)

          group, refs = member_refs(rel)
          return nil if group.nil?

          v = group.latest_value
          p = group.spec.param
          k = @session.knob(name, nil, param: Container.widened(p.with(name: name), v)) or return nil
          c = group.cell
          k.cell = GraphNode::Knob::Cell.new(container: self, path: name, kind: c && c.kind != :panel ? c.kind : :role, written: c&.written || v, defined: c&.defined || v)
          bind_member(k, group, refs)
          @session.note_undo_extra(MemberBinding.new(self, k, group, refs), false, true)
          k
        end

        # Hands member knob +k+ back to its group: its copy reads the
        # group's cell again (once +k+'s glide there is over), and +k+ goes.
        # False for a knob that isn't a member of its own, or whose copy the
        # code itself gave another number.
        def release_member(k)
          rel = k.name.to_s.delete_prefix("#{@name}/")
          group = member_group(rel) or return false
          refs = entry(rel)&.nodes || []
          return false if refs.empty? || !@session.knob_named(k.name).equal?(k)

          @session.note_undo_extra(MemberBinding.new(self, k, group, refs), true, false)
          k.when_rested { unbind_member(k, group, refs) unless !same?(k.latest_value, group.latest_value) }
          true
        end

        # The undo participant of a copy's own cell: true while it has one.
        class MemberBinding
          def initialize(container, knob, group, refs)
            @container = container
            @knob = knob
            @group = group
            @refs = refs
          end

          def restore_undo_state(own)
            if own
              @container.session.send(:restore_dropped_knob, @knob.name, @knob)
              @container.send(:bind_member, @knob, @group, @refs)
            else
              @container.send(:unbind_member, @knob, @group, @refs)
            end
          end
        end

        private

        # The group's knob for member path +rel+
        # ("unison[3]/lp4/cutoff"), or nil.
        def member_group(rel)
          member_parts(rel).each { |g, _, _| (e = entry(g)) && e.knob && (return e.knob) }
          nil
        end

        # [group knob, [[node, parameter name], ...]] of member path +rel+.
        def member_refs(rel)
          member_parts(rel).each do |g, place, index|
            e = entry(g) or next
            next unless e.knob
            nodes = e.nodes.select { |n, p| p && (m = member_of(n)) && m.group == place && m.index == index }
            return [e.knob, nodes] unless nodes.empty?
          end
          nil
        end

        # The ways to read +rel+ as a member's path: [[group path, group's
        # place, index], ...].
        def member_parts(rel)
          out = []
          rel.scan(/([A-Za-z_]\w*)\[(\d+)\]\//) do |word, i|
            next unless GROUP_WORDS.include?(word.sub(/\d+\z/, ''))
            m = Regexp.last_match
            out << ["#{m.pre_match}#{word}/#{m.post_match}", "#{m.pre_match}#{word}", i.to_i]
          end
          out
        end

        def bind_member(k, group, refs)
          @session.with_render_lock {
            refs.each { |n, p| n.rebind_cell(p, group, k) }
          }
          refs.each { |n, p| note(k.name.to_s.delete_prefix("#{@name}/"), k.cell&.kind || :role, k, n, n.declared[p]) }
        end

        def unbind_member(k, group, refs)
          refs.each { |n, p| n.rebind_cell(p, k, group) }
          @lock.synchronize { @entries.delete(relative(k.name)) }
          @session.forget_knobs([k.name])
        end
      end
    end
  end
end
