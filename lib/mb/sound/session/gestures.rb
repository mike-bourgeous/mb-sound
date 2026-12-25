module MB
  module Sound
    class Session
      # Knob gestures in takes (gesture-curves, agreed 2026-10-18): takes
      # reproduce what was heard, exports read like music.
      #
      # A racks-pane gesture is ONE console line printing its fitted
      # keyframes (Knobs#gesture_line), while its journal entry keeps the
      # raw steps (data[:raw]); a take saves those steps (`r.gestures`)
      # and its replay plays them, bit for bit (#replay_gestures!,
      # #replayed_gesture).  #smooth_gesture makes a recorded gesture its
      # fitted curve on purpose: the take then replays the line as printed.
      module Gestures
        # The gestures smoothed on purpose (see #smooth_gesture): journal
        # seqs, with undo (Session#note_undo_extra).
        class Smoothed
          def initialize
            @seqs = Set.new
            @mutex = Mutex.new
          end

          def include?(seq) = @mutex.synchronize { @seqs.include?(seq) }

          def add(seq) = @mutex.synchronize { @seqs << seq }

          def undo_state = @mutex.synchronize { @seqs.dup }

          def restore_undo_state(state)
            @mutex.synchronize { @seqs = state.dup }
          end
        end

        # The gestures smoothed on purpose (a Smoothed).
        def smoothed_gestures = @smoothed_gestures

        # Keeps the live gestures' entries as the journal gets them, in a log
        # that only grows, as played MIDI's does (MidiIn#midi_log): the
        # journal keeps its newest entries, so after a long evening the first
        # gestures were gone and replayed as their fitted curves.  Called by
        # Session#initialize.
        def init_gestures
          @smoothed_gestures = Smoothed.new
          @replayed_gestures = nil
          @gesture_log = {} # (journal seq => its latest entry)
          @gesture_log_lock = Mutex.new
          @journal.subscribe { |e|
            @gesture_log_lock.synchronize { @gesture_log[e.seq] = e } if e.kind == :turn && e.data.is_a?(Hash) && e.data[:raw]
          }
        end
        private :init_gestures

        # The live gestures' journal entries (the latest of each) of knob
        # +name+ (all knobs if nil), oldest first.
        def gesture_entries(name = nil)
          journal.fold # (what landed since)
          list = @gesture_log_lock.synchronize { @gesture_log.values }
          name.nil? ? list : list.select { |e| e.subject == name }
        end

        # Replaces a recorded gesture (the last one, or the last on knob
        # +name+) with its fitted curve on purpose: takes replay its line as
        # printed (the fitted keyframes) instead of the raw steps.  One undo
        # step (`undo` keeps the raw steps again).  Returns the entry, or
        # nil if there is no recorded gesture.
        def smooth_gesture(name = nil)
          name = knob!(name).name unless name.nil?
          entry = gesture_entries(name).reverse.find { |e| !smoothed_gestures.include?(e.seq) } or return nil
          command("smooth_gesture #{entry.subject.inspect}") {
            before = smoothed_gestures.undo_state
            smoothed_gestures.add(entry.seq)
            note_undo_extra(smoothed_gestures, before, smoothed_gestures.undo_state)
          }
          entry
        end

        # Takes: the raw steps of the gestures a replay plays ([[knob name,
        # epoch, timeline position, [[frames, value], ...]], ...], epochs
        # counted from +base_epoch+).
        def replay_gestures!(rows, base_epoch: 0)
          table = {}
          rows.each { |name, ep, pos, steps| table[[name, ep + base_epoch, pos.to_r]] = steps.map { |f, v| [Integer(f), v.to_f] }.freeze }
          @replayed_gestures = table.freeze
        end

        # The recorded raw steps of knob +name+'s gesture at timeline
        # position +pos+ in the current epoch, or nil.  A plain turn gives its
        # +value+: it is the gesture's line only where the steps end there
        # (within its text's rounding, `level :drums, -10.0.db`), not a turn
        # typed in the block a hand began in, which played the hand's steps
        # too, so undoing the hand went back to its first one.
        def replayed_gesture(name, pos, value = nil)
          table = @replayed_gestures
          return nil if table.nil? || table.empty? || pos.nil?
          steps = table[[name, epoch, pos.to_r]] or return nil
          return steps if value.nil?
          last = steps.last[1]
          steps if (value - last).abs <= 0.01 * last.abs + 1e-9
        end
      end
    end
  end
end
