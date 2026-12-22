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

        # The numbers a new sound shares with the one playing as they are now
        # ({ knob => number }), of track +name+: one change (#start_numbers)
        # whose undo subject this is.
        NumbersSubject = Data.define(:name, :numbers) do
          include MB::Sound::OneLinePrint
          def inspect = ":\"#{name}/*\""
          alias_method :to_s, :inspect
        end
        Undo.subject NumbersSubject, snapshot: :numbers_snapshot, restore: :restore_numbers_change
        Undo.claim :numbers_undo_subject, order: 38

        # What a track's new patch gives knobs its sound has already: their Specs
        # (+specs+: { knob => Spec }; the knobs named +names+ in +session+):
        # kept here while the patch builds and until its turns are queued
        # (#start_ahead), so the sound playing keeps its own.  +held+ ({ knob
        # => number }) is what a switch holds in the new sound's list
        # (#hold_sound).  +other+ is true for another instrument than the one
        # before.  +outer+ is the one it stands in for on its thread, or nil.
        SpecsAhead = Data.define(:session, :names, :specs, :held, :other, :outer)

        # True for a queued change that lands with a new sound (a number and its
        # Spec, the numbers it holds, a cable that leaves), not an undo's.
        def landing?(c) = c.kind == :turn ? !c.sound.nil? : c.kind == :drop_cable || c.kind == :numbers

        # What waits to land with a sound of the track that +c+ starts, but has
        # no start to follow, follows +c+: the rebuild it followed was
        # superseded or cancelled (two edits within a beat in sound design ended
        # at the first one's number), or it waited for a stop later than +c+.
        def lead_landings(c)
          list = @changes.select { |x|
            next false unless landing?(x) && !x.equal?(c) && landing_owner(x) == c.subject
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

        # The track whose sound landing +c+ belongs to.
        def landing_owner(c) = c.kind == :numbers ? c.subject.name : Name[c.knob.name].owner
        private :landing_owner

        # The kinds of change, besides turns, that change a sound's numbers and
        # cables and no graph.
        SOUND_KINDS = %i[drop_cable numbers unwire_param].freeze

        # Undo subject of a live cable that leaves +knob+ with its sound
        # (#drop_cables), by its path: its state there before and after.
        CableSubject = Data.define(:path, :knob)
        Undo.subject CableSubject, snapshot: :cable_snapshot, restore: :restore_cable_change
        Undo.claim :cable_undo_subject, order: 39 # (its undo counts as a knob's: before Knobs' claim)

        # What COMPARE flipped for one scope: the edited knobs' live values
        # and the live cables it switched off.
        Compared = Struct.new(:live, :cables, keyword_init: true)

        # The knob a parameter path names (:"lead/filter/drive",
        # :"lead/cutoff", :"wah/lp4[0]/resonance", a short alias like
        # :"lead/reso"), or raises ArgumentError naming the paths nearby.
        def param_knob(path)
          return path if path.is_a?(GraphNode::Knob)
          raise ArgumentError, "a parameter path is a Symbol like :\"lead/cutoff\" (got #{path.inspect})" unless path.is_a?(Symbol) || path.is_a?(String)

          name = Container.normal(path).to_sym
          k = knob_named(name)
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
          c = sound_container(owner.to_sym) or raise ArgumentError, "#{owner.to_sym.inspect} is no track or named player (compare, revert, and update! take a track: compare :lead)#{GraphIO.suggest(owner.to_sym, arrangement.tracks.keys + containers.keys)}"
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

            live = edits.to_h { |k| [k, edit_value(k)] }
            edits.each { |k| set_edit(k, k.cell.defined, :compare) }
            change(:compare, key, nil, data: { cables: cables.map { |cb| cb.name } }) { |_t| cables.each { |cb| cb.on = false } } unless cables.empty?
            c.comparing[key] = Compared.new(live: live, cables: cables)
            parts = []
            parts << "#{edits.length} #{edits.length == 1 ? 'edit' : 'edits'} at the definition" unless edits.empty?
            parts << "#{cables.length} live #{cables.length == 1 ? 'cable' : 'cables'} off" unless cables.empty?
            "compare #{key.inspect}: #{parts.join(', ')} (compare #{key.inspect} again returns)"
          else
            c.comparing.delete(key)
            state.live.each { |k, v| set_edit(k, v, :compare) }
            # (a cable muted while compared stays muted: the last command wins)
            change(:compare, key, nil, data: { cables: state.cables.map(&:name) }) { |_t| state.cables.each { |cb| cb.on = true unless cb.muted? } } unless state.cables.empty?
            "compare #{key.inspect}: back to your edits"
          end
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
          command("revert #{names.map(&:inspect).join(', ')}") {
            names.each do |name|
              c, knobs = sound_scope(name)
              c.comparing.clear
              knobs.each do |k|
                if edit?(k)
                  set_edit(k, k.cell.defined, :revert)
                  turned << k.name
                end
                live = k.cables.reject(&:defined)
                next if live.empty?

                before = k.cables_state
                change(:unwire_param, k.name, nil, data: { cables: live.map(&:name) }) { |_t| live.each { |cb| k.remove_cable(cb.name) } }
                note_undo_extra(k, before, k.cables_state.reject { |cb, _, _| live.include?(cb) })
                drop_knobs(cable_amounts(live))
                removed.concat(live.map { |cb| Name.join(k.name, cb.name) })
              end
            end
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
          written = []
          following = []
          command("update! #{name.inspect}") {
            values.each { |p, v| turn(Name.join(Container.normal(name), p), v) }
            c.comparing.clear
            before = c.undo_state
            knobs = sound_scope(name)[1] unless values.empty?
            knobs.each do |k|
              q = k.queued_state # (a value just turned lands on the next frame: where it ends up)
              # (a knob following a node keeps its definition: a sample of
              # the follow is no value to write; the follow prints and saves
              # as its turn line; knobs fixes 2, his note 14)
              next following << k.name if q[0] == :follow
              v = q[0] == :hold ? q[1] : k.latest_value
              written << k.name unless same_number?(k.cell.defined, v) && k.cables.all?(&:defined)
              k.cell.defined = v
              k.cables.each { |cb| cb.defined = true }
            end
            note_undo_extra(c, before, c.undo_state)
          }
          kept = following.empty? ? '' : "; #{following.map(&:inspect).join(', ')} #{following.length == 1 ? 'follows' : 'follow'} a node, kept as a turn line (its definition stays)"
          return "update! #{name.inspect}: nothing new (it plays as defined)#{kept}" if written.empty?
          "update! #{name.inspect}: #{written.length} #{written.length == 1 ? 'parameter' : 'parameters'} written into the definition#{kept}"
        end


        # A live cable (see GraphNode::Knob::Cable): +source+ moves
        # parameter +path+ around its knob by +amount+, the units picking
        # the curve (+curve:+ overrides), from the next block, without a
        # re-plan.  One undo step.  +start_time+ (whole notes; a scheduled
        # block's time) lands it then.  Returns the cable's path.
        def wire_param(path, source, amount, curve: nil, start_time: nil)
          if (copies = unison_copies(path))
            return wire_copies(path, copies, source, amount, curve: curve, start_time: start_time)
          end
          return wire_member(path, source, amount, curve: curve, start_time: start_time) if source.is_a?(Symbol)

          # (by its ends, `lfo.at(400.hz..1600.hz)`: the knob goes to the
          # range's center and the cable's amount is half its span, as in
          # code; ux-test of live knobs M1a)
          ends = GraphNode.climb_tee_tree(source) if amount.nil? && source.respond_to?(:sample)
          if ends.is_a?(GraphNode::MapNode) && ends.spelling == :at && ends.base.is_a?(Numeric) && ends.amount.is_a?(Numeric)
            center = ends.base
            source = ends.source
            amount = ends.curve == :pitch ? ends.amount.oct : ends.amount
          end
          raise ArgumentError, "wire #{path.inspect}: give the source (a graph node: an LFO, an envelope) and an amount (wire #{path.inspect}, 0.3.hz.lfo, 1.oct), " \
                               "or its ends (wire #{path.inspect}, 0.3.hz.lfo.at(400.hz..1600.hz))" unless source.respond_to?(:sample) && !amount.nil?

          k = param_knob(path)
          curve = GraphNode::MapNode.curve_of(amount, curve)
          amt = GraphNode::MapNode.operand(amount, 'amount')
          raise ArgumentError, "wire #{path.inspect}: the amount is a number or a unit value for now (got a node)" unless amt.is_a?(Numeric)

          word = Container.source_word(source)
          n = 0
          n += 1 while k.cable(n == 0 ? word : "#{word}[#{n}]")
          cname = n == 0 ? word : "#{word}[#{n}]"
          had = knob_named(Name.join(k.name, "#{cname}.amount"))
          amount_knob, param = cable_amount_knob(k, cname, amt, curve)
          src = source
          if source.respond_to?(:sample_rate) && source.sample_rate.to_f != k.sample_rate
            src = source.resample(k.sample_rate) rescue source
          end
          cable = GraphNode::Knob::Cable.new(name: cname, source: src, amount: amount_knob || amt, curve: curve)
          command("wire #{path.inspect}") {
            knob_change(k, start_time, { value: center }) { |kn, f, _| kn.set(center, frame: f) } if center
            note_made_knobs([amount_knob.name]) if amount_knob && !had
            land_cable(k, cable, start_time, { cable: cname, amount: amt, curve: curve }, kept: amount_knob, param: param)
          }
          Name.join(k.name, cname)
        end

        # A live member-to-member cable (live knobs M4; see
        # GraphNode::Knob::MemberCable): per-note source +word+ (:velocity,
        # :keytrack, :aftertouch) of each voice moves parameter +path+
        # around its knob by +amount+ in that voice, one map node per lane,
        # the units picking the curve (+curve:+ overrides).  The lanes'
        # nodes are built here, off the render thread; they land in the
        # next span, fading in over it, with no re-plan on the render
        # thread.  One undo step; +start_time+ as #wire_param's.  Returns
        # the cable's path.
        def wire_member(path, word, amount, curve: nil, start_time: nil)
          sources = GraphNode::Knob::MemberCable::SOURCES
          unless sources.key?(word)
            raise ArgumentError, "wire #{path.inspect}: #{word.inspect} isn't a per-note source (#{sources.keys.map(&:inspect).join(', ')}); " \
                                 "a graph node moves every voice alike (wire #{path.inspect}, 0.3.hz.lfo, 1.oct)"
          end
          raise ArgumentError, "wire #{path.inspect}, #{word.inspect}: give an amount (wire #{path.inspect}, #{word.inspect}, 1.oct)" if amount.nil?

          k = param_knob(path)
          curve = GraphNode::MapNode.curve_of(amount, curve)
          amt = GraphNode::MapNode.operand(amount, 'amount')
          raise ArgumentError, "wire #{path.inspect}: the amount is a number or a unit value for now (got a node)" unless amt.is_a?(Numeric)

          n = 0
          n += 1 while k.cable(n == 0 ? word : "#{word}[#{n}]")
          cname = n == 0 ? word.to_s : "#{word}[#{n}]"
          had = knob_named(Name.join(k.name, "#{cname}.amount"))
          amount_knob, param = cable_amount_knob(k, cname, amt, curve)
          cable = GraphNode::Knob::MemberCable.new(knob: k, name: cname, word: word, amount: amount_knob, curve: curve, lanes: member_lanes(k), builds: cable_builds(k))
          if cable.prepare!(locked: method(:with_render_lock)) == 0
            forget_knobs([amount_knob.name]) if amount_knob && !had
            raise ArgumentError, "wire #{path.inspect}, #{word.inspect}: no voice reads #{path.inspect} directly (a per-note source patches into a track's voices)"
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
        # it already; see #land_cable)].
        def cable_amount_knob(k, cname, amt, curve)
          aname = Name.join(k.name, "#{cname}.amount")
          m = [8.0, amt.abs].max
          decl = curve == :linear ? MB::Sound::Param.value_range(:amount, amt)[0] : (-m..m).at(amt)
          param = MB::Sound::Param.declare(aname, decl, unit: { pitch: 'oct', db: 'dB' }[curve])
          kept = knob_named(aname)
          kept && !kept.implicit ? [kept, param] : [knob(aname, nil, param: param), nil]
        end

        # The amount knob an earlier cable left, as the undo of a `wire` line
        # sees it (#note_undo_extra; states are [declaration, KnobState]):
        # back at its old amount and range as the old cable comes back, not
        # at the next bar as an undone turn would be.
        KeptAmount = Struct.new(:restore) do
          def restore_undo_state(state) = restore.call(*state)
        end

        # Queues the change that adds +cable+ to knob +k+, in the command
        # of a `wire` line.  Where an earlier cable of this name left its
        # amount knob (+kept+: one unwired at a later bar, #unwire_param), that takes the
        # new amount's declaration (+param+), and its value as the cable
        # lands: before, `wire path, :velocity, 0.7.oct`, `unwire`, and `wire path,
        # :velocity, 0.9.oct` played 0.7.
        def land_cable(k, cable, start_time, data, kept: nil, param: nil)
          before = k.cables_state
          amount = data[:amount]
          if param
            mode, value = kept.state_at(@frame)
            restore = ->(decl, state) {
              kept.respec(param: decl) # (first: the value is limited to its range)
              restore_knob(kept.name, state, kept)
            }
            note_undo_extra(KeptAmount.new(restore), [kept.spec.param, Knobs::KnobState.new(mode: mode, value: value)], [param, Knobs::KnobState.new(mode: :hold, value: amount)])
            # (now, not at the landing: a `turn` of it after this line, in
            # one at_bar block, is checked against it)
            kept.respec(param: param)
          end
          c = change(:wire_param, k.name, start_time, data: data) { |_t|
            k.add_cable(cable) # (first: refused, it leaves the amount alone)
            kept.set(amount, frame: @landing_frame || @frame, smooth: 0) if param # (from its first sample, as a new cable's)
          }
          c.cable = cable if c.is_a?(Changes::Change)
          # (the state before and this cable: the change may have added it
          # already, and redo! put it back twice; knobs fixes 3)
          note_undo_extra(k, before, before + [[cable, true, false, false]])
        end

        # The live cables of track +name+ leave with its sound, landing at
        # +time+, +after+ a Change (#turn_with_sound) (his answer, 2026-12-21: another instrument drops them, as it
        # does the knobs' values; `undo` brings both back): one change a
        # cable, in the running command.  One on a knob the command took out
        # (#drop_knobs) goes, and comes back, on it.  A `wire` line that waits
        # for that bar or a later one is canceled with it; one that lands
        # before leaves with the others.
        def drop_cables(name, time = nil, after: nil)
          waiting_wires(name).each do |k, cb, c|
            if time && c.time < time
              change(:drop_cable, Name.join(k.name, cb.name), time, data: { cable: true }, follows: after, knob: k) { |_t| k.set_aside_cable(cb) }
            else
              with_render_lock {
                c.knob = k # (undone, landed, and redone, it leaves again: #cable_undo_subject)
                cancel_changes(c)
                note_command_cancel(c)
              }
            end
          end
          track_cables(name).each do |k, cb|
            next if cable_leaving?(k, cb)
            change(:drop_cable, Name.join(k.name, cb.name), time, data: { cable: true }, follows: after, knob: k) { |_t| k.set_aside_cable(cb) }
          end
        end

        # [[knob, cable], ...] of the live cables on the knobs named under
        # track +name+.
        def track_cables(name)
          prefix = "#{name}/"
          knobs.each_value.flat_map { |k| k.cables.empty? || !k.name.to_s.start_with?(prefix) ? [] : k.cables.map { |cb| [k, cb] } }
        end

        # [[knob, cable, change], ...] of the `wire` lines on the knobs named
        # under track +name+ that wait for their bar.
        def waiting_wires(name)
          prefix = "#{name}/"
          list = with_render_lock { @changes.select { |c| c.kind == :wire_param && c.cable && c.subject.to_s.start_with?(prefix) } }
          list.filter_map { |c| (k = knob_named(c.subject)) && [k, c.cable, c] }
        end

        # True while live cable +cb+ on knob +k+ waits to leave with its sound
        # (#drop_cables).
        def cable_leaving?(k, cb)
          path = Name.join(k.name, cb.name)
          @render_lock.synchronize { @changes.any? { |c| c.kind == :drop_cable && c.knob.equal?(k) && c.subject == path } }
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
          waiting = knobs.each_value.flat_map { |k| k.name.to_s.start_with?(prefix) ? k.waiting_cables : [] }
          list = (track_cables(name).map(&:last) + waiting).uniq(&:__id__).select(&:member?)
          return if list.empty?

          held = held_synths
          with_render_lock { list.each { |cb| cb.keep_lanes { |l| l.synth.nil? || held.key?(l.synth) } } }
        end

        # The Synths of the graphs that play on or wait to ({ synth => true }),
        # and with +kept+ those that ring out, or that undo or redo may bring
        # back.
        def held_synths(kept: true)
          graphs = with_render_lock {
            @mutex.synchronize { @players.values.select { |p| kept || p.current? } + @stopped.values }.map(&:input) + @changes.map(&:graph)
          }
          # (the steps' own lists: #undo_inputs is as of the last step, before
          # the graph it replaced had left)
          graphs += held_inputs(undo_steps + redo_steps) if kept
          found = {}.compare_by_identity
          graphs.compact.uniq(&:__id__).each do |g|
            next unless g.respond_to?(:nodes)
            graph_nodes(g.nodes).each { |n| found[n] = true if n.is_a?(MB::Sound::Synth) }
          end
          found
        end
        private :held_synths

        # The lanes a member cable on knob +k+ wires (see
        # GraphNode::Knob::MemberCable#prepare!): a callable returning
        # [node, parameter name, the lane's note stream, its sample rate,
        # the Synth] for every declared parameter of a voice of +k+'s container that
        # reads +k+, or did before the member cables already on +k+ (each
        # new one finds its place inside them: MemberCable#place), in a graph
        # that plays or may again (#held_synths: an undo that waits for its
        # bar names no graph, and the voices it brings back moved nothing; for a
        # track not started yet, in the build that shows it,
        # Arrangement#idle_graph: its first real build is wired as it builds).
        def member_lanes(k)
          owner = k.name.to_s.split('/', 2).first.to_sym
          ->() {
            c = sound_container(owner)
            next [] unless c

            out = []
            held = held_synths
            synths = c.synths.select { |syn| held.key?(syn) }
            if synths.empty? && (g = @arrangement&.idle_graph(owner))
              shown = graph_nodes(Array(g.respond_to?(:outputs) && !g.respond_to?(:sample) ? g.outputs : g)).to_h { |n| [n.__id__, true] }
              synths = c.synths.select { |syn| shown.key?(syn.__id__) }
            end
            synths.each do |syn|
              graphs = syn.lane_graphs or next
              graphs.each_with_index do |g, idx|
                g.each do |node|
                  # (a voice built with cables on: their map nodes read the
                  # knob for them, the voice's own parameter is a root below)
                  next if !node.is_a?(GraphNode::Declared) || (node.is_a?(GraphNode::MapNode) && node.live_cable)
                  next unless syn.reads?(idx, node)

                  node.declared.each do |pname, d|
                    next if d.option? || !d.writer
                    next unless reads_knob?(node.declared_value(pname), k)

                    out << [node, pname, syn.lanes[idx], syn.sample_rate, syn]
                  end
                end
              end
            end
            k.cables.each { |cb| cb.member? && cb.lanes.each { |l| out << [*l.root, l.stream, l.rate, l.synth] } }
            out.uniq { |node, pname, *_| [node.__id__, pname] }
          }
        end

        # True for a value that is knob +k+'s reader, or a live cable's map node
        # around it: one of a cable set aside with its sound is still in the
        # voices an undo brings back (#drop_cables), and in no list of +k+'s.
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
          owner = k.name.to_s.split('/', 2).first.to_sym
          -> { sound_container(owner)&.synths&.map(&:__id__) || [] }
        end

        # Takes the live cable at +path+ (:"lead/cutoff/lfo") out: one undo
        # step; +start_time+ as #wire_param's.  Returns its path, or raises
        # naming the cables there are.
        def unwire_param(path, start_time: nil)
          if (cables = copies_cables(path))
            return command("unwire #{path.inspect}") { cables.map { |c| unwire_param(c, start_time: start_time) } }
          end
          k, cb, cname = cable_at(path)
          command("unwire #{path.inspect}") {
            before = k.cables_state
            change(:unwire_param, k.name, start_time, data: { cable: cname }) { |_t| k.remove_cable(cname) }
            note_undo_extra(k, before, before.reject { |c, _, _| c.equal?(cb) })
            # (one that plays on until a later bar keeps its amount's knob)
            drop_knobs(cable_amounts([cb])) unless start_time && start_time > now
          }
          Name.join(k.name, cname)
        end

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
          k, cb, cname = cable_at(path)
          word = on ? 'unmute' : 'mute'
          full = Name.join(k.name, cname)
          return "#{word} #{full.inspect}: #{on ? 'on' : 'muted'} already (amount #{cb.amount_text})" if cb.muted? == !on

          time = start_time ? start_time.to_r : (at ? launch_time(at, [], default: nil) : nil)
          command("#{word} #{full.inspect}") {
            before = k.cables_state
            change(:cable_on, k.name, time, data: { cable: cb.name, on: !!on }) { |_t| cb.muted = !on }
            note_undo_extra(k, before, before.map { |c, o, d, m| c.equal?(cb) ? [c, !!on, d, !on] : [c, o, d, m] })
          }
          "#{word} #{full.inspect}: #{on ? 'on' : 'off'}, amount #{cb.amount_text}#{on ? '' : ' kept'}"
        end

        # True if +name+ names a live cable's path rather than a track or
        # player (what `unwire`, `mute`, and `unmute` route to the cable):
        # a Symbol with a slash that is no track's name, with two slashes
        # or more (:"lead/cutoff/lfo", :"lead/lp4/cutoff/lfo"), or naming
        # a cable of a knob (:"pad/lfo" on a Session knob :pad).
        def cable_path?(name)
          return false unless name.is_a?(Symbol) && name.to_s.include?('/') && !arrangement.tracks.key?(name)

          base, _, leaf = name.to_s.rpartition('/')
          name.to_s.count('/') >= 2 || !!knob_named(base.to_sym)&.cable(leaf)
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
          v = c&.sound ? c.sound.value : c&.entry&.data&.[](:value)
          v.is_a?(Numeric) ? v : waiting_number(k)&.first
        end

        # [number, time] of knob +k+ in a #start_numbers that waits, or nil.
        def waiting_number(k)
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| x.subject.is_a?(NumbersSubject) && x.subject.numbers.key?(k) } }
          c && [c.subject.numbers[k], c.time]
        end
        private :waiting_number

        # The number the last turn queued for knob +k+ goes to, as [value,
        # time], or nil: where none waits, or it isn't to a plain number.
        def waiting_turn(k)
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| knob_change?(x) && x.knob.equal?(k) && !x.entry.data[:cable] } }
          v = c&.sound&.value
          v = c.entry.data[:value] if v.nil? && c&.kind == :turn
          v.is_a?(Numeric) ? [v.to_f, c.time] : nil
        end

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
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| knob_change?(x) && x.knob.equal?(k) && !x.entry.data[:cable] } }
          return nil if undo && c&.kind != :restore
          l = c&.sound
          return waiting_number(k) if c.nil? && !undo
          l && !l.value.nil? ? [l.value, c.time, l.spec] : nil
        end

        # From here to #stop_ahead (a track's new patch: its check, its
        # build, its command) the kinds and ranges it gives the knobs named
        # +names+, the ones there before it, are kept until they land with it:
        # while house_bass waits for its bar, acid still plays, and its
        # `env/decay` takes seconds.  +other+ says that it is another
        # instrument (#another_instrument?).  Returns the SpecsAhead.
        def start_ahead(names, other: false)
          Thread.current[:mb_sound_specs_ahead] =
            SpecsAhead.new(session: self, names: names.to_set, specs: {}.compare_by_identity, held: {}.compare_by_identity, other: other, outer: Thread.current[:mb_sound_specs_ahead])
        end

        # Ends +ahead+ (#start_ahead).
        def stop_ahead(ahead)
          Thread.current[:mb_sound_specs_ahead] = ahead.outer
        end

        # True while another instrument than the track's last one builds.
        def another_instrument? = !!specs_ahead&.other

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
        # waits, else its latest.
        def sound_number(k)
          specs_ahead&.held&.[](k) || landing_turn(k)&.first || k.latest_value
        end

        # The SpecsAhead of the patch building on this thread for this
        # Session, or nil.
        def specs_ahead
          a = Thread.current[:mb_sound_specs_ahead]
          a if a && a.session.equal?(self)
        end
        private :specs_ahead

        # Holds +numbers+ ({ knob => number }), which a new sound of track
        # +name+ shares with the one playing as they are now, from its landing
        # at +time+: a hand may turn one before the bar (his answer,
        # 2026-12-21: that is the sound heard's).  One change for all of
        # them, in the running command.
        def start_numbers(name, numbers, time, after: nil)
          return if numbers.empty? || time.nil?

          change(:numbers, NumbersSubject.new(name: name, numbers: numbers.dup.compare_by_identity.freeze), time, data: { count: numbers.length }, follows: after) { |_t|
            frame = @landing_frame || @frame
            numbers.each { |k, v| k.set(v, frame: frame) unless k.mode == :hold && k.queued_state == [:hold, v] }
          }
        end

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
        def cable_at(path)
          s = Container.normal(path).to_s
          s = path_ending(s).to_s if knob_named(s.rpartition('/').first.to_sym).nil? && path_ending(s)
          knob_path, cname = s.rpartition('/').values_at(0, 2)
          k = begin
            param_knob(knob_path.to_sym)
          rescue ArgumentError
            not_a_cable!(path)
            raise
          end
          unless (cb = k.cable(cname))
            not_a_cable!(path)
            raise ArgumentError, "no cable #{path.inspect} (#{k.name.inspect} has #{cable_list(k)})"
          end
          [k, cb, cname]
        end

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

        private

        # (see NumbersSubject)
        def numbers_undo_subject(c) = (c.subject if c.subject.is_a?(NumbersSubject))

        # { knob => KnobState } of a #start_numbers around its landing.
        def numbers_snapshot(subject)
          frame = @landing_frame || @frame
          subject.numbers.to_h { |k, _| [k, Knobs::KnobState.new(**%i[mode value].zip(k.state_at(frame)).to_h)] }.compare_by_identity
        end

        # Puts the knobs back to before +original+ at +time+.
        def restore_numbers_change(subject, original, time)
          subject = subject.with(numbers: original.before.transform_values(&:value).compare_by_identity.freeze) if original.before
          change(:restore, subject, time, data: { knob: true }, undoes: original.seq) { |_t| original.before&.each { |k, state| restore_knob(k.name, state, k) } }
        end

        # (see CableSubject)
        def cable_undo_subject(c)
          return CableSubject.new(Name.join(c.knob.name, c.cable.name), c.knob) if cable_with_sound?(c)
          c.kind == :drop_cable || (c.kind == :restore && c.entry&.data&.[](:cable)) ? CableSubject.new(c.subject, c.knob) : nil
        end

        # True for a `wire` line that another instrument canceled, or that an
        # undo of it issued again (#drop_cables).
        def cable_with_sound?(c) = c.kind == :wire_param && !c.knob.nil?

        # The cable +subject+ names on its knob now, or nil.
        def riding(subject) = subject.knob.cable(subject.path.to_s.rpartition('/').last)

        # [cable, its state] around the change landing now, or nil without the
        # cable.
        def cable_snapshot(subject)
          (cb = riding(subject)) && [cb, subject.knob.cable_state(cb)]
        end

        # Puts the cable back as it was before +original+ at +time+: there,
        # or gone.
        def restore_cable_change(subject, original, time)
          cb, was = original.before
          k = subject.knob
          change(:restore, subject.path, time, data: { knob: true, cable: true }, undoes: original.seq, knob: k) { |_t|
            cb ? k.put_back_cable(cb, was) : (gone = riding(subject)) && k.set_aside_cable(gone)
          }
        end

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
          k.edited? || (k.cell && !same_number?(k.cell.defined, edit_value(k)))
        end

        # Sets knob +k+ to +v+ for COMPARE or REVERT (+why+): a build knob
        # (a kit's tune) rebuilds the tracks reading it, as a turn of it
        # does (setting the knob alone changed nothing heard); a turn
        # queued for later is replaced by one landing with it, so it can't
        # land over the compare.
        def set_edit(k, v, why)
          if @arrangement&.build_knob?(k.name) && !(rebuilds = @arrangement.build_knob_tracks(k.name)).empty?
            return if same_number?(edit_value(k), v)
            return @arrangement.turn_build_knob(k, k.spec.clamp(v), rebuilds)
          end
          queued = @render_lock.synchronize { @changes.reverse_each.find { |x| x.kind == :turn && x.subject == k.name && x.time } }
          time = queued&.time
          knob_change(k, time, { value: v, why => true }) { |kn, f, _| kn.set(v, frame: f) }
        end

        def same_number?(a, b)
          return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
          (a - b).abs <= 1e-9 * [a.abs, b.abs, 1.0].max
        end
      end
    end
  end
end
