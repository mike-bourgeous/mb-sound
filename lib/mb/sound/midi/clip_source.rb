module MB
  module Sound
    module MIDI
      # A Source that plays a Sequence::Clip at the tempo of a Transport:
      # each clip event becomes a note-on and a note-off Event on
      # +:channel+, with the event's velocity (0..1, kept exact) and value
      # (usually a note number, but any Numeric or a Pitch is passed through
      # as the Event's note).  Note-offs have the default release velocity.
      #
      # It follows the timeline as a Sequence::TimelineNode: looping clips
      # play in phase with the transport's timeline, launch-aligned looping
      # clips (Clip#loop with +align: :launch+) and non-looping clips play
      # from their start where the graph launched (or where #swap_clip
      # brought them in).  When the timeline jumps (seek, rewind), timeline
      # loops follow the new position; a launch-aligned loop keeps its
      # anchor, playing the same cycle phase relative to its launch point it
      # would have played without the jump (before the launch point, the
      # cycles leading up to it); a non-looping clip moves to the jump's
      # distance from the graph's launch (before it: silence until then).  The tempo is read
      # at each #read, so a reader at sample rate r that reads one buffer at
      # a time gets each edge on the sample where it falls at the tempo of
      # that buffer (the same samples as the old ClipNode renderers; see
      # spec/support/clip_node_reference.rb).  Clip#stream, Clip#notes, the
      # Clip output methods, and Clip#synth play clips through this class,
      # and Session#swap finds it in graphs to swap clips.
      #
      # Example:
      #     src = MB::Sound::MIDI::ClipSource.new(seq(C4, E4, G4).n8.loop)
      #     src.read(0, 0.5)   # C4 on at 0, off and E4 on at 0.25 (120 BPM)
      class ClipSource
        include Source
        include Sequence::TimelineNode
        # (in a rebuilt graph it plays on from the replaced source's place:
        # #carry_adopt)
        node_traits memory: :none, timeline: :events, carry: :adopt

        # The Clip being played.
        attr_reader :clip

        # The clip it was made for, which a swap leaves as it was.
        attr_reader :written_clip

        # The graph nodes (knobs, tempo LFOs) the steered generator clips
        # this source has played read (Sequence::Clip#param_nodes): every
        # clip's since the source was made, so the graph's node set changes
        # only when a swapped-in clip brings new ones (announced with
        # Plan.changed), never when a clip leaves (a ring-out's silent
        # clip, a swap back).
        def param_nodes
          @param_nodes
        end

        # How this source plays its own clip after #carry_adopt, as #keep_clip
        # has it; nil if it goes on with the clip of the one it replaces.
        attr_reader :keeps_clip

        # The controller of a spill-over's choke (see #ring_out).
        ALL_SOUND_OFF = 120

        # Whether a keyed clip's notes move into the session key
        # (Sequence::Keyed; true unless a bake reads the clip, or a lock
        # reads its keys, MIDI::Stream#lock).
        attr_accessor :follow_key

        # The MIDI channel given to the clip's events: 0-based, as on the
        # wire (Event#channel); Clip#stream takes it 1-based.
        attr_reader :channel

        # Read spans the clip's edges can't land in take a quiet path:
        # integer frame counts against the next possible edge's frame
        # (see #read_events).  Off only for specs comparing it with the
        # full read (MIDI::ClipSource.quiet_reads = false).
        class << self
          attr_accessor :quiet_reads
        end
        self.quiet_reads = true

        # +follow_key+ false plays a keyed clip's notes as written (a bake
        # reading it on its own transport; see #key_notes).
        def initialize(clip, channel: 0, transport: nil, follow_key: true)
          raise ArgumentError, "Expected a Clip (got #{clip.class})" unless clip.is_a?(Sequence::Clip)
          @swapped = false
          @clip = clip
          @written_clip = clip
          @follow_key = follow_key
          @key_chains = nil # (see #key_note_on)
          @key_clip = nil # (see #clip_written_key)
          @written_key = nil
          @param_nodes = clip.param_nodes.freeze
          @channel = channel
          @transport = transport
          @clip_position = 0r
          @origin = 0r
          @graph_origin = nil
          @swap_anchor = nil
          @pending_swap = nil
          @early = true
          @ahead = 0r
          @read_from = @read_clip_from = @read_wnps = @read_ahead = nil # (see #steering)
          @node_type_name = 'MIDI Clip'

          # Set later by Source, TimelineNode, and the methods below (here so
          # every source has one instance variable layout; see
          # GraphNode::IvarPreset)
          @graph_node_name = @feedback_sources = nil
          @named = nil
          @timeline_origin = nil
          @position = nil
          @generation = @jumped_at = nil
          @jump_pending = nil
          @chase = nil
          @sounding = nil
          @timeline_paused = nil
          @timeline_launch = nil
          @flam_lead = nil
          @flam_rate = nil
          @ring_clip = nil
          @flam_start = nil
          @flam_to = nil
          @flam_queue = nil
          @flam_window = nil
          @fills_at = nil
          @clock = nil        # (clocked clips; see #clock_start)
          @clock_ctx = nil
          @clock_anchor = nil
          @clock_origin = nil
          @clock_scale = nil
          @clock_graph = nil
          @quiet_frame = nil  # (quiet reads; see #read_events)
          @quiet_rate = nil
          @quiet_wnps = nil
          @quiet_clip = nil
          @lazy_from = nil
          @carried_early = nil # (see #carry_adopt)
          @carried_origin = nil
          @carried_moved = false # (true: @carried_sounding is of other notes, #hand_notes_over)
          @keeps_clip = nil # (see #keep_clip)
          @line_root = nil
          @stands_for = nil
          @lands_at = nil # (see #lands)
          @past = nil # (see #past)
          @played_from = nil # (where on the timeline what plays began: a start, a seek, a swap)
          @choke_swap = nil # (see #ring_out)
          @join_in = false # (see #join_in)
          @carried_sounding = nil
          @content_from = nil # (see #chase_at_position)
          @hold_state = nil # (nil, :pending, :held; see #timeline_hold)
          @catch_up = nil # (see #timeline_start)
          @seeks = nil # (the transport's seek generation at the last start)
          @presents = @behind = nil # (Source#present)
          @preparers = nil # (see #prepare_with)
          @port = Session::Hands.building&.port_for(clip) # (see #port)
          @ring_stay = false
          @ring_from = nil # (where #ring_out landed, stream time)
          @ring_choke = false
          @ring_keys = false
          @legato_session = @legato_name = @legato_seen = @legato_outer = nil # (see Legato)
          @slide_to = nil # (see #slid_to?)
          @legato_knob = @legato_left = @legato_now = @open = @chain = @ending = nil
        end

        # What the keys play here beside the clip, for a source on the clip
        # of a track (Session::Hands::Port), else nil.
        attr_reader :port

        # See Source#read; with the keys of the track (#port).
        def read(from, to)
          return super if @port.nil? || @port.idle?
          at = MB::M.max(from.to_r, position)
          sounding = @sounding&.dup
          events = super
          return events unless to.to_r > at
          @port.merge(events, sounding, at, position, ring: @ring_clip && @ring_from, last: @ring_keys, choke: @ring_choke)
        end

        # See Source#chase: none while keys are down (#port), whose notes the
        # held values are then.
        def chase
          c = super
          c && @port&.down_after?(c.time) ? nil : c
        end

        # Adds +preparer+ (an object with #cover(clip), e.g. a
        # Sampler::Reach) to be told of every clip #prepare_clip announces,
        # so it can get ready for the clip off the render thread.
        def prepare_with(preparer)
          @preparers ||= []
          @preparers << preparer unless @preparers.any? { |p| p.equal?(preparer) }
          self
        end

        # Gets the preparers (see #prepare_with) ready for every key, on the
        # calling thread: the keys of a track can play any (a sampled kit has
        # tables only for what its clips play; Arrangement::OneSynth).
        def prepare_keys
          @preparers&.each { |p| p.cover((0..127).to_a) } if @port
        end

        # Gets the preparers (see #prepare_with) ready for +clip+, which a
        # swap will play here (Session#swap calls this on its own thread
        # before the swap is queued: a drum kit builds the tables of the
        # clip's new keys there, not in the buffer where the swap lands).
        #
        # With +at:+ (the timeline position, whole notes, where the clip
        # will start playing here: a swap's time, or a new graph's launch)
        # and +epoch:+ (the playing Session's, Session#epoch), a generator
        # clip also makes what its first reads need, so the buffer where
        # the change lands only reads it (Sequence::Clip#pregenerate;
        # bg-latency-2): Session#swap and Arrangement#start_track call it
        # so.  Returns the number of results made then (0 for clips on a
        # clock, and clips that generate nothing).
        def prepare_clip(clip, at: nil, epoch: 0)
          @preparers&.each { |p| p.cover(clip) }
          return 0 if at.nil? || @clock || clip.clocking

          time = at.to_r + @ahead
          origin = clip_origin(clip, time, time)
          clip.pregenerate(time - origin, origin: origin, epoch: epoch)
        end

        # Holds while the transport is paused (Session::TransportPause): the
        # first read after the hold sends note-offs for the sounding notes
        # at its start (a Jump), and the clip position stops until the
        # release, so the clip continues from the same place without
        # playing the released notes again (their note-ons are behind it;
        # their own note-offs are dropped as not sounding).
        def timeline_hold_mode
          :native
        end

        def timeline_hold(on, fade_frames: 0)
          if on
            @hold_state ||= :pending
          else
            @hold_state = nil
          end
          self
        end

        def timeline_held?
          !@hold_state.nil?
        end

        # The current clip position in whole notes (a Rational).
        def clip_position
          return @clip_position unless @lazy_from
          # Quiet reads since stream time @lazy_from moved it at one tempo
          @clip_position + Sequence::TempoMap.whole_notes_for(position - @lazy_from, @quiet_wnps)
        end

        # Puts the clip playing now on +clock+ unless it has a clock of its own (see
        # Sequence::Clocked.apply, PlaybackMethods#bg's +clock:+).
        def reclock(clock)
          @clip = @clip.clocked(clock) unless @clip.clocking
          self
        end

        # Resyncs a clocked clip to its clock at timeline time +time+ (the
        # stream's next read starts there; see Session#render_player).
        def clock_resync(time)
          return self unless @clock

          time += @ahead
          at = reading_at(time)
          clock_start(time, at ? position - transport.seconds_of(at - time) : position, fresh: false)
          self
        end

        # The Clock the playing clip follows (see Clip#clocked), or nil
        # for clips on the session's timeline.
        def clock
          @clock
        end

        # How far ahead of the timeline this source plays, in whole notes
        # (0 by default; negative plays behind it).  Every timeline time
        # given to it (#start_at, #swap_clip, #ring_out) counts this much
        # later, so the clip's notes sound this much early, and a change
        # handed over at time t - ahead happens at clip time t.  Set by
        # Arrangement tracks with +lead:+ or +nudge:+ (a pad whose slow
        # attack should peak on the downbeat, drums pushed or pulled a
        # few ms).
        attr_reader :ahead

        # Sets #ahead (whole notes; Rational).
        def ahead=(whole_notes)
          raise ArgumentError, "ahead must be a number of whole notes (got #{whole_notes.inspect})" unless whole_notes.is_a?(Numeric) && whole_notes.real?
          @ahead = whole_notes.to_r
        end

        # The default flam spacing (seconds) when flam-marked note-ons play
        # early (see #play_flams_early), or nil (the default: they play on
        # their step).
        attr_reader :flam_lead

        # Plays flam-marked note-ons (Seq::Step#flam) early by their flam
        # spacing (+spacing+ seconds for marks without their own time),
        # rounded to whole samples at +sample_rate+, so a drum kit's grace
        # stroke (Drums::Flams plays it on the note-on and the main hit the
        # spacing later) comes before the step and the main hit lands on it
        # (drums-3, 2026-10-13: the maintainer heard the delayed main hits
        # as out of time).  The clip is read ahead by the longest spacing to
        # find them.  A flam within that spacing of a launch, a jump, or a
        # swap (where reading ahead couldn't see it) plays on its step with
        # the main hit late, as from live MIDI.  Set by drum kits for the
        # clips they play; nil turns it off.
        def play_flams_early(spacing, sample_rate: 48000)
          @flam_lead = spacing && MB::Sound::Length.seconds(spacing).to_f
          raise ArgumentError, "A flam spacing is over 0 seconds (got #{spacing.inspect})" if @flam_lead && !(@flam_lead > 0)
          @flam_rate = sample_rate.to_r
          reset_flams
          self
        end

        # See Sequence::TimelineNode#start_at; times count #ahead later.
        def start_at(time, origin: time, launch: origin, transport: nil)
          return super if @ahead.zero?
          super(time.to_r + @ahead, origin: origin.to_r + @ahead, launch: launch.to_r + @ahead, transport: transport)
        end

        # Switches to playing +clip+ when the timeline reaches +time+ (whole
        # notes; at the start of the next read if nil), keeping every node
        # reading this source.  A looping clip plays in phase with the
        # timeline; a non-looping clip plays from its start.  Notes in
        # progress get note-offs at the swap, and held values chase the new
        # clip's note (see Source#chase).  Replaces any earlier swap that
        # hasn't happened yet.  Used by Session#swap.  The switch happens at
        # the exact time rather than the next sample, so for non-looping
        # clips the new clip's edges can land up to one sample earlier than
        # the old ClipNode's did.
        def swap_clip(clip, time: nil)
          raise ArgumentError, "Expected a Clip (got #{clip.class})" unless clip.is_a?(Sequence::Clip)
          @swapped = true
          if @ring_clip
            # Ringing out: the clip to play again changes (see #ring_out)
            @ring_clip = clip
          else
            @pending_swap = [clip, time && time.to_r + @ahead].freeze
          end
          self
        end

        # True once a clip was swapped in: this one's times don't count from
        # the graph's start.
        def swapped? = @swapped

        # The clip waiting to be swapped in by #swap_clip, or nil.
        def pending_clip
          @pending_swap&.first
        end

        # Stops sending notes from timeline position +time+ (notes in
        # progress get note-offs there), remembering the clip to play again
        # after #end_ring_out.  Used by Session when a player rings out (see
        # Session::Tails).  With +choke+ the notes in progress are choked
        # there too (an all-sound-off, CC 120, after the note-offs: voices
        # fade over Envelope::CHOKE_TIME instead of releasing), for a
        # spill-over, whose effects ring on (Session::Tails, carry-1).
        # With +keys+, the keys down here (#port) play on until they are let go.
        # With +stay+ a one-shot that is over by then stays as it is, only its
        # effects ring: the graph has a successor, and only an undo brings it
        # back (one that is launched again needs the silence, or its voices end).
        def ring_out(time, choke: false, keys: false, stay: false)
          @ring_clip ||= pending_clip || @clip
          @pending_swap = [Sequence::Clip.silent, time && time.to_r + @ahead].freeze
          @choke_swap = choke ? @pending_swap : nil
          @ring_from = nil
          @ring_choke = choke
          @ring_keys = keys
          @ring_stay = stay
          self
        end

        # Has the notes in progress where this source starts next (or takes its
        # clip back) sound from there, partway through: a graph an undo brings
        # back in the middle of a held note.
        # +at_start+: only from the next #start_at on (another track may read it
        # first in the block where the graph comes back).
        def join_in(at_start: false)
          @join_in = at_start ? :start : true
          self
        end

        # True until the read that #join_in is for.
        def joining? = @join_in == true

        # The clip silenced by #ring_out, or nil if not ringing out.
        attr_reader :ring_clip

        # Gives back the clip silenced by #ring_out: swapped in at +time+
        # (whole notes) if given (a ringing player coming back), else right
        # away for the next #start_at (a player that went to sleep).  Without
        # +replay+ (an undo) a one-shot that was over by then stays so, in place
        # of playing from its start.
        def end_ring_out(time: nil, replay: true)
          clip = @ring_clip or return self
          @ring_clip = nil
          @port&.uncut(again: !replay)
          @choke_swap = nil
          if time && !replay && @clip.equal?(clip) && clip_over?
            @pending_swap = nil # (it was over when the ring-out began)
          elsif time
            join_in unless replay
            swap_clip(clip, time: time)
          else
            @pending_swap = nil
            @clip = clip
            @swapped = true
            note_param_nodes(clip)
            reset_flams
          end
          self
        end

        def looping?
          @clip.looping?
        end

        # True once a non-looping clip has played to its end.
        def ended?
          # (a track's keys play on)
          clip_over? && !(@port&.open? && @ring_clip.nil?)
        end

        # True once a non-looping clip has played to its end, whether or not
        # keys still play here (#port).
        def clip_over?
          # (quiet reads of a one-shot clip stop at its end: see #edges)
          !@clip.looping? && !@lazy_from && @clip_position > @clip.length
        end

        # True from a jump of the timeline until this source starts again where
        # it went: its clip position is still the one before the jump.  True too
        # before its first start (a launch on the frame where the jump lands).
        def jump_unread? = @seeks != transport.generation

        # True if this source plays a non-looping clip that has ended, or
        # will have ended by timeline position +time+ (whole notes, as given
        # to #swap_clip; nil: now), with no swap or ring-out waiting: a swap
        # landing then would never be read (the voices reading an ended clip
        # end for good; see Session#clips_over_by?).  Clocked clips are
        # estimated at the clock's current speed.
        def over_by?(time)
          return false if @ring_clip || @pending_swap || @clip.looping?
          return true if clip_over?
          return false if time.nil?
          t = transport
          remaining = Sequence::TempoMap.seconds_for(@clip.length - clip_position, clip_wnps.to_r)
          remaining <= t.seconds_of(time.to_r - t.position)
        end

        # Like #over_by?, for a source not playing yet that starts its
        # one-shot clip from the beginning at timeline position +start+
        # (whole notes; nil: now): true if the clip will have ended by
        # +time+.  False for clocked clips (their speed isn't known yet).
        def over_from_by?(start, time)
          return false if @ring_clip || @pending_swap || @clip.looping? || @clip.clocking || time.nil?
          (start || transport.position).to_r + @clip.length <= time.to_r
        end

        # The stream time at which a non-looping clip ends (estimated at the
        # current tempo), or nil for looping clips.
        def music_end
          return nil if @clip.looping? || (@port&.open? && @ring_clip.nil?)
          position + Sequence::TempoMap.seconds_for(@clip.length - clip_position, clip_wnps)
        end

        def to_s
          "#{super} #{@clip}"
        end

        # The first event of the clip as a note-on (see Source#first_note).
        def first_note
          note_event(@clip.events.first, 0r)
        end

        private

        # The clip event at the current clip position as a note-on (see
        # Source#chase).
        def chase_event
          note_event(@clip.event_at(clip_position), position)
        end

        # True if the clip event at the current clip position starts right
        # there (see Source::Chase#starts).
        def chase_starts_note?
          pos = clip_position
          e = @clip.event_at(pos) or return false
          phase = @clip.looping? && @clip.length > 0 ? pos % @clip.length : pos
          e.start == phase
        end

        # A Source::Chase for the clip event at the current clip position
        # (see Source#chase), with the event before it (around the loop) as
        # +previous+ and the stream seconds since it started at the current
        # tempo as +elapsed+.
        def chase_at(time)
          return steering(time, clip_position, nil) { chase_at_position(time) } if @clip.steered?
          chase_at_position(time)
        end

        # Runs the block with Generative::Steer.origin set to where this
        # source's clip position 0 is on the timeline, so a steered
        # generator reads its knobs at its decision points' timeline
        # positions (:clocked for a clip on its own clock), and
        # Generative::Steer.reader to this source: the read starts at stream
        # time +from+, clip position +wn_from+, moving +wnps+ whole notes a
        # second (nil: a read of one moment; #decided_at), and units are
        # decided +ahead+ whole notes sooner (a flam window: whichever read
        # of a buffer meets a unit first, the flams' or the main one).
        def steering(from, wn_from, wnps, ahead: 0)
          @read_ahead = ahead
          prev = Thread.current[:mb_steer_origin]
          prev_reader = Thread.current[:mb_steer_reader]
          @read_from = from
          @read_clip_from = wn_from
          @read_wnps = wnps
          Generative::Steer.origin = @clock ? :clocked : @origin
          Thread.current[:mb_steer_reader] = self
          yield
        ensure
          Generative::Steer.origin = prev
          Thread.current[:mb_steer_reader] = prev_reader
        end

        # The timeline position where the read going on (#steering) decides
        # the unit that starts at clip position +pos+: the clip's lead
        # before it (Clip#steer_lead: its generator's, and what it is
        # humanized by), and a flam window sooner where flams are read
        # ahead, or where the read starts when that is later (a launch, a
        # clip that was away).
        public def decided_at(pos)
          read_timeline(pos - (@clip.steer_lead || 0) - @read_ahead)
        end

        # The timeline position of clip position +pos+ in the read going on,
        # or where the read starts when that is later.
        public def read_timeline(pos)
          ahead = MB::M.max(pos - @read_clip_from, 0)
          return @read_clip_from + ahead + @origin unless @clock
          ahead = 0 if @read_wnps.nil?
          clock_timeline(ahead == 0 ? @read_from : @read_from + Sequence::TempoMap.seconds_for(ahead, @read_wnps))
        end

        # Adds the param nodes of +clip+ (see #param_nodes), announcing a
        # structure change when there are new ones.
        def note_param_nodes(clip)
          more = clip.param_nodes - @param_nodes
          return if more.empty?
          @param_nodes = (@param_nodes + more).freeze
          Plan.changed(self)
        end

        def chase_at_position(time)
          pos = clip_position
          e = @clip.event_at(pos) or return nil
          looping = @clip.looping? && @clip.length > 0
          phase = looping ? pos % @clip.length : pos
          since = phase - e.start
          since += @clip.length if since < 0 && looping
          # (the event's length from here as its length hint, like a
          # note-on read partway through its note)
          event = note_event(e, time)&.with_length_hint(Sequence::Duration.new(MB::M.max(e.sounds - since, 0r)))
          Chase.new(
            generation: @generation, time: time, event: event, starts: since == 0,
            resume: resumed?(pos, since) ? transport.seconds_of(since) : nil,
            index: @clip.event_index(pos)
          )
        end

        # True if the note that started +since+ whole notes before clip
        # position +pos+ sounded in the content playing now (Chase#resume):
        # it started at or after the clip position where this content
        # began (the launch, or the latest swap; nil after a carried start:
        # the old source's notes carry on), so an uninterrupted run would
        # have played it.  Not for clips on their own clocks (yet).
        def resumed?(pos, since)
          return false unless since > 0 && @clock.nil?
          @content_from.nil? || pos - since >= @content_from
        end

        # A note-on Event for the clip +event+ at stream +time+, or nil (its
        # note in the session key at the current position for a keyed clip:
        # chased and first notes, see #key_note).
        def note_event(event, time)
          event && Event.note_on(key_note(event.value, key_position_now), event.velocity, channel: @channel, time: time, pitch: event.pitch, flam: event.flam, reverse: event.reverse)
        end

        # The timeline position of the current clip position.
        def key_position_now
          return nil unless @follow_key && clip_written_key
          @clock ? transport.position : @clip_position + @origin
        end

        # The key the playing clip is written in (Sequence::Keyed.key_of),
        # read once per clip: never through Clip#key, which the recipe
        # recorder would record as a DSL call on every read.
        def clip_written_key
          c = @clip
          return @written_key if c.equal?(@key_clip)
          @key_clip = c
          @written_key = Sequence::Keyed.key_of(c)
        end

        # Note +value+ of the playing clip as it sounds at timeline position
        # +pos+ (seq-key-1): moved from the key the clip is written in
        # (Sequence::Keyed) into the session key there, read as generators
        # read it (Generative::KeyFollow.key_at: the key map, with key
        # changes queued to land by then); as written for atonal clips,
        # without a position, or with +follow_key+ false.
        def key_note(value, pos)
          wk = clip_written_key
          return value if wk.nil? || pos.nil? || !@follow_key || !value.is_a?(Numeric)
          k = Generative::KeyFollow.key_at(pos, transport)
          return value if wk.same?(k)
          wk.note_in(value, k, pos: pos, transport: transport)
        end

        # The note a note-on of clip note +value+ plays at timeline
        # position +pos+ (see #key_note), remembered for its note-off when
        # it moves (#key_note_off; one queue per written note, first in
        # first out, as Source#balance and Transform::NoteMap pair them),
        # so a note held across a key change ends where it started.
        def key_note_on(value, pos)
          n = key_note(value, pos)
          chains = @key_chains
          q = chains && chains[value]
          if !n.equal?(value) && n != value || (q && !q.empty?)
            chains = @key_chains ||= {}
            (chains[value] ||= []) << n
          end
          n
        end

        # The note a note-off of clip note +value+ ends (see #key_note_on).
        def key_note_off(value)
          q = @key_chains&.[](value)
          q && !q.empty? ? q.shift : value
        end

        # Seeks to +time+ seconds into the clip at the current tempo.
        # Session::Carry's adoption (NodeTraits' +carry+ :adopt): true if
        # +old+ plays the same channel.
        def carry_fits?(old)
          old.class == self.class && old.channel == @channel
        end

        # Plays on from source +old+'s place in a rebuilt graph (a bind's
        # or a build knob's carrying rebuild, carry-1): its clip (a swap may
        # have changed it since the track's clip was set), the swap waiting
        # to land, a ring-out, and the anchor of its last swap (its own clip if
        # the line gave it: #keep_clip); the Session
        # starts the rebuilt graph's timeline nodes from the old graph's
        # start and launch (Session#render_player), so the clip keeps its
        # timing there and at later seeks.  Before, a rebuild started a
        # one-shot clip again from its start and a launch-aligned loop from
        # the rebuild (SessionFuzz's :carry relation).  The old source keeps
        # its state (its graph stops).
        def carry_adopt(old)
          return if old.equal?(self) # (a line typed again on a clip that others play: it goes on)
          @port.adopt(old.port) if @port && old.port
          @swap_anchor = old.instance_variable_get(:@swap_anchor)
          @graph_origin = old.instance_variable_get(:@graph_origin)
          return carry_place(old) if @keeps_clip && old.ring_clip.nil?

          # (a silenced one gives the line's clip back when it plays again)
          @ring_clip = old.ring_clip && @keeps_clip ? @clip : old.ring_clip
          note_param_nodes(old.clip) unless old.clip.equal?(@clip)
          @clip = old.clip
          @pending_swap = old.instance_variable_get(:@pending_swap)
          @stands_for = old.stands_for
          @line_root = old.line_root
          carry_notes(old)
          shifted(old)
        end

        # Has this source, new in a rebuilt graph, play its own clip once it
        # goes on for the one it replaces (#carry_adopt): the line typed again
        # says the notes, and only what runs goes over (the clip's place, the
        # notes in progress).  +how+ is :same for a clip that reads as the one
        # playing, or :other for one with other notes.  See Session::Carry.keep_clips.
        # +root+ is the track's clip that this one is made from, if it is, and
        # +clip+ another clip to play.
        def keep_clip(how, root: nil, clip: nil)
          @keeps_clip = how
          @line_root = root
          if clip
            @clip = clip
            note_param_nodes(clip)
          end
          self
        end

        # Says at what exact timeline position (whole notes; nil: not known) the
        # rebuild lands, before #carry_adopt.
        def lands(time)
          @lands_at = time&.to_r
        end

        # The clips this source has gone on for with the line's own, newest first:
        # what a swap that was queued before the line was typed again is for.
        # Nil if it never did.
        attr_reader :stands_for

        # The track's clip that the clip it plays is made from, as #keep_clip has
        # it.
        attr_reader :line_root

        # How many clips #stands_for keeps.
        STANDS_FOR = 8

        # The notes in progress and the place of +old+, whose clip this source
        # goes on with (or one that reads as it does).
        def carry_notes(old)
          # (what +old+ carried itself, if it has yet to start: two rebuilds
          # landed on one frame)
          waits = old.instance_variable_get(:@carried_origin)
          @carried_early = old.instance_variable_get(waits ? :@carried_early : :@early)
          @carried_origin = waits || old.instance_variable_get(:@origin)
          # (its notes in progress, kept past the start's jump: their
          # note-offs, or a later jump's, end them)
          s = old.instance_variable_get(:@carried_sounding) || old.instance_variable_get(:@sounding)
          @carried_sounding = s ? s.dup : {}
          @carried_moved = old.instance_variable_get(:@carried_moved)
          @played_from = old.instance_variable_get(:@played_from)
          # (and the key moves of those notes, for their note-offs)
          chains = old.instance_variable_get(:@key_chains)
          @key_chains = chains&.transform_values(&:dup)
        end
        private :carry_notes

        # #carry_adopt for a source that keeps its clip: that clip goes on from
        # the place the old one had, where both count it alike (loops on the
        # timeline; loops from their launch; clips that play once), else it
        # starts where this lands (#lands).
        def carry_place(old)
          was = old.clip
          @stands_for = [was, *old.stands_for].first(STANDS_FOR).freeze
          carry_notes(old)
          return shifted(old) if @keeps_clip == :same

          @carried_moved = @keeps_clip == :other
          @carried_early = false # (a note played early is one in progress: #hand_notes_over)
          here = [@lands_at && @lands_at + @ahead].freeze
          if @clip.launch_aligned?
            @carried_origin = here unless was.launch_aligned? && was.clocking.nil? == @clip.clocking.nil?
          elsif @clip.looping?
            @swap_anchor = nil
            @carried_origin = 0r
          else
            @swap_anchor = nil
            @carried_origin = here if was.looping? || was.clocking.nil? != @clip.clocking.nil?
          end
        end
        private :carry_place

        # The same clip with another lead or nudge (#ahead) goes on from another
        # place of it, so its notes in progress may be others (one that the old
        # source had just played came again, and nothing ended the first).
        def shifted(old)
          return if old.ahead == @ahead
          @carried_moved = true
          @carried_early = false
        end
        private :shifted

        # What this source would have sent before stream time +time+, where a
        # rebuild lands: the notes in progress and those of the last +seconds+
        # (Stream#take_over).  Its first read goes on from there; who reads it
        # sees to the notes that sound.
        def past(time, seconds)
          @past ||= begin
            @carried_moved = false
            @key_chains = nil
            sounding = {}
            # (as #balance: the end of a note that a swap or a seek landed in,
            # which never began, is left out)
            events = (@ring_clip ? [] : past_events(time, seconds)).select { |e|
              key = [e.channel, e.note]
              n = (sounding[key] || 0) + (e.note_on? ? 1 : -1)
              n > 0 ? sounding[key] = n : sounding.delete(key)
              n >= 0
            }
            @carried_sounding = sounding.dup
            @port ? @port.past(events, sounding, time) : events
          end
        end

        # (see #past)
        def past_events(time, seconds)
          wnps = clip_wnps
          pos = clip_position
          at = ->(x) { time - Sequence::TempoMap.seconds_for(pos - x, wnps) }
          fills = @clock ? nil : ->(x) { transport.fills.names_at(x + @origin) }
          keyed = @follow_key && clip_written_key
          on = ->(e, x) {
            note = keyed ? key_note_on(e.value, @clock ? key_position_now : x + @origin) : e.value
            Event.note_on(note, e.velocity, channel: @channel, time: at.(x), pitch: e.pitch, flam: e.flam, reverse: e.reverse, length_hint: Sequence::Duration.new(e.sounds))
          }
          # (a note that began before a start, a seek, or a swap never played)
          first = @clock || @played_from.nil? ? nil : @played_from - @origin
          held = ->(x) { @clip.sounding_at(x, fills: fills).select { |_, _, s| first.nil? || s >= first }.sort_by { |_, _, s| s }.map { |e, _, s| on.(e, s) } }
          return steering(time, pos, nil) { held.(pos) } if @clip.steered?

          from = [pos - Sequence::TempoMap.whole_notes_for(Rational(seconds), wnps), first || 0, 0].max
          return held.(pos) unless from < pos

          list = held.(from)
          @clip.edges(from, pos, fills: fills).each { |x, type, e, _|
            list << (type == :on ? on.(e, x) : Event.note_off(key_note_off(e.value), channel: @channel, time: at.(x)))
          }
          list
        end
        private :past_events

        # Starts with the clip source +old+, which sleeps, would play next
        # (a rebuild of a muted player carries nothing else: Session#add_now).
        def play_clip_of(old)
          return if @keeps_clip
          clip = old.pending_clip || old.clip
          return if clip.equal?(@clip)
          @clip = clip
          note_param_nodes(clip)
          reset_flams
        end

        # Called by Session before a carried source's first start when the
        # timeline was seeked after the rebuild landed (fix-fuzz-1106,
        # SessionFuzz seed 773017): the start is then a jump, as the
        # replaced source's seek would have been, so the notes in progress
        # it took over get their note-offs, the next read plays early notes
        # like any jump, and the start's origin is worked out as a seek's.
        # The extra jump counts as the carried start's, so Notes nodes
        # holding the replaced graph's notes chase the seek's position
        # (Notes::Node#take_chase).
        def carry_seeked
          return self if @carried_sounding.nil? && @carried_origin.nil?

          @carried_origin = nil
          @carried_early = nil
          @carried_moved = false
          if (c = @carried_sounding)
            @carried_sounding = nil
            @sounding = c
          end
          jumped
          self
        end

        # Source#balance, except at a carried source's start (see
        # #carry_adopt): the start's jump ends none of the replaced source's
        # notes in progress, which this source takes over.
        def balance(events)
          if (c = @carried_sounding) && events.first.is_a?(Jump)
            @carried_sounding = nil
            @sounding = c
            events = events.drop(1)
          end
          super(events)
        end
        public :carry_fits?, :carry_adopt, :carry_seeked, :play_clip_of, :keep_clip, :past, :lands, :stands_for, :line_root

        def seek_to(time)
          set_clip_position(transport.whole_notes_of(time))
        end

        # Starts at timeline position +time+ for a graph launched at
        # +origin+ (see Sequence::TimelineNode#start_at): looping clips play
        # in phase with the timeline (clip position = +time+), non-looping
        # clips from their start at +origin+.
        def timeline_start(time, origin)
          at = reading_at(time)
          joining = @join_in == :start
          @join_in = true if joining

          # The first start of a source carrying on from a replaced one
          # (#carry_adopt): its clip where the old one had it, a swap's
          # timing included (later starts and seeks time the clip as the old
          # one would have); its start's jump ends none of the notes in
          # progress, which end with their own note-offs (#balance)
          if (c = @carried_origin)
            @carried_origin = nil
            @seeks = transport.generation
            # (one that starts here: #carry_place; so does a clip of other notes
            # that would be over, for it would never be heard)
            here = c.is_a?(Array) || (@keeps_clip == :other && !@clip.looping? && @clip.clocking.nil? && time - c >= @clip.length)
            @swap_anchor = c[0] || time if here && @clip.launch_aligned?
            unless @clip.clocking
              @graph_origin = origin
              @clock = nil
              @clock_anchor = nil
              @origin = here ? clip_origin(@clip, @swap_anchor, time) : c
              @played_from = time if here
              @content_from = nil
              set_clip_position(time - @origin)
              return jumped
            end
          end

          # A new launch (rather than a seek of the same graph) forgets the
          # anchor of an earlier swap
          fresh = @graph_origin != origin
          if at # (another graph plays this source)
            # (a start with nothing read past it may be its only graph's, run again)
            if (at != time || time != origin) && plays?(at) && goes_on?((fresh ? nil : @swap_anchor) || timeline_launch || origin, origin)
              # (the notes in progress are for the graph that comes back alone:
              # Transform::Place#join_in)
              @join_in = false if joining
              return @graph_origin = origin
            end

            @catch_up = transport.seconds_of(at - time) if at > time
            time = at if at < time
          end
          @seeks = transport.generation
          # (one that joins in the middle of a note plays that note: #past)
          @played_from = joining ? nil : time
          @swap_anchor = nil if fresh
          @port&.restart(again: joining) if fresh && c.nil? # (a stopped synth comes back without the keys it had)
          @graph_origin = origin

          if @clip.clocking
            @content_from = nil
            clock_start(time, position - (@catch_up || 0), launch: @swap_anchor || timeline_launch || origin, origin: origin, fresh: fresh || @clock_graph.nil?)
            return jumped
          end
          @clock = nil
          @clock_anchor = nil

          anchor = @swap_anchor || timeline_launch || origin
          @origin = clip_origin(@clip, anchor, origin)
          position = time - @origin
          set_clip_position(wrap_position(position))
          # Keep clip position + origin on the timeline when the position
          # wrapped (fill lookups and swap times add them; until omnibus5 a
          # launch a fraction of a sample after its first sample counted a
          # whole loop late, so fills played a loop early: night_bus_flow's
          # turn fill a bar early in both drops after the 2/4 gap)
          @origin -= @clip_position - position if @clip_position != position
          # (notes from before the launch never played: a seek or a late
          # start resumes only notes from the launch on; Chase#resume)
          @content_from = anchor - @origin
          jumped
        end

        # The timeline position of what is read next from this source, if
        # another graph plays it too (Session#source_shared?): it may have been
        # read for this span already, or further, for a resampler.  +time+ is
        # where a graph starts, which stands for the source's #present.  Nil for
        # a source that one graph has.
        def reading_at(time)
          span = Session.span
          return nil if !span&.moving || @hold_state || @ring_clip

          now = present(span.session, span.frame_of(time - @ahead), span.sample_rate)
          return nil unless span.session.source_shared?(midi_roots)
          time + Sequence::TempoMap.whole_notes_for(position - now, transport.whole_notes_per_second)
        end

        # True if what is read next is what the timeline has at +at+ (not after
        # a new #ahead=), to a millisecond.
        def plays?(at)
          return true if @clip.clocking || @clip_position.nil?

          (at - (@origin + clip_position)).abs <= transport.whole_notes_of(1/1000r)
        end

        # True if this source, played in another graph, plays the same part of
        # its clip for a graph launched at +launch+ (#clip_origin), so it goes on
        # as it is: no seek has landed since it started.
        def goes_on?(launch, origin)
          return false if @seeks != transport.generation || @clip_position.nil?
          return !@clock.nil? && @clip.looping? && !@clip.launch_aligned? if @clip.clocking

          shift = clip_origin(@clip, launch, origin) - @origin
          shift == 0 || (@clip.looping? && shift % @clip.length == 0)
        end

        # Where +clip+'s position 0 falls on the timeline for a clip
        # launched at +launch+ (exact) in a graph whose first sample starts
        # at +origin+: 0 for timeline loops, +launch+ for launch-aligned
        # loops (so loop edges stay on the musical grid), +origin+ for
        # non-looping clips (their first edge on the first sample).
        def clip_origin(clip, launch, origin)
          if clip.launch_aligned?
            launch
          elsif clip.looping?
            0r
          else
            origin
          end
        end

        # A launch-aligned loop before its anchor (after a rewind, or within
        # the sample before an off-sample launch) plays the cycles leading up
        # to it, so its position wraps into the loop.
        def wrap_position(position)
          position < 0 && @clip.launch_aligned? ? position % @clip.length : position
        end

        # Sets the clip position (ending quiet reads; see #read_events).
        def set_clip_position(pos)
          @clip_position = pos
          @lazy_from = nil
          @quiet_frame = nil
          @slide_to = nil
          legato_restart
        end

        # True if the note that starts at clip position +time+ is slid to from
        # one before it (Seq::Step#slide), and notes where +event+'s own slide
        # reaches.
        def slid_to?(event, time)
          to = @slide_to
          @slide_to = event.slid ? time + event.length : nil unless to && time <= to && !event.slid
          !to.nil? && time <= to
        end

        def read_events(from, to)
          return hand_notes_over(from) + read_on(from, to) if @carried_moved
          return read_on(from, to) unless joining? && @pending_swap.nil?
          @join_in = false
          notes_here(from) + read_on(from, to)
        end

        # A note-on for each note of the clip in progress here, at stream time
        # +time+ (see #join_in).
        def notes_here(time)
          pos = clip_position
          key_pos = key_position_now
          # (the read that follows a jump plays those a groove moved before it)
          sounding_here(time, pos, early: true).map { |e, off| note_on_here(e, off, pos, time, key_pos) }
        end

        # The clip's notes in progress at clip position +pos+
        # (Clip#sounding_at), read at stream time +time+.
        def sounding_here(time, pos, early: false)
          fills = @clock ? nil : ->(x) { transport.fills.names_at(x + @origin) }
          knob = legato_knob
          return [] if knob && @clip.played_through # (its next step is near)
          share = knob && legato_share(knob, pos, time)
          @clip.steered? ? steering(time, pos, nil) { @clip.sounding_at(pos, fills: fills, early: early, share: share) } : @clip.sounding_at(pos, fills: fills, early: early, share: share)
        end

        def note_on_here(e, off, pos, time, key_pos)
          note = key_pos ? key_note_on(e.value, key_pos) : e.value
          Event.note_on(note, e.velocity, channel: @channel, time: time, pitch: e.pitch, flam: e.flam, reverse: e.reverse, length_hint: Sequence::Duration.new(off - pos))
        end

        # The events that take the notes in progress from those of the clip
        # that played (@carried_sounding) to this one's, at stream time +time+: a
        # note both have plays on (in the key it started in), one that only the
        # old clip had ends, and one that only this clip has there starts, partway
        # through.
        def hand_notes_over(time)
          @carried_moved = false
          left = @carried_sounding.dup
          pos = clip_position
          key_pos = key_position_now
          chains = @key_chains
          @key_chains = nil
          starts = sounding_here(time, pos).filter_map { |e, off|
            was = chains&.[](e.value)
            now = key_pos ? key_note(e.value, key_pos) : e.value
            note = [(was.first if was && !was.empty?), now, e.value].compact.find { |n| left[[@channel, n]] }
            if note
              was.shift if was && was.first == note
              key = [@channel, note]
              left[key] > 1 ? left[key] -= 1 : left.delete(key)
              ((@key_chains ||= {})[e.value] ||= []) << note if note != e.value
              next
            end
            note_on_here(e, off, pos, time, key_pos)
          }
          left.flat_map { |(channel, note), count| Array.new(count) { Event.note_off(note, channel: channel, time: time) } } + starts
        end

        def read_on(from, to)
          # (a jump at this read's start ends every note in progress: their
          # key moves are forgotten, unless a carried start keeps its notes)
          @key_chains&.each_value(&:clear) if @jump_pending && @carried_sounding.nil?
          return held_events(from) if @hold_state

          # Quiet reads: a read ending at or before the frame of the next
          # possible edge (see #arm_quiet) returns nothing after comparing
          # integer frames of its end (at the rate of the stream time's
          # grid); the clip position catches up when it's next needed, at
          # the same tempo.  A new tempo or clip, a jump, or a pending swap
          # takes the full read.
          if legato_knob.nil? && (q = @quiet_frame) && !@early && @pending_swap.nil? && @clip.equal?(@quiet_clip) &&
              transport.whole_notes_per_second.equal?(@quiet_wnps)
            r = @quiet_rate
            d = to.denominator
            if r % d == 0 && to.numerator * (r / d) <= q
              @lazy_from ||= from
              return Stream::NO_EVENTS
            end
          end
          if @lazy_from
            @clip_position += Sequence::TempoMap.whole_notes_for(from - @lazy_from, @quiet_wnps)
            @lazy_from = nil
          end
          @quiet_frame = nil

          clock_resume(from) if @clip.clocking && @clock_anchor.nil?
          swap = @pending_swap

          if swap
            clip, time = swap
            split, swap_time = swap_point(from, to, time)
            if split
              out = split > from ? read_span(from, split) : []
              out = out.dup if out.frozen? # (no edges: Stream::NO_EVENTS)
              @ring_from = split if @ring_clip
              choke = @choke_swap&.equal?(swap)
              if @ring_clip && @ring_stay && clip_over?
                # (a one-shot that is over has nothing to silence: no jump, which
                # would wake every voice that rests since its end)
                @pending_swap = nil
                return out.empty? ? read_span(split, to) : out.concat(read_span(split, to))
              end
              @choke_swap = nil if choke
              @pending_swap = nil
              apply_swap(clip, swap_time, split)
              @generation = generation + 1
              @jumped_at = split
              @chase = chase_at(split)
              out << Jump.new(split)
              out << Event.cc(ALL_SOUND_OFF, 0, channel: @channel, time: split) if choke
              if joining? && @ring_clip.nil?
                @join_in = false
                out.concat(notes_here(split))
              end
              @early = true
              reset_flams(split)
              return out.concat(read_span(split, to))
            end
          end

          read_span(from, to)
        end

        # The events of a read while held (see #timeline_hold): a Jump at
        # +from+ on the first (note-offs for every sounding note), then
        # none; the clip position stays where the hold found it.
        def held_events(from)
          if @lazy_from
            @clip_position += Sequence::TempoMap.whole_notes_for(from - @lazy_from, @quiet_wnps)
            @lazy_from = nil
          end
          @quiet_frame = nil
          return Stream::NO_EVENTS if @hold_state == :held

          legato_restart

          @hold_state = :held
          [Jump.new(from)]
        end

        # The edges for stream times [from, to): on the clip's clock, or at
        # the transport's tempo.
        def read_span(from, to)
          if (c = @catch_up)
            # (notes in what was read ahead of a start: a hair late)
            @catch_up = nil
            return read_span(from - c, to).map { |e| e.time < from ? e.at(from) : e }
          end

          @clock ? clock_edges(from, to) : edges(from, to, transport.whole_notes_per_second)
        end

        # Where a pending swap for timeline time +time+ (nil: now) lands in
        # the read [from, to): [stream time, timeline time], or nil if
        # after it.
        def swap_point(from, to, time)
          if @clock
            start = clock_timeline(from)
            time ||= start
            split = time > start ? clock_stream_of_timeline(time) : from
            return nil unless split < to
            [split, MB::M.max(time, start)]
          else
            wnps = transport.whole_notes_per_second
            start = @clip_position + @origin
            time ||= start
            stop = start + Sequence::TempoMap.whole_notes_for(to - from, wnps)
            return nil unless time < stop
            split = time > start ? from + Sequence::TempoMap.seconds_for(time - start, wnps) : from
            [split, MB::M.max(time, start)]
          end
        end

        # Switches to +clip+ at timeline time +swap_time+ (stream time
        # +split+), on its clock if it has one.
        def apply_swap(clip, swap_time, split)
          @clip = clip
          @key_chains&.each_value(&:clear) # (the swap's Jump ends every note)
          note_param_nodes(clip)
          @swap_anchor = clip.launch_aligned? ? swap_time : nil
          @played_from = joining? ? nil : swap_time
          if clip.clocking
            @content_from = nil
            clock_rf = @clock ? clock_rf_of(split) : nil
            clock_start(swap_time, split, launch_rf: clock_rf, fresh: true, rf: clock_rf)
          else
            @clock = nil
            @clock_anchor = nil
            @origin = clip_origin(clip, swap_time, swap_time)
            set_clip_position(swap_time - @origin)
            # (the new clip's notes from before the swap never played)
            @content_from = @clip_position
          end
        end

        # Records a content jump (see Source#jumped); the next read plays
        # notes humanized to just before the new position (see
        # Sequence::Clip#edges's +:early+).
        def jumped
          super
          @early = true
          # (a rebuilt graph's source carrying on from a replaced one isn't
          # a jump: the old one already played notes humanized early)
          unless @carried_early.nil?
            @early = @carried_early
            @carried_early = nil
          end
          reset_flams
        end

        # Forgets flams read ahead (at a jump or swap): early note-ons for
        # steps at or after stream time +from+ (all if nil) are dropped, and reading
        # ahead starts again from the next read's position.
        def reset_flams(from = nil)
          @quiet_frame = nil # (flams read ahead; see #arm_quiet)
          @flam_start = nil
          @flam_to = nil
          @flam_queue = from ? (@flam_queue || []).select { |_e, step| step < from } : []
        end

        # The longest flam spacing of the clip (seconds): #flam_lead or a
        # longer mark's own time.
        def flam_window
          return @flam_window[1] if @flam_window && @flam_window[0].equal?(@clip)
          own = @clip.events.filter_map { |e| e.flam.is_a?(Numeric) && e.flam > 0 ? e.flam.to_f : nil }
          (@flam_window = [@clip, [@flam_lead, *own].max])[1]
        end

        # The flam-marked note-ons of clip positions [@flam_to, +look_to+),
        # queued at their early times, and the queued ones before stream
        # time +to+ (no earlier than +from+), removed from the queue.
        def early_flams(from, to, wn_from, wnps, look_to, fills)
          if @flam_to < look_to
            # (a steered clip's units read here are decided for their own
            # timeline positions, like the main read's)
            ahead = @clip.steered? ? steering(from, wn_from, wnps, ahead: Sequence::TempoMap.whole_notes_for(flam_window, wnps)) { @clip.edges(@flam_to, look_to, early: false, fills: fills) } : @clip.edges(@flam_to, look_to, early: false, fills: fills)
            ahead.each do |time, type, event, _cycle|
              next unless type == :on && event.flam

              seconds = event.flam.is_a?(Numeric) && event.flam > 0 ? event.flam.to_f : @flam_lead
              lead = MB::M.max((seconds * @flam_rate).round, 1) / @flam_rate
              step = from + Sequence::TempoMap.seconds_for(time - wn_from, wnps)
              note = @follow_key && clip_written_key ? key_note_on(event.value, time + @origin) : event.value
              e = Event.note_on(note, event.velocity, channel: @channel, time: MB::M.max(step - lead, from), pitch: event.pitch, flam: event.flam, reverse: event.reverse)
              @flam_queue << [e, step]
            end
            @flam_queue = @flam_queue.each_with_index.sort_by { |(e, _step), i| [e.time, i] }.map(&:first)
            @flam_to = look_to
          end

          due = @flam_queue.take_while { |e, _step| e.time < to }
          @flam_queue = @flam_queue.drop(due.length)
          due.map(&:first)
        end

        # Whole notes of the clip per stream second now (the clock's or
        # the transport's).
        def clip_wnps
          return transport.whole_notes_per_second unless @clock && @clock_anchor
          rf = @clock_anchor[1]
          s = @clock.step(rf, @clock_ctx) * @clock_scale * @clock_ctx.clock_rate
          s > 0 ? s : transport.whole_notes_per_second
        end

        # The clock context: the Session rendering this source, else a
        # Clock::Free counting from the graph's start.
        def clock_context
          span = Session.span
          span ? span.session : (@clock_ctx.is_a?(Clock::Free) ? @clock_ctx : Clock::Free.new(transport: transport))
        end

        # The Clock for the playing clip (named clocks from the context's
        # Session).
        def resolve_clock(ctx)
          Clock.resolve(@clip.clocking, ctx)
        end

        # Starts (or resyncs) the playing clip on its clock: timeline time
        # +time+ is stream time +t+.  A fresh start (a launch, a swap)
        # fixes where clip position 0 falls on the clock: nowhere special
        # for looping clips following session time (clip position = clock
        # position), the launch for launch-aligned loops, the graph's first
        # sample for one-shot clips; a seek keeps it.
        def clock_start(time, t, launch: nil, origin: nil, fresh: true, launch_rf: nil, rf: nil)
          ctx = clock_context
          c = resolve_clock(ctx)
          if ctx.is_a?(Session)
            rf ||= ctx.run_frame_of(time)
          else
            rf ||= @clock_anchor ? clock_rf_of(t) : 0r
          end
          @clock_ctx = ctx
          @clock = c
          @clock_anchor = [t.to_r, rf.to_r, time.to_r].freeze
          @clock_scale = c.unit == :cycles ? @clip.length : 1r
          raise ArgumentError, 'A clip on a period clock needs a length' if @clock_scale <= 0

          if fresh || @clock_origin.nil?
            @clock_graph = @graph_origin
            @clock_origin =
              if @clip.launch_aligned? || !@clip.looping?
                at = launch_rf || (ctx.is_a?(Session) && launch ? ctx.run_frame_of(launch) : rf)
                at = rf if at > rf && !@clip.looping? # (a launch a fraction of a sample later)
                c.run_position(at, ctx) * @clock_scale
              else
                0r
              end
          end

          set_clip_position(c.run_position(rf, ctx) * @clock_scale - @clock_origin)
          @clip_position %= @clip.length if @clip.looping? && @clip_position < 0 && @clip.length > 0
        end

        # A clocked clip read before any #start_at (outside a Session):
        # its clock counts from this read.
        def clock_resume(from)
          span = Session.span
          span ? clock_start(span.pos, from, rf: span.run) : clock_start(0r, from, rf: 0r)
        end

        # The run frame of stream time +t+.
        def clock_rf_of(t)
          a = @clock_anchor
          a[1] + (t.to_r - a[0]) * @clock_ctx.clock_rate
        end

        # The stream time of run frame +rf+.
        def clock_stream_of(rf)
          a = @clock_anchor
          a[0] + (rf - a[1]) / @clock_ctx.clock_rate
        end

        # The session timeline position at stream time +t+.
        def clock_timeline(t)
          span = Session.span
          if span && span.session.equal?(@clock_ctx)
            Sequence::Transport.position_at(span.pos, clock_rf_of(t) - span.run, span.per_sample)
          else
            @clock_anchor[2] + transport.whole_notes_of(t.to_r - @clock_anchor[0])
          end
        end

        # The stream time of session timeline position +pos+ (in the span
        # being rendered).
        def clock_stream_of_timeline(pos)
          span = Session.span
          if span && span.session.equal?(@clock_ctx) && span.per_sample > 0
            clock_stream_of(span.run + (pos.to_r - span.pos) / span.per_sample)
          else
            @clock_anchor[0] + transport.seconds_of(pos.to_r - @clock_anchor[2])
          end
        end

        # Edges for stream times [from, to) on the clip's clock: each linear
        # piece of the clock at its own tempo, the clip position set from the
        # clock at each piece (exact Rationals, so the same at any buffer
        # size).
        def clock_edges(from, to)
          ctx = @clock_ctx
          rate = ctx.clock_rate
          a = clock_rf_of(from)
          b = clock_rf_of(to)
          out = []
          @clock.run_pieces(a, b, ctx).each do |r0, r1, pos0, step|
            t0 = r0 == a ? from.to_r : clock_stream_of(r0)
            t1 = r1 == b ? to.to_r : clock_stream_of(r1)
            set_clip_position(pos0 * @clock_scale - @clock_origin)
            @clip_position %= @clip.length if @clip.looping? && @clip_position < 0 && @clip.length > 0
            out.concat(edges(t0, t1, step * @clock_scale * rate))
          end
          out
        end

        # The sample rate whose frames quiet reads count (with the
        # denominator of the read's end time, so reads on any rate's grid
        # count whole frames; see #arm_quiet).
        QUIET_BASE_RATE = 48000

        # Arms quiet reads (see #read_events) after a full read ending at
        # stream time +to+, clip position +wn+, at +wnps+ whole notes per
        # second: finds the last frame, at a rate r on whose grid +to+
        # lies, that a read can end on before the next possible edge or
        # loop cycle (see Sequence::Clip#edge_horizon).  A read ending on
        # frame F covers stream times before F / r, so an edge at time t
        # is still ahead while F <= floor(t * r) (the frame it lands on,
        # the same rule as Notes' sample offsets), and a cycle starting at
        # time c is still unread while F <= ceil(c * r) - 1.
        def arm_quiet(to, wn, wnps)
          return unless wnps > 0
          edge, cap = @clip.edge_horizon(wn)
          return if edge.nil? && cap.nil?
          if @clip.controls? && (ctl = @clip.control_horizon(wn)) && (edge.nil? || ctl < edge)
            edge = ctl
          end

          r = QUIET_BASE_RATE.lcm(to.denominator)
          q = edge && ((to + Sequence::TempoMap.seconds_for(edge - wn, wnps)) * r).floor
          if cap
            c = ((to + Sequence::TempoMap.seconds_for(cap - wn, wnps)) * r).ceil - 1
            q = c if q.nil? || c < q
          end

          @quiet_frame = q
          @quiet_rate = r
          @quiet_wnps = wnps
          @quiet_clip = @clip
        end

        # Note Events +notes+ of stream times [from, to) (clip positions
        # [wn_from, wn_to) at +wnps+) with the clip's controller values
        # (Sequence::Clip#control_edges) merged in, a controller before the
        # notes at the same time (so a note starts with the value sent on
        # its step).  After a launch, seek, swap (+early+), or a skipped
        # span (Source#read past the position), each lane's value from
        # before the new position comes first, at +from+.
        def with_controls(notes, from, wn_from, wn_to, wnps, early)
          ctl = @clip.control_edges(wn_from, wn_to)
          fresh = early || @jump_pending
          chase = fresh ? @clip.control_chase(wn_from) : Sequence::Clip::EMPTY_CHASE
          return notes if ctl.empty? && chase.empty? && !fresh

          list = fresh ? @clip.controls.flat_map { |l| l.setup_events(channel: @channel, time: from) } : []
          chase.each { |lane, v| list << lane.event(v, channel: @channel, time: from) }
          return notes if list.empty? && ctl.empty?
          ctl.each { |time, lane, v| list << lane.event(v, channel: @channel, time: from + Sequence::TempoMap.seconds_for(time - wn_from, wnps)) }
          return list if notes.empty?

          # (both lists are sorted by time; controllers first at equal times)
          out = []
          i = j = 0
          while i < list.length || j < notes.length
            if j >= notes.length || (i < list.length && list[i].time <= notes[j].time)
              out << list[i]
              i += 1
            else
              out << notes[j]
              j += 1
            end
          end
          out
        end

        # Converts the clip's edges for stream times [from, to) to Events and
        # advances the clip position.
        def edges(from, to, wnps)
          wn_from = @clip_position
          wn_to = wn_from + Sequence::TempoMap.whole_notes_for(to - from, wnps)
          @clip_position = wn_to
          early = @early
          @early = false

          fills = @clock ? nil : (@fills_at ||= ->(pos) { transport.fills.names_at(pos + @origin) })

          # Flams at or after @flam_start play early (see #play_flams_early)
          if @flam_lead && @flam_start.nil?
            @flam_start = wn_from + Sequence::TempoMap.whole_notes_for(flam_window, wnps)
            @flam_to = @flam_start
          end
          start = @flam_lead && @flam_start

          knob = legato_knob
          if knob && (played = chain_events(from, to, wn_from, wn_to))
            return @clip.controls? ? with_controls(played, from, wn_from, wn_to, wnps, early) : played
          end

          turned = knob || @legato_left ? legato_turnover(knob, from, wn_from, fills, early) : nil

          found = if knob && @clip.steered?
                    steering(from, wn_from, wnps, ahead: start ? Sequence::TempoMap.whole_notes_for(flam_window, wnps) : 0) { legato_edges(knob, from, wn_from, wn_to, wnps, early, fills) }
                  elsif knob
                    legato_edges(knob, from, wn_from, wn_to, wnps, early, fills)
                  elsif @clip.steered?
                    steering(from, wn_from, wnps, ahead: start ? Sequence::TempoMap.whole_notes_for(flam_window, wnps) : 0) { @clip.edges(wn_from, wn_to, early: early, fills: fills) }
                  else
                    @clip.edges(wn_from, wn_to, early: early, fills: fills)
                  end
          arm_quiet(to, wn_to, wnps) if knob.nil? && @flam_lead.nil? && @clock.nil? && self.class.quiet_reads
          keyed = @follow_key && clip_written_key
          out = found.empty? && turned.nil? ? Stream::NO_EVENTS : found.filter_map { |time, type, event, cycle|
            t = from + Sequence::TempoMap.seconds_for(time - wn_from, wnps)
            if type == :on
              slid = slid_to?(event, time)
              next if start && event.flam && time >= start
              # The note's length from here (its note-on may have moved to
              # a read start), in whole notes so it follows the tempo
              hint = Sequence::Duration.new(MB::M.max(cycle * @clip.length + event.start + (knob ? event.sounds(@legato_now) : event.sounds) - time, 0r))
              note = keyed ? key_note_on(event.value, @clock ? clock_timeline(t) : time + @origin) : event.value
              Event.note_on(note, event.velocity, channel: @channel, time: t, pitch: event.pitch, flam: event.flam, length_hint: hint, reverse: event.reverse, slid: slid)
            else
              Event.note_off(keyed || @key_chains ? key_note_off(event.value) : event.value, channel: @channel, time: t)
            end
          }
          out = turned + out if turned && !turned.empty?
          out = with_controls(out, from, wn_from, wn_to, wnps, early) if @clip.controls?
          return out unless start

          # Not past a pending swap (its clip may have no flams there)
          look_to = wn_to + Sequence::TempoMap.whole_notes_for(flam_window, wnps)
          if (swap = @pending_swap)
            look_to = MB::M.min(look_to, swap[1] ? swap[1] - @origin : wn_to)
          end
          due = early_flams(from, to, wn_from, wnps, look_to, fills)
          return out if due.empty?
          (out + due).each_with_index.sort_by { |e, i| [e.time, i] }.map(&:first)
        end
      end
    end
  end
end
