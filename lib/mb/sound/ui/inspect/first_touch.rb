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
        #   while osc1 syncs it), can't turn.
        class FirstTouch
          # What a bind line binds: `bind :pad, delay: :wet, nth: 1`.
          Call = Data.define(:method, :param, :nth)
          LINE = /\Abind :[^,]+, (?<method>\w+): :(?<param>\w+)(?:, nth: (?<nth>\d+))?(?<as>, as: .+)?\z/

          def initialize(session, track)
            @session = session
            @track = track
            # ({ [a call's key, its argument] => the knob it is now })
            @made = {}
            (session.arrangement.tracks[track]&.fx || []).each do |f|
              next unless f.respond_to?(:literal_bindings)

              f.literal_bindings.each { |t, kn| @made[[t.key, t.arg]] = kn if t.build? }
            end
          end

          # The knobs that numbers of the track's effects are, though no node
          # reads them ({ name => true }).
          def effect_knobs = @made.each_value.to_h { |k| [k, true] }

          # Entry +e+ of row +n+ (NodeInfo).
          def entry(n, e)
            return e unless %i[bind rebuild].include?(e.state) && (m = e.line&.match(LINE))

            call = Call.new(method: m[:method].to_sym, param: m[:param].to_sym, nth: m[:nth].to_i)
            insert = n.section == :track_fx
            if insert && (k = knob(@made[key(call)]))
              return e.with(name: k.name, state: :rebuild, line: nil, value: k.latest_value, param: k.spec.param)
            end
            if @session.arrangement.live_param_line(@track, { call.method => call.param }, call.nth)
              return e.with(state: :fixed, line: nil, reason: "the sound as it plays now doesn't read #{e.label}")
            end
            return e if !insert || m[:as] || knob(e.name)

            e.with(name: Arrangement::LiteralBinding.insert_knob_name(@track, call, @session))
          end

          # What the setting of entry +e+ of an effect in `fx` is, whatever
          # its name: [its call's key, its argument]; nil for another's.
          def effect_setting(e)
            return @made.key(e.name) if e.line.nil?

            m = e.line.match(LINE) and key(Call.new(method: m[:method].to_sym, param: m[:param].to_sym, nth: m[:nth].to_i))
          end

          private

          def knob(name) = name && @session.heard_view { @session.knob_named(name) }

          def key(call)
            @keys ||= Hash.new { |h, m| h[m] = Arrangement::LiteralBinding.keys_of(roots, m) }
            (k = @keys[call.method][call.nth]) && [k, call.param]
          end

          def roots
            g = @session.ui_graphs[@track] || @session.arrangement.idle_graph(@track)
            g ? Inspect.roots(g) : []
          end
        end
      end
    end
  end
end
