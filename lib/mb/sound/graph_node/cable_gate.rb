module MB
  module Sound
    module GraphNode
      class Knob
        # What a live cable passes as it lands, is muted or unmuted, or is
        # taken out: its part of the knob glides straight between nothing and
        # all of it over Session::Fades::DECLICK_SECONDS, as a send's mute
        # knob does (Session::Rows).  The one rule of every cable's fades, his
        # word: "Always fade, 5 ms".  Each place where a cable moves its knob
        # has a gate of its own (Cable, AmountReader, Session::Container::
        # Placed), since voices sleep, and read ahead, apart.  It counts the
        # samples read through it, so any block size plays alike.
        #
        # A turn to a node opens one too (Knob#follow), over a length of its own.
        class Gate
          # How much passes now, 0.0 to 1.0.
          attr_reader :level

          # +frames+ is how long it glides, if not the 5 ms of every fade.
          def initialize(open: false, frames: nil)
            @frames = frames
            @open = open
            @level = @from = open ? 1.0 : 0.0
            @at = nil # (the samples of the glide read so far, nil at rest)
          end

          # Open, or opening.
          def open? = @open

          # True while it glides.
          def moving? = !@at.nil?

          # Nothing passes, and nothing will.
          def shut? = !@open && @at.nil?

          # Opens or closes it from the next sample read: gliding, or at once
          # where nobody hears it (+glide+ false).
          def turn(open, glide: true)
            if !glide
              @open = open
              @level = open ? 1.0 : 0.0
              @at = nil
            elsif open != @open
              @open = open
              @from = @level
              @at = 0
            end
            self
          end

          # The levels of the next +count+ samples at +rate+ while it glides,
          # else nil (all of them are #level).
          def glide(count, rate)
            return nil if @at.nil?

            length = @frames || [(Session::Fades::DECLICK_SECONDS * rate).round, 1].max
            to = @open ? 1.0 : 0.0
            out = Numo::DFloat.new(count).seq(@at + 1)
            out.inplace * ((to - @from) / length) + @from
            out = Numo::SFloat.cast(out.not_inplace!)
            out[(length - @at - 1)..] = to if @at + count >= length
            @at += count
            @level = out[-1]
            @at = nil if @at >= length
            out
          end
        end
      end
    end
  end
end
