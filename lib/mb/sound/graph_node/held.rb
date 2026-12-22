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

        # The next +count+ samples of +source+, or the number it held for all
        # of them (.exact_value): how a node with a number path reads a
        # setting that is a node now.  nil once it ends.
        def read(source, count)
          data = source.sample(count)
          return data if data.nil? || data.length < count
          exact_value(source) || data
        end

        # +node+ as a declared setting's source at +rate+: a knob's reader as
        # it is (through a Tee it is samples, not its number), any other
        # node's sampler.
        def source(node, rate)
          node = node.get_sampler unless node.is_a?(Knob::Reader)
          node.sample_rate = rate if node.respond_to?(:sample_rate=) && node.sample_rate != rate
          node
        end

        # True if +node+ (a node a plan reads as a param or a boundary
        # input, or the origin of a Tee branch) is read as its held number
        # by every operand that takes a number, planned and unplanned (the
        # operands where a number written in the code reaches the kernel as
        # a double: the four-pole's cutoff, resonance, and drive; an
        # envelope's times, hold, curves, and levels; an SVF's cutoff,
        # quality, and gain; a filter bank's settings; a tone's frequency, phase modulation, gain,
        # and scan; a resonator's frequency and decay; a decimator's rate
        # and mix; a compander's times and controls; a delay's time and
        # levels; a pan's or balance's position and a width; a unison copy's
        # frequency; a reverb's shifts): every knob and every real Constant ("holding =
        # constant", the maintainer's rule, 2026-12-19), so a knob or
        # Constant at rest plays bit for bit as the number written in its
        # place; and a resonance worked out from one (QualityResonance).  The
        # plan marks its params' and inputs' registers by this (Plan::Op::
        # Param#held?, Op::Input#held?; FastPlan's REG_HELD and
        # REG_INPUT_HELD), and the nodes read .exact_value, so both sides
        # decide alike.
        def exact?(node)
          node.is_a?(Constant) || node.is_a?(Knob) || node.is_a?(Knob::Reader) || (node.is_a?(QualityResonance) && node.held_exact?)
        end

        # +count+ samples of +source+ (a number is itself): the number it held
        # for all of them where it reads an .exact? node, else its buffer
        # (nil once it ends).
        def read(source, count)
          return source unless source.respond_to?(:sample)
          data = source.sample(count)
          return data if data.nil? || data.length < count
          exact_value(source) || data
        end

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
