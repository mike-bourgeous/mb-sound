require 'monitor'

require_relative 'launch_point'
require_relative 'gc_quiet'
require_relative 'gc_tidy'

require_relative 'session/journal'
require_relative 'session/context'
require_relative 'session/names'
require_relative 'session/changes'
require_relative 'session/fades'
require_relative 'session/undo' # (before the modules registering undo subjects)
require_relative 'session/strip'
require_relative 'session/bad_numbers'
require_relative 'session/holds'
require_relative 'session/holdings'
require_relative 'session/faders'
require_relative 'session/handover'
require_relative 'session/master'
require_relative 'session/master_rack'
require_relative 'session/tails'
require_relative 'session/markers'
require_relative 'session/seeks'
require_relative 'session/clip_swaps'
require_relative 'session/scheduler'
require_relative 'session/later_lines'
require_relative 'session/line_builds'
require_relative 'session/cancels'
require_relative 'session/gain_changes'
require_relative 'session/graph_view'
require_relative 'session/knobs'
require_relative 'session/knob_walk'
require_relative 'session/sounds'
require_relative 'session/lookup'
require_relative 'session/containers'
require_relative 'session/chain_sounds'
require_relative 'session/routes'
require_relative 'session/voice_lanes'
require_relative 'session/shared_lane'
require_relative 'session/old_names'
require_relative 'session/player_words'
require_relative 'session/old_paths'
require_relative 'session/copies'
require_relative 'session/container_run'
require_relative 'session/container_fused'
require_relative 'session/container_printer'
require_relative 'session/container_curves'
require_relative 'session/wire_text'
require_relative 'session/cable_rows'
require_relative 'session/sound_edits'
require_relative 'session/versions'
require_relative 'session/clocks'
require_relative 'session/gestures'
require_relative 'session/decisions'
require_relative 'session/key_changes'
require_relative 'session/tempo_changes'
require_relative 'session/midi_in'
require_relative 'session/track_keys'
require_relative 'session/controller_layer'
require_relative 'session/per_session'
require_relative 'session/device_wires'
require_relative 'session/audio_recording'
require_relative 'session/stems'
require_relative 'session/cue'
require_relative 'session/monitor_trim'
require_relative 'session/pause_fade'
require_relative 'session/opening'
require_relative 'session/reconnect'
require_relative 'session/output_swap'
require_relative 'session/transport_pause'
require_relative 'session/safety_limiter'
require_relative 'session/aside'
require_relative 'session/rows'
require_relative 'session/links'
require_relative 'session/snaps'
require_relative 'session/silent_run'
require_relative 'session/bus_removal'
require_relative 'session/wire_order'
require_relative 'session/buses'
require_relative 'session/racks'
require_relative 'session/slots'
require_relative 'session/ui_feed'
require_relative 'session/audio_stats'
require_relative 'session/track_scope'
require_relative 'session/warming'
require_relative 'session/carry'
require_relative 'session/set_clear'
require_relative 'session/midi_outs'

module MB
  module Sound
    # Plays any number of graphs at once through one output, rendering them
    # all in a single loop so they stay sample-locked to one shared
    # Sequence::Transport timeline.  Used by PlaybackMethods#bg (in a
    # background thread) and PlaybackMethods#render (as fast as possible, to
    # a file).
    #
    # Graphs added while others are playing start on the next bar by default
    # (see #add).  Looping clips play in phase with the timeline, so a clip
    # shared by several graphs plays the same notes in each, whenever they
    # started.  The timeline only advances while something is playing, so it
    # pauses when the last graph stops (see Sequence::Transport#seek), except
    # in offline renders waiting for scheduled blocks (see #advance_idle=).
    #
    # Each graph plays under a name: a Symbol given to #add, or the lowest
    # unused Integer.  Adding a graph under a name that is already playing
    # replaces the old graph, switching over exactly at the new graph's start
    # time, so re-running the same line swaps in a new version in sync.
    #
    # Graphs with Symbol names are kept after they are stopped (see #remove),
    # so they can be brought back unchanged with #resume, e.g. to fade a
    # track out and back in.
    #
    # Blocks can be scheduled to run at a time on the timeline (see
    # #schedule and ScheduleMethods).  They run a little ahead of time on a
    # scheduler thread, and the #bg, #stop, #resume, and #bpm calls inside
    # them take effect exactly at the scheduled time.
    #
    # An error in one graph removes that graph and prints the error; other
    # graphs keep playing.
    #
    # The mix of every graph can run through master effects (see #master)
    # before it reaches the output.  The clips a graph plays can be changed
    # without replacing the graph (see #swap).
    class Session
      include Changes
      include Fades
      include Strip
      include Holds
      include Faders
      include Undo
      include Master
      include Tails
      include BadNumbers
      include ClipSwaps
      include Seeks
      include LaterLines
      include LineBuilds
      include Cancels
      include GainChanges
      include GraphView
      include Knobs
      include KnobWalk
      include Sounds
      include Lookup
      include Containers
      include ChainSounds
      include SoundEdits
      include Versions
      include Clocks
      include Gestures
      include Decisions
      include KeyChanges
      include TempoChanges
      include MidiIn
      include TrackKeys
      include ControllerLayer
      include MidiOuts
      include AudioRecording
      include Stems
      include MonitorTrim
      include PauseFade
      include Opening
      include Reconnect
      include OutputSwap
      include TransportPause
      include SafetyLimiter
      include UIFeed
      include AudioStatsHooks
      include TrackScope::Watching
      include Warming
      include Rows
      include Links
      include Snaps
      include SilentRun
      include BusRemoval
      include WireOrder
      include Buses # (strip rules and steps, undo subjects: registered, so include order doesn't matter)
      include Cue
      include Aside
      include SetClear
      include Slots

      # A graph being played by the session.  +serial+ is unique; +name+ is
      # shared by a graph and the graph replacing it until the switch.
      #
      # +gain+ is the current fade level (0..1) while +ramp+ (a Fades::Ramp)
      # is nil; +ramp+ is a fade in progress.  +fade_in+ and +fade_out+ are
      # fade lengths in bars, +fade_in+ only until the player's first frame,
      # where it becomes the +ramp+; a player with a +stop_at+ time and a
      # +fade_out+ fades out from +stop_at+ (+fading_out+ once it has
      # begun) instead of stopping there.  +swap+ (a Fades::Ramp, +swap_in+ its
      # length until the first frame) is the short crossfade in from the graph
      # it took the place of, over that fade, which goes on from graph to
      # graph; +entry+ is the serial of the player whose start began the fade.
      # +keep+ is true if the player
      # should be kept for #resume once it stops.  +start+ becomes the start
      # of the sample the player starts on; +launch+ stays the exact launch
      # time (see Sequence::TimelineNode#start_at).
      #
      # +strip_level+ and +strip_ramp+ are the mute/solo level (see Strip);
      # +asleep+ is true while a muted player isn't being rendered;
      # +asleep_reads+ caches what it still reads (see Strip#asleep_reads);
      # +read_to+ is the session frame its graph has been read up to (see
      # Strip#read_kept_graphs).
      #
      # +ring+ is a Tails::Ring while the player rings out after a stop
      # (see Tails).
      #
      # +cpu+ is the seconds its graph took since the terminal UI's feed
      # last read it (only counted while a feed is attached; see UIFeed).
      Player = Struct.new(
        :serial, :name, :input, :description, :start, :launch, :stop_at, :timeline_nodes,
        :started, :slow_warned, :loads, :gain, :ramp, :fade_in, :fade_out, :fading_out, :swap, :swap_in, :entry, :keep,
        :strip_level, :strip_ramp, :asleep, :ring, :asleep_reads, :read_to, :cpu, :cue, :waited,
        :level_buf, # ([value, frozen SFloat] of a steady level; Faders#fader_levels)
        :pan_gains, # ([value, [left, right]] of a steady pan; Faders#pan_gains)
        :pan_ramps, # (the reused per-side post-fader products and their caches; Faders#pan_ramps)
        :carried, # ([start, launch] of the player a carrying rebuild replaced, and the transport's seek generation where it landed; see #render_player)
        :handed, # (true for a player whose state a carrying rebuild took: it stops on the swap frame; see #remove_now)
        :clip, # (the clip a track's patch was built for, or nil; see #built_clip)
        :container, # (the sound a track's graph was built with, whose knobs it reads; nil for others; see Sounds)
        :ends_after, # (nodes whose ending starts its quiet ring-out; Tails#end_after)
        :ends_tail, # (that ring-out's cap in seconds, nil for Master::MAX_TAIL_SECONDS; Tails#end_after)
        :ends_quiet, # (what a play listens for before it ends: PlaybackEnd::Quiet; Tails#end_after)
        :pause_level, :pause_ramp, # (the strip's pause level and its Fades::Ramp while the transport pauses; nil for 1; TransportPause)
        :pause_whole, # (true while it holds as a whole: not rendered once faded; TransportPause)
        :bad_warned, # (true once its bad numbers were reported; BadNumbers)
        :trim, # (a gain below 1 while it is compared with a quieter version of its sound, or nil; Versions)
        :aside, # (one of Aside::ASIDES for a `play` beside the mix, nil for a player of the mix; Aside)
        keyword_init: true
      ) do
        # True unless this player is being replaced or stopped.
        def current?
          stop_at.nil?
        end

        # True if this player has played a frame, or is a carrying
        # rebuild's player (#add_now), which goes on as the one it replaced
        # from the swap frame: decisions about what the listener heard of a
        # name (whether a stop fades it, a replacement spills it, a level
        # glides) read this, never +started+ alone, so an event landing on
        # the swap frame, before the carried player's first sample, does
        # what it would have done to the replaced player (fix-fuzz-1107,
        # SessionFuzz seed 327738: a level landing with a rebuild cut
        # instead of gliding).  +started+ stays for the render mechanics
        # (starting timeline nodes, catching a graph's reads up), where the
        # carried graph really hasn't played; carry_spec.rb's STARTED_READS lists
        # those reads.
        def heard?
          !!(started || carried)
        end
      end

      # Launch point alignments for +:on+ (see LaunchPoint).
      LAUNCH_POINTS = LaunchPoint::ALIGNMENTS

      # The longest :clip launch wait, in bars, before falling back to :bar.
      MAX_CLIP_LAUNCH_BARS = 8

      # Default fade lengths in bars for the session used by
      # PlaybackMethods#bg (see #fade_in and #fade_out).
      DEFAULT_FADE_IN = 1/2r
      DEFAULT_FADE_OUT = 4

      class << self
        # Whether realtime Sessions warn about players and master chains that
        # take most of their buffer time (#check_speed, #check_master_speed).
        # On by default; MB_SOUND_SPEED_WARNINGS=0 turns it off, which the
        # specs do (the warning depends on machine load, so a busy machine
        # would make unrelated script specs print it).
        attr_accessor :speed_warnings
      end
      self.speed_warnings = ENV['MB_SOUND_SPEED_WARNINGS'] != '0'

      # The session used by PlaybackMethods#bg, created when first needed,
      # with DEFAULT_FADE_IN and DEFAULT_FADE_OUT.
      def self.default
        if @default&.closed?
          @default = nil
          @output_chosen = false
        end
        @default ||= new(fade_in: DEFAULT_FADE_IN, fade_out: DEFAULT_FADE_OUT)
      end

      # The track names of the default session the last .use_output closed
      # (an output that couldn't change in place started a new session
      # without the old one's tracks, knobs, and scenes), so a command
      # naming one of them can say where it went (PlaybackMethods#bg;
      # beat-halftime-1).  Empty if none.
      def self.left_behind
        @left_behind || []
      end

      # What the last .use_output dropped with the default session it
      # closed, as #held_parts with names ("1 track (:piano)", "2 knobs"),
      # so PlaybackMethods#latency and #use_output can say so (arm-low-1).
      # Empty if it dropped nothing (or there was none).
      def self.dropped
        @dropped || []
      end

      # True if the default session's output was chosen by the user (given
      # to .use_output with +chosen: true+, e.g. through
      # PlaybackMethods#use_output or #latency), rather than opened
      # automatically.  Live MIDI's automatic switch to the :low latency
      # profile leaves a chosen output alone (see
      # PlaybackMethods#live_midi_latency).
      def self.output_chosen?
        !!@output_chosen && !@default.nil? && !@default.closed?
      end

      # Gives the default session (see .default) +output+ (any object with
      # the output interface, e.g. an FFMPEGOutput streaming to a URL;
      # closed with the session), or nil to open the usual output from
      # MB::Sound.output when next needed.  The output changes in place
      # (Session#replace_output; ux-friction-10, the maintainer's pick
      # "Swap output in place"): the set, the players, and scheduled blocks
      # stay, and the sound card's audio fades out and in over a few
      # milliseconds.  See PlaybackMethods#use_output.  Pass +chosen:
      # false+ when the output wasn't the user's choice (see
      # .output_chosen?).
      #
      # When the output can't change in place (Session#output_swap_refusal:
      # another channel count or sample rate; .swap_refusal keeps the
      # reason), the default session is replaced by a new one, as before:
      # refused while players play or wait to start (#sounding_names), naming
      # them, what else the new session would not keep, and +hint+ (the
      # command's way to keep it, from PlaybackMethods#switch_output;
      # ux-friction-9); players a stop is fading or ringing out end with the
      # old session.
      def self.use_output(output, chosen: true, hint: nil)
        @dropped = [].freeze
        @swap_refusal = nil
        if @default && !@default.closed?
          reason = @default.replace_output(output)
          if reason.nil?
            @output_chosen = !output.nil? && chosen
            return
          end
          @swap_refusal = reason

          busy = @default.sounding_names
          unless busy.empty?
            held = @default.held_parts(names: true)
            held.reject! { |p| p.match?(/\A\d+ players? /) || p == 'a queued start' }
            set = held.empty? ? '' : "; the new session starts without the set too (#{SetClear.join_parts(held)})"
            raise ArgumentError, "The output can't change in place (#{reason}), so a new session would start: " \
                                 "#{busy_output_message(busy)}#{set}#{"; #{hint}" if hint}"
          end
          @left_behind = @default.arrangement.tracks.keys.freeze
          @dropped = @default.held_parts(names: true).freeze
          DeviceWires.hand_over(@default)
          opening = @default.opening?
          @default.close
        end

        @output_chosen = !output.nil? && chosen
        @default = output && new(output: output, fade_in: DEFAULT_FADE_IN, fade_out: DEFAULT_FADE_OUT)
        @default&.begin_opening if opening # (a song file's opening lines go on: Opening)
        @default
      end

      # Why the last .use_output couldn't change the output in place and
      # started a new session (Session#output_swap_refusal), or nil.
      def self.swap_refusal
        @swap_refusal
      end

      # The refusal of .use_output while players named +busy+ (see
      # #sounding_names) play or wait to start: who, and the commands that
      # stop them at once.
      def self.busy_output_message(busy)
        shown = busy.first(SetClear::NAMES_SHOWN)
        list = shown.map(&:inspect).join(', ')
        list += ", and #{busy.length - shown.length} more" if busy.length > shown.length
        them = busy.length == 1 ? 'it' : 'them'
        stop = busy.length == shown.length && busy.all?(Symbol) ? "stop #{list}, fade: 0" : 'stop :all, fade: 0'
        "Stop the background players first: #{list} #{busy.length == 1 ? 'is' : 'are'} playing (#{stop} stops #{them} at once; " \
          'panic stops everything; players still fading out after a stop end with the old session)'
      end

      # The session that commands like PlaybackMethods#bg use in the current
      # thread: the context's session (see .with_context), or the default
      # session.
      def self.current
        context&.session || default
      end

      # The session #current would return, without creating the default
      # session: nil if there is none (or it is closed).
      def self.existing
        context&.session || (@default unless @default&.closed?)
      end

      # Adds a change to the undoable command running on this thread, if
      # any (see Undo#command).  Called by Changes#change.
      def self.note_command_change(session, change)
        group = context&.command
        group.changes << change if group && group.session.equal?(session)
      end

      # The Sequence::Transport whose timeline this session advances.
      attr_reader :transport

      # The Tuning for notes played in this session (MB::Sound.tuning).
      attr_reader :tuning

      # Frames this Session has rendered (it grows by a buffer when the
      # render thread finishes one; others may read it without a lock: the
      # sound-design screen's previews start their heavier steps right
      # after a buffer, UI::PatchRender).
      def frames_rendered = @frame

      # The default master bus gain (-10 dB), leaving headroom for mixes of
      # full-scale oscillators.
      DEFAULT_MASTER_GAIN = 10 ** (-10 / 20.0)

      # The linear gain applied to the whole mix: before the master effects
      # by default (pre-chain, so a limiter's ceiling holds whatever the
      # gain), or after them with #master_gain_post (the placement before
      # 2026-10-13), and before the output and taps either way.  Without
      # master effects the two are the same.  See PlaybackMethods#master_gain.
      attr_reader :master_gain

      # Sets the master bus gain (linear; e.g. `-6.db`).
      def master_gain=(gain)
        raise ArgumentError, "Master gain must be a Numeric (got #{gain.inspect})" unless gain.is_a?(Numeric)
        @master_gain = gain.to_f
      end

      # True if the master gain applies after the master effects (post, like
      # a DAW's post-fader inserts switched off: the chain hears the mix at
      # unity, and the gain scales its output, so a limiter's ceiling moves
      # with it), false (the default) for before them (see #master_gain).
      def master_gain_post?
        @master_gain_post
      end

      # Sets where the master gain applies (see #master_gain_post?).
      def master_gain_post=(post)
        raise ArgumentError, "master_gain_post must be true or false (got #{post.inspect})" unless post == true || post == false
        @master_gain_post = post
      end

      # The number of output channels.  Mono graphs play on every channel.
      attr_reader :channels

      # The most channels any graph #add played had (0 before the first),
      # read before a stereo graph mixes down into a mono mix: how wide
      # what this Session played was (a default #bounce keeps that many
      # channels; SamplerMethods#bounce).
      attr_reader :widest_graph

      # A graph has more channels than stereo and the mix (see
      # #wide_graph_message).
      class WideGraph < ArgumentError; end

      # True for a graph of +count+ channels this Session refuses: wider
      # than the mix and than stereo.  Mono and stereo convert (the
      # maintainer, 2026-12-13: "Stereo and mono should be handled
      # differently and upconvert automatically in most cases"): a mono
      # graph plays on every channel, a stereo one into a mono mix mixes
      # down ((L + R) / 2, Channels#mono; #add).
      def wide_graph?(count)
        count > @channels && count > 2
      end

      # The message for a graph of +count+ channels (#wide_graph?) given
      # to a mix of #channels channels (+what+ names it: a player, "track
      # :pad").  The mix (and every bus and CUE) reads channel c of a
      # graph for mix channel c, so the channels past the mix's were never
      # heard; the maintainer (fx-recipes-1, 2026-12-13): "Live error,
      # until we have multichannel well defined" (take-channel-counts-1
      # found a track playing 12 channels into stereo, half of its sound
      # silent).  +graph+ says what has them ("its patch builds").
      def wide_graph_message(what, count, graph: 'the graph has')
        "#{what ? "#{what}: #{graph}" : graph.capitalize} #{count} channels, more than stereo, and the mix #{@channels}, so only the first #{@channels} would be heard " \
          "(mono and stereo convert; wider graphs wait for multichannel output); fit it to the mix first: .mono (a mixdown), .mono.stereo, " \
          "or .matrix(rows) (#{@channels} row#{'s' unless @channels == 1} of #{count} gains)"
      end

      # True if errors in what plays are raised (specs, offline renders)
      # rather than reported (+raise_errors:+).
      def raise_errors? = @raise_errors

      # Creates a session.  If +:output+ is nil, a new (unshared) output from
      # MB::Sound.output is opened when the first graph is added.
      #
      # +:realtime+ - If true, #add starts a background thread that renders
      #               continuously (writing silence while idle to keep the
      #               output fed).  If false, call #process_buffer yourself.
      # +:raise_errors+ - If true, errors in graphs are raised from
      #                   #process_buffer instead of printed.
      # +:fade_in+, +:fade_out+ - Default fade lengths in bars (see #fade_in
      #                           and #fade_out).
      # +:monitor+ - If true, the output hears the monitor trim (see
      #              MonitorTrim; by default when +:realtime+).
      # +:safety_limiter+ - If true, the output goes through a transparent
      #                     -1 dBFS limiter while no master chain is set
      #                     (see SafetyLimiter; by default when +:realtime+).
      def initialize(output: nil, transport: Sequence.transport, tuning: Tuning.default, master_gain: DEFAULT_MASTER_GAIN, master_gain_post: false, channels: 2, buffer_size: nil, realtime: true, raise_errors: false, fade_in: nil, fade_out: nil, monitor: nil, cue_output: nil, safety_limiter: nil)
        @transport = transport

        @span_mix_bufs = nil # (see #span_mix)
        @reuse_mix = false # (see #process_buffer)
        @tail_range = nil # (see Tails#abs_peak)
        @tempo_reader = @tempo_cell_key = nil # (see TempoChanges)
        @taps_copy = nil # (see #call_taps)
        @master_copy = nil # (see Master#process_master)
        @bus_chain_copies = {}.compare_by_identity # (see Buses#run_bus_chains)
        @bus_shared_copies = {}.compare_by_identity # (see Buses#bus_read_shared)
        @routed_buses = [] # (see Buses#render_routed)
        @send_rows = {}.compare_by_identity # (see Buses#send_rows)
        @only_keys = {} # (see Buses#bus_signal)
        @chain_results = nil # (see Master#master_chain_output)
        @chain_data = {}.compare_by_identity
        @master_out_bufs = nil # (see Master#process_master)
        @tuning = tuning
        self.master_gain = master_gain
        self.master_gain_post = master_gain_post
        self.fade_in = fade_in
        self.fade_out = fade_out
        @replace_declick = nil
        @output = output
        @channels = channels
        @buffer_size = buffer_size
        @realtime = realtime
        @advance_idle = false
        @drop_over = nil # (see Seeks#skip_over_parts)
        @raise_errors = raise_errors
        @paused = false
        @render_error = nil # (see #render_error)
        init_pause_fade
        init_opening
        init_lines
        init_reconnect
        init_output_swap
        init_transport_pause

        @players = {}
        @stopped = {}
        @let_go = {} # (name => the LetGo that took it out; see #let_go)
        @questions_names = nil # (#questions_names?)
        @one_synth = @hands_win = nil # (Arrangement::OneSynth)
        @failed_players = {} # (name => the error a player of that name stopped with; see #player_failed)
        @planning_carry = nil # (the name whose carry #add is planning: #carry_waits?)
        @last_carry = nil # (the last swap's Carry::Plan; see #last_carry)
        @spills = 0 # (see #spills)
        @taps = []
        @heard_taps = nil # (see #add_tap)
        @audio_stats = nil # (per-second levels; AudioStats)
        @track_scope = nil # (one player's last samples, for a plot; TrackScope)
        @master_chains = []
        @order = []
        @next_serial = 0
        @mutex = Mutex.new
        @thread = nil
        @closed = false
        @file_readers = ObjectSpace::WeakMap.new # (process-backed inputs its graphs read; see #close_file_readers)
        @side_data = {} # (see #side_data)
        @plan_deferral = nil # (see #plan_deferral)
        @plan_rebuilds = nil # (see #plan_rebuilds)
        @generation = @transport.generation
        @seek_landed = false # (see #land_seek)
        @held = @placed = @running = @running_version = nil # (what `wire` lines hold: Container::Run)
        init_wire_order
        @knob_frame = nil
        @scheduler = Scheduler.new(self, realtime: realtime, raise_errors: raise_errors)

        init_changes
        init_strip
        init_holds
        init_faders
        init_undo
        init_knobs
        init_containers
        init_sounds
        init_clocks
        init_gestures
        init_decisions
        init_key_changes
        init_midi_in
        init_track_keys
        init_controller_layer
        init_audio_recording
        init_monitor(monitor.nil? ? realtime : monitor)
        init_safety_limiter(safety_limiter.nil? ? realtime : safety_limiter)
        init_buses
        init_cue(cue_output)
        init_aside
        init_warming
        init_slots
        @names = Names.new(self)
        @metadata = Meta::Store.new
        @racks = Racks.new(self)
        @arrangement = nil

        # Set later, in varying orders (here so every Session has one
        # instance variable layout; see GraphNode::IvarPreset)
        @exact_lanes = nil
        @input_lock = nil
        @ring = nil
        @drive_mode = nil
        @old_strikes = false
        @reverb_makeup = true
        @echo_dry = nil
        @old_points = false
        @old_blocks = false
        @stems = nil
        @master_block = nil
        @master_preset = nil
        @mastering_override = nil
        @mastering_trim = nil
        @mastering_tilt = nil
        @mastering_capture = nil
        @widest_graph = 0
        @master_playing = nil
        @markers = nil
        @epoch = nil
        @replay_epoch = nil
        @span_players = nil
        @source_readers = nil # (#source_shared?)
        @span_graphs = nil
        # The span being rendered, for taps that stamp what they see (see
        # Session.span; MIDI::Stream#spy)
        @span = Span.new(self, 0, 0r, 0r, false, 48000, 0)
        @player_frame = nil
        @write_frame = 0 # (see MidiOuts)
        @midi_outs = nil # (MidiOuts: OutNodes holding notes)
        @reading_player = nil # (MidiOuts: the player being read)
        @midi_export = nil # (see #midi_export)
        @sound_end_frame = 0 # (see #sound_end_frame)
        @schedule_ran_kept = nil # (see #schedule_ran_frame)
        @ran_frame = nil # (see #note_schedule_ran_frame)
        @ran_frame_pos = nil
        @span_end_pos = nil # (see #keep_schedule_ran_frame)
        @asleep_ids = nil # (unused since dropouts-2; see Strip#span_graphs)
        @span_graph_scratch = nil
        @kept_scratch = nil # (see Strip#read_kept_graphs)
        @span_player_list = nil # (see #render_span)
        @span_step = nil # (see #span_step)
        @bus_zero_seg = nil # (see Buses#run_bus_chains)
        @asleep_graphs = nil
        @bus_span_count = nil
        @bus_span_buses = nil
        @load = nil
      end

      # The Session's top-level names (see Names).
      attr_reader :names

      # Data other subsystems keep for this Session, by their key (see
      # PerSession: it lives and dies with the Session).
      attr_reader :side_data

      # The metadata the set and its named pieces carry (a Meta::Store:
      # `meta :bass, source: { ... }`, MetaMethods).  Never read while
      # rendering; saved by set documents.
      attr_reader :metadata

      # Named racks (see Session::Racks and MB::Sound::RackMethods).
      attr_reader :racks

      # The marker table (see Markers), created when first needed.
      def markers
        @markers ||= Markers.new(self)
      end

      # The Set layer of this Session (tracks and scenes; see
      # MB::Sound::Arrangement), created when first needed.
      def arrangement
        @arrangement ||= Arrangement.new(self)
      end

      # The Carry::Plan of the last graph swap that carried running state
      # (a bind's or a build knob's rebuild), or nil: what matched.
      attr_reader :last_carry

      # How many replaced graphs have spilled over (rung out under their
      # replacements; see #add_now) in this Session.
      attr_reader :spills

      # Player fields a carrying rebuild's player takes from the one it
      # replaces (see #add_now), its fade too, in progress or still to begin:
      # an `fx` typed in a four-bar fade-in was at full level in 5 ms
      # (last-fixes-1).
      CARRIED_FADE_FIELDS = %i[gain ramp fade_in entry].freeze
      CARRIED_PLAYER_FIELDS = (%i[strip_level strip_ramp cue] + CARRIED_FADE_FIELDS).freeze

      # The fields a cut (no crossfade) carries besides: a crossfade in
      # progress, or still to begin.  Without that, two rebuilds landing in one
      # buffer, the first a crossfade, left the track at the crossfade's first
      # level, 0, until an undo (two-changes-1).
      CARRIED_CUT_FIELDS = (CARRIED_PLAYER_FIELDS + %i[swap swap_in]).freeze

      # The change of the running command that starts +name+ (its last), or
      # nil.
      def last_start(name)
        Session.context&.command&.changes&.reverse_each&.find { |c| c.subject == name && c.kind == :bg }
      end

      # When the graph heard as +name+ stops by a queued stop (whole notes),
      # or nil: until then it is what a hand turns, though nothing plays the
      # name after it.
      def stopping_at(name)
        @render_lock.synchronize { @changes.find { |x| x.kind == :stop && x.subject == name }&.time }
      end

      # The clip the graph a rebuild of +name+ carries from was built for
      # (Session#add's +:clip+, a track's patch's; nil if none was given): a
      # carrying rebuild builds for it again (Arrangement#start_track).  That
      # is the last one queued to start (after a kit, an instrument's line
      # twice in a bar built the instrument for the kit's beat, and raised),
      # else the one playing.
      def built_clip(name)
        waiting = @render_lock.synchronize { @changes.reverse_each.find { |c| c.subject == name && c.kind == :bg && c.graph } }
        return waiting.clip if waiting

        @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? }&.clip }
      end

      # Whether a clip change of +name+ waits in the change queue to land after
      # timeline position +time+ (whole notes).
      def swap_waits?(name, time)
        @render_lock.synchronize { @changes.any? { |c| c.subject == name && c.kind == :swap && c.time && c.time > time } }
      end

      # What the line of a carrying rebuild of +name+ that still waits gives of
      # its clips (#add's +line:+), or nil: the rebuild that takes its place
      # before it lands has that line's clips too.
      def waiting_line(name)
        @render_lock.synchronize { @changes.reverse_each.find { |c| c.subject == name && c.kind == :bg && c.graph } }&.line
      end

      # Whether a clip played on a name nothing has is refused, naming the near
      # ones, and `untrack` and its kin take out whatever has the name (true);
      # false in a take from before (Take::Replay without `named: true`), and in
      # the scene blocks of a loaded set, whose `bg` lines were written knowing
      # that they play.
      def questions_names? = @questions_names != false && !Session.context&.old_names
      attr_writer :questions_names

      # The rules Arrangement::OneSynth plays by (nil: its defaults), here since
      # `clear_set` puts a new Arrangement in and a take goes on.
      attr_accessor :one_synth, :hands_win

      # True while a player named +name+ plays, a stop queued for it or not.
      def playing_now?(name) = @mutex.synchronize { @players.each_value.any? { |p| p.name == name && p.current? } }

      # True if a player has +name+: playing, about to, fading or ringing out, or
      # stopped.
      def player_named?(name)
        playing_after_queue?(name) || @mutex.synchronize { @players.each_value.any? { |p| p.name == name } } || stopped.key?(name)
      end

      # Cancels what waits to start as +name+, in the running command (undo
      # issues it again).
      def cancel_starts(name)
        @render_lock.synchronize {
          waiting = @changes.select { |c| c.subject == name && START_KINDS.include?(c.kind) }
          cancel_changes(*waiting)
          waiting.each { |c| note_command_cancel(c) }
        }
      end

      # Leaves nothing of +name+ for #resume, in the running command: what is
      # stopped goes, and what plays or fades isn't kept once it ends, until
      # something starts under the name.
      def let_go(name)
        gone = LetGo.new(self, name)
        gone.restore_undo_state(true)
        note_undo_extra(gone, false, true)
      end

      # The undo participant of #let_go.  +player+ is what `resume` could have
      # brought back, for undo.
      class LetGo
        attr_accessor :player

        def initialize(session, name)
          @session = session
          @name = name
          @player = nil
        end

        def restore_undo_state(gone) = @session.send(:set_let_go, @name, self, gone)
      end

      # (LetGo's step)
      private def set_let_go(name, step, gone)
        @mutex.synchronize {
          if gone
            step.player = @stopped.delete(name)
            @let_go[name] = step
          else
            @let_go.delete(name)
            @stopped[name] = step.player if step.player && !@stopped.key?(name) && @players.each_value.none? { |p| p.name == name }
            step.player = nil
          end
        }
      end

      # True if a player named +name+ will be playing once the changes
      # waiting in the change queue have landed.
      # True while a current player plays +name+ (the players' mutex only,
      # never the render lock, and nothing allocated: a control surface's
      # poll asks it ten times a second).  Queued launches don't count (see
      # #playing_after_queue?).
      def player_current?(name)
        found = false
        @mutex.synchronize { @players.each_value { |p| found = true if !found && p.name == name && p.current? } }
        found
      end

      def playing_after_queue?(name)
        @render_lock.synchronize {
          playing = @mutex.synchronize { @players.each_value.any? { |p| p.name == name && p.current? } }
          @changes.each do |c|
            next if c.subject != name || c.keeps
            # (a carrying rebuild starts nothing: it only replaces a playing
            # graph, or is dropped)
            playing = true if START_KINDS.include?(c.kind) && c.kind != :restore && !c.split
            playing = false if c.kind == :stop
            # An undo's :restore puts back a player (its +starts+ are the
            # restored graph's timeline nodes) or none (nil +starts+), so
            # e.g. undoing `arm` counts its monitor as stopping
            playing = !c.starts.nil? if c.kind == :restore
          end
          playing
        }
      end

      # The graph (a GraphNodeInput) that plays as +name+ once the changes
      # waiting in the change queue have landed (see #playing_after_queue?),
      # and the time of the last of them that starts or puts back a graph
      # (nil if none waits): [input, time].  The input is nil when nothing
      # will play, and :unknown when an undo's :restore puts a player back
      # (its graph is in its snapshot, not its change).  For
      # Arrangement::BuildCopies#sync_copies.
      def graph_after_queue(name)
        graphs_after_queue([name])[name]
      end

      # #graph_after_queue for each of +names+, in one pass over the
      # players and the queue under the locks: { name => [input, time] }
      # ([nil, nil] for a name nothing plays or waits for).
      def graphs_after_queue(names)
        wanted = names.to_h { |n| [n, true] }
        @render_lock.synchronize {
          after = Hash.new { |h, n| h[n] = [nil, nil] }
          @mutex.synchronize {
            @players.each_value { |p| after[p.name][0] = p.input if p.current? && wanted.key?(p.name) }
          }
          @changes.each do |c|
            next if !wanted.key?(c.subject) || c.keeps
            entry = after[c.subject]
            if c.kind == :stop
              entry[0] = nil
            elsif c.kind == :restore
              entry[0] = c.starts.nil? ? nil : :unknown
              entry[1] = c.time
            elsif c.kind == :resume
              # (the stopped player #resume brings back: see #resume)
              n = c.subject
              entry[0] = @mutex.synchronize { (@stopped[n] || ringing_player(n) || fading_player(n))&.input } || :unknown
              entry[1] = c.time
            elsif START_KINDS.include?(c.kind)
              # (a carrying rebuild only replaces a playing graph, or is dropped)
              next if c.split && entry[0].nil?
              entry[0] = c.graph || :unknown
              entry[1] = c.time
            end
          end
          names.to_h { |n| [n, after.fetch(n, [nil, nil])] }
        }
      end

      # The Sequence::TimelineNodes in +sound+ (a graph, an Array of them,
      # or a bundle), as #add finds them.
      def timeline_nodes_in(sound)
        GraphNode.graphs(to_nodes(sound)).grep(Sequence::TimelineNode).uniq
      end

      # True if two players or more read any of the MIDI sources +roots+
      # (MIDI::Source#midi_roots), asleep or not.  Asked where a graph starts
      # or wakes, never while it plays.
      def source_shared?(roots)
        readers = @mutex.owned? ? source_readers : @mutex.synchronize { source_readers }
        roots.any? { |r| (readers[r] || 0) > 1 }
      end

      # How many players read each MIDI source ({ source => count }, by
      # identity), listed once a span and set of players.  Called with @mutex
      # held.
      def source_readers
        key = [@frame, @players.length, @players.each_key.max]
        return @source_readers[1] if @source_readers && @source_readers[0] == key

        counts = {}.compare_by_identity
        @players.each_value { |p|
          p.timeline_nodes.filter_map { |n| n.midi_roots if n.respond_to?(:midi_roots) }.flatten.uniq(&:__id__).each { |r| counts[r] = (counts[r] || 0) + 1 }
        }
        @source_readers = [key, counts]
        counts
      end
      private :source_readers

      # The clip sources that players other than +name+ play ({ source => true },
      # by identity).
      def clips_of_others(name)
        list = @mutex.synchronize { @players.each_value.reject { |p| p.name == name }.flat_map(&:timeline_nodes) }
        list.grep(MIDI::ClipSource).to_h { |s| [s, true] }.compare_by_identity
      end
      private :clips_of_others

      # The timeline nodes of the player named +name+ (playing, stopped, or
      # waiting in the change queue), or an empty Array.
      def timeline_nodes_of(name)
        @render_lock.synchronize {
          p = @mutex.synchronize { @players.values.select { |o| o.name == name && o.current? }.last || @stopped[name] }
          p&.timeline_nodes || @changes.select { |c| c.subject == name && c.starts }.last&.starts || []
        }
      end

      # The names of current players that loop until stopped: their graph
      # plays a looping clip (a MIDI::ClipSource, e.g. `seq(...).loop`,
      # `grid(...).loop`) with no time limit (`.until`) and no stop queued.
      # DSL song files warn about them before waiting at the end (see
      # DSL::ExitWait).
      def looping_players
        list = @render_lock.synchronize {
          # (`stop :x, at: bar(9)`, `outro at: bar(33)`)
          ends = @changes.select { |c| c.kind == :stop }.map(&:subject) + @later_lines.select { |l| %i[outro stop].include?(l.word) }.map(&:subject)
          ends.include?(:all) ? [] : @mutex.synchronize { @players.values.select { |p| p.current? && !ends.include?(p.name) } }
        }
        list.select { |p|
          p.timeline_nodes.any? { |n| (n.is_a?(MIDI::ClipSource) || n.is_a?(Sequence::Tween)) && n.looping? } &&
            (p.input.respond_to?(:nodes) ? p.input.nodes : []).none? { |root|
              [root, *root.graph].any?(GraphNode::TimeLimit)
            }
        }.map(&:name).uniq
      end

      # A graph ready to start (#prepare_graph).
      PreparedGraph = Struct.new(:nodes, :found, :input, :timeline_nodes, :description)

      # What #add does before a graph has a time: +sound+ as a graph for player
      # +name+, its knobs, slots, and clocks in the Session, its plans installed
      # and its first buffers set up.  Returns a PreparedGraph, which #add takes
      # as its sound (a line with a bar to come has it made ahead: LineBuilds),
      # or nil for a graph too wide.
      def prepare_graph(sound, name, container, description)
        # A trigger track plays signals as they are (an envelope key isn't made
        # audible: nobody hears a trigger track; see Buses#route)
        sound = Playable::Graph.new(nodes: sound.outputs, description: sound.to_s, ends: nil, note: nil) if sound.is_a?(Envelope) && name && trigger_track?(name)
        playable = Playable.graph(sound, sample_rate: sample_rate)
        # (mono and stereo convert: a mono graph plays on every channel, a
        # stereo one into a mono mix mixes down; wider graphs are an error
        # until multichannel output is defined, not a silent drop of the
        # extra channels: #wide_graph_message)
        if wide_graph?(playable.nodes.length)
          return MB::Sound.live_error(WideGraph.new(wide_graph_message(name && "player #{name.inspect}", playable.nodes.length)))
        end
        @widest_graph = playable.nodes.length if playable.nodes.length > @widest_graph
        playable = playable.with(nodes: [GraphNode::Channels.new(playable.nodes).mono]) if playable.nodes.length > @channels
        nodes = match_rate(playable.nodes)
        @mastering_capture&.saw(nodes) # (a targeted render's passes; see Mastering::Targeting)
        # The graph's nodes, from one walk (each output's graph, as the
        # walks it replaces listed them; load-lag-1: a digibrass load
        # walked its graph about ten times here, ~150 ms, one of them under
        # the render lock): its knobs, timeline nodes, bus taps, and warm-up
        # signature come from it.  Upstream walks don't change with the
        # input's branches or the plans (downstream of the outputs; plans
        # leave sources alone), only when a knob joins one the session has
        # (#adopt_knobs: then walked again).
        found = graph_nodes(nodes)
        news = {}.compare_by_identity
        joined = adopt_knobs(nodes, player: name, found: found) { |k| news[k] = true } # graph documents' knobs and rack knobs join the Session (see Knobs#adopt_knobs)
        adopt_slots(found, player: name) # rack slots' names (see Slots#adopt_slots)
        found = graph_nodes(nodes) if knobs_redirected?(joined, found)
        read_by_name(found, container ? container.name : name) # (knobs of other tracks' sounds)
        wire_joined_voices(container, found, news)
        note_file_readers(found)
        adopt_clocks(playable.nodes) # graph documents' clocks too (see Clocks#adopt_clocks)
        # (sounds that `wire` lines hold: the graph ends where it listens to one)
        found = graph_nodes(nodes) if Container::Run.enabled && with_render_lock { listen_to_held(nodes) }
        input = MB::Sound::GraphNodeInput.new(nodes)
        Plan.install(nodes) # fused plans (see MB::Sound::Plan), after the input's branches
        say_idle_oversampling(found, name) if Container::Run.enabled
        timeline_nodes = Notes::Arrivals.with(found.grep(Sequence::TimelineNode).uniq, found)
        found.each { |n| n.timeline_list = timeline_nodes if n.is_a?(Synth) } # (voices may join: Synth::Growth)
        # The graph's Synths (see #align_grids), first-buffer setups (e.g.
        # drum voices' skipping), and node set (see Strip#graph_node_set),
        # from one walk here, on the thread that builds it, rather than by
        # the render thread where it waits and starts
        # (realtime: sampler voices build every playback level here, see
        # SamplerVoice#prime_render)
        Internal.with_local(:mb_sound_prime_realtime, @realtime) { input.prime }
        description = shorten(description || playable.description)
        PreparedGraph.new(nodes, found, input, timeline_nodes, description)
      end

      # Adds a graph to play: a GraphNode, an Array of GraphNodes (one per
      # channel), a sound filename, or anything else Playable.graph converts
      # (samples, clips, instruments, audio arrays, ...).  Returns the player's name for #remove:
      # +:name+ if given, or else the lowest unused Integer.
      #
      # If a graph is already playing under +:name+, it keeps playing until
      # the new graph starts, then crossfades into it over +:fade+ bars, by
      # default a 5 ms declick (Fades::DECLICK_SECONDS) starting on that
      # exact sample; +fade: 0+ cuts on the exact sample.
      #
      # +:fade+ also fades the new graph in over that many bars.  If not
      # given, new graphs fade in over #fade_in bars, and replacements
      # crossfade over the declick time.  Pass 0 or false for no fade.
      #
      # +:on+, +:in+, and +:at+ set when the graph starts on the timeline
      # (see LaunchPoint): +on:+ aligns to :now, :beat (next quarter note),
      # :bar (next bar), :clip (next time every looping clip in the graph is
      # back at its start; launch-aligned loops, which start at their
      # beginning anyway, don't count), a number of bars, or a note length
      # grid (e.g. 1.n4); +in:+ is an offset from now and +at:+ an absolute
      # position (e.g. bar(9)).  Defaults to on: :now if nothing else is
      # playing, :bar otherwise.  +:start_time+ instead gives an exact
      # timeline position in whole notes (used for scheduled actions).
      # Inside a scheduled block, launch points count from the block's time
      # (see Changes#now).
      #
      # The graph is built and prepared right away; the change goes through
      # the change queue (see Changes), so it lands exactly at its time even
      # if other changes for the same name are waiting.
      #
      # +:to+ and +:send+ set the name's routing (see Buses#route): the bus
      # its main out feeds, and its sends (bus name => level; +:pre_send+
      # and +:pre_mute_send+ pre-fader and pre-mute).
      #
      # +:container+ is the sound the graph was built with (a track's; its
      # Session::Container): whose knobs it reads (see Sounds).
      #
      # +:warm+ is a Proc that builds a copy of the graph (a track's patch
      # again), for warming its code before it lands (see Warming; without
      # it, a copy is loaded from the graph's recipe).
      #
      # With +carry:+, +line:+ is what the line typed again gives of the clips
      # it plays (Carry.keep_clips), nil if none was.
      def add(sound, at: nil, on: nil, in: nil, name: nil, fade: nil, description: nil, start_time: nil, to: :keep, send: nil, pre_send: nil, pre_mute_send: nil, warm: nil, carry: false, clip: nil, spill: false,
              full_now: nil, container: nil, keep: false, line: nil)
        raise IOError, 'Session is closed' if @closed
        point = LaunchPoint.of(binding) or return nil
        raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.nil? || name.is_a?(Symbol) || name.is_a?(Integer)
        explicit_fade = !fade.nil?
        fade = fade_or_nil(fade)

        ready = sound.is_a?(PreparedGraph) ? sound : prepare_graph(sound, name, container, description)
        return nil unless ready.is_a?(PreparedGraph)
        nodes, found, input, timeline_nodes, description = *ready
        aside = aside_asked # (`play`: beside the mix; see Aside)

        # Its code compiled here rather than where it lands, or in the
        # background, the change held until it is done (see Warming)
        hold = warm_graph(name, nodes, warm, warm_time(point, start_time), background: warm_hold_for_add, found: found, carry: carry && !name.nil?) || group_hold_for_add

        return keep_new(name, input, description, timeline_nodes, nodes, found, clip, container) if keep

        default = @players.empty? && !queued_start? ? :now : :bar # (launch_time's :auto, kept for a held change's re-time)
        time = start_time ? start_time.to_r : launch_time(point, timeline_nodes, default: default)

        # The running state to carry from the graph this one replaces (see
        # Carry): matched here, copied on the swap frame
        carried = nil
        follows = nil
        if carry && name
          # A graph queued for the name before this rebuild replaces the
          # current one first (before, this one was planned against the
          # current graph and dropped where the first had replaced it: two
          # binds before the bar landed only the first; editability-1,
          # SessionFuzz's :carry relation).  A carrying rebuild queued for
          # this time or later is superseded (this build has its changes
          # too: it is cancelled, and this one carries from the current
          # graph); anything else lands first, and this one follows it,
          # carrying from the graph it starts.  A superseded rebuild that
          # followed an earlier queued start hands that on: this one follows
          # it in turn (undo-one-step-1: before, it carried from the current
          # graph, which that start replaced first, so it was dropped where
          # it landed; a bind's rebuild queued for an earlier launch point
          # than the redefinitions after it kept only the first, SessionFuzz
          # seed 382's :carry relation).
          follows = @render_lock.synchronize {
            pending = nil
            loop do
              pending = @changes.reverse_each.find { |c| c.subject == name && START_KINDS.include?(c.kind) && !c.keeps }
              break unless pending&.kind == :bg && pending.split && pending.time >= time

              cancel_changes(pending)
              note_command_cancel(pending) # (undoing this command brings it back: Undo#revert_step)
            end
            pending&.kind == :bg && pending.graph ? pending : nil
          }
          old = follows ? nil : @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? } }
          @planning_carry = name # (to the end: #carry_waits?)
          from = follows ? follows.graph : old&.input
          plan = ->(found) { Carry.plan(from, nodes, found: found, clip: clip, line: line, playing: clips_of_others(name)) }
          carried = plan.(found) if from
          # (+full_now+: a time for a swap that cuts, sooner than +time+;
          # Arrangement#rebuild_track in sound design)
          time = full_now if full_now && carried&.full?
          time = MB::M.max(time, follows.time) if follows
        end

        look_at_drones(name) if spill && name
        @render_lock.synchronize {
          name = @mutex.synchronize {
            name ||= (1..).find { |i| !names_in_use.include?(i) }
            # (a carrying rebuild keeps the player's place in the mix order,
            # so the mix sums in the same order: carry-1)
            unless carried && @order.include?(name)
              @order.delete(name)
              @order << name
            end
            name
          }

          # Routing, readers of buses and players, and spies for readers of
          # named nodes in this graph (see Buses)
          routing = begin
            plan_route(name, to: to, send: send, pre_send: pre_send, pre_mute_send: pre_mute_send) unless to == :keep && send.nil? && pre_send.nil? && pre_mute_send.nil?
          rescue Buses::RouteLoop => e
            MB::Sound.live_error(ArgumentError.new(e.message))
            nil
          end
          # (nobody hears the name yet: in place before it starts; else with
          # the new sound, after its change)
          routing = (apply_route(routing); nil) if routing && !route_heard?(name)
          knob_readers_of(input, found) if @wire_taps
          bind_bus_taps(nodes, name, found: found) or return nil
          attach_bus_spies(name, nodes, found: found) if @bus_only.key?(name)

          c = change(:bg, name, time, data: { description: description, fade: fade }, starts: timeline_nodes, graph: input, split: !carried.nil?, spill: spill, hold: hold,
                     follows: follows) { |t|
            add_now(name: name, input: input, description: description, timeline_nodes: timeline_nodes, start: t, fade: fade, explicit_fade: explicit_fade,
                    carry: carried, clip: clip, spill: spill, container: container, aside: aside)
          }
          c.clip = clip
          c.line = line
          c.container = container
          container&.had_start = true
          if carried # (see Undo#revert_step)
            c.carries = carried.old_input
            c.recarry = -> { carried = plan.(nil) if carried.outgrown? }
            # (queued: what plays now, or the graph the start it follows plays)
            c.base = follows ? pending_state(follows) : undo_snapshot(snapshot_subject(c)) unless c.lands
          end
          hold&.hold(c, -> { start_time ? @transport.position : launch_time(point, timeline_nodes, default: default) })
          end_cue_at_start(name, time) unless carried # (see Cue; a rebuild of the name isn't a launch: its cue plays on)
          apply_route(routing, time: c.time, after: c) if routing
        }

        if @realtime
          output # open here so output errors are raised to the caller
          start_thread
        end
        name
      ensure
        @planning_carry = nil if carry
      end

      # True while a rebuild of player +name+ that carries on from what plays
      # waits to land.  What goes on as what is settled by then, voice by
      # voice, so none joins or leaves until it has landed (Synth::Growth).
      def carry_waits?(name) = @planning_carry == name || @changes.any? { |c| c.subject == name && c.carries }

      # Keeps a graph #add prepared as a stopped player named +name+, which
      # #resume starts (Arrangement::OneSynth#ready: a synth that waits for
      # the keys).  Nothing the player hears or undoes; dropped where
      # something plays or is kept under the name.
      private def keep_new(name, input, description, timeline_nodes, nodes, found, clip, container)
        @render_lock.synchronize {
          bind_bus_taps(nodes, name, found: found) or return nil
          attach_bus_spies(name, nodes, found: found) if @bus_only.key?(name)
          @mutex.synchronize {
            old = @stopped[name]
            next nil if (old && !waits_for_keys?(old)) || @players.each_value.any? { |p| p.name == name }
            @stopped.delete(name) # (the last is the newest: #forget_rests)
            @stopped[name] = Player.new(serial: 0, name: name, input: input, description: description, start: 0r, launch: 0r, timeline_nodes: timeline_nodes,
                                        started: false, keep: true, clip: clip, container: container)
            name
          }
        }
      end

      # Removes the players with the given names (all players if no names are
      # given), including graphs they were replacing.  Players that have
      # started fade out over +:fade+ bars first (#fade_out bars if not given;
      # 0 or false to stop right away).  Returns the names that were removed.
      #
      # Players with Symbol names are kept once they stop, for #resume.
      #
      # +:time+ stops (or starts fading) at that timeline position in whole
      # notes instead of now (used for scheduled actions).  A stop for now
      # also cancels graphs waiting in the change queue to start under those
      # names (a +:time+ the timeline has reached: only those due by then).
      #
      # +ring: true+ rings players out instead (see Tails): their clips stop
      # sending notes at the stop time and the graph keeps playing until it
      # is silent (+fade+ is then ignored; graphs without clips fade out
      # over Tails::RING_DRONE_FADE bars).
      # (+keys+ with +ring+: keys down on a track's synth play on until let go.)
      def remove(*names, fade: nil, time: nil, ring: false, keys: false)
        fade = ring ? nil : (fade.nil? ? @fade_out : fade_or_nil(fade))
        time = time&.to_r
        # (a stop for a time the timeline has reached, e.g. a scheduled
        # block's or a scene launch's landing now, cancels only the starts
        # due by then: see below)
        due = time
        time = nil if time && time <= @transport.position
        fade = stop_fade(fade) if time.nil?

        @render_lock.synchronize {
          names = @mutex.synchronize { names_in_use } if names.empty?
          removed = names.select { |n|
            playing = @mutex.synchronize { @players.each_value.any? { |p| p.name == n } }
            waiting = @changes.select { |c| c.subject == n && START_KINDS.include?(c.kind) }
            # (`outro at: bar(9)`, then `bg :b, x, at: bar(9)`: b plays)
            waiting.reject! { |c| c.order > @landing_line.seq } if landing_line?

            # A stop for now cancels starts that haven't happened yet.  A
            # stop for a given time keeps starts queued for after it, as a
            # stop queued ahead of that time does (fuzz-fixes-2: after a
            # seek back, a flow's scene launch landing now ended the
            # track's cue queued for a later bar, so `launch` found nothing
            # cued; whether a scheduled stop dropped a later start
            # depended on whether its block ran early or late)
            if time.nil?
              waiting = waiting.select { |c| c.time.nil? || c.time <= due } if due
              cancel_changes(*waiting)
              waiting.each { |c| note_command_cancel(c) } # (undo issues them again)
            end

            if playing || (time && !waiting.empty?)
              data = ring ? { ring: true } : { fade: fade }
              stop = change(:stop, n, time, data: data) { |t| remove_now(n, fade: fade, time: t, ring: ring, keys: keys) }
            end
            land_left(waiting, stop) if time.nil?

            playing || !waiting.empty?
          }

          @mutex.synchronize { @order -= removed }
          removed
        }
      end

      # True if a stop is fading out player +name+ (or will: its stop time
      # not reached yet), not replaced by a newer graph and not ringing out:
      # #resume turns it around from where its fade is.  With
      # Tails#resumable? (stopped or ringing out), what #resume can bring
      # back; PlaybackMethods#fadein asks both before playing a track's
      # clip again.
      def fading_out?(name)
        @mutex.synchronize { !fading_player(name).nil? }
      end

      # Plays a stopped graph again (see #remove), with the same launch and
      # fade options as #add (a graph still fading out or ringing out after
      # its stop comes back from where it is: #revive_fading, Tails).  With
      # no +name+, resumes the most recently stopped graph.  Returns the name, or nil if there is nothing to
      # resume under that name (or it is already playing).
      #
      # Looping clips come back in phase with the timeline.  Other nodes
      # keep their state from when they stopped, so e.g. a delay or reverb
      # may replay the start of an old tail, except nodes the graph shares
      # with other graphs in the Session, which it kept in step with while
      # stopped (see Strip#read_kept_graphs).
      def resume(name = nil, at: nil, on: nil, in: nil, fade: nil, start_time: nil)
        point = LaunchPoint.of(binding) or return nil
        fade = fade.nil? ? @fade_in : fade_or_nil(fade)

        # A disarmed track's monitor stays stopped (see Arrangement::Arm:
        # it plays exactly while its track is armed); `arm` starts it
        if name && disarmed_monitor?(name)
          track = Session::Name.monitored(name)
          return MB::Sound.live_error(ArgumentError.new("#{name.inspect} is track #{track.inspect}'s live monitor, which plays while the track is armed (arm #{track.inspect})"))
        end

        @render_lock.synchronize {
          p = @mutex.synchronize {
            name ||= @stopped.keys.reject { |n| disarmed_monitor?(n) || hidden_rest?(n, @stopped[n]) }.last
            p = @stopped[name] || ringing_player(name) || fading_player(name)
            next nil if p.nil? || @players.each_value.any? { |o| o.name == name && o.current? }
            p
          }
          if p.nil? && name && (failed = @mutex.synchronize { @failed_players[name] }) && !playing_after_queue?(name)
            next MB::Sound.live_error(ArgumentError.new("#{name.inspect} stopped with an error (#{failed}), so there is nothing to resume#{failed_hint(name).sub(/; it can't resume\)\z/, ')')}"))
          end
          next nil if p.nil? || @changes.any? { |c| c.subject == name && START_KINDS.include?(c.kind) && !c.keeps }

          time = start_time ? start_time.to_r : launch_time(point, p.timeline_nodes)
          change(:resume, name, time, data: { fade: fade }, starts: p.timeline_nodes) { |t| resume_now(name, start: t, fade: fade) }
          @mutex.synchronize { @order.delete(name); @order << name }
          name
        }.tap { |resumed|
          if resumed && @realtime
            output
            start_thread
          end
        }
      end

      # The error (class and first line) the last player named +name+
      # stopped with, while no player of that name has started since, else
      # nil (see #player_failed).
      def failed_player(name)
        @mutex.synchronize { @failed_players[name] }
      end

      # True if +name+ is the live monitor of a track that isn't armed (see
      # Session::Name.monitor).
      private def disarmed_monitor?(name)
        track = Session::Name.monitored(name)
        !track.nil? && !(@arrangement&.armed?(track))
      end

      # Returns a Hash from name to description of stopped graphs that can be
      # resumed (see #resume), most recently stopped last.
      def stopped
        @mutex.synchronize { @stopped.reject { |n, p| hidden_rest?(n, p) }.transform_values(&:description) }
      end

      # Discards the named stopped graphs (all of them if no names are
      # given), so they can no longer be resumed: a :forget change (see
      # Changes) for each, landing now or at +time+ (whole notes; a
      # scheduled block's time), and undoable.  Returns the names
      # discarded (or to be discarded).
      def forget(*names, time: nil)
        time = nil if time && time.to_r <= @transport.position
        @render_lock.synchronize {
          names = @mutex.synchronize { @stopped.keys } if names.empty?
          names.select { |n|
            next false unless time || @mutex.synchronize { @stopped.key?(n) }
            change(:forget, n, time) { |_t|
              @mutex.synchronize { @stopped.delete(n) }
              prune_rack_knobs # (a forgotten player's rack knobs leave the session)
            }
            true
          }
        }
      end

      # Removes the most recently added player that is still playing (see
      # #remove for +:fade+).  Returns its name, or nil if nothing is playing.
      def remove_last(fade: nil, time: nil, ring: false)
        name = @render_lock.synchronize { @mutex.synchronize { @order.last } }
        name && remove(name, fade: fade, time: time, ring: ring).first
      end

      # Runs the block when the timeline reaches +time+ (whole notes), at the
      # start of the buffer that contains it, on the render thread (so keep
      # it short).  Used for live changes from scheduled blocks, like
      # TuningMethods#tuning.
      def at_time(time, &action)
        @scheduler.at_time(time, &action)
      end

      # Schedules the block to run at +time+ (whole notes on the timeline),
      # and then every +period+ whole notes if given.  Returns a
      # Scheduler::Handle (prints when it runs; #cancel).  +owner+ is who
      # scheduled it (:user, :form, :take, :script; see Scheduler::Entry)
      # and +label+ the command to show.  See Scheduler for how and when
      # blocks run (and Scheduler::Entry for +:exact+).
      def schedule(time, period: nil, description: nil, epoch: nil, owner: :user, label: nil, exact: false, held: nil, seq: nil, &block)
        @scheduler.schedule(time, period: period, description: description, epoch: epoch, owner: owner, label: label, exact: exact, held: held, seq: seq, &block)
      end

      # A place among what was typed, for +block+ scheduled now; nil where nobody
      # typed it at the console: written in a file (a song, a script, one that is
      # `load`ed), scheduled by another block, or in an older take (#old_blocks).
      def typed_seq(block)
        return nil if old_blocks || Session.context&.source == :schedule

        # (typed code has no file: "(pry)", "(eval at ...)", "take line 3")
        file = block.source_location&.first
        @journal.next_seq if file.nil? || file.match?(/\A(?:\(|take line )/)
      end

      # Starts the background rendering thread of a realtime session (and
      # opens its output) if it isn't running, so scheduled blocks run even
      # before anything plays (e.g. a song form's first section).
      def ensure_running
        return unless @realtime && !@closed
        output
        start_thread
      end

      # The Scheduler::Handles of blocks that haven't run yet (and repeating
      # blocks), soonest first.
      def scheduled
        @scheduler.scheduled
      end

      # The scheduler's panic button (see Scheduler#reset): stops the song
      # form playing (if any), cancels every scheduled block except a take's
      # replayed lines, and restarts the scheduler thread if it died or a
      # block is stuck (waiting up to +wait+ seconds for it first).  Returns
      # a Hash with :cancelled (Handles), :form (true if a form was
      # stopped), and :restarted (nil, or what was wrong).
      def reset_scheduler(wait: Scheduler::RESET_WAIT)
        pb = @arrangement&.playback
        form = !!(pb && !pb.ended?)
        pb.stop if form
        # (at_marker blocks waiting for their marker: gen-ux-1)
        @markers&.cancel_waits
        @scheduler.reset(wait: wait).merge(form: form)
      end

      # True while a form plays (see Form::Playback#keeps_time?) at
      # timeline position +pos+ (the current one by default): the timeline
      # keeps moving through its silent stretches, live and offline.
      def form_keeps_time?(pos = @transport.position)
        pb = @arrangement&.playback
        !pb.nil? && pb.keeps_time?(pos)
      end

      # Returns true if a scheduled block's time has come (so it will run on
      # the next buffer even if nothing is playing).
      def schedule_due?
        @scheduler.due?
      end

      # Returns true if something scheduled is still to come, whatever its
      # time: a scheduled block waiting to run (any, or only one-shot blocks
      # if +:repeating+ is false; with +:before+, only blocks timed before
      # that timeline position), a block that ran ahead of its time (see
      # #lookahead) whose time hasn't come, or a queued change or tempo
      # change (with +:before+, only those timed before it).  PlaybackMethods#render keeps rendering while nothing plays
      # as long as this is true.
      def schedule_waiting?(repeating: true, before: nil)
        @render_lock.synchronize {
          @changes.any? { |c| before.nil? || c.time.nil? || c.time < before } || @later_lines.any? { |l| before.nil? || l.time < before } ||
            @scheduler.waiting?(@transport.position, repeating: repeating, before: before)
        }
      end

      # The session frame of the latest time a scheduled block ran for, if
      # that time has come (renders keep time up to it while idle; see
      # PlaybackMethods#render), else nil.  A seek forgets the times blocks
      # ran for (their timeline is gone), so the frame of one whose time
      # had come is kept from before the seek (#keep_schedule_ran_frame):
      # a block seeking back from its own time ends a render there at any
      # buffer size (seed 768014, fix-batch-1101).
      #
      # The frame is the one found in the span that reached the block's
      # time (#note_schedule_ran_frame), so it is the same at any buffer
      # size while the tempo moves (fixes-16, soak seed 789018: counted
      # back from the end of the last buffer at the tempo there, a ramp
      # started by the block put it 1-3 frames late with 800-frame buffers
      # and on time with 367).
      def schedule_ran_frame
        kept = @schedule_ran_kept
        pos = @scheduler.ran_ahead_time or return kept
        now = @transport.position
        return kept if pos > now
        f = pos == @ran_frame_pos ? @ran_frame : @frame - @transport.frames_of(now - pos, Rational(output.sample_rate)).floor
        kept && kept > f ? kept : f
      end

      # True if this offline session's timeline keeps moving while nothing
      # is playing (see #advance_idle=).
      def advance_idle?
        @advance_idle
      end

      # If true, an offline Session (+realtime: false+) keeps its timeline
      # moving while nothing is playing, so scheduled blocks still come due
      # (set by PlaybackMethods#render while it waits for blocks scheduled
      # ahead, rendering silence until they start something).  Realtime
      # sessions always pause while idle; setting it on one raises.
      def advance_idle=(value)
        raise ArgumentError, 'Only offline (realtime: false) sessions can advance while idle' if value && @realtime
        @advance_idle = value ? true : false
      end

      # How far ahead of their time scheduled blocks (song form sections,
      # at_bar blocks) run in a realtime session, so graphs they build are
      # ready when their changes land: :auto (the default; half a bar, more
      # after slow blocks, up to 2 bars) or a number of bars.  See
      # Scheduler#lookahead.
      def lookahead
        @scheduler.lookahead
      end

      # Sets #lookahead (:auto or a number of bars).
      def lookahead=(value)
        @scheduler.lookahead = value
      end

      # The lookahead used now, in bars (see #lookahead).
      def lookahead_bars
        (@scheduler.lookahead_whole_notes / @transport.bar_length).to_r
      end

      # Scheduled blocks that finished after their time, newest last (see
      # Scheduler#late).
      def late_blocks
        @scheduler.late
      end

      # Returns a Hash from player name to a description, noting players
      # that are waiting for their start time, stopping, or fading out.  If a
      # name has both a current player and one being replaced, the current
      # player is shown.
      #
      # Graphs waiting in the change queue to start are listed too, and
      # queued stops are noted.  The descriptions are PlayerLines (Strings
      # that know their player's name: `ruby players[:a]` prints its graph).
      def players
        @render_lock.synchronize {
          list = @mutex.synchronize {
            @players.values.group_by(&:name).transform_values { |list|
              p = list.find(&:current?) || list.first
              status = if !p.current? && p.stop_at > @transport.position
                         " (stops at bar #{bar_of(p.stop_at)})"
                       elsif !p.current? && p.ring&.active
                         ' (ringing out)'
                       elsif !p.current?
                         ' (fading out)'
                       elsif !p.heard?
                         " (starts at bar #{bar_of(p.start)})"
                       end
              status = "#{status} (muted)" if p.asleep || p.strip_level == 0 && p.strip_ramp.nil?
              "#{p.description}#{status}"
            }
          }

          @changes.each do |c|
            if START_KINDS.include?(c.kind) && !list.key?(c.subject)
              list[c.subject] = "#{c.entry.data[:description] || @stopped[c.subject]&.description || c.subject} (starts at bar #{bar_of(c.time)})"
            elsif c.kind == :stop && list.key?(c.subject) && !list[c.subject].include?('(stops')
              list[c.subject] = "#{list[c.subject]} (stops at bar #{bar_of(c.time)})"
            end
          end

          list.to_h { |n, d| [n, PlayerLine.new(d, n)] }
        }
      end

      # A description in #players: a String that knows the +player+'s name
      # (RecipeMethods#ruby prints that player's graph for it).
      class PlayerLine < String
        attr_reader :player

        def initialize(text, player)
          super(text)
          @player = player
        end
      end

      # The graph player +name+ plays (the current player's, else one
      # queued to start, else the stopped one #resume would bring back), as
      # the nodes given to #add, one per channel (the Tee branches the
      # player reads, unwrapped); nil if there is no such player.  For the
      # console's `ruby :name` (RecipeMethods#ruby; takes the render lock).
      def player_graph(name)
        input = @render_lock.synchronize {
          @mutex.synchronize {
            list = @players.each_value.select { |x| x.name == name }
            (list.find(&:current?) || list.first)&.input ||
              @changes.reverse_each.find { |c| START_KINDS.include?(c.kind) && c.subject == name && c.graph }&.graph ||
              @stopped[name]&.input
          }
        }
        return nil unless input.respond_to?(:nodes)
        input.nodes.map { |n| n.is_a?(GraphNode::Tee::Branch) ? n.owner_tee.original_source : n }
      end

      # Each current player's graph by name (for debug_dump; takes the
      # render lock).
      def debug_graphs
        @render_lock.synchronize { @mutex.synchronize { @players.values.select(&:current?).to_h { |p| [p.name, p.input] } } }
      end

      # Changes the description #players shows for the player named +name+
      # (e.g. after a recording swapped a new clip into it).
      def describe_player(name, description)
        @mutex.synchronize {
          @players.each_value { |p| p.description = shorten(description) if p.name == name && p.current? }
        }
      end

      # How busy rendering the last buffer was: its render time (before
      # writing to the output) divided by its length in time, e.g. 0.25 when
      # rendering takes a quarter of real time.  Nil before the first buffer.
      def render_load
        @load
      end

      # Calls the block with every buffer of the mix (an Array of
      # Numo::SFloat, one per channel) after it is written to the output,
      # e.g. for plotting.  On a realtime Session's render thread the
      # arrays are reused for the next buffer, so a block that keeps them
      # keeps copies (dropouts-2; #process_buffer's callers get new ones).
      # The block runs on the rendering thread, so it must return quickly.  Returns the block, for #remove_tap.
      # With +heard: true+ it gets what plays beside the mix too (see Aside),
      # for drawing what `play` plays.
      def add_tap(heard: false, &block)
        raise ArgumentError, 'Pass a block to tap the mix' unless block
        @mutex.synchronize {
          @taps << block
          (@heard_taps ||= {}.compare_by_identity)[block] = true if heard
        }
        block
      end

      # The session frame after the last sample of the latest-ending player
      # retired so far (0 before any): where a render whose sounds all
      # ended stops, the same at any buffer size (PlaybackMethods#render
      # trims the frames after it from its last buffer; session-2).
      attr_reader :sound_end_frame

      # The session frame of the first sample the player being rendered
      # reads in this span (a player starting or waking partway through a
      # span starts there), or nil outside a player's read.  MIDI input
      # taps place the span's events from it (see MidiInput::Tap).
      attr_reader :player_frame

      # True if Synths this Session starts free lanes by whole grid cells,
      # the same at any buffer size (Synth#exact_lanes?; take replays and
      # render(exact_lanes: true) turn it on).  Applies to players started
      # after it is set.
      attr_accessor :exact_lanes

      # A MIDI::Export::Recorder that hears every player start and stop and
      # every rendered span (an offline render for a MIDI file of a song;
      # MidiMethods#save_midi), or nil.
      attr_accessor :midi_export

      # How sums built for this Session end (GraphNode::Mixer.ring_mode):
      # nil or :all (the default; sums ring until every input has ended)
      # or :first (or false; a sum ends with its first input to end), for
      # graphs built in its context from now on: a render block
      # (render(ring: :first)), scheduled blocks, and track patches.
      # GraphNode#ring sets one sum.
      attr_reader :ring

      def ring=(mode)
        @ring = mode.nil? ? nil : GraphNode::Mixer.ring_value(mode)
      end

      # Where the drive of an lp4 or diode filter that doesn't say
      # (+drive_mode:+) sits in graphs built for this Session: nil (the
      # default, Filter::FourPole::DEFAULT_DRIVE_MODE) or a mode, :input
      # while a take from before 2026-12-23 replays (Take::Replay).
      attr_reader :drive_mode

      def drive_mode=(mode)
        @drive_mode = mode.nil? ? nil : Filter::FourPole.drive_mode_value(mode)
      end

      # True while a take from before set format 49 replays: touching notes
      # don't strike (MIDI::Touching.old?, Library::Former.holds?).
      attr_accessor :old_strikes

      # False while a take from before set format 50 replays: reverbs that
      # don't say play at their networks' own level
      # (GraphNode::Reverb.default_makeup).
      attr_accessor :reverb_makeup

      # 0 while a take from before set format 51 replays: a delay with
      # `feedback:` that doesn't say plays its echoes alone
      # (GraphNode::DelayMethods.echo_dry).  Else nil.
      attr_accessor :echo_dry

      # True while a take from before 2026-12-26 replays: a position given
      # with +at:+ still moves to the command's own alignment
      # (LaunchPoint#resolve), and lines that look at what plays look when they
      # were typed, not where they land (LaterLines#later).
      attr_accessor :old_points

      # True while a take from before 2026-12-27 replays: `undo` steps over a
      # scheduled block typed last, and a repeating one that raises goes on.
      attr_accessor :old_blocks

      # Stops calling a block given to #add_tap.
      def remove_tap(block)
        @mutex.synchronize {
          @taps.delete(block)
          @heard_taps&.delete(block)
        }
      end

      # The background rendering thread (nil before #add starts it), for
      # measurements like the terminal UI's GVL probe (bin/ui_demo.rb).
      def render_thread
        @thread
      end

      # A one-line summary (ux-fix-1): the default #inspect printed every
      # player's graph with its buffers.  #inspect_full is the old dump.
      def inspect
        mode = @realtime ? 'realtime' : 'render'
        count = @players&.size.to_i
        "#<Session #{mode}, #{count} player#{count == 1 ? '' : 's'}, #{MB::M.sigformat(@transport&.bpm.to_f)} bpm>"
      end

      def inspect_full
        Kernel.instance_method(:inspect).bind_call(self)
      end

      def pretty_print(q)
        q.text(inspect)
      end

      # True if this Session plays in real time through its output (a
      # render thread paced by the output), false for renders driven by
      # #process_buffer.
      def realtime?
        @realtime
      end

      # True while a realtime Session is paused, or asked to pause (see
      # #paused=; #pause_state is where the render thread is).
      def paused? = @paused

      # The exception that stopped the background render thread, or nil
      # (the thread warns and ends; PlaybackEnd reports it).
      attr_reader :render_error

      # Pauses (true) or resumes (false) a realtime Session's render
      # thread: while paused it writes silence to the output and renders
      # nothing, so the timeline, the players, and scheduled blocks wait
      # where they are (a script's screen pauses a song with Space; see
      # ScriptRunner's --ui).  The output fades out over the last buffer
      # before the pause and in over the first after it, and playing on
      # renders the next sample (see PauseFade).  Renders (#process_buffer)
      # don't pause.
      def paused=(on)
        raise ArgumentError, 'Only a realtime Session pauses (renders call process_buffer)' if on && !@realtime
        @paused = !!on
      end

      # Returns true if the background rendering thread is running (see
      # #add).
      def running?
        !!@thread&.alive?
      end

      # Names of players playing and not stopping (a stop's fade or ring-out
      # leaves a player that no longer counts), then of graphs waiting in
      # the change queue to start (see .use_output).
      def sounding_names
        @render_lock.synchronize {
          names = @mutex.synchronize { @players.each_value.select(&:current?).map(&:name) }
          queued = @changes.select { |c| START_KINDS.include?(c.kind) && !c.split && !knob_change?(c) }.map(&:subject)
          (names + queued).uniq
        }
      end

      # Returns true if no players are playing or waiting to start
      # (including graphs waiting in the change queue).
      def idle?
        @render_lock.synchronize { @mutex.synchronize { @players.empty? } && !queued_start? }
      end

      # The sample rate graphs play at: the output's (opening it if needed).
      # Graphs added at another rate are set to it (see #add).
      def sample_rate
        output.sample_rate
      end

      # The output being written, opening it if needed.
      def output
        @output ||= open_output
      end

      # A new unshared output for this Session's channels (twice them for
      # CUE ports; see Cue) from MB::Sound.output with +options+ (e.g.
      # +profile:+, +output_type:+): what #output opens, and what `latency`
      # gives #replace_output.
      def open_output(**options)
        channels, cue = output_channels
        cue > 0 ? MB::Sound.output(channels: channels, cue: cue, shared: false, **options) : MB::Sound.output(channels: channels, shared: false, **options)
      end

      # Gives this Session +output+ (an output object, as for .new) before
      # its own output opens (see #output), keeping everything the Session
      # holds: live MIDI's switch to the :low latency profile uses it for a
      # set built before anything played (arm-low-1; see
      # PlaybackMethods#live_midi_latency).  Nothing has read the output's
      # rate or buffer size yet then (readers before the output opens take
      # 48000 Hz, as every latency profile runs).  Returns true, or false
      # when the output is open already, the Session is closed, or it sends
      # CUE to ports (the output then takes twice the channels; see Cue);
      # the caller closes an output that wasn't taken.
      def give_output(output)
        @mutex.synchronize {
          return false if @closed || !@output.nil? || output_channels[1] > 0

          @output = output
        }
        true
      end

      # True once the output has been given or opened (see #output).
      def output_open?
        !@output.nil?
      end

      # The number of frames rendered per #process_buffer.
      def buffer_size
        @buffer_size || output.buffer_size
      end

      # Renders +count+ frames from every player, mixes them, runs the mix
      # through the master effects (see #master), writes it to the output
      # (with the monitor trim, see MonitorTrim), and advances the timeline
      # (unless idle; see #advance_idle=).  Returns the mix (an Array of Numo::SFloat, one per
      # channel) before the monitor trim.
      #
      # With +until_pos+ (a timeline position, whole notes) the buffer ends
      # on the first frame at or past it, if that comes first (renders'
      # end bar: the frame is the same at any buffer size even while the
      # tempo moves, since it is found in the span holding it, at that
      # span's tempo; omnibus16: renders estimated it from the tempo at the
      # buffer's start and ended 1-2 frames apart at 367 and 800 frames).
      # The mix is then shorter than +count+.
      def process_buffer(count = buffer_size, until_pos: nil)
        started = MB::U.clock_now
        # The render thread's mix is reused from buffer to buffer (the
        # output, taps, recordings, and the UI feed copy what they keep;
        # dropouts-2: two new SFloats a buffer were ~470 KB/s of garbage
        # at 256 frames); callers of #process_buffer keep what it returns
        @reuse_mix = Thread.current.equal?(@thread)
        @write_frame = @frame # (MidiOuts)
        begin_aside(count)
        # (per-second levels: copies only; see AudioStats)
        stats = @audio_stats
        stats&.begin_buffer(@frame, count, @transport.position, epoch)

        mix = @render_lock.synchronize {
          # A seek (or its undo) landing inside the buffer splits it: the
          # frames before it, then the rest from the new position (see
          # Seeks), so it lands on the same frame at any buffer size
          # (no Array for the usual one span; dropouts-2)
          first = nil
          parts = nil
          remaining = count
          build_ahead if @realtime && !@later_lines.empty?
          while remaining > 0
            to_line = nil
            @scheduler.apply_timed_changes
            commit_due_seeks unless @changes.empty?
            run_jumped_lines
            # A moving tempo (a ramp, a followed knob) plays in tempo cells
            # (see TempoChanges)
            cell = tempo_cell(remaining)
            per_sample = span_per_sample
            # A take replay's lines run before the span whose time they were
            # typed in, like live lines typed between buffers, so a tempo
            # they set covers the whole span (see Scheduler::Entry#exact)
            from = @transport.position
            # Lines with a bar to come, on their frame (LaterLines); what is
            # typed after one runs after it, in a replay too
            unless @later_lines.empty?
              next if land_later_lines(per_sample)
              to_line = frames_before_line(remaining, per_sample)
              to_line = nil if to_line == 0 # (it waits: tried again at the next span)
            end
            # (a paused transport stands still: TransportPause)
            to = @tp_paused ? from : from + span_step(to_line || remaining, per_sample)
            if @scheduler.dispatch_exact(from, to)
              next unless @later_lines.empty? # (one may be due here: looked at again)
              @scheduler.apply_timed_changes
              commit_due_seeks unless @changes.empty?
              run_jumped_lines
              cell = tempo_cell(remaining)
              per_sample = span_per_sample
              to = nil
            end
            n = (@changes.empty? ? nil : frames_before_seek(remaining, per_sample)) || remaining
            n = to_line if to_line && to_line < n
            n = cell if cell && cell < n
            # A take's line typed while paused runs on its frame of the
            # pause (see TransportPause)
            if @tp_paused && (h = @scheduler.next_held_frame(@frame - @tp_frame))
              k = h - (@frame - @tp_frame)
              n = k if k < n
            end
            last = false
            if until_pos
              left = until_pos - @transport.position
              break if left <= 0

              k = (left / per_sample).ceil
              if k <= n
                n = k
                last = true
              end
            end
            # (the span's end, computed once when the span is the rest)
            r = render_span(n, per_sample, n == remaining && @transport.position.equal?(from) ? to : nil)
            # Post-chain master gain (pre-chain is in #render_span), each span
            # with its own (GainChanges)
            r = r.map { |c| c * @master_gain } if @master_gain_post && @master_gain != 1
            # (more spans come: the next one of this length writes into the
            # same reused buffers; a tempo cell that ended in a buffer's
            # middle lost its first half to the second)
            r = r.map(&:dup) if n < remaining
            if first.nil?
              first = r
            else
              (parts ||= [first]) << r
            end
            remaining -= n
            break if last
          end
          count -= remaining
          @ui_feed.capture(self) if @ui_feed&.wants_capture? # players, buses, chains, while they can't change
          # (no spans for a buffer of 0 frames: an empty mix, as before)
          next [] if first.nil?
          parts.nil? ? first : parts.transpose.map { |chans| chans.reduce { |a, b| a.concatenate(b) } }
        }

        return mix if count == 0 # (until_pos: already there)

        # How busy rendering is (before the output blocks), for deciding
        # whether master chains can crossfade
        @load = (MB::U.clock_now - started) * output.sample_rate / count

        preview_aside

        # The safety limiters (MAIN's without a master chain, then the
        # phones' in #cue_frame) and the monitor trim reach only the output
        # (see SafetyLimiter, MonitorTrim)
        write_output(pause_faded(monitored(with_aside(cue_frame(safety_limited(mix), count))))) # with CUE (see Cue) and `play` (see Aside); pauses fade (PauseFade); a gone output: Reconnect
        record_mix(mix, @frame - count)
        call_taps(mix)
        stats&.end_buffer(mix, count)
        @ui_feed&.publish(self, drawn_with_aside(mix), count, @load)
        mix
      end

      # +count+ * +per_sample+ (whole notes), kept while both hold (a
      # Rational every buffer otherwise).
      def span_step(count, per_sample)
        c = @span_step
        return c[2] if c && c[0] == count && c[1].equal?(per_sample)

        v = count * per_sample
        @span_step = [count, per_sample, v]
        v
      end
      private :span_step

      # Before the scheduler forgets the times blocks ran for at a seek,
      # keeps the session frame of the latest one whose time had come on
      # the timeline before the jump (where the last span ended; a seek
      # landing on a block's own time lands on the frame holding it), for
      # #schedule_ran_frame.  Called with the render lock held.
      def keep_schedule_ran_frame
        pos = @scheduler.ran_ahead_time or return
        last = @span_end_pos or return
        rate = Rational(output.sample_rate)
        return if @transport.frames_of(pos - last, rate) >= 1

        f = pos == @ran_frame_pos ? @ran_frame : @frame - @transport.frames_of(last - pos, rate).floor
        @schedule_ran_kept = f if @schedule_ran_kept.nil? || f > @schedule_ran_kept
      end
      private :keep_schedule_ran_frame

      # Notes the session frame of the latest time a scheduled block ran
      # for once a span (+from+ to +to+ on the timeline, +per_sample+ whole
      # notes a frame, starting at frame @frame) reaches it: the first
      # frame at or past it, in the span's own tempo (see
      # #schedule_ran_frame).  Called with the render lock held, for spans
      # whose timeline moves.
      def note_schedule_ran_frame(from, to, per_sample)
        pos = @scheduler.ran_ahead_time or return
        return if pos == @ran_frame_pos || pos < from || pos >= to

        @ran_frame_pos = pos
        @ran_frame = @frame + ((pos - from) / per_sample).ceil
      end
      private :note_schedule_ran_frame

      # If the timeline was seeked, moves every running graph's clips to +from+,
      # where it is now, and repeating schedules to their next time.  Returns
      # whether it was.  Called with the render lock held.
      def land_seek(from)
        return false if @generation == @transport.generation

        @generation = @transport.generation
        @mutex.synchronize { @players.values }.each do |p|
          p.timeline_nodes.each { |n| n.start_at(from, origin: p.start, launch: p.launch, transport: @transport) } if p.started
        end
        keep_schedule_ran_frame
        @ran_frame_pos = nil # (the times blocks ran for are forgotten too)
        @scheduler.seeked(from)
        @seek_landed = true
      end
      private :land_seek

      # The lines a seek jumped over run where it lands, before the span there
      # takes its tempo: one of them may be a tempo (it counted from the next
      # buffer on, wherever that began; tween-clock-2).  A session with a
      # scheduler thread hands them to it, and they land when they have run.
      def run_jumped_lines
        return if @generation == @transport.generation

        from = @transport.position
        old_span = Thread.current[:mb_sound_span]
        @span.frame = @frame
        @span.pos = from
        @span.per_sample = span_per_sample
        @span.moving = !@tp_paused
        @span.sample_rate = sample_rate
        @span.run = @run_frame
        Thread.current[:mb_sound_span] = @span
        begin
          land_seek(from)
          @scheduler.dispatch(from, from, playing: false)
        ensure
          Thread.current[:mb_sound_span] = old_span
        end
        @scheduler.apply_timed_changes
        commit_due_seeks unless @changes.empty?
      end
      private :run_jumped_lines

      # Renders +count+ frames (one span of #process_buffer): scheduled
      # blocks, changes landing in the span, players, and the master chain.
      # Advances the timeline and the frame counter.  Returns the mix.
      # Called with the render lock held.
      def render_span(count, per_sample, to = nil)
        from = @transport.position
        # A paused transport stands still while everything renders (see
        # TransportPause)
        paused = @tp_paused
        to = paused ? from : (to || Sequence::Transport.position_at(from, count, per_sample))
        old_span = Thread.current[:mb_sound_span]
        old_deferral = Thread.current[:mb_sound_plan_deferral]
        @span.frame = @frame
        @span.pos = from
        @span.per_sample = per_sample
        # Offline renders waiting for scheduled blocks keep time while idle
        # (see #advance_idle=), live and offline sessions while a form plays
        # (see Form::Playback#keeps_time?); otherwise the timeline pauses
        keep_time = !paused && (@advance_idle || form_keeps_time?(from))
        idle = timeline_idle?
        @span.moving = !paused && (keep_time || !idle)
        @span.sample_rate = sample_rate
        @span.run = @run_frame
        Thread.current[:mb_sound_span] = @span

        land_seek(from)
        seeked = @seek_landed
        @seek_landed = false

        @scheduler.dispatch(from, to, playing: !paused && (keep_time || !idle))

        # MIDI input lands on exact frames before changes (a recording
        # closing in this span needs its events) and graphs read it
        pump_midi(@frame, count, from, per_sample)

        end_phrase_at_note if @phrase_watch

        # Changes landing in this span, after scheduled blocks (which may
        # queue some for it)
        commit_due(from, to, per_sample)
        drop_over_parts(from) if @drop_over # (a render's --seek: Seeks)
        # (what the keys play on each track, wherever they were aimed)
        follow_keys(@frame, count)

        # Controllers move their bound knobs on their frames (one binding
        # an event: ControllerLayer), after changes (a learn landing here
        # takes this span's controls)
        no_knobs = no_knobs?
        dispatch_controls(@frame, count) unless no_knobs

        # (a reused copy, taken under the lock: every span; dropouts-2)
        players = (@span_player_list ||= [])
        @mutex.synchronize { players.clear; @players.each_value { |p| players << p } }
        @span_players = players # for Strip#asleep_reads
        @span_graphs = nil
        players.each { |p| wake_ringing_clips(p) if !p.started && p.start < to }
        # Graphs waiting to start keep in step with shared nodes (see Strip;
        # before the knobs, whose cables read some)
        note_cables
        catch_up_waiting(players)

        # What the timeline does in this span, for all who ask it, knobs first
        note_bend(count, per_sample)
        # Knobs move before anything reads them (see Knobs)
        no_knobs ? (drop_wire_order if @wire_order) : advance_knobs(@frame, count)
        # Clocks: variable-speed cells (see Clocks)
        begin_clock_span(count)

        # Plan rebuilds finished elsewhere land here, between blocks, and
        # graphs rendered in this span defer theirs (see Plan::Rebuild)
        deferral = plan_deferral
        # (finished builds install in what the last buffer left of its
        # time: Plan::Deferral#apply)
        deferral&.apply(@load && @load < 1 ? (1 - @load) * count / sample_rate : (@load ? 0.0 : nil))
        Thread.current[:mb_sound_plan_deferral] = deferral

        # Held places stay held, graphs started meanwhile too
        hold_timeline_nodes if paused

        mix = span_mix(count)
        begin_cue_span(count)
        playing = !players.empty? || queued_start?
        routed = @routed_span = routed?
        if routed
          # Buses, sends, and readers: dependency order (see Buses)
          render_routed(players, mix, from, to, per_sample, count, @frame, playing)
        elsif @stems
          render_players_with_stems(players, mix, from, to, per_sample, count, @frame)
        else
          players.each do |p|
            render_player(p, mix, from, to, per_sample, count)
          end
        end

        # Graphs kept for #resume or #undo keep their shared nodes in step
        read_kept_graphs(@frame + count)
        # MIDI out graphs no longer read end their notes (see MidiOuts)
        end_midi_out_span(@frame + count) if @midi_outs

        # (starts that only wait for a hold leave the timeline where it
        # is: see #timeline_idle?)
        moving = !paused && ((playing && !(players.empty? && timeline_idle?)) || keep_time)
        if moving
          whole_notes = to - from
          @transport.advance_span(from, to, whole_notes)
          note_schedule_ran_frame(from, to, per_sample)
        end
        end_clock_span(count, whole_notes, moving)
        @span_end_pos = @transport.position # (the timeline before a seek; see #keep_schedule_ran_frame)
        # Pre-chain master gain (the default; see #master_gain_post?)
        # (in place on this span's own mix buffers when the kernel takes
        # them: the same float products as Numo's c * gain)
        if !@master_gain_post && @master_gain != 1
          g = @master_gain
          i = 0
          while i < mix.length
            c = mix[i]
            mix[i] = c * g unless Kernels.scale(c, g)
            i += 1
          end
        end
        apply_master_trim(mix, count) # the pre-effects trim knob, if made (see Master#master_trim_knob)
        begin_bus_read(0) if routed # master chains reading buses or players
        mix = process_master(mix, from, to, per_sample, count, playing: playing, seeked: seeked)
        # (without a master chain the mix itself leaves the span: callers
        # keep what #process_buffer returns, so it can't be the reused one,
        # except on the render thread; see #process_buffer)
        mix = mix.map(&:dup) if !@reuse_mix && mix.equal?(@span_mix_bufs)
        end_cue_span(mix, count) # the phones mix (see Cue)
        @midi_export&.span_done(@frame, count, from, moving ? to : from, per_sample)

        @frame += count
        # A moving tempo is read for the next frame now, so changes landing
        # between buffers (console lines) and inside spans (take replays at
        # other buffer sizes) see the same tempo (see TempoChanges)
        tempo_cell(1) if moving && @transport.tempo_moves?
        @transport_record = transport_record_for(moving)
        mix
      ensure
        @knob_frame = nil
        # (knobs hold for plans' C reads only while this span renders: a
        # copy read between spans, the render pane's, reads them in Ruby;
        # Knob#plan_param_state)
        end_knob_spans
        Thread.current[:mb_sound_span] = old_span
        Thread.current[:mb_sound_plan_deferral] = old_deferral
      end
      private :render_span

      # Where this Session's plan rebuilds happen instead of Plan.rebuilds
      # (nil: as Plan.rebuilds says).  A slot swap's warm-up sandbox defers
      # them to the next span (see Slots#warm_slot_swap), so the new
      # content's unfused first buffers run there, as they do live while
      # the rebuild runs in the background.
      attr_accessor :plan_rebuilds

      # The Plan::Deferral for plan rebuilds in this span, or nil to rebuild
      # at once (see Plan.rebuilds: by default a realtime Session's render
      # thread defers them).
      def plan_deferral
        case @plan_rebuilds || Plan.rebuilds
        when :inline
          nil
        when :auto
          return nil unless @realtime && Thread.current.equal?(@thread)

          @plan_deferral = nil if @plan_deferral&.mode != :thread
          @plan_deferral ||= Plan::Deferral.new(@render_lock)
        when :background
          @plan_deferral = nil if @plan_deferral&.mode != :thread
          @plan_deferral ||= Plan::Deferral.new(@render_lock)
        when :next_span
          @plan_deferral = nil if @plan_deferral&.mode != :next_span
          @plan_deferral ||= Plan::Deferral.new(@render_lock, mode: :next_span)
        end
      end
      private :plan_deferral

      # The Plan::Deferral for plan rebuilds on this thread now (see
      # #plan_deferral; nil: rebuild at once), for rebuilds started outside
      # a graph's own block (Plan.start_rebuild from a member cable's poll,
      # Knob::MemberCable#fused?).
      def plan_deferral_now
        plan_deferral
      end

      # The Plan::Deferral this Session's renders defer plan rebuilds to
      # (stats and specs), or nil before one did.
      def plan_deferral_used
        @plan_deferral
      end

      # The span's mix buffers, zeroed: reused from span to span, since a
      # master chain reads the mix and returns its own buffers (the mix
      # leaves the span only without one; see #render_span; alloc-2).
      def span_mix(count)
        bufs = @span_mix_bufs
        if bufs.nil? || bufs.length != @channels || bufs.any? { |b| b.length != count || b.frozen? || !b.is_a?(Numo::SFloat) }
          return @span_mix_bufs = Array.new(@channels) { Numo::SFloat.zeros(count) }
        end
        bufs.each { |b| BufferHelper.zero(b) }
        bufs
      end
      private :span_mix

      # Whole notes per output sample at the transport's tempo (exact;
      # kept until the tempo or the output rate changes).
      def span_per_sample
        @transport.whole_notes_per_frame(output.sample_rate)
      end
      private :span_per_sample

      # The span a Session is rendering on this thread (frame and timeline
      # position of its first sample, whole notes per sample, whether the
      # timeline moves, and the sample rate), or nil outside a render.
      # Taps use it to stamp what they see with the Session clock
      # (MIDI::Stream#spy; Span#stamp).  Read it, don't keep it: it changes
      # every span.
      Span = Struct.new(:session, :frame, :pos, :per_sample, :moving, :sample_rate, :run) do
        # A Stamp for the sample +offset+ frames into the span.
        def stamp(offset = 0)
          Stamp.at(moving ? Sequence::Transport.position_at(pos, offset, per_sample) : pos, session.transport, frame: frame + offset)
        end

        # The session frame that holds timeline position +time+ (the span's
        # first on a timeline that stands).
        def frame_of(time)
          moving ? frame + ((time - pos) / per_sample).round : frame
        end
      end

      def self.span
        Thread.current[:mb_sound_span]
      end

      # Stops the background and scheduler threads and closes the output.
      def close
        return if @closed
        @closed = true
        begin
          ExitClose.unregister(self)
          Reconnector.forget(self)
          @output.release_writer if @output.respond_to?(:release_writer) # (a virtual clock's; NullOutput)
          @thread&.join(5)
          MB::Sound::UI::Yielding.unfollow(@thread) if @thread && defined?(MB::Sound::UI::Yielding) # (yielders stop following it)
          @output.end_stream if @output.respond_to?(:end_stream) # (DeviceOutput: no concealment of the end)
        ensure
          begin
            close_recordings # (after a Ctrl-C or an error there too: a recording is never cut short)
          ensure
            close_rest # (after a Ctrl-C in that wait, which comes once it is over)
          end
        end
      end

      # Returns true if #close was called.
      def closed?
        @closed
      end

      private

      # The end of #close: what closes after the recordings.
      def close_rest
        midi_inputs.each_value { |m| m.input = nil unless m.replaying? }
        @scheduler.close
        @plan_deferral&.close
        @audio_stats&.close
        @output&.close
        close_file_readers
        # (the graphs stay; see Strip.structure_check)
        check_structure! if Strip.structure_check
      end

      # Remembers the inputs among +nodes+ (a graph's nodes, from #add)
      # that read from a process (FFMPEGInput's ffmpeg: file_input, a
      # played file), so #close can close them (fix-batch-1106).
      def note_file_readers(nodes)
        nodes.each { |n| @file_readers[n] = true if n.is_a?(IOInput) && n.runs_command? && !n.closed? }
      end

      # Closes every input noted by #note_file_readers that is still open
      # (#close, after the render thread ended): a graph cut short (a stop,
      # until(), a replacement) left its ffmpeg blocked on a full pipe until
      # the GC closed the pipe, a process (and its memory) per cut-short
      # file for as long as the GC took (fix-flaky-1104 found 19 in a
      # suite run).  Graphs the closed Session played can't play on in it;
      # one played in another Session too ends there with the file.  While
      # the Session runs, a cut-short graph stays open for #resume and
      # #undo (design/notes/audio_io.md).
      def close_file_readers
        list = []
        @file_readers.each_key { |r| list << r }
        list.each do |r|
          next if r.closed?
          begin
            r.close
          rescue StandardError
            nil # (a reader cut short may end on SIGPIPE; nothing left to tell anyone)
          end
        end
      end

      # Starts a graph built by #add at timeline position +start+, handing
      # over from the graph it replaces (applied by the change queue).
      def add_now(name:, input:, description:, timeline_nodes:, start:, fade:, explicit_fade:, carry: nil, clip: nil, spill: false, container: nil, aside: nil)
        @mutex.synchronize {
          # (a carrying rebuild's player that hasn't played yet stands in for
          # the one it replaced, which stopped on its frame: it is replaced
          # as that one would have been)
          replacing = @players.each_value.any? { |p| p.name == name && p.current? && p.heard? }

          # A carrying rebuild (a bind's, a build knob's) replaces only the
          # graph it was built from: if that one ended, stopped, or was
          # replaced (a scene's launch) before the rebuild landed, it is
          # dropped (carry-1: starting it played the track's clip again, a
          # one-shot from its start, or put the old clip back over the
          # launch; SessionFuzz's :carry relation)
          cur = nil
          if carry
            cur = @players.each_value.find { |p| p.name == name && p.current? }
            return if cur.nil? || !cur.input.equal?(carry.old_input)
          end

          @stopped.delete(name)
          # A replacement crossfades over the declick time (5 ms, exact
          # frames, like undo's restores; ux-r3 item 5: a hard cut between
          # two unrelated graphs clicked), unless given a fade (0: cut)
          fade = replacing ? (replace_declick ? Fades::DECLICK : nil) : @fade_in unless explicit_fade

          # Carried state (see Carry): the old graph has played up to this
          # frame (the change split the buffer here); when every stateful
          # node matched and moved, the new graph continues its samples (a
          # cut).  With +spill+ :release its notes end as at a stop (keys that
          # come over a one-shot that rings: Arrangement::OneSynth#rings_on?).
          # Else, with spill-over (+spill+: a rebuild or a new
          # instrument; carry-1, the maintainer's "Adopt + spill"), the old
          # graph rings out under the new one with its notes choked on the
          # frame (Tails; when every voice carried, its voice state goes
          # back to fresh and the new graph cuts in, so only what didn't
          # move rings on: a reverb of another size, its tail), and without
          # it (or a graph without clips to stop) the two crossfade over the
          # declick time.
          # (a muted player asleep since its mute holds that moment's state:
          # its replacement starts fresh, as before)
          # (or the carried player of a rebuild that landed on this frame,
          # before it played: it holds the state carried into it; see #add's
          # +follows+)
          carried_from = carry && @players.each_value.find { |p| p.name == name && p.current? && p.heard? && !p.asleep && p.input.equal?(carry.old_input) }
          spiller = nil
          if carried_from
            carry = carry.landed # (which voices go on: Carry::Voices)
            # (spill-over only where something can't carry: an unfit pair or
            # a kind that starts fresh; voices that changed alone crossfade)
            if !carry.full? && (carry.uncarried > 0 || carry.left > 0) && spill && spillable?(carried_from)
              spiller = carried_from
              voices = carry.matched == carry.stateful && carry.changed == 0
              broke = carry_apply(name, carry, give_back: voices, at: start)
              # (the old voices choke over Envelope::CHOKE_TIME while the new
              # ones fade in as long)
              fade = voices && !broke ? nil : Envelope::CHOKE_TIME.seconds
            else
              broke = carry_apply(name, carry, at: start)
              carried_from.handed = true
              alone = carry.voices_alone? && !broke # (one reader of the old Synths)
              Carry.hand_over(carry, Fades::DECLICK_SECONDS) if alone
              # (else the declick crossfade: the nodes that start fresh)
              fade = (carry.full? || alone) && !broke ? nil : Fades::DECLICK
            end
            @last_carry = carry
          elsif carry
            # (one asleep, muted or held, has nothing to carry but the clip it
            # plays next: a clip launched there, before an `fx`, was lost)
            carry.adopts.each { |o, n| n.play_clip_of(o) if n.is_a?(MIDI::ClipSource) }
          elsif spill
            spiller = @players.each_value.find { |p| p.name == name && p.current? && p.heard? && spillable?(p) }
            fade = Fades::DECLICK if spiller.nil? && replacing && fade.nil?
          end

          # Hand over from the graph being replaced at the new start time
          after = nil
          @players.each_value do |p|
            next unless p.name == name && p.current?
            if p.equal?(spiller)
              start_ringing(p, start, choke: spill != :release, stay: spill == :release, spill: true, holds: carry&.unfit&.filter_map { |o, _| o if o.respond_to?(:hold_tail) })
              @spills += 1
              after = p.serial if carry
            elsif p.heard?
              p.stop_at = start
              p.fade_out = fade
              after = p.serial if carry
            else
              @players.delete(p.serial)
            end
          end

          np = start_player(name: name, input: input, description: description, timeline_nodes: timeline_nodes, start: start, fade: (fade unless cur), after: after,
                            carried: carried_from && [carried_from.start, carried_from.launch, @transport.generation].freeze, clip: clip, container: container, aside: aside)
          if carried_from && (q = @players[@next_serial]) && q.name == name
            # (a carried player goes on as the old one: from its start and
            # launch, so a seek back before the swap doesn't leave it
            # waiting; at its fader, mute ramps, and CUE levels, so a mute
            # landing on the same frame ramps on; and in its fade-in, over
            # which the crossfade goes)
            q.start = carried_from.start
            q.launch = carried_from.launch
            copy_player_fields(q, carried_from, fade.nil? ? CARRIED_CUT_FIELDS : CARRIED_PLAYER_FIELDS)
            q.swap_in = fade if fade
          elsif cur && (q = @players[@next_serial]) && q.name == name
            # (one muted, or still to begin, has no state to carry, but its fade)
            copy_player_fields(q, cur, CARRIED_FADE_FIELDS)
          end
          # (a player that handed its state over on a cut plays no frame
          # after the swap, even if a seek on the same frame moves the
          # timeline back before it: it is retired here; one crossfading out
          # plays its fade)
          if carried_from&.handed && fade.nil?
            @players.delete(carried_from.serial)
            note_retired(carried_from)
          end
          np
        }
      end

      # Copies player +from+'s +fields+ into player +to+ (copies of mutable
      # values: Levels and ramps aren't shared).
      def copy_player_fields(to, from, fields)
        fields.each do |f|
          v = from[f]
          to[f] = v.nil? || v.frozen? ? v : v.dup
        end
      end

      # Every node of the graphs of +nodes+ (a graph's outputs): each
      # output, then its graph, outputs in order (repeats left in), as
      # #add lists them once for its preparations.
      def graph_nodes(nodes)
        GraphNode.graphs(nodes)
      end

      # True if #adopt_knobs redirected one of the graph's knobs to the
      # session's (+joined+, its result, has a knob that isn't among
      # +found+, the graph's nodes), so its readers now read another Knob.
      def knobs_redirected?(joined, found)
        return false if joined.empty?
        ids = {}.compare_by_identity
        found.each { |n| ids[n] = true if n.is_a?(GraphNode::Knob) }
        joined.each_value.any? { |k| !ids[k] }
      end

      # True if player +p+ can spill over (see #add_now): its graph has clip
      # sources to stop, and falls silent when they do.  One with a source that
      # sounds by itself (`c.tone.saw`, with no envelope) would drone on under
      # the graph in its place for Master::MAX_TAIL_SECONDS, up to 6 dB louder
      # together: the two crossfade instead.
      def spillable?(p)
        p.timeline_nodes.any? { |n| n.is_a?(MIDI::ClipSource) } && !(p.input.respond_to?(:drones?) && p.input.drones?)
      end

      # Has the graphs playing as +name+ looked at again before a change that may
      # let them ring out (GraphNodeInput#look_at_drones), on the thread that
      # makes the change.
      private def look_at_drones(name)
        @mutex.synchronize { @players.each_value.select { |p| p.name == name }.map(&:input) }.each { |i| i.look_at_drones if i.respond_to?(:look_at_drones) }
      end

      # True if the current player named +name+ has started and can spill
      # over (see #spillable?; Warming#warm_spill).
      def spillable_name?(name)
        @mutex.synchronize { @players.each_value.any? { |p| p.name == name && p.current? && p.heard? && spillable?(p) } }
      end

      # True if a Synth of the current player named +name+ has a voice
      # sounding (see Warming#warm_spill).
      def voices_sounding?(name)
        p = @mutex.synchronize { @players.each_value.find { |x| x.name == name && x.current? } }
        !p.nil? && p.input.synths.any? { |s| s.allocator.active_count > 0 }
      end

      # Stops (or starts fading out) the players named +name+ at +time+, or
      # now if +time+ is nil or has passed (applied by the change queue).
      def remove_now(name, fade:, time:, ring: false, keys: false)
        time = nil if time && time <= @transport.position

        @mutex.synchronize {
          matches = @players.values.select { |p| p.name == name }
          matches.each do |p|
            # (a player that handed its state to a carrying rebuild stops on
            # the swap frame whatever comes: the rebuilt one stands in for it)
            next if p.handed

            p.keep = true if p.current? && p.name.is_a?(Symbol)

            # Another stop takes over from ringing out (the clips stay
            # silent until the player is retired)
            p.ring.active = false if p.ring && !ring

            if ring && p.ring
              # Already ringing out
            elsif ring && p.current? && (p.heard? || (time && p.start < time))
              unless start_ringing(p, time || @transport.position, keys: keys)
                stop = time || @transport.position
                p.stop_at = MB::M.min(p.stop_at || stop, stop)
                p.fade_out = stop_fade(RING_DRONE_FADE)
                p.fading_out = false
              end
            elsif ring && !p.current?
              # Being replaced: it stops at its replacement's start as before
            elsif time
              if !p.heard? && p.start >= time
                # It would never have played
                @players.delete(p.serial)
                note_retired(p)
                keep_stopped(p)
              else
                p.stop_at = MB::M.min(p.stop_at || time, time)
                p.fade_out = fade
              end
            elsif fade && p.heard?
              # Fade from wherever the player is now, even if it was already
              # being replaced or faded (a rebuilt player that hasn't played
              # yet stands in for the one it replaced)
              p.stop_at = MB::M.min(p.stop_at || @transport.position, @transport.position)
              p.fade_out = fade
              p.fading_out = false
            else
              @players.delete(p.serial)
              note_retired(p)
              keep_stopped(p)
            end
          end
          @order.delete(name) unless matches.empty?
          matches.any?
        }
      end

      # Starts a stopped player again at +start+ (applied by the change
      # queue).
      def resume_now(name, start:, fade:)
        @mutex.synchronize {
          # A player still ringing out comes back as it is (see Tails)
          next name if revive_ringing(name, start)
          # So does one still fading out after a stop (#revive_fading)
          next name if revive_fading(name, fade)

          p = @stopped[name]
          next nil if p.nil? || @players.each_value.any? { |o| o.name == name && o.current? }

          @stopped.delete(name)
          start_player(
            name: name,
            input: p.input,
            description: p.description,
            timeline_nodes: p.timeline_nodes,
            start: start,
            fade: fade,
            container: p.container,
            aside: p.aside
          )
        }
      end

      # The player named +name+ that a stop is fading out (or will fade
      # out: its stop time not reached yet), not replaced by a newer graph
      # and not ringing out, or nil.  Called with @mutex held.
      private def fading_player(name)
        return nil if @players.each_value.any? { |o| o.name == name && o.current? }
        p = @players.each_value.select { |x| x.name == name }.max_by(&:serial)
        p && p.keep && p.fade_out && !p.handed && !p.ring ? p : nil
      end

      # Revives player +name+ while a stop fades it out (knobs-pane-keys-1
      # round 2, the maintainer's 2026-11-21 "If I can stop a track ..., I
      # should also be able to resume it"; the tracks pane's Space during a
      # four-bar fade): the stop is cancelled, and its gain turns around
      # from where it is up to full over +fade+ bars (the resume's fade-in;
      # the declick when nil), on the resume's landing sample.  Its graph
      # never stopped, so clips play on in phase and nothing restarts.
      # Returns the player, or nil if none is fading (or, with +input+, an
      # undo's, none that plays that graph).  Called with @mutex held.
      private def revive_fading(name, fade, input: nil)
        # (with +input+ whatever started since, and stops now: `bg` over the
        # fade, and both undone)
        p = input ? @players.each_value.find { |x| x.name == name && x.input.equal?(input) && x.fade_out && !x.current? && !x.handed && !x.ring } : fading_player(name)
        return nil if p.nil?
        p.stop_at = nil
        p.fade_out = nil
        p.keep = false
        if p.fading_out || p.ramp
          frame = @landing_frame || @frame
          p.ramp = Fades::Ramp.after(p.ramp, p.gain, 1.0, frame, fade_length(fade, output.sample_rate.to_f))
          p.fading_out = false
        end
        @order.delete(name)
        @order << name
        p
      end

      # Shortens a graph description for #players.
      def shorten(text, max = 60)
        text.length > max ? "#{text[0, max - 3]}..." : text
      end

      # Creates and registers a Player.  Called with @mutex held.  Returns
      # the name.
      def start_player(name:, input:, description:, timeline_nodes:, start:, fade:, after: nil, carried: nil, clip: nil, container: nil, aside: nil)
        start_player_spies(name, input) # (readers' spies; see Buses)
        @failed_players.delete(name)
        @let_go.delete(name)
        @next_serial += 1
        @players[@next_serial] = Player.new(
          serial: @next_serial,
          name: name,
          input: input,
          description: description,
          start: start,
          launch: start,
          timeline_nodes: timeline_nodes,
          started: false,
          slow_warned: false,
          gain: fade ? 0.0 : 1.0,
          ramp: nil,
          fade_in: fade,
          fading_out: false,
          entry: @next_serial,
          keep: false,
          # (beside the mix a solo elsewhere doesn't count: Aside)
          strip_level: aside && !@muted.include?(name) ? 1.0 : initial_strip_level(name),
          strip_ramp: nil,
          asleep: false,
          ring: nil,
          cue: initial_cue_levels(name, aside), # (see Cue)
          aside: aside,
          carried: carried,
          clip: clip,
          container: container,
          trim: version_trim(name, input)
        )
        @midi_export&.player_started(@players[@next_serial])

        # A carrying rebuild's player takes the place of the one it
        # replaces (+after+, its serial), in the players' order and the mix
        # order, so the mix sums in the same order (carry-1: floats summed
        # in another order differed by an ulp)
        if after && @players.key?(after)
          moved = @players.delete(@next_serial)
          entries = @players.to_a
          @players.clear
          entries.each do |k, v|
            @players[k] = v
            @players[@next_serial] = moved if k == after
          end
          return name if @order.include?(name)
        end

        @order.delete(name)
        @order << name
        name
      end

      # Keeps a stopped player for #resume if it was marked to be kept.
      # Called with @mutex held.
      def keep_stopped(p)
        end_ring(p)
        return unless p.keep
        if @let_go.key?(p.name)
          @let_go[p.name]&.player = p
          return
        end
        # A player started under the name since supersedes it, as #add_now
        # drops a kept one when it starts one (fix-bufsize-1107: a stop
        # landing inside a span retired its player after the span's start
        # had already started the relaunch, so at 367 frames the stopped
        # player was kept beside the one playing, and later commands
        # found it; SessionFuzz seed 394532)
        return if @players.each_value.any? { |o| o.name == p.name && o.serial > p.serial }
        @stopped.delete(p.name)
        @stopped[p.name] = p
      end

      # Names of players that are playing, waiting to start (also in the
      # change queue), or fading out.  Called with @mutex held.
      def names_in_use
        (@players.each_value.map(&:name) + @changes.select { |c| START_KINDS.include?(c.kind) }.map(&:subject)).uniq
      end

      # Removes one player by serial number, e.g. when it ends.  If +keep+ is
      # true and the player was stopped with #remove, it is kept for #resume.
      #
      # +at+ is the session frame after the player's last sample (its
      # #read_to unless given: a graph that ended inside a read ends where
      # its data did), kept as #sound_end_frame.
      def retire(p, keep: false, at: nil)
        e = at || p.read_to
        @sound_end_frame = e if e && e > @sound_end_frame
        @midi_export&.player_retired(p, e)
        @mutex.synchronize {
          end_ring(p)
          @players.delete(p.serial)
          note_retired(p)
          keep_stopped(p) if keep
          @order.delete(p.name) unless @players.each_value.any? { |o| o.name == p.name }
        }
        sounds_changed! if p.container
      end

      # Converts something playable into an Array of GraphNodes, one per
      # channel (see Playable.graph: graphs, bundles, Arrays, files,
      # samples, clips, instruments, ...).
      def to_nodes(sound)
        Playable.nodes(sound, sample_rate: output_open? ? sample_rate : 48000) # (without opening the output)
      end

      # Sets each node to the session's sample rate (see #sample_rate) if it
      # runs at another rate, so it plays at the right speed and its timeline
      # nodes count samples like the transport.  A node that can't change
      # its rate (e.g. a file input) is resampled instead.
      def match_rate(nodes)
        rate = sample_rate
        nodes.map { |n|
          next n if n.sample_rate == rate
          # (a node that a container took: `bg :a, $m.oversample(2)`, `bg :b, $m`)
          n = n.get_sampler if n.instance_variable_get(:@internal_tee)&.keeps_rate?
          next n if n.sample_rate == rate
          next n.resample(rate) unless n.respond_to?(:sample_rate=)

          begin
            n.sample_rate = rate
            n
          rescue GraphNode::SampleRateHelper::SampleRateSupportError, NotImplementedError
            n.resample(rate)
          end
        }
      end

      # Returns the timeline position in whole notes where a change at
      # launch point +point+ (a LaunchPoint, or nil for the default) lands,
      # counting from #now (a scheduled block's time inside one).
      # +timeline_nodes+ give :clip its clips.  +default+ is the alignment
      # used when +point+ gives neither +at:+ nor +on:+ (also after +in:+): :auto
      # (the default) for :now if nothing is playing or waiting to start
      # and :bar otherwise, an +on:+ value, or nil for none (and nil, right
      # away, if +point+ gives nothing).
      def launch_time(point, timeline_nodes = [], default: :auto)
        point ||= LaunchPoint::NONE
        point = LaunchPoint.on(point) if point.is_a?(Symbol)
        default = @players.empty? && !queued_start? ? :now : :bar if default == :auto
        replay = Session.context&.replaying?
        point.resolve(now: now, transport: @transport, default: default, clip_grid: -> { clip_grid(timeline_nodes) }, replay: replay, old_points: @old_points)
      end

      # The time between moments when every timeline-aligned looping clip
      # is at its start (the least common multiple of their lengths), or a
      # bar if that is too long or there are no such clips.
      def clip_grid(timeline_nodes)
        lengths = timeline_nodes.grep(MIDI::ClipSource).map(&:clip).select { |c| c.looping? && !c.launch_aligned? }.map(&:length)
        lengths = lengths.concat(timeline_nodes.grep(Sequence::Tween).filter_map(&:loop_length)).uniq
        return @transport.bar_length if lengths.empty?

        lcm = lengths.reduce { |a, b| Rational(a.numerator.lcm(b.numerator), a.denominator.gcd(b.denominator)) }
        if lcm > @transport.bar_length * MAX_CLIP_LAUNCH_BARS
          warn "Clips only line up every #{(lcm / @transport.bar_length).round(2)} bars; starting on the next bar instead"
          return @transport.bar_length
        end

        lcm
      end

      # Renders player +p+'s part of a span into +mix+ (see #play_player).  Its
      # graph has then read every frame of the span, whatever kept it silent for
      # some or all of them (Strip#read_on_to).
      def render_player(p, mix, from, to, per_sample, count, stem: nil)
        play_player(p, mix, from, to, per_sample, count, stem: stem)
        # (one not started yet: Strip#catch_up_waiting; one that has left the
        # players: Strip#read_kept_graphs)
        read_on_to(p, @frame + count) if p.started && @players.key?(p.serial)
      rescue => e
        p.read_to = nil # not kept in step (see Strip#read_kept_graphs)
        retire(p)
        raise if @raise_errors
        player_failed(p, e)
      end

      # Renders one player into +mix+, starting it partway through the buffer
      # if its launch time falls there, stopping it partway through if it is
      # being replaced, and removing it when it ends or raises an error.
      #
      # The player's strip (contract K7) runs in order: the fade ramp (in,
      # out, and across replacements), then the mute/solo level (see
      # Strip).  Ramps start on the exact sample of their time.  A player
      # that is silent because of a mute or solo sleeps (isn't rendered)
      # until it is unmuted.
      #
      # +stem+ (stems with routing; see Buses#render_routed) gets the
      # player's main out wherever it goes.
      def play_player(p, mix, from, to, per_sample, count, stem: nil)
        if p.start >= to && !live_while_paused?(p, from)
          # (a started graph waiting for its start again after a backward
          # seek: clocks keep running meanwhile; see Clocks)
          p.waited = true if p.started
          return
        end

        rate = output.sample_rate.to_f
        base = @frame

        # A graph launched at time t starts on the sample whose window
        # [i, i + 1) holds t, where Notes nodes put an edge at t (see
        # Notes::Node), so a clip launched on its first note keeps it, and a
        # replaced graph stops before that sample
        offset = 0
        unless p.started
          offset = MB::M.max(Sequence::Transport.frame_at(p.start, from, per_sample), 0)
          start = Sequence::Transport.position_at(from, offset, per_sample)
          if p.carried
            # A carrying rebuild's graph goes on as the one it replaced (its
            # start and launch, #add_now): its timeline nodes start from that
            # graph's start, and a seek back before the rebuild plays it as
            # that one would have played (carry-1; SessionFuzz's :carry
            # relation)
            if p.carried[2] != @transport.generation
              # (a seek landed after the rebuild, before its graph played:
              # the replaced graph would have jumped there, ending its notes
              # in progress and chasing the new position's; fix-fuzz-1106,
              # SessionFuzz seed 773017: a rebuild and a seek on one frame)
              p.timeline_nodes.each { |n| n.carry_seeked if n.respond_to?(:carry_seeked) }
            end
            p.timeline_nodes.each { |n| n.start_at(start, origin: p.start, launch: p.launch, transport: @transport) }
          else
            p.timeline_nodes.each { |n|
              n.begin_again if n.respond_to?(:begin_again)
              n.start_at(start, origin: start, launch: p.launch, transport: @transport)
            }
            p.start = start
          end
          p.started = true
          if p.fade_in
            p.ramp = Fades::Ramp.new(0.0, 1.0, base + offset, fade_length(p.fade_in, rate))
            p.fade_in = nil
          end
          if p.swap_in
            p.swap = Fades::Ramp.new(0.0, 1.0, base + offset, fade_length(p.swap_in, rate))
            p.swap_in = nil
          end
          align_grids(p, base + offset)
          catch_up_kept(p, base + offset) # a graph kept since it stopped
          catch_up_started(p, offset) # a graph that waited to start
        end

        if p.waited || p.start > from
          # The timeline jumped back before its start (in an earlier span,
          # or just before it in this one): it plays again from the sample
          # holding its start, as on its first start (a clipless graph
          # started at the span's start before omnibus16, so a 367-frame
          # replay played it up to a buffer early), and clocked clips and
          # loops resync to their clocks there.  Its timeline nodes restart
          # there too when its start is a span's first sample: a waiting
          # graph isn't read, so a loop the seek placed at the seek's target
          # would play from there, behind the timeline by the time it
          # waited (batch-fixes-1030: a scene's loop starting on an
          # 800-frame buffer's edge after `seek 3` played a beat late, on
          # time at 367 frames; SessionFuzz seed 766010)
          waited = p.waited
          p.waited = false
          offset = MB::M.max(Sequence::Transport.frame_at(p.start, from, per_sample), 0)
          again = Sequence::Transport.position_at(from, offset, per_sample)
          if offset > 0 || waited
            p.timeline_nodes.each { |n| n.start_at(again, origin: p.start, launch: p.launch, transport: @transport) }
          end
          p.timeline_nodes.each { |n| n.clock_resync(again) if n.respond_to?(:clock_resync) }
        end

        fade_for_ring(p) if p.ring&.active && p.ring.stop_frame.nil? && p.stop_at && (p.stop_at < to || (p.stop_at <= from && to == from))
        ringing = p.ring&.active && !p.fade_out
        # (on a paused transport, from == to: a stop landing there is due;
        # TransportPause)
        if p.stop_at && (p.stop_at < to || (p.stop_at <= from && to == from))
          if ringing
            # Stops its notes on the exact sample of its stop time, then
            # rings out (see Tails)
            begin_ring(p, base, MB::M.max(Sequence::Transport.frame_at(p.stop_at, from, per_sample), offset)) if p.ring.stop_frame.nil?
          elsif p.fade_out
            # Fades out from the exact sample of its stop time
            unless p.fading_out
              stop_idx = MB::M.max(Sequence::Transport.frame_at(p.stop_at, from, per_sample), offset)
              start_fade_out(p, base + stop_idx, p.fade_out, rate)
            end
          elsif p.stop_at <= from
            return retire(p, keep: p.keep)
          end
        end

        frames = count - offset
        frames = MB::M.min(frames, Sequence::Transport.frame_at(p.stop_at, from, per_sample) - offset) if p.stop_at && !p.fade_out && !ringing
        # A fade out ends on its last frame: the graph stops there, not at
        # the end of the buffer holding it, so its state when kept (resume,
        # undo, a scene bringing it back) and what `only:` sidechain spies
        # inside it wrote are the same at any buffer size (batch-fixes-1030:
        # a scene's faded-out kit fed its kick's tail to `duck(:t1, only:
        # :kick)` up to a buffer longer; SessionFuzz seed 766044)
        if p.fading_out && p.ramp && p.ramp.to <= 0 && (at = p.ramp.arrival(base + offset, base + offset + MB::M.max(frames, 1)))
          frames = MB::M.min(frames, at - base - offset)
          if frames <= 0
            p.gain = 0.0
            p.ramp = nil
            return finish_player(p, false, base + offset)
          end
        end
        return retire(p, keep: p.keep) if frames <= 0

        # A muted player has nothing to ring out
        return retire(p, keep: p.keep) if ringing && p.ring.stop_frame && (p.asleep || (p.strip_level <= 0 && p.strip_ramp.nil?))

        # A player that a sidechain reads keeps rendering while muted, from
        # the frame its first reader reads it (Buses#bus_read_from: a
        # reader bound ahead of its graph's start doesn't count before
        # then), waking here if it slept before
        sidechained = false
        read_from = nil
        reader_from = nil
        if @routed_span && bus_source?(p.name)
          read_from = bus_read_from(p.name, from, to, per_sample, offset)
          read_from = nil if read_from && read_from >= offset + frames
          reader_from = read_from
          sidechained = !read_from.nil? && read_from <= offset
        end
        # So does a player with a pre-mute send on (Buses#pre_mute_from),
        # from the frame it is switched on (for one launched from CUE, the
        # frame its MAIN share ramps in: Cue#cue_main_from)
        pm = nil
        if @routed_span && (pm_route = route_of(p.name)) && pm_route.taps?
          pm = pre_mute_from(pm_route, offset, frames)
          pm = cue_main_from(p, base, pm, offset + frames) if pm && p.cue
          if pm && (read_from.nil? || pm < read_from)
            read_from = pm
            sidechained = read_from <= offset
          end
        end
        if sidechained && p.asleep
          wake_pos = Sequence::Transport.position_at(from, offset, per_sample)
          p.timeline_nodes.each { |n| n.start_at(wake_pos, origin: p.start, launch: p.launch, transport: @transport) }
          p.asleep = false
        end

        # Sleeping (muted) players aren't rendered until their unmute ramp
        # starts or a reader starts reading them (on that frame); then their
        # clips catch up with the timeline
        if !sidechained && (p.asleep || (p.strip_level <= 0 && p.strip_ramp.nil?))
          wake = p.strip_ramp && p.strip_ramp.to > 0 ? MB::M.max(p.strip_ramp.start - base, offset) : nil
          wake = read_from if read_from && (wake.nil? || read_from < wake)
          if wake.nil? || wake >= offset + frames
            p.asleep = true
            fade_ramp(p, base + offset, frames) # keeps fades moving while asleep
            return finish_player(p, false, base + offset + frames)
          end

          if p.asleep || wake > offset
            wake_pos = Sequence::Transport.position_at(from, wake, per_sample)
            p.timeline_nodes.each { |n| n.start_at(wake_pos, origin: p.start, launch: p.launch, transport: @transport) }
            p.asleep = false
          end
          frames -= wake - offset
          offset = wake
        end
        sidechained ||= !read_from.nil?

        # A mute ramp ending in this buffer: the graph stops on the ramp's
        # last frame (not the end of the buffer), so free-running
        # oscillators sleep at the same point whatever the buffer size
        asleep_after = 0
        if p.strip_ramp && p.strip_ramp.to <= 0 && !sidechained
          silent_from = p.strip_ramp.arrival(base + offset, base + offset + frames)
          if silent_from && silent_from <= base + offset
            p.strip_level = 0.0
            p.strip_ramp = nil
            p.asleep = true
            fade_ramp(p, base + offset, frames)
            return finish_player(p, false, base + offset + frames)
          end
          if silent_from
            asleep_after = base + offset + frames - silent_from
            frames -= asleep_after
          end
        end
        # A player holding as a whole while the transport is paused (see
        # TransportPause) stops on the last frame of its fade out, as at a
        # mute ramp's end, and isn't rendered until the resume
        if p.pause_whole && asleep_after == 0
          pr = p.pause_ramp
          silent_from = pr.nil? ? (p.pause_level.to_f <= 0 ? base + offset : nil) : (pr.to <= 0 ? pr.start + pr.length : nil)
          if silent_from && silent_from <= base + offset
            p.pause_level = 0.0
            p.pause_ramp = nil
            return
          elsif silent_from && silent_from < base + offset + frames
            asleep_after = base + offset + frames - silent_from
            frames -= asleep_after
          end
        end
        # A muted player kept awake only by a pre-mute send stops on the
        # frame the send turns off (Buses#pre_mute_off_at), as at a mute
        # ramp's end, so it sleeps at the same point at any buffer size
        if pm && reader_from.nil? && asleep_after == 0 && p.strip_level <= 0 && p.strip_ramp.nil?
          off = pre_mute_off_at(pm_route, offset, frames)
          if off && off > offset && off < offset + frames
            asleep_after = offset + frames - off
            frames -= asleep_after
          end
        end

        routed = @routed_span
        # A ringing tail is read in pieces that end where its quiet stretch
        # would: it sleeps having rendered exactly to that sample, so a
        # revived graph (a scene relaunching the track) continues from the
        # same state at any buffer size (omnibus13: kits revived after a
        # ring-out differed by buffer size, SessionFuzz seed 1194)
        quiet = ringing && p.ring.stop_frame ? p.ring.quiet : nil
        total = frames
        while true # (not loop do: its break and return allocated an imemo per player per buffer)
          frames = total
          if quiet
            ending = quiet.ends_at - base
            if ending <= offset
              return ring_slept(p, base + offset, rate) if ring_over?(p, base + offset)
              ending = quiet.ends_at - base
            end
            frames = ending - offset if ending < offset + frames
          elsif p.ends_after
            # Waiting for its ending nodes: read in pieces ending on the
            # sleep grid, where they are asked (see Tails#end_after)
            g = ((base + offset) / QuietRun::GRID + 1) * QuietRun::GRID
            frames = g - (base + offset) if base + offset + frames > g
          end
          last = frames == total

          read_on_to(p, base + offset)
          begin_bus_read(offset, p.name) if routed
          # Knob readers and MIDI input taps in the graph read from this
          # player's first frame (see GraphNode::Knob#clock_frame and
          # #player_frame)
          t = MB::U.clock_now
          gc = GC.stat(:time)
          begin
            @knob_frame = base + offset if @knob_frame
            @player_frame = base + offset
            @reading_player = p
            data = p.input.read(frames)
          ensure
            @knob_frame = base if @knob_frame
            @player_frame = nil
            @reading_player = nil
          end
          elapsed = MB::U.clock_now - t
          p.cpu = (p.cpu || 0.0) + elapsed if @ui_feed
          check_speed(p, Session.without_gc(elapsed, gc), frames)
          p.read_to = base + offset + frames
          read_on_to(p, p.read_to + asleep_after) if last # the rest of the buffer after a mute ramp

          if data.nil? || data.empty? || data.all? { |d| d.nil? || d.empty? }
            retire(p, at: base + offset)
            return
          end
          data = finite_data(data, p)
          @version_ears&.[](p.input)&.hear(data, frames)

          # A ringing tail stops on the sample where it has been quiet long
          # enough, or fades out once it has rung too long
          rung_out = false
          if quiet
            cap_ring(p, base + offset + frames, rate)
            keep = follow_ring(p, data, base + offset, frames, rate)
            if (keep < frames || quiet.ends_at <= base + offset + frames) && ring_over?(p, base + offset + keep)
              rung_out = true
              frames = keep
              return ring_slept(p, base + offset, rate) if frames == 0
            end
          end

          # The strip (contract K7): fade, then level and pan (Faders), then
          # mute/solo; readers hear it pre-fader, before the mute (+reader+
          # below: its fade and key level; Faders#reader_levels)
          fade = fade_ramp(p, base + offset, frames)
          if p.swap
            sl = swap_ramp(p, base + offset, frames)
            fade = fade ? fade * sl : sl
          end
          if p.pause_ramp || (p.pause_level && p.pause_level < 1)
            pl = ramp_levels(p, :pause_level, :pause_ramp, base + offset, frames)
            fade = fade ? fade * pl : pl if pl
          end
          level = fader_levels(p, base + offset, frames)
          gain = fade ? (level ? fade * level : fade) : level
          strip = ramp_levels(p, :strip_level, :strip_ramp, base + offset, frames)
          ramp = gain ? (strip ? gain * strip : gain) : strip
          # The route: CUE gets its share, MAIN the rest (see Cue)
          main = nil
          if p.cue
            ramp = cue_route(p, data, ramp, offset, frames, base + offset)
            main = @cue_main
          end
          # The strip's pre-fader and pre-mute tap points, for a route with
          # such sends (Faders#pre_fader_levels; +ramp+ is the post-fader one)
          pre = pre_mute = nil
          if routed && route_of(p.name)&.taps?
            pre = pre_fader_levels(fade, strip, main)
            pre_mute = pre_fader_levels(fade, nil, main)
          end
          # The pan, with the level (Faders#pan_gains): each side of a
          # stereo mix gets its own post-fader product; readers and
          # pre-fader sends hear the player before it (pre-pan)
          pans = nil
          if mix.length == 2 && (pg = pan_gains(p, base + offset, frames))
            pans = pan_ramps(p, ramp, pg, frames)
          end

          if routed
            reader = bus_tapped?(p.name) ? reader_levels(p, fade, level, base + offset, frames, route_of(p.name)&.trigger) : nil
            deliver_player(p, data, ramp, mix, stem, offset, frames, reader: reader, pre: pre, pre_mute: pre_mute, pans: pans)
          else
            c = -1
            while (c += 1) < mix.length # (no each_with_index: an imemo per player per buffer)
              m = mix[c]
              d = data[c % data.length]
              next if d.nil? || d.empty?
              d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
              len = MB::M.min(d.length, frames)
              r = pans ? pans[c] : ramp
              @audio_stats&.add(p.name, c, d, base + offset, len, r) # (a copy for the per-second levels)
              @track_scope&.add(p.name, c, d, base + offset, len, r) # (`plot :bass`)
              # (Kernels.add_at: the same float steps without views)
              next if Kernels.add_at(m, offset, d, len, r)
              d = d[0...len]
              d = d * r[0...len] if r
              m[offset...(offset + len)] = m[offset...(offset + len)] + d
            end
          end

          return ring_slept(p, base + offset + frames, rate) if rung_out

          # Its ending nodes ended (asked on the grid): it rings out from
          # here until quiet (see Tails#end_after)
          quiet = start_quiet_ring(p, base + offset + frames) if p.ends_after && !quiet && (base + offset + frames) % QuietRun::GRID == 0 && p.ends_after.all?(&:ended?)

          # A short read means the graph ended (GraphNodeInput pads a short
          # read to the frames asked for: its #data_length says where the
          # graph ended, so the player ends on its last sample, not a buffer
          # later)
          real = p.input.respond_to?(:data_length) ? MB::M.min(p.input.data_length, data_length(data)) : data_length(data)
          ended = real < frames || data.any? { |d| d.nil? || d.length < frames }
          if last || ended
            finish_player(p, ended, base + offset + frames, to: to, end_frame: ended ? base + offset + real : nil)
            break
          end
          offset += frames
          total -= frames
        end
      end

      # Carries Carry::Plan +carry+ into player +name+'s rebuilt graph
      # (Carry.apply).  A node whose state won't go over is reported (once a
      # landing; raised with raise_errors:), and the sound goes on: true then,
      # so the two graphs crossfade rather than cut.
      def carry_apply(name, carry, **options)
        errors = []
        Carry.apply(carry, **options, failed: @raise_errors ? nil : ->(e, node, fresh) { errors << [e, node, fresh] })
        return false if errors.empty?

        e, node, fresh = errors[0]
        more = errors.length > 1 ? " (and #{errors.length - 1} more)" : ''
        warn "Player #{name.inspect}: #{node}#{more} #{fresh ? 'started fresh, as its state' : 'may have lost its place, as its state'} didn't carry over: " \
             "#{e.class}: #{e.message}\n\t#{e.backtrace&.first(5)&.join("\n\t")}"
        true
      end

      # Says that player +p+ stopped with error +e+, how to play it again,
      # and the error's first frames, and remembers the error for #resume
      # (sf2-friction-1: after a player died, `resume :x` returned nil
      # without a word, and nothing said that `bg :x` brings a track back).
      def player_failed(p, e)
        @mutex.synchronize { @failed_players[p.name] = "#{e.class}: #{e.message.lines.first.to_s.strip}" } if p.name.is_a?(Symbol)
        warn "Player #{p.name.inspect} (#{p.description}) stopped with an error: #{e.class}: #{e.message}#{failed_hint(p.name)}\n\t#{e.backtrace&.first(5)&.join("\n\t")}"
      end

      # How to play player +name+ again after it stopped with an error
      # (" (...)"), or '' for unnamed players: a track plays its clip again
      # from its next launch point with `bg :x` (or a scene playing it);
      # an armed track's monitor comes back with `arm`; other players start
      # anew from their graph (an error leaves nothing to resume).
      def failed_hint(name)
        return '' unless name.is_a?(Symbol)
        if (track = Session::Name.monitored(name))
          " (disarm #{track.inspect}, then arm #{track.inspect} starts its monitor again)"
        elsif @arrangement&.tracks&.key?(name)
          " (bg #{name.inspect} plays it again from its next launch point, as a scene playing it does; it can't resume)"
        else
          " (bg #{name.inspect}, graph starts it anew; it can't resume)"
        end
      end

      # Aligns the grids of the Synths in player +p+'s graph with the
      # Session's frames (see Synth#align_grid), +frame+ being the player's
      # first frame.
      def align_grids(p, frame)
        synths =
          if p.input.respond_to?(:synths)
            p.input.synths
          else
            nodes = p.input.respond_to?(:nodes) ? p.input.nodes : []
            GraphNode.graphs(nodes).uniq.grep(Synth)
          end
        synths.each do |n|
          n.exact_lanes = true if @exact_lanes
          n.align_grid(frame)
        end
      end

      # Retires a player after a buffer if it ended, was cut off by its
      # replacement, or has faded out; puts a fully muted player to sleep.
      # +frame+ is the session frame after its last rendered sample.
      #
      # +end_frame+: where a graph that ended stopped (the frame after its
      # last sample).
      def finish_player(p, ended, frame, to: nil, end_frame: nil)
        read_on_to(p, frame) # (one that slept)

        # A replaced graph ends at its replacement's start unless it is
        # fading; a fade out ends at silence
        cut = to && p.stop_at && p.stop_at < to && !p.fade_out && !p.ring&.active
        faded = p.fading_out && p.ramp.nil? && p.gain <= 0

        if ended
          retire(p, at: end_frame)
        elsif cut
          retire(p, keep: p.keep)
        elsif faded
          note_rung_out(p, frame, output.sample_rate) if p.ring&.active
          retire(p, keep: true)
        elsif p.strip_level <= 0 && p.strip_ramp.nil? && !(@routed_span && (bus_source?(p.name) || pre_mute_on?(p.name)))
          # (not a source a reader reads, or one with a pre-mute send on at
          # the span's end: it renders on, waking only where it starts)
          p.asleep = true
        end
      end

      # The longest channel of a player's read (+data+), in frames.
      def data_length(data)
        n = 0
        data.each { |d| n = d.length if d && d.length > n }
        n
      end

      NO_TAPS = [].freeze

      # Calls each #add_tap block with the mix, removing blocks that raise.
      def call_taps(mix)
        # (a reused copy, taken under the lock: no Array a buffer)
        taps = @mutex.synchronize { @taps.empty? ? NO_TAPS : (@taps_copy ||= []).replace(@taps) }
        taps.each do |t|
          t.call(@heard_taps&.key?(t) ? drawn_with_aside(mix) : mix)
        rescue => e
          remove_tap(t)
          warn "Removed a mix tap that raised #{e.class}: #{e.message}"
        end
      end

      # Warns once if a player takes most of the time available for its
      # buffer, which means it will soon cause dropouts for every player.
      def check_speed(p, elapsed, frames)
        return unless @realtime && !p.slow_warned && Session.speed_warnings

        load = sustained_load(p, elapsed, frames)
        if load
          p.slow_warned = true
          warn "Player #{p.name.inspect} (#{p.description}) is taking #{(100 * load).round}% of its audio buffer time; it may cause dropouts"
        end
      end

      # +elapsed+ seconds minus the garbage collection since GC.stat(:time)
      # was +gc+ (ms): the slow-player warnings judge a player by its own
      # work.  A GC pause lands in whichever player allocates when it
      # starts (ux-fix-1 item 21: one 13-23 ms pause in a 16.7 ms buffer was
      # most of a 10-buffer average on the slower Mac), so it named players
      # that weren't slow.
      def self.without_gc(elapsed, gc)
        [elapsed - (GC.stat(:time) - gc) / 1000.0, 0.0].max
      end

      # The render thread's Ruby priority (the highest): a thread at
      # priority 0 gives up the GVL at a timer tick (every 10 ms with
      # RUBY_THREAD_TIMESLICE=10) whenever another thread wants it, so
      # while the scheduler thread built the next scene, a tick landing
      # inside a player's read handed the GVL over for a whole slice
      # (ux-fix-2: drums reads of 0.7 ms CPU took 10.7 ms, named by the
      # slow-player warning on the slower Mac).  At 3 it keeps the GVL
      # through eight ticks of running, longer than any buffer's work (the
      # scheduler thread runs at Scheduler::THREAD_PRIORITY, -3).
      RENDER_THREAD_PRIORITY = 3

      # Buffers to ignore when a player or chain starts (resamplers and other
      # nodes are much slower on their first buffers).
      SLOW_WARMUP_BUFFERS = 5

      # Spans (buffers, or the parts one is cut into) to average when deciding
      # whether a player is too slow.
      SLOW_WINDOW = 10

      # Records how long +record+ (a player or master chain with a +loads+
      # field) took for a span of +frames+, returning its share of the time the
      # last SLOW_WINDOW spans play if that is over 75% after SLOW_WARMUP_BUFFERS
      # and a full window, or nil.  Time over time, not the mean of the spans'
      # shares: a tempo change lands on a frame of its own, and a span of one frame
      # costs most of what a buffer does ("531% of its audio buffer time", his
      # take of 2026-12-27, for a pad at a few percent).
      def sustained_load(record, elapsed, frames)
        record.loads ||= { buffers: 0, recent: [], frames: [] }
        record.loads[:buffers] += 1
        return nil if record.loads[:buffers] <= SLOW_WARMUP_BUFFERS

        recent = record.loads[:recent]
        lengths = record.loads[:frames]
        recent << elapsed
        lengths << frames
        if recent.length > SLOW_WINDOW
          recent.shift
          lengths.shift
        end
        return nil if recent.length < SLOW_WINDOW # one spike isn't sustained

        average = recent.sum * output.sample_rate / lengths.sum
        average > 0.75 ? average : nil
      end

      # Starts the background rendering thread if it isn't running.
      def start_thread
        return if @thread&.alive?
        return if Reconnector.waiting?(self) # (it starts the thread once the output is back)
        first = @thread.nil?

        # The console measures what it plays (AudioStats.console)
        self.audio_stats = AudioStats.console if @realtime && AudioStats.console && @audio_stats.nil?

        @thread = Thread.new do
          # Scheduled like audio work, so a busy machine (e.g. waking the
          # screen, other processes) doesn't starve the renderer: realtime
          # below the sound card thread on Linux, the time-constraint
          # policy on macOS (RenderPriority; again for each new thread:
          # `latency`, `use_output`, reconnects)
          RenderPriority.apply(output, frames: buffer_size)

          render_loop # (until closed, or until the output goes away: Reconnect)
        rescue StandardError, ScriptError => e # (whoever waits for the sound reads why: PlaybackEnd)
          @render_error = e
          warn "Background session stopped with an error: #{e.class}: #{e.message}"
        ensure
          MB::Sound::UI::Yielding.unfollow(Thread.current) if defined?(MB::Sound::UI::Yielding)
        end
        @thread.name = 'MB::Sound::Session'
        @thread.priority = RENDER_THREAD_PRIORITY
        # Yielders (graph warm-ups, the scheduler, painters, previews) hand
        # the GVL to this thread from its first buffer.  They followed it
        # only once a painter's frame saw it, so a new Session's first
        # play (after `latency :low`, `use_output`, live MIDI's switch)
        # had its warm-up worker run whole 10 ms timeslices against the
        # render thread: the writer found room and then waited 6-12 ms for
        # the GVL, and :low's 11 ms queue ran dry (fixes-19).
        MB::Sound::UI::Yielding.follow(@thread) if defined?(MB::Sound::UI::Yielding)

        # Generator cycles are computed ahead on the scheduler thread
        # while this session renders (Scheduler#background starts that
        # thread on first use).  The scheduler joined Ahead only when its
        # thread started for a scheduled block, so a console session with
        # nothing scheduled (`track`, `bg`, `swap`) computed every new cycle
        # of a generator on the render thread, 0.3-0.9 ms at 128 frames
        # for the drum beats (bg-latency-2).
        Generative::Ahead.attach(@scheduler)

        # Stop the thread and close the output cleanly at exit (held
        # weakly: an at_exit block would keep this Session and every graph
        # it played alive until exit), this one first: an output that replaced
        # the first (`latency :low`) closed while the thread still wrote, which
        # printed "Background session stopped with an error: IOError: This
        # output is closed" at the maintainer's exit (2026-12-23)
        # (a recording may have registered it before its output opened: anew,
        # so that it closes before the output and what that opened)
        ExitClose.unregister(self) if first
        ExitClose.register(self)
        ExitClose.close_after(@output, self)
      end

      # The bar number (counting from 1) of a timeline position.
      def bar_of(position)
        @transport.bar_at(position).floor
      end
    end
  end
end
