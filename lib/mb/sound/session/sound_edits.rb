module MB
  module Sound
    class Session
      # COMPARE, REVERT, `update!`, and live cables on a container's
      # parameters (live knobs M1a; plan.md §1, "Definition and edits"; the
      # maintainer's names, 2026-12-18/19).  Each cell keeps three values in
      # situ (GraphNode::Knob::Cell): what the code wrote, what the sound's
      # definition holds (written, or what `update!` set), and its knob's
      # value (live).  An edit is a live value that differs from its
      # definition.
      #
      #     turn :"lead/cutoff", 900.hz              # an edit
      #     wire :"lead/cutoff", 0.3.hz.lfo, 1.oct   # a live cable: an edit too
      #     compare :lead                            # edits at their definition, live cables off
      #     compare :lead                            # and back
      #     compare :"lead/filter"                   # one section
      #     compare :lead, except: :"lead/cutoff"    # all but one (knock-in)
      #     revert :"lead/fenv"                      # one parameter back (one undo step)
      #     update! :lead                            # the edits become the definition
      #     update! :lead, cutoff: 600.hz            # set, then write it in
      #
      # COMPARE is a preview: journaled (takes play what was heard), never
      # an undo step.  REVERT, `update!`, `wire`, and `unwire` are one
      # undo step each.
      module SoundEdits
        # What a change that lands with a new sound (or an undo of one) does
        # to +knob+: its +value+, and its Spec (kind, unit, range) in that
        # sound when it has another one there (+spec+, else nil).
        Landing = Data.define(:knob, :value, :spec)

        # What a track's new patch gives knobs its sound has already: their Specs
        # (+specs+: { knob => Spec }; the knobs named +names+ in +session+):
        # kept here while the patch builds and until its turns are queued
        # (#start_ahead), so the sound playing keeps its own.  +held+ ({ knob
        # => number }) is what a switch holds in the new sound's list
        # (#hold_sound).  +outer+ is the one it stands in for on its thread, or
        # nil.
        SpecsAhead = Data.define(:session, :names, :specs, :held, :outer)

        # True for a queued turn that lands with a new sound (a number and its
        # Spec, or one that waits for it: #turn), not an undo's.
        def landing?(c) = c.kind == :turn && !c.sound.nil?

        # What waits to land with a sound of the track that +c+ starts, but has
        # no start to follow, follows +c+: the rebuild it followed was
        # superseded or cancelled (two edits within a beat in sound design ended
        # at the first one's number), or it waited for a stop later than +c+.
        def lead_landings(c)
          list = @changes.select { |x|
            next false unless landing?(x) && !x.equal?(c) && Name[x.knob.name].owner == c.subject
            x.follows ? x.follows.lands.nil? && @changes.none? { |y| y.equal?(x.follows) } : x.time > c.time
          }
          return if list.empty?

          @changes -= list
          list.each { |x|
            x.follows = c
            x.time = c.time
            queue_change(x)
          }
        end
        private :lead_landings

        # Undo subject of the changes to the live cable named +cable+ on
        # +knob+ (`wire`, `unwire`, `mute`, REVERT): each change carries that
        # cable's undo itself, the cable as it was when the change landed.
        # Kept as the knob's whole list, beside the change, it put a cable
        # in at once whose change, canceled and issued again by redo!, still
        # waited for its bar, and took out others that had landed since.
        CableSubject = Data.define(:knob, :cable)
        Undo.subject CableSubject, snapshot: :cable_snapshot, restore: :restore_cable_change
        Undo.claim :cable_undo_subject, order: 39 # (before Knobs' claim)

        # The change kinds of a live cable.
        CABLE_KINDS = %i[wire_param unwire_param cable_on].freeze

        # What COMPARE flipped for one scope: the edited knobs' live values
        # and the live cables it switched off.  +live+ is { knob => the edit
        # put aside, as Knob#state_at gives it }, +at+ { knob => the number
        # it was put at }, and +turned+ { knob => what turned it since
        # ([Change]) }, which wins over the edit (#put_aside).
        Compared = Struct.new(:live, :at, :cables, :turned, keyword_init: true) do
          def initialize(live:, at:, cables:)
            super(live: live, at: at, cables: cables, turned: {}.compare_by_identity)
          end

          # The changes of knob +k+ since that still count (an undo cancels
          # one that waits).
          def turns(k) = (turned[k] || []).reject { |c| %i[cancelled failed].include?(c.entry&.status) }
        end

        # The knob a parameter path names (:"lead/filter/drive",
        # :"lead/cutoff", :"wah/lp4[0]/resonance", a short alias like
        # :"lead/reso"), or raises ArgumentError naming the paths nearby.
        def param_knob(path)
          return path if path.is_a?(GraphNode::Knob)
          raise ArgumentError, "a parameter path is a Symbol like :\"lead/cutoff\" (got #{path.inspect})" unless path.is_a?(Symbol) || path.is_a?(String)

          name = Container.normal(path).to_sym
          # (a track's level or pan nobody has moved yet: Faders)
          k = knob_named(name) || (strip_knob!(name) if track_strip_knob?(name))
          return k if k

          owner, rest = name.to_s.split('/', 2)
          c = owner && sound_container(owner.to_sym)
          if c && rest && (k = c.cell_at(rest))
            return k
          end
          full = begin
            control_name(name)
          rescue StandardError
            nil
          end
          k = full.is_a?(Symbol) && knob_named(full)
          return k if k
          if (e = path_ending(name)) && (k = knob_named(e) || (c && (en = c.entry(e)) && en.knob))
            return k
          end

          near = path_suggestions(name, c ? c.paths.map { |p| Name.join(owner, p) } : knobs.keys)
          raise ArgumentError, "no parameter #{name.inspect}#{near.empty? ? '' : " (did you mean #{near.map(&:inspect).join(', ')}?)"}"
        end

        # [container, knobs] for +name+: a container (:lead: every cell),
        # a section (:"lead/filter": the cells under a node), or one
        # parameter (:"lead/cutoff").
        def sound_scope(name)
          s = Container.normal(name).to_s
          owner, rest = s.split('/', 2)
          c = sound_container(owner.to_sym) or raise ArgumentError, "#{owner.to_sym.inspect} is no track, bus, or named player (compare, revert, and update! take one: compare :lead)#{GraphIO.suggest(owner.to_sym, (arrangement.tracks.keys + containers.keys).uniq)}"
          rest = c.current(rest) || rest if rest
          entries = c.entries
          list = if rest.nil?
                   entries.values
                 else
                   under = entries.values.select { |e| e.path.to_s == rest || e.path.to_s.start_with?("#{rest}/") }
                   if under.empty?
                     # (a unison's name: its copies', session/copies.rb)
                     copies = c.copies(rest)
                     return [c, copies] if copies
                     k = param_knob(name)
                     return [c, [k]]
                   end
                   under
                 end
          knobs = list.filter_map(&:knob).select { |k| k.cell }.uniq
          # (cables live on knobs: a cable path's knob is the one it rides)
          [c, knobs]
        end

        # COMPARE (see the module description): flips the edits in +name+'s
        # scope to their definition and its live cables off, or, compared
        # already, back.  +except+ names parameters left as they are (a
        # knock-in).  Returns a line saying what it did.
        def compare_sound(name, except: nil)
          c, knobs = sound_scope(name)
          keep = Array(except).map { |x| param_knob(x) }
          key = Container.normal(name).to_sym
          state = c.comparing[key]
          if state.nil?
            edits = (knobs - keep).select { |k| edit?(k) }
            cables = (knobs - keep).flat_map { |k| k.cables.select { |cb| cb.on? && !cb.defined } }
            return "compare #{key.inspect}: nothing to compare (it plays as defined)" if edits.empty? && cables.empty?

            live = edits.to_h { |k| [k, edit_state(k)] }
            at = edits.to_h { |k| [k, k.cell.defined] }
            edits.each { |k| set_edit(k, [:hold, k.cell.defined], :compare) }
            change(:compare, key, nil, data: { cables: cables.map { |cb| cb.name } }) { |_t| cables.each { |cb| cb.on = false } } unless cables.empty?
            c.comparing[key] = Compared.new(live: live, at: at, cables: cables)
            parts = []
            parts << "#{edits.length} #{edits.length == 1 ? 'edit' : 'edits'} at the definition" unless edits.empty?
            parts << "#{cables.length} live #{cables.length == 1 ? 'cable' : 'cables'} off" unless cables.empty?
            "compare #{key.inspect}: #{parts.join(', ')} (compare #{key.inspect} again returns)"
          else
            # (a knob turned while compared stays where it is, a cable muted
            # then stays muted: the last command wins)
            back = edits_aside(state)
            c.comparing.delete(key)
            put_back(back)
            change(:compare, key, nil, data: { cables: state.cables.map(&:name) }) { |_t| state.cables.each { |cb| cb.on = true unless cb.muted? } } unless state.cables.empty?
            "compare #{key.inspect}: back to your edits"
          end
        end

        # The edit COMPARE put aside for knob +k+ while it plays its
        # definition, as Knob#state_at gives it ([:hold, value] or [:follow,
        # Follow]), or nil: not compared, or turned since, if only to the
        # number it was at (`undo` of the edit).  One that waits for its bar
        # hasn't turned it yet: who counts those asks for its number first
        # (#queued_turn_value).
        def put_aside(k)
          c = k.cell&.container
          return nil if c.nil? || c.comparing.empty?

          x = c.comparing.each_value.find { |s| s.live.key?(k) && s.turns(k).none?(&:lands) && still_at?(s, k) }
          x && x.live[k]
        end

        # False if something moved compared knob +k+ of +state+ without a
        # change of its own (a controller, a fader still held).
        def still_at?(state, k)
          GraphNode::Knob.as_heard { same_number?(state.turns(k).empty? ? edit_value(k) : k.latest_value, state.at[k]) }
        end
        private :still_at?

        # Notes change +c+ for COMPARE, as it is made: a turn (or an undo of
        # one) of a compared knob, not COMPARE's own.
        def note_turned(c)
          return if !number_change?(c) || c.entry.data[:compare] || Thread.current[:mb_sound_comparing]

          k = c.knob || knob_named(c.subject)
          return if (list = k&.cell&.container&.comparing).nil? || list.empty?

          list.each_value { |x|
            next unless x.live.key?(k)

            # (one that landed says it all, with those that wait)
            was = x.turns(k)
            x.turned[k] = [was.find(&:lands), *was.reject(&:lands), c].compact
          }
        end
        private :note_turned

        # Where compared knob +k+ was before the change landing now, for its
        # undo: its edit, or nil (not compared, another turn landed since, or
        # one made before COMPARE lands now, which is the edit itself).
        def aside_before(k)
          list = k.cell&.container&.comparing
          return nil if list.nil? || list.empty?

          x = list.each_value.find { |s|
            next false unless s.live.key?(k)

            since = s.turns(k)
            next false unless @landing_change.nil? || since.any? { |c| c.equal?(@landing_change) }

            since.none? { |c| c.lands && !c.equal?(@landing_change) } && still_at?(s, k)
          }
          x && x.live[k]
        end
        private :aside_before

        # [[knob, its edit, whether a turn since waits for its bar], ...] of
        # Compared +state+ (of +knobs+ alone if given): what goes back as it
        # ends.
        def edits_aside(state, knobs = nil)
          state.live.filter_map { |k, st|
            next if knobs && knobs.none? { |x| x.equal?(k) }

            waits = state.turns(k)
            [k, st, !waits.empty?] if waits.none?(&:lands) && still_at?(state, k)
          }
        end
        private :edits_aside

        def put_back(list) = list.each { |k, st, waits| set_edit(k, st, :compare, now: waits) }
        private :put_back

        # Ends COMPARE for +knobs+ of container +c+ alone: back to their
        # edits, their cables on.  For what is about the edits (REVERT,
        # `update!`) or replaces them (another instrument), before it acts;
        # not part of its undo step, as COMPARE never is.  Returns the knobs
        # put back.
        def end_comparing(c, knobs)
          return [] if c.nil? || c.comparing.empty?

          back = c.comparing.each_value.flat_map { |x| edits_aside(x, knobs) }.uniq { |k, *| k.__id__ }
          cables = c.comparing.each_value.flat_map(&:cables).uniq(&:__id__) & knobs.flat_map(&:cables)
          c.comparing.each_value { |x|
            knobs.each { |k| x.live.delete(k) }
            x.cables -= cables
          }
          c.comparing.delete_if { |_, x| x.live.empty? && x.cables.empty? }
          Session.with_context_fields(command: nil) {
            put_back(back)
            change(:compare, c.name, nil, data: { cables: cables.map(&:name) }) { |_t| cables.each { |cb| cb.on = true unless cb.muted? } } unless cables.empty?
          }
          back.map(&:first)
        end

        # Ends COMPARE on +sound+ (a Container), which `undo` brings back after
        # another took its place: it comes back with its edits, not at the
        # definition with nobody comparing.  A sound keeps its own COMPARE until
        # then.  One with a number read as it builds stays compared (its graph
        # was built so; `compare` again brings the edit back and builds it).
        def returned_sound(sound)
          return if sound.comparing.each_value.any? { |x| x.live.each_key.any? { |k| @arrangement&.build_knob?(k.name) } }

          end_comparing(sound, sound.knobs)
        end

        # True while +name+ (a container, section, or parameter) is
        # compared.
        def comparing?(name)
          owner = Container.normal(name).to_s.split('/', 2).first
          c = sound_container(owner.to_sym)
          !!c&.comparing&.key?(Container.normal(name).to_sym)
        end

        # REVERT: the parameters of +names+ (containers, sections, or
        # parameters) back to their definition, their live cables removed:
        # one undo step.  Returns a line.
        def revert_sound(*names)
          turned = []
          removed = []
          # (one change a knob in its place, the rest after them: a take saved
          # when one change took a knob's cables all out has those landings)
          leave = ->(k, cb) { change(:unwire_param, k.name, nil, data: { cable: cb.name }, knob: k) { |_t| k.remove_cable(cb.name) } }
          more = []
          command("revert #{names.map(&:inspect).join(', ')}") {
            names.each do |name|
              c, knobs = sound_scope(name)
              end_comparing(c, knobs)
              knobs.each do |k|
                if edit?(k)
                  set_edit(k, [:hold, k.cell.defined], :revert)
                  turned << k.name
                end
                live = k.cables.reject(&:defined)
                next if live.empty?

                live.each_with_index { |cb, i| (i == 0 ? leave.(k, cb) : more << [k, cb]) }
                drop_knobs(cable_amounts(live))
                removed.concat(live.map { |cb| Name.join(k.name, cb.name) })
              end
            end
            more.each { |k, cb| leave.(k, cb) }
          }
          return "revert #{names.map(&:inspect).join(', ')}: nothing to revert (it plays as defined)" if turned.empty? && removed.empty?
          parts = []
          parts << "#{turned.length} back to the definition" unless turned.empty?
          parts << "#{removed.map(&:inspect).join(', ')} unwired" unless removed.empty?
          "revert: #{parts.join('; ')}"
        end

        # `update!`: the edits in +name+'s scope become the sound's
        # definition (their live values, live cables included), after
        # turning +values+ ({ param => value }, under +name+) to theirs:
        # one undo step.  Returns a line.
        def update_sound!(name, **values)
          c, knobs = sound_scope(name)
          entry = (tr = @arrangement&.tracks&.[](c.name)) && Arrangement::InstrumentPatch.entry_of(tr.patch)
          written = []
          following = []
          switched = []
          command("update! #{name.inspect}") {
            end_comparing(c, knobs)
            values.each { |p, v| turn(Name.join(Container.normal(name), p), v) }
            before = c.undo_state
            knobs = sound_scope(name)[1] unless values.empty?
            knobs.each do |k|
              q = k.queued_state # (a value just turned lands on the next frame: where it ends up)
              # (a knob following a node keeps its definition: a sample of
              # the follow is no value to write; the follow prints and saves
              # as its turn line; knobs fixes 2, his note 14)
              next following << k.name if q[0] == :follow
              v = q[0] == :hold ? q[1] : k.latest_value
              # (one that rebuilds its tracks lands with them, at the bar)
              v = edit_value(k) if @arrangement&.build_knob?(k.name)
              # (in a `with`, this switch means the sound's whole old or new
              # tuning: turned alone it stays an edit, which saves as its
              # knob line; Library::Former)
              if Library::Former.tuning_switch?(entry, k.name.to_s.delete_prefix("#{c.name}/"))
                switched << k.name unless same_number?(k.cell.defined, v)
                next
              end
              written << k.name unless same_number?(k.cell.defined, v) && k.cables.all?(&:defined)
              k.cell.defined = v
              k.cables.each { |cb| cb.defined = true }
            end
            note_undo_extra(c, before, c.undo_state)
          }
          kept = following.empty? ? '' : "; #{following.map(&:inspect).join(', ')} #{following.length == 1 ? 'follows' : 'follow'} a node, kept as a turn line (its definition stays)"
          unless switched.empty?
            kept += "; #{switched[0].inspect} stays an edit, kept as a knob line, because written into #{entry.name} it would change the sound's other numbers too"
          end
          return "update! #{name.inspect}: #{switched.empty? ? 'nothing new (it plays as defined)' : 'nothing written'}#{kept}" if written.empty?
          "update! #{name.inspect}: #{written.length} #{written.length == 1 ? 'parameter' : 'parameters'} written into the definition#{kept}"
        end


        # A live cable (see GraphNode::Knob::Cable): +source+ moves
        # parameter +path+ around its knob by +amount+, the units picking
        # the curve (+curve:+ overrides), from the next block, without a
        # re-plan.  One undo step.  +start_time+ (whole notes; a scheduled
        # block's time) lands it then.  Returns the cable's path.
        #
        # +keep+ is called with the name of the amount's knob, if that is
        # there already: true keeps its declaration, its range and
        # controller, and only sets its value (a set document's `wire` line
        # whose amount has a `knob` line of its own).  With +loaded+ (a set's
        # line) its name is the first that is free as it lands, after what was
        # queued before it (#unwire_all).
        def wire_param(path, source, amount, curve: nil, start_time: nil, keep: nil, loaded: false)
          if (copies = unison_copies(path))
            return wire_copies(path, copies, source, amount, curve: curve, start_time: start_time)
          end
          # (a rack's short name, :"dub/cut" with the rack in two tracks: each)
          if (uses = racks.group_members(path))
            return wire_uses(path, uses.map(&:name)) { |name| wire_param(name, source, amount, curve: curve, start_time: start_time) }
          end
          if source.is_a?(MIDI::Param::CC) # (`cc(1)`: the track's own controller, as :cc1)
            raise ArgumentError, "wire #{path.inspect}: the amount says how far cc(#{source.number}) moves it, not a range (wire #{path.inspect}, cc(#{source.number}), 1.oct)" unless source.spec.range == (0.0..1.0)

            source = :"cc#{source.number}"
          end
          per_voice = nil
          if Container::Run.enabled
            per_voice = source.is_a?(Symbol) && GraphNode::Knob::MemberCable.source(source) ? Container::PerVoice.named(source) : (source if source.is_a?(Container::PerVoice))
          end
          if amount.nil? && source.is_a?(Symbol) && GraphNode::Knob::MemberCable.source(source)
            raise ArgumentError, "wire #{path.inspect}, #{source.inspect}: give an amount (wire #{path.inspect}, #{source.inspect}, 1.oct)"
          end
          return wire_member(path, source, amount, curve: curve, start_time: start_time, keep: keep, loaded: loaded) if source.is_a?(Symbol) && per_voice.nil?
          source = per_voice || source

          if source.is_a?(GraphNode::Channels)
            raise ArgumentError, "wire #{path.inspect}: a knob is one channel, and this source has #{source.length}: give one, or .mono" if source.length > 1
            source = source[0]
          end

          # (by its ends, `lfo.at(400.hz..1600.hz)`: the knob goes to the
          # range's center and the cable's amount is half its span, as in
          # code; ux-test of live knobs M1a)
          ends = GraphNode.climb_tee_tree(source) if amount.nil? && source.respond_to?(:sample) && !per_voice
          if ends.is_a?(GraphNode::MapNode) && ends.spelling == :at && ends.base.is_a?(Numeric) && ends.amount.is_a?(Numeric)
            center = ends.base
            source = ends.source
            amount = ends.curve == :pitch ? ends.amount.oct : ends.amount
          end
          raise ArgumentError, "wire #{path.inspect}: give the source (a graph node: an LFO, an envelope) and an amount (wire #{path.inspect}, 0.3.hz.lfo, 1.oct), " \
                               "or its ends (wire #{path.inspect}, 0.3.hz.lfo.at(400.hz..1600.hz))" unless (source.respond_to?(:sample) || per_voice) && !amount.nil?

          k = param_knob(path)
          curve = GraphNode::MapNode.curve_of(amount, curve)
          amt = GraphNode::MapNode.operand(amount, 'amount')
          raise ArgumentError, "wire #{path.inspect}: the amount is a number or a unit value for now (got a node)" unless amt.is_a?(Numeric)

          voices = per_voice && voices_reading(k)
          word = per_voice ? per_voice_word(path, k, source, voices, loaded) : Container.source_word(source)
          n = 0
          n += 1 while cable_named?(k, n == 0 ? word : "#{word}[#{n}]", (landing_by(start_time) if loaded || for_now?(start_time)), beside: !loaded)
          cname = n == 0 ? word : "#{word}[#{n}]"
          had = knob_named(Name.join(k.name, "#{cname}.amount"))
          amount_knob, param = cable_amount_knob(k, cname, amt, curve, keep: keep)
          if Container::Run.enabled
            refuse_wire_loop(path, k, source)
            cable = Container::Wire.new(knob: k, name: cname, source: source, amount: amount_knob || amt, curve: curve)
            cable.prepare!(per_voice ? voices : [self])
            say_idle_oversampling(held_source(source).graph, path) unless per_voice
          else
            src = source
            if source.respond_to?(:sample_rate) && source.sample_rate.to_f != k.sample_rate
              src = source.resample(k.sample_rate) rescue source
            end
            cable = GraphNode::Knob::Cable.new(name: cname, source: src, origin: source, amount: amount_knob || amt, curve: curve)
          end
          command("wire #{path.inspect}") {
            knob_change(k, start_time, { value: center }) { |kn, f, _| kn.set(center, frame: f) } if center
            note_made_knobs([amount_knob.name]) if amount_knob && !had
            land_cable(k, cable, start_time, { cable: cname, amount: amt, curve: curve }, kept: amount_knob, param: param)
          }
          say_silent_taps(k, cable)
          Name.join(k.name, cname)
        end

        # Says that a wire can't hear the tracks and buses its source reads
        # (`bus(:k).mono.abs`, `3.hz.lfo.duck(:k)`): nothing gives such a tap
        # the Session's sound, since a knob is worked out before any track
        # plays, so it reads silence.  Then what works: the source in the code
        # of the track.  A tap that a track's own code reads too has the sound
        # while that plays (a buffer late), and nothing is said.  (Containers
        # give it what it reads, WireOrder: only a name nobody has is silent.)
        def say_silent_taps(k, cable)
          # (a take that replays the line said so when it was typed; and
          # nothing is written while audio waits)
          return if Session.context&.replaying? || (realtime? && render_lock_owned?)

          nodes = graph_nodes(cable.origin.is_a?(Container::PerVoice) ? cable.outside : [cable.origin])
          taps = taps_among(nodes)
          return if taps.empty?

          if Container::Run.enabled
            names = nobodys(taps.map(&:source_name).uniq)
            warn "wire #{k.name.inspect} can't hear #{names.map(&:inspect).join(', ')} yet.  #{nobodys_text(names)}" unless names.empty?
            return
          end

          taps -= heard_taps
          # (a track that has yet to play took a branch as its line was typed)
          taps -= idle_taps if !taps.empty? && [cable.source, *nodes].any? { |n| n.is_a?(GraphNode::Tee::Branch) && n.owner_tee.branches.length > 1 }
          return if taps.empty?

          names = taps.map(&:source_name).uniq
          warn "wire #{k.name.inspect} can't hear #{names.map(&:inspect).join(', ')} yet: in a wire, what reads a track or bus gets silence.  #{heard_text(k, names)}"
        rescue StandardError => e
          # (the wire is made: its line goes on)
          MB::Sound.live_error(e) if $DEBUG
        end
        private :say_silent_taps

        def taps_among(nodes) = nodes.grep(GraphNode::BusTap::Channel).map(&:original_source).uniq
        private :taps_among

        # The taps read by what plays, waits to start, or is stopped.
        def heard_taps
          graphs = @mutex.synchronize { [*@players.values, *@stopped.values].map(&:input) + @buses.values.flat_map(&:chains) + [*@master_chains] }
          graphs += with_render_lock { @changes.filter_map(&:graph) }
          taps_among(graph_nodes(graphs.flat_map { |g| g.nodes || [] }))
        end
        private :heard_taps

        # The taps read by the code of tracks that have yet to play, which get
        # the Session's sound as they start.  (It builds each, so only for a
        # source that something else reads too.)
        def idle_taps
          playing = @mutex.synchronize { @players.each_value.map(&:name) }
          own = arrangement.tracks.reject { |n, t| playing.include?(n) || (t.fx.nil? && (Arrangement::InstrumentPatch.entry_of(t.patch) || Arrangement::InstrumentPatch.voice_of(t.patch))) }
          taps_among(graph_nodes(own.keys.flat_map { |n| Array(arrangement.idle_graph(n)) }))
        rescue StandardError # (code that doesn't build says so as it plays)
          []
        end
        private :idle_taps

        # What to do so that a source reading +names+ is heard on knob +k+
        # (#say_silent_taps).  An example, not his line: which number of the
        # code a knob stands for can't be known here.
        def heard_text(k, names)
          missing = nobodys(names)
          return nobodys_text(missing) unless missing.empty?

          owner = (o = k.name.to_s.split('/', 2)).length == 2 ? o[0].to_sym : nil
          if owner && @mutex.synchronize { bus_ranks_for(bus_edges + names.map { |n| [n, owner] }) }.nil?
            return "#{owner.inspect} is part of what it reads, so in its own code that is a loop too."
          end

          "The same source is heard where it is written in the track's code, around the number there, as in lp4(bus(#{names[0].inspect}).mono.abs.around(400, 1.oct))."
        end
        private :heard_text

        # Those of +names+ that no track, bus, or player has.
        def nobodys(names)
          names.reject { |n| bus?(n) || arrangement.tracks.key?(n) || @mutex.synchronize { @players.each_value.any? { |p| p.name == n } } }
        end
        private :nobodys

        def nobodys_text(names) = "(No track or bus is called #{names.map(&:inspect).join(', ')}.)"
        private :nobodys_text

        # Why no per-note source can move knob +k+ (typed +path+), which nothing
        # that notes play reads.
        def unvoiced(path, k)
          if Container::Run.enabled && member_lanes(k).call.any? { |*, synth| synth.is_a?(GraphNode::Knob::SharedPlace) }
            return "it is read after the voices, where no container holds a per-note source yet (without MB_SOUND_CONTAINERS=1 the cable follows the newest note; an LFO works either way)"
          end

          owner = k.sound&.name
          owner && chain_name?(owner) ? "#{owner == ChainSounds::MASTER ? 'the master' : "bus #{owner.inspect}"} plays no notes (a graph node moves its effects: wire #{path.inspect}, 0.3.hz.lfo, ...)" : unwired_reason(k)
        end
        private :unvoiced

        # True for a set's line (+loaded+) on a knob of the set's or a rack's: its
        # voices may be built only as their track starts, and each has the
        # cable then.
        def voices_to_come?(k, loaded) = loaded && k.sound.nil?
        private :voices_to_come?

        # The voices (Container::Voice) that read knob +k+.
        # (none for a filter after the voices, which no container holds yet)
        def voices_reading(k)
          member_lanes(k).call.filter_map { |_, _, stream, _, synth| synth.voice(stream.index) if synth.is_a?(MB::Sound::Synth) }.uniq(&:__id__).each { |v| v.session_here = self }
        end

        # The name of a cable from +source+ (a Container::PerVoice).
        def per_voice_word(path, k, source, voices, loaded)
          raise ArgumentError, "wire #{path.inspect}, #{source.inspect}: #{unvoiced(path, k)}" if voices.empty? && !voices_to_come?(k, loaded)
          text = source.inspect
          return text.delete_prefix(':') if text.start_with?(':')
          # (without a voice yet: one built from notes nobody plays, so its
          # name is the one it had as it was typed)
          Container.source_word(voices.empty? ? source.build(MB::Sound::Notes.new(MB::Sound.seq(60), sustain: false)) { |_| 1.constant } : Container::PerVoice.of(source, voices[0]))
        end
        private :per_voice_word

        # A live member-to-member cable (live knobs M4; see
        # GraphNode::Knob::MemberCable): per-note source +word+ (:velocity,
        # :keytrack, :aftertouch) of each voice moves parameter +path+
        # around its knob by +amount+ in that voice, one map node per lane,
        # the units picking the curve (+curve:+ overrides).  The lanes'
        # nodes are built here, off the render thread; they land in the
        # next span, fading in over it, with no re-plan on the render
        # thread.  One undo step; +start_time+ as #wire_param's.  Returns
        # the cable's path.
        def wire_member(path, word, amount, curve: nil, start_time: nil, keep: nil, loaded: false)
          unless GraphNode::Knob::MemberCable.source(word)
            raise ArgumentError, "wire #{path.inspect}: no source is called #{word.inspect} (#{GraphNode::Knob::MemberCable::SOURCES.keys.map(&:inspect).join(', ')}, " \
                                 "or a controller by number, cc(74)); a graph node moves every voice alike (wire #{path.inspect}, 0.3.hz.lfo, 1.oct)"
          end

          k = param_knob(path)
          curve = GraphNode::MapNode.curve_of(amount, curve)
          amt = GraphNode::MapNode.operand(amount, 'amount')
          raise ArgumentError, "wire #{path.inspect}: the amount is a number or a unit value for now (got a node)" unless amt.is_a?(Numeric)

          n = 0
          n += 1 while cable_named?(k, n == 0 ? word : "#{word}[#{n}]", (landing_by(start_time) if loaded || for_now?(start_time)), beside: !loaded)
          cname = n == 0 ? word.to_s : "#{word}[#{n}]"
          had = knob_named(Name.join(k.name, "#{cname}.amount"))
          amount_knob, param = cable_amount_knob(k, cname, amt, curve, keep: keep)
          cable = GraphNode::Knob::MemberCable.new(knob: k, name: cname, word: word, amount: amount_knob, curve: curve, lanes: member_lanes(k), builds: cable_builds(k))
          if cable.prepare!(locked: method(:with_render_lock)) == 0 && !voices_to_come?(k, loaded)
            forget_knobs([amount_knob.name]) if amount_knob && !had
            raise ArgumentError, "wire #{path.inspect}, #{word.inspect}: #{unvoiced(path, k)}"
          end
          command("wire #{path.inspect}") {
            note_made_knobs([amount_knob.name]) if amount_knob && !had
            land_cable(k, cable, start_time, { cable: cname, source: word, amount: amt, curve: curve }, kept: amount_knob, param: param)
          }
          Name.join(k.name, cname)
        rescue StandardError
          cable&.cancel! # (nothing waits for a line that failed)
          raise
        end

        # [the amount knob of a cable named +cname+ on knob +k+ (nil if the
        # name is taken), its declaration over a range for +amt+ if the knob
        # is one an earlier cable of that name left (else nil: a new one has
        # it already; see #land_cable)].  With +keep+ (#wire_param), the
        # knob's own declaration, widened where +amt+ is outside its range.
        def cable_amount_knob(k, cname, amt, curve, keep: nil)
          aname = Name.join(k.name, "#{cname}.amount")
          param = cable_amount_param(aname, amt, curve)
          kept = knob_named(aname)
          if kept.nil? || kept.implicit
            made = knob(aname, nil, own: k.sound, param: param)
            made&.cable_amount = true
            return [made && k.sound ? own_amount(made, k) : made, nil]
          end
          kept.cable_amount = true
          [kept, keep&.call(aname) ? Container.widened(kept.spec.param, amt) : param]
        end

        # The declaration of the amount knob +aname+ of a cable wired by
        # +amt+ (a number in +curve+'s unit).
        def cable_amount_param(aname, amt, curve)
          m = [8.0, amt.abs].max
          decl = curve == :linear ? MB::Sound::Param.value_range(:amount, amt)[0] : (-m..m).at(amt)
          MB::Sound::Param.declare(aname, decl, unit: { pitch: 'oct', db: 'dB' }[curve])
        end

        # The amount knob an earlier cable left, as the undo of a `wire` line
        # sees it (#note_undo_extra; states are [declaration, KnobState]):
        # back at its old amount and range as the old cable comes back, not
        # at the next bar as an undone turn would be.  One for each knob in a
        # command (one line may wire a name, take it out, and wire it again:
        # the undo goes back to before the first).
        KeptAmount = Struct.new(:knob, :restore) do
          def restore_undo_state(state) = restore.call(*state)
        end

        # Queues the change that adds +cable+ to knob +k+, in the command
        # of a `wire` line.  Where an earlier cable of this name left its
        # amount knob (+kept+: one unwired at a later bar, #unwire_param), that takes the
        # new amount's declaration (+param+), and its value as the cable
        # lands: before, `wire path, :velocity, 0.7.oct`, `unwire`, and `wire path,
        # :velocity, 0.9.oct` played 0.7.
        def land_cable(k, cable, start_time, data, kept: nil, param: nil)
          amount = data[:amount]
          if param
            mode, value = kept.state_at(@frame)
            restore = ->(decl, state) {
              kept.respec(param: decl) # (first: the value is limited to its range)
              restore_knob(kept.name, state, kept)
            }
            noted = Session.context&.command&.extras&.map(&:first)&.find { |p| p.is_a?(KeptAmount) && p.knob.equal?(kept) }
            note_undo_extra(noted || KeptAmount.new(kept, restore), [kept.spec.param, Knobs::KnobState.new(mode: mode, value: value)], [param, Knobs::KnobState.new(mode: :hold, value: amount)])
            # (now, not at the landing: a `turn` of it after this line, in
            # one at_bar block, is checked against it)
            kept.respec(param: param)
          end
          c = change(:wire_param, k.name, start_time, data: data, knob: k) { |_t|
            # (first: refused, it leaves the amount alone; redo! of a line that
            # waits for its bar has put it back already)
            k.add_cable(cable) unless k.cables.any? { |c| c.equal?(cable) }
            kept.set(amount, frame: @landing_frame || @frame, smooth: 0) if param # (from its first sample, as a new cable's)
          }
          c.cable = cable if c.is_a?(Changes::Change)
        end

        # [[knob, cable], ...] of the live cables on the knobs named under
        # track +name+.
        def track_cables(name)
          prefix = "#{name}/"
          knobs.each_value.flat_map { |k| k.cables.empty? || !k.name.to_s.start_with?(prefix) ? [] : k.cables.map { |cb| [k, cb] } }
        end

        # [[knob, cable, change], ...] of the `wire` lines on the knobs of track
        # +name+'s sound that wait for their bar.
        def waiting_wires(name)
          list = with_render_lock { @changes.select { |c| c.kind == :wire_param && c.cable } }
          list.filter_map { |c| [c.knob, c.cable, c] if c.subject.to_s.start_with?("#{name}/") && knob_named(c.subject).equal?(c.knob) }
        end

        # The names of the Session's knobs that are the amounts of +cables+.
        def cable_amounts(cables)
          cables.map(&:amount).grep(GraphNode::Knob).select { |a| knob_named(a.name).equal?(a) }.map(&:name)
        end

        # Lets the member cables on track +name+'s knobs go of the voices of
        # builds that nothing plays and undo doesn't hold: a line's check
        # that was refused or never played, a graph replaced long ago.
        # Before, each refused line left 10 more voices on the init voice's
        # cable, computed for nobody.
        def prune_cable_voices(name)
          prefix = "#{name}/"
          # (and those of the set's and racks' knobs, which its voices may read)
          shared = knobs.each_value.select { |k| k.sound.nil? }
          waiting = knobs.each_value.flat_map { |k| k.name.to_s.start_with?(prefix) || k.sound.nil? ? k.waiting_cables : [] }
          list = (track_cables(name).map(&:last) + shared.flat_map(&:cables) + waiting).uniq(&:__id__).select(&:member?)
          list.reject! { |cb| cb.is_a?(Container::Wire) } # (a voice holds what it has of them, and goes with it)
          return if list.empty?

          held = {}.compare_by_identity
          held_graphs.each { |nodes| nodes.each { |n| held[n] = true } }
          with_render_lock {
            list.each { |cb| cb.keep_lanes { |l| l.synth.nil? || held.key?(l.synth.is_a?(GraphNode::Knob::SharedPlace) ? l.synth.node : l.synth) } }
          }
        end

        # Why no cable of the notes' can move knob +k+.
        def unwired_reason(k)
          chains = @mutex.synchronize { @buses.values.flat_map(&:chains) + [*@master_chains] }
          nodes = held_graphs.flatten(1) + graph_nodes(chains.flat_map { |g| g.nodes || [] })
          return "no notes play what reads it (a drum kit, a bus, or a recording has none a cable can follow); an LFO or an envelope moves it (wire #{k.name.inspect}, 0.3.hz.lfo, 1.oct)" if wired_place?(nodes, k)

          "nothing that plays reads it where a cable can enter (the code may change it on the way, as `.smooth` does, or take it once as the sound is built, or its track may not play yet); `turn` moves it"
        end
        private :unwired_reason

        # True if a cable on knob +k+ can enter by one of +nodes+.
        def wired_place?(nodes, k)
          GraphNode::Knob::MemberCable.places(nodes) { |_, _, v| return true if reads_knob?(v, k) }
          false
        end
        private :wired_place?

        # The nodes of the graphs that play on or wait to, a list for each, and
        # with +kept+ of those that ring out, or that undo or redo may bring
        # back.
        def held_graphs(kept: true)
          graphs = with_render_lock {
            @mutex.synchronize { @players.values.select { |p| kept || p.current? } + @stopped.values }.map(&:input) + @changes.map(&:graph)
          }
          # (the steps' own lists: #undo_inputs is as of the last step, before
          # the graph it replaced had left)
          graphs += held_inputs(undo_steps + redo_steps) if kept
          graphs.compact.uniq(&:__id__).filter_map { |g| graph_nodes(g.nodes) if g.respond_to?(:nodes) }
        end
        private :held_graphs

        # The Synths of +graphs+ (#held_graphs; { synth => true }).
        def held_synths(graphs = nil, kept: true)
          (graphs || held_graphs(kept: kept)).each_with_object({}.compare_by_identity) { |list, h| list.each { |n| h[n] = true if n.is_a?(MB::Sound::Synth) } }
        end
        private :held_synths

        # The lanes a member cable on knob +k+ wires (see
        # GraphNode::Knob::MemberCable#prepare!): a callable returning
        # [node, place, the lane's note stream, its sample rate, the Synth] for
        # every place of a voice of +k+'s container that reads +k+
        # (MemberCable.places), or did before the member cables already on +k+
        # (each new one finds its place inside them: MemberCable#place), in a
        # graph that plays or may again (#held_graphs: an undo that waits for
        # its bar names no graph, and the voices it brings back moved nothing;
        # for a track not started yet, in the build that shows it,
        # Arrangement#idle_graph: its first real build is wired as it builds);
        # and one after the voices for each that reads it there, with a
        # GraphNode::Knob::SharedPlace for the Synth.
        def member_lanes(k)
          ->() {
            out = []
            graphs = held_graphs
            held = held_synths(graphs)
            after = []
            graphs.each { |list| shared_lanes(list, k) { |lane| after << lane } }
            sounds_reading(k).each do |c|
              synths = c.synths.select { |syn| held.key?(syn) }
              if synths.empty? && after.empty? && (g = @arrangement&.idle_graph(c.name))
                list = graph_nodes(Array(g.respond_to?(:outputs) && !g.respond_to?(:sample) ? g.outputs : g))
                shared_lanes(list, k) { |lane| after << lane }
                shown = list.to_h { |n| [n.__id__, true] }
                synths = c.synths.select { |syn| shown.key?(syn.__id__) }
              end
              synths.each do |syn|
                graphs_of = syn.lane_graphs or next
                between = nil
                graphs_of.each_with_index do |g, idx|
                  live = nil
                  GraphNode::Knob::MemberCable.places(g.select { |node| syn.reads?(idx, node) }) do |node, at, v|
                    next unless reads_knob?(v, k)
                    next if (between ||= between_voices(syn)).key?(node) # (a SharedPlace's: below)
                    # (arithmetic a parameter did on its knob before a cable was
                    # there and gone is in the list still)
                    next if at.is_a?(Integer) && !(live ||= graph_nodes(syn.lane_output_nodes[idx]).to_h { |n| [n.__id__, true] }).key?(node.__id__)

                    out << [node, at, syn.lanes[idx], syn.sample_rate, syn]
                  end
                end
              end
            end
            out.concat(after)
            k.cables.each { |cb| cb.member? && !cb.is_a?(Container::Wire) && cb.lanes.each { |l| out << [*l.root, l.stream, l.rate, l.synth] } }
            out.uniq { |node, pname, *_| [node.__id__, pname] }
          }
        end

        # Calls the block with a lane ([node, place, stream, rate,
        # SharedPlace]) for each place after the voices of a graph (its nodes
        # +list+) that reads knob +k+, where notes play it.
        def shared_lanes(list, k)
          return if list.none? { |n| n.is_a?(GraphNode::Knob) && n.equal?(k) }

          inside = in_voices(list)
          GraphNode::Knob::MemberCable.places(list.reject { |n| inside.key?(n) }) do |node, at, v|
            next unless reads_knob?(v, k)
            # (another sound's: it hears the knob, not its cables)
            r = GraphNode.climb_tee_tree(v)
            next if k.sound && r.is_a?(GraphNode::Knob::Reader) && r.by_name?

            place = GraphNode::Knob::SharedPlace.at(node, list, inside) or next
            yield [node, at, place.stream, place.rate, place]
          end
        end
        private :shared_lanes

        # The nodes of +list+ that are in a voice of a synth or a drum kit
        # ({ node => true }), without those that several voices read (`cut =
        # knob(:cut) * 2` written before the synth): they are no voice's own.
        def in_voices(list)
          found = {}.compare_by_identity
          shared = {}.compare_by_identity
          list.each do |n|
            case n
            when MB::Sound::Synth
              graph_nodes(n.lane_output_nodes.flatten).each { |x| found[x] = true } # (as they are now, cables and all)
              shared.merge!(between_voices(n))
            when MB::Sound::Drums::Voice then GraphNode.graph(n).each { |x| found[x] = true }
            end
          end
          shared.each_key { |n| found.delete(n) }
          found
        end

        # The nodes that more than one voice of +synth+ reads ({ node => true }).
        def between_voices(synth)
          seen = {}.compare_by_identity
          synth.lane_graphs.each_with_index.with_object({}.compare_by_identity) { |(g, i), found|
            g.each { |n| (seen[n] ||= i) == i || found[n] = true }
          }
        end

        # Voices of a graph about to play whose parameters read knobs that only
        # now joined the Session (a rack's, #adopt_knobs) get the per-note
        # cables those have; a voice's other knobs had theirs as it was built.
        # +joined+: { knob => true }.
        def wire_joined_voices(container, found, joined)
          return if container.nil? || joined.each_key.none? { |k| (k.cables + k.waiting_cables).any?(&:member?) }

          found.grep(MB::Sound::Synth).uniq(&:__id__).each do |syn|
            syn.lane_graphs&.each_with_index { |g, idx| container.wire_member_cables(syn, idx, g.to_a, only: joined) }
          end
          container.wire_shared_cables(found, only: joined)
        end

        # When a `wire` or `unwire` line with launch point +point+ lands (whole
        # notes), or +time+ (a scheduled block's, nil for now) without one.
        def wire_time(point, time) = point.given? ? launch_time(point, [], default: nil) : time

        # The cables that +path+ names by a rack's short name (:"dub/cut/lfo" with
        # the rack in two tracks), by their own; nil for any other path.
        def use_cables(path)
          base, _, leaf = path.to_s.rpartition('/')
          uses = base.empty? ? nil : racks.group_members(base.to_sym) or return nil
          names = uses.select { |k| k.cable(leaf) }.map { |k| Name.join(k.name, leaf) }
          names.empty? ? nil : names
        end

        # The amounts' knobs that +name+ names so (:"dub/cut/lfo.amount"), or nil.
        def use_amounts(name)
          return nil unless name.to_s.end_with?('.amount')

          base, _, leaf = name.to_s.delete_suffix('.amount').rpartition('/')
          uses = base.empty? ? nil : racks.group_members(base.to_sym)
          found = (uses || []).filter_map { |k| k.cable(leaf)&.amount }.grep(GraphNode::Knob)
          # (one that has this very name, back by an undo from before the rack's
          # second use: the knob itself)
          found.empty? || found.any? { |a| a.name.to_s == name.to_s } ? nil : found
        end

        # Runs the block for each use of a rack that short name +path+ stands
        # for, as one undo step; what can't take it is said, and raised where
        # none can.  Returns what the block gave for the others.
        def wire_uses(path, names, word = 'wire')
          refused = []
          each = lambda do |n|
            yield n
          rescue ArgumentError => e
            refused << e
            nil
          end
          done = command("#{word} #{path.inspect}") { names.filter_map(&each) }.first
          raise refused[0] if done.empty?

          refused.each { |e| warn e.message }
          done
        end

        # The sounds whose voices may read knob +k+: its own, or every one for a
        # knob of the set's or of a rack's (`knob(:cut)` in any track's voice).
        def sounds_reading(k)
          own = k.sound || sound_container(k.name.to_s.split('/', 2).first.to_sym)
          own ? [own] : @containers_lock.synchronize { @containers.values }
        end
        private :sounds_reading

        # True for a value that is knob +k+'s reader, or a live cable's map node
        # around it, also of a cable that is in no list of +k+'s any more.
        def reads_knob?(value, k)
          return true if GraphNode::Declared.knob_of(value).equal?(k)
          return false unless value.respond_to?(:sample)
          m = GraphNode.climb_tee_tree(value)
          m.is_a?(GraphNode::MapNode) && m.live_cable&.knob.equal?(k)
        end
        private :reads_knob?

        # The builds of the sound knob +k+ is in that there are now, by id: a
        # cable that lands late looks for voices again only when one came
        # (MemberCable#attach!).
        def cable_builds(k)
          -> { sounds_reading(k).flat_map { |c| c.synths.map(&:__id__) + c.shared_builds } }
        end

        # Takes every live cable knob +k+ has, or will have by +start_time+,
        # out then (now without one).  What waits for a later time to change
        # its cables is canceled.  For a set that says the knob's cables; part
        # of the command it is called in (undo brings all of it back).
        def unwire_all(k, start_time: nil)
          @render_lock.synchronize {
            later = @changes.select { |c| cable_change?(c) && c.knob.equal?(k) && c.time && c.time > (start_time || 0) }
            later.each { |c| note_command_cancel(c) }
            drop_queued(later)
          }
          gone = cables_to_come(by: start_time || 0).select { |kn, _, _| kn.equal?(k) }.map { |_, cb, _| cb }
          gone.each { |cb| take_out(k, cb, start_time) }
        end

        # Takes the live cable at +path+ (:"lead/cutoff/lfo") out: one undo
        # step; +start_time+ as #wire_param's.  Returns its path, or raises
        # naming the cables there are.
        def unwire_param(path, start_time: nil)
          return remove_send(path, start_time: start_time) if send_name?(path)
          if (uses = use_cables(path))
            return wire_uses(path, uses, 'unwire') { |name| unwire_param(name, start_time: start_time) }
          end

          if (cables = copies_cables(path))
            return command("unwire #{path.inspect}") { cables.map { |c| unwire_param(c, start_time: start_time) } }
          end
          if (all = cables_of(path))
            return command("unwire #{path.inspect}") { all.map { |c| unwire_param(c, start_time: start_time) } }
          end
          k, cb, cname = cable_at(path, by: landing_by(start_time))
          command("unwire #{path.inspect}") {
            take_out(k, cb, start_time)
            # (one that plays on until a later bar keeps its amount's knob)
            drop_knobs(cable_amounts([cb])) unless start_time && start_time > now
          }
          Name.join(k.name, cname)
        end

        # Queues the change that takes cable +cb+ off knob +k+: this one, since
        # another may have its name by a later bar.
        def take_out(k, cb, start_time)
          c = change(:unwire_param, k.name, start_time, data: { cable: cb.name }, knob: k) { |_t| k.remove_cable(cb.name) if k.cable(cb.name).equal?(cb) }
          c.target = [cb, cb.muted?] if c.is_a?(Changes::Change)
        end
        private :take_out

        # `mute`/`unmute` on a live cable's path (:"lead/cutoff/lfo"; live
        # knobs M4, the maintainer's words, 2026-12-19: "a cable off,
        # amount kept"): +on+ false switches it off, fading to its knob's
        # value over one block, true switches it on again; its amount stays
        # as it is, and turns while it is off.  One undo step, journaled
        # (takes replay it); +at+ a LaunchPoint (or +start_time+, whole
        # notes) for later.  COMPARE leaves a muted cable off, REVERT
        # removes it as any live cable, `update!` keeps it muted.  Returns a
        # line saying what it did, or raises naming the cables there are.
        def cable_on(path, on, at: nil, start_time: nil)
          return send_on(path, on, at: at, start_time: start_time) if send_name?(path)
          if (uses = use_cables(path))
            return wire_uses(path, uses, on ? 'unmute' : 'mute') { |name| cable_on(name, on, at: at, start_time: start_time) }.join("\n")
          end

          time = start_time ? start_time.to_r : (at ? launch_time(at, [], default: nil) : nil)
          k, cb, cname = cable_at(path, by: landing_by(time))
          word = on ? 'unmute' : 'mute'
          full = Name.join(k.name, cname)
          return "#{word} #{full.inspect}: #{on ? 'on' : 'muted'} already (amount #{cb.amount_text})" if cb.muted? == !on

          command("#{word} #{full.inspect}") {
            c = change(:cable_on, k.name, time, data: { cable: cb.name, on: !!on }, knob: k) { |_t| cb.muted = !on }
            c.target = [cb, !on] if c.is_a?(Changes::Change)
          }
          "#{word} #{full.inspect}: #{on ? 'on' : 'off'}, amount #{cb.amount_text}#{on ? '' : ' kept'}"
        end

        # True if +name+ names a live cable's path rather than a track or
        # player (what `unwire`, `mute`, and `unmute` route to the cable):
        # a Symbol with a slash that is no track's name, with two slashes
        # or more (:"lead/cutoff/lfo", :"lead/lp4/cutoff/lfo"), or naming
        # a cable of a knob (:"pad/lfo" on a Session knob :pad).
        def cable_path?(name)
          return true if send_name?(name)
          return false unless name.is_a?(Symbol) && name.to_s.include?('/') && !arrangement.tracks.key?(name)

          base, _, leaf = name.to_s.rpartition('/')
          name.to_s.count('/') >= 2 || !!knob_named(base.to_sym)&.cable(leaf)
        end

        # The paths of the cables of parameter +path+, last first (`unwire
        # :"lead/filter/drive"` takes them all: his note of 2026-12-22), or nil
        # where +path+ names no parameter with cables, or a cable.
        def cables_of(path)
          name = Container.normal(path).to_sym
          if (uses = racks.group_members(name))
            return uses.flat_map { |k| cables_of(k.name) || [] }.then { |list| list.empty? ? nil : list }
          end
          k = knob_named(name) || ((e = path_ending(name)) && knob_named(e)) or return nil
          k.cables.empty? ? nil : k.cables.reverse.map { |c| Name.join(k.name, c.name) }
        end

        # The Container of +name+: a track's (every track is one: live
        # knobs M1b) or a named console player's; nil for neither.
        def sound_container(name)
          return container_track(name) if arrangement.tracks.key?(name)
          container?(name)
        end

        # The value of the last turn of knob +k+ queued for later (a launch
        # point, a new instrument's knobs landing with it), or nil.
        def queued_turn_value(k)
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| (x.kind == :turn || (x.kind == :restore && x.sound)) && x.knob.equal?(k) } }
          # (the edit COMPARE has aside, but for a turn made since)
          how, edit = k.put_aside
          return (edit if how == :hold) if how && !turned_since?(k, c)

          v = c&.sound ? c.sound.value : c&.entry&.data&.[](:value)
          v.is_a?(Numeric) ? v : nil
        end

        # The number the last turn queued for knob +k+ goes to, as [value,
        # time], or nil: where none waits, or it isn't to a plain number.
        def waiting_turn(k)
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| number_change?(x) && x.knob.equal?(k) } }
          v = c&.sound&.value
          v = c.entry.data[:value] if v.nil? && c&.kind == :turn
          v.is_a?(Numeric) ? [v.to_f, c.time] : nil
        end

        # True if +c+ (or nil) turned knob +k+ after COMPARE put its edit aside.
        def turned_since?(k, c)
          !c.nil? && k.cell.container.comparing.each_value.any? { |x| x.turns(k).any? { |t| t.equal?(c) } }
        end
        private :turned_since?

        # The turn a new sound queued for knob +k+, to land with it at its
        # bar (Container::Rerun#land, a new instrument's panel), as [value,
        # time, spec (nil for the knob's own)]; nil when the last turn queued isn't one, or none is.  Until
        # it lands the knob plays the sound before, so what a line typed
        # meanwhile builds on is this value (review of
        # knobs-exact-route-1: compared with the value playing, `track
        # :lead, L.inst.ladder_lead` twice in a bar turned its numbers early
        # and undo brought the older sound's back).
        #
        # With +undo: true+, only an undo's.
        def landing_turn(k, undo: false)
          # (an undo waiting for its bar counts too, of this very knob:
          # `undo` and two lines in one bar played the last with the undone
          # sound's envelope, review 3)
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| number_change?(x) && x.knob.equal?(k) } }
          return nil if undo && c&.kind != :restore
          l = c&.sound
          l && !l.value.nil? ? [l.value, c.time, l.spec] : nil
        end

        # From here to #stop_ahead (a track's new patch: its check, its
        # build, its command) the kinds and ranges it gives the knobs named
        # +names+, the ones there before it, are kept until they land with it:
        # while a block typed over acid waits for its bar, acid still plays, and
        # its `env/decay` takes seconds.  Returns the SpecsAhead.
        def start_ahead(names)
          Thread.current[:mb_sound_specs_ahead] =
            SpecsAhead.new(session: self, names: names.to_set, specs: {}.compare_by_identity, held: {}.compare_by_identity, outer: Thread.current[:mb_sound_specs_ahead])
        end

        # Ends +ahead+ (#start_ahead).
        def stop_ahead(ahead)
          Thread.current[:mb_sound_specs_ahead] = ahead.outer
        end

        # Gives knob +k+ +options+ (Knob#respec) in the sound being built:
        # now, or where that sound lands (#start_ahead).
        def respec_sound(k, **options)
          a = specs_ahead
          return k.respec(**options) unless a&.names&.include?(k.name)

          a.specs[k] = sound_spec(k).respec(**options)
          k
        end

        # Knob +k+'s Spec in the sound the lines so far made: the one being
        # built, else one waiting to land (#landing_turn), else its own.
        def sound_spec(k)
          specs_ahead&.specs&.[](k) || landing_turn(k)&.[](2) || k.spec
        end

        # Knob +k+ holds +value+ in the sound being built, in its Spec there: a
        # switch's choice in the new list (Container#rechoose).
        def hold_sound(k, value)
          a = specs_ahead
          a&.specs&.key?(k) ? a.held[k] = value : k.start_at(value)
        end

        # The number knob +k+ has in the sound the lines so far made (see
        # #sound_spec): held in the one being built, landing with one that
        # waits, else the one it was given last (while it still glides there it
        # looked like an edit by hand: a line typed again right after its last
        # landing said "the code changed it", and undo went to a number between).
        def sound_number(k)
          specs_ahead&.held&.[](k) || (k.put_aside ? nil : landing_turn(k)&.first) || k.given_value
        end

        # The SpecsAhead of the patch building on this thread for this
        # Session, or nil.
        def specs_ahead
          a = Thread.current[:mb_sound_specs_ahead]
          a if a && a.session.equal?(self)
        end
        private :specs_ahead

        # Lands the Specs of #start_ahead that no turn took, at +time+: the
        # knob keeps the number it has.
        def land_specs(time = nil, after: nil)
          specs = specs_ahead&.specs or return
          specs.keys.each { |k| turn_with_sound(k, sound_number(k), time, after: after) if specs.key?(k) }
        end

        # Turns knob +k+ to +value+ (a number in the new sound's unit) as
        # part of a new sound, landing at whole note +time+: with its last
        # turn like this if one is waiting and none is given, else now (at
        # once, no glide, while nothing plays).  Its Spec in that sound
        # (#sound_spec) lands with it.  +after+ is the queued Change that
        # starts the sound's graph: a warm-up may hold it past its bar, and
        # its numbers wait for it.
        def turn_with_sound(k, value, time = nil, after: nil)
          spec = sound_spec(k)
          spec = nil if spec.equal?(k.spec)
          specs_ahead&.then { |a| a.specs.delete(k); a.held.delete(k) }
          time ||= landing_turn(k)&.[](1)
          time = time ? time.to_r : launch_time(LaunchPoint::NONE, [], default: nil)
          smooth = time.nil? && idle? ? 0 : nil
          c = knob_change(k, time, { value: value }, follows: after) { |kn, frame, t|
            kn.land_spec(spec) if spec
            apply_turn(kn, value, frame, t, over: nil, curve: nil, smooth: smooth)
          }
          c.sound = Landing.new(knob: k, value: value, spec: spec)
          c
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
          s = path_ending(s).to_s if knob_named(s.rpartition('/').first.to_sym).nil? && path_ending(s)
          knob_path, cname = s.rpartition('/').values_at(0, 2)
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

        # Every live cable as it will be once the changes queued have
        # landed, as [knob, cable, muted], in the order of the knobs and of
        # the wiring: what a saved set keeps, as it keeps the value a queued
        # turn lands at.  With +by+ (whole notes), once those until then have.
        def cables_to_come(by: nil)
          @render_lock.synchronize {
            lists = {}.compare_by_identity
            knobs.each_value { |k| lists[k] = k.cables.map { |c| [c, c.muted?] } }
            @changes.each do |c|
              next unless cable_change?(c) && (list = lists[c.knob]) && (by.nil? || (c.time && c.time <= by))

              name = c.entry.data[:cable].to_sym
              # (an `unwire` or `mute` is about one cable, not whatever has
              # its name by then)
              case c.kind
              when :wire_param then list << [c.cable, c.cable.muted?] unless c.cable.nil?
              when :unwire_param then list.reject! { |cb, _| cb.equal?(c.target&.first) }
              when :cable_on then list.map! { |cb, m| cb.equal?(c.target&.first) ? c.target : [cb, m] }
              when :restore
                list.reject! { |cb, _| cb.name == name }
                next if c.target.nil?

                at = list.index { |cb, _| cb.wired && c.target[0].wired && cb.wired > c.target[0].wired } || list.length
                list.insert(at, c.target)
              end
            end
            lists.flat_map { |k, list| list.map { |cb, muted| [k, cb, muted] } }
          }
        end

        # When (whole notes) the next change of the line running lands, given at
        # +time+ or for now (nil): in a take's replay, where it did as it was
        # recorded, which may be a little ahead.
        def landing_by(time)
          return time.to_r if time

          c = Session.context
          at = c.forced.first if c&.perform_session.equal?(self) && c.forced
          (at.is_a?(Array) ? at[0] : at) || now
        end
        private :landing_by

        # True where +time+ is that of a line typed for now: nil, or as a take
        # replays it, the line's own time.
        def for_now?(time)
          time.nil? || (time <= now && !!(c = Session.context)&.forced && c.perform_session.equal?(self))
        end
        private :for_now?

        # The cable knob +k+ has as +cname+ once the changes until +by+ have
        # landed, or nil.
        def cable_to_come(k, cname, by)
          by && cables_to_come(by: by).find { |kn, cb, _| kn.equal?(k) && cb.name == cname.to_sym }&.at(1)
        end
        private :cable_to_come

        # Raises if +path+ names a parameter rather than one of its cables
        # (see #cable_at).
        def not_a_cable!(path)
          name = Container.normal(path).to_sym
          k = knob_named(name) || begin
            param_knob(name)
          rescue ArgumentError
            nil
          end
          return unless k

          raise ArgumentError, "#{k.name.inspect} is a parameter, not a cable; #{k.cables.empty? ? 'it has no cables' : "its cables: #{cable_list(k)} (name one: unwire #{Name.join(k.name, k.cables.first.name).inspect})"}"
        end

        # The cables of knob +k+ by path, for a message ("none" if none).
        def cable_list(k)
          k.cables.empty? ? 'none' : k.cables.map { |x| Name.join(k.name, x.name).inspect }.join(', ')
        end
        private :not_a_cable!, :cable_list

        # Where knob +k+ ends up as Knob#state_at gives it: [:hold, value]
        # (#edit_value), or [:follow, Follow] for one following a node, which
        # COMPARE kept as the number it had just then, and lost.
        def edit_state(k)
          st = k.state_at(Float::INFINITY)
          st[0] == :follow && queued_turn_value(k).nil? ? st : [:hold, edit_value(k)]
        end

        private

        # The value knob +k+ ends up at: a turn queued for later (a launch
        # point, a kit tune's rebuild at the bar), else what lands on its
        # next frame, else its value (ux-test of live knobs M1b, bug 7:
        # COMPARE and REVERT didn't see a turn that hadn't reached the
        # audio yet).
        def edit_value(k)
          v = queued_turn_value(k)
          return v unless v.nil?
          q = k.queued_state
          q[0] == :hold && q[1].is_a?(Numeric) ? q[1] : k.latest_value
        end

        # True if knob +k+ (a cell) is or will be away from its definition.
        def edit?(k)
          return true if k.edited?
          return false unless k.cell

          # (one about to follow a node is where it was until it does)
          k.queued_state[0] == :follow || !same_number?(k.cell.defined, edit_value(k))
        end

        # Puts knob +k+ at +state+ (#edit_state's) for COMPARE or REVERT
        # (+why+): a build knob
        # (a kit's tune) rebuilds the tracks reading it, as a turn of it
        # does (setting the knob alone changed nothing heard); a turn
        # queued for later is replaced by one landing with it, so it can't
        # land over the compare.
        def set_edit(k, state, why, now: false)
          how, v = state
          if @arrangement&.build_knob?(k.name) && !(rebuilds = @arrangement.build_knob_tracks(k.name)).empty?
            return if same_number?(edit_value(k), v)
            return Internal.with_local(:mb_sound_comparing, why == :compare) { @arrangement.turn_build_knob(k, k.spec.clamp(v), rebuilds) }
          end
          queued = @render_lock.synchronize { @changes.reverse_each.find { |x| x.kind == :turn && x.knob.equal?(k) && x.time } } unless now
          time = queued&.time
          return knob_change(k, time, { why => true }) { |kn, f, _| kn.refollow(v, frame: f) } if how == :follow

          c = knob_change(k, time, { value: v, why => true }, follows: queued&.follows) { |kn, f, _| kn.set(v, frame: f) }
          # (in the place of a number landing with a new sound, it lands with
          # that sound: #landing_turn)
          c.sound = Landing.new(knob: k, value: v, spec: queued.sound.spec) if queued&.sound && c.is_a?(Changes::Change)
          c
        end

        # True if +c+ changes a live cable (#restore_cable_change's too).
        def cable_change?(c)
          CABLE_KINDS.include?(c.kind) || (c.kind == :restore && !c.entry&.data&.[](:cable).nil?)
        end

        # True if +c+ changes what a knob is at, a turn or an undo of one: the undo
        # of a cable is a knob's change too, for where it lands (#knob_step?),
        # but its number stays.
        def number_change?(c) = knob_change?(c) && !cable_change?(c)

        def cable_undo_subject(c)
          cable_change?(c) ? CableSubject.new(c.knob, c.entry.data[:cable].to_sym) : nil
        end

        def cable_snapshot(subject)
          subject.knob.cable_state(subject.cable)
        end

        # Puts the cable back to before +original+ at +time+.  Undos of it
        # that still wait for their bar take back newer lines: they land
        # before this one, brought forward to its time.  Those that waited as
        # +original+'s line was typed take back older ones: once one of them
        # has landed, the cable goes where that one was to put it.  One that a
        # line typed since has unwired stays out.
        def restore_cable_change(subject, original, time)
          k = subject.knob
          waiting_restores(subject).each { |w| again_at(w, time) if w.seq > original.seq && (time.nil? || w.time > time) }
          state = original.before
          back = state&.first
          back = nil unless back&.member? && !back.attached?
          back&.prepare!(locked: method(:with_render_lock), again: true) # (not on the render thread)
          c = change(:restore, Name.join(k.name, subject.cable), time, data: { knob: true, cable: subject.cable }, undoes: original.seq, knob: k) { |_t|
            left = (original.through || original).after&.first
            last = original.under&.map { |w| current_issue(w) }&.select(&:lands)&.last
            to = last ? last.target : state
            back&.cancel! if to.nil?
            next back&.cancel! if last.nil? && left && to && !k.cable(subject.cable).equal?(left)

            k.restore_cable(subject.cable, to, now: left, compared: !to.nil? && compared_cable?(to.first))
          }
          if c.is_a?(Changes::Change)
            c.cable = back
            c.target = state
          end
          c
        rescue StandardError
          back&.cancel!
          raise
        end

        # The undos of cable +subject+ that wait for their bar, soonest first.
        def waiting_restores(subject)
          @render_lock.synchronize { @changes.select { |c| c.kind == :restore && cable_change?(c) && cable_undo_subject(c) == subject } }
        end

        # Queues waiting change +c+ again, at +time+, behind what waits for it.
        def again_at(c, time)
          cancel_changes(c)
          reissue_change(c, time)
        end

        # True if knob +k+ has a cable named +cname+, or will have at +at+ (whole
        # notes; nil for a line typed for a later bar).  With +beside+, also if
        # one waits for its bar after that (its `wire`, or an undo that brings it
        # back): a new one is named beside it.  A set's line takes the name that
        # is free as it lands.
        def cable_named?(k, cname, at, beside: true)
          return true unless (at ? cable_to_come(k, cname, at) : k.cable(cname)).nil?
          return false unless beside

          subject = CableSubject.new(k, cname.to_sym)
          @render_lock.synchronize {
            @changes.any? { |c| %i[wire_param restore].include?(c.kind) && cable_change?(c) && cable_undo_subject(c) == subject && !(at && c.time && c.time <= at) }
          }
        end

        # True while COMPARE has cable +cb+ switched off.
        def compared_cable?(cb)
          (containers.values | @walked_sounds).any? { |c| c.comparing.each_value.any? { |x| x.cables.include?(cb) } }
        end

        def same_number?(a, b)
          return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
          (a - b).abs <= 1e-9 * [a.abs, b.abs, 1.0].max
        end
      end
    end
  end
end
