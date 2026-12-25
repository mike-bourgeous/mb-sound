module MB
  module Sound
    module MIDI
      # Which notes play on from the last one: the one rule that strikes
      # (Envelope#legato, Notes#trigger) and slides (Notes::NotePitch#glide)
      # go by (the maintainer, 2026-12-24: "Touching notes each get their
      # attack; only overlapping notes or ties (~) slide without one, as on
      # a 303").
      #
      # A note overlaps the last when it starts while that is held, or is
      # marked MIDI::Event#legato? (a mono Synth's lane marks its
      # takeovers).  It touches the last when it starts on the sample the
      # last one ends on, whichever event comes first: notes written end to
      # end.  Live input is read in the order it came, so a key that goes
      # down before the last comes up overlaps it, however short.
      module Touching
        # The values of a +legato:+ setting: no note plays on, those that
        # overlap the last, and those that overlap or touch it.
        MODES = [false, true, :touching].freeze

        # +value+ of a +legato:+ as one of MODES (:overlap is true).  Raises
        # ArgumentError with +message+ for another.
        def self.legato(value, message = 'legato: is false, true (notes that overlap the last), or :touching (those that touch it too)')
          case value
          when nil, false then false
          when true, :overlap then true
          when :touching then :touching
          else raise ArgumentError, "#{message}; got #{value.inspect}"
          end
        end

        # True while an older take replays (Session#old_strikes), whose
        # `.legato` held through touching notes too.
        def self.old?
          return false unless defined?(MB::Sound::Session)
          session = MB::Sound::Session.context&.session
          session.respond_to?(:old_strikes) && !!session.old_strikes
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
