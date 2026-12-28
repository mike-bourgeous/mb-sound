module MB
  module Sound
    # For a node whose settings go by a rule where nobody says them (an
    # envelope's retrigger by its attack, a part's legato by its voice's).  Such a
    # setting's knob is made at what the rule comes to for the code's own
    # numbers; back at that value (undo, `revert`, a line typed again) the
    # setting is unsaid again, and the rule goes on.
    module Unsaid
      GraphNode::IvarPreset.declare(self, :@unsaid)

      # What setting +name+'s knob was made at where nobody said the setting,
      # else nil: at that number it goes by the rule.
      def unsaid_at(name) = @unsaid&.dig(name, 0)

      private

      # Setting +name+ as its knob reads it: +given+, or where that is nil, or
      # a word no knob has (an envelope's :add), what it comes to, +shown+,
      # remembered from the first time with what it stood for.
      def unsaid(name, given, shown)
        return given unless given.nil? || given == :add
        @unsaid = { **(@unsaid || {}), name => [shown, given].freeze }.freeze unless @unsaid&.key?(name)
        shown
      end

      # Value +v+ of setting +name+'s knob as the setting is set to it.
      def said(name, v) = @unsaid&.key?(name) && v == @unsaid[name][0] ? @unsaid[name][1] : v
    end
  end
end
