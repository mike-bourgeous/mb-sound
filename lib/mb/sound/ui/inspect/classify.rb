module MB
  module Sound
    module UI
      module Inspect
        # Sorts the nodes of a played graph into the sections a sound
        # designer looks for (sound-design-nav-1, from the classifier of
        # research-sound-design-nav; design/notes/sound_design_ui.md,
        # Sections): SOURCE (oscillators, samples, struck bodies, glide),
        # FILTER, AMP (drive and the voice's amp), MOD (LFOs and modulators
        # not tied to one section), FX (effects, post-amp filters, pans),
        # the Minimoog way: each envelope sits in the section it shapes (an
        # amp envelope in AMP, a filter envelope in FILTER, a pitch
        # envelope in SOURCE).  Plumbing (Tees, constants, knobs, arithmetic,
        # note and synth wiring, ...) is hidden and counted by reason.
        #
        # Reads only settings (#sources, #feedback_sources, #port_info,
        # #param_info, recipes, preview data), never samples, so Poll calls
        # it on the painter thread.
        #
        #     r = Inspect::Classify.call(Inspect.roots(input))
        #     r.rows        # Rows, in section order
        #     r.hidden      # { 'tees' => 40, ... }
        #     r.unfit       # nodes that fit no section (a guard spec keeps it empty)
        module Classify
          # One shown row: +section+ (one of SECTIONS), +label+ (DSL words:
          # "saw", "lp4", "highpass"), +what+ (a few words of role: "amp
          # env", "post-amp EQ", or nil), +dest+ (where a control row goes:
          # ["lp4 cutoff"]), +count+ (every copy: synth lanes, unison copies,
          # channels), +copies+ (the copies one voice has in one channel),
          # +channels+ (2 for nodes after a stereo mixer), +nodes+ (the
          # copies), +voice+ (a drum voice's name, or nil), +part+ (the word
          # of a part a kit's voices share, :metal, or nil), +rank+ (where a
          # drum voice's row comes in the voice's own graph, as it was built,
          # whatever else plays), +stage+ (signal
          # order from the source, for sorting), +knobs+ (knob readers read
          # only through hidden arithmetic that reach this row, as
          # [[param name, reader], ...]: see .attach_knobs), +twin+ (the index of
          # an earlier row with a node like it, apart only by whose knobs its
          # numbers are, or nil: a stereo filter's right side, a bell's
          # second partial).
          Row = Data.define(:section, :label, :what, :dest, :count, :copies, :channels, :nodes, :voice, :part, :rank, :stage, :knobs, :twin) do
            def initialize(twin: nil, part: nil, rank: nil, **) = super
          end

          # The result of .call: +rows+, +hidden+ ({ reason => count }),
          # +plumbing+ ([[reason, node], ...] of the hidden nodes), +unfit+
          # (nodes in no section), +total+ (nodes walked), +lanes+ (synth
          # lanes).
          # +voice_knobs+ ({ voice => { knob => value } }: a kit's knob values
          # per drum voice, Drums::Voice#knobs), +own+ (how many of the rows,
          # from the first, are the patch's: all without an effect insert).
          Result = Data.define(:rows, :hidden, :plumbing, :unfit, :total, :lanes, :voice_knobs, :cutoff, :own)

          # Classes that are never shown (their settings are other nodes'
          # params), with the reason the hidden counts list them under.
          PLUMBING = {
            'GraphNode::Tee' => 'tees', 'GraphNode::Tee::Branch' => 'tees',
            'GraphNode::Constant' => 'constants', 'GraphNode::Knob' => 'knobs', 'GraphNode::Knob::Reader' => 'knobs',
            # (a builder's settings, shown on the builder; live knobs M5)
            'GraphNode::BuilderSection::Setting' => 'constants',
            # (an effect's: a number, and a time written as a musical length)
            'GraphNode::EffectSection::Live' => 'constants', 'GraphNode::EffectSection::LengthSetting' => 'constants',
            'GraphNode::Knob::AmountReader' => 'knobs', # (a live cable's amount)
            'GraphNode::FromHeld' => 'arithmetic', # (a number worked out from a knob: MidSide widths, laws)
            'Drums::AccentCurve' => 'constants', # (a kit's accent as the power its voices read: the kit's setting)
            'GraphNode::Multiplier' => 'arithmetic', 'GraphNode::Mixer' => 'arithmetic', 'GraphNode::ProcNode' => 'arithmetic',
            'GraphNode::BinaryOperation' => 'arithmetic', 'GraphNode::QualityResonance' => 'arithmetic', 'GraphNode::NoteFrequency' => 'note plumbing',
            'GraphNode::MapNode' => 'arithmetic', # (a cable written in code: its amount is the parameter's, live knobs M1a)
            'GraphNode::Strip' => 'arithmetic', # (a sum: its levels are the wires', live knobs M3b)
            # (a voice's own ramp, steps, and key-up: `integral(reset: v.trigger)`, `.round`, `(v.gate * -1).derivative`; library-pack-1)
            'GraphNode::Integral' => 'arithmetic', 'GraphNode::Derivative' => 'arithmetic', 'GraphNode::MathFunction' => 'arithmetic',
            'GraphNode::Silence' => 'sequencing', 'GraphNode::NodeSequence' => 'sequencing',
            'GraphNode::Port' => 'ports', 'Synth::Port' => 'ports', 'GraphNode::Ports::Port' => 'ports', 'Notes::EnvelopeInputs' => 'note plumbing', 'Notes::EnvelopeInputs::Port' => 'note plumbing',
            'Notes::Frequency' => 'note plumbing', 'Notes::Number' => 'note plumbing', 'Notes::Trigger' => 'note plumbing',
            'Notes::KeyTrigger' => 'note plumbing', 'Notes::NoteEnvelope::GmTime' => 'note plumbing', 'Notes::Choke' => 'note plumbing',
            'Notes::FadeIn' => 'note plumbing', 'Notes::Gate' => 'note plumbing', 'Notes::PitchMark' => 'note plumbing',
            'Notes::FlamMark' => 'note plumbing', 'Notes::Lift' => 'note plumbing',
            # (a strike kept going after a clip's end, nothing to turn; library-pack-1)
            'GraphNode::Ringdown' => 'note plumbing',
            # (the legato trigger and the melodic 808's ring turns; melodic-808-1)
            'Notes::LegatoTrigger' => 'note plumbing', 'Bass808::Turns' => 'note plumbing',
            # (every unison's copy frequencies since gen-midi-2: its detune param is the unison row's)
            'Unison::Detune' => 'unison detune', 'Unison::Detune::Output' => 'unison detune',
            'MIDI::Stream' => 'MIDI', 'MIDI::ClipSource' => 'MIDI', 'MIDI::Allocator' => 'MIDI', 'MIDI::Allocator::Lane' => 'MIDI',
            'MIDI::Transform::Place' => 'MIDI', # (a synth's own place in what others may read)
            'Synth' => 'synth wiring', 'Synth::Output' => 'synth wiring', 'GraphNode::ChannelMixer::Output' => 'multi-output wiring',
            'GraphNode::Reverb::ReverbOutput' => 'multi-output wiring', 'GraphNode::Dynamics::Output' => 'multi-output wiring',
            'GraphNode::Dynamics::EnvelopeFollower::Output' => 'multi-output wiring',
            'GraphNode::FilterBank::Output' => 'multi-output wiring',
            'GraphNode::Chorus::Tail' => 'multi-output wiring', 'GraphNode::Grains::Output' => 'multi-output wiring', 'GraphNode::MultitapDelay::DelayTap' => 'multi-output wiring',
            'GraphNode::FeedbackLoop::Variable' => 'multi-output wiring', 'Drums::Voice::Tap' => 'multi-output wiring',
            # (ping_pong's taps and the stereo bundle it reads; n109-1)
            'GraphNode::DelayNetwork::Tap' => 'multi-output wiring', 'GraphNode::Channels' => 'multi-output wiring',
            'Sequence::TempoNode' => 'tempo', 'SQ80::TimeScale' => 'tempo',
            'GraphNodeInput' => 'synth wiring', 'Drums::Kit' => 'synth wiring',
          }.freeze

          # Modulation sources with nothing to turn (shown as where a row's
          # param comes from, never as rows).
          CONTROLLERS = %w[
            Notes::Velocity Notes::Accent Notes::StruckAccent Notes::Lift Notes::Control Notes::ParamControl Notes::Bend Notes::Aftertouch Notes::PolyPressure Notes::Pressure Notes::Newest Notes::Resonance
          ].freeze

          ENVELOPES = %w[Envelope Notes::NoteEnvelope].freeze
          MODULATORS = %w[GraphNode::Drift GraphNode::SampleHold GraphNode::Dust GraphNode::Quantize].freeze
          OSCILLATORS = %w[Tone Notes::KeyedTone GraphNode::ChannelMixer::Unison GraphNode::SamplerVoice GraphNode::Grains GraphNode::HarmonicTable].freeze
          FILTERS = %w[GraphNode::FourPole GraphNode::Formant GraphNode::DiodeLadder GraphNode::FilterBank GraphNode::FilterBank::Router].freeze
          RESONATORS = %w[GraphNode::ModalResonator GraphNode::Resonator].freeze
          # (DbShaper: the melodic 808's fuzz; melodic-808-1)
          SHAPERS = %w[GraphNode::Shaper GraphNode::CurveShaper GraphNode::DbShaper].freeze
          EFFECTS = %w[
            GraphNode::Reverb GraphNode::Chorus GraphNode::MultitapDelay GraphNode::FeedbackLoop GraphNode::Dynamics
            GraphNode::Dynamics::Limiter GraphNode::Dynamics::TransientShaper GraphNode::Dynamics::EnvelopeFollower
            GraphNode::Dynamics::Crossover::Band GraphNode::Decimator GraphNode::Sounding GraphNode::DelayNetwork
          ].freeze
          ARITHMETIC = %w[GraphNode::Multiplier GraphNode::Mixer GraphNode::Strip GraphNode::ProcNode GraphNode::BinaryOperation GraphNode::MapNode].freeze
          TRIGGERS = %w[Notes::Trigger Notes::KeyTrigger Notes::LegatoTrigger GraphNode::Dust].freeze
          # (always control signals, wherever they are)
          CONTROL = %w[
            Notes::Glide Notes::Frequency Notes::Number Notes::Trigger Notes::KeyTrigger Notes::LegatoTrigger Bass808::Turns Sequence::TempoNode Sequence::Tween SQ80::TimeScale
            Notes::Gate Notes::PitchMark Notes::FlamMark Notes::Lift
            GraphNode::Drift GraphNode::Constant GraphNode::Knob GraphNode::Knob::Reader Unison::Detune Unison::Detune::Output
          ].freeze

          # DSL words for node classes without a recipe of their own.
          WORDS = {
            'GraphNode::FourPole' => 'lp4', 'GraphNode::DiodeLadder' => 'diode', 'Notes::NoteEnvelope' => 'env', 'Envelope' => 'env',
            'GraphNode::ChannelMixer::Unison' => 'unison', 'GraphNode::Reverb' => 'reverb', 'GraphNode::Chorus' => 'chorus',
            'GraphNode::Dynamics' => 'compress', 'GraphNode::Formant' => 'formant', 'GraphNode::FilterBank' => 'filter_bank', 'GraphNode::FilterBank::Router' => 'filter_bank', 'GraphNode::ModalResonator' => 'resonate',
            'GraphNode::Resonator' => 'ping', 'Notes::Glide' => 'glide', 'Sequence::Tween' => 'tween', 'GraphNode::Decimator' => 'decimate',
            'GraphNode::ChannelMixer::Pan' => 'pan', 'GraphNode::Drift' => 'drift', 'GraphNode::SampleHold' => 'sample_hold',
            'GraphNode::Dust' => 'dust', 'GraphNode::MultitapDelay' => 'multitap', 'GraphNode::FeedbackLoop' => 'feedback',
            'GraphNode::Sounding' => 'sounding', 'GraphNode::Quantize' => 'quantize', 'GraphNode::Dynamics::Limiter' => 'limit',
            'GraphNode::Dynamics::EnvelopeFollower' => 'envelope',
            'GraphNode::Dynamics::Crossover::Band' => 'bands', 'Drums::Repeats' => 'bursts', 'Drums::ChokeGate' => 'choke', 'Drums::NoteLevel' => 'note level',
          }.freeze

          module_function

          # The class name without MB::Sound:: (kept by class: a graph of a
          # thousand nodes asks for it about thirty thousand times).
          def short_class(n)
            c = n.class
            SHORT[c] || (c == Notes::KeyedLfo ? SHORT[c] = 'Tone' : c.name ? SHORT[c] = c.name.delete_prefix('MB::Sound::').freeze : '')
          end
          SHORT = {}.compare_by_identity
          private_constant :SHORT

          # The recorded call's method name of +n+, or nil.
          def call_name(n)
            rec = n.instance_variable_defined?(:@graph_recipe) ? n.instance_variable_get(:@graph_recipe) : nil
            c = rec.respond_to?(:call) ? rec.call : nil
            c && (c.respond_to?(:written) && c.written || c.name)
          end

          def preview(n)
            n.respond_to?(:preview_data) ? (n.preview_data rescue nil) : nil
          end

          # The node a source really is: through Tee branches to the Tee's
          # input (only Tees: other multi-output nodes keep their outputs,
          # whose inputs differ per channel).
          def resolve(s)
            8.times do
              if s.is_a?(GraphNode::Tee::Branch) then s = s.original_source
              elsif s.is_a?(GraphNode::Tee) && s.respond_to?(:sources) then s = s.sources.values.first
              else break
              end
            end
            s
          rescue StandardError
            s
          end

          # What node +n+ reads when it reads +s+: a compressor's or a limiter's
          # output stands for its owner, which has the settings and which no
          # reader of an output reaches (the owner reads its outputs).
          def read_by(n, s)
            s = resolve(s)
            s.is_a?(GraphNode::Dynamics::Output) && !s.original_source.equal?(n) ? s.original_source : s
          end

          # +n+'s inputs as [[name, role, source], ...] (numbers left out).
          def ins(n)
            if n.respond_to?(:port_info)
              return inputs_of(n).map { |name, role, source|
                s = read_by(n, source)
                # (an output's owner is what it plays, whatever its name for it: a multitap's tap)
                [name, role == :param && Settings.outputs_of(s).any? { |o| o.equal?(n) } ? :main : role, s]
              }
            end
            return [] unless n.respond_to?(:sources)
            (n.sources rescue {}).reject { |_, s| s.is_a?(Numeric) || s.nil? }.map { |name, s|
              [name, name.to_s.match?(GraphNode::Traversable::MAIN_INPUT) ? :main : :param, read_by(n, s)]
            }
          end

          # [[name, role, source], ...] of node +n+'s inputs that read a node, as
          # its #port_info says; without the rest of it (types, outputs, the
          # numbers) where the class keeps Traversable's.
          def inputs_of(n)
            tr = GraphNode::Traversable
            # (GraphNode::Ports only adds outputs)
            unless plain_ports?(n)
              return n.port_info[:in].filter_map { |p| [p[:name], p[:role], p[:source]] unless p[:source].is_a?(Numeric) || p[:source].nil? }
            end

            list = n.sources.filter_map { |name, s| [name, tr.owner_edge?(n, s) ? :main : n.port_role(name), s] unless s.is_a?(Numeric) || s.nil? }
            list.concat(n.feedback_sources.filter_map { |name, s| [name, :feedback, s] unless s.is_a?(Numeric) || s.nil? })
          rescue StandardError
            []
          end

          # True if node +n+'s inputs are its #sources with the roles of
          # GraphNode::Traversable, as every class but a few has them.
          def plain_ports?(n)
            plain = PLAIN_PORTS[n.class]
            return plain unless plain.nil?

            tr = GraphNode::Traversable
            PLAIN_PORTS[n.class] = [tr, GraphNode::Ports].include?(n.method(:port_info).owner) && n.method(:input_port_info).owner.equal?(tr)
          end
          PLAIN_PORTS = ObjectSpace::WeakKeyMap.new
          private_constant :PLAIN_PORTS

          def plumbing?(n) = PLUMBING.key?(short_class(n))
          def envelope?(n) = ENVELOPES.include?(short_class(n))
          def controller?(n) = CONTROLLERS.include?(short_class(n))
          def arithmetic?(n) = ARITHMETIC.include?(short_class(n))
          def lfo?(n) = LFOS.include?(short_class(n)) && call_name(n) == :lfo
          LFOS = %w[Tone GraphNode::Multiplier GraphNode::CurveShaper].freeze
          private_constant :LFOS

          # Nodes that are control signals wherever they are.
          def control?(n)
            envelope?(n) || controller?(n) || lfo?(n) || CONTROL.include?(short_class(n))
          end

          # The DSL word for +n+ (never a class name).
          def label(n)
            return n.name.to_s if short_class(n) == 'Drums::Voice'
            if short_class(n) == 'MIDI::ClipSource' && (b = Library::Generators.origin(n.clip))
              return b.entry.name.to_s
            end
            # (a node named without a name, a chorus's multitap, falls through:
            # an empty title was a row Up and Down landed on with nothing drawn)
            return Internal.plain_copy(n.graph_node_name.to_s) if n.respond_to?(:named?) && n.named? && !n.graph_node_name.to_s.empty?
            d = preview(n)
            return d[:filter_type].to_s if d.is_a?(Hash) && d[:filter_type]
            return d[:mode].to_s if d.is_a?(Hash) && d[:mode]
            return base_word(n) if short_class(n) == 'Filter::SampleWrapper' && !%i[delay smooth].include?(call_name(n))
            cn = call_name(n)
            return cn.to_s if cn && cn.to_s.match?(/\A[a-z]/) && cn.to_s != 'constant'
            return n.wave_type.to_s if n.respond_to?(:wave_type) && n.wave_type
            WORDS[short_class(n)] || Inspect.snake(short_class(n).split('::').last)
          end

          # [[param, Knob::Reader], ...] for the track knobs steering the
          # generator clip ClipSource +n+ plays (Library::Generators.knobs_of),
          # as a row's knobs (frozen; empty for other clips).
          def generator_knobs(n)
            clip = n.respond_to?(:clip) ? n.clip : nil
            knobs = clip.is_a?(Sequence::Clip) ? Library::Generators.knobs_of(clip) : nil
            return [].freeze if knobs.nil? || knobs.empty?
            knobs.map { |param, k| [param, GraphNode::Knob::Reader.new(k)].freeze }.freeze
          end

          # A wrapped filter's kind when it has no cookbook type ("comb").
          def base_word(n)
            f = n.instance_variable_defined?(:@base_filter) ? n.instance_variable_get(:@base_filter) : nil
            f ? Inspect.snake(f.class.name.split('::').last) : 'filter'
          end

          # Every node of graph +roots+: their #graph where they have one,
          # plus everything reachable through #sources and
          # #feedback_sources (ChannelMixers have no #graph), without
          # numbers.
          def walk(roots)
            seen = {}
            out = []
            stack = roots.flat_map { |r| [r, *(r.respond_to?(:graph) ? (r.graph rescue []) : [])] }
            until stack.empty?
              n = stack.pop
              next if n.nil? || n.is_a?(Numeric) || seen[n.__id__]
              seen[n.__id__] = true
              out << n
              stack << n.original_source if n.is_a?(GraphNode::Dynamics::Output)
              (n.sources rescue {}).each_value { |x| stack << x } if n.respond_to?(:sources)
              (n.feedback_sources rescue {}).each_value { |x| stack << x } if n.respond_to?(:feedback_sources)
            end
            out
          end

          # Classifies graph +roots+ (Inspect.roots of a player's input).
          #
          # +patch+: with a track's effect insert, the roots of the patch alone
          # (Arrangement::Fx.patch_roots), whose rows are then those it has
          # without one, whatever the insert does with the sound (page-hold-1:
          # an organ's `perc`, a loose knob on SOURCE, went to FILTER 4 with
          # an amp after it, and an insert's envelope took ENV's columns from
          # the voice's); the rows of what comes after it follow them.
          def call(roots, patch: nil)
            return sort(roots) if patch.nil? || patch.empty?

            a = sort(patch)
            b = sort(roots, before: walk(patch).to_h { |n| [n.__id__, true] })
            rows = a.rows + b.rows.map { |r| r.twin ? r.with(twin: r.twin + a.rows.length) : r }
            a.with(rows: rows.freeze, hidden: a.hidden.merge(b.hidden) { |_, x, y| x + y }.freeze, plumbing: (a.plumbing + b.plumbing).freeze,
                   unfit: (a.unfit + b.unfit).freeze, total: a.total + b.total)
          end

          # .call of one graph.  +before+ ({ node id => true }): the nodes of
          # the patch an insert plays after, which are only what it reads:
          # the Result has the others.
          def sort(roots, before: nil)
            all = walk(roots)
            after = before ? ->(n) { !before[n.__id__] } : ->(_) { true }
            edges = {}
            all.each { |n| edges[n.__id__] = ins(n) }
            users = Hash.new { |h, k| h[k] = [] }
            all.each do |n|
              next if n.is_a?(GraphNode::Tee) || n.is_a?(GraphNode::Tee::Branch)
              edges[n.__id__].each { |name, role, s| users[s.__id__] << [n, name, role] }
            end
            edge = ->(n) { edges[n.__id__] ||= ins(n) }

            # Control-derived arithmetic: arithmetic whose inputs are all
            # control (velocity-scaled envelopes, `2 ** lfo`, `cut * lfo`).
            # Wrapped filters whose main inputs are all control are control
            # too (acid's accent sweep: a FirstOrder lowpass on the
            # envelope; inspector-nav-1: it was a FILTER row with nothing to
            # turn, where Up and Down stuck).
            ctrl = {}
            arith = all.select { |n| arithmetic?(n) || short_class(n) == 'Filter::SampleWrapper' }
            loop do
              grew = false
              arith.each do |n|
                next if ctrl[n.__id__]
                e = edge.(n)
                e = e.select { |_, role, _| role == :main } if short_class(n) == 'Filter::SampleWrapper'
                next if e.empty? || !e.all? { |_, _, x| control?(x) || ctrl[x.__id__] }
                ctrl[n.__id__] = true
                grew = true
              end
              break unless grew
            end

            # The audio path: from the roots back through main, side, and
            # feedback inputs, never into control nodes.
            signal = {}
            depth = {}
            queue = roots.map { |r| [resolve(r), 0] }
            until queue.empty?
              n, d = queue.shift
              next if signal[n.__id__] || control?(n) || ctrl[n.__id__]
              signal[n.__id__] = n
              depth[n.__id__] = d
              edge.(n).each do |_name, role, s|
                next unless %i[main side feedback].include?(role)
                next if s.respond_to?(:port_type) && s.port_type == :notes
                queue << [s, d + 1]
              end
            end
            max = depth.values.max || 0
            stage = depth.transform_values { |d| max - d }

            # Amp stages (signal Multipliers fed by an envelope); the voice's
            # amp is the one nearest the output (others are a layer's level,
            # like a noise burst's envelope); post-amp nodes follow it.
            env_fed = ->(s) { envelope?(s) || ctrl[s.__id__] && feeds_through_arith?(s, edges) { |x| envelope?(x) } }
            amp_ids = signal.values.select { |n| short_class(n) == 'GraphNode::Multiplier' && edge.(n).any? { |_, _, s| env_fed.(s) } }.map(&:__id__)
            # (never one of an insert's: the voice's amp is the patch's)
            of_patch = before ? amp_ids.select { |id| before[id] } : amp_ids
            main_depth = of_patch.map { |id| depth[id] }.compact.min
            main_amps = of_patch.select { |id| depth[id] == main_depth }
            post = {}
            stack = main_amps.dup
            until stack.empty?
              id = stack.pop
              users[id].each do |u, _, _|
                next unless signal[u.__id__] && !post[u.__id__]
                post[u.__id__] = true
                stack << u.__id__
              end
            end

            parts = kit_parts(all)
            ranks = drum_ranks(all)
            voice_of = drum_voices(all).except(*parts.keys)

            # Nodes after a stereo mixer (unison, pan) run once per channel.
            chan = {}
            all.each do |n|
              next unless n.is_a?(GraphNode::ChannelMixer) && n.respond_to?(:outputs) && ((n.outputs.length rescue 1) > 1)
              stack = [n.__id__]
              until stack.empty?
                id = stack.pop
                users[id].each do |u, _, _|
                  next if chan[u.__id__]
                  chan[u.__id__] = true
                  stack << u.__id__
                end
              end
            end

            hidden = Hash.new(0)
            plumbing = []
            unfit = []
            found = [] # [node, section, what]
            hide = ->(n, why) { hidden[why] += 1; plumbing << [why, n] }
            mine, cutoff = own_filters(all, signal, post, edge)
            post_amp = ->(n) { post[n.__id__] && !mine[n.__id__] } # (a filter after the amp is an effect, but the instrument's own)
            all.each do |n|
              sc = short_class(n)
              sig = signal.key?(n.__id__)
              sec, what =
                # (a drum voice's own row: its settings, tune decay tone
                # ...; editability-1; before, hidden as plumbing, its
                # settings only a dim line under the voice strip)
                if sc == 'Drums::Voice' then [:source, 'voice']
                # (a library generator's clip steered by the track's knobs:
                # a row of its params, density, energy, ...; gen-knobs-1)
                elsif sc == 'MIDI::ClipSource' && !generator_knobs(n).empty? then [:source, 'notes']
                # (a kit whose whole tune a track's knob gave, :"drums/tune": a
                # row of its own before the voices'; kit-tune-1)
                elsif sc == 'Drums::Kit' && !(n.param_info rescue {}).empty? then [:source, 'kit']
                elsif sc == 'Drums::Repeats' then [:amp, 'bursts']
                elsif sc == 'Drums::ChokeGate' then [:amp, 'choke']
                elsif sc == 'Drums::NoteLevel' then [:amp, 'note level']
                elsif lfo?(n) && sc == 'GraphNode::Multiplier' then [:mod, 'lfo']
                elsif sc == 'Tone' && !sig && lfo_internal?(n, users) then hide.(n, 'lfo internals'); next
                elsif plumbing?(n) then hide.(n, PLUMBING[sc]); next
                elsif controller?(n) then hide.(n, 'controllers'); next
                elsif envelope?(n) then [:env, nil]
                elsif lfo?(n) || sc == 'GraphNode::Drift' then [:mod, 'lfo']
                elsif MODULATORS.include?(sc) then sig ? (sc == 'GraphNode::Dust' ? [:source, nil] : [:fx, 'crush']) : [:mod, nil]
                elsif sc == 'Notes::Glide' then [:source, 'pitch']
                elsif sc == 'Sequence::Tween' then [:mod, nil]
                elsif OSCILLATORS.include?(sc)
                  if sig then [:source, nil]
                  elsif sc == 'Notes::KeyedTone' then [:source, 'FM operator']
                  else [:mod, 'lfo']
                  end
                elsif RESONATORS.include?(sc) then struck?(n, edges) ? [:source, 'struck body'] : [:filter, 'resonator']
                elsif FILTERS.include?(sc) then post_amp.(n) ? [:fx, 'post-amp'] : [:filter, nil]
                elsif sc == 'Filter::SampleWrapper'
                  d = preview(n)
                  cn = call_name(n)
                  if d.is_a?(Hash) && d[:filter_type] then post_amp.(n) ? [:fx, 'post-amp EQ'] : [:filter, nil]
                  elsif cn == :delay then [:fx, 'delay']
                  elsif cn == :smooth then hide.(n, 'smoothing'); next
                  # (a filter of control signals: see ctrl above)
                  elsif ctrl[n.__id__] then hide.(n, 'smoothing'); next
                  elsif base_word(n) == 'delay' then [:fx, 'delay']
                  else post_amp.(n) ? [:fx, 'post-amp'] : [:filter, nil]
                  end
                elsif SHAPERS.include?(sc) && !sig then hide.(n, 'control shaping'); next
                elsif SHAPERS.include?(sc) then post[n.__id__] ? [:fx, 'drive'] : [:amp, 'drive']
                elsif EFFECTS.include?(sc) then [:fx, nil]
                elsif n.is_a?(GraphNode::ChannelMixer) then [:fx, 'out']
                else [:other, nil]
                end
              found << [n, sec, what]
              unfit << n if sec == :other
            end

            # Envelopes and modulators: where they go; envelopes join the
            # section of what they shape
            section_of = {}
            found.each { |n, sec, _| section_of[n.__id__] = sec unless %i[env mod].include?(sec) }
            found.map! do |n, sec, what|
              next [n, sec, what, []] unless %i[env mod].include?(sec)
              dests = destinations(n, users, signal, main_amps, amp_ids)
              texts = dests.map(&:first).uniq.first(3)
              if sec == :env
                what ||= env_role(texts)
                sec = env_section(what, dests, section_of)
              end
              [n, sec, what, texts]
            end

            # Copies with the same settings are one row (a synth's lanes, whose
            # knobs are the same; two effects alike in a row are two)
            groups = found.group_by { |n, sec, what, dest| [sec, label(n), what, dest, voice_of[n.__id__], parts[n.__id__], n.class, Settings.whose(n), settings_sig(n), after.(n)] }
            lanes = [all.count { |n| short_class(n) == 'MIDI::Allocator::Lane' }, 1].max
            rows = groups.map { |(sec, lab, what, dest, voice, part), list|
              nodes = list.map(&:first)
              stereo = nodes.length.even? && nodes.all? { |n| chan[n.__id__] }
              channels = stereo ? 2 : 1
              copies = nodes.length
              copies /= lanes if lanes > 1 && copies % lanes == 0
              copies /= channels if channels > 1 && copies % channels == 0
              Row.new(section: sec, label: lab.freeze, what: what&.freeze, dest: dest.map(&:freeze).freeze, count: nodes.length, copies: copies,
                      channels: channels, nodes: nodes.freeze, voice: voice, part: part, knobs: [].freeze, rank: voice && nodes.filter_map { |n| ranks[n.__id__] }.min,
                      stage: short_class(nodes.first) == 'MIDI::ClipSource' ? -1 : nodes.map { |n| stage[n.__id__] || 999 }.min) # (the notes first)
            }
            order = SECTIONS + [:other]
            rows.sort_by!.with_index { |r, i| [r.voice.to_s, order.index(r.section) || 99, r.stage, i] }
            rows = attach_knobs(before ? all.select(&after) : all, users, rows)
            rows = rows.select { |r| after.(r.nodes.first) } if before
            rows = with_voices(rows, all.select { |n| after.(n) && short_class(n) == 'Synth' && (n.attached_cell(:voices) || n.says_legato?) })
            rows = mark_twins(rows)
            rows = rows.map { |r| short_class(r.nodes.first) == 'MIDI::ClipSource' ? r.with(knobs: generator_knobs(r.nodes.first)) : r }
            voice_knobs = all.each_with_object({}) { |n, h|
              next unless short_class(n) == 'Drums::Voice' && n.respond_to?(:knobs) && n.knobs.is_a?(Hash)
              h[n.name] ||= Internal.plain_copy(n.knobs.select { |_, v| v.is_a?(Numeric) || v.is_a?(Symbol) }.transform_values { |v| v.is_a?(Numeric) ? v.to_f : v })
            }.freeze
            if before
              plumbing = plumbing.select { |_, n| after.(n) }
              hidden = plumbing.map(&:first).tally
              unfit = unfit.select(&after)
            end
            Result.new(rows: rows.freeze, hidden: hidden.freeze, plumbing: plumbing.freeze, unfit: unfit.freeze, total: all.count(&after), lanes: lanes, voice_knobs: voice_knobs, cutoff: cutoff, own: rows.length)
          end

          # +rows+ with one for each of +synths+: how many voices it plays, or
          # how a one-voice one takes joined notes where its code says so, last
          # in AMP.  Put in once the others are sorted: a synth reads everything, so
          # among them it drew the levels on its way out to its own row.
          def with_voices(rows, synths)
            return rows if synths.empty?

            order = SECTIONS + [:other]
            at = rows.index { |r| r.voice.nil? && (order.index(r.section) || 99) > order.index(:amp) } || rows.length
            mine = synths.map { |n|
              Row.new(section: :amp, label: (n.says_legato? ? 'joined notes' : 'voices').freeze, what: nil, dest: [].freeze, count: 1, copies: 1, channels: 1, nodes: [n].freeze, voice: nil, part: nil, knobs: [].freeze, stage: 999)
            }
            [*rows[0...at], *mine, *rows[at..]]
          end

          # The filters after the amp that are the instrument's own all the
          # same ({ node id => true }), and its cutoff's knob: those whose
          # cutoff its declared `cutoff` sets (string_clav's lowpass follows
          # its damper, and its cutoff was among the effects), when none before
          # the amp has it (an echo's filter may follow the same knob).  Only
          # an instrument's declared one: a knob typed or bound on a track
          # moves no filter to another page while it plays.
          def own_filters(all, signal, post, edge)
            list = all.filter_map { |n|
              next unless signal[n.__id__] && (FILTERS.include?(short_class(n)) || short_class(n) == 'Filter::SampleWrapper')
              k = declared_cutoff(n, edge) and [n, k]
            }
            [list.all? { |n, _| post[n.__id__] } ? list.to_h { |n, _| [n.__id__, true] } : {}, list.first&.last]
          end

          # The knob, by name, that an instrument declares as its `cutoff` and
          # filter +n+'s cutoff reads, alone or through arithmetic and
          # smoothing; or nil.  The graph says it (Knob::Reader#declares),
          # whatever track or player it is on and whatever waits to replace it.
          def declared_cutoff(n, edge)
            queue = edge.(n).filter_map { |port, _, s| s if port.to_s.sub(/_\d+\z/, '') == 'cutoff' }
            seen = {}
            until queue.empty? || seen.length > 40
              m = resolve(queue.shift)
              next if seen[m.__id__]
              seen[m.__id__] = true
              if (k = ValueSource.knob_of(m))
                return k.name if m.respond_to?(:declares) && m.declares&.include?(:cutoff)
              elsif arithmetic?(m) || SHAPERS.include?(short_class(m)) || call_name(m) == :smooth
                queue.concat(edge.(m).map(&:last))
              end
            end
            nil
          end

          # True if Tone +n+ only feeds `lfo` nodes (an LFO's inner tone).
          def lfo_internal?(n, users)
            list = users[n.__id__].reject { |u, _, _| u.is_a?(GraphNode::Tee) || u.is_a?(GraphNode::Tee::Branch) }
            !list.empty? && list.all? { |u, _, _| lfo?(u) && short_class(u) == 'GraphNode::Multiplier' }
          end

          # The section an envelope of role +what+ going to +dests+ joins
          # (sound-design-nav-1, the maintainer's "Fewer, envelopes inside").
          def env_section(what, dests, section_of)
            case what
            when 'amp env', 'level env', 'bursts' then :amp
            when 'filter env' then :filter
            when 'pitch env', 'layer env' then :source
            else
              dests.each do |_, node|
                sec = node && section_of[node.__id__]
                return sec if sec && sec != :other
              end
              :mod
            end
          end

          # True if +s+ is (or is reached through a few arithmetic nodes
          # from) a node for which the block is true.
          def feeds_through_arith?(s, edges, depth = 3, &blk)
            return true if blk.call(s)
            return false if depth == 0 || !arithmetic?(s)
            (edges[s.__id__] || ins(s)).any? { |_, _, x| feeds_through_arith?(x, edges, depth - 1, &blk) }
          end

          # Where control node +n+ goes: [[text, node], ...] for its first
          # non-arithmetic users ("lp4 cutoff", "amp", "pitch"; the node is
          # the user, nil for amp and pitch).
          def destinations(n, users, signal, main_amps, amp_ids)
            out = []
            seen = {}
            queue = [n]
            until queue.empty? || out.length >= 4
              m = queue.shift
              next if seen[m.__id__]
              seen[m.__id__] = true
              users[m.__id__].each do |u, port, _role|
                if main_amps.include?(u.__id__) then out << ['amp', nil]
                elsif amp_ids.include?(u.__id__) then out << ["level (#{layer_of(u, signal)})", u]
                elsif signal[u.__id__] && arithmetic?(u) then out << ['level', u]
                elsif short_class(u) == 'Notes::Frequency' || u.is_a?(Notes::Glide) || (u.is_a?(Notes::Number) && short_class(u) == 'Notes::Number') then out << ['pitch', nil]
                elsif plumbing?(u) || !signal[u.__id__] && (SHAPERS.include?(short_class(u)) || MODULATORS.include?(short_class(u))) then queue << u
                else out << ["#{label(u)} #{port.to_s.sub(/_\d+\z/, '')}", u]
                end
              end
            end
            out
          end

          def env_role(dest)
            return 'amp env' if dest.include?('amp')
            return 'layer env' if dest.any? { |d| d.start_with?('level (') }
            return 'filter env' if dest.any? { |d| d.match?(/\A(lp4|diode|lowpass|highpass|bandpass|notch|formant|filter|peak)/) }
            return 'pitch env' if dest.include?('pitch')
            return 'level env' if dest.include?('level')
            dest.empty? ? 'unused' : 'mod env'
          end

          # The oscillator a layer's level stage +u+ scales (its signal
          # input, through filters and arithmetic): "noise", "sine".
          def layer_of(u, signal)
            queue = [u]
            seen = {}
            8.times do
              nxt = []
              queue.each do |m|
                next if seen[m.__id__]
                seen[m.__id__] = true
                return label(m) if OSCILLATORS.include?(short_class(m)) && !m.equal?(u)
                ins(m).each { |_, role, s| nxt << s if role == :main && signal[s.__id__] }
              end
              queue = nxt
            end
            'a layer'
          end

          # True if resonator +n+ is struck (fed a trigger or impulses, not
          # audio from an oscillator).
          def struck?(n, edges)
            (edges[n.__id__] || ins(n)).any? { |_, role, s|
              role == :main && (TRIGGERS.include?(short_class(s)) || feeds_through_arith?(s, edges) { |x| TRIGGERS.include?(short_class(x)) })
            }
          end

          # The drum voice each node belongs to ({ node id => name }): the
          # nodes of each Drums::Voice's graph.  Nodes in several voices'
          # graphs (the 808's metal bank, under its hats and cymbal) belong
          # to none: shared rows show with every voice (sound-design-2).
          def drum_voices(all)
            out = {}
            all.each do |v|
              next unless short_class(v) == 'Drums::Voice'
              name = v.respond_to?(:name) ? v.name : :voice
              out[v.__id__] = name # (the voice's own row)
              g = v.respond_to?(:graph) ? v.graph : nil
              next unless g
              [g].flatten.each { |x|
                (x.respond_to?(:graph) ? x.graph : [x]).each { |y|
                  had = out.fetch(y.__id__, name)
                  out[y.__id__] = had == name ? name : nil
                }
              }
            end
            out.compact
          end

          # The word of the kit's part each node belongs to that its voices
          # share, whichever of them play ({ node id => :metal };
          # GraphNode#kit_part, on the part's output).
          def kit_parts(all)
            all.each_with_object({}) { |n, out|
              w = n.respond_to?(:kit_part) && n.kit_part or next
              (n.respond_to?(:graph) ? n.graph : [n]).each { |x| out[x.__id__] ||= w }
            }
          end

          # { node id => its place in its drum voice's own graph, from the
          # first node built }.
          def drum_ranks(all)
            all.each_with_object({}) { |v, out|
              next unless short_class(v) == 'Drums::Voice' && v.graph.respond_to?(:graph)

              v.graph.graph.reverse.each_with_index { |x, i| out[x.__id__] ||= i }
              out[v.__id__] = -1 # (its settings)
            }
          end

          # { part => [voices, ...] }: the voices among +nodes+ that play each
          # shared part.
          def part_voices(nodes)
            out = Hash.new { |h, k| h[k] = [] }
            nodes.each do |v|
              next unless short_class(v) == 'Drums::Voice' && v.graph.respond_to?(:graph)

              v.graph.graph.filter_map { |x| x.kit_part if x.respond_to?(:kit_part) }.uniq.each { |w| out[w] |= [v.name] }
            end
            out.transform_values(&:freeze).to_h.freeze
          end

          # The knob each setting of the drum voices among +nodes+ reads:
          # { voice => { setting => knob name or nil } }, in the settings' order
          # (Drums::Voice#knobs).
          def voice_settings(nodes)
            nodes.each_with_object({}) { |n, h|
              next unless short_class(n) == 'Drums::Voice' && n.knobs.is_a?(Hash)

              h[n.name] ||= n.knobs.to_h { |s, x| [s, x.is_a?(GraphNode) ? ValueSource.knob_of(x)&.name : nil] }.freeze
            }.freeze
          end

          # What tells copies apart (settings, not identity).
          def settings_sig(n)
            info = n.respond_to?(:param_info) ? (n.param_info rescue {}) : {}
            d = preview(n)
            # (values a preview reads from a moving input differ per copy)
            d = d.reject { |k, _| k == :label || d[:moving].include?(k) } if d.is_a?(Hash) && d[:moving].is_a?(Array) && !d[:moving].empty?
            [info.map { |k, v| [k, v.value, v.label] }, d].hash
          end

          # +rows+ with each marked that is like one before it (Row#twin): by
          # the numbers the code gave its settings and by how it is made
          # (the names, modes, and counts of its preview), never by a number
          # as it is now, so a turn doesn't tell two apart, whenever it came.
          def mark_twins(rows)
            seen = {}
            rows.each_with_index.map { |r, i|
              n = r.nodes.first
              info = n.respond_to?(:param_info) ? (n.param_info rescue {}) : {}
              d = preview(n)
              d = shape(d.except(:label, :moving)) if d.is_a?(Hash)
              sig = [r.section, r.label, r.what, r.dest, r.voice, n.class, info.map { |k, v| Settings.like(n, k, v) }, d]
              seen.key?(sig) ? r.with(twin: seen[sig]) : (seen[sig] = i) && r
            }
          end

          # Plain values +x+ with every number as :number.
          def shape(x)
            case x
            when Hash then x.transform_values { |v| shape(v) }
            when Array then x.map { |v| shape(v) }
            when Numeric then :number
            else x
            end
          end

          # Knobs read only through hidden arithmetic (an oscillator mix, a
          # drive gain, an envelope amount) join the row their signal
          # reaches: forward from the reader to the first shown node; through
          # a param port, that row; through a shaper's main input, the
          # shaper (a gain before it is its drive); through another node's
          # main input, the SOURCE row feeding it (a mix of oscillators).
          # Knobs a row's own params read are left to the row's params.
          def attach_knobs(all, users, rows)
            row_of = {}
            rows.each_with_index { |r, i| r.nodes.each { |n| row_of[n.__id__] = i } }
            own = rows.map { |r| Inspect.knobs_read(r.nodes.first) rescue [] }
            extra = Hash.new { |h, k| h[k] = [] }
            taken = {}
            all.each do |rd|
              next unless rd.is_a?(GraphNode::Knob::Reader)
              name = rd.knob.name
              next if name.nil? || taken[name]
              target = nil
              seen = {}
              # (each entry: a node and the row its path's first gain stage
              # scales, if any: `noise.bandpass_series(...) * breath` is the
              # bank's level, so a knob reaching a row's main input after
              # it sits on the bank's row, not on the first SOURCE row the
              # mix starts from; sd-ux-fixes-1, the review's #14)
              queue = [[rd, nil]]
              until queue.empty? || target
                m, gain = queue.shift
                next if seen[m.__id__]
                seen[m.__id__] = true
                users[m.__id__].each do |u, _port, role|
                  next unless (i = row_of[u.__id__])
                  target = if role != :main || SHAPERS.include?(short_class(u)) then i
                           elsif gain then gain
                           else
                             # (the first SOURCE row feeding it when the knob
                             # reaches that row, else the row itself when none
                             # feeds it; a SOURCE row the knob doesn't reach
                             # leaves it a loose knob, never on a row it
                             # doesn't drive: funk_choir's looper keep sat on
                             # its saw)
                             src = upstream_source(u, row_of, rows)
                             if src.nil? then i
                             elsif reaches?(rd, rows[src].nodes, users) then src
                             else :loose
                             end
                           end
                  break
                end
                next if target
                users[m.__id__].each do |u, _, _|
                  next if row_of[u.__id__]
                  queue << [u, gain || (u.is_a?(GraphNode::Multiplier) ? gain_row(u, m, row_of, rows) : nil)]
                end
              end
              taken[name] = true
              next unless target.is_a?(Integer)
              next if own[target].include?(name) || rows.each_with_index.any? { |r, i| i != target && own[i].include?(name) && r.voice == rows[target].voice }
              extra[target] << [Session::Name[name].leaf, rd]
            end
            rows.each_with_index.map { |r, i| extra.key?(i) ? r.with(knobs: extra[i].uniq(&:first).freeze) : r }
          end

          # True if reader +rd+'s value reaches one of +nodes+ (downstream
          # along +users+).
          def reaches?(rd, nodes, users)
            want = nodes.to_h { |n| [n.__id__, true] }
            seen = {}
            queue = [rd]
            until queue.empty?
              m = queue.shift
              next if seen[m.__id__]
              seen[m.__id__] = true
              return true if want[m.__id__]
              users[m.__id__].each { |u, _, _| queue << u }
            end
            false
          end

          # The row multiplier +u+ scales, seen from its input +from+ (the
          # knob's side): the nearest row up its other inputs that isn't an
          # envelope (`x * amp_env` scales x's rows; `(1 - hold) * env`
          # scales only an envelope: nil, and the next multiplier down
          # decides), or nil.
          def gain_row(u, from, row_of, rows)
            seen = {}
            queue = ins(u).reject { |_, _, s| s.equal?(from) }.map(&:last)
            8.times do
              break if queue.empty?
              nxt = []
              queue.each do |m|
                next if seen[m.__id__]
                seen[m.__id__] = true
                if (i = row_of[m.__id__])
                  r = rows[i]
                  next if r.label == 'env' || r.what.to_s.end_with?(' env') # (an envelope scales too: look past it)
                  return i
                end
                ins(m).each { |_, role, s| nxt << s if role == :main }
              end
              queue = nxt
            end
            nil
          end

          # The first SOURCE row feeding node +u+'s main input (backward
          # along main edges), or nil.
          def upstream_source(u, row_of, rows)
            seen = {}
            queue = ins(u).select { |_, role, _| role == :main }.map(&:last)
            until queue.empty?
              m = queue.shift
              next if seen[m.__id__]
              seen[m.__id__] = true
              i = row_of[m.__id__]
              return i if i && rows[i].section == :source
              ins(m).each { |_, role, s| queue << s if role == :main }
            end
            nil
          end
        end
      end
    end
  end
end
