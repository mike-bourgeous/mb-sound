module MB
  module Sound
    class Session
      # Each sound a track is given owns its knobs (the maintainer,
      # 2026-12-22: "Each sound owns its knobs").
      #
      # An instrument given to a track is a sound: a Container with knobs of
      # its own (Container#table), its panel, its inner numbers, its live
      # cables and their amounts.  The graph built with it carries it
      # (Player#container), so what lands, waits, is cancelled, or comes back
      # by undo has its knobs with it, and there is nothing to put back.
      #
      #     track :lead, seq(A2, C3, E3).n8.loop, L.inst.acid; bg :lead
      #     track :lead, L.inst.house_bass   # waits for the bar
      #     # until then two sounds have a :"lead/cutoff"
      #
      # So a name under a track means one of two knobs:
      #
      # - the newest sound's, for a line typed: it is the instrument just given
      #   (`turn :"lead/cutoff", 900` is heard when house_bass lands), what
      #   `ruby` and `save` print, and what a patch reads as it builds;
      # - the knob of the sound heard, for hands: a fader, a controller, a
      #   screen (#heard_view), and for a line that runs at a time of its own (a
      #   scheduled block, a form's section: #meant).
      #
      # When a sound lands, everything outside it that goes by name asks again:
      # screens and panels (#knob_generation), controllers, the readers in other
      # tracks' graphs (#read_by_name), and turns queued for later
      # (#landing_knob).
      #
      # The Session's own knobs (`knob :cut, ...`, tracks' levels and pans, an
      # effect insert's, a generator clip's) are in no sound: they stay while
      # instruments come and go.
      #
      # A patch block typed again, and the same instrument again, change the
      # sound there is instead (Container#rerun!).
      module Sounds
        # The undo participant of a track's new sound (#take_sound): which one
        # is the newest.
        class NewestStep
          def initialize(session, name)
            @session = session
            @name = name
          end

          def restore_undo_state(sound)
            was = @session.newest_sound!(@name, sound)
            @session.give_back_knobs(was) if was
            @session.take_knobs(sound) if sound
          end
        end

        # The sound track +name+ has, as a cell of a knob that stays while its
        # sounds change holds it (Container#panel_cell).
        TrackSound = Data.define(:session, :name) do
          def sound = session.container?(name)
        end

        # Runs the block with names under a track meaning the knobs of the sound
        # heard (see the module): for hands and what shows them.
        def heard_view(&block) = Internal.with_local(:mb_sound_names_mean, :heard, &block)

        # Runs the block with names under a track meaning the knobs of the sound
        # that plays at timeline position +time+: a scene's or a form's section's.
        def names_at(time, &block) = Internal.with_local(:mb_sound_names_mean, time, &block)

        # Runs the block, a line that turns, wires, compares, or reverts, with
        # names meaning what the line means: typed, the newest sound's knobs;
        # run by a hand (UI.run_line), those of the sound heard; in a scheduled
        # block or a form's section, those of the sound that plays at its time.
        def meant(&block) = Internal.with_local(:mb_sound_names_mean, line_means, &block)

        def line_means
          c = Session.context or return nil
          c.hand || (c.replaying? ? nil : c.time_for(self))
        end
        private :line_means

        # What a line of a take from before instruments had knobs of their own
        # means at timeline position +at+ (Context#hand): the sound heard, whose
        # knobs every line moved then, and the newest for a knob only that has.
        OldLine = Data.define(:at)

        # The sound that names under track +owner+ mean here (see the module), a
        # Container, or nil.
        def sound_meant(owner)
          b = Thread.current[:mb_sound_new_sound]
          return b if b && b.name == owner && b.session.equal?(self)

          case (at = Thread.current[:mb_sound_names_mean])
          when nil then @containers[owner]
          when :heard then @heard_sounds[owner] || @containers[owner]
          when OldLine then sound_at(owner, at.at)
          else sound_at(owner, at)
          end
        end

        # The sound playing as track +owner+ (its own player's, else that of its
        # monitor or cue copy), or the newest while none plays.
        def heard_sound(owner) = @heard_sounds[owner] || @containers[owner]

        # The sound track +owner+ plays at timeline position +time+, with what
        # waits to land by then.
        def sound_at(owner, time)
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| x.container && x.subject == owner && x.time <= time && !warm_held?(x) } }
          c ? c.container : heard_sound(owner)
        end

        # True while track +owner+'s newest sound waits to be heard.
        def sound_waiting?(owner) = !heard_sound(owner).equal?(@containers[owner])

        # The start that track +owner+'s newest sound waits for (a Change), or
        # nil.
        def sound_start(owner)
          return nil unless sound_waiting?(owner)
          c = @containers[owner]
          @render_lock.synchronize { @changes.reverse_each.find { |x| x.container.equal?(c) && x.subject == owner } }
        end

        # Runs the block, a build of a new sound, with +sound+ being the one
        # names under its track mean on this thread.  Nobody else sees it before
        # #take_sound, so a build that is refused leaves nothing to undo.
        def with_new_sound(sound, &block) = Internal.with_local(:mb_sound_new_sound, sound, &block)

        # Gives track +name+ its new sound +sound+, in the running command: the
        # newest from here, heard where its graph lands.  Returns the one before.
        def take_sound(name, sound)
          old = newest_sound!(name, sound)
          sound.made!
          take_knobs(sound)
          note_undo_extra(@sound_steps[name] ||= NewestStep.new(self, name), old, sound)
          old
        end

        # Makes +sound+ (or none, nil) track +name+'s newest, returning the one
        # before.
        def newest_sound!(name, sound)
          old = @containers_lock.synchronize {
            o = @containers[name]
            sound ? @containers[name] = sound : @containers.delete(name)
            o
          }
          sounds_changed!
          old
        end

        # Notes that a sound came, went, or is heard now: every place that gives
        # a player another graph or a track another sound calls it once that is
        # done.  A sound heard from here on is what names outside it mean:
        # screens and panels look again, other tracks' readers go on to its
        # knobs from the frame landing now.
        def sounds_changed!
          @render_lock.synchronize {
            walked = @containers_lock.synchronize { @containers.values }
            heard = {}
            @mutex.synchronize {
              @players.each_value { |p|
                c = p.container
                next unless c && p.current?
                walked << c unless walked.any? { |x| x.equal?(c) }
                p.name == c.name ? heard[c.name] = c : heard[c.name] ||= c
              }
            }
            next if same_sounds?(walked, @walked_sounds) && same_sounds?(heard.values, @heard_sounds.values)

            frame = @landing_frame || @frame
            back = walked.reject { |c| @walked_sounds.any? { |x| x.equal?(c) } }
            before = (@heard_sounds.keys | heard.keys).to_h { |n| [n, heard_sound(n)] }
            @walked_sounds = walked.freeze
            @heard_sounds = heard.freeze
            before.each { |n, c| @sounds_left = @sounds_left.merge(n => [c, frame].freeze).freeze if c && !c.equal?(heard_sound(n)) }
            back.each { |c| c.table.each_value { |k| k.cables.each { |cb| cb.catch_up unless cb.member? } } }
            knobs_changed!
            outside_readers_go_on(frame)
          }
        end

        def same_sounds?(a, b) = a.length == b.length && a.each_with_index.all? { |c, i| c.equal?(b[i]) }
        private :same_sounds?

        # The knob named +name+ that a hand turns on session frame +frame+, or
        # nil: a controller moved in the block a new sound lands in, before it,
        # turns the one that leaves.
        def heard_knob(name, frame)
          owner = sound_owner(name)
          l = owner && @sounds_left[owner]
          (l && frame < l[1] && l[0].table[name]) || heard_view { knob_named(name) }
        end

        # The knob that +k+'s name means for what isn't part of its sound (see
        # GraphNode::Knob#now): +k+ while its sound is heard or the newest.
        def knob_now(k)
          s = k.sound or return k
          here = heard_sound(s.name)
          return k if s.equal?(here) || s.equal?(@containers[s.name])
          here&.table&.[](k.name) || k
        end

        # The knob a queued change to knob +k+ moves where it lands: +k+, or, when
        # its sound has left meanwhile (`turn :"lead/cutoff", 900, at: 9`, then
        # another instrument at bar 5), the one of its name in the sound heard,
        # where that holds the same kind of number.
        def landing_knob(k)
          s = k&.sound
          return k if s.nil? || @walked_sounds.any? { |c| c.table[k.name].equal?(k) }
          n = knob_now(k)
          !n.equal?(k) && n.spec.param&.type == k.spec.param&.type && n.spec.choices? == k.spec.choices? ? n : k
        end

        # --- the knobs -------------------------------------------------------

        # The track (or player) whose sound a knob +name+ may be in
        # (:"lead/cutoff": :lead), or nil.
        def sound_owner(name)
          return nil unless name.is_a?(Symbol)
          nm = Name[name]
          nm.plain? ? nil : nm.owner
        end

        # The knob +name+ means here (see the module), or nil.
        def knob_named(name)
          owner = sound_owner(name)
          c = owner && sound_meant(owner) # (before the lock: it may take the render lock)
          k = @knob_lock.synchronize { c&.table&.[](name) || @knobs[name] }
          return k if k || !Thread.current[:mb_sound_names_mean].is_a?(OldLine)
          @containers[owner]&.table&.[](name)
        end

        # Every knob by name, those of the sounds names mean here among them, in
        # the order they were made.
        def knobs
          view = Thread.current[:mb_sound_names_mean]
          new = Thread.current[:mb_sound_new_sound]
          keep = (view.nil? || view == :heard) && new.nil?
          n = knob_generation
          hit = keep && @knob_lists[view]
          return hit[1].dup if hit && hit[0] == n

          sounds = sounds_meant
          all = by_name(@knob_lock.synchronize { @knobs.values + sounds.flat_map { |c| c.table.values } })
          @knob_lists = @knob_lists.merge(view => [n, all.freeze].freeze).freeze if keep
          keep ? all.dup : all
        end

        # The sounds names under the tracks mean here (see the module).
        def sounds_meant
          names = @containers_lock.synchronize { @containers.keys }
          c = Thread.current[:mb_sound_new_sound]
          names |= [c.name] if c && c.session.equal?(self)
          names.filter_map { |n| sound_meant(n) }
        end
        private :sounds_meant

        # The knobs the render thread walks, in the order they were made: the
        # Session's and those of every sound that plays or is a track's newest.
        # Kept until knobs come or go.  (@knob_lock held)
        def walked_knobs
          return @walk_list if @walk_list_generation == @knob_generation
          @walk_list_generation = @knob_generation
          @walk_list = by_name(@knobs.values + @walked_sounds.flat_map { |c| c.table.values }, names: false).freeze
        end
        private :walked_knobs

        # +list+ in the order the knobs were made: { name => knob } (a sound's
        # over the Session's own of its name), or the Array without +names+.
        def by_name(list, names: true)
          list = list.uniq(&:serial).sort_by(&:serial)
          return list unless names
          out = {}
          list.each { |k| out[k.name] = k unless k.sound.nil? && out[k.name]&.sound }
          out
        end
        private :by_name

        # True if the render thread walks knob +k+.  (@knob_lock held)
        def walked?(k) = @knobs[k.name].equal?(k) || @walked_sounds.any? { |c| c.table[k.name].equal?(k) }
        private :walked?

        # True without any knob to walk.
        def no_knobs? = @knobs.empty? && @walked_sounds.all? { |c| c.table.empty? }

        # True if a sound names mean here has knob +name+ (Names#kind).
        def sound_knob?(name)
          owner = sound_owner(name) or return false
          c = sound_meant(owner) or return false
          @knob_lock.synchronize { c.table.key?(name) }
        end

        # The names of the knobs in the tracks' sounds (Names#to_h).
        def sound_knob_names = sounds_meant.then { |list| @knob_lock.synchronize { list.flat_map { |c| c.table.keys } } }

        # Puts the new knob +k+ in +sound+'s table.
        def own_knob(k, sound)
          @knob_lock.synchronize { sound.table[k.name] = k; k.sound = sound; @knob_generation += 1 }
          k
        end

        # +sound+ takes knob +k+, the Session's until now (a set document's line,
        # a knob of the user's its patch reads): at once, or, while it is built
        # aside, with #take_sound.
        def adopt_knob(k, sound)
          @knob_lock.synchronize { sound.table[k.name] = k; sound.taken_in[k.name] = k; @knob_generation += 1 }
          take_knobs(sound) if @containers[sound.name].equal?(sound)
          k
        end

        # The knobs +sound+ adopted are its own from here, and the Session's again
        # (#give_back_knobs: its line was refused or undone).
        def take_knobs(sound)
          return if sound.taken_in.empty?
          gone = @knob_lock.synchronize {
            @knob_generation += 1
            sound.taken_in.select { |n, k| k.sound = sound; @knobs[n].equal?(k) && @knobs.delete(n) }.keys
          }
          gone.each { |n| @names.release(n) }
        end

        def give_back_knobs(sound)
          sound.taken_in.each do |n, k|
            next unless sound.table[n].equal?(k)
            k.sound = nil
            put_back_knob(n, k, nil)
          end
        end

        # The knob of a set document's `knob` line for +name+, a number of a
        # track the document defines and the Session has: the Session's until the
        # track line says whose it is, a new sound's (its build takes it:
        # Container#own!) or the one's there (#land_lines).
        def line_knob(name, value, **spec)
          k = knob(name, value, line: true, **spec)
          @doc_lines[name] = [k, value, spec] if k
          k
        end

        # Gives the knobs of track +track+'s sound what the lines of the document
        # loading now say (#line_knob): its line runs the sound there again.
        def land_lines(track)
          @doc_lines.keys.select { |n| Name[n].owner == track }.each do |n|
            k, value, spec = @doc_lines.delete(n)
            mine = @knob_lock.synchronize { @knobs[n].equal?(k) && @knobs.delete(n) } or next
            @names.release(n)
            redefine_knob(n, value, **spec)
            mine.redirect(knob_named(n)) if knob_named(n)
          end
        end

        # The document is loaded: no line waits for its track any more.
        def lines_done! = @doc_lines.clear

        # Has +sound+ go on with knob +k+ of the sound before it, by its name
        # (one that more than the sound uses: Arrangement#keep_outside_knobs).
        # Both have the very knob.
        def share_knob(k, sound)
          @knob_lock.synchronize { sound.table[k.name] = k; @knob_generation += 1 }
          k
        end

        # Takes the knob +name+ means here out of its table.  Returns [knob, the
        # sound that had it or nil], or nil if there is none.
        def take_out_knob(name)
          owner = sound_owner(name)
          c = owner && sound_meant(owner)
          @knob_lock.synchronize {
            @knob_generation += 1
            next [c.table.delete(name), c] if c&.table&.key?(name)
            (k = @knobs.delete(name)) && [k, nil]
          }&.tap { |_, c| @names.release(name) if c.nil? }
        end

        # Knob +k+ stays as the Session's while the track of its sound is out
        # (Containers#drop_container: another track reads it), and is its
        # +sound+'s again once that is back.
        def keep_knob(k)
          k.sound = nil
          put_back_knob(k.name, k, nil)
        end

        def own_again(k, sound)
          return if k.sound
          k.sound = sound
          mine = @knob_lock.synchronize { @knob_generation += 1; @knobs[k.name].equal?(k) && @knobs.delete(k.name) }
          @names.release(k.name) if mine
        end

        # Puts back what #take_out_knob took: knob +k+ as +name+ in +sound+ (nil:
        # the Session's own).  Nothing if the name is another knob's by now.
        def put_back_knob(name, k, sound)
          return if @knob_lock.synchronize { (sound ? sound.table : @knobs).key?(name) }
          return if sound.nil? && !@names.claim(name, :knob)
          @knob_lock.synchronize { (sound ? sound.table : @knobs)[name] = k; @knob_generation += 1 }
        end

        # --- other tracks' readers ------------------------------------------

        # Has the readers among +nodes+ (a player's graph, a bus's or the
        # master's chain, what a knob follows) that read a knob of another
        # track's sound read it by name: from where that track gets another
        # sound, they read its knob of the name, or go on with theirs if it has
        # none.  +own+ is the name of the track whose graph it is.
        def read_by_name(nodes, own = nil)
          held = nil
          nodes.each do |r|
            (held ||= []) << r if r.is_a?(GraphNode::FromHeld)
            next unless r.is_a?(GraphNode::Knob::Reader) && !r.by_name?
            k = r.knob
            next unless k.session.equal?(self) && (owner = sound_owner(k.name)) && owner != own
            next unless k.sound || k.implicit
            r.by_name!
            @knob_lock.synchronize { @outside_readers[r] = true }
          end
          held&.each(&:readers_by_name!)
          nodes
        end

        # (see #sounds_changed!)
        def outside_readers_go_on(frame)
          list = @knob_lock.synchronize { @outside_readers.keys }
          list.each do |r|
            c = heard_sound(sound_owner(r.knob.name)) or next
            k = c.table[r.knob.name]
            r.go_on_to(k, frame) if k && !k.equal?(r.knob)
          end
        end
        private :outside_readers_go_on

        private

        def init_sounds
          @heard_sounds = {}.freeze # ({ track => the Container playing as it }; replaced, never changed)
          @walked_sounds = [].freeze
          @sounds_left = {}.freeze # ({ track => [the sound before, the frame it left] }: #heard_knob)
          @sound_steps = {}
          @doc_lines = {} # ({ name => [knob, value, options] }: #line_knob)
          @walk_list = [].freeze # (see #walked_knobs)
          @walk_list_generation = nil
          @knob_lists = {}.freeze # ({ view => [generation, { name => knob }] }: #knobs)
          @outside_readers = ObjectSpace::WeakMap.new
        end
      end
    end
  end
end
