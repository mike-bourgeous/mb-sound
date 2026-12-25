require_relative 'inspect'

module MB
  module Sound
    module GraphNode
      # Methods related to building and traversing node graphs.  Classes should
      # include this if they want to have #sources, #graph, #graph_edges, and
      # similar methods.
      module Traversable
        include Inspect # one-line #inspect (ux-fix-1)

        # Overridden by users of this mixin to return the inputs to the current
        # object.  For example, a Mixer will return a list of objects that are
        # added together by that mixer, as well as any constant DC offset
        # applied.
        #
        # See #graph for a method that returns every source feeding into this
        # node.
        def sources
          {}
        end

        # The node's named inputs, for introspection (e.g. a future UI): the
        # same as #sources.  Typed ports (with roles and types) are in
        # #port_info; side outputs in GraphNode::Ports#ports.
        def inputs
          sources
        end

        # The three port types (racks, design/notes/racks.md): samples
        # (:audio), values read as parameters (:control), and events at
        # exact times (:notes; MIDI streams, sources, clips).
        PORT_TYPES = [:audio, :control, :notes].freeze

        # Input names that are a node's main signal (role :main): its
        # input(s), channels, and voices.  Other names are parameters
        # (:param), except sidechains (:side); an output's edge from the
        # node that owns it (a Synth's Output, a Tee's Branch) is :main
        # whatever its name.
        MAIN_INPUT = /\A(input|in|sig|signal|source|stream|body|channel|voice|owner|inputs|allocator|parent|sources)(_\d+)*\z/

        # { word => [nil, :word_1, :word_2, ...] }, filled as asked for (.port).
        PORTS = Hash.new { |h, word| h[word] = [] }
        private_constant :PORTS

        # The name of input +i+ of the inputs called +word+ (:input and 2 give
        # :input_2), made once: a graph's walks ask every node for its #sources.
        def self.port(word, i) = PORTS[word][i] ||= :"#{word}_#{i}"

        # Side inputs (role :side).
        SIDE_INPUT = /\A(side|sidechain)(_\d+)*\z/

        # The type of what this object outputs: :audio for graph nodes,
        # :notes for MIDI streams, sources, and transforms, :control for
        # constants, knobs, and note-derived values (see PORT_TYPES).  An
        # audio node read as a parameter is a :control edge (#port_info).
        def port_type
          :audio
        end

        # The role of input +name+ (a key of #sources): :main, :side, or
        # :param (overridden by nodes whose inputs are named otherwise).
        def port_role(name)
          return :side if name.match?(SIDE_INPUT)
          return :main if name.match?(MAIN_INPUT)
          :param
        end

        # True if input +name+ is being read (overridden by nodes that skip
        # inputs, e.g. while muted).
        def port_active?(name)
          true
        end

        # Typed ports for inspection (the racks project's protocol;
        # design/notes/racks.md):
        #
        #     {
        #       in: [{ name:, type: :audio/:control/:notes, role: :main/:side/:param/:feedback, source:, active: }, ...],
        #       out: [{ name:, type: }, ...],
        #     }
        #
        # Built from #sources (parameters are :control edges, whatever
        # feeds them), #feedback_sources (role :feedback), and the
        # outputs; nodes with side outputs add them (GraphNode::Ports).
        # #sources and #inputs keep their return values.
        def port_info
          { in: input_port_info, out: output_port_info }
        end

        # The :in part of #port_info.
        def input_port_info
          list = sources.map { |name, src|
            role = Traversable.owner_edge?(self, src) ? :main : port_role(name)
            Traversable.port_entry(self, name, src, role)
          }
          list + feedback_sources.map { |name, src| Traversable.port_entry(self, name, src, :feedback) }
        end

        # The :out part of #port_info: one entry per output (:out for a
        # single output, :out_1, :out_2, ... for several).
        def output_port_info
          outs = respond_to?(:outputs) ? Array(outputs.to_a) : [self]
          return [{ name: :out, type: port_type }] if outs.length <= 1

          outs.each_with_index.map { |o, idx|
            { name: :"out_#{idx + 1}", type: o.equal?(self) ? port_type : Traversable.port_type_of(o) }
          }
        end

        # The output port type of any graph value: Traversable objects say
        # (#port_type); numbers are :control; Clips, Notes, and Seqs are
        # :notes; anything else :audio.
        def self.port_type_of(obj)
          case obj
          when Traversable then obj.port_type
          when Numeric then :control
          when MB::Sound::Notes, MB::Sound::Sequence::Clip, MB::Sound::Sequence::Seq then :notes
          else :audio
          end
        end

        # The node's parameters by name: its :param inputs (see #port_info),
        # as numbers for constants and as the nodes given otherwise (a knob
        # reader, an LFO).  Nodes with a parameter API of their own
        # override it (ChannelMixer).  See #param_info for ranges and units.
        def params
          sources.each_with_object({}) do |(name, src), h|
            next unless port_role(name) == :param && !Traversable.owner_edge?(self, src)
            src = Traversable.what_it_reads(src)
            h[name] = src.is_a?(Constant) ? src.constant : src
          end
        end

        # #params as frozen values for painters and other threads: a frozen
        # Hash { name => ParamValue }.  Each ParamValue is deep-frozen
        # (Ractor-shareable): +value+ is the number for constants and knobs
        # (their current value) and nil for parameters fed by other nodes
        # (+detail+ names the node), +type+ the edge type (:control, or
        # :notes), +unit+/+range+ where known (Constants, knobs, declared
        # ChannelMixer params), +label+ a knob's name.  Reads settings only
        # (never samples, no render lock), so a poll thread may call it.
        def param_info
          info = sources.each_with_object({}) do |(name, src), h|
            next unless port_role(name) == :param && !Traversable.owner_edge?(self, src)
            h[name] = Traversable.describe_param(src, param_range(name))
          end
          info.freeze
        end

        # Everything a panel needs to draw this node at rest, as one frozen
        # value (see Params): its class, name, #param_info, and
        # #preview_data.  Safe to take from a poll thread; previews are a
        # pure function of it (Plot::Panels.preview).
        def param_snapshot
          name = respond_to?(:named?) && named? ? Internal.plain_copy(graph_node_name.to_s) : nil
          Params.new(node_class: self.class, name: name, values: param_info, preview: Internal.plain_copy(preview_data))
        end

        # Settings a panel preview needs beyond #param_info (a filter's type
        # and sample rate, a shaper's mode), as a Hash of plain values, or
        # nil (the default).  #param_snapshot keeps a deep-frozen copy
        # (Internal.plain_copy: a node or a Proc in it raises TypeError).
        def preview_data
          nil
        end

        # The range of parameter +name+, if the node knows it (nil by
        # default).
        def param_range(name)
          nil
        end

        # Draws a picture of the node at rest that only the node can compute
        # (a filter's response, a shaper's transfer curve) onto +chart+ (a
        # Plot::ChartBuilder), returning the chart, or nil if the node has
        # none.  A convenience for Plot::Panels.preview(self.class,
        # param_snapshot, chart), which is a pure function of the frozen
        # snapshot (painters call that with a snapshot taken on a poll
        # thread).  See Plot.preview.
        def plot_preview(chart)
          MB::Sound::Plot::Panels.preview(self.class, param_snapshot, chart)
        end

        # One parameter of #param_info (deep-frozen; see there).
        ParamValue = Data.define(:value, :type, :unit, :range, :label, :detail)

        # A node's frozen parameter snapshot (#param_snapshot): its class,
        # name String (nil if unnamed), #param_info Hash, and #preview_data (frozen Hash or
        # nil).
        Params = Data.define(:node_class, :name, :values, :preview) do
          # The numeric value of parameter +name+ (nil if a node drives it).
          def [](name)
            values[name]&.value
          end
        end

        # The node a parameter reads, for showing it: past Tees, and past a
        # builder's setting or a number worked out from a knob (live knobs
        # M5) to the knob, number, or signal behind it.
        def self.what_it_reads(v)
          4.times do
            v = GraphNode.climb_tee_tree(v)
            v = case v
                when BuilderSection::Setting then v.declared_value
                when FromHeld then v.reads || (return v)
                else return v
                end
          end
          v
        end

        # One #param_info entry for value +v+ (frozen).
        def self.describe_param(v, range = nil)
          range = Internal.plain_copy(range)
          v = what_it_reads(v) # (a node shared through a Tee: the node itself)
          case v
          when Numeric
            ParamValue.new(value: v, type: :control, unit: nil, range: range, label: nil, detail: nil)
          when Constant
            ParamValue.new(value: v.constant, type: :control, unit: Internal.plain_copy(v.unit), range: range || Internal.plain_copy(v.range), label: nil, detail: nil)
          when Knob::Reader, Knob
            k = ValueSource.knob_of(v)
            ParamValue.new(value: k.value, type: :control, unit: Internal.plain_copy(k.spec.unit), range: range || Internal.plain_copy(k.spec.range), label: k.name, detail: Internal.plain_copy(k.to_s))
          else
            type = port_type_of(v)
            ParamValue.new(value: nil, type: type == :notes ? :notes : :control, unit: nil, range: range,
              label: v.respond_to?(:named?) && v.named? ? Internal.plain_copy(v.graph_node_name.to_s) : nil, detail: Internal.plain_copy(words_of(v)))
          end
        end

        # Short DSL words for node +v+ (a param's input, as the sound
        # panes show it: "knob cut × lfo", "notes frequency", "2 bars
        # jumps"): its name, a knob, a number, products and sums one level
        # deep, its recipe's method name or a tone's wave, else its type
        # name in lower-case words; never a class name (omnibus15).
        def self.words_of(v, depth = 1)
          v = GraphNode.climb_tee_tree(v)
          case v
          when Numeric then MB::M.sigfigs(v.to_f, 3).to_s
          when Constant then MB::M.sigfigs(v.constant.to_f, 3).to_s
          when Knob::Reader then "knob #{v.knob.name}"
          when Knob then "knob #{v.name}"
          else
            # (`2 ** lfo`, `x / 3`: the operands' words, never the node ids
            # of their generated names; sound-design-nav-1)
            if v.is_a?(BinaryOperation) && !v.named?
              a, b = v.sources.values_at(:input, :operand)
              return depth > 0 ? "#{words_of(a, depth - 1)} #{v.operator} #{words_of(b, depth - 1)}" : (v.operator == '**' ? 'a power' : 'a quotient')
            end
            return v.graph_node_name.to_s if v.respond_to?(:named?) && v.named?
            if depth > 0 && (v.is_a?(Multiplier) || v.is_a?(Mixer))
              parts = (v.is_a?(Multiplier) ? v.multiplicands : v.summands).map { |m| words_of(m, depth - 1) }
              c = v.constant
              parts.unshift(MB::M.sigfigs(c.to_f, 3).to_s) if c.is_a?(Numeric) && c != (v.is_a?(Multiplier) ? 1 : 0)
              return parts.join(v.is_a?(Multiplier) ? ' × ' : ' + ')
            end
            rec = v.instance_variable_defined?(:@graph_recipe) ? v.instance_variable_get(:@graph_recipe) : nil
            name = rec.respond_to?(:call) && rec.call.respond_to?(:name) ? rec.call.name : nil
            name = nil if name && !name.to_s.match?(/\A[a-z_]/) # (operators: their words below)
            name ||= v.wave_type if v.is_a?(MB::Sound::Tone)
            return name.to_s if name

            t = v.respond_to?(:node_type_name) ? v.node_type_name.to_s : ''
            t = v.to_s.split('/', 2).last.to_s if t.match?(/\A(Port|Tempo Hz)\z/) # (a timeline port: "2 bars.jumps")
            t = t.tr('.', ' ').gsub(/([a-z\d])([A-Z])/, '\\1 \\2').downcase
            t.empty? ? 'a node' : t
          end
        end

        # True if +src+ is the multi-output node that +node+ is an output of.
        def self.owner_edge?(node, src)
          return false if src.equal?(node) || src.is_a?(Numeric) || !src.respond_to?(:outputs)
          outs = src.outputs
          outs.respond_to?(:any?) && outs.any? { |o| o.equal?(node) }
        rescue NotImplementedError
          false
        end

        # One :in entry of #port_info for +node+'s input +name+ fed by
        # +src+ with +role+.
        def self.port_entry(node, name, src, role)
          src_type = port_type_of(src)
          type =
            if src_type == :notes
              :notes
            elsif role == :param || role == :feedback && src_type == :control
              :control
            else
              src_type
            end
          { name: name, type: type, role: role, source: src, active: node.port_active?(name) }
        end

        # Returns a Hash with backward-pointing sources.  Keys are source names,
        # values are source nodes.  These sources are not used when building or
        # ordering the node #graph or #graph_ranks.
        #
        # TODO: this is progress, but we still need a better way of representing
        # feedback in a node graph.
        def feedback_sources
          @feedback_sources ||= {}.freeze
        end

        # Merges the Hash of +sources+ to the feedback source list, replacing any
        # sources of the same name.  Keys are source names, values are source
        # nodes.
        def with_feedback(sources)
          @feedback_sources ||= {}
          @feedback_sources = @feedback_sources.merge(sources).freeze
          self
        end

        # Returns an Array with the port name and source name or object ID (if
        # no name) of all sources for this node, for use in generating
        # descriptions of the node.
        def source_names
          sources.map { |name, src| "#{name}: #{make_source_name(src)}" }
        end

        # Returns a list of all nodes feeding into this node, either directly or
        # indirectly, plus this node itself, without duplication.  Also may
        # include numeric values used as parameters to some of the nodes.
        #
        # Entries in the returned list should be in order of increasing distance
        # from this node, but if there are loops in the graph this is not
        # guaranteed.
        def graph(include_tees: true)
          MB::Sound::GraphNode.graph(self, include_tees: include_tees)
        end

        # Returns a Hash from source node to a Set of destination node/port name
        # tuples describing all connections upstream of this graph node.
        #
        # If +:feedback+ is true, then only backward-pointing feedback edges are
        # returned.  If false, then only normal edges are returned.
        #
        # Example output shape:
        #     {
        #       Constant => Set.new([[Tone, :frequency]])
        #       Tone => Set.new([[Filter, :cutoff], [Filter, :quality]])
        #     }
        def graph_edges(include_tees: true, feedback: false)
          edges = {}

          graph(include_tees: include_tees).each do |dest|
            if feedback
              next unless dest.respond_to?(:feedback_sources)
            else
              next unless dest.respond_to?(:sources)
            end

            list = feedback ? dest.feedback_sources : dest.sources

            list.each do |name, s|
              s = s.round if s.is_a?(Numeric) && s.respond_to?(:round) && s.round == s

              unless include_tees
                s = MB::Sound::GraphNode.climb_tee_tree(s)
              end

              edges[s] ||= Set.new
              edges[s] << [dest, name]
            end
          end

          edges
        end

        # Separates the graph into ranks based on distance
        # from this node.  Ignores Numeric sources in the graph.  Returns an
        # Array of Arrays of nodes.
        def graph_ranks(include_tees: true)
          MB::Sound::GraphNode.graph_ranks(self, include_tees: include_tees)
        end

        # Looks for the first source node within the graph feeding into this node
        # with the given name.
        def find_by_name(name)
          graph.find { |s| s.respond_to?(:graph_node_name) && s.graph_node_name == name }
        end

        # Returns all nodes within this nodes input graph matching the given
        # name.
        def find_all_by_name(name)
          graph.select { |s| s.respond_to?(:graph_node_name) && s.graph_node_name == name }
        end

        # Draws this node's graph by rank in the terminal (a Plot::Graph:
        # boxes from the inputs on the left to this node on the right, typed
        # wires, constants inline, feedback under the boxes), shown when the
        # console prints it.  Options as Plot.graph: +title+, +max_boxes+.
        # See design/notes/drawing.md.
        #
        #     110.hz.saw.lp4(1200).draw
        #     110.hz.saw.lp4(1200).draw.save('lp4.txt')
        #
        # With +waves: true+ every box is a scope: what each module puts out
        # over a few periods of the note, all at the same instants, shapers
        # and filters with their curves (a Plot::Wiring::View, which can
        # show one box with its neighbors or one box large).  The sound
        # comes from a second copy, so this never touches what plays; a
        # graph that can't be copied (a live input, a Ruby block) is drawn
        # without waves, with a note saying why.
        #
        #     110.hz.fm(220.hz.sine.at(500)).draw(waves: true)
        #     L.inst.house_bass.(seq(A1).n1).draw(waves: true).near(:lp4)
        #     110.hz.sine.at(4).softclip(0.25, 1).draw(waves: true).lens
        def draw(waves: false, **opts)
          return MB::Sound::Plot.graph(self, **opts) unless waves

          begin
            MB::Sound::Plot::Wiring::View.new(MB::Sound::Plot.wiring(self, **opts.slice(:title, :max_boxes)))
          rescue StandardError => e # (what a copy raises as it plays is this graph's, not the drawing's)
            why = e.is_a?(MB::Sound::Plot::Wiring::CopyError) ? e.message : "#{e.class}: #{e.message.lines.first.to_s.strip}"
            MB::Sound::Plot.graph(self, note: "(no waves: #{why})", **opts)
          end
        end
      end
    end
  end
end
