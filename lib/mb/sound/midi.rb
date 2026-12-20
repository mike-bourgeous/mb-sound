module MB
  module Sound
    # Namespace for MIDI-related classes/modules/methods.
    module MIDI
    end
  end
end

require_relative 'midi/marks'
require_relative 'midi/connection_wait'
require_relative 'midi/input'
require_relative 'midi/input_share'
require_relative 'midi/flood_capture'
require_relative 'midi/output'
require_relative 'midi/feedback'
require_relative 'midi/bridge'
require_relative 'midi/ports'
require_relative 'midi/reply_wait'
require_relative 'midi/port_listing' # (people-facing lists: outside the I/O part, audio_io_boundary_spec.rb)
require_relative 'midi/sysex'
require_relative 'midi/sysex_hex'
require_relative 'midi/sysex_capture'
require_relative 'midi/sysex_send'
require_relative 'midi/bridge_policy'
require_relative 'midi/port_watch'
require_relative 'midi/bridge_display'
require_relative 'midi/bridge_host'
require_relative 'midi/bridge_container'
require_relative 'midi/bridge_hub'
require_relative 'midi/tempo_map'
require_relative 'midi/midi_file'
require_relative 'midi/control_names'
require_relative 'midi/param_names'
require_relative 'midi/event_format'
require_relative 'midi/realtime_summary'
require_relative 'midi/chart'
