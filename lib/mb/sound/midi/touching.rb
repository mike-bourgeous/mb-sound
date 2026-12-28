module MB
  module Sound
    module MIDI
      # Which notes are legato: the one rule for what goes on through a note
      # or starts over at it (envelopes, waves, triggers: Notes::Joins), and
      # for what slides (Notes::NotePitch#glide).  The maintainer,
      # 2026-12-26: "legato 1.0 (touching) and above, and overlapping midi
      # notes, would be considered legato."
      #
      # A note is legato if it starts while the last is held, on the sample
      # the last one ends on (whichever event comes first: notes written end
      # to end, `.legato(1)`), or is marked MIDI::Event#legato? (a mono
      # Synth's lane marks its takeovers).  After a gap, however small, it is
      # struck; so is every note of a plain clip, whose notes sound for 0.99
      # of their lengths (Sequence::Clip::LEGATO).  Live input is read in the
      # order it came, so a key that goes down before the last comes up
      # overlaps it, however short, and one that goes down after doesn't
      # touch it.
      module Touching
        # +value+ of a +legato:+ (true, false, or nil: not said) of +what+.
        # Raises ArgumentError for another.
        def self.legato(value, what)
          return value if value.nil? || value == true || value == false
          old = "; that is true now: notes that touch are legato" if %i[touching overlap].include?(value)
          raise ArgumentError, "#{what} legato: is true (legato notes go on) or false (they are struck too) (got #{value.inspect}#{old})"
        end

        # Whether +stream+ plays live input, also as a Synth's lane (which says
        # it isn't, LaneSource#realtime_input?: the overlapping notes on one
        # key are settled there).
        def self.live?(stream)
          stream.respond_to?(:allocator) ? live?(stream.allocator.stream) : stream.realtime_input?
        end

        # +events+ (in time order) with the ends of held notes before the
        # notes that start at the same place, so touching notes read the same
        # in either order.  The block gives an event's place (its time, or
        # its sample); +held+ (called with [channel, note]) gives how many
        # notes of a key were held before the first event, which tells the
        # end of an older note from that of one that starts and ends at one
        # place.  Returns +events+ itself where nothing moves.
        def self.ends_first(events, held)
          return events if events.length < 2

          on = nil
          return events unless events.any? { |e|
            case e.type
            when :note_on
              on = yield(e)
              false
            when :note_off then !on.nil? && yield(e) == on
            end
          }

          counts = Hash.new { |h, k| h[k] = held.call(k) }
          struck = Hash.new(0)
          place = first = nil
          events.each_with_object([]) do |e, out|
            at = yield(e)
            if at != place
              struck.each { |k, n| counts[k] += n }
              struck.clear
              place = at
              first = nil
            end

            key = [e.channel, e.note]
            if e.type == :note_on
              first ||= out.length
              struck[key] += 1
            elsif e.type == :note_off && counts[key] > 0
              counts[key] -= 1
              if first
                out.insert(first, e)
                first += 1
                next
              end
            elsif e.type == :note_off
              struck[key] -= 1 if struck[key] > 0
            elsif e.type == :choke || e.all_sound_off? || e.all_notes_off?
              counts = Hash.new(0)
              struck.clear
              first = nil
            end
            out << e
          end
        end
      end
    end
  end
end
