module MB
  module Sound
    module MIDI
      # Shared behavior for MIDI event sources (FileSource, ClipSource, and
      # later a live source), which a Stream reads.  Sources have no clocks:
      # whoever reads them says how far to read, in Rational seconds of
      # stream time (time since the stream started), so the reader's
      # position is the clock.
      #
      # Including classes implement #read_events(from, to), returning the
      # Events with times in [from, to) in time order, and may override
      # #ended?, #music_end, and #seek_to (see below).
      #
      # #seek and #restart move the source's content (the file or clip
      # position) while stream time keeps counting: after `seek(t)`, the
      # content at +t+ plays at the source's current #position.  They
      # increment #generation, so streams and transforms can tell that the
      # content jumped.
      #
      # A live source may return events slightly before +from+ (late
      # events); Stream moves those to +from+.
      #
      # Sources that know their content may also tell which note would be
      # sounding at a jump (#chase) and which note comes first
      # (#first_note), so held values like note numbers can jump to the
      # note at the new position (see MB::Sound::Notes).
      module Source
        include GraphNode::Nameable
        include GraphNode::Traversable

        # Sources make events (see GraphNode::Traversable#port_type).
        def port_type
          :notes
        end

        # The note to chase where the content last jumped (see
        # Source#chase): the #generation of the jump, the stream +time+ of
        # the jump, a note-on +event+ for the note, and whether the note
        # +starts+ right at the jump (its own note-on follows at the same
        # time, so it plays as the first note after the jump: a glide with
        # +from:+ still glides into it).  Sources that know their content
        # (ClipSource) also give the +previous+ note (a note-on Event, or
        # nil for the first note of a non-looping clip) and the stream
        # seconds +elapsed+ since the chased note started, so a glide can
        # resume where it would be (tweens; see Notes::Glide).  +resume+
        # is +elapsed+ when the chased note sounded in the content playing
        # now (it started after the clip's launch or swap, so an
        # uninterrupted run would have played it), else nil: one-shot
        # sampler voices start the note's sample that far in (see
        # Notes#resume).  ClipSource also gives the chased event's +index+
        # among its cycle's events (Sequence::Clip#event_index), so a glide
        # with a curve per step picks the chased step's (tween-curves-1).
        Chase = Data.define(:generation, :time, :event, :starts, :previous, :elapsed, :resume, :index) do
          def initialize(generation:, time:, event:, starts: false, previous: nil, elapsed: nil, resume: nil, index: nil)
            super
          end
        end

        # Stream time (Rational seconds) up to which this source has been
        # read.
        def position
          @position ||= 0r
        end

        # The most (seconds) that a part of a graph reads ahead of the rest for
        # its resampler (`.oversample`): one that is further behind than this
        # rested.
        AHEAD = 1/100r

        # Frames by which reads through a resampler fall short of a block.
        SLACK = 64

        # The sources this one is made from by transforms, as far as they count
        # one stream time: itself, for a source of its own.
        def midi_roots = [self]

        # The stream time of this source that session frame +frame+ stands for:
        # its present, whoever has read it and however far (graph-start-1).
        #
        # It is an anchor and the +session+'s frames since, at +rate+, as long
        # as somebody reads.  Where nobody did for a while the source stood
        # still, and goes on where it was read to.  Asked only where a graph
        # starts, wakes, or is moved by a seek (Sequence::TimelineNode#start_at),
        # so nothing is counted while it plays.
        def present(session, frame, rate)
          now = time_at(session, frame, rate)
          return now if now && now <= position + SLACK / rate.to_r + (@behind || 0)

          # (the Session held weakly: each counts its own frames)
          (@presents ||= ObjectSpace::WeakKeyMap.new)[session] = [frame, position].freeze
          position
        end

        # Says that a graph reads this source +seconds+ behind its present
        # (`nudge:` beside another track), so #present doesn't take it for one
        # at rest while that graph alone reads it.
        def read_behind(seconds)
          @behind = seconds if @behind.nil? || seconds > @behind
        end

        # The stream time that session frame +frame+ stood for since the last
        # time #present found this source at rest, or nil before that.
        def time_at(session, frame, rate)
          a = @presents && @presents[session]
          a && frame >= a[0] ? a[1] + (frame - a[0]) / rate.to_r : nil
        end

        # The controllers, bends, and channel pressures that stand before this
        # source is first read (Stream::Standing#controls): none, unless it is
        # fed by something that went on before.
        def standing_controls
          []
        end

        # Changes when what stands is forgotten (Session::MidiInput).
        def standing_epoch = 0

        # Counts #seek and #restart calls, so readers can tell when the
        # content jumped.
        def generation
          @generation ||= 0
        end

        # True if this source is fed from a real-time input (a keyboard,
        # the terminal UI's virtual keyboard, a Session's MIDI input, or a
        # take replaying one), where a note-on for a key that is already
        # held means a note-off went missing, so synths and Notes restrike
        # the key instead of counting overlapping notes (see
        # Allocator's +:same_key+).  False for files, clips, and the
        # sources made from them.
        def realtime_input?
          false
        end

        # Returns the Events with stream times in [+from+, +to+), in time
        # order, and moves the #position to +to+.  Reading from after the
        # position skips the events in between (a jump; see below); reading
        # from before it starts at the position (events are never returned
        # twice).
        #
        # Sources keep note-ons and note-offs balanced: when the content
        # jumps (#seek, #restart, skipping, a timeline jump or clip swap),
        # notes still sounding get note-offs at the jump, and note-offs for
        # notes that aren't sounding (e.g. notes that started before a seek
        # point) are left out.
        def read(from, to)
          from = from.to_r
          to = to.to_r
          if from.equal?(@position) # (reading on from the position: one comparison)
            c = to <=> from
            raise ArgumentError, "MIDI read must not end (#{to}) before it starts (#{from})" if c < 0
            return [] if c == 0
          else
            raise ArgumentError, "MIDI read must not end (#{to}) before it starts (#{from})" if to < from

            if from > position
              read_events(position, from)
              @position = from
              @jump_pending = true
            end

            from = position
            return [] if to <= from
          end

          events = read_events(from, to)
          @position = to

          if balance_notes?
            events = [Jump.new(from), *events] if @jump_pending # (events may be frozen)
            events = balance(events)
          end
          @jump_pending = false

          events
        end

        # Plays the content from +time+ seconds (from the start of the file
        # or clip) at the current #position.  Negative times delay the start.
        def seek(time)
          seek_to(time.to_r)
          jumped
          self
        end

        # Plays the content from the start at the current #position.
        def restart
          seek(0)
        end

        # True once the source has been read past its last event (always
        # false for looping and live sources).
        def ended?
          false
        end

        # The stream time (Rational seconds) of the last event, or nil for
        # looping and live sources.  Sources whose tempo can change give the
        # time at the current tempo.
        def music_end
          nil
        end

        # The note most recently started in the content at the latest jump
        # (#seek, #restart, a timeline jump, or a clip swap; like
        # Sequence::Clip#event_at) as a Chase, or nil if there is none or
        # the source can't tell.  Readers compare
        # Chase#generation to #generation to see whether it belongs to the
        # latest jump.  The note isn't played again (sources only send
        # note-offs at jumps); this is for values that hold the last note,
        # like a note number.
        def chase
          @chase
        end

        # A note-on Event for the first note of the content, or nil if
        # unknown (e.g. live sources), for the starting values of held
        # note numbers and velocities (so oscillators don't start at 0 Hz).
        def first_note
          nil
        end

        def to_s
          node_type_name
        end

        def node_type_name
          @node_type_name ||= "MIDI #{self.class.name.rpartition('::').last}"
        end

        private

        # A marker that #read_events may return among its events where the
        # content jumps in the middle of a read (e.g. a clip swap), so notes
        # sounding at that +time+ get note-offs.
        Jump = Data.define(:time)

        # Records a content jump at the current position: increments the
        # #generation and sends note-offs for sounding notes at the next
        # read.
        def jumped
          @generation = generation + 1
          @jump_pending = true
          @chase = chase_at(position)
        end

        # A Chase for the content at the current position, with stream time
        # +time+, or nil (see #chase).  Uses #chase_event and
        # #chase_starts_note? unless overridden.
        def chase_at(time)
          note = chase_event
          note && Chase.new(generation: @generation, time: time, event: note.at(time), starts: chase_starts_note?)
        end

        # Returns a note-on Event for the note most recently started at the
        # current content position, or nil (see #chase).  Overridden by sources that
        # know their content.
        def chase_event
          nil
        end

        # True if the note #chase_event returns starts exactly at the
        # current content position (see Chase#starts).
        def chase_starts_note?
          false
        end

        # Whether #read keeps notes balanced (see #read); transforms read
        # balanced streams and don't need to.
        def balance_notes?
          true
        end

        # Drops note-offs for notes that aren't sounding, and replaces Jump
        # markers with note-offs for every sounding note.
        def balance(events)
          @sounding ||= {}
          return events if events.empty? # (may be frozen: no Array per read)

          out = []

          events.each do |e|
            if e.is_a?(Jump)
              @sounding.each do |(channel, note), count|
                count.times { out << Event.note_off(note, channel: channel, time: e.time) }
              end
              @sounding.clear
            elsif e.type == :note_on
              key = [e.channel, e.note]
              @sounding[key] = (@sounding[key] || 0) + 1
              out << e
            elsif e.type == :note_off
              key = [e.channel, e.note]
              count = @sounding[key]
              next unless count

              count > 1 ? @sounding[key] = count - 1 : @sounding.delete(key)
              out << e
            else
              out << e
            end
          end

          out
        end

        # Returns the Events in [from, to) of stream time, where +from+ is
        # always the current #position.  Implemented by including classes.
        def read_events(from, to)
          raise NotImplementedError, "#{self.class} must implement #read_events"
        end

        # Moves the content so that content time +time+ is at #position.
        def seek_to(time)
          raise NotImplementedError, "#{self.class} does not support seeking"
        end
      end
    end
  end
end
