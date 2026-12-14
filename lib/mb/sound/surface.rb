module MB
  module Sound
    # Control surfaces (design/notes/control_surface.md): a device profile
    # (what a unit is, at the edge: BControl::Profile first), the surface
    # model (controls, gestures, quiet periods, the motor guard, LEDs:
    # device-independent), the mapping (focuses and pages; slice 2), and
    # the session side (knobs, levels, commands) as it is.
    module Surface
    end
  end
end

require_relative 'surface/control'
require_relative 'surface/ring_style'
require_relative 'surface/profile'
require_relative 'surface/generic'
require_relative 'surface/model'
require_relative 'surface/link'
require_relative 'surface/focus'
require_relative 'surface/session_side'
require_relative 'surface/motor_follower'
require_relative 'surface/mapper'
require_relative 'surface/restyler'
require_relative 'surface/panel_map'
require_relative 'surface/warm_up'
