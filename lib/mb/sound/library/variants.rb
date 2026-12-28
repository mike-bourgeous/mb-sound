module MB
  module Sound
    module Library
      # `with` on library entries (live knobs M1b; plan.md §2, "`with` does
      # seven jobs": entry variants and nested paths here, kits' given
      # settings folded in): the entry with settings given, a new frozen
      # Entry that touches nothing (`update!` is the word that writes into
      # a playing sound's definition).
      #
      #     L.inst.house_bass.with(cutoff: 300.hz)              # its panel (the entry's params)
      #     L.inst.init.with(filter: { drive: 6.db })            # a node its code names (.named('filter'))
      #     L.kit.tr909.with(tune: -2, kick: { decay: 0.4 })     # a kit's tune and voices (KitEntry)
      #     track :lead, riff, L.inst.init.with(cutoff: 900.hz, filter: { drive: 6.db })
      #
      # On a track the panel's values are where the track's knobs start
      # (the definition: COMPARE, REVERT, and `update!` work against them),
      # and each named node's value is a cell of the track's container at
      # that value (Session::Container#override).  A set document prints a
      # library track whose definition differs from its entry as the entry
      # with those values, panel and `.named` paths only (#text); role
      # paths (:"lead/lp4/resonance") are for typing and takes.
      #
      # A name the entry's panel doesn't have raises at once with the ones
      # it has; a node path is checked when the entry builds (its nodes are
      # known then): every path a `with` names must reach a parameter.
      module Variants
        module_function

        # +entry+ with +settings+ given on top of those it has (see the
        # module).  Raises ArgumentError for a kind that takes none, a name
        # the panel doesn't have, or a value that isn't a number.
        def with(entry, settings)
          return entry if settings.empty?
          return KitEntry.with(entry, settings) if entry.kind == :kit
          return effect_with(entry, settings) if entry.family == :reverb && entry.kind == :effect
          unless entry.kind == :instrument
            raise ArgumentError, "#{entry.head_path}.with: #{entry.label} is #{entry.kind == :effect ? 'an effect' : "a #{entry.kind}"}; " \
                                 'with gives an instrument, a kit, or a reverb its settings for now (an effect takes them where it is used: sig.reverb(:hall, mix: 0.3))'
          end

          panel = entry.copy(given: {}).params
          # (a param by its track knob's name too: the init voice's reso is
          # :"lead/resonance")
          full = panel.keys.to_h { |n| [MB::Sound::Session::Name.param(:x, n).to_s.delete_prefix('x/').to_sym, n] }
          given = by_level(settings, panel, full).to_h { |k, v|
            k = full[k] if !panel.key?(k) && full.key?(k) && !v.is_a?(Hash)
            if inside_panel?(k, panel)
              [k, value(entry, k, v, inner: true)]
            elsif v.is_a?(Hash)
              [k, nested(entry, k, v)]
            elsif panel.key?(k)
              [k, in_range(entry, k, panel[k], value(entry, k, v))]
            else
              raise ArgumentError, "#{entry.head_path} has no setting #{k.inspect}#{Library.suggest(k, panel.keys)} " \
                                   "(its panel: #{panel.keys.join(', ')}; a node named in its code takes a Hash: filter: { drive: 6.db })"
            end
          }
          entry.copy(given: Library.deep_freeze(KitEntry.merge(entry.given, given)))
        end

        # Reverb +entry+ with +settings+ (#reverb's options, plain values) on
        # top of the preset's: `fx :pad, L.fx.hall.with(decay: 3)`.  Its knobs
        # on a track start where they say.
        def effect_with(entry, settings)
          own = GraphNode::Reverb::OldLevels::OWN
          bad = settings.keys - GraphNode::Reverb::OPTIONS - (settings[:makeup].equal?(own) ? [:makeup] : [])
          raise ArgumentError, "#{entry.head_path} has no setting #{bad[0].inspect}#{Library.suggest(bad[0], GraphNode::Reverb::OPTIONS)}" unless bad.empty?
          settings.each { |k, v|
            next if v.equal?(own) || MB::Sound::RubyValue.text(v)
            raise ArgumentError, "#{entry.head_path}.with(#{k}: ...) takes a plain value (3, -6.db, 250.ms; got #{v.inspect}); a signal goes in a block: fx :track, ->(s) { s.reverb(#{entry.name.inspect}, #{k}: ...) }"
          }
          given = entry.given.merge(settings)
          base = entry.given.empty? ? entry.settings : Library.index.lookup(:reverb, entry.name, note: false)&.settings || entry.settings
          if given[:makeup].equal?(own) && !base.key?(:makeup) && entry.shelf&.shipped?
            base = GraphNode::Reverb.old_levels(entry.name, base)
          elsif given.key?(:mix) && ![base, given].any? { |s| s[:makeup].equal?(own) }
            base = base.except(:wet, :dry) # (a mix takes the place of the preset's balance)
          end
          entry.copy(given: Library.deep_freeze(given), settings: base.merge(given))
        end

        # +settings+ with each path in it (`'filter/drive': 2`, as the
        # inspector shows it) as the Hash that names it, and with what is
        # inside a node of a name that the +panel+ has too by its path: the
        # bamboo flute's `vibrato` is a depth on its panel and the shake
        # itself, and takes both (`with(vibrato: 0.3, 'vibrato/aclip/max':
        # 0.8)`).  +full+ are the track's names of the panel's.
        def by_level(settings, panel, full)
          settings.each_with_object({}) do |(k, v), out|
            k = k.to_sym
            head = MB::Sound::Session::Name[k].parts.first.to_sym
            if panel.key?(head) && (v.is_a?(Hash) || k != head)
              v.is_a?(Hash) ? out.merge!(paths(k, v)) : out[k] = v
            elsif v.is_a?(Hash) && out.key?(k)
              paths(k, v).each { |path, x| place(out, path, x) } # (after a path into the same node)
            elsif k == head || full.key?(k) || v.is_a?(Hash)
              out[k] = v
            else
              place(out, k, v)
            end
          end
        end

        # True if +k+ is a path into a node that shares its name with a
        # param of the +panel+ (see .by_level).
        def inside_panel?(k, panel)
          !panel.key?(k) && MB::Sound::Session::Name.path?(k) && panel.key?(MB::Sound::Session::Name[k].parts.first.to_sym)
        end

        # The values of +h+ (the settings of node +prefix+) by their paths.
        def paths(prefix, h)
          h.each_with_object({}) { |(k, v), out|
            path = MB::Sound::Session::Name.join(prefix, k).to_sym
            v.is_a?(Hash) ? out.merge!(paths(path, v)) : out[path] = v
          }
        end

        # Puts +v+ at +path+ in nested settings +h+: a number and a node of
        # one name are both kept, what is in the node by its path beside the
        # number (`gain: 1.0, "gain/lfo.amount": 0.2`).  +keys+ are its
        # levels where they aren't the path's parts.
        def place(h, path, v, keys = nil)
          *nodes, leaf = keys || MB::Sound::Session::Name[path.to_sym].parts.map(&:to_sym)
          while nodes.any? && (h[nodes.first].nil? || h[nodes.first].is_a?(Hash))
            n = nodes.shift
            h = h[n] ||= {}
          end
          key = [*nodes, leaf].join('/').to_sym
          within = h.delete(key) if h[key].is_a?(Hash) && !v.is_a?(Hash)
          h[key] = v
          h.merge!(paths(key, within)) if within
        end

        # +v+ checked as a value for +name+ (a number or a unit value; with
        # +inner:+, a parameter inside the sound, a tempo length too, where
        # the code wrote one: house_bass's `env: { decay: 3.n16 }`).
        def value(entry, name, v, inner: false)
          return v if v.is_a?(Numeric) && v.real?
          return v if v.is_a?(Symbol) || v == true || v == false # (an option's choice)
          return v if v.is_a?(MB::Sound::Interval) || v.is_a?(MB::Sound::Pitch)
          return v if inner && v.is_a?(MB::Sound::Sequence::Duration)
          raise ArgumentError, "#{entry.head_path}.with(#{name}: ...) takes a number or a unit value (900.hz, -6.db, 0.5.oct; got #{v.inspect})"
        end

        # +v+ (given for +name+, whose Param is +param+), raising
        # ArgumentError when it is outside the param's range: a `with` value
        # is where the knob starts, so it stays where the knob can go (a
        # turn past the range is limited, and says how to widen it; ux-test
        # of live knobs M1b, bug 4).
        def in_range(entry, name, param, v)
          return v unless param.respond_to?(:bounded?) && param.bounded?
          n = number(v, param)
          lo = MB::Sound::Param.magnitude(param.range.begin).to_f
          hi = MB::Sound::Param.magnitude(param.range.end).to_f
          return v if n.between?(lo - 1e-9 * [lo.abs, 1.0].max, hi + 1e-9 * [hi.abs, 1.0].max)

          t = ->(x) { MB::Sound::GraphNode::Knob.number(x).to_s.then { |nt| param.unit == 'Hz' ? "#{nt}.hz" : nt } }
          *nodes, leaf = MB::Sound::Session::Name[name.to_sym].parts
          typed = nodes.reverse.reduce("#{leaf}: #{MB::Sound::RubyValue.text(v) || v.inspect}") { |inner, n| "#{n}: { #{inner} }" }
          raise ArgumentError, "#{entry.head_path}.with(#{typed}): #{name} goes #{t.(lo)}..#{t.(hi)}" \
                               "#{" (#{param.description})" if param.description}; give a value there"
        rescue MB::Sound::Param::Error
          v
        end

        # +h+ (a node's settings, nested for nodes inside nodes) checked.
        def nested(entry, name, h)
          h.to_h { |k, v| [k.to_sym, v.is_a?(Hash) ? nested(entry, MB::Sound::Session::Name.join(name, k), v) : value(entry, MB::Sound::Session::Name.join(name, k), v, inner: true)] }
        end

        # [panel, inner] of instrument +entry+'s given settings: panel
        # values by param ({ cutoff: 300.0 }), inner values by path ({
        # "filter/drive" => 1.995 }), each a number in its parameter's base
        # unit (Hz, linear gain, octaves for an "oct" param).
        def split(entry)
          return [{}, {}] if entry.given.empty? || entry.kind == :kit
          panel = {}
          inner = {}
          params = entry.copy(given: {}).params
          entry.given.each do |k, v|
            if v.is_a?(Hash)
              flatten(k.to_s, v, inner)
            elsif inside_panel?(k, params)
              inner[k.to_s] = number(v, nil)
            else
              panel[k] = number(v, params[k])
            end
          end
          [panel, inner]
        end

        # The keywords instrument +entry+ builds with (+kwargs+ given to its
        # call, which win): its given panel values, as the track's knobs
        # starting there while a track's patch builds, else as numbers; its
        # named nodes' values go to the building track's container
        # (Session::Container#override), which places them as cells.
        # Raises ArgumentError for named nodes' values outside a track.
        def prepare(entry, kwargs)
          return entry.given.merge(kwargs) if entry.kind == :effect
          panel, inner = split(entry)
          unless panel.empty?
            free = panel.reject { |k, _| kwargs.key?(k) }
            # (a choice, read when it is built, is no knob: `with(legato: false)`)
            turned = free.reject { |_, v| v == true || v == false || v.is_a?(Symbol) }.keys
            held = MB::Sound::Arrangement::TrackKnobs.current || MB::Sound::Arrangement::TrackKnobs.saving? ? MB::Sound::Arrangement::TrackKnobs.entry_knobs(entry, turned) : {}
            kwargs = free.merge(held).merge(kwargs)
          end
          unless inner.empty?
            c = MB::Sound::Session::Container.current
            unless c
              raise ArgumentError, "#{entry.head_path}.with(...) sets nodes inside it (#{inner.keys.join(', ')}), which a track holds for now: " \
                                   "track :name, clip, #{entry.head_path}.with(...)"
            end
            c.override(inner)
          end
          kwargs
        end

        # Instrument +entry+'s +params+ with its given panel values as
        # their defaults (where a track's knobs start), a range widened to
        # hold a value outside it (as KitEntry.params).
        def params(entry, params)
          panel, = split(entry)
          params.to_h do |name, prm|
            next [name, prm] unless panel.key?(name)
            v = panel[name]
            r = prm.range
            if r.is_a?(Range) && prm.bounded?
              lo = [MB::Sound::Param.magnitude(r.begin).to_f, v].min
              hi = [MB::Sound::Param.magnitude(r.end).to_f, v].max
              r = prm.typed(lo)..prm.typed(hi)
            end
            [name, prm.with(range: r, default: prm.typed(v))]
          rescue MB::Sound::Param::Error
            [name, prm.with(default: prm.typed(v))]
          end
        end

        def flatten(prefix, h, out)
          h.each { |k, v| v.is_a?(Hash) ? flatten(MB::Sound::Session::Name.join(prefix, k), v, out) : out[MB::Sound::Session::Name.join(prefix, k)] = number(v, nil) }
          out
        end

        # +v+ as a plain number in +param+'s base unit (a tempo length as it
        # is: the container knows if the parameter takes one).
        def number(v, param)
          case v
          when Symbol, true, false then v # (an option's choice: Container#adopt_option)
          when MB::Sound::Sequence::Duration then v
          when MB::Sound::Interval then param&.unit == 'oct' ? v.semitones / 12.0 : v.semitones.to_f
          else MB::Sound::Param.magnitude(v).to_f
          end
        end

        # The Ruby of library track +name+'s instrument in +session+ (an
        # instrument or kit entry) with its definition's values where they
        # differ from the entry's (see the module): `L.inst.init.with(cutoff:
        # 900.0, filter: { drive: 1.99526 })`.  Nil when the definition is
        # the entry's own (the set prints the entry as before).
        #
        # What the track holds is printed, and of what its line gave only the
        # rest (.unheld): a name of an old set stands for the number it is now,
        # and one that names nothing any more isn't written again.
        def text(entry, session, name)
          c = session.container?(name) or return nil
          base = entry.copy(given: {})
          params = base.params
          settings = {}
          held = Set.new
          # (a track's knob by its param: :"lead/resonance" is reso)
          by_knob = params.keys.to_h { |n| [MB::Sound::Session::Name.param(name, n), n] }
          c.entries.each_value do |e|
            k = e.knob or next
            cell = k.cell or next
            next unless cell.container.equal?(c)

            leaf = MB::Sound::Session::Name.below(k.name, name)
            case cell.kind
            when :panel
              pname = by_knob[k.name] or next
              leaf = pname.to_s
              held << leaf
              d = params[pname].default
              next if d.nil?
              settings[leaf] = cell.defined unless same?(cell.defined, MB::Sound::Param.magnitude(d).to_f)
            when :named, :role
              held << leaf
              b = cell.base.nil? ? cell.written : cell.base
              # (an edit there too: the cell the with makes takes the set's
              # knob line, its live value; an unnamed node's by its path,
              # :"env/attack", since every track's inner numbers are cells
              # and values never go unsaved: live knobs M3b, his K16; a new
              # instrument's value landing at its launch isn't an edit)
              # (nor is a drive mode the track gave its filters, on a set from
              # before format 46: said here, the next load keeps it)
              implied = e.nodes.any? { |n, p| p == :drive_mode && n.is_a?(GraphNode::FourPole) && n.implied_drive_mode }
              next if same?(cell.defined, b) && !implied && !Variants.edited?(k, session)
              # (a tempo length's cell holds whole notes; a plain number
              # there doesn't load)
              spec = session.sound_spec(k)
              settings[leaf] = if spec.choices? then spec.choice(cell.defined)
                               elsif spec.param&.stepped? && cell.defined == cell.defined.round then MB::Sound::RubyValue::Code.new(cell.defined.to_i.to_s)
                               elsif spec.param&.type == :duration then MB::Sound::Sequence::Duration.new(cell.defined.to_f.rationalize)
                               else cell.defined
                               end
            end
          end
          own = unheld(entry, c, held)
          # (a sound with its old tuning says so, Former: what its `with` gave
          # is what it was built with, no edit)
          if (mode = Former.given_mode(entry)) && !settings.key?(path = "#{Former.sound(entry).filter}/drive_mode")
            settings[path] = mode
          end
          return nil if settings.empty? && own.empty? && entry.given.empty?

          nest = own
          settings.sort_by { |p, _| MB::Sound::Session::Name.depth(p) }.each do |path, v|
            place(nest, path, number_text(v))
          end
          head = entry.kind == :kit ? KitEntry.head_text(entry) : entry.head_path
          return (MB::Sound::Arrangement::InstrumentPatch.symbol_for(base) if head == entry.head_path) || head if nest.empty?
          "#{head}.with(#{MB::Sound::RubyValue.kwargs(nest) { |x| MB::Sound::RubyValue.text(x) || x.inspect }})"
        end

        # What +entry+ was given that no cell of its track's container +c+
        # holds (+held+: their paths), nested, by the names it has now: a
        # setting that is no knob, and what is for a drum not built yet.
        def unheld(entry, c, held)
          given = entry.kind == :kit ? KitEntry.unheld(entry) : entry.given
          paths = {}
          walk = ->(h, at) { h.each { |k, v| v.is_a?(Hash) && !v.empty? ? walk.(v, [*at, k]) : paths[[*at, k]] = v } }
          walk.(given, [])
          paths.each_with_object({}) do |(keys, v), out|
            path = keys.join('/')
            places = c.with_places(path) || [c.current(path) || path]
            places.reject { |x| held.include?(x) }.first(1).each { |x| place(out, x, v, x == path ? keys : nil) }
          end
        end

        # A defined value as printed, exactly (a saved `with` reloads bit
        # for bit): the shortest Float that reads back as +v+, or a gain
        # that is a short number of dB as `6.0.db` when that reads back
        # exactly too.
        def number_text(v)
          return v unless v.is_a?(Numeric)
          f = v.to_f
          if f > 0 && f.to_s.delete('-.').sub(/e.*/, '').sub(/\A0+/, '').length > 8
            db = (20 * Math.log10(f)).round(4)
            return MB::Sound::RubyValue::Code.new("#{db}.db") if MB::Sound::Param.magnitude(db.db).to_f == f
          end
          f
        end

        def same?(a, b)
          return a == b unless a.is_a?(Numeric) && b.is_a?(Numeric)
          (a - b).abs <= 1e-9 * [a.abs, b.abs, 1.0].max
        end

        # True if cell knob +k+ will be away from its definition: its
        # value now, or a turn queued for later (a new instrument's values
        # landing at its launch point) in +session+.
        def edited?(k, session)
          q = session.respond_to?(:queued_turn_value) ? session.queued_turn_value(k) : nil
          return k.edited? if q.nil?
          d = k.cell&.defined
          d.is_a?(Numeric) && !same?(q, d)
        end
      end
    end
  end
end
