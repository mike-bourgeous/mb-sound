module MB
  module Sound
    module MIDI
      class Stream
        # The last event of each thing that lasts on a stream: a held note, its
        # poly pressure, a controller, a bend, a channel's pressure.  What a synth
        # that rested still needs of what it missed (Transform::Place).
        class Standing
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
          # in a clip).
          def controls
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
