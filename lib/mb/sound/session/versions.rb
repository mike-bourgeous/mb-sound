module MB
  module Sound
    class Session
      # Before and after (live knobs M12): COMPARE between a sound as its line
      # was typed last, or its effects were put on or taken off, and as it was
      # before that.
      #
      #     track(:lead, line) { |c| c.synth { |v| v.hz.saw.lp4(900) * v.amp_env } }
      #     track(:lead) { |c| c.synth { |v| v.hz.saw.diode(2500) * v.amp_env } }
      #     compare :lead, :before    # the lp4, in the same place of the clip
      #     compare :lead, :before    # the diode again
      #
      # Both versions are kept already: the undo step of the line has the track
      # as it was before it, its sound, and its graph (Undo).  So a flip is the
      # undo of that step, now, for this sound alone, whatever was done since:
      # to other tracks, or a turn of this one, which `undo` would take back
      # first.
      #
      # The undo list says which one is heard, and nothing else does:
      #
      # - Going to the version before is a step of its own (Step#flip), so what
      #   plays, `ruby`, `save`, and the next line are about the version heard,
      #   and `undo` brings the other one back.  Keeping it takes no command.
      # - Going back takes that step off the list again, where only turns of this
      #   sound were made since.  Else (a line for another track noted the whole
      #   set with this version in it) it is another step.
      #
      # Turns made on each stay with it.  A new instrument is a sound with knobs
      # of its own (Sounds).  A block typed again, or an effect, changes the sound
      # there is, and the two share its knobs, so the turns made on one version
      # are undone with it and come back with it (#version_step).
      #
      # A fader between the two would need both graphs in the mix; the two states
      # a step holds (Undo::PlayerState#player) are what it would read.
      module Versions
        # What a flip step (Undo::Step#flip) is about: the sound's +name+, the
        # +side+ heard once it landed (:before or :after), and in words what
        # each side has that the other hasn't (+before+, +after+; Strings from
        # what `ruby` prints).
        #
        # +texts+ are the whole texts of the two and +mark+ the undo list's last
        # step as they were printed: where nothing was done since, the next flip
        # needs no new one of the version it leaves, and is heard at once.
        # +louder+ is by how many dB the one before is louder (nil: not known
        # yet), and +match+ true while the two play as loud as each other.
        Flip = Data.define(:name, :side, :before, :after, :texts, :mark, :louder, :match) do
          def to_s = "#{side.to_s.upcase} is heard: #{here} (#{side == :before ? 'after' : 'before'}: #{there})"
          def here = side == :before ? before : after
          def there = side == :before ? after : before

          # What is known of their loudness, as words.
          def loudness
            return 'which is louder shows once each has played a second' if louder.nil?
            return 'as loud as each other' if louder.abs < 0.05
            "#{louder > 0 ? 'before' : 'after'} is #{louder.abs.round(1)} dB louder#{match ? ', turned down to match' : '; match: true turns it down while you compare'}"
          end
        end

        # A version that was left by taking its step off the undo list: +base+ is
        # this sound's newest step without it, +step+ the one whose undo brings it
        # back, its turns with it, +flip+ what is heard since, and +turns+ the
        # steps of those turns.
        Left = Data.define(:base, :step, :flip, :turns)

        # The undo participant of a flip: track +name+ of the Set, and no other
        # (Arrangement#undo_state holds them all).
        TrackBack = Data.define(:arrangement, :name) do
          def restore_undo_state(track) = arrangement.put_back_tracks({ name => track })
        end

        # What is heard of one version of a sound, for its loudness: the last
        # SECONDS of its graph's output, before the strip.  The render thread
        # copies (#hear), who asks measures (#lufs).
        class Ear
          SECONDS = 6

          def initialize(channels, sample_rate)
            @rate = sample_rate
            @length = SECONDS * sample_rate.round
            @rings = Array.new(channels) { Numo::SFloat.zeros(@length) }
            @heard = 0
          end

          def hear(data, frames)
            at = @heard % @length
            first = MB::M.min(frames, @length - at)
            c = -1
            while (c += 1) < @rings.length
              d = data[c % data.length]
              return unless d.is_a?(Numo::SFloat) && d.length >= frames && frames <= @length
              Kernels.copy_range(@rings[c], at, d, 0, first)
              Kernels.copy_range(@rings[c], 0, d, first, frames - first) if first < frames
            end
            @heard += frames
          end

          # The integrated loudness of what was heard (LUFS), or nil: not a second
          # yet, or silence.
          def lufs
            n = @heard
            return nil if n < @rate
            at = n % @length
            all = @rings.map { |r| n < @length ? r[0...n].dup : at == 0 ? r.dup : r[at..].concatenate(r[0...at]) }
            v = Loudness::Analyzer.new(channels: all.length, sample_rate: @rate, true_peak: false).process(all).result.lufs
            v if v.finite?
          end
        end

        # What is known of the loudness of +name+'s versions: +lufs+ ({ side =>
        # LUFS }), the Ear that listens to the one heard, and +match+.
        Loud = Struct.new(:lufs, :ear, :match)

        # The most a version is turned down to match the other (dB).
        MATCH_RANGE = 40.0

        # Flips sound +name+ between the version before its last line and the one
        # after.  +match+ true plays them as loud as each other from here on, the
        # louder one turned down (false: as they are; nil: as before).  Returns a
        # line saying which one is heard and what differs, or why there is
        # nothing to flip.
        def compare_versions(name, match: nil)
          name = version_name(name)
          no = "compare #{name.inspect}, :before: nothing to compare"
          base = newest_version_step(name) or return "#{no} (its line wasn't typed again, nor its effects changed)"
          wait = queued(name).find { |e| Changes::START_KINDS.include?(e.kind) }
          return "#{no} yet (#{wait})" if wait

          step = version_step(name, base)
          heard = playing_after_queue?(name)
          graph = version_graph?(step, name)
          return "#{no} (its line is heard from its next start)" if heard && !graph && !@arrangement&.tracks&.[](name)&.patch?

          # (the edits first, where COMPARE has them aside: what is left is as it was made)
          container?(name)&.then { |c| end_comparing(c, c.knobs) }
          side = base.flip&.side == :before ? :after : :before
          shown = version_flip(name)
          mark = undo_steps.last
          was = shown && mark.equal?(shown.mark) ? shown.texts[shown.side] : version_text(name)
          # (measured before the switch only where it needs it: it takes a while)
          measured = version_loudness(name, side, shown, match) if match || (match.nil? && @version_loud[name]&.match)
          shares = version_shares?(base, name)
          # (the notes that sound go on where they can: #goes_on?)
          build = heard && (!graph || shares && goes_on?(step, name))
          step.changes.reject! { |c| player_change_of?(c, name) } if build || !heard
          trim_version(name, side, step, measured)
          # (all it changes is one step of its own, also in a scheduled block)
          group = Undo::CommandGroup.new(self)
          back = Session.with_context_fields(command: group) {
            revert_changes(step, 'undo', nil, now).tap {
              @arrangement.rebuild_version(name, carry: shares) if build
              @arrangement&.sync_copies
            }
          }
          back.changes = group.changes
          back.extras += group.extras
          louder, match = measured || version_loudness(name, side, shown, match)
          is = version_text(name)
          mine, other = Versions.differences(is, was)
          sides = ->(a, b) { side == :before ? { before: a, after: b } : { before: b, after: a } }
          keep_flip(name, base, back) { |last| Flip.new(name: name, side: side, **sides.(mine, other), texts: sides.(is, was), mark: last, louder: louder, match: match) }
          @arrangement&.sync_arms
          @arrangement&.restart_lent
          flip = version_flip(name) or return "compare #{name.inspect}, :before: #{side.to_s.upcase} is heard"
          "compare #{name.inspect}: #{flip}; #{heard ? flip.loudness : 'from its next start'}"
        end

        # True if +name+ is a sound whose line was typed again, or its effects
        # changed: there is a version before.
        def versions?(name) = Name[name].plain? && !newest_version_step(name).nil?

        # The Flip of sound +name+ while two versions of it are compared (which
        # one is heard, and what differs), or nil.
        def version_flip(name)
          base = newest_version_step(name) or return nil
          return base.flip if base.flip
          left = @versions_left[name]
          left.flip if left && left.base.equal?(base)
        end

        # #version_flip as the undo list was last changed, for a screen, which
        # asks as it draws (no lock, no walk).
        def version_shown(name) = @version_shown[name]

        # What a save of +names+ (every track without) says while the version
        # before is heard, a line, or nil: it has what plays.
        def version_saved(names = nil)
          heard = @version_shown.select { |n, f| f.side == :before && (names.nil? || names.include?(n)) }
          return nil if heard.empty?
          "It has what you hear of #{heard.keys.map(&:inspect).join(' and ')}: the version before the last line (compare #{heard.keys[0].inspect}, :before plays the one after)#{', not as turned down to match' if heard.any? { |n, _| @version_trims.key?(n) }}"
        end

        # What texts +a+ and +b+ (as `ruby` prints them) have that the other
        # hasn't, each in one line: of the lines that differ, the words from the
        # first that does to the last, a number with the call it is in.
        def self.differences(a, b)
          a, b = a.lines.map(&:strip), b.lines.map(&:strip)
          a, b = a - b, b - a
          pairs = a.length == b.length ? a.zip(b).map { |x, y| differing(x, y) } : [differing(a.join('; '), b.join('; '))]
          pairs = [['', '']] if pairs.empty?
          pairs.transpose.map { |l|
            text = l.reject(&:empty?).join('; ')
            text.empty? ? 'nothing more' : text.length > MAX_TEXT ? "#{text[0, MAX_TEXT - 3]}..." : text
          }
        end

        # (see .differences: of one line each)
        def self.differing(a, b)
          return [a, b] if [a, b].any? { |l| l.start_with?('turn ', 'wire ') }
          a, b = [a, b].map { |l| l.scan(/\.?[[:alpha:]_]\w*[?!]?|\d[\d_.]*|\s+|[^\w\s]/) }
          from = a.zip(b).take_while { |x, y| x == y }.length
          rest = [a.length, b.length].min - from
          to = a.reverse.zip(b.reverse).take(rest).take_while { |x, y| x == y }.length
          part = -> { [a, b].map { |l| l[from...(l.length - to)] } }
          to -= 1 while to > 0 && part.().any? { |l| l.count('(') > l.count(')') || l.count('{') > l.count('}') }
          from -= 1 while from > 0 && part.().any? { |l| l.count('(') < l.count(')') || l.count('{') < l.count('}') }
          if part.().all? { |l| l.empty? || l[0].match?(/\A\d/) } && (open = opening(a[0...from]))
            from = open
            to -= 1 while to > 0 && part.().any? { |l| l.count('(') > l.count(')') }
          end
          part.().map { |l| l.join.gsub(/\A[\s,.]+|[\s,]+\z/, '') }
        end

        # Where the call that +tokens+ end inside begins (its name), or nil.
        def self.opening(tokens)
          depth = 0
          (tokens.length - 1).downto(1) { |i|
            depth += { ')' => 1, '(' => -1 }.fetch(tokens[i], 0)
            return i - 1 if depth < 0
          }
          nil
        end
        private_class_method :differing, :opening

        # The most characters of what differs that are shown.
        MAX_TEXT = 70

        private

        def init_versions
          @versions_left = {} # ({ name => Left })
          @version_loud = {} # ({ name => Loud })
          @version_shown = {}.freeze # ({ name => Flip }; replaced, never changed)
          @version_ears = nil # ({ graph input => Ear }, by identity; replaced, never changed; nil for none)
          @version_trims = {} # ({ name => Trim })
        end

        # Drops what is kept of comparisons that are over (their undo steps went, or
        # the sound got another line).  Called as the undo list changes.
        def prune_versions
          return if @version_loud.empty?
          @versions_left.delete_if { |_, l| undo_steps.none? { |st| st.equal?(l.base) } }
          @version_shown = @version_loud.keys.to_h { |n| [n, version_flip(n)] }.compact.freeze
          @version_loud.delete_if { |n, _| !@version_shown.key?(n) }
          @version_trims.delete_if { |n, _| !@version_shown.key?(n) }
          set_version_ears
        end

        def set_version_ears
          ears = @version_loud.each_value.filter_map(&:ear).to_h.compare_by_identity
          @version_ears = ears.empty? ? nil : ears.freeze
        end

        # By how many dB the version before is louder, as it was heard (or as the
        # line a take replays had it), and whether the two are matched: measured as
        # the one heard, the other of +side+, is left.
        def version_loudness(name, side, shown, match)
          loud = @version_loud[name] ||= Loud.new({}, nil, false)
          loud.match = match unless match.nil?
          leaving = side == :before ? :after : :before
          lufs = shown && loud.ear&.last&.lufs
          loud.lufs[leaving] = lufs if lufs
          loud.lufs.clear if shown.nil?
          louder = loud.lufs[:before] - loud.lufs[:after] if loud.lufs.length == 2
          louder = louder.round(2).clamp(-MATCH_RANGE, MATCH_RANGE) if louder
          told = Take.replay_choice(:compare, name)
          louder = told if told
          Take.note_choice(:compare, name, louder) if louder && loud.match
          [louder, loud.match]
        end

        # A version that is turned down to match the other: its +gain+, the graph
        # +input+ it plays (nil: one built for it) and the track's build revision
        # +rev+, which every graph built of it has, and the graph that is the
        # +other+ version's.
        Trim = Data.define(:gain, :input, :rev, :other)

        # The gain of a graph that starts as +name+ (Player#trim), or nil: each
        # one of the version that is turned down has it while the two are compared
        # (`stop`, `resume`, and `bg` of a track too).
        def version_trim(name, input)
          t = @version_trims[name] or return nil
          return nil if input.equal?(t.other)
          t.gain if input.equal?(t.input) || (t.rev && @arrangement&.tracks&.[](name)&.build_rev == t.rev)
        end

        # Has the version of +name+ that a flip to +side+ (the undo of +step+) goes to
        # turned down where it is the louder one of two that match (+measured+:
        # #version_loudness).
        def trim_version(name, side, step, measured)
          louder, match = measured
          @version_trims.delete(name)
          db = match && louder ? louder * (side == :before ? -1 : 1) : 0
          return unless db < 0
          # (or the graph that `resume` would bring back)
          here = @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? }&.input || @stopped[name]&.input }
          goes = step.changes.select { |c| player_change_of?(c, name) }.min_by(&:seq)
          rev = step.extras.find { |p, *| p.is_a?(TrackBack) }&.[](1)&.build_rev
          @version_trims[name] = Trim.new(gain: 10**(db / 20.0), input: goes && player_input(goes.before), rev: rev, other: here)
        end

        # Gives the player of +name+ the gain of the version it plays, where the
        # flip landed without starting one (its graph still rang out, and plays on).
        def settle_version_trim(name)
          @render_lock.synchronize {
            next if queued_start(name)
            p = @mutex.synchronize { @players.each_value.find { |x| x.name == name && x.current? } } or next
            p.trim = version_trim(name, p.input)
          }
        end

        # Listens to the graph that plays as +name+ from here on, or from where it
        # lands.
        def listen_to_version(name)
          input = queued_start(name)&.graph || @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? }&.input }
          @version_loud[name]&.ear = input && [input, Ear.new(@channels.clamp(1, 2), sample_rate)]
          set_version_ears
        end

        def version_name(name)
          s = Container.normal(name).to_sym
          return s if @arrangement&.tracks&.key?(s) || (Name[s].plain? && !chain_name?(s) && player_named?(s))
          raise ArgumentError, "compare #{name.inspect}, :before takes a track or a named player, whole: compare :lead, :before"
        end

        # What `ruby` prints for +name+, or an empty String.
        def version_text(name)
          RecipeMethods::Named.text(name, self).to_s
        rescue StandardError
          ''
        end

        # The newest step on the undo list that changed what +name+ is, or nil: a
        # track's patch, graph, or effects, or the graph of a named player that is
        # no track.  Where the name came or went (`untrack`, `clear_set`, a `stop`
        # of a player), what it was before that isn't this sound.
        def newest_version_step(name)
          steps = undo_steps.reverse.take_while { |st|
            st.extras.none? { |p, *| p.is_a?(SetClear::SetSwap) || (p.is_a?(Arrangement::TrackRemoval) && p.name == name) }
          }
          return newest_player_step(name, steps) unless @arrangement&.tracks&.key?(name)
          steps.each do |st|
            track_states(st, name).each do |was, is|
              return nil if was.nil? || is.nil?
              return st if was.build_rev != is.build_rev || !was.graph.equal?(is.graph)
            end
          end
          nil
        end

        def newest_player_step(name, steps)
          here = @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? }&.input } or return nil
          steps.each do |st|
            c = st.changes.find { |x| player_change_of?(x, name) && x.before.is_a?(Undo::PlayerState) } or next
            was = c.before.player&.input
            next if was.equal?(here)
            # (a `resume` brings the same graph back)
            next if was.nil? && c.before.stopped&.input.equal?(here)
            return was && st
          end
          nil
        end

        # True if +step+ gave player +name+ another graph in place of the one that
        # played.
        def version_graph?(step, name)
          step.changes.any? { |c| player_change_of?(c, name) && (g = player_input(c.before)) && !g.equal?(player_input(c.after) || g) }
        end

        def player_input(state) = state.is_a?(Undo::PlayerState) ? state.player&.input : nil

        def player_change_of?(c, name) = c.subject == name && snapshot_subject(c).is_a?(Undo::PlayerSubject)

        # Track +name+ around +step+: [[before, after], ...] (Arrangement::Track).
        def track_states(step, name)
          step.extras.filter_map { |p, before, after|
            if p.is_a?(TrackBack) then [before, after] if p.name == name
            elsif p.equal?(@arrangement) then [before[:tracks][name], after[:tracks][name]]
            end
          }
        end

        # The step whose undo plays the other version of +name+, +base+ being its
        # newest: what that did to this sound, and the turns made since that the
        # two versions would share.
        def version_step(name, base)
          left = @versions_left[name]
          from = left && left.base.equal?(base) ? left.step : base
          shares = version_shares?(base, name)
          since = steps_after(base)
          last = from.changes.map(&:seq).max || from.order || 0
          turns = since.flat_map(&:changes).select { |c| c.seq > last && version_turn?(c, name, shares) }
          sound = container?(name)
          whole = from.extras.any? { |p, *| sound && p.equal?(sound.sound_step) }
          extras = shares ? since.flat_map(&:extras).select { |p, *| sound_extra?(p, name) && !(whole && p.equal?(sound)) } : []
          tr = @arrangement&.tracks&.[](name)
          own = from.extras.filter_map { |p, before, after|
            if p.equal?(@arrangement) || p.is_a?(TrackBack)
              before, after = before[:tracks][name], after[:tracks][name] if p.equal?(@arrangement)
              # (a clip launched since plays on in both)
              before = before.dup.tap { |t| t.clip = tr.clip; t.laid_by = tr.laid_by } if before.clip.equal?(after.clip)
              [TrackBack.new(@arrangement, name), before, tr.dup]
            elsif sound && p.equal?(sound.sound_step) then [p, before, sound.sound_state] # (with what `update!` wrote since)
            else [p, before, after]
            end
          }
          Undo::Step.new(label: "compare #{name.inspect}, :before", changes: from.changes.select { |c| about_sound?(c, name) }.map { |c| clip_now(c, name, from) } + turns, extras: own + extras,
                         cancelled: from.cancelled&.select { |c| about_sound?(c, name) }, order: from.order)
        end

        # True if the notes that sound can go on in the version of track +name+
        # that the undo of +step+ brings back: it is built again then, as where its
        # line is typed (Carry), since the graph that played it holds what it
        # played when it was left.  So it can where the two differ in what the
        # voices hold alone, which hand over inside their synths.  Elsewhere the
        # graph itself comes back, at once, and strikes them anew: an effect that
        # only one version has would take them at full level in the middle, a click
        # in its delay line.
        def goes_on?(step, name)
          old = step.changes.select { |c| player_change_of?(c, name) }.min_by(&:seq)&.before&.player
          here = @mutex.synchronize { @players.each_value.find { |p| p.name == name && p.current? } }
          return false if here.nil? || old.nil? || !@arrangement&.tracks&.[](name)&.patch?
          plan = Carry.plan(here.input, old.input.nodes, clip: here.clip)
          plan.full? || plan.voices_alone?
        end

        def steps_after(step) = @undo_lock.synchronize { (i = @undo_stack.index { |st| st.equal?(step) }) ? @undo_stack.drop(i + 1) : [] }

        # Change +c+ of +step+, or a copy whose undo has the graph it brings back
        # play the clip track +name+ has now, where the step changed no clip.
        def clip_now(c, name, step)
          return c unless player_change_of?(c, name) && player_input(c.before)
          was, is = track_states(step, name).first
          clip = @arrangement&.tracks&.[](name)&.then { |tr| tr.clocked_clip(tr.clip) }
          return c if clip.nil? || was.nil? || !was.clip.equal?(is.clip) || c.before.clips.length != 1

          c.dup.tap { |x| x.before = c.before.dup.tap { |st| st.clips = st.clips.transform_values { clip }.compare_by_identity } }
        end

        # True if a new line gave +name+ no knobs of its own in +step+: a block
        # typed again, or an effect.
        def version_shares?(step, name) = step.extras.none? { |p, before, after| p.equal?(@sound_steps[name]) && !before.equal?(after) }

        def about_sound?(c, name)
          return true if c.subject == name
          c.subject.is_a?(Symbol) && Name[c.subject].owner == name
        end

        # True for a turn (or a cable's change) of a number that both versions of
        # +name+ have: one of its effects', and, where they +share+ them, its own.
        def version_turn?(c, name, share)
          return false unless knob_change?(c) || cable_change?(c)
          k = c.knob || knob_named(c.subject) or return false
          return share && k.sound.equal?(container?(name)) if k.sound
          Name[k.name].owner == name && !Name[k.name].plain? && !track_strip_knob?(k.name)
        end

        # True for the undo participant of a `wire` or `update!` line of +name+'s
        # sound.
        def sound_extra?(participant, name)
          sound = container?(name) or return false
          case participant
          when SoundEdits::KeptAmount then participant.knob.sound.equal?(sound)
          when Knobs::KnobDrop then participant.sounds.each_value.all? { |l| l && l.any? && l.all? { |c| c.equal?(sound) } }
          else participant.equal?(sound)
          end
        end

        # Notes a flip on the undo list (see the module): +back+ is the step that
        # undoes it, and +base+ was the newest.  The block gives the Flip, from the
        # list's last step.
        def keep_flip(name, base, back)
          back.order = @journal.last_seq
          back.label = "compare #{name.inspect}, :before"
          shares = version_shares?(base, name)
          left = @versions_left.delete(name)
          since = steps_after(base)
          if base.flip&.side == :before && since.all? { |st| left_turn_of(st) || (st.changes.any? && st.changes.all? { |c| version_turn?(c, name, shares) }) }
            # (turns of numbers the two share were undone with it; those of another
            # instrument stay where `undo` finds them)
            gone = [base, *(since if shares)]
            @undo_lock.synchronize {
              @undo_stack.reject! { |st| gone.any? { |x| x.equal?(st) } }
              @redo_stack.clear # (what was undone while the other was heard had that one in it)
            }
            @versions_left[name] = Left.new(base: newest_version_step(name), step: back, flip: yield(undo_steps.last), turns: since)
          else
            # (the turns made on it before come after it again, each its own step)
            turns = left && left.base.equal?(base) ? left.turns : []
            back.flip = yield(turns.last || back)
            @undo_lock.synchronize {
              @undo_stack.reject! { |st| turns.any? { |x| x.equal?(st) } }
              @undo_stack.push(back, *turns)
              @redo_stack.clear
            }
          end
          settle_version_trim(name)
          listen_to_version(name)
          prune_steps
        end
      end
    end
  end
end
