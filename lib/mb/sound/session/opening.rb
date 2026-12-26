module MB
  module Sound
    class Session
      # A song file's opening lines (ScriptRunner#run_song): the clock stands
      # still until they are all built, so everything they start is heard from
      # one sample, bar 1, as a render has it.  Played live, the first `bg`
      # started the clock, and a line that took long to build came in a bar
      # late, or two on a busy machine (his answer, 2026-12-26: "the first
      # lines of a file are bar 1").
      #
      # While a Session opens, its render thread writes silence and renders
      # nothing: a change for now lands at once, before the first frame, as in
      # a render whose block runs before its first buffer.  A Session whose
      # clock already runs (something plays) doesn't open: its lines land as
      # ever.
      #
      # What starts the clock:
      # - the block returns (#end_opening), as nearly always;
      # - a line waits for the sound (`wait`, a foreground `play`:
      #   Internal.wait_audio; an AudioCapture#wait);
      # - LIMIT passes, for a block that sleeps, reads the keyboard, waits for
      #   one of its own scheduled blocks, or never returns: the render thread
      #   starts it itself, and lines after that join as they did before;
      # - the block raises, or Ctrl-C stops it (#drop_opening): what it started
      #   goes unheard, and the error ends the program.
      # `start` waits for nothing, so it starts nothing sooner.  The render
      # thread holds no lock while it writes silence, so the two never wait for
      # each other.
      module Opening
        # The longest the clock waits (seconds of wall time).
        LIMIT = 15

        class << self
          # LIMIT, or what a spec set.
          attr_writer :limit

          def limit = @limit || LIMIT
        end

        # True while the clock waits for a song file's opening lines.
        def opening? = @opening

        # Holds the clock still until #end_opening.  Returns false (and holds
        # nothing) for a Session that renders, is closed, opens already, or
        # plays something.
        def begin_opening
          @render_lock.synchronize {
            return false if !@realtime || @closed || @opening || !idle? || form_keeps_time?
            @opening_ends = MB::U.clock_now + Opening.limit
            @opening = true
          }
        end

        # Starts the clock.  The blocks a render runs before its first frame
        # (`at_bar(1) { ... }`, and those of the first half bar) run first,
        # here, so what they start shares the first sample too.
        def end_opening
          return unless @opening
          @scheduler.run_opening unless @closed
          nil
        ensure
          @opening = false
        end

        # Gives up on opening lines that raised: what they started goes
        # before it was heard, and the clock is free again.
        def drop_opening
          return if !@opening || @closed
          @arrangement&.playback&.stop
          @scheduler.reset(wait: 0)
          cancel_changes(*@render_lock.synchronize { @changes.dup })
          remove(fade: 0)
          nil
        ensure
          @opening = false
        end

        private

        def init_opening
          @opening = false
          @opening_ends = nil
        end

        # The render thread, before each buffer: true to write silence.  Past
        # LIMIT it starts the clock.
        def opening_silence?
          return false unless @opening
          return true if MB::U.clock_now < @opening_ends

          @opening = false
          warn "The song's first lines have run for #{Opening.limit} s, so the clock starts: what they start from now on joins at the next bar"
          false
        end
      end

      # Runs the block as a song file's opening lines on the current Session
      # (see Opening).  An output chosen by the lines may start another Session
      # (.use_output), which opens in its place.
      def self.opening
        first = current
        return yield unless first.begin_opening

        done = false
        begin
          yield.tap { done = true }
        ensure
          [first, current].uniq(&:__id__).each { |s| done ? s.end_opening : s.drop_opening }
        end
      end
    end
  end
end
