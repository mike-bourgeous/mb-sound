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

          # Entry +e+ of row +n+ (NodeInfo).
          def entry(n, e)
            return e unless %i[bind rebuild].include?(e.state) && (m = e.line&.match(LINE))

            call = Call.new(word: m[:word].to_sym, param: m[:param].to_sym, nth: m[:nth].to_i)
            insert = n.section == :track_fx
            if insert && !@made.empty? && (k = knob(@made[key(call)]))
              return e.with(name: k.name, state: :rebuild, line: nil, value: k.latest_value, param: k.spec.param)
            end
            if !insert && (k = refused(call))
              return e.with(name: k.name, state: :live, line: nil, value: k.latest_value, param: k.spec.param)
            end
            return e if !insert || m[:as] || knob(e.name)

            e.with(name: Arrangement::LiteralBinding.insert_knob_name(@track, call, @session))
          end

          # What the setting of entry +e+ of an effect in `fx` is, whatever
          # its name: [its call's key, its argument]; nil for another's.
          def effect_setting(e)
            return @made.key(e.name) if e.line.nil?

            m = e.line.match(LINE) and key(Call.new(word: m[:word].to_sym, param: m[:param].to_sym, nth: m[:nth].to_i))
          end

          private

          # The knob that +call+'s number is already, as `bind` refuses it
          # (Arrangement#live_param_line, which begins with its name), or nil.
          def refused(call)
            line = @session.arrangement.live_param_line(@track, { call.word => call.param }, call.nth)
            k = knob(line&.[](/\A:"?([^" ]+)"? is live already/, 1)&.to_sym) or return nil
            k if reads(k, call.param).include?(keys[call.word]&.[](call.nth))
          end

          # The keys of the calls whose +param+ knob +k+ is.  (bind counts +nth+
          # among the calls whose setting is a knob, so of six crushers with one
          # dither touched it names that one for the first.)
          def reads(k, param)
            lb = Arrangement::LiteralBinding
            c = @session.container_track(@track) or return []
            c.entries.each_value.select { |x| x.knob.equal?(k) }.flat_map(&:nodes).filter_map { |n, pn|
              call = pn == param && (lb.call_of(n) rescue nil)
              call && GraphNode::Recipe.key_of(call)
            }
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
