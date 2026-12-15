module MB
  module Sound
    module UI
      module Inspect
        # The one filter of a track's settings that the inspector's typed
        # search (/ in the inspector) and a control surface's DESIGN pages
        # (`surface.only`) share (surface-kit-find-1; the maintainer: "In
        # addition to zoom levels, we might need some kind of search or
        # filter given the number of params on a drum kit").  Ruby values,
        # no parsing: nil (everything), a Symbol (a word of a setting's
        # label or knob name: :decay matches "decay", "env decay", and
        # :"kick/kick/decay"), or a Regexp (matched against the label, the
        # knob name, and the drum voice).  Read with Inspect.filter, set
        # with Inspect.filter = (Filter.check).
        #
        # Views compose in one order: the filter first, then a zoom level
        # (not built: its place is Filter.apply's caller, after it).
        module Filter
          module_function

          # +value+ if it can be a filter, else raises ArgumentError naming
          # the forms (a String says which Ruby value to give instead).
          def check(value)
            return value if value.nil? || value.is_a?(Symbol) || value.is_a?(Regexp)

            if value.is_a?(String)
              raise ArgumentError, "a filter is a Symbol or a Regexp (Ruby values, not text): #{value.to_sym.inspect} for a word, " \
                                   "#{Regexp.new(Regexp.escape(value), Regexp::IGNORECASE).inspect} for part of a name"
            end
            raise ArgumentError, "a filter is a Symbol (a word: :decay), a Regexp (/tune|pitch/), or nil (everything); got #{value.inspect}"
          end

          # True when a setting labeled +label+ with knob name +name+ (or
          # nil) of drum voice +voice+ (or nil) passes +filter+.
          def match?(filter, label:, name: nil, voice: nil)
            case filter
            when nil then true
            when Symbol
              w = filter.to_s
              words(label).include?(w) || words(name).include?(w)
            when Regexp
              [label, name, voice].any? { |s| s && filter.match?(s.to_s) }
            else false
            end
          end

          # The words of +text+ (a label or a knob name): split at spaces,
          # underscores, and slashes ("kick/kick_decay" => kick, kick,
          # decay).
          def words(text)
            text.nil? ? [] : text.to_s.split(%r{[\s_/]+})
          end

          # +list+ narrowed to what passes +filter+ (+parts+ gives [label,
          # name, voice] for an item).  The list itself without a filter.
          def apply(list, filter, &parts)
            return list if filter.nil?

            list.select { |x| l, n, v = parts.call(x); match?(filter, label: l, name: n, voice: v) }
          end

          # +filter+ as people read it ("only :decay", "only /tune|pitch/"),
          # or nil without one.
          def describe(filter)
            filter && "only #{filter.inspect}"
          end
        end

        class << self
          # The filter the inspector and a control surface share (see
          # Filter; nil: everything).
          def filter = @filter

          def filter=(value)
            @filter = Filter.check(value)
          end
        end
      end
    end
  end
end
