require 'stringio'

module MB
  module Sound
    module Stage
      # A Deck on the whole terminal, until q.  Two things run apart so that
      # one can't hold up the other: this loop reads the keys and paints, and
      # each slide's lines run on a thread of their own (Run).  So forward and
      # back work at once while a slide builds a sound, or after it raised, or
      # with the sound card gone.
      #
      # What lines print, and their errors, never reach the slide: they are
      # kept, and shown when the show ends.
      class Show
        # Keys and what they do; every other key does nothing.
        KEYS = {
          right: :forward, page_down: :forward, down: :forward, enter: :forward, ' ' => :forward, 'n' => :forward,
          left: :back, page_up: :back, up: :back, backspace: :back, 'p' => :back,
          'b' => :blank, '.' => :blank, home: :first, '1' => :first, 'q' => :leave,
        }.freeze

        # Seconds a slide's lines may take before the slide that was there
        # goes: most put their pictures up well within it, and no dark
        # picture shows between.
        GRACE = 0.12

        # Letters typed a second, and the most seconds a line takes.
        TYPING = 28.0
        MOST_TYPING = 2.5

        attr_reader :deck, :at, :log

        # +input+ and +output+ are the terminal's; +clock+ gives seconds.
        def initialize(deck, session, input: $stdin, output: $stdout, from: nil, fps: 30, mode: nil, clock: -> { MB::U.clock_now })
          @deck = deck
          @session = session
          @input = input
          @term = MB::Term::Terminal.new(input: input, output: output)
          @at = from ? deck.index(from) : 0
          @fps = fps
          @mode = mode || Plot::Terminal.color_mode
          @clock = clock
          @board = Board.of(session)
          @log = StringIO.new(+'') # (what lines print)
          @blank = false
          @grids = [nil, nil]
          @run = nil
          @started = [] # (players that slides started, still wanted)
          @lock = Mutex.new
          @picture_lock = Mutex.new
        end

        # Shows the deck until q.  Returns what a slide asked for once the
        # screen is free (`ui :tiles`: a Proc), or nil.
        def run
          @lifted = @board.lift
          @feed = UI::Feed.new
          @feed.needs = [:long_scope]
          other = @session.ui_feed
          @session.ui_feed = @feed
          out = $stdout
          err = $stderr
          @term.enter
          @term.write("\e[?25l")
          $stdout = $stderr = @log
          Internal.yielding_to_render { loop_slides }
          @after
        ensure
          $stdout = out if out
          $stderr = err if err
          @run&.leave!
          @term.write("\e[?25h")
          @term.leave
          @session.ui_feed = other if @feed && @session.ui_feed.equal?(@feed)
          picture { @board.put_back(@lifted) } if @lifted
        end

        # Goes to the slide at +i+ (from 0; held at the ends).
        def go(i)
          i = i.clamp(0, @deck.slides.length - 1)
          return if i == @at && @run

          @blank = false
          @at = i
          @run&.leave!
          @run = Run.new(self, @deck.slides[i], @board, @session, @clock)
          @changed_at = @clock.call
          @run.start
        end

        # Does what key +name+ does (KEYS); true to leave.
        def key(name)
          case KEYS[name]
          when :forward then @blank ? @blank = false : go(@at + 1)
          when :back then go(@at - 1)
          when :first then go(0)
          when :blank then @blank = !@blank
          when :leave then return true
          end
          false
        end

        # Leaves the show and then runs +block+ (a slide's `ui`).
        def leave_and(&block)
          @after = block
          @leaving = true
        end

        # Makes +names+ what the slides play, stopping at the next bar what
        # they started before.
        def playing(names, keep:)
          gone = @lock.synchronize {
            old = @started
            @started = keep ? old | names : names
            old - @started
          }
          stop(gone, on: :bar)
        end

        # Stops +names+, which a slide that was left started too late, unless
        # the slide shown plays them.
        def late(names)
          stop(@lock.synchronize { names - @started })
        end

        # Runs the block, which changes the picture, by itself.
        def picture(&) = @picture_lock.synchronize(&)

        private def stop(names, **point)
          gone = names.select { |n| @session.playing_after_queue?(n) }
          Session.with_context(session: @session) { MB::Sound.stop(*gone, **point) } unless gone.empty?
        end

        # Draws the slide as it is now into a grid of the screen's size, or
        # returns nil while the next slide is still being put up.
        def frame(columns, rows)
          return nil if @run && !@run.up? && @clock.call - @changed_at < GRACE

          # (two grids in turn: the one the terminal shows, and the next)
          @grids.reverse!
          grid = @grids[0]
          grid = @grids[0] = Kernels.cell_grid.new(columns, rows) if grid.nil? || grid.width != columns || grid.height != rows
          return grid.tap(&:clear) if @blank

          @painter ||= Painter.new(@board)
          @painter.paint(columns, rows, @board.tick(@clock.call), @feed&.take&.long_scope).draw(grid)
        end

        # Notes that slide +name+'s lines raised +error+.
        def failed(name, error)
          at = Internal.error_origin(error)
          @log.puts "slide #{name.inspect}: #{error.class}: #{error.message.lines.first&.chomp}#{" (#{at})" if at}"
        end

        private

        def loop_slides
          keys = MB::Term::Input::Decoder.new
          shown = nil
          go(@at)
          until @leaving
            began = @clock.call
            rows, columns = @term.size
            if (grid = frame(columns, rows))
              fresh = shown.nil? || shown.width != columns || shown.height != rows
              @term.write("\e[2J") if fresh && shown
              @term.write(grid.frame(fresh ? nil : shown, @mode, sync: true))
              shown = grid
            end
            left = [began + 1.0 / @fps - @clock.call, 0.001].max
            return if read(keys, left)
          end
        end

        # Reads keys for +seconds+; true to leave.
        def read(keys, seconds)
          if @input.wait_readable(seconds)
            bytes = @input.read_nonblock(1024, exception: false)
            return true if bytes.nil? # (the terminal is gone)

            events = bytes.is_a?(String) ? keys.feed(bytes) : []
          else
            events = keys.pending? ? keys.flush : []
          end
          events.any? { |e| e.is_a?(MB::Term::Input::Key) && (e.mods.empty? ? key(e.key) : e.mods == [:ctrl] && e.key == 'c') }
        end

        # One stay on a slide: its lines on a thread of their own.
        class Run
          # Raised in a line of a slide that isn't shown any more.
          class Left < StandardError; end

          def initialize(show, slide, board, session, clock)
            @show = show
            @slide = slide
            @board = board
            @session = session
            @clock = clock
            @left = false
            @up = false
            @started = []
          end

          # True once its lines have put up what they show (they may be typing).
          def up? = @up

          def start
            @thread = Thread.new do
              Thread.current.report_on_exception = false
              Session.with_context(session: @session) { play }
            rescue Exception => e # rubocop:disable Lint/RescueException (a SystemStackError or an exit in a slide must not end the show)
              @show.failed(@slide.name, e) unless e.is_a?(Left)
            ensure
              @up = true
              @show.late(@started) if @left
            end
            @thread.name = "slide #{@slide.name}"
          end

          # The slide is left: its next line stops it.
          def leave! = @left = true

          def left? = @left

          # Waits for its lines (specs).
          def join(...) = @thread.join(...)

          # Words that change the picture: quick, and never after the slide's
          # stay (what another word builds may take a while, and is stopped if
          # it comes too late: Show#late).
          QUICK = %i[big scope fx wire unwire turn].freeze

          # Runs console word +name+ of the slide, noting what it starts.
          # Leaves no undo step: a deck isn't part of the set.  (A patch
          # written in a slide runs again on other threads, long after.)
          def word(name, &)
            return yield unless Thread.current.equal?(@thread)
            return change(&) unless QUICK.include?(name)

            @show.picture { change(&) }
          end

          def change(&)
            raise Left if @left

            result, changes = @session.unkept_command(&)
            @started |= changes.select(&:starts).map(&:subject).grep(Symbol)
            result
          end

          # Shows +code+ large as it is typed, then runs +block+.
          def type(code, knobs, block)
            word(:big) { @board.put(:code, :code, text: code, knobs: knobs) }
            @up = true
            wait(Show.typing(code))
            block.call
          end

          # Sleeps +seconds+, or until the slide is left.
          def wait(seconds)
            till = @clock.call + seconds
            while (rest = till - @clock.call) > 0
              raise Left if @left
              sleep [rest, 0.02].min
            end
          end

          def leave_and(&) = @show.leave_and(&)

          private

          def play
            # (nothing of the slide before stays: a slide says all it shows)
            word(:big) { @board.clear }
            Words.new(self, @slide.home).instance_exec(&@slide.block)
            @show.playing(@started, keep: @slide.keep) unless @left
          end
        end

        # What the lines of a slide are called on: every console command, the
        # methods of where the deck was written, and `type`.
        class Words < BasicObject
          def initialize(run, home)
            @run = run
            @home = home
          end

          # Shows the block's code in large letters as if typed, then runs it.
          # Options are the letters' knobs (y: 20, size: 1).
          def type(**knobs, &block)
            ::Kernel.raise ::ArgumentError, 'type takes the lines to type (type { bg :a, C2.saw })' unless block

            @run.type(Deck.code_of(block, :type), { y: 22 }.merge(knobs), -> { instance_exec(&block) })
          end

          # `ui :tiles` in a slide ends the show there and opens the screen.
          def ui(...)
            args = ->(&go) { go.call(...) }
            @run.leave_and { args.call { |*a, **o| ::MB::Sound.ui(*a, **o) } }
          end

          def method_missing(name, ...)
            if ::MB::Sound.respond_to?(name)
              @run.word(name) { ::MB::Sound.public_send(name, ...) }
            else
              @home.__send__(name, ...)
            end
          end

          def respond_to_missing?(name, _private = false) = ::MB::Sound.respond_to?(name) || @home.respond_to?(name, true)
        end

        # Seconds +code+ takes to type.
        def self.typing(code) = [code.length / TYPING, MOST_TYPING].min
      end
    end
  end
end
