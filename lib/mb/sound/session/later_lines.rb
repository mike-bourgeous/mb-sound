module MB
  module Sound
    class Session
      # Lines that look at what plays, given a bar to come: `resume :kick, at:
      # bar(21)`, `undo at: bar(3)`, `outro at: bar(33)`, `swap :drums, b => a,
      # at: bar(9)`, `untrack :clap, at: bar(9)`.  They look where they land,
      # as the same line in an `at_bar` block does (his answer, 2026-12-26):
      # when they were typed, the kick still played, the change to undo hadn't
      # been heard, a part added later wasn't there to fade, and `b` still
      # waited for its bar.
      #
      # Such a line waits in the change queue as a :line change, which does
      # nothing itself: it is what `changes`, the queue pane, `cancel queued:`,
      # and undo know the line by, as any change that waits.  A scheduled block
      # runs the line NEAR ahead of its time, so it lands exactly there, as
      # an undo step of its own in place of the waiting one.  A line that
      # lands sooner than NEAR looks at once, and so does one with +on:+ alone
      # (`undo on: :bar` is `undo`): only +at:+ and +in:+ name a bar to come.
      #
      # What is typed in the time between, NEAR before the landing, a line
      # doesn't know (nor does a block): `undo` undoes the change before it, a
      # part started then plays on after an `outro`, and `a => b` does nothing
      # where `a` was replaced since.
      module LaterLines
        # How far ahead (bars) of its time a line looks at what plays: what
        # the scheduler gives a block at least, so a nearer line would look now
        # anyway.  The same live and in a replay, however far ahead a live
        # Session runs its blocks.
        NEAR = Scheduler::MIN_LOOKAHEAD

        # A line that waits (Change#waits): its +label+ and +line+, the Proc
        # that runs it.
        class Waiting
          attr_reader :label, :line, :handle

          def initialize(label, line)
            @label = label
            @line = line
            @handle = nil # (the Scheduler::Handle of its block)
          end

          # Has +session+ run the line for +change+, the :line change it waits
          # as.
          def wait!(session, change)
            @handle = session.schedule(change.time, description: label, label: label, owner: :line) {
              session.send(:line_runs, change)
              line.call
            }
            self
          end

          def cancel! = @handle&.cancel
        end

        # Has +line+ (a Proc running the command without its launch point, for
        # Session#now) wait for +time+ (whole notes), as +label+, one command.
        # +word+ and +subject+ are what the queue shows and `cancel queued:`
        # takes.  Returns its journal entry; or nil, and nothing waits, for one
        # that looks now: for +time+ nil or NEAR, or in a take from before lines
        # waited (Session#old_points).
        def later(word, subject, time, label: "#{word} #{subject.inspect}", &line)
          return nil if time.nil? || old_points || time - now <= @transport.bar_length(now) * NEAR

          c = command(label) {
            change(:line, subject, time, data: { word: word, line: label }) { |_t| }.tap { |x|
              x.waits = Waiting.new(label, line).wait!(self, x)
            }
          }.first
          @journal[c.seq]
        end

        private

        # The line that waits as +change+ runs now: what it does is a step of
        # its own, and the waiting one goes (an `undo` that waited would find
        # itself).
        def line_runs(change)
          @undo_lock.synchronize {
            @undo_stack.reject! { |st|
              next false unless st.changes.any? { |c| c.equal?(change) }
              st.changes = st.changes.reject { |c| c.equal?(change) }
              st.changes.empty? && st.extras.empty? && st.cancelled.nil?
            }
          }
        end
      end
    end
  end
end
