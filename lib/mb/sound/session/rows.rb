module MB
  module Sound
    class Session
      # The set's table of connections between its containers (live knobs M6):
      # every main out and send of a track, a `bg` player, or a bus is a Row
      # from it to a bus or the master, with its level and where it taps.  Each
      # container keeps its own graph, plan, mute, and ring-out; the Session
      # orders them by the rows (Buses#bus_ranks) and mixes along them
      # (Buses#render_routed).
      #
      # A row changes through the change queue: it lands at its command's
      # launch point with a glide of the send's length, one undo step with
      # what it came with (a track's line gives its sound and its routing
      # together).  While a main out moves there are two rows, the old one
      # fading out and the new one in; a row on its way out leaves the table
      # once it is silent (#settle_rows).
      module Rows
        # A connection from container +from+ (a name) to bus +to+ (nil for the
        # master): +level+ its level knob, or nil for a main out that passes
        # everything (unity, no multiplication); +point+ the knob of where it
        # taps a player (0 post-fader, 1 pre-fader, 2 pre-mute; nil for
        # post-fader), +gate+ the knob that mutes it with its level kept (nil
        # while it is on), +ends+ true on its way out,
        # +made+ true until the `feed` that made it lands.  A send's level is the
        # Session knob :"keys>verb" (Names.send_knob), its row's name too.
        Row = Struct.new(:from, :to, :level, :point, :gate, :ends, :made, keyword_init: true) do
          def muted? = !gate.nil? && gate.queued_state[1] == 0

          # Its level over span [+frame+, +frame+ + +count+) (a number or an
          # SFloat), 1 for a whole main out.
          def read(frame, count)
            v = level ? level.read(frame, count) : 1
            gate ? v * gate.read(frame, count) : v
          end
        end

        # What a send's amount goes over (up to +24 dB).
        SEND_RANGE = (0.0..16.0).freeze

        # The rows of one container: its main outs (+outs+, the last one its
        # own, others fading out; none for a trigger track) and its +sends+,
        # and +trigger+ (Buses#route).  Replaced, never changed, when rows
        # come or go: the render thread reads one without a lock.
        Route = Struct.new(:outs, :sends, :trigger, keyword_init: true) do
          # Where the main out goes: a bus's name, or nil for the master.
          def to = outs.last&.to

          # The send row to +bus+, on its way out or not, or nil.
          def row_to(bus) = sends.find { |r| r.to == bus }

          # The sends that stay.
          def kept_sends = sends.reject(&:ends)

          # The main out, while it is one row at unity (else nil: they glide).
          def whole_out = outs.length == 1 && outs[0].level.nil? ? outs[0] : nil

          # True if any send taps before the fader, or may.
          def taps? = sends.any?(&:point)

          # [from, to] of every row to a bus, those on their way out too.
          def edges = (outs + sends).filter_map { |r| [r.from, r.to] if r.to }
        end

        # What a container's rows are to be (#plan_route): +to+ its main out
        # (:keep to leave it), +sends+ { bus => [level, mode] } (nil to leave
        # them), the level a number, a name or node to follow, a
        # Knobs::KnobState (undo), or :keep, and after the mode true for a muted
        # one; +part+ true to leave the sends it doesn't name.  +own+ holds what
        # the line said of sends changed again while it waits (#keep_send).  A
        # change that waits has its plan as its Change#target (#waiting_routes).
        RoutePlan = Struct.new(:name, :to, :sends, :part, :own, keyword_init: true)

        # Undo: a container's rows as they were (a RoutePlan to land).
        RouteSubject = Data.define(:name)
        Undo.subject RouteSubject, snapshot: :route_undo_snapshot, restore: :restore_route_change

        # Restores the routing of a name that isn't playing (Session#note_undo_extra).
        RouteStep = Struct.new(:session, :name) do
          def restore_undo_state(plan) = session.send(:place_rows, plan)
        end

        # Makes +name+ a trigger track or a plain one again (Session#note_undo_extra),
        # with the rows it had: +state+ is #trigger_state.  The rows it leaves are
        # kept in the state on the other side of the step: a playing track's sends
        # came at their bar, after the step was noted.
        TriggerStep = Struct.new(:session, :name) do
          def restore_undo_state(state)
            state.across.rows = session.trigger_state(name).rows if state.across
            session.route(name, trigger: state.trigger)
            session.send(:place_rows, state.rows) unless state.trigger
          end
        end

        TriggerState = Struct.new(:trigger, :rows, :across)

        # Whether +name+ is a trigger track, and its rows, for #note_trigger.
        def trigger_state(name) = TriggerState.new(trigger_track?(name), route_undo_snapshot(RouteSubject.new(name)))

        # Notes in the running command that a track's line made +name+ a trigger
        # track, or a plain one again: +before+ is its #trigger_state before.
        def note_trigger(name, before)
          return if before.trigger == trigger_track?(name)

          after = trigger_state(name)
          after.across, before.across = before, after
          note_undo_extra(@trigger_steps[name] ||= TriggerStep.new(self, name), before, after)
        end

        # Puts back what #trigger_state gave, for a line that is refused.
        def take_back_trigger(name, state) = TriggerStep.new(self, name).restore_undo_state(state)

        # Puts +plan+ (a RoutePlan) in the table: with a change that lands at
        # +time+ (whole notes; now when nil) while +name+ is heard, at once
        # when it isn't.
        #
        # +after+ is the queued Change that starts the sound the routing came
        # with (a warm-up may hold it past its bar), +kind+ :send_row for a
        # change that is no part of a track's line.
        def apply_route(plan, time: nil, after: nil, kind: :route)
          name = plan.name
          unless route_heard?(name)
            before = route_undo_snapshot(RouteSubject.new(name))
            place_rows(plan)
            note_undo_extra(route_step(name), before, route_plan(name))
            return
          end
          data = {}
          data[:to] = plan.to || :master unless plan.to == :keep
          data[:send] = plan.sends.transform_values { |v, _| v.is_a?(Numeric) || v.is_a?(Symbol) ? v : 'a node' } if plan.sends
          route_change(kind, plan, time, data: data, follows: after)
          # (taken out by hand: a line that waits leaves it so)
          plan.sends.each { |bus, (level, _)| keep_send(name, bus, time, except: plan) if level.nil? } if plan.part
        end

        # Queues the change that lands +plan+.
        def route_change(kind, plan, time, **options)
          c = change(kind, plan.name, time, **options) { |t|
            land_rows(plan, t)
            # (a send changed by hand while this waited isn't this line's to undo)
            plan.own&.each_key { |bus| c.before.sends[bus] = [:keep, nil] if c&.before.respond_to?(:sends) }
          }
          c.target = plan if c.is_a?(Changes::Change)
          c
        end

        # The sends there are, by name, those muted alone with +muted+.
        def send_names(muted: false)
          @mutex.synchronize { @routes.values.flat_map(&:kept_sends) }.select { |row| !muted || row.muted? }.map { |row| Name.send_knob(row.from, row.to) }
        end

        # The sends that will be muted once what waits has landed, as [from, bus]
        # (for saving, as #coming_route).
        def coming_mutes
          routed_names
                .flat_map { |n| coming_route(n)[1].filter_map { |bus, (_, _, muted)| [n, bus] if muted } }
        end

        # `mute`/`unmute` on a send's name: off with its level kept, or on again,
        # gliding.  One undo step.  Returns a line saying what it did.
        def send_on(name, on, at: nil, start_time: nil)
          word = on ? 'unmute' : 'mute'
          unless (row = send_named(name))
            # (it comes with a line that waits: right after it)
            c, from, bus = send_coming(name)
            command("#{word} #{name.inspect}") { apply_route(RoutePlan.new(name: from, to: :keep, sends: { bus => [:keep, nil, !on] }, part: true), time: c.time, after: c, kind: :send_row) }
            return "#{word} #{name.inspect}: #{on ? 'on' : 'off'} as it comes, its level kept"
          end
          amount = "#{level_db(row.level.value).db_value} dB"
          return "#{word} #{name.inspect}: #{on ? 'on' : 'muted'} already (#{amount})" if row.muted? == !on

          time = start_time ? start_time.to_r : (at ? launch_time(at, [], default: nil) : nil)
          command("#{word} #{name.inspect}") { apply_route(RoutePlan.new(name: row.from, to: :keep, sends: { row.to => [:keep, nil, !on] }, part: true), time: time, kind: :send_row) }
          "#{word} #{name.inspect}: #{on ? "on at #{amount}" : "off, its #{amount} kept"}"
        end

        # `unwire` on a send's name: takes the send out, gliding.  One undo step.
        def remove_send(name, start_time: nil)
          c, from, bus = (row = send_named(name)) ? [nil, row.from, row.to] : send_coming(name)
          command("unwire #{name.inspect}") { apply_route(RoutePlan.new(name: from, to: :keep, sends: { bus => nil }, part: true), time: c ? c.time : start_time&.to_r, after: c, kind: :send_row) }
          name
        end

        private

        def init_rows
          @routes = {}
          @read_rows = {} # { reader => [Row, ...] }
          @gliding_rows = ::Set.new # (the names #settle_rows looks at)
          @route_steps = {}
          @trigger_steps = {}
          @dropped_sends = {} # { name => knob }: of sends taken out (#send_level_knob)
        end

        # The rows of graphs that read a container by name (`duck(:drums, only:
        # :kick)`, `bus(:verb)`; GraphNode::BusTap): from what they read to the
        # track, bus, or :master whose graph reads it, +point+ the node inside it
        # (nil for its whole sound).  They carry no level: the reader has its own.
        def read_rows = @read_rows.values.flatten(1)

        # Adds the row by which +to+'s graph reads +from+ (its node +only+);
        # returns it, or nil where there was one.
        def add_read(from, to, only)
          list = @read_rows[to] || []
          return nil if list.any? { |r| r.from == from && r.point == only }

          row = Row.new(from: from, to: to, point: only)
          @read_rows[to] = list + [row]
          row
        end

        def remove_read(row)
          list = @read_rows[row.to].reject { |r| r.equal?(row) }
          list.empty? ? @read_rows.delete(row.to) : @read_rows[row.to] = list
        end

        # (the same object each time: #note_undo_extra finds it by identity)
        def route_step(name) = @route_steps[name] ||= RouteStep.new(self, name)

        # Where bus +name+'s main out goes (a bus, or nil for the master).
        def bus_out(name) = @mutex.synchronize { @routes[name]&.to }

        # The row of the send from +name+ to +bus+, made silent where there is
        # none; nil where it would make a loop.
        def send_row(name, bus)
          row = @mutex.synchronize { @routes[name]&.row_to(bus) }
          return row if row
          return nil if route_loops?(RoutePlan.new(name: name, to: :keep, sends: { bus => [1.0, nil] }), beside: true)

          row = Row.new(from: name, to: bus, level: send_level_knob(name, bus), made: true)
          put_route(name) { |r| r ||= plain_route(name); Route.new(outs: r.outs, sends: r.sends + [row], trigger: r.trigger) }
          row
        end

        # The changes of +name+'s rows (nil: of every name's) that haven't
        # landed, in order, with their RoutePlans: lines, mutes, and what undo
        # and redo! put back.
        def waiting_routes(name = nil)
          @render_lock.synchronize { @changes.filter_map { |c| [c, c.target] if c.target.is_a?(RoutePlan) && (name.nil? || c.target.name == name) } }
        end

        # The names with rows, or with some that wait.
        def routed_names = @mutex.synchronize { @routes.keys } | waiting_routes.map { |_, plan| plan.name }

        # A send of +name+ to +bus+ was changed at +time+ (whole notes, nil for
        # now), after a line that waits gave it another: the line leaves it as
        # it is then.
        def keep_send(name, bus, time, except: nil)
          waiting_routes(name).each do |c, plan|
            next if plan.equal?(except) || plan.sends.nil? || (time && c.time && time > c.time) || plan.own&.key?(bus)

            plan.own = { **(plan.own || {}), bus => plan.sends[bus] }
            plan.sends = plan.sends.merge(bus => [:keep, nil])
          end
        end

        # ... and that change was undone: what the line said counts again (or
        # done again: it doesn't).
        def unkeep_send(name, bus)
          return keep_send(name, bus, nil) if waiting_routes(name).none? { |_, plan| plan.own&.key?(bus) }

          waiting_routes(name).each do |_, plan|
            next unless plan.own&.key?(bus)

            said = plan.own[bus]
            plan.own = plan.own.except(bus)
            plan.sends = said ? plan.sends.merge(bus => said) : plan.sends.except(bus)
          end
        end

        # The main out and sends +name+ will have once what waits has landed:
        # [to, { bus => [level, mode, muted] }], levels as #saved_level has them.
        def coming_route(name)
          r = @mutex.synchronize { @routes[name] } || plain_route(name)
          to = r.to
          sends = r.kept_sends.to_h { |row| [row.to, [saved_level(row.level), row.point ? row.point.queued_state[1].to_f : 0.0, row.muted?]] }
          waiting_routes(name).each do |_, plan|
            to = plan.to unless plan.to == :keep
            next if plan.sends.nil?

            was = sends
            sends = plan.part ? was.dup : {}
            plan.sends.each do |bus, (level, mode, muted)|
              next sends.delete(bus) if level.nil?
              next if level == :keep && was[bus].nil?

              had = was[bus] || [0.0, 0.0, false]
              level = level.mode == :follow ? saved_follow(level.value.source) : level.value if level.is_a?(Knobs::KnobState)
              level = saved_follow(level) if level.is_a?(GraphNode)
              sends[bus] = [level == :keep ? had[0] : level, mode || had[1], muted.nil? ? had[2] : muted]
            end
          end
          [to, sends]
        end

        # True while a player of +name+ (or its armed monitor) is there to
        # hear a jump of its rows, or +name+ is a bus.
        def route_heard?(name)
          @mutex.synchronize { @buses.key?(name) || @players.each_value.any? { |p| p.name == name || Session::Name.monitored(p.name) == name } }
        end

        # A route for +name+ with nothing said: to the master, no sends.
        def plain_route(name) = Route.new(outs: [Row.new(from: name, to: nil)], sends: [], trigger: false)

        # The rows of +name+ as a RoutePlan that lands them as they are (levels
        # as KnobStates; a ramp counts as its end), nil without any.
        def route_plan(name)
          r = @mutex.synchronize { @routes[name] } or return nil
          frame = @landing_frame || @frame
          sends = r.kept_sends.to_h { |row|
            mode, value = row.level.state_at(frame)
            [row.to, [Knobs::KnobState.new(mode: mode, value: value), row.point ? row.point.state_at(frame)[1].to_f : 0.0, row.gate ? row.gate.state_at(frame)[1] == 0 : false]]
          }
          RoutePlan.new(name: name, to: r.to, sends: sends)
        end

        # (a trigger track has none to put back: what lands on it changes nothing,
        # and a plan of none would take out those it gets as a plain one)
        def route_undo_snapshot(subject)
          return RoutePlan.new(name: subject.name, to: :keep) if trigger_track?(subject.name)

          route_plan(subject.name) || RoutePlan.new(name: subject.name, to: nil, sends: {})
        end

        def restore_route_change(subject, original, time)
          # (what is typed before it lands changes it: #keep_send; one that never
          # landed has nothing to put back)
          plan = original.before&.dup || RoutePlan.new(name: subject.name, to: :keep)
          plan.own = nil
          if original.target.is_a?(RoutePlan) && original.target.part
            original.target.sends.each { |bus, (level, _)| unkeep_send(subject.name, bus) if level.nil? }
          end
          route_change(original.kind, plan, time, data: plan.to == :keep ? {} : { to: plan.to || :master }, undoes: original.seq)
        end

        # Replaces the route of +name+ with the one the block gives for it
        # (nil: takes it out).  Returns it.
        def put_route(name)
          @mutex.synchronize {
            r = yield(@routes[name])
            r ? @routes[name] = r : @routes.delete(name)
            @bus_order = nil
            @trigger_routes = @routes.each_value.any?(&:trigger)
            r
          }
        end

        # The rows of +plan+ at once, with no glide: for a name nobody hears.
        def place_rows(plan)
          name = plan.name
          sends = plan.sends&.compact&.map { |bus, (level, mode, muted)|
            if level == :keep
              row = @routes[name]&.row_to(bus) or next
              @send_knobs.reject! { |k| k.equal?(row.gate) } if row.gate
              row.gate = muted ? gate_knob(name, bus, 0.0) : nil
              next row
            end

            row = Row.new(from: name, to: bus, level: send_level_knob(name, bus), point: (tap_knob(name, bus, mode) if mode > 0), gate: (gate_knob(name, bus, 0.0) if muted))
            set_row_level(row.level, level, smooth: 0)
            row
          }&.compact
          old = @mutex.synchronize { @routes[name] }
          put_route(name) { |r|
            r ||= plain_route(name)
            list = sends || r.sends
            if plan.part # (the others stay, each in its place)
              list = r.sends.filter_map { |row| plan.sends.key?(row.to) ? sends.find { |x| x.to == row.to } : row } | sends
            end
            Route.new(outs: plan.to == :keep ? r.outs : [Row.new(from: name, to: plan.to)], sends: list, trigger: r.trigger)
          }
          drop_rows((sends && old ? old.sends : []) + (plan.to != :keep && old ? old.outs : []))
          solo_rows
        end

        # True if the rows of +plan+ make a loop, in place of those of its name
        # or (+beside+) beside them.
        def route_loops?(plan, beside: false)
          @mutex.synchronize {
            r = @routes[plan.name]
            to = plan.to == :keep ? r&.to : plan.to
            had = r ? r.kept_sends.map(&:to) : []
            sends = plan.sends ? plan.sends.reject { |bus, (level, _)| level.nil? || (level == :keep && !had.include?(bus)) }.keys : had
            sends |= had - plan.sends.keys if plan.part
            tos = [to, *sends].compact
            edges = bus_edges(except: beside ? nil : plan.name) + tos.map { |bus| [plan.name, bus] }
            bus_ranks_for(edges).nil?
          }
        end

        # Lands +plan+ on this frame: each row glides to its level, those the
        # plan leaves out to silence, new ones from it.
        def land_rows(plan, time)
          name = plan.name
          r = @mutex.synchronize { @routes[name] } || plain_route(name)
          return if r.trigger # (made a trigger track while the line waited)

          if route_loops?(plan, beside: true) # (old and new rows can't sound together: no glide)
            cut_ending_rows
            return place_rows(plan) if route_loops?(plan, beside: true)
          end
          r = @mutex.synchronize { @routes[name] } || r
          frame = @landing_frame || @frame
          outs = r.outs
          if plan.to != :keep && !(r.whole_out && r.to == plan.to)
            own = outs.find { |row| row.to == plan.to } || Row.new(from: name, to: plan.to, level: out_knob(name, plan.to, 0.0))
            outs = outs - [own] + [own] # (the last is the container's own)
            outs.each do |row|
              row.level ||= out_knob(name, row.to, 1.0)
              row.ends = !row.equal?(own)
              row.level.set(row.ends ? 0.0 : 1.0, frame: frame)
            end
          end
          sends = r.sends
          if plan.sends
            new = plan.sends.select { |_, (level, _)| level && level != :keep }.keys
            sends += (new - sends.map(&:to)).map { |bus| Row.new(from: name, to: bus, level: send_level_knob(name, bus)) }
            sends.each do |row|
              next if plan.part && !plan.sends.key?(row.to)

              level, mode, muted = plan.sends[row.to]
              next end_send(row, frame) if level.nil?
              next if level == :keep && row.ends # (taken out by hand as this lands)

              muted = false if row.ends && muted.nil?
              row.ends = false
              set_row_level(row.level, level, frame: frame, time: time) unless level == :keep
              row.gate ||= gate_knob(name, row.to, 1.0) if muted
              row.gate&.set(muted ? 0.0 : 1.0, frame: frame) unless muted.nil?
              next if mode.nil?

              row.point ||= tap_knob(name, row.to, 0.0) if mode > 0
              row.point&.set(mode.to_f, frame: frame)
            end
          end
          put_route(name) { Route.new(outs: outs, sends: sends, trigger: r.trigger) }
          @gliding_rows << name
          solo_rows
        end

        # Takes send +row+ out from frame +frame+: it fades by its gate, whatever
        # turns its level meanwhile, and leaves the table once silent.
        def end_send(row, frame)
          row.ends = true
          row.gate ||= gate_knob(row.from, row.to, 1.0)
          row.gate.set(0.0, frame: frame)
          @gliding_rows << row.from
        end

        # Drops the rows fading out, at once.
        def cut_ending_rows
          @gliding_rows.each do |name|
            r = @mutex.synchronize { @routes[name] } or next
            gone = (r.outs + r.sends).select(&:ends)
            next if gone.empty?

            put_route(name) { Route.new(outs: r.outs - gone, sends: r.sends - gone, trigger: r.trigger) }
            drop_rows(gone)
          end
        end

        # (what a solo keeps heard follows the rows: Buses#solo_reach)
        def solo_rows
          @render_lock.synchronize { apply_strip(nil) } unless @soloed.empty?
        end

        # The level knob of the main out from +name+ to +to+, at +value+.
        def out_knob(name, to, value) = row_knob(Name.send_knob(name, to || :master), 0.0..1.0, value)

        # Sets level knob +k+ to +level+ (see RoutePlan).
        def set_row_level(k, level, frame: @frame, time: @transport.position, smooth: nil)
          case level
          when Knobs::KnobState
            level.mode == :follow ? k.refollow(level.value, frame: frame) : k.set(level.value, frame: frame, smooth: smooth)
          else apply_turn(k, level, frame, time, over: nil, curve: nil, smooth: smooth)
          end
        end

        # Takes rows that have faded out off the table, and a main out that has
        # come up back to unity.  At the start of a span; nothing to do unless
        # something glides.
        def settle_rows
          @gliding_rows.delete_if do |name|
            r = @mutex.synchronize { @routes[name] } or next true
            rows = r.outs + r.sends
            next false if rows.any? { |row| (row.level&.moving? && r.outs.include?(row)) || row.gate&.moving? }

            rows.each { |row| row.gate = nil if row.gate && row.gate.value == 1 && @send_knobs.reject! { |k| k.equal?(row.gate) } }

            gone = rows.select { |row| row.ends && (row.gate || row.level).value == 0 }
            full = r.outs.length - (r.outs & gone).length == 1 ? (r.outs - gone).select { |row| row.level && row.level.value == 1 } : []
            next true if gone.empty? && full.empty?

            outs = (r.outs - gone).map { |row| full.include?(row) ? Row.new(from: row.from, to: row.to) : row }
            put_route(name) { Route.new(outs: outs, sends: r.sends - gone, trigger: r.trigger) }
            drop_rows(gone + full)
            true
          end
        end

        # A row's knob, read a span at a time with the sends' (@send_knobs).
        def row_knob(name, range, value = 0.0)
          rate = output_open? ? sample_rate : 48000
          @render_lock.synchronize {
            # (at +value+ from the start: a change landing on this frame took the
            # place of one set here, so what glided from 1 stepped from 0)
            k = GraphNode::Knob.new(name, value, session: self, sample_rate: rate, frame: @frame, range: range)
            @send_knobs << k
            k
          }
        end

        # The Session knob of the amount of the send from +name+ to +bus+ (made
        # at 0, silent), on the sends' taper.
        def send_level_knob(name, bus)
          full = Name.send_knob(name, bus)
          @render_lock.synchronize {
            k = @knob_lock.synchronize { @knobs[full] }
            unless k
              # (the one it had, if it was a send before: the undo steps of its
              # turns are that knob's)
              had = @dropped_sends[full]
              had&.restart(0.0)
              k = had || GraphNode::Knob.new(full, 0.0, session: self, sample_rate: output_open? ? sample_rate : 48000, frame: @frame, range: SEND_RANGE, curve: :send)
              @knob_lock.synchronize { change_walk(k) { @knobs[full] = k } }
            end
            @send_knobs << k unless @send_knobs.any? { |x| x.equal?(k) }
            k
          }
        end

        # The knob that mutes the send from +name+ to +bus+, at +value+.
        def gate_knob(name, bus, value) = row_knob(Name.send_gate_knob(name, bus), 0.0..1.0, value)

        # The knob of where the send from +name+ to +bus+ taps, at +mode+.
        def tap_knob(name, bus, mode) = row_knob(Name.send_mode_knob(name, bus), 0.0..2.0, mode.to_f)

        # Forgets the knobs of +rows+.
        def drop_rows(rows)
          used = @mutex.synchronize { @routes.each_value.flat_map { |r| r.sends.flat_map { |row| [row.level, row.point, row.gate] } } }
          list = rows.flat_map { |r| [r.level, r.point, r.gate] }.compact.reject { |k| used.any? { |u| u.equal?(k) } }
          return if list.empty?

          @render_lock.synchronize {
            @send_knobs.reject! { |k| list.any? { |o| o.equal?(k) } }
            # (one with a controller stays for the next send of its name)
            @knob_lock.synchronize { list.each { |k|
              next unless k.cc.nil? && @knobs[k.name].equal?(k)

              change_walk(k) { @knobs.delete(k.name) }
              @dropped_sends[k.name] = k
            } }
          }
        end
      end
    end
  end
end
