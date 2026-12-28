module MB
  module Sound
    # Console methods for knobs (see GraphNode::Knob, Session::Knobs, and
    # design/notes/arrangement.md): named values that graphs read and
    # performers turn, with snapshots to recall and crossfade.  MB::Sound
    # extends itself with this module.
    #
    # Example (bin/sound.rb):
    #     knob :cut, (100.hz..8000.hz).at(800.hz)
    #     knob :space, 0.2
    #     bg :bass, 55.hz.saw.lp4(knob(:cut), resonance: knob(:space) * 0.8).at(-12.db)
    #     turn :cut, 3000                          # now, with a 5 ms glide
    #     turn :cut, 400, over: 2.bars, curve: :smooth, on: :bar
    #     turn :cut, tween([400, 8000, 600], 8.bars)   # follow a node until turned again
    #     move :space, 0.6, in: 1.beat             # (move is turn)
    #     snap :dark; turn :cut, 6000; snap :bright
    #     recall :dark, over: 4.bars
    #     knob :morph, 0; xfade :dark, :bright, :morph; turn :morph, 1, over: 8.bars
    #     learn :cut                               # the next MIDI controller moved
    #     knob :space, cc: 74                      # or a controller number
    #     knob :space, cc: { nrpn: 151 }          # an NRPN by its 14-bit number (or { nrpn: [1, 23] }, { rpn: 0 })
    #     knob :space, cc: [1, 33]                 # controllers 1 and 33 as one 14-bit value
    #     undo                                     # turns are undoable
    module KnobMethods
      # With a default value or options, defines a knob (or changes an
      # existing knob's options, keeping its value): +range:+ (0..1 by
      # default), +curve:+ (:linear or :exp; the scale for ramps,
      # controllers, and crossfades), +unit:+, +cc:+ (a MIDI controller on
      # live input, see #learn: a number, an RPN or NRPN as `{ nrpn: 151
      # }` (its 14-bit number; `{ nrpn: [1, 23] }`, MSB and LSB, too), or
      # a 14-bit pair as `[1, 33]`), +takeover:+ (:pickup or :jump), +smooth:+
      # (the glide of turns without +over:+, 5 ms by default; 0 for
      # jumps).  Returns the knob, a GraphNode to use anywhere a graph takes
      # a node: `110.hz.saw.lp4(knob(:cut))`.  Knob names share a
      # namespace with tracks and mute groups.
      #
      # Inside a rack's block (arack, irack, ...), a knob with a default
      # is scoped to the rack: :"dub/space" for knob :space in rack :dub
      # (see RackMethods#rack_knob for +share:+, +follow:+,
      # +description:+, and the names); without a default it reads the
      # rack's knob of that name, else the Session knob.
      def knob(name, default = nil, share: nil, follow: nil, description: nil, **spec)
        if (app = Rack.application) && (!default.nil? || !share.nil? || !follow.nil? || !description.nil? || !spec.empty? || app.knobs.key?(name) || !Session.current.knobs.key?(name))
          return rack_knob(app, name, default, share: share || false, follow: follow, description: description, **spec)
        end
        unless share.nil? && follow.nil? && description.nil?
          raise ArgumentError, "knob #{name.inspect}: share:, follow:, and description: are for knobs inside a rack's block (arack(:dub) { |sig| sig * knob(#{name.inspect}, 0.5, share: true) })"
        end

        # (live MIDI opens before the knob is defined: opening it may
        # switch an empty session's output, and the knob goes in the
        # session current after that; arm-low-1)
        session = spec[:cc] ? attach_knob_input(Session.current, name) : Session.current
        k = session.knob(name, default, **spec)
        session.listen_knob(k) if k && spec[:cc]
        k
      end

      # Lists the knobs: name => "800 Hz (100..8000 exp) cc74".  With a
      # sound's name (a track, a player), or a section's path, only its
      # knobs.  Every track's inner numbers are knobs too (its nodes'
      # settings, :"lead/lp4/cutoff"): :all lists them, which the first
      # zoom (the panel) leaves out; a section lists everything under it.
      #
      # A Regexp, or part of a name, finds knobs among all of them, inner
      # numbers too (or among one sound's, its name first).
      #
      #     knobs :lead
      #     knobs :lead, :all
      #     knobs :all
      #     knobs :"lead/filter"
      #     knobs /voices/
      #     knobs :cutoff
      #     knobs :lead, /attack|release/
      def knobs(name = nil, zoom = nil)
        session = Session.current
        name, zoom = zoom, name if name.is_a?(Regexp) # (`knobs /voices/, :lead` too)
        return knobs_matching(zoom, name) unless Session::Knobs::ZOOMS.include?(zoom)
        if zoom.nil? && name == :all && !session.knobs.key?(:all) && !session.arrangement.tracks.key?(:all) && !session.container?(:all)
          name = nil
          zoom = :all
        end
        info = session.knob_info(zoom)
        return info if name.nil?

        path = Session::Container.normal(name)
        mine = info.select { |k, _| Session::Name.under?(k, path) }
        # (a section of a sound you are designing: every path under it,
        # the panel's knobs it reads included: lead/filter/cutoff)
        owner, rest = Session::Name.split(path)
        if rest && (c = Session.current.container?(owner.to_sym))
          all = session.knob_info(:all)
          under = c.entries.values.select { |e| e.knob && Session::Name.under?(e.path, rest) }
          mine = under.to_h { |e| [Session::Name.join(owner, e.path), all[e.knob.name]] }.compact.merge(all.select { |k, _| Session::Name.under?(k, path) })
        end
        return mine unless mine.empty?
        # (only inner numbers: the panel is empty, so say how to see them)
        unless zoom == :all || (inner = session.knob_info(:all).count { |k, _| Session::Name.under?(k, path) }) == 0
          raise ArgumentError, "knobs #{name.to_sym.inspect}: no panel knobs (its code declares no param); " \
                               "its #{inner} inner #{inner == 1 ? 'number' : 'numbers'}: knobs #{name.to_sym.inspect}, :all"
        end

        # (a track with no knobs: its code declares no param and no number
        # a knob turns; ux-test of live knobs M1b, friction 8)
        if !rest && Session.current.arrangement.tracks.key?(owner.to_sym)
          raise ArgumentError, "knobs #{name.to_sym.inspect}: #{name.to_sym.inspect} has no knobs (its code declares no param, " \
                               "and no number in it is one a knob turns yet)"
        end
        found = matching_knobs(name.to_s)
        # (the short ending of a longer path, as turn takes it: "lead/voices"
        # for :"lead/synth/voices")
        found = session.knob_info(:all).slice(session.path_ending(path)&.to_sym) if found.empty?
        return found unless found.empty?

        owners = info.keys.filter_map { |k| n = Session::Name[k]; n.owner unless n.plain? }.uniq
        raise ArgumentError, "knobs #{name.to_sym.inspect}: no knobs under #{name.to_sym.inspect}#{GraphIO.suggest(name.to_sym.inspect, owners.map(&:inspect))} (knobs lists them all)"
      end

      # Every knob, inner numbers too, whose name matches +pattern+ (#knobs),
      # among those of the sound or section +under+ (nil or :all: anywhere).
      # Raises if there is none.
      def knobs_matching(pattern, under = nil)
        under = nil if under == :all
        # (a sound that isn't there says so, as `knobs :led, :all` does)
        found = matching_knobs(pattern, under && knobs(under, :all))
        return found unless found.empty?

        where = under ? " under #{under.to_sym.inspect}" : ''
        raise ArgumentError, "knobs: no knob#{where} matches #{pattern.inspect} (knobs #{under ? "#{under.to_sym.inspect}, " : ''}:all lists them)"
      end
      private :knobs_matching

      # The rows of +info+ (Session#knob_info; every knob by default) whose
      # names match +pattern+: a Regexp, or part of a name in either case.
      def matching_knobs(pattern, info = nil)
        raise ArgumentError, "knobs takes a sound's name, :all, a Regexp, or part of a name (got #{pattern.inspect})" unless [Regexp, String, Symbol].any? { |c| pattern.is_a?(c) }

        info ||= Session.current.knob_info(:all)
        part = pattern.to_s.downcase
        info.select { |k, _| pattern.is_a?(Regexp) ? pattern.match?(k.to_s) : k.to_s.downcase.include?(part) }
      end
      private :matching_knobs

      # Turns knob +name+ (see Session::Knobs#turn): to a number (right
      # away with a short glide, or at a launch point: +on:+, +in:+,
      # +at:+), over +over:+ (bars or beats: it is there on that bar whatever
      # the tempo does on the way; `10.seconds` takes ten seconds) shaped by
      # +curve:+ (from where it is, or +from:+ a value), or following a node
      # or another knob's name until it is turned again: a number takes the
      # LFO off, and so does `undo`.  Returns the change's journal entry.
      # Also available as #move.
      #
      #     turn :cut, 0.2.hz.lfo.at(400..2000)    # the LFO moves it
      #     turn :cut, 800                         # and is off again
      #
      # Keyframes move it through values at times after the launch point
      # (0, note lengths, Lengths, or bars), joined by a monotone cubic in
      # the knob's scale (+curve:+ :linear, :step, or a Curve name for
      # others; see MB::Sound::Gesture).  A held key in the racks pane
      # writes this form when it ends (Session::Knobs#gesture_line):
      #
      #     turn :space, 0 => 0.30, 1.n8 => 0.50, 1.n4 => 0.62
      #     turn :cut, 0 => 400, 1.bar => 3000, 2.bars => 800, curve: :smooth
      #     turn :cut, 0 => [400, :hold], 1.bar => [3000, :fast], 2.bars => 800   # a shape for the way from a value
      #
      # A track's knobs together, to plain numbers, as one change (one undo
      # step; build knobs rebuild the track once): the track's name and
      # its params as keywords (hand-tune-2; refine.apply writes this):
      #
      #     turn :kick, tune: 48.2, decay: 0.41
      def turn(name, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, follow: nil, smooth: nil, **keys)
        name = name.to_sym if name.is_a?(String) # (a path typed as a String: "lead/cutoff")
        point = LaunchPoint.of(binding) or return nil
        options = { over: over, curve: curve, from: from, follow: follow, smooth: smooth }
        Session.current.meant { turn_command(name, value, point, options, keys) }
      end
      alias move turn

      # (#turn, its names meaning the sound its line means: Session::Sounds)
      def turn_command(name, value, point, options, keys)
        over, curve, from, follow, smooth = options.values_at(:over, :curve, :from, :follow, :smooth)
        if (pairs = track_turn(name, value, keys))
          raise ArgumentError, "turn #{name.inspect}, #{keys.keys.first}: ...: follow: turns one knob (give each knob its node: turn #{name.inspect}, #{keys.keys.first}: node)" unless follow.nil?
          label = "turn #{name.inspect}, #{keys.keys.join(', ')}"
          if over.nil? && curve.nil? && from.nil? && smooth.nil? && pairs.each_value.all? { |v| v.is_a?(Numeric) }
            return session_command(name, label: label, kind: :turn, all: true, knobs: true) { |session, time|
              session.turn_knobs(pairs, at: point, start_time: point.given? ? nil : time)
            }
          end
          # (ramps, curves, and moving values apply to each knob, as one
          # command: form-knobs-1, `turn :drums, energy: 0.8, fill: 0.3,
          # over: :section`; the track hashes of scenes read the same)
          return session_command(name, label: label, kind: :turn, all: true, knobs: true) { |session, time|
            pairs.map { |k, v|
              session.turn(k, v, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: point.given? ? nil : time)
            }
          }
        end
        name = knob_name(name)
        group = Session.current.racks.knob_group?(name) # (every instance's knob; see Session::Knobs#turn)
        still = follow.nil? && (value.nil? || value.is_a?(Numeric)) ? nil : still_text(name)
        result = session_command(name, label: "turn #{name.inspect}", kind: :turn, all: group, knobs: true) { |session, time|
          session.turn(name, value, at: point, over: over, curve: curve, from: from, follow: follow, smooth: smooth, start_time: point.given? ? nil : time, **keys)
        }
        follow_note(name, still, value, follow, result) if still
        result
      end
      private :turn_command

      # Knob +name+'s value as `turn` takes it (nil: no such knob).
      def still_text(name)
        k = Session.current.knob_called(name)
        k.typed_text(MB::M.sigfigs(k.stepped_value(k.latest_value), 4)) if k && k.latest_value.is_a?(Numeric)
      end
      private :still_text

      # A dim line after the session's first turn of a knob to an LFO, another
      # node, or a knob, saying how to take it off again (the maintainer,
      # 2026-12-26, who tried `unwire`): +still+ is where the knob was.
      def follow_note(name, still, value, follow, result)
        source = follow.nil? ? value : follow
        # (a Pitch, `turn :cut, 800.hz`, is a number here)
        moves = source.is_a?(Symbol) || (source.respond_to?(:sample) && !source.is_a?(Pitch))
        return unless MB::Sound.live? && result.is_a?(Session::Journal::Entry) && moves

        session = Session.current
        # (nor a set as it loads, whose lines he didn't just type)
        return if Session::Knobs::FOLLOW_NOTED[session] || Session.context&.replaying? || Arrangement::TrackKnobs.loading?

        Session::Knobs::FOLLOW_NOTED[session] = true
        $stdout.puts "\e[2mturn #{name.inspect}, #{still} takes #{source.is_a?(Symbol) ? source.inspect : 'this'} off again (so does undo)\e[0m"
      end
      private :follow_note

      # A parameter of the sound a track's code builds (live knobs M1a):
      # its front panel, as a graph document's `param` lines are (and with
      # their arguments: a value or a ranged value, +description:+,
      # +unit:+, ...).  In a track's code it is the track's knob
      # :"lead/cutoff" (made at the value, kept through a re-run of the
      # code unless the code changes the number), read where the code
      # passes it; elsewhere a number that plays the same.  `ruby :lead`
      # prints a designed track's code with these lines.
      #
      #     track :lead do |midi|
      #       cutoff = param :cutoff, (20.0..20000.0).at(1200.0)
      #       synth(midi) { |v| v.hz.saw.lp4(v.keytrack.around(cutoff, 0.5.oct)) * v.amp_env }
      #     end
      def param(name, value, **options)
        raise ArgumentError, "param names a parameter with a Symbol and gives its value: param :cutoff, (20.0..20000.0).at(1200.0) (got #{name.inspect})" unless name.is_a?(Symbol)
        decl = MB::Sound::Param.declare(name, value, **options)
        track, session = Arrangement::TrackKnobs.current
        k = session && Arrangement::TrackKnobs.knob_for(session, track, decl)
        # (the knob itself: each node reading it takes a reader of its own,
        # as a graph document's param uses do, so a synth's lanes don't
        # share a Tee of one reader, which would let idle lanes sleep and
        # sound otherwise)
        return k if k

        return Arrangement::TrackKnobs.saved_number(decl) if Arrangement::TrackKnobs.saving?
        Arrangement::TrackKnobs.number_node(decl, MB::Sound::Param.magnitude(decl.default))
      end

      # COMPARE (live knobs M1a; the maintainer's word, 2026-12-18): the
      # edits of a sound (+name+: any track, a kit or a genre patch too, or
      # a named console player, :lead; a section, :"lead/filter"; one
      # parameter) at their definition, its live cables off; again, back
      # to the edits.  The definition is what its code or library entry
      # wrote (`L.inst.house_bass.with(cutoff: 300.hz)` on its line), or
      # what `update!` wrote since.  A turn still on its way (a kit's tune
      # waits for the bar) counts.  +except:+ leaves parameters as they
      # are.  A preview: in the journal and takes, never an undo step.
      # Returns a line.
      #
      #     compare :lead                          # and again to return
      #     compare :drums                         # a kit's voices and tune
      #     compare :"lead/filter"                 # one section
      #     compare :lead, except: :"lead/cutoff"  # every edit but one
      #
      # With +:before+, the sound as it was before its line was typed last, or
      # its effects changed, in the same place of the clip; again, the one after
      # (Session::Versions).  Turns made on each stay with it.  So does a plain
      # `compare` of a sound without edits.  What is heard is what a save has;
      # `undo` brings the other one back.
      #
      # The line it prints says which one is louder, as they were heard; +match:
      # true+ turns that one down while you compare (+match: false+ ends it).
      #
      #     compare :lead, :before                 # and again for the one after
      #     compare :lead, :before, match: true    # as loud as each other
      def compare(name = nil, *rest, except: nil, match: nil, **kwargs)
        before = rest == [:before]
        rest = [] if before
        name = name.to_sym if name.is_a?(String) && rest.empty? && kwargs.empty?
        unless name.nil? || (name.is_a?(Symbol) && rest.empty? && kwargs.empty?)
          # (analysis's compare is `distance` since live knobs M1a)
          raise ArgumentError, "compare flips a sound's edits (compare :lead); to measure how far sounds are apart, distance #{[name, *rest].map(&:inspect).join(', ')}"
        end
        name ||= UI::Design.last or raise ArgumentError, 'compare names a sound: compare :lead (a track or a named player)'
        s = Session.current
        raise ArgumentError, "compare #{name.inspect}, :before takes no except:" if before && except
        raise ArgumentError, "compare: match: is for two versions: compare #{name.inspect}, :before, match: true" if !match.nil? && !before
        raise ArgumentError, "compare: match: takes true or false (got #{match.inspect})" unless [nil, true, false].include?(match)
        s.meant { before ? s.compare_versions(name, match: match) : s.compare_sound(name, except: except) }
      end

      # REVERT: puts the parameters of +names+ (sounds, sections, or
      # parameters; see #compare) back to their definition and takes out
      # their live cables.  One undo step.  Returns a line.
      #
      #     revert :"lead/fenv"
      #     revert :lead
      def revert(*names)
        names = [UI::Design.last].compact if names.empty?
        raise ArgumentError, 'revert names a sound or a parameter: revert :lead, revert :"lead/cutoff"' if names.empty?
        session_command(nil, label: "revert #{names.map(&:inspect).join(', ')}", knobs: true) { |s, _t| s.revert_sound(*names) }
      end

      # `update!` (WRITE on the unit; the maintainer's name, 2026-12-18):
      # the edits of +name+ (a sound or a section) become its definition,
      # the values COMPARE and REVERT return to and a re-run of its code
      # keeps; with +values+, turns those first (`update! :lead, cutoff:
      # 600.hz`).  It changes the definition in the session; `save` keeps it
      # in the library.  One undo step.  Returns a line.
      def update!(name = nil, **values)
        name ||= UI::Design.last or raise ArgumentError, 'update! names a sound: update! :lead'
        session_command(nil, label: "update! #{name.inspect}", knobs: true) { |s, _t| s.update_sound!(name, **values) }
      end

      # Makes a recorded knob gesture (a held key in the racks pane: the
      # last one, or the last on knob +name+) its fitted curve on purpose:
      # takes replay the line it printed (the fitted keyframes) instead of
      # the raw steps they keep by default (takes reproduce what was heard;
      # this makes the performance the smoothed curve).  One undo step.
      # Returns the gesture's journal entry, or nil if there is none.
      def smooth_gesture(name = nil)
        s = Session.current
        s.meant { s.smooth_gesture(name.nil? ? nil : knob_name(name)) }
      end

      # Links knobs, so that one hand moves several.  Named alone, the others
      # play the first one's value; with ranges, each moves across its own as
      # the first goes from one end to the other, and a new name makes that
      # knob (0 to 1, starting where the first range's parameter is).  A turn
      # of a knob that follows takes it out of the link, which `undo` puts
      # back.  Sections link each parameter both have.  Returns a line.
      #
      #     link :"keys/dub/space", :"pad/dub/space"
      #     link :bright, "pad/filter/cutoff" => 400.hz..8000.hz, "pad/amp_env/release" => 0.2..1.5
      #     turn :bright, 0.8, over: 4
      def link(name, *others, at: nil, on: nil, in: nil, **ranges)
        point = LaunchPoint.of(binding) or return nil
        name = name.to_sym if name.is_a?(String)
        others = others.map { |o| o.is_a?(String) ? o.to_sym : o }
        session_command(nil, label: "link #{name.inspect}", knobs: true) { |s, t|
          s.link(name, *others, at: point.given? ? point : nil, start_time: point.given? ? nil : t, **ranges)
        }
      end

      # The links: a Hash from the knob that leads to what follows it, as its
      # `link` line has it (`{ bright: '"pad/cutoff" => 400.hz..6000.hz' }`).
      # What `wire` made is in `wires`.
      def links
        Session.current.links
      end

      # Remembers every knob's value as snapshot +name+ (at the launch
      # point; now by default), or only the values of +knobs:+ (knob names;
      # a rack's knobs with `rack(:dub).snap :wide`), or with a path first
      # those of a track or a section (`snap :"pad/filter", :dark`), so that
      # `recall :dark` moves nothing else.  Knobs that follow another by
      # `link` aren't in it: they go where that one goes.  With values
      # (`snap :dark, "pad/cutoff" => 400.hz`, as a saved set has it) it
      # remembers those, and no knob moves.  Returns the journal entry.
      def snap(name, as = nil, at: nil, on: nil, in: nil, knobs: nil, **values)
        point = LaunchPoint.of(binding) or return nil
        raise ArgumentError, "snap takes a path (snap #{name.inspect}, #{as.inspect}) or knobs:, not both" if as && knobs
        raise ArgumentError, 'snap takes values (snap :dark, "pad/cutoff" => 400.hz) alone, without a path or knobs:' if values.any? && (as || knobs)
        path, name = name, as if as
        session_command(name, label: "snap #{"#{path.inspect}, " if path}#{name.inspect}", kind: :snap, knobs: true) { |session, time|
          knobs = session.path_knobs(path) if path
          given = session.typed_snap(name, values) if values.any?
          session.snap(name, at: point, start_time: point.given? ? nil : time, knobs: knobs, values: given)
        }
      end

      # The snapshots: name => { knob => value } (a Hash), printed as a
      # compact table, one line a snapshot.
      def snaps
        Snapshots[Session.current.snapshots]
      end

      # #snaps' Hash, printed one line a snapshot with its first knob values
      # (sd-ux-fixes-1, the review's #25: it dumped every knob of every
      # snapshot).
      class Snapshots < Hash
        # The table's lines.
        def lines
          return ['no snapshots (snap :name remembers the knobs)'] if empty?
          width = keys.map { |k| k.inspect.length }.max
          map { |name, values|
            moves = values.respond_to?(:moves) ? values.moves : {}
            shown = values.first(5).map { |k, v| "#{Session::Name[k].leaf} #{moves[k]&.label || GraphNode::Knob.number(v)}" }
            "#{name.inspect.ljust(width)}  #{values.length} knob#{'s' unless values.length == 1}: #{shown.join(', ')}#{values.length > 5 ? ', ...' : ''}"
          }
        end

        def to_s = lines.join("\n")
        def inspect = "#<snaps #{keys.map(&:inspect).join(' ')}>"
        def pretty_print(q) = q.text(to_s)
      end

      # Turns every knob in snapshot +name+ back (see #turn for +over:+ and
      # +curve:+), or only some: +only:+ / +except:+ take knob names or a
      # rack's knob names (`recall :"dub/wide", only: [:space]`).  Returns
      # the journal entries.
      def recall(name, at: nil, on: nil, in: nil, over: nil, curve: nil, only: nil, except: nil)
        point = LaunchPoint.of(binding) or return nil
        knob_entries("recall #{name.inspect}", session_command(name, label: "recall #{name.inspect}", knobs: true) { |session, time|
          session.recall(name, at: point, over: over, curve: curve, start_time: point.given? ? nil : time, only: only, except: except)
        })
      end

      # Moves every knob +amount+ of the way from snapshot +a+ to snapshot
      # +b+ (0..1), or makes them follow +amount+ if it is a node or a knob
      # name (a crossfader).  Returns the journal entries.  Also available
      # as #crossfade.
      def xfade(a, b, amount = 0.5, at: nil, on: nil, in: nil, over: nil, curve: nil)
        point = LaunchPoint.of(binding) or return nil
        knob_entries("xfade #{a.inspect}, #{b.inspect}", session_command(a, label: "xfade #{a.inspect}, #{b.inspect}", knobs: true) { |session, time|
          session.xfade(a, b, amount, at: point, over: over, curve: curve, start_time: point.given? ? nil : time)
        })
      end
      alias crossfade xfade

      # Binds parameter or knob +name+ to the next panel control moved on
      # any MIDI input device (a KRONOS knob, a BCF2000 fader, a
      # controller on the default input): the set's binding, over the
      # sound's own cc: and the device's columns, saved with the set as an `assign` line naming what was
      # learned (`assign :"pad/filter/cutoff", cc: 22, input: "KRONOS"`).
      # Play controls (keys, wheels, joystick, pedals) are never learned.
      # It says what to move, then what it caught (the device, the control,
      # its address, and the knob that control moved until then, if any),
      # and once a learn each play control it passed by.
      # A control without a motor picks the value up; one with a motor
      # jumps.  An RPN or NRPN moved is learned as itself; a controller as
      # itself, which follows its 14-bit pair (1 with 33) once the input
      # shows they belong together.  +bits: 14+ asks for the pair before
      # any evidence, +bits: 7+ pins 7 bits.  Returns the knob.
      #
      #     learn :"pad/filter/cutoff"   # move a knob, a slider, a fader
      #     learn :cut, bits: 14         # a controller sending 14-bit pairs
      #     unlearn :"pad/filter/cutoff"
      def learn(name, bits: nil, **others)
        if others.key?(:input)
          # (his take, knobs-fixes-1: `learn :x, input: 'KRONOS'` raised
          # "unknown keyword: :input"; learn has no device filter)
          dev = others[:input]
          raise ArgumentError, "learn takes the next panel control moved on any device, so it has no input: " \
                               "(learn #{name.inspect}, then move one on #{dev}); to bind on #{dev} alone by its address: " \
                               "assign #{name.inspect}, cc: 71, input: #{dev.to_s.inspect} (surface #{dev.to_s.inspect} lists its controls)"
        end
        raise ArgumentError, "unknown keyword#{'s' if others.length > 1}: #{others.keys.map(&:inspect).join(', ')} (learn takes bits: 7 or 14)" unless others.empty?

        # (raises for no such knob before live MIDI opens)
        full = Session.current.meant { Session.current.knob!(knob_name(name)).name }
        session = attach_knob_input(Session.current, name) # (the session current after; see #knob)
        was = session.controls.learning
        k = session.meant { session.learn(full, bits: bits) }
        Internal.console_puts(learn_line(session, name, k.name, was)) if MB::Sound.live?
        k
      end

      # Forgets parameter or knob +name+'s MIDI controllers (what #learn
      # or #assign bound, the knob's own cc: from `knob :cut, cc: 74` or its code)
      # and stops a learn still waiting, so no controller moves it until
      # #learn, #assign, or `knob ..., cc:` gives it one again (the opposite of
      # #learn; Help::Opposites).  Saved documents then write the knob
      # without its controller.  Returns the knob.
      #
      # Example (bin/sound.rb):
      #     learn :cut      # turn a controller: it moves :cut
      #     unlearn :cut    # it doesn't any more
      def unlearn(name)
        s = Session.current
        s.meant { s.unlearn(knob_name(name)) }
      end

      # Binds parameter or knob +name+ to a controller named outright on
      # MIDI input +input+ (a device's name; the default input without):
      # cc: 74, cc: [1, 33] (a 14-bit pair), nrpn: 129, rpn: 0, note: 36
      # (a key or a button), with channel: 1-16 for one channel.  A set
      # binding (#learn's, saved as this line), replacing what that
      # address had on that input; +button+ :momentary (on while held),
      # :toggle (each press flips), or :unit_toggle (each message flips: a
      # switch that alternates by itself) makes a switch of it.  `knob :cut, cc:
      # 74` still gives a knob its own controller (the sound's).  Returns
      # the binding (it prints as this line).
      #
      #     assign :"pad/filter/cutoff", cc: 22, input: 'KRONOS'
      #     assign :"lead/sync", cc: 110, input: 'KRONOS', button: :toggle
      def assign(name, input: nil, channel: nil, button: nil, bits: nil, **address)
        s = Session.current
        s.meant { s.assign(knob_name(name), input: input&.to_s, channel: channel, button: button, bits: bits, **address) }
      end

      # Removes what #assign or #learn bound to parameter or knob +name+
      # (on +input+ only, if given), keeping the knob's own cc:.  Returns
      # the bindings removed.
      def unassign(name, input: nil)
        s = Session.current
        s.meant { s.unassign(knob_name(name), input: input) }
      end

      private

      # The line #learn says: what to move, on the devices here, what the
      # name resolved to when it was a track's (its level), and the learn
      # it replaced.
      def learn_line(session, given, name, was)
        words = { knob: 'knobs', slider: 'sliders', button: 'switches', fader: 'faders', encoder: 'encoders' }
        where = session.controls.devices.values.map { |d|
          if d.surface
            "#{d.name} faders and encoders 1-7"
          elsif d.profile
            "#{d.name} #{d.profile.panel.map { |c| words[c.kind] || c.kind.to_s }.uniq.join(', ')}"
          else
            "a controller on #{d.name || 'the default input'}"
          end
        }
        where = ['a controller on the default input'] if where.empty?
        text = +"learn #{name.inspect}: move a panel control (#{where.join('; ')})"
        text << "; #{given.inspect} is the track's level, #{name.inspect}" if given.is_a?(Symbol) && given != name && name.to_s == Session::Name.level(given).to_s
        text << "; stopped learning #{was.inspect}" if was && was != name
        text
      end

      # A knob name given to a command: a Symbol (a short alias of a knob's
      # full name resolves to it; Session::Lookup#full_knob_name), or a knob.
      # { knob name => value } for `turn :track, param: value, ...` (a track
      # +name+, no +value+, Symbol +keys+ naming its knobs), or nil for
      # other turns.  Raises ArgumentError naming the track's knobs for a
      # key that is none of them.
      def track_turn(name, value, keys)
        return nil unless name.is_a?(Symbol) && value.nil? && !keys.empty? && keys.keys.all?(Symbol)
        session = Session.current
        own = session.knobs.keys.select { |k| Session::Name.under?(k, name) }
        return nil if own.empty? && keys.each_key.none? { |p| session.track_strip_knob?(session.track_knob_name(name, p)) } # (Session#turn says which keywords it takes)
        keys.to_h { |p, v|
          kname = session.track_knob_name(name, p)
          unless session.knobs[kname] || session.track_strip_knob?(kname)
            raise ArgumentError, session.track_knob_message("turn #{name.inspect}, #{p}", name, p)
          end
          [kname, v]
        }
      end

      def knob_name(name)
        name = name.to_sym if name.is_a?(String)
        k = ValueSource.knob_of(name)
        return k.name if k
        s = Session.current
        # (a container's parameter path: :"wah/lp4[0]/resonance", or one
        # naming the panel's knob, :"lead/filter/cutoff"; live knobs M1a)
        if name.is_a?(Symbol) && Session::Name.path?(name) && !s.knob_called(name)
          k = (s.param_knob(name) rescue nil)
          return k.name if k
        end
        (name.is_a?(Symbol) && s.full_knob_name(name)) || name
      end

      # Points knobs at the session's MIDI input (see
      # Session::Knobs#knob_midi), attaching live MIDI input to it.
      def listen_knob_midi(session, k)
        attach_knob_input(session, k.name)
        session.listen_knob(k)
      end

      # Attaches live MIDI input to +session+'s knob input (see
      # Session::Knobs#knob_midi) for knob +name+, warning if there is
      # none.  Returns the session current after (opening live MIDI may
      # switch an empty session's output; see
      # PlaybackMethods#live_midi_latency): callers holding knobs keep
      # their session, since knobs are set state.
      def attach_knob_input(session, name)
        input = session.knob_midi
        if input.is_a?(Session::MidiInput)
          begin
            attach_live_midi(session, input.name)
          rescue => e
            warn "Knob #{name.inspect}: no live MIDI input (#{e.class}: #{e.message})"
          end
        end
        Session.current
      end

      # Attaches live MIDI input for the knobs in +knobs+ (a Hash from
      # name to Knob, as Session::Knobs#adopt_knobs returns) that have a
      # controller, so graph documents' `knob ..., cc:` lines work as the
      # console's `knob ..., cc:` does.
      def attach_knob_midi(session, knobs)
        knobs.each_value { |k| listen_knob_midi(session, k) if k.cc }
      end

      # Journal entries for the changes a command returned.
      def knob_entries(label, value)
        return value unless value.is_a?(Array) && value.all?(Session::Changes::Change)
        session = Session.current
        KnobEntries.new(label, value.map { |c| session.move_shown(session.journal[c.seq]) })
      end

      # The journal entries of a recall or xfade (an Array), printed as one
      # line (sd-ux-fixes-1, the review's #25: 8-17 `#<turn ...>` lines a
      # recall): "recall :dark: 8 knobs land 17:3 (cut, res, drive, ...)".
      class KnobEntries < Array
        def initialize(label, entries)
          super(entries)
          @label = label
        end

        # The one line.
        def summary
          return "#{@label}: no knobs" if empty?
          names = map { |e| e.subject.is_a?(Symbol) ? Session::Name[e.subject].leaf : e.subject }
          lands = map(&:lands).uniq
          when_text = lands.length == 1 ? "#{length == 1 ? 'lands' : 'land'} #{lands.first}" : "land #{lands.first}..#{lands.last}"
          states = map(&:status).uniq
          queued = states == [:queued] ? ' (queued)' : ''
          note = filter_map { |e| e.data[:shown_note] }.first
          "#{@label}: #{length} knob#{'s' unless length == 1} #{when_text}#{queued}#{", #{note}" if note} (#{names.first(6).join(', ')}#{length > 6 ? ', ...' : ''})"
        end

        def inspect = "#<#{summary}>"
        def to_s = summary
        def pretty_print(q) = q.text(summary)
      end
    end
  end
end
