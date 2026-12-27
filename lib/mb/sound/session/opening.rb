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
      # - the block has slept, read the keyboard, or waited for another thread
      #   for ASLEEP in all, so it isn't building (it waits for its own `at_bar` block, or runs a loop of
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

        # How long (seconds, in all) the lines may wait without building.
        ASLEEP = 3

        # The methods that wait without building anything.
        WAITS = %w[sleep gets readline readlines getc getch read_nonblock wait_readable].freeze

        # Those that wait for another thread: a Queue, a Thread, a condition.
        # Called by the library, they are part of a build (a warm-up's thread).
        THREAD_WAITS = %w[pop shift deq join value wait].freeze

        # Files that are neither the song nor the library: Ruby's own.
        RUBY_FILES = ["<internal:", RbConfig::CONFIG['rubylibdir'] + '/'].freeze
        LIBRARY = File.expand_path('../..', __dir__) + '/'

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
            @opening_watch = Watch.new(thread: Thread.current, ends: now + Opening.limit, seen: nil, asleep: 0)
            # (what waits already isn't the song's: #drop_opening)
            @opening_mark = [@journal.last_seq, @scheduler.last_id]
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

        # Gives up on opening lines that raised: what they started or
        # scheduled goes before it was heard, and the clock is free again.  What
        # waited before them stays.
        def drop_opening
          return if !@opening || @closed
          seq, id = @opening_mark
          @arrangement&.playback&.stop
          @scheduler.cancel_since(id)
          cancel_changes(*queued.map(&:seq).select { |s| s > seq })
          remove(fade: 0) unless @mutex.synchronize { @players.empty? } # (nothing played when they began)
          nil
        ensure
          @opening = false
        end

        # What the render thread knows of the +thread+ building the lines:
        # when the wait +ends+ at the latest, when it last looked (+seen+), and
        # how long it has found it +asleep+: two buffers a look at most, since a
        # line that builds may keep the render thread from looking.
        Watch = Struct.new(:thread, :ends, :seen, :asleep, keyword_init: true)

        private

        def init_opening
          @opening = false
          @opening_watch = nil
          @opening_mark = nil
        end

        # The render thread, before each buffer: true to write silence.  Past
        # LIMIT or ASLEEP it starts the clock.
        def opening_silence?
          return false unless @opening

          w = @opening_watch
          now = MB::U.clock_now
          w.asleep += MB::M.min(now - w.seen, 2.0 * buffer_size / sample_rate) if w.seen && w.thread.status == 'sleep' && opening_waits?(w.thread)
          w.seen = now
          return true if now < w.ends && w.asleep < Opening.asleep

          @opening = false
          why = now < w.ends ? "wait for #{Opening.asleep} s without building anything" : "still run after #{Opening.limit} s"
          warn "The song's first lines #{why}, so the clock starts: what they start from now on joins at the next bar"
          false
        end

        # True if +thread+, asleep, waits without building anything.
        def opening_waits?(thread)
          calls = thread.backtrace_locations(0, 12) || []
          return true if WAITS.include?(calls.first&.base_label)
          # (from the wait to the line that called it)
          i = calls.index { |l| RUBY_FILES.none? { |d| l.path.to_s.start_with?(d) } } or return false
          calls[0..i].any? { |l| THREAD_WAITS.include?(l.base_label) } && !(calls[i].absolute_path || calls[i].path).to_s.start_with?(LIBRARY)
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
