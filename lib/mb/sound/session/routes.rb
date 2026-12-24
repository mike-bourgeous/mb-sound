module MB
  module Sound
    class Session
      class Container
        # The route keys of the settings-holding nodes of one graph (K40 C,
        # knobs fixes 3; live knobs M5): each node is named by the nearest
        # name downstream and the parameters its route enters on the way
        # (Container#keys_for says how; :"filter/cutoff/env").  A builder's
        # section (GraphNode::BuilderSection: `.flanger(:jet)`) stands for
        # what the builder wired: one key, its word, for its settings; the
        # nodes it built inside have none.
        #
        # A name never depends on what a class declares (declaring a class
        # adds knobs; it must not rename one: review 3 of live knobs M5,
        # finding 4).  So every node with settings takes a word and a place in
        # the count, cells or not, and a route goes through an input by what
        # the input is (#port_role, GraphNode::Traversable): its name for a
        # parameter, nothing for a signal.  A note's pitch and timing
        # (TRANSPARENT) count as signals: a glide is :"lead/glide", not
        # :"lead/saw/frequency/glide".
        #
        # How sets before format 38 named nodes: OldNames, a frozen copy that
        # nothing here changes.
        class Routes
          # Parameter inputs a route goes through without a word.
          TRANSPARENT = /\A(frequency|freq|number|offset_\d+|trigger|gate|choke|velocity|reset|timeline_\w+|count|knob|value)\z/

          # { node (or section) => key }, by identity, for the nodes the block
          # accepts.
          attr_reader :keys

          # The same for every node that takes a word (.settings?).
          attr_reader :places

          # +order+ lists the graph's nodes (Container.walk); the block says
          # which of them take a key.
          #
          # +used+ is a Set of the names other synths of the track hold
          # (.beginnings), which this one's count on from, and +given+ the
          # keys of nodes it shares with them, by identity.
          def initialize(order, used: nil, given: nil, &keyable)
            @keyable = keyable
            @used = used
            @given = given
            @anchors = {}
            @named = Set.new   # (the paths of nodes the code named)
            @worded = Set.new  # (and of those named by a word)
            @spare = {}        # ({ such a name both have => the first number no other has })
            @inside = order.each_with_object({}.compare_by_identity) { |n, h| h[n] = true }
            readers = {}.compare_by_identity
            order.each do |n|
              next unless n.respond_to?(:sources)
              n.sources.each_value { |x| readers[x] = true unless x.is_a?(Numeric) }
            end
            tops = order.reject { |n| readers.key?(n) }
            name_all(tops)
            # (a `.named("filter")` upstream of a `.filter(:highpass)`: one name
            # for both, so the settings they don't share had no knob.  The name
            # the code gave stays, and the first of the word takes the number
            # after the others', `filter[2]` beside a `filter[1]`: none of
            # those moves)
            return if (both = @named & @worded).empty?

            both.each { |at| @spare[at] = @counts[at] }
            name_all(tops)
          end

          # Nodes that only pass others on: one output of several, a voice's
          # port.
          PLUMBING = /::(Output|Port|Branch|Router)\z|\AMB::Sound::GraphNode::(Tee|Resample|BufferAdapter|Constant|Knob|Knob::Reader)\z|\AMB::Sound::Notes::/

          # True for a node that has settings of its own, whether or not its
          # class declares them: all but plain sums and products, and the
          # plumbing between nodes.
          def self.settings?(n)
            case n
            when GraphNode::Strip, MB::Sound::Envelope, MB::Sound::Tone, MB::Sound::Notes::Glide then true
            when GraphNode::Mixer, GraphNode::Multiplier, GraphNode::BinaryOperation then false
            when GraphNode::MapNode then !n.derived?
            else n.respond_to?(:sources) && (Container.holder(n).is_a?(GraphNode::Declared) || !n.class.name.to_s.match?(PLUMBING))
            end
          end

          # True if the levels of a sum into input +port+ of +n+ are named by
          # it (:"sine/phase_mod/tone.amount"), not as a `mix` of their own: any
          # but an audio input, and lp4's, as since live knobs M3b
          # (:"lp4/input/saw.level").  A sum into another node's audio input is
          # a `mix` (his K18), and declaring that node doesn't change it.
          def self.input_levels?(n, port) = n.is_a?(GraphNode::FourPole) || !audio?(port)

          # True for an audio input, whose cables are levels; a parameter's are
          # amounts.
          def self.audio?(port) = port.match?(GraphNode::Traversable::MAIN_INPUT)

          # Names +names+ (Strings) and every place on the way to them, as a
          # Set: :"low/lp4" also takes "low".
          def self.beginnings(names)
            names.each_with_object(Set.new) { |n, set|
              set << n
              set << n while (n = n[/\A(.*)\/[^\/]*\z/, 1]) && !set.include?(n)
            }
          end

          # The path segments of input +port+ of +n+ where it is a parameter
          # (the declared one's, `segment[0]/time`), or nil.
          def self.parameter(n, port)
            return nil if port.match?(TRANSPARENT) || (n.is_a?(GraphNode::MapNode) && port == :base)
            h = Container.holder(n)
            d = h.port_parameter(port) if h.is_a?(GraphNode::Declared)
            return Name[d.to_sym].parts.map(&:to_s) if d
            role = n.respond_to?(:port_role) ? n.port_role(port) : (port.match?(GraphNode::Traversable::MAIN_INPUT) ? :main : :param)
            role == :param ? [port.to_s] : nil
          end

          private

          # Names every node reached from the graph's ends +tops+.
          def name_all(tops)
            @keys = {}.compare_by_identity
            @places = {}.compare_by_identity # (every node's that takes a word)
            @seen = {}.compare_by_identity
            @tops = {}.compare_by_identity # (a kit voice's own graph top: the voice's name names it)
            @kits = {} # (a voice's anchors => its kit's)
            # (each entry: node, anchor segments (names), route segments below them)
            walk(tops.map { |r| [r, [], [], true] }, @counts = Hash.new(0))
          end

          # Names what +list+ ([[node, anchors, route, root?], ...]) reaches,
          # depth-first in its order, counting words by place in +counts+.
          def walk(list, counts)
            stack = list.reverse
            until stack.empty?
              n, sc, pre, root = stack.pop
              next if @seen.key?(n)
              @seen[n] = true
              stack.concat(place(n, sc, pre, root, counts).select { |x, *| @inside.key?(x) && !@seen.key?(x) }.reverse)
            end
          end

          # Keys +n+ and returns the entries below it.
          def place(n, sc, pre, root, counts)
            if n.respond_to?(:builder_section) && (sec = n.builder_section)
              return section(sec, sc, pre, counts)
            end

            srcs = n.respond_to?(:sources) ? n.sources.to_a.reject { |_, x| x.is_a?(Numeric) } : []
            if n.is_a?(MB::Sound::Drums::Voice)
              # (a kit voice: its library name anchors what it plays,
              # :"drums/kick/mix/resonator.level")
              vs = sc + [n.name.to_s]
              @tops[GraphNode.climb_tee_tree(n.graph)] = true
              @kits[vs] = sc
              return srcs.map { |_, x| [x, vs, [], false] }
            end
            if n.respond_to?(:kit_part) && n.kit_part
              # (what voices of a kit share, an 808's metal: the kit's, by its
              # own word, whichever voice is built and reaches it first)
              sc = (@kits[sc] || sc) + [n.kit_part.to_s]
              pre = []
            end
            if Routes.settings?(n)
              key, own = key_of(n, sc, pre, counts)
              @keys[n] = @places[n] if @keyable.call(n)
              rel = own ? [own] : key.drop(sc.length)
              through = own ? [own] : pre
              return srcs.map { |port, x| [x, sc, (param = Routes.parameter(n, port)) ? rel + param : through, false] }
            end
            if !root && (own = anchor(n, sc))
              # (a node the code named that has no parameters, a library
              # method's named mix: an anchor for what feeds it; the output
              # itself never is, so a named instrument keeps short paths)
              return srcs.map { |_, x| [x, sc + [own], [], false] }
            end
            srcs.map { |_, x| [x, sc, pre, false] }
          end

          # [key segments, own name or nil] of keyable node or section +n+
          # at this place, noted in #keys.
          def key_of(n, sc, pre, counts)
            copy = Container.channel_twin(n, @places)
            own = anchor(n, sc)
            key = if (known = @given&.[](n)) then known.split('/')
                  elsif copy then @places[copy].split('/')
                  elsif own then sc + [own] # (a name is an anchor: never under a route)
                  else sc + pre + [counted(Container.route_word(n), sc + pre, counts)]
                  end
            @places[n] = path = key.join('/')
            (own ? @named : @worded) << path unless known || copy
            [key, own]
          end

          def counted(word, place, counts)
            at = (place + [word]).join('/')
            i = counts[at]
            i += 1 while taken?(at, i)
            counts[at] = i + 1
            if i == 0 && (spare = @spare[at])
              i = spare
              i += 1 while taken?(at, i)
            end
            i == 0 ? word : "#{word}[#{i}]"
          end

          # True if another synth holds the +i+th name +at+.
          def taken?(at, i) = !@used.nil? && @used.include?(i == 0 ? at : "#{at}[#{i}]")

          # The name node +n+ anchors a route with at +sc+
          # (Container.anchor_name), counted on where another synth of the
          # track has it: two synths that each name a `filter` have one each.
          def anchor(n, sc)
            own = Container.anchor_name(n, @tops)
            return own if own.nil? || @used.nil?

            at = (sc + [own]).join('/')
            @anchors[at] ||= begin
              i = 0
              i += 1 while taken?(at, i)
              i == 0 ? own : "#{own}[#{i}]"
            end
          end

          # A builder's section: its key, then its audio inputs
          # (transparent: in its place; first, since a block is handed the
          # input too, `sig.blend(0.3) { |s| s.reverb }`, and what feeds the
          # builder isn't inside it), the nodes given for its settings
          # (under their names), and those its block built.
          def section(sec, sc, pre, counts)
            return [] if @keys.key?(sec)

            key, own = key_of(sec, sc, pre, counts)
            @keys[sec] = @places[sec]
            rel = own ? [own] : key.drop(sc.length)
            through = own ? [own] : pre
            sec.inputs.map { |x| [x, sc, through, false] } +
              sec.given_nodes.map { |name, x| [x, sc, rel + [name.to_s], false] } +
              sec.block_nodes.map { |x| [x, sc, rel, false] }
          end
        end
      end
    end
  end
end
