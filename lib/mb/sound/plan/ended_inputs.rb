module MB
  module Sound
    module Plan
      # For a describable node that plays on at an input's last value (or 0)
      # once the input has ended: an envelope's gate, a filter's cutoff.
      #
      # When a boundary input ends, its block replays unfused, and from the
      # next plan on its value is a number.  The region goes on reading it, as
      # the node itself does (Builder#ended): it may come back, as the gate of
      # a one-shot clip does when the clip starts again, and reading keeps it
      # in time until then.  A block in which it gives something again replays
      # unfused too, and the plan after it has the input back.
      #
      # Only an input with one reader comes back: see #ends_for_good?.
      module EndedInputs
        # Called by a region when the optional boundary input +source+ ended.
        def plan_input_ended(source)
          (@plan_ended ||= {}.compare_by_identity)[source] = shared_input?(source) ? :for_good : true
          Plan.changed(self, structure: :ended)
          :replay
        end

        # Called by a region when +source+, which had ended, gives something
        # again (the region replays the block and compiles again).
        def plan_input_back(source)
          @plan_ended&.delete(source)
          nil
        end

        private

        # True while the node behind +handle+, which #plan_describe is about to
        # read, has ended (and has the region go on reading it).  One the
        # region computes itself by now is back.
        def plan_ended?(p, handle)
          node = Plan.origin(handle)
          return false unless @plan_ended&.key?(node)
          return true if ends_for_good?(node, handle) || p.ended(handle)

          @plan_ended.delete(node)
          false
        end

        # True if parameter +v+ (a Value) may end, so its last value has to be
        # kept: it is a boundary input, or an envelope's, or computed from one
        # that ends it (not from a knob or a held note value, which never end).
        def may_end?(v)
          v.op.is_a?(Op::Input) || ends_inside?(v.op)
        end

        def ends_inside?(op, seen = {}.compare_by_identity)
          return false if seen[op]

          seen[op] = true
          return true if op.is_a?(Op::Envelope) # (a one-shot ends)

          op.operands.any? { |x|
            o = x.op or next
            o.is_a?(Op::Input) ? !o.optional && !o.held? && !held_note_value?(o.source) : ends_inside?(o, seen)
          }
        end

        def held_note_value?(node)
          node.is_a?(Notes::Node) && !node.ends_graph?
        end

        # True if this node reads +source+ through a Tee that others read too.
        def shared_input?(source)
          plan_inputs.any? { |h|
            h.is_a?(GraphNode::Tee::Branch) && h.owner_tee.branches.length > 1 && Plan.origin(h).equal?(source)
          }
        end

        # True if +node+, read as +handle+, had several readers when it ended:
        # their Tee has ended for good then, so without plans none of them
        # hears it again (one that joins later changes nothing).  (The region
        # reads the source itself, so the Tee is told here: a block that runs
        # unfused later reads through it.)
        def ends_for_good?(node, handle)
          return false unless @plan_ended[node] == :for_good
          return false unless handle.is_a?(GraphNode::Tee::Branch) && handle.owner_tee.branches.length > 1

          handle.owner_tee.end_branches
          true
        end
      end
    end
  end
end
