module MB
  module Sound
    class Session
      # The master gain at a launch point (`master_gain -6.db, at: bar(17)`):
      # a journaled, undoable :master_gain change.  The gain is one number for a
      # whole span (#render_span), so the buffer splits on the frame where it
      # lands (Seeks#frames_before_seek).  A plain `master_gain -6.db` still
      # sets it from the next buffer on (Session#master_gain=).
      module GainChanges
        # Undo subject of these changes: the gain and where it applies.
        GainSubject = Data.define
        Undo.subject GainSubject, snapshot: :gain_undo_snapshot, restore: :restore_gain_change, symbol: :master_gain
        GainState = Data.define(:gain, :post)

        # Sets the master gain to +gain+ (linear; nil leaves it) and its place
        # to +post+ (nil leaves it) at LaunchPoint +at+, or +start_time+ (whole
        # notes; now for nil).  Returns the Change.
        def change_master_gain(gain, post: nil, at: nil, start_time: nil)
          time = start_time ? start_time.to_r : launch_time(at, [], default: nil)
          change(:master_gain, :master_gain, time, data: { gain: gain }.compact) { |_t| set_gain(gain, post) }
        end

        private

        def gain_change?(c) = c.subject == :master_gain

        def set_gain(gain, post)
          self.master_gain = gain unless gain.nil?
          self.master_gain_post = post unless post.nil?
        end

        def gain_undo_snapshot(_subject) = GainState.new(gain: @master_gain, post: @master_gain_post)

        def restore_gain_change(_subject, original, time)
          change(:restore, :master_gain, time, data: {}, undoes: original.seq) { |_t|
            was = original.before
            set_gain(was.gain, was.post) if was
          }
        end
      end
    end
  end
end
