module MB
  module Sound
    module UI
      # The console's history in the order lines ran (repl-history-1; the
      # maintainer, 2026-12-06: "the Pry history gets weird with some
      # combination of library auto-complete, up/down, and pgup/pgdn"):
      # Up and Down walk exactly the lines shown on the screen, newest
      # first, whatever entered them: typed, completed from the library
      # list, recalled and edited, run from the tiles' palette or a pane
      # key.  Below this session's lines come the history file's, each at
      # its newest place only.
      #
      # Two things used to reorder it:
      # - a line typed again took its earlier copy out (followups-1's
      #   "newest place only" applied to this session's lines too), so a
      #   line run twice was missing from its first place;
      # - Reline writes the line being edited back into the history entry
      #   it was recalled from when Up, Down, PgUp, or Ctrl-R moves away
      #   from it (GNU readline does too, unless `revert-all-at-newline`
      #   is on), so a recalled line changed by the library list and left
      #   unrun, or emptied by Ctrl-U, replaced the line that ran.
      #
      # Now:
      # - this session's lines stay as they ran; a line repeating the one
      #   just before it is one entry (Pry's rule, as in a shell);
      # - lines loaded from the history file are kept at their newest place
      #   only, and a line run in this session takes its copy out of them;
      # - edits to recalled lines last until the line runs (or Ctrl-C):
      #   then every recalled entry is put back as it was (KeepRecalled),
      #   as readline's `revert-all-at-newline`;
      # - lines the tiles run and print above the prompt (palette Ruby,
      #   pane keys' lines) are added where they show (.ran).
      #
      # PgUp and PgDn (Reline's history-search-backward/-forward) walk the
      # same list, to the previous or next line starting with the text
      # before the cursor (an empty line: every line, as Up and Down);
      # Up and Down go on from the line they found.
      #
      # .install! (bin/sound.rb) prepends Order to Pry::History,
      # KeepRecalled to Reline::LineEditor, and AcceptPutsBack to
      # Reline::Core.  UI::NudgeHistory sits above Order.
      module ReplHistory
        class << self
          # Prepends the history modules (once each); returns true if Pry
          # and Reline are there.
          def install!
            install_pry!
            return false unless defined?(::Reline::LineEditor) && defined?(::Reline::Core)
            ::Reline::LineEditor.prepend(KeepRecalled) unless ::Reline::LineEditor.ancestors.include?(KeepRecalled)
            ::Reline::Core.prepend(AcceptPutsBack) unless ::Reline::Core.ancestors.include?(AcceptPutsBack)
            defined?(::Pry::History) ? true : false
          end

          # The Pry part of .install! (NudgeHistory.install! calls it first,
          # so NudgeHistory comes before Order).
          def install_pry!
            return unless defined?(::Pry::History)
            ::Pry::History.prepend(Order) unless ::Pry::History.ancestors.include?(Order)
          end

          # Adds +code+, a line the screen ran and printed above the prompt
          # (the palette's Ruby, a pane key's line), to the console's
          # history where it shows, and to its file if +save+ (the console's
          # own REPL; a Pry on a thread of its own never writes the file).
          # Nothing without Pry.
          def ran(code, save: true, history: (::Pry.history if defined?(::Pry) && ::Pry.respond_to?(:history)))
            code = code.to_s.chomp
            return if code.empty? || history.nil? || !history.respond_to?(:mb_sound_ran)
            history.mb_sound_ran(code, save: save)
          rescue StandardError
            nil
          end
        end

        # Prepended to Pry::History: this session's lines in the order they
        # ran, the file's lines at their newest place only.
        module Order
          # Loads the history file, then keeps each line only at its newest
          # place (followups-1; the maintainer: "up-arrow, page-up, and ^r
          # search order not returning recent commands first": the file is
          # appended as lines are typed, by every console of the day, so a
          # line rerun dozens of times, and every `exit`, sat in many places
          # between the lines he wanted).  The file stays as written.
          def load
            n = super
            mb_sound_newest_only!
            @mb_sound_loaded = @history.length
            mb_sound_seen!
            n
          end

          # Adds +line+ as Pry does (a repeat of the newest entry is
          # skipped), taking its copy out of the file's lines first.
          def push(line)
            return super if line.nil? || line.empty?

            if !@history.empty? && @history[-1] == line && @mb_sound_seen && @history.length > @mb_sound_seen
              # (Reline added it already: readline with add_history, as a
              # Pry on a thread of its own reads (specs, tools; never the
              # history file, as before))
              mb_sound_drop_loaded_copy(line, @history.length - 1)
              @history_line_count += 1
              mb_sound_seen!
              return line
            end

            mb_sound_drop_loaded_copy(line)
            appended = @history.empty? || @history[-1] != line
            before = @history.length
            r = super
            mb_sound_trimmed!(before + 1 - @history.length) if appended
            mb_sound_seen!
            r
          end

          # (Pry's `alias << push` names the original method: Pry::Instance
          # pushes with <<)
          def <<(line) = push(line)

          def clear
            r = super
            @mb_sound_loaded = 0
            mb_sound_seen!
            r
          end

          # A line the screen ran (ReplHistory.ran): a pending nudged line
          # reaches the file first, then the line is pushed as typed.
          def mb_sound_ran(line, save: true)
            NudgeHistory.flush if defined?(NudgeHistory)
            saver = @saver
            @saver = ->(_line) {} unless save
            Order.instance_method(:push).bind_call(self, line)
          ensure
            @saver = saver if saver
          end

          # How many of the entries, from the oldest, came from the history
          # file (0 before a load).
          def mb_sound_loaded = (@mb_sound_loaded || 0).clamp(0, @history.length)

          # Takes the history file's copy of +line+ out (only entries loaded
          # from the file, never this session's), except at +keep+.
          def mb_sound_drop_loaded_copy(line, keep = nil)
            n = mb_sound_loaded
            return if n.zero? || line.to_s.empty?
            i = (n - 1).downto(0).find { |k| k != keep && @history[k] == line }
            mb_sound_delete_at(i) if i
          end

          # Deletes entry +i+ (an Integer index, negative from the end),
          # keeping the count of loaded entries right.
          def mb_sound_delete_at(i)
            i += @history.length if i < 0
            return if i < 0 || i >= @history.length
            loaded = mb_sound_loaded
            @history.delete_at(i)
            @mb_sound_loaded = loaded - 1 if i < loaded
          end

          # Reline::HISTORY drops its oldest entries past an inputrc's
          # history-size: +n+ entries went from the front.
          def mb_sound_trimmed!(n)
            return unless n.positive? && @mb_sound_loaded
            @mb_sound_loaded = [@mb_sound_loaded - n, 0].max
          end

          # Remembers the history's length (to tell a line Reline added).
          def mb_sound_seen!
            @mb_sound_seen = @history.length
          end

          # Keeps each line at its newest place only.
          def mb_sound_newest_only!
            seen = {}
            keep = []
            @history.to_a.reverse_each { |l| keep << l if seen[l].nil? && (seen[l] = true) }
            return if keep.length == @history.length
            keep.reverse!
            @history.clear
            keep.each { |l| @history << l }
          end
        end

        # Prepended to Reline::LineEditor: remembers each history entry as
        # it was before the line being edited was written back into it
        # (Reline's move_history), so AcceptPutsBack can restore it.
        module KeepRecalled
          # Puts every entry this edit wrote back into as it was (an entry
          # changed since by something else stays).
          def mb_sound_put_back_recalled
            r = @mb_sound_recalled or return
            @mb_sound_recalled = nil
            h = ::Reline::HISTORY
            r.each do |i, (original, written)|
              h[i] = original if i < h.size && h[i].equal?(written)
            end
            nil
          end

          # (Reline calls it from its constructor and at each prompt)
          def reset_variables(*, **)
            super
            @mb_sound_recalled = nil
          end

          private

          def move_history(history_pointer, line:, cursor:)
            old = @history_pointer
            h = ::Reline::HISTORY
            original = old && old >= 0 && old < h.size ? h[old] : nil
            r = super
            if original && old < h.size && !h[old].equal?(original)
              @mb_sound_recalled ||= {}
              first = @mb_sound_recalled[old]
              @mb_sound_recalled[old] = [first ? first[0] : original, h[old]]
            end
            r
          end
        end

        # Prepended to Reline::Core: when a line is accepted (or the edit
        # ends by Ctrl-C or an error), the recalled entries go back as they
        # were before the accepted line is added.
        module AcceptPutsBack
          private

          def inner_readline(*, **, &)
            super
          ensure
            le = line_editor
            le.mb_sound_put_back_recalled if le.respond_to?(:mb_sound_put_back_recalled)
          end
        end
      end
    end
  end
end
