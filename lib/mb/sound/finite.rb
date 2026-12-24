module MB
  module Sound
    # Keeps one bad number (a NaN or an infinity) from staying for good.
    #
    # A filter, a smoother, or a delay's loop computes each sample from what
    # it carried over from the ones before, so one NaN in its input made
    # every sample after it NaN.  The rule, in every kernel and its Ruby
    # mirror: **a carried value that isn't finite is taken as 0 where the
    # kernel reads its state at the start of a buffer** (.value, .state!;
    # `mb_finite`, `mb_finite_entry`, `mb_finite_state` in
    # mb_ext_helpers.h), smoothers glide on from their last finite output,
    # and loops write 0 to their delay lines in place of it.  Finite values
    # pass bit for bit.
    #
    # Nodes whose own Ruby arithmetic raises on such a number (Float#floor)
    # read their input through .clean.
    #
    # design/notes/kernels.md, "Bad numbers"; every node class is given one
    # by the graph sweep (graph_sweep_spec.rb).
    module Finite
      module_function

      # +v+ (a Float or Complex), or 0.0 if it isn't finite.
      def value(v)
        v.finite? ? v : 0.0
      end

      # +v+.floor as a Float, and +v+ itself if it isn't finite, as C's
      # floor has it (Float#floor raises; for Ruby mirrors).
      def floor(v)
        v.finite? ? v.floor.to_f : v
      end

      # Zeroes the values of +state+ (an Array of numbers, whose other
      # elements stay, or a writable NArray) that aren't finite, in place;
      # returns it.
      def state!(state)
        if state.is_a?(Array)
          state.each_with_index { |v, i| state[i] = 0.0 if v.is_a?(Numeric) && !v.finite? }
        elsif !all?(state)
          state[~state.isfinite] = 0
        end
        state
      end

      # True if every value of +buf+ (an NArray) is finite.
      def all?(buf)
        r = Kernels.all_finite(buf)
        return r unless r.nil?

        buf.empty? || !buf.respond_to?(:isfinite) || buf.isfinite.all? # (integers have none)
      end

      # +buf+ (a float NArray) itself if every value is finite, else a copy
      # with 0 for those that aren't.
      def clean(buf)
        return buf if all?(buf)

        buf = buf.dup
        buf[~buf.isfinite] = 0
        buf
      end

      # +buf+ itself if its values are finite, else a copy that holds the
      # last finite value before each one that isn't (+first+ before any).
      def hold(buf, first = 0.0)
        return buf if all?(buf)

        buf = buf.dup
        last = value(first)
        buf.length.times do |i|
          v = buf[i]
          v.finite? ? last = v : buf[i] = last
        end
        buf
      end
    end
  end
end
