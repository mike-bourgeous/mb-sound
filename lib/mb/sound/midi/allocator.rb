module MB
  module Sound
    module MIDI
      # Splits a MIDI Stream's notes among voice lanes, the event-level half
      # of a polyphonic synth.  Each lane (#lanes) is a Stream of its own,
      # read like any stream (by Notes signal nodes, or #reader), that
      # carries at most one note at a time plus every channel-wide event.
      # The allocator reads its input once for all lanes, the first time
      # any lane reads past what it has seen, so lanes may read in any
      # order.  Lane streams keep the input's time base and Rational event
      # times; nothing is delayed.  The same events always give the same
      # allocation (lane idle checks aside; see below).
      #
      # Lanes: +voices+ plus +spares+ (see #spares=).  At most +voices+
      # lanes are active (sounding, or released and possibly still
      # ringing) at once.  A new note goes to a free lane (the one free the
      # longest).  When all voices are active, the +:steal+ chain picks a
      # victim (the first policy that finds one wins):
      # - :same_note - the lane already playing the same (channel, note)
      #   gets the note-on again (a retrigger; no choke).
      # - :oldest_released - the released lane whose note-off came first.
      # - :oldest - the lane whose note started first (sounding or
      #   released).
      # - :quietest - the lane with the lowest Lane#level_check, or without
      #   level checks, released lanes first, then the lowest velocity.
      # If no policy finds a victim, :oldest is used.  The victim gets a
      # :choke event (a 3 ms release; see Event) and the new note goes to a
      # spare lane, so no lane ever carries two notes.  A choking lane
      # becomes free after +:choke_time+ (Envelope::CHOKE_TIME) or when its
      # idle check says so.  With no free lane (no spares, or every spare
      # still choking), the oldest choking lane is reused, or else the
      # victim gets a note-off and the new note directly (a hard steal).
      # +:protect+ (:lowest, :highest, or both in an Array) keeps the lane
      # holding the lowest or highest sounding note from being stolen while
      # another victim exists.
      #
      # Same-note retriggers (+:retrigger+; except for :per_key, these apply
      # when every voice is active and the steal chain includes :same_note,
      # since a note with a voice free always gets a free lane):
      # - :reuse (the default) - the steal chain as given: :same_note
      #   restarts the lane already playing the note.  Its envelopes attack
      #   from their current level to the new note's peak, so a soft
      #   re-strike of a loud ringing note drops to the soft note's level
      #   (see Envelope's +retrigger: :add+ for another answer).
      # - :louder - the lane playing the note is reused only if the new
      #   note is at least as loud as the lane is now: by the lane's
      #   #louder_check if it has one (Synth: no envelope of the voice would
      #   attack downward), else by its #level_check (velocity >= level),
      #   else by velocity (velocity >= the lane's note's velocity; also
      #   used while the lane hasn't yet read its last note event).
      #   Otherwise the note is played as with :new_voice.
      # - :new_voice - the note goes to a free lane (a spare, or the oldest
      #   choking lane), and the victim comes from the rest of the steal
      #   chain (without :same_note, and not a lane playing the same note
      #   unless no other lane can be stolen), so the old note keeps
      #   ringing.  Only when no lane is free does :same_note restart the
      #   lane playing the note, as with :reuse.
      # - :quietest - like :reuse, but when several lanes play the note
      #   (ringing re-strikes), :same_note restarts the quietest of them
      #   (as the :quietest policy measures) instead of the newest.  With
      #   +steal: [:same_note, :quietest, ...]+ and envelopes that add
      #   retriggers, this is Synth's +retrigger: :ring+ for bells.
      # - :per_key - one lane per key, like a string: a note on a key whose
      #   lane is still active (sounding, or released and ringing) always
      #   restarts that lane (the newest, if several), even with voices
      #   free.  Other notes are allocated as usual.  With envelopes that
      #   add retriggers, this is Synth's +retrigger: :string+.
      # Mono mode ignores +:retrigger+.
      #
      # Choke groups (#add_chokes; SF2 exclusive classes and SFZ
      # group/off_by, registered by Sampler::Instrument#play): a note-on
      # whose groups include one that cuts an active lane's note (same
      # channel) chokes that lane (a :choke event at the note-on's time)
      # before the note is allocated, so the new note usually takes a free
      # lane and the old one fades over the choke time.  Mono mode ignores
      # choke groups (its one lane plays the new note anyway).
      #
      # Idle checks: Lane#idle_check (a Proc returning true when the lane's
      # sound has ended, set by +synth+ from the lane's envelopes) lets a
      # released lane become free.  Without one, a released lane counts as
      # active until it is reused (stolen).  Checks are asked only about
      # lanes that have already read every note event sent to them, so a
      # check never sees a graph that hasn't caught up with its events.
      #
      # Polyphonic glide (+:glide_mode+), for synths with portamento:
      # - :last (the default) - every free or released lane gets a :glide
      #   event (see Event) with each new note, so whichever lane plays the
      #   next note glides from the last note played, as on most
      #   polysynths.
      # - :voice - no extra events: each lane glides from its own previous
      #   note (classic analog polysynths).
      # - nil (or :off) - no :glide events either; for synths without
      #   portamento, :voice and nil are the same.
      # Mono mode marks legato notes instead (below).
      #
      # Mono mode (+voices: 1+, or +mono: true+) has one lane and a note
      # stack, so +:spares+ and +:steal+ don't apply.  +:priority+ picks the
      # held note that sounds: :last (the newest, the default), :low, or
      # :high.  A note that takes over while another is held is legato: a
      # note-off of the old note and a note-on of the new one with +legato+
      # true (see Event), at the same time, so Notes keeps the gate up and
      # glides instead of retriggering.  Releasing the sounding note while
      # others are held returns to the one +:priority+ picks, also legato.
      # A note played with nothing held is a normal note-on, unless
      # +legato: :touching+ (library-tune-1, 2026-12-12; the maintainer, on
      # a converted song's Reese: "Still need the legato on the descending
      # notes") and it starts at the very time the last note ended (one note
      # handing over to the next, as clips' and files' notes written end to
      # end do): it is legato too.  The default, +legato: :overlap+, makes
      # only overlapping notes legato (MIDI::Touching, which tells the two
      # apart by their times, whichever event comes first).  Pass +mono: false+ for one
      # polyphonic voice (stealing with a spare).
      #
      # Event routing:
      # - Notes route by (channel, note), so MPE fits later.  Overlapping
      #   notes on the same key follow +:same_key+:
      #   - :count (the default for files, clips, and transforms) - each
      #     note-on gets its own allocation and note-offs end them oldest
      #     first.  Note-offs for choked notes are dropped.
      #   - :restrike (the default for real-time input; see
      #     Source#realtime_input?) - a note-on for a key whose lane is
      #     sounding (held, not released) on that channel restarts that
      #     same lane: the lane gets note-offs for the notes it held, then
      #     the note-on, at the note-on's time, and the next note-off for
      #     the key releases it; older duplicates are forgotten (also those
      #     of choked or stolen notes, when the key starts on a new lane).  So a
      #     keyboard that dropped a note-off (jack-keyboard losing focus
      #     while a key is held) never leaves a note hanging: pressing the
      #     key again and letting go ends it, as on most synths.  This
      #     comes before +:retrigger+ and the steal chain, after choke
      #     groups.  Notes held only by a sustain pedal are already
      #     released here (Stream#sustain sends the held note-off just
      #     before the re-press), so they get a new lane like any note.
      #     In mono mode, a re-pressed key leaves the note stack (older
      #     entries for the key are dropped) and is pushed again; if it was
      #     sounding, it restarts (a note-off and a plain note-on, not
      #     legato: no glide, envelopes retrigger).
      # - Poly pressure goes to the lanes holding its key.
      # - Channel-wide events (CCs, bend, channel pressure, program, sysex,
      #   system) go to every lane.
      # - All notes off (CC 123, and 124-127) releases every lane on its
      #   channel (note-offs) and all sound off (CC 120) chokes them; both
      #   CCs then go to every lane.  Reset controllers (121) passes
      #   through (streams already handle controller resets).
      # - Jumps (seek, restart, clip swaps): sources send note-offs for
      #   sounding notes, which release lanes as usual; each lane's
      #   #generation follows the input's.
      #
      # Example:
      #     alloc = MB::Sound::MIDI::Allocator.new('song.mid', voices: 4)
      #     alloc.lanes[0].reader.next(1)   # the first lane's events in the first second
      class Allocator
        include GraphNode::Nameable
        include GraphNode::Traversable

        # The default steal chain.
        DEFAULT_STEAL = [:same_note, :oldest_released, :oldest].freeze

        # Every steal policy (see the class description).
        STEAL_POLICIES = [:same_note, :oldest_released, :oldest, :quietest].freeze

        # Notes that +:protect+ can keep from being stolen.
        PROTECT = [:lowest, :highest].freeze

        # Mono mode note priorities (see the class description).
        PRIORITIES = [:last, :low, :high].freeze

        # Overlapping same-key note modes (see the class description).
        SAME_KEY_MODES = [:count, :restrike].freeze

        # Same-note retrigger modes (see the class description).
        RETRIGGER_MODES = [:reuse, :louder, :new_voice, :quietest, :per_key].freeze

        # Polyphonic glide modes (see the class description).
        GLIDE_MODES = [:last, :voice, nil].freeze

        # Mono mode legato modes (see the class description).
        LEGATO_MODES = %i[overlap touching].freeze

        # Event types that change whether a lane is sounding (see #idle?).
        NOTE_TYPES = [:note_on, :note_off, :choke].freeze

        # One voice lane: a Stream of the notes given to the lane plus every
        # channel-wide event.  Also shows the lane's allocation state.
        class Lane < Stream
          # The Allocator that feeds this lane.
          attr_reader :allocator

          # The lane's index in Allocator#lanes (Allocator#arrange moves it).
          attr_reader :index

          def index=(i)
            @index = source.index = i
          end

          # A Proc (or anything with #call) that returns true once the
          # lane's sound has ended (all of its envelopes are idle), so a
          # released lane can be reused without a choke.  Set by +synth+.
          attr_accessor :idle_check

          # A Proc returning the stream time where the #idle_check's answer
          # was measured (Synth: the last point of its grid), or nil for
          # the lane's read position: notes sent to the lane from that
          # time on keep it busy.
          attr_accessor :idle_position

          # A Proc returning the lane's current level, for the :quietest
          # steal policy and +retrigger: :louder+ (optional).
          attr_accessor :level_check

          # A Proc taking a note-on velocity (0..1) that returns true if a
          # note at that velocity would bring the lane at least as high as
          # it is now, for +retrigger: :louder+ (optional; set by Synth).
          attr_accessor :louder_check

          def initialize(allocator, index)
            @allocator = allocator
            @index = index
            super(LaneSource.new(allocator, index))
          end

          # True if the lane has an event before stream time +to+ that its
          # readers haven't read yet (reading the allocator's input up to
          # +to+ first, as a read of the lane would).  Used by Synth to wake
          # a lane it skips while idle.
          def pending_before?(to)
            @allocator.advance(to)
            (!@log.empty? && @log.first.time < to) || source.pending_before?(to)
          end

          # The stream time of the lane's first event from stream time
          # +from+ (its readers' cursor) up to before +to+, or nil (unlike
          # #pending_before?, events before +from+ that the stream hasn't
          # dropped yet don't count, so the answer doesn't depend on block
          # sizes).  Used by Synth to wake a skipped lane on the exact
          # sample of its event.
          #
          # With a block, only events for which the block returns true count
          # (Synth's sub-lanes wake on the notes they play; see
          # GraphNode::SubLane).
          def first_pending_time(from, to, &filter)
            @allocator.advance(to)
            i = @log.bsearch_index { |e| e.time >= from }
            log = nil
            if i
              if filter
                while i < @log.length && @log[i].time < to
                  if filter.call(@log[i])
                    log = @log[i].time
                    break
                  end
                  i += 1
                end
              elsif @log[i].time < to
                log = @log[i].time
              end
            end
            queued = source.first_pending_time(from, to, &filter)
            log && queued ? [log, queued].min : log || queued
          end

          # The result of the idle check, or nil if there isn't one.
          def idle?
            @idle_check ? !!@idle_check.call : nil
          end

          # True if the allocator gave this lane the note that content jump
          # +chase+ resumes (see Notes#resume and Allocator#resume_lane).
          def resume_lane?(chase)
            @allocator.resume_lane(chase) == @index
          end

          # The lane's allocation state as of the last event the allocator
          # read: :free, :sounding, :released, or :choking.
          def state
            @allocator.lane_state(@index).state
          end

          # The note the lane plays or last played (nil if never used).
          def note
            @allocator.lane_state(@index).note
          end

          # The channel of #note.
          def channel
            @allocator.lane_state(@index).channel
          end

          def to_s
            "MIDI lane #{@index}"
          end
        end

        # The Source of a Lane stream: events the allocator queued for the
        # lane.  A Transform of the allocator's input (so streams treat it
        # as derived, e.g. no second pitch bend range tracker, and seeks go
        # to the root source), but it doesn't read the input itself: the
        # allocator reads it once for every lane.
        class LaneSource < Transform
          attr_accessor :index

          def initialize(allocator, index)
            # Not calling super, which would open a reader of the input
            @allocator = allocator
            @index = index
            @parent = allocator.stream
            @position = allocator.position
            @queue = []
            @node_type_name = "lane #{index}"
          end

          # True once the allocator's input has ended and this lane has
          # read every event sent to it.
          def ended?
            @allocator.ended? && @queue.empty?
          end

          # False: the allocator has already settled overlapping notes on a
          # key (see Allocator's +:same_key+), so a lane never carries two.
          def realtime_input?
            false
          end

          # Port type of the output (see GraphNode::Traversable#port_type).
          def port_type
            :notes
          end

          def sources
            { allocator: @allocator }
          end

          # (a lane's time is its allocator's own, and what stands is sent to
          # it: Transform::Place)
          def midi_roots = [self]
          def present(session, frame, rate) = Source.instance_method(:present).bind_call(self, session, frame, rate)
          def time_at(session, frame, rate) = Source.instance_method(:time_at).bind_call(self, session, frame, rate)
          def standing_epoch = 0
          def standing_controls = []

          # True if an event queued for the lane is before stream time +to+
          # (see Lane#pending_before?).
          def pending_before?(to)
            !@queue.empty? && @queue.first.time < to
          end

          # The time of the first event queued for the lane from stream
          # time +from+ up to before +to+, or nil (see
          # Lane#first_pending_time).
          def first_pending_time(from, to, &filter)
            i = @queue.bsearch_index { |e| e.time >= from }
            return nil if i.nil?
            return @queue[i].time < to ? @queue[i].time : nil unless filter

            while i < @queue.length && @queue[i].time < to
              return @queue[i].time if filter.call(@queue[i])
              i += 1
            end
            nil
          end

          # Used by Allocator to send an event to this lane (in time order).
          def push(event)
            @queue << event
          end

          private

          def read_events(from, to)
            @allocator.advance(to)
            return Stream::NO_EVENTS if @queue.empty?
            count = @queue.bsearch_index { |e| e.time >= to } || @queue.length
            return Stream::NO_EVENTS if count == 0

            out = @queue.shift(count)
            out.select! { |e| e.time >= from } if !out.empty? && out.first.time < from
            out
          end
        end

        # One lane as the allocator has it: the Lane, the LaneSource its
        # events go to, and its allocation state (internal; see Lane#state).
        class LaneState
          attr_reader :lane, :source
          attr_accessor :state, :channel, :note, :velocity, :slots,
            :on_seq, :off_seq, :free_seq, :choke_end, :last_time

          def initialize(lane)
            @lane = lane
            @source = lane.source
            @state = :free
            @channel = @note = @velocity = nil
            @slots = []
            @on_seq = @off_seq = @choke_end = nil
            @free_seq = -1
            @last_time = nil
          end

          def index = @lane.index

          def key
            [@channel, @note]
          end

          def active?
            @state == :sounding || @state == :released
          end
        end

        # One note-on's allocation, queued per (channel, note) so note-offs
        # end overlapping notes oldest first.  +voice+ is nil once the note
        # was choked or released another way.  Compared by identity (a
        # Struct would make two notes on one lane equal).
        class Slot
          attr_accessor :voice

          def initialize(voice)
            @voice = voice
          end
        end

        # One of #notes_now: a voice's latest +note+ (on +channel+, 0-based) at
        # +velocity+, and how many of its note-ons are +held+ (0 as it rings out).
        NoteNow = Data.define(:channel, :note, :velocity, :held)

        # The latest note of every voice (of lane +idx+ alone, if given) that
        # sounds, the one started last at the end: what a cable that lands now
        # starts from (Notes::Newest#start_from).  Of all the voices, keys still
        # down whose voice another note took come first.
        def notes_now(idx = nil)
          list = idx ? [@voice_states[idx]] : @voice_states
          list = list.select { |v| v.note && v.on_seq && v.active? }.sort_by(&:on_seq)
          # (one voice keeps no slots, only which note it plays)
          held = ->(v) { mono? || idx ? (v.state == :sounding ? [v.slots.length, 1].max : 0) : @held[v.key].to_a.length }
          now = list.map { |v| NoteNow.new(channel: v.channel, note: v.note, velocity: v.velocity.to_f, held: held.(v)) }
          return now if mono? || idx

          heard = list.to_h { |v| [v.key, true] }
          @held.filter_map { |(channel, note), slots| NoteNow.new(channel: channel, note: note, velocity: 0.0, held: slots.length) unless slots.empty? || heard.key?([channel, note]) } + now
        end

        # The input Stream.
        attr_reader :stream

        # The lane Streams (Lane objects).
        attr_reader :lanes

        # The maximum number of active lanes.
        attr_reader :voices

        # The number of spare lanes in use (see #spares=).
        attr_reader :spares

        # Lanes that take no notes until #open_reserve (a track's synth has
        # them for its keys: Session::Hands).
        attr_reader :reserve

        # The largest #spares allowed (the spares given to the constructor).
        attr_reader :max_spares

        # The steal chain (an Array of policies).
        attr_reader :steal

        # Notes protected from stealing (an Array, maybe empty).
        attr_reader :protect

        # Seconds a choking lane takes to become free.
        attr_reader :choke_time

        # The mono mode note priority.
        attr_reader :priority

        # Changes a rule between notes, for the next one: held and sounding
        # notes stay where they are.
        attr_writer :priority, :legato, :same_key

        def glide_mode=(mode)
          mode = nil if mode == :off || mode == false
          raise ArgumentError, "Unknown glide mode #{mode.inspect} (use #{GLIDE_MODES} or :off)" unless GLIDE_MODES.include?(mode)
          @glide_mode = mode
        end

        # The polyphonic glide mode (:last, :voice, or nil).
        attr_reader :glide_mode

        # The mono mode legato mode (:overlap or :touching; see the class
        # description).
        attr_reader :legato

        # How a note on a key that is down plays (SAME_KEY_MODES).
        attr_reader :same_key

        # The same-note retrigger mode (:reuse, :louder, or :new_voice).
        attr_reader :retrigger

        # The overlapping same-key note mode (:count or :restrike; see the
        # class description).
        attr_reader :same_key

        # The input stream time where lanes start.
        attr_reader :position

        # Stream time up to which the input has been read.
        attr_reader :read_to

        # +stream+ is anything Stream.for accepts (a Stream, Source, Clip,
        # MIDIFile, or filename).  See the class description for
        # +:voices+, +:spares+, +:steal+ (a policy or Array of policies),
        # +:protect+, +:mono+ (true by default for one voice), and
        # +:priority+, +:glide_mode+, +:retrigger+, +:same_key+ (nil: :restrike
        # for real-time input, else :count), and +:legato+ (mono mode).
        # +:choke_time+ is the seconds after a :choke event when a lane
        # counts as free.
        def initialize(
          stream, voices: 8, spares: 2, steal: DEFAULT_STEAL, protect: nil, mono: nil, priority: :last,
          glide_mode: :last, retrigger: :reuse, same_key: nil, legato: :overlap, choke_time: Envelope::CHOKE_TIME, reserve: 0
        )
          unless voices.is_a?(Integer) && voices >= 1
            raise ArgumentError, "Voices must be a positive Integer (got #{voices.inspect})"
          end
          unless spares.is_a?(Integer) && spares >= 0
            raise ArgumentError, "Spares must be a non-negative Integer (got #{spares.inspect})"
          end

          @steal = Array(steal).freeze
          bad = @steal - STEAL_POLICIES
          raise ArgumentError, "Unknown steal policies #{bad} (use #{STEAL_POLICIES})" unless bad.empty?

          @protect = Array(protect).freeze
          bad = @protect - PROTECT
          raise ArgumentError, "Unknown protect values #{bad} (use #{PROTECT})" unless bad.empty?

          unless PRIORITIES.include?(priority)
            raise ArgumentError, "Unknown note priority #{priority.inspect} (use #{PRIORITIES})"
          end

          self.glide_mode = glide_mode

          unless RETRIGGER_MODES.include?(retrigger)
            raise ArgumentError, "Unknown retrigger mode #{retrigger.inspect} (use #{RETRIGGER_MODES})"
          end
          @retrigger = retrigger

          @mono = mono.nil? ? voices == 1 : !!mono
          raise ArgumentError, "Mono mode has one voice (got #{voices})" if @mono && voices != 1
          spares = 0 if @mono

          @voices = voices
          @spares = spares
          @max_spares = spares
          @reserve = @mono ? 0 : reserve
          @reserve_from = nil # (the stream time #open_reserve was given)
          @priority = priority
          unless LEGATO_MODES.include?(legato)
            raise ArgumentError, "Unknown legato mode #{legato.inspect} (use #{LEGATO_MODES})"
          end
          @legato = legato
          @stack = []
          @playing = nil
          # (legato: :touching: the note that ended with nothing held, and when)
          @ended = nil
          @ended_at = nil
          @choke_time = choke_time.to_r.rationalize(Rational(1, 10**12))

          @stream = Stream.for(stream)
          same_key ||= @stream.realtime_input? ? :restrike : :count
          unless SAME_KEY_MODES.include?(same_key)
            raise ArgumentError, "Unknown same_key mode #{same_key.inspect} (use #{SAME_KEY_MODES})"
          end
          @same_key = same_key
          @input = @stream.reader
          @position = @input.cursor
          @read_to = @position

          lane_count = voices + spares + @reserve
          @lanes = Array.new(lane_count) { |idx| Lane.new(self, idx) }
          @voice_states = @lanes.map { |lane| LaneState.new(lane) }

          @held = {}
          @seq = 0
          @chokes = nil
          @injected = nil # (#inject: events processed with the input's, by time)
          @resume_generation = @stream.generation # (#resume_lane)
          @resume = nil
          @resumes = false
          @node_type_name = "allocator(#{voices} voices)"
        end

        # The index of the lane given the note that content jump +chase+
        # resumes (MIDI::Source::Chase#resume: a one-shot sample's note
        # that sounded before the jump; see Notes#resume), or nil if none.
        # At the jump, after its note-offs, the note takes a lane as a note
        # that starts and is released at once, without events: the released
        # lane that last played its key (whose old sample it replaces, as
        # a mono voice's does), else the lane that has been free the
        # longest, else the oldest released one (never a steal), so later
        # notes leave it ringing as they would a released one-shot.  Mono
        # allocators resume on their one lane.
        def resume_lane(chase)
          r = @resume
          r && r[0] == chase.generation ? r[1] : nil
        end

        # Gives resumed notes lanes from now on (see #resume_lane): called
        # by Notes#resume for a lane's Notes, so synths whose voices don't
        # resume notes allocate exactly as before.  Returns self.
        def resume_notes!
          @resume_generation = @stream.generation unless @resumes
          @resumes = true
          self
        end

        # Changes the number of spare lanes in use (from 0 to #max_spares),
        # e.g. to drop a spare under sustained CPU overload.  Lanes beyond
        # +voices + spares+ get no new notes but finish what they play.
        def spares=(count)
          unless count.is_a?(Integer) && count.between?(0, @max_spares)
            raise ArgumentError, "Spares must be an Integer from 0 to #{@max_spares} (got #{count.inspect})"
          end
          @spares = count
        end

        # Brings the #reserve lanes in as more #voices, for the notes from
        # stream time +time+ on (nil: from the next one).
        def open_reserve(time = nil)
          return if @reserve == 0
          @reserve_from = time || @read_to
          self
        end

        # Makes +lanes+ the lanes, in their order: those there are, or some of
        # them, and +fresh+ ones, which join free and get events from #read_to
        # on (glides from the note the free lanes glide from).  Between blocks
        # (Synth::Growth).
        def arrange(lanes, fresh = [])
          states = @voice_states.to_h { |s| [s.lane, s] }.compare_by_identity
          last = @voice_states.select(&:on_seq).max_by(&:on_seq) if fresh.any? && @glide_mode == :last
          fresh.each do |lane|
            s = states[lane] = LaneState.new(lane)
            s.free_seq = next_seq
            s.source.push(Event.glide(last.note, channel: last.channel, time: @read_to)) if last
          end
          @lanes = lanes
          @voice_states = lanes.map { |lane| states.fetch(lane) }
        end

        # Has at most +count+ lanes active from here on, on the first +count+
        # and the spares.  The block orders active ones ([LaneState, ...]), those
        # to stop first at the front; what is over the count stops as a stolen
        # note does.  A count set so holds for the keys too (#reserve).
        def limit(count)
          @voices = count
          @reserve = 0
          @reserve_from = nil
          active = @voice_states.select(&:active?)
          # (a protected note goes last, as in a steal)
          order = yield(active)
          order = order.partition { |v| unprotected(active).include?(v) }.flatten(1) unless @protect.empty?
          order.first(MB::M.max(active.length - count, 0)).each { |v| choke(v, @read_to) }
        end

        # Adds choke groups (see the class description): +map+ answers
        # #groups(note, velocity) (the groups a note-on starts) and
        # #choked_by(note, velocity) (the groups that cut a note), both
        # Arrays (Sampler::ChokeMap).  A map equal to one already added is
        # added once.  Returns the allocator.
        def add_chokes(map)
          @chokes ||= []
          @chokes << map unless @chokes.include?(map)
          self
        end

        # The choke group maps added (see #add_chokes), maybe empty.
        def chokes
          (@chokes || []).dup.freeze
        end

        # True in mono mode (see the class description).
        def mono?
          @mono
        end

        # The allocation state of lane +index+ (see Lane#state).
        def lane_state(index)
          @voice_states[index]
        end

        # True if lane +index+'s sound has ended, by its idle check (false if
        # it can't be told: it has none, or events it hasn't read yet).
        def lane_idle?(index) = idle?(@voice_states[index])

        # The number of active lanes (sounding or released) as of the last
        # event read.
        def active_count
          @voice_states.count(&:active?)
        end

        # True once the input has ended and been read.
        def ended?
          @input.ended?
        end

        # The input's generation (see Stream#generation).
        def generation
          @stream.generation
        end

        def music_end
          @stream.music_end
        end

        # Port type of the output (see GraphNode::Traversable#port_type).
        def port_type
          :notes
        end

        def sources
          { input: @stream }
        end

        def to_s
          @node_type_name
        end

        # Reads the input up to +to+ seconds and sends its events to the
        # lanes.  Called by lanes when they read.
        def advance(to)
          return if to.equal?(@read_to) || to <= @read_to

          events = @input.events(@read_to, to)
          @read_to = to
          events = merge_injected(events, to) if @injected
          events = Touching.ends_first(events, method(:mono_held), &:time) if @mono && events.length > 1 && !@stream.realtime_input?

          gen = @stream.generation
          if @resumes && gen != @resume_generation
            @resume_generation = gen
            c = @stream.chase
            if c && c.generation == gen && c.resume
              # (after the jump's note-offs, before its note-ons, as
              # Notes::Node orders a chase)
              idx = events.index { |e| e.time > c.time || (e.time >= c.time && e.note_on?) } || events.length
              i = 0
              while i < idx
                process(events[i])
                i += 1
              end
              resume_note(c)
              while i < events.length
                process(events[i])
                i += 1
              end
              return
            end
          end

          events.each do |e| process(e) end
        end

        # Adds +events+ (MIDI::Events at stream times from #read_to on) to
        # be processed with the input's, in time order (at the same time,
        # injected note-offs first).  A Synth taking over another's voices
        # (Session::Carry) gets the note-offs of the notes it carried this
        # way, since its own source never started them.
        def inject(events)
          return self if events.empty?
          @injected = ((@injected || []) + events).sort_by.with_index { |e, i| [e.time, i] }
          self
        end

        private

        # +events+ (the input's, up to +to+) with the injected ones before
        # +to+ (see #inject), in time order.
        def merge_injected(events, to)
          n = @injected.index { |e| e.time >= to } || @injected.length
          return events if n == 0
          due = @injected.shift(n)
          @injected = nil if @injected.empty?
          return due if events.empty?
          (due.each_with_index.map { |e, i| [e.time, 0, i, e] } + events.each_with_index.map { |e, i| [e.time, 1, i, e] }).sort!.map(&:last)
        end

        # Sends +event+ to lane +voice+.
        def send_to(voice, event)
          voice.last_time = event.time if NOTE_TYPES.include?(event.type)
          voice.source.push(event)
        end

        def broadcast(event)
          @voice_states.each do |v| v.source.push(event) end
        end

        def next_seq
          @seq += 1
        end

        # Gives the note content jump +chase+ resumes a lane (see
        # #resume_lane).
        def resume_note(chase)
          if @mono
            @resume = [chase.generation, 0]
            return
          end

          refresh(chase.time)
          e = chase.event
          released = @voice_states.select { |x| x.state == :released }
          v = released.select { |x| x.key == [e.channel, e.note] }.max_by(&:on_seq) || free_lane || released.min_by(&:off_seq)
          @resume = [chase.generation, v&.index]
          return unless v

          v.state = :released
          v.channel = e.channel
          v.note = e.note
          v.velocity = e.velocity
          v.on_seq = next_seq
          v.off_seq = next_seq
          v.choke_end = nil
          v.last_time = chase.time
        end

        def process(e)
          case e.type
          when :note_on then @mono ? mono_on(e) : note_on(e)
          when :note_off then @mono ? mono_off(e) : note_off(e)

          when :poly_pressure
            if @mono
              send_to(@voice_states[0], e) if @playing && @playing.channel == e.channel && @playing.note == e.note
            else
              @held[[e.channel, e.note]]&.each { |slot| send_to(slot.voice, e) if slot.voice }
            end

          when :cc
            if e.all_notes_off?
              @mono ? mono_clear(e.channel, e.time, choke: false) : release_channel(e.channel, e.time)
            elsif e.all_sound_off?
              @mono ? mono_clear(e.channel, e.time, choke: true) : choke_channel(e.channel, e.time)
            end
            broadcast(e)

          when :choke
            # Another allocator's lane (a synth in each lane of a synth:
            # `it.synth { L.inst.house_bass(it) }`) choked its note, whose
            # note-off then never comes: end the key here (take-friction-2;
            # before, ignored, so a mono lane's note stack kept every choked
            # note and fell back to them: held notes)
            @mono ? mono_choke(e) : choke_key(e)

          when :glide
            # Glides from another allocator's lane mean nothing here

          else
            broadcast(e)
          end
        end

        def note_on(e)
          if @reserve_from && e.time >= @reserve_from
            @reserve_from = nil
            @voices += @reserve
            @reserve = 0
          end
          key = [e.channel, e.note]
          refresh(e.time)
          choke_groups(e) if @chokes

          if @same_key == :restrike
            held = @voice_states.find { |v| v.state == :sounding && v.key == key }
            if held
              restrike_held(held, key, e)
              return
            end

            # No lane holds the key, so older note-ons of it (choked
            # notes whose note-offs never came) are forgotten
            @held.delete(key)
          end

          if @retrigger == :per_key && (same = same_note_voice(key))
            restrike(same, e)
            return
          end

          if active_count >= @voices
            return if new_voice_retrigger(key, e)

            policy, victim = steal_victim(key)

            if policy == :same_note
              restrike(victim, e)
              return
            end

            target = free_lane || oldest_choking
            if target
              choke(victim, e.time)
            else
              hard_steal(victim, e.time)
              target = victim
            end
          else
            target = free_lane || oldest_choking || oldest_active
            hard_steal(target, e.time) if target.active?
          end

          start(target, e)
        end

        def note_off(e)
          key = [e.channel, e.note]
          slots = @held[key]
          return unless slots

          slot = slots.shift
          @held.delete(key) if slots.empty?

          voice = slot.voice
          return unless voice

          voice.slots.delete(slot)
          send_to(voice, e)

          if voice.slots.empty?
            voice.state = :released
            voice.off_seq = next_seq
          end
        end

        # Starts note-on +e+ on +voice+, which carries no note.
        def start(voice, e)
          voice.state = :sounding
          voice.channel = e.channel
          voice.note = e.note
          voice.velocity = e.velocity
          voice.on_seq = next_seq
          voice.off_seq = nil
          voice.choke_end = nil
          add_slot(voice, e)
          send_to(voice, e)
          glide_others(voice, e)
        end

        # For +retrigger: :louder+ or :new_voice+, with every voice active:
        # plays note-on +e+ for +key+ on the lane already playing it (if
        # :louder finds it louder) or on a free lane, choking a victim from
        # the steal chain without :same_note.  Returns true if it handled
        # the note, false to leave it to the normal steal chain (:reuse, no
        # lane playing the key, :same_note not in the chain, or no free
        # lane).
        def new_voice_retrigger(key, e)
          return false unless (@retrigger == :louder || @retrigger == :new_voice) && @steal.include?(:same_note)

          same = same_note_voice(key)
          return false unless same

          if @retrigger == :louder && louder?(same, e)
            restrike(same, e)
            return true
          end

          target = free_lane || oldest_choking
          return false unless target

          _, victim = steal_victim(key, same_note: false)
          choke(victim, e.time)
          start(target, e)
          true
        end

        # The active lane playing +key+ that started last, or nil.
        def same_note_voice(key)
          @voice_states.select { |v| v.active? && v.key == key }.max_by(&:on_seq)
        end

        # True if note-on +e+ is at least as loud as lane +voice+ is now
        # (see :louder in the class description).
        def louder?(voice, e)
          lane = voice.lane
          caught_up = voice.last_time.nil? || voice.last_time < voice.source.position

          if caught_up && lane.louder_check
            !!lane.louder_check.call(e.velocity)
          elsif caught_up && lane.level_check
            e.velocity >= lane.level_check.call.to_f
          else
            e.velocity >= (voice.velocity || 0)
          end
        end

        # Sends note-on +e+ again to +voice+, which plays the same key.
        # On a lane past the count (#limit) the old note stops as a stolen one
        # does, and the new one goes to a lane that stays.
        def restrike(voice, e)
          if voice.index >= @voices + @spares + @reserve && (target = free_lane || oldest_choking)
            choke(voice, e.time)
            return start(target, e)
          end

          voice.state = :sounding
          voice.velocity = e.velocity
          voice.on_seq = next_seq
          voice.off_seq = nil
          add_slot(voice, e)
          send_to(voice, e)
          glide_others(voice, e)
        end

        # For +same_key: :restrike+: ends the notes lane +voice+ holds on
        # +key+ (note-offs at note-on +e+'s time) and restarts it with +e+,
        # forgetting every older note-on of the key (see the class
        # description).
        def restrike_held(voice, key, e)
          count = voice.slots.length
          detach(voice)
          @held.delete(key)
          count.times do
            send_to(voice, Event.note_off(voice.note, channel: voice.channel, time: e.time))
          end
          restrike(voice, e)
        end

        # With glide mode :last, tells every free or released lane other
        # than +voice+ to glide from note-on +e+'s note.
        def glide_others(voice, e)
          return unless @glide_mode == :last

          @voice_states.each do |v|
            next if v.equal?(voice) || !(v.state == :free || v.state == :released)
            send_to(v, Event.glide(e.note, channel: e.channel, time: e.time))
          end
        end

        def add_slot(voice, e)
          slot = Slot.new(voice)
          voice.slots << slot
          (@held[[e.channel, e.note]] ||= []) << slot
        end

        # Detaches +voice+ from its held notes, so their note-offs are
        # dropped.
        def detach(voice)
          voice.slots.each do |slot| slot.voice = nil end
          voice.slots.clear
        end

        def choke(voice, time)
          detach(voice)
          send_to(voice, Event.choke(voice.note, channel: voice.channel, time: time))
          voice.state = :choking
          voice.choke_end = time + @choke_time
        end

        # Chokes the active lanes on note-on +e+'s channel whose notes are
        # cut by a group +e+ starts (see #add_chokes).
        def choke_groups(e)
          @chokes.each do |map|
            groups = map.groups(e.note, e.velocity)
            next if groups.empty?

            @voice_states.each do |v|
              next unless v.active? && v.channel == e.channel
              choke(v, e.time) if map.choked_by(v.note, v.velocity).intersect?(groups)
            end
          end
        end

        # Ends the note on +voice+ with a note-off so it can take a new note
        # directly (when no spare lane is free).
        def hard_steal(voice, time)
          count = voice.slots.length
          detach(voice)
          count.times do
            send_to(voice, Event.note_off(voice.note, channel: voice.channel, time: time))
          end
          free(voice)
        end

        def free(voice)
          voice.state = :free
          voice.free_seq = next_seq
        end

        # Frees choking lanes whose choke is over and released or choking
        # lanes whose idle check says so.
        def refresh(time)
          @voice_states.each do |v|
            case v.state
            when :choking
              free(v) if time >= v.choke_end || idle?(v)
            when :released
              free(v) if idle?(v)
            end
          end
        end

        # Asks lane +voice+'s idle check, only if the lane has read every
        # note event sent to it.
        def idle?(voice)
          lane = voice.lane
          return false unless lane.idle_check
          pos = lane.idle_position&.call || voice.source.position
          return false if voice.last_time && voice.last_time >= pos
          lane.idle? == true
        end

        # The free lane (among lanes in use) that has been free the longest.
        def free_lane
          limit = @voices + @spares
          @voice_states.select { |v| v.state == :free && v.index < limit }.min_by { |v| [v.free_seq, v.index] }
        end

        def oldest_choking
          @voice_states.select { |v| v.state == :choking }.min_by(&:choke_end)
        end

        def oldest_active
          @voice_states.select(&:active?).min_by(&:on_seq)
        end

        # Returns [policy, voice] for the lane to steal for a note on +key+.
        # With +:same_note+ false, skips the :same_note policy and lanes
        # playing +key+ (unless no other lane can be stolen).
        def steal_victim(key, same_note: true)
          active = @voice_states.select(&:active?)
          candidates = unprotected(active)
          policies = @steal

          unless same_note
            policies = @steal - [:same_note]
            others = candidates.reject { |v| v.key == key }
            candidates = others unless others.empty?
          end

          policies.each do |policy|
            victim = case policy
                     when :same_note
                       same = active.select { |v| v.key == key }
                       @retrigger == :quietest ? same.min_by { |v| [quietness(v), v.on_seq] } : same.max_by(&:on_seq)
                     when :oldest_released
                       candidates.select { |v| v.state == :released }.min_by(&:off_seq)
                     when :oldest
                       candidates.min_by(&:on_seq)
                     when :quietest
                       candidates.min_by { |v| [quietness(v), v.on_seq] }
                     end
            return [policy, victim] if victim
          end

          [:oldest, candidates.min_by(&:on_seq)]
        end

        # Removes lanes holding protected notes from +active+, unless that
        # would leave nothing.
        def unprotected(active)
          return active if @protect.empty?

          sounding = active.select { |v| v.state == :sounding }
          return active if sounding.length < 2

          keep = []
          keep << sounding.min_by { |v| [Allocator.pitch_value(v.note), v.on_seq] } if @protect.include?(:lowest)
          keep << sounding.max_by { |v| [Allocator.pitch_value(v.note), -v.on_seq] } if @protect.include?(:highest)

          rest = active - keep
          rest.empty? ? active : rest
        end

        # A sort key for the :quietest policy.
        def quietness(voice)
          check = voice.lane.level_check
          return [0, check.call.to_f] if check
          [voice.state == :released ? 0 : 1, voice.velocity || 0]
        end

        # Mono mode note-on: pushes the note on the stack, and plays it if
        # it takes over (legato if another note was sounding).
        def mono_on(e)
          mono_restrike(e) if @same_key == :restrike
          @stack << e
          target = mono_target
          prev = @playing
          return if prev && target.equal?(prev)

          voice = @voice_states[0]
          if prev
            send_to(voice, Event.note_off(prev.note, channel: prev.channel, time: e.time))
            mono_play(voice, target, e.time, legato: true)
          else
            # (the lane already has the ended note's note-off at this time)
            touching = @legato == :touching && @ended && @ended_at == e.time
            mono_play(voice, target, e.time, legato: touching)
          end
        end

        # For +same_key: :restrike+ in mono mode: drops the note stack's
        # entries for note-on +e+'s key, ending the sounding note if it is
        # one of them (so #mono_on plays +e+ as a fresh, non-legato note).
        def mono_restrike(e)
          old = @stack.select { |x| x.channel == e.channel && x.note == e.note }
          return if old.empty?

          @stack.reject! { |x| old.any? { |o| o.equal?(x) } }
          return unless old.any? { |o| o.equal?(@playing) }

          voice = @voice_states[0]
          send_to(voice, Event.note_off(@playing.note, channel: @playing.channel, time: e.time))
          @playing = nil
          voice.state = :released
          voice.off_seq = next_seq
        end

        # Mono mode note-off: removes the oldest matching note from the
        # stack, and if it was sounding, returns to the next held note
        # (legato) or releases the lane.
        def mono_off(e)
          idx = @stack.index { |x| x.channel == e.channel && x.note == e.note }
          return unless idx

          removed = @stack.delete_at(idx)
          return unless removed.equal?(@playing)

          voice = @voice_states[0]
          send_to(voice, e)

          if @stack.empty?
            @playing = nil
            @ended = removed
            @ended_at = e.time
            voice.state = :released
            voice.off_seq = next_seq
          else
            mono_play(voice, mono_target, e.time, legato: true)
          end
        end

        # Sends held note-on +entry+ to the mono lane at +time+.
        def mono_play(voice, entry, time, legato:)
          @playing = entry
          voice.state = :sounding
          voice.channel = entry.channel
          voice.note = entry.note
          voice.velocity = entry.velocity
          voice.on_seq = next_seq
          event = entry.time == time ? entry : entry.at(time)
          send_to(voice, legato ? event.with(legato: true) : event)
        end

        # How many note-ons of +key+ ([channel, note]) the mono lane holds.
        def mono_held(key)
          @stack.count { |x| x.channel == key[0] && x.note == key[1] }
        end

        # The held note that sounds in mono mode, by #priority (the newest
        # wins ties).
        def mono_target
          case @priority
          when :last then @stack.last
          when :low then @stack.each_with_index.min_by { |x, idx| [Allocator.pitch_value(x.note), -idx] }.first
          when :high then @stack.each_with_index.max_by { |x, idx| [Allocator.pitch_value(x.note), idx] }.first
          end
        end

        # Mono mode all notes off (CC 123) or all sound off (CC 120, with
        # +:choke+): forgets held notes on +channel+ and ends the sounding
        # one if it's on that channel.
        def mono_clear(channel, time, choke:)
          @stack.reject! { |x| x.channel == channel }
          return unless @playing&.channel == channel

          voice = @voice_states[0]
          @playing = nil
          if choke
            send_to(voice, Event.choke(voice.note, channel: channel, time: time))
            voice.state = :choking
            voice.choke_end = time + @choke_time
          else
            send_to(voice, Event.note_off(voice.note, channel: channel, time: time))
            voice.state = :released
            voice.off_seq = next_seq
          end
        end

        # A :choke event +e+ on the input (another allocator's lane): chokes
        # the lanes playing its key (sounding or released) and forgets its
        # held note-ons, whose note-offs won't come.
        def choke_key(e)
          key = [e.channel, e.note]
          @held.delete(key)
          @voice_states.each do |v|
            choke(v, e.time) if (v.state == :sounding || v.state == :released) && v.key == key
          end
        end

        # Mono mode's #choke_key: drops the key's note-ons from the note
        # stack; a sounding one hands over to the next held note (legato,
        # as a note-off would) or is choked when none is left, and a
        # released lane of the key is choked.
        def mono_choke(e)
          key = [e.channel, e.note]
          voice = @voice_states[0]
          playing = @playing && [@playing.channel, @playing.note] == key
          @stack.reject! { |x| x.channel == e.channel && x.note == e.note }
          if playing && !@stack.empty?
            send_to(voice, Event.note_off(@playing.note, channel: @playing.channel, time: e.time))
            mono_play(voice, mono_target, e.time, legato: true)
          elsif playing || (voice.state == :released && voice.key == key)
            @playing = nil
            send_to(voice, Event.choke(e.note, channel: e.channel, time: e.time))
            voice.state = :choking
            voice.choke_end = e.time + @choke_time
          end
        end

        # Sends note-offs to every lane sounding on +channel+ (CC 123).
        def release_channel(channel, time)
          @voice_states.each do |v|
            next unless v.state == :sounding && v.channel == channel
            count = v.slots.length
            detach(v)
            count.times do send_to(v, Event.note_off(v.note, channel: channel, time: time)) end
            v.state = :released
            v.off_seq = next_seq
          end
          forget_channel(channel)
        end

        # Chokes every active lane on +channel+ (CC 120).
        def choke_channel(channel, time)
          @voice_states.each do |v|
            choke(v, time) if v.active? && v.channel == channel
          end
          forget_channel(channel)
        end

        # Forgets held notes on +channel+, so a later note on the same key
        # isn't ended by an old note-off that never arrives (some
        # sequencers send CC 123 instead of note-offs).
        def forget_channel(channel)
          @held.delete_if { |(ch, _), _| ch == channel }
        end

        public

        # Returns a number for comparing note pitches (MIDI note numbers):
        # Numerics as they are, Notes by number, and Pitches from their
        # frequency at A4 = 440 Hz.
        def self.pitch_value(note)
          case note
          when Numeric then note
          when Note then note.number
          when Pitch then 69 + 12 * Math.log2(note.frequency / 440.0)
          else note.to_f
          end
        end
      end
    end
  end
end
