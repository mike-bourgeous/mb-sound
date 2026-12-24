module MB
  module Sound
    class Session
      # Taking sends and buses out (console `unfeed` and `unbus`; the
      # maintainer, 2026-12-23: "need a way to remove a bus", "unfeed would
      # match the un* pattern"; notes: buses.md, "Taking one out").
      #
      # A bus that goes takes everything of its own with it: what feeds it (a
      # track whose main out it was goes where the bus went), its own sends,
      # its mute and solo, and its place in the saved set.  Its sound fades
      # over Fades::DECLICK_SECONDS, as an `untrack`ed track's does, so an
      # echo doesn't ring on from a bus that is gone.  Until then it is one of
      # @leaving_buses, not of @buses, so nothing but the render sees it.
      module BusRemoval
        # Undo: whether bus +name+ is there, and what it was.
        BusPresence = Data.define(:name)
        Undo.subject BusPresence, snapshot: :bus_presence_snapshot, restore: :restore_bus_presence

        # A bus as it was: +state+ its Buses::BusState, +definition+ what the
        # set saves of it (Session#bus_definitions), +rows+ its own rows (a
        # RoutePlan, or nil), and +later+ the buses defined after it.  A change
        # that waits to bring one back has its Kept as its Change#target.
        Kept = Data.define(:state, :definition, :rows, :later)

        # Takes the sends of +name+ (a track, `bg` name, or bus) into +buses+
        # out, or all of them with none named, gliding, now or at a launch
        # point.  One undo step.  Returns the names of the buses.
        def unfeed(name, *buses, at: nil, on: nil, in: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)

          to, sends = coming_route(name)
          fed = sends.keys
          unless (wrong = buses - fed).empty? && !fed.empty?
            wrong.each { |b| check_bus_name(b, 'unfeed') }
            has = fed.empty? ? 'it has no sends' : "its sends: #{fed.map(&:inspect).join(', ')}"
            out = to && (buses.empty? || wrong.include?(to)) ? "; its main out is #{to.inspect} (its line says to: #{to.inspect})" : ''
            return MB::Sound.live_error(ArgumentError.new("unfeed #{[name, *buses].map(&:inspect).join(', ')}: #{has}#{out}"))
          end

          buses = fed if buses.empty?
          time = point.given? ? launch_time(point, [], default: nil) : start_time
          command("unfeed #{[name, *buses].map(&:inspect).join(', ')}") { buses.each { |b| remove_send(Name.send_knob(name, b), start_time: time) } }
          buses
        end

        # Takes bus +name+ out now (see the module comment), as one undo step.
        # Returns the Change.
        def unbus(name, start_time: nil)
          raise IOError, 'Session is closed' if @closed

          check_bus_name(name, 'unbus')
          readers = (bus_readers_of[name] || []) - [name]
          dest = bus_out(name)
          c = nil
          command("unbus #{name.inspect}") {
            cancel_bus_changes(name)
            (routed_names - [name]).each do |n|
              waiting_routes(n).each { |_, plan| plan.to = dest if plan.to == name }
              to, sends = coming_route(n)
              fed = sends.key?(name)
              next unless fed || to == name || bus_out(n) == name

              apply_route(Rows::RoutePlan.new(name: n, to: to == name || bus_out(n) == name ? dest : :keep, sends: fed ? { name => nil } : {}, part: true), time: start_time, kind: :send_row)
            end
            c = change(:unbus, name, start_time) { |_| take_bus_out(name) }
            drop_sound_of(name)
            unmute(name, start_time: start_time) if muted?(name)
            unsolo(name, start_time: start_time) if soloed?(name)
          }
          warn "unbus #{name.inspect}: #{readers.map(&:inspect).join(', ')} read#{'s' if readers.length == 1} it (a sidechain, or `bus(#{name.inspect})` in a graph), and will hear silence there" unless readers.empty?
          c
        end

        private

        def init_bus_removal
          @leaving_buses = []
        end

        # { name => Kept } of the buses that an undo brings back at its bar.
        def returning_buses
          @render_lock.synchronize { @changes.filter_map { |c| [c.subject, c.target] if c.target.is_a?(Kept) }.to_h }
        end

        # Drops what waits to land on bus +name+ (a new chain, a send into it):
        # undo issues it again.
        def cancel_bus_changes(name)
          @render_lock.synchronize {
            list = @changes.select { |c| (c.kind == :bus && c.subject == name) || (c.kind == :send && (c.subject == name || c.entry.data[:bus] == name)) }
            cancel_changes(*list)
            list.each { |c| note_command_cancel(c) }
          }
        end

        # Takes bus +name+ off the table on this frame; its sound fades out in
        # @leaving_buses.
        def take_bus_out(name)
          rows = nil
          b = @mutex.synchronize {
            @bus_defs.delete(name)
            @read_rows.delete(name)
            @bus_order = nil
            rows = @routes[name]
            @buses.delete(name)
          } or return
          @names.release(name)
          if rows
            put_route(name) { nil }
            drop_rows(rows.outs + rows.sends)
          end
          return if b.strip_level <= 0 && b.strip_ramp.nil?

          b.rows = rows
          length = MB::M.max((Fades::DECLICK_SECONDS * output.sample_rate).round, 1)
          b.strip_ramp = Fades::Ramp.after(b.strip_ramp, b.strip_level, 0.0, @landing_frame || @frame, length)
          b.wake_at = nil
          @mutex.synchronize { @leaving_buses << b }
        end

        # Forgets the buses that have faded out.  At the start of a span.
        def settle_leaving_buses
          left = false
          @mutex.synchronize {
            gone, @leaving_buses = @leaving_buses.partition { |b| b.asleep || b.strip_ramp.nil? }
            next if gone.empty?

            gone.each { |b| @bus_chain_copies.delete(b); @bus_shared_copies.delete(b) }
            @bus_order = nil
            left = true
          }
          sounds_changed! if left
        end

        def bus_presence_snapshot(subject)
          name = subject.name
          return nil unless bus?(name)

          Kept.new(state: bus_undo_snapshot(Buses::BusSubject.new(name)), definition: @mutex.synchronize { @bus_defs[name] }, rows: route_plan(name),
                   later: bus_names.drop_while { |n| n != name }.drop(1))
        end

        # Brings the bus back as it was before +original+ (with its chain built
        # anew, silent until something feeds it), or takes it out again.
        def restore_bus_presence(subject, original, time)
          name = subject.name
          kept = original.before
          if kept.nil?
            return change(:unbus, name, time, undoes: original.seq) { |_| take_bus_out(name) }
          end

          chain = with_build_numbers(kept.state.builds) { build_master(kept.state.block, description: kept.state.description, label: name.to_s, sound: kept.state.sound) }
          prepare_bus_chain(name, chain)
          change(:unbus, name, time, undoes: original.seq, graph: chain.chain_graph) { |t|
            next unless [nil, :bus].include?(@names.kind(name)) # (something else took the name meanwhile)

            @names.claim(name, :bus)
            bus_entry(name)
            @mutex.synchronize {
              @bus_defs[name] = kept.definition if kept.definition
              kept.later.each { |n| (x = @buses.delete(n)) && @buses[n] = x } # (in its old place)
            }
            start_bus_chain(name, chain, kept.state.block, t)
            land_rows(kept.rows, t) if kept.rows
          }.tap { |c|
            next unless c.is_a?(Changes::Change)
            c.target = kept
            c.container = chain.container
          }
        end
      end
    end
  end
end
