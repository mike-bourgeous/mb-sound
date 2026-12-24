module MB
  module Sound
    # The controller layer (live knobs M2, plan.md section 1b): input
    # devices' controls with roles (Profile, Control), where a value comes
    # from on the wire (Address), and the one place every controller event
    # resolves to at most one binding (Layer, Binding; a Session's is
    # Session#controls).
    module Controls
    end
  end
end

require_relative 'controls/address'
require_relative 'controls/profile'
require_relative 'controls/layer'
require_relative 'controls/columns'
