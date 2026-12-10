module MB
  module Sound
    class Take
      # What the console printed during a take (take-output-1; the
      # maintainer, 2026-12-06: worth keeping, "maybe under a more
      # debugging-focused command so that others' takes ... don't have to
      # include all the output").  Always on in bin/sound.rb and cheap: each
      # console line's output (its stdout and stderr, Pry's result line,
      # warnings, live errors) and the lines other threads print between
      # commands (render-thread notices, `Audio out:` lines, MIDI notices,
      # warnings shown in the UI's messages), with ANSI escapes removed.
      # Only Take#save_debug writes them, as comments (`# printed: ...`
      # under a line, `# printed at 59/40r: ...` between lines), so a debug
      # take replays exactly as the plain one; `take.save` leaves them out.
      #
      # Where text comes from:
      # - $stdout and $stderr (.install! prepends Capture to their singleton
      #   classes, as ColorPolicy.strip_output! does): `puts`, `print`, Pry's
      #   output, and, in the tiles, everything the adopted console prints,
      #   since its descriptors are reopened onto the REPL's pty (the same
      #   IO objects);
      # - Warning.warn (WarningCapture): Ruby writes warnings to the
      #   original stderr without calling its #write;
      # - .note: text that never reaches $stdout or $stderr (the UI's
      #   messages, lines printed above the tiles' REPL prompt).
      #
      # On the console's thread only text printed while a line runs is
      # kept: from Take#begin_line until Pry asks for the next prompt
      # (PryPrompt), so Reline's prompt and echo never count; the same
      # window is the line's wall time (Take::Line#took).  Text from
      # other threads is kept any time, stamped with the timeline position
      # the render thread last published (Session#transport_record, no
      # lock).  The UI's own frames (the band's painter) run inside .quiet.
      #
      # Bounds: LINE_LIMIT lines per console line and BETWEEN_LIMIT per gap
      # between lines (the rest counted), LIMIT lines per take (the oldest
      # dropped, counted), WIDTH characters per line, PARTIAL characters of
      # an unfinished line.  Subprocess output (ffmpeg writing to the
      # descriptors itself) and C-level writes aren't seen.
      module Output
        # Lines kept per console line (more are counted).
        LINE_LIMIT = 20

        # Lines kept from other threads between two console lines.
        BETWEEN_LIMIT = 100

        # Lines kept per take; the oldest go first.
        LIMIT = 4000

        # Characters kept per line.
        WIDTH = 300

        # Characters kept of a line still being printed (a progress line
        # redrawn with carriage returns keeps only its last redraw).
        PARTIAL = 4096

        # Terminal escape sequences: CSI, OSC (BEL or ST ended), DCS/SOS/
        # PM/APC strings, and two- and three-byte escapes.
        ESCAPES = /\e\[[0-?]*[ -\/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)?|\e[PX^_][^\e]*(?:\e\\)?|\e[ -\/]*[0-~]?/

        # Control characters left after the escapes (tabs and carriage
        # returns are handled before).
        CONTROLS = /[\x00-\x08\x0a-\x1f\x7f]/

        # One kept line: +seq+ (its order among the take's lines), +line+
        # (the id of the console line that printed it, or nil from another
        # thread), +pos+ and +epoch+ (where the timeline was, for lines from
        # other threads; epochs counted from the take's start), +text+, and
        # +more+ (lines of the same group dropped after it by the limits).
        Entry = Struct.new(:seq, :line, :pos, :epoch, :text, :more)

        # Prepended to the singleton classes of $stdout and $stderr.
        module Capture
          def write(*args)
            Output.wrote(args)
            super
          end
        end

        # Prepended to Warning's singleton class: Ruby writes warnings to
        # the original $stderr without its #write, so they are kept here
        # (once: what the hooks under this one write is not kept again).
        module WarningCapture
          def warn(msg, category: nil, **kw)
            return super if Thread.current[:mb_sound_output_quiet]
            Output.wrote([msg])
            Output.quiet { super }
          end
        end

        # Prepended to Pry: the console's line (and its result line) ends
        # when Pry asks for the next prompt.
        module PryPrompt
          def select_prompt
            Output.idle
            super
          end
        end

        @lock = Mutex.new
        @partials = {}.compare_by_identity
        @console = nil
        @target = nil
        @installed = false
        @ios = []

        class << self
          # Starts keeping console output: hooks +ios+ (default $stdout and
          # $stderr), Warning.warn, and Pry's prompt, with the calling
          # thread as the console's.  Text the console prints before its
          # first prompt goes in between lines.  Idempotent.
          def install!(ios = [$stdout, $stderr], console: Thread.current)
            @ios = ios
            hook_ios
            Warning.singleton_class.prepend(WarningCapture) unless Warning.singleton_class.include?(WarningCapture)
            ::Pry.prepend(PryPrompt) if defined?(::Pry) && !(::Pry < PryPrompt)
            @lock.synchronize do
              @console = console
              @target = :between
            end
            @installed = true
            nil
          end

          # True once .install! ran.
          def installed?
            @installed
          end

          # Stops keeping output (specs; the hooks stay, doing nothing).
          def uninstall!
            @lock.synchronize do
              @installed = false
              @console = nil
              @target = nil
              @partials.clear
            end
            nil
          end

          # The console's thread (nil until .install!).
          def console
            @console
          end

          # Runs the block without keeping what it prints on this thread
          # (the UI's frames, the live scope).  Returns the block's value.
          def quiet
            old = Thread.current[:mb_sound_output_quiet]
            Thread.current[:mb_sound_output_quiet] = true
            yield
          ensure
            Thread.current[:mb_sound_output_quiet] = old
          end

          # A console line began (Take#begin_line, on the console's
          # thread): what this thread prints until the next prompt belongs
          # to +line+ of +take+ (nil for a blank line: nothing kept).
          def line_began(take, line)
            return unless @installed && Thread.current.equal?(@console)
            hook_ios
            finish_partial(Thread.current)
            @lock.synchronize { @target = line ? [take, line] : nil }
          end

          # The console waits for a line (Pry's prompt): its thread's
          # writes are Reline's now, until the next line begins.  The line
          # that ran gets its wall time (Take#finish_line).
          def idle
            return unless @installed && Thread.current.equal?(@console)
            hook_ios
            finish_partial(Thread.current)
            target = @lock.synchronize { t = @target; @target = nil; t }
            target[0].finish_line(target[1]) if target.is_a?(Array)
          end

          # The console's line raised +exception+ to the prompt
          # (bin/sound.rb's exception handler, on the console's thread):
          # the running line keeps it for a debug take's `# raised:` line
          # (Take#note_raised; ux-friction-12).  Never raises.
          def raised(exception)
            return unless @installed && Thread.current.equal?(@console)
            target = @lock.synchronize { @target }
            target[0].note_raised(target[1], exception) if target.is_a?(Array)
            nil
          rescue StandardError
            nil
          end

          # Keeps +text+ as if this thread printed it (text that never
          # reaches $stdout or $stderr: the UI's messages, lines printed
          # above the tiles' prompt).
          def note(text)
            text = text.to_s
            wrote([text.end_with?("\n") ? text : "#{text}\n"])
          end

          # Capture's and WarningCapture's entry: keeps the complete lines
          # in +args+ (what one #write got).  Never raises (a failure here
          # must not stop the write; Mutex raises in trap context).
          def wrote(args)
            return unless @installed
            th = Thread.current
            return if th[:mb_sound_output_quiet]
            target = th.equal?(@console) ? @target : :between
            return unless target

            text = args.length == 1 && args[0].is_a?(String) ? args[0] : args.join
            lines = nil
            @lock.synchronize do
              partial = @partials[th]
              if partial.nil? && text.end_with?("\n") && !text.include?("\r")
                lines = text.split("\n")
              else
                partial = partial ? partial + text : text.dup
                if (i = partial.rindex("\n"))
                  lines = partial[0...i].split("\n")
                  partial = partial[(i + 1)..]
                end
                partial = trim_partial(partial)
                if partial.empty?
                  @partials.delete(th)
                else
                  @partials[th] = partial
                  @partials.delete_if { |t, _| !t.alive? } if @partials.length > 32
                end
              end
            end
            lines&.each { |l| keep(target, l) }
            nil
          rescue StandardError
            nil
          end

          # +text+ as kept: escapes, carriage-return redraws (the last one
          # stays), and control characters removed, invalid bytes replaced,
          # tabs as two spaces, trailing space removed, at most WIDTH
          # characters.  Empty for a line with nothing visible.
          def clean(text)
            t = text.to_s
            t = t.dup.force_encoding(Encoding::UTF_8) unless t.encoding == Encoding::UTF_8
            t = t.scrub('?') unless t.valid_encoding?
            t = t.gsub(ESCAPES, '')
            t = t.split("\r").reject(&:empty?).last.to_s if t.include?("\r")
            t = t.gsub("\t", '  ').gsub(CONTROLS, '').rstrip
            t.length > WIDTH ? "#{t[0, WIDTH]}…" : t
          end

          private

          # Prepends Capture to the hooked IOs where it is missing: IO#reopen
          # with another IO (the tiles moving the console onto the REPL's pty,
          # `ui off` moving it back) gives the IO that IO's class, dropping
          # its singleton class.
          def hook_ios
            @ios.each { |io| io.singleton_class.prepend(Capture) unless io.singleton_class.include?(Capture) }
          end

          def finish_partial(th)
            rest = @lock.synchronize { @partials.delete(th) }
            return unless rest
            target = th.equal?(@console) ? @target : :between
            keep(target, rest) if target
          end

          def trim_partial(s)
            return s if s.length <= PARTIAL
            i = s.rindex("\r")
            s = s[i..] if i
            s.length > PARTIAL ? s[-PARTIAL..] : s
          end

          def keep(target, raw)
            text = clean(raw)
            return if text.empty?
            if target == :between
              Take.active&.add_printed(nil, text)
            else
              target[0].add_printed(target[1], text)
            end
          end
        end
      end
    end
  end
end
