require 'delegate'

require_relative 'per_session'

module MB
  module Sound
    class Session
      # Knobs on a Session (contract K6; see GraphNode::Knob and
      # design/notes/arrangement.md): named values that graphs read with
      # `knob(:cut)` and performers move with #turn, through the change
      # queue like every other change (exact landing frames, journaled,
      # undoable, replayed exactly by takes).  Knob names share the
      # Session's namespace with tracks and mute groups (see Names).
      #
      # The Session advances the knobs that move once per buffer (those at
      # rest sleep; see #advance_knobs), before its players render, so
      # readers in any number of graphs (asleep or not) see the same values,
      # and ramps land on the same frames at any buffer size.
      #
      # Snapshots (#snap, #recall, #xfade) remember and morph between the
      # values of every knob.
      module Knobs
        # Which knobs a Session looks at each block (#advance_knobs):
        # :woken, those something woke (GraphNode::Knob#wake); :check, the
        # same, raising when a sleeping knob doesn't rest (a missed wake) or
        # the walk lost one (the specs run so); :all, every knob, to compare
        # against.  Env MB_SOUND_KNOB_WALK.
        WALKS = %i[woken check all].freeze

        class << self
          attr_reader :walk

          def walk=(mode)
            raise ArgumentError, "a knob walk is one of #{WALKS.map(&:inspect).join(', ')} (got #{mode.inspect})" unless WALKS.include?(mode)
            @walk = mode
          end
        end
        self.walk = (ENV['MB_SOUND_KNOB_WALK'] || 'woken').to_sym

        # The subject of a knob change for undo snapshots (knob names share
        # the namespace with tracks, but a raw `bg :name` player could use
        # one).
        # Undo subject of knob +name+'s changes: the +knob+ they moved (Change's;
        # nil for whichever has the name).
        KnobSubject = Data.define(:name, :knob)
        Undo.subject KnobSubject, snapshot: :knob_snapshot, restore: :restore_knob_change

        # Knob names turned this session (#turn), per Session: the patch
        # inspector's entries mark them touched (UI::Inspect::Entry#touched;
        # live-params-1), so a surface's focused view can show them.
        TOUCHED = PerSession.new(:touched_knobs)

        # Why a time written as tempo length +now+ (a Sequence::Duration;
        # its knob or path +what+, as text) refuses +value+ (a number or
        # seconds), naming both forms (#knob_value, Container's `with`).
        def self.length_refusal(what, now, value)
          shown = RubyValue.text(now) || now.to_s
          "#{what} is a tempo length (#{shown} now), so it takes lengths (turn #{what}, #{RubyValue.text(now * 2) || '1.n4'}), " \
            "not #{value.is_a?(Numeric) ? 'a plain number' : 'seconds'}; for a time in seconds, write the time in seconds in the code instead of #{shown}; nothing was changed"
        end

        # The knob names turned in this session (a frozen Set).
        def touched_knobs
          TOUCHED[self] || EMPTY_TOUCHED
        end

        # Notes knob +name+ as turned (#turn, UI::Inspect.write).
        def note_touched(name)
          set = TOUCHED[self]
          return if set&.include?(name)

          TOUCHED[self] = (set || EMPTY_TOUCHED).dup.add(name).freeze
        end

        # (no knob turned yet)
        EMPTY_TOUCHED = Set.new.freeze
        Undo.claim :knob_undo_subject, order: 40

        # A knob's state around a change, for undo (see Knob#state_at): what
        # it holds or follows, and its +spec+, put back only where the change
        # landed another (SoundEdits::Landing).
        KnobState = Struct.new(:mode, :value, :spec, keyword_init: true)

        # A live knob gesture (a held key in the racks pane; see
        # #preview_turn): the knob's name, the frame and timeline position
        # of its first step, the knob's state before it (for undo), its
        # steps ([frames after the first, value], one per span at most), the
        # timeline's whole notes per frame there (for printing times), and
        # the fitted MB::Sound::Gesture its line printed (see
        # #gesture_line).
        # +knob+ is the one the hand is on: the sound heard's when it began.
        KnobGesture = Struct.new(:name, :frame, :pos, :before, :steps, :per_sample, :fitted, :knob, keyword_init: true)

        # The first frame of the buffer (span) being rendered, while knobs
        # and players render it (nil otherwise).  Knob readers read this
        # frame's values.
        attr_reader :knob_frame

        # What knobs listen to for controllers (#learn, cc:): the Session's
        # default MIDI input (see MidiIn#midi_in; the console attaches live
        # input to it) unless set to another MIDI::Stream or MidiInput.
        def knob_midi
          @knob_midi || midi_in
        end

        attr_writer :knob_midi

        # Defines a knob named +name+ starting at +default+ (see
        # GraphNode::Knob::Spec for the options: range:, curve:, unit:, cc:,
        # takeover:, smooth:), or returns the existing one.  Defining a knob
        # again changes its options and keeps its value (graphs keep reading
        # the same knob).  Without a default or options, an unknown name
        # raises with suggestions.  The name is claimed in #names (a name
        # used by a track or group goes through MB::Sound.live_error).
        #
        # +own+ is the sound (a Session::Container) that owns a new knob
        # (Session::Sounds); without it a new one is the Session's.  With +line+
        # (Sounds#line_knob) it is, also when a sound has one of the name.
        def knob(name, default = nil, own: nil, line: false, **spec)
          raise ArgumentError, "Knob names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          # (level and key level knobs move along the fader taper, whoever
          # makes them: Faders, a set document's knob line, a scene)
          spec = spec.merge(curve: :fader) if !spec.key?(:curve) && (!spec.empty? || !default.nil?) && Name[name].then { |nm| nm.level? || nm.auto? || nm.key? }

          spec = spec.merge(curve: :send) if !spec.key?(:curve) && !spec.empty? && send_named(name)

          existing = own || line ? @knob_lock.synchronize { (own ? own.table : @knobs)[name] } : knob_named(name)
          if existing
            options = spec.dup
            options[:default] = default unless default.nil?
            unless options.empty?
              # An implicit knob (below) defined at last: its readers keep
              # reading it, and it moves to the new default
              was_implicit = existing.implicit
              existing.implicit = false
              # (as a new knob: the implicit 0..1 range doesn't carry over)
              existing.respec(**(was_implicit ? { range: nil, curve: :linear }.merge(options) : options))
              existing.set(existing.spec.default, frame: @frame) if was_implicit && !existing.spec.default.nil?
            end
            return existing
          end

          if default.nil? && spec.empty?
            full = full_knob_name(name)
            return knob_named(full) if full
            return implicit_knob(name) if MB::Sound.live?
            raise ArgumentError, "No knob #{name.inspect}#{knob_suggestion(name, define: true)}"
          end

          return nil unless own || @names.claim(name, :knob)

          rate = output_open? ? sample_rate : 48000
          k = nil
          @render_lock.synchronize {
            k = GraphNode::Knob.new(name, default, session: self, sample_rate: rate, frame: @frame, **spec)
            own ? own_knob(k, own) : @knob_lock.synchronize { change_walk(k) { @knobs[name] = k } }
          }
          own ? own.knob_made(k) : k
        end

        # Defines knob +name+ (see #knob) and, if the Session had it, moves
        # it to the new +default+ (a set document's `knob` line over a knob
        # the session has; GraphIO::Loader#session_knob): the new options
        # and the value land together as one :turn change (journaled,
        # undoable) at the issuing context's time (a scheduled block's: its
        # exact frame at any buffer size; fix-knob-reload, batch 42's soak
        # seed 789008, where the value landed on the first frame of the
        # buffer running the block, ahead of its time), else now.  Options
        # are checked here, before the change lands.  Returns the knob
        # (nil if the name is taken, as #knob).
        def redefine_knob(name, default, **spec)
          k = knob_named(name)
          return knob(name, default, **spec) unless k

          value = k.spec.respec(default: default, **spec).default
          time = Session.context&.time_for(self)
          knob_change(k, time, { value: value }) { |kn, frame, _t|
            knob(name, default, **spec)
            # (against where the knob is headed, its queued segments
            # included: a turn landing on the same frame first left #target
            # at the old value, so a set's knob line equal to it was skipped
            # and the turn won; take-friction-3, train 90's set-load check)
            kn.set(value, frame: frame) if kn.queued_state != [:hold, value]
          }
          k
        end

        # The default of a knob read before it was defined (live; see
        # #implicit_knob).
        IMPLICIT_DEFAULT = 0.5

        # The range of a knob read before it was defined.
        IMPLICIT_RANGE = 0.0..1.0

        # Live mode (MB::Sound.live?), a graph reading knob +name+ before it
        # was defined defines it (omnibus9; the maintainer's ux-r4 note 5):
        # IMPLICIT_DEFAULT of IMPLICIT_RANGE, flagged GraphNode::Knob#implicit
        # (knob_info says so), with a one-line note.  A later `knob :x, ...`
        # gives it its range, curve, and default without losing its readers.
        # Scripts and specs stay strict (#knob raises with a hint).
        def implicit_knob(name)
          return nil unless @names.claim(name, :knob)

          rate = output_open? ? sample_rate : 48000
          k = nil
          @render_lock.synchronize {
            k = GraphNode::Knob.new(name, IMPLICIT_DEFAULT, session: self, sample_rate: rate, frame: @frame, range: IMPLICIT_RANGE)
            k.implicit = true
            @knob_lock.synchronize { change_walk(k) { @knobs[name] = k } }
          }
          warn "knob #{name.inspect} wasn't defined: made it #{IMPLICIT_DEFAULT} of #{IMPLICIT_RANGE} for now; " \
            "`knob #{name.inspect}, value, range: lo..hi` sets it (what reads it keeps reading it)#{knob_suggestion(name)}"
          k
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
          name = name.to_sym if name.is_a?(String) && name.include?('/') # (a path typed as a String: "lead/cutoff")
          return name unless name.is_a?(Symbol)
          return name if knob_named(name)
          full_knob_name(name) || primary_control(name) || name
        end

        # The Session's knob names less its tracks' strip knobs (see
        # #track_strip_knob?), which belong to their tracks: listings of a
        # set's knobs (`demo`, set summaries, `now`) leave them to the
        # tracks' lines (track-strip-2: the demos' faders moved onto
        # track level:).
        def set_knob_names
          # (and a track's inner numbers, cells, which count with it too:
          # live knobs M3b)
          knobs.filter_map { |n, k| n unless track_strip_knob?(n) || !Knobs.panel_knob?(k) }
        end

        # True if +name+ names a track's level, automation level, key
        # level, or pan knob (:"bass/level", :"bass/auto", :"kick/key",
        # :"pad/pan"), made yet or not (see Faders).
        def track_strip_knob?(name)
          return false unless name.is_a?(Symbol)
          return true if Name[name].send? # (a send's amount: its track's, or its bus's)
          nm = Name[name]
          (nm.level? || nm.auto? || nm.key? || nm.pan?) && @names.kind(nm.owner) == :track
        end

        # A track hash's strip knobs (see #track_knob_name), suggested for
        # misspelled ones.
        STRIP_PARAMS = %w[level pan key auto].freeze

        # Mixer words for a track's fader and pan that aren't its knobs'
        # names, and the knob meant (track-strip-2; the console's `gain
        # :pad` and friends: ErrorFormat::FADER_ON_TRACK).
        FADER_WORDS = { gain: 'level', volume: 'level', vol: 'level', trim: 'level', fader: 'level', balance: 'pan', position: 'pan' }.freeze

        # The knob name a track's knob +param+ has in a track hash (scene
        # and section values `drums: { energy: 0.8 }`) and in `turn :drums,
        # energy: 0.8` (form-knobs-1, 2026-11-22): :level, :auto, :key, and
        # :pan are the track's strip knobs (:"drums/level", as `drums:
        # -6.db` and `turn :drums, -6.db` are; a scene's or section's level
        # turns :"drums/auto", Faders#scene_control_name), anything else its param knob by the one rule
        # (Name.param: :"drums/energy"; a patch param named level is
        # :"drums/patch_level", written patch_level:).
        def track_knob_name(track, param)
          return Name.level(track) if param == :level
          return Name.key(track) if param == :key
          return Name.pan(track) if param == :pan
          return Name.auto(track) if param == :auto
          Name.param(track, param)
        end

        # The knob param names of track +track+ (short: [:energy, :fill,
        # :level]) as track hashes and `turn :drums, energy:` write them
        # (see #track_knob_name), for listings and suggestions.
        def track_knob_params(track)
          prefix = "#{track}/"
          own = knobs.keys.select { |k| k.is_a?(Symbol) && k.name.start_with?(prefix) && Name[k].parts.length == 2 }
          own.map { |k| Name[k].leaf }
        end

        # Why knob +param+ of track +track+ isn't there, with a
        # did-you-mean from the track's own knobs (short names), for
        # +what+ (the command or scene that named it).
        def track_knob_message(what, track, param)
          params = track_knob_params(track).map(&:to_s)
          # (the strip's words too, and the mixer words people reach for:
          # `pad: { gain: 0.5 }` meant level:; track-strip-2)
          hint = FADER_WORDS[param.to_sym] || DidYouMean::SpellChecker.new(dictionary: (params + STRIP_PARAMS).uniq).correct(param.to_s).first
          "#{what}: #{track.inspect} has no knob #{param}#{hint ? " (did you mean #{hint}:?)" : ''}" \
            "#{params.empty? ? ' (it has no knobs yet: a generator or preset makes them when the track plays it)' : " (its knobs: #{params.join(', ')})"}"
        end

        # The length (a Duration) of `over: :section` for a change landing
        # at timeline position +time+ (form-knobs-1): from there to the end
        # of the form section pass playing at +time+ (a pass that is
        # starting, Form::Playback#begin_pass, gives its end through the
        # Context's +section_end+; a manual turn or `go` while a form plays
        # ramps to the end of the current pass).  Raises an ArgumentError
        # naming the spellings that work when no section plays there.
        def section_over(time)
          ending = section_end_at(time)
          return Sequence::Duration.new(ending - time) if ending && ending > time
          raise ArgumentError, 'over: :section ramps to the end of the form section playing where it lands, and no section is playing there ' \
                               '(over: 4 for four bars, or over: 2.bars)'
        end

        # Where the form section playing at +time+ ends (see #section_over),
        # or nil.
        private def section_end_at(time)
          ctx = Session.context&.section_end
          return ctx[1].call if ctx && ctx[0].equal?(self)
          pb = @arrangement&.playback
          return nil unless pb && !pb.ended? && pb.pass_start && pb.boundary
          pb.pass_start <= time && time < pb.boundary ? pb.boundary : nil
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

        # The knob named +name+ (or the control it stands for: see
        # #control_name), raising with suggestions if there is none.
        def knob!(name)
          name = name.to_sym if name.is_a?(String) && name.include?('/')
          known = ValueSource.knob_of(name)
          return known if known
          name = control_name(name)
          k = knob_named(name)
          # (a track's level and key level knobs are made at unity when
          # first used; Faders)
          k ||= strip_knob!(name) if track_strip_knob?(name)
          k ||= master_trim_knob! if name == Master::TRIM # (the master trim too; Master#master_trim_knob)
          # (a path's other name, an envelope's :"segment[0]/time")
          k ||= cell_at(name) unless panel_holding(name)
          k ||= (full = path_ending(name)) && knob_named(full)
          if k.nil? && (held = panel_holding(name))
            raise ArgumentError, "#{name.inspect} is held by the panel's #{held.name.inspect}: turn that"
          end
          return k if k
          owner, rest = name.to_s.split('/', 2)
          why = rest && !owner.empty? && container?(owner.to_sym)&.exempt_reason(rest)
          raise ArgumentError, "#{name.inspect} has no knob: #{why}" if why
          raise ArgumentError, "No knob #{name.inspect}#{knob_suggestion(name, define: true)}"
        end

        # The knob at +name+, a path in a sound that isn't its knob's name
        # (Container#cell_at), or nil.
        def cell_at(name)
          owner, rest = name.to_s.split('/', 2)
          rest && !owner.empty? && container?(owner.to_sym)&.cell_at(rest) || nil
        end

        # The panel's knob that holds path +name+ of a sound
        # (:"pad/env/release", where the code gave the envelope the
        # instrument's release), or nil.
        def panel_holding(name)
          return nil unless name.is_a?(Symbol)
          owner, rest = name.to_s.split('/', 2)
          return nil if rest.nil? || owner.empty?
          e = container?(owner.to_sym)&.entry(rest)
          k = e&.knob
          k if k && (e.kind == :alias || k.cell&.kind == :panel) && k.name != name && knob_named(k.name).equal?(k)
        end

        # A path that is the end of more than one of a sound's routes
        # (:"lead/env/attack" with an envelope in the filter's cutoff and
        # another in its input): the message lists the full routes.
        class AmbiguousPath < ArgumentError; end

        # The full path a typed path +name+ ends (K40, knobs fixes 3: paths
        # route from names, `lead/filter/cutoff/env/attack`, and a path may
        # be typed as the shortest ending that is unique in its sound,
        # :"lead/env/attack" while one envelope is there), or nil when no
        # path of +name+'s sound ends so, or +name+ is a full path itself.
        # Raises AmbiguousPath, listing the full routes, when more than one
        # does: never a silent pick.  A path ends another at a segment
        # (`env/attack` ends `filter/cutoff/env/attack`, not
        # `amp_env/attack`); a cable's path (:"lead/cutoff/env") ends a
        # cable's.
        def path_ending(name)
          return nil unless name.is_a?(Symbol) || name.is_a?(String)
          owner, rest = name.to_s.split('/', 2)
          return nil if rest.nil? || rest.empty? || owner.empty?
          c = container?(owner.to_sym) or return nil
          rest = Container.normal(rest)
          return nil if c.path?(rest) # (a route itself, never another's ending)
          found = c.ending_paths(rest)
          return nil if found.empty?
          return Name.join(owner, found.first) if found.length == 1

          raise AmbiguousPath, "#{name.to_sym.inspect} could be #{found.map { |f| Name.join(owner, f).inspect }.join(' or ')}: " \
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
          parent = full.rpartition('/').first
          leaf = Name[name.to_sym].leaf.to_s.downcase
          leaf = PATH_SYNONYMS.fetch(leaf, leaf)
          limit = [1, leaf.length / 3].max
          scored = candidates.map(&:to_s).uniq.filter_map { |c|
            next if c == full
            cleaf = Name[c.to_sym].leaf.to_s.downcase
            d = if c.start_with?("#{full}.") then 0
                elsif cleaf.include?('.') && c.rpartition('/').first == parent && Knobs.cable_leaf_near?(leaf, cleaf) then 1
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
          src, word = cleaf.split('.', 2)
          return true if leaf == word || abbreviation?(leaf, word)

          lsrc, lword = leaf.split('.', 2)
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

        # The zooms of a knob listing (`knobs`, `knobs :lead, :all`): nil
        # the panel (every knob but a sound's inner numbers), :all every
        # knob, inner cells too (live knobs M3b: every track's inner
        # numbers are cells, :"lead/lp4/cutoff", too many to list first).
        ZOOMS = [nil, :all].freeze

        # True for a knob a listing shows at its first zoom (see ZOOMS):
        # anything but a sound's inner number (a cell of a named node or a
        # node by its DSL word).
        def self.panel_knob?(k)
          c = k.cell
          c.nil? || !c.literal?
        end

        # The knobs at +zoom+ (see ZOOMS), a Hash from name to knob.
        def listed_knobs(zoom = nil)
          check_zoom(zoom)
          all = knobs
          zoom == :all ? all : all.select { |_, k| Knobs.panel_knob?(k) }
        end

        # Raises for a zoom that isn't one of ZOOMS.
        def check_zoom(zoom)
          return if ZOOMS.include?(zoom)
          raise ArgumentError, "a knob listing's zoom is :all (every inner number too), or none for the panel (got #{zoom.inspect})"
        end

        # A number that changes whenever a knob is added, removed, renamed,
        # or takes a new cell (a track build or redefinition, an undo, a set
        # swap), so a cache of which knobs a panel shows (the controller
        # layer's columns) knows when to look again.  A count alone can stay
        # the same across a swap (one instrument for another with as many
        # knobs; the hardware test of live knobs M4, bug 4).
        def knob_generation
          @knob_lock.synchronize { @knob_generation }
        end

        # True if knob +k+ is heard already: what reads it played before this
        # span.  A cable that lands on it then fades in, and one that comes with
        # the sound (a set's, a scene's) is there from its first sample.
        # (+started+: a carried graph's own first sample is still to come.)
        #
        # A sound's knob is heard once that sound plays, a track's level or send
        # once the track does, and any other (a set's, a rack's :"dub/cut", the
        # master's) once anything does.
        def knob_heard?(k)
          sound = k.sound
          names = names_moved_by(k)
          effects = names.select { |n| chain_name?(n) }
          tracks = effects.empty? ? names - nobodys(names) : []
          @mutex.synchronize {
            if sound
              @players.each_value.any? { |p| p.started && p.container.equal?(sound) } || effects.any? { |n| chains_of(n)&.any? { |c| c.started && c.container.equal?(sound) } }
            elsif tracks.empty?
              @players.each_value.any?(&:started)
            else
              @players.each_value.any? { |p| p.started && tracks.include?(p.name) }
            end
          }
        end

        # Puts knob +k+ back in the walk (GraphNode::Knob#wake; any thread,
        # with the knob's lock held, so this takes no other lock).
        def knob_woken(k)
          @woken_knobs << k
          nil
        end

        # Notes a change #knob_generation counts that happened outside this
        # Session's own knob Hash (a knob's cell set: GraphNode::Knob#cell=).
        def knobs_changed!
          @knob_lock.synchronize { @knob_generation += 1 }
          nil
        end

        # Brings the standalone knobs in +sound+ (a graph, bundle, or Array
        # of graphs; e.g. a graph document's `knob` lines, which load as
        # GraphNode::Knobs belonging to no Session) into this Session, so
        # #turn, scenes, snapshots, and #learn work on them (omnibus6,
        # maintainer: "join knobs and live_error").  #add calls this for
        # every graph it plays; the console's `preset` when it loads.
        #
        # - A new name: the knob itself joins (claiming the name in #names;
        #   a track or group of that name goes through MB::Sound.live_error,
        #   and live the knob stays standalone), keeping its value.
        # - The name of a Session knob with the same range and curve: the
        #   graph reads the Session's knob instead (it keeps its value, so a
        #   document loaded twice, or two documents with a :cut knob, share
        #   one knob that `turn :cut` moves).  A different range or curve
        #   goes through MB::Sound.live_error (live: stays standalone).
        #
        # Knobs with a MIDI controller (+cc:+) listen to #knob_midi (the
        # console attaches live input to it; see KnobMethods).  Knobs of
        # this or another Session are left alone.  Returns the Session knobs
        # the graph now reads (a Hash from name to Knob).
        #
        # Rack knobs (RackMethods#rack_knob) are named here, for player
        # +player+ (see Racks#instance_knob_names): :"dub/space" for a rack in one
        # player, per instance (:"bass/dub/space") once it plays in
        # several, renaming the first instance's knobs.  A knob instance
        # joining its own earlier knob (the same player playing the rack
        # again) takes the knob's new range and curve.  Knobs with
        # +follow:+ start following their Session knob when they join.
        # +found+ is the graph's nodes when listed already
        # (Session#graph_nodes).  Yields each Session knob that the graph's own
        # knob joined now (not those it read already).
        def adopt_knobs(sound, player: nil, found: nil)
          found ||= to_nodes(sound).flat_map { |n| [n, *n.graph] }
          readers = found.grep(GraphNode::Knob::Reader)
          own = {}.compare_by_identity
          (readers.map(&:knob) + found.grep(GraphNode::Knob)).each { |k| own[k] = true }

          rack_knobs = own.keys.select { |k| k.rack_knob && !k.session && !k.rack_knob.share }
          rack_knob_keys = {}.compare_by_identity
          unless rack_knobs.empty?
            prune_rack_knobs
            names, renames = racks.instance_knob_names(rack_knobs, player) { |n| knob_named(n) }
            renames.each { |k, name| k.is_a?(GraphNode::Slot) ? rename_slot(k, name) : rename_knob(k, name) } # (a rack's slots share its keys: see Slots)
            names.each { |k, (name, rack, key)|
              k.respec(name: name)
              rack_knob_keys[k] = [rack, key]
            }
          end

          joined = {}
          fresh = []
          own.each_key do |k|
            if k.session
              joined[k.name] = k if k.session.equal?(self)
              next
            end

            existing = knob_named(k.name)
            if existing && existing.rack_knob && k.rack_knob && rack_knob_keys.key?(k) && !k.rack_knob.share
              # The same instance again (a player replaying the rack): the
              # rack's current range and curve
              if existing.range != k.range || existing.spec.curve != k.spec.curve
                existing.respec(range: k.range, curve: k.spec.curve)
                existing.set(existing.target || existing.value, frame: @frame, smooth: 0) unless existing.mode == :follow
              end
            end
            if existing
              if existing.range != k.range || existing.spec.curve != k.spec.curve
                MB::Sound.live_error(ArgumentError.new(
                  "The graph's knob #{k.name.inspect} (#{k.range} #{k.spec.curve}) doesn't match the session's (#{existing.range} #{existing.spec.curve}); rename one of them"
                ))
                next
              end

              readers.each { |r| r.rebind(existing) if r.knob.equal?(k) }
              k.redirect(existing)
              ([sound] + found).each { |n|
                doc = GraphIO.document_of(n)
                doc.knob_nodes[k.name] = [existing] if doc && doc.knob_nodes[k.name]&.any? { |x| x.equal?(k) }
              }
              joined[k.name] = existing
            else
              next unless @names.claim(k.name, :knob)
              @render_lock.synchronize {
                k.attach(self, frame: @frame, sample_rate: output_open? ? sample_rate : k.sample_rate)
                @knob_lock.synchronize { change_walk(k) { @knobs[k.name] = k } }
              }
              joined[k.name] = k
              fresh << k
            end
            yield joined[k.name] if block_given?
            if (rk = rack_knob_keys[k]) && joined[k.name]
              group = racks.knob_joined(rk[0], rk[1], k.rack_knob.knob, joined[k.name])
              @names.claim(group, :knob_group) if group
            end
          end

          fresh.each { |k| follow_rack_knob(k) if k.rack_knob&.follow }
          joined.each_value { |k| listen_knob(k) if k.cc }
          note_knob_readers(player, joined.keys) if player
          joined
        end

        # The Session knobs each player's graph read when it last joined
        # ({ player name => [knob names] }, frozen; replaced, never changed,
        # so threads read it without a lock): what "this track's knobs"
        # means beyond the knobs named under it (tracks-enter-1: the tracks
        # pane's Enter shows them in the knobs pane).  Names of knobs gone
        # since may stay; readers filter by the knobs that exist.
        def knob_readers = @knob_readers

        # Drops the rack knobs of players that are gone (see
        # Racks#prune_knob_instances): forgotten players' instances leave
        # the session's knobs and names, so listings and group turns don't
        # go stale.  Called when graphs join (#adopt_knobs) and when players
        # are forgotten.
        def prune_rack_knobs
          gone, groups, slots = racks.prune_knob_instances { |player| player_around?(player) }
          # (with the amounts of their cables)
          gone += gone.flat_map { |k| cable_amounts(k.cables) }.filter_map { |n| knob_named(n) }
          gone.each do |k|
            removed = @knob_lock.synchronize { change_walk(k) { @knobs.delete(k.name) } if @knobs[k.name].equal?(k) }
            @names.release(k.name) if removed
          end
          groups.each { |g| @names.release(g) if @names.kind(g) == :knob_group || @names.kind(g) == :slot_group }
          slots.each { |s| @names.release(s.path) if s.path && @names.kind(s.path) == :slot } # (racks R3; see Slots)
        end

        # Takes knobs +names+ out of the Session (their names freed) in the
        # running command, so undo puts the same knobs back, with their
        # values, specs, and learned controllers, and redo takes them out
        # again (KnobDrop; take-friction-2: a track's new patch drops the
        # knobs it doesn't read, Arrangement#unread_track_knobs).  Graphs
        # still reading one keep it until they go.  Returns { name => knob }
        # of those dropped.
        def drop_knobs(names)
          dropped = {}
          sounds = {}
          names.each do |n|
            dropped[n], sounds[n] = take_out_knob(n) || next
          end
          note_undo_extra(KnobDrop.new(self, sounds), dropped, dropped.transform_values { nil }) unless dropped.empty?
          dropped
        end

        # Notes knobs +names+ as made by the running command (a track's new
        # instrument; Arrangement#drop_track_knobs): undo takes them out
        # and redo puts them back, as #drop_knobs does the other way.
        def note_made_knobs(names)
          made = names.filter_map { |n| (k = knob_named(n)) && [n, k] }.to_h
          note_undo_extra(KnobDrop.new(self, made.transform_values { |k| holders_of(k) }), made.transform_values { nil }, made) unless made.empty?
          made
        end

        # Takes knobs +names+ out of the Session with no undo step: knobs a
        # refused build made (Arrangement#track's check), which nothing
        # reads.  Returns the names taken out.
        def forget_knobs(names) = names.select { |n| take_out_knob(n) }

        # The undo participant of #drop_knobs: puts each knob of a state ({
        # name => knob or nil }) back where it was (+sounds+: { name => the
        # sound that owns it, nil for the Session }), or takes it out (nil).
        class KnobDrop
          attr_reader :sounds

          def initialize(session, sounds)
            @session = session
            @sounds = sounds
          end

          def restore_undo_state(state)
            state.each { |n, k| k ? @session.put_back_knob(n, k, @sounds[n]) : @session.drop_knob_from(n, @sounds[n]) }
          end
        end

        # True if player +name+ is playing, stopped for #resume, waiting to
        # start in the change queue, or an arrangement track, a bus, or :master.
        def player_around?(name)
          @mutex.synchronize { @players.values.any? { |p| p.name == name && p.current? } || @stopped.key?(name) } ||
            @changes.dup.any? { |c| c.subject == name && c.starts } ||
            !!@arrangement&.tracks&.key?(name) || chain_name?(name)
        end

        # Renames Session knob +k+ to +name+ (a rack's knobs becoming per
        # instance; see #adopt_knobs), keeping its value, readers, and
        # snapshot values.
        def rename_knob(k, name, quiet: false)
          old = k.name
          return if old == name
          raise ArgumentError, "Knob #{name.inspect} exists already" if knob_named(name)
          return unless k.sound || @names.claim(name, :knob)

          @knob_lock.synchronize {
            table = k.sound ? k.sound.table : @knobs
            @snapshots.transform_values! { |snap| snap.key?(old) ? Snaps::Snapshot.renamed(snap, old, name) : snap }
            # (with its place in the Hash: a wake in between looked for it
            # under the old name and dropped it, #list_woken_knobs)
            change_walk(k) {
              table.delete(old)
              table[name] = k
              k.respec(name: name)
            }
          }
          @names.release(old) unless k.sound
          # (its cables' amounts are named after it, those of a cable that waits
          # for its bar too; one renamed takes its own cables' along)
          knobs.each_value.select { |a| a.name.to_s.start_with?("#{old}/") && a.name.to_s.end_with?('.amount') }.each { |a|
            next unless a.name.to_s.start_with?("#{old}/")

            to = Name.join(name, a.name.to_s.delete_prefix("#{old}/"))
            rename_knob(a, to, quiet: true) unless knob_named(to)
          }
          puts "Knob #{old.inspect} is #{name.inspect} now (rack #{k.rack_knob.rack_name.inspect} plays in more than one place)" if MB::Sound.live? && !quiet
        end

        # Makes rack knob +k+ follow the Session knob its +follow:+ names,
        # through the knob's own range and curve (the knob's position in
        # its range is the knob's position in its own).  A missing knob
        # goes through MB::Sound.live_error (live: the knob holds its
        # value).
        def follow_rack_knob(k)
          src_name = k.rack_knob.follow
          src = knob_named(src_name)
          unless src
            MB::Sound.live_error(ArgumentError.new(
              "Knob #{k.name.inspect} follows knob #{src_name.inspect}, which the session doesn't have#{knob_suggestion(src_name)}; define it first (knob #{src_name.inspect}, 0.5)"
            ))
            return
          end
          from = src.spec
          to = k.spec
          map = ->(x) { to.value(from.position(x).clip(0.0, 1.0)) }
          k.follow(src, frame: @frame, map: map, label: "knob(#{src_name.inspect}) through #{to.range.begin}..#{to.range.end}")
        end

        # Moves knob +name+ at the launch point (+on:+, +in:+, +at:+; see
        # LaunchPoint; right away by default, like mutes): to +value+ (a
        # number, limited to the knob's range; gliding over the knob's
        # +smooth:+ time, or +smooth:+ seconds here), over +over:+ (bars, a
        # Duration, or a Length) shaped by +curve:+ (a Curve name or
        # MB::Sound::Curve) in the knob's scale (from where it is, or
        # +from:+ a value), or following a graph node
        # (+value+ or +follow:+ a node or another knob's name) until it is
        # turned again.  Returns the Change (see Changes#change).
        #
        # A rack's knob group name (:"dub/space" once the rack plays in
        # several players; see Racks#knob_group?) turns every instance's
        # knob, returning the Changes.
        #
        # Keyframes (gesture-curves): `turn :space, 0 => 0.30, 1.n8 => 0.50,
        # 1.n4 => 0.62` moves through the values at those times after the
        # launch point (0, note lengths, Lengths, or bars), joined by a
        # monotone cubic in the knob's scale, or by +curve:+ (:linear,
        # :step, or a Curve name per segment; see MB::Sound::Gesture).  A
        # racks-pane gesture's line (#gesture_line) is this form.
        #
        # A build knob (one a track's patch reads while building, such as
        # the init voice's sync; Arrangement::BuildKnobs) takes plain values
        # only, and turning it rebuilds those tracks at their launch points
        # (+build: true+ is that rebuild's own turn).
        def turn(name, value = nil, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, follow: nil, smooth: nil, start_time: nil, build: false, **keys)
          # (a line still for a hand's gesture is on the knob the hand began on,
          # its sound gone since or not)
          hand = Session.context&.hand == :heard && @render_lock.synchronize { @knob_gestures[name] }&.knob
          name = control_name(name) unless hand
          if !hand && name.is_a?(Symbol) && (members = racks.group_members(name) || use_amounts(name))
            offset = binding.local_variable_get(:in)
            return members.map { |k| turn(k.name, value, at: at, on: on, in: offset, over: over, curve: curve, from: from, follow: follow, smooth: smooth, start_time: start_time, **keys) }
          end
          if !hand && name.is_a?(Symbol) && (copies = unison_copies(name))
            offset = binding.local_variable_get(:in)
            raise ArgumentError, "turn #{name.inspect} takes a value, not keyframes or from:/follow: (it turns #{copies.length} copies)" unless keys.empty? && from.nil? && follow.nil?
            return turn_copies(name, copies, value, at: at, on: on, in: offset, over: over, curve: curve, smooth: smooth, start_time: start_time)
          end
          check_turn_keywords(keys)
          point = LaunchPoint.of(binding) or return nil
          k = hand || knob!(name)
          note_touched(k.name) if k
          if value.nil? && keys.empty? && follow.nil? && over.nil? && from.nil?
            # (ux-friction-1 round 2: the maintainer's `turn :'a/envelope'`
            # with no value, after `turn :'a/drive'` said only "got nil")
            return MB::Sound.live_error(ArgumentError.new(
              "turn #{k.name.inspect} takes a value: it is at #{knob_info(:all)[k.name]} now (turn #{k.name.inspect}, #{GraphNode::Knob.number(k.range.end)} sets it)"
            ))
          end
          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)
          # (as it is where the turn lands: a scheduled block that gives a
          # track house_bass, then turns its decay, 1.n8, means house_bass's)
          here = knob_at(k, time)
          if !build && @arrangement&.build_knob?(k.name) && !(rebuilds = @arrangement.build_knob_tracks(k.name)).empty?
            if k.sound && !k.sound.equal?(@containers[k.sound.name])
              return MB::Sound.live_error(ArgumentError.new("#{k.name.inspect} is read as its sound is built, and another one is about to play: nothing was changed"))
            end
            # (3000.hz for a build knob's cutoff: its number; see #knob_value)
            typed = value.is_a?(MB::Sound::Pitch) || !(value.nil? || value.is_a?(Numeric) || value.respond_to?(:sample))
            value = (knob_value(k, value) or return nil) if typed && keys.empty? && follow.nil?
            unless keys.empty? && over.nil? && follow.nil? && from.nil? && value.is_a?(Numeric)
              now = k.value.to_f == k.value.round ? k.value.round : k.value
              return MB::Sound.live_error(ArgumentError.new("#{k.name.inspect} is read when #{rebuilds.join(', ')} build#{'s' if rebuilds.length == 1}, so it takes plain values (turn #{k.name.inspect}, #{now}): each turn rebuilds"))
            end
            value = k.stepped_value(knob_value(k, value))
            check_turn_value(k, value)
            warn_clamp(k, value)
            # (to the value it has: a plain turn, nothing to rebuild)
            return @arrangement.turn_build_knob(k, k.spec.clamp(value), rebuilds, point: point) unless k.spec.clamp(value) == (landing_turn(k)&.first || k.value)
          end
          unless keys.empty?
            raise ArgumentError, "Turn #{k.name.inspect} with keyframes (0 => a, 1.n8 => b) or a value, not both" unless value.nil? && over.nil? && follow.nil? && from.nil?
            keys = keys.transform_values { |v| v.is_a?(Numeric) && !v.is_a?(MB::Sound::Decibels) ? v : (v.nil? ? v : knob_value(here, v) || return) }
            hold_send(k, time)
            return turn_keys(k, keys, curve, point, start_time)
          end
          # (a tempo-length cell's gesture line gives a length: #gesture_line)
          gv = value.is_a?(Sequence::Duration) && k.cell&.literal? && k.spec.param&.type == :duration ? value.whole_notes.to_f : value
          return turn_keys(k, { 0 => gv.to_f }, nil, point, start_time) if gesture_for?(k, gv, over, follow, point)
          asked = !follow.nil?
          value = follow if asked
          given = value
          value = knob_value(here, value, follow: asked)
          return nil if value.nil? && !given.nil? # (a unit value it can't read, refused live)
          value = here.stepped_value(value) # (a declared param of whole steps holds them: Knob#steps?)
          check_turn_value(k, value)
          raise ArgumentError, "from: needs over: (a ramp)" if from && !over
          unless from.nil?
            from = knob_value(here, given_from = from) or return nil # (400.hz: its number, as the value's)
            raise ArgumentError, "from: must be a number (got #{given_from.inspect})" unless from.is_a?(Numeric) && from.real?
          end
          warn_clamp(here, value) if value.is_a?(Numeric)

          if over == :section
            # (to the end of the form section playing where it lands:
            # form-knobs-1; #section_over)
            over = begin
              section_over(time || self.now) # (self: turn has a local named now)
            rescue ArgumentError => e
              return MB::Sound.live_error(ArgumentError.new("turn #{k.name.inspect}: #{e.message}"))
            end
          end
          data = turn_data(value, over, curve).merge(from ? { from: from } : {}).merge(smooth.nil? ? {} : { smooth: smooth })
          start, time = start_with_sound(k, time) if over || !value.is_a?(Numeric)
          hold_send(k, time)
          c = knob_change(k, time, data, follows: start) { |kn, frame, t|
            # (a take replaying a level gesture's line, `level :drums,
            # -10.0.db`: the raw steps it recorded; see #gesture_line)
            raw = over.nil? && value.is_a?(Numeric) ? replayed_gesture(k.name, t, value.to_f) : nil
            if raw
              raw.each { |off, v| kn.set(v, frame: frame + off) }
            else
              apply_turn(kn, value, frame, t, over: over, curve: curve, smooth: smooth, from: from)
            end
          }
          c.sound = SoundEdits::Landing.new(knob: k, value: value.is_a?(Numeric) ? value.to_f : nil, spec: nil) if start
          c
        end

        # A send turned at +time+ after a line that waits: the line leaves it so.
        def hold_send(k, time) = (row = send_named(k.name)) && keep_send(row.from, row.to, time)
        private :hold_send

        # Knob +k+ as a turn landing at +time+ (nil: now) finds it: with the
        # kind, unit, and range of a new sound that lands by then (#Ahead), else
        # itself.
        def knob_at(k, time)
          return k if time.nil?
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| x.sound&.spec && x.knob.equal?(k) && x.time <= time } }
          c ? Ahead.new(k, c.sound.spec, sound_number(k)) : k
        end

        # A knob read as it will be once a new sound lands (#knob_at): its Spec
        # and number there.
        class Ahead < SimpleDelegator
          attr_reader :spec, :latest_value

          def initialize(knob, spec, value)
            super(knob)
            @spec = spec
            @latest_value = value
          end

          def range = @spec.range
          def stepped_value(v, from: nil) = steps? ? @spec.stepped_value(v, from: from) : v
          def steps? = !cell.nil? && @spec.stepped?
          def typed_text(v = @latest_value) = v.is_a?(Numeric) ? GraphNode::Knob.typed_text(v, Param.implied_unit(@spec, name)) : v.inspect
        end

        # Turns several knobs to plain values as one change (+pairs+: {
        # knob name => value }; KnobMethods#turn's `turn :kick, tune: 48.2,
        # decay: 0.41`, hand-tune-2): live knobs as #turn does, build knobs
        # all at once with one rebuild of the tracks that read them
        # (Arrangement#turn_build_knobs).  Run inside a Session#command, it
        # is one undo step.
        def turn_knobs(pairs, at: nil, start_time: nil)
          point = at.is_a?(LaunchPoint) ? at : LaunchPoint::NONE
          build = {}
          tracks = []
          pairs.each do |name, value|
            k = knob!(control_name(name))
            # (3000.hz for a cutoff: its number; see #knob_value)
            unless value.is_a?(Numeric) || value.nil?
              value = knob_value(k, value)
              next if value.nil?
            end
            unless value.is_a?(Numeric)
              raise ArgumentError, "turn several knobs to plain numbers (#{k.name.inspect} got #{value.inspect}); ramps and keyframes take one knob: turn #{k.name.inspect}, ..."
            end
            rebuilds = @arrangement&.build_knob?(k.name) ? @arrangement.build_knob_tracks(k.name) : []
            if rebuilds.empty?
              turn(k.name, value, at: point, start_time: start_time)
            else
              v = k.stepped_value(knob_value(k, value))
              check_turn_value(k, v)
              warn_clamp(k, v)
              v = k.spec.clamp(v)
              next if v == (landing_turn(k)&.first || k.value)
              build[k] = v
              tracks |= rebuilds
            end
          end
          @arrangement.turn_build_knobs(build, tracks, point: point) unless build.empty?
          # (true: the console's `turn :bass, cutoff: 900` returned nil, the
          # value its command returns, so it printed nil though it landed)
          true
        end

        # Ruby's own error for Symbol keys that aren't keywords of #turn (the
        # other keys are keyframe times).
        def check_turn_keywords(keys)
          bad = keys.keys.grep(Symbol)
          return if bad.empty?
          known = %i[at on in over curve from follow smooth]
          hint = bad.filter_map { |b| s = DidYouMean::SpellChecker.new(dictionary: known.map(&:to_s)).correct(b.to_s).first; s && "#{b}: (did you mean #{s}:?)" }
          raise ArgumentError, "unknown keyword#{'s' if bad.length > 1}: #{bad.map(&:inspect).join(', ')}#{" (#{hint.join(', ')})" unless hint.empty?}"
        end
        private :check_turn_keywords

        # A turn through keyframes ({ time => value }; see #turn), playing
        # their MB::Sound::Gesture from the change's landing frame.  When
        # the keys are a live gesture's line (#gesture_line), the change is
        # that gesture's: journaled at the gesture's first frame with its
        # raw steps (takes replay those, bit for bit; Take#gestures), its
        # undo restores the value from before the gesture, and it changes
        # nothing live (the steps played as they came).  A take replaying
        # the line plays the raw steps it recorded (unless smoothed; see
        # #smooth_gesture).
        def turn_keys(k, keys, curve, point, start_time)
          g = gesture_on(k)
          per_sample = g&.per_sample || @transport.whole_notes_per_frame(clock_rate)
          gesture = Gesture.from_hash(keys, curve: curve, per_sample: per_sample, rate: clock_rate, bar_length: @transport.bar_length)
          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)
          here = knob_at(k, time)
          gesture.keys.each { |_, v| warn_clamp(here, v) }
          data = { value: gesture.keys.last[1], keys: gesture.keys.length }
          start, time = start_with_sound(k, time)

          if g && g.fitted && g.fitted.keys == gesture.keys && g.fitted.curve == gesture.curve
            begin
              @committing_gesture = g
              raw = g.steps.map(&:dup).freeze
              return change(:turn, k.name, g.pos, data: data.merge(gesture: true, raw: raw, epoch: epoch, pos: g.pos), knob: k) { |_t|
                @knob_gestures.delete(k.name) if @knob_gestures[k.name].equal?(g)
              }
            ensure
              @committing_gesture = nil
            end
          end

          knob_change(k, time, data, follows: start) { |kn, frame, t|
            # (a take replaying a gesture's line: the raw steps it recorded,
            # at the gesture's time, which the take gives the action)
            raw = replayed_gesture(k.name, t)
            if raw
              raw.each { |off, v| kn.set(v, frame: frame + off) }
            else
              play_gesture(kn, gesture, frame)
            end
          }.tap { |c| c.sound = SoundEdits::Landing.new(knob: k, value: data[:value], spec: nil) if start }
        end

        # [the start that a move over time of knob +k+ waits for, when it lands]:
        # a ramp, keyframes, or a follow typed at an instrument that waits for its
        # bar begins where it is heard (Sounds; a plain turn is done by then).
        # Else [nil, +time+].
        def start_with_sound(k, time)
          return [nil, time] if k.sound.nil? || heard_sound(k.sound.name)&.table&.[](k.name).equal?(k)
          c = sound_start(k.sound.name)
          c && c.container.equal?(k.sound) && (time.nil? || time < c.time) ? [c, c.time] : [nil, time]
        end
        private :start_with_sound

        # Schedules +gesture+ on knob +kn+ from frame +frame+ (see
        # Gesture#segments).
        def play_gesture(kn, gesture, frame)
          if gesture.curve == :step
            gesture.keys.each { |off, v| kn.set(v, frame: frame + off) }
            return
          end
          (f0, v0), segs = gesture.segments(kn.spec)
          if f0 == 0
            kn.set(v0, frame: frame, smooth: 0)
          else
            # (from where the knob is to the first key)
            kn.ramp_to(v0, frames: f0, frame: frame + 1, curve: gesture.curve.nil? || gesture.curve == :linear ? nil : MB::Sound::Curve[gesture.curve])
          end
          segs.each do |start, frames, va, vb, c|
            kn.ramp_to(vb, frames: frames, frame: frame + start, curve: c, from: va)
          end
        end
        private :play_gesture

        # True if a plain turn of +k+ to +value+ is a live gesture's line
        # (see #gesture_line): a one-step gesture's value, or the one value
        # its line printed (a level gesture's `level :drums, -10.0.db`: the
        # gain that dB text gives, equal to the line's value however the
        # last step's gain rounds).
        def gesture_for?(k, value, over, follow, point)
          return false unless value.is_a?(Numeric) && over.nil? && follow.nil? && !point.given?
          g = gesture_on(k) or return false
          v = value.to_f
          return true if g.steps == [[0, v]]
          f = g.fitted
          !f.nil? && f.curve.nil? && f.keys.length == 1 && f.keys[0][0] == 0 && f.keys[0][1] == v
        end

        # Remembers every knob's value (or where it is heading, while it
        # ramps, or what moves it, while it follows a node) as snapshot +name+, when the launch point arrives (now by
        # default).  With +values+ ({ knob name or path => value }) it
        # remembers those instead (Snaps).  Returns the Change.
        def snap(name, at: nil, on: nil, in: nil, start_time: nil, knobs: nil, values: nil)
          point = LaunchPoint.of(binding) or return nil
          raise ArgumentError, "Snapshot names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          only = knobs&.map { |n| knob!(n).name }
          given = values&.to_h { |n, v| [n.to_sym, v] }&.freeze

          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)
          return change(:snap, name, time, data: { knobs: given.keys }) { |_t| put_snapshot(name, given) } if given

          change(:snap, name, time, data: only ? { knobs: only } : {}) { |_t|
            frame = @landing_frame || @frame
            list = self.knobs
            list = list.slice(*only) if only
            # (a send that follows a knob goes on following it: `recall` would
            # cut it loose)
            list = list.reject { |n, k| k.state_at(frame)[0] == :follow && send_named(n) } unless only
            list = list.reject { |_, k| link_of(k) } # (it goes where its leader goes)
            put_snapshot(name, Snaps::Snapshot.of(list, frame))
          }
        end

        # The names of the knobs at +path+: a track's, a section's, or the one
        # parameter it names (`snap :"pad/filter", :dark`).
        def path_knobs(path)
          raise ArgumentError, "a path is a Symbol like :\"pad/filter\" (got #{path.inspect})" unless path.is_a?(Symbol) || path.is_a?(String)
          list = section_knobs(path)
          list.empty? ? [section_or_param!(path.to_sym).name] : list.values.map(&:name).uniq
        end

        # The snapshots (a Hash from name to a Hash of knob values).
        def snapshots
          @knob_lock.synchronize { @snapshots.dup }
        end

        # Turns every knob in snapshot +name+ back to its value there, or to
        # what moved it (as the turn that made it move: a tempo LFO starts over;
        # one that moves so still is left alone; see
        # #turn for the options).  +only:+ and +except:+ (knob names, or a
        # rack's knob names: :space matches :"dub/space") limit the recall
        # to some knobs (a partial recall).  Returns the Changes.
        def recall(name, at: nil, on: nil, in: nil, over: nil, curve: nil, smooth: nil, start_time: nil, only: nil, except: nil)
          point = LaunchPoint.of(binding) or return nil
          names = filter_knob_names(snapshot_knob_names(name), only, except)
          names &= knobs.keys # (knobs of forgotten players are gone)
          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)

          names.map { |n|
            k = knob!(n)
            knob_change(k, time, { recall: name, over: over }.compact) { |kn, frame, t|
              next if link_of(kn) # (linked since: its leader is recalled)

              v = snapshot_value(name, kn)
              if (move = snapshot_move(name, kn))
                next if move.moves?(kn.state_at(frame)) # (it moves so still)
                kn.follow(move.source, frame: frame, map: move.map, label: move.label, time: t, transport: @transport, **going_over(kn, over, curve, smooth))
              else
                apply_turn(kn, v, frame, t, over: over, curve: curve, smooth: smooth) unless v.nil?
              end
            }
          }
        end

        # Moves every knob to +amount+ of the way from snapshot +a+ to
        # snapshot +b+ (0 is +a+, 1 is +b+), in each knob's scale.  +amount+
        # may be a node or a knob name: the knobs then follow it (an
        # Octatrack-style crossfader: `knob :morph, 0; xfade :dark, :bright,
        # :morph; turn :morph, 1, over: 8.bars`).  Knobs missing from a
        # snapshot use their value when the crossfade lands.  See #turn for
        # the other options.  Returns the Changes.
        def xfade(a, b, amount = 0.5, at: nil, on: nil, in: nil, over: nil, curve: nil, smooth: nil, start_time: nil)
          point = LaunchPoint.of(binding) or return nil
          names = (snapshot_knob_names(a) + snapshot_knob_names(b)).uniq
          source = amount.is_a?(Symbol) ? knob!(amount) : amount
          if source.is_a?(Numeric)
            raise ArgumentError, "xfade amount must be a number from 0 to 1, a node, or a knob name (got #{amount.inspect})" unless source.real?
          elsif !source.respond_to?(:sample)
            raise ArgumentError, "xfade amount must be a number from 0 to 1, a node, or a knob name (got #{amount.inspect})"
          end

          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)
          # A crossfader knob in the snapshots stays where it is
          names -= [source.name] if source.is_a?(GraphNode::Knob)
          names.map { |n|
            k = knob!(n)

            knob_change(k, time, { xfade: [a, b], amount: source.is_a?(Numeric) ? source : GraphNode::Knob.label_of(source), over: over }.compact) { |kn, frame, t|
              next if link_of(kn)

              va = snapshot_value(a, kn) || kn.value
              vb = snapshot_value(b, kn) || kn.value
              if source.is_a?(Numeric)
                apply_turn(kn, kn.spec.scale.between(va, vb, source.to_f), frame, t, over: over, curve: curve, smooth: smooth)
              else
                scale = kn.spec.scale
                map = ->(x) { scale.between(va, vb, x.clip(0.0, 1.0)) }
                kn.follow(source, frame: frame, map: map, time: t, transport: @transport, label: "xfade #{a.inspect}..#{b.inspect} by #{GraphNode::Knob.label_of(source)}", **going_over(kn, over, curve, smooth))
              end
            }
          }
        end

        # Makes knob +name+ wait for the next MIDI controller moved on
        # #knob_midi (or +stream+) and follow it from then on (see
        # GraphNode::Knob#listen for pickup and jump takeover).  Learning
        # starts through the change queue (a :learn change landing now), so
        # a take replays it on the same frame.  Returns the knob.
        #
        # An RPN or NRPN moved is learned as itself at full resolution; a
        # controller as itself, following its 14-bit pair while the
        # decoder holds it as one; +bits: 14+ asks for the pair outright,
        # +bits: 7+ pins 7 bits (see GraphNode::Knob#learn).
        def learn(name, stream: nil, bits: nil)
          k = knob!(name)
          raise ArgumentError, "bits: is 7 or 14 (got #{bits.inspect})" unless [nil, 7, 14].include?(bits)
          if stream
            # (a stream outside the Session's inputs: the knob reads it itself)
            k.listen(stream) unless stream.equal?(k.listening)
            change(:learn, k.name, now, data: bits ? { bits: bits } : {}) { |_t| k.learn(from_frame: @landing_frame || @frame, bits: bits) }
            return k
          end
          return learn(name, stream: knob_midi, bits: bits) unless knob_midi.is_a?(MidiInput)

          change(:learn, k.name, now, data: bits ? { bits: bits } : {}) { |_t|
            from = @landing_frame || @frame
            @controls.learn(k.name, from_frame: from, bits: bits, until_frame: from + (Controls::Layer::LEARN_WAIT * sample_rate).round)
          }
          binding_changed("learn #{k.name.inspect}")
          k
        end

        # Forgets knob +name+'s MIDI controllers (its set bindings, learned
        # or assigned, and its own cc:) and stops a learn still waiting
        # (the opposite of #learn).  Through the change queue like #learn,
        # so a take replays it on the same frame.  Returns the knob.
        def unlearn(name)
          k = knob!(name)
          change(:unlearn, k.name, now, data: {}) { |_t|
            @controls.unassign(k.name)
            @controls.stop_learning(k.name)
            k.cc = nil
          }
          binding_changed("unlearn #{k.name.inspect}")
          k
        end

        # Makes knob +name+ follow MIDI controller +cc+ (its own
        # controller: the sound's binding in the controller layer, on the
        # Session's inputs; on +stream+ if given): a number, an RPN or
        # NRPN (`{ nrpn: 151 }` or `{ nrpn: [1, 23] }`), or a 14-bit pair
        # (`[1, 33]`; MIDI::ParamNumber); +bits: 7+ pins a plain
        # controller to 7 bits (else one 0..31 follows its 14-bit pair
        # while the decoder holds it as one).  Returns the knob.
        def bind_cc(name, cc, stream: nil, bits: nil)
          k = knob!(name)
          stream ? (k.listen(stream) unless k.listening) : listen_knob(k)
          k.cc = cc
          k.bits = bits
          k
        end

        # Moves knob +name+ to +value+ live, at the next frame to render,
        # without a journal entry: a step of a gesture (a held key in the
        # racks pane, UI::TurnGesture) that #gesture_line then writes as ONE
        # console line (its fitted keyframes), whose turn the take replays
        # from the gesture's first frame with the raw steps (see
        # #turn_keys), so a replay plays what was heard.  Each step is a #turn without +over:+ (the knob's smooth
        # glide).  Values are rounded as the line prints them.  Returns the
        # value.
        #
        # The hand is on the sound heard (Sounds).  Where another one landed since
        # the gesture began, that gesture is over: the block gets its name, to
        # write its line, and this step begins one on the new sound's knob.
        def preview_turn(name, value)
          k = heard_view { knob!(name) }
          yield k.name if block_given? && (g = @render_lock.synchronize { @knob_gestures[k.name] }) && !g.knob.equal?(k)
          raise ArgumentError, "Turn #{k.name.inspect} to a real number (got #{value.inspect})" unless value.is_a?(Numeric) && value.real? && value.finite?
          v = Float(GraphNode::Knob.number(k.spec.clamp(value)))
          @render_lock.synchronize {
            f = @frame
            g = @knob_gestures[k.name]
            unless g&.knob.equal?(k)
              mode, before = aside_before(k) || k.state_at(f)
              g = @knob_gestures[k.name] = KnobGesture.new(name: k.name, frame: f, pos: @transport.position, before: KnobState.new(mode: mode, value: before), steps: [],
                                                           per_sample: @transport.whole_notes_per_frame(clock_rate), fitted: nil, knob: k)
            end
            off = f - g.frame
            g.steps.last&.first == off ? (g.steps[-1] = [off, v]) : (g.steps << [off, v])
            k.set(v, frame: f)
          }
          v
        end

        # The console line for the live gesture on knob +name+ (see
        # #preview_turn): `turn :"dub/space", 0.42` for one step, else its
        # fitted keyframes (MB::Sound::Gesture.fit: the fewest keys within
        # +tolerance+ of the knob's range), `turn :"dub/space", 0 => 0.32,
        # 1.n8 => 0.4, 1.n4 => 0.62`; stepped knobs (Knob#choose) keep their
        # steps (`curve: :step`).  The take keeps the raw steps (see
        # #turn_keys).  Nil without a gesture.
        #
        # A player's level knob (:"drums/level", Faders) prints its final
        # value as a `level` line instead, in dB as #level gives it
        # (`level :drums, -10.0.db`; knobs-pane-keys-1, the maintainer's
        # 2026-11-21 "one `level` line on release"): that line, matching the
        # gesture (#gesture_for?), is the gesture's journal entry, its one
        # undo step, and its take line, whose replay plays the raw steps
        # (the sweep heard), as for any knob.
        def gesture_line(name, tolerance: Gesture::TOLERANCE)
          g = @render_lock.synchronize { @knob_gestures[name] || @knob_gestures[heard_view { knob!(name) }.name] } or return nil
          k = g.knob
          steps = @render_lock.synchronize { g.steps.map(&:dup) }
          nm = Name[k.name]
          if nm.level? && !steps.empty?
            db = level_db(steps.last[1])
            @render_lock.synchronize { g.fitted = Gesture.new([[0, db.to_f]]) }
            return "level #{nm.owner.inspect}, #{RubyValue.to_ruby(db)}"
          end
          fitted = Gesture.fit(steps, k.spec, tolerance: tolerance, stepped: k.stepped?)
          @render_lock.synchronize { g.fitted = fitted }
          if k.cell&.literal? && k.spec.param&.type == :duration && fitted.curve.nil? && fitted.keys.length == 1 && fitted.keys[0][0] == 0
            # (a tempo-length time's cell takes lengths only (#knob_value):
            # one value as the length it is, `turn :"a/env/decay", 1.n4`)
            return "turn #{g.name.inspect}, #{RubyValue.text(Container.length(fitted.keys[0][1]))}"
          end
          fitted.to_ruby(g.name, per_sample: g.per_sample, rate: clock_rate)
        end

        # The live gesture on knob +k+, or nil.
        def gesture_on(k)
          g = @render_lock.synchronize { @knob_gestures[k.name] }
          g if g&.knob.equal?(k)
        end
        private :gesture_on

        # The live gestures ({ knob name => KnobGesture }).
        def knob_gestures
          @render_lock.synchronize { @knob_gestures.transform_values(&:dup) }
        end

        # A listing of the knobs: name => "800 Hz (100..8000 exp) cc74 -> 3000".
        def knob_info(zoom = nil)
          listed_knobs(zoom).transform_values { |k|
            # (a container's cell in its unit, as `ruby` prints it: 6.db)
            parts = [k.typed_shown? ? k.latest_typed_string : k.latest_value_string, "(#{GraphNode::Knob.number(k.range.begin)}..#{GraphNode::Knob.number(k.range.end)}#{k.spec.curve == :linear ? '' : " #{k.spec.curve}"})"]
            parts << MIDI::ParamNumber.text(k.cc) if k.cc
            parts << '(7-bit)' if k.cc && k.bits == 7
            parts << 'following 14-bit pairs' if k.following_pair?
            @controls.bindings.each { |b|
              next unless b.target == k.name
              parts << [b.device, MIDI::ParamNumber.text(b.address.kind == :cc ? b.address.number : MIDI::ParamNumber.new(kind: b.address.kind == :cc14 ? :cc14 : b.address.kind, number: b.address.number))].compact.join(' ') if %i[cc cc14 nrpn rpn].include?(b.address.kind)
              parts << [b.device, b.address.label].compact.join(' ') unless %i[cc cc14 nrpn rpn].include?(b.address.kind)
              parts << '(7-bit)' if b.bits == 7
              parts << 'following 14-bit pairs' if b.address.kind == :cc && b.bits.nil? && b.address.number < 32 && midi_inputs[b.device]&.param_decoder&.then { |d| (0...16).any? { |ch| d.decodes_pair?(ch, b.address.number) } }
            }
            parts << 'learning' if k.learning? || @controls.learning == k.name
            parts << "-> #{GraphNode::Knob.number(MB::M.sigfigs(k.target, 4))}" if k.mode == :ramp
            parts << "following #{k.instance_variable_get(:@segment).label}" if k.mode == :follow
            parts << '(implicit: read before it was defined)' if k.implicit
            parts.join(' ')
          }
        end

        # The full name of the existing knob that short name +name+ stands for
        # (Session::Name.full_name: :"bass/resonance" for :"bass/reso"), or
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
          unless full && knob_named(full)
            e = name.is_a?(Symbol) && knob_named(name).nil? ? path_ending(name) : nil
            return e && knob_named(e) ? e : nil
          end
          @alias_noted ||= {}
          unless @alias_noted[name]
            @alias_noted[name] = true
            warn "knob #{name.inspect} is #{full.inspect} (knobs take their params' full names)"
          end
          full
        end

        # Seconds a change may take to land before what shows it says so (the
        # maintainer, 2026-12-13: "I'd only need to see a message if that
        # wait is longer than ~150ms", then "Actually maybe even longer,
        # ~500ms").  Measured: a change lands within one buffer of a running
        # or paused Session (5.3-16.7 ms at the latency profiles' 256-800
        # frames), at its launch point (up to a bar: 2 s at 120 BPM), and in
        # a Session that renders nothing yet only once something plays.
        SHOWN_WAIT = 0.5

        # What knob +k+ shows ([value, note]): the value it is heading to,
        # and when that won't land within SHOWN_WAIT, a note saying when:
        # "when playback starts" (a realtime Session that renders nothing
        # yet), "lands 5:1" (a turn queued for a launch point further away);
        # else nil.  The one rule for the knob's print, the `knobs` listing,
        # and a turn's printed result (#turn_shown).
        def knob_wait(k)
          if @realtime && !running?
            v = k.latest_value
            return [v, 'when playback starts'] if v != k.value
          end
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| x.kind == :turn && x.subject == k.name } }
          if c && (v = c.entry&.data&.[](:value)).is_a?(Numeric) && c.time && far?(c.time)
            return [v, "lands #{c.entry.lands}"]
          end
          [k.latest_value, nil]
        end

        # A turn's journal entry +e+ as a command returns it (KnobMethods#turn,
        # by SHOWN_WAIT's rule): landed in a Session that renders nothing yet,
        # saying "when playback starts"; queued for sooner than SHOWN_WAIT,
        # without "(queued)".  The journal keeps its own entry.
        def turn_shown(e)
          if e.landed?
            return @realtime && !running? ? e.with(data: e.data.merge(shown_note: 'when playback starts').freeze) : e
          end
          # (a build knob's turn waits for its tracks' rebuild, while other
          # knobs land at once: says so; ux-test of live knobs M1b, friction 11)
          if e.queued? && e.kind == :turn && @arrangement&.build_knob?(e.subject)
            tracks = @arrangement.build_knob_tracks(e.subject)
            e = e.with(data: e.data.merge(shown_note: "rebuilds #{tracks.map(&:inspect).join(', ')} there").freeze) unless tracks.empty?
          end
          return e unless e.queued? && e.lands&.pos && !far?(e.lands.pos)

          e.with(data: e.data.merge(shown_soon: true).freeze)
        end

        # True when position +pos+ (whole notes) is more than SHOWN_WAIT
        # ahead of the transport.
        def far?(pos)
          @transport.seconds(pos - @transport.position) > SHOWN_WAIT
        rescue StandardError
          false
        end
        private :far?

        # Runs the block with #knob_frame set to +frame+ (a knob following a
        # Session knob from inside the span: GraphNode::Knob#render), then
        # puts it back.  Returns the block's value.
        def with_knob_frame(frame)
          was = @knob_frame
          @knob_frame = frame
          yield
        ensure
          @knob_frame = was
        end

        private

        def init_knobs
          @knobs = {}
          @knob_generation = 0 # (see #knob_generation)
          init_knob_walk
          @awake_knobs = [] # (see #advance_knobs)
          @woken_knobs = Thread::Queue.new # (see #knob_woken)
          @walked_generation = nil # (the #walk_generation @awake_knobs is of; nil: made anew)
          @snapshots = {}
          @knob_lock = Mutex.new
          @knob_frame = nil
          @knob_midi = nil
          @knob_gestures = {}
          @knob_readers = {}.freeze
          @committing_gesture = nil
          @alias_noted = nil
          @clamp_warned = nil
        end

        # Keeps +names+ as the knobs player +name+'s graph reads
        # (#knob_readers), a new frozen Hash when they changed.
        def note_knob_readers(name, names)
          @knob_lock.synchronize {
            return if @knob_readers[name] == names
            @knob_readers = @knob_readers.merge(name => names.freeze).freeze
          }
        end

        def knob_suggestion(name, define: false)
          names = knobs.keys
          how = define ? "; `knob #{name.inspect}, value, range: lo..hi` makes one" : ''
          return " (no knobs yet#{how})" if names.empty?
          # (a path, :"pad/sw2/frequency": the sound's own knobs, not the
          # session's, closest last segment first; ux-test of live knobs M1a)
          return path_suggestion(name, names) if name.to_s.include?('/') && !Name[name.to_sym].then { |x| x.level? || x.auto? || x.key? || x.pan? }
          # (a track param's short name, `turn :cutoff, 900`: name its
          # track's knob; the console's spelling is `turn :bass, cutoff: 900`)
          owned = names.select { |n| x = Session::Name[n] rescue nil; x && x.leaf.to_s == name.to_s && x.owner != x.leaf }
          unless owned.empty?
            first = Session::Name[owned.first]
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
          own = names.select { |n| n.to_s.start_with?("#{owner}/") }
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

        # Queues a change to knob +k+ at +time+ (now if nil), calling the
        # block with the knob, its landing frame, and the landing position.
        def knob_change(k, time, data, follows: nil, &apply)
          # (the knob it has where it lands: #landing_knob)
          change(:turn, k.name, time, data: data, follows: follows, knob: k) { |t|
            apply.call(@landing_change&.knob || k, @landing_frame || @frame, t)
          }
        end

        # Advances the knobs over the span [+frame+, +frame+ + +count+)
        # before players read them (called by #render_span).  Nodes that
        # knobs follow keep their own time across seeks (they count from
        # the turn; see GraphNode::Knob#follow).
        #
        # Only the knobs awake are looked at: one at rest keeps its number
        # in its plan state, which plans read in C, and sleeps until a turn,
        # a controller, a cable, or anything else that could move it wakes
        # it (GraphNode::Knob#wake, #knob_woken).  So a set pays for what
        # moves, not for what it holds.
        def advance_knobs(frame, count)
          @knob_frame = frame
          Knobs.walk == :check ? check_awake_knobs : list_awake_knobs(Knobs.walk == :all)
          list = @awake_knobs
          list.each { |k| k.catch_up_cables(frame) } # (before any reads this span)
          order_wires if Container::Run.enabled
          run_held(frame, count) if Container::Run.enabled
          i = 0
          while i < list.length
            k = list[i]
            k.begin_span(frame, count) unless waits?(k)
            # (a knob woken by what this one reads begins too if its turn is
            # still to come)
            list_woken_knobs unless @woken_knobs.empty?
            i += 1
            i += 1 while (x = list[i]) && x.walk_order <= k.walk_order
          end
        end

        # Ends the span of the knobs that began it, ones taken out of the
        # Session meanwhile too (a graph may still play them, and plans would
        # go on reading their number in C), and of those woken since: plans
        # read them in Ruby until the next span.  Those that came to rest
        # leave the walk.
        def end_knob_spans
          list_woken_knobs unless @woken_knobs.empty?
          list = @awake_knobs
          return if list.empty?

          kept = 0
          list.each do |k|
            next if k.end_span
            list[kept] = k
            kept += 1
          end
          list.pop while list.length > kept
          return unless no_knobs?

          # (nothing begins until there are knobs again: none kept for it)
          list.clear
          @walked_generation = nil
        end

        # Brings @awake_knobs (the render thread's, in the order of the
        # knobs' making) up to date: those that came or left the walk, and
        # the knobs woken since.  A walk that goes on lets go of those that left
        # and finds those that came with the woken (KnobWalk#joins_walk); one
        # made anew lists every knob.
        def list_awake_knobs(all = false)
          list = @awake_knobs
          if all || @walked_generation.nil?
            # (the queue first: a knob woken from here on is found awake
            # below, waits in the queue, or both; one taken out of the
            # Session since it woke is in neither)
            let_go_woken_knobs
            @knob_lock.synchronize {
              @walked_generation = all ? nil : @walk_generation
              list.clear
              walked_knobs.each { |k| list << k if all || k.awake? }
            }
          elsif @walked_generation != @walk_generation
            @knob_lock.synchronize {
              @walked_generation = @walk_generation
              list.select! { |k| walked?(k) }
            }
          end
          list_woken_knobs unless @woken_knobs.empty?
        end

        # Empties the queue before the list is made again: the knobs still in
        # the Session are found awake there; one that has left it (`turn
        # :"lead/cutoff", 4000.hz` and a swap in the same gap between blocks)
        # ends here, so the graph still playing it reads it in Ruby and the
        # turn lands.
        def let_go_woken_knobs
          until @woken_knobs.empty?
            k = @woken_knobs.pop
            k.end_span unless @knob_lock.synchronize { walked?(k) }
          end
        end

        # Puts the knobs woken since the last look in their places.
        def list_woken_knobs
          list = @awake_knobs
          until @woken_knobs.empty?
            k = @woken_knobs.pop
            unless @knob_lock.synchronize { walked?(k) }
              # (taken out of the Session: a graph still playing it reads it
              # in Ruby from here on)
              k.end_span
              next
            end
            at = list.bsearch_index { |x| x.walk_order >= k.walk_order } || list.length
            list.insert(at, k) unless list[at].equal?(k)
          end
        end

        # #list_awake_knobs, checked against every knob (Knobs.walk =
        # :check).
        def check_awake_knobs
          knobs, generation = @knob_lock.synchronize { [walked_knobs, @walk_generation] }
          awake = knobs.select { |k|
            raise "Knob #{k.name.inspect} doesn't rest but sleeps: what changed it didn't call GraphNode::Knob#wake" if k.missed_wake?
            k.awake?
          }
          list_awake_knobs
          lost = awake.reject { |k| @awake_knobs.any? { |x| x.equal?(k) } }
          return if lost.empty? || generation != @walked_generation
          raise "The knob walk lost #{lost.map { |k| k.name.inspect }.join(', ')} (Session::Knobs#list_awake_knobs)"
        end

        def check_turn_value(k, value)
          ValueSource.coerce(value, "turn #{k.name.inspect}", names: :check, knobs: self)
        end

        # A turn past a knob's range (ux-1 item 30: `turn :drive, 100` on a
        # 0..1 knob "doesn't apply any amplification", silently): checked
        # like every Param value (param-1), so it raises in scripts and
        # specs (MB::Sound.live_error), and live it warns once per knob and
        # the value is limited to the range.
        def warn_clamp(k, value)
          r = k.range
          return if value.between?(r.begin, r.end)
          # (a cell turned to the number its code wrote, outside the range of
          # a param that may leave it, `clamp: false`: an attack of 0 on its
          # exponential range from 0.1 ms, which the cell holds exactly)
          w = k.cell&.written
          return if k.spec.param && !k.spec.param.clamp && w.is_a?(Numeric) && (value - w).abs <= 1e-12 * [w.abs, 1.0].max
          n = GraphNode::Knob.method(:number)
          t = k.method(:typed_text) # (in the knob's unit, as typed: 30.db, 50000.hz)
          desc = k.spec.param.description
          # (an exponential knob can't reach 0 or below: no range widens it
          # there; ux-test of live knobs M1a)
          widen = if k.spec.curve == :exp && value <= 0
                    "its curve is exponential, so it stays above 0"
                  else
                    "knob #{k.name.inspect}, #{n.(k.spec.default)}, range: #{widened(r, value)} widens it"
                  end
          # (a small number on a knob in Hz, a kit voice's tune: likely meant
          # as semitones; ux-test of live knobs M1b, friction 9)
          if Param.implied_unit(k.spec, k.name) == 'Hz' && value > 0 && value < r.begin && value <= 48 && k.latest_value.is_a?(Numeric)
            widen += "; it is in Hz: #{n.(value)} semitones up from #{t.(k.latest_value)} is #{t.(MB::M.sigfigs(k.latest_value * 2**(value / 12.0), 5))}"
          end
          message = "turn #{k.name.inspect}, #{t.(value)}: limited to #{t.(value.to_f.clamp(r.begin, r.end))} (knob #{k.name.inspect} goes #{n.(r.begin)}..#{n.(r.end)}#{"; #{desc}" if desc}; " \
                    "#{widen})"
          MB::Sound.live_error(Param::Error.new(message)) unless MB::Sound.live?
          # (every time, for a screen running the turn: the inspector's
          # turn line says "limited to" after the warning's first time;
          # sd-ux-fixes-1, the review's #16; UI::Tiles#run_turn_line)
          notes = Thread.current[:mb_sound_clamp_notes]
          notes << "limited to #{n.(value.to_f.clamp(r.begin, r.end))} (#{k.name} goes #{n.(r.begin)}..#{n.(r.end)})" if notes.is_a?(Array)
          @clamp_warned ||= {}
          return if @clamp_warned[k.name]
          @clamp_warned[k.name] = true
          warn message
        end

        # A typed turn value (3000.hz for a knob declared with 2400.hz, 
        # -6.db for one declared in dB) as the knob's plain number; other
        # values as they are.  (A Pitch is a value here, not a sine to
        # follow, when the knob is a frequency.)
        #
        # A unit value of another type (sd-ux-fixes-1, the review's #1:
        # 3000.hz typed into a preset's plain-number cutoff followed the
        # Pitch as a 3 kHz sine, limited to the knob's bottom): its number
        # when the knob's unit (Param.implied_unit: the spec's unit, or the
        # names table's for its name) matches, Hz for a Pitch, seconds for
        # a Length; else refused through MB::Sound.live_error (nil live).
        # +follow+ (a turn's follow:) follows it as a signal instead.
        #
        # A dB value of the wrong sign for a setting whose sign says nothing
        # (`amount: 6.db` of ducking is 6 dB down in the code) means what it
        # does in the code (Declared::Declaration#signed; his K101).
        def knob_value(k, value, follow: false)
          value = k.cell&.container&.entry(k.name)&.declaration&.signed(value) || value if value.is_a?(MB::Sound::Decibels)
          if k.spec.choices? && !follow
            # (an option's cell: the choice, :lp2 or true, or its place)
            return value if value.is_a?(Numeric) || value.respond_to?(:sample)
            v = k.spec.choice_value(value)
            return v if v
            k.spec.param.check(value, what: "turn #{k.name.inspect}")
            return nil
          end
          if k.cell&.literal? && k.spec.param&.type == :duration && !follow
            # (a tempo-length time's cell, `env(0.002, 1.n8, ...)`, takes
            # lengths only: whether a time may cross between seconds and
            # tempo lengths is open; live knobs M3b item 8.  A bound tempo
            # literal's build knob, a panel cell, takes whole notes as it
            # did: literal_binding_spec)
            return Param.magnitude(value).to_f if value.is_a?(Sequence::Duration)
            return value if value.respond_to?(:sample) && !value.is_a?(Length)

            now = Sequence::Duration.new(Rational(k.latest_value.to_f).rationalize(Rational(1, 1_000_000)))
            MB::Sound.live_error(Param::Error.new("turn #{k.name.inspect}, #{RubyValue.text(value) || value.inspect}: #{Knobs.length_refusal(k.name.inspect, now, value)}"))
            return nil
          end
          t = Param.type_of(value)
          unit = Param.implied_unit(k.spec, k.name) || Container.time_unit(k)
          # (a knob that says its unit takes values in it: an amount in
          # octaves takes 3.oct, one in dB 3.db, as `wire` and `around`
          # take them; ux-test of live knobs M1a)
          return value.to_octaves.to_f if unit == 'oct' && value.is_a?(MB::Sound::Interval)
          return value.semitones.to_f if %w[st semitones].include?(unit) && value.is_a?(MB::Sound::Interval)
          return value.db_value if unit == 'dB' && value.is_a?(MB::Sound::Decibels)
          # (a gain like -6.db turning a plain-number knob, e.g. a level:
          # the knob holds the Float gain, so set documents print a number
          # its range can read; omnibus17)
          return value.to_f if t == :decibels && k.spec.param.type == :number
          return value if t.nil? || t == :number || t == :node || t == :name || t == :ratio || t == :boolean || t == :string
          # (a node tagged as a frequency, v.freq: a signal to follow)
          return value if follow || (value.respond_to?(:sample) && !value.is_a?(MB::Sound::Pitch))
          return Param.magnitude(value).to_f if t == k.spec.param.type
          return value.frequency.to_f if unit == 'Hz' && value.is_a?(MB::Sound::Pitch)
          if unit == 's' && value.is_a?(MB::Sound::Length)
            return Length.seconds(value, sample_rate: output_open? ? sample_rate : 48000, transport: @transport).to_f
          end
          refuse_unit_value(k, value, unit)
        end

        # The error for a unit value a knob can't read (see #knob_value):
        # raised in scripts and specs, warned live (returning nil).
        def refuse_unit_value(k, value, unit)
          n = GraphNode::Knob.method(:number)
          r = k.spec.range
          what = ArgTypes.describe(Param.type_of(value)).sub(/ \(.*\)\z/, '')
          holds = unit ? "#{unit == 's' ? 'seconds' : unit}" : 'plain numbers'
          # (an interval on a knob in Hz: the value it moves to, by name;
          # ux-test of live knobs M1b, friction 9)
          if unit == 'Hz' && value.is_a?(MB::Sound::Interval) && k.latest_value.is_a?(Numeric)
            to = MB::M.sigfigs(k.latest_value * 2**(value.semitones / 12.0), 5)
            MB::Sound.live_error(Param::Error.new(
              "turn #{k.name.inspect}, #{RubyValue.text(value) || value}: knob #{k.name.inspect} holds Hz, not an interval; #{RubyValue.text(value) || value} from its #{k.typed_text} " \
              "is turn #{k.name.inspect}, #{k.typed_text(to)}; nothing was changed"
            ))
            return nil
          end
          MB::Sound.live_error(Param::Error.new(
            "turn #{k.name.inspect}, #{value.respond_to?(:to_ruby) ? value.to_ruby : value.inspect}: knob #{k.name.inspect} holds #{holds} " \
            "(#{n.(r.begin)}..#{n.(r.end)}), not #{what}; turn it to a number (turn #{k.name.inspect}, #{n.(k.value)}), " \
            "or follow: the value to follow it as a signal; nothing was changed"
          ))
          nil
        end

        # +range+ widened to hold +value+, to a round number.
        def widened(range, value)
          n = GraphNode::Knob.method(:number)
          round = ->(v) { m = 10**Math.log10([v.abs, 1e-9].max).floor; (v.to_f / m).ceil * m }
          value > range.end ? "#{n.(range.begin)}..#{n.(round.(value))}" : "#{n.(-round.(-value))}..#{n.(range.end)}"
        end

        # Journal data for a turn.
        def turn_data(value, over, curve)
          what = value.is_a?(Numeric) ? { value: value } : { follow: value.is_a?(Symbol) ? "knob(#{value.inspect})" : GraphNode::Knob.label_of(value) }
          what.merge({ over: over, curve: curve }.compact)
        end

        # Applies a turn to knob +k+ on frame +frame+ (landing position +t+).
        def apply_turn(k, value, frame, t, over:, curve:, smooth:, from: nil)
          value = knob!(value) if value.is_a?(Symbol)

          if value.is_a?(Numeric)
            if over
              k.ramp_to(value, frames: knob_frames(over), frame: frame, curve: curve, from: from)
            else
              # (a level nobody has heard yet lands without its glide; see
              # Faders#unheard_level?)
              smooth = 0 if smooth.nil? && unheard_level?(k)
              k.set(value, frame: frame, smooth: smooth)
            end
          else
            k.follow(value, frame: frame, time: t, transport: @transport, **going_over(k, over, curve, smooth, from))
          end
        end

        # How knob +k+ goes over to something that moves (Knob#follow): for
        # +over+, as a ramp to a number does; else over its declick, as a plain
        # turn, and at once where nobody hears the knob yet.
        def going_over(k, over, curve, smooth, from = nil)
          return {} if k.spec.choices? # (a switch never passes through the choices between)
          return { glide: knob_frames(over), curve: curve, from: from } if over

          smooth = knob_heard?(k) && !unheard_level?(k) ? k.spec.smooth : 0 if smooth.nil?
          { glide: (smooth.to_f * k.sample_rate).round }
        end

        # The number of frames in +over+ (bars, a Duration, or a Length) at
        # the current tempo.
        def knob_frames(over)
          rate = output_open? ? sample_rate : 48000
          case over
          when Length
            Length.samples(over, sample_rate: rate, transport: @transport).round
          when Numeric
            raise ArgumentError, "over: must be a positive number of bars (got #{over.inspect})" unless over.real? && over.finite? && over >= 0
            (@transport.seconds(over.to_r * @transport.bar_length) * rate).round
          else
            raise ArgumentError, "over: must be bars, a Duration, or a Length (got #{over.inspect})"
          end
        end

        # The names of the knobs in snapshot +name+ (every knob if it
        # doesn't exist yet but a snap of it is queued).
        def snapshot_knob_names(name)
          snap = @knob_lock.synchronize { @snapshots[name] }
          return snap.keys if snap
          return knobs.keys if queued(name).any? { |e| e.kind == :snap }

          known = snapshots.keys
          raise ArgumentError, "No snapshot #{name.inspect}#{known.empty? ? '' : " (snapshots: #{known.map(&:inspect).join(', ')})#{Form.suggest(name, known)}"}"
        end

        # +names+ (knob names) limited by +only+ and +except+ (Arrays of
        # knob names or knob names; a knob name matches the last part of
        # a rack knob's path).
        def filter_knob_names(names, only, except)
          match = ->(n, list) {
            Array(list).any? { |x|
              x = control_name(x.to_sym)
              n == x || (!Name[n].plain? && Name[n].leaf == x)
            }
          }
          if only
            picked = names.select { |n| match.(n, only) }
            missing = Array(only).reject { |x| names.any? { |n| match.(n, [x]) } }
            raise ArgumentError, "only: #{missing.map(&:inspect).join(', ')} #{missing.length > 1 ? 'aren\'t' : 'isn\'t'} in the snapshot (#{names.map(&:inspect).join(', ')})" unless missing.empty?
            names = picked
          end
          names = names.reject { |n| match.(n, except) } if except
          names
        end

        # Knob +k+'s value in snapshot +name+ when it lands, or nil.
        def snapshot_value(name, k)
          @knob_lock.synchronize { @snapshots[name]&.[](k.name) }
        end

        # What moved knob +k+ in snapshot +name+ (Snaps::Move), or nil: a knob it
        # followed is the one of that name now.
        def snapshot_move(name, k)
          move = @knob_lock.synchronize { (s = @snapshots[name]).is_a?(Snaps::Snapshot) ? s.moves[k.name] : nil }
          return move unless move && move.source.is_a?(GraphNode::Knob)

          lead = knob_named(move.source.name)
          move.with(source: lead) if lead && !lead.equal?(k)
        end

        # A knob's state just before the change landing now (for undo).
        def knob_snapshot(subject)
          # (a live gesture's change, landing now: the state from before its first step)
          g = @committing_gesture
          return g.before.dup if g && g.knob.equal?(subject.knob) && @knob_gestures[g.name].equal?(g)
          k = subject.knob || knob_named(subject.name) or return nil
          # (undo is about what was made: the edit COMPARE has aside)
          mode, value = aside_before(k) || k.state_at(@landing_frame || @frame)
          KnobState.new(mode: mode, value: value, spec: k.spec)
        end

        # Puts knob +name+ back to +state+ (a KnobState) on the landing
        # frame: a held value (with the knob's declick glide) or the node
        # it followed.  +knob+ is the one it was when the restore was made:
        # it may have left the Session since (the undo of a new instrument
        # takes out the knobs it made at once, and the graph playing to the
        # bar still reads them), and a knob a later line made by its name
        # isn't the undo's.  +spec+ is its Spec from before the change, when
        # the change landed another.
        def restore_knob(name, state, knob = nil, spec = nil)
          return if state.nil?
          k = knob || knob!(name)
          k.land_spec(spec) if spec
          frame = @landing_frame || @frame
          if state.mode == :follow
            k.refollow(state.value, frame: frame, **going_over(k, nil, nil, nil).slice(:glide))
          else
            k.set(state.value, frame: frame)
          end
        end

        # True if +c+ changes a knob (a turn, or the undo of one).
        def knob_change?(c)
          c.kind == :turn || (c.kind == :restore && c.entry&.data&.[](:knob))
        end

        # The undo subject of a knob change (see Undo#snapshot_subject).
        def knob_undo_subject(c)
          knob_change?(c) ? KnobSubject.new(c.subject, c.knob) : nil
        end

        # Puts the knob back to before +original+ at +time+, or later, with an
        # undo of the knob still waiting to land: undo of a line that ran the instrument again and
        # then of the turn before it, inside one bar, put the turn back last
        # (review 4 of knobs-exact-route-1).
        def restore_knob_change(subject, original, time)
          state = original.before
          k = subject.knob || knob_named(subject.name)
          (row = send_named(subject.name)) && unkeep_send(row.from, row.to)
          waiting = k && landing_turn(k, undo: true)&.[](1)
          time = waiting if waiting && (time.nil? || time < waiting)
          spec = state&.spec if original.sound&.spec
          c = change(:restore, subject.name, time, data: { knob: true }, undoes: original.seq, knob: k) { |_t| restore_knob(subject.name, state, k, spec) }
          c.sound = SoundEdits::Landing.new(knob: k, value: state.mode == :follow ? nil : state.value, spec: spec) if c.is_a?(Changes::Change) && k && state
          c
        end
      end
    end
  end
end
