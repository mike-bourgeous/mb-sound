module MB
  module Sound
    module GraphNode
      # A length of time as the number a declared parameter's knob holds
      # (GraphNode::Declared), for the classes that read a length once a
      # block (`deliver: true`): seconds, or whole notes for a tempo length
      # (`smooth(1.n16)`), whose cell holds the length itself
      # (Session::Container.length_param).
      module DeclaredTime
        module_function

        # +length+ as a declaration's +read:+ gives it: its seconds, a tempo
        # length as it is, or nil for one with no single number (a Range,
        # nil, a length that moves).
        def read(length, sample_rate)
          case length
          when Numeric then length.to_f
          when Sequence::Duration then length
          when Length::Seconds, Length::Samples
            length.fixed? ? Length.seconds(length, sample_rate: sample_rate).to_f : nil
          end
        end

        # The number +v+ a cell delivers, as a length of +was+'s kind.
        def write(v, was)
          was.is_a?(Sequence::Duration) ? Sequence::Duration.new(v) : v
        end
      end
    end
  end
end
