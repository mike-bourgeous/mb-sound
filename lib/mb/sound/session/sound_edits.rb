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
          if c && rest && (e = c.entry(rest)) && e.knob
            return e.knob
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
          # (one change a knob in its place, the rest after them: a take saved
          # when one change took a knob's cables all out has those landings)
          leave = ->(k, cb) { change(:unwire_param, k.name, nil, data: { cable: cb.name }, knob: k) { |_t| k.remove_cable(cb.name) } }
          more = []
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

                live.each_with_index { |cb, i| (i == 0 ? leave.(k, cb) : more << [k, cb]) }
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
        #
        # +keep+ is called with the name of the amount's knob, if that is
        # there already: true keeps its declaration, its range and
        # controller, and only sets its value (a set document's `wire` line
        # whose amount has a `knob` line of its own).  With +loaded+ (a set's
        # line) its name is the first that is free as it lands, after what was
        # queued before it (#unwire_all).
        def wire_param(path, source, amount, curve: nil, start_time: nil, keep: nil, loaded: false)
          return wire_member(path, source, amount, curve: curve, start_time: start_time, keep: keep, loaded: loaded) if source.is_a?(Symbol)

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

          if source.is_a?(GraphNode::Channels)
            raise ArgumentError, "wire #{path.inspect}: a knob is one channel, and this source has #{source.length}: give one, or .mono" if source.length > 1
            source = source[0]
          end

          k = param_knob(path)
          curve = GraphNode::MapNode.curve_of(amount, curve)
          amt = GraphNode::MapNode.operand(amount, 'amount')
          raise ArgumentError, "wire #{path.inspect}: the amount is a number or a unit value for now (got a node)" unless amt.is_a?(Numeric)

          word = Container.source_word(source)
          n = 0
          n += 1 while cable_named?(k, n == 0 ? word : "#{word}[#{n}]", loaded ? start_time || :now : nil)
          cname = n == 0 ? word : "#{word}[#{n}]"
          amount_knob, param = cable_amount_knob(k, cname, amt, curve, keep: keep)
          src = source
          if source.respond_to?(:sample_rate) && source.sample_rate.to_f != k.sample_rate
            src = source.resample(k.sample_rate) rescue source
          end
          cable = GraphNode::Knob::Cable.new(name: cname, source: src, origin: source, amount: amount_knob || amt, curve: curve)
          command("wire #{path.inspect}") {
            knob_change(k, start_time, { value: center }) { |kn, f, _| kn.set(center, frame: f) } if center
            land_cable(k, cable, start_time, { cable: cname, amount: amt, curve: curve }, kept: amount_knob, param: param)
          }
          say_silent_taps(k, cable, center)
          Name.join(k.name, cname)
        end

        # Says that a wire can't hear the tracks and buses its source reads
        # (`bus(:k).mono.abs`, `3.hz.lfo.duck(:k)`): nothing gives such a tap
        # the Session's sound, since a knob is worked out before any track
        # plays, so it reads silence.  Then what works: the source in the code
        # of the track.  A tap that a track's own code reads too has the sound
        # while that plays (a buffer late), and nothing is said.  +center+ is
        # the value the line itself gave knob +k+, if it did.
        def say_silent_taps(k, cable, center)
          # (a take that replays the line said so when it was typed; and
          # nothing is written while audio waits)
          return if Session.context&.replaying? || (realtime? && render_lock_owned?)

          nodes = graph_nodes([cable.origin])
          taps = taps_among(nodes)
          return if taps.empty?

          taps -= heard_taps
          # (a track that has yet to play took a branch as its line was typed)
          taps -= idle_taps if !taps.empty? && [cable.source, *nodes].any? { |n| n.is_a?(GraphNode::Tee::Branch) && n.owner_tee.branches.length > 1 }
          return if taps.empty?

          names = taps.map(&:source_name).uniq
          warn "wire #{k.name.inspect} can't hear #{names.map(&:inspect).join(', ')} yet: in a wire, what reads a track or bus gets silence.  #{heard_text(k, cable, center, names)}"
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

        # What to write so that +cable+'s source, which reads +names+, is heard
        # (#say_silent_taps): the very line where that is sure to work.
        def heard_text(k, cable, center, names)
          missing = names.reject { |n| bus?(n) || arrangement.tracks.key?(n) || @mutex.synchronize { @players.each_value.any? { |p| p.name == n } } }
          return "(No track or bus is called #{missing.map(&:inspect).join(', ')}.)" unless missing.empty?

          owner = (o = k.name.to_s.split('/', 2)).length == 2 ? o[0].to_sym : nil
          if owner && @mutex.synchronize { bus_ranks_for(bus_edges + names.map { |n| [n, owner] }) }.nil?
            return "#{owner.inspect} is part of what it reads, so in its own code that is a loop too."
          end

          heard_line(k, cable, center, owner) || "In a track's own code the same source is heard, around the number it moves."
        end
        private :heard_text

        # The line for #heard_text, or nil where a node may not take the place
        # of the number (a setting in octaves or read as the sound is built, a kit, a deeper
        # parameter of a library sound), or the source has no plain Ruby.
        def heard_line(k, cable, center, owner)
          return nil unless [nil, 'Hz'].include?(MB::Sound::Param.implied_unit(k.spec, k.name)) && !arrangement.build_knob?(k.name)

          row = cable.row(k)
          text = WireText.new([row]) { |node, named| GraphNode::Recipe::RubyWriter.new(node, inputs: named) }
          now = center || k.latest_value
          return nil unless text.printable?(row) && now.is_a?(Numeric)

          code = plain_line(text.around(row, owner ? GraphNode::Knob.number(now).to_s : "knob(#{k.name.inspect})")) or return nil
          return "This is heard, written where the code reads #{k.name.inspect}: #{code}" if owner.nil?

          entry = Arrangement::InstrumentPatch.entry_of(arrangement.tracks[owner]&.patch)
          return "This is heard, written in #{owner.inspect}'s code in place of #{GraphNode::Knob.number(k.cell.defined)}: #{code}" if entry.nil? && k.cell&.defined.is_a?(Numeric)
          return nil unless entry && k.cell&.kind == :panel && entry.kind == :instrument

          param = k.name.to_s.split('/', 2)[1]
          return nil if param.include?('/')
          param = entry.with(param.to_sym => now).given.keys.last # (its own word: reso for resonance)
          given = entry.given.empty? ? '' : ".with(#{RubyValue.kwargs(entry.given)})"
          "This is heard: track(#{owner.inspect}) { |c| #{entry.head_path}#{given}.(c, #{param}: #{code}) }"
        rescue StandardError # (a source or setting without Ruby)
          nil
        end
        private :heard_line

        # +code+, or nil if it isn't one line that can be written in place (a
        # sidechain prints as channels(...)).
        def plain_line(code) = code.include?("\n") || code.start_with?('channels(') ? nil : code
        private :plain_line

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
          n += 1 while cable_named?(k, n == 0 ? word : "#{word}[#{n}]", loaded ? start_time || :now : nil)
          cname = n == 0 ? word.to_s : "#{word}[#{n}]"
          amount_knob, param = cable_amount_knob(k, cname, amt, curve, keep: keep)
          cable = GraphNode::Knob::MemberCable.new(knob: k, name: cname, word: word, amount: amount_knob, curve: curve, lanes: member_lanes(k))
          if cable.prepare!(locked: method(:with_render_lock)) == 0
            raise ArgumentError, "wire #{path.inspect}, #{word.inspect}: no voice reads #{path.inspect} directly (a per-note source patches into a track's voices)"
          end
          command("wire #{path.inspect}") {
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
            made = knob(aname, nil, param: param)
            made&.cable_amount = true
            return [made, nil]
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
        # at the next bar as an undone turn would be.
        KeptAmount = Struct.new(:restore) do
          def restore_undo_state(state) = restore.call(*state)
        end

        # Queues the change that adds +cable+ to knob +k+, in the command
        # of a `wire` line.  A knob outlives its cable, so when an earlier
        # cable of this name left its amount knob (+kept+), that takes the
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
            note_undo_extra(KeptAmount.new(restore), [kept.spec.param, Knobs::KnobState.new(mode: mode, value: value)], [param, Knobs::KnobState.new(mode: :hold, value: amount)])
            # (now, not at the landing: a `turn` of it after this line, in
            # one at_bar block, is checked against it)
            kept.respec(param: param)
          end
          c = change(:wire_param, k.name, start_time, data: data, knob: k) { |_t|
            k.add_cable(cable) # (first: refused, it leaves the amount alone)
            kept.set(amount, frame: @landing_frame || @frame, smooth: 0) if param # (from its first sample, as a new cable's)
          }
          c.cable = cable if c.is_a?(Changes::Change)
        end

        # The lanes a member cable on knob +k+ wires (see
        # GraphNode::Knob::MemberCable#prepare!): a callable returning
        # [node, parameter name, the lane's note stream, its sample rate,
        # the Synth] for every declared parameter of a voice of +k+'s container that
        # reads +k+, or did before the member cables already on +k+ (each
        # new one finds its place inside them: MemberCable#place).
        def member_lanes(k)
          owner = k.name.to_s.split('/', 2).first.to_sym
          ->() {
            c = sound_container(owner)
            next [] unless c

            out = []
            c.synths.each do |syn|
              graphs = syn.lane_graphs or next
              graphs.each_with_index do |g, idx|
                g.each do |node|
                  # (a voice built with cables on: their map nodes read the
                  # knob for them, the voice's own parameter is a root below)
                  next if !node.is_a?(GraphNode::Declared) || (node.is_a?(GraphNode::MapNode) && node.live_cable)
                  next unless syn.reads?(idx, node)

                  node.declared.each do |pname, d|
                    next if d.option? || !d.writer
                    next unless GraphNode::Declared.knob_of(node.declared_value(pname)).equal?(k)

                    out << [node, pname, syn.lanes[idx], syn.sample_rate, syn]
                  end
                end
              end
            end
            k.cables.each { |cb| cb.member? && cb.lanes.each { |l| out << [*l.root, l.stream, l.rate, l.synth] } }
            out.uniq { |node, pname, *_| [node.__id__, pname] }
          }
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
          k, cb, cname = cable_at(path, by: start_time)
          command("unwire #{path.inspect}") {
            take_out(k, cb, start_time)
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
          time = start_time ? start_time.to_r : (at ? launch_time(at, [], default: nil) : nil)
          k, cb, cname = cable_at(path, by: time)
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
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| x.kind == :turn && x.subject == k.name } }
          v = c&.entry&.data&.[](:value)
          v.is_a?(Numeric) ? v : nil
        end

        # The turn a new sound queued for knob +k+, to land with it at its
        # bar (Container::Rerun#land, a new instrument's panel), as [value,
        # time]; nil when the last turn queued isn't one, or none is.  Until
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
          c = @render_lock.synchronize { @changes.reverse_each.find { |x| knob_change?(x) && x.subject == k.name } }
          return nil if undo && c&.kind != :restore
          knob, v = c&.sound
          knob.equal?(k) && !v.nil? ? [v, c.time] : nil
        end

        # Turns knob +k+ to +value+ as part of a new sound, landing at whole
        # note +time+: with its last turn like this if one is waiting and
        # none is given, else now (at once, no glide, while nothing plays).
        def turn_with_sound(k, value, time = nil, build: false)
          time ||= landing_turn(k)&.last
          c = turn(k.name, value, start_time: time, build: build, smooth: time.nil? && idle? ? 0 : nil)
          v = c.is_a?(Changes::Change) ? c.entry&.data&.[](:value) : nil
          c.sound = [k, v] if v.is_a?(Numeric)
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

        # True if +c+ changes a live cable (#restore_cable_change's too).
        def cable_change?(c)
          CABLE_KINDS.include?(c.kind) || (c.kind == :restore && !c.entry&.data&.[](:cable).nil?)
        end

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

        # True if knob +k+ has a cable named +cname+, or one waits for its bar
        # (its `wire`, or an undo that brings it back): a new one is named
        # beside it.  For a set's line, landing at +at+ (whole notes, or :now),
        # if it has one then.
        def cable_named?(k, cname, at = nil)
          return !(at == :now ? k.cable(cname) : cable_to_come(k, cname, at)).nil? if at
          return true unless k.cable(cname).nil?

          subject = CableSubject.new(k, cname.to_sym)
          @render_lock.synchronize { @changes.any? { |c| %i[wire_param restore].include?(c.kind) && cable_change?(c) && cable_undo_subject(c) == subject } }
        end

        # True while COMPARE has cable +cb+ switched off.
        def compared_cable?(cb)
          containers.each_value.any? { |c| c.comparing.each_value.any? { |x| x.cables.include?(cb) } }
        end

        def same_number?(a, b)
          return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
          (a - b).abs <= 1e-9 * [a.abs, b.abs, 1.0].max
        end
      end
    end
  end
end
