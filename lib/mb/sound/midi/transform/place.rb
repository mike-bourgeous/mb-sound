module MB
  module Sound
    module MIDI
      class Transform
        # One synth's own place in a stream that other graphs read too (each
        # Synth makes one for the Notes or Stream it is given).
        #
        # A stream's readers each have a cursor, and a synth that rests (muted,
        # stopped) stops reading.  Two synths on one keyboard, one muted for a
        # second: it came back playing what had been played meanwhile, and
        # stayed a second late; and a synth made then began at the slowest
        # reader, with the notes the other had missed (graph-start-1).
        #
        # Where its graph starts, wakes, or is moved by a seek
        # (Sequence::TimelineNode#start_at, which says so to clips), the next
        # read asks where the stream's present is (Source#present).  If that has
        # passed this place, the graph rested, and goes on from the present, as
        # far ahead of it as before (a part inside `.oversample` reads ahead).
        # Its own time goes on without a gap: voices, envelopes, and lanes know
        # nothing of it.  What the gap held isn't played, but what must not be
        # lost is passed on where it goes on: the ends of its notes, the pedals'
        # moves, and each controller's last value.
        #
        # The stream, and the transforms before it, are shared: an arpeggio or a
        # `humanize` that two synths play is one, with one count and one draw.
        #
        # For a synth that nobody shares anything with, and outside a Session,
        # everything passes through as if it weren't there.
        class Place < Transform
          include Sequence::TimelineNode
          node_traits memory: :none, timeline: :events

          PEDALS = [64, 66, 67].freeze
          private_constant :PEDALS

          class << self
            # Whether a synth given +source+ takes a place in it: a stream that
            # may have other readers, but not a voice's.
            def for?(source)
              stream = source.is_a?(Stream) ? source : (source.is_a?(MB::Sound::Notes) ? source.to_midi_stream : nil)
              !stream.nil? && !stream.source.is_a?(Allocator::LaneSource)
            end

            # The place in what synth stream +stream+ is made from, or nil.
            def of(stream)
              s = stream&.source
              s = s.parent&.source while s.is_a?(Transform) && !s.is_a?(Place) && !s.is_a?(Merge)
              s if s.is_a?(Place)
            end

            # True if +stream+ goes through transforms, but for a place.
            def changed?(stream)
              s = stream.source
              s = s.parent.source if s.is_a?(Place)
              s.is_a?(Transform)
            end

            # Has the place in +to+, a synth's stream in a rebuilt graph, go on
            # for the one in +from+ (Session::Carry).
            def hand_over(from, to)
              a = of(from)
              b = of(to)
              b.go_on_for(a) if a && b && !a.equal?(b)
            end
          end

          # How many notes of each key ([channel, note]) that are still down it
          # left out.
          attr_reader :missed
          protected :missed

          def initialize(parent)
            super
            @starting = false # (or the session frame it starts on)
            @fresh = true # (nothing of it was heard: it takes the controllers that stand)
            @missed = {}
            @lead = 0r
            @ahead = nil
            @own_ahead = 0r # (#own_ahead, as it was applied last)
            @join_in = false
            @ring = nil # (what #ring_out was given, until its stop comes)
            @back = nil # (what #end_ring_out was given, until that comes)
            @silent_to = nil
            @silent_from = nil # (the stream time from which it takes no more notes)
            @seen_block = nil # (the player's frame in the last block)
            @seen_frame = nil # (a session frame, and where this read from there)
            @seen_from = nil
            @node_type_name = 'place'
          end

          # How far ahead of the timeline this synth's track plays (whole notes;
          # `lead:` and `nudge:`, Arrangement#set_ahead).  A clip's source has
          # one, too, for all tracks that play it: the last one built.
          attr_writer :ahead

          # Has the notes that it would leave out, of a clip that other tracks
          # play on, sound from where it starts next, partway through
          # (MIDI::ClipSource#join_in: the graph that an undo brings back).
          def join_in(at_start: true)
            @join_in = true
            self
          end

          # Ends this synth's notes at timeline position +time+ and leaves out
          # those that start later, for a track that rings out while others play
          # the clip on (Session::Tails): MIDI::ClipSource#ring_out, for one
          # reader.  (+keys+ and +stay+ are a track's own clip's.)
          def ring_out(time, choke: false, keys: false, stay: false)
            @ring = [time, choke]
            @back = nil
            self
          end

          # Takes notes again: from +time+ on, or from where it starts next.
          # Without +replay+ (an undo) those in progress there sound too.
          def end_ring_out(time: nil, replay: true)
            if time && @silent_from then @back = [time, replay]
            else @silent_from = @back = nil
            end
            @ring = nil
            self
          end

          # (a synth's place has no keys beside its notes: MIDI::ClipSource#port)
          def port = nil

          # (what stands is sent as the synth starts to read: #arrive)
          def standing_controls = []

          def go_on_for(old)
            @fresh = false
            @missed = old.missed.dup
            read_with(old) if old.parent.equal?(@parent) && old.input_cursor - input_cursor > AHEAD
          end

          # Beside other tracks this goes on from their present, and not from
          # where +old+ had read ahead to for its resampler: the new one reads
          # ahead by itself, and played that much early.
          def read_with(old)
            super
            # (what a synth played through a transform of its own had that one there)
            return unless old.is_a?(Place)
            return if (session = Session.span&.session).nil? || !session.source_shared?(midi_roots)
            late = input_late - old.lead_in(session)
            @late = late if late > 0
          end

          # How far (seconds) this reads ahead of its graph's frames in
          # +session+.
          def lead_in(session)
            now = @seen_frame && time_at(session, @seen_frame, session.sample_rate)
            now ? @lead = MB::M.max(@seen_from - now - @own_ahead, 0r) : @lead
          end

          private

          # (the frame it starts on: a slot's content may start partway through
          # the block that its player reads)
          def timeline_start(time, _origin)
            span = Session.span
            @starting = span&.moving ? span.frame_of(time) : true
          end

          def read_events(from, to)
            span = Session.span
            caught = nil
            if span
              frame = span.session.player_frame || span.frame
              unless frame == @seen_block && !@starting
                at = @starting.is_a?(Integer) && @starting > frame ? @starting : frame
                caught = arrive(from, span, at) if @starting
                @seen_block = frame
                @seen_frame = at
                @seen_from = from
              end
            end
            return ring_events(from, to, span, caught) { super } if span && (@ring || @back)
            events = super
            caught ? caught.concat(events) : events
          end

          # A read in which a ring-out may begin or end (the block reads the
          # events, past #process).
          def ring_events(from, to, span, caught)
            if @ring && (at = ring_time(@ring[0], from, to, span))
              choke = @ring[1]
              @ring = nil
              @silent_from = at
            elsif @back && (back = ring_time(@back[0], from, to, span))
              replay = @back[1]
              @back = nil
              @silent_to = back
            end
            events = [*caught, *yield]
            if at
              # (the ends in this read are of notes from before: those that
              # started later are left out)
              events, after = events.partition { |e| e.time < at }
              events.concat(after.map { |e| e.type == :note_off ? e.at(at) : e }.sort_by.with_index { |e, i| [e.time, i] })
              held = @parent.standing(at + input_late).select { |e| e.type == :note_on && !@missed.key?([e.channel, e.note]) }
              ends = held.map { |e| Event.note_off(e.note, channel: e.channel, time: at) }
              ends.concat((held + after).map(&:channel).compact.push(0).uniq.map { |c| Event.cc(ClipSource::ALL_SOUND_OFF, 0, channel: c, time: at) }) if choke
              # (left out from here: what sounds again if an undo brings it back)
              held.each { |e| @missed[[e.channel, e.note]] = 1 }
              i = events.index { |e| e.time > at } || events.length
              events.insert(i, *ends)
            elsif back
              @silent_from = @silent_to = nil
              events.insert(events.index { |e| e.time >= back } || events.length, *joined(back + input_late, back)) unless replay
            end
            events
          end

          # The stream time in the read [from, to) at which the graph is at
          # timeline position +time+ (+from+, if that has passed), or nil.
          def ring_time(time, from, to, span)
            here = span.moving ? Sequence::Transport.position_at(span.pos, @seen_frame - span.frame, span.per_sample) : span.pos
            at = @seen_from - @lead + span.session.transport.seconds_of((time || here).to_r - here)
            at < to ? MB::M.max(at, from) : nil
          end

          # Moves on to the stream's present if the graph rested, or is new.
          # Returns what it still needs of what it left out, at +from+, or nil.
          def arrive(from, span, frame)
            @starting = false
            joining = @join_in
            @join_in = false
            session = span.session
            rate = span.sample_rate
            now = present(session, frame, rate) + input_late
            place = from + input_late
            shared = session.source_shared?(midi_roots)
            return nil unless @fresh || shared || now - place > AHEAD

            lead_in(session)
            fresh = @fresh
            @fresh = false
            @own_ahead = own_ahead(session, shared)
            midi_roots.each { |r| r.read_behind(-@own_ahead) } if @own_ahead < 0
            target = now + @lead + @own_ahead
            # (a new one may be made where others have read ahead to; one that plays
            # never goes back)
            return fresh ? standing_now(from) : nil if place == target || (place > target && !fresh)

            catch_up if target - place > AHEAD
            gap = place < target ? @input.events(place, target) : []
            @input.cursor = target
            @late = target - from
            out = kept(gap, from)
            return standing_now(from) if fresh
            joining ? out.concat(joined(target, from)) : out
          end

          # The notes left out that are in progress at the input's stream time
          # +target+, to sound from +from+ (#join_in).
          def joined(target, from)
            source = midi_roots[0]
            return [] if realtime_input? || (source.respond_to?(:joining?) && source.joining?)
            notes = @parent.standing(target).select { |e| e.type == :note_on && @missed.key?([e.channel, e.note]) }
            notes.each { |e| @missed.delete([e.channel, e.note]) }.map { |e| e.at(from) }
          end

          # How far (seconds) this graph plays ahead of a clip it shares: its
          # track's ahead, less what the clip's source has (see #ahead=).
          def own_ahead(session, shared)
            return 0 if @ahead.nil?
            source = midi_roots[0]
            # (live input has no ahead to play; a nudge later delays it, beside
            # another track)
            ahead = if source.respond_to?(:ahead) then @ahead - source.ahead
                    else shared ? MB::M.min(@ahead, 0) : 0
                    end
            ahead == 0 ? 0 : session.transport.seconds_of(ahead)
          end

          # The controllers that stand as this graph starts to read, at +from+,
          # or nil.  A key that is down isn't played, as a clip doesn't play
          # notes from before its launch (GC6).
          def standing_now(from)
            events = @parent.standing_controls
            if Stream::Standing.held_keys.include?(:synths) && realtime_input?
              @missed.clear
            else
              events = events.reject { |e| e.type == :note_on || e.type == :poly_pressure } unless Stream::Standing.held_keys.empty?
              @parent.standing(from + input_late).each { |e| @missed[[e.channel, e.note]] = 1 if e.type == :note_on }
            end
            events.empty? ? nil : events.map { |e| e.at(from) }
          end

          # The events of +gap+ to pass on at +time+, in their order: the last
          # value of each controller, every move of a pedal, and the ends of
          # notes from before it, and the pressure on those that still sound.
          def kept(gap, time)
            return [] if gap.empty?

            stands = Stream::Standing.new.note(gap)
            last = {}.compare_by_identity
            stands.controls.each { |e| last[e] = true }
            out = gap.select { |e|
              case e.type
              when :note_on
                key = [e.channel, e.note]
                @missed[key] = (@missed[key] || 0) + 1
                false
              when :note_off then !left_out?(e)
              when :cc
                forget(e)
                last.key?(e) || PEDALS.include?(e.note) || e.note >= 120
              else last.key?(e)
              end
            }
            out.concat(stands.pressures.reject { |e| @missed.key?([e.channel, e.note]) })
            out.map { |e| e.at(time) }
          end

          # Drops the ends of the notes it left out.
          def process(events, _from, _to)
            return events if @missed.empty? && @silent_from.nil?

            events.reject { |e|
              if e.type == :note_on && @silent_from && e.time >= @silent_from && (@silent_to.nil? || e.time < @silent_to)
                key = [e.channel, e.note]
                @missed[key] = (@missed[key] || 0) + 1
                next true
              end
              forget(e)
              # (a key that was let go unheard is pressed again: its end is this one's)
              @missed.delete([e.channel, e.note]) if e.type == :note_on && realtime_input?
              e.type == :note_off ? left_out?(e) : e.type == :poly_pressure && @missed.key?([e.channel, e.note])
            }
          end

          # (a line typed again plays no note this one left out)
          def past_output(events, _time)
            return events if @missed.empty? || !realtime_input?
            events.reject { |e| (e.type == :note_on || e.type == :note_off) && @missed.key?([e.channel, e.note]) }
          end

          # True if note-off +e+ ends a note that was left out.
          def left_out?(e)
            key = [e.channel, e.note]
            n = @missed[key] or return false
            n > 1 ? @missed[key] = n - 1 : @missed.delete(key)
            true
          end

          def forget(e)
            @missed.delete_if { |(ch, _), _| ch == e.channel } if e.all_notes_off?
          end
        end
      end
    end
  end
end
