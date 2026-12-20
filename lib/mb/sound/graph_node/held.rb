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

        # True if +node+ (a node a plan reads as a param or a boundary
        # input, or the origin of a Tee branch) is read as its held number
        # by every operand that takes a number, planned and unplanned (the
        # operands where a number written in the code reaches the kernel as
        # a double: the four-pole's cutoff, resonance, and drive; an
        # envelope's times, hold, curves, and levels; an SVF's cutoff,
        # quality, and gain; a tone's frequency, phase modulation, gain,
        # and scan; a resonator's frequency and decay; a decimator's rate
        # and mix; a compander's times and controls; a unison copy's
        # frequency): every knob and every real Constant ("holding =
        # constant", the maintainer's rule, 2026-12-19), so a knob or
        # Constant at rest plays bit for bit as the number written in its
        # place.  With .all false, only a cell made from a number the code
        # wrote (live knobs M1a: Knob::Cell#literal?) or a reader of one,
        # as before (a switch kept for measuring; see plan_layer.md).  The
        # plan marks its params' and inputs' registers by this (Plan::Op::
        # Param#held?, Op::Input#held?; FastPlan's REG_HELD and
        # REG_INPUT_HELD), and the nodes read .exact_value, so both sides
        # decide alike.
        def exact?(node)
          if node.is_a?(Constant)
            return @all ? true : false
          end

          knob = node.is_a?(Knob::Reader) ? node.knob : node
          return false unless knob.is_a?(Knob)

          @all || knob.cell&.literal? ? true : false
        end

        # True (the default) when every knob and Constant is .exact?; false
        # for cells made from numbers only (the rule before 2026-12-19,
        # kept for measuring the difference).  Read when a plan compiles
        # and when a node reads a param, so change it before building.
        def all? = @all

        # Sets .all? (see there).
        def all=(on)
          @all = on ? true : false
        end

        @all = true

        # The number +source+ held for the whole of the buffer last read
        # from it if it reads an .exact? node (directly or through Tee
        # branches), else nil (see .value).
        def exact_value(source)
          return nil unless source.respond_to?(:held_value)
          origin = source
          origin = origin.owner_tee.sources[:input] while origin.is_a?(Tee::Branch)
          exact?(origin) ? source.held_value : nil
        end
      end
    end
  end
end
