module MB
  module Sound
    # For a node whose settings go by a rule where nobody says them (an
    # envelope's retrigger by its attack, its legato by its sustain).  Such a
    # setting's knob is made at what the rule comes to for the code's own
    # numbers; back at that value (undo, `revert`, a line typed again) the
    # setting is unsaid again, and the rule goes on.
    module Unsaid
      GraphNode::IvarPreset.declare(self, :@unsaid)

      private

      # Setting +name+ as its knob reads it: +given+, or where that is nil what
      # the rule comes to, +shown+, remembered from the first time.
      def unsaid(name, given, shown)
        return given unless given.nil?
        @unsaid = { **(@unsaid || {}), name => shown }.freeze unless @unsaid&.key?(name)
        shown
      end

      # Value +v+ of setting +name+'s knob as the setting is set to it.
      def said(name, v) = @unsaid&.key?(name) && v == @unsaid[name] ? nil : v
    end
  end
end
