module MB
  module Sound
    module GraphNode
      # A node whose range was written in octaves (`lfo.at(0.oct..6.oct)`;
      # Tone and MapNode, which set @octave_range).  Only a knob knows
      # whether octaves fit it (`turn`, Session::Knobs#octave_value), so
      # anything else that reads the node is refused, as #at refused the
      # range before: a cutoff would take 0..2 octaves as 0..2 Hz.
      module OctaveRange
        # True if #at was given a Range in octaves.
        def octave_range? = !!@octave_range

        # Lets the node be read: what reads it wants octaves.  Returns self.
        def octaves_read!
          @octaves_read = true
          self
        end

        # Refuses a reader that didn't say it reads octaves.
        def get_sampler
          if @octave_range && !@octaves_read
            raise ArgumentError, 'a signal in octaves (.at(0.oct..6.oct)) is for turning a knob in octaves or semitones; elsewhere give #at ' \
                                 'the numbers the argument takes (Hz for a cutoff, 12 semitones an octave for a detune), or .around(800.hz, 1.oct) for a frequency'
          end
          super
        end
      end
    end
  end
end
