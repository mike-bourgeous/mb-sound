require 'digest'

module MB
  module Sound
    class Arrangement
      # One synth per track (the maintainer, 2026-12-22: "On a normal daw the
      # clips and midi input would get interleaved and share a single
      # synth").  A track's graph reads its clip and its keys together
      # (Session::Hands), so `arm`, `disarm`, a wire, and `design` aim MIDI
      # inputs at tracks and build nothing:
      #
      # - What decides who plays what is Keys#keys_of: the arm states, and what
      #   `design` has lent.
      #   #aim_keys lands it as one change per track, undone with its
      #   command.
      # - A track with keys and no clip playing rests: its synth plays a
      #   silent clip (Session::Hands.rest_for).  `stop :x` on such a track
      #   stops the clip and the synth rests; `bg :x` swaps the clip back in.
      # - A one-shot that is over and still rings (its release, a delay, a
      #   reverb's tail) has no synth left to play: parts of its graph have
      #   ended, each kind in its own way.  Keys that come then get a synth of
      #   their own, and it rings out under them (#rings_on?).
      # - A synth the keys have left goes quiet and stops, and stays with the
      #   session like any stopped player, so the next `arm` only resumes it.
      #   One for a track that has no clip is made with the track (#ready).
      #
      # Takes from before this (Take::Replay without `one_synth: true`)
      # replay with the second copy they were played on: an armed track's
      # monitor, :"x/live" (Recording#start_monitor).
      module OneSynth
        # False (MB_ONE_SYNTH=0) goes back to a second copy for the keys.
        ONE_SYNTH = ENV['MB_ONE_SYNTH'] != '0'

        # Synths without a clip that wait, stopped, for the keys (they cost
        # memory and no time).
        READY = 8

        # Whether a track's clip and keys share its synth (see OneSynth).
        # Set it before the set's first track.
        def one_synth=(v)
          @session.one_synth = v
        end

        def one_synth? = @session.one_synth.nil? ? ONE_SYNTH : @session.one_synth

        # Whether a key on a one-voice sound keeps its clip out until it is up
        # (true), or the last note wins, clip's or key's (false; from the
        # track's next build).
        def hands_win=(v)
          @session.hands_win = v
        end

        def hands_win? = @session.hands_win != false

        # The settings a replay changes for its take ([#one_synth?,
        # #hands_win?]), and puts back here: tracks a take from before one
        # synth left armed go over to theirs.
        def keys_design = [one_synth?, hands_win?]

        def keys_design=((one, hands))
          self.hands_win = hands
          return if one == one_synth?
          left = arms.reject { |_, a| a.wired? }
          disarm(*arms.keys) unless arms.empty?
          self.one_synth = one
          left.each { |n, a| arm(n, monitor: a.monitor, input: a.input) }
        end

        # Whether a track made without a clip gets its synth at once also while
        # something sounds (true), or only in silence (false).  On a 2019 laptop
        # at :low, building it cost 1-2 dropouts there (and its first `arm`
        # none), and left to that `arm`, 3 then.
        attr_writer :build_ahead

        # True while track +name+'s synth plays for its keys alone: no clip,
        # one that was stopped, or a one-shot that is over (by timeline position
        # +time+; nil: now).
        def resting?(name, time = nil)
          return false unless one_synth? && @session.playing_after_queue?(name)
          return true if @session.rest_after_queue(name)
          @session.keys_on?(name) && @session.clips_over_by?(name, time)
        end

        # The silent clip that resting track +name+, whose clip is +clip+, is
        # rebuilt for (Arrangement#rebuild_track).
        def silent_clip(name, clip)
          @session.rest_after_queue(name) || Session::Hands.rest_for(clip)
        end

        # The silent clip to check instrument +entry+ of resting track +name+
        # with, so that the check's build is the rebuild's (#check_silent);
        # nil to check with +source+, the clip it plays later: what isn't a
        # shipped instrument may read anything of that one, and a kit's rows
        # and a melody aren't built alike.
        def silent_source(name, source, entry)
          return nil unless keepable?(entry, nil)
          rest = silent_clip(name, source)
          rest.is_a?(Sequence::Kit) == source.is_a?(Sequence::Kit) ? rest : nil
        end

        # PatchCheck#carry_check's answer for resting track +name+, whose
        # silent clip is +rest+: the rebuild builds for the clip the playing
        # build was made for, which a swap may have silenced since.
        def silent_carry(name, rest)
          seeds = @mutex.synchronize { @build_rngs[name] } or return nil
          built = @session.built_clip(name) || rest
          built.is_a?(Sequence::Kit) == rest.is_a?(Sequence::Kit) ? [built, seeds] : nil
        end

        # Checks a library instrument for resting track +name+ by the build
        # its rebuild takes, the one for silent clip +rest+ (PatchCheck#
        # check_build, whose +options+ these are).  Drums may refuse a clip
        # (nothing in it plays one of them), so they are built for +source+,
        # the clip to come, too.  Built for that alone, the check's build was
        # thrown away, and `track :x, seq(R).loop, :init` over an armed track
        # built its eight voices twice: 355,000 objects on the line's thread,
        # 190,000 so (second-line-1).
        def check_silent(name, patch, rest, source, fx: nil, hint: nil, carry: nil)
          return nil unless check_build(name, patch, rest, fx: fx, hint: hint, carry: carry)
          return true if source.equal?(rest) || !checked_drums?
          check_patch(name, patch, source, fx: fx, hint: hint)
        end

        # True if the check's build has drums in it.
        def checked_drums?
          graph = checked_build.graph
          outputs = graph.respond_to?(:outputs) ? graph.outputs : Array(graph)
          GraphNode.graphs(outputs.grep(GraphNode)).any? { |n| n.respond_to?(:plays_clip?) }
        end

        # True if track +name+ plays a one-shot that is over by +time+ (nil:
        # now) and only rings, with no keys on it: `arm` was silent there
        # wherever the clip's end had ended a drum, a voice, or the synth
        # before an effect (KN4, arm-ringing-1).
        def rings_on?(name, time = nil)
          return false unless one_synth? && @session.playing_after_queue?(name) && !@session.keys_on?(name)
          return false if @session.rest_after_queue(name)
          @session.clips_over_by?(name, time, keyed: true)
        end

        # True if track +name+ plays its clip (or graph), not only its keys.
        def clip_playing?(name) = @session.playing_after_queue?(name) && !resting?(name)

        # Runs the block, a build of track +name+'s graph for +clip+, with its
        # keys (Session::Hands#build; +cue+: its copy on CUE).
        def with_keys(name, clip, session = @session, cue: false, &block)
          return yield unless one_synth?
          aimed = !keys_of(name).empty?
          session.hands(name).build(clip, cue: cue, aimed: aimed, &block).tap { |graph| prepare_keys(session.timeline_nodes_in(graph)) if aimed }
        end

        # Stops the clip of track +name+, whose keys play on, at +time+ (nil:
        # now).  Returns :rested; nil when the synth can't play on without
        # it (the caller stops the player).
        def rest_clip(name, time)
          tr = tracks[name]
          return nil unless one_synth? && tr&.patch? && @session.playing_after_queue?(name) && !keys_of(name).empty? && @session.hands?(name)&.ports?
          return :rested if resting?(name) || changed_nothing?
          @session.swap(name, { tr.clip => Session::Hands.rest_for(tr.clip) }, start_time: early(tr, time || @session.now))
          :rested
        rescue ArgumentError
          nil # (nothing there plays the clip in a way swap finds)
        end

        # True where a take's line replays that landed nothing more as it was
        # played: a clip that a track wrongly counted as resting or playing,
        # before 2026-12-26, was neither stopped nor started.
        def changed_nothing? = (forced = Session.context&.forced) ? forced.first.nil? : false

        # The clip of track +name+, or nil.
        def clip_of(name) = @mutex.synchronize { @tracks[name]&.clip }

        # Runs the block, which resumes track +name+, and has it play its clip:
        # the synth kept for it, stopped or still ringing out, may be one that
        # rested for the keys.  Returns the block's value, or nil where that is
        # all there is to resume: the track has no clip.
        def wake_kept(name, time = nil)
          tr = tracks[name]
          return yield unless one_synth? && tr && !@session.playing_after_queue?(name) && @session.rest_kept?(name)
          return nil if tr.clip.nil?
          swap = { Session::Hands.rest_for(tr.clip) => tr.clip }
          ringing = @session.ringing?(name) || @session.fading_out?(name)
          @session.swap(name, swap) unless ringing
          r = yield
          if ringing && r
            c = @session.last_queued(name)
            @session.swap(name, swap, start_time: time || (c&.kind == :resume ? c.time : nil) || @session.now)
          end
          r
        end

        # Gets a synth ready for the keys of track +tr+, which has no clip and
        # doesn't play, so its first `arm` builds nothing: once the render thread
        # runs, and while nothing sounds that the build could interrupt
        # (#build_ahead=).  What plays is the same without.
        def ready(tr)
          return unless build_ahead? && tr.patch? && tr.clip.nil? && !@session.playing_after_queue?(tr.name)
          return if @build_for&.first == tr.name || kept_synth?(tr) # (#building_for: its clip comes next)
          graph, rest = rest_build(tr, checked: true)
          return if graph.nil?
          return unless @session.hands(tr.name).ports?
          Internal.yielding_to_render(@session) { @session.add(graph, name: tr.name, description: rest_text(tr), warm: rest_warm(tr), clip: rest, container: @session.container?(tr.name)&.take_in!, keep: true) }
          note_kept_build(tr)
          @session.forget_rests(READY)
        rescue StandardError, ScriptError
          nil # (`arm` says why)
        end

        private

        def build_ahead?
          # (not for a set's tracks, made by the dozen: a set of 18 took twice as
          # long to load and to warm up, and only READY of them were kept)
          return false if !one_synth? || !@session.running? || TrackKnobs.loading?
          @build_ahead || (@session.held_notes.empty? && @session.sounding_names.all? { |n| resting?(n) })
        end

        def init_one_synth
          @build_ahead = false
        end

        # Arms +tr+ (Recording#arm_now) on its one synth.
        def arm_keys(tr, monitor:, input:, wire:, time:, arm_time:)
          prior = arms[tr.name]
          input = Session::Name.wire(tr.name) if wire
          want = monitor && tr.patch?
          # (`design` has the keyboard: it gets here at `design off`)
          away = !wire && lent_keys.key?(input) && lent_keys[input] != tr.name
          rings = want && !away && rings_on?(tr.name, arm_time)
          starts = rings || (want && !away && !@session.playing_after_queue?(tr.name))
          anew = starts && !@session.ringing?(tr.name)
          problem = starts ? start_rest(tr, rings ? arm_time : nil) : nil
          if problem.nil? && want && !away && !@session.hands?(tr.name)&.ports?
            problem = "its patch plays nothing of its clip's own notes"
            notice_patch_problem("Track #{tr.name.inspect} can't play the keys (#{problem}); recording still works")
          end
          prepare_keys(@session.timeline_nodes_of(tr.name)) if want && !away && problem.nil?
          arm_event(tr.name, want && problem.nil? ? :arm : :arm_silent, input: input, monitor: monitor, wire: wire, problem: problem)
          c = aim(tr.name, :arm, arm_time, { input: input, wire: wire&.text }.compact, anew: anew)
          wc = if wire then @session.wire_midi(input, wire.stream, time, data: { track: tr.name, stream: wire.text })
               elsif prior&.wired? then @session.wire_midi(prior.input, nil, time, data: { track: tr.name })
               end
          leave_rest(tr.name, arm_time)
          [c, wc]
        end

        # Gets clip sources +nodes+ ready for any key, here rather than where
        # the first one lands.
        def prepare_keys(nodes)
          Internal.yielding_to_render(@session) { nodes.each { |n| n.prepare_keys if n.is_a?(MIDI::ClipSource) } }
        end

        # Disarms track +name+ (Recording#disarm_now).
        def disarm_keys(name, time)
          arm = arms[name]
          wc = arm&.wired? ? @session.wire_midi(arm.input, nil, time, data: { track: name }) : nil
          arm_event(name, :disarm)
          c = aim(name, :disarm, time)
          leave_rest(name, time)
          [c, wc]
        end

        # Aims the inputs of #keys_of at track +name+ at +time+.
        def aim(name, kind, time, data = {}, anew: false, follows: nil, &landed)
          @session.aim_keys(name, keys_of(name), kind, time, data: data, anew: anew, follows: follows, &landed)
        end

        # Lets the synth of track +name+ go once no keys play it and no clip
        # does: it rings out, keys still down on it included, and is kept (see the module's comment).
        def leave_rest(name, time)
          return unless keys_of(name).empty? && resting?(name)
          # (not before what still waits for its launch point: a stop of its
          # clip, an undo, its start)
          c = @session.last_queued(name)
          time = MB::M.max(time, c.time) if c&.time
          @session.remove(name, ring: true, keys: true, time: time)
          @session.forget_rests(READY)
        end

        # Starts track +tr+'s synth, not playing, on a silent clip now (or at
        # +time+): the
        # one kept since it last played where that is the track's still, else
        # a new one.  A one-shot that is over rings out under it (#rings_on?).
        # Returns why it can't, or nil.
        def start_rest(tr, time = nil)
          name = tr.name
          time ||= @session.now
          rest = Session::Hands.rest_for(tr.clip)
          rings = @session.playing_after_queue?(name)
          if !rings && kept_synth?(tr)
            @session.resume(name, start_time: time, fade: 0)
            @session.swap(name, { tr.clip => rest }, start_time: time) if tr.clip && !@session.rests?(name)
          else
            graph, = rest_build(tr)
            @session.add(graph, name: name, start_time: time, fade: 0, spill: rings && :release, description: rest_text(tr), warm: rest_warm(tr), clip: rest, container: @session.container?(name)&.take_in!)
            note_copy_build(name, tr.build_rev)
          end
          nil
        rescue StandardError, ScriptError => e
          where = patch_line(tr.patch, e)
          first = e.message.to_s.lines.first.to_s.strip
          first = "#{first[0, 117]}..." if first.length > 120
          notice_patch_problem("Track #{name.inspect} can't play the keys (#{e.class}: #{first}#{where ? " at #{where}" : ''}); recording still works")
          "#{e.class}: #{first}"
        end

        # False if the graph kept of track +tr+ (stopped or ringing out) is of
        # another line, or has another effect: typed since.
        def kept_build?(tr)
          rev = @mutex.synchronize { @copy_revs[@session.kept_graph(tr.name)] }
          rev.nil? || rev == tr.build_rev
        end

        # True if a synth of track +tr+ as it is now is kept, stopped or
        # ringing out, that can play the keys again.
        def kept_synth?(tr)
          input = @session.kept_graph(tr.name) or return false
          return false unless @mutex.synchronize { @copy_revs[input] } == tr.build_rev
          sources = @session.kept_sources(tr.name)
          own = tr.clip.is_a?(Sequence::Kit) ? tr.clip.rows.values : [tr.clip]
          sources.any?(&:port) && sources.all? { |s|
            c = s.ring_clip || s.pending_clip || s.clip
            # (one an undo took off the track can't be told to rest)
            c.looping? && (s.port.nil? || Session::Hands.rest?(c) || c.lineage.any? { |x| own.any? { |o| o.equal?(x) } })
          }
        end

        # Track +tr+'s graph for a silent clip, and that clip.  Its seeds are
        # its own, by the root seed and its name, so arming a track never
        # changes what the set draws after it.
        # +checked+: only the build #check_rest made (nil, nil without one).
        def rest_build(tr, checked: false)
          rest = Session::Hands.rest_for(tr.clip)
          if checked
            seeds, graph = take_checked_rest(tr, rest)
            return nil if graph.nil?
          else
            seeds = rest_seeds(tr.name)
            graph = Internal.yielding_to_render(@session) { landing_builds(tr.name, nil) { Arrangement.from_seeds(seeds) { with_keys(tr.name, rest) { build_in_ring(tr, rest) } } } }
          end
          @mutex.synchronize { @build_rngs[tr.name] = seeds; (@built ||= {})[tr.name] = graph }
          set_ahead(tr, graph)
          [graph, rest]
        end

        # The seeds of track +name+'s synth without a clip: by the root seed
        # and the name.
        def rest_seeds(name)
          seed = Digest::SHA256.digest("#{Internal.root_seed} #{name}").unpack1('Q>') >> 2
          [Random.new(seed), Internal.root_seed]
        end

        # Builds +patch+ (through effect insert +fx+) for new track +name+
        # without a clip as #ready will play it, so the check of its
        # definition is that build and nothing is built twice.  Returns true if
        # it built, nil where nothing is made ready or it can't play a silent
        # clip (PatchCheck#check_patch checks it then, and says why).
        def check_rest(name, patch, fx)
          return nil unless build_ahead?
          rest = Session::Hands.rest_for(nil)
          seeds = rest_seeds(name)
          start = [seeds[0].dup, seeds[1]] # (the build draws from the first)
          knobs = build_values(name)
          graph = Internal.yielding_to_render(@session) {
            Session.with_context(session: @session) {
              Arrangement.from_seeds(start) {
                GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { apply_checked(fx, with_keys(name, rest) { patch.call(rest) }, [], name) }
              }
            }
          }
          return nil if wide_error(name, graph, fx, nil)
          @session.container?(name)&.insert_built!(graph) unless fx.nil? || fx.empty?
          self.checked_build = PatchCheck::CheckedBuild.new(patch: patch, source: rest, fx: fx, start: seeds, graph: graph, after: nil, after_seed: nil, knobs: knobs)
          true
        rescue StandardError, ScriptError
          nil
        end

        # The seeds and graph #check_rest built for track +tr+ and silent clip
        # +rest+, taken, or nil.
        def take_checked_rest(tr, rest)
          cb = checked_build
          return nil unless cb && cb.after.nil? && cb.source.equal?(rest) && cb.patch.equal?(tr.patch) && (cb.fx || []) == (tr.fx || []) && !build_turn_waits?(tr.name)
          self.checked_build = nil
          return nil unless still_at?(cb.knobs) # (a turn landed as it built)
          [cb.start, cb.graph]
        end

        def build_in_ring(tr, clip)
          GraphNode::Mixer.with_ring(@session.ring || GraphNode::Mixer.ring_mode) { tr.build(clip) }
        end

        def rest_text(tr) = "#{tr.name}: waits for the keys"

        # What warms a resting synth's code (Session::Warming): a copy in the
        # sandbox playing the notes of Recording.monitor_warm_clip as keys, so
        # the first key finds its voices compiled.
        def rest_warm(tr)
          -> {
            box = Session.current
            box.midi_in.add_source(Recording.monitor_warm_clip.stream)
            rest = Session::Hands.rest_for(tr.clip)
            with_keys(tr.name, rest, box) { build_in_ring(tr, rest) }.tap { box.aim_keys(tr.name, [nil], :keys, nil) }
          }
        end

        # Notes that the graph kept for track +tr+ (Session#kept_graph) is of
        # its build now.
        def note_kept_build(tr)
          input = @session.kept_graph(tr.name) or return
          @mutex.synchronize { @copy_revs[input] = tr.build_rev }
        end

        # Track +tr+, resting, plays +value+ (or its own clip) from +time+: the
        # clip swapped in where its synth can play it, else its patch built
        # for it.
        def wake(tr, value, musical, fade)
          return nil if changed_nothing?
          rest = @session.rest_after_queue(tr.name)
          rest ||= tr.clip if @session.keys_on?(tr.name) # (a one-shot that is over: the keys down play on)
          new_rows = value.is_a?(Sequence::Kit) ? !rest.is_a?(Sequence::Kit) || new_rows?(rest, value) : rest.is_a?(Sequence::Kit)
          return start_track(tr, value, musical, fade) if rest.nil? || new_rows || !swappable?(tr, value)
          @session.swap(tr.name, { rest => silence_dropped_rows(rest, value) }, start_time: early(tr, musical))
          @session.describe_player(tr.name, "#{tr.name}: #{name_of(value)}")
          @mutex.synchronize { tr.clip = value }
          last_change(tr.name)
        rescue ArgumentError
          start_track(tr, value, musical, fade)
        end

        # Brings the arm states in line with the players (#sync_arms): the
        # keys play an armed track while its synth is there.
        def sync_keys
          keys_without_track unless lent_keys.empty?
          arms.each do |name, arm|
            next if keys_away?(name, arm)
            next unless arm.monitor && tracks[name]&.patch? && (arm.problem.nil? || !arm.monitoring?)
            playing = @session.playing_after_queue?(name) && @session.hands?(name)&.ports?
            if arm.monitoring? && !playing then arm_event(name, :monitor_lost)
            elsif !arm.monitoring? && playing then arm_event(name, :monitor_found)
            end
          end
          # (an undo waiting for its bar that a later line canceled: the keys go
          # where the arm states say, outside the undo steps)
          Session.with_context_fields(command: nil) {
            tracks.each_key { |name|
              have, time = @session.aimed_after_queue(name)
              aim(name, :keys, time || @session.now) if have != keys_of(name).map { |i| @session.midi_in(i) }
            }
          }
          nil
        end

        # Broken invariants (#arm_problems): a track whose keys as landed
        # aren't those its arm state asks for, one that is :monitoring without
        # a synth, one that rests with no keys.
        def key_problems
          list = arms.filter_map { |name, arm|
            next if keys_away?(name, arm)
            playing = !!(@session.playing_after_queue?(name) && @session.hands?(name)&.ports?)
            "#{name.inspect} is #{arm.state} but its synth is #{playing ? '' : 'not '}there" if arm.monitor && arm.monitoring? != playing
          }
          tracks.each_key do |name|
            want = keys_of(name).map { |i| @session.midi_in(i) }
            have, = @session.aimed_after_queue(name)
            list << "#{name.inspect} hears #{have.map(&:to_s)}, but its keys are #{want.map(&:to_s)}" if want != have
            list << "#{name.inspect} rests with no keys" if want.empty? && resting?(name)
          end
          list
        end
      end

      include OneSynth
    end
  end
end
