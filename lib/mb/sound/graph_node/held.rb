module MB
  module Sound
    module GraphNode
      # Holding = constant (live-params-2; the maintainer, 2026-12-14): a
      # node with a number path (its setting given as a number) reads a
      # knob or Constant that held one value for the whole buffer it just
      # read as that number, so a knob at rest plays exactly as the number
      # it holds (the double, not the float32 buffer) and takes the number
      # path's speed.  Nodes call .value(source) after sampling +source+.
      module Held
        module_function

        # The number +source+ held for the whole of the buffer last read
        # from it (Knob::Reader, Knob, Constant: #held_value), or nil: it
        # moved, it isn't a settable value, or it is read through a Tee
        # (a branch's buffer may be another block's than its source's last).
        def value(source)
          source.respond_to?(:held_value) ? source.held_value : nil
        end
      end
    end
  end
end
