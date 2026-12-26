module MB
  module Sound
    module GraphNode
      # Multiplies zero or more inputs that have a #sample method that takes a
      # buffer size parameter, such as a Tone or an Envelope.  The
      # main uses for this class are for applying envelopes to sounds, and for
      # amplitude modulation.
      #
      # See also the Mixer class.
      class Multiplier
        include GraphNode
        include BufferHelper
        include SampleRateHelper
        include ArithmeticNodeHelper
        include WiredInputs
        node_traits memory: :none

        # The constant value by which the output will be multiplied.
        attr_reader :constant

        # Where a constant factor of exactly zero was written ("file:line",
        # the first caller outside the library, Internal.location_outside),
        # or nil: a number someone chose, so the plan's 0 * x fold of this
        # product is said where it came from and not warned about
        # (Plan::Fold.report; fixes-20: `space: 0` and `sigh: 0` printed
        # "folded 0 * x" notices naming only a class and an object id).
        attr_reader :zero_site

        # The graph sample rate (irrelevant for a multiplier).
        #
        # TODO: should there be a way of indicating a sample-rate-independent
        # node type?
        attr_reader :sample_rate

        # Creates a Multiplier with the given inputs, which must be either
        # Numeric values or objects that have a #sample method.  The
        # multiplicands or Numeric constants may all have complex values.  At
        # present, no attempt is made to detect cycles in the signal graph.
        #
        # Note: an empty Multiplier will return the constant value, not zero!
        # This DC may damage speakers if played directly.
        #
        # The +multiplicands+ must be an Array of Numerics or objects responding
        # to :sample (or you may also use a variable-length argument list).
        #
        # If +:stop_early+ is true (the default), then any multiplicand returning
        # nil or an empty NArray from its #sample method will cause this #sample
        # method to return nil.  Otherwise, the #sample method only returns nil
        # when all multiplicands return nil or empty.
        def initialize(*multiplicands, stop_early: true, sample_rate: nil)
          @constant = 1
          @multiplicands = {}
          @multmap = {}
          @sample_rate = sample_rate&.to_f

          setup_buffer(length: 1024)

          @stop_early = stop_early

          if multiplicands.is_a?(Array) && multiplicands.length == 1 && multiplicands[0].is_a?(Array)
            multiplicands = multiplicands[0]
          end

          multiplicands.each_with_index do |m, idx|
            case
            when m.is_a?(Numeric)
              @constant *= m

            when m.is_a?(Array)
              raise "Multiplicand cannot be an Array, even though it responds to :sample"

            when m.respond_to?(:sample)
              add(m)

            else
              # (ux-friction-1 round 2: his `3.bar.lfo.at(5..60) * 1.cents` for a detune)
              unit = m.is_a?(Interval) ? '; an Interval is a pitch step, not a gain: multiply by its semitones (node * 0.01 for cents; 1.cents is 0.01 semitones)' : ''
              raise ArgumentError, "Multiplicand #{m.inspect} at index #{idx} is not a Numeric and does not respond to :sample#{unit}"
            end
          end

          multiplicands.each_with_index do |m, idx|
            check_rate(m, idx) if m.respond_to?(:sample_rate)
          end

          raise 'No sample rate given via constructor or multiplicands' unless @sample_rate

          @zero_site = @constant == 0 ? Internal.location_outside(caller_locations(1)) : nil
        end

        # True if the product ends with its first input that does.
        def stop_early? = @stop_early

        # Calls the #sample methods of all multiplicands, multiplies them
        # together with the initial #constant value, and returns the result.
        #
        # If any multiplicand (or every multiplicand if stop_early was set to
        # false in the constructor) returns nil or an empty buffer, then this
        # method will return nil.  Similarly if there is a short read, if
        # stop_early is true then all inputs will be truncated to the shortest
        # buffer, or if stop_early is false than all short inputs will be
        # zero-padded.
        def sample(count)
          sampled = arithmetic_inputs(count, @multiplicands)

          # Fast path: the same arithmetic as below without the general
          # bookkeeping, when every input is a full buffer of our type; the
          # C kernel allocates nothing, and the Numo version (its mirror)
          # takes inputs it can't read directly
          if arithmetic_fast?(count, sampled, @constant)
            retbuf = arithmetic_view(@buf, count, :buf)
            unless MB::Sound::Kernels.product(retbuf, @constant, sampled)
              BufferHelper.fill(retbuf, @constant)
              sampled.each { |v, _| retbuf.inplace * v }
            end
            return retbuf.not_inplace!
          end

          arithmetic_combine(count, sampled, sources: @multiplicands, pad: 1, fill: @constant, stop_early: @stop_early) do |retbuf, inputs|
            inputs.each.with_index do |(v, _), idx|
              retbuf.inplace * v
            end
          end
        end

        # Returns the multiplicand at the given index by insertion order
        # (starting at 0), or the given multiplicand by identity if present.
        def [](multiplicand)
          find_multiplicand(multiplicand)
        end

        # Changes the constant factor.
        def constant=(value)
          @constant = value
          @zero_site = value == 0 ? Internal.location_outside(caller_locations(1)) : nil
          Plan.changed(self, structure: false)
        end

        # Adds another multiplicand (e.g. an envelope generator) to the product.
        def add(multiplicand)
          raise "Multiplicand #{multiplicand} must respond to :sample" unless multiplicand.respond_to?(:sample)
          raise "Multiplicand must not be an Array" if multiplicand.is_a?(Array)
          check_rate(multiplicand)

          samp = multiplicand.get_sampler
          @multiplicands[samp] = multiplicand
          @multmap[multiplicand] ||= Set.new()
          @multmap[multiplicand] << samp
          Plan.changed(self)

          multiplicand
        end

        # Removes the given +multiplicand+ from the product.  The +multiplicand+
        # may be an Integer to refer to a multiplicand by insertion order
        # (starting at 0), in which case multiplicands added after this one will
        # have their index decremented by one.  If a +multiplicand+ reference
        # is given, all instances of the multiplicand will be removed.
        def delete(multiplicand)
          if multiplicand.is_a?(Integer)
            samp = @multiplicands.keys.fetch(multiplicand)
            multiplicand = @multiplicands[samp]
            @multiplicands.delete(samp)
            @multmap[multiplicand].delete(samp)
            @multmap.delete(multiplicand) if @multmap[multiplicand].empty?
            samp.destroy
          else
            multiplicand = find_multiplicand(multiplicand)
            return unless multiplicand

            @multmap[multiplicand].each do |samp|
              @multiplicands.delete(samp)
              samp.destroy
            end

            @multmap.delete(multiplicand)
          end
          Plan.changed(self)

          multiplicand
        end

        # Removes all multiplicands, but does not reset the constant, if set.
        def clear
          @multiplicands.clear
          Plan.changed(self)
        end

        # Returns the number of multiplicands (excluding constant(s)).
        def count
          @multiplicands.length
        end
        alias length count

        # Returns true if there are no multiplicands (exclusive of constant).
        def empty?
          @multiplicands.empty?
        end

        # Returns true if the given multiplicand exists on this multiplier.
        def include?(other)
          @multmap.include?(other)
        end

        # Returns an Array of the multiplicands in this product (exclusive of
        # constant).
        def multiplicands
          @multmap.keys
        end

        # Returns [multiplicand, count] pairs: each multiplicand and how many
        # times it is multiplied in (x * x counts x twice).
        def multiplicand_counts
          @multmap.map { |m, samplers| [m, samplers.length] }
        end

        # See WiredInputs.
        def wired_inputs = @multiplicands.keys

        private def put_input(index, node)
          old, orig = @multiplicands.to_a[index]
          @multmap[orig].delete(old)
          @multmap.delete(orig) if @multmap[orig].empty?
          (@multmap[node] ||= Set.new) << node
          @multiplicands = WiredInputs.with_key(@multiplicands, index, node).tap { |h| h[node] = node }
        end

        # See GraphNode#sources
        def sources
          s = { constant: @constant }
          i = 0
          @multiplicands.each_key { |src| s[Traversable.port(:input, i += 1)] = src }
          s
        end

        # Plan layer (see MB::Sound::Plan): the constant times each input, in
        # order, as the fast path computes it.
        include Plan::Describable

        def plan_describe(p)
          @multiplicands.keys.reduce(p.const(@constant, complex: plan_complex_buffer?)) { |product, m| product * p[m] }
        end

        def plan_inputs
          @multiplicands.keys
        end

        def plan_unsupported_reason
          return 'stop_early: false' unless @stop_early
          return "a #{@buf.class} buffer" unless @buf.is_a?(Numo::SFloat) || @buf.is_a?(Numo::SComplex)

          nil
        end

        def plan_output_type
          plan_complex_buffer? || @constant.is_a?(Complex) ? :complex : :real
        end

        # Includes the arithmetic interpretation of the multiplier after GraphNode#to_s.
        def to_s
          "#{super} -- #{arithmetic_string}"
        end

        # Returns a String showing the math performed by this Multiplier and
        # any upstream connected arithmetic nodes.
        #
        # Named nodes will show up as their names, so you can name an
        # arithmetic node to prevent joining the arithmetic terms past that
        # node.
        def arithmetic_string(separator = ' ')
          names = @multiplicands.keys.map { |n|
            n = climb_tee_tree(n)
            make_source_name(n, separator: separator)
          }

          "#{@constant == 1 ? '' : "#{@constant} *#{separator}"}#{names.join(" *#{separator}")}"
        end

        private

        def find_multiplicand(multiplicand)
          if multiplicand.is_a?(Integer)
            samp = @multiplicands.keys.fetch(multiplicand)
            multiplicand = @multiplicands[samp]
          end

          @multmap.include?(multiplicand) ? multiplicand : nil
        end
      end
    end
  end
end
