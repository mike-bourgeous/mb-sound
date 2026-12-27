module MB
  module Sound
    class Session
      # The keys of the Session's tracks (Hands, one for each track that was
      # ever built with them), aimed by changes: Arrangement::OneSynth
      # decides which MIDI inputs play which track, and #aim_keys lands it.
      module TrackKeys
        # Undo subject of the inputs aimed at track +name+ (:arm, :disarm,
        # and :keys changes).
        KeysSubject = Data.define(:name)
        Undo.subject KeysSubject, snapshot: :keys_undo_snapshot, restore: :restore_keys_change
        Undo.claim :keys_undo_subject, order: 16

        # Change kinds that aim keys.
        KINDS = %i[arm disarm keys].freeze

        # The Hands of track +name+, made when first asked for.
        def hands(name)
          @hands[name] || @hands_lock.synchronize {
            @hands[name] || Hands.new(self, name).tap { |h|
              h.hold_clip(true, nil) if @held_tracks.include?(name)
              @hands = @hands.merge(name => h).freeze
            }
          }
        end

        # The Hands of track +name+ if it has any, else nil.
        def hands?(name) = @hands[name]

        # Aims MIDI inputs +inputs+ (names; nil is the default one) at track
        # +name+ in place of those before, as a change of +kind+ (KINDS)
        # landing at timeline position +time+ (nil: now), on its frame (+anew+:
        # Hands#aim; no earlier than the queued Change +follows+), with the block called there too.  Returns the Change.
        def aim_keys(name, inputs, kind, time, data: {}, anew: false, follows: nil, &landed)
          h = hands(name)
          hubs = inputs.map { |i| midi_in(i) }
          change(kind, name, time, data: data, follows: follows) { |_t|
            h.aim(hubs, @landing_frame || @frame, anew: anew)
            hold_aimed(name)
            landed&.call
          }.tap { |c| c.aims = hubs }
        end

        # True if keys are aimed at the track named +name+ as last landed.
        def keys_on?(name) = !!@hands[name]&.open?

        # The inputs that play track +name+ once the queued changes land, and
        # the time of the last of those that aims its keys (nil for none).
        def aimed_after_queue(name)
          @render_lock.synchronize {
            c = @changes.reverse_each.find { |x| x.subject == name && x.aims }
            [c ? c.aims : @hands[name]&.inputs || Hands::NONE, c&.time]
          }
        end

        # The queued Change of player +name+ that lands last, or nil.
        def last_queued(name) = @render_lock.synchronize { @changes.reverse_each.find { |c| c.subject == name && !c.aims } }

        # The graph (a GraphNodeInput) of the stopped player named +name+, or of
        # one ringing out, or nil.
        def kept_graph(name)
          @mutex.synchronize { (@stopped[name] || ringing_player(name))&.input }
        end

        # The clip sources of #kept_graph's player.
        def kept_sources(name)
          @mutex.synchronize { (@stopped[name] || ringing_player(name))&.timeline_nodes&.grep(MIDI::ClipSource) || [] }
        end

        # True if the player named +name+ (playing, stopped, or waiting to
        # start) plays nothing but silent clips (Hands.rest_for).
        def rests?(name) = !rest_of_nodes(timeline_nodes_of(name)).nil?

        # The silent clip or kit (Hands.rest_for) that is all player +name+ plays
        # of clips once the changes waiting in the queue have landed, or nil:
        # it plays one, or doesn't play.  The clip sources say so themselves,
        # which undo puts back with their player, so nothing else keeps it.
        def rest_after_queue(name)
          @render_lock.synchronize { rest_before(name, nil) if playing_after_queue?(name) }
        end

        # True if the player that #resume would bring back for +name+, stopped,
        # ringing out, or fading, is a synth that waits for keys.
        def rest_kept?(name) = @mutex.synchronize { !(p = @stopped[name] || ringing_player(name) || fading_player(name)).nil? && waits_for_keys?(p) }

        # Lets go of kept synths that wait for keys and whose tracks have no
        # clip, but for the last +count+.
        def forget_rests(count)
          @mutex.synchronize {
            rests = @stopped.select { |_, p| waits_for_keys?(p) }.keys
            rests.first(MB::M.max(rests.length - count, 0)).each { |n| @stopped.delete(n) }
          }
        end

        private

        # (@mutex held, or a player that is no longer in use)
        def waits_for_keys?(p) = !rest_of_nodes(p.timeline_nodes).nil?

        # True if stopped player +p+ is only a synth for the keys: its track has
        # no clip that `resume` could bring back.
        def hidden_rest?(name, p) = waits_for_keys?(p) && @arrangement&.clip_of(name).nil?

        # #rest_after_queue as of queued Change +change+, before it lands (nil:
        # after the last one).  Called with @render_lock held.
        def rest_before(name, change)
          p = @mutex.synchronize { @players.each_value.select { |x| x.name == name && x.current? }.last }
          rest = p && rest_of_nodes(p.timeline_nodes)
          graph = p&.input
          @changes.each do |c|
            next if c.subject != name || c.aims || (change && c.seq >= change.seq)
            case c.kind
            when :stop then rest = graph = nil
            when :swap then rest = c.rest || nil unless c.rest.nil?
            when :restore
              rest = c.rest || nil unless c.rest.nil?
              graph = :unknown unless c.keeps
            when *Changes::START_KINDS
              # (a carrying rebuild is dropped where its graph is gone, and
              # plays on what that one plays, but for a line's own clip)
              next if c.split && graph != :unknown && !c.carries.equal?(graph)
              graph = c.graph || :unknown
              rest = c.starts && rest_of_nodes(c.starts) unless c.split && c.line != :clip
            end
          end
          rest
        end

        # The silent clip that clip sources +nodes+ play, or nil.
        def rest_of_nodes(nodes) = rest_in(nodes) { |n| (n.ring_clip || n.pending_clip || n.clip) if n.is_a?(MIDI::ClipSource) && n.port } || nil

        # The silent clip or kit (Hands.rest_for) that all of +list+ are of, or
        # false: its clips, or what the block gives for each (nil for none).
        # Empty clips beside it don't count: a kit's drums that only the keys
        # play wait on ones of their own, and so do rows it no longer has.
        def rest_in(list)
          rest = nil
          list.each do |x|
            clip = block_given? ? yield(x) : x
            next if clip.nil?
            if Hands.rest?(clip) then rest ||= clip
            elsif !clip.events.empty? then return false
            end
          end
          !rest.nil? && Hands.rest_of(rest)
        end

        def init_track_keys
          @hands = {}.freeze
          @hands_lock = Mutex.new
        end

        # Reads the span's keys for every track (render thread, after its
        # changes landed).
        def follow_keys(frame, count)
          return if @hands.empty?
          rate = output.sample_rate.round
          @hands.each_value { |h| h.follow(frame, count, rate) }
        end

        # A hold or its end landed (Holds): the clips of the tracks held go
        # silent under their keys (one no keys play is muted whole:
        # #hold_strip_rule).
        def hold_hands
          f = @landing_frame || @frame
          @hands.each { |n, h| h.hold_clip(@held_tracks.include?(n), f) }
        end

        # Keys were aimed at track +name+: one that is held is heard now.
        def hold_aimed(name)
          apply_strip(nil) if @held_tracks.include?(name)
        end

        def keys_undo_subject(c)
          return nil unless @hands.key?(c.subject) && (KINDS.include?(c.kind) || c.entry.data[:keys])
          @arrangement&.one_synth? || c.entry.data[:keys] ? KeysSubject.new(c.subject) : nil
        end

        def keys_undo_snapshot(subject) = @hands[subject.name].inputs

        # Aims what was aimed before +original+ at +time+.
        def restore_keys_change(subject, original, time)
          h = @hands[subject.name]
          # (+original+ may not have landed: `undo`, then `redo!` before its bar,
          # or a replay's lines, which run ahead)
          hubs = original.before || @render_lock.synchronize { @changes.reverse_each.find { |x| x.subject == subject.name && x.aims && x.seq < original.seq }&.aims } || h.inputs
          change(:restore, subject.name, time, data: { keys: true }, undoes: original.seq) { |_t|
            h.aim(original.before || hubs, @landing_frame || @frame)
            hold_aimed(subject.name)
          }.tap { |c| c.keeps = true; c.aims = hubs }
        end
      end
    end
  end
end
