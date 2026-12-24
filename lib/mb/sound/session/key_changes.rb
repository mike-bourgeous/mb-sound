module MB
  module Sound
    class Session
      # The session key (MusicalKey, midi-consol-2): key and mode changes
      # are journaled changes (kind :key, subject :key) landing at launch
      # points like knob turns, undoable, and replayed exactly by takes.
      # The key itself lives in the transport's key map
      # (Sequence::Transport#key_at), so readers in event time (scale
      # transforms at their note-ons) see a change on its exact position.
      module KeyChanges
        # The key before a change, for undo.
        KeyState = Data.define(:key)

        # Undo subject of key and mode changes (subject :key).
        KeySubject = Data.define
        Undo.subject KeySubject, snapshot: :key_snapshot, restore: :restore_key_change, symbol: :key

        # The session key now (a MusicalKey).
        def key
          @transport.key
        end

        # The session key at timeline position +pos+ as planned: the key
        # map's key there, changed by the key and mode changes queued to
        # land by then (a mode given as a param counts once it lands), and
        # by their undos (the key from before the change undone, which may
        # itself still wait, as when a take replays its lines ahead).
        # Generators following the key read it a beat ahead of each cycle
        # (Generative::KeyFollow; gen-ux-1).  Reads the queue without the
        # render lock (a copy; the render thread calls this).
        #
        # +as_of+ is the position the reader decides at, for one deciding
        # ahead: a take's lines run ahead of where they were typed, so a
        # replay leaves out the changes typed after +as_of+ and counts
        # those canceled after it, as live.
        def planned_key_at(pos, as_of: nil)
          as_of &&= [epoch, as_of]
          k = @transport.key_at(pos, as_of: as_of)
          canceled = @replayed_cancels
          return k if @changes.empty? && canceled.empty? # (keyed clips read this at every note-on)
          list = @changes.dup
          if as_of
            after = ->(at) { at && at[0] == as_of[0] && at[1] > as_of[1] }
            list.reject! { |c| after.(c.known_at) }
            back = canceled.filter_map { |c, at| c if after.(at) && !after.(c.known_at) }
            list = (list + back).sort_by { |c| [c.time, c.seq] } unless back.empty?
          end
          befores = nil # (change => the key it finds where it lands)
          list.each do |c|
            next unless c.subject == :key && c.time && c.time <= pos
            (befores ||= {}.compare_by_identity)[c] = k
            if (undone = c.restores)
              k = undone.before&.key || befores[undone] || k
              next
            end
            data = c.entry&.data or next
            k = k.with_root(data[:root]) if data[:root]
            k = k.with_mode(data[:mode]) if data[:mode].is_a?(Symbol)
          end
          k
        end

        # Changes the root (+root+: :ab, 'F#', Ab2, a pitch class) and/or
        # the mode (+mode+: a scale name) of the session key at the launch
        # point (+on:+, +in:+, +at:+; right away by default) or
        # +start_time+.  The other part stays as it is when the change
        # lands.  Returns the Change.
        def change_key(root: nil, mode: nil, at: nil, on: nil, in: nil, start_time: nil)
          raise ArgumentError, 'Give a root, a mode, or both' if root.nil? && mode.nil?
          point = LaunchPoint.of(binding) or return nil
          MusicalKey.parse_root(root) unless root.nil?
          mode = MusicalKey.check_mode(mode) unless mode.nil?

          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)
          data = { root: root.nil? ? nil : MusicalKey.parse_root(root)[1], mode: mode.is_a?(MIDI::Param::Base) ? mode.to_s : mode }.compact
          change(:key, :key, time, data: data) { |t|
            k = @transport.key_at(t)
            k = k.with_root(root) unless root.nil?
            k = k.with_mode(mode) unless mode.nil?
            @transport.key_change(k, at: t, known_at: @landing_change&.known_at)
          }
        end

        # The lock on the Session's MIDI inputs (a MIDI::Lock::Style, see
        # KeyMethods#lock), or nil.
        def input_lock
          @input_lock
        end

        # Sets the lock on the Session's MIDI inputs (live MIDI and the
        # virtual keyboard): a MIDI::Lock::Style, or nil (or an :off style)
        # for none.  Notes held when it changes keep their mapping.
        def input_lock=(style)
          @input_lock = style.nil? || style.off? ? nil : style
        end

        private

        def key_snapshot(_subject)
          # (at the landing position: another key change may have landed
          # earlier in the same buffer)
          KeyState.new(key: @transport.key(@landing_change&.lands&.pos))
        end

        def restore_key_change(_subject, original, time)
          change(:restore, :key, time, data: { key: original.before&.key.to_s }, undoes: original.seq, restores: original) { |t| restore_key(original.before, t) }
        end

        def restore_key(state, time)
          raise 'Nothing to restore for the key' unless state.is_a?(KeyState)
          @transport.key_change(state.key, at: time, known_at: @landing_change&.known_at)
        end

        # Keeps the key changes of +list+ that a replayed take line cancels,
        # with the position where it was typed, while a reader may decide
        # before then (#planned_key_at).  Called with @render_lock held.
        def note_replayed_cancel(list)
          context = Session.context
          return unless context&.forced && context.now && context.perform_session.equal?(self)
          keys = list.select { |c| c.subject == :key }
          return if keys.empty?
          at = [epoch, context.now].freeze
          @replayed_cancels = (@replayed_cancels.select { |_, a| a[0] == at[0] && a[1] > @transport.position } + keys.map { |c| [c, at].freeze }).freeze
        end

        def init_key_changes
          @replayed_cancels = [].freeze
        end
      end
    end
  end
end
