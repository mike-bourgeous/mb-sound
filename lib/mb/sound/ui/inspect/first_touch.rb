module MB
  module Sound
    module UI
      module Inspect
        # A track's entries as their first touch will find them
        # (surface-rehearsal-1): an entry that no knob drives yet names the
        # knob its bind line makes, and for two kinds that name was wrong, so
        # the control on it turned nothing.
        #
        # - A number that an effect's call in `fx` leaves out (a delay's wet)
        #   makes the effect's knob, :"pad/fx/wet", not the patch's :"pad/wet".
        #   The touch looked for the second, bound again, and left two knobs,
        #   the fader on neither.  Once made, the effect reads that knob as it
        #   builds, so the graph playing shows a number and the entry offers
        #   to bind it again: it is the knob.
        # - One that `bind` refuses, since the setting is a knob already that
        #   the graph playing doesn't read (osc2's phase in the init voice
        #   while osc1 syncs it), is that knob, on the column it had: what it is
        #   turned to counts once the sound reads it again.
        # - One that was tried and can't be a knob in this patch (a delay's wet
        #   inside a feedback loop) is fixed, with the reason, until the patch
        #   changes: its fader said "binding" at every move.
        # - A number bound while building that the graph's own cell shows too (a
        #   crusher's dither) is one setting: the cell is on the pages.
        class FirstTouch
          # What a bind line binds: `bind :pad, delay: :wet, nth: 1`.
          Call = Data.define(:word, :param, :nth)
          LINE = /\Abind :[^,]+, (?<word>\w+): :(?<param>\w+)(?:, nth: (?<nth>\d+))?(?<as>, as: .+)?\z/

          def initialize(session, track)
            @session = session
            @track = track
            # ({ [a call's key, its argument] => the knob it is now }; the
            # effect's place in the chain is today's, not the one it was
            # bound at)
            @made = {}
            (session.arrangement.tracks[track]&.fx || []).each_with_index do |f, i|
              next unless f.respond_to?(:literal_bindings)

              f.literal_bindings.each { |t, kn| @made[[[:top, :track_fx, i, *Arrangement::LiteralBinding.relative_key(t.key)], t.arg]] = kn }
            end
          end

          # { track => [patch, effects, { a bind line => why it was refused }] }
          # per Session.
          REFUSED = Session::PerSession.new(:first_touch_refusals)

          # Notes that bind line +line+ of track +track+ was refused, +why+.
          def self.refuse(session, track, line, why)
            tr = session.arrangement.tracks[track] or return
            all = (REFUSED[session] ||= {})
            was = all[track]
            was = all[track] = [tr.patch, tr.fx, {}] unless was && was[0].equal?(tr.patch) && was[1].equal?(tr.fx)
            was[2][line] = why.to_s.lines.first.to_s.strip[0, 200]
          end

          # The bound knobs whose number is a cell of the graph too ({ name =>
          # true }).
          def doubles
            @doubles ||= begin
              made = bound.select { |_, (t, _)| t.build? }
              made.empty? ? {} : made.filter_map { |key, (_, kn)| [kn, true] if cells[key] }.to_h
            end
          end

          # Entry +e+ of row +n+ (NodeInfo).
          def entry(n, e)
            return e unless %i[bind rebuild].include?(e.state) && (m = e.line&.match(LINE))
            if (why = refusals[e.line])
              return e.with(state: :fixed, line: nil, reason: why)
            end

            call = Call.new(word: m[:word].to_sym, param: m[:param].to_sym, nth: m[:nth].to_i)
            insert = n.section == :track_fx
            if insert && !@made.empty? && (k = knob(@made[key(call)]))
              return e.with(name: k.name, state: :rebuild, line: nil, value: k.latest_value, param: k.spec.param)
            end
            if !insert && (k = refused(call))
              return e.with(name: k.name, state: :live, line: nil, value: k.latest_value, param: k.spec.param)
            end
            # (bound, and the graph with the knob hasn't landed: under a
            # moving finger the column became another's of the same name)
            if !insert && (t, kn = bound[key(call)]) && (k = knob(kn))
              return e.with(name: k.name, state: t.build? ? :rebuild : :live, line: nil, value: k.latest_value, param: k.spec.param)
            end
            if !insert && doubles.key?(e.name)
              # (of two crushers' dithers, the one not touched is offered as
              # :"pad/dither", which the other is by now: its fader turned that)
              name = Session::Name.param(@track, :"#{call.word}_#{call.param}_#{call.nth}").to_sym
              return e if knob(name)

              return e.with(name: name, line: "#{e.line.sub(/, as: .*/, '')}, as: #{name.inspect}")
            end
            return e if !insert || m[:as] || knob(e.name)

            e.with(name: Arrangement::LiteralBinding.insert_knob_name(@track, call, @session))
          end

          # What the setting of entry +e+ of the patch is, whatever its name:
          # [its call's key, its argument] of one the call left out (its id
          # says), or of a cell; else nil.
          def setting(e)
            return (@settings ||= cells.invert)[e.name] if e.line.nil?

            call, slot = e.id
            [call, slot[1]] if call.is_a?(Array) && slot.is_a?(Array) && slot[0] == :kw
          end

          # What the setting of entry +e+ of an effect in `fx` is, whatever
          # its name: [its call's key, its argument]; nil for another's.
          def effect_setting(e)
            return @made.key(e.name) if e.line.nil?

            m = e.line.match(LINE) and key(Call.new(word: m[:word].to_sym, param: m[:param].to_sym, nth: m[:nth].to_i))
          end

          private

          # { [a call's key, its argument] => [Target, knob name] } of the
          # numbers that the track's patch binds.
          def bound
            @bound ||= begin
              patch = @session.arrangement.tracks[@track]&.patch
              made = patch.respond_to?(:literal_bindings) ? patch.literal_bindings : []
              made.filter_map { |t, kn| [[t.key, t.arg], [t, kn]] if t.kind == :call }.to_h
            end
          end

          def refusals
            @refusals ||= begin
              tr = @session.arrangement.tracks[@track]
              was = REFUSED[@session]&.[](@track)
              was && tr && was[0].equal?(tr.patch) && was[1].equal?(tr.fx) ? was[2] : {}
            end
          end

          # { [a call's key, its argument] => knob name } of the numbers that
          # are cells.
          def cells
            c = @session.container_track(@track)
            n = @session.knob_generation
            was = (CELLS[@session] ||= {})[@track]
            return was[2] if was && was[0].equal?(c) && was[1] == n

            all = c ? find_cells(c) : {}
            CELLS[@session][@track] = [c, n, all].freeze
            all
          end

          # (kept until a knob comes or goes: 3-4 ms a walk)
          CELLS = Session::PerSession.new(:first_touch_cells)
          private_constant :CELLS

          def find_cells(container)
            lb = Arrangement::LiteralBinding
            container.entries.each_value.with_object({}) do |x, all|
              next unless x.knob&.cell&.literal?

              x.nodes.each { |n, pn| (c = lb.call_of(n) rescue nil) && all[[GraphNode::Recipe.key_of(c), pn]] ||= x.knob.name }
            end
          end

          # The knob that +call+'s number is already, as `bind` refuses it
          # (Arrangement#live_param_line), or nil.
          def refused(call)
            live = (@live ||= @session.arrangement.live_numbers(@track))
            live.empty? ? nil : live[key(call)]
          end

          def knob(name) = name && @session.heard_view { @session.knob_named(name) }

          def key(call) = (k = keys[call.word]&.[](call.nth)) && [k, call.param]

          # { method => its calls' keys } of the graph playing, from one walk a
          # graph (90 ms for a voice of 8500 nodes), kept while the graph is.
          def keys
            @keys ||= begin
              g = @session.ui_graphs[@track] || @session.arrangement.idle_graph(@track)
              root = g && Inspect.roots(g).first
              root ? KEYS[root] ||= Arrangement::LiteralBinding.keys_by_method(Arrangement::LiteralBinding.nodes(Inspect.roots(g))) : {}
            end
          end

          KEYS = ObjectSpace::WeakMap.new
          private_constant :KEYS
        end
      end
    end
  end
end
