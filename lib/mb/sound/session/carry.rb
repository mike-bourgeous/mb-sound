module MB
  module Sound
    class Session
      # Running state carried from a player's graph into the graph that
      # replaces it (sound-design-2; the maintainer: "carry the running
      # state ... so a bind mid-note doesn't restart or click"): a `bind` or
      # a build knob's turn rebuilds a track's patch, and #add with +carry:
      # true+ matches the new graph's nodes to the old graph's and, on the
      # swap frame, copies each matched node's state (Plan::Describable's
      # plan_snapshot/plan_restore, the same protocol plans and the render
      # pane's copies use) and each Synth's voice allocation, so held notes
      # play on in the same voices with their oscillator phases, envelope
      # stages and levels, filter states, and glides.
      #
      # Matching (.plan, on the building thread): from the graphs' outputs,
      # nodes of the same class at the same place (the same source name
      # from a matched node, through Tees) pair up.  Where the structure
      # changed (a node added or of another class), that branch's nodes
      # start fresh, and the swap keeps its short crossfade; with every
      # stateful node matched it is a cut, so the new graph continues the
      # old one's samples.
      #
      # What carries by snapshot: Tones, Envelopes and note envelopes
      # (their stage and level; translated by meaning into an envelope of
      # another segment layout, Envelope#restore_state), filters (SVF/biquad, four-pole, diode),
      # resonators, companders, decimators, sample-and-holds, smoothers,
      # drifts and dust, Notes nodes (held notes, note numbers, velocities,
      # controllers, glides), and the Synth's allocator (which lane holds
      # which note).  What carries by adoption (carry-1, research-snapshot-
      # mutability's option 1; NodeTraits' carry :adopt): the new node
      # swaps state holders with its partner on the swap frame (O(1)): delay
      # lines (delays, multitaps, delay networks, feedback loops and their
      # rings, tape echoes), reverbs (their network kernels, predelays, and
      # padded inputs), choruses' tails, formants, crossovers, limiters,
      # drum kit voices and their repeats, flams, and chokes, sampler
      # voices, grain clouds, curve shapers' antialiasing, gates, wavetables,
      # time limits, and MIDI clip sources (the old one's clip and timing).
      # A pair whose state doesn't fit (#carry_fits?: a reverb of another
      # size) starts fresh, and the swap crossfades.  What starts fresh:
      # inputs, loop players, resamplers, and the other kinds that say why
      # (NodeTraits' +fresh+).  Times are moved to the new graph's stream
      # time (graphs count stream time from their own start), and the new
      # player goes on as the old one: its start and launch (for seeks), its
      # place in the mix order, its fader, mute ramps, and CUE levels
      # (Session#add_now).
      module Carry
        # What .plan found: +pairs+ ([[old node, new node], ...] with state
        # to copy), +adopts+ (pairs whose new node takes over the old one's
        # state holders: NodeTraits' carry :adopt), +unfit+ (adopting pairs
        # whose state doesn't fit, e.g. reverbs of other sizes: they start
        # fresh), +synths+ ([[old Synth, new Synth], ...]), +stateful+
        # (nodes of the new graph with state), +matched+ (of those, the
        # ones paired), +old_input+ (the replaced player's GraphNodeInput).
        # +uncarried+ counts the new graph's nodes with memory no carry
        # moves (see .uncarried?) and the unfit pairs; +left+ the old
        # graph's nodes with running state no new node took (an effect the
        # rebuild took out or replaced: a track's `fx` swap, library-2), so
        # the swap spills them (they ring out) rather than cut them off.
        # +changed+ counts those that were part of a voice and keep no long
        # memory (an oscillator taken out of the line): the voices play on in
        # the new graph, so the two crossfade, +handing+ being the [old, new]
        # Synths whose voices do.  +outside+ counts the new
        # graph's nodes that start fresh though no voice holds them.
        # +fresh+ has the new nodes' own snapshots, for one whose restore
        # raises (.apply).
        #
        # +voices+ are the Voices of synths whose lanes don't go by number:
        # which of their pairs carry is known only where the swap lands
        # (#landed, which puts them with the others and +lanes+, { new Synth
        # => { old lane => new lane } }, in the Plan it returns).
        Plan = Data.define(:pairs, :adopts, :unfit, :synths, :stateful, :matched, :uncarried, :left, :changed, :handing, :outside, :old_input, :sleepers, :voices, :lanes, :fresh) do
          # The Plan as the notes that sound now have it; on the swap frame.
          def landed
            return self if voices.empty?

            out = {
              pairs: pairs.dup, adopts: adopts.dup, unfit: unfit.dup, synths: synths.dup, stateful: stateful, matched: matched,
              uncarried: uncarried, left: left, changed: changed, handing: handing.dup, voices: [].freeze, lanes: {}.compare_by_identity
            }
            voices.each { |v| v.land(out) }
            with(**out)
          end

          # True if every stateful node of the new graph has a partner,
          # none holds uncarried memory, and every old node with state was
          # taken (the swap can cut instead of crossfading or spilling).
          def full? = matched == stateful && uncarried == 0 && left == 0 && changed == 0 && voices.all?(&:full?)

          # True if only what the voices hold differs: they hand over inside
          # their Synths (Carry.hand_over), and what follows them goes on
          # uncut, echoes and all.  (Crossfading the graphs whole, the old
          # one faded out without its delay lines, which had moved: a step.)
          def voices_alone? = Carry.counts && !full? && outside == 0 && uncarried == 0 && left == 0 && !handing.empty? && handing.all? { |o, n| o.channel_count == n.channel_count }

          def to_s
            "#{matched}/#{stateful} stateful nodes, #{synths.length} synth#{'s' unless synths.length == 1}" \
              "#{", #{uncarried} with memory that starts fresh (crossfaded)" if uncarried > 0}"
          end
        end

        # Notes node instance variables kept from the new node on a carry:
        # its own stream's position and generation, frame counts, and grid
        # bookkeeping (the rest is the old node's held notes and values; its
        # settings, which are the new line's, are Notes::Node.settings).
        NOTES_KEEP = %i[@generation @frames_read @tail @grid_end @grid_generation @smooth_generation].freeze

        class << self
          # Whether a line typed again with other counts goes on without a
          # stuck note or a click (true unless MB_SOUND_CARRY_COUNTS=0, which
          # has it as it was before m7-handover-1): the notes of a synth with
          # another number of voices (Voices), and new oscillators that
          # start as new (.notes_side?).
          attr_accessor :counts
        end
        self.counts = ENV['MB_SOUND_CARRY_COUNTS'] != '0'

        module_function

        # Matches graph +new_nodes+ (the outputs of the graph about to
        # play) to +old_input+'s (see the module description).  Returns a
        # Plan.  +found+ is the new graph's nodes when listed already
        # (Session#graph_nodes).
        #
        # +clip+ is the clip the new graph was built for (nil: not a track's), and
        # +line+ what the line typed again says (.keep_clips); nil for a rebuild
        # of the line there is (a bind, a build knob).
        def plan(old_input, new_nodes, found: nil, clip: nil, line: nil)
          old_nodes = old_input.instance_variable_get(:@nodes) || []
          all = graph_nodes(new_nodes, found)
          old_all = nil
          m = Matcher.new
          m.places(old_nodes.zip(new_nodes).reject { |o, n| o.nil? || n.nil? })
          m.inside(all) { old_all = graph_nodes(old_nodes) }
          pairs = m.pairs
          seen = m.seen

          # Clip sources the matching above left alone (the new patch reads
          # its clip in more or fewer places: `it.tone ... cutoff: it.hz +
          # 150` after `it.tone`): when every old clip source plays the same
          # clip, each takes that one's state (its clip, swaps included), so
          # the rebuilt graph plays what the old one played rather than the
          # clip it was first built for (ux-notes-1, the maintainer's note
          # 2026-10-31: "now the clip is playing at double speed": `design
          # :growl`'s half-note clip came back over the whole-note clip
          # swapped in since)
          old_all ||= graph_nodes(old_nodes)
          old_sources = old_all.grep(MIDI::ClipSource)
          unless old_sources.empty?
            first = old_sources.first
            pending = ->(o) { o.instance_variable_get(:@pending_swap) }
            if old_sources.all? { |o| o.clip.equal?(first.clip) && pending.(o).equal?(pending.(first)) }
              all.grep(MIDI::ClipSource).each do |x|
                next if seen[x.__id__]
                next unless clip.nil? || track_clip?(x, clip) # (a tween the line adds took the melody's clip)
                seen[x.__id__] = true
                pairs << [first, x]
              end
            end
          end

          anew = m.voices.map(&:new)
          m.synths.each do |o, n|
            next if anew.any? { |x| x.equal?(n) }
            olds = o.instance_variable_get(:@lane_graphs) || []
            (n.instance_variable_get(:@lane_graphs) || []).each_with_index { |g, i| m.notes(olds[i] || [], g) }
          end

          # State goes over only between nodes that say it fits (#carry_fits?).
          # One copied that doesn't (a smoother where a highpass was) starts
          # fresh as if it had no partner, under a crossfade; one that adopts
          # is +unfit+, below.
          # (an old one that rings on by itself, a delay where a highpass is
          # now, was taken by nothing then: it spills)
          pairs, apart = pairs.partition { |o, n| goes_over?(o, n) }
          apart.each { |o, _| m.taken.delete(o.__id__) if rings_on?(o) }

          rest = m.own.empty? ? all : all.reject { |x| m.own[x.__id__] } # (the lanes' own: Voices)
          stateful = rest.select { |x| stateful?(x) }
          in_all = stateful.to_h { |x| [x.__id__, true] }

          # Old sleepers (Synths, drum voices) catch their random streams up
          # before their nodes' states are copied (NodeTraits' +random+
          # trait: a sleeping voice's noise is behind until it wakes)
          old_all ||= graph_nodes(old_nodes)
          sleepers = old_all.select { |x| x.respond_to?(:catch_up_sleepers) }

          # Adopting pairs (see NodeTraits' +carry+), unless the old node's
          # state doesn't fit the new one's
          adopts, pairs = pairs.partition { |_, n| adopt?(n) }
          unfit = adopts.reject { |o, n| fits?(o, n) }
          adopts -= unfit
          placed = keep_clips(adopts, pairs, all, clip, line)

          # What voices hold that starts fresh or went (VoiceChanges)
          paired = (pairs + adopts + unfit).filter_map { |o, x| [x.__id__, true] unless shift(o, x) }.to_h
          fresh = stateful.reject { |x| paired[x.__id__] }
          changes = VoiceChanges.new(m, fresh, rest, adopts + unfit)
          outside = changes.outside

          # A multitap with other taps goes on only where nothing else needs
          # the old graph to sound on without its line
          multi, adopts = adopts.partition { |o, n| n.is_a?(GraphNode::MultitapDelay) && n.taps.length != o.taps.length }
          unless multi.empty?
            ok, no = multi.partition { |o, n| outside == 0 && changes.same_channels? && !changes.voice?(n) && (k = plain_taps(o, old_all)) && k == plain_taps(n, all) }
            adopts += ok
            unfit += no
          end

          # Old nodes with state that nothing in the new graph took (their
          # sound would end on the swap: spilled instead)
          gone = old_all.select { |x| !m.taken[x.__id__] && !m.own[x.__id__] && leaves?(x) }
          unless gone.empty? || !counts?
            inside, gone = gone.partition { |x| changes.old_voice?(x) && !rings_on?(x) }
          end
          handing, forgiven, changed = changes.settle(inside || [])

          matched = (pairs + adopts + unfit).count { |_, x| in_all[x.__id__] && paired[x.__id__] } + forgiven
          pairs = pairs.reject { |_, n| placed[n.__id__] } unless placed.empty?
          Plan.new(pairs: pairs.freeze, adopts: adopts.freeze, unfit: unfit.freeze, synths: m.synths.freeze, stateful: stateful.length,
                   # (one that a changed setting moves crossfades, as a fresh one)
                   matched: matched,
                   uncarried: rest.count { |x| uncarried?(x) } + unfit.length, left: gone.length, changed: changed, handing: handing.freeze, outside: outside,
                   old_input: old_input, sleepers: sleepers.freeze, voices: m.voices.freeze, lanes: nil,
                   fresh: (pairs.map(&:last) + m.voices.flat_map(&:copied)).to_h { |x| [x, x.plan_snapshot] }.compare_by_identity)
        end

        # Tells the new clip sources of +adopts+ (see Plan) which of them play their
        # own clips (MIDI::ClipSource#keep_clip): a line typed again hands over
        # what runs, never what it says.  +line+ is :clip if the line gave the
        # track its clip (+clip+), and :code if only a new patch, whose track
        # plays on what it plays, a swap included.  Clips the patch makes of its
        # own (a tween's) are always the new code's, but for one swapped in since
        # over the same code.  +pairs+ are the pairs whose state is copied, and +all+
        # the new graph's nodes.
        #
        # Returns the ids of those that take no state ({ id => true }): glides
        # that find their value from the clip's place (Glide#resumes?), whose
        # clip has other values now, or who start from another.
        def keep_clips(adopts, pairs, all, clip, line)
          placed = {}
          return placed if clip.nil?

          by_source = nil
          adopts.each do |o, n|
            next unless n.is_a?(MIDI::ClipSource)
            given = track_clip?(n, clip)
            if given && line != :clip
              remade, root = remade_clip(o, n, clip)
              n.keep_clip(:other, root: root, clip: remade) if remade
              next
            end

            by_source ||= readers_by_source(all)
            readers = by_source[n] || []
            tween = readers.any? && readers.all? { |x| x.is_a?(Notes::Glide) && x.resumes? }
            same = !tween || pairs.all? { |a, b| readers.none? { |x| x.equal?(b) } || b.starts_as?(a) }
            next if !given && line.nil? && same && reads_same?(n.clip, o.written_clip)
            root = (n.clip.lineage & track_clips(clip)).first if given
            next n.keep_clip(:same, root: root) if same && reads_same?(n.clip, o.pending_clip || o.clip)

            if tween
              n.keep_clip(:placed)
              readers.each { |x| placed[x.__id__] = true }
            else
              n.keep_clip(:other, root: root)
              readers.each { |x| x.notes_moved! if x.is_a?(Notes::Node) }
            end
          end
          placed
        end

        # The Notes nodes and Synths of +nodes+ by the source at the root of the
        # stream they read.
        def readers_by_source(nodes)
          nodes.each_with_object({}.compare_by_identity) { |x, by|
            stream = x.is_a?(Notes::Node) ? x.stream : (x.allocator.stream if x.is_a?(Synth))
            (by[stream_root(stream)] ||= []) << x if stream
          }
        end

        # True if clip source +source+ of a graph built for the track's +clip+ plays
        # that clip, a row of it, or one the patch made from it.
        def track_clip?(source, clip)
          return true if source.port

          own = track_clips(clip)
          source.clip.lineage.any? { |c| own.any? { |x| x.equal?(c) } }
        end

        # A track's clip, or its kit's rows.
        def track_clips(clip) = clip.is_a?(Sequence::Kit) ? clip.rows.values : [clip]

        # The clip that old source +o+ plays, made anew as new source +n+'s code
        # makes its own of the track's +clip+ (`c.transpose(7)` where it was
        # `c.transpose(12)`), for a graph that plays on what the track plays,
        # and the track's clip in it; nil if the code makes the same of it.
        def remade_clip(o, n, clip)
          return nil if clip.is_a?(Sequence::Kit)

          places = [o.written_clip, n.clip].map { |c| c.lineage.index { |x| x.equal?(clip) } }
          return nil if places.any?(&:nil?)

          playing = o.pending_clip || o.clip
          was, now = [playing, n.clip].zip(places).map { |c, i| c.lineage.first(i) }
          root = playing.lineage[places[0]]
          made = ->(steps) { steps.map { |c| c.derivation.map { |x| x.is_a?(Proc) ? x.source_location : x } } }
          return nil if root.nil? || made.(was) == made.(now)
          clip = now.reverse.reduce(root) { |c, step| step.rederive(c) }
          [clip, root] unless reads_same?(clip, playing)
        end

        # True if clips +a+ and +b+ give a source the same notes at every place.
        # (One that varies by the cycle is another clip each time it is made.)
        def reads_same?(a, b)
          return true if a.equal?(b)
          a.variations.empty? && b.variations.empty? && a.looping? == b.looping? && a.align == b.align && a.clocking == b.clocking &&
            !a.controls? && !b.controls? && Arrangement::PatchCheck.same_notes?(a, b)
        end

        # True if old node +node+ has something to ring out with, should no new
        # one take its state.
        def leaves?(node) = (stateful?(node) || uncarried?(node)) && !notes_side?(node)

        # True for a node of a voice that rings on by itself once the voice is
        # silent (a delay, a reverb), not only as long as its note does.
        def rings_on?(node) = NodeTraits.of(node).memory == :long || uncarried?(node)

        def counts? = Carry.counts

        # As .fits?, for a node of a voice: a multitap keeps its number of taps
        # there.
        def fits_voice?(old, new)
          fits?(old, new) && !(new.is_a?(GraphNode::MultitapDelay) && old.taps.length != new.taps.length)
        end

        # :sum or :mean if every tap of multitap +node+ is read once, by a plain
        # one, in the graph of +nodes+, else nil: there one that went can fade out
        # through another's place, and one that stays is as loud as it was.
        def plain_taps(node, nodes)
          readers = nodes.select { |x| !x.equal?(node) && !x.is_a?(GraphNode::NodeOutput) && !x.is_a?(GraphNode::Tee) && x.respond_to?(:sources) && reads(x, node) > 0 }
          return nil unless readers.sum { |x| reads(x, node) } == node.taps.length

          return :mean if readers.length == 1 && readers[0].is_a?(GraphNode::ChannelMixer::Mono)
          :sum if readers.all? { |x| x.is_a?(GraphNode::Mixer) && (x.is_a?(GraphNode::Strip) ? x.levels : x.gains).all? { |g| level_of(g) == 1 } }
        end

        # What a level is now: a number, or a knob's cell read by a node.
        def level_of(g)
          g = GraphNode.climb_tee_tree(g) unless g.is_a?(Numeric)
          g.is_a?(GraphNode::Knob::Reader) ? g.knob.value : g
        end

        # How many of node +x+'s sources are +node+'s outputs.
        def reads(x, node) = x.sources.each_value.count { |s| !s.is_a?(Numeric) && GraphNode.climb_tee_tree(s).equal?(node) }

        # True if the pair [+o+, +n+] keeps its state: one that adopts is asked
        # apart (+unfit+).
        def goes_over?(o, n) = adopt?(n) || fits?(o, n)

        # Every node of graph +roots+, once, with the owners of multi-output
        # nodes' outputs (a crossover's bands read their owner's input as
        # their source, so the walk alone skips the owner and its state:
        # carry-1's carry check found dnb_neuro's squeeze crossover cut with
        # its filter state left behind).  +found+: see .plan.
        def graph_nodes(roots, found = nil)
          list = (found || GraphNode.graphs(roots)).uniq(&:__id__)
          seen = list.each_with_object({}) { |n, h| h[n.__id__] = true }
          list.each do |n|
            next unless n.is_a?(GraphNode::NodeOutput) && !n.is_a?(GraphNode::Tee::Branch)
            o = n.instance_variable_get(:@owner)
            next if o.nil? || seen[o.__id__]
            seen[o.__id__] = true
            list << o
          end
          list
        end

        # True if +node+ (a graph node) has running state a carry doesn't
        # copy (NodeTraits: memory other than :none, carry :fresh): delay
        # lines, reverbs, feedback loops, choruses, formants, crossovers,
        # limiters, sampler voices, loop players, ..., filters other
        # than SVFs, cookbook biquads, and chains of them, and drum kit
        # voices (their idle sleeping; their hits' nodes carry).  Unknown
        # node kinds (classes that declare no traits) count: the swap then
        # crossfades rather than cut.
        def uncarried?(node)
          NodeTraits.of(node).uncarried?
        end

        # { class => #notes_side? }
        NOTES_SIDE = ObjectSpace::WeakKeyMap.new
        private_constant :NOTES_SIDE

        # True for a voice's note-following nodes (Notes nodes, note
        # envelopes, note frequencies), not its oscillators: a new one
        # starts as new (`v.hz.saw`, a Notes::KeyedTone, took the state of the
        # voice's first, so nothing seemed new and the handover cut: a click).
        def notes_side?(node)
          side = NOTES_SIDE[node.class]
          side = NOTES_SIDE[node.class] = node.class.name.to_s.start_with?('MB::Sound::Notes::') if side.nil?
          side && !(counts? && node.is_a?(Tone))
        end

        # True if +node+ keeps running state that carries through its plan
        # snapshot or by adoption (NodeTraits' carry :snapshot or :adopt;
        # values the graph reads from outside, knobs and constants, have
        # memory :none).
        def stateful?(node)
          t = NodeTraits.of(node)
          t.snapshot? || t.adopt?
        end

        # How far a changed setting moves the state +n+ takes from +o+
        # (Tone#carry_shift), or nil.
        def shift(o, n) = n.is_a?(Tone) && o.is_a?(Tone) ? n.carry_shift(o) : nil

        # True if +node+ takes over its partner's state holders (NodeTraits'
        # carry :adopt).
        def adopt?(node)
          NodeTraits.of(node).adopt?
        end

        # True if +old+'s running state fits node +new+: its #carry_fits?, if
        # it has one (nodes whose state has another form with other settings);
        # else the same class.
        def fits?(old, new)
          new.respond_to?(:carry_fits?) ? new.carry_fits?(old) : old.class == new.class
        end

        # Copies the state of +plan+'s old nodes into the new ones (see the
        # module description), on the swap frame: the old graph has played
        # up to it and the new one hasn't played.  Returns the number of
        # nodes whose state was copied.
        #
        # With +give_back+ (a spill-over whose voices all carried; see
        # Session#add_now) the old nodes take the new ones' fresh snapshots
        # in turn, so the old graph keeps only what didn't move (a reverb of
        # another size, its tail) and its voices fall silent on the frame.
        #
        # A node whose state won't go over (an error) is put back as it was
        # built, if it copies; one that adopts, or a Synth's notes, may have gone
        # over in part.  +failed+ is called with the error, the node, and
        # whether it starts fresh (nil: the error is raised).  +at+ is the time
        # it lands (whole notes, exact).
        def apply(plan, give_back: false, failed: nil, at: nil)
          plan = plan.landed
          plan.sleepers.each(&:catch_up_sleepers)
          # (clip sources first: they take the old ones' notes in progress
          # before anything reads the old streams ahead)
          sources, adopts = plan.adopts.partition { |_, n| n.is_a?(MIDI::ClipSource) }
          sources.each { |o, n| attempt(n, failed) { n.lands(at); n.carry_adopt(o) } }
          adopted = sources.to_h { |o, _| [o.__id__, true] }
          shifts = {}
          plan.synths.each do |o, n|
            shift = attempt(n, failed) { carry_synth(o, n, adopted, plan.lanes&.[](n)) }
            shifts[n.__id__] = shift if shift
          end
          hand_streams_over(plan, shifts, failed)
          count = 0
          plan.pairs.each do |o, n|
            next count += 1 if o.equal?(n) # (an LFO both graphs read: it plays on, and nothing is given back)

            went = attempt(n, failed, fresh: plan.fresh[n]) do
              snap = o.plan_snapshot or next
              restore_carried(n, snap, chase: true, rate: o.sample_rate)
              (by = shift(o, n)) && n.shift_phase(by)
              count += 1
            end
            attempt(o, failed) { restore_carried(o, plan.fresh[n], chase: false, rate: n.sample_rate) } if went && give_back && plan.fresh[n]
          end
          # (adoption: the new node takes the old one's state holders, the
          # old one this one's fresh state; NodeTraits' +carry+)
          adopts.each { |o, n| attempt(n, failed) { n.carry_adopt(o) } }
          count + plan.adopts.length
        end

        # Has the streams that the new graph's synths and Notes nodes read go on
        # for those the old one's read, where either goes through transforms
        # (MIDI::Stream#take_over): a new transform never saw the notes in
        # progress start, so it lost their ends, and they stayed on.
        def hand_streams_over(plan, shifts, failed)
          pairs = plan.synths.map { |o, n| [o, n, o.allocator.stream, n.allocator.stream] } +
            plan.pairs.filter_map { |o, n| [o, n, o.stream, n.stream] if o.is_a?(Notes::Node) && n.is_a?(Notes::Node) && !o.equal?(n) }
          pairs.reject! { |_, _, a, b| a.equal?(b) || lane?(a) || lane?(b) || goes_on?(a, b) }
          roots = pairs.group_by { |_, _, _, b| stream_root(b) }.compare_by_identity
          roots.each do |root, list|
            next unless root.respond_to?(:past) && list.any? { |_, _, a, b| MIDI::Transform::Place.changed?(a) || MIDI::Transform::Place.changed?(b) }

            root.go_on_for(stream_root(list[0][2])) if root.respond_to?(:go_on_for) && stream_root(list[0][2]).instance_of?(root.class)
            list.each { |_, _, a, b|
              x, y = first_transform(a), first_transform(b)
              y.read_with(x) if x && y && x.parent.equal?(y.parent)
            }
            seconds = list.map { |_, _, _, b| b.past_seconds }.max
            list.group_by(&:last).compare_by_identity.each do |stream, readers|
              held = readers.filter_map { |o, n, _, _| o.is_a?(Synth) && !shifts[n.__id__] ? {} : notes_held(o) }.first
              attempt(readers[0][1], failed) { stream.take_over(held, seconds) } if held
            end
          end
        end

        # True if +b+, a synth's stream in the new graph, only goes on with what
        # +a+ read, notes that aren't the track's own (`$n = clip.notes` in two
        # tracks): the graphs have one source there, which plays on and knows the
        # notes in progress, and nothing of theirs is between.  Where something
        # is, that source says what stands (Stream#played_on): asked for its past,
        # it told of notes that another track had read it ahead to, and a note on
        # the bar was struck twice there and stayed on.
        def goes_on?(a, b)
          return false if b.realtime_input? || (shared = shared_stream(a, b)).nil?
          shared.played_on
          [a, b].all? { |s| s.equal?(shared) || (s.source.is_a?(MIDI::Transform::Place) && s.source.parent.equal?(shared)) }
        end

        # The nearest stream that streams +a+ and +b+ both come from, or nil.
        def shared_stream(a, b)
          up = ->(s) { p = s.source.is_a?(MIDI::Transform) && s.source.instance_variable_get(:@parent); p.respond_to?(:source) ? p : nil }
          from = {}.compare_by_identity
          while a
            from[a] = true
            a = up.(a)
          end
          b = up.(b) until b.nil? || from.key?(b)
          b
        end

        # The transform of +stream+ that reads its source, or nil.
        def first_transform(stream)
          t = stream.source
          return nil unless t.is_a?(MIDI::Transform)
          t = t.parent.source while t.respond_to?(:parent) && t.parent&.source.is_a?(MIDI::Transform)
          t if t.respond_to?(:parent) && t.parent
        end

        # True for the stream of one voice of a synth, or one made from it (a synth
        # in there has its notes handed over with the voice's).
        def lane?(stream)
          while (s = stream&.source).is_a?(MIDI::Transform)
            return true if s.is_a?(MIDI::Allocator::LaneSource)
            stream = s.is_a?(MIDI::Transform::Merge) ? s.inputs[0] : s.parent
          end
          false
        end

        # The notes that +node+, a Synth or a Notes node, holds
        # ({ [channel, note] => count }), or nil for one that keeps none.
        def notes_held(node)
          if node.is_a?(Synth)
            a = node.allocator
            return a.instance_variable_get(:@stack).each_with_object(Hash.new(0)) { |e, h| h[[e.channel, e.note]] += 1 } if a.mono?
            return a.instance_variable_get(:@held).transform_values(&:length).reject { |_, n| n == 0 }
          end
          node.instance_variable_get(:@stack)&.entries&.to_h { |e| [e.key, e.count] }
        end

        # On the swap frame, after .apply for a Plan whose #voices_alone?: each
        # Synth whose voices changed plays the one it replaces under its own
        # voices, fading over +seconds+ (Synth#hand_over).
        def hand_over(plan, seconds)
          plan.handing.each { |o, n| n.hand_over(o, seconds) }
        end

        # The block's value; or, if it raises and +failed+ is given (see
        # .apply), nil with node +n+ as snapshot +fresh+ has it.
        def attempt(n, failed, fresh: nil)
          yield
        rescue StandardError => e
          raise unless failed

          begin
            restore_carried(n, fresh, chase: false) if fresh
          rescue StandardError
            fresh = nil # (the first error says it)
          end
          failed.call(e, n, !fresh.nil?)
          nil
        end

        # The source at the root of MIDI stream +stream+ (through transforms
        # and allocator lanes), or nil.
        def stream_root(stream)
          s = stream&.source
          8.times do
            p = s.is_a?(MIDI::Transform) && s.instance_variable_get(:@parent)
            break unless p.respond_to?(:source)
            s = p.source
          end
          s
        end

        # Restores Carry snapshot +snap+ into node +n+: envelopes their
        # kernel state only, Notes nodes everything but their own stream's
        # cursor, generation, and frame counts (with +chase+ false for a node
        # handing its state back: its stream's chase is left as it is).
        def restore_carried(n, snap, chase:, rate: n.sample_rate)
          if n.is_a?(Envelope)
            # (its stage and level, translated into its own segments when
            # the old envelope had others: Envelope#restore_state; a note
            # envelope's stream time is the new graph's)
            n.restore_state(snap.data[:@state], Envelope.snapshot_layout(snap), rate: rate)
          elsif n.is_a?(Notes::Node)
            reader = n.plan_reader
            cursor = reader.cursor
            keep = NOTES_KEEP.to_h { |iv| [iv, n.instance_variable_get(iv)] }
            own = n.sample_rate
            n.carry_restore(snap)
            keep.each { |iv, v| n.instance_variable_set(iv, v) }
            reader.cursor = cursor
            n.state_moved!
            # (its own rate again, as any node's rate changes: the graphs may
            # read it inside `.oversample` in one and outside it in the
            # other.  Left at the old graph's, it read the notes at twice or
            # half the speed)
            n.sample_rate = own if n.sample_rate != own
            if chase
              # (no chase of the new stream's notes in progress: the node
              # holds the old one's notes already)
              n.instance_variable_set(:@pending_chase, nil)
              n.skip_start_chase!
            end
          elsif n.respond_to?(:carry_restore)
            n.carry_restore(snap)
          else
            n.plan_restore(snap)
          end
        end

        # Carries Synth +o+'s voice allocation into Synth +n+ (the lanes
        # holding notes, the held keys, the mono note stack), with times
        # moved to +n+'s stream time.  +lanes+ says which lane goes on as
        # which ({ old => new }; nil: by number).  Returns the shift (old
        # time - new time), or nil if the synths' lanes don't match.
        def carry_synth(o, n, adopted = {}, lanes = nil)
          a = o.instance_variable_get(:@allocator)
          b = n.instance_variable_get(:@allocator)
          return nil unless a && b && (lanes || (a.lanes.length == b.lanes.length && a.mono? == b.mono?))
          lanes ||= a.lanes.each_index.to_h { |i| [i, i] }
          shift = a.read_to - b.read_to
          time = ->(t) { t.nil? ? nil : t - shift }
          old_states = a.instance_variable_get(:@voice_states)
          new_states = b.instance_variable_get(:@voice_states)
          lanes.each do |i, j|
            s = old_states[i]
            t = new_states[j]
            t.state = s.state
            t.channel = s.channel
            t.note = s.note
            t.velocity = s.velocity
            t.on_seq = s.on_seq
            t.off_seq = s.off_seq
            t.free_seq = s.free_seq
            t.choke_end = time.(s.choke_end)
            t.last_time = time.(s.last_time)
          end
          carry_held(a, b, lanes)
          MIDI::Transform::Place.hand_over(a.stream, b.stream)
          b.instance_variable_set(:@seq, a.instance_variable_get(:@seq))

          # The carried notes' note-offs: the new graph's source never
          # started them, so the old source's (read ahead from the swap)
          # go into the new allocator at the same moments, unless the new
          # source took over the old one's notes in progress
          # (MIDI::ClipSource#carry_adopt), whose note-offs it plays itself
          # (nor where both read one source, which plays on: #goes_on?)
          root = stream_root(a.stream)
          unless adopted[root&.__id__] || (root.equal?(stream_root(b.stream)) && !b.stream.realtime_input?)
            b.inject(note_offs_ahead(a).map { |e| e.with(time: e.time - shift) })
          end

          # The lanes' idle bookkeeping (asleep lanes stay asleep, on the
          # same grid of the synth's own time)
          (SYNTH_STATE - LANE_STATE).each do |iv|
            n.instance_variable_set(iv, copied(o.instance_variable_get(iv)))
          end
          LANE_STATE.each do |iv|
            from = o.instance_variable_get(iv)
            to = n.instance_variable_get(iv)
            lanes.each { |i, j| to[j] = copied(from[i]) } if from && to
          end
          # (stream times measured by the old synth, moved to the new
          # allocator's stream time like the voice states' times above)
          SYNTH_STREAM_TIMES.each do |iv|
            to = n.instance_variable_get(iv)
            lanes.each_value { |j| to[j] = time.(to[j]) }
          end
          carry_skip_generations(o, n, a, b, lanes)
          carry_new_lanes(n, a, b, lanes)
          # The mix highpass (Synth +:highpass+, the DC filter of SoundFont
          # instruments): its integrator states, so a rebuild doesn't step
          # the offset it was removing
          carry_highpass(o, n)
          shift
        end

        # Hands the notes allocator +a+ holds to +b+, whose lanes +lanes+ says
        # (see .carry_synth).  A mono synth has a stack of the notes that are
        # down, the poly one each note's lane: a chord's other notes wait
        # behind the one that goes on, and those that waited end unheard.  A
        # note whose lane didn't go on keeps its place in line for its
        # note-off, so that doesn't end the key's next note.
        def carry_held(a, b, lanes)
          old_states = a.instance_variable_get(:@voice_states)
          new_states = b.instance_variable_get(:@voice_states)
          held = a.instance_variable_get(:@held)
          stack = a.instance_variable_get(:@stack)
          playing = a.instance_variable_get(:@playing)
          voice = ->(s) { s && (j = lanes[s.index]) && new_states[j] }
          if b.mono?
            unless a.mono?
              playing = nil
              stack = old_states.select { |s| s.state == :sounding }.sort_by(&:on_seq).flat_map { |s|
                e = MIDI::Event.note_on(s.note, s.velocity, channel: s.channel, time: b.read_to)
                playing = e if lanes.key?(s.index)
                more = MB::M.max(s.slots.length - 1, 0)
                # (struck again as it was held, its nodes count the strikes, and
                # one voice in all gets one note-off for the key: the others now)
                if lanes.key?(s.index)
                  more.times { b.lanes[0].source.push(MIDI::Event.note_off(s.note, channel: s.channel, time: b.read_to)) }
                end
                [*Array.new(more) { e.dup }, e] # (a key's first note-offs leave it on)
              }
            end
            b.instance_variable_set(:@stack, stack.dup)
            b.instance_variable_set(:@playing, playing)
          elsif a.mono?
            into = Hash.new { |h, k| h[k] = [] }
            stack.each { |e|
              slot = MIDI::Allocator::Slot.new(e.equal?(playing) ? new_states[lanes[0]] : nil)
              slot.voice&.slots&.push(slot)
              into[[e.channel, e.note]] << slot
            }
            b.instance_variable_set(:@held, {}.merge(into))
          else
            slots = {}.compare_by_identity
            remap = ->(slot) { slots[slot] ||= MIDI::Allocator::Slot.new(voice.(slot.voice)) }
            lanes.each { |i, j| new_states[j].slots = old_states[i].slots.map(&remap) }
            b.instance_variable_set(:@held, held.transform_values { |list| list.map(&remap) })
          end
        end

        # Readies the lanes of Synth +n+ (allocator +b+) that go on for none
        # of +a+'s: their quiet cells are counted from here, and they glide
        # from the last note that started, as the free lanes of +a+ do.
        def carry_new_lanes(n, a, b, lanes)
          fresh = b.lanes.each_index.to_a - lanes.values
          return if fresh.empty?

          runs = n.instance_variable_get(:@lane_runs)
          at = n.instance_variable_get(:@skip_position)
          last = a.instance_variable_get(:@voice_states).select(&:on_seq).max_by(&:on_seq)
          fresh.each { |j|
            runs[j].reset(at) if runs && at
            b.lanes[j].source.push(MIDI::Event.glide(last.note, channel: last.channel, time: b.read_to)) if last && b.glide_mode == :last
          }
        end

        def copied(v) = v.frozen? ? v : Marshal.load(Marshal.dump(v)) # (Arrays, QuietRuns)

        # Moves Synth +o+'s sleeping lanes' stream generations (the
        # @skip_generation copied with SYNTH_STATE, of +o+'s allocator +a+)
        # to +n+'s allocator +b+: a lane asleep since its stream's last jump
        # stays asleep through the new source's start, and one whose stream
        # jumped since it fell asleep still wakes (Synth#wake_offset).
        # Generations count each source's own jumps, so the old ones meant
        # nothing to a new source: a rebuild of a track whose clip a tweak
        # had swapped (the old source at generation 2, the new one's start
        # making 1) woke every sleeping lane on its first block, and its
        # paused oscillators ran on from the swap where the uninterrupted
        # lanes stayed paused (SessionFuzz seed 331786, once every track's
        # glide time became a cell, which Glide doesn't plan, so
        # jungle_sub's lane was skippable).  A new source hasn't started
        # yet (its start is a jump: MIDI::ClipSource#timeline_start), so a
        # carried lane holds a Synth::CarriedSleep until it has.
        def carry_skip_generations(o, n, a, b, lanes)
          old = o.instance_variable_get(:@skip_generation) or return
          same = stream_root(a.stream).equal?(stream_root(b.stream))
          moved = Array.new(b.lanes.length)
          lanes.each { |i, j|
            nl = b.lanes[j]
            moved[j] = if old[i] != a.lanes[i].generation
                         :jumped # (never a generation: the lane wakes)
                       elsif same
                         nl.generation
                       else
                         Synth::CarriedSleep.new(nl.generation)
                       end
          }
          n.instance_variable_set(:@skip_generation, moved)
        end

        # Copies the states of Synth +o+'s highpass filters (Synth
        # +:highpass+) into +n+'s, when both have them on the same channels.
        def carry_highpass(o, n)
          a = o.instance_variable_get(:@highpass)
          b = n.instance_variable_get(:@highpass)
          return unless a && b && a.length == b.length

          a.each_with_index { |f, i| b[i].instance_variable_set(:@state, f.state) }
        end

        # A Synth's idle-skipping and lane measuring state, carried as it
        # is (frame counts of the synth's own time, per-lane flags, and the
        # lanes' QuietRuns).  Both of its frame counts go together: the
        # lanes' (@skip_position, where #check_end finds the end) and the
        # output's (@out_position, which #end_frame is compared with); with
        # only the first carried, a rebuilt synth's one-shot ended as many
        # frames late as the old synth had played before the rebuild
        # (SessionFuzz seed 768044, fix-batch-1101).  The settings a synth
        # fixes at its first sample (#exact_lanes, the grid offset) go over
        # with the state measured under them: the new synth's grid has
        # started once @grid_started is carried, so the Session's
        # Synth#exact_lanes= at its start does nothing (fix-master-rack-fuzz,
        # SessionFuzz seed 788988: a rebuilt synth measured its lanes per
        # buffer, so a buffer split at another track's landing freed a
        # released lane one note early).
        SYNTH_STATE = %i[
          @skipping @skip_generation @lane_runs @skip_position @out_position @grid_offset @grid_started @exact_lanes @quiet @quiet_pos
          @peaks @cell_lo @cell_hi @cell_fresh @done @end_quiet
        ].freeze

        # The SYNTH_STATE entries that are Arrays by lane.
        LANE_STATE = %i[@skipping @skip_generation @lane_runs @quiet @quiet_pos @peaks @cell_lo @cell_hi @cell_fresh @done].freeze

        # The SYNTH_STATE entries holding stream times of the synth's
        # allocator (per lane, nil where none): where each lane's quiet
        # state was measured (Synth#quiet_lanes; the allocator compares it
        # with its lanes' last note times), shifted by #carry_synth.
        SYNTH_STREAM_TIMES = %i[@quiet_pos].freeze

        # Seconds of the old source read ahead for the held notes'
        # note-offs, at most, in steps.
        LOOKAHEAD = 32
        LOOKAHEAD_STEP = 1

        # The note-offs (Events at +a+'s stream time) that end the notes
        # allocator +a+ holds, read ahead from its input (none for real-time
        # input, whose note-offs arrive live in the new graph's stream).
        def note_offs_ahead(a)
          return [] if a.stream.realtime_input?
          held = a.instance_variable_get(:@held)
          want = held.transform_values { |list| list.count(&:voice) }.select { |_, c| c > 0 }
          if a.mono?
            stack = a.instance_variable_get(:@stack)
            stack.each { |e| want[[e.channel, e.note]] = (want[[e.channel, e.note]] || 0) + 1 }
          end
          return [] if want.empty?
          # (a reader of its own: the old graph may play on through a
          # crossfade, reading its input from where it is)
          input = a.stream.reader(at: a.read_to)
          from = a.read_to
          out = []
          begin
            (LOOKAHEAD / LOOKAHEAD_STEP).times do
              to = from + LOOKAHEAD_STEP
              input.events(from, to).each do |e|
                next unless e.type == :note_off && (c = want[k = [e.channel, e.note]]) && c > 0
                out << e
                want[k] = c - 1
              end
              from = to
              break if want.values.all?(&:zero?) || input.ended?
            end
          ensure
            input.close
          end
          out
        end
      end
    end
  end
end

require_relative 'carry/matcher'
require_relative 'carry/voices'
require_relative 'carry/voice_changes'
