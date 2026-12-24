module MB
  module Sound
    class Session
      # Which knobs the render thread walks (Knobs#advance_knobs): the
      # Session's own and those of every sound that plays or is a track's
      # newest (Sounds).
      #
      # There is no list of them.  What puts a knob in the walk or takes it out
      # goes through #change_walk, which notes that knob alone, on the thread
      # that does it.  A track being built makes a hundred knobs of a sound
      # nobody hears yet, and none of them is in the walk before the sound
      # lands: listing and sorting every knob of the set for each took up to
      # half of a 256-frame block with 24 tracks (knob-cost-1).
      #
      # - @knob_generation (Knobs#knob_generation) counts every change a panel
      #   may show, a cell or a knob of a sound being built among them.  For
      #   screens; nothing on the render thread lists knobs by it.
      # - #walk_generation counts what changes the walk, or which sound the
      #   names mean.  A landing counts it up a few times, a build doesn't.
      module KnobWalk
        # A number that changes when a knob comes into the walk or leaves it,
        # and when another sound of a track is heard: what a list of knobs the
        # render thread keeps goes by (Controls::Layer#sound_list).
        attr_reader :walk_generation

        # The knobs with a controller of their own (`cc:`) that a hand moves
        # now, in the order of #knobs in #heard_view: as they were made, but a
        # sound's knob that hides one of the Session's own has that one's place
        # if it is the earlier (two knobs may hold one cc: the first moves).
        def controller_knobs
          heard_view {
            sounds = sounds_meant
            places = {}.compare_by_identity
            @knob_lock.synchronize {
              @knobs.each_value { |k| places[k] = k.serial if k.cc && sounds.none? { |c| c.table.key?(k.name) } }
              sounds.each { |c| c.table.each_value { |k| places[k] = [k.serial, @knobs[k.name]&.serial].compact.min if k.cc } }
            }
            places.sort_by(&:last).map(&:first)
          }
        end

        private

        def init_knob_walk
          @walk_generation = 0
          # (the walk's changes since #left_the_walk last asked, by identity:
          # { knob that came => true if it was in the walk then }, { knob that
          # left => true })
          @walk_joined = {}.compare_by_identity
          @walk_gone = {}.compare_by_identity
          @walked_list = nil # (see #walked_knobs)
          @cabled_generation = 0
          @cabled_knobs = nil # ([@cabled_generation, Knob.cable_changes, the knobs]: #cabled_knobs)
        end

        # Runs the block, which puts +knobs+ into or takes them out of what the
        # walk covers (@knobs, a sound's table, @walked_sounds), and notes those
        # whose place changed.  Returns what the block does.  (@knob_lock held)
        def change_walk(*knobs)
          was = {}.compare_by_identity
          knobs.each { |k| was[k] = walked?(k) if k }
          out = yield
          moved = false
          was.each { |k, before|
            next if walked?(k) == before
            moved = true
            @cabled_generation += 1 if k.cables_itself?
            before ? leaves_walk(k) : joins_walk(k)
          }
          @walk_generation += 1 if moved
          @knob_generation += 1
          out
        end

        def joins_walk(k)
          @walk_joined[k] = !@walk_gone.delete(k).nil?
          # (one at rest wakes itself; #list_woken_knobs)
          @woken_knobs << k if k.awake?
        end

        def leaves_walk(k)
          @walk_gone[k] = true unless @walk_joined.delete(k) == false
        end

        # The knobs that were in the walk when this was last asked and aren't
        # now.
        def left_the_walk
          @knob_lock.synchronize {
            gone = @walk_gone
            @walk_gone = {}.compare_by_identity unless gone.empty?
            @walk_joined.clear
            gone.keys
          }
        end

        # True if the render thread walks knob +k+.  (@knob_lock held)
        def walked?(k) = @knobs[k.name].equal?(k) || @walked_sounds.any? { |c| c.table[k.name].equal?(k) }

        # Every knob in the walk, in the order they were made: for a walk made
        # anew (Knobs#list_awake_knobs), and to check it (each block, in specs:
        # kept while the walk is the same).  (@knob_lock held)
        def walked_knobs
          return @walked_list[1] if @walked_list && @walked_list[0] == @walk_generation
          (@walked_list = [@walk_generation, by_name(@knobs.values + @walked_sounds.flat_map { |c| c.table.values }, names: false).freeze])[1]
        end

        # Those in the walk with live cables of their own, in no order: looked
        # for again once a knob's cables changed, or one that has some came or
        # left (@cabled_generation).
        def cabled_knobs
          kept = @cabled_knobs
          changes = GraphNode::Knob.cable_changes
          return kept[2] if kept && kept[0] == @cabled_generation && kept[1] == changes
          found = []
          @knob_lock.synchronize {
            generation = @cabled_generation
            @knobs.each_value { |k| found << k if k.cables_itself? }
            @walked_sounds.each { |c| c.table.each_value { |k| found << k if k.cables_itself? } }
            @cabled_knobs = [generation, changes, found.freeze].freeze
          }
          found
        end
      end
    end
  end
end
