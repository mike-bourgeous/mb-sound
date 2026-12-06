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
      # IO hook is outside its hook (prepended later), it hands the text on;
      # warnings pass every hook on Warning's singleton class first.
      module AbovePrompt
        @lock = Mutex.new
        @pending = +''
        @reader = nil
        @installed = false

        # Prepended to the singleton classes of $stdout and $stderr.
        module Capture
          def write(*args)
            return super unless AbovePrompt.defer?

            AbovePrompt.keep(args.join, take_after: AbovePrompt.take_after?(singleton_class))
            args.sum { |a| a.to_s.bytesize }
          end
        end

        # Prepended to the Warning module itself, below every hook on its
        # singleton class (Take::Output's, UI::Messages', a spec's warning
        # guard): those see each warning as before, and only the final
        # write, which Ruby makes to the original stderr without its #write,
        # waits for Reline's thread.  (Prepended to the singleton class at
        # first, it hid the warning from the hooks below it whenever it
        # kept it: a spec's warning guard saw a deliberate warning in one
        # run and not in others.)
        module WarningCapture
          def warn(msg, category: nil, **kw)
            return super unless AbovePrompt.defer?

            AbovePrompt.keep(msg.to_s)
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
          # Hooks $stdout, $stderr, the Warning module, and Reline's line editor.
          # Idempotent; bin/sound.rb calls it.
          def install!
            return unless defined?(::Reline::LineEditor)

            ::Reline::LineEditor.prepend(Editor) unless ::Reline::LineEditor.ancestors.include?(Editor)
            ::Warning.prepend(WarningCapture) unless ::Warning.ancestors.include?(WarningCapture)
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

          # Keeps +text+ for Reline's thread to print, and hands it to the
          # take when Take::Output's hook comes after this one (+take_after+;
          # it would never see it).  Warnings always reach Take::Output's
          # hook first (WarningCapture sits below it).
          def keep(text, take_after: false)
            Take::Output.wrote([text]) if take_after
            @lock.synchronize { @pending << text }
            nil
          end

          # True if Take::Output's IO hook comes after Capture in +klass+'s
          # ancestors (or is missing), so it hasn't seen a write Capture
          # keeps.
          def take_after?(klass)
            anc = klass.ancestors
            ti = anc.index(Take::Output::Capture)
            ti.nil? || ti > anc.index(Capture)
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
