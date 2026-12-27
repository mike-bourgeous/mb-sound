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
      # - the block has slept or read the keyboard for ASLEEP in all, so it
      #   isn't building (it waits for its own `at_bar` block, or runs a loop of
      #   its own), or LIMIT has passed: the render thread starts it itself, and
      #   lines after that join as they did before;
      # - the block raises, or Ctrl-C stops it (#drop_opening): what it started
      #   goes unheard, and the error ends the program.
      # `start` waits for nothing, so it starts nothing sooner.  The render
      # thread holds no lock while it writes silence, so the two never wait for
      # each other.
      module Opening
        # The longest the clock waits (seconds): well past what building and
        # warming a big set takes (n109: 17 s on a busy desktop, before its
        # flow starts).
        LIMIT = 60

        # How long (seconds, in all) the lines may sleep or read the keyboard.
        ASLEEP = 3

        # The methods that wait without building anything.
        WAITS = %w[sleep gets readline readlines getc getch read_nonblock wait_readable].freeze

        class << self
          # LIMIT and ASLEEP, or what a spec set.
          attr_writer :limit, :asleep

          def limit = @limit || LIMIT
          def asleep = @asleep || ASLEEP
        end

        # True while the clock waits for a song file's opening lines.
        def opening? = @opening

        # Holds the clock still until #end_opening.  Returns false (and holds
        # nothing) for a Session that renders, is closed, opens already, or
        # plays something.
        def begin_opening
          @render_lock.synchronize {
            return false if !@realtime || @closed || @opening || !idle? || form_keeps_time?
            now = MB::U.clock_now
            @opening_watch = Watch.new(thread: Thread.current, ends: now + Opening.limit, seen: now, asleep: 0)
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

        # What the render thread knows of the +thread+ building the lines:
        # when the wait +ends+ at the latest, when it last looked (+seen+), and
        # how long it has found it +asleep+.
        Watch = Struct.new(:thread, :ends, :seen, :asleep, keyword_init: true)

        private

        def init_opening
          @opening = false
          @opening_watch = nil
        end

        # The render thread, before each buffer: true to write silence.  Past
        # LIMIT or ASLEEP it starts the clock.
        def opening_silence?
          return false unless @opening

          w = @opening_watch
          now = MB::U.clock_now
          w.asleep += now - w.seen if w.thread.status == 'sleep' && WAITS.include?(w.thread.backtrace_locations(0, 1)&.first&.base_label)
          w.seen = now
          return true if now < w.ends && w.asleep < Opening.asleep

          @opening = false
          why = now < w.ends ? "wait for #{Opening.asleep} s without building anything" : "still run after #{Opening.limit} s"
          warn "The song's first lines #{why}, so the clock starts: what they start from now on joins at the next bar"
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
