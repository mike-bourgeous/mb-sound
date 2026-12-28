require 'set'

module MB
  module Sound
    module GraphNode
      # Recipes: the DSL calls that built a graph, recorded as the user's code
      # made them, so a graph can print itself back as Ruby (see #to_ruby and
      # Recipe::RubyWriter; design notes in design/notes/graph_io.md).
      #
      # Generated wrappers prepended to the DSL surface (the GraphNode
      # *Methods modules, Tone, Pitch, NotePitch, Notes, Channels, clips,
      # Numeric#constant, MB::Sound's top-level graph methods, and +.new+ of
      # node classes) record each outermost call: a thread-local depth counter
      # means DSL methods calling other DSL methods inside the library leave
      # no records.  A call returning a new object stores a Call on that
      # object (one per block scope, for objects memoized across synth
      # lanes); a call returning its receiver (Tone#sine, #at, #named, ...)
      # appends to the object's configuration list.
      #
      # Build blocks (synth lanes, feedback loops, delay inserts, unison
      # layers; BUILD_BLOCKS) run at depth 0 again, as user code, and each
      # call of the block is an Invocation with its arguments, result, and
      # local variable names (read from the Binding of the block's frame,
      # taken at its first recorded call, once it returns; see
      # #trace_locals).  Runtime blocks (procs, spies, schedules) are never
      # wrapped; they print as their own source text.
      #
      # Recording is always on (MB_SOUND_RECIPES=0 or Recipe.enabled = false
      # turns it off); it costs a little graph build time and nothing while
      # sampling.
      module Recipe
        # One recorded DSL call.  +block_kind+ is :build or :runtime (or nil
        # without a block); +invocations+ the build block's calls; +scope+ the
        # Invocation the call was made in (nil at the top level); +seq+ the
        # call's order (when it returned); +seeds+ seeds drawn from
        # MB::Sound.next_seed during the call; +lane+ the synth lane
        # [index, count] the call was made in, :seeded inside another
        # MB::Sound.with_seed block, or nil (see Recipe.lane).
        # +written+ is the name the code called when it differs from +name+
        # (an alias, recorded under its official name; see .official_name).
        # +ordinal+ counts the calls of this name made before it in its
        # scope (the build block invocation, or a .counting block at the
        # top level; nil outside both), so .key_of names the same call
        # when the same code builds again (see .substituting).
        Call = Struct.new(:receiver, :name, :args, :kwargs, :block, :block_kind, :invocations, :scope, :seq, :seeds, :lane, :statements, :written, :ordinal)

        # One call of a recorded build block: its arguments, result, the
        # block's local variables when it returned, whether anything inside
        # drew a random seed, and calls made for their effect on a block
        # argument (a delay insert pipeline's d.fb { } and d.wet { }).
        # +frame+ is internal: while the block runs, the block's
        # RubyVM::InstructionSequence until its frame's Binding is taken
        # (then the Binding, or false if it can't be found); nil afterwards
        # (see Recipe.trace_locals).
        # +counts+ is internal: the calls made in it so far by name (see
        # Call#ordinal).
        Invocation = Struct.new(:args, :result, :locals, :seeded, :statements, :call, :frame, :counts)

        # The recipe of one object: the Call that made it (+call+), calls
        # that configured it afterwards (+config+), and Calls that returned
        # it again in other block scopes (+scoped+, e.g. a channel-wide
        # controller shared by every synth lane).  Not copied by Marshal
        # (filter objects are Marshal-copied per channel).
        class Record
          attr_accessor :owner, :call, :config, :scoped

          def initialize(owner, call)
            @owner = owner
            @call = call
            @config = nil
            @scoped = nil
          end

          def marshal_dump
            nil
          end

          def marshal_load(_)
            @owner = nil
          end

          def inspect
            "#<Recipe::Record #{@call&.name}#{" +#{@config.length} config" if @config}>"
          end
        end

        # Thread-local recording state.  +drawn+ is a seed the next
        # outermost call is given that was drawn when its graph was saved
        # (see #given_drawn_seed).  +counts+ counts top-level calls by name
        # inside a .counting block (nil outside one); +subs+ the argument
        # substitutions of a .substituting block (nil outside one).
        State = Struct.new(:depth, :current, :scopes, :seeded, :drawn, :counts, :subs)

        # Methods that take build blocks (run while the graph is built, their
        # nodes part of the recipe), by name.  Every other recorded method's
        # block is a runtime block.
        BUILD_BLOCKS = Set[
          :synth, :feedback, :fb, :delay, :feedback_delay, :unison, :swarm, :oversample, :new, :map_notes, :bands, :multiband,
          :fill, # Kit#fill { grid(...) }
          :blend, # sig.blend(0.3) { |s| fx }
          :freq_shift, :frequency_shift, :shifted, :frequency_shifted, # sig.freq_shift(300) { |s| fx } (between two frequency shifters)
          :slot, # sig.slot(:color) { |s| fx } (racks R3)
          :sampler, # clip.sampler(brk) { |v, s| ... }, Instrument#sampler, MB::Sound.sampler
          :on, :on_event, # sig.on(:peak) { |e| voice } (signal events: a synth lane block)
          # Rack constructors (MB::Sound::RackMethods): their blocks build
          # each application's graph.  The constructors aren't recorded
          # (a Rack is a value that prints itself, Rack#to_ruby); an
          # application is (`src.then(&rack)`, see Rack#call), with this
          # block as its build block, and documents load them as build blocks
          :rack, :mrack, :note_rack, :irack, :instrument_rack, :arack, :audio_rack, :lrack, :amrack, :listener_rack,
          :modrack, :mod_rack,
        ].freeze

        # Recorded names that only raise the depth (the call itself isn't
        # noted; e.g. #coerce makes a Constant for `0.5 * node`, printed as the
        # number).
        SILENT = Set[:coerce].freeze

        # Methods on bundles that hand out channels: they note each channel
        # of a recorded bundle as bundle[i] (unless the channel has its own
        # recipe) and run at the caller's depth, so blocks given to #map and
        # #each stay user code.
        ELEMENT_ACCESS = [
          :[], :left, :right, :first, :last, :to_a, :to_ary, :outputs, :each, :each_with_index, :map, :each_slice, :zip,
        ].freeze

        # Public DSL methods that aren't recorded, by class or module name,
        # with the reason (the guard spec requires every public method of
        # the recorded surface to be recorded or listed here).
        EXEMPT = {
          'MB::Sound::GraphNode' => {
            get_sampler: 'plumbing: branches a node for another consumer',
            tee: 'plumbing: branches a node',
            as_input: 'plumbing: wraps a node as an input stream',
            multi_sample: 'samples several outputs (not a builder)',
            spy: 'runtime block for debugging', debug: 'debug output', clear_spies: 'debugging',
            samples: 'a Length value (Numeric-like), printed as a value',
            seconds: 'a Length value, printed as a value',
            bars: 'a counted musical length (Sequence::NodeDuration), printed as a value',
            cycles: 'a Phase value (cycles), printed as a value', cyc: 'alias of cycles',
            radians: 'a Phase value, printed as a value', rad: 'alias of radians',
          },
        }.freeze

        # Aliases are recorded under their official name (the method they
        # alias, found through Ruby's method table: .official_name), so
        # recipes and saved documents print `.until(2)` for `.for(2)`,
        # `.feedback` for `.fb`, `.saw` for `.ramp` (saw official since ux-fix-1; maintainer, 2026-10-17
        # and omnibus9's merge review, 2026-10-18: saved files use the
        # official name).  Old documents still load: their names are
        # public methods.  These aliases keep the spelling the code used,
        # with the reason (a guard spec checks every recorded alias is
        # official or listed here).
        KEEP_SPELLING = {
          :* => 'operator: `seq * 3` reads as written (Seq#repeat)',
          :a! => 'note mark: `!A1` prints through the mark, not a call name',
          :s! => 'note mark: `~A1` prints through the mark, not a call name',
          at_rate: 'a setter alias (sample_rate=) that can\'t chain',
          channels: 'bundle element access (Channels#outputs)',
        }.freeze

        @enabled = ENV['MB_SOUND_RECIPES'] != '0'
        @block_iseqs = ObjectSpace::WeakKeyMap.new
        @other_bundles = ObjectSpace::WeakMap.new # (see .bundle_of)
        @seq = 0
        @wrapped = Hash.new { |h, k| h[k] = Set.new }

        class << self
          # Whether calls are recorded (MB_SOUND_RECIPES=0 turns it off).
          attr_accessor :enabled

          # Recorded names by target (class, module, or :sound, :numeric,
          # :array), for the guard spec and later importers.
          attr_reader :wrapped

          # The thread's recording state.
          def state
            Thread.current[:mb_sound_recipe] ||= State.new(0, nil, [], 0)
          end

          # The innermost build block Invocation running on this thread, or
          # nil at the top level.
          def scope
            state.scopes.last
          end

          # The recipe Record of +obj+, or nil (also for records copied from
          # another object by #dup).
          def record_of(obj)
            return nil unless obj.instance_variable_defined?(:@graph_recipe)
            rec = obj.instance_variable_get(:@graph_recipe)
            rec&.owner.equal?(obj) ? rec : nil
          end

          # The recorded bundle (a Channels a recorded call returned:
          # ping_pong, multitap, chorus) whose output +node+ is, or nil, so
          # bind and the inspector find a bundle's call from its outputs
          # when nothing took them by index (#note_elements; fixes-1030).
          # Kept in the node's @graph_bundle (preset on every GraphNode, so
          # node shapes don't vary).  (fixes-18: it was a WeakKeyMap from
          # output to bundle, but a WeakKeyMap's values are strong and a
          # bundle holds its outputs, so every recorded bundle and the
          # graph behind it stayed alive for good: 0.8 million objects left
          # by one spec file, and major GCs 10x slower in long processes.)
          # A frozen node or an output that isn't a GraphNode can't take the
          # variable: a WeakMap (weak keys and values) finds its bundle while
          # something else holds the bundle.
          def bundle_of(node)
            return @other_bundles[node] unless node.is_a?(GraphNode) && !node.frozen?

            node.instance_variable_get(:@graph_bundle)
          end

          # The Call that made +obj+ as seen from block scope +scope+ (the
          # scope's own Call for memoized objects returned in several
          # scopes), or nil.
          def call_of(obj, scope = nil)
            rec = record_of(obj)
            return nil unless rec
            return rec.scoped[scope] if rec.scoped&.key?(scope)
            rec.call
          end

          # Calls that configured +obj+ after it was made (Tone#at, #named...).
          def config_of(obj)
            record_of(obj)&.config || []
          end

          # Runs the block without recording the calls it makes (as if a
          # recorded call were running), e.g. a pending unison built from
          # its recorded stand-in (see Unison::Spec#built).
          def quietly
            st = state
            st.depth += 1
            begin
              yield
            ensure
              st.depth -= 1
            end
          end

          # Runs the block as at the top level, whatever call runs here: what it
          # makes is noted, and named, the same wherever it is asked for.
          def from_top(&) = Internal.with_local(:mb_sound_recipe, State.new(0, nil, [], 0), &)

          # True while calls are recorded (MB_SOUND_RECIPES isn't 0).
          def enabled?
            @enabled
          end

          # Gives +to+ the recipe of +from+ (an object standing in for it,
          # e.g. a blockless unison and the unison built for it later), so
          # graphs reading +to+ print it as +from+ was made.
          def share_record(from, to)
            rec = record_of(from)
            return if rec.nil? || to.frozen? || record_of(to)

            copy = Record.new(to, rec.call)
            copy.config = rec.config&.dup
            copy.scoped = rec.scoped&.dup
            to.instance_variable_set(:@graph_recipe, copy)
          end

          # True for objects that recipes are about.
          # (an object answering #printed_call? is a stand-in only printed,
          # never sampled: a call the code didn't make, Session::Container::
          # PrintedCall's `lfo * 0.5` for a level turned on a wire written
          # without one)
          def graph_object?(obj)
            obj.is_a?(GraphNode) || obj.is_a?(Channels) || obj.is_a?(MB::Sound::Notes) || obj.respond_to?(:printed_call?) ||
              obj.is_a?(MB::Sound::Filter) || obj.is_a?(MB::Sound::Sequence::Clip) || obj.is_a?(MultiOutput) ||
              obj.is_a?(MB::Sound::Sequence::Kit) || obj.is_a?(MB::Sound::Wavetable::KeyMap) ||
              obj.is_a?(MB::Sound::Sequence::Rhythm) || obj.is_a?(MB::Sound::Sequence::Groove)
          end

          def next_seq
            @seq += 1
          end

          # Runs a recorded method (see the module description).  Yields the
          # block to pass on (wrapped for build blocks).  +kind+ overrides
          # BUILD_BLOCKS for the block (:build for a Rack application, whose
          # block is the rack's; see Rack#call).
          def call(receiver, name, args, kwargs, block, kind: nil, written: nil)
            st = state
            return yield(block) if st.depth > 0 || !@enabled
            take_frame(st.scopes.last)

            if SILENT.include?(name)
              st.depth += 1
              begin
                return yield(block)
              ensure
                st.depth -= 1
              end
            end

            # A seed drawn when a document was saved, given back by its
            # loader: recorded as drawn (not in kwargs), so the graph saves
            # it as drawn again
            drawn = st.drawn
            st.drawn = nil
            seeds = nil
            pass_args = args # (what the method gets: the recorded kwargs may leave a given drawn seed out)
            pass_kwargs = kwargs
            if drawn && kwargs[:seed] == drawn
              kwargs = kwargs.except(:seed)
              seeds = [drawn]
            end

            kind = block && (kind || (BUILD_BLOCKS.include?(name) ? :build : :runtime))
            inv = st.scopes.last
            counts = inv ? (inv.counts ||= {}) : st.counts
            ordinal = counts && (counts[name] = counts.fetch(name, -1) + 1)
            rule = nil
            called = receiver
            if st.subs && ordinal
              # (an argument given again as something else: Recipe.substituting)
              call0 = Call.new(receiver, name, args, kwargs, nil, nil, nil, inv, 0, nil, nil, nil, nil, ordinal)
              if (rule = st.subs[key_of(call0)])
                args, kwargs = rule.call(args, kwargs)
                pass_args, pass_kwargs = rule.call(pass_args, pass_kwargs)
                # (a rule may give the receiver again too, a literal Pitch:
                # the method runs on it instead; editability-1)
                called = rule.receiver(receiver) if rule.respond_to?(:receiver)
              end
            end
            call = Call.new(called, name, args, kwargs, block, kind, nil, inv, 0, seeds, lane(st))
            call.written = written if written && written != name
            call.ordinal = ordinal
            pass = kind == :build ? wrap_block(block, call) : block

            st.depth += 1
            old_current = st.current
            st.current = call
            result = begin
              r = called.equal?(receiver) ? yield(pass, pass_args, pass_kwargs) : called.public_send(written || name, *pass_args, **pass_kwargs, &pass)
              # (and may set something on the result, at depth: a tone's
              # starting phase)
              rule.respond_to?(:after) ? rule.after(r) : r
            ensure
              st.depth -= 1
              st.current = old_current
            end

            call.seq = next_seq
            note(called, call, result)
            note_drawn_shape(call) if call.kwargs[:shape].is_a?(Array)
            note_implied_ring(result, call) if result.is_a?(Mixer)
            note_implied_drive_mode(result, call) if result.is_a?(FourPole) || result.is_a?(Channels)
            note_implied_makeup(result, call) if call.name == :reverb && !Reverb.default_makeup
            note_implied_dry(call) if DelayMethods.unsaid_dry?(call.name, call.kwargs)
            result
          end

          # A tremolo shape written as rows of points prints as the curve it
          # is (TremoloMethods.old_shape).
          def note_drawn_shape(call)
            return unless %i[tremolo trem amplitude_modulation].include?(call.name)
            call.kwargs = call.kwargs.merge(shape: TremoloMethods.curve_of_rows(call.kwargs[:shape]))
          end

          # An lp4 or diode that took a drive mode other than the default
          # from where it was built (a track of a set saved before format
          # 46, an old take; FourPole#implied_drive_mode) prints with it, so
          # what is saved from there keeps it.  `filter(:lp4)` has no
          # keyword for it: each of its filters, one a channel, is marked for
          # the set's writer (FourPole#unsaid_drive_mode).
          def note_implied_drive_mode(node, call)
            nodes = node.is_a?(Channels) ? node.instance_variable_get(:@outputs) : [node] # (a stereo input's filters; #to_a would be recorded as a call)
            nodes = nodes.select { |n| n.is_a?(FourPole) && n.implied_drive_mode }
            return if nodes.empty?
            return nodes.each { |n| n.unsaid_drive_mode = true } if call.name == :filter
            mode = nodes.first.implied_drive_mode
            return if call.kwargs[:drive_mode] || !%i[lp4 four_pole lowpass4 diode diode_ladder].include?(call.name)
            return unless record_of(node)&.call.equal?(call)
            call.kwargs = call.kwargs.merge(drive_mode: mode)
          end

          # A reverb made without the make-up gain because an older take or
          # document is playing (Reverb.default_makeup) is marked so, and
          # what is saved from there keeps its level (Reverb::OldLevels).
          def note_implied_makeup(result, call)
            return if call.kwargs.key?(:makeup)
            node = result.is_a?(Channels) ? result.instance_variable_get(:@outputs).first&.instance_variable_get(:@owner) : result
            return unless node.is_a?(Reverb) && !node.makeup?
            call.kwargs = call.kwargs.merge(makeup: Reverb::OldLevels::OWN)
          end

          # An echo made without its dry sound because an older take is
          # playing, or made what plays now (DelayMethods.echo_dry), prints
          # with that, so what is saved from there keeps it.
          def note_implied_dry(call)
            dry = DelayMethods.echo_dry
            call.kwargs = call.kwargs.merge(dry: dry) unless dry == 1
          end

          # A sum made where sums end with their first input (see
          # Mixer#ring_implied?) prints as `(a + b).ring(:first)`, so
          # documents saved from it keep the ending; sums directly inside
          # it drop theirs (ring applies to them too: `(a + b + c)
          # .ring(:first)`).  An explicit #ring replaces it.
          def note_implied_ring(mixer, call)
            rec = record_of(mixer)
            if call.name == :ring
              rec&.config&.delete(mixer.implied_ring_call) if mixer.implied_ring_call
              mixer.implied_ring_call = nil
              return
            end
            return unless rec && rec.call.equal?(call) && mixer.ring_implied?

            ring = Call.new(mixer, :ring, [:first], {}, nil, nil, nil, call.scope, next_seq, nil, nil)
            (rec.config ||= []) << ring
            mixer.implied_ring_call = ring
            mixer.summands.each do |s|
              next unless s.is_a?(Mixer) && s.implied_ring_call
              record_of(s)&.config&.delete(s.implied_ring_call)
              s.implied_ring_call = nil
            end
          end

          # Records +call+ on +result+ (see the module description).
          def note(receiver, call, result)
            return unless (graph_object?(result) || result.is_a?(MB::Sound::Wavetable)) && !result.frozen?

            rec = record_of(result)
            if result.equal?(receiver)
              # Configuration of an existing object; Pitches are values, so
              # a Pitch returning itself isn't configured
              return if result.is_a?(MB::Sound::Pitch) && !result.is_a?(MB::Sound::Notes::NotePitch)

              rec ||= result.instance_variable_set(:@graph_recipe, Record.new(result, nil))
              (rec.config ||= []) << call
            elsif rec.nil? || rec.call.nil?
              if rec
                rec.call = call
              else
                result.instance_variable_set(:@graph_recipe, Record.new(result, call))
              end
              note_outputs(result) if result.is_a?(Channels)
            elsif rec.call.scope != call.scope
              (rec.scoped ||= {}.compare_by_identity)[call.scope] ||= call unless Thread.current[:mb_sound_recipe_unlisted]
            end
          end

          # Remembers +bundle+ as the bundle of each of its outputs that
          # isn't already another recorded bundle's (see .bundle_of), and of
          # the multi-output node behind outputs that are its NodeOutputs
          # (a DelayNetwork's taps: traversals climb over them).
          def note_outputs(bundle)
            bundle.instance_variable_get(:@outputs).each do |o|
              next if o.is_a?(Numeric)

              note_bundle(o, bundle)
              note_bundle(GraphNode.climb_tee_tree(o), bundle)
            end
          end

          # Makes +bundle+ the bundle of +node+ (see .bundle_of) unless it
          # has one.
          def note_bundle(node, bundle)
            return if node.nil? || node.is_a?(Numeric) || !bundle_of(node).nil?

            if node.is_a?(GraphNode) && !node.frozen?
              node.instance_variable_set(:@graph_bundle, bundle)
            else
              @other_bundles[node] = bundle
            end
          end

          # Notes each channel of a recorded bundle +bundle+ as bundle[i]
          # (see ELEMENT_ACCESS).
          def note_elements(bundle)
            return unless @enabled && state.depth == 0 && record_of(bundle)
            take_frame(scope)

            outs = bundle.is_a?(Channels) ? bundle.instance_variable_get(:@outputs) : bundle.outputs
            outs.each_with_index do |o, idx|
              next if record_of(o) || o.frozen?
              call = Call.new(bundle, :[], [idx], {}, nil, nil, nil, scope, next_seq, nil, nil)
              o.instance_variable_set(:@graph_recipe, Record.new(o, call))
            end
          end

          # Notes each channel of +bundle+, a stand-in input made for
          # printing (a rack's stereo input; see Rack#build_on_stand_ins),
          # as bundle[i], so channels taken from it (`l, r = sig`,
          # `sig.left`) print as sig[0] and sig[1] with the bundle named as
          # an input.  The bundle itself stays unrecorded.
          def note_input_channels(bundle)
            return unless @enabled

            bundle.instance_variable_get(:@outputs).each_with_index do |o, idx|
              next if record_of(o) || o.frozen? || o.is_a?(Numeric)
              call = Call.new(bundle, :[], [idx], {}, nil, nil, nil, nil, next_seq, nil, nil)
              o.instance_variable_set(:@graph_recipe, Record.new(o, call))
            end
          end

          # Notes each row clip of recorded Kit +kit+ (its +rows+ Hash) as
          # kit[:row], so clips taken with kit.rows print that way.
          def note_rows(kit, rows)
            return unless @enabled && state.depth == 0 && record_of(kit)
            take_frame(scope)

            rows.each do |name, clip|
              next if record_of(clip) || clip.frozen?
              call = Call.new(kit, :[], [name], {}, nil, nil, nil, scope, next_seq, nil, nil)
              clip.instance_variable_set(:@graph_recipe, Record.new(clip, call))
            end
          end

          # The synth lane [index, count] calls are made in, :seeded inside
          # another MB::Sound.with_seed block (unison copies, drum voices:
          # their seeds derive from the parent's), or nil.
          def lane(st = state)
            MB::Sound::Synth.current_lane || (st.seeded > 0 ? :seeded : nil)
          end

          # Runs the block (which makes one recorded call given +seed:
          # seed+, e.g. a graph document's loader) so that call records
          # +seed+ as a seed it drew rather than one it was given: the
          # graph's recipe then prints it as drawn (drawn_seed(N) in graph
          # documents), and GraphIO.load(seeds: :fresh) redraws it.
          def given_drawn_seed(seed)
            st = state
            st.drawn = seed
            yield
          ensure
            st.drawn = nil
          end

          # Called by a recorded method that took keyword +kwarg+'s +value+
          # from elsewhere (seq's key: from the session key; seq-key-1): the
          # call being recorded, if it is one of +names+ and wasn't given
          # +kwarg+, prints with it, so the graph rebuilds the same anywhere.
          def implied(names, kwarg, value)
            return unless @enabled
            c = state.current
            return unless c && names.include?(c.name) && !c.kwargs.key?(kwarg)
            c.kwargs = c.kwargs.merge(kwarg => value)
          end

          # Called by MB::Sound.next_seed: remembers the seed on the call
          # being recorded, and marks the build block invocation that drew it.
          def drew_seed(seed)
            st = state
            # Seeds drawn inside MB::Sound.with_seed derive from its seed, so
            # a call made outside it (e.g. a top-level unison whose copies
            # draw) doesn't keep them.  Calls made inside it (lane set) do:
            # they're never printed (see #drawn_seed), but they keep
            # seed-drawing nodes in creation order (RubyWriter#seeded_key).
            st.current.seeds = (st.current.seeds || []) << seed if st.current && (st.seeded == 0 || st.current.lane)
            st.scopes.last&.seeded = true
          end

          # Runs the block with top-level calls counted (Call#ordinal), so
          # the calls it records can be named again (.key_of) when the same
          # code runs again (Arrangement tracks build their patches this
          # way).  Nested blocks count on in the outer one.
          def counting
            st = state
            return yield if st.counts
            st.counts = {}
            begin
              yield
            ensure
              st.counts = nil
            end
          end

          # Runs the block (which builds a graph, counting: see .counting)
          # with some calls' arguments given as something else: +subs+ is
          # a Hash { call key (.key_of) => callable(args, kwargs) returning
          # [args, kwargs] }.  The calls record the arguments they were
          # given (so `lp4(1200, resonance: knob(:"bass/resonance"))` prints).
          # Used by live literals (Arrangement::LiteralBinding).
          def substituting(subs)
            st = state
            old = st.subs
            st.subs = old ? old.merge(subs) : subs
            begin
              counting { yield }
            ensure
              st.subs = old
            end
          end

          # A key naming recorded call +call+ by where it was made: the
          # chain of enclosing build calls, each by name and ordinal, then
          # its own name and ordinal ([:top, :synth, 0, :lp4, 0]), the same
          # for every invocation of a build block (every synth lane).  Nil
          # for calls made outside a .counting block.
          #
          # A build call made outside one (no ordinal, at the top level: a
          # set document's writer wrapping a track's patch block as a
          # statement) counts as the top level for the calls inside it,
          # whose own counts start fresh as a .counting block's do.
          def key_of(call)
            key = []
            c = call
            8.times do
              return nil if c.ordinal.nil?
              key.unshift(c.name, c.ordinal)
              inv = c.scope
              return key.unshift(:top).freeze if inv.nil?
              c = inv.call
              return nil unless c
              return key.unshift(:top).freeze if c.ordinal.nil? && c.scope.nil?
            end
            nil
          end

          # Records a call made for its effect on a block argument (e.g. a
          # delay insert pipeline's d.fb { }) in the current block scope,
          # wrapping its build block.  Returns the block to keep.
          def statement(receiver, name, block)
            st = state
            inv = st.scopes.last
            return block unless @enabled && inv
            take_frame(inv)

            call = Call.new(receiver, name, [], {}, block, :build, nil, inv, next_seq, nil, lane(st))
            (inv.statements ||= []) << call
            wrap_block(block, call)
          end

          # Runs the block in a recorded scope of its own: an Invocation
          # (of +args+) of a Call named +name+ with ordinal +ordinal+, kept
          # nowhere, so the calls made inside are counted apart and keyed
          # under it ([:top, name, ordinal, :lp4, 0]; .key_of), while they
          # print as they always do.  A track's effect blocks build this
          # way (Arrangement::Fx.call_link), so a literal in one is told
          # from the patch's own (fx-recipes-1).
          def in_scope(name, ordinal, args)
            call = Call.new(MB::Sound, name, [], {}, nil, nil, nil, nil, 0, nil, nil, nil, nil, ordinal)
            scopes = state.scopes
            scopes.push(Invocation.new(args, nil, {}, false, nil, call, nil, nil))
            begin
              yield
            ensure
              scopes.pop
            end
          end

          # Runs the block, in which a build block that runs again (a Synth's, for
          # voices that join as it plays: Synth::Growth) isn't noted with its
          # first runs: they are what prints, and hold what they built.
          def unlisted(&) = Internal.with_local(:mb_sound_recipe_unlisted, true, &)

          # Wraps a build block so each call of it runs at depth 0 and records
          # an Invocation on +call+.
          def wrap_block(block, call)
            wrapped = proc do |*bargs, **kw|
              # Keyword arguments (a rack's extra ports) follow the
              # positional ones in the invocation's args
              inv = Invocation.new(kw.empty? ? bargs : bargs + kw.values, nil, {}, false, nil, call)
              (call.invocations ||= []) << inv unless Thread.current[:mb_sound_recipe_unlisted]
              st = Recipe.state
              saved = [st.depth, st.current]
              st.depth = 0
              st.current = nil
              st.scopes.push(inv)
              begin
                inv.result = Recipe.trace_locals(block, inv) {
                  kw.empty? ? block.call(*bargs) : block.call(*bargs, **kw)
                }
              ensure
                st.scopes.pop
                st.depth, st.current = saved
              end
            end
            wrapped.define_singleton_method(:arity) { block.arity }
            wrapped.define_singleton_method(:parameters) { |**kw| block.parameters(**kw) }
            wrapped.define_singleton_method(:lambda?) { block.lambda? }
            wrapped.define_singleton_method(:source_location) { block.source_location }
            wrapped
          end

          # Runs the block, storing +block+'s local variables (as of its
          # last return) in +inv+'s locals.
          #
          # The first recorded call made inside the block takes the Binding
          # of the block's frame (FastRecipe.frame_binding, see #take_frame),
          # and the locals are read from it after the block returns (a
          # Binding shares its frame's environment, so it sees their final
          # values).  Locals of blocks and lambdas nested inside a build
          # block aren't seen.  (The old TracePoint(:b_return) way made YJIT
          # discard all of its compiled code whenever it was enabled, 50-120
          # ms buffers after each scene change; scene-build branch,
          # 2026-10-12; removed by cleanup-2, 2026-10-31.)
          def trace_locals(block, inv, &run)
            if block.respond_to?(:graph_io_locals)
              # A block loaded from a graph document (GraphIO::Loader) keeps
              # the document's locals itself
              result = run.call
              block.graph_io_locals.each { |k, v| inv.locals[k] = v }
              return result
            end

            iseq = block_iseq(block)
            return run.call unless iseq

            inv.frame = iseq
            begin
              run.call
            ensure
              b = inv.frame
              inv.frame = nil
              b.local_variables.each { |v| inv.locals[v] = b.local_variable_get(v) } if b.is_a?(Binding)
            end
          end

          # Takes the Binding of the frame of the build block that +inv+
          # (an Invocation, or nil) is a call of, if not taken yet (see
          # #trace_locals).  Called by the recorder for calls made at depth
          # 0, i.e. by the user's code in the block.
          def take_frame(inv)
            return unless inv && (iseq = inv.frame).is_a?(RubyVM::InstructionSequence)
            inv.frame = MB::Sound::FastRecipe.frame_binding(iseq) || false
          end

          # The RubyVM::InstructionSequence of +block+ if it is a block
          # written in Ruby (not a Method or Symbol proc), else nil
          # (cached per block body).
          def block_iseq(block)
            iseq = RubyVM::InstructionSequence.of(block) rescue nil
            return nil unless iseq
            kind = @block_iseqs[iseq]
            @block_iseqs[iseq] = kind = (iseq.to_a[9] == :block) if kind.nil?
            kind ? iseq : nil
          end

          # The official name of method +name+ of +target+: the method it
          # aliases, if it is an alias (the definition at the end of its
          # super chain, past recorders and generated dispatchers), unless
          # KEEP_SPELLING lists it; else +name+.
          def official_name(target, name)
            return name if KEEP_SPELLING.key?(name)
            m = target.instance_method(name) rescue (return name)
            m = m.super_method while m.super_method
            m.original_name
          end

          # Prepends recorders for +names+ to +target+ (a class or module).
          # +key+ files the names for #wrapped.
          def record(target, names, key: target)
            names = names.map(&:to_sym) - @wrapped[key].to_a
            return if names.empty?

            mod = Module.new
            # Aliases share one recorder (so instance_method(:alias) stays
            # equal to the original); __callee__ is the name the code used
            groups = names.group_by { |name|
              um = target.instance_method(name) rescue nil
              um ? [um.owner, um.original_name] : name
            }
            groups.each_value do |(first, *aliases)|
              if target <= MB::Sound::Sequence::Kit && first == :rows
                # kit.rows hands out the row clips: they print as kit[:row]
                mod.define_method(first) do |*args, **kwargs, &block|
                  super(*args, **kwargs, &block).tap { |rows| Recipe.note_rows(self, rows) }
                end
              elsif target <= Channels && ([first] + aliases).any? { |n| ELEMENT_ACCESS.include?(n) }
                mod.define_method(first) do |*args, **kwargs, &block|
                  Recipe.note_elements(self)
                  super(*args, **kwargs, &block)
                end
              else
                official = ([first] + aliases).to_h { |n| [n, official_name(target, n)] }
                mod.define_method(first) do |*args, **kwargs, &block|
                  callee = __callee__
                  # (MIDI transforms taking arguments in either order record
                  # them canonically: `echo(3, 1.n32)` prints echo(1.n32, 3))
                  args = MB::Sound::MIDI::Stream.ordered_args(callee, args) if MB::Sound::MIDI::Stream::ARGUMENT_ORDER.key?(callee)
                  Recipe.call(self, official[callee] || callee, args, kwargs, block, written: callee) { |b, a = args, kw = kwargs| super(*a, **kw, &b) }
                rescue ArgumentError => e
                  raise ErrorFormat.argument_help(e, self, callee) || e
                end
              end
              aliases.each { |a| mod.send(:alias_method, a, first) }
            end
            target.prepend(mod)
            @wrapped[key].merge(names)
            names
          end
        end
      end
    end
  end
end

require_relative 'recipe/surface'
require_relative 'recipe/ruby_writer'

module MB
  module Sound
    module GraphNode
      module Recipe
        # #to_ruby for graph nodes, bundles, Notes, and clips.
        module ToRuby
          # Returns Ruby code that builds this graph again from the DSL calls
          # that built it (see Recipe::RubyWriter).  +inputs+ names free
          # inputs (e.g. `inputs: { midi: notes }`); +seeds: true+ prints the
          # random seeds drawn (seed: N), so noise and random phases rebuild
          # the same whatever the root seed.
          #
          #     220.hz.saw.filter(:lowpass, cutoff: 800).softclip.to_ruby
          #     # => "220.hz.saw.filter(:lowpass, cutoff: 800).softclip"
          def to_ruby(inputs: {}, seeds: false)
            RubyWriter.new(self, inputs: inputs, seeds: seeds).to_s
          end
          alias to_rb to_ruby
        end
      end

      include Recipe::ToRuby
      Channels.include(Recipe::ToRuby)
    end

    Notes.include(GraphNode::Recipe::ToRuby)
    Sequence::Clip.include(GraphNode::Recipe::ToRuby)
    Sequence::Kit.include(GraphNode::Recipe::ToRuby)

    # The console's `ruby node`.
    module RecipeMethods
      # Prints Ruby code that builds +graph+ (a node, bundle, synth, or an
      # Array of nodes) again (see GraphNode#to_ruby).  `ruby set` prints
      # the whole set as its set document, the text `save :gig, set` would
      # write (tracks, scenes, the flow, and last the metadata they carry;
      # GraphIO::SetWriter).  Returns nil.
      #
      # A name of the current Session (a Symbol, or a String naming
      # something) prints what it names (replay-save-1, the maintainer,
      # 2026-11-23: "print graph"): a track as the set document prints it
      # (its clip and knob lines first), a player's graph, a bus, knob, or
      # mute group's line, a rack's document.  `ruby players[:a]` prints
      # player :a's graph too.  Other names raise with what they are, or
      # the names nearby.
      #
      # A library entry prints as code that plays by itself, to paste and
      # change into a sound of your own: `ruby L.inst.acid` is a `track
      # :mine` with the sound's settings as `param` lines and its voice
      # written out, `ruby L.fx.hall` an `fx :mine` with every setting
      # (Library::Source).
      #
      # `ruby :pad, expand: true` prints track :pad with its library
      # instrument written out as the track's own block, at the values its
      # knobs have now, with its clip, effects, and level: pasted, it plays on
      # as it did, and every number in it is yours to change
      # (GraphIO::SetWriter::Expanded).
      #
      # Example (bin/sound.rb):
      #     s = 220.hz.saw.filter(:lowpass, cutoff: 800).softclip
      #     ruby s
      #     bg :a, s
      #     ruby :a
      def ruby(graph, inputs: {}, seeds: false, expand: false)
        # (code to keep: the edits, also while COMPARE plays without them)
        GraphNode::Knob.as_edited { print_ruby(graph, inputs, seeds, expand) }
      end

      private def print_ruby(graph, inputs, seeds, expand)
        return puts(Named.expanded(graph, Session.existing)) if expand && !graph.is_a?(Library::Entry)
        return puts(Library::Source.text(graph)) if graph.is_a?(Library::Entry) || graph.is_a?(Library::Composed)
        if graph.is_a?(Library::Heads::Query)
          one = graph.entries.first
          raise ArgumentError, "ruby prints one sound's code, and #{graph.path} is #{graph.entries.length}#{": ruby #{one.head_path}" if one} (#{graph.path} alone lists them)"
        end
        if graph.is_a?(Symbol) || graph.is_a?(String)
          text = Named.text(graph, Session.existing, inputs: inputs, seeds: seeds)
          return puts(text) if text
        end
        if graph.is_a?(Arrangement) || graph.respond_to?(:to_arrangement)
          begin
            puts GraphIO.dump(graph)
          rescue GraphIO::DumpError => e
            # (what a save would refuse still prints, with why)
            puts e.code if e.code
            puts "# FIXME(graph-io): #{e.message}"
          end
          return
        end
        puts GraphNode::Recipe::RubyWriter.new(graph, inputs: inputs, seeds: seeds).to_s
      end

      # What #ruby prints for a Session name.
      module Named
        module_function

        # The Ruby for what +name+ (a Symbol, a String, or a #players
        # description) names in +session+, or nil for a String naming
        # nothing (it prints as itself).  Raises ArgumentError for a
        # Symbol naming nothing #ruby prints.
        def text(name, session, inputs: {}, seeds: false)
          sym = name.is_a?(Session::PlayerLine) ? name.player : name.to_sym
          found = session && found_text(sym, session, inputs, seeds)
          return found if found
          return nil if name.is_a?(String) && !name.is_a?(Session::PlayerLine)

          kind = session&.names&.kind(sym)
          if kind
            raise ArgumentError, "ruby #{sym.inspect}: #{sym.inspect} is a #{kind}, which ruby doesn't print by name yet; ruby set prints the whole set"
          end
          near = session ? session.arrangement.tracks.keys + session.players.keys + session.names.to_h.keys + session.racks.names : []
          raise ArgumentError, "ruby #{sym.inspect}: no player, track, bus, knob, or rack is named #{sym.inspect}" \
                               "#{GraphIO.suggest(sym.inspect, near.uniq.map(&:inspect))}; ruby x prints a graph x (ruby set: the whole set)"
        end

        # The Ruby of track +name+ in +session+ with its instrument written out
        # (`ruby :pad, expand: true`).
        def expanded(name, session)
          sym = name.is_a?(Session::PlayerLine) ? name.player : name
          sym = sym.name if sym.is_a?(Arrangement::Track)
          tracks = session ? session.arrangement.tracks.keys : []
          unless (sym.is_a?(Symbol) || sym.is_a?(String)) && tracks.include?(sym.to_sym)
            what = sym.is_a?(Symbol) || sym.is_a?(String) ? sym.to_sym.inspect : 'this'
            raise ArgumentError, "expand: true writes out a track's instrument, and #{what} is no track" \
                                 "#{GraphIO.suggest(what, tracks.map(&:inspect))}: ruby :pad, expand: true"
          end
          set_piece(session.arrangement, sym.to_sym, expand: true)
        end

        # The Ruby for +sym+ in +session+, or nil.
        def found_text(sym, session, inputs, seeds)
          arr = session.arrangement
          # (a track you are designing prints as its code, values in
          # place: live knobs M1a, Session::Container#to_ruby)
          # (only a designed one: an undesigned library track prints as its
          # entry and with, as a set saves it: Library::Variants)
          # (a kit prints as its line and turns, designed or not: its
          # voices' knobs aren't names Ruby code can declare; ux-test of
          # live knobs M1b, bug 2)
          # (and a track of your own code, designed or not: its params stay
          # `param` lines inside its block, as you wrote them; ux-test of
          # live knobs M1b, friction 13)
          # (its effects on its line, as a set has them: the built graph has
          # them in the block, their knobs as params of the instrument)
          return set_piece(arr, sym, expand: true) if arr.tracks[sym]&.fx && own_code_track?(arr, sym)
          if arr.tracks.key?(sym) && (c = session.container_track(sym)) && (session.designed_track?(sym) || own_code_track?(arr, sym)) && !kit_track?(arr, sym) && (code = c.to_ruby)
            return code
          end
          return set_piece(arr, sym) if arr.tracks.key?(sym)
          # (a console player is a container too: `bg :pad, ...` with its
          # values in place and its live cables as wire lines)
          if (c = session.container?(sym)) && (code = c.to_ruby)
            return code
          end
          if (nodes = session.player_graph(sym))
            return GraphNode::Recipe::RubyWriter.new(nodes.length == 1 ? nodes[0] : nodes, inputs: inputs, seeds: seeds).to_s
          end
          piece = set_piece(arr, sym)
          return piece if piece
          # (a section of a sound you are designing, :"lead/filter": the
          # turn and wire lines that put it back as it is)
          owner, rest = Session::Name.split(sym)
          if rest && (c = session.container?(owner.to_sym)) && (code = c.section_ruby(rest))
            return code
          end
          rack = session.racks[sym]
          rack ? GraphIO.dump(rack) : nil
        end

        # True if track +name+ of +arr+ plays a patch block of its own (no
        # library entry, no bound literal) that declares params.
        def own_code_track?(arr, name)
          tr = arr.tracks[name] or return false
          return false unless tr.patch && !tr.patch.respond_to?(:literal_bindings) && Arrangement::InstrumentPatch.entry_of(tr.patch).nil?
          # (with params of its own, which print as `param` lines in its
          # block; one reading only set knobs prints as the set has it)
          c = arr.session.container?(name) or return false
          c.panel_scan
          c.knobs.any? { |k| k.cell&.kind == :panel && k.cell.container.equal?(c) }
        end

        # True if track +name+ of +arr+ plays a kit entry.
        def kit_track?(arr, name)
          tr = arr.tracks[name] or return false
          Arrangement::InstrumentPatch.entry_of(tr.patch)&.kind == :kit
        end

        # +name+'s lines in the set document (GraphIO::SetWriter#piece), or
        # nil; what a save would refuse still prints, with why.
        def set_piece(arr, name, expand: false)
          GraphIO::SetWriter.new(arr).piece(name, expand: expand)
        rescue GraphIO::DumpError => e
          [e.code, "# FIXME(graph-io): #{e.message}"].compact.join("\n")
        end
      end
    end
    extend RecipeMethods
  end
end
