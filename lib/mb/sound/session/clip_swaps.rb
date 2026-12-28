module MB
  module Sound
    class Session
      # Changes the clips a player's graph plays without replacing the graph
      # (see #swap), so synths, filters, and effects keep their settings and
      # state (e.g. reverb tails) while the notes change.
      module ClipSwaps
        # Swaps clips in the graph of the player named +name+ when the
        # timeline reaches the launch point (+:on+, +:in+, +:at+; the next
        # bar by default; see #add and LaunchPoint) or +:start_time+, on the exact sample.  Returns the number
        # of clip sources (MIDI::ClipSource, found in the graph like other
        # timeline nodes) that will change.
        #
        # +clips+ is either a Hash from old clips to new clips, or a single new
        # clip to replace the clip that every clip in the graph was made from
        # (e.g. both `bass` and `bass.transpose(12)` come from `bass`).
        # Clips made from a replaced clip with transforms like #transpose,
        # or #legato are rebuilt from the new clip with the same transforms
        # (a Clip#synth reads its clip through one source, so its voices
        # follow the swap like any other clip node).  Drum kits from #grid (or Hashes of clips) may
        # be given as keys and values to swap each row with the same name,
        # or a new Kit alone: each row the player plays (found by the row
        # names its clips had in their kit) plays the new kit's row of that
        # name, and rows the new kit lacks go silent, as when a scene
        # swaps kits (rows only the new kit has need voices the graph
        # doesn't have: a warning, as scenes build the patch again then).
        #
        # Looping clips play in phase with the timeline; launch-aligned
        # loops (Clip#loop with +align: :launch+) start at their beginning on
        # the swap and keep that anchor through later seeks; non-looping
        # clips play from their start and end the graph when they finish.
        #
        # Stopped players (see #remove) can be swapped too; the new clips play
        # when they are resumed.
        #
        # The swap goes through the change queue (see Changes), so a player
        # can have several swaps waiting for different times; each is worked
        # out from the clips playing when it lands.  Errors that are already
        # clear when the swap is made (no such player, no clips, unrelated
        # clips) are raised right away.
        def swap(name, clips, at: nil, on: nil, in: nil, start_time: nil)
          raise IOError, 'Session is closed' if @closed
          point = LaunchPoint.of(binding) or return nil

          # A start waiting in the change queue replaces a stopped player
          # when it lands, and one landing by the swap's time replaces the
          # current player before the swap lands, so the swap goes to that
          # start's clips (as #swap_now finds them on landing).  Whether a
          # player is still current, or stopped, when the command runs
          # depends on when a scheduled block runs it, which depends on the
          # buffer size (fix-bufsize-1107, SessionFuzz seed 394532: a track
          # stopped and relaunched as a one-shot on one frame still had its
          # stopped player kept when the bar-2 block ran at 367 frames, not
          # at 800 (Session#keep_stopped, fixed too), so its swap into the
          # launch queued for bar 2 went to the stopped player and raised at
          # 367, and the track built its patch again: a new Synth, whose
          # unused lanes ran at another pitch)
          stopped, nodes, queued, time = swap_landing(name, point, start_time)
          if queued
            nodes = queued.starts.grep(MIDI::ClipSource)
            raise ArgumentError, "Player #{name.inspect} doesn't play any clips" if nodes.empty?
          end
          planned = planned_swaps(name, nodes, clips, warn: true)
          count = planned.length
          # (what the clip sources' readers need for the new clips is made
          # here, on the calling thread, not where the swap lands: a drum
          # kit's tables for keys its old clip didn't play, Sampler::Reach;
          # a generator clip's first cycles, edge tables, and chase,
          # Sequence::Clip#pregenerate, handing the GVL to the render thread
          # while it works)
          prepare_clips(planned, stopped ? nil : time)
          plan = SwapPlan.of(nodes, planned)

          if !stopped && !keys_on?(name) && clips_over_by?(name, time)
            # (the voices reading an ended one-shot clip have ended, so the
            # swap would land unheard and the player end with its tail;
            # Arrangement tracks build their patch again instead: omnibus15;
            # one its keys play goes on, and hears the new clip)
            raise ClipsOver, "#{name.inspect}'s clip has ended (only its tail is ringing), so a swap would never be heard: start it again with `bg #{name.inspect}, ...`"
          end
          change(:swap, name, time, data: { clip: clip_label(clips) }, rest: rest_in(planned.map(&:last))) { |t|
            swap_now(name, clips, stopped ? nil : t, plan)
          }

          count
        end

        # The swaps #swap planned on its own thread: the clip +sources+ it
        # found, the clips each one played then (ring, pending, current),
        # and the [source, new clip] pairs.  #swap_now lands these very
        # clips (which hold what Sequence::Clip#pregenerate made for them)
        # when the player's sources and their clips are still those;
        # otherwise it works the swaps out again from what plays then.
        SwapPlan = Data.define(:sources, :played, :swaps) do
          def self.of(sources, swaps)
            new(sources: sources.dup.freeze, played: sources.map { |n| [n.ring_clip, n.pending_clip, n.clip].freeze }.freeze, swaps: swaps.freeze)
          end

          # True if clip sources +nodes+ are the planned ones, each still
          # playing the clips it played when planned (allocates nothing).
          def still?(nodes)
            return false unless nodes.length == sources.length
            i = 0
            while i < nodes.length
              n = nodes[i]
              p = played[i]
              return false unless n.equal?(sources[i]) && n.ring_clip.equal?(p[0]) && n.pending_clip.equal?(p[1]) && n.clip.equal?(p[2])
              i += 1
            end
            true
          end
        end

        # Gets clip sources ready, on the calling thread, for the clips
        # they will start playing at timeline position +time+ (whole notes;
        # nil: only their preparers, e.g. a stopped player's swap):
        # +sources+ are [source, clip] pairs, or sources starting with
        # their own clips (a new graph).  A drum kit builds its new keys'
        # tables, a generator clip makes what its first reads need
        # (MIDI::ClipSource#prepare_clip, Sequence::Clip#pregenerate;
        # bg-latency-2), handing the GVL to the render thread meanwhile.
        # Called by #swap, Arrangement#start_track, PlaybackMethods#bg, and
        # for starts re-timed after a late warm-up (#release_warm_hold).
        def prepare_clips(sources, time)
          return if sources.empty?
          ep = epoch
          Internal.yielding_to_render(self) {
            sources.each do |n, c|
              next unless n.is_a?(MIDI::ClipSource)
              n.prepare_clip(c || n.clip, at: time, epoch: ep)
            end
          }
        end

        # Raised by #swap when the player's clips are one-shots that have
        # ended (or will have by the swap's time).
        class ClipsOver < ArgumentError; end

        # True if a swap for player +name+ at launch point +at+ (or
        # +start_time+, as #swap takes them) would land on one-shot clips
        # that have ended by then, so #swap would raise ClipsOver: only
        # the tail of the clip rings (ux-friction-3: the console's swap
        # then starts a track again with the new clip, as bg does for a
        # track that isn't playing; see PlaybackMethods#swap).  False when
        # there is nothing to swap (#swap raises its own error then) or
        # the player is stopped.
        def swap_unheard?(name, at: nil, start_time: nil)
          stopped, _nodes, _queued, time = swap_landing(name, at, start_time)
          !stopped && clips_over_by?(name, time)
        rescue ArgumentError
          false
        end

        # True if the player named +name+ (the current one, else the one a
        # queued change starts) plays clips, and every one of them is a
        # one-shot that has ended or will have ended by timeline position
        # +time+ (whole notes; see MIDI::ClipSource#over_by?), with no swap
        # queued for it: a swap there would never be heard.
        # With +keyed+ false too where none is one that the track's keys would
        # play with (Hands::Port).
        def clips_over_by?(name, time, keyed: false)
          @render_lock.synchronize {
            @mutex.synchronize {
              next false if @changes.any? { |c| c.subject == name && c.kind == :swap }

              # (a start queued to land by +time+ is what plays then; see #swap)
              start = time && queued_start_by(name, time)
              player = start ? nil : @players.values.select { |p| p.name == name && p.current? }.last
              start ||= player ? nil : @changes.select { |c| c.subject == name && c.starts }.last
              next false if start&.kind == :restore # (an undo's player: its clip positions are its own)

              nodes = (player ? player.timeline_nodes : start&.starts || []).grep(MIDI::ClipSource)
              next false if keyed && nodes.none?(&:port)
              !nodes.empty? && nodes.all? { |n|
                # (a player that hasn't rendered yet has read nothing: its
                # clip lies where the player starts)
                if player && (player.heard? || n.clip.clocking) then n.over_by?(time)
                else n.over_from_by?(player ? player.start : start.time, time)
                end
              }
            }
          }
        end

        # True from a jump of the timeline (a seek, its undo, a rewind) until the
        # clips of player +name+ have read where it went: until then they say
        # where they were (#clips_over_by?), so a launch made by the jump, or
        # right after it, can't tell whether they are over.  Never for a player that
        # hasn't rendered yet: it has read nowhere, but not because of a jump.
        def jump_unread?(name)
          @render_lock.synchronize {
            @mutex.synchronize {
              player = @players.values.select { |p| p.name == name && p.current? }.last
              !player.nil? && player.heard? && player.timeline_nodes.any? { |n| n.is_a?(MIDI::ClipSource) && n.jump_unread? }
            }
          }
        end

        # Raises unless +clips+ are old => new pairs of Clips (or Kits, or
        # Hashes of Clips), whoever plays them.
        def check_swap_pairs(clips)
          swap_mapping(clips)
          nil
        end

        private

        # Where a swap for +name+ at launch point +point+ (or +start_time+)
        # lands: [stopped?, the clip sources it swaps, a start queued to
        # land by then (nil if none), its timeline position (nil for a
        # stopped player, whose clips change when it resumes)].  Raises
        # #swap_target's errors (no such player, no clips).
        def swap_landing(name, point, start_time)
          _player, stopped, nodes, queued = @render_lock.synchronize {
            @mutex.synchronize {
              t = swap_target(name)
              q = t[1] ? queued_start_by(name, nil) : nil
              t[1] = false if q
              t << q
            }
          }
          time = stopped ? nil : (start_time ? start_time.to_r : launch_time(point, queued ? queued.starts : nodes))
          queued = @render_lock.synchronize { @mutex.synchronize { queued_start_by(name, time) } } || queued if time
          [stopped, nodes, queued, time]
        end

        # True if #swap_now has something to swap for +name+: a current or
        # stopped player, or a start waiting in the change queue (a capture
        # landing after its track was removed, e.g. in a render's tail, has
        # none).  Called with @render_lock held.
        def swap_target?(name)
          @mutex.synchronize {
            @players.each_value.any? { |p| p.name == name && p.current? } || @stopped.key?(name) ||
              @changes.any? { |c| c.subject == name && c.starts }
          }
        end

        # The last start of a player named +name+ waiting in the change
        # queue to land by timeline position +time+ (any time for nil; a
        # carrying rebuild's split start aside: it takes over the playing
        # graph's clip sources), or nil.  Called with @render_lock and
        # @mutex held.
        def queued_start_by(name, time)
          @changes.select { |c| c.subject == name && c.starts && !c.split && (time.nil? || (c.time && c.time <= time)) }.last
        end

        # Finds the player whose clips #swap changes: the current player
        # named +name+, the stopped one, or the one waiting in the change
        # queue to start.  Returns [player, stopped?, clip sources].  Called
        # with @render_lock and @mutex held.
        def swap_target(name)
          player = @players.values.select { |p| p.name == name && p.current? }.last
          stopped = player.nil? && @stopped.key?(name)
          player ||= @stopped[name]

          if player.nil?
            nodes = @changes.select { |c| c.subject == name && c.starts }.last&.starts&.grep(MIDI::ClipSource)
            if nodes.nil?
              # (the maintainer's take, 2026-11-21: `swap :acid, ...` with no
              # :acid; what plays, the near names, and how to start one)
              names = (@players.values.map(&:name) + @stopped.keys).grep(Symbol).uniq # (not the set's lock: render lock and @mutex held)
              list = names.empty? ? 'nothing is playing' : "playing or stopped: #{names.map(&:inspect).join(', ')}"
              raise ArgumentError, "No background player #{name.inspect} is playing or stopped (#{list})#{GraphIO.suggest(name, names) if name.is_a?(Symbol)}; " \
                "track #{name.inspect}, L.inst.x, clip makes a track, then bg #{name.inspect}"
            end
          else
            nodes = player.timeline_nodes.grep(MIDI::ClipSource)
          end

          raise ArgumentError, "Player #{name.inspect} doesn't play any clips" if nodes.empty?
          [player, stopped, nodes]
        end

        # Returns [node, new clip] pairs for swapping +clips+ into the clip
        # sources +nodes+, raising if none of them change (+strict+ false:
        # returning none instead).
        def planned_swaps(name, nodes, clips, warn: false, strict: true)
          mapping = case clips
                    when Sequence::Clip then auto_swap_mapping(name, nodes, clips)
                    when Sequence::Kit then kit_swap_mapping(name, nodes, clips, warn: warn)
                    else swap_mapping(clips)
                    end

          # A swap waiting to happen can be swapped again, or replaced by a
          # swap of the clip playing now
          swaps = nodes.filter_map { |n|
            # (a ringing-out source swaps the clip it will play again)
            c = n.ring_clip && swapped_clip(n.ring_clip, mapping)
            c ||= n.pending_clip && swapped_clip(n.pending_clip, mapping)
            c ||= swapped_clip(n.clip, mapping) || swapped_for(n, mapping)
            [n, c] if c
          }
          raise ArgumentError, "Player #{name.inspect} doesn't play any of the clips being replaced" if swaps.empty? && strict
          swaps
        end

        # Swaps clips at +time+ (applied by the change queue; nil for a
        # stopped player, whose clips change when it resumes).  Returns the
        # number of clip sources that change.
        def swap_now(name, clips, time, plan = nil)
          # (a later command may have removed the player before the swap
          # landed, e.g. `forget` after a scene's swap was queued: nothing
          # to swap; omnibus13, arm_state_spec's random walk, seed 9509)
          return 0 unless swap_target?(name)

          # Likewise, later commands may have changed what the player plays
          # (a `bg` of other clips, an undo) so that none of the clips this
          # swap replaces play any more, or it plays no clips at all: the
          # swap lands as nothing, never an error on the render thread
          # (arm_state_spec's random walk, seed 44818).  Errors already clear
          # when the swap is made are raised by #swap.
          @mutex.synchronize {
            player = @players.values.select { |p| p.name == name && p.current? }.last || @stopped[name]
            return 0 if player && player.timeline_nodes.grep(MIDI::ClipSource).empty?

            _, _, nodes = swap_target(name)
            # (the clips #swap planned and pregenerated, while nothing
            # changed what the player plays; SwapPlan)
            swaps = plan&.still?(nodes) ? plan.swaps : planned_swaps(name, nodes, clips, strict: false)
            swaps.each { |n, c| n.swap_clip(c, time: time) }
            swaps.length
          }
        end

        # A short description of what #swap swaps in, for the journal.
        def clip_label(clips)
          case clips
          when Hash then "#{clips.length} pair#{clips.length == 1 ? '' : 's'}"
          when Sequence::Clip then clips.to_s[0, 40]
          when Sequence::Kit then "kit (#{clips.rows.keys.join(', ')})"
          else clips.class.name.split('::').last
          end
        end

        # Converts a Hash of old clips to new clips (or Kits from #grid or
        # Hashes of clips, matched by row name) to a Hash compared by
        # identity.
        def swap_mapping(clips)
          raise ArgumentError, "Pass a Clip, a Kit, or a Hash from old clips to new clips (got #{clips.class})" unless clips.is_a?(Hash) && !clips.empty?

          mapping = {}.compare_by_identity
          clips.each do |old, new|
            old = old.rows if old.is_a?(Sequence::Kit)
            new = new.rows if new.is_a?(Sequence::Kit)

            if old.is_a?(Hash) && new.is_a?(Hash)
              (old.keys & new.keys).each do |k|
                mapping[old[k]] = new[k] if old[k].is_a?(Sequence::Clip) && new[k].is_a?(Sequence::Clip)
              end
            elsif old.is_a?(Sequence::Clip) && new.is_a?(Sequence::Clip)
              mapping[old] = new
            else
              raise ArgumentError, "Clips to swap must be Clips (or Kits or Hashes of Clips), got #{old.class} => #{new.class}"
            end
          end

          mapping
        end

        # A mapping for swapping in Kit +kit+ (see #swap): from each played
        # row's clip (the nearest clip in a source's lineage with a kit row
        # name: the row of the kit the player was given, so transforms the
        # patch made after it, like a machine's shuffle, whose kits leave
        # their rows unnamed, are made again from the new row, while kit
        # transforms the user made, Kit#reverse, #halftime, ..., are
        # replaced with the new kit's; parity-1, 2026-10-30: the earliest
        # named clip made a swap after `swap :drums, beat.reverse` reverse
        # the next kit too) to the new kit's row of that name, looped like
        # the played row if it isn't, or a silent loop for rows the new
        # kit lacks.
        def kit_swap_mapping(name, nodes, kit, warn: false)
          mapping = {}.compare_by_identity
          played = []
          nodes.each do |n|
            [n.ring_clip, n.pending_clip, n.clip].compact.each do |c|
              root = c.lineage.find { |x| Sequence::Kit.row_name(x) } or next
              row = Sequence::Kit.row_name(root)
              played << row
              mapping[root] ||= kit.rows.fetch(row) {
                # (a silent row keeps its name, so a later kit brings it back)
                Sequence::Clip.new([], length: 1, loop: true).tap { |q| Sequence::Kit::ROW_NAMES[q] = row }
              }.then { |r| root.looping? && !r.looping? ? r.loop(align: root.align).tap { |q| Sequence::Kit::ROW_NAMES[q] = row } : r }
            end
          end
          raise ArgumentError, no_kit_rows_message(name, nodes) if mapping.empty?

          extra = kit.rows.keys - played.uniq
          if warn && !extra.empty?
            Kernel.warn "swap #{name.inspect}: #{extra.map(&:inspect).join(', ')} #{extra.length == 1 ? 'isn\'t a row' : 'aren\'t rows'} the player plays (no voices for #{extra.length == 1 ? 'it' : 'them'}; bg or launch the kit to build them)"
          end
          mapping
        end

        # Why #kit_swap_mapping found no rows to swap a Kit into for player
        # +name+ playing clip sources +nodes+: what it plays, and how to
        # play the kit there instead (a swap keeps the graph, which was
        # built for the clip it plays: fix-fuzz-1106, SessionFuzz seed
        # 773034, a kit track a flow had switched to a `beats` clip; the
        # message suggested old_kit => new_kit pairs, which find no rows
        # either).
        def no_kit_rows_message(name, nodes)
          playing = nodes.map { |n| n.ring_clip || n.pending_clip || n.clip }.first.to_s
          playing = "#{playing[0, 37]}..." if playing.length > 40
          how = arrangement.tracks[name] ? "`bg #{name.inspect}, kit` builds the track's patch for the kit's rows" : 'bg it again with a kit built for the new rows'
          "Player #{name.inspect} plays a clip (#{playing}), not a grid kit's rows, so a Kit has no rows to swap into: " \
            "#{how} (a swap keeps the graph), or swap in a Clip"
        end

        # Returns a mapping from the clip that every clip source's clip was
        # made from (the nearest common one) to +clip+.
        def auto_swap_mapping(name, nodes, clip)
          lineages = nodes.map { |n| (n.ring_clip || n.pending_clip || n.clip).lineage }
          common = lineages.reduce { |a, b| a.select { |c| b.any? { |x| x.equal?(c) } } }

          if common.empty?
            count = lineages.map(&:last).uniq(&:__id__).length
            raise ArgumentError, "Player #{name.inspect} plays #{count} unrelated clips; pass old => new pairs to choose which to swap"
          end

          { common.first => clip }.compare_by_identity
        end

        # The clip that replaces what source +n+ plays if +mapping+ is for a clip
        # that it stands for (a clip queued for later, and the track's line typed
        # again meanwhile), made as the line makes its own; or nil.
        def swapped_for(n, mapping)
          return nil unless n.stands_for && n.line_root

          n.stands_for.each do |was|
            root = was.lineage.find { |c| mapping.key?(c) } or next
            return swapped_clip(n.clip, { n.line_root => mapping[root] }.compare_by_identity)
          end
          nil
        end

        # Returns the clip that replaces +clip+ given +mapping+, rebuilding
        # it from a replaced clip it was made from, or nil if it isn't being
        # replaced.
        def swapped_clip(clip, mapping)
          lineage = clip.lineage
          idx = lineage.index { |c| mapping.key?(c) }
          return nil if idx.nil?

          lineage[0...idx].reverse.reduce(mapping[lineage[idx]]) do |new, step|
            step.rederive(new)
          rescue => e
            raise ArgumentError, "Could not rebuild #{step} from #{new}: #{e.message}"
          end
        end
      end
    end
  end
end
