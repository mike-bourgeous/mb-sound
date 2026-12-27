require 'zlib'

module MB
  module Sound
    class Session
      # What a line with a bar to come (LaterLines) builds, built ahead of its
      # bar: the chain that `undo at: bar(9)` brings back to a bus or the master,
      # the rack slot's content, the graph of a track that `fadein :pad, at:
      # bar(9)` plays anew.  Measured in a set of 12 tracks at 256 frames
      # (5.3 ms a buffer): 4-31 ms, so on the render thread a dropout; what a
      # line does without a build takes 0.4-1.2 ms.
      #
      # A line that may build has +needs+: a Proc taking the line and giving a Need
      # for each graph, with things as they are now.  From NEAR its bar on, the scheduler thread
      # builds them, and again when they change (another line typed since).  At
      # the bar the render thread asks once more: with all of them there it runs
      # the line, whose builds find them (#built); else it tries again a span
      # later (LaterLines#land_later_lines).  A Session that renders builds where
      # the line lands, and gets the same sound: the noise of a graph built here
      # follows from the seed, the line's bar, and what it builds, whoever
      # builds it and when.
      module LineBuilds
        # A graph to build: +key+ says what it is ([a name, what it was built
        # from, ...], numbers and Strings), +build+ makes
        # it, for a start at the time it is given (whole notes).
        Need = Struct.new(:key, :build)

        # How far ahead (bars) of its bar a line's graphs are built.
        NEAR = Scheduler::MIN_LOOKAHEAD

        # The graph of Need +key+: for the line that lands now what was built
        # ahead, else what the block builds.
        def built(key, &build)
          return yield unless landing_line?
          graph, error = @landing_line.built&.delete(key) || make_graph(@landing_line, key, ->(_time) { build.call })
          raise error if error
          graph
        end

        # Compiles the code of +ready+ (#prepare_graph), player +name+'s from +time+
        # on, as #add does; not on the render thread.
        def warm_ahead(name, ready, copy, time)
          warm_graph(name, ready.nodes, copy, time, found: ready.found) unless @render_lock.mon_owned?
        end

        # The Needs of undoing or redoing (+verb+) the last +count+ steps that have
        # landed when line +l+ does.  (@render_lock held)
        def step_needs(verb, count, l)
          steps = verb == :undo ? undo_steps : redo_steps
          Array.new(count) { (i = landed_step(steps, l)) && steps.delete_at(i) }.compact.flat_map { |st| step_builds(st) }
        end

        private

        # What line +l+ needs as things are now.  (@render_lock held)  An error
        # here is the line's own, told where it lands.
        def needs_of(l)
          Session.with_context(session: self) { l.needs.call(l) }
        rescue StandardError
          []
        end

        def step_builds(step)
          list = step.changes.map { |c| current_issue(c) }.select { |c| c.before && c.entry&.status != :cancelled && snapshot?(c) }
          list.group_by { |c| snapshot_subject(c) }.filter_map { |subject, cs|
            next if subject.is_a?(Undo::PlayerSubject)
            build = Undo.subject_kind(subject).build or next
            first = cs.min_by(&:seq)
            Need.new([build.to_s, subject.to_h.values.join('/'), first.seq], ->(_time) { __send__(build, subject, first) })
          }
        end

        # What the undo of +original+ builds for +subject+ (its subject type's
        # +build+: Undo.subject).
        def restore_build(subject, original)
          build = Undo.subject_kind(subject).build
          built([build.to_s, subject.to_h.values.join('/'), original.seq]) { __send__(build, subject, original) }
        end

        # Has the scheduler thread build what the lines near their bar need
        # (live; the render lock held, once a buffer).
        def build_ahead
          near = @transport.position + @transport.bar_length * NEAR
          @later_lines.each do |l|
            break if l.time > near
            next if l.needs.nil? || l.building || l.looked == (seq = [@journal.last_seq, @change_landed_frame])
            l.looked = seq
            ask_builds(l)
          end
        end

        # False if line +l+ needs a graph that isn't there yet (it is asked for).
        def built_ahead?(l)
          return true if l.needs.nil? || !@realtime
          return false if l.building
          return true if needs_of(l).all? { |n| l.built&.key?(n.key) }
          !ask_builds(l) # (nobody is there to build it: here, then)
        end

        # Asks the scheduler thread for the graphs of line +l+.  False if there is
        # none.
        def ask_builds(l)
          l.building = true
          asked = @scheduler.background do
            needs = @render_lock.synchronize { @later_lines.any? { |x| x.equal?(l) } ? needs_of(l) : [] }
            had = l.built || {}
            GCQuiet.during { l.built = needs.to_h { |n| [n.key, had[n.key] || make_graph(l, n.key, n.build)] } }
          ensure
            l.building = false
          end
          l.building = false unless asked
          asked
        end

        # [the graph, nil], or [nil, the error] of a build that raised, told where
        # the line lands.
        def make_graph(l, key, build)
          graph = Session.with_context_fields(session: self, time: l.time, source: :schedule) {
            Internal.with_private_rng(Zlib.crc32("#{Internal.root_seed} #{l.word} #{l.time} #{key[0]} #{key[1]}")) { build.call(l.time) }
          }
          [graph, nil]
        rescue StandardError, ScriptError => e
          [nil, e]
        end
      end
    end
  end
end
