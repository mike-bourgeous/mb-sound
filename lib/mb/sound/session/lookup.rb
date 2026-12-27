module MB
  module Sound
    class Session
      # The one place that says what a name somebody gave means: a line typed, a
      # scene's or section's value, a set, a take, a controller's binding.
      #
      #     look_up(:"lead/env/attack").knob    # typed as the end of a route
      #     look_up(:"lead/cutoff", at: :heard) # the sound playing, while another waits
      #     look_up(:"lead/cutof").near         # [:"lead/cutoff"]
      #
      # A name under a track means a knob of one of two sounds, the one playing or
      # the one that waits: +at:+ says which (Sounds#sound_meant), else what the
      # code around it said (#meant, #heard_view, #names_at).
      #
      # Everything that takes a name goes through here (#knob!, #param_knob, and
      # what is built on them: a section, a cable, a rack's or unison's several
      # knobs).  What holds a name already, a knob's own, asks #knob_named, which
      # tries nothing else.  How a name is cut into words is Session::Name's.
      #
      # == The two ways to look
      #
      # +to: :turn+ (#knob!) and the default, a part (#param_knob), try the same
      # things in another order, and differ in five cases that this keeps as they
      # were:
      #
      # - a number the panel holds (:"pad/boom/punch_time" of the panel's
      #   :"pad/punch_time"): a turn is refused, a part is the panel's knob;
      # - such a number by the end of its route (:"pad/cutoff" for
      #   :"pad/lp4/cutoff", a rack's): a turn finds none, a part the panel's;
      # - an envelope's other name (:"lead/env/segment[0]/time", its attack): a
      #   turn looks for a longer route that ends so first, so it may be another
      #   envelope's;
      # - a track's own name: a turn is its level, made if it has none yet;
      # - the master's trim: a turn makes it, a part finds it once it is there.
      module Lookup
        # What a name means (#look_up).
        class Found
          # The name as looked up (a Symbol, or what was given).
          attr_reader :name

          # The knob, or nil.
          attr_reader :knob

          def initialize(session, name, knob, refusal = nil)
            @session = session
            @name = name
            @knob = knob
            @refusal = refusal
          end

          # The knob, or an ArgumentError that says why there is none, with the
          # names nearby.
          def knob! = @knob || raise(ArgumentError, @refusal.call(self))

          # Whose it is: [:track, :lead], [:send, :keys] (of the track it comes
          # from), [:bus, :verb], [:rack, :dub], [:master, :master], [:player,
          # :wah], or [:set, nil] for a knob of the set's own.
          def whose = @session.name_owner(@knob&.name || @name)

          # Up to 3 names near it: of its track's numbers, else of all knobs.
          def near
            owner, = Name.split(@name)
            c = owner && @session.sound_container(owner.to_sym)
            @session.path_suggestions(@name, c ? c.paths.map { |p| Name.join(owner, p) } : @session.knobs.keys)
          end
        end

        # What +name+ means (see the module).  Raises Knobs::AmbiguousPath where it is
        # the end of more than one route.
        def look_up(name, to: :part, at: nil)
          return Internal.with_local(:mb_sound_names_mean, at) { look_up(name, to: to) } if at

          to == :turn ? turned_name(name) : part_name(name)
        end

        # The knob called +name+ here (Sounds), by the name it has or the one
        # sets and takes before format 44 gave it (Container::PlayerWords), or
        # nil.  The name as it is comes first, so a part someone named
        # with an old word (`.named(:shaper)`) is that part.
        def knob_called(name)
          k = knob_named(name) and return k
          c = (owner = sound_owner(name)) && sound_meant(owner)
          c && by_old_word(c, name)
        end

        # The knob +name+ turns (or the control it stands for: #control_name),
        # raising with suggestions if there is none.  For what turns, learns,
        # or follows a knob by its name.
        def knob!(name) = look_up(name, to: :turn).knob!

        # The knob a parameter path names (:"lead/filter/drive",
        # :"lead/cutoff", :"wah/lp4[0]/resonance", a short alias like
        # :"lead/reso"), or raises ArgumentError naming the paths nearby.  For
        # what is about a part of a sound: a cable, a link, a section, COMPARE.
        def param_knob(path)
          return path if path.is_a?(GraphNode::Knob)
          raise ArgumentError, "a parameter path is a Symbol like :\"lead/cutoff\" (got #{path.inspect})" unless path.is_a?(Symbol) || path.is_a?(String)

          look_up(path).knob!
        end

        # #param_knob, or nil where the path names none (or more than one).
        def param_knob?(path)
          param_knob(path)
        rescue ArgumentError
          nil
        end

        # Whose +name+ is, by kind (Found#whose).
        def name_owner(name)
          return [:master, :master] if name == Master::TRIM || Name[name].owner == ChainSounds::MASTER
          return [:send, whose(name)] if on_send?(name)

          nm = Name[name]
          kind = @names.kind(nm.owner)
          kind = nil if %i[knob knob_group].include?(kind)
          return [kind, nm.owner] if kind

          !nm.plain? && player_around?(nm.owner) ? [:player, nm.owner] : [:set, nil]
        end

        # The name of the control +name+ stands for (ux-fix-1, the one
        # resolution rule; design/notes/arrangement.md "Names that stand for
        # controls"): a name resolves through its owner's kind in the
        # shared namespace (Session::Names): a knob's name is the knob; a
        # rack knob group's name stands for every instance's knob (#turn
        # turns them all; Session::Racks#group_members); any other owner
        # with a primary control (#primary_control: a trigger track's on/off
        # level, :"pump/level") stands for that control.  Every command
        # taking knob names (turn, snap knobs:, recall only:/except:, xfade,
        # learn, bind_cc, scene and section values) resolves through here
        # or #knob!.  Other values pass through.
        #
        # Knobs are named in full (knobs-1, D5: :"bass/resonance"); a short
        # name the Param names table aliases (:"bass/reso", :"bass/freq",
        # :"bass/q") stands for the full one when that knob exists, with a
        # one-line note the first time (#full_knob_name).
        def control_name(name)
          name = Name.typed(name) # (a path typed as a String: "lead/cutoff")
          return name unless name.is_a?(Symbol)
          # (a strip's, made yet or not: :"bass/legato" is the track's, not the
          # end of a route to an envelope's)
          return name if knob_called(name) || track_strip_knob?(name)
          full_knob_name(name) || primary_control(name) || name
        end

        # The full name of the existing knob that short name +name+ stands for
        # (Name.full_name: :"bass/resonance" for :"bass/reso"), or
        # nil.  Notes the first use of each short name (knobs are named in
        # full; console commands resolve the name before journaling it, so
        # listings, documents, and takes show the full name).
        #
        # A path typed as the shortest unique ending of a sound's route
        # (:"lead/env/attack") is its full path here too, said nowhere
        # (#path_ending; raises AmbiguousPath for an ending of two), so
        # scenes and sections keep and save the full route (review 2 of
        # K40, finding 3: they saved the ending as typed).
        def full_knob_name(name)
          full = Name.full_name(name)
          unless full && knob_called(full)
            e = name.is_a?(Symbol) && knob_called(name).nil? ? path_ending(name) : nil
            return e && knob_named(e) ? e : nil
          end
          @alias_noted ||= {}
          unless @alias_noted[name]
            @alias_noted[name] = true
            warn "knob #{name.inspect} is #{full.inspect} (knobs take their params' full names)"
          end
          full
        end

        # The knob name of the primary control of +name+'s owner (see
        # #control_name), or nil: a track's level (Faders: :"bass/level",
        # whether or not it was made yet), so `turn :bass, 0.5` and scene
        # values `bass: -6.db` set it, and a trigger track's `pump: 0`
        # turns its pump off.  Buses have none (their chain is the level).
        def primary_control(name)
          return nil unless name.is_a?(Symbol) && @names.kind(name) == :track
          level_name(name)
        end

        # Names that stand for controls (#control_name): the knobs and the
        # owners with a primary control (scenes and sections take both).
        def control_names
          names = knobs.keys
          owners = @names.to_h.keys.select { |n| primary_control(n) }
          (names + owners + owners.map { |n| level_name(n) }).uniq
        end

        # The knob param names of track +track+ (short: [:energy, :fill,
        # :level]) as track hashes and `turn :drums, energy:` write them
        # (see #track_knob_name), for listings and suggestions.
        def track_knob_params(track)
          own = knobs.keys.select { |k| k.is_a?(Symbol) && Name.under?(k, track) && Name[k].parts.length == 2 }
          own.map { |k| Name[k].leaf }
        end

        # Why knob +param+ of track +track+ isn't there, with a
        # did-you-mean from the track's own knobs (short names), for
        # +what+ (the command or scene that named it).
        def track_knob_message(what, track, param)
          params = track_knob_params(track).map(&:to_s)
          # (the strip's words too, and the mixer words people reach for:
          # `pad: { gain: 0.5 }` meant level:; track-strip-2)
          hint = Knobs::FADER_WORDS[param.to_sym] || DidYouMean::SpellChecker.new(dictionary: (params + Knobs::STRIP_PARAMS).uniq).correct(param.to_s).first
          "#{what}: #{track.inspect} has no knob #{param}#{hint ? " (did you mean #{hint}:?)" : ''}" \
            "#{params.empty? ? ' (it has no knobs yet: a generator or preset makes them when the track plays it)' : " (its knobs: #{params.join(', ')})"}"
        end

        # --- a path in a sound --------------------------------------

        # The knob at +name+, a path in a sound that isn't its knob's name
        # (Container#cell_at), or nil.
        def cell_at(name)
          owner, rest = Name.split(name)
          rest && !owner.empty? && container?(owner.to_sym)&.cell_at(rest) || nil
        end

        # The panel's knob that holds path +name+ of a sound
        # (:"pad/env/release", where the code gave the envelope the
        # instrument's release), or nil.
        def panel_holding(name)
          return nil unless name.is_a?(Symbol)
          owner, rest = Name.split(name)
          return nil if rest.nil? || owner.empty?
          e = container?(owner.to_sym)&.entry(rest)
          k = e&.knob
          k if k && (e.kind == :alias || k.cell&.kind == :panel) && k.name != name && knob_named(k.name).equal?(k)
        end

        # The full path a typed path +name+ ends (K40, knobs fixes 3: paths
        # route from names, `lead/filter/cutoff/env/attack`, and a path may
        # be typed as the shortest ending that is unique in its sound,
        # :"lead/env/attack" while one envelope is there), or nil when no
        # path of +name+'s sound ends so, or +name+ is a full path itself.
        # Raises Knobs::AmbiguousPath, listing the full routes, when more than one
        # does: never a silent pick.  A path ends another at a segment
        # (`env/attack` ends `filter/cutoff/env/attack`, not
        # `amp_env/attack`); a cable's path (:"lead/cutoff/env") ends a
        # cable's.
        def path_ending(name)
          return nil unless name.is_a?(Symbol) || name.is_a?(String)
          owner, rest = Name.split(name)
          return nil if rest.nil? || rest.empty? || owner.empty?
          c = container?(owner.to_sym) or return nil
          rest = Container.normal(rest)
          return nil if c.path?(rest) # (a route itself, never another's ending)
          found = c.ending_paths(rest)
          return nil if found.empty?
          return Name.join(owner, found.first) if found.length == 1

          raise Knobs::AmbiguousPath, "#{name.to_sym.inspect} could be #{found.map { |f| Name.join(owner, f).inspect }.join(' or ')}: " \
                               'type more of its route (the full path always works)'
        end

        # Parameter names a performer types for resonance (`lead/filter/q`),
        # suggested by #path_suggestions.
        PATH_SYNONYMS = { 'q' => 'resonance', 'quality' => 'resonance', 'res' => 'resonance', 'reso' => 'resonance', 'emphasis' => 'resonance' }.freeze

        # Up to +max+ of +candidates+ (knob names or paths) near path
        # +name+ (:"lead/filter/cuttoff"), closest last segment first and
        # the shortest path among equals (:"lead/cutoff" before
        # :"lead/filter/cutoff"), case ignored; PATH_SYNONYMS count as
        # their word.  Empty when no last segment is close.
        #
        # A cable's own path (:"wah/lp4/cutoff/env") suggests its amount
        # first, and a cable's word alone or shortened at the parameter it
        # moves (`.../amount`, `.../env.amt`, `.../lfo.amnt`) the amounts and
        # levels there (ux-test of live knobs M3, friction 1).
        def path_suggestions(name, candidates, max: 3)
          full = name.to_s
          parent = Name.cut(full).first
          leaf = Name[name.to_sym].leaf.to_s.downcase
          leaf = PATH_SYNONYMS.fetch(leaf, leaf)
          limit = [1, leaf.length / 3].max
          scored = candidates.map(&:to_s).uniq.filter_map { |c|
            next if c == full
            cleaf = Name[c.to_sym].leaf.to_s.downcase
            d = if c.start_with?("#{full}.") then 0
                elsif Name.cable_leaf(cleaf).last && Name.cut(c).first == parent && Lookup.cable_leaf_near?(leaf, cleaf) then 1
                else DidYouMean::Levenshtein.distance(leaf, cleaf)
                end
            [d, c.length, c] if d <= limit
          }
          scored.sort.first(max).map { |_, _, c| c.to_sym }
        end

        # True if +leaf+ (typed) names cable leaf +cleaf+ (`env.amount`,
        # `saw.level`): its word alone or shortened (`amount`, `amt`), or
        # its source with the word shortened (`env.amt`).
        def self.cable_leaf_near?(leaf, cleaf)
          src, word = Name.cable_leaf(cleaf)
          return true if leaf == word || abbreviation?(leaf, word)

          lsrc, lword = Name.cable_leaf(leaf)
          return false unless lword && DidYouMean::Levenshtein.distance(lsrc, src) <= [1, src.length / 3].max
          lword == word || abbreviation?(lword, word)
        end

        # True if +short+ is +word+ shortened (`amt` for `amount`, `lvl` for
        # `level`): its first letter, then the rest in order.
        def self.abbreviation?(short, word)
          return false if short.length < 2 || short.length >= word.length || short[0] != word[0]
          i = 0
          short.each_char { |ch| i = word.index(ch, i) or return false; i += 1 }
          true
        end

        # --- several at once: a section, a rack in two places, a unison

        # [container, knobs] for +name+: a container (:lead: every cell),
        # a section (:"lead/filter": the cells under a node), or one
        # parameter (:"lead/cutoff").
        def sound_scope(name)
          s = Container.normal(name).to_s
          owner, rest = Name.split(s)
          c = sound_container(owner.to_sym) or raise ArgumentError, "#{owner.to_sym.inspect} is no track, bus, or named player (compare, revert, and update! take one: compare :lead)#{GraphIO.suggest(owner.to_sym, (arrangement.tracks.keys + containers.keys).uniq)}"
          rest = c.current(rest) || rest if rest
          entries = c.entries
          list = if rest.nil?
                   entries.values
                 else
                   under = entries.values.select { |e| e.path.to_s == rest || Name.under?(e.path, rest) }
                   if under.empty?
                     # (a unison's name: its copies', session/copies.rb)
                     copies = c.copies(rest)
                     return [c, copies || [param_knob(name)]]
                   end
                   under
                 end
          knobs = list.filter_map(&:knob).select { |k| k.cell }.uniq
          # (cables live on knobs: a cable path's knob is the one it rides)
          [c, knobs]
        end

        # The names of the knobs at +path+: a track's, a section's, or the one
        # parameter it names (`snap :"pad/filter", :dark`).
        def path_knobs(path)
          raise ArgumentError, "a path is a Symbol like :\"pad/filter\" (got #{path.inspect})" unless path.is_a?(Symbol) || path.is_a?(String)
          list = section_knobs(path)
          list.empty? ? [section_or_param!(path.to_sym).name] : list.values.map(&:name).uniq
        end

        # { path below +path+ => knob } of a track, section, or rack use: each
        # parameter there, with the knob that turns it, which may be the panel's
        # (the init voice's `filter/cutoff` is `pad/cutoff`).
        def section_knobs(path)
          full = Container.normal(path).to_s
          owner, rest = Name.split(full)
          here = rest && container?(owner.to_sym)&.current(rest) # (a section by its name before format 44)
          full = Name.join(owner, here) if here
          found = knobs.filter_map { |n, k| [Name.below(n, full), k] if Name.under?(n, full) }.to_h
          owner, rest = Name.split(full)
          return found if rest.nil?

          (sound_container(owner.to_sym)&.paths || []).each do |p|
            next unless Name.under?(p.name, rest)
            k = param_knob?(Name.join(owner, p)) # (nil: written with a source, no number of its own)
            found[Name.below(p.name, rest)] ||= k if k
          end
          found
        end

        # The knob +path+ names, or an error that says which sections its
        # track has.
        def section_or_param!(path)
          param_knob(path)
        rescue ArgumentError => e
          owner = Name.split(path).first
          c = sound_container(owner.to_sym) or raise e
          has = c.paths.filter_map { |p| Name.split(p).then { |head, rest| head if rest } }.uniq
          raise ArgumentError, "#{e.message}#{"; #{owner.inspect} has the sections #{has.map { |x| Name.join(owner, x).inspect }.join(', ')}" unless has.empty?}"
        end

        # The knobs of the copies +name+ stands for (Container#copies), or nil.
        def unison_copies(name)
          nm = Name[name.to_sym]
          return nil if nm.parts.length < 3
          container?(nm.owner)&.copies(name)
        end

        # The cables that +path+ names by a rack's short name (:"dub/cut/lfo" with
        # the rack in two tracks), by their own; nil for any other path.
        def use_cables(path)
          base, leaf = Name.cut(path)
          uses = base.empty? ? nil : racks.group_members(base.to_sym) or return nil
          names = uses.select { |k| k.cable(leaf) }.map { |k| Name.join(k.name, leaf) }
          names.empty? ? nil : names
        end

        # The amounts' knobs that +name+ names so (:"dub/cut/lfo.amount"), or nil.
        def use_amounts(name)
          return nil unless Name.amount?(name)

          base, leaf = Name.cut(Name.cable_of(name))
          uses = base.empty? ? nil : racks.group_members(base.to_sym)
          found = (uses || []).filter_map { |k| k.cable(leaf)&.amount }.grep(GraphNode::Knob)
          # (one that has this very name, back by an undo from before the rack's
          # second use: the knob itself)
          found.empty? || found.any? { |a| a.name.to_s == name.to_s } ? nil : found
        end

        # --- cables -------------------------------------------------

        # True if +name+ names a live cable's path rather than a track or
        # player (what `unwire`, `mute`, and `unmute` route to the cable):
        # a Symbol with a slash that is no track's name, with two slashes
        # or more (:"lead/cutoff/lfo", :"lead/lp4/cutoff/lfo"), or naming
        # a cable of a knob (:"pad/lfo" on a Session knob :pad).
        def cable_path?(name)
          return true if send_name?(name)
          return false unless name.is_a?(Symbol) && Name.path?(name) && !arrangement.tracks.key?(name)

          base, leaf = Name.cut(name)
          Name.depth(name) >= 2 || !!knob_called(base.to_sym)&.cable(leaf)
        end

        # The paths of the cables of parameter +path+, last first (`unwire
        # :"lead/filter/drive"` takes them all: his note of 2026-12-22), or nil
        # where +path+ names no parameter with cables, or a cable.
        def cables_of(path)
          name = Container.normal(path).to_sym
          if (uses = racks.group_members(name))
            return uses.flat_map { |k| cables_of(k.name) || [] }.then { |list| list.empty? ? nil : list }
          end
          k = knob_called(name) || ending_knob(name) or return nil
          k.cables.empty? ? nil : k.cables.reverse.map { |c| Name.join(k.name, c.name) }
        end

        # [knob, cable, its word] of the live cable at +path+
        # (:"lead/cutoff/lfo"), or raises naming the cables there are.  A
        # path that names a parameter itself (:"lead/filter/drive", whose
        # two slashes look like a cable's path) raises saying so, with its
        # cables (hardware test 2 of live knobs M4, note 4: it said "no
        # parameter :lead/filter").
        #
        # With +by+ (whole notes) it is the one of that name then:
        # `at_bar(9) { wire ...; mute :"lead/cutoff/lfo" }`.
        def cable_at(path, by: nil)
          s = Container.normal(path).to_s
          s = (path_ending(s) || s).to_s if knob_called(Name.cut(s).first.to_sym).nil?
          knob_path, cname = Name.cut(s)
          k = begin
            param_knob(knob_path.to_sym)
          rescue ArgumentError
            not_a_cable!(path)
            raise
          end
          unless (cb = cable_to_come(k, cname, by) || k.cable(cname))
            not_a_cable!(path)
            raise ArgumentError, "no cable #{path.inspect} (#{k.name.inspect} has #{cable_list(k)})"
          end
          [k, cb, cname]
        end

        # --- sends --------------------------------------------------

        # The send whose row is called +name+ (:"keys>verb"), or nil.
        def send_named(name)
          return nil unless Name.arrow?(name)

          @mutex.synchronize { @routes.each_value { |r| r.sends.each { |row| return row if !row.ends && Name.send_knob(row.from, row.to) == name } } }
          nil
        end

        # Where a line that waits makes a send called +name+: [its Change, the
        # player, the bus], or nil.
        def send_coming(name)
          return nil unless Name.arrow?(name)

          waiting_routes.reverse_each do |c, plan|
            plan.sends&.each { |bus, (level, _)| return [c, plan.name, bus] if level && level != :keep && Name.send_knob(plan.name, bus) == name }
          end
          nil
        end

        # True if +name+ is a send there is, or one a line that waits makes.
        def send_name?(name) = !!(send_named(name) || send_coming(name))

        # Whose +name+ is (Name#whose), a send's only where there is that send.
        def whose(name)
          nm = Name[name]
          on_send?(nm) ? nm.whose : nm.owner
        end

        # True if +name+ (or a Name) is a send there is, or what is on one
        # (:"keys>verb/lfo").
        def on_send?(name)
          nm = Name[name]
          !nm.send_to.nil? && send_name?(nm.parts.first.to_sym)
        end
        private

        # (see #look_up: for a turn)
        def turned_name(name)
          known = ValueSource.knob_of(name)
          return Found.new(self, known.name, known) if known

          name = control_name(name)
          k = knob_called(name)
          # (a track's level and key level knobs are made at unity when
          # first used; Faders)
          k ||= strip_knob!(name) if track_strip_knob?(name)
          k ||= master_trim_knob! if name == Master::TRIM # (the master trim too; Master#master_trim_knob)
          held = panel_holding(name) if k.nil?
          # (a path's other name, an envelope's :"segment[0]/time")
          k ||= cell_at(name) unless held
          k ||= ending_knob(name)
          Found.new(self, name, k, ->(f) { held ? "#{name.inspect} is held by the panel's #{held.name.inspect}: turn that" : no_knob(f.name) })
        end

        # (see #look_up: for a part of a sound)
        def part_name(path)
          name = Container.normal(path).to_sym
          # (a track's level or pan nobody has moved yet: Faders)
          k = knob_called(name) || (strip_knob!(name) if track_strip_knob?(name))
          return Found.new(self, name, k) if k

          owner, rest = Name.split(name)
          c = owner && sound_container(owner.to_sym)
          k = c && rest && c.cell_at(rest)
          k ||= begin
            full = control_name(name)
            full.is_a?(Symbol) ? knob_called(full) : nil
          rescue StandardError
            nil
          end
          k ||= ending_knob(name) { |e| c&.entry(e)&.knob }
          Found.new(self, name, k, lambda { |f|
            near = f.near
            "no parameter #{name.inspect}#{" (did you mean #{near.map(&:inspect).join(', ')}?)" unless near.empty?}"
          })
        end

        # The knob of the one route that path +name+ ends (#path_ending); where
        # that is no knob's own name, what the block gives for the route.
        def ending_knob(name)
          full = path_ending(name) or return nil
          knob_named(full) || (yield(full) if block_given?)
        end

        # Why no knob is called +name+ (#knob!).
        def no_knob(name)
          owner, rest = Name.split(name)
          why = rest && !owner.empty? && container?(owner.to_sym)&.exempt_reason(rest)
          return "#{name.inspect} has no knob: #{why}" if why

          "No knob #{name.inspect}#{knob_suggestion(name, define: true)}"
        end

        # Raises if +path+ names a parameter rather than one of its cables
        # (see #cable_at).
        def not_a_cable!(path)
          name = Container.normal(path).to_sym
          k = knob_called(name) || param_knob?(name) or return

          if k.mode == :follow && k.cables.empty?
            raise ArgumentError, "#{k.name.inspect} is a parameter, not a cable; it follows what `turn` gave it until you turn it to a number " \
                                 "(turn #{k.name.inspect}, #{k.typed_text(MB::M.sigfigs(k.stepped_value(k.latest_value), 4))}) or undo"
          end
          raise ArgumentError, "#{k.name.inspect} is a parameter, not a cable; #{k.cables.empty? ? 'it has no cables' : "its cables: #{cable_list(k)} (name one: unwire #{Name.join(k.name, k.cables.first.name).inspect})"}"
        end

        # The cables of knob +k+ by path, for a message ("none" if none).
        def cable_list(k)
          k.cables.empty? ? 'none' : k.cables.map { |x| Name.join(k.name, x.name).inspect }.join(', ')
        end

        # The knob of container +c+ that a set or take before format 44 called
        # +name+ (Container::PlayerWords), or nil.
        def by_old_word(c, name)
          return nil unless name.name.match?(Container::PlayerWords::ANY)
          now = c.current(Name.below(name.name, c.name)) or return nil
          now = Name.join(c.name, now)
          @knob_lock.synchronize { c.table[now] || @knobs[now] } || c.entry(now)&.knob
        end

        def knob_suggestion(name, define: false)
          names = knobs.keys
          how = define ? "; `knob #{name.inspect}, value, range: lo..hi` makes one" : ''
          return " (no knobs yet#{how})" if names.empty?
          # (a path, :"pad/sw2/frequency": the sound's own knobs, not the
          # session's, closest last segment first; ux-test of live knobs M1a)
          return path_suggestion(name, names) if Name.path?(name) && !Name[name.to_sym].strip?
          # (a track param's short name, `turn :cutoff, 900`: name its
          # track's knob; the console's spelling is `turn :bass, cutoff: 900`)
          owned = names.select { |n| x = Name[n] rescue nil; x && x.leaf.to_s == name.to_s && x.owner != x.leaf }
          unless owned.empty?
            first = Name[owned.first]
            return " (#{owned.map(&:inspect).join(', ')} #{owned.length == 1 ? 'is' : 'are'} named so: " \
                   "`turn #{first.owner.inspect}, #{first.leaf}: value` turns #{owned.length == 1 ? 'it' : 'the first'}#{how})"
          end
          " (knobs: #{names.map(&:inspect).join(', ')}#{how})#{Form.suggest(name, names)}"
        end

        # #knob_suggestion for a path: the knobs of its owner (its first
        # segment) when there are a few, the nearest by #path_suggestions,
        # and `knobs :owner` when there are many.
        def path_suggestion(name, names)
          owner = Name[name.to_sym].owner
          own = names.select { |n| Name.under?(n, owner) }
          c = container?(owner.to_sym)
          paths = (own + (c ? c.paths.map { |p| Name.join(owner, p) } : [])).uniq
          near = path_suggestions(name, paths)
          listed = if own.empty?
                     " (#{owner.to_sym.inspect} has no knobs)"
                   elsif own.length <= 8
                     " (#{owner.to_sym.inspect}'s knobs: #{own.map(&:inspect).join(', ')})"
                   else
                     # (its inner numbers listed at the :all zoom: live knobs M3b)
                     inner = own.any? { |n| (k = knob_named(n)) && !Knobs.panel_knob?(k) }
                     " (#{owner.to_sym.inspect} has #{own.length} knobs: knobs #{owner.to_sym.inspect}#{inner ? ', :all' : ''} lists them)"
                   end
          "#{listed}#{path_hint(name)}#{near.empty? ? '' : "\nDid you mean?  #{near.map(&:inspect).join("\n                ")}"}"
        end

        # More for #path_suggestion when the path names a track's insides
        # (ux-test of live knobs M1b, friction 4 and 7): a kit voice by
        # another of its names (`drums/hat/decay` is the closed hat), or,
        # with Containers.every_track off, an inner parameter of a track
        # not designed yet.
        def path_hint(name)
          parts = Name[name.to_sym].parts.map(&:to_s)
          owner = parts.first.to_sym
          tr = @arrangement&.tracks&.[](owner) or return ''
          entry = Arrangement::InstrumentPatch.entry_of(tr.patch)
          if entry&.kind == :kit && parts.length >= 3
            machine = (MB::Sound::Drums.design(entry) rescue nil)
            voice = machine&.voice_name(parts[1].to_sym)
            if voice && voice.to_s != parts[1]
              path = Name.join(owner, [voice, *parts[2..]].join('/'))
              return "; #{parts[1]} is #{voice} in a with, and its knobs are named so: #{path.inspect}" if knob_named(path)
            end
          end
          # (inner parameters that aren't cells yet: Containers.every_track
          # switched off, the track not designed)
          return '' if parts.length < 3 || Containers.every_track || container?(owner)&.inner
          "; design #{owner.inspect} opens its inner parameters (every number its code wrote) as knobs"
        end
      end
    end
  end
end
