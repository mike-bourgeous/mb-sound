module MB
  module Sound
    class Arrangement
      # Build knobs (sound-design-2): a track knob that its patch reads
      # while it builds (GraphNode.build_value: the init voice's sync,
      # Tone#sync's +enabled:+) chooses the graph's structure, so the graph
      # can't follow it.  Turning one rebuilds the tracks that read it at
      # their launch points (`turn :"lead/sync", 1` is a bind-like rebuild:
      # one undo step, journaled, replayed from takes), carrying the
      # running state across where the graphs match (Arrangement::Carry).
      #
      # Only plain values: ramps, follows, gestures, and keyframes of a
      # build knob go through live_error (a structure can't move between
      # two values).  Scenes, snapshots, and MIDI controllers that set a
      # build knob change its value without a rebuild (the next build reads
      # it).
      #
      # A track's effect insert reads them too (`fx :o, ->(s) {
      # s.shape_db(points, mix: knob(:cross)) }`; fx-knob-1): those reads
      # belong to the chain (#note_insert_knob), so they go with the
      # effects, and come back with an undo of `fx`.
      module BuildKnobs
        # Notes that track +track+'s patch read knob +name+ while building.
        def note_build_knob(track, name)
          note_read(track, name)
          @build_knob_lock.synchronize {
            list = (@build_knobs[name] ||= [])
            list << track unless list.include?(track)
          }
        end

        # Notes that effect chain +chain+ of track +track+ read knob +name+
        # while building.  The reads are the chain's own, by its identity (a
        # track's chain is never changed in place), so other effects, or none,
        # don't rebuild for a knob that only these read.
        def note_insert_knob(track, chain, name)
          note_read(track, name)
          @build_knob_lock.synchronize {
            list = (@insert_reads[chain.__id__] ||= [])
            list << name unless list.include?(name)
          }
        end

        # Runs the block (a build of track +track+'s patch on this thread)
        # and returns the build knobs it read (names, in order), with the
        # block's value: [names, value].  So a new instrument's build says
        # which build knobs it reads itself, where #build_knobs_of has what
        # every build of the track read since it began (knobs fixes 3, his
        # second hardware test, cause O: the init voice's `sync` stayed on
        # the panel through every instrument swap).
        def reading_build_knobs(track)
          was = Thread.current[:mb_sound_build_reads]
          r = Thread.current[:mb_sound_build_reads] = [track, []]
          value = yield
          [r[1], value]
        ensure
          Thread.current[:mb_sound_build_reads] = was
        end

        # Forgets that track +track+'s patch read knob +name+ while building
        # (a bind's test build that was refused; LiteralBinding).
        def forget_build_knob(track, name)
          @build_knob_lock.synchronize {
            list = @build_knobs[name] or next
            list.delete(track)
            @build_knobs.delete(name) if list.empty?
          }
        end

        # The tracks whose patches read knob +name+ while building, playing
        # now (or queued to), and the buses (or :master) whose effects do.
        def build_knob_tracks(name)
          list = @build_knob_lock.synchronize { @build_knobs[name].to_a | insert_readers(name) }
          list.select { |t| (@tracks[t]&.patch? && @session.playing_after_queue?(t)) || @session.chain_name?(t) }
        end

        # The names of every build knob (frozen; the terminal UI's poll:
        # takes no render lock).
        def build_knob_names
          @build_knob_lock.synchronize { @build_knobs.keys | @tracks.values.flat_map { |t| insert_reads(t) } }.freeze
        end

        # True if knob +name+ is a build knob of a track (see BuildKnobs).
        def build_knob?(name)
          @build_knob_lock.synchronize { @build_knobs.key?(name) || !insert_readers(name).empty? }
        end

        # The build knobs track +track+'s patch read (names; the inspector
        # turns them a step a key: UI::Inspect).  Takes no render lock.
        def build_knobs_of(track)
          @build_knob_lock.synchronize { @build_knobs.select { |_, list| list.include?(track) }.keys | insert_reads(@tracks[track]) }
        end

        # Turns build knob +k+ to +value+ and rebuilds +tracks+ at +point+
        # (a LaunchPoint; each track's quantization by default), in one
        # Session#command.  The knob lands with the rebuilt graphs.  Returns
        # the journal entries of the rebuilds.
        def turn_build_knob(k, value, tracks, point: LaunchPoint::NONE, fade: nil)
          turn_build_knobs({ k => value }, tracks, point: point, fade: fade)
        end

        # Turns several build knobs at once (+pairs+: { knob => value }) and
        # rebuilds +tracks+ once with all of them (hand-tune-2: a grouped
        # `turn :kick, clip: 0.3, drive: 2`; two rebuilds for one launch
        # point would keep only the first), in one Session#command.
        def turn_build_knobs(pairs, tracks, point: LaunchPoint::NONE, fade: nil)
          entries = []
          label = pairs.map { |k, v| "#{k.name.inspect} #{Param.literal(v) rescue v}" }.join(', ')
          @session.command("turn #{label} (rebuilds #{tracks.join(', ')})") {
            before = undo_state
            first = nil
            pairs.each { |k, v| k.build_value = v }
            begin
              tracks.each do |name|
                tr = @tracks[name]
                next unless tr || @session.chain_name?(name)
                cells = @session.container?(name)
                sound = cells&.sound_state
                c = tr ? rebuild_track(tr, point, fade, carry: true) : @session.rebuild_chain(name, point: point, fade: fade)
                time = c&.time || (tr ? resolve(tr.q || @quant, tr, point) : @session.now)
                first ||= time
                cells&.rebuilt!&.land(@session, time, after: c)
                sound_change(name, sound)
                entries << c
              end
              # (the tracks' copies too, armed monitors and cue copies, while the
              # knobs read their new values: BuildCopies#sync_copies can't
              # tell a knob's turn)
              sync_copies(tracks, force: true)
            ensure
              pairs.each_key { |k| k.build_value = nil }
            end
            pairs.each { |k, v| @session.turn(k.name, v, start_time: first, build: true) }
            @session.note_undo_extra(self, before, undo_state)
          }
          entries.compact.map { |e| @session.journal[e.seq] }
        end

        private

        # Adds knob +name+ to the reads #reading_build_knobs collects for
        # +track+ on this thread.
        def note_read(track, name)
          r = Thread.current[:mb_sound_build_reads]
          r[1] << name if r && r[0] == track && !r[1].include?(name)
        end

        # The knobs the effects of Track +tr+ (or nil) read while building.
        # (@build_knob_lock held)
        def insert_reads(tr) = (tr&.fx && @insert_reads[tr.fx.__id__]) || []

        # The names of the tracks whose effects read knob +name+ while
        # building.  (@build_knob_lock held)
        def insert_readers(name)
          return [] if @insert_reads.empty?
          @tracks.values.select { |t| insert_reads(t).include?(name) }.map(&:name)
        end
      end

      include BuildKnobs
    end
  end
end
