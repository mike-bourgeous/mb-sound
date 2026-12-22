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
          @lock.synchronize { (@fresh_members ||= []) << MemberBinding.new(self, k, group, refs) }
          k
        end

        # Called as a command changes or binds knob +k+
        # (Session::Knobs#knob_change, #wire_param, #learn): a copy's cell
        # that command named for the first time becomes the command's to undo,
        # and ones only looked up (a name completed, a listing) go back to
        # their groups.
        def settle_members(k)
          fresh = @lock.synchronize { @fresh_members.nil? || @fresh_members.empty? ? nil : @fresh_members.slice!(0..) } or return
          fresh.each do |b|
            b.knob.equal?(k) ? @session.note_undo_extra(b, false, true) : unbind_member(b.knob, b.group, b.refs)
          end
        end

        # Hands member knob +k+ back to its group (its value a turn already
        # on its way there): once it rests there, its copy reads the group's
        # cell again and +k+ goes.
        def release_member(k)
          rel = k.name.to_s.delete_prefix("#{@name}/")
          group = member_group(rel) or return
          refs = entry(rel)&.nodes || []
          return if refs.empty? || !@session.knob_named(k.name).equal?(k)

          @session.note_undo_extra(MemberBinding.new(self, k, group, refs), true, false)
          unbind_when_rested(k, group, refs)
        end

        # The knob of the group member path +path+ (relative or full) is in,
        # if the copies share one, or nil.
        def member_group(path)
          member_parts(relative(path).to_s).each { |g, _, _| (e = entry(g)) && e.knob && (return e.knob) }
          nil
        end

        # The number the printed code writes at +k+, a unison copy's own
        # cell, where that isn't the copy's: the block prints once, at the
        # first copy's numbers (`unison(3) { |p, i| p.saw.lp4(600 + i * 300)
        # }`).  Nil where the code holds +k+'s own.
        def printed_for(k)
          rel = k.name.to_s.delete_prefix("#{@name}/")
          member_parts(rel).each do |g, place, index|
            next if index == 0 || entry(g)
            first = entry("#{place}[0]#{g.delete_prefix(place)}")&.knob&.cell&.written
            return first if first.is_a?(Numeric) && !same?(first, k.cell&.written)
          end
          nil
        end

        # The undo participant of a copy's own cell: true while it has one.
        class MemberBinding
          attr_reader :group, :refs
          attr_accessor :knob

          def initialize(container, knob, group, refs)
            @container = container
            @knob = knob
            @group = group
            @refs = refs
          end

          def restore_undo_state(own)
            if own
              @container.send(:keep_member, self)
            else
              # (the same step turns it back to the group's value)
              @container.send(:unbind_when_rested, @knob, @group, @refs)
            end
          end
        end

        private

        # Binding +b+'s copy has a cell of its own again (undo of a revert,
        # redo of its first turn): the one the same step's turn already
        # made, or the one it had.
        def keep_member(b)
          name = b.knob.name
          @lock.synchronize { @fresh_members&.reject! { |x| x.knob.name == name } }
          if (k = @session.knob_named(name))
            k.when_rested { true } # (no longer on its way back)
            b.knob = k
          else
            @session.send(:restore_dropped_knob, name, b.knob)
            bind_member(b.knob, b.group, b.refs)
          end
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
            m = Regexp.last_match
            next unless Container.group_word?(word)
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

        def unbind_when_rested(k, group, refs)
          k.when_rested { same?(k.latest_value, group.latest_value) && unbind_member(k, group, refs) }
        end

        def unbind_member(k, group, refs)
          refs.each { |n, p| n.rebind_cell(p, k, group) }
          @lock.synchronize { @entries.delete(relative(k.name)) }
          @session.forget_knobs([k.name])
          true
        end
      end
    end
  end
end
