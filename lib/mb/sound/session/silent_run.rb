module MB
  module Sound
    class Session
      # Knobs that move while nothing plays (stage-1): a title that sways has
      # to sway before the first sound, and a Session renders nothing until
      # something plays.  The painter of a picture calls #run_silent with the
      # time since its last one; it does nothing once a render thread runs,
      # which moves the knobs itself.
      module SilentRun
        # The most seconds at once (a screen that was hidden goes on from
        # where it was).
        MOST = 0.25

        # Frames at a time, as a buffer has them.
        BLOCK = 800

        # Moves the knobs, their cables, and the turns that have come on by
        # +seconds+, playing nothing and opening no output.  Returns false
        # where that isn't needed or could disturb what plays: with a render
        # thread, in a session rendered by hand (realtime: false), or with
        # players (they wait for their output: Reconnect).
        def run_silent(seconds)
          return false if @closed || !@realtime || @thread&.alive? || !(seconds > 0)
          return false unless @render_lock.try_enter

          begin
            return false if @thread&.alive? || @mutex.synchronize { !@players.empty? }

            @silent_left = (@silent_left || 0) + [seconds, MOST].min * silent_rate
            while @silent_left >= BLOCK
              silent_span(BLOCK)
              @silent_left -= BLOCK
            end
            true
          ensure
            @render_lock.exit
          end
        end

        # Frames a second: the output's rate once it is open.
        def silent_rate = (output_open? ? sample_rate : 48000).to_f

        private

        # What #render_span does for the changes and the knobs, for +count+
        # frames in which the timeline stands.
        def silent_span(count)
          old = Thread.current[:mb_sound_span]
          pos = @transport.position
          @span.frame = @frame
          @span.pos = pos
          @span.per_sample = @transport.whole_notes_per_frame(silent_rate.to_r)
          @span.moving = false
          @span.sample_rate = silent_rate
          @span.run = @run_frame
          Thread.current[:mb_sound_span] = @span
          commit_due(pos, Sequence::Transport.position_at(pos, count, @span.per_sample), @span.per_sample) unless @changes.empty?
          note_bend(count, @span.per_sample)
          unless no_knobs?
            note_cables
            advance_knobs(@frame, count)
          end
          @transport.bends.done(pos, false)
          @frame += count
        ensure
          @knob_frame = nil
          end_knob_spans
          Thread.current[:mb_sound_span] = old
        end
      end
    end
  end
end
