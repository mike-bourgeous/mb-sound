module MB
  module Sound
    class Session
      # The gain stage of each player's strip (contract K7: fade, then
      # gain, then mute/solo, then the routes; design/notes/arrangement.md
      # "Track levels"): a player name's level is the Session knob
      # :"name/level" (a linear gain, 0..MAX_LEVEL, default 1), made the
      # first time something sets it (#level, a scene or section value, a
      # turn of the track's name, a trigger track's route), so a Session
      # that never sets a level renders as before and saves no level knobs.
      # Being a knob, a level turns at launch points and over ramps,
      # follows nodes and knobs, is journaled (:turn changes), undoable,
      # replayed by takes, saved by set documents (a `knob :"bass/level"`
      # header line), and listed by #knob_info.
      #
      # Levels belong to names like mute flags: a graph replacing :bass
      # plays at :bass's level, and an armed track's monitor (:"lead/live")
      # and a cue player (:"lead/cue") play at their track's level.
      #
      # Readers (`duck(:kick)`, `bus(:kick)`, `duck(:drums, only: :kick)`)
      # hear the player before its level (pre-fader, the maintainer's
      # 2026-10-30 decision: pulling a kick's fader down doesn't change how
      # hard it ducks the bass), except a trigger track, whose level is its
      # only fader (`level :pump, 0` turns a pump off).  How hard a player
      # drives its readers is its key level, the knob :"kick/key" (also a
      # linear gain, 0..MAX_LEVEL, default 1, made when first set:
      # #key_level), applied to every reader of the name, `only:` readers
      # included.
      #
      # Beside the level sits the player's pan (track-strip-1, the
      # maintainer, 2026-12-06: "instrument -> fx -> gain+pan (with
      # pre/post-fader sends branching appropriately)"): the knob
      # :"name/pan" (-1..1, default 0, made when first set: #pan), on the
      # balance law for mono and stereo players alike, so the center is
      # unity and an unpanned player renders as before.  It multiplies each
      # side's post-fader product (#pan_ramps): the main out, stems, and
      # post-fader sends hear it; readers and pre-fader sends don't.
      #
      # Two gains make the fader (track-strip-2, the maintainer,
      # 2026-12-06: "a main gain from which other gains are referenced, so
      # the scene can set an 'automation' level while `level` in the REPL
      # sets the track's base level"): the level (:"name/level", #level,
      # the console's `level`, `turn :name`, the tracks pane's keys, a
      # track's `level:`) is the base, and scenes and sections set the
      # automation level (:"name/auto", #auto_fader!; a scene's `level:`
      # and `name: -6.db` turn it, Arrangement#turn_knob), which multiplies
      # it.  A scene's `level: 1` is "at the base", so a launch never
      # undoes a level set by hand.  Both are Session knobs on the same
      # range and taper, made when first set; with neither made, or both
      # at unity, nothing is multiplied.
      module Faders
        # The highest level: +12 dB.
        MAX_LEVEL = 4.0

        # The range of every level knob.
        LEVEL_RANGE = (0.0..MAX_LEVEL).freeze

        # The range of every pan knob: -1 left, 0 the center, 1 right.
        PAN_RANGE = (-1.0..1.0).freeze

        # Pan gains below this are silence (a hard pan's far side).
        PAN_FLOOR = 1e-9

        # The name of player name +name+'s level knob (:"bass/level").
        def level_name(name)
          Name.level(name)
        end

        # The level knob of player name +name+ (or of the track whose
        # monitor or cue player it is), or nil if none was made.
        def fader(name)
          owner = Name[name].strip_owner
          level = @fader_names[owner] ||= Name.level(owner)
          @knob_lock.synchronize { @knobs[level] }
        end

        # The level knob of player name +name+, made at unity if there is
        # none (see the module comment).  Returns nil if the name is taken
        # by something else (after MB::Sound.live_error).
        def fader!(name)
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          fader(name) || knob(level_name(Name[name].strip_owner), 1.0, range: LEVEL_RANGE)
        end

        # Sets player name +name+'s level (see the module comment) to
        # +value+: a linear gain (`-6.db`, 0.5, 0 for silence, up to
        # MAX_LEVEL), a knob name, or a node to follow; right away with a
        # short glide (none while no player of the name has played yet:
        # see #unheard_level?), at a launch point (+on:+, +in:+, +at:+), or
        # over +over:+ (a ramp, shaped by +curve:+, from where it is or
        # +from:+).
        # Without a value, returns the level as a Decibels (0.db when none
        # was set).  Returns the :turn Change otherwise.
        def level(name, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil, start_time: nil)
          if value.nil?
            k = fader(name)
            return level_db(k ? strip_value(k) : 1.0)
          end
          point = LaunchPoint.of(binding) or return nil
          value = Decibels.typed_gain(value, 'level')
          from = Decibels.typed_gain(from, 'level from')
          check_level_value(value)
          k = fader!(name) or return nil
          turn(k.name, value, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: start_time)
        end

        # The levels that were set: player name => Decibels (a held value,
        # or where a ramp or follow is now).
        def levels
          @knob_lock.synchronize { @knobs.dup }.each_with_object({}) { |(n, k), h|
            nm = Name[n]
            h[nm.owner] = level_db(strip_value(k)) if nm.level?
          }
        end

        # The name of player name +name+'s automation level knob
        # (:"pad/auto").
        def auto_level_name(name)
          Name.auto(name)
        end

        # The automation level knob of player name +name+ (of the track
        # whose monitor or cue player it is), or nil if none was made.
        def auto_fader(name)
          owner = Name[name].strip_owner
          auto = @auto_fader_names[owner] ||= Name.auto(owner)
          @knob_lock.synchronize { @knobs[auto] }
        end

        # The automation level knob of player name +name+, made at unity if
        # there is none.  Returns nil if the name is taken by something
        # else (after MB::Sound.live_error).
        def auto_fader!(name)
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          auto_fader(name) || knob(auto_level_name(Name[name].strip_owner), 1.0, range: LEVEL_RANGE)
        end

        # Player name +name+'s automation level (see the module comment) as
        # a Decibels (0.db when no scene or section set one).
        def auto_level(name)
          k = auto_fader(name)
          level_db(k ? strip_value(k) : 1.0)
        end

        # The automation levels that were set: player name => Decibels.
        def auto_levels
          @knob_lock.synchronize { @knobs.dup }.each_with_object({}) { |(n, k), h|
            nm = Name[n]
            h[nm.owner] = level_db(strip_value(k)) if nm.auto?
          }
        end

        # The knob a scene's or section's value for +name+ turns: a track's
        # level (its name, :"pad/level", or a track hash's level:) turns
        # its automation level (:"pad/auto"), which multiplies the level a
        # hand set (see the module comment); any other name is itself.
        def scene_control_name(name)
          return name unless name.is_a?(Symbol)
          nm = Name[control_name(name)]
          nm.level? ? Name.auto(nm.owner) : name
        end

        # The name of player name +name+'s key level knob (:"kick/key").
        def key_level_name(name)
          Name.key(name)
        end

        # The key level knob of player name +name+ (of the track whose
        # monitor or cue player it is), or nil if none was made.
        def key_fader(name)
          owner = Name[name].strip_owner
          key = @key_fader_names[owner] ||= Name.key(owner)
          @knob_lock.synchronize { @knobs[key] }
        end

        # The key level knob of player name +name+, made at unity if there
        # is none.  Returns nil if the name is taken by something else
        # (after MB::Sound.live_error).
        def key_fader!(name)
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          key_fader(name) || knob(key_level_name(Name[name].strip_owner), 1.0, range: LEVEL_RANGE)
        end

        # Sets player name +name+'s key level (see the module comment): how
        # hard it drives the sidechain readers that read it (`duck(:kick)`,
        # `bus(:kick)`, `duck(:drums, only: :kick)`), whatever its fader and
        # fade say.  The same values and launch points as #level.  Without a
        # value, returns the key level as a Decibels.
        def key_level(name, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil, start_time: nil)
          if value.nil?
            k = key_fader(name)
            return level_db(k ? strip_value(k) : 1.0)
          end
          point = LaunchPoint.of(binding) or return nil
          value = Decibels.typed_gain(value, 'key_level')
          from = Decibels.typed_gain(from, 'key_level from')
          check_level_value(value)
          k = key_fader!(name) or return nil
          turn(k.name, value, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: start_time)
        end

        # The key levels that were set: player name => Decibels.
        def key_levels
          @knob_lock.synchronize { @knobs.dup }.each_with_object({}) { |(n, k), h|
            nm = Name[n]
            h[nm.owner] = level_db(strip_value(k)) if nm.key?
          }
        end

        # The name of player name +name+'s pan knob (:"pad/pan").
        def pan_name(name)
          Name.pan(name)
        end

        # The pan knob of player name +name+ (of the track whose monitor or
        # cue player it is), or nil if none was made.
        def pan_fader(name)
          owner = Name[name].strip_owner
          pan = @pan_fader_names[owner] ||= Name.pan(owner)
          @knob_lock.synchronize { @knobs[pan] }
        end

        # The pan knob of player name +name+, made at the center if there
        # is none.  Returns nil if the name is taken by something else
        # (after MB::Sound.live_error).
        def pan_fader!(name)
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          pan_fader(name) || knob(pan_name(Name[name].strip_owner), 0.0, range: PAN_RANGE)
        end

        # Sets player name +name+'s pan (see the module comment): where its
        # strip places it, from -1 (left) through 0 (the center, where it
        # plays as if there were no pan) to 1 (right), on the balance law
        # (PanLaws.balance: the favored side stays at full level, the other
        # fades out), after its level, before its post-fader sends and main
        # out.  The same values, launch points, and ramps as #level (a
        # number, a knob name, or a node to follow).  Without a value,
        # returns the pan (0.0 when none was set).
        def pan(name, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil, start_time: nil)
          if value.nil?
            k = pan_fader(name)
            return k ? strip_value(k) : 0.0
          end
          point = LaunchPoint.of(binding) or return nil
          check_pan_value(value)
          k = pan_fader!(name) or return nil
          turn(k.name, value, at: point, over: over, curve: curve, from: from, smooth: smooth, start_time: start_time)
        end

        # The pans that were set: player name => position (-1..1; a held
        # value, or where a ramp or follow is now).
        def pans
          @knob_lock.synchronize { @knobs.dup }.each_with_object({}) { |(n, k), h|
            nm = Name[n]
            h[nm.owner] = strip_value(k) if nm.pan?
          }
        end

        # The strip knob that +name+ (:"bass/level", :"bass/auto",
        # :"kick/key", :"pad/pan", or :"bass/legato") names, made at unity (the center) if it wasn't yet,
        # or nil if +name+ is none of these.
        def strip_knob!(name)
          nm = Name[name]
          if nm.level?
            fader!(nm.owner)
          elsif nm.auto?
            auto_fader!(nm.owner)
          elsif nm.key?
            key_fader!(nm.owner)
          elsif nm.pan?
            pan_fader!(nm.owner)
          elsif nm.legato?
            legato_fader!(nm.owner)
          end
        end

        # The range of a legato knob: the share of their lengths a clip's notes
        # sound for.  1 is where they join; past it they overlap, up to eight
        # of a line's at once (the chord an arpeggiator after it walks).
        LEGATO_RANGE = (0.05..8.0).freeze

        # The legato knob of player name +name+ (of the track whose monitor or
        # cue player it is), or nil if none was made: its clip's notes sound
        # as they are written.
        def legato_fader(name)
          owner = Name[name].strip_owner
          legato = @legato_fader_names[owner] ||= Name.legato(owner)
          @knob_lock.synchronize { @knobs[legato] }
        end

        # The legato knob of track +name+, made where its clip's own notes are
        # (Clip#legato) if there is none.  It is the track's, like its level:
        # it stays when the clip or the instrument changes, and says how the
        # notes of whatever clip plays there meet (MIDI::ClipSource::Legato).
        # Notes without a gate of their own (`~C4`, an arpeggiator's steps)
        # keep theirs.  Returns nil if the name is taken by something else
        # (after MB::Sound.live_error).
        def legato_fader!(name)
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          owner = Name[name].strip_owner
          k = legato_fader(owner) and return k
          clip = @arrangement&.tracks&.[](owner)&.clip
          MIDI::ClipSource::Legato.rehearse(clip, @transport) if clip.is_a?(Sequence::Clip)
          knob(Name.legato(owner), written_legato(owner), range: LEGATO_RANGE, curve: :exp,
               description: "How much of their lengths the notes sound for: 1 joins them, more overlaps them")
        end

        # The share of their lengths that the notes of track +name+'s clip are
        # written to sound for, within LEGATO_RANGE (of the first that has one).
        def written_legato(name)
          clip = @arrangement&.tracks&.[](name)&.clip
          clips = clip.respond_to?(:rows) ? clip.rows.values : [clip]
          share = clips.grep(Sequence::Clip).each { |c|
            c = c.played_through&.first || c
            e = (c.events.empty? && c.looping? ? c.events_for(0) : c.events).find { |x| !x.slid && x.legato != false } or next
            break e.legato || 1
          }
          share = Sequence::Clip::LEGATO unless share.is_a?(Numeric)
          share.to_f.clamp(LEGATO_RANGE.begin, LEGATO_RANGE.end)
        end

        # Raises an ArgumentError unless +value+ is a level #level takes: a
        # linear gain from 0 (-6.db), a knob name, or a node to follow.
        def check_level_value(value)
          case value
          when Numeric
            unless value.real? && value.finite? && value >= 0
              raise ArgumentError, "Levels are linear gains from 0 to #{MAX_LEVEL.round} (write -6.db for -6 dB; got #{value.inspect})"
            end
          when Symbol
            knob!(value)
          else
            raise ArgumentError, "A level is a gain (e.g. -6.db), a knob name, or a node (got #{value.inspect})" unless value.respond_to?(:sample) && value.respond_to?(:get_sampler)
          end
        end

        # Raises an ArgumentError unless +value+ is a pan #pan takes: a
        # position from -1 to 1, a knob name, or a node to follow.
        def check_pan_value(value)
          case value
          when Numeric
            unless value.real? && value.finite? && PAN_RANGE.cover?(value)
              raise ArgumentError, "A pan is a position from -1 (left) through 0 (the center) to 1 (right) (got #{value.inspect})"
            end
          when Symbol
            knob!(value)
          else
            raise ArgumentError, "A pan is a position from -1 to 1, a knob name, or a node (got #{value.inspect})" unless value.respond_to?(:sample) && value.respond_to?(:get_sampler)
          end
        end

        # Strip knob +k+'s value as listings show it: where a change landing
        # on its next frame puts it (a level set by `track ..., level:` or
        # `level` before anything rendered reads back at once;
        # Knob#settled_value), else where it is.
        def strip_value(k)
          (k.settled_value(ramps: false) || k.value).to_f
        end

        # Level gain +g+ as a set document writes it (track ..., level:):
        # a Decibels of at most six decimals when it reads back as exactly
        # +g+ (-11.6.db), else the gain itself (0.5).
        def self.level_value(g)
          g = g.to_f
          return g unless g.positive? && g.finite?
          db = 20 * Math.log10(g)
          [1, 2, 3, 4, 6].each do |n|
            d = MB::Sound::Decibels.new(db.round(n))
            return d if d.to_f == g
          end
          g
        end

        private

        # True if +k+ is a level, automation level, or pan knob (not a key
        # level) whose players have played no frame yet: none is playing,
        # or each one starts on the landing frame or later (a launch on the same sample, before or
        # after the level in the queue).  A plain turn of such a level
        # lands without the knob's declick glide (lesson-fixes-1: `level
        # :kick, -18.db` landing with the kick's launch on a bar line glided
        # over 5 ms from unity, so the first hit played up to 18 dB loud);
        # there is no click to soften on a level nobody heard (nor on a pan:
        # `track :pad, ..., pan: -0.3` plays its first note panned).  Called on
        # the landing (under the render lock).
        def unheard_level?(k)
          nm = Name[k.name]
          return false unless nm.level? || nm.auto? || nm.pan?

          owner = nm.owner
          @mutex.synchronize { @players.each_value.none? { |p| p.heard? && Name[p.name].strip_owner == owner } }
        end

        # Linear gain +g+ as Decibels (to 0.01 dB; -Infinity.db for 0).
        def level_db(g)
          MB::Sound::Decibels.new(g > 0 ? (20 * Math.log10(g)).round(2) : -Float::INFINITY)
        end

        def init_faders
          @fader_names = {} # player name => its level knob's name (built once)
          @key_fader_names = {} # player name => its key level knob's name
          @pan_fader_names = {} # player name => its pan knob's name
          @legato_fader_names = {} # track => its legato knob's name
          @auto_fader_names = {} # player name => its automation level knob's name
        end

        # Player +p+'s pan gains over the frames [+frame+, +frame+ +
        # +frames+) for a stereo mix: nil at the center (or with no pan
        # knob), else [left, right], each nil at unity (the favored side of
        # the balance law), a Float while the pan holds still (cached per
        # player: nothing allocated per buffer), or an SFloat while it moves.
        def pan_gains(p, frame, frames)
          k = pan_fader(p.name) or return nil
          v = k.read(frame, frames)
          if v.is_a?(Numeric)
            return nil if v == 0
            cached = p.pan_gains
            return cached[1] if cached && cached[0] == v
            l, r = GraphNode::ChannelMixer::PanLaws.balance(v.to_f)
            # (a hard pan's far side is silent: cos(pi / 2) leaves 9e-17)
            gains = [l >= 1 ? nil : (l < PAN_FLOOR ? 0.0 : l.to_f), r >= 1 ? nil : (r < PAN_FLOOR ? 0.0 : r.to_f)].freeze
            p.pan_gains = [v, gains]
            return gains
          end
          # (in double precision, as a held pan is: the center is exactly 1
          # on both sides, so a glide through it plays it as unity)
          GraphNode::ChannelMixer::PanLaws.balance(Numo::DFloat.cast(v)).map { |g|
            g[g.lt(PAN_FLOOR)] = 0.0
            Numo::SFloat.cast(g)
          }
        end

        # The post-fader gain products of player +p+ for each side of a
        # stereo mix: its strip's +ramp+ (Session#render_player's post-fader
        # product, nil for unity) times its pan +gains+ (#pan_gains), in a
        # reused two-element Array.  A side at unity keeps +ramp+ itself; a
        # steady pan times a steady (frozen, cached) ramp is cached per
        # player, so a panned player at a steady level allocates nothing
        # per buffer.
        def pan_ramps(p, ramp, gains, frames)
          out = (p.pan_ramps ||= [nil, nil, nil, nil])
          out[0] = pan_ramp(p, ramp, gains[0], frames, 2)
          out[1] = pan_ramp(p, ramp, gains[1], frames, 3)
          out
        end

        # One side of #pan_ramps (+slot+ is where its cache lives).  The
        # cache is keyed on values, never on a buffer's identity: +ramp+ is
        # steady when it is nil (unity) or the player's own steady level
        # buffer (#fader_levels' +level_buf+, built once per level value and
        # never written), and then the key is that level's value.
        def pan_ramp(p, ramp, g, frames, slot)
          return ramp if g.nil?
          cache = p.pan_ramps
          lb = p.level_buf
          key = ramp.nil? ? :unity : (lb && ramp.equal?(lb[1]) ? lb[0] : nil)
          if g.is_a?(Float) && !key.nil?
            c = cache[slot]
            return c[2] if c && c[0] == key && c[1] == g && c[2].length == frames
            buf = ramp ? (ramp[0...frames] * g).freeze : Numo::SFloat.new(frames).fill(g).freeze
            cache[slot] = [key, g, buf]
            return buf
          end
          if ramp.nil?
            g.is_a?(Float) ? Numo::SFloat.new(frames).fill(g) : g
          else
            ramp * g
          end
        end

        # Player +p+'s level over the frames [+frame+, +frame+ + +frames+):
        # its level times its automation level (see the module comment),
        # nil at unity (or with neither knob), else a frozen SFloat (a
        # moving one when either moves).  Either at unity leaves the other
        # as it is, so a level alone plays bit for bit as before.
        def fader_levels(p, frame, frames)
          k = fader(p.name)
          a = auto_fader(p.name)
          return nil unless k || a || p.trim
          v = k ? k.read(frame, frames) : 1
          v = v * p.trim if p.trim
          if a
            w = a.read(frame, frames)
            if !w.is_a?(Numeric) || w != 1
              v = v.is_a?(Numeric) && v == 1 ? w : v * w
            end
          end
          if v.is_a?(Numeric)
            return nil if v == 1
            # (a steady level: one frozen buffer per player while the level
            # and buffer size hold, so nothing is allocated per buffer)
            cached = p.level_buf
            return cached[1] if cached && cached[0] == v && cached[1].length == frames
            buf = Numo::SFloat.new(frames).fill(v).freeze
            p.level_buf = [v, buf]
            return buf
          end
          v.is_a?(Numo::SFloat) ? v : Numo::SFloat.cast(v)
        end

        # The strip's tap points (contract K7's order: fade, level,
        # mute/solo, CUE's MAIN share, then the routes), each a gain product
        # that a destination hears the player through (nil for unity):
        # - readers: after the fade (#reader_levels; times the key level),
        # - pre-fader sends: after the fade, mute/solo, and MAIN share,
        #   skipping the level (this method),
        # - pre-mute sends: after the fade and MAIN share (this method with
        #   no +strip+),
        # - post-fader sends and the main out: after everything (the
        #   +ramp+ Session#render_player computes; kept as its own product
        #   so post-fader samples stay bit for bit what they were).
        # A send row (Buses#send_rows) is the same primitive at either
        # point: the send's level knob times the tap point's gains, added
        # into the bus input by Buses#acc_add.
        def pre_fader_levels(fade, strip, main)
          g = fade ? (strip ? fade * strip : fade) : strip
          main ? (g ? g * main : main) : g
        end

        # What player +p+'s readers hear it through over the frames
        # [+frame+, +frame+ + +frames+) (see the module comment): its +fade+
        # (pre-fader), its fader +level+ too for a trigger track, times its
        # key level; nil at unity.
        def reader_levels(p, fade, level, frame, frames, trigger)
          g = trigger ? (fade ? (level ? fade * level : fade) : level) : fade
          key = key_fader_levels(p.name, frame, frames) or return g
          g ? g * key : key
        end

        # Player name +name+'s key level over [+frame+, +frame+ + +frames+):
        # nil at unity (or with no key level knob), a Float while it holds
        # still, else an SFloat.
        def key_fader_levels(name, frame, frames)
          k = key_fader(name) or return nil
          v = k.read(frame, frames)
          if v.is_a?(Numeric)
            return nil if v == 1
            return v.to_f
          end
          v.is_a?(Numo::SFloat) ? v : Numo::SFloat.cast(v)
        end
      end
    end
  end
end
