module MB
  module Sound
    class Session
      # What a `cancel` (in all its forms) or an `outro` typed at the console
      # takes out before its time, as one undo step (his answer, 2026-12-26):
      # scheduled blocks (Scheduler::Handle), at_marker blocks (Markers::Wait),
      # lines with a bar to come (LaterLines::Line), and queued changes.  The
      # first three answer to #take_out (true if it waited) and #put_back (false
      # if its time has passed); queued changes are the step's +cancelled+ ones,
      # which undo issues again.
      module Cancels
        # The undo participant: undo puts +items+ back, redo! takes them out.
        Step = Struct.new(:session, :items) do
          def restore_undo_state(waits)
            return items.each(&:take_out) unless waits
            Cancels.say_passed(items.reject(&:put_back).map { |x| x.respond_to?(:label) ? x.label : x.to_s })
          end
        end

        def self.say_passed(names)
          warn "undo: #{names.join(', ')}: #{names.length == 1 ? 'its time has' : 'their times have'} passed, so #{names.length == 1 ? 'it stays' : 'they stay'} canceled" unless names.empty?
        end

        # Cancels scheduled blocks and at_marker blocks: +items+ (their handles,
        # or ids), or every one the user scheduled.  Returns those that waited.
        def cancel(*items, label: nil)
          items = items.empty? ? scheduled.select { |h| h.owner == :user } + markers.waits : items.filter_map { |i| i.is_a?(Integer) ? scheduled.find { |h| h.id == i } : i }
          cancel_waiting(label || (items.length == 1 ? "cancel #{items[0].label}" : 'cancel'), items)[0]
        end

        # Cancels all that waits: the user's blocks, lines with a bar to come, and
        # queued changes but the set's own.  Returns how many lines and blocks.
        def cancel_all
          items, changes = @render_lock.synchronize {
            cancel_waiting('cancel', scheduled.select { |h| h.owner == :user } + markers.waits + @later_lines, @changes.reject { |c| c.entry&.source == :set })
          }
          items.length + changes.map { |c| c.entry.line || c.seq }.uniq.length
        end

        # Takes out those of +items+ that wait, and the queued +changes+, in the
        # running command or as one labeled +label+.  Returns both.  In a scheduled
        # block it is no undo step: nobody typed it then.
        def cancel_waiting(label, items, changes = [])
          out = -> {
            @render_lock.synchronize {
              drop_queued(changes)
              changes.each { |c| note_command_cancel(c) }
              items = items.select(&:take_out)
            }
            # (in a take from before, a `cancel` was no step)
            note_undo_extra(Step.new(self, items), true, false) unless old_points || items.empty? && changes.empty?
          }
          landing_line? || Session.context&.source != :schedule ? command(label, &out) : unkept_command(&out)
          [items, changes]
        end

        private

        # The changes that +step+ canceled and undoing it issues again: for a
        # `cancel`'s, those whose time is still to come.
        def issued_again(step)
          list = step.cancelled.to_a.dup
          return list if step.extras.none? { |p, _, _| p.is_a?(Step) }
          list, passed = list.partition { |c| c.time.nil? || c.time > now }
          Cancels.say_passed(passed.map { |c| "#{c.kind == :restore ? 'undo of' : c.kind} #{c.subject.inspect}" })
          list
        end
      end
    end
  end
end
