module MB
  module Sound
    class Session
      # What a snapshot (Knobs#snap) is besides its values: an undo subject,
      # and a line of Ruby that says them all, as `link` says its ranges
      # (format 45; the maintainer's GK2, 2026-12-24):
      #
      #     snap :dark, "pad/cutoff" => 400.0.hz, "pad/lp4/resonance" => 0.6
      #
      # The line remembers those values without turning a knob, so it can be
      # typed as well as saved.  A name in it that is no knob now (another
      # instrument on the track) keeps its number: `recall` passes it by until
      # there is one.
      module Snaps
        # Undo: the snapshot of a name, as it was ({ knob => value } or nil).
        SnapSubject = Data.define(:name)
        Undo.subject SnapSubject, snapshot: :snap_undo_snapshot, restore: :restore_snap_change
        Undo.claim :snap_undo_subject, order: 38 # (before the cables' and knobs' claims)

        # What moved a knob of a snapshot: the GraphNode::Knob::Follow it had.
        # The same one is taken up at each recall, so that a set that recalls
        # all night has one reader of its LFO, as undo does.
        class Move
          # +knob+ followed +follow+ then.
          def initialize(knob, follow)
            @serial = knob.serial
            @follow = follow
          end

          def label = @follow.label

          # True if a knob in +state+ (Knob#state_at) moves by it.
          def moves?(state) = state[0] == :follow && state[1].source.equal?(@follow.source)

          # Has +knob+ of +session+ move so again (+how+: Knob#refollow).  False
          # if it followed a knob that is gone.
          def take_up(knob, session, last:, **how)
            lead = @follow.source.knob if @follow.source.is_a?(GraphNode::Knob::Reader)
            now = lead && session.knob_named(lead.name)
            return false if lead && (now.nil? || now.equal?(knob))

            if knob.serial == @serial && now.equal?(lead)
              knob.refollow(@follow, last: last, **how)
            else
              # (the knob of another sound, or of a lead made again: a reader of its own)
              knob.follow(now || node, map: @follow.map, label: label, **how)
              state = knob.state_at(how[:frame])
              @serial = knob.serial
              @follow = state[1] if state[0] == :follow
              @follow.last = last
            end
            true
          end

          private

          # The node itself, whose branch the Follow reads.
          def node
            n = @follow.source
            n = n.owner_tee.sources.values[0] while n.is_a?(GraphNode::Tee::Branch)
            n
          end
        end

        # A snapshot: { knob name => number }, and in #moves what moved those
        # that followed something ({ knob name => Move }), whose number is
        # where they were.
        class Snapshot < Hash
          attr_reader :moves

          # Of the knobs in +list+ ({ name => knob }) on frame +frame+.
          def self.of(list, frame)
            states = list.transform_values { |k| k.state_at(frame) }
            values = list.to_h { |n, k| [n, states[n][0] == :follow ? k.value : states[n][1]] }
            self[values].with(states.filter_map { |n, st| [n, Move.new(list[n], st[1])] if st[0] == :follow }.to_h)
          end

          # +snap+ (one of these, or a plain Hash) with knob +old+ named +name+.
          def self.renamed(snap, old, name)
            named = ->(h) { h.to_h { |n, v| [n == old ? name : n, v] } }
            self[named.(snap)].with(snap.is_a?(Snapshot) ? named.(snap.moves) : {})
          end

          def with(moves)
            @moves = moves.freeze
            freeze
          end
        end

        # The width a saved `snap` line is broken at.
        LINE = 120

        # Remembers +values+ ({ name or path => value as typed }) as snapshot
        # +name+, from a set's line: a name that is no knob of the set keeps
        # its number (another kind of value is dropped).  Returns the names
        # that are no knobs.
        def load_snap(name, values)
          gone = []
          kept = values.to_h { |path, v|
            n = path.to_sym
            k = snap_knob(n)
            gone << n if k.nil?
            # (within the range the code gives the knob now)
            [n, k ? snap_value(name, k, v).clamp(*k.spec.range.minmax) : v]
          }
          snap(name, start_time: nil, values: kept.select { |_, v| v.is_a?(Numeric) })
          gone
        end

        # The set's `snap` lines.  The block says which knob names the set
        # has; +left+ is called with a snapshot's name and those it is without.
        # (a line has numbers; +moving+ is called with a snapshot's name and the
        # Moves of the knobs in it that it leaves out)
        def snap_lines(left = nil, moving = nil)
          snapshots.filter_map { |name, values|
            mine, others = values.partition { |n, _| yield n }
            left&.call(name, others.map(&:first)) unless others.empty?
            next if mine.empty? && !values.empty?

            moves = values.is_a?(Snapshot) ? values.moves.slice(*mine.map(&:first)) : {}
            moving&.call(name, moves) unless moves.empty?
            snap_line(name, mine)
          }
        end

        # +values+ as typed on a `snap` line, as { knob name => number }.
        def typed_snap(name, values)
          values.to_h { |path, v|
            k = param_knob(path)
            x = snap_value(name, k, v)
            low, high = k.spec.range.minmax
            if k.spec.clamp? && (x < low || x > high)
              raise ArgumentError, "snap #{name.inspect}: #{path.inspect} goes from #{k.typed_text(low)} to #{k.typed_text(high)} (got #{RubyValue.text(v) || v.inspect})"
            end
            [k.name, x]
          }
        end

        private

        # `snap :dark, "pad/cutoff" => 400.0.hz, ...`, broken where it is long.
        def snap_line(name, values)
          lines = [+"snap #{name.inspect}"]
          values.each { |n, v|
            k = knob_named(n)
            item = "#{n.to_s.inspect} => #{k ? exact_text(k, v) : v.inspect}"
            lines.last << ','
            lines.last.length + item.length + 1 > LINE ? lines << +"  #{item}" : lines.last << " #{item}"
          }
          lines.join("\n")
        end

        # The knob of exactly this name (a track's fader is made as it is asked
        # for), or nil.
        def snap_knob(name)
          k = param_knob(name)
          k if k.name == name
        rescue ArgumentError
          nil
        end

        # +v+, as typed, as knob +k+ holds it.
        def snap_value(name, k, v)
          x = knob_value(k, v)
          return x.to_f if x.is_a?(Numeric) && x.real?

          raise ArgumentError, "snap #{name.inspect}: #{k.name.inspect} takes a value like #{k.typed_text} (got #{v.inspect})"
        end

        def snap_change?(c) = c.kind == :snap

        def snap_undo_subject(c) = snap_change?(c) ? SnapSubject.new(c.subject) : nil

        def snap_undo_snapshot(subject) = @knob_lock.synchronize { @snapshots[subject.name] }

        # Puts the snapshot back to before +original+, or takes it out where
        # there was none.
        def restore_snap_change(subject, original, time)
          values = original.before
          change(:snap, subject.name, time, data: {}, undoes: original.seq) { |_t| put_snapshot(subject.name, values) }
        end

        def put_snapshot(name, values)
          @knob_lock.synchronize { values ? @snapshots[name] = values : @snapshots.delete(name) }
        end
      end
    end
  end
end
