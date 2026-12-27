module MB
  module Sound
    module GraphNode
      module Recipe
        # The recorded DSL surface: which methods of which classes get
        # recorders (see Recipe.install!), and the public methods that are
        # deliberately left out (with reasons; the guard spec in
        # spec/lib/mb/sound/graph_node/recipe_spec.rb checks that every
        # public method is one or the other).
        module Surface
          # Names never recorded anywhere: Ruby plumbing and hot paths.
          NEVER = [
            :sample, :sample_rate, :sample_rate=, :sources, :to_s, :inspect, :graph_node_name,
            :hash, :==, :eql?, :<=>, :dup, :clone,
          ].freeze

          # Public methods of the recorded classes that aren't DSL builders
          # (value readers, plumbing, things the library calls while
          # sampling), by class name.  Predicates (?), setters (=), and
          # plan_* methods are always left out.
          EXEMPT = {
            'MB::Sound::Tone' => {
              reason: 'readers and sampling internals (the library reads them while sampling), and per_band_copy, ' \
                      'per_harmonic\'s copies of a tone (graphs print the per_harmonic value)',
              names: %i[
                advance compute fm_feedback_amount fm_feedback_gain frequency last_freq noise_seed output_gain
                phase phi period period_samples random_advance reset_input reset_to sample_frame state
                sync_source table timeline to_midi to_note wave_type wavelength amplitude amplitude_set range seed
                phase_mod scan pivot warp_pivot sync_switch param_info curve_handles per_band_copy
              ],
            },
            'MB::Sound::Notes::KeyedTone' => {
              reason: 'plumbing, and what Tone records (theirs call it); #retrigger and #legato are its own',
              names: %i[key_sync key_sync? own_trigger free lfo reset sync softsync],
            },
            'MB::Sound::Pitch' => {
              reason: 'value readers (a Pitch prints as a value)',
              names: %i[frequency period period_samples wavelength oscillator_frequency to_midi to_note signal hz unison_copy unison_phase],
            },
            'MB::Sound::Notes::NotePitch' => {
              reason: 'readers of the pitch settings',
              names: %i[frequency oscillator_frequency notes settings],
            },
            'MB::Sound::Notes' => {
              reason: 'readers, stream plumbing, and checks the Synth calls while sampling',
              names: %i[
                control_specs control_stream controls envelopes level level_check quiet_check note_stream stream
                frequency_for to_midi_stream register keys grid_end_frame own_key_trigger part_legato part_retrigger volume_envelopes
              ],
            },
            'MB::Sound::Envelope' => {
              reason: 'readers, state, and plumbing (the setters that chain are recorded)',
              names: %i[
                at_rate attack attack_time choke decay decay_time gate hold kernel_config level level_of lift loop_node
                legato_mode names octaves preset_name release release_node release_time reset restore_state retrigger_mode retrigger_peak
                segment_names segments stage sustain sustain_level time trigger velocity velocity_high velocity_low velocity_peak
                velocity_scale
              ],
            },
            'MB::Sound::Notes::NoteEnvelope' => {
              reason: 'readers (some asked while sampling), and where a Session moves it on as its graph starts',
              names: %i[amp! arrive base_times notes release_seconds strike_depth struck_seconds],
            },
            'MB::Sound::GraphNode::Channels' => {
              reason: 'readers (channel access is recorded as element access, see ELEMENT_ACCESS)',
              names: %i[channel_index length size names to_h],
            },
            'MB::Sound::GraphNode::SignalDetector' => {
              reason: 'readers of the settings and the frame protocol the outputs call while sampling (outputs by name are recorded); notes returns a stream, which is not recorded (as Clip#stream)',
              names: %i[inputs detects latency lookahead_samples hysteresis holdoff lookahead impulse heights late_events detection_channels outputs sample_for event notes],
            },
            'MB::Sound::Sequence::Clip' => {
              reason: 'event readers, lineage, and text views (clips print through their recipes; #show is a Sequence::View, #to_grid a Sequence::DrumGrid)',
              names: %i[show to_grid each edges edge_horizon pregenerate event_at event_index events events_for length lineage rederive source stream value variations seed values value_at
                        controls control control_edges control_chase control_horizon param_nodes steered? steer_lead steer_units made_through played_through],
            },
            'MB::Sound::Sequence::Seq' => {
              reason: 'readers',
              names: %i[steps beats],
            },
            'MB::Sound::Sequence::Rhythm' => {
              reason: 'value readers (rhythms print through their recipes or as rhythm(...))',
              names: %i[hits length onsets count each steps to_ruby],
            },
            'MB::Sound::Sequence::Groove' => {
              reason: 'value readers (grooves print through their recipes or as groove_template(...))',
              names: %i[grid offsets levels counts steps length target to_ruby],
            },
            'MB::Sound::Sequence::Kit' => {
              reason: 'iteration and text views (rows taken with kit.rows or kit[:name] print as kit[:name]; #show is a Sequence::View, #to_grid a Sequence::DrumGrid)',
              names: %i[each show to_grid],
            },
            'MB::Sound::Sample' => {
              reason: 'value readers and views (Samples print through their lineage; GraphIO::Registry::VALUES lets documents call the views)',
              names: %i[
                [] at audio bits bpm channel_count chops data duration fade fade_in fade_out file gain interpolation length level lineage lofi loop_mode
                loop_points looped mips mono name normalize one_shot onsets origin peak position read_as rev reverse root save seconds size slice slices
                start stop stretch tags to_a to_instrument transport transpose trim tune with beats bars meter key markers meta_source detect_tempo detect_key key_analysis
              ],
            },
            'MB::Sound::Sample::Slices' => {
              reason: 'value readers and views (Slices print through their lineage)',
              names: %i[[] absolute bounds chop_events chop_list count each fade first instrument keymap last length lineage name names sample size starts to_a],
            },
            'MB::Sound::Unison::Pending' => {
              reason: 'plumbing that hands consumers the built unison (its shape methods are recorded)',
              names: %i[get_sampler outputs],
            },
            'MB::Sound::Sampler::Instrument' => {
              reason: 'readers and the region builder (instruments print through their lineage)',
              names: %i[channel_count ends envelope kernel_tables lineage mips name region regions samples split taps],
            },
          }.freeze

          # Recorded methods that classes get from mixins rather than
          # define themselves (own_surface doesn't see them): the clock
          # modules' canonical #clocked (their aliases and prepositions
          # call it unrecorded, so graphs print `clocked`), and Sequence::
          # Keyed's #key (the key a clip is written in).
          MIXIN_SURFACE = {
            'MB::Sound::Sequence::Clip' => [:clocked, :key],
            'MB::Sound::Sample' => [:clocked],
          }.freeze

          # Recorded mixin methods of +klass+ (see MIXIN_SURFACE).
          def self.mixin_surface(klass)
            MIXIN_SURFACE[klass.name] || []
          end

          # Top-level MB::Sound modules whose methods build graphs, with the
          # methods left out.
          TOP = {
            'EnvelopeMethods' => {},
            'MultichannelMethods' => {},
            'GenerationMethods' => {},
            'DrumMethods' => {},
            'SQ80Methods' => { sq80_patches: 'a listing' },
            'StruckMethods' => {},
            'BoomMethods' => {},
            'Bass808Methods' => {},
            'MidiMethods' => {
              midi: 'live MIDI input (printed as an input)',
              midi_stream: 'a MIDI::Stream for live input', close_midi: 'closes live input',
              per_voice: 'returns a plain value for the current lane (lanes that differ print with per_voice)',
              cc: 'a MIDI::Param value (prints through its own recipe)',
              midi_tracks: 'a listing of a file\'s tracks',
            },
            'SamplerMethods' => {
              bounce: 'returns a Sample (samples print as bundle assets or through their lineage)',
              resample_to_sample: 'alias of bounce', capture_audio: 'live capture (performance, not graph structure)',
              loops: 'lists loop files (a listing; samples print through their lineage)',
              soundfonts: 'lists installed SoundFonts (a listing; sf2 prints through its lineage)',
              breakbeat: 'returns a Sample (prints as breakbeat(:name) through its file)',
            },
            'GenerativeMethods' => {
              tones: 'a Weights value (prints through its own recipe)', weights: 'a Weights value (prints through its own recipe)',
              harmony: 'a Harmony value (prints through its own recipe)', dice: 'a Dice value (generator blocks get their own)',
            },
            'SequenceMethods' => {
              bpm: 'the base tempo (session state)', tempo: 'a tempo change (session state)', transport: 'the session transport',
              rewind: 'transport control', seek: 'transport control', scale: 'a Scale value',
            },
          }.freeze

          # Other top-level methods that build graph sources.
          TOP_EXTRA = [:file_input].freeze

          # Methods of the GraphNode *Methods modules (the per-channel DSL).
          def self.graph_node_dsl
            GraphNode.included_modules
              .select { |m| m.name&.end_with?('Methods') && m.name.start_with?('MB::Sound::GraphNode::') }
              .flat_map { |m| m.public_instance_methods(false) }
              .uniq - EXEMPT_GRAPH_NODE - NEVER
          end

          EXEMPT_GRAPH_NODE = Recipe::EXEMPT['MB::Sound::GraphNode'].keys.freeze

          # The own public methods of +klass+ that are recorded (see EXEMPT).
          def self.own_surface(klass)
            exempt = EXEMPT[klass.name]&.fetch(:names) || []
            klass.public_instance_methods(false).reject { |m|
              m.end_with?('?', '=') || m.start_with?('plan_') || NEVER.include?(m) || exempt.include?(m)
            }
          end

          # The top-level methods recorded on MB::Sound.
          def self.top_level
            TOP.flat_map { |mod, exempt|
              MB::Sound.const_get(mod).public_instance_methods(false) - exempt.keys
            } + TOP_EXTRA
          end

          # Classes with their own recorded surfaces.
          def self.classes
            [
              MB::Sound::Tone, MB::Sound::Notes::KeyedTone, MB::Sound::Pitch, MB::Sound::Notes::NotePitch, MB::Sound::Notes,
              MB::Sound::GraphNode::Channels, MB::Sound::Sequence::Clip, MB::Sound::Sequence::Seq,
              MB::Sound::Envelope, MB::Sound::Notes::NoteEnvelope,
              MB::Sound::Sequence::Kit, MB::Sound::Sequence::Rhythm, MB::Sound::Sequence::Groove, MB::Sound::Sample, MB::Sound::Sample::Slices, MB::Sound::Sampler::Instrument,
              MB::Sound::Unison::Pending, MB::Sound::Unison::PendingChannels,
              MB::Sound::GraphNode::SignalDetector,
            ]
          end
        end

        # Records new delay insert pipeline builders (d.fb { }, d.wet { }) as
        # statements of the delay's block.
        module PipelineRecording
          private

          def set_fb(b)
            super(Recipe.statement(@delayed, :fb, b))
          end

          def set_wet(b)
            super(Recipe.statement(@delayed, :wet, b))
          end
        end

        # Records +.new+ of node classes when called from user code (outside
        # lib/mb/sound), e.g. GraphNode::Mixer.new(taps) in a script.
        module NewRecording
          # (every node made goes through here, the library's own included:
          # `...` hands the arguments on without making an Array and a Hash
          # of them)
          def new(...)
            if Recipe.enabled && Recipe.state.depth == 0 && !Recipe.library_caller?(caller_locations(1, 1)[0])
              record_new(...)
            else
              super(...)
            end
          end

          private

          def record_new(*args, **kwargs, &block)
            make = NewRecording.instance_method(:new).bind(self).super_method
            Recipe.call(self, :new, args, kwargs, block) { |b, a = args, kw = kwargs| make.call(*a, **kw, &b) }
          end
        end

        # MB::Sound.next_seed reports seeds drawn while a call is recorded.
        module SeedRecording
          def next_seed
            super.tap { |s| Recipe.drew_seed(s) }
          end

          # Calls inside derive their seeds from the given one (see
          # Recipe.lane), so they don't print seeds of their own.
          def with_seed(seed, &block)
            st = Recipe.state
            st.seeded += 1
            begin
              super
            ensure
              st.seeded -= 1
            end
          end
        end

        LIB_DIR = File.expand_path('../../..', __dir__).freeze
        GRAPH_IO_DIR = File.join(LIB_DIR, 'sound', 'graph_io').freeze

        class << self
          # True if +location+ is library code (lib/mb/sound).
          def library_caller?(location)
            path = location&.path
            return false unless path
            # The graph document loader makes user calls for the document
            path.start_with?(LIB_DIR) && !path.start_with?(GRAPH_IO_DIR)
          end

          # Prepends the recorders (idempotent; .refresh! adds recorders for
          # methods added since).
          def install!
            refresh!
            return if @installed
            @installed = true

            Numeric.prepend(Module.new.tap { |m|
              m.define_method(:constant) do |*args, **kwargs, &block|
                Recipe.call(self, :constant, args, kwargs, block) { |b, a = args, kw = kwargs| super(*a, **kw, &b) }
              end
            })
            @wrapped[:numeric] << :constant

            record(Array, [:channels, :reverb], key: :array)
            # Tone#unison comes from Unison::ToneMethods (see there)
            record(MB::Sound::Tone, [:unison])
            DelayMethods::InsertPipeline.prepend(PipelineRecording)
            MB::Sound.singleton_class.prepend(SeedRecording)

            [MB::Sound::Filter, MB::Sound::Notes, MB::Sound::Wavetable::KeyMap, MB::Sound::Sequence::Kit].each { |c| c.singleton_class.prepend(NewRecording) }
            new_roots.each { |c| c.singleton_class.prepend(NewRecording) }
            mark_recorders

            class << GraphNode
              prepend(Module.new {
                def include(*modules)
                  super.tap { Recipe.refresh! if Recipe.instance_variable_get(:@installed) }
                end
              })
            end
          end

          # Every DSL call runs a recorder and Recipe.call, and a build block's
          # calls are made inside its method's own (JIT.read_frames; the names
          # are those of a call with a build block and one without).
          def mark_recorders
            return unless JIT.compiling?
            seq = @seq
            marked = Class.new {
              def synth = yield
              def plain = yield
            }
            record(marked, [:synth, :plain])
            marked.new.synth { JIT.read_frames }
            marked.new.plain { JIT.read_frames }
            @wrapped.delete(marked)
            @seq = seq
            nil
          end

          # Adds recorders for DSL methods without one (e.g. after a *Methods
          # module gained methods).
          def refresh!
            # (#named, #with_meta, and #note return their receiver:
            # configuration calls)
            dsl = Surface.graph_node_dsl + [:named, :with_meta, :note]
            record(GraphNode, dsl - @wrapped[GraphNode].to_a, key: GraphNode)

            # Classes that define DSL methods themselves (Pitch#tone,
            # Tone#wavetable, ...) need their own recorders
            ObjectSpace.each_object(Class) do |c|
              next unless c.name&.start_with?('MB::Sound') && c.include?(GraphNode)
              own = c.public_instance_methods(false) & dsl
              record(c, own) unless own.empty?
            end

            Surface.classes.each do |c|
              names = Surface.own_surface(c)
              names |= dsl + ELEMENT_ACCESS + [:coerce] if c == Channels
              names |= MB::Sound::Sequence::NoteMethods.public_instance_methods(false) if c == MB::Sound::Sequence::Seq
              names |= [:named, :with_meta, :note] if c == MB::Sound::Sequence::Clip || c == MB::Sound::Sequence::Kit # Sequence::Named (Meta::Carrier)
              names |= MB::Sound::Sampler::ClipMethods.public_instance_methods(false) if c == MB::Sound::Sequence::Clip
              names |= Surface.mixin_surface(c)
              record(c, names)
            end
            record(MB::Sound::Note, MB::Sound::Sequence::NoteMethods.public_instance_methods(false), key: MB::Sound::Note)
            # (!A1).n8: a marked note's length makes a Seq
            record(MB::Sound::Sequence::Seq::Step, MB::Sound::Sequence::NoteMethods.public_instance_methods(false), key: MB::Sound::Sequence::Seq::Step)

            record(MB::Sound.singleton_class, Surface.top_level, key: :sound)
            # (a value that makes a node: `Curve[0 => 0, 1 => 1, 2 => 0].lfo`)
            record(MB::Sound::Curve, [:lfo])
            record(MB::Sound::Wavetable::KeyMap.singleton_class, [:zones], key: MB::Sound::Wavetable::KeyMap.singleton_class)
          end

          # Classes that include GraphNode or MultiOutput directly (their
          # subclasses inherit the +.new+ recorder).
          def new_roots
            ObjectSpace.each_object(Class).select { |c|
              next false unless c.name&.start_with?('MB::Sound') && !c.singleton_class.include?(NewRecording)
              (c.include?(GraphNode) || c.include?(MultiOutput)) &&
                !(c.superclass.include?(GraphNode) || c.superclass.include?(MultiOutput))
            }
          end
        end
      end
    end
  end
end
