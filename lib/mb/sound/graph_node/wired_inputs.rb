module MB
  module Sound
    module GraphNode
      # A node whose inputs a live cable can enter by, beside its declared
      # parameters (Declared): arithmetic, where the code computes with a knob
      # (`cutoff * env`, `env * 2000 + cutoff`, `cutoff ** 2`).  A cable's map
      # node takes the place of the knob there, so the code goes on computing
      # with a knob that moves (Knob::MemberCable; the maintainer's GK3,
      # 2026-12-24: acid's and house_bass's cutoff is worked out from the knob
      # and an envelope, and no cable of the notes' could reach it).
      #
      # An includer has #wired_inputs, what it reads in order (sampler branches),
      # and #put_input(index, node), which reads +node+ in place of the one at
      # +index+.
      module WiredInputs
        # Reads +node+ (a cable's map node, or a reader of the knob) in place of
        # input +index+ from now on.  Nothing else reads it, so it is read as it
        # is, without a Tee, whose branch would make every plan that has it
        # rebuild on the render thread as the cable leaves.
        def rewire_input(index, node)
          old = wired_inputs.fetch(index)
          put_input(index, node)
          old.destroy if old.is_a?(Tee::Branch)
          Plan.changed(self)
          node
        end

        # +hash+ with the key at +index+ replaced, its order and values kept.
        def self.with_key(hash, index, key)
          out = hash.compare_by_identity? ? {}.compare_by_identity : {}
          hash.each_with_index { |(k, v), i| out[i == index ? key : k] = v }
          out
        end
      end
    end
  end
end
