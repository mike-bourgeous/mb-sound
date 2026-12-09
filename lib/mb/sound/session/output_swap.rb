module MB
  module Sound
    class Session
      # Changing a running Session's output in place (ux-friction-10; the
      # maintainer's pick, 2026-12-09: "Swap output in place"): `latency
      # :low`, the other profiles, and `use_output` replace the output inside
      # the Session, so its tracks, scenes, knobs, master chain, players,
      # and scheduled blocks stay.  Before, they closed the Session and
      # started a new one without the set (Session.use_output).
      #
      # The render thread fades the old output out like a pause (PauseFade:
      # the swap asks for :pause until the thread reaches :paused), then
      # ends after that buffer, as it does for a lost output (Reconnect).
      # The new output takes the old one's place, the thread starts again
      # (RenderPriority for the new output), and its first buffer fades in.
      # Nothing renders while the outputs change, so the timeline, players,
      # and scheduled blocks wait, and the mix (recordings, taps, renders)
      # goes on with the next sample: the frames stay exact, only what the
      # sound card plays fades out and in over PauseFade::FADE_SECONDS.  A
      # new buffer size is fine: #process_buffer renders any count, and
      # the mix is the same at any buffer size where it already was.
      module OutputSwap
        # Seconds #replace_output waits for the render thread to finish its
        # fade-out buffer before giving up (the swap then doesn't happen).
        SWAP_WAIT = 5

        # Why +output+ (an output object, or nil for the usual output opened
        # when next needed) can't replace this Session's output in place,
        # or nil if it can: the Session is closed, or the new output plays
        # another channel count or sample rate than the set was built for
        # (graphs keep their rate; CUE on ports takes twice the channels).
        def output_swap_refusal(output)
          return 'the session is closed' if @closed
          return nil if output.nil?

          want, cue = output_channels
          n = output.respond_to?(:channels) ? output.channels : nil
          if n.is_a?(Integer) && n != want
            return "the new output has #{n} channel#{'s' if n != 1} and this session plays #{want}#{cue > 0 ? ' (CUE on ports)' : ''}"
          end
          if output_open? && output.respond_to?(:sample_rate) && @output.respond_to?(:sample_rate) && output.sample_rate.to_f != @output.sample_rate.to_f
            hz = ->(r) { r.to_f == r.to_f.round ? r.to_f.round : r.to_f }
            return "the new output runs at #{hz.(output.sample_rate)} Hz and this session's graphs at #{hz.(@output.sample_rate)} Hz"
          end
          nil
        end

        # Replaces this Session's output with +output+ (nil: the usual output,
        # opened when next needed), keeping everything it holds (see
        # OutputSwap), and closes the old output.  Returns nil, or (nothing
        # changed) why not: #output_swap_refusal's reason, or a render
        # thread that didn't finish its buffer within SWAP_WAIT seconds.
        # Called from a console thread, never the render thread.
        def replace_output(output)
          reason = output_swap_refusal(output)
          return reason if reason

          old = @output
          running = @thread&.alive?
          if running
            @swapping = true
            old.release_writer if old.respond_to?(:release_writer) # (a virtual clock's write returns at once)
            unless @thread.join(SWAP_WAIT)
              @swapping = false
              return "the render thread didn't finish its buffer within #{SWAP_WAIT} s"
            end
            MB::Sound::UI::Yielding.unfollow(@thread) if defined?(MB::Sound::UI::Yielding)
          end

          waiting = Reconnector.waiting?(self)
          Reconnector.forget(self) if waiting
          @render_lock.synchronize { @output = output }
          @swapping = false
          if old
            old.end_stream if old.respond_to?(:end_stream) # (DeviceOutput: no concealment of the end)
            old.close
          end

          if @realtime && (running || waiting) && !@closed
            # (the first buffer fades in, as after a pause or a reconnect)
            @pause_state = :paused
            start_thread
          end
          nil
        end

        # True while #replace_output waits for the render thread to fade the
        # old output out.
        def swapping_output? = @swapping

        private

        def init_output_swap
          @swapping = false
        end
      end
    end
  end
end
