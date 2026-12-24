module MB
  module Sound
    class Session
      # A realtime Session through an audio server or sound card that goes
      # away (reconnect-1; MB::Sound::Reconnector): the render thread
      # finishes the buffer whose write failed (recordings, taps, and the UI
      # feed still get it), stops without an error, and the Session waits
      # with its set until Reconnector has reopened the output, then plays
      # on from the next sample, faded in like a pause (PauseFade).
      module Reconnect
        # True if this Session waits for its output to come back (see
        # Reconnector): nothing renders, and the timeline waits (also while
        # its render thread starts again once audio is back).
        def reconnecting?
          Reconnector.reconnecting?(self)
        end

        # True while the render thread runs or the Session waits for its
        # output to come back (#reconnecting?): what waits for a song's end
        # (MB::Sound.wait, PlaybackEnd, a script's screen) reads this, not
        # #running?, since a Session waiting on a reconnect plays on from
        # where it stopped once audio is back (reconnect-scripts-1: a song
        # script whose PipeWire restarted took the stopped render thread
        # for the song's end and exited while the reconnect still tried).
        def playing_on?
          running? || reconnecting?
        end

        # Starts the render thread again after Reconnector reopened the
        # output: the first buffer fades in (PauseFade: from :paused), or
        # silence plays while the Session is paused.  For Reconnector.
        def restart_after_reconnect
          return if @closed || @thread&.alive?

          @pause_state = :paused
          start_thread
        end

        private

        def init_reconnect
          @output_lost = nil # (the error of a write that found the output gone)
        end

        # Writes +bufs+ to the output.  On the render thread, an output
        # that went away (its device stopped, or the JACK server dropped
        # the client) ends the thread after this buffer instead of raising
        # out of the middle of it (see #render_loop).
        def write_output(bufs)
          output.write(bufs)
          if Thread.current[:mb_sound_render_session].equal?(self)
            GCQuiet.after_write # (a switch of its setting that waited for a collection to end)
            GCTidy.after_write if GCTidy.free_slots # (an opt-in minor collection right after the write)
          end
        rescue FastAudio::Error, IOError => e
          raise unless Thread.current[:mb_sound_render_session].equal?(self) && output.respond_to?(:reconnect_needed?) && output.reconnect_needed?
          @output_lost = e
        end

        # The render thread's loop: buffers until the Session closes, until
        # the output goes away (then Reconnector takes over, and the thread
        # ends quietly), or until an output swap has faded the old output
        # out (OutputSwap#replace_output starts the thread again).
        def render_loop
          Thread.current[:mb_sound_render_session] = self # (before @thread is set: see #write_output)
          # (pauses fade out and in, see PauseFade; an output swap fades
          # out like a pause, then ends the thread, see OutputSwap)
          render_or_pause until @closed || @output_lost || (@swapping && @pause_state == :paused)
          return unless (e = @output_lost)

          @output_lost = nil
          raise e unless Reconnector.session_stopped(self, e)
        ensure
          GCQuiet.writing_ended
        end
      end
    end
  end
end
