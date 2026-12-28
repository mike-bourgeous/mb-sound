module MB
  module Sound
    module MIDI
      class ClipSource
        # How long the notes of a track's clip sound while its legato knob
        # (:"bass/legato", Session::Faders#legato_fader) is there: each note's
        # end is decided where it comes, by the share the knob gives then, so
        # a turn is heard on the notes that sound, none hangs when it goes
        # down, and past 1 they overlap across the loop's end as at any join.
        # Without the knob the clip's own shares play (Clip#edges), and none
        # of this runs.
        #
        # An arpeggiator decides by which notes overlap, and an echo by which
        # still sound, and Clip#arp and #echo have done that when the clip was
        # made.  With the knob the line before it plays
        # here instead, through the same transforms live (#chain), so the knob
        # is the size of the chord that is arpeggiated.  What the knob can't
        # reach that way (`arp(...).reverse`) plays as it was made.
        #
        # The knob is read at the start of a block, and on a grid of
        # MOVING seconds while it moves: the same notes at any buffer size,
        # their ends within a millisecond or so.
        module Legato
          # How often a moving knob is read, in seconds.
          MOVING = 1/750r

          # Says whose legato knob these notes follow: player +name+ of
          # +session+ (Session#add).
          def legato_of(session, name)
            @legato_session = session
            @legato_name = name
            @legato_seen = nil
          end

          # Runs what the knob needs the first time it is heard, for +clip+,
          # on the calling thread: what is compiled there isn't where a block
          # waits for it.
          def self.rehearse(clip, transport)
            made = clip.played_through or return
            src = ClipSource.new(clip, transport: transport)
            Chain.new(src, made, 0r, 1r, 0r, transport).read(0r, 1/100r)
          end

          # Has this source follow the knob that source +outer+ does.
          def legato_as(outer)
            @legato_outer = outer
          end

          # The knob these notes follow, or nil.  Asked at every read: looked
          # up again only when the Session's knobs changed.
          def legato_knob
            return @legato_outer.legato_knob if @legato_outer
            s = @legato_session or return nil
            g = s.knob_generation
            return @legato_knob if g == @legato_seen

            @legato_seen = g
            k = s.legato_fader(@legato_name)
            unless k.equal?(@legato_knob)
              @legato_left = k.nil? && !(@open || @chain).nil?
              @legato_knob = k
              @open = @chain = @ending = nil
              @quiet_frame = nil
            end
            k
          end

          # The share the knob gives at clip position +pos+ (stream time +t+).
          def legato_share(knob, pos, t)
            at = @clock ? clock_timeline(t) : pos + @origin - @ahead
            v = MIDI::Param.peek { knob.value_at(at) }
            Sequence::Duration.rational(v)
          end

          private

          # The notes in progress are others from here on (a start, a seek, a
          # swap).
          def legato_restart
            @open = @chain = @ending = @legato_left = nil
          end

          # The edges Clip#edges gives for clip positions [+wn_from+, +wn_to+)
          # (stream times from +from+ at +wnps+), each note ending as +knob+
          # says (@open: the notes in progress, #legato_turnover).
          def legato_edges(knob, from, wn_from, wn_to, wnps, early, fills)
            share = legato_share(knob, wn_from, from)
            ons = @clip.edges(wn_from, wn_to, early: early, fills: fills).select { |_, type,| type == :on }
            i = 0
            out = []
            each_steady(knob, share, from, wn_from, wn_to, wnps) do |a, b, f|
              while i < ons.length && ons[i][0] < b
                on, _, e, cycle = ons[i]
                @open << [e, on, cycle]
                out << [on, :on, e, cycle]
                i += 1
              end
              @open.reject! { |e, on, cycle|
                off = on + e.sounds(f)
                next false unless off < b
                # (one of no length, whole; one the knob now ends in the past, here)
                off = MB::M.max(MB::M.max(off, on), a)
                out << [off, :off, e, cycle, off == on]
              }
            end
            @legato_now = share
            return Sequence::Clip::NO_EDGES if out.empty?

            out.sort_by.with_index { |(time, type, _e, _c, zero), n| [time, type == :off ? (zero ? 3 : 0) : 2, n] }
          end

          # The pieces of a read over which the knob stands still (all of it,
          # as a rule), each with its share.
          def each_steady(knob, share, from, wn_from, wn_to, wnps)
            to = from + Sequence::TempoMap.seconds_for(wn_to - wn_from, wnps)
            last = to - (to - from) / 1024
            return yield(wn_from, wn_to, share) if legato_share(knob, wn_from + Sequence::TempoMap.whole_notes_for(last - from, wnps), last) == share

            t = from
            pos = wn_from
            while t < to
              nxt = MB::M.min(((t / MOVING).floor + 1) * MOVING, to)
              stop = nxt == to ? wn_to : wn_from + Sequence::TempoMap.whole_notes_for(nxt - from, wnps)
              yield(pos, stop, t == from ? share : legato_share(knob, pos, t))
              t = nxt
              pos = stop
            end
          end

          # The notes in progress at clip position +pos+, as [event, start,
          # cycle].
          def legato_open(pos, share, fills, early)
            @clip.sounding_at(pos, fills: fills, early: early, share: share).map { |e, _off, on| [e, on, 0] }
          end

          # What a read at stream time +time+ (clip position +pos+) begins
          # with where the knob came or went: note-offs for notes in progress
          # that nothing ends any more.
          def legato_turnover(knob, time, pos, fills, early)
            if knob && @open.nil?
              share = legato_share(knob, pos, time)
              @open = legato_open(pos, share, fills, early)
              legato_strays(time, @open.map { |e,| legato_key(e) })
            elsif knob.nil? && @legato_left
              @legato_left = nil
              legato_strays(time, @clip.sounding_at(pos, fills: fills, early: early).map { |e,| legato_key(e) })
            end
          end

          # The key clip event +e+ sounds on here.
          def legato_key(e)
            q = @key_chains && @key_chains[e.value]
            [@channel, q && !q.empty? ? q.first : e.value]
          end

          # The note-offs, at stream time +time+, of the notes that sound but
          # those on +keys+.
          def legato_strays(time, keys)
            left = @sounding ? @sounding.dup : {}
            keys.each { |k| left[k] > 1 ? left[k] -= 1 : left.delete(k) if left[k] }
            left.flat_map { |(channel, note), n| Array.new(n) { Event.note_off(note, channel: channel, time: time) } }
          end

          # The Events of a read played through the clip's own line and
          # transforms, live (see above), or nil where the clip isn't made so.
          def chain_events(from, to, wn_from, wn_to)
            return nil if @clock
            if @chain.nil?
              made = @clip.played_through or return nil
              @chain = Chain.new(self, made, from, wn_from, @origin, transport)
              # (the steps that sound end where they would have)
              @ending = @clip.sounding_at(wn_from).map { |e, off,| [e, off] }
              turned = legato_strays(from, @ending.map { |e,| legato_key(e) })
            end
            events = @chain.read(from, to)
            events = legato_ends(from, wn_from, wn_to) + events if @ending
            turned ? turned + events : events
          end

          # The note-offs of the steps in progress as the line took over
          # (@ending: [event, end]) that come before clip position +wn_to+.
          def legato_ends(from, wn_from, wn_to)
            due, @ending = @ending.partition { |_, off| off < wn_to }
            @ending = nil if @ending.empty?
            due.map { |e, off| Event.note_off(key_note_off(e.value), channel: @channel, time: from + Sequence::TempoMap.seconds_for(off - wn_from, transport.whole_notes_per_second)) }
          end

          # The clip's line playing through its transforms from where a clip
          # source is.
          class Chain
            # +made+ is Clip#played_through.  Starts before clip position
            # +pos+, on the whole note before the oldest note that can still
            # sound began, and plays up to it unheard.
            def initialize(outer, made, from, pos, origin, transport)
              base, transforms = made
              src = ClipSource.new(base, channel: outer.channel, follow_key: outer.follow_key)
              src.legato_as(outer)
              knob = outer.legato_knob
              share = knob ? outer.legato_share(knob, pos, from) : 1
              back = MB::M.max(pos - (base.events.map(&:length).max || 0) * MB::M.max(share, 1), 0r)
              back = back.floor.to_r
              # (what a transform draws, it draws from the clip's seed)
              @out = MB::Sound.with_seed(base.seed) {
                MIDI::Stream.for(transforms.reduce(MIDI::Stream.new(src)) { |s, (name, args, kwargs, block)| s.public_send(name, *args, **kwargs, &block) })
              }
              [@out, *@out.graph].grep(Sequence::TimelineNode).uniq.each { |n| n.start_at(back + origin, origin: origin, launch: origin, transport: transport) }
              @reader = @out.reader
              before = Sequence::TempoMap.seconds_for(pos - back, transport.whole_notes_per_second)
              # (what sounds there started unheard, and ends so)
              @unheard = Hash.new(0)
              @reader.next(before).each { |e| @unheard[[e.channel, e.note]] += e.note_on? ? 1 : -1 if e.note? } if before > 0
              @unheard = @unheard.any? { |_, n| n > 0 } ? @unheard : nil
              @offset = from - before
            end

            # Its Events for the outer source's stream times [+from+, +to+).
            def read(from, to)
              events = @reader.next(to - from)
              events = events.reject { |e| unheard?(e) } if @unheard
              events.map { |e| e.at(e.time + @offset) }
            end

            private

            def unheard?(e)
              return false unless @unheard && e.note_off? && @unheard[k = [e.channel, e.note]] > 0
              @unheard[k] -= 1
              @unheard = nil if @unheard.none? { |_, n| n > 0 }
              true
            end
          end
        end
        include Legato
      end
    end
  end
end
