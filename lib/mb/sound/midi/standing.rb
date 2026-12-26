module MB
  module Sound
    module MIDI
      class Stream
        # The last event of each thing that lasts on a stream: a held note, its
        # poly pressure, a controller, a bend, a channel's pressure.  A node made
        # while the stream plays starts from these (Stream#standing), not from
        # its source's first value until the next event comes: a cable from the
        # aftertouch of a key that is held down moved nothing until the finger
        # did (GC2).
        class Standing
          class << self
            # Who takes a key that is down as it starts: :synths (it sounds there at
            # once), :arps (an arpeggio, or an echo, of a graph's own plays the
            # chord), both, or none (the default: from the next key on).  Not
            # public: two questions for the maintainer (GC6, GC7), set by
            # MB_SOUND_HELD_KEYS=synths,arps.
            attr_accessor :held_keys
          end
          self.held_keys = ENV['MB_SOUND_HELD_KEYS'].to_s.split(',').map(&:to_sym).freeze

          def initialize
            @events = {}
          end

          def initialize_copy(other)
            super
            @events = @events.dup
          end

          # Takes +events+ (in time order), just read from the source.
          def note(events)
            i = 0
            while i < events.length
              e = events[i]
              i += 1
              case e.type
              when :note_on then keep([:note_on, e.channel, e.note], e)
              when :note_off
                @events.delete([:note_on, e.channel, e.note])
                @events.delete([:poly_pressure, e.channel, e.note])
              else
                if e.all_notes_off? || e.all_sound_off?
                  @events.delete_if { |k, _| (k[0] == :note_on || k[0] == :poly_pressure) && k[1] == e.channel }
                elsif self.class.lasts?(e)
                  # (an NRPN, an RPN, and a pair may have one number)
                  keep([e.type, e.channel, e.note, e.param&.kind], e)
                end
              end
            end
            self
          end

          # The events from before +time+, in the order they came.
          def before(time)
            @events.each_value.select { |e| e.time < time }
          end

          # The controllers, bends, and pressures of channels that stand: what a
          # new graph takes over (a note from before its start isn't played, as
          # in a clip; but see .held_keys).
          def controls
            return @events.values unless Standing.held_keys.empty?
          @events.each_value.reject { |e| e.type == :note_on || e.type == :poly_pressure }
          end

          # The poly pressures that stand.
          def pressures
            @events.each_value.select { |e| e.type == :poly_pressure }
          end

          # True for an event whose value lasts until the next of its kind: not
          # a system message, an encoder's step, or a part of a parameter's
          # number or value (the decoded :param event stands for those).
          def self.lasts?(e)
            case e.type
            when :bend, :channel_pressure, :poly_pressure then true
            when :param then !e.param&.step
            when :cc then !MOMENTARY.include?(e.note) && (e.note < 120 || e.note == 121)
            else false
            end
          end

          MOMENTARY = [6, 38, *96..101].freeze
          private_constant :MOMENTARY

          private

          # (last in order: "reset controllers" acts on what came before it, in
          # each node that resets)
          def keep(key, event)
            @events.delete(key)
            @events[key] = event
          end
        end
      end
    end
  end
end
