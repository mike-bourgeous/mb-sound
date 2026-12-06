module MB
  module Sound
    module UI
      # Lines other threads print while the plain console waits at its
      # prompt go above the prompt, and the line being typed is drawn again
      # below them (desktop-notes-5, the maintainer: "No UI up yet; on
      # regular terminal, the dropouts messages overwrote my in-progress
      # command line from my editing cursor instead of going on a new
      # line").  The tiled screen does this already (ReplHost#print_above,
      # Internal.console_puts); this is the same for Reline at the plain
      # prompt.
      #
      # How: while Reline reads a line (LineEditor#set_signal_handlers until
      # #finalize, on the console's thread), writes to $stdout and $stderr
      # and Ruby warnings from any other thread are kept instead of
      # written.  Reline's own thread prints them: its read loop calls
      # LineEditor#handle_signal every 10 ms while no key arrives, where the
      # input lines drawn so far are erased, the kept text written, and the
      # prompt and line rendered again below it, as Reline does after a
      # terminal resize.  What is still kept when the line ends is written
      # after it.  With a screen up (the band or the tiles), outside a
      # terminal, or on a dumb terminal, writes go out as before.
      #
      # Take::Output still keeps every such line for the take: when this
      # hook is outside its hook (prepended later), it hands the text on.
      module AbovePrompt
        @lock = Mutex.new
        @pending = +''
        @reader = nil
        @installed = false

        # Prepended to the singleton classes of $stdout and $stderr.
        module Capture
          def write(*args)
            return super unless AbovePrompt.defer?

            AbovePrompt.keep(args.join, singleton_class, Capture, Take::Output::Capture)
            args.sum { |a| a.to_s.bytesize }
          end
        end

        # Prepended to Warning's singleton class (Ruby writes warnings to the
        # original stderr without its #write).
        module WarningCapture
          def warn(msg, category: nil, **kw)
            return super unless AbovePrompt.defer?

            AbovePrompt.keep(msg.to_s, Warning.singleton_class, WarningCapture, Take::Output::WarningCapture)
            nil
          end
        end

        # Prepended to Reline::LineEditor.
        module Editor
          def set_signal_handlers
            AbovePrompt.reading(Thread.current)
            super
          end

          def handle_signal
            super
            text = AbovePrompt.take_pending
            print_above(text) if text
          end

          def finalize
            super
          ensure
            AbovePrompt.reading(nil)
            text = AbovePrompt.take_pending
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
          # Hooks $stdout, $stderr, Warning, and Reline's line editor.
          # Idempotent; bin/sound.rb calls it.
          def install!
            return unless defined?(::Reline::LineEditor)

            ::Reline::LineEditor.prepend(Editor) unless ::Reline::LineEditor.ancestors.include?(Editor)
            Warning.singleton_class.prepend(WarningCapture) unless Warning.singleton_class.include?(WarningCapture)
            hook_ios
            @installed = true
            nil
          end

          # True once .install! ran.
          def installed? = @installed

          # Sets the thread reading a line (nil when none reads).  The
          # hooked IOs are checked here, since IO#reopen (the tiles) drops
          # their singleton classes.
          def reading(thread)
            hook_ios if thread
            @lock.synchronize { @reader = thread }
          end

          # True if a write on this thread waits for Reline to print it.
          def defer?
            r = @reader
            return false if r.nil? || r.equal?(Thread.current) || !r.alive?
            return false if UI.screen
            terminal?
          rescue StandardError
            false
          end

          # Keeps +text+ for Reline's thread to print.  The take keeps it
          # too unless its own hook (+take_mod+ in +klass+'s ancestors)
          # comes after +mod+ (and so has kept it already).
          def keep(text, klass, mod, take_mod)
            anc = klass.ancestors
            ti = anc.index(take_mod)
            Take::Output.wrote([text]) if ti.nil? || ti > anc.index(mod)
            @lock.synchronize { @pending << text }
            nil
          end

          # The text kept since the last call, or nil.
          def take_pending
            @lock.synchronize {
              next nil if @pending.empty?
              t = @pending
              @pending = +''
              t
            }
          end

          private

          def terminal?
            io = ::Reline::IOGate
            io.respond_to?(:both_tty?) && !io.dumb? && io.both_tty?
          end

          def hook_ios
            [$stdout, $stderr].each { |io| io.singleton_class.prepend(Capture) unless io.singleton_class.include?(Capture) }
          end
        end
      end
    end
  end
end
