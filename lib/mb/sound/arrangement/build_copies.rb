module MB
  module Sound
    class Arrangement
      # Graphs built from a track's patch and effect insert besides its
      # own player (copies): an armed track's monitor (:"x/live", see
      # Recording) and a cued track's copy (:"x/cue", see Cue).  Each copy
      # remembers the track's build revision it was built from (Track's
      # +build_rev+), and #sync_copies rebuilds every copy whose revision
      # is no longer its track's, so the keyboard and the headphones play
      # what the track will (arm-monitor-fx-1, 2026-12-13: `fx` on an armed
      # track left the maintainer's keyboard on the old effects, and a
      # cued track's copy, and MAIN after its launch, too).
      #
      # One check for every kind of copy: a new kind is a row of KINDS (its
      # player name) and a branch of #rebuild_copy, never a second check.
      module BuildCopies
        # The kinds of copies and their player names for a track name.
        KINDS = {
          monitor: ->(name) { Session::Name.monitor(name) },
          cue: ->(name) { Session::Name.cue(name) },
        }.freeze

        # Notes that the graph the Session will play as +player+ (just
        # added: see Session#graph_after_queue) was built from build
        # revision +rev+.
        def note_copy_build(player, rev)
          built, = @session.graph_after_queue(player)
          return unless built.is_a?(GraphNodeInput)
          @mutex.synchronize {
            @copy_revs[built] = rev
            @copy_players[player] = true
          }
        end

        # Rebuilds each copy of the tracks +names+ (else every track) that
        # was built from another patch or effect insert than its track has
        # now.  Session#command runs this at the end of every command,
        # inside it (the copy's change is part of the command's undo step,
        # so undo puts the old copy back with the old patch or effect), and
        # undo and redo after they are issued; whatever changed the track
        # (`track` again, `fx`, `bind`, undo of any of them) needs no call
        # of its own.  +force+ rebuilds them anyway (a build knob's turn,
        # read while building: BuildKnobs#turn_build_knobs, inside its
        # build values).
        #
        # A new copy plays at once, or right after a change already queued
        # for it (the maintainer, 2026-12-13: monitors switch at once); a
        # cue copy carries its running state (Session::Carry), so its notes
        # play on.  A copy an undo is putting back (its graph is in the
        # undo's snapshot), one given by name (`bg :"lead/live", ...`,
        # `cue :x, graph`: no revision), and one whose build failed for the
        # same revision are left as they are.
        def sync_copies(names = nil, force: false)
          each_copy(names) do |kind, tr, player, rev, failed, time|
            next if !force && (rev == tr.build_rev || failed == tr.build_rev)
            ok = rebuild_copy(kind, tr, time)
            next if ok.nil?
            @mutex.synchronize { ok ? @copy_failed.delete(player) : @copy_failed[player] = tr.build_rev }
          end
          nil
        end

        # Broken invariants between the tracks' copies and their builds
        # (see #sync_copies), as Strings: a copy (once the queued changes
        # land) built from an older patch or effect insert than its track
        # has.  For specs and sweeps.
        def copy_problems
          list = []
          each_copy(nil) do |_kind, tr, player, rev, failed, _time|
            next if rev == tr.build_rev || failed == tr.build_rev
            list << "#{player.inspect} plays build #{rev}, but track #{tr.name.inspect} is at build #{tr.build_rev}"
          end
          list
        end

        private

        # Calls the block with (kind, track, player name, the revision its
        # graph was built from, the revision its rebuild failed at, the
        # time of a change queued for it) for each copy of a patch track
        # (+names+, else all) that plays once the queue lands and has a
        # noted revision.
        # (Only player names a copy was ever noted for are looked at, so a
        # set with nothing armed or cued pays one Hash read per command.)
        def each_copy(names)
          players = @mutex.synchronize {
            next [] if @copy_players.empty?
            @tracks.values.flat_map { |tr|
              next [] unless tr.patch? && (names.nil? || names.include?(tr.name))
              KINDS.filter_map { |kind, of| (player = of.(tr.name)) && @copy_players.key?(player) ? [kind, tr, player] : nil }
            }
          }
          return if players.empty?
          after = @session.graphs_after_queue(players.map(&:last))
          players.each do |kind, tr, player|
            input, time = after[player]
            next unless input.is_a?(GraphNodeInput)
            rev, failed = @mutex.synchronize { [@copy_revs[input], @copy_failed[player]] }
            next if rev.nil?
            yield kind, tr, player, rev, failed, time
          end
        end

        # Builds copy +kind+ of track +tr+ again, now or at +time+: true if
        # it was, false if the build failed (the old copy plays on), nil if
        # there is nothing to rebuild it for (a monitor whose track is
        # disarmed: Recording#sync_arms stops it).
        def rebuild_copy(kind, tr, time)
          case kind
          when :monitor
            arm = arms[tr.name] or return nil
            refresh_monitor(tr, arm, time)
          when :cue
            refresh_cue(tr, time)
          end
        end
      end

      include BuildCopies
    end
  end
end
