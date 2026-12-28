module MB
  module Sound
    # A polyphonic synth built from a MIDI source: a MIDI::Allocator splits
    # the source's notes among voice lanes, the block builds one graph per
    # lane from a Notes instance (+v+) on that lane, and the synth sums the
    # lane graphs.  Clip#synth and MB::Sound.synth build one.
    #
    #     s = MB::Sound::Synth.new(seq(C3, E3, G3, B3).n8.loop, voices: 4) { |v|
    #       v.hz.saw.filter(:lowpass, cutoff: v.cutoff(600), quality: v.quality(2)) * v.amp_env(0.01, 0.2, 0.6, 0.3)
    #     }
    #     play s
    #
    # Source: anything MIDI::Stream.for accepts (a Clip, a MIDI filename, a
    # MIDIFile, a MIDI::Source such as a LiveSource, or a Stream).  The
    # synth reads it through the sustain pedal transform (MIDI::Stream#sustain;
    # +sustain: false+ skips it) and, with +:bend_range+ (an Interval or
    # semitones, e.g. `12.st`), a default pitch bend range (RPN 0 still
    # overrides it; 2 semitones otherwise).
    #
    # Voices: +:voices+, +:spares+, +:steal+, +:protect+, +:mono+,
    # +:priority+, and +:glide_mode+ go to MIDI::Allocator (see
    # there for stealing with chokes, spare lanes, mono mode, and glide
    # modes).  The block is called once per lane (voices + spares lanes, or one in mono
    # mode) with the lane's Notes and the lane index.  Each lane's Notes
    # tells the allocator when a released lane has gone quiet (Notes#idle?:
    # no held note, every envelope made through +v+ idle, and the lane's
    # output quiet; see #quiet_lanes), and its level (Notes#level) for the
    # :quietest steal policy.
    #
    # How notes meet in one voice (MIDI::Touching): +:legato+ (true or false)
    # and +:retrigger+ as a number (0..1) are what every envelope, wave, and
    # glide of the voice does that doesn't say itself (their own +legato:+
    # and +retrigger:+): `synth(voices: 1, legato: false, retrigger: 1)`
    # strikes every note from zero.
    #
    # Same-note retriggers (+:retrigger+, one word): :reuse (the default),
    # :louder, and :new_voice go to MIDI::Allocator (see there); with
    # :louder a lane counts as louder when the new note's velocity would
    # take each envelope made through +v+ at least as high as it is now
    # (Envelope#retrigger_peak >= Envelope#level: no envelope would attack
    # downward).  :add reuses lanes like :reuse and sets every envelope
    # made through +v+ to Envelope's +retrigger: :add+ (a re-strike attacks
    # to the energy sum of the current level and its own peak).  Lanes
    # re-struck while their :add envelopes still sound keep the phases of
    # key-synced oscillators (Notes#key_trigger leaves those note-ons out),
    # so a re-strike adds energy without a click; a lane whose envelopes
    # have ended resets as a new note.  With :reuse
    # re-strikes reset key-synced oscillators, as before.
    #
    # Presets for ringing sounds (RETRIGGER_PRESETS):
    # - :string (piano, e-piano, plucked or struck strings): one lane per
    #   key, re-struck in place even with voices free (Allocator
    #   +retrigger: :per_key+), its envelopes adding the strike's energy
    #   (Envelope +retrigger: :add+), so a repeated key never doubles.
    #   A re-struck string keeps its phase, and so do key-synced
    #   oscillators here (see :add); `.free` ones never reset.
    # - :ring (alias :bell; bells and other ringing sounds): a same-note
    #   strike takes a free voice if one is free (as always); with every
    #   voice busy it reuses the quietest lane already playing that note,
    #   its envelopes adding the new strike's energy (Envelope
    #   +retrigger: :add+); with no lane playing the note it steals the
    #   quietest lane (a choke, as usual).  That is Allocator
    #   +retrigger: :quietest+, +steal: RING_STEAL+ (unless +:steal+ is
    #   given), and :add envelopes.
    #
    #     midi.synth(voices: 4, retrigger: :ring) { |v| ... }
    #     midi.synth(voices: 8, retrigger: :string) { |v| v.hz.sine.free * v.amp_env(0.002, 2, 0, 0.3) }
    #
    # With :add envelopes (:add, :string, :ring) a lane never rises above
    # sqrt(2) times one strike's peak however fast it is struck (see
    # Envelope's +retrigger: :add+); :ring can still stack up to +voices+
    # lanes of one note, since a strike takes a free voice first.
    #
    # Overlapping notes on one key (+:same_key+, see MIDI::Allocator):
    # :count (files, clips, transforms) gives each note-on its own lane
    # until its note-off; :restrike (the default for real-time input, see
    # MIDI::Source#realtime_input?: live keyboards, the UI's virtual
    # keyboard, a Session's MIDI input and take replays of it) restarts the
    # lane holding the key, so a keyboard that dropped a note-off (e.g.
    # jack-keyboard losing focus with a key down) is fixed by pressing the
    # key again, as on most synths.
    #
    # Randomness: each lane's block runs with the root random generator
    # restarted from +seed+ + lane index (MB::Sound.with_seed), so lane
    # tones that call #rnd get different, repeatable phases.  +:seed+
    # defaults to a seed drawn from the root generator (MB::Sound.next_seed),
    # so synths made in the same order after the same MB::Sound.seed repeat.
    #
    # Channels: lane graphs may return several channels (a Channels bundle
    # or an Array of nodes); the synth then has as many output channels as
    # the widest lane, with narrower lanes repeated across channels, and
    # its #outputs are one node per channel (Clip#synth returns them as a
    # Channels bundle).  Lanes can be
    # spread across the stereo field in the block, e.g.
    # `{ |v, i| (v.hz.saw * v.amp_env).pan(i.odd? ? -0.5 : 0.5) }`, or
    # read separately with #sample_individual.
    #
    # Output controls (+:controls+, all off by default): :volume (CC 7,
    # starting at 100) and :expression (CC 11, starting at 127) scale the
    # mix by the GM curve of 40·log10(value / 127) dB each, i.e. (value /
    # 127)²; :pan (CC 10, center 64) pans a mono synth to stereo (or
    # balances a stereo one; ChannelMixer::Pan, equal power).
    #
    # Highpass (+:highpass+, a cutoff in Hz, or nil for none, the default):
    # a one-pole highpass (Filter::SVF :highpass1p, GraphNode#hp1's filter)
    # on each output channel of the mix, after the output gain and before
    # the pan control, filtering in place: what Sampler::Instrument#sampler
    # uses to remove DC from SoundFont voices (Sampler::Instrument::DC).
    # The same samples as `synth.hp1(cutoff)` on a mono synth (or on each
    # output).
    #
    # Ending: #ended? is true once a finite source (a MIDI file or a
    # non-looping clip) has ended, every lane has read its last event, and
    # every lane is idle (including quiet; see #quiet_lanes, so voices
    # without envelopes ring out); the script runner's ringdown then stops a synth
    # script after a second of quiet, so effects after the synth (delays,
    # reverbs) ring out.  A lane graph that returns nil (its Notes gate or
    # trigger ends once the source has ended and the lane is idle) drops
    # out of the mix.  Once every lane has, the synth outputs silence for
    # +:tail+ seconds (TAIL_SECONDS by default, like the old MIDI file
    # nodes, for players that don't check #ended?; any length, e.g.
    # `2.bars`; 0 to end at once), then #sample returns nil.
    class Synth
      include GraphNode
      include GraphNode::SampleRateHelper
      # (lane seeds are drawn while building; the lanes' nodes draw their
      # own, caught up while they sleep: #setup_idle_skipping)
      node_traits memory: :short, carry: :own, random: false

      # Settings (GraphNode::Declared): how notes are given to voices, from
      # the next note on.  The number of voices and what each one is are the
      # synth's structure.
      include GraphNode::Declared
      include Unsaid
      option :priority, -> { MIDI::Allocator::PRIORITIES }, role: :pitch, tier: :note, description: 'Which held note one voice plays',
        read: -> { @allocator.mono? ? @allocator.priority : nil }, write: ->(m) { @allocator.priority = m }
      option :legato, [false, true], role: :time, tier: :note, description: "Legato notes go on through every part that doesn't say itself; false: they strike",
        read: -> { @allocator.mono? ? unsaid(:legato, @part_legato, @adds ? @part_legato == true : @part_legato != false) : nil }, write: ->(v) { set_parts(legato: said(:legato, v)) }
      option :glide_mode, %i[last voice off], role: :pitch, tier: :note, description: 'Where a note glides from',
        read: -> { @allocator.mono? ? nil : (@allocator.glide_mode || :off) }, write: ->(m) { @allocator.glide_mode = m }
      option :same_key, -> { MIDI::Allocator::SAME_KEY_MODES }, role: :time, tier: :note, description: 'What a key played again while it is down does',
        read: -> { @allocator.same_key }, write: ->(m) { @allocator.same_key = m }
      param :highpass, -> { (5.0.hz..1000.0.hz).at(20.0.hz) }, role: :tone, deliver: true, description: 'Cut under the voices together',
        read: -> { @highpass&.first&.cutoff }, write: ->(v) { @highpass.each { |f| f.cutoff = v } }
      # (a list of ways to share out voices, RETRIGGER_MODES, is structure: this
      # is the number)
      param :retrigger, -> { (0.0..1.0).at(0.0) }, role: :shape, tier: :note, deliver: true, description: "How far down a struck note starts, for every part that doesn't say itself",
        read: -> { @part_retrigger }, write: ->(v) { set_parts(retrigger: v.to_f) }
      param :voices, -> { (1..Growth::MOST).at(8) }, role: :shape, deliver: true, description: 'Notes that ring at once',
        read: -> { fixed_voices_reason ? nil : wanted_voices }, write: ->(n) { ask_voices(n) }
      option :mono, [false, true], role: :pitch, tier: :swap, description: 'One voice for all notes', read: -> { @allocator.mono? }
      option :sustain, [true, false], role: :time, tier: :swap, description: 'The pedal holds notes'
      exempt :spares, :reserve, 'how many voices are built beside the count'
      exempt :steal, :protect, 'lists of rules, not one choice'
      exempt :bend_range, "the stream's, given to every voice as it is built"
      exempt :tail, 'how long the end is waited for: not heard'
      exempt :controls, 'which controllers act on the mix: wiring'
      exempt :skip_idle, :exact_lanes, 'how idle voices are skipped: a cost'
      exempt :seed, 'a new seed is a new take'

      # Output controls (see the class description).
      CONTROLS = [:volume, :expression, :pan].freeze

      # Same-note retrigger modes (see the class description).
      # Named retrigger presets for ringing sounds, each with its canonical
      # name (see the class description).
      RETRIGGER_PRESETS = { string: :string, ring: :ring, bell: :ring }.freeze

      RETRIGGER_MODES = [*MIDI::Allocator::RETRIGGER_MODES, :add, *RETRIGGER_PRESETS.keys].freeze

      # The steal chain of +retrigger: :ring+ (see the class description).
      RING_STEAL = [:same_note, :quietest, :oldest].freeze

      # Allocator retrigger modes for the Synth-only modes.
      ALLOCATOR_RETRIGGER = { add: :reuse, ring: :quietest, string: :per_key }.freeze

      # The default +:tail+: seconds of silence after every lane has ended
      # before #sample returns nil (the old MIDI file nodes' limit).
      TAIL_SECONDS = MIDI::MIDIFile::TAIL_SECONDS

      # One output channel of a multichannel synth (see Synth#outputs).
      class Output
        include GraphNode
        include GraphNode::SampleRateHelper
        node_traits memory: :none

        # The channel index.
        attr_reader :index

        def initialize(synth, index)
          @synth = synth
          @index = index
          @node_type_name = "Synth output #{index + 1}"
        end

        def sample(count)
          @synth.sample_channel(count, @index)
        end

        def sample_rate
          @synth.sample_rate
        end

        # Changes the sample rate of the whole synth.
        def sample_rate=(rate)
          @synth.sample_rate = rate
          self
        end

        def sources
          { synth: @synth }
        end

        def to_s
          "#{@synth} output #{@index + 1} of #{@synth.channel_count}"
        end
      end

      # The MIDI::Allocator splitting the source among lanes.
      attr_reader :allocator

      # What the synth keeps for each of its voices, active and spare, in
      # lane order (Synth::Voice; for Session::Carry, the UI, and specs).
      attr_reader :voice_list

      # The plan installation of each lane (see MB::Sound::Plan; nil for a
      # lane without fused regions or with plans off), or nil until the lanes
      # are prepared.
      def plans = @planned ? @voice_list.map(&:plan) : nil

      # The Plan::SharedInputs handing shared controllers to the lanes'
      # regions (nil with plans off).
      attr_reader :shared_inputs

      # The Plan::LaneGroups running the lanes' identical regions together
      # (nil with plans or lane groups off; see Plan.lanes).
      attr_reader :lane_groups

      # The Notes instance of each lane (in lane order).
      def notes = @voice_list.map(&:notes)

      # An object whose #write(lanes) gets every buffer's lane outputs (an
      # Array: one entry per lane, a buffer, an Array of channel buffers,
      # or nil), right after the lanes are sampled, or nil (the default).
      # The sound-design screen's live view copies one lane into a ring
      # (UI::WaveView::OutputTap; ui-wave-perf-1): it must copy, never keep
      # the buffers, and allocate nothing.  Set from any thread.
      attr_accessor :output_tap

      # The seed of lane 0 (lane i uses seed + i; see the class
      # description).
      attr_reader :seed

      # The block that builds one voice's graph from |v, index| (the
      # sound-design screen's RENDER pane builds a second copy of one voice
      # with it; UI::PatchRender), and the number of lanes it was built
      # for (per_voice values depend on it).
      attr_reader :voice_block

      # The output controls in use (see CONTROLS; the +:controls+ given to
      # the constructor).
      attr_reader :output_controls

      # The same-note retrigger mode (see the class description).
      attr_reader :retrigger

      # The clip sources (MIDI::ClipSource) the synth's notes come from
      # (none for live MIDI or a file).
      def clip_sources
        [@allocator, *@allocator.graph].grep(MIDI::ClipSource).uniq
      end

      # The overlapping same-key note mode (:count or :restrike; see the
      # class description and MIDI::Allocator).
      def same_key
        @allocator.same_key
      end

      # The [index, count] of the synth lane whose voice block is running on
      # this thread, or nil outside voice blocks (see MidiMethods#per_voice).
      def self.current_lane
        Thread.current[:mb_sound_synth_lane]
      end

      # Runs the block with .current_lane returning [+index+, +count+].
      def self.with_lane(index, count, &block)
        Thread.current[:mb_sound_synth_count_read] = false
        Internal.with_local(:mb_sound_synth_lane, [index, count].freeze, &block)
      end

      # Notes that the voice block running here made a value from how many
      # voices there are (`per_voice(0.1..0.9)`; see Growth).
      def self.count_read! = Thread.current[:mb_sound_synth_count_read] = true

      # Whether the last voice block run on this thread did (.count_read!).
      def self.count_read? = !!Thread.current[:mb_sound_synth_count_read]

      # See the class description.
      def initialize(
        source, voices: 8, spares: 2, steal: nil, protect: nil, mono: nil,
        priority: :last, glide_mode: :last, retrigger: :reuse, same_key: nil, legato: nil, controls: [], bend_range: nil, sustain: true,
        seed: nil, tail: TAIL_SECONDS, skip_idle: true, exact_lanes: false, highpass: nil, reserve: 0, sample_rate: 48000, &block
      )
        raise ArgumentError, 'Pass a block that builds the graph of one voice from |v, index|' unless block

        @part_legato = MIDI::Touching.legato(legato, 'Synth')
        @says_legato = !legato.nil?
        @part_retrigger = nil
        if retrigger.is_a?(Numeric) && retrigger.real? && retrigger.between?(0, 1)
          @part_retrigger = retrigger.to_f
          retrigger = :reuse
        end
        unless RETRIGGER_MODES.include?(retrigger)
          raise ArgumentError, "Unknown retrigger mode #{retrigger.inspect} (use #{RETRIGGER_MODES}, or a number from 0 to 1: how far down a struck note starts)"
        end
        # Set below in some configurations, or later (here first so every
        # Synth has one instance variable layout; see GraphNode::IvarPreset)
        @control_notes = nil
        @highpass = nil
        @skip_idle = nil
        @output_tap = nil
        @zeros_entry = [nil]
        @skip_position = nil
        # (see #stream_time: its base, and the frames since at the current rate)
        @time_start = nil
        @time_frames = 0
        @following = false # (true while any voice has followers: #follow_lane)
        @handing_over = false # (or handovers: #follow_handover)
        @rendered_clock = nil
        @before = nil # (#hand_over)
        @before_at = @before_length = 0
        @grid_offset = nil
        @zeros = nil
        @adds = false # (a re-strike adds: +retrigger: :add+)
        @home = nil # (the Session::Container of its track's sound: #home=)
        @wanted = @batch = @land_at = @asked_at = @peak = @left_at = nil # (Growth)
        @wanted_moved = false
        @moved_at = @joins = 0
        @timeline_list = nil
        @building = Mutex.new # (one Batch at a time: #build_batch)
        @build_id = 0         # (the newest Batch asked for)
        @unused = Queue.new   # (Batches another took the place of: #drop_batch)
        @coming = [].freeze # (voices built that haven't joined, with their Tee branches: #comes)
        @coming_lock = Mutex.new
        @asked = nil # (the count last asked for: #ask_voices)
        @faded_at = nil # (#handed_on)
        @retired = false # (voices others play in place of: Growth#join_batch)
        @holding = false # (true once a voice is a container: #voice)
        @skipping_ready = false # (#setup_idle_skipping has run)
        @rewires = nil # (#rewire_lane)
        @rewire_lock = Mutex.new
        @range = nil
        @grid_started = nil
        @joined_data = nil
        @lane_data = nil
        @channel_set = nil
        @tail_generation = nil
        @sum_pairs = nil
        @sum_pool = nil
        @piece = nil
        @piece_array = nil
        @piece_serial = 0
        @voice_block = block
        @prepared = @planned = false # (#prepare_lanes)
        @shared_inputs = nil

        @retrigger = retrigger
        retrigger = RETRIGGER_PRESETS.fetch(retrigger, retrigger)
        steal ||= retrigger == :ring ? RING_STEAL : MIDI::Allocator::DEFAULT_STEAL
        add = retrigger == :add || retrigger == :ring || retrigger == :string

        @output_controls = Array(controls).uniq.freeze
        bad = @output_controls - CONTROLS
        raise ArgumentError, "Unknown synth controls #{bad} (use #{CONTROLS})" unless bad.empty?

        @sample_rate = sample_rate.to_f
        @tail = Length.seconds(tail).to_f
        @out_position = 0 # frames returned (see #end_frame)
        @last_event_frame = nil # where the stream's last event lands (see #tail_mode?)
        @end_quiet = QuietRun.new(SKIP_GRID) # the lanes' quiet run since then (see #check_end)
        @end_frame = nil
        @resting = false # (true while any voice rests: #rest_lanes)
        @rest_generation = nil
        @piece_offset = 0 # where #sample_lanes_piece is in the block
        @lanes_holding = nil # (#shared_node?)
        @seed = seed.nil? ? MB::Sound.next_seed : Integer(seed)

        stream = MIDI::Stream.for(source)
        # (its own place in what others may read)
        stream = MIDI::Stream.new(MIDI::Transform::Place.new(stream)) if MIDI::Transform::Place.for?(source)
        stream = stream.bend_range(bend_range) if bend_range
        stream = stream.sustain if sustain
        @sustain = !!sustain

        @allocator = MIDI::Allocator.new(
          stream, voices: voices, spares: spares, steal: steal, protect: protect, mono: mono,
          priority: priority, glide_mode: glide_mode, retrigger: ALLOCATOR_RETRIGGER.fetch(retrigger, retrigger),
          same_key: same_key, reserve: reserve
        )
        @asked = @allocator.voices
        @time_start = @allocator.position

        @adds = add
        @exact_lanes = !!exact_lanes
        @voice_list = @allocator.lanes.map { |lane| Voice.new(lane) }.freeze
        # Branches made while building the lanes (see #setup_idle_skipping)
        @outer_branches = GraphNode::Tee.collecting
        @built_branches = GraphNode::Tee.collect_branches {
          @voice_list.each { |voice| build_voice(voice, add, @voice_list.length - @allocator.reserve, &block) }
        }
        @built_branches = [@built_branches].freeze

        @channels = @voice_list.map { |voice| voice.outputs.length }.max
        @skip_idle = !!skip_idle
        @buf = nil
        @channel_bufs = nil
        @sampled = []
        @frame = nil

        @control_notes = Notes.new(@allocator.stream, sustain: false, sample_rate: @sample_rate) unless @output_controls.empty?
        @gain = make_gain
        @highpass = make_highpass(highpass)
        @core_outputs = @channels > 1 || @output_controls.include?(:pan) ? Array.new(@channels) { |c| Output.new(self, c) } : nil
        @final = make_pan

        @node_type_name = "Synth (#{@allocator.mono? ? 'mono' : "#{voices} voices"})"

        # (a track's container names the lanes' declared parameters once the
        # patch has returned, and only then do plans install: which synths a
        # track has, and which one is first, only the finished graph knows;
        # Session::Container#adopt)
        prepare_lanes unless Session::Container.wait(self)
      end

      # The output nodes of each lane's graph as the voice block gave them,
      # until the lanes are prepared (see #prepare_lanes).
      def lane_roots = @prepared ? nil : @voice_list.map(&:roots)

      # True once plans and idle skipping are set up for the lanes for good.
      def prepared? = @prepared

      # Sets up idle skipping and the plans of the lanes' graphs, once: at
      # the end of #initialize, or in a track's patch when its container has
      # given the lanes' parameters their cells (Session::Container#adopt).
      # A synth read before that (`synth(c) { ... }.bounce(1.bar)` in the
      # patch) plays the numbers its code wrote, set up +early+: its
      # container takes that down before it adopts the lanes
      # (#release_lanes), and they are prepared again.
      def prepare_lanes(early: false)
        return self if @prepared || (early && @planned)

        release_lanes
        unless early
          @prepared = true
          @voice_list.each { |voice| voice.roots = nil }
        end
        skip_idle = @skip_idle
        # (each lane's walk from #prepare_skipping, with the count of lanes
        # whose preparations changed a graph when it was taken: reused for
        # Voice#graph below while no later lane changed one, instead of
        # walking every lane again; load-lag-1)
        walks = []
        changes = 0
        made = GraphNode::Tee.collect_branches {
          @voice_list.each do |voice|
            next unless skip_idle

            g, changed = prepare_skipping(voice.outputs, voice.notes)
            changes += 1 if changed
            walks[voice.index] = [g, changes] if g
          end
        }
        # (those made for the lanes' cells since the lanes were built are the
        # container's: #built_branches)
        built_branches(made)

        @voice_list.each do |voice|
          w = walks[voice.index]
          read_graph(voice, w && w[1] == changes ? w[0] : nil)
        end
        @voice_list.each { |voice| attach_parts(voice) }
        @voice_list.each { |voice| voice.plan = install_plan(voice) }
        @planned = true
        # (a change reaching every lane rebuilds them as one job on the plan
        # worker, landing together: Plan::Worker)
        lane_plans = plans.freeze
        lane_plans.each { |p| p&.batch = self }

        # Channel-wide controllers read by several lanes' regions are
        # sampled once per buffer and handed to every region (see
        # Plan::SharedInputs)
        @shared_inputs = lane_plans.any? ? Plan::SharedInputs.new(lane_plans) : nil

        # Lanes whose regions have the same shape may run them together,
        # every lane every buffer (see Plan::LaneGroup and
        # #setup_idle_skipping)
        @lane_groups = nil
        at = [@skip_position, @grid_offset]
        setup_idle_skipping(skip_idle)
        @skip_position, @grid_offset = at if at[0]
        if Session::Container::Run.enabled
          @voice_list.each { |v| voice(v.index).readers = v.graph.grep(GraphNode::Knob::Reader) }
        end
        grow_now(@wanted.tap { @wanted = nil }) if @wanted && @prepared
        self
      end

      # The Session::Container of the sound it is in, or nil: where voices to
      # come get their knobs (Growth).
      attr_accessor :home

      # The Array in which the Session that plays it keeps the timeline nodes of
      # its graph (Growth adds those of voices that join).
      attr_writer :timeline_list

      # The voices as containers, where any holds something, or nil (#voice).
      def voices_held = @holding ? @voice_list.map(&:container) : nil

      # Voice +idx+ (or the one on that MIDI::Allocator::Lane) as a container
      # (Session::Container::Run).
      def voice(idx)
        v = voice_at(idx)
        v.container ||= Session::Container::Voice.new(self, v).tap { @holding = true }
      end

      # The Synth::Voice at place +at+, or on the MIDI::Allocator::Lane +at+: one
      # of #voice_list, one being built (Growth), or nil for one that has left.
      def voice_at(at)
        return @voice_list[at] if at.is_a?(Integer)

        v = @voice_list[at.index]
        return v if v&.lane.equal?(at)

        @coming.each { |list, _| list.each { |x| return x if x.lane.equal?(at) } } && nil
      end

      # Takes down the plans of lanes read before their container took them
      # (#prepare_lanes), so the lanes' numbers can become cells.  True if there
      # were any.
      def release_lanes
        return unless @planned

        catch_up_sleepers
        @planned = false
        @voice_list.each { |voice| voice.plan&.uninstall }
        @voice_list.each(&:release)
        @lane_groups = @shared_inputs = nil
        @lanes_holding = nil # (found from the lanes' graphs)
        true
      end

      # Notes Tee branches +made+ (a WeakMap, Tee.collect_branches) as made
      # while building the lanes (see #unread_branch?), here and in the synth
      # whose voice block built this one.
      def built_branches(made)
        [@built_branches[0], @outer_branches].each { |all| made.each { |b, v| all[b] = v } if all }
      end

      # A MIDI::ControlMap of the controllers this synth responds to: the
      # controller nodes of its lanes (shared by every lane), its output
      # controls, and the sustain pedals unless +sustain: false+ (see
      # #control_specs).  Prints as a listing in the console;
      # `synth.controls.to_acid_xml` gives an ACID controller map.
      def controls
        MIDI::ControlMap.new(self)
      end

      # The MIDI::ControlSpecs behind #controls.
      def control_specs
        # Every lane (and the output controls' Notes) shares one control
        # stream, the allocator's input
        specs = Notes.new(@allocator.stream, sustain: false).control_specs
        @sustain ? specs + MIDI::Transform::Sustain::CONTROL_SPECS : specs
      end

      # The number of voices (active lanes) the allocator allows.
      def voices
        @allocator.voices
      end

      # Every node of each lane's graph (an Array per lane; Tees included).
      def lane_graphs = @voice_list.map { |voice| voice.graph || lane_graph(voice.outputs) }

      # The nodes of the voice at +at+ (see #voice_at).
      def graph_of(at) = (v = voice_at(at)) && (v.graph || lane_graph(v.outputs))

      # Makes a live change to what +node+ of lane +idx+ reads (a cable
      # landing or leaving), in the block, and returns the block's value.
      # What the lane keeps in step while it is skipped (#boundary) follows
      # from the change itself: the nodes +node+ no longer reads go, with
      # what only they read, and those it reads now come, with theirs.
      #
      # Every live change of a lane's graph has to go through here.  The
      # list was found once, as the synth was built: a branch of a
      # controller's Tee that a cable on an envelope's time had replaced was
      # still read while the lane slept, and stopped the track once it was
      # destroyed; and the one in its place wasn't read (cable-rest-1).
      # Walks the nodes that come and go only: the whole lane would take
      # 0.45 ms of the render thread.
      def rewire_lane(idx, node)
        before = []
        upstream(node) { |s| before << s }
        ret = yield
        voice = voice_at(idx)
        return ret unless voice&.node_ids # (still being built, or gone: its graph is walked later, or never)

        after = []
        upstream(node) { |s| after << s }
        @rewire_lock.synchronize {
          (@rewires ||= []) << [voice, node, before, after]
          # (being built, on another thread: #setup_idle_skipping applies it)
          apply_rewires if @skipping_ready
        }
        ret
      end

      # False for a node lane +idx+ was built with or was given
      # (#rewire_lane) and doesn't read any more.
      def reads?(idx, node)
        !voice_at(idx)&.unread&.key?(node.__id__)
      end

      # Lane +idx+'s nodes with the changes #rewire_lane has seen, or nil if
      # it has seen none.
      def rewired_graph(idx) = rewired(voice_at(idx))

      # #rewired_graph for a Synth::Voice, whether it is one of the synth's now
      # or not.
      def rewired(voice)
        unread = voice.unread
        return nil if unread.nil? || (unread.empty? && !voice.added)

        [*voice.graph, *voice.added].uniq(&:__id__).reject { |n| unread[n.__id__] }
      end

      # Each lane's output nodes as the Synth reads them (sampler branches).
      def lane_output_nodes = @voice_list.map(&:outputs)

      # The allocator's voice lanes (MIDI::Allocator::Lane streams).
      def lanes
        @allocator.lanes
      end

      # The number of spare lanes in use (see MIDI::Allocator#spares=).
      def spares
        @allocator.spares
      end

      # Changes the number of spare lanes in use, from 0 up to the +:spares+
      # given to the constructor (see MIDI::Allocator#spares=).
      def spares=(count)
        @allocator.spares = count
      end

      # True in mono mode (see MIDI::Allocator).
      def mono?
        @allocator.mono?
      end

      # Changes the sample rate of the synth and its sources (see
      # GraphNode::SampleRateHelper), and of its highpass filters
      # (+:highpass+).
      def sample_rate=(rate)
        if @time_start
          @time_start = stream_time # (the frames so far were at the old rate)
          @time_frames = 0
          @voice_list.each { |voice| voice.followed = 0 }
        end
        super
        @highpass&.each { |f| f.sample_rate = @sample_rate }
        @voice_list.each { |voice| voice.container&.rate_changed } if @holding
        self
      end

      # The output nodes: the synth itself when it has one channel and no
      # pan control, else one node per channel (see the class description).
      def outputs
        @final ? @final.outputs : (@core_outputs || [self])
      end

      # Returns +count+ samples of the mix (a reused buffer), or nil once
      # every lane has ended (see the class description).  Only for a synth
      # with one channel and no pan control; sample #outputs otherwise.
      def sample(count)
        if @core_outputs
          raise ArgumentError, "#{self} has #{channel_count} output channels; sample its #outputs (or play it)"
        end

        mix_mono(count)
      end

      # Samples every lane once, returning one buffer per lane (lanes with
      # one channel), or an Array of channel buffers per lane, before the
      # output controls; nil for lanes that have ended, or nil once every
      # lane has ended.  Takes the place of #sample for that buffer (e.g.
      # to place voices yourself); don't mix the two.  Lanes skipped while
      # idle (see #skip_idle?) give frozen buffers of zeros.
      def sample_individual(count)
        data = sample_lanes(count)
        data&.map { |d| d.is_a?(Array) ? d.dup : d }
      end

      # True if lanes may be skipped while idle (the +:skip_idle+ option;
      # see #skippable_lanes).
      def skip_idle?
        @skip_idle
      end

      # Aligns the grid where lanes are measured for the allocator (see
      # #sample_lanes; SKIP_GRID samples) with the frames of a Session whose
      # frame +frame+ is the synth's first sample, so its points fall on
      # Session frames that are multiples of SKIP_GRID and 800-sample
      # Session buffers never need splitting.  Idle skipping keeps its grid
      # of the synth's own time (moving it would move where free-running
      # oscillators pause).  Called by Session when a player starts; does
      # nothing once the synth has been sampled.  Returns self.
      def align_grid(frame)
        @grid_offset = Integer(frame) % SKIP_GRID unless @grid_started
        self
      end

      # True if lanes become free for new notes by their quiet state over
      # whole cells of the measuring grid, with buffers crossing a grid
      # point read in pieces split there, so allocation is the same at any
      # buffer size (see #sample_lanes).  False (the default) measures each
      # lane per buffer, as before fixes-7: no extra CPU, but a released
      # lane may be freed at a different note at different buffer sizes.
      # Session#exact_lanes, render(exact_lanes: true), and take replays
      # turn it on for the Synths they play.
      def exact_lanes?
        @exact_lanes
      end

      # Turns exact lane allocation on or off (see #exact_lanes?); only
      # before the synth's first sample (ignored after).
      def exact_lanes=(exact)
        @exact_lanes = !!exact unless @grid_started
      end

      # The frames this Synth has rendered (its own time; advanced by
      # every buffer it renders, sleeping lanes or not), or nil without
      # idle skipping.  A member cable tells a lane that sleeps from one
      # whose Synth isn't playing by it (Knob::MemberCable#fused?).
      def rendered_frames
        @skip_position
      end

      # The time on the lanes' streams (Rational seconds) this synth has
      # rendered up to: where its lanes started plus what it has rendered.
      #
      # The one answer to "where are the voices now?" for nodes joining
      # them as they play (#follow_lane).  Asking the lanes' readers
      # instead gave where a resampler had read ahead to, or where a click
      # layer or a swapped slot had stopped; and the frame counts of idle
      # skipping (#rendered_frames) go from synth to synth with a carried
      # rebuild (Session::Carry), where this stays the synth's own
      # (gc-exact-1).
      def stream_time
        @time_start + @time_frames / @sample_rate.to_r
      end

      # Has +nodes+ (Notes nodes on lane +idx+'s stream, or on the stream
      # its controllers come from, that nothing else reads) follow the lane
      # from here on: they start at #stream_time (Notes::Node#join), and
      # are where the synth is whenever the lane reads them, whether it read
      # them before, slept (#catch_up_lane), or runs a plan that doesn't
      # know them yet (#keep_followers).  For the sources of a live cable on
      # node +reader+ (GraphNode::Knob::MemberCable); the sub-lane +reader+
      # is in, if any, moves them on while it sleeps and the lane doesn't.
      # Call between buffers.
      def follow_lane(idx, nodes, reader)
        now = stream_time
        nodes.each { |n| n.join(now) }
        voice = voice_at(idx) or return self
        voice.followed = @time_frames
        voice.followers = [*voice.followers, *nodes].uniq(&:__id__)
        @following = true
        voice.parts&.each { |p| p.follow(nodes) if p.pauses?(reader) }
        self
      end

      # Lets +nodes+ of lane +idx+ go (see #follow_lane).
      def unfollow_lane(idx, nodes)
        return self unless @following

        voice = voice_at(idx) or return self
        left = (voice.followers || []).reject { |n| nodes.any? { |x| x.equal?(n) } }
        voice.followers = left.empty? ? nil : left
        @following = @voice_list.any?(&:followers)
        voice.parts&.each { |p| p.unfollow(nodes) }
        self
      end

      # A live change of +node+ on lane +idx+ replaced +old+, branches of a
      # controller's Tee, with +new+ ones (an envelope time's CC 72, 73, or
      # 75 as a cable lands on it or leaves): the plan that runs reads the
      # old ones until it is rebuilt, the new plan the new ones, and nothing
      # reads the others meanwhile.  Both follow the lane as a cable's
      # sources do (#follow_lane), until the old ones are destroyed.
      #
      # Before (gc-exact-1), the old ones were read only while the lane
      # slept, and overflowed a few seconds after several changes; the new
      # ones were brought up to time once the rebuild had landed, so a note
      # in between played with an old value, and a worker a second late
      # stopped the Session.
      def follow_handover(idx, node, old, new)
        voice = voice_at(idx) or return self
        list = (voice.handovers ||= [])
        @handing_over = true
        drop_handed_over(list) # (a synth that doesn't render never comes to #keep_handovers)
        list << [node, old, new, lead_of(old, stream_time)]
        self
      end

      # Used by a sub-lane as it wakes at sample +pos+ of the synth, its
      # lane awake: moves the branches of #follow_handover that pause with
      # it (+part+) there.
      def catch_up_handovers(idx, pos, part)
        list = voice_at(idx)&.handovers or return
        move_handovers(list.select { |node, *| part.pauses?(node) }, stream_time + (pos - @skip_position) / @sample_rate.to_r)
      end

      # Plays Synth +old+, whose notes this one has taken over
      # (Session::Carry.hand_over), under its own voices from its next frame
      # on, crossfading to them over +seconds+.
      def hand_over(old, seconds)
        old.drop_before
        @before = old
        @before_at = 0
        @before_length = MB::M.max((seconds * @sample_rate).round, 1)
      end

      # Ends a #hand_over in progress.
      def drop_before
        @before = nil
      end

      # True if this Synth rendered a buffer in the last +within+ seconds
      # (MB::U.clock_now): a live member cable plans the lanes of Synths
      # that play now in C as it lands, leaving older builds a Session
      # keeps (for undo) to the plan worker (Knob::MemberCable#prepare!).
      def rendered_lately?(within = 0.5)
        c = @rendered_clock
        !c.nil? && MB::U.clock_now - c <= within
      end

      # The notes that sound now, of every voice or of lane +idx+ (see
      # MIDI::Allocator#notes_now).
      def notes_now(idx = nil) = @allocator.notes_now(idx.is_a?(Integer) || idx.nil? ? idx : voice_at(idx)&.index || -1)

      # True once this Synth has rendered a buffer.
      def rendered? = !@rendered_clock.nil?

      # The indices of lanes that may be skipped while idle: with
      # +:skip_idle+ on (the default), lanes whose graphs have no node that
      # blocks sleeping (reverbs, FIR filters, tempo-following nodes:
      # NodeTraits; see #setup_idle_skipping).
      def skippable_lanes
        prepare_lanes(early: true)
        @voice_list.select(&:skippable).map(&:index)
      end

      # True while +node+ of lane +idx+ isn't computed: the lane is being
      # skipped, or rests, or the sub-lane that +node+ is in, or the synth has yet to
      # render at all (a track that waits for its bar).
      def asleep?(idx, node)
        idle_lane?(idx) || !!voice_at(idx).parts&.any? { |p| p.asleep? && p.pauses?(node) }
      end

      # True while lane +idx+ as a whole isn't computed (see #asleep?).
      def idle_lane?(idx)
        return true if @rendered_clock.nil?

        voice = voice_at(idx)
        voice.nil? || voice.skipping || !!voice.resting || @coming.any? { |list, _| list.include?(voice) }
      end

      # The indices of the lanes being skipped right now.
      def skipped_lanes
        prepare_lanes(early: true)
        @voice_list.select(&:skipping).map(&:index)
      end

      # The indices of the lanes whose last grid cell (SKIP_GRID samples of
      # the synth's own time) was quiet (every channel within -90 dB, QUIET)
      # with no note held and every envelope idle at its end (or that
      # haven't rendered a cell yet).  A lane counts as busy for the
      # allocator (and its Notes gate and trigger keep going after a MIDI
      # file ends) until it is quiet, so voices without envelopes, such as
      # resonant filter pings, ring out.  Measured over whole cells, with
      # blocks split at the grid points (see #sample_lanes), so allocation
      # is the same for the same events at any buffer size.
      def quiet_lanes
        @voice_list.select(&:quiet).map(&:index)
      end

      # True once the source has ended, every lane has read its last event,
      # and every lane is idle (see the class description).
      def ended?
        @allocator.lanes.all?(&:ended?) && @voice_list.all? { |voice| voice.notes.idle? }
      end

      # True once nothing more plays here: #ended?, or it knows where it ends
      # (#end_frame: its source is over and its voices released and quiet),
      # which comes first where a voice never says that it is idle.  What it
      # gives from then on is the +:tail+.
      def notes_over? = !@end_frame.nil? || ended?

      # Used by Output#sample: computes a frame of every channel the first
      # time any channel is sampled, or when a channel is sampled again
      # (like ChannelMixer), and returns channel +index+.
      def sample_channel(count, index)
        return mix_mono(count) if @channels == 1

        if @frame.nil? || @sampled.include?(index)
          if !@sampled.empty? && @sampled.length != @channels
            warn "#{self} output #{index + 1} sampled again before other outputs"
          end
          @sampled.clear
          @frame = mix_channels(count)
        end

        return nil if @frame == :ended

        @sampled << index
        @frame[index]
      end

      def sources
        list = {}
        @voice_list.each_with_index do |voice, idx|
          outs = voice.outputs
          outs.each_with_index do |o, c|
            list[outs.length == 1 ? GraphNode::Traversable.port(:voice, idx + 1) : :"voice_#{idx + 1}_#{c + 1}"] = o
          end
        end
        list[:gain] = @gain if @gain
        list
      end

      def to_s
        node_type_name
      end

      # Whether Synths let sub-lanes sleep (GraphNode::SubLane; true unless
      # MB_SOUND_SUB_LANES=0).  Read when a Synth is made.
      def self.sub_lanes
        @sub_lanes = ENV['MB_SOUND_SUB_LANES'] != '0' if @sub_lanes.nil?
        @sub_lanes
      end

      # Turns sub-lane skipping on or off for Synths made from now on.
      def self.sub_lanes=(enabled)
        @sub_lanes = !!enabled
      end

      # The GraphNode::SubLanes of each lane that may sleep (in lane order;
      # see #setup_idle_skipping).
      def sub_lanes
        prepare_lanes(early: true)
        @voice_list.map(&:parts)
      end

      # Used by GraphNode::SubLane: [lane index, synth sample, count, serial]
      # of the lane piece being read, or nil outside one.
      def lane_piece
        @piece
      end

      # Used by GraphNode::SubLane: calls the block with the shared
      # controller buffers showing +count+ samples from +offset+ of the
      # current lane piece (see Plan::SharedInputs#window).
      def sub_lane_window(offset, count, &block)
        shared = @shared_inputs
        return yield unless shared&.active?

        shared.window(offset, count, &block)
      end

      # True for a mono synth whose code says how its parts take a joined note
      # (+legato:+), whatever it was turned to since.
      def says_legato? = @says_legato && @allocator.mono?

      # Its settings, with the one for how all its envelopes take a joined note
      # where the code says it (`synth(voices: 1, legato: false)`): one knob on
      # the pages for a sound with a word of its own.
      def param_info
        return super unless says_legato?
        k = cell_of(:legato)
        k&.name ? super.merge(legato: GraphNode::Traversable.describe_param(k)).freeze : super
      end

      private

      # Builds +voice+: its Notes, what the allocator asks about it, and its
      # graph from the voice block.  +add+: its envelopes add a re-strike
      # (+retrigger: :add+).  +count+: of how many it is one.
      def build_voice(voice, add, count, &block)
        lane = voice.lane
        idx = voice.index
        v = voice.notes = Notes.new(lane, sustain: false, sample_rate: @sample_rate)
        v.part_legato = @part_legato
        v.part_retrigger = @part_retrigger
        v.quiet_check = -> { voice.quiet && (!cells? || voice.cell_quiet?) }
        v.level_check = -> { voice.peak }
        graph = Synth.with_lane(idx, count) {
          MB::Sound.with_seed(@seed + idx) { block.call(v, idx) }
        }
        voice.spread = Synth.count_read?
        voice.built_for = count
        lane.idle_check = -> { @exact_lanes ? voice.quiet : v.idle? }
        lane.idle_position = -> { @exact_lanes ? voice.quiet_pos : nil }
        lane.level_check = -> { v.level }
        lane.louder_check = ->(velocity) { louder_lane?(v, velocity) }
        v.envelopes.each { |env| env.retrigger(:add) if env.respond_to?(:retrigger) } if add
        voice.roots = lane_outputs(graph, idx)
        voice.outputs = voice.roots.map(&:get_sampler)
      end

      # Runs the block with #lane_piece saying +voice+ is being read for
      # +count+ samples from synth sample +pos+ (only for lanes with
      # sub-lanes).
      def with_piece(voice, pos, count)
        return yield if voice.parts.empty?

        @piece_serial += 1
        piece = (@piece_array ||= [])
        piece[0] = voice.index
        piece[1] = pos
        piece[2] = count
        piece[3] = @piece_serial
        @piece = piece
        begin
          yield
        ensure
          @piece = nil
        end
      end

      # What the voices' parts do with notes that don't say themselves, from
      # the next note on.
      def set_parts(legato: @part_legato, retrigger: @part_retrigger)
        @part_legato = legato
        @part_retrigger = retrigger
        @voice_list.each { |v|
          v.notes.part_legato = legato
          v.notes.part_retrigger = retrigger
        }
      end

      # True if a note at +velocity+ would take each envelope of lane Notes
      # +v+ at least as high as it is now (see +retrigger: :louder+).
      def louder_lane?(v, velocity)
        v.envelopes.all? { |env|
          !env.respond_to?(:retrigger_peak) || env.retrigger_peak(velocity) >= env.level.to_f.abs
        }
      end

      # Level below which a released lane counts as quiet, so it can be
      # reused and a finished source can end (-90 dB, like the master
      # effects tails of Session; see #quiet_lanes).  A Float, for
      # comparisons on the render path (a Float compared with a Decibels
      # goes through #coerce, an Array each time; alloc-2).
      QUIET = QuietRun::QUIET

      # Idle skipping's grid (samples of the synth's own time, counted from
      # its first sample): lanes (and Drums::Voice) fall asleep only on
      # its points (QuietRun's :cells mode), so the same samples are skipped
      # at any buffer size, and a run of 800-sample buffers starting with
      # the synth sleeps as it did before the grid (see
      # #setup_idle_skipping).
      SKIP_GRID = QuietRun::GRID

      # A sleeping lane's Voice#skip_generation after a carrying rebuild
      # (Session::Carry#carry_skip_generations): the generation of the new
      # graph's source when the old graph's sleeping lane carried over.
      # The lane sleeps on through that source's start (one jump), and
      # wakes on any later jump, as the old lane would have (#wake_offset).
      CarriedSleep = Data.define(:generation)

      # Idle lane skipping (+:skip_idle+, on by default).  A lane is skipped
      # (its graph isn't sampled, and it outputs zeros) from a point of the
      # SKIP_GRID (every 800 samples of the synth's own time) where
      # - its Notes is idle (Notes#voice_idle?: no held note, every
      #   envelope made through it idle), and
      # - every output channel of the lane stayed within -120 dB
      #   (QuietRun::SILENCE; a QuietRun of whole silent cells per lane)
      #   over the grid cell before it,
      # - every node of the lane's own with an idle check (NodeTraits:
      #   envelopes, sampler voices, drum repeats) says it may sleep,
      # and its graph has no node that blocks sleeping (NodeTraits'
      # blocks_sleep?: state holding sound that comes back after a silent
      # stretch, like reverbs and long FIR filters, without an idle check of
      # its own (delays and feedback loops have one), or a signal following
      # the timeline, like tempo
      # LFOs; MIDI transforms upstream of the allocator and clip sources
      # follow the timeline too but only make events, which wake lanes, so
      # clip synths skip idle lanes since 2026-10-10, user decision "yes,
      # for now").  Blocks
      # are split at grid points where a lane may fall asleep (see
      # #sleep_candidate), so the same samples are skipped at any buffer
      # size.  While skipped, the lane's own Notes nodes and its branches of
      # nodes shared with other lanes (controllers, bend) are still read,
      # so their readers and Tees stay in step; the lane wakes (renders
      # again) on the exact sample of its next event (note, controller,
      # choke, glide; see #wake_offset) or at a content jump.
      #
      # Differences from rendering every lane (why it isn't sample-exact):
      # free-running oscillators and LFOs in a skipped lane pause instead of
      # advancing, key-synced oscillators reset from where they paused (the
      # band-limited reset step starts from a different value), and filter
      # states keep the residue they had below -120 dB (or, between noise
      # and the lane's envelope, the state from before the sleep).  Random
      # streams don't pause: the lane's own noise, dust, drift, and grains
      # catch up by the frames it slept (NodeTraits' +random+ trait; see
      # #catch_up_lane), so it draws what it would have drawn awake.  Pass
      # +skip_idle: false+ for exact rendering.
      def setup_idle_skipping(enabled)
        @skip_idle = !!enabled
        voices = @voice_list
        voices.each { |voice| start_run(voice) }
        @skip_position = 0
        @grid_offset = 0 # where the measuring grid starts (see #align_grid)
        @zeros = nil

        shared = shared_ids(voices)
        base = voices.map { |voice| sleeps?(voice, shared) }
        Synth.prefer_lane_groups(base, voices.map(&:graph), voices.map(&:parts)).each_with_index { |s, idx| voices[idx].skippable_base = s }
        voices.each { |voice| note_idle_nodes(voice, shared) }

        # So lanes are grouped only if none of them may be skipped;
        # otherwise (e.g. unison oscillators outside the regions) the lanes
        # run their regions alone and idle lanes are skipped as before.
        # (Sub-lanes sleep inside lanes, which a lane group computing every
        # member would break)
        if Plan.lanes && voices.any?(&:plan) && voices.all? { |voice| voice.parts.empty? } && voices.none?(&:skippable_base)
          @lane_groups = Plan::LaneGroups.new(plans)
        end
        update_skippable

        voices.each { |voice| voice.through = {} }
        boundaries = voices.map { |voice| find_boundary(voice, voices) }
        @rewire_lock.synchronize {
          voices.each_with_index { |voice, idx| keep_boundary(voice, boundaries[idx]) }
          @skipping_ready = true
          apply_rewires if @rewires
        }
      end

      # Every node of +voice+'s graph (+graph+, where it is at hand), by id too.
      def read_graph(voice, graph = nil)
        voice.graph = graph || lane_graph(voice.outputs)
        voice.node_ids = voice.graph.each_with_object({}) { |n, h| h[n.__id__] = true }
        voice.notes.rests = voice.graph.none? { |n| ends_voice?(n) }
      end

      # Readies the skippable parts of +voice+ (see GraphNode::SubLane).
      def attach_parts(voice, unread = ->(b) { unread_branch?(b) })
        return voice.parts = [].freeze unless @skip_idle && Synth.sub_lanes

        parts = voice.graph.select { |n| n.is_a?(GraphNode::SubLane) && n.notes.equal?(voice.notes) }
        parts.each { |part| part.attach(self, voice.lane, voice.graph, unread) }
        voice.parts = parts.freeze
      end

      # The fused plan of +voice+'s graph (see MB::Sound::Plan), leaving out
      # branches nothing reads.
      def install_plan(voice, unread = ->(b) { unread_branch?(b) }) = Plan.install(voice.outputs, lanes: false, unread: unread)

      # The nodes that more than one of +voices+ has ({ id => true }).
      def shared_ids(voices)
        once = {}
        voices.each_with_object({}) { |voice, shared| voice.node_ids.each_key { |id| once.key?(id) ? shared[id] = true : once[id] = true } }
      end

      # A run of silent cells for +voice+, awake.
      def start_run(voice)
        voice.skipping = false
        voice.skip_generation = nil
        voice.run = QuietRun.new(SKIP_GRID, loud: QuietRun::SILENCE_LOUD, mode: :cells, grid: SKIP_GRID)
      end

      # True if +voice+ may be skipped while idle, by its nodes.
      #
      # Lanes whose nodes could all run in plan regions (#lane_fusable?)
      # are never skipped, planned or not: lane groups compute every lane
      # every buffer (user decision 2026-10-10), and skipping changes the
      # output (paused oscillators; see above), so whether a lane may be
      # skipped must not depend on what the plans did with it, or plans
      # would change the samples (omnibus12: a key-synced
      # `v.hz.saw * v.gate` voice in a lane group differed from the
      # unplanned synth by up to -3 dB for ~27 samples at note-ons, its
      # reset step starting from a running phase in one and a paused one
      # in the other).  Decided once from the node types, not from the
      # installed regions (which MB_SOUND_PLAN and rebuilds change).
      def sleeps?(voice, shared)
        g = voice.graph
        @skip_idle && g.none? { |n| NodeTraits.blocks_sleep?(n) } && g.any? { |n| n.is_a?(Notes::Node) && n.notes.equal?(voice.notes) } &&
          !lane_fusable?(g, shared)
      end

      # Finds the nodes of +voice+'s own that are asked before it sleeps, and
      # those that catch up as it wakes.  +shared+: #shared_ids.
      def note_idle_nodes(voice, shared, slept: 0)
        own = voice.skippable_base ? voice.graph.reject { |n| shared.key?(n.__id__) } : []

        # The lane's own nodes with an idle check (NodeTraits), asked where
        # the lane could fall asleep (nodes shared with other lanes answer
        # for those lanes too, so they don't keep this one awake)
        list = voice.idle_nodes = NodeTraits.idle_checked(own)
        # Those that don't end with a volume envelope (Notes#end_voice_with:
        # asked when the lane's voice has ended, #track_lane_cells)
        notes = voice.notes
        voice.idle_ending = notes.voice_ends.empty? ? list : list.reject { |n| notes.ending?(n) }

        # The lane's own nodes drawing random numbers as they render
        # (NodeTraits' +random+ trait: noise, dust, drift, grains), caught
        # up for the frames the lane slept (#catch_up_lane), so a lane that
        # slept draws what it would have drawn awake.  Nodes shared with
        # other lanes keep running while it sleeps, as do nodes read
        # through the Tee branches it keeps reading (#boundary leaves those
        # out of Voice#catch_ups).
        voice.catch_base = voice.catch_ups = NodeTraits.catching_up(own)
        voice.slept = slept
      end

      # What +voice+ still reads while skipped: its own Notes nodes, its
      # branches of Tees that others read (see #boundary), and its knob
      # readers.  (Voice#through: by id, what its own Notes nodes read.)
      # +all+ are the voices it is one of.
      def find_boundary(voice, all)
        return [[], [], []] unless voice.skippable_base

        # Nodes read by other boundary nodes (e.g. a Glide's time input)
        # are read through them
        # Channel-wide nodes (`v.cc(7)`, `v.bend`) belong to no lane's
        # Notes; one read only by this lane, with no Tee, is this lane's
        # to keep in step (tracker-1: a one-voice synth's CC 7 lane fell
        # behind the timeline while its lane slept, so a clip's volume
        # lane never reached the next note).  The sources of a cable wired
        # before the synth was built are followed instead (#follow_lane).
        g = voice.graph
        own = g.select { |n| n.is_a?(Notes::Node) && lane_reads?(voice, n, all) }
        own.sort_by!.with_index { |n, i| [n.notes.nil? ? 1 : 0, i] } # (a lane's own node first: the clock below)
        upstream = voice.through
        [*own, *voice.followers].each { |n| n.graph(include_tees: true).each { |u| upstream[u.__id__] = true unless u.equal?(n) } }
        own.reject! { |n| upstream[n.__id__] }

        tee_branches = g.select { |n| n.is_a?(GraphNode::Tee::Branch) && !upstream[n.__id__] }

        # Knob readers and tweens keep their place in the Session's buffer (see
        # GraphNode::Knob::Reader), so they read past skipped stretches
        knobs = g.select { |n| n.is_a?(GraphNode::Knob::ByFrame) && !upstream[n.__id__] }
        [own, tee_branches, knobs]
      end

      # Keeps +found+ (#find_boundary) for +voice+.
      def keep_boundary(voice, found)
        voice.boundary_cache = nil
        voice.clock = found[0].find { |n| n.is_a?(Notes::Node) }
        voice.unread = {} # (#apply_rewires)
        voice.added = nil
        voice.boundary = found
      end

      # The lanes that may sleep (+base+, from #setup_idle_skipping), unless
      # only the idle checks of long-memory nodes (delays, multitaps, delay
      # networks, feedback loops: NodeTraits) let them: when no lane could
      # sleep without those checks and the synth has no sub-lanes, its
      # lanes could form plan lane groups (which compute every lane every
      # buffer) as before the checks, so none sleeps.  The maintainer's
      # "With the rule" (delay-sleep-1, 2026-10-30): a dense pluck synth's
      # lane groups cost 33% of realtime at 128-sample buffers, sleeping
      # instead of grouping 47%.  Decided from node types only (never from
      # plan settings or installed regions), so plans never change which
      # lanes sleep.  Synths with sub-lanes, or with some lane that sleeps
      # anyway, form no lane groups, so their lanes holding delays sleep.
      def self.prefer_lane_groups(base, graphs, parts)
        return base unless base.any? && parts.all?(&:empty?)

        without = base.each_with_index.map { |s, idx| s && graphs[idx].none? { |n| NodeTraits.of(n).memory == :long } }
        without.none? ? without : base
      end

      # Every node of the graphs of lane outputs +outs+, once.
      def lane_graph(outs) = GraphNode.graphs(outs, itself: false).uniq

      # Readies lane graph +outs+ (lane Notes +v+) for idle skipping while
      # building it, before the lane graphs are looked at: sub-lanes'
      # zone value indices (GraphNode::SubLane.prepare), and zone values
      # read through the Notes nodes a skipped lane keeps advancing get an
      # Index of their own (GraphNode::ZoneValue.separate).
      #
      # Returns [the lane's nodes after the preparations (nil if they may
      # have changed them), true if the preparations may have changed any
      # graph].
      def prepare_skipping(outs, v)
        g = lane_graph(outs)
        changed = false
        if Synth.sub_lanes && GraphNode::SubLane.prepare(outs, v, graph: g)
          changed = true
          g = lane_graph(outs)
        end
        return [g, changed] unless g.any? { |n| n.is_a?(GraphNode::ZoneValue) }

        own = GraphNode::SubLane.advanced_nodes(g.select { |n| n.is_a?(Notes::Node) && n.notes.equal?(v) })
        zones = g.select { |n| n.is_a?(GraphNode::ZoneValue) }
        before = zones.map(&:zone_index).uniq
        GraphNode::ZoneValue.separate(g, own)
        GraphNode::ZoneValue.release(before, zones)
        [nil, true]
      end

      # Brings what skipped lanes read up to date with the changes
      # #rewire_lane noted.  Voice#node_ids keeps every node a lane has had, so
      # that one it let go of never looks like another lane's; Voice#unread has
      # those it doesn't read any more, by id.
      def apply_rewires
        list = @rewires
        @rewires = nil
        @voice_list.each { |voice| voice.rest_checks = nil }
        @lanes_holding = nil
        list.each do |voice, node, before, after|
          set = voice.node_ids
          unread = voice.unread
          next if unread[node.__id__] # (it left the lane before this)

          own, branches, knobs = voice.boundary

          # The nodes it reads now, down to those the lane has.  What the
          # lane's own Notes nodes read (a Glide's time) is read through
          # them, so it is kept in step by them alone.
          here = {}
          come = nil
          through = voice.through
          inside = through.key?(node.__id__) || own.any? { |o| o.equal?(node) }
          after.each { |n| through[n.__id__] = true unless set[n.__id__] } if inside
          queue = after
          i = 0
          while (n = queue[i])
            i += 1
            id = n.__id__
            here[id] = true
            next if set[id] && !unread[id]

            set[id] = true
            unread.delete(id)
            (voice.added ||= []) << n
            inside = through[id]
            if !inside && (n.is_a?(GraphNode::Tee::Branch) || n.is_a?(GraphNode::Knob::ByFrame) || (n.is_a?(Notes::Node) && (inside = lane_reads?(voice, n))))
              (come ||= []) << n
            end
            upstream(n) { |s|
              through[s.__id__] = true if inside
              queue << s
            }
          end

          # Those it read before, and what only they read.  A node has one
          # reader, or a Tee with a branch for each.
          gone = nil
          queue = before
          i = 0
          while (n = queue[i])
            i += 1
            id = n.__id__
            next if here[id] || unread[id]
            next if n.is_a?(GraphNode::Tee) && n.branches.any? { |b| set[b.__id__] && !unread[b.__id__] }

            (gone ||= {})[id] = unread[id] = true
            through.delete(id)
            upstream(n) { |s| queue << s }
          end

          voice.added&.reject! { |n| gone[n.__id__] } if gone
          next if !voice.skippable_base || (come.nil? && gone.nil?)

          come ||= []
          left = ->(list) { gone ? list.reject { |n| gone[n.__id__] } : list }
          own = left.(own) + come.grep(Notes::Node)
          voice.boundary = [own, left.(branches) + come.grep(GraphNode::Tee::Branch), left.(knobs) + come.grep(GraphNode::Knob::ByFrame)]
          # (the list found from it stays, with the change, unless a Tee that
          # others read changed: finding it again took 50 us a lane, a
          # third of the landing at 32 voices)
          cache = voice.boundary_cache
          voice.boundary_cache =
            if cache && cache[0].current? && come.none? { |n| n.is_a?(GraphNode::Tee::Branch) && read_elsewhere?(voice, n) }
              [cache[0], left.(cache[1]) + come.reject { |n| n.is_a?(GraphNode::Tee::Branch) }]
            end
        end
      end

      # True if Notes node +n+ is +voice+'s to keep in step: its Notes'
      # own, or a channel-wide one that no other lane reads; but not the
      # nodes that follow the lane (#follow_lane), which keep_followers
      # moves.
      def lane_reads?(voice, n, all = @voice_list)
        return false if voice.followers&.any? { |f| f.equal?(n) }

        n.notes.equal?(voice.notes) || (n.notes.nil? && all.none? { |x| !x.equal?(voice) && x.node_ids[n.__id__] })
      end

      # Yields each node that +n+ reads, a branch's Tee included.
      def upstream(n)
        yield n.owner_tee if n.is_a?(GraphNode::Tee::Branch)
        return unless n.respond_to?(:sources)

        n.sources.each_value { |s| yield s if s.respond_to?(:sample) || s.is_a?(GraphNode::Tee) }
      end

      # The nodes skipped +voice+ still reads (see #setup_idle_skipping):
      # its own Notes nodes, its knob readers, and its branches of Tees
      # read elsewhere, by another lane or by a graph outside the synth
      # (whose branch may be made after the synth), so their Tees stay in
      # step.  Branches made while building the lanes but read by no lane
      # (e.g. a `band * 0.5` left unused in the voice block) don't count:
      # reading for them would run the lane's nodes while it sleeps,
      # changing its sound.  Cached until one of these Tees gains or loses
      # a branch (GraphNode::BranchWatch).
      def boundary(voice, readers: true)
        own, tee_branches, knobs = voice.boundary
        return own if tee_branches.empty? && knobs.empty?
        unless readers
          # (the list without readers of a Session's knobs; see #skip_span)
          all = boundary(voice)
          cache = voice.boundary_cache
          return cache[2] ||= all.reject { |n| n.is_a?(Sequence::Tween) || (n.is_a?(GraphNode::Knob::Reader) && n.knob.session) }
        end

        cache = voice.boundary_cache
        return cache[1] if cache && cache[0].current?

        watch = GraphNode::BranchWatch.new(tee_branches.map(&:owner_tee))
        shared = tee_branches.select { |n| read_elsewhere?(voice, n) }
        list = own + shared + knobs
        voice.boundary_cache = [watch, list]

        # (the random streams read through the shared branches keep
        # running; the frames slept so far go to the nodes that slept them)
        catch_up_lane(voice)
        read = {}.compare_by_identity
        shared.each { |n| n.graph(include_tees: true).each { |u| read[u] = true } } unless voice.catch_base.empty?
        voice.catch_ups = read.empty? ? voice.catch_base : voice.catch_base.reject { |n, _| read[n] }.freeze
        list
      end

      # True if others than +voice+ read the Tee of its branch +n+.
      def read_elsewhere?(voice, n)
        return true if n.ear # (it keeps its place in the block as it is read)

        set = voice.node_ids
        n.owner_tee.branches.any? { |b| !set[b.__id__] && !unread_branch?(b) }
      end

      # True if Tee branch +b+ was made while building the lanes and is in
      # no lane's graph: nothing reads it (e.g. the branch of a `band * 0.5`
      # left unused in the voice block).  Skipped lanes don't read for it
      # (see #boundary) and the plans treat it as absent (see
      # Plan::Installation#live_branches), so an unused node changes
      # neither skipping nor fusing and lane grouping.  Branches made
      # outside the synth count as readers (they may belong to a graph that
      # starts later).
      def unread_branch?(b)
        (@built_branches.any? { |made| made[b] } || @coming.any? { |_, made| made[b] }) && @voice_list.none? { |voice| voice.node_ids&.key?(b.__id__) }
      end

      # True if every node of lane graph +graph+ (MIDI streams aren't graph
      # nodes) other than wiring (Tees and their branches: NodeTraits'
      # +wiring+) and nodes shared with other lanes (+shared+, by __id__) is of
      # a type plans can fuse in its current settings (Plan.fusable_type?),
      # whether or not plans are on: such lanes are never skipped while idle
      # (see #setup_idle_skipping).
      def lane_fusable?(graph, shared)
        graph.all? { |n| !n.is_a?(GraphNode) || NodeTraits.of(n).wiring || shared.key?(n.__id__) || Plan.fusable_type?(n) }
      end

      # Lanes with regions in lane groups are computed every buffer (user
      # decision 2026-10-10: inside cross-voice regions every voice is
      # computed, so a voice costs the same whatever plays; see
      # Plan::LaneGroup), the others may be skipped while idle.
      def update_skippable
        grouped = @lane_groups ? @lane_groups.grouped_lanes : []
        @voice_list.each do |voice|
          voice.skippable = voice.skippable_base && !grouped.include?(voice.index)
          next if voice.skippable

          catch_up_lane(voice) if voice.skipping
          voice.skipping = false
        end
      end

      # Moves +voice+'s random streams (see #setup_idle_skipping) on
      # over the frames it slept since they last caught up, and the nodes
      # following it (#follow_lane) to frame +offset+ of this buffer.
      def catch_up_lane(voice, offset = 0)
        list = voice.followers
        hand = voice.handovers
        if list || hand
          now = stream_time + offset / @sample_rate.to_r
          move_followers(list, now) if list
          move_handovers(hand, now) if hand
        end
        n = voice.slept
        return if n == 0

        voice.slept = 0
        NodeTraits.catch_up(voice.catch_ups, n)
      end

      # Catches every sleeping lane's random streams up to now (before
      # Session::Carry copies their states into a rebuilt graph).
      def catch_up_sleepers
        return unless @skipping_ready

        wake_lanes(nil) if @resting
        @voice_list.each { |voice| catch_up_lane(voice) }
        nil
      end
      public :catch_up_sleepers

      # Records the level of +voice+'s channel buffers +bufs+ (for
      # Notes#level), and whether the lane is quiet (QUIET; see
      # #quiet_lanes) and silent (QuietRun::SILENCE; see #start_skipping?).  Quiet
      # and the level use half the peak-to-peak range, ignoring a constant
      # offset (e.g. a waveshaper's output for silence, which would keep a
      # lane busy forever); silent uses the absolute peak, since skipping
      # replaces the lane's output with zeros.
      #
      # With #exact_lanes?, measured over each grid cell (SKIP_GRID; channel
      # ranges gathered here, recorded at the grid point by #record_cells),
      # so the result is the same at any buffer size; else per buffer.
      def measure_lane(voice, bufs)
        return measure_lane_buffer(voice, bufs) unless cells?

        lo = voice.cell_lo
        hi = voice.cell_hi
        fresh = voice.cell_fresh
        c = 0
        while c < bufs.length
          mn, mx = range_of(bufs[c])
          if fresh || lo[c].nil?
            lo[c] = mn
            hi[c] = mx
          else
            lo[c] = mn if mn < lo[c]
            hi[c] = mx if mx > hi[c]
          end
          c += 1
        end
        voice.cell_fresh = false
      end

      # #measure_lane per buffer (without #exact_lanes?).
      def measure_lane_buffer(voice, bufs)
        swing = nil
        bufs.each do |b|
          mn, mx = range_of(b)
          sw = (mx - mn) * 0.5
          swing = sw if swing.nil? || sw > swing
        end
        voice.peak = swing
        voice.quiet = voice.notes.voice_idle? && swing <= QUIET
      end

      # The smallest and largest samples of +buf+ (magnitudes if complex),
      # in an Array reused by every call (Kernels.min_max for real
      # buffers, so nothing is allocated).
      def range_of(buf)
        r = (@range ||= [0.0, 0.0])
        if buf.equal?(@zeros)
          r[0] = r[1] = 0.0
          return r
        end

        return r if MB::Sound::Kernels.min_max(buf, r)

        buf = buf.abs if buf.is_a?(Numo::SComplex) || buf.is_a?(Numo::DComplex)
        r[0] = buf.min.to_f
        r[1] = buf.max.to_f
        r
      end

      # The offset in the block (from +o+, of +count+) where skipped
      # +voice+ wakes: +o+ if its content jumped (a new generation, at the
      # start of a block), the exact sample of its next event (at the
      # offset Notes nodes give it), or nil if it stays asleep.
      def wake_offset(voice, o, count)
        lane = voice.lane
        if (gen = lane.generation) != (skip = voice.skip_generation)
          return o unless skip.is_a?(CarriedSleep) && gen - skip.generation <= 1

          # (a lane asleep in the graph a carrying rebuild replaced sleeps
          # on through its new source's start, which is a jump)
          voice.skip_generation = gen if gen != skip.generation
        end

        clock = voice.clock
        from = clock.cursor
        time = lane.first_pending_time(from, clock.next_cursor(count - o))
        return nil if time.nil?

        o + ((time - from) * @sample_rate.to_r).floor
      end

      # Skips +voice+ for +count+ samples, reading its boundary nodes
      # (see #setup_idle_skipping): returns :ended (marking the lane
      # ended) if one of them ended, else :skipped.  +to_end+: the lane
      # sleeps to the block's end, so readers of a Session's knobs are
      # left alone: their next read starts at the knob's next span
      # (Knob::Reader#next_frame_for) whatever they were told here, and
      # only a lane waking inside the block needs them advanced to its
      # wake (research-knobs-s1's idle gap: 4 cells on 10 sleeping lanes
      # made 40 reader advances, about 630 Ruby calls, every block).
      # +offset+ is where the span starts in the block: a shared controller
      # may have ended before it.
      def skip_span(voice, count, offset: 0, to_end: false)
        shared = @shared_inputs
        boundary(voice, readers: !to_end).each do |n|
          # Shared controllers were read for every lane (Plan::SharedInputs)
          if shared && n.is_a?(GraphNode::Tee::Branch) && shared.shared_tee?(n.owner_tee)
            if shared.over?(n.owner_tee.sources[:input], offset)
              voice.ended!
              return :ended
            end
            next
          end
          next if shared&.shared_node?(n)

          # Notes nodes and knob readers advance without a buffer (also
          # inside fused plans)
          if (n.is_a?(Notes::Node) || n.is_a?(GraphNode::Knob::ByFrame) ? n.advance(count) : n.sample(count)).nil?
            voice.ended!
            return :ended
          end
        end

        parts = voice.parts
        i = 0
        while i < parts.length
          parts[i].lane_skipped(count)
          i += 1
        end

        # (random streams catch up at the wake, or every CATCH_UP_CHUNK
        # frames of a long sleep, so no one call does much)
        unless voice.catch_ups.empty?
          voice.slept += count
          catch_up_lane(voice) if voice.slept >= NodeTraits::CATCH_UP_CHUNK
        end

        :skipped
      end

      # A frozen buffer of +count+ zeros for skipped lanes.
      def zeros(count)
        @zeros = Numo::SFloat.zeros(count).freeze if @zeros.nil? || @zeros.length != count
        @zeros
      end

      # The output nodes of one lane's graph.
      def lane_outputs(graph, idx)
        outs = case graph
               when Array then graph.flat_map { |g| g.respond_to?(:outputs) ? g.outputs : [g] }
               else graph.respond_to?(:outputs) ? graph.outputs : [graph]
               end

        unless !outs.empty? && outs.all? { |o| o.respond_to?(:sample) }
          raise ArgumentError, "The synth block must return a graph node or channels for lane #{idx} (got #{graph.inspect})"
        end

        outs
      end

      # The gain node of the volume and expression controls (their product;
      # squared by #apply_gain), or nil.
      def make_gain
        parts = []
        parts << @control_notes.volume if @output_controls.include?(:volume)
        parts << @control_notes.expression if @output_controls.include?(:expression)
        return nil if parts.empty?

        node = parts.length == 1 ? parts[0] : GraphNode::Multiplier.new(parts, sample_rate: @sample_rate)
        node.get_sampler
      end

      # One Filter::SVF :highpass1p per output channel at +cutoff+ Hz (see
      # +:highpass+ in the class description), or nil without a cutoff.
      def make_highpass(cutoff)
        return nil if cutoff.nil?

        hz = GraphNode.build_value(cutoff)
        raise ArgumentError, "highpass: is a cutoff in Hz above 0 (got #{cutoff.inspect})" unless hz.is_a?(Numeric) && hz.to_f.finite? && hz > 0

        Array.new(@channels) { Filter::SVF.new(:highpass1p, @sample_rate, hz.to_f) }.freeze
      end

      # Filters the whole channel buffer +buf+ in place through channel
      # +c+'s highpass (see +:highpass+), returning it.  Real SFloat
      # buffers only (a promoted complex mix passes unfiltered).
      def apply_highpass(buf, c)
        return buf unless @highpass && buf.is_a?(Numo::SFloat)

        @highpass[c].process(buf.inplace!)
        buf.not_inplace!
      end

      # The pan stage (a mono synth panned, or a stereo synth balanced), or
      # nil.
      def make_pan
        return nil unless @output_controls.include?(:pan)

        if @channels > 2
          raise ArgumentError, "The pan control needs a mono or stereo synth (lanes have #{@channels} channels)"
        end

        input = @channels == 1 ? @core_outputs[0] : GraphNode::Channels.new(@core_outputs)
        result = input.pan(@control_notes.pan)
        result.is_a?(GraphNode::Channels) ? result : GraphNode::Channels.new(result.outputs)
      end

      # #sample_individual's work, in Arrays reused by every call (the
      # result, and each lane's Array of channel buffers), for #mix_mono and
      # #mix_channels.
      #
      # A block crossing a point of the synth's measuring grid (SKIP_GRID
      # samples from its first sample, or aligned with a Session's frames;
      # see #align_grid) is read in pieces split there, so every lane is on
      # the grid point when the allocator reads the events after it: lanes
      # become free for new notes by what they measured over whole grid
      # cells, at the same points at any buffer size (see #record_cells;
      # fixes-7, 2026-10-13: measured per buffer, a released lane was freed
      # at a different note at 367/368 than at 800, and the note went to
      # another lane).
      def sample_lanes(count)
        prepare_lanes(early: true) unless @prepared # (read while its patch builds)
        follow_count if @wanted || @left_at || @retired || !@unused.empty?
        @rendered_clock = MB::U.clock_now
        data = sample_lanes_whole(count)
        tap = @output_tap
        tap.write(data) if tap
        data
      end

      # #sample_lanes without the output tap.
      def sample_lanes_whole(count)
        @grid_started = true
        tail = tail_mode?(count)
        return sample_lanes_piece(count) unless @exact_lanes || tail

        g = SKIP_GRID - (@skip_position + @grid_offset) % SKIP_GRID
        return sample_lanes_piece(count) if g >= count

        joined = (@joined_data ||= Array.new(@voice_list.length))
        o = 0
        while o < count
          n = MB::M.min(SKIP_GRID - (@skip_position + @grid_offset) % SKIP_GRID, count - o)
          @piece_offset = o
          data = sample_lanes_piece(n)
          # (resting lanes may play again in a later piece, #wake_lanes)
          return nil if o == 0 && data.nil? && !@resting

          joined.each_index do |idx|
            d = data&.[](idx)
            was = o == 0 ? nil : joined[idx]
            joined[idx] = if d
                            join_piece(idx, d, o, n, count, silent_from: was.nil? ? 0 : entry_length(was))
                          elsif was
                            # (a lane that ended or rests is cut short)
                            entry_length(was) < count ? was : join_end(was, o)
                          end
          end
          break if data.nil? && !@resting
          o += n
        end
        joined.all?(&:nil?) ? nil : joined
      ensure
        @piece_offset = 0
      end

      # Puts lane +idx+'s piece +d+ (a buffer, or an Array of channel
      # buffers, for +n+ samples) at offset +o+ of the lane's joined
      # buffers of +count+ samples (reused), returning the lane's entry (cut
      # short after a short piece: the lane ended).  +silent_from+: where the
      # lane stopped giving anything before this piece, if it did (it rested).
      def join_piece(idx, d, o, n, count, silent_from: count)
        bufs = d.is_a?(Array) ? d : [d]
        store = @voice_list[idx].joined_bufs
        short = false
        out = bufs.each_with_index.map { |b, c|
          t = store[c]
          t = store[c] = b.class.zeros(count) if t.nil? || t.length != count || t.class != b.class
          t[silent_from...o] = 0 if silent_from < o
          t[o...(o + b.length)] = b
          short ||= b.length < n
          t
        }
        entry = d.is_a?(Array) ? out : out[0]
        short ? join_end(entry, o + bufs.map(&:length).max) : entry
      end

      # The length of a lane's entry (a buffer or channel buffers).
      def entry_length(entry)
        entry.is_a?(Array) ? entry.map(&:length).max : entry.length
      end

      # A lane's joined entry +entry+ cut to its first +n+ samples (a lane
      # that ended after the first piece).
      def join_end(entry, n)
        entry.is_a?(Array) ? entry.map { |b| b[0...n] } : entry[0...n]
      end

      # One piece of #sample_lanes (not crossing a grid point).
      def sample_lanes_piece(count)
        any = false
        data = (@lane_data ||= Array.new(@voice_list.length))
        shared = @shared_inputs
        groups = @lane_groups
        wake_lanes(count) if @resting
        begin
          update_skippable if groups&.begin_block(count)
          shared&.begin_block(count)
          # (before any lane: a lane group computes them all at the first)
          @voice_list.each { |voice| voice.container&.run(count) unless voice.skippable || voice.done } if @holding
          idx = 0
          while idx < @voice_list.length
            data[idx] = sample_lane(@voice_list[idx], count)
            any = true unless data[idx].nil?
            idx += 1
          end
        ensure
          shared&.end_block
          groups&.end_block
        end
        @skip_position += count
        @time_frames += count
        keep_followers if @following
        keep_handovers if @handing_over
        record_cells if cells? && (@skip_position + @grid_offset) % SKIP_GRID == 0
        check_end(any ? data : nil, @skip_position - count, @skip_position) if @last_event_frame
        rest_lanes if @last_event_frame

        any ? data : nil
      end

      # True if a voice with node +n+ can't rest (#rest_lanes) and ends with
      # the clip for good: an #and_then waits for its first sound to end, and
      # a node with a long memory and no idle check (a reverb, wavesets) or
      # random numbers it can't catch up (a torn speaker) can't say that it
      # has nothing left to play, and a loop finds its place on the timeline
      # only as the Session starts it.  (A resampler remembers silence.)
      def ends_voice?(n)
        return true if n.is_a?(GraphNode::NodeSequence)

        t = NodeTraits.of(n)
        return true if t.timeline == true && !n.is_a?(Sequence::TempoNode) && !n.is_a?(GraphNode::TimeLimit)

        (t.memory == :long && t.idle_check.nil? && !n.is_a?(GraphNode::Resample)) || t.random == :blocks
      end

      # How many lanes start to rest at one grid point: going through their
      # graphs took 2 ms of one block for 32 voices.
      RESTS_AT_ONCE = 4

      # At a grid point after the stream's last event: lanes with nothing to
      # play stop being read (their output is nil) until the content jumps
      # (#wake_lanes), so the voices a one-shot clip is done with cost
      # nothing while others ring.
      def rest_lanes
        return if @skip_position <= @last_event_frame || (@skip_position + @grid_offset) % SKIP_GRID != 0
        return if @allocator.generation != @tail_generation # (the content jumped in this piece)

        idx = 0
        left = RESTS_AT_ONCE
        while idx < @voice_list.length && left > 0
          voice = @voice_list[idx]
          unless voice.done || voice.resting || !may_rest?(voice)
            left -= 1
            @resting = true
            @rest_generation = @allocator.generation
            voice.resting = @time_frames
            # (its lane groups compute it no more)
            voice.graph.each { |n| n.instance_variable_get(:@plan_kept)&.ended = true }
          end
          idx += 1
        end
      end

      # True if +voice+ has nothing to play until the content jumps: its
      # notes are over, its output stayed quiet for the grid cell before, and
      # no node of it may still sound (NodeTraits).
      def may_rest?(voice)
        return false unless voice.notes.rests? && voice.notes.voice_idle?
        # (one that settled at an offset too, e.g. a shaper's output for
        # silence, unless it holds a note's value for others)
        return false unless voice.skipping || (voice.quiet && (voice.silent_cell? || !endless_lane?(voice)))

        checks = voice.rest_checks ||= NodeTraits.idle_checked(rest_graph(voice)).reject { |n| shared_node?(n) }
        NodeTraits.all_idle?(checks)
      end

      # +voice+'s nodes, with the cables wired since.
      def rest_graph(voice) = rewired(voice) || voice.graph

      # True if several lanes hold node +n+.
      def shared_node?(n)
        @lanes_holding ||= @voice_list.each_with_object(Hash.new(0)) { |voice, count| voice.node_ids.each_key { |id| count[id] += 1 } }
        @lanes_holding[n.__id__] > 1
      end

      # Before a piece of +count+ frames: if the content jumped (a seek, a
      # restart), the resting lanes play again, everything in them that keeps
      # a place moved on over the frames they rested (not their random
      # streams: seconds of noise for every voice in one block).  +count+ nil:
      # they do anyway (their state is about to be copied).
      def wake_lanes(count)
        if count
          @allocator.advance(stream_time + count / @sample_rate.to_r)
          return if @allocator.generation == @rest_generation
        end

        now = stream_time
        shared = {}.compare_by_identity # (node or Tee => its branches)
        @voice_list.each do |voice|
          from = voice.resting
          next if from.nil?

          frames = @time_frames - from
          wake_lane(voice, frames, now, shared) if frames > 0
        end
        shared.each { |n, list| list ? n.catch_up_all(list) : move_followers([n], now) }
        @voice_list.each { |voice| voice.resting = nil }
        @resting = false
      end

      # Moves everything in +voice+ that keeps a place on over the +frames+
      # it rested, to stream time +now+ at most.  What it shares with others
      # goes into +shared+ (#wake_lanes).
      def wake_lane(voice, frames, now, shared)
        rest_graph(voice).each do |n|
          case n
          when Notes::Node
            if n.notes.nil? && shared_node?(n)
              shared[n] = nil
            elsif lane_reads?(voice, n)
              n.pass_over((frames * n.sample_rate / @sample_rate).round, now)
            end
          when Notes::NoteEnvelope
            # (a sub-lane keeps its own: #lane_skipped below)
            n.pass_over((frames * n.sample_rate / @sample_rate).round, now) unless voice.parts.any? { |p| p.pauses?(n) }
          when GraphNode::TimeLimit
            n.pass_over((frames * n.sample_rate / @sample_rate).round) unless shared_node?(n)
          when Sequence::TempoNode
            restart_tempo(n) unless shared_node?(n)
          when GraphNode::Tee::Branch
            (shared[n.owner_tee] ||= []) << n if n.owner_tee.branches.length > 1 && read_elsewhere?(voice, n)
          end
        end
        voice.parts.each { |p| p.lane_skipped(frames) }
        catch_up_lane(voice)
      end

      # Places what tempo node +n+ drives (an LFO in time) on the timeline
      # again, where this piece begins in the Session's span.  (After a seek
      # the Session has done so.)
      def restart_tempo(n)
        span = Thread.current[:mb_sound_span]
        return unless span&.pos && span.per_sample && span.moving

        pos = span.pos + (@piece_offset || 0) * span.per_sample
        n.start_at(pos, origin: pos, launch: n.timeline_launch || pos)
      end

      # At a piece's end: moves the nodes following lanes (#follow_lane)
      # that nothing read in it on to where the synth is.  Those of a
      # sleeping lane follow every CATCH_UP_CHUNK frames, as its random
      # streams do (#catch_up_lane), and as it wakes: every buffer, eight
      # sleeping lanes with three cables cost 2.4% of the buffer's time.
      def keep_followers
        now = nil
        idx = 0
        while idx < @voice_list.length
          voice = @voice_list[idx]
          list = voice.followers
          if list && (!voice.skipping || @time_frames - voice.followed >= NodeTraits::CATCH_UP_CHUNK)
            move_followers(list, now ||= stream_time)
            voice.followed = @time_frames
          end
          idx += 1
        end
      end

      # At a piece's end: moves the branches of #follow_handover to where
      # the synth is, and lets go of those handed over.  After every piece,
      # for sleeping lanes too (there are some only until a plan is
      # rebuilt): what is left behind here can't be told once the next
      # piece has begun, when SharedInputs has read the controllers ahead
      # for all of it.
      def keep_handovers
        now = stream_time
        @voice_list.each do |voice|
          list = voice.handovers
          next if list.nil?

          list.each { |h| h[3] = MB::M.max(h[3], lead_of(h[1], now)) } # (it may not have played as the change came)
          move_handovers(list, now)
          drop_handed_over(list)
          voice.handovers = nil if list.empty?
        end
        @handing_over = @voice_list.any?(&:handovers)
      end

      # How far (seconds) ahead of stream time +now+, the synth's at a
      # piece's end, the furthest of +branches+ is: a part inside
      # `.oversample` runs ahead, for its resampler's filter.  (Inside a
      # piece this can't be told: SharedInputs has read ahead for all of it.)
      def lead_of(branches, now)
        lead = 0
        branches.each do |b|
          next if b.reader.nil?

          src = GraphNode.climb_tee_tree(b)
          lead = MB::M.max(lead, src.cursor - b.lag / src.sample_rate.to_r - now)
        end
        lead
      end

      # (lets go of those in +list+ whose old branches are destroyed)
      def drop_handed_over(list)
        list.reject! { |_, old, _| old.all? { |b| b.reader.nil? } }
      end

      # (reads the branches in +list+, #follow_handover's, that are behind
      # where their part of the lane is at the synth's stream time +time+)
      def move_handovers(list, time)
        list.each do |_, old, new, ahead|
          [old, new].each do |branches|
            branches.each do |b|
              next if b.reader.nil?

              src = GraphNode.climb_tee_tree(b)
              behind = ((time + ahead - src.cursor) * src.sample_rate.to_r).round + b.lag
              b.sample((behind * b.sample_rate / src.sample_rate).round) if behind > 0
            end
          end
        end
      end

      # (moves the nodes in +list+ that are behind stream time +time+ there)
      def move_followers(list, time)
        i = 0
        while i < list.length
          n = list[i]
          behind = time - n.cursor
          n.advance((behind * n.sample_rate.to_r).round) if behind > 0
          i += 1
        end
      end

      # At a grid point: records each lane's level and quiet state over the
      # grid cell just ended (see #measure_lane), and where its stream was
      # (the allocator asks about lanes only for notes it sent before it),
      # for the allocator's idle checks and #quiet_lanes.
      def record_cells
        @voice_list.each do |voice|
          next if voice.done || voice.resting

          swing = voice.cell_fresh ? 0.0 : voice.cell_swing
          voice.cell_fresh = true
          voice.peak = swing
          voice.quiet = voice.notes.voice_idle? && swing <= QUIET
          voice.quiet_pos = voice.lane.source.position
        end
      end

      # One lane's entry of #sample_lanes.
      def sample_lane(voice, count)
        return nil if voice.done || voice.resting
        return sample_skippable_lane(voice, count) if voice.skippable

        outs = voice.outputs
        bufs = voice.bufs
        bufs.clear
        ended = false
        with_piece(voice, @skip_position, count) {
          outs.each do |o|
            buf = o.sample(count)
            if buf.nil?
              ended = true
              break
            end
            bufs << buf
          end
        }
        if ended
          voice.ended!
          return nil
        end

        measure_lane(voice, bufs)
        outs.length == 1 && @channels == 1 ? bufs[0] : bufs
      end

      # #sample_lane for a lane that may be skipped while idle (see
      # #setup_idle_skipping): skipped stretches give zeros, and the graph
      # is read in pieces split where the lane may fall asleep (a grid
      # point ending a silent cell, unless a held note keeps it awake) or
      # wakes (on the exact sample of its event).
      def sample_skippable_lane(voice, count)
        outs = voice.outputs
        pos = @skip_position
        bufs = voice.bufs
        whole = nil
        pieces = false
        o = 0

        while o < count
          if voice.skipping
            wake = wake_offset(voice, o, count)
            stop = wake || count
            if stop > o
              return nil if skip_span(voice, stop - o, offset: o, to_end: wake.nil?) == :ended
              voice.container&.skip(stop - o, !wake.nil?)

              if o == 0 && wake.nil?
                whole = :zeros
              else
                pieces = true
                lane_piece_bufs(voice, outs.length, count).each { |b| b[o...stop] = 0 }
              end
            end
            o = stop
            next if wake.nil?

            voice.skipping = false
            catch_up_lane(voice, o)
            voice.run.reset(pos + o)
          end

          stop = sleep_candidate(voice, pos, o, count)
          piece = stop - o
          got = voice.got
          got.clear
          voice.container&.run(piece, o)
          window = o != 0 || stop != count
          ended = false
          with_piece(voice, pos + o, piece) {
            outs.each do |out|
              buf = window ? sample_window(out, o, piece) : out.sample(count)
              if buf.nil?
                ended = true
                break
              end
              if buf.length < piece
                # A lane's last buffer may be short (e.g. a resonator ringing
                # out after the lane's trigger ended stops where it falls
                # quiet): zeros after it, as for non-skippable lanes; the
                # lane ends at its next read
                padded = buf.class.zeros(piece)
                padded[0...buf.length] = buf
                buf = padded
              end
              raise "Lane #{voice.index} gave #{buf.length} samples, not #{piece}" if buf.length != piece
              got << buf
            end
          }
          if ended
            voice.ended!
            return nil
          end

          track_lane_cells(voice, got, pos + o)

          if window
            pieces = true
            lane_piece_bufs(voice, outs.length, count).each_with_index { |b, c| b[o...stop] = got[c] }
          else
            whole = got
          end
          o = stop
        end

        if pieces
          bufs.replace(voice.piece_bufs)
        elsif whole == :zeros
          # (one reused Array: a new one per skipped lane per buffer was
          # the render thread's top allocation with a voice idle)
          z = @zeros_entry
          z[0] = zeros(count)
          measure_lane(voice, z)
          return zeros(count) if outs.length == 1 && @channels == 1

          # (the lane's own reused Array for several outputs, as below: a
          # new one per sleeping stereo lane per buffer led a SoundFont
          # kit's allocations once voices ended by default, voice-ends-1)
          bufs.clear
          c = 0
          while c < outs.length
            bufs << zeros(count)
            c += 1
          end
          return bufs
        else
          bufs.replace(whole)
        end

        measure_lane(voice, bufs)
        outs.length == 1 && @channels == 1 ? bufs[0] : bufs
      end

      # Samples lane output +out+ for +count+ samples from offset +offset+
      # of the current block (shared controller buffers are handed over
      # from there; see Plan::SharedInputs#window).
      def sample_window(out, offset, count)
        shared = @shared_inputs
        return out.sample(count) unless shared&.active?

        shared.window(offset, count) { out.sample(count) }
      end

      # The reused per-channel buffers of +voice+ for blocks read in
      # pieces (see #sample_skippable_lane).
      def lane_piece_bufs(voice, channels, count)
        list = voice.piece_bufs
        list.clear if list.length != channels || (list[0] && list[0].length != count)
        list << Numo::SFloat.zeros(count) while list.length < channels
        list
      end

      # The end of the piece of the block starting at offset +o+ (of
      # +count+, the synth at sample +pos+ at offset 0) that +voice+
      # renders before it may fall asleep: the first grid point
      # (SKIP_GRID) ending a silent cell if the rest of this one is silent
      # (QuietRun#split_point), or the end of the block.  A lane holding a
      # note with no event for it in the block can't become idle, so it
      # renders the whole block.  Nor can a lane with an envelope that can't
      # land before the grid point (Notes#busy_through?: a SoundFont kit's
      # 100 s release after its one-shot ended) and no event for it before
      # that point, so it renders on to the next grid point (sf2-cost-1:
      # each such lane split every 512-frame block crossing a grid point,
      # ~40% of the kit's time and most of its allocations).
      def sleep_candidate(voice, pos, o, count)
        g = voice.run.split_point(pos, o, count)
        return count if g >= count

        notes = voice.notes
        clock = voice.clock
        if notes.held?
          return count unless voice.lane.pending_before?(clock.next_cursor(count - o))
        elsif notes.busy_through?(g - o) && !voice.lane.pending_before?(clock.next_cursor(g - o))
          g += SKIP_GRID
          return g >= count ? count : g
        end

        g
      end

      # Updates +voice+'s silent cell state (see #setup_idle_skipping)
      # for its channel buffers +bufs+ starting at synth sample +start+,
      # and starts skipping the lane at a grid point ending a silent cell
      # with the lane idle there (only the end of +bufs+, where
      # #sleep_candidate split the block; idle is known there).
      def track_lane_cells(voice, bufs, start)
        run = voice.run
        c = 0
        while c < bufs.length
          b = bufs[c]
          run.track(b, start) unless b.equal?(@zeros)
          c += 1
        end

        stop = start + bufs[0].length
        return unless run.sleep_due?(stop)

        notes = voice.notes
        held = voice.container
        if notes.voice_idle? && NodeTraits.all_idle?(voice.idle_nodes) && (held.nil? || held.idle?)
          voice.skipping = true
          voice.skip_generation = voice.lane.generation
        elsif notes.voice_ended? && NodeTraits.all_idle?(voice.idle_ending) && (held.nil? || held.idle?)
          # (a voice that ends with its volume envelope: its looped samples
          # and modulation envelopes stop here, unheard; piano-cost-1)
          notes.end_voice!
          voice.skipping = true
          voice.skip_generation = voice.lane.generation
        end
      end

      # Sums the lanes into one buffer, with the output gain.
      def mix_mono(count)
        start = @out_position
        return nil if @end_frame && start >= @end_frame

        @out_position += count
        data = sample_lanes(count)
        @buf = Numo::SFloat.zeros(count) if @buf.nil? || @buf.length != count
        fallback_end(start) if data.nil?
        n = @end_frame ? MB::M.min(@end_frame - start, count) : count
        return n == 0 ? nil : apply_highpass(@buf.fill(0), 0)[0...n] if data.nil?

        out = apply_gain(sum_into(@buf, data), count)
        out = apply_highpass(out, 0) if out
        out = fade_before([out], count)[0] if out && @before
        n < count && out ? out[0...n] : out
      end

      # Sums each channel of the lanes (narrower lanes repeat across
      # channels), with the output gain.  Returns :ended once every lane has
      # ended.
      #
      # Frames alternate between two sets of channel buffers: sampling one
      # output starts the next frame of every channel, so with one set a
      # channel's last buffer changed while a Tee was still sharing it (the
      # shared-buffer check caught a stereo synth used twice, patches-1;
      # 2026-10-13).
      def mix_channels(count)
        start = @out_position
        return :ended if @end_frame && start >= @end_frame

        @out_position += count
        data = sample_lanes(count)
        fallback_end(start) if data.nil?
        @channel_set = @channel_set == 0 ? 1 : 0
        @channel_bufs ||= [nil, nil]
        bufs = @channel_bufs[@channel_set]
        bufs = @channel_bufs[@channel_set] = Array.new(@channels) { Numo::SFloat.zeros(count) } if bufs.nil? || bufs[0].length != count
        n = @end_frame ? MB::M.min(@end_frame - start, count) : count
        if data.nil?
          return :ended if n == 0
          return bufs.each_with_index.map { |b, c| apply_highpass(b.fill(0), c)[0...n] }
        end

        gain = gain_data(count)
        return :ended if @gain && gain.nil?

        all = Array.new(@channels) { |c|
          out = sum_into(bufs[c], data, c)
          bufs[c] = out if out.length == count && !out.equal?(bufs[c]) # a promoted (e.g. complex) buffer
          out = gain ? scale(out, gain) : out
          out = apply_highpass(out, c)
          n < count ? out[0...n] : out
        }
        @before ? fade_before(all, count) : all
      end

      # Fades from the synth of #hand_over to this one's channels +bufs+, a
      # block of +count+ (its last block here is read whole, unlike a player's
      # that stops: nothing reads it after).
      def fade_before(bufs, count)
        old = Array.new(@channels) { |c| @before.sample_channel(count, c) }
        from = @before_at
        n = MB::M.min(@before_length - from, count)
        ramp = Numo::SFloat.new(n).seq(from + 1) / (@before_length + 1)
        out = bufs.each_with_index.map { |b, c|
          m = MB::M.min(n, b.length)
          next b if m <= 0
          b = b.dup
          b[0...m] = b[0...m] * ramp[0...m]
          o = old[c]
          k = o ? MB::M.min(m, o.length) : 0
          o = o.real if k > 0 && (o.is_a?(Numo::SComplex) || o.is_a?(Numo::DComplex)) && !b.is_a?(o.class) # (a real synth's buffer stays real)
          b[0...k] = b[0...k] + o[0...k] * (1 - ramp[0...k]) if k > 0
          b
        }
        @before_at += count
        @before = nil if @before_at >= @before_length
        out
      end

      # Where the synth ends once every lane has ended (nil from #sample_lanes)
      # before #check_end decided it, from frame +start+ of its output: the
      # first grid point a cell after the lanes' last loud sample (as
      # #check_end would have found), and after the stream's last event,
      # plus the +:tail+.
      def fallback_end(start)
        @end_frame ||= grid_end([@end_quiet.ends_at, (@last_event_frame || 0) + 1, start].max)
      end

      # The first point of the measuring grid (SKIP_GRID, aligned like
      # #align_grid's) at or after synth frame +frame+ plus the +:tail+.
      def grid_end(frame)
        target = frame + (@tail * @sample_rate).round + @grid_offset
        (target + SKIP_GRID - 1) / SKIP_GRID * SKIP_GRID - @grid_offset
      end

      # True if the buffer of +count+ from the synth's current frame
      # reaches past the stream's last event (the synth may end inside it:
      # #sample_lanes then splits it at grid points, and #check_end looks
      # at each), working out the synth frame where that event lands
      # (+@last_event_frame+) the first time.  A seek or restart (a new
      # stream generation) starts over.  So does a stream that goes on after
      # all (the keys come to a track whose one-shot clip is over).
      def tail_mode?(count)
        gen = @allocator.generation
        if gen != @tail_generation
          @tail_generation = gen
          @last_event_frame = nil
          @end_quiet.reset(0)
          @end_frame = nil if @end_frame && @out_position - count < @end_frame
        end
        last = @allocator.music_end
        if @last_event_frame
          return true unless last.nil?

          # (the clip is over and rings, and the track got the keys: the
          # voices that rest play again)
          wake_lanes(nil) if @resting
          @last_event_frame = nil
          @end_quiet.reset(0)
          @end_frame = nil if @end_frame && @out_position - count < @end_frame
        end
        return false if last.nil?

        t0 = @allocator.read_to
        rate = @sample_rate.to_r
        return false unless last < t0 + Rational(count) / rate

        @last_event_frame = @skip_position + MB::M.max(((last - t0) * rate).floor, 0)
        @voice_list.each { |voice| voice.cell_fresh = true } unless @exact_lanes # (see #cells?)
        true
      end

      # True if lanes are measured over grid cells (see #measure_lane): with
      # #exact_lanes?, or in #tail_mode? (fixes-13), where blocks are split
      # at grid points and a lane's Notes ends it only after a quiet cell
      # (measured per piece, the short pieces of the split looked quiet:
      # a resonant filter inside a lane was cut at -66 dB).
      def cells?
        @exact_lanes || !@last_event_frame.nil?
      end

      # After a piece of #sample_lanes in #tail_mode? (+data+, the lanes'
      # entries) from synth frame +from+ to +pos+: moves the lanes' quiet
      # run (above QUIET is loud) past their last loud sample, and at a grid point after the stream's last
      # event decides the synth's end (#end_frame) if every lane that
      # hasn't ended is idle there (Notes#voice_idle?: its notes released
      # and its envelopes idle, exactly at the point, since blocks are
      # split there) and has been quiet for the whole grid cell before it:
      # where a run of 800-sample buffers ended it before (its lanes ended
      # on the first buffer start after a quiet buffer with idle envelopes),
      # now at any buffer size (fixes-13, 2026-10-14).  Lanes still ring
      # out inside themselves as before (their Notes end by their quiet
      # checks, at buffer starts, below -90 dB).
      def check_end(data, from, pos)
        data&.each do |d|
          next if d.nil?

          (d.is_a?(Array) ? d : [d]).each do |b|
            @end_quiet.track(b, from) unless b.empty?
          end
        end

        return if @end_frame || pos <= @last_event_frame || (pos + @grid_offset) % SKIP_GRID != 0
        return if @allocator.generation != @tail_generation # (the content jumped in this piece)
        return unless @end_quiet.complete_at?(pos)
        return unless @voice_list.all? { |voice| voice.done || voice.resting || voice.notes.voice_idle? }

        @end_frame = grid_end(pos)
      end

      # True if +voice+'s graph never ends: it holds a note's velocity or
      # number on, say, which another graph may follow (GraphNode::RingHint).
      def endless_lane?(voice)
        return voice.endless unless voice.endless.nil?

        held = {}.compare_by_identity
        voice.graph.each { |n| held[n] = true if n.is_a?(Notes::Node) && !n.ends_graph? }
        voice.endless = voice.outputs.any? { |o| GraphNode::RingHint.endless?(o, held) }
      end

      # The frame of the synth's output where it ends (see #check_end), or
      # nil until it is known.  The synth returns silence after its lanes
      # up to it, a short buffer there, then nil, so it ends on the same
      # sample at any buffer size, where 800-sample buffers (from its first
      # sample, or a Session's) ended it before (fixes-13, 2026-10-14: it
      # ended at the first buffer start after its lanes had ended, so a
      # filter after it was cut -52 to -98 dB down, up to 800 samples
      # earlier or 1031 later).
      def end_frame
        @end_frame
      end

      # Adds the lane buffers of +data+ (from #sample_lanes; nil for ended
      # lanes, or with a +channel+, each lane's Array of channel buffers,
      # narrower lanes repeating) into +out+ (zeroed first).  Shorter
      # buffers add to the start.  Returns +out+, or a new buffer if a lane
      # promoted the type (e.g. complex).  Full buffers of out's type take
      # MB::Sound::Kernels.mix (the same additions, no allocations).
      def sum_into(out, data, channel = nil)
        pairs = (@sum_pairs ||= [])
        pool = (@sum_pool ||= [])
        n = 0
        fast = true
        data.each do |d|
          next if d.nil?
          d = d[channel % d.length] if channel
          next if d.equal?(@zeros) # a skipped lane
          unless d.class == out.class && d.length == out.length
            fast = false
            break
          end
          pair = (pool[n] ||= [nil, 1])
          pair[0] = d
          pairs[n] = pair
          n += 1
        end
        if fast
          pairs.pop while pairs.length > n
          return out if MB::Sound::Kernels.mix(out, 0, pairs)
        end

        BufferHelper.zero(out)
        data.each do |d|
          next if d.nil?
          d = d[channel % d.length] if channel
          next if d.equal?(@zeros) # a skipped lane
          n = MB::M.min(d.length, out.length)
          if (d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)) && !out.is_a?(Numo::SComplex)
            out = Numo::SComplex.cast(out)
          end
          if n == out.length
            out.inplace + d
          else
            target = out[0...n]
            target.inplace + d[0...n]
          end
        end
        out
      end

      # The volume/expression gain for the buffer, or nil without those
      # controls.
      def gain_data(count)
        @gain&.sample(count)
      end

      # Multiplies +out+ by the GM gain curve: the control product squared.
      def apply_gain(out, count)
        return out unless @gain

        g = gain_data(count)
        return nil if g.nil?

        scale(out, g)
      end

      def scale(out, gain)
        n = MB::M.min(out.length, gain.length)
        view = n == out.length ? out : out[0...n]
        g = n == gain.length ? gain : gain[0...n]
        view.inplace * g
        view.inplace * g
        out
      end
    end
  end
end

require_relative 'synth/voice'
require_relative 'synth/growth'
MB::Sound::Synth.include(MB::Sound::Synth::Growth)
