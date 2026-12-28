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
            when MB::Sound::Notes::StruckAccent then false # (its accent's are the settings)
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
              set << n until (n = Name.cut(n).first).empty? || set.include?(n)
            }
          end

          # { parameter or port => its path segments } (.parameter).
          SEGMENTS = {}
          private_constant :SEGMENTS

          # The path segments of input +port+ of +n+ where it is a parameter
          # (the declared one's, `segment[0]/time`), or nil.
          def self.parameter(n, port)
            return nil if port.match?(TRANSPARENT) || (n.is_a?(GraphNode::MapNode) && port == :base)
            h = Container.holder(n)
            d = h.port_parameter(port) if h.is_a?(GraphNode::Declared)
            return SEGMENTS[d] ||= Name[d.to_sym].parts.map(&:to_s).freeze if d
            role = n.respond_to?(:port_role) ? n.port_role(port) : (port.match?(GraphNode::Traversable::MAIN_INPUT) ? :main : :param)
            role == :param ? SEGMENTS[port] ||= [port.to_s].freeze : nil
          end

          private

          # Names every node reached from the graph's ends +tops+.
          def name_all(tops)
            @keys = {}.compare_by_identity
            @places = {}.compare_by_identity # (every node's that takes a word)
            @seen = {}.compare_by_identity
            @tops = {}.compare_by_identity # (a kit voice's own graph top: the voice's name names it)
            @kits = {} # (a voice's anchors => its kit's)
            walk(tops, @counts = Hash.new(0))
          end

          NO_WORDS = [].freeze
          private_constant :NO_WORDS

          # Names what +tops+ reach, depth-first in their order, counting words
          # by place in +counts+.  What waits is four lists side by side: a
          # node, its anchor segments (names), the route segments below them,
          # and whether it is one of the graph's ends.  (A route is walked
          # several times for every line typed: an Array for each edge was a
          # tenth of a build.)
          def walk(tops, counts)
            nodes = @waiting = tops.reverse
            anchors = @anchors_of = nodes.map { NO_WORDS }
            routes = @routes_of = nodes.map { NO_WORDS }
            roots = nodes.length # (the ends still waiting, at the bottom)
            until nodes.empty?
              root = nodes.length <= roots
              roots -= 1 if root
              n = nodes.pop
              sc = anchors.pop
              pre = routes.pop
              next if @seen.key?(n)

              @seen[n] = true
              from = nodes.length
              place(n, sc, pre, root, counts)
              # (the first one named is the first one taken)
              to = nodes.length - 1
              while from < to
                nodes[from], nodes[to] = nodes[to], nodes[from]
                anchors[from], anchors[to] = anchors[to], anchors[from]
                routes[from], routes[to] = routes[to], routes[from]
                from += 1
                to -= 1
              end
            end
          end

          # Has #walk take +x+ next, below anchors +sc+ and route +pre+.
          def enter(x, sc, pre)
            return if !@inside.key?(x) || @seen.key?(x)
            @waiting << x
            @anchors_of << sc
            @routes_of << pre
          end

          # #enter for each of +n+'s sources.
          def enter_sources(n, sc, pre)
            n.sources.each_value { |x| enter(x, sc, pre) unless x.is_a?(Numeric) } if n.respond_to?(:sources)
          end

          # Keys +n+ and enters what is below it.
          def place(n, sc, pre, root, counts)
            if n.respond_to?(:builder_section) && (sec = n.builder_section)
              return section(sec, sc, pre, counts)
            end

            if n.is_a?(MB::Sound::Drums::Voice)
              # (a kit voice: its library name anchors what it plays,
              # :"drums/kick/mix/resonator.level")
              vs = sc + [n.name.to_s]
              @tops[GraphNode.climb_tee_tree(n.graph)] = true
              @kits[vs] = sc
              return enter_sources(n, vs, NO_WORDS)
            end
            if n.respond_to?(:kit_part) && n.kit_part
              # (what voices of a kit share, an 808's metal: the kit's, by its
              # own word, whichever voice is built and reaches it first)
              sc = (@kits[sc] || sc) + [n.kit_part.to_s]
              pre = NO_WORDS
            end
            if Routes.settings?(n)
              rel, own = key_of(n, sc, pre, counts)
              @keys[n] = @places[n] if @keyable.call(n)
              return unless n.respond_to?(:sources)
              through = own ? rel : pre
              n.sources.each { |port, x| enter(x, sc, (param = Routes.parameter(n, port)) ? rel + param : through) unless x.is_a?(Numeric) }
              return
            end
            if !root && (own = anchor(n, sc))
              # (a node the code named that has no parameters, a library
              # method's named mix: an anchor for what feeds it; the output
              # itself never is, so a named instrument keeps short paths)
              return enter_sources(n, sc + [own], NO_WORDS)
            end
            enter_sources(n, sc, pre)
          end

          # [the segments of keyable node or section +n+'s key past its
          # anchors +sc+, its own name or nil] at this place, the key noted in
          # #places.
          def key_of(n, sc, pre, counts)
            copy = Container.channel_twin(n, @places)
            own = anchor(n, sc)
            if (known = @given&.[](n) || (copy && @places[copy]))
              @places[n] = known
              return [own ? [own] : Name.segments(known).drop(sc.length), own]
            end
            if own # (a name is an anchor: never under a route)
              @named << (@places[n] = [*sc, own].join('/'))
              return [[own], own]
            end

            word = counted(Container.route_word(n), at = [*sc, *pre], counts)
            rel = pre + [word]
            @worded << (@places[n] = (at << word).join('/'))
            [rel, nil]
          end

          # +word+ numbered on where +place+ (its segments, a list of the
          # caller's own) has one already.
          def counted(word, place, counts)
            at = (place << word).join('/')
            place.pop
            i = counts[at]
            i += 1 while taken?(at, i)
            counts[at] = i + 1
            if i == 0 && (spare = @spare[at])
              i = spare
              i += 1 while taken?(at, i)
            end
            Name.numbered(word, i)
          end

          # True if another synth holds the +i+th name +at+.
          def taken?(at, i) = !@used.nil? && @used.include?(Name.numbered(at, i))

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
              Name.numbered(own, i)
            end
          end

          # A builder's section: its key, then its audio inputs
          # (transparent: in its place; first, since a block is handed the
          # input too, `sig.blend(0.3) { |s| s.reverb }`, and what feeds the
          # builder isn't inside it), the nodes given for its settings
          # (under their names), and those its block built.
          def section(sec, sc, pre, counts)
            return if @keys.key?(sec)

            rel, own = key_of(sec, sc, pre, counts)
            @keys[sec] = @places[sec]
            through = own ? rel : pre
            sec.inputs.each { |x| enter(x, sc, through) }
            sec.given_nodes.each { |name, x| enter(x, sc, rel + [name.to_s]) }
            sec.block_nodes.each { |x| enter(x, sc, rel) }
          end
        end
      end
    end
  end
end
