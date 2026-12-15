module MB
  module Term
    module Input
      # Text other threads want shown while Reline reads a line: queued
      # here, and printed by Reline's own thread above the line being
      # edited, which is drawn again below it.  Reline's read loop calls
      # LineEditor#handle_signal every 10 ms while no key arrives; there the
      # rows the prompt and the line take (Reline's own count, however far
      # the line wrapped) are erased, the text written, and the prompt and
      # line rendered again, as Reline does after a terminal resize.  What
      # is still queued when the line ends is written after it.
      #
      # Writing from another thread instead cannot know how many rows the
      # line takes: ReplHost#print_above once cleared only the cursor's row
      # and redrew below it, so with a typed line wrapped to two rows each
      # message was drawn over and the line's first row was left behind,
      # once per message (a control surface's message while a long line was
      # typed: "the repl scrolls but just repeats the command line").
      #
      # Generic: Reline only.  ReplHost uses it for its :adopt and :thread
      # programs (Reline in this process); a console's own hooks (output of
      # other threads at a plain prompt) queue here too.
      module AboveLine
        @lock = Mutex.new
        @pending = +''
        @reader = nil
        @hooks = [].freeze

        # Prepended to Reline::LineEditor.
        module Editor
          def set_signal_handlers
            AboveLine.reading(Thread.current)
            super
          end

          def handle_signal
            super
            text = AboveLine.take_pending
            print_above(text) if text
          end

          def finalize
            super
          ensure
            AboveLine.reading(nil)
            text = AboveLine.take_pending
            if text
              text += "\n" unless text.end_with?("\n")
              $stdout.write(text)
              $stdout.flush
            end
          end

          # Erases the input drawn so far, writes +text+ there, and renders
          # the prompt and line again below it.
          def print_above(text)
            body = text.gsub(/\r?\n/, "\r\n")
            body += "\r\n" unless body.end_with?("\r\n")
            Reline::IOGate.move_cursor_up(@rendered_screen.cursor_y)
            Reline::IOGate.move_cursor_column(0)
            Reline::IOGate.write("\e[J#{body}")
            @rendered_screen.base_y = Reline::IOGate.cursor_pos.y
            clear_rendered_screen_cache
            render
          end
        end

        class << self
          # Prepends Editor to Reline's line editor (once; nothing without
          # Reline).  Returns true when installed.
          def install!
            return false unless defined?(::Reline::LineEditor)

            ::Reline::LineEditor.prepend(Editor) unless ::Reline::LineEditor.ancestors.include?(Editor)
            true
          end

          # True once .install! prepended Editor.
          def installed? = defined?(::Reline::LineEditor) && ::Reline::LineEditor.ancestors.include?(Editor)

          # Calls the block with the reading thread whenever one starts
          # reading (a console's IO hooks check themselves then).
          def on_reading(&block)
            @lock.synchronize { @hooks = [*@hooks, block].freeze }
            block
          end

          # Sets the thread reading a line (nil when none reads).
          def reading(thread)
            hooks = @hooks
            hooks.each { |h| h.call(thread) } if thread
            @lock.synchronize { @reader = thread }
          end

          # The thread reading a line now, or nil.
          def reader = @reader

          # True if a thread other than this one is reading a line, so text
          # queued now is printed above it (see .queue).
          def reading_elsewhere?
            r = @reader
            !r.nil? && !r.equal?(Thread.current) && r.alive?
          end

          # Queues +text+, a line or lines (a line break is added after
          # it), for the reading thread to print above its line.  Returns
          # true when queued, false when nothing reads a line on another
          # thread (the caller prints it itself).
          def queue(text)
            return false unless installed? && reading_elsewhere?

            t = text.to_s
            @lock.synchronize { @pending << t << (t.end_with?("\n") ? '' : "\n") }
            true
          end

          # Queues +text+ as written, whatever reads (the caller knows a
          # line is being read: a console's deferred writes).
          def keep(text)
            @lock.synchronize { @pending << text.to_s }
            nil
          end

          # The text queued since the last call, or nil.
          def take_pending
            @lock.synchronize {
              next nil if @pending.empty?

              t = @pending
              @pending = +''
              t
            }
          end
        end
      end
    end
  end
end
