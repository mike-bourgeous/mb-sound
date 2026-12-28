module MB
  module Sound
    class Session
      class Hands
        # A clip source's end of its track's Hands: what the keys play, in
        # the source's stream time, merged with what its clip plays
        # (MIDI::ClipSource#read).  The keys go through what live input
        # always did on a track (a key again restarts it; the pedals hold
        # the keys' own notes, never the clip's) and the patch's pitch
        # moves.
        #
        # +mode+ says who plays what both have (see Build#fit):
        # - :share: one voice a key.  Whoever plays it restarts it, and it
        #   ends once both have let go.
        # - :hands: one voice in all.  A key ends the notes the clip holds, and
        #   the clip's new ones wait while any key is down: it is back at its
        #   next note.
        # - :all: every hit of both (drums).
        # - :out: as :share, for a MIDI out (MIDI::OutNode, which ends a key
        #   struck again itself, and sends the keys' at once).
        class Port
          MODES = %i[share hands all out].freeze
          NONE = [].freeze

          # The pedals the keys' own stream answers (MIDI::Transform::Sustain).
          PEDALS = [64, 66, 67].freeze

          attr_accessor :mode

          def initialize(hands, keys: nil, velocity: nil, moves: NONE, cue: false)
            @hands = hands
            @cue = cue
            @keys = keys
            @velocity = velocity
            @moves = moves
            @mode = :hands
            @reserves = nil
            @reserves_open = false
            open_chain
            @chain = @own = [@reader, @tap]
            @had = nil # (the keys down then: #give)
            @given = false # (#restart, or another Port took the keys over: #adopt)
            @offset = 0r # (source time less the chain's)
            @seen = @hands.span_id
            @up_at = nil # (when the last of them was let go)
            @down = {} # ({ [channel, note] => [session frame it went down on, velocity] }: the keys' notes sounding here)
            @clip = nil # ({ key => count }: the clip's notes sounding, while this isn't #idle?)
            @kept_out = {} # ({ key => count }: clip notes that a hand or a hold ended or kept out, whose note-offs are dropped)
            @joined = {} # (the keys both have played, until both let go)
            @clip_held = false
            @cut = false
            @cut_keys = nil # (what #cut ended of @down)
            @strike_cut = false # (#start_again strikes those that are still down)
            @base_frame = @base_time = nil
          end

          # Voices of +allocator+ that are there for the keys alone
          # (MIDI::Allocator#reserve): the first key brings them in, so the
          # clip alone plays as it would without them.
          def reserve(allocator)
            (@reserves ||= []) << allocator
          end

          # True while the keys can still play or end something here.
          def open? = !@cut && (@hands.open? || !@down.empty?)

          # True while a key that began here is down.
          def down? = !@down.empty?

          # True if one was down at source time +time+ or since.
          def down_after?(time) = down? || (!@up_at.nil? && @up_at > time)

          # True if a read has nothing to do here: the clip plays alone.
          def idle?
            return true if @cue && @hands.session.reading_player&.name != @hands.track
            !@strike_cut && @hands.span_id == @seen && !@hands.clip_held && !@clip_held && @down.empty? && @kept_out.empty? && @joined.empty? && !@chain[1].pending? &&
              (@hands.standing.empty? || !@chain[1].fresh?)
          end

          # The source's events for its time [from, to): +events+ (its
          # clip's; +sounding+ the notes the clip held at +from+) and the
          # keys'.  +ring+ is the time from which the source rings out
          # (MIDI::ClipSource#ring_out: the keys end there with the clip),
          # with +choke+ for a spill-over, or +last+ when those down play on
          # until they are let go, and only new ones are kept out.
          def merge(events, sounding, from, to, ring: nil, choke: false, last: false)
            note_base(from)
            return events if @cut
            live = keys_events(from, to, ring, last)
            hold = hold_turn(from, to)
            @clip ||= sounding ? sounding.dup : {}
            out = mix(events, live, hold)
            @clip = nil if @down.empty? && @kept_out.empty? && @joined.empty? && !@clip_held
            # (its keys are up: the source's own chain from here on)
            if @chain != @own && @down.empty? && !@chain[1].pending?
              @own[1].seen!
              @chain = @own
            end
            ring && !last ? cut(out, ring, choke) : out
          end

          # The source's clip plays again after a ring-out.  With +again+ (an
          # undo) the keys that ended with it and are still down are struck.
          def uncut(again: false)
            @cut = false
            @given = @strike_cut = true if again && @cut_keys
          end

          # Goes on for +old+, the Port of the source that a carrying rebuild
          # replaced: its keys down play on here, and end through its chain
          # (what a key began as, a pitch move that changed ends it as).
          def adopt(old)
            @down, @kept_out, @joined, @clip, @clip_held, chain, @seen, @offset, open = old.give
            @chain = chain unless @down.empty? && !chain[1].pending?
            @own[1].seen! if @chain.equal?(@own)
            open_reserves(nil) if open
          end

          # The +events+ of the source's clip before a rebuild landed at stream
          # time +time+ (ClipSource#past), with the keys that are down, which
          # began before them; +sounding+ is what sounds of the clip.
          def past(events, sounding, time)
            @joined.clear
            @kept_out.clear
            silent = @clip_held || (@mode == :hands && !@down.empty?)
            @kept_out.update(sounding) if silent
            # (a key that the clip holds too is one note, and stays one)
            both = silent || @mode == :all ? NONE : @down.keys & sounding.keys
            both.each { |k| @joined[k] = true }
            # (nil while there is nothing to keep apart, as #merge has it)
            @clip = @down.empty? && !@clip_held ? nil : (silent ? {} : sounding.dup)
            now = @hands.player_frame
            down = @down.map { |(ch, n), (frame, velocity)|
              ago = frame && now ? Rational(now - frame, @hands.sample_rate.to_i) : KEYS_BEFORE
              MIDI::Event.note_on(n, velocity, channel: ch, time: time - MB::M.max(ago, 0))
            }
            list = (down + (silent ? [] : events)).sort_by.with_index { |e, i| [e.time, i] }
            both.empty? || @mode == :out ? list : as_one(list, both)
          end

          # Seconds before the landing that #past has a key begin whose time isn't
          # known: longer than any echo of it.
          KEYS_BEFORE = 60

          # The source's graph starts again: keys down before end, and it hears
          # those from here on (+again+: see #uncut).
          def restart(again: false)
            @given = true
            @strike_cut = again && !@cut_keys.nil?
          end

          # (for #adopt: this one starts anew if its graph comes back, by undo)
          def give
            @given = true
            r, t = @chain
            @had = t.notes_down # (the other reads on through it)
            [@down.dup, @kept_out.dup, @joined.dup, @clip&.dup, @clip_held, [r.stream.reader(at: r.cursor), t], @seen, @offset, @reserves_open]
          end

          private

          def open_chain
            @tap = Tap.new(@hands)
            s = MIDI::Stream.new(@tap, params: false).restrike.sustain
            s = s.keys(*@keys) if @keys
            @reader = @moves.reduce(s) { |st, (m, args, kw, _b)| st.public_send(m, *args, **kw) }.reader
          end

          # Where the piece of the player being rendered starts, in frames
          # and in source time (its first read starts there).
          def note_base(from)
            f = @hands.player_frame
            return if f.nil? || f == @base_frame
            @base_frame = f
            @base_time = from
          end

          # The keys' events for [from, to), in source time.
          def keys_events(from, to, ring, last)
            out = NONE
            if @given
              @given = false
              out = start_again(from)
            elsif @hands.span_id == @seen && @down.empty? && !@chain[1].pending? && (@hands.standing.empty? || !@chain[1].fresh?)
              return NONE
            end
            @seen = @hands.span_id
            reader = @chain[0]
            @offset = from - reader.cursor if reader.cursor + @offset != from
            list = reader.next(to - from)
            return out if list.empty?

            out = out.dup
            list.each { |e|
              next if !e.is_a?(MIDI::Event) || (e.type == :cc && PEDALS.include?(e.note))
              t = MB::M.max(e.time + @offset, from)
              next if ring && t >= ring && (!last || e.type == :note_on)
              e = e.with_velocity(@velocity.call(e.velocity)) if @velocity && e.type == :note_on
              out << e.with(time: t, live: true)
            }
            out
          end

          # The synth is back: the keys it had that are still down, this track's,
          # play on, and the others end.
          def start_again(from)
            struck = @strike_cut ? @cut_keys : {}
            @strike_cut = false
            @cut_keys = nil
            held = ((@had || @chain[1].notes_down) | struck.keys.map { |ch, n| (ch << 7) | n }).select { |k| @hands.down_at?(k, @hands.player_frame) }
            @had = nil
            open_chain
            @tap.unsee!
            @tap.strike(held)
            @chain = @own = [@reader, @tap]
            # (through the new chain, which then knows them)
            again = @reader.next(1r)
            still = again.filter_map { |e| [e.channel, e.note] if e.type == :note_on }
            [@joined, @kept_out].each(&:clear)
            offs(@down.keys - still, from) +
              struck.filter_map { |(ch, n), (_, velocity)| MIDI::Event.note_on(n, velocity, channel: ch, time: from).with(live: true) if still.include?([ch, n]) } +
              again.filter_map { |e| e.at(from) unless e.note? || (e.type == :cc && PEDALS.include?(e.note)) }
          end

          def offs(keys, time) = keys.map { |ch, n| MIDI::Event.note_off(n, channel: ch, time: time).with(live: true) }

          # Where in [from, to) the clip is held or let go (Session::Holds),
          # or nil.
          def hold_turn(from, to)
            return nil if @hands.clip_held == @clip_held
            f = @hands.clip_turn
            return from if f.nil? || @base_frame.nil?
            t = @base_time + Rational(f - @base_frame, @hands.sample_rate.to_i)
            MB::M.min(MB::M.max(t, from), to)
          end

          def mix(events, live, hold)
            all = events.each_with_index.map { |e, i| [e.time, 2, i, e] }
            live.each_with_index { |e, i| all << [e.time, 1, i, e] }
            all << [hold, 0, 0, nil] if hold
            all.sort! if hold || !live.empty?
            out = []
            all.each { |t, side, _i, e|
              if e.nil? then turn_clip(t, out)
              elsif e.type != :note_on && e.type != :note_off then out << e
              elsif side == 1 then key(e, out)
              else clip_note(e, out)
              end
            }
            out
          end

          # The events +list+ of the clip and the keys with the notes +both+ have
          # as #mix plays them: a strike ends the one before, and the note ends
          # once nothing holds it.
          def as_one(list, both)
            holds = both.to_h { |k| [k, 0] }
            list.flat_map { |e|
              n = holds[k = [e.channel, e.note]] if e.note?
              next [e] if n.nil?
              holds[k] = e.note_on? ? n + 1 : n - 1
              next n > 1 ? [] : [e] unless e.note_on?
              n > 0 ? [MIDI::Event.note_off(e.note, channel: e.channel, time: e.time), e] : [e]
            }
          end

          def turn_clip(time, out)
            @clip_held = !@clip_held
            end_clip(time, out) if @clip_held
          end

          # Ends every note the clip holds, whose own note-offs won't count.
          def end_clip(time, out)
            @clip.each { |k, n|
              @kept_out[k] = (@kept_out[k] || 0) + n
              if @joined.key?(k)
                next if @down.key?(k)
                @joined.delete(k)
                n = 1
              end
              n.times { out << MIDI::Event.note_off(k[1], channel: k[0], time: time) }
            }
            @clip.clear
          end

          # A key's note-on or note-off.
          def key(e, out)
            k = [e.channel, e.note]
            if e.type == :note_off
              return unless @down.delete(k)
              @up_at = e.time if @down.empty?
              return if @joined.key?(k) && @clip.key?(k) # (the clip still holds it)
              @joined.delete(k)
              return out << e
            end

            open_reserves(e.time)
            if @mode == :hands then end_clip(e.time, out)
            elsif @mode != :all && (n = @clip[k])
              (@joined.key?(k) ? 1 : n).times { out << MIDI::Event.note_off(k[1], channel: k[0], time: e.time) } unless @mode == :out
              @joined[k] = true
            end
            @down[k] = [@base_frame && (@base_frame + (e.time - @base_time) * @hands.sample_rate.to_i), e.velocity]
            out << e
          end

          # A clip note's note-on or note-off.
          def clip_note(e, out)
            k = [e.channel, e.note]
            if e.type == :note_on
              if @clip_held || (@mode == :hands && !@down.empty?)
                @kept_out[k] = (@kept_out[k] || 0) + 1
                return
              end
              @clip[k] = (@clip[k] || 0) + 1
              if @mode != :all && (@joined.key?(k) || @down.key?(k))
                out << MIDI::Event.note_off(k[1], channel: k[0], time: e.time) unless @mode == :out
                @joined[k] = true
              end
              return out << e
            end

            if (n = @kept_out[k])
              n > 1 ? @kept_out[k] = n - 1 : @kept_out.delete(k)
              return
            end
            n = (@clip[k] || 0) - 1
            n > 0 ? @clip[k] = n : @clip.delete(k)
            if @joined.key?(k)
              return if n > 0 || @down.key?(k)
              @joined.delete(k)
            end
            out << e
          end

          # The keys end at +time+ with the clip, and none play until it is
          # back (#uncut).
          def cut(out, time, choke)
            ends = offs(@down.keys, time)
            @down.keys.map(&:first).uniq.each { |ch| ends << MIDI::Event.cc(MIDI::ClipSource::ALL_SOUND_OFF, 0, channel: ch, time: time) } if choke
            @cut_keys = @down.dup unless @down.empty?
            [@down, @joined, @kept_out].each(&:clear)
            @clip = nil
            @cut = true
            i = out.index { |e| e.time > time } || out.length
            out[0...i] + ends + out[i..]
          end

          def open_reserves(time)
            return if @reserves_open
            @reserves_open = true
            @reserves&.each { |a| a.open_reserve(time) }
          end

          # Reads the Hands for one Port.  They have a span only where the
          # track heard something, so what was missed shows in the count.
          class Tap < MidiInput::Tap
            def initialize(hands)
              super
              @begun = false
            end

            # True until it was first read: the read that has something of the
            # keys' starts with what stands (Hands#standing).
            def fresh? = !@begun

            # True while events of a span read in pieces are still to come.
            def pending? = !@pending.empty?

            # Counts the spans so far as read.
            def seen!
              @last_id = @hub.span_id
            end

            # The notes given and not let go (MidiInput::Tap.item).
            def notes_down = @down.keys.select { |k| k < MidiInput::Tap::PEDAL_ITEMS }

            # Has the first read give what stands and note-ons for +items+
            # alone.
            def strike(items)
              @struck = items
            end

            # Counts the span being rendered as still to read.
            def unsee!
              @last_id = @hub.span_id - (@hub.span ? 1 : 0)
            end

            private

            def read_events(from, to)
              id = @hub.span_id
              unless @begun
                @begun = true
                stood = @hub.standing.map { |e| e.at(from) }
                stood.each { |e| (k = MidiInput::Tap.item(e)) && @down[k] = true }
                if @struck
                  @struck.each { |k| @down[k] = true; stood << MIDI::Event.note_on(k & 127, 1.0, channel: k >> 7, time: from) }
                  return stood
                end
              end
              if id != @last_id
                s = @hub.span
                missed = id > @last_id + (s ? 1 : 0)
                @last_id = id
                @pending = NONE.dup
                if s
                  rate = @hub.sample_rate
                  pf = @hub.player_frame
                  base = pf && pf >= s.frame && pf < s.frame + s.count ? pf : s.frame + s.count - ((to - from) * rate).round
                  s.events.each { |st| st.frame >= base ? @pending << st.event.at(from + Rational(st.frame - base, rate)) : missed = true }
                end
                end_missed(from) if missed && !@down.empty?
                note_down unless @pending.empty?
              end
              @pending = stood + @pending if stood && !stood.empty?

              n = @pending.index { |e| e.time >= to } || @pending.length
              @pending.shift(n)
            end
          end
        end
      end
    end
  end
end
