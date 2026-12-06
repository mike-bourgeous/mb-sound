module MB
  module Sound
    module UI
      # Smooth frames are on by default (ui-looks-1, 2026-12-06; the
      # maintainer: "Yes, smooth by default", after `ui.smooth :on` at
      # `latency :safe`: "That actually does look smooth"): every-buffer
      # snapshots (Feed.every_buffer), frames timed to them
      # (FrameRate.snapshot_timed), and the REPL's echo waking the painter
      # (Tiles.echo_wake).  MB_SOUND_UI_SMOOTH=0 at start turns all three
      # off (`ui.smooth :off` while running); each part's own variable
      # (MB_SOUND_UI_EVERY_BUFFER, MB_SOUND_UI_SNAPSHOT_TIMED,
      # MB_SOUND_UI_ECHO_WAKE) set to 1 or 0 decides that part.
      module Smooth
        # The default of the smooth part read from environment variable
        # +var+ (true unless it or MB_SOUND_UI_SMOOTH says 0).
        def self.default(var, env = ENV)
          case env[var].to_s
          when '1' then true
          when '0' then false
          else env['MB_SOUND_UI_SMOOTH'].to_s != '0'
          end
        end

        # Sets the three parts back to their defaults from the environment
        # (specs restore them this way).
        def self.restore_defaults(env = ENV)
          Feed.every_buffer = default('MB_SOUND_UI_EVERY_BUFFER', env)
          FrameRate.snapshot_timed = default('MB_SOUND_UI_SNAPSHOT_TIMED', env)
          Tiles.echo_wake = default('MB_SOUND_UI_ECHO_WAKE', env)
        end
      end
    end
  end
end
