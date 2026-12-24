module MB
  module Sound
    class Session
      # The effects of a bus and of the master are a sound, as a track's
      # instrument is (bus-containers-1; the maintainer, 2026-12-23: "buses
      # should be containers using the same code that gives tracks knobs, if at
      # all possible"): a Container named by the bus, or :master, holds a knob
      # for every number in them.
      #
      #     bus(:verb) { |s| s.reverb(:hall, mix: 1) }
      #     turn :"verb/reverb/decay", 4
      #     master { |mix| mix.compress(threshold: -12.db).softclip }
      #     turn :"master/compress/threshold", -20.db
      #
      # Each chain carries its sound (Master::Chain#container) as a player
      # does, so what Sounds says of instruments holds for effects: a `bus`
      # line that waits for its bar has knobs of its own, the ones heard are
      # those of the chain that plays, a tail spilling over keeps its numbers,
      # and `undo` puts the sound before it back whole.  New code goes on with
      # the edits that a patch block typed again keeps (Container#go_on_from).
      #
      # What is a chain's own: it is built from its input bundle
      # (Master#build_master), and a number read as it builds is a new chain
      # (#rebuild_chain), which can't carry the running state.
      module ChainSounds
        # The name of the master chain's sound.
        MASTER = :master

        # True if +name+ is a bus or the master: its sound is a chain of
        # effects, with no clip, voices, or keys.
        def chain_name?(name) = name == MASTER || bus?(name)

        # What the set's documents, listings, and messages call the owner of
        # sound +name+: "track", "bus", or "master" (nil: a player).
        def sound_kind(name)
          return 'master' if name == MASTER
          return 'bus' if bus?(name)
          'track' if @arrangement&.tracks&.key?(name)
        end

        # The sounds a set document keeps, with their knobs: the tracks', the
        # buses', and the master's (not a console player's); a bus's too that an undo
        # brings back at its bar.
        def saved_sound?(name) = !sound_kind(name).nil? || returning_buses.key?(name)

        # Rebuilds the chain of bus +name+ (or the master's) with its sound as
        # it is, at +time+, else at LaunchPoint +point+ (the next bar by default
        # while something plays): for a number that is read as the chain is
        # built, and to clear its tails.  One that waits for its bar is built
        # again to land there in its place.  +fade+ is as for #bus.  Returns the
        # Change, or nil for a name without effects.
        def rebuild_chain(name, time: nil, point: LaunchPoint::NONE, fade: nil)
          waiting = @render_lock.synchronize { @changes.reverse_each.find { |x| x.subject == name && x.graph.is_a?(Master::ChainGraph) } }
          chain = waiting ? waiting.graph.chain : @mutex.synchronize { chains_of(name)&.last }
          return nil if chain.nil? || (chain.block.nil? && chain.preset.nil?)
          time = [time, waiting.time].compact.max if waiting

          new = build_master(chain.block, description: chain.description, label: name.to_s, preset: chain.preset, sound: chain.container)
          prepare_bus_chain(name, new) unless name == MASTER
          start_chain(name, new, time || launch_time(point, new.timeline_nodes), fade: fade)
        end

        # The undo participant of a `bus` or `master` line: what the set saves of
        # it (#chain_definition).
        class DefinitionStep
          def initialize(session, name)
            @session = session
            @name = name
          end

          def restore_undo_state(definition) = @session.send(:define_chain, @name, definition)
        end

        # Runs the block (a build of a chain as it was) with the knobs it reads as
        # it is built giving the numbers +values+ ({ knob => number }, from
        # #build_numbers) they had then.
        def with_build_numbers(values)
          values&.each { |k, v| k.build_value = v }
          yield
        ensure
          values&.each_key { |k| k.build_value = nil }
        end

        private

        # The numbers of the knobs that the chain of +name+ reads as it is built.
        def build_numbers(name)
          names = @arrangement&.build_knobs_of(name)
          names.filter_map { |n| (k = knob_named(n)) && [k, k.latest_value] }.to_h unless names.nil? || names.empty?
        end

        # In the running command: the sound of bus +name+ goes with it, as a
        # track's does with `untrack` (knobs others read stay).
        def drop_sound_of(name)
          knobs, kept = arrangement.untrack_knob_names(name)
          drop_knobs(knobs.reject { |n| sound_knob?(n) })
          drop_bindings(knobs)
          drop_container(name, keep: kept)
        end

        # The chains that play as +name+'s effects, the newest last, those before
        # it still handing over, or nil.  (@mutex held)
        def chains_of(name) = name == MASTER ? @master_chains : @buses[name]&.chains

        # Has +chain+ take over in +list+ (#chains_of) at timeline position
        # +time+, in place of one still waiting to.  Effects that had none pass
        # the sound on until then, but +fresh+ ones, which heard nothing before.
        # (@mutex held)
        def hand_over(list, chain, time, label:, fresh: false)
          list.unshift(build_master(nil, label: label).tap { |c| start_master_chain(c, @transport.position) }) if !fresh && list.none?(&:started)
          list.reject! { |c| !c.started }
          chain.start = time
          list << chain
        end

        # Takes those of +chains+ that are over out of +list+; true if any was.
        def drop_done_chains(chains, list)
          gone = false
          @mutex.synchronize { chains.each { |c| gone = true if master_chain_done?(c, list) && list.delete(c) } }
          gone
        end

        # Starts +chain+, built, as that of +name+ at +time+ (its rows and what its
        # line says stay).  Returns the Change.
        def start_chain(name, chain, time, fade: nil)
          chain.mode, chain.fade = master_mode(fade)
          to = name == MASTER ? {} : { to: bus_out(name) || :master }
          c = change(name == MASTER ? :master : :bus, name, time, data: { description: chain.description, fade: fade, **to }, graph: chain.chain_graph) { |t|
            name == MASTER ? start_master(chain, t) : start_bus_chain(name, chain, chain.block, t)
          }
          c.container = chain.container
          c
        end

        # A sound for a new chain of +name+, not its own yet (#take_chain_sound).
        def new_chain_sound(name)
          was = container?(name)
          loading = Arrangement::TrackKnobs.loading?
          Container.new(self, name, inner: Containers.every_track, after: was, cables: !was.nil? && !loading, lines: loading)
        end

        # Runs the block, which builds a chain, as a build of +sound+: numbers
        # in what it returns are its knobs, as in a track's patch.
        def building_chain_sound(sound, &block)
          with_new_sound(sound) { Arrangement.building_sound(sound.name, self, &block) }
        end

        # In the running command: the sound of +chain+, which +change+ starts, is
        # that name's from here, with the edits (but not where a set loads: they
        # were the other set's) and the knobs used elsewhere of the one before it, and +definition+ is what the set saves of it
        # (#chain_definition).
        def take_chain_sound(change, chain, definition)
          sound = change.container = chain.container
          name = sound.name
          sound.had_start = true
          was = container?(name)
          unless was.nil? || was.equal?(sound)
            Container.say(sound.go_on_from(was)) unless Arrangement::TrackKnobs.loading? # (a set's are as it says)
            arrangement.share_outside_knobs(name, was, sound)
          end
          before = chain_definition(name)
          define_chain(name, definition)
          note_undo_extra(@definition_steps[name] ||= DefinitionStep.new(self, name), before, definition)
          take_sound(name, sound)
          land_lines(name) if Arrangement::TrackKnobs.loading? # (a set's for a knob that only others read)
        end

        # What the set saves of the line of +name+: of a bus, its block, where it
        # plays into, and its description (Buses#bus_definitions); of the
        # master, its block and preset.
        def chain_definition(name)
          return [@master_block, @master_preset].freeze if name == MASTER
          @mutex.synchronize { @bus_defs[name] } || [nil, :master, nil].freeze
        end

        def define_chain(name, definition)
          if name == MASTER
            @master_block, @master_preset = definition
          elsif (back = returning_buses[name]) # (it waits for its bar)
            back.definition = definition
          else
            @mutex.synchronize { @bus_defs[name] = definition if @buses.key?(name) }
          end
        end

        # Yields each graph that runs a sound of its own beside the players:
        # its Container, and whether it is the one its name means (the newest
        # to land).  (@mutex held)
        def each_chain_sound(&)
          @buses.each_value { |b| yield_chain_sounds(b.chains, true, &) }
          @leaving_buses.each { |b| yield_chain_sounds(b.chains, false, &) }
          yield_chain_sounds(@master_chains, true, &) if @master_chains
        end

        def yield_chain_sounds(chains, here)
          last = chains.last
          chains.each { |c| yield c.container, here && c.equal?(last) if c.container }
        end
      end
    end
  end
end
