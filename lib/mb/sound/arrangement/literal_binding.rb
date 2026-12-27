require 'prism'

module MB
  module Sound
    class Arrangement
      # Live literals (envelope-view-1; design/notes/sound_design_ui.md,
      # Live literals): a number written in a track's patch (a literal
      # like `resonance: 0.25`, an envelope time) or a graph document's
      # param that no knob drives becomes turnable.  `bind :bass, lp4:
      # :resonance` makes a knob (:"bass/resonance", ranged from the Param
      # names table at the literal's value), and the track's patch is
      # built again with `knob(:"bass/resonance")` in that argument's place
      # (Recipe.substituting: the same block runs, the call gets the knob)
      # and swapped in at the track's launch point, keeping its routing,
      # through the journal (undoable: the old patch and graph come back;
      # replayed from takes, since the line names the literal by where its
      # call was made).  A document param is bound like a `preset` keyword
      # (`preset :dnb_reese, midi: c, cutoff: :"bass/cutoff"`).
      #
      # The new graph takes the old one's running state on the swap frame
      # (Session::Carry, sound-design-2: held notes play on with their
      # phases, envelope stages and levels, and filter states; delays and
      # reverbs start fresh behind a short crossfade).
      module LiteralBinding
        # Where a literal is: +kind+ :call (an argument of a recorded DSL
        # call: +call_name+ its method's name, +nth+ which of the patch's calls of that
        # name (in the order the patch makes them), +key+ (Recipe.key_of), +slot+ [:arg, index]
        # or [:kw, name]) or :document (a graph document's param: +document+
        # its name), +param+ the param's name, +value+ the literal.
        #
        # Since sound-design-2 a slot may end in a path into a list
        # argument ([:arg, 0, [1, 1]]: the second segment's time of
        # `env([[level, time, curve], ...])`), and the call may be a chained
        # setter's (`.curve(release: 30)`, a config call of the node);
        # +arg+ is the argument's name in the call (:release), +param+ the
        # name the inspector and the knob use (:release_curve).
        #
        # Since editability-1 a slot may also name a setting the call's code
        # didn't write (Note 15's "given by a chained call with no name"):
        # [:kw, name] for a keyword of the DSL method left at its default
        # (`filter(:highpass, cutoff: 150)`'s quality, a unison's spread),
        # [:kw, name, [key]] for a member of a Hash argument
        # (`tr909(c, kick: { tune: 50 })`, written or not), [:recv] for
        # the receiver Pitch (`4.8.hz.lfo`'s frequency), and [:after,
        # setter] for a setter applied to the call's result (a tone's
        # starting phase, `with_phase`).  +mode+ is :live (the patch is
        # given knob(...) there and follows it) or :build (the patch is
        # given the knob's value while it builds, GraphNode.build_value,
        # so the knob is a build knob of the track: each turn rebuilds it,
        # its state carried; the same samples by construction).  Settings
        # the code didn't write bind :build, as do written ones a knob
        # can't move (read once while building: a softclip's threshold).
        # +range+ is a range the code declared for the setting (a kit
        # voice's `(lo..hi).at(default)` knob; .kit_range), or nil.
        Target = Data.define(:kind, :call_name, :nth, :key, :slot, :param, :value, :document, :arg, :mode, :range) do
          def initialize(kind:, call_name:, nth:, key:, slot:, param:, value:, document:, arg: nil, mode: :live, range: nil)
            super(kind: kind, call_name: call_name, nth: nth, key: key, slot: slot, param: param, value: value, document: document, arg: arg || param, mode: mode, range: range)
          end

          # True if the patch is given the knob's value while it builds
          # (see the class description).
          def build? = mode == :build
        end

        # A literal that can't be bound, with the reason.
        class Error < ArgumentError; end

        # A setting of a library effect in a track's effect insert: its
        # declared params are what turns (.insert_bind).
        class LibraryEffect < Error; end

        # Values that count as literals: numbers, pitches, fixed lengths in
        # seconds or samples (not Durations: they follow the tempo).
        def self.literal?(v)
          return false if v.is_a?(GraphNode) && !v.is_a?(Pitch)
          return v.fixed? if v.is_a?(Length::Seconds) || v.is_a?(Length::Samples)
          return false if v.is_a?(Sequence::Duration)
          v.is_a?(Numeric) || v.is_a?(Pitch)
        end

        # Settings whose Decibels mean a reduction ({ method => [params] }:
        # `tremolo(depth: 12.db)` and -12.db are both 12 dB down; a node
        # there gives the trough's linear gain), so a knob in their place
        # holds that gain (.normal_value; live-params-2: the knob held 3.98,
        # 12.db's gain, and the trough went up instead of down).
        REDUCTIONS = { tremolo: %i[depth], trem: %i[depth], amplitude_modulation: %i[depth], duck: %i[amount], sidechain_duck: %i[amount] }.freeze

        # +value+ of setting +param+ of DSL method +method+ as a knob in its
        # place holds it: a reduction's Decibels as the trough's gain
        # (-12.db for 12.db of reduction; REDUCTIONS), else +value+.
        def self.normal_value(method, param, value)
          return value unless value.is_a?(Decibels) && REDUCTIONS[method.to_sym]&.include?(param.to_sym)

          (-Decibels.reduction_db(value, param.to_s)).db
        end

        # Knob node +node+ in the unit of literal +literal+, as the setting
        # reads it: a length in samples marked as samples, a length in
        # seconds as seconds (a rate given as a length is its period, a
        # Dust's or a Drift's), else +node+ (Hz for a Pitch, a gain for
        # Decibels: what a plain node means there).  live-params-2: a plain
        # knob for `delay(40.samples)` was read as 40 seconds.
        def self.signal_of(literal, node)
          case literal
          when Length::Samples then node.samples
          when Length::Seconds then node.seconds
          else node
          end
        end

        # Param names that count things (voices, copies, taps, ...): read
        # once while a patch builds, so an Integer given to one is shown
        # read-only, never bound (the maintainer, 2026-10-27).
        COUNT_NAMES = %i[voices spares count copies taps bands steps stages order lanes size n release_at output_channels max_grains seed].freeze

        # True for a count-like literal (see COUNT_NAMES; also names the
        # Param names table ranges in Integer steps).
        def self.count?(param, value)
          return false unless value.is_a?(Integer)
          return true if COUNT_NAMES.include?(param)
          r = Param.name_entry(param)&.dig(:range)
          r.is_a?(Range) && r.begin.is_a?(Integer)
        end

        # (see #keys_of; WeakMap keys compare by identity)
        KEYS_BY_NODES = ObjectSpace::WeakMap.new
        NAMES_BY_NODES = ObjectSpace::WeakMap.new
        EMPTY_KEYS = [].freeze

        module_function

        # The nodes of graph +roots+, each once (UI::Inspect.nodes_of's
        # walk: a root that isn't a GraphNode but has sources, a ChannelMixer
        # like a preset's final Pan, is walked through GraphNode.graph;
        # editability-1: before, tine_piano's graph was its Pan alone, so
        # bind found none of its calls, "env isn't in the track's graph").
        def nodes(roots)
          return GraphNode.graphs(roots).uniq(&:__id__) if roots.all? { |r| r.respond_to?(:graph) }
          roots.flat_map { |r| [r, *UI::Inspect.nodes_of(r)] }.uniq(&:__id__)
        end

        # The graph Document graph +roots+ were loaded from, or nil: a
        # root's own, else the recorded bundle's a root is an output of (a
        # preset ending in a stereo bundle, `.pan(...)`, keeps its Document
        # on the Channels bundle, while the roots are the Pan behind it;
        # editability-1: tine_piano and tine_crunch weren't known as
        # presets).
        def document(roots)
          roots.each do |r|
            d = GraphIO.document_of(r)
            return d if d
            b = GraphNode::Recipe.bundle_of(r)
            d = b && GraphIO.document_of(b)
            return d if d
          end
          nil
        end

        # The recorded Call that made +node+, or nil.
        #
        # A node a per-channel call made (an lp4 on a stereo bundle: the
        # call is recorded on the bundle it returned) gives that bundle's
        # call, and a unison's mixer its unison call (sound-design-nav-1;
        # GraphNode::ChannelGroup#bundle, ChannelMixer::Unison#recipe_bundle).
        #
        # A channel taken out of a bundle is recorded as `bundle[1]` (an
        # effect's output in `fx` on a stereo sound; Recipe.note_elements):
        # what made it is the bundle's call, if that is recorded.
        def call_of(node)
          own = own_call_of(node)
          return own if own && own.name != :[]

          bundle_call_of(node) || own
        end

        # True if +node+ has a recorded call of its own (not its bundle's).
        def own_call?(node) = !own_call_of(node).nil?

        def own_call_of(node)
          node.instance_variable_defined?(:@graph_recipe) ? node.instance_variable_get(:@graph_recipe)&.call : nil
        end

        def bundle_call_of(node)
          bundle = node.respond_to?(:recipe_bundle) ? node.recipe_bundle : node.respond_to?(:channel_group) && node.channel_group&.bundle
          bundle ||= GraphNode::Recipe.bundle_of(node)
          return nil unless bundle && !bundle.equal?(node) && bundle.instance_variable_defined?(:@graph_recipe)
          bundle.instance_variable_get(:@graph_recipe)&.call
        end

        # The call keys of +method+'s calls in graph +roots+, in the order
        # the patch made them (by Call#seq: the same from any root, and when
        # the patch builds again).
        #
        # A caller's +all+ (.nodes(roots), which callers keep while they look
        # up a graph's params: the inspector's binds per graph) gets every
        # method's keys from one walk, kept for that Array (fuzz-fixes-2:
        # a walk of the whole graph per param made the inspector's binds
        # quadratic, about 1.8 million #call_of calls in
        # inspect_editability_spec, where a kit has 30-60 settings over
        # hundreds of nodes).
        def keys_of(roots, method, all: nil)
          return (KEYS_BY_NODES[all] ||= keys_by_method(all)).fetch(method, EMPTY_KEYS) if all

          keys_by_method(nodes(roots)).fetch(method, EMPTY_KEYS)
        end

        # { method => call keys in the order the patch made them } over
        # +nodes+ (see #keys_of).
        def keys_by_method(nodes)
          seqs = Hash.new { |h, m| h[m] = {} }
          nodes.each do |n|
            (calls_of(n) + bundle_calls(n)).each do |c|
              k = GraphNode::Recipe.key_of(c) or next
              s = seqs[c.written || c.name]
              s[k] = c.seq if s[k].nil? || c.seq < s[k]
            end
          end
          seqs.transform_values { |s| s.sort_by { |_, seq| seq }.map(&:first).freeze }.freeze
        end

        # The recorded calls of bundles +node+ was made from, nearest first:
        # a call whose receiver is a recorded bundle (Channels, or a
        # multi-output result) leads to the call that made the bundle, and
        # so on.  Calls returning bundles (ping_pong, multitap, chorus, a
        # stereo softclip) are recorded on the bundle, which isn't in the
        # graph, so bind finds them through the nodes made from them
        # (fixes-1030: "no ping_pong in the track's graph").
        def bundle_calls(node)
          out = []
          c = call_of(node)
          while c && (r = c.receiver) && (!r.is_a?(GraphNode) || wave_call?(c)) && (rc = own_call_of(r)) && !out.any? { |x| x.equal?(rc) }
            out << rc
            c = rc
          end
          out
        end

        # The `unison` call behind +call+, one of the wave calls a unison
        # given without a block waits for (`v.hz.unison(3, detune: 0.12).saw`,
        # `.square.pwm(0.3).at(0.5)`): it takes the unison's own numbers.  Nil
        # for any other call, an effect on a unison that plays as saws too.
        def waiting_call(call)
          return nil unless wave_call?(call)

          call = own_call_of(call.receiver) while wave_call?(call)
          call
        end

        # True if +call+ gave a waiting unison its wave, or set one it had.
        def wave_call?(call)
          r = call&.receiver
          (r.is_a?(MB::Sound::Unison::Pending) || r.is_a?(MB::Sound::Unison::PendingChannels)) && r.wave_call?(call.name)
        end

        # The recorded calls of +node+: the call that made it, then its
        # chained setters' (config calls: `.curve(release: 30)`), in order.
        def calls_of(node)
          c = call_of(node) or return []
          own_call?(node) ? [c, *GraphNode::Recipe.config_of(node)] : [c]
        end

        # The chained calls that give a Tone its width.
        WIDTH_CALLS = %i[pwm skew pulse apulse].freeze

        # The Target for param +param+ of +node+ in graph +roots+ (see
        # Target), or raises Error saying why it can't be bound.  +all+ is
        # .nodes(roots) if the caller has it (it walks the graph).
        def target(roots, node, param, all: nil)
          param = param.to_sym
          if (doc = document_param(roots, node, param))
            return doc
          end

          if node.is_a?(Drums::Voice) || node.is_a?(Drums::Kit)
            kt = kit_target(roots, node, param, all: all) and return kt
          end

          call = call_of(node) or raise Error, (kit_internal(roots, node, param, all) || unrecorded(roots, param))
          # (a call reached through a bundle inside a graph document binds
          # like the document's own calls since editability-1; before, it
          # stayed fixed while the document's own calls bound: dnb_reese's
          # filter quality)
          # (a chained setter's argument: :release_curve is .curve(release: ...))
          # (a tone's own :width is its .pwm's, the number :width_pwm names:
          # shown apart, it was one number on two rows until a bind made
          # them one, and a surface's page lost a param)
          arg = param
          made = call # (the call that made the node)
          call = made = waiting_call(call) || call unless slot_of(call, param)
          unless slot_of(call, param)
            setters = calls_of(node).drop(1)
            if param == :width && node.is_a?(Tone) && (cc = setters.reverse_each.find { |c| WIDTH_CALLS.include?((c.written || c.name).to_sym) && slot_of(c, :width) })
              param = :"width_#{cc.written || cc.name}"
            end
            setters.reverse_each do |cc|
              m = (cc.written || cc.name).to_s
              next unless param.to_s.end_with?("_#{m}")
              a = param.to_s.delete_suffix("_#{m}").to_sym
              next unless slot_of(cc, a)
              call = cc
              arg = a
              break
            end
          end
          target_of_call(roots, call, param, arg, all: all, node: call.equal?(made) ? node : nil)
        end

        # The Target for argument +arg+ of recorded +call+ (named +param+;
        # see Target), or raises Error.
        def target_of_call(roots, call, param, arg = param, all: nil, node: nil)
          key = GraphNode::Recipe.key_of(call) or raise Error, "#{param}: this graph wasn't built by a track's patch (track :x { |clip| ... } makes one)"
          method = call.written || call.name
          mode = :live
          if (slot = slot_of(call, arg))
            value = slot_value(call, slot)
            # (a member of a Hash argument binds as a build knob: the method
            # may read it in Ruby arithmetic, so a knob node there could move
            # the samples; kits, whose voices read settings as nodes, bind
            # live through .kit_target)
            mode = :build if slot[0] == :kw && slot[2] && call.kwargs[slot[1]].is_a?(Hash)
          elsif node && (slot, value = unwritten_slot(call, node, arg))
            mode = :build
          else
            raise Error, "#{param} isn't an argument of #{method}(...) (a setting a chained call gave without a name)"
          end
          # (a tempo length binds as a build knob of the musical lengths: the
          # patch is given the length while it builds, so each turn
          # rebuilds; take-friction-3, the maintainer's "Stepped musical
          # values" for tempo knobs)
          tempo = value.is_a?(Sequence::Duration)
          mode = :build if tempo
          raise not_a_number(param, method, value, call) unless tempo || LiteralBinding.literal?(value)
          value = LiteralBinding.normal_value(method, arg, value)
          if LiteralBinding.count?(arg, value)
            raise Error, "#{param} of #{method} is a count (#{value}; read once while the patch builds): shown read-only, no knob"
          end
          nth = keys_of(roots, method, all: all).index(key) or raise Error, "#{method} isn't in the track's graph"
          Target.new(kind: :call, call_name: method, nth: nth, key: key, slot: slot, param: param, value: value, document: nil, arg: arg, mode: mode, range: range_in_call(call, arg))
        end

        # The range another argument of +call+ gives argument +arg+, or nil:
        # a drift starts inside its own range (`drift(range: -0.0007..0.0007,
        # from: 0)`), so a knob of -1..1 on it kept the track from building.
        def range_in_call(call, arg)
          return nil unless call.name == :drift && arg == :from
          r = call.kwargs.fetch(:range, -1.0..1.0)
          r if r.is_a?(Range) && [r.begin, r.end].all?(Numeric) && r.begin < r.end
        end

        # The Target for a drum kit voice's setting (editability-1, Note 15:
        # kits take their voices' settings as params): +node+ is a
        # Drums::Voice and +param+ its setting (:decay), or the Kit and
        # +param+ the voice's and the setting's names (:kick_decay, what
        # `bind :drums, tr909: :kick_decay` names).  The setting is a member
        # of the kit call's Hash for the voice (`tr909(c, kick: { decay:
        # 0.4 })`, written or not, under the name the code used, `bd:`),
        # bound :live (kit-live-1, the maintainer's "Yes, live kit knobs",
        # 2026-11-02; :build in editability-1): the kit is given the knob
        # and reads it as a node, so a turn sweeps the playing kit, and at
        # the setting's number the samples are the same within float
        # rounding (bit for bit for the tr909, tr808, and kit builder
        # settings measured; the 808's hats and cymbal take their own metal
        # bank for a knob tune, so their phases differ; drums.md).  A voice
        # that reads a setting once while building falls back to a build
        # binding (Arrangement#bind_probe; the editability guard fails for
        # shipped kits).  Nil if +node+ isn't in a recorded kit; raises
        # Error for a setting that isn't a number.
        def kit_target(roots, node, param, all: nil)
          all ||= nodes(roots)
          kit = node.is_a?(Drums::Kit) ? node : all.find { |n| n.is_a?(Drums::Kit) && n.voices.each_value.any? { |v| v.equal?(node) } }
          return nil unless kit
          call = own_call_of(kit) or return nil
          if node.is_a?(Drums::Voice)
            voice = node
            setting = param
          else
            vname = kit.voices.keys.sort_by { |k| -k.length }.find { |k| param.to_s.start_with?("#{k}_") } or return nil
            voice = kit.voices[vname]
            setting = param.to_s.delete_prefix("#{vname}_").to_sym
          end
          return nil unless voice.knobs.key?(setting) && !Drums::Voice::KIT_KNOBS.include?(setting)
          key = GraphNode::Recipe.key_of(call) or raise Error, "#{param}: this graph wasn't built by a track's patch (track :x { |clip| ... } makes one)"
          method = call.written || call.name
          name = :"#{voice.name}_#{setting}"
          value = voice.knobs[setting]
          if value.is_a?(GraphNode::Knob) && value.name
            # (a drum machine entry's track has a knob per drum setting
            # already, :"drums/kick/decay"; kit-tune-1)
            raise Error, "#{name} of #{method} is the track's knob #{value.name.inspect} already: turn #{value.name.inspect}, " \
                         "#{RubyValue.text(value.value) || value.value}, or learn #{value.name.inspect}"
          end
          raise not_a_number(name, method, value, nil) unless literal?(value)
          kw = call.kwargs.keys.find { |k| kit_voice_name(kit, call, k) == voice.name } || voice.name
          nth = keys_of(roots, method, all: all).index(key) or raise Error, "#{method} isn't in the track's graph"
          declared = voice.knob_params[setting]&.range
          Target.new(kind: :call, call_name: method, nth: nth, key: key, slot: [:kw, kw, [setting]], param: name, value: value, document: nil, arg: name, mode: :live,
                     range: declared && (Param.magnitude(declared.begin).to_f..Param.magnitude(declared.end).to_f))
        end

        # Why +param+ of +node+, made inside a drum kit voice's code (an
        # 808 hat's bandpass), can't be bound, naming the voice's settings
        # that can, or nil if +node+ isn't in a kit voice.
        def kit_internal(roots, node, param, all = nil)
          (all || nodes(roots)).each do |k|
            next unless k.is_a?(Drums::Kit)
            k.voices.each do |vname, v|
              g = v.graph
              next unless g.equal?(node) || (g.respond_to?(:graph) && g.graph.any? { |x| x.equal?(node) })
              settings = v.param_info.keys
              return "#{param}: set inside the #{k.machine} #{vname.to_s.tr('_', ' ')}'s code; its settings are the #{vname} row's (#{settings.join(', ')})"
            end
          end
          nil
        end

        # The voice name keyword +k+ of kit call +call+ (which made +kit+)
        # names: a voice, or an alias (`bd:`), or nil.
        def kit_voice_name(kit, call, k)
          return k if kit.voices.key?(k)
          case kit.machine
          when :tr808 then Drums::TR808.voice_name(k)
          when :tr909 then Drums::TR909.machine.voice_name(k)
          else call.receiver.is_a?(Drums::Machine) ? call.receiver.voice_name(k) : nil
          end
        rescue StandardError
          nil
        end

        # A knob range for a drum kit voice setting (Target +t+ from
        # .kit_target), or nil: the range the voice declared (Machine
        # voices' `(lo..hi).at(default)` knobs: the fitted kicks), else
        # amounts 0..1, levels 0..2, a tune in Hz (20..2000) or in
        # semitones (-24..24, the 909's sampled voices); decays take the
        # Param names table's seconds.
        def kit_range(t)
          return nil unless t.kind == :call && t.slot[0] == :kw && t.slot[2]&.length == 1 && t.param.to_s.end_with?("_#{t.slot[2][0]}")
          return t.range if t.range
          # (one rule with a track's kit knobs: Drums::KitSettings.range)
          Drums::KitSettings.range(t.slot[2][0], t.value)
        end

        # [slot, value] for a setting +param+ of +node+ that +call+ (the
        # call that made it) didn't write (see Target), or nil: a keyword
        # of the DSL method left at its default, the receiver Pitch's
        # frequency, or a tone's starting phase or frequency set after the
        # call.  The value is the one the node shows (#param_info).
        def unwritten_slot(call, node, param)
          info = (node.respond_to?(:param_info) ? node.param_info : {}) rescue {}
          shown = info[param]&.value
          # (a keyword the node doesn't show: its default in the method's
          # source, a compressor's knee; live-params-1)
          shown = dsl_defaults(call)[param] if shown.nil? && !call.kwargs.key?(param)
          params = dsl_parameters(call) || []
          if params.any? { |type, n| %i[key keyreq].include?(type) && n == param } ||
              (params.any? { |type, _| type == :keyrest } && !shown.nil? && !positional_names(call).to_a.include?(param))
            return [[:kw, param], shown] if literal?(shown)
          end
          r = call.receiver
          if param == :frequency && r.is_a?(Pitch) && !r.is_a?(Notes::NotePitch) && r.frequency.is_a?(Numeric) && own_call_of(node).equal?(call)
            return [[:recv], r]
          end
          if node.is_a?(Tone) && own_call_of(node).equal?(call) && literal?(shown)
            return [[:after, :with_phase], shown] if param == :phase
            return [[:after, :set_frequency], shown] if param == :frequency && node.sources[:frequency].is_a?(Numeric)
          end
          nil
        end

        # The value at +slot+ of +call+ (see Target).
        def slot_value(call, slot)
          kind, at, path = slot
          v = kind == :kw ? call.kwargs[at] : call.args[at]
          path ? v.dig(*path) : v
        end

        # +list+ (nested Arrays) with the value at +path+ replaced by +value+
        # (copies along the path).
        def replace_path(list, path, value)
          i, *rest = path
          # (a Hash member the code didn't write: a kit voice's default)
          list = list.nil? ? (i.is_a?(Integer) ? [] : {}) : list.dup
          list.tap { |l| l[i] = rest.empty? ? value : replace_path(l[i], rest, value) }
        end

        # Build knob value +number+ for literal +sample+ (see #retype): the
        # literal itself while the knob holds it (a knob on a curve or a
        # dB range keeps 0.4 as 0.4000000000202974), so a build binding
        # gives the patch exactly what its code gave at the starting value.
        def build_literal(sample, number)
          m = Param.magnitude(sample).to_f rescue nil
          return sample if m && (number.to_f - m).abs <= 1e-9 * [1.0, m.abs].max
          retype(sample, number)
        end

        # +number+ (a build knob's value) as the type of literal +sample+:
        # Hz for a Pitch, seconds for a Length, an Integer for an Integer
        # when it is whole (so the patch builds with what it was given).
        def retype(sample, number)
          return number.round if sample.is_a?(Integer) && number.to_f == number.to_f.round
          Param.retype(sample, number)
        end

        # A substitution rule for Recipe.substituting: gives the call's
        # arguments (#call), receiver (#receiver), and result (#after) the
        # value of one binding, after +prev+'s (two bindings of one call).
        class Rule
          def initialize(prev, slot, value)
            @prev = prev
            @kind, @at, @path = slot
            @value = value
          end

          def call(args, kwargs)
            args, kwargs = @prev.call(args, kwargs) if @prev
            case @kind
            when :kw
              [args, kwargs.merge(@at => @path ? LiteralBinding.replace_path(kwargs[@at], @path, @value.call) : @value.call)]
            when :arg
              [args.dup.tap { |a| a[@at] = @path ? LiteralBinding.replace_path(a[@at], @path, @value.call) : @value.call }, kwargs]
            else
              [args, kwargs]
            end
          end

          def receiver(r)
            r = @prev.receiver(r) if @prev.respond_to?(:receiver)
            @kind == :recv ? @value.call : r
          end

          def after(result)
            result = @prev.after(result) if @prev.respond_to?(:after)
            result.__send__(@at, @value.call) if @kind == :after # (with_phase, or Tone's own set_frequency)
            result
          end
        end

        # The Error for binding setting +param+ of +method+ whose +value+
        # isn't a number (sd-ux-fixes-1, the review's #9: a per_harmonic
        # width printed cut off at 40 characters, "#<MB::Sound::PerHarmonic
        # per_harmonic(20)...", with nothing about what binds instead): the
        # value as Ruby, what kind it is, and the numbers of +call+ that do
        # bind.
        def not_a_number(param, method, value, call)
          kind = case value
                 when Sequence::Duration then 'a tempo length'
                 when PerHarmonic then 'a per-harmonic spread'
                 when Range then 'a range'
                 else 'not a number'
                 end
          text = (value.respond_to?(:to_ruby) ? value.to_ruby : RubyValue.text(value)) rescue nil
          text ||= value.inspect
          text = "#{text[0, 57]}..." if text.length > 60
          # (a voice's v.hz is a Pitch the notes move, not a number to bind)
          others = call ? literals_of_call(call).filter_map { |n, v| n if n != param && literal?(v) && !v.is_a?(Notes::NotePitch) && !count?(n, v) }.uniq : []
          instead = others.empty? ? "#{method} has no other numbers to bind (the inspector's dim · rows are what binds)" : "#{method}'s numbers bind: #{others.join(', ')}"
          instead = "per_harmonic spreads don't bind (yet); #{instead}" if value.is_a?(PerHarmonic)
          Error.new("#{param} of #{method} is #{kind} (#{text}): only numbers become knobs; #{instead}")
        end

        # [[name, value], ...] of +call+'s arguments (positional by name).
        def literals_of_call(call)
          names = positional_names(call) || []
          call.args.each_with_index.filter_map { |v, i| names[i] && [names[i], v] } + call.kwargs.to_a
        end

        # The literals a node's code wrote that #param_info doesn't name, as
        # [[param, value], ...]: the arguments of its recorded call (by
        # keyword or positional name), the curves of a segment list
        # (`env([[1, 0.01, 30], ...])`: :t1_curve), and its chained setters'
        # (`.curve(release: 30)`: :release_curve).  Values may be anything:
        # callers keep the numbers (LiteralBinding.literal?).
        def literals(node)
          call = call_of(node) or return []
          names = positional_names(call) || []
          out = call.args.each_with_index.filter_map { |v, i| names[i] && [names[i], v] } + call.kwargs.to_a
          # (a waiting unison's: the wave's call made its mixer)
          w = waiting_call(call)
          out += literals_of_call(w).reject { |n, _| out.any? { |x, _| x == n } } if w
          if (segs = segment_list(call))
            segs.each_with_index { |row, i| out << [:"t#{i + 1}_curve", row[2]] if row.is_a?(Array) && row.length > 2 }
          end
          if own_call?(node)
            GraphNode::Recipe.config_of(node).each do |cc|
              m = cc.written || cc.name
              cn = positional_names(cc) || []
              cc.args.each_with_index { |v, i| out << [:"#{cn[i]}_#{m}", v] if cn[i] }
              cc.kwargs.each { |k, v| out << [:"#{k}_#{m}", v] }
            end
          end
          out
        end

        # An envelope call's segment list (`env([[level, time, curve,
        # shape], ...])`: its first argument, an Array of Arrays), or nil.
        def segment_list(call)
          a = call.args[0]
          a.is_a?(Array) && !a.empty? && a.all? { |r| r.is_a?(Array) } ? a : nil
        end

        # The Target for the +nth+ call of +method+ in graph +roots+ and its
        # param +param+ (what `bind :bass, lp4: :resonance, nth: 1` names).
        def find(roots, method, param, nth = 0)
          key = keys_of(roots, method)[nth] or raise Error, missing(roots, method, param, nth)
          node = call = nil
          bundled = false
          # (the node made by the call that shows the param, if several are:
          # a unison's outputs and its mixer share its call, and only the
          # mixer has its spread; editability-1)
          shows = ->(n) { (n.respond_to?(:param_info) && n.param_info.key?(param)) rescue false }
          nodes(roots).each do |n|
            if (c = [*calls_of(n), waiting_call(call_of(n))].compact.find { |cc| GraphNode::Recipe.key_of(cc) == key })
              if node.nil? || bundled || (!shows.(node) && shows.(n))
                node, call, bundled = n, c, false
              end
              break if shows.(n)
            elsif node.nil? && (c = bundle_calls(n).find { |cc| GraphNode::Recipe.key_of(cc) == key })
              node, call, bundled = n, c, true
            end
          end
          if %i[wet dry].include?(param) && looped_delay?(roots, node)
            raise Error, "a delay inside a feedback loop is its echo alone, so its #{param} is no setting there: turn what feeds the loop"
          end
          if bundled
            return target_of_call(roots, call, param, node: node)
          end
          # (`with_phase: :phase` after `unison(3, phase: 0.25)`: the number of
          # with_phase's own has no name, and the unison's isn't meant)
          if wave_call?(call) && !slot_of(call, param) && call.args.any? { |v| literal?(v) } && slot_of(waiting_call(call), param)
            raise Error, "#{param} isn't an argument of #{method}(...); the unison's is unison: #{param.inspect}"
          end
          return target(roots, node, param) if call.equal?(call_of(node)) || call.equal?(waiting_call(call_of(node)))
          # (a chained setter's argument, named after it: .curve(release:) is
          # :release_curve; inside a graph document too, as #target finds it:
          # editability-1, tine_piano's `lfo.at(0.3)`)
          target_of_call(roots, call, :"#{param}_#{call.written || call.name}", param)
        end

        # True if +node+ is a delay in the body of a feedback loop among +roots+'
        # graphs (Filter::Delay#in_loop! says so only once the loop has played;
        # one with a wet of its own stops the player).
        def looped_delay?(roots, node)
          return false unless node.is_a?(Filter::SampleWrapper) && node.base_filter.is_a?(Filter::Delay)
          nodes(roots).grep(GraphNode::FeedbackLoop).any? { |l|
            fed = l.sources[:input]
            within = ->(from) { from.respond_to?(:sample) && nodes([from]).any? { |n| n.equal?(node) } }
            within.(l.sources[:body]) && !within.(fed)
          }
        end

        # A document param of the graph: +param+ of +node+ is a Constant
        # named after a param of the Document a root was loaded from.
        def document_param(roots, node, param)
          src = node.respond_to?(:sources) ? node.sources[param] : nil
          src = GraphNode.climb_tee_tree(src) if src
          return nil unless src.is_a?(GraphNode::Constant) && src.named?
          name = src.graph_node_name.to_sym
          doc = LiteralBinding.document(roots)
          return nil unless doc && doc.params.key?(name)
          Target.new(kind: :document, call_name: nil, nth: nil, key: nil, slot: nil, param: name, value: src.constant, document: doc.name.to_s)
        end

        # A document param by name in graph +roots+ (`bind :bass, :cutoff`).
        def find_document(roots, param)
          doc = LiteralBinding.document(roots)
          raise Error, "the track's graph has no document param #{param.inspect} (bind :x, method: :param for a literal)" unless doc && doc.params.key?(param)
          c = nodes(roots).find { |n| n.is_a?(GraphNode::Constant) && n.named? && n.graph_node_name.to_sym == param }
          value = c ? c.constant : doc.params[param][:value]
          Target.new(kind: :document, call_name: nil, nth: nil, key: nil, slot: nil, param: param, value: value, document: doc.name.to_s)
        end

        # The argument of +call+ that param +param+ is: a keyword of that
        # name, or a positional argument named so in the DSL method's
        # parameters.  Nil if neither.
        def slot_of(call, param)
          return [:kw, param] if call.kwargs.key?(param)
          names = positional_names(call)
          i = names&.index(param)
          return [:arg, i] if i && i < call.args.length
          # (a segment list's level, time, or curve: :t2, :t2_level, :t2_curve)
          if (segs = segment_list(call)) && (m = param.to_s.match(/\At(\d+)(_level|_curve)?\z/))
            row = m[1].to_i - 1
            col = { nil => 1, '_level' => 0, '_curve' => 2 }[m[2]]
            return [:arg, 0, [row, col]] if row >= 0 && segs[row] && segs[row].length > col
          end
          nil
        end

        # The positional parameter names of +call+'s DSL method (past the
        # recorders, whose parameters are *args, **kwargs).
        def positional_names(call)
          dsl_parameters(call)&.select { |type, _| type == :req || type == :opt }&.map(&:last)
        end

        # The parameters of +call+'s DSL method (Method#parameters, past the
        # recorders), or nil.
        def dsl_parameters(call)
          dsl_method(call)&.parameters
        end

        # +call+'s DSL method (a Method or UnboundMethod past the
        # recorders), or nil.
        def dsl_method(call)
          name = call.written || call.name
          m = call.receiver.method(name) rescue (return nil)
          m = m.super_method while m.super_method && m.parameters.map(&:first) == %i[rest keyrest block]
          if m.parameters.map(&:first) == %i[rest keyrest block] && call.receiver.is_a?(GraphNode::Channels)
            # (a per-channel call on a bundle: the node method it runs)
            m = GraphNode.instance_method(name) rescue (return nil)
            m = m.super_method while m.super_method && m.parameters.map(&:first) == %i[rest keyrest block]
          end
          m
        end

        # { keyword => default } for the keywords of +call+'s DSL method
        # whose defaults are written as plain literals in its source (a
        # number, `6.db`, `0.5.seconds`, a Symbol, true or false; nil
        # defaults and expressions are left out), read once per method with
        # Prism (never evaluated: unit suffixes are applied by name from
        # DEFAULT_UNITS).  The settings a call left at their defaults
        # (live-params-1: the inspector's :default entries).
        def dsl_defaults(call)
          m = dsl_method(call) or return {}
          file, line = m.source_location
          return {} unless file && line

          DSL_DEFAULTS.fetch([file, line]) do
            DSL_DEFAULTS[[file, line]] = parse_defaults(file, line)
          end
        rescue StandardError
          {}
        end

        # Unit methods a parsed default may end with (`6.db`).
        DEFAULT_UNITS = %i[db hz seconds ms samples cents semitones].freeze

        # (see #dsl_defaults; [file, line] => { name => value }, frozen)
        DSL_DEFAULTS = {}

        # The literal keyword defaults of the method defined at +file+:+line+.
        def parse_defaults(file, line)
          found = Internal.signature_at(file, line)
          out = {}
          found&.parameters&.keywords&.each do |k|
            next unless k.is_a?(Prism::OptionalKeywordParameterNode)
            v = literal_default(k.value)
            out[k.name] = v unless v.nil?
          end
          out.freeze
        end

        # The value of default expression +node+ (a Prism node) when it is a
        # plain literal, else nil.
        def literal_default(node)
          case node
          when Prism::IntegerNode, Prism::FloatNode then node.value
          when Prism::RationalNode then node.value
          when Prism::SymbolNode then node.unescaped.to_sym
          when Prism::TrueNode then true
          when Prism::FalseNode then false
          when Prism::CallNode
            num = node.receiver
            return nil unless node.arguments.nil? && DEFAULT_UNITS.include?(node.name)
            num = num.expression if num.is_a?(Prism::ParenthesesNode) && num.body.nil?
            n = literal_default(num) or return nil
            n.is_a?(Numeric) ? n.public_send(node.name) : nil
          end
        rescue StandardError
          nil
        end

        # The console line binding Target +t+ on track +track+ (+as+: the
        # knob's name, when it isn't the param's own; see #knob_name).
        def line(track, t, as: nil)
          return "bind #{track.inspect}, #{t.param.inspect}" if t.kind == :document
          pair = "#{t.call_name}: #{t.arg.inspect}"
          # (a call named like one of bind's own options, `.at(...)`, goes
          # in braces: `bind :t, at: :frequency` read :frequency as a launch
          # point; surface-hands-on-2's instrument sweep)
          pair = "{ #{pair} }" if BIND_OPTIONS.include?(t.call_name.to_sym)
          "bind #{track.inspect}, #{pair}#{", nth: #{t.nth}" if t.nth > 0}#{", as: #{as.inspect}" if as}"
        end

        # The keywords of the console's `bind` (ArrangementMethods#bind).
        BIND_OPTIONS = %i[nth as range at on in fade].freeze

        # The knob a binding of Target +t+ on track +track+ makes: the
        # param's name (`:"lead/attack"`), unless the graph +roots+ already
        # read a knob of that name for something else, then the call's and
        # the param's (`:"lead/filter_env_attack"`; ux-notes-1: the init
        # voice's amp env attack is the knob :"growl/attack", so binding its
        # filter env's attack was refused with "give as: another name", and
        # the inspector's turns that followed moved the amp env's attack:
        # the maintainer's "Pressing enter on filter env attack did not
        # give me a way to adjust it ... the displayed time did not
        # change").  Returns [name, qualified?].
        #
        # With +knobs+ (the Session's, { name => knob }), a knob of the
        # plain name at another value than the literal's is taken too, read
        # or not (take-friction-2: a knob an earlier patch of the track
        # made, turned since, was offered, refused by bind with "give as:
        # another name", and then turned by the inspector's `; turn` with
        # nothing reading it: "this said it created a knob but nothing is
        # moving"); one at the literal's value is that setting's knob.
        def knob_name(track, t, roots, all: nil, knobs: nil)
          plain = Session::Name.param(track, t.param).to_sym
          return [plain, false] if t.kind == :document
          read = names_read(all || nodes(roots)).key?(plain)
          return [plain, false] unless read || other_value?(knobs, plain, t)
          [Session::Name.param(track, :"#{t.call_name}_#{t.param}").to_sym, true]
        end

        # The names of the knobs that +nodes+ (a graph's, .nodes) read ({ name
        # => true }), from one walk of an Array that a caller keeps: the
        # inspector asks for each of its settings.
        def names_read(nodes)
          NAMES_BY_NODES[nodes] ||= nodes.each_with_object({}) { |n, all| all[n.knob.name] = true if n.is_a?(GraphNode::Knob::Reader) }
        end

        # The Session's knobs (+session+'s) less those track +tr+'s patch
        # binds already (#wrap's #literal_bindings: a bind whose rebuild
        # hasn't landed yet is the literal's knob, not another's; a control
        # surface's next touch turns it), for #knob_name's +knobs:+.
        def other_knobs(session, tr)
          knobs = session.knobs
          patch = tr&.patch
          return knobs unless patch.respond_to?(:literal_bindings)
          bound = patch.literal_bindings.map { |b| b.is_a?(Array) ? b.last : b }
          knobs.reject { |n, _| bound.include?(n) }
        end

        # The ranged default of the knob a binding of Target +t+ makes
        # (+range+: a range the caller gives, else the kit's): Param.for_value,
        # except that a tempo length (a Sequence::Duration, house_bass's
        # `1.n8.dotted` decay) gets a typed knob over the musical lengths'
        # span, 1/64 to a bar (`(1.n64..1.n1).at(3.n16)`, held in whole
        # notes, :exp), widened to hold the value: knobs hold numbers, and
        # Param.for_value's list of lengths is what the inspector's keys
        # step through (UI::KnobTurns.turned; take-friction-3, the
        # maintainer's "Stepped musical values").
        def knob_ranged(t, range = nil)
          v = t.value
          return Param.musical_knob_range(v) if range.nil? && v.is_a?(Sequence::Duration)
          Param.for_value(t.param, v, range || kit_range(t) || t.range, method: t.call_name)
        end

        # True if +knobs+ ({ name => knob }, or nil) has knob +name+ at
        # another value than Target +t+'s literal would start it at (see
        # #knob_name; bind_literal's "give as: another name" test).
        def other_value?(knobs, name, t)
          k = knobs&.[](name) or return false
          start = Param.magnitude(knob_ranged(t).default).to_f
          (k.value - start).abs > 1e-9 * [1.0, k.value.abs].max
        rescue ArgumentError, TypeError, RangeError
          # (a literal Param.for_value can't range, Param::Error, or a value
          # with no magnitude: no knob of its own to compare; a broken call,
          # a NoMethodError, raises: take-friction-3)
          false
        end

        # The one-line refusal for Target +t+ of track +track+ whose
        # setting a knob can't move (the patch raised with a knob there, or
        # never read it): fixed when the patch builds, and what to do
        # instead (fixes-1030; before, a raw NoMethodError: undefined
        # method 'to_f').  (A reverb's mix, wet, dry, and level pointed to
        # a bus send until delays-2 made them live.)
        def fixed_message(track, t)
          what = t.kind == :document ? "#{t.param} of the #{t.document} preset" : "#{t.arg} of #{t.call_name}"
          "#{line(track, t)}: #{what} is fixed when the patch builds, so a knob can't move it; change it in the track's code instead (nothing was changed)"
        end

        # +patch+ (a track's patch block) built with Target +t+'s literal
        # replaced by knob +kname+ (read as Session.current's knob of that
        # name, so rehearsal sandboxes read their copies): a block like the
        # patch (arity, parameters, source location), remembering what it
        # binds (#literal_bindings) and the patch it wraps (#unbound_patch).
        #
        # +knob+ (a GraphNode::Knob) stands in for the new binding's knob
        # instead (bind_literal's test build, before the knob exists).
        #
        # +hits+ (an Array) collects the Targets whose stand-in the build
        # was given (bind_probe: a build binding's knob is read only then).
        #
        # With +link+ (a track's name: a block of its effect insert,
        # Fx.call_link),
        # the keys count from wherever the block builds (.scope_prefix: a
        # track build's [:top, :track_fx, index], a set document's print
        # [:top]), so a bound block keeps its knobs when its place in the
        # chain changes or when it prints.  A block with a build binding
        # builds as track +link+'s patch does (TrackKnobs.building: its
        # build knobs are noted, so turning one rebuilds the track), since
        # a track's effects otherwise build outside the patch's build.
        def wrap(patch, t, kname, knob: nil, hits: nil, link: nil)
          bindings = (patch.respond_to?(:literal_bindings) ? patch.literal_bindings : []) + [[t, kname]]
          stand_in = ->(kn) { knob && kn == kname ? knob : nil }
          base = patch.respond_to?(:unbound_patch) ? patch.unbound_patch : patch
          subs = {}
          docs = {}
          bindings.each do |tt, kn|
            if tt.kind == :document
              (docs[tt.document] ||= {})[tt.param] = stand_in.(kn) || kn
            else
              # (a build binding gives the knob's value while the patch
              # builds, as the literal's type; GraphNode.build_value notes
              # the knob as a build knob of the track)
              value = ->() {
                k = stand_in.(kn) || Session.current.knob(kn)
                hits << tt if hits && k.equal?(knob)
                tt.build? ? build_literal(tt.value, GraphNode.build_value(k)) : LiteralBinding.signal_of(tt.value, k)
              }
              key = link ? relative_key(tt.key) : tt.key
              subs[key] = Rule.new(subs[key], tt.slot, value) # (two literals of one call: both)
            end
          end
          subs.freeze
          docs.freeze
          here = link ? ->() { LiteralBinding.scoped_subs(subs) } : ->() { subs }
          building = link && bindings.any? { |tt, _| tt.kind == :call && tt.build? }
          wrapped = proc do |*a, **kw, &b|
            run = -> {
              LiteralBinding.with_documents(docs) {
                GraphNode::Recipe.substituting(here.()) { kw.empty? ? base.call(*a, &b) : base.call(*a, **kw, &b) }
              }
            }
            building && Session.current ? TrackKnobs.building(link, Session.current, &run) : run.()
          end
          wrapped.define_singleton_method(:arity) { base.arity }
          wrapped.define_singleton_method(:parameters) { |**k| base.parameters(**k) }
          wrapped.define_singleton_method(:lambda?) { base.lambda? }
          wrapped.define_singleton_method(:source_location) { base.source_location }
          bindings = bindings.freeze
          wrapped.define_singleton_method(:literal_bindings) { bindings }
          wrapped.define_singleton_method(:unbound_patch) { base }
          wrapped.define_singleton_method(:knob_owner) { base.respond_to?(:knob_owner) ? base.knob_owner : nil }
          wrapped.define_singleton_method(:patch_block) { base.respond_to?(:patch_block) ? base.patch_block : base }
          wrapped.define_singleton_method(:patch_context) { |&blk| LiteralBinding.with_documents(docs) { GraphNode::Recipe.substituting(here.(), &blk) } }
          wrapped.define_singleton_method(:insert_link?) { !link.nil? }
          wrapped
        end

        # Call key +key+ of an effect block's call (Fx.call_link:
        # [:top, :track_fx, index, :lp4, 0]) without where the block built
        # ([:lp4, 0]; see .wrap's +link+).
        def relative_key(key)
          Fx.link_of_key(key) ? key.drop(3).freeze : key.drop(1).freeze
        end

        # The key prefix of calls made in the current recorded scope:
        # [:top, :track_fx, 2] inside a track's third effect block,
        # [:top] at the top level or in a set document's print.
        def scope_prefix
          probe = GraphNode::Recipe::Call.new(nil, :x, [], {}, nil, nil, nil, GraphNode::Recipe.state.scopes.last, 0, nil, nil, nil, nil, 0)
          GraphNode::Recipe.key_of(probe)&.[](0...-2) || [:top]
        end

        # +subs+ (keys relative to an effect block, .relative_key) keyed
        # where the block builds now (.scope_prefix).
        def scoped_subs(subs)
          prefix = scope_prefix
          subs.transform_keys { |k| (prefix + k).freeze }
        end

        # The chain index of the effect block Target +t+ is in (a call of
        # a track's effect insert: Fx.call_link), or nil for the patch's.
        def link_of(t)
          t.kind == :call ? Fx.link_of_key(t.key) : nil
        end

        # The knob a binding of Target +t+ in track +track+'s effect insert
        # makes (fx-recipes-1, the maintainer's "like presets"):
        # :"pad/fx/cutoff" (Session::Name.insert_param), then
        # :"pad/fx/cutoff2", ... while +session+ has a knob of that name
        # (another effect's cutoff), so a control surface's label, the
        # name's last part, tells them apart.
        def insert_knob_name(track, t, session)
          name = Session::Name.insert_param(track, t.param)
          n = 1
          while session.knobs.key?(name)
            n += 1
            name = Session::Name.insert_param(track, :"#{Param.full_name(t.param)}#{n}")
          end
          name
        end

        # What a control surface or the inspector needs to bind param
        # +param+ of node +node+ of track +track+'s effect insert (graph
        # +roots+, +all+ = .nodes(roots) if known): [console line, knob
        # name, the knob's ranged default], or raises Error saying why it
        # can't be bound (a library effect's setting, a count, ...).  The
        # line is the one `bind` takes for a patch literal (the call and
        # its nth among the graph's calls of that name); bind_literal
        # finds the literal in the insert by its call's key.
        #
        # +link+ is the effect's number in the chain (1 for the first; the
        # gatherer's NodeInfo#link) when known: a library effect's node is
        # refused at once (LibraryEffect), its calls having no keys.
        def insert_bind(session, track, roots, node, param, all: nil, link: nil)
          raise LibraryEffect, "#{param} is a library effect's own setting in the track's fx: its declared params are what turns" if library_insert?(session.arrangement.tracks[track], link)

          t = target(roots, node, param, all: all)
          raise LibraryEffect, "#{param} is a library effect's own setting in the track's fx: its declared params are what turns" unless link_of(t)
          [line(track, t), insert_knob_name(track, t, session), knob_ranged(t)]
        end

        # True if effect number +link+ (from 1; nil for none) of Track
        # +track+'s chain is a library effect or a rack, not a block.
        def library_insert?(track, link)
          f = link && (track&.fx || [])[link - 1]
          !f.nil? && !Fx.block?(f)
        end

        # Runs the block with graph documents' params bound to knob names
        # (+docs+: { document name => { param => knob name } }), as if each
        # `preset` of that document had been given them.
        def with_documents(docs)
          return yield if docs.empty?
          old = Thread.current[:mb_sound_bound_document_params]
          Internal.with_local(:mb_sound_bound_document_params, old ? old.merge(docs) { |_, a, b| a.merge(b) } : docs) { yield }
        end

        # The bound params for document +name+ (see .with_documents), or nil.
        def document_params(name)
          Thread.current[:mb_sound_bound_document_params]&.[](name.to_s)
        end

        # A short description of +node+ for messages.
        # Why the +nth+ call of +method+ isn't found: a preset's text
        # (whose calls aren't recorded) or a name not in the graph.
        def missing(roots, method, param, nth)
          return unrecorded(roots, param) if keys_of(roots, method).empty? && LiteralBinding.document(roots)
          "no #{method}#{" ##{nth}" if nth > 0} in the track's graph#{suggestion(roots, method)}"
        end

        # Why +param+ of a node with no recorded call can't be bound, in
        # the user's terms (never a node class name): a preset's literals
        # are fixed in its text, and only its params bind.
        def unrecorded(roots, param)
          doc = LiteralBinding.document(roots)
          return "#{param}: not set by the track's code (nothing to bind)" unless doc
          params = doc.params.keys
          bind = params.empty? ? 'it has no params to bind' : "bind its param#{params.length == 1 ? '' : 's'} instead: #{params.join(', ')}"
          "#{param} is fixed in the #{doc.name} preset; #{bind}"
        end

        def suggestion(roots, method)
          names = nodes(roots).filter_map { |n| (c = call_of(n)) && (c.written || c.name).to_s }.uniq
          s = DidYouMean::SpellChecker.new(dictionary: names).correct(method.to_s).first
          s ? " (did you mean #{s}?)" : ''
        end
      end

      # Why bind isn't needed for +what+ ({ method => param }) on track
      # +name+ when it is a designed track (a container) whose node made by
      # that method declares the param: the `turn` line that works now.
      # Nil otherwise.  +nth+ counts all the calls of that method, as the
      # line does.
      def live_param_line(name, what, nth)
        return nil unless what.is_a?(Hash) && what.length == 1
        m, p = what.first
        live = live_numbers(name)
        return nil if live.empty?

        g = @session.ui_graphs[name] || idle_graph(name) or return nil
        key = LiteralBinding.keys_of(UI::Inspect.roots(g), m.to_sym)[nth.to_i] or return nil
        k = live[[key, p.to_sym]] or return nil
        "#{k.name.inspect} is live already (a designed sound's parameters turn without a bind): turn #{k.name.inspect}, #{GraphNode::Knob.number(k.latest_value)}"
      end

      # { [a call's key, its param] => knob } of the numbers of track +name+
      # that are knobs already, from one walk of its container.
      def live_numbers(name)
        c = @session.container_track(name) or return {}
        c.entries.each_value.with_object({}) do |e, all|
          k = e.knob or next
          e.nodes.each { |n, pn| (call = GraphNode::Recipe.record_of(n)&.call) && (key = GraphNode::Recipe.key_of(call)) && all[[key, pn]] ||= k }
        end
      end

      # Why the latest bind was refused, where that holds as long as the
      # track's patch does (a number that can't be a knob), else nil.
      attr_reader :bind_refusal

      # Binds a literal of track +name+'s patch to a new knob (see
      # LiteralBinding; ArrangementMethods#bind is the console command),
      # at +point+ (a LaunchPoint; the track's launch quantization by
      # default).  +what+ is a document param's name (Symbol) or { method
      # => param }; +nth+ which of the patch's calls of that method; +as+
      # the knob's name; +range+ its range.  Returns the journal entry of
      # the swap.
      #
      # +saved+ is a set document's line (GraphIO::Loader): the track is as
      # its own line just made it, whatever plays, and the knob is as saved,
      # at any value; what can't be bound raises.
      def bind_literal(name, what, nth: 0, as: nil, range: nil, point: LaunchPoint::NONE, fade: nil, saved: false)
        refuse = ->(e) { saved ? raise(e) : MB::Sound.live_error(e) }
        # (one that holds while the patch stays: #bind_refusal)
        never = ->(e) { @bind_refusal = e.message; refuse.(e) }
        @bind_refusal = nil
        tr = tracks[name] or return refuse.(ArgumentError.new("No track #{name.inspect}#{track_hint}"))
        # (a designed track's declared parameters are live already: the
        # turn that works now, not a rebuild; live knobs M1a)
        if (live = live_param_line(name, what, nth))
          return refuse.(LiteralBinding::Error.new("bind #{name.inspect}, #{what.inspect}: #{live}"))
        end
        unless tr.patch?
          return refuse.(LiteralBinding::Error.new("#{name} plays a graph, not a patch: nothing to rebuild (track #{name.inspect} { |clip| ... } makes one)"))
        end
        # (a track that isn't playing binds in the graph it will play, as
        # the inspector and a control surface show it: Arrangement#idle_graph;
        # its next launch plays the bound patch, nothing starts now)
        playing = @session.playing_after_queue?(name)
        input = saved ? idle_graph(name) : (playing && @session.ui_graphs[name]) || (!playing && idle_graph(name))
        unless input
          why = playing ? "#{name} is about to start: bind it once it plays" : "#{name}'s patch doesn't build from its clip or a test note"
          return refuse.(LiteralBinding::Error.new("bind #{name.inspect}: #{why}"))
        end
        roots = UI::Inspect.roots(input)
        doc = LiteralBinding.document(roots)
        follow = nil
        # (library-instruments-1: a preset's param following an existing
        # knob, `bind :bass, cutoff: :cut`; params already the track's knobs
        # (TrackKnobs); the guess `bind :bass, :cut`)
        # (a call named like one of the document's params, braam's and
        # sine_sub's `saw`: `bind :t, saw: :phase` binds the call's phase
        # unless a knob :phase exists to follow; live-params-1)
        if what.is_a?(Hash) && what.length == 1 && doc && doc.params.key?(what.keys.first.to_sym) && what.values.first.is_a?(Symbol) &&
            (@session.knobs[what.values.first] || (LiteralBinding.find(roots, what.keys.first.to_sym, what.values.first, nth) rescue nil).nil?)
          follow = what.values.first
          unless @session.knobs[follow]
            return refuse.(LiteralBinding::Error.new("bind #{name.inspect}, #{what.keys.first}: #{follow.inspect}: no knob #{follow.inspect}#{GraphIO.suggest(follow, @session.knobs.keys)} (knob #{follow.inspect}, ... makes one)"))
          end
          what = what.keys.first.to_sym
        elsif what.is_a?(Symbol) && doc && doc.params.key?(what) && reads_knob?(roots, Session::Name.param(name, what))
          kn = Session::Name.param(name, what)
          puts "\e[2m#{name}'s #{what} is already knob #{kn.inspect}: turn #{kn.inspect}, ...; bind #{name.inspect}, #{what}: :other follows another knob\e[0m"
          return kn
        elsif what.is_a?(Symbol) && doc && !doc.params.key?(what) && @session.knobs[what] && !doc.params.empty?
          ps = doc.params.keys
          # (the params whose range holds the knob's value, if any: a cutoff for knob :cut at 2400 Hz)
          value = @session.knobs[what].value
          fits = ps.select { |n| (r = doc.params[n][:range]).is_a?(Range) && Param.magnitude(r.begin).to_f <= value && value <= Param.magnitude(r.end).to_f }
          ps = fits unless fits.empty?
          line = ps.length == 1 ? "bind #{name.inspect}, #{ps.first}: #{what.inspect}" : "bind #{name.inspect}, <param>: #{what.inspect} (params: #{ps.join(', ')})"
          return refuse.(LiteralBinding::Error.new("bind #{name.inspect}, #{what.inspect}: #{what.inspect} is a knob, not a param of #{doc.name} (did you mean #{line}?)"))
        end
        t =
          begin
            if what.is_a?(Hash)
              raise LiteralBinding::Error, "bind takes one method: :param (got #{what.inspect})" unless what.length == 1
              method, param = what.first
              LiteralBinding.find(roots, method.to_sym, param.to_sym, nth)
            else
              LiteralBinding.find_document(roots, what.to_sym)
            end
          rescue LiteralBinding::Error => e
            return never.(e)
          end

        # (a literal of the effect insert's blocks: :"pad/fx/cutoff")
        as ||= Session::Name.param(name, t.param) if saved
        kname = (follow || as || (LiteralBinding.link_of(t) ? LiteralBinding.insert_knob_name(name, t, @session) : LiteralBinding.knob_name(name, t, roots, knobs: LiteralBinding.other_knobs(@session, tr)).first)).to_sym
        k = @session.knobs[kname]
        range ||= k.spec.param.range if saved && k && !follow # (its line's: a range the bind gave, or one widened since)
        default = LiteralBinding.knob_ranged(t, range)
        if k && !follow && !saved && (k.value - Param.magnitude(default.default).to_f).abs > 1e-9 * [1.0, k.value.abs].max
          return refuse.(LiteralBinding::Error.new("knob #{kname.inspect} is at #{k.value}, not #{name}'s #{t.param} (#{Param.literal(default.default)}): give as: another name"))
        end

        # A test build with a stand-in knob first: the patch must build and
        # read the knob, else nothing changes.  Where the bind's own rebuild
        # comes next it is the test (#rebuild_bound): it builds the same graph,
        # and a voice of 8000 nodes takes 2 s.  (A knob that is there already
        # may be read elsewhere, which only a stand-in tells apart.)
        tests_itself = playing && k.nil? && t.kind == :call && !saved && !follow && t.param != :spread
        t = bind_probe(name, tr, t, kname, default) unless tests_itself
        t = too_wide(name, tr, t, kname, default) || t if t.is_a?(LiteralBinding::Target) && t.param == :spread && t.build? && !saved && !follow
        return never.(t) if t.is_a?(Exception)
        # (a call inside a graph document: `preset` adopted the stand-in
        # knob into the session while the test built, so it is the knob;
        # ux-notes-1, the init voice's filter env)
        made_here = k.nil? && @session.knobs[kname].nil?
        (@session.knob(kname, default) or return nil) if made_here
        # (an effect's number stays on the track through a new instrument, as
        # its effects do: TrackKnobs.knob_for)
        if LiteralBinding.link_of(t) && (made = @session.knobs[kname]) && made.sound.nil? && Session::Name[kname].owner == name
          made.of_track = true
        end
        # (the literal is what the code wrote: the bound knob is the track's
        # panel, compared, reverted, and written like its other knobs; live
        # knobs M1b)
        if !follow && (bk = @session.knobs[kname]) && TrackKnobs.written_value(bk).nil?
          TrackKnobs.note_written(bk, Param.magnitude(default.default).to_f)
        end

        entry = refused = nil
        @session.command("bind #{name.inspect} #{t.param} -> #{follow ? 'follows ' : ''}knob #{kname.inspect}") {
          before = undo_state
          sound = @session.container?(name)&.sound_state if playing
          was = [tr.patch, tr.fx, @mutex.synchronize { @built&.[](name) }]
          tries = tests_itself && !t.build? ? [t, t.with(mode: :build)] : [t]
          begin
            t = tries.shift
            @mutex.synchronize { bind_into(tr, t, kname) }
            entry = rebuild_bound(tr, t, kname, point, fade, test: tests_itself) if playing
          rescue ScriptError, StandardError => e
            unbind(tr, was, sound)
            forget_build_knob(name, kname) if made_here
            retry if e.is_a?(NotRead) && !tries.empty?
            # (refused, or built and not playable: the track is as it was,
            # with no knob that nothing reads and no undo step)
            @session.forget_knobs([kname]) if made_here
            raise unless e.is_a?(NotRead)
            refused = e.error
          end
          if playing && refused.nil?
            # (what was worked out from the number is worked out from the
            # knob now: a cell there may be another number's)
            land_numbers(name, entry, sound, shift: true)
          end
          @session.note_undo_extra(self, before, undo_state) unless refused
        }
        return never.(refused) if refused
        @session.container_track(name)&.then { |c| c.panel_scan; c.take_in! }
        return entry && @session.journal[entry.seq] if playing

        "bind #{name.inspect}: #{t.param} is knob #{kname.inspect} (#{name} isn't playing: its next launch plays it)"
      end

      # The test build before a bind (see #bind_literal): track +name+
      # (Track +tr+)'s patch built with Target +t+ given a stand-in knob
      # named +kname+ (+default+ its ranged default).  Returns the Target
      # to bind if the patch builds and reads the knob, else the
      # LiteralBinding::Error a bind raises.  A written literal a knob
      # can't move (a setting read once while building) is tried again as
      # a build binding (Target#build?, editability-1; before, refused with
      # "fixed when the patch builds"), which a patch that builds with it
      # takes.  Nothing changes but the session's knob of a graph
      # document's call (`preset` adopts the stand-in while the test
      # builds).  Public for the editability guard (an offered bind line
      # isn't proof that the setting follows a knob).
      def bind_probe(name, tr, t, kname, default)
        had = build_knobs_of(name).include?(kname)
        found = probe_build(name, tr, t, kname, default)
        found = probe_build(name, tr, t.with(mode: :build), kname, default) if found.is_a?(Exception) && t.kind == :call && !t.build?
        forget_build_knob(name, kname) if found.is_a?(Exception) && !had
        found
      end

      private

      # A bind's rebuild whose patch can't take the knob, or doesn't read it
      # (+error+: what the bind says).
      class NotRead < StandardError
        attr_reader :error

        def initialize(error)
          @error = error
          super(error.message)
        end
      end
      private_constant :NotRead

      # Rebuilds playing track +tr+, its patch bound (Target +t+, knob
      # +kname+).  With +test+ the build is the bind's test too, as
      # #probe_build's is: raises NotRead where the patch doesn't build with
      # the knob or doesn't read it, before anything plays.
      def rebuild_bound(tr, t, kname, point, fade, test:)
        return rebuild_track(tr, point, fade, carry: true) unless test

        check = lambda do |build|
          graph = begin
            build.call
          rescue ScriptError, StandardError
            begin
              raise LiteralBinding::Error, LiteralBinding.fixed_message(tr.name, t)
            rescue LiteralBinding::Error => e # (with the patch's own error as its #cause)
              raise NotRead.new(e)
            end
          end
          next graph if t.build? ? build_knobs_of(tr.name).include?(kname) : reads_knob?(UI::Inspect.roots(graph), kname)

          raise NotRead.new(LiteralBinding::Error.new(LiteralBinding.fixed_message(tr.name, t)))
        end
        rebuild_track(tr, point, fade, carry: true, check: check)
      end

      # Puts track +tr+ back as it was before a bind that failed: +was+ its
      # patch, effects, and built graph, +sound+ its container's state.
      def unbind(tr, was, sound)
        @mutex.synchronize {
          tr.patch, tr.fx, built = was
          built ? @built[tr.name] = built : @built&.delete(tr.name)
        }
        @session.container?(tr.name)&.restore_sound(sound) if sound
      end

      # The Error for a spread whose first turn the Session would refuse (a
      # unison of a stereo sound: four channels, though its 0 plays), or nil.
      def too_wide(name, tr, t, kname, default)
        wide = MB::Sound.keeping_random_state {
          Session.with_context(session: @session) {
            GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) {
              graph = bound_build(tr, t, kname, GraphNode::Knob.new(kname, default.range.at(default.range.end)), [])
              tr.fx && !LiteralBinding.link_of(t) ? Fx.for_track(tr.name, @session, tr.fx) { Fx.apply(tr.fx, graph) } : graph
            }
          }
        }
        return nil unless wide.is_a?(GraphNode::Channels) && wide.to_a.length > 2

        LiteralBinding::Error.new("#{t.param} of #{t.call_name} in #{name.inspect}: its sound is stereo already, and spread would make #{wide.to_a.length} channels")
      rescue ScriptError, StandardError
        nil # (another reason, which its turn gives)
      end

      # One test build for #bind_probe: Target +t+, or the Error.
      def probe_build(name, tr, t, kname, default)
        # (a document param's stand-in is a Constant: preset would adopt a
        # Knob into the session)
        probe = t.kind == :document ? GraphNode::Constant.new(Param.magnitude(default.default).to_f, sample_rate: 48000) : GraphNode::Knob.new(kname, default)
        hits = []
        begin
          built = MB::Sound.keeping_random_state {
            Session.with_context(session: @session) {
              GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { bound_build(tr, t, kname, probe, hits) }
            }
          }
        rescue ScriptError, StandardError
          # (the patch built with the number, so the knob is what it can't
          # take: a setting read once while building; the error stays the
          # refusal's #cause: raised here to keep it)
          begin
            raise LiteralBinding::Error, LiteralBinding.fixed_message(name, t)
          rescue LiteralBinding::Error => e
            return e
          end
        end
        # (a build binding's knob is read while building: given, it is
        # read)
        return t if t.build? && !hits.empty?
        broots = built.is_a?(GraphNode::Channels) ? built.to_a : [built]
        return t if !t.build? && reads_knob?(broots, nil, probe)
        LiteralBinding::Error.new(LiteralBinding.fixed_message(name, t))
      end

      # Track +tr+ given Target +t+ bound to knob +kname+: its patch
      # wrapped (LiteralBinding.wrap), or for a literal of its effect
      # insert, the block holding it (LiteralBinding.link_of; fx-recipes-1:
      # the stored chain is what is rewritten, so the track's build, its
      # copies, undo, and set documents all see the knob).  Under @mutex.
      def bind_into(tr, t, kname)
        if LiteralBinding.link_of(t)
          tr.fx = bound_chain(tr, t, kname)
        else
          tr.patch = LiteralBinding.wrap(tr.patch, t, kname)
        end
      end

      # Track +tr+'s effect chain with the block holding Target +t+
      # wrapped to read knob +kname+ (+opts+: .wrap's knob: and hits:).
      def bound_chain(tr, t, kname, **opts)
        i = LiteralBinding.link_of(t)
        f = (tr.fx || [])[i]
        unless f && Fx.block?(f)
          raise LiteralBinding::Error, "#{t.arg} of #{t.call_name} is in #{tr.name}'s fx, which changed since (fx #{tr.name.inspect} shows it now)"
        end
        chain = tr.fx.dup
        chain[i] = LiteralBinding.wrap(f, t, kname, link: tr.name, **opts)
        chain.freeze
      end

      # Track +tr+'s graph with Target +t+ given stand-in knob +knob+ (a
      # bind's test build, #probe_build; +hits+ collects the Targets
      # given it): its patch wrapped, or its patch through its effect
      # chain with the block holding +t+ wrapped.
      def bound_build(tr, t, kname, knob, hits)
        clip = tr.clip || PatchCheck.probe
        return LiteralBinding.wrap(tr.patch, t, kname, knob: knob, hits: hits).call(clip) unless LiteralBinding.link_of(t)

        chain = bound_chain(tr, t, kname, knob: knob, hits: hits)
        graph = tr.patch.call(clip)
        Fx.for_track(tr.name, @session, chain) { Fx.apply(chain, graph) }
      end

      # True if graph +roots+ read Session knob +kname+, through a reader or as
      # the node itself (a reverb's predelay).
      def reads_knob?(roots, kname, knob = @session.knobs[kname])
        LiteralBinding.nodes(roots).any? { |n| (n.is_a?(GraphNode::Knob::Reader) && (n.knob.equal?(knob) || n.knob.name == kname)) || GraphNode.climb_tee_tree(n).equal?(knob) }
      end
    end
  end
end
