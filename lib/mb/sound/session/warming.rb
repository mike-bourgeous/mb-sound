module MB
  module Sound
    class Session
      # Warms what a change starts before it lands (dropouts-2,
      # 2026-10-28), so YJIT compiles its code where the command runs (the
      # console, or the scheduler thread for scheduled blocks) instead of
      # on the render thread in the buffer where the change lands.
      #
      # The maintainer: "Creating a new bus causes dropouts."  Measured
      # (offline Session, 256-frame buffers, a dnb_reese track and a pad
      # playing, YJIT): the landing buffer of `bus(:verb) { |sig|
      # sig.reverb(:hall, mix: 1) }` took 65-100 ms, 93% of it YJIT
      # compiling the reverb, the routed render, and the bus chain's
      # bookkeeping, against a steady worst buffer of ~14 ms; a master
      # chain 46 ms, `bg` of a new preset graph 168 ms.  Without YJIT the
      # same buffer took ~4 ms.
      #
      # A warm-up builds a copy of what the change starts in a sandbox
      # Session (the session's buffer size, channels, rate, tempo, meter,
      # copies of its knobs and clocks; see #warm_sandbox), plays it there
      # for WARM_BUFFERS buffers with stand-in players (noise sent to a
      # bus and played into it, or under a master chain), and drops it:
      # - a bus chain (Buses#bus): the copy built from the bus's block;
      # - a master chain (Master#master): the block and preset again;
      # - a graph (#add, from PlaybackMethods#bg and tracks): a track's
      #   patch built again with the clip (Arrangement#start_track passes
      #   it as +warm:+), else a copy of the graph from its recipe
      #   (GraphNode::Recipe#to_ruby loaded by GraphIO.load).
      # The copy plays only if it shares no node with the live chain or
      # graph (a node captured by the block would be advanced by the
      # sandbox); otherwise it is only built.  Building draws seeds from a
      # root generator of the warming thread's own
      # (Internal.with_private_rng), so seeds drawn live are unchanged and
      # a scene built on the scheduler thread meanwhile draws the seeds it
      # would have; the live graphs and the session are never touched, so
      # renders and takes play the same samples with or without warming.
      #
      # The warm-up runs on its own thread at WARM_PRIORITY (like the
      # scheduler's, below the render thread's), waited for by the caller
      # (a scheduled block of a realtime session only while it has time:
      # #join_in_time), with major GCs held off (GCQuiet), and never while a
      # realtime session's caller holds the render lock (an offline render's
      # scheduled blocks warm holding it).  The warm-up thread never takes its session's
      # render lock (Changes::RenderLock raises LockOrderError): the
      # thread that waited for it destroys the branches its copies made
      # on live Tees (fix-warm-deadlock-1107: a warm-up thread destroying
      # them under the lock deadlocked an offline render whose scheduled
      # block was joining it).  What a warm-up compiles depends only on code paths,
      # so a change whose kind and node classes were warmed before in this
      # process (Warming.signature) isn't warmed again.
      #
      # On (#warm_changes :auto, the default) for realtime sessions with
      # YJIT running; `session.warm_changes = true` warms offline or
      # without YJIT too (measurements, specs), false never;
      # MB_SOUND_WARM=0 turns :auto off.  #warmed lists the last warm-ups.
      #
      # New graphs (#add: `bg`, tracks, scenes) issued at the console of a
      # realtime session warm in the background (session-2, the
      # maintainer's "In background", 2026-10-30): the command returns at
      # once with its change queued, held (a WarmHold, one per console
      # command, so a scene's tracks land together) until the warm-up
      # thread is done; a change whose time passed meanwhile lands at its
      # launch point's next alignment (the next bar, say; `on: :now` the
      # next buffer).  Buses and master chains still join their warm-ups, and
      # so do scheduled blocks (which run ahead on the scheduler thread),
      # while they have the time: a block skips a warm-up it lacks the time
      # for, and goes on without one that takes too long, and without any
      # more of them (#warm_given_up?).  #warm_background (:auto:
      # realtime sessions in live mode, the console; true for specs, false
      # never) decides.
      module Warming
        # Buffers a warm-up plays (enough for MB::Sound::JIT's call
        # threshold, 5, with room for code that runs every other buffer).
        WARM_BUFFERS = 16

        # Rounds of a warm-up, each in a new sandbox.  Code that runs once
        # per object or per session (lazy setup, a node's first buffer, a
        # bus's creation) runs before its method has been called often
        # enough to compile, so one round leaves those branches to compile
        # live, in the hot method, where the change lands; a second round
        # compiles them (hall bus landing: 23 -> ms with two).
        WARM_ROUNDS = 2

        # Rounds of a carrying graph's warm-up: each lands two copies, and
        # the carry exercise runs what happens once a landing, so a second
        # round would only build two more (about 100,000 objects each for a
        # full instrument, whose garbage starts the collections that stop
        # the render thread while the change waits).
        CARRY_ROUNDS = 1

        # Rounds of a bus's or the master's: what runs once as a chain and its
        # knobs land was called four times in two rounds, one short of JIT's
        # call threshold, and compiled where the live chain landed (a hall bus:
        # 352 blocks there after two rounds, 259 after three).
        CHAIN_ROUNDS = 3

        # Bars a graph's warm-up plays after it lands, at least (see
        # #warm_round).
        GRAPH_BARS = 1/2r

        # The longest clips whose end is warmed, in bars (see #warm_end).
        GRAPH_END_BARS = 4

        # Buffers a warm-up plays before its change lands (see #warm).
        WARM_LEAD = 6

        # The warming thread's Ruby priority (the scheduler thread's;
        # the render thread runs at Session::RENDER_THREAD_PRIORITY).
        WARM_PRIORITY = -3

        # The stand-in players' level (noise at -20 dB).
        WARM_LEVEL = 0.1

        # How many warm-ups #warmed keeps.
        WARM_LOG = 32

        # Raised when a warm-up thread takes its session's render lock
        # (see Changes::RenderLock and #warm).
        class LockOrderError < RuntimeError; end

        # False when MB_SOUND_WARM turns :auto warming off.
        AUTO = !%w[0 false off no].include?(ENV['MB_SOUND_WARM'].to_s.downcase)

        # One warm-up: its +kind+ (:bus, :master, :graph), the bus or
        # player +name+, milliseconds spent, and the +result+: :played,
        # :built (the copy shares nodes with the live one), :known (warmed
        # before), :skipped (a scheduled block without the time for it), :late
        # (played, but its scheduled block had gone on without it, noted
        # :skipped then; its time tells nothing of what the next will take),
        # :failed (+reason+ says why; the change lands anyway).
        Warm = Data.define(:kind, :name, :ms, :result, :reason) do
          def to_s
            "warm #{kind} #{name.inspect}: #{result}#{" (#{reason})" if reason} #{ms.round(1)} ms"
          end
        end

        # The changes one console command queued while its graphs warm in
        # the background (see Warming): released, each change re-timed if
        # its time has passed, once every warm-up thread added to it is
        # done.  A group hold (Session#group_hold: a form's first section)
        # also counts the thread building its graphs, so they land
        # together once the last one is built (and warmed).
        class WarmHold
          # The Session of a group hold (see Session#group_hold), else nil.
          attr_reader :session

          def initialize(session = nil)
            @session = session
            @lock = Mutex.new
            @threads = 0
            @changes = [] # [Change, retime Proc]
            @released = false
          end

          # True once released (the changes may land).
          def released?
            @released
          end

          # Counts a warm-up thread started for this hold (held again if an
          # earlier one had released it).
          def started!
            @lock.synchronize { @threads += 1; @released = false }
          end

          # Notes that a warm-up thread finished; true if it was the last.
          def finished!
            @lock.synchronize { (@threads -= 1) == 0 }
          end

          # Adds change +c+ (with +retime+, a Proc giving its landing time
          # if its time has passed when released).
          def hold(c, retime)
            @lock.synchronize { @changes << [c, retime] }
          end

          # The held changes and their retime Procs.
          def changes
            @lock.synchronize { @changes.dup }
          end

          # Marks the hold released (see Session#release_warm_hold).
          def release!
            @released = true
          end
        end

        @signatures = {}
        @spill_exercised = false
        @carry_exercised = false
        @signature_lock = Mutex.new
        @always = false

        class << self
          # A signature of what a warm-up of +kind+ compiles: the kind, the
          # buffer size, and the classes of +nodes+' graphs (+found+, when
          # listed already: Session#graph_nodes).
          def signature(kind, buffer_size, nodes, found = nil)
            classes = {}
            (found || GraphNode.graphs(Array(nodes))).each { |x| classes[x.class] = true unless x.is_a?(Numeric) }
            [kind, buffer_size, classes.keys.map(&:name).sort].hash
          end

          # True if +sig+ was warmed before (and notes it as warmed).
          def known!(sig)
            @signature_lock.synchronize {
              next true if @signatures[sig]
              @signatures[sig] = true
              false
            }
          end

          # Forgets every warmed signature (for specs).
          def forget!
            @signature_lock.synchronize { @signatures.clear; @spill_exercised = @carry_exercised = false }
          end

          # True if the spill exercise ran in this process (and notes that
          # it has; see Session#warm_spill_exercise).
          def spill_exercised!
            @signature_lock.synchronize {
              next true if @spill_exercised
              @spill_exercised = true
              false
            }
          end

          # True if the carry exercise ran in this process.
          def carry_exercised? = @carry_exercised

          # True if the carry exercise ran in this process (and notes that
          # it has; see Session#warm_carry_exercise).
          def carry_exercised!
            @signature_lock.synchronize {
              next true if @carry_exercised
              @carry_exercised = true
              false
            }
          end

          # True makes every session warm every change, even ones warmed
          # before and scheduled blocks without the time (session fuzz's
          # :warm relation and measurements; false by default).
          attr_accessor :always
        end

        # Whether changes are warmed before they land: :auto (realtime
        # sessions with YJIT running, unless MB_SOUND_WARM=0), true, or
        # false (see Warming).
        attr_reader :warm_changes

        # Sets #warm_changes.
        def warm_changes=(value)
          raise ArgumentError, "warm_changes must be :auto, true, or false (got #{value.inspect})" unless [:auto, true, false].include?(value)
          @warm_changes = value
        end

        # True if this session warms changes now (see #warm_changes).
        def warming?
          return false if @sandbox
          return true if Warming.always
          case @warm_changes
          when true then true
          when false then false
          else AUTO && @realtime && JIT.compiling?
          end
        end

        # Whether new graphs from console commands warm in the background
        # (see Warming): :auto (realtime sessions in live mode, the
        # bin/sound.rb console: scripts play their songs as written), true,
        # or false.
        attr_reader :warm_background

        # Sets #warm_background.
        def warm_background=(value)
          raise ArgumentError, "warm_background must be :auto, true, or false (got #{value.inspect})" unless [:auto, true, false].include?(value)
          @warm_background = value
        end

        # A new group hold (a WarmHold counting its builder; see
        # #with_group_hold): the graphs started while it is the context's
        # land together once the last one is built and warmed, where the
        # timeline stands then (a held start doesn't move an idle timeline:
        # Changes#timeline_idle?).  A form's first section lands this way
        # (form-start-1, the maintainer, 2026-11-21: "The first pad note
        # seems to be skipped when I start the tunnel vision demo": its
        # tracks, built one by one, landed past 1:1 and lost their first
        # notes).
        def group_hold
          WarmHold.new(self).tap(&:started!)
        end

        # Runs the block with +hold+ (from #group_hold) as the hold graphs
        # started on this thread join (see Session#add), then releases it
        # if its warm-ups are done (else the last one does).  Returns the
        # block's value.
        def with_group_hold(hold)
          Session.with_context_fields(group_hold: hold) { yield }
        ensure
          release_warm_hold(hold) if hold.finished!
        end

        # The last warm-ups (Warm values, oldest first).
        def warmed
          @warm_lock.synchronize { @warm_log.dup }
        end

        # True for a session made by #warm_sandbox.
        def sandbox?
          @sandbox
        end

        # A throwaway Session for warm-ups and rehearsals: this session's
        # tempo, meter, channels, rate, and buffer size, and copies of its
        # knobs (at their values), named racks, and clocks; never warming
        # itself.
        #
        # With +for_player+ (a player's, track's, or bus's name), only that
        # one's knobs and those of no owner are copied at once; another's is
        # copied when something asks for it by name (#sandbox_knob), as a cable
        # or a duck from another track does.  A set of 24 tracks has over a
        # thousand knobs: copying and then turning all of them (#warm_turns)
        # was most of what a warm-up made (line-garbage-1).
        def warm_sandbox(for_player: nil)
          t = @transport
          transport = Sequence::Transport.new(bpm: t.bpm, bar_length: t.bar_length)
          # (and its key map: a graph warmed here reads the key at its notes'
          # positions, as it will where it lands; Sequence::Keyed)
          transport.keys = t.keys
          output = NullOutput.new(channels: @channels, sample_rate: sample_rate, buffer_size: buffer_size, sleep: false)
          box = Session.new(output: output, transport: transport, channels: @channels, buffer_size: buffer_size, realtime: false, raise_errors: true, master_gain: 1)
          box.send(:sandbox!, others = {})
          knobs.each do |name, k|
            next others[name] = k if for_player && !name.equal?(for_player) && (owner = sound_owner(name)) && !owner.equal?(for_player)
            box.send(:copy_knob, name, k)
          end
          # (the named racks too, the same Rack values: a graph copy's
          # document says `rack(:dub)`, which loads from the session's racks;
          # racks-r3-2: every warm-up of a graph using a named rack failed
          # with "rack :dub isn't defined here")
          racks.names.each do |name|
            r = racks[name]
            box.racks.define(r) if r
          end
          box
        end

        private

        def init_warming
          @sandbox = false
          @uncopied = nil # (a sandbox's: { name => a knob it has no copy of yet })
          @warm_changes = :auto
          @warm_log = []
          @warm_lock = Mutex.new
          @warm_background = :auto
          @warm_given_up = nil # (#warm_given_up?: a block's time)
        end

        # Marks this session as a sandbox, which never warms (see
        # #warm_sandbox), +uncopied+ the knobs ({ name => knob }) it copies
        # when they are asked for.
        def sandbox!(uncopied = nil)
          @sandbox = true
          @uncopied = uncopied
          @warm_changes = false
        end

        # A copy of another Session's knob +k+ here, as +name+, at its value.
        def copy_knob(name, k)
          sp = k.spec
          # (and whether it may leave its range: a cell at the code's
          # attack of 0 on its exponential range from 0.1 ms, clamp:
          # false; live knobs M3b, every track's inner numbers)
          return knob(name, sp.choice(k.value), range: sp.param.range, takeover: sp.takeover, smooth: sp.smooth) if sp.choices?
          knob(name, k.value, range: sp.range, curve: sp.curve, unit: sp.unit, takeover: sp.takeover, smooth: sp.smooth, clamp: sp.param ? sp.param.clamp : true)
        end

        # In a sandbox, the copy of the knob +name+ that #warm_sandbox left
        # until now, or nil.
        def sandbox_knob(name)
          k = @uncopied&.delete(name) or return nil
          copy_knob(name, k)
        end

        # Warms bus +name+'s new chain (built from +block+ as +chain+)
        # before it lands, expected at +at+ (see Warming).
        def warm_bus_chain(name, block, chain, at)
          return if chain.bypass? || !warming?
          warm(:bus, name, chain.nodes, at) { |box, land, later, live|
            box.bus(name, start_time: land, &block)
            next :built if warm_shares?(pending_nodes(box, :bus), live)
            # (a new bus runs on silence until something is sent to it)
            box.add(warm_noise, name: :warm_to, start_time: later, to: name)
            box.add(warm_noise, name: :warm_send, start_time: later, send: { name => 0.5 })
            # (and a send's change landing: a feed usually follows a new bus)
            box.feed(:warm_to, name, 0.5, start_time: later + box.transport.whole_notes_of(WARM_BUFFERS / 4 * Rational(box.buffer_size, box.sample_rate)))
            :played
          }
        end

        # Warms a new master +chain+ (from +block+ and +preset+) before it
        # lands, expected at +at+ (see Warming).
        def warm_master_chain(block, preset, chain, at)
          return if chain.bypass? || !warming?
          warm(:master, :master, chain.nodes, at) { |box, land, _, live|
            box.master(preset, start_time: land, &block)
            next :built if warm_shares?(pending_nodes(box, :master), live)
            box.add(warm_noise, name: :warm_mix, start_time: 0r)
            :played
          }
        end

        # Warms graph +nodes+ (the output nodes of a graph #add is about to
        # start as +name+) before it lands, expected at +at+, playing a
        # copy built by +copy+ (a Proc; see Warming), else one from the
        # graph's recipe.
        #
        # With +background+ (a WarmHold), a warm-up that runs (not one
        # known or skipped) runs on its own thread, counted in the hold;
        # returns the hold then, else nil.  +found+: the graph's nodes,
        # when listed already (Session#graph_nodes).
        #
        # With +carry+ (a rebuild that takes over the playing graph's
        # running state: `fx`, `bind`, a build knob's turn), the copy is
        # replaced by a second one the same way (kind :carry; see
        # #warm_carry), so what lands was compiled whichever way it lands.
        def warm_graph(name, nodes, copy, at, background: nil, found: nil, carry: false)
          return unless warming?
          pname = name.is_a?(Symbol) ? name : :warm
          again = nil
          land_on = ->(box) {
            warm_carry(box, pname, again) if again
            warm_spill(box, pname)
          }
          w = warm(carry ? :carry : :graph, name, nodes, at, background: background, spill: land_on, found: found) { |box, land, _, live|
            again = nil
            # (both copies built here, where branches they make on live
            # nodes are collected; from one seed, so the second is the
            # first's twin, as a carrying rebuild is)
            make = -> {
              built = Internal.with_private_rng(0) { copy ? copy.call : recipe_copy(nodes) }
              built && Playable.graph(built, sample_rate: box.sample_rate)
            }
            made = [make.call]
            # (a patch block that builds only once warms without the carry)
            if carry && made[0]
              begin
                second = make.call
                made << second if second
              rescue LockOrderError
                raise
              rescue StandardError
                nil
              end
            end
            next [:failed, 'no recipe'] unless made[0]
            next :built if warm_shares?(made.flat_map { |g| GraphNode.graphs(g.nodes) }, live)
            box.add(warm_noise, name: :warm_other, start_time: 0r)
            box.add(made[0], name: pname, start_time: land)
            again = made[1]
            :played
          }
          w.equal?(background) ? background : nil
        end

        # Buffers a graph's warm-up plays after its copy's state is carried
        # (see #warm_carry): the handover's crossfade and what follows it.
        CARRY_BUFFERS = 6

        # Replaces the copy playing as +name+ in sandbox +box+ by +graph+,
        # its twin, carrying its running state in the middle of a buffer, as
        # the live rebuild will (Session::Carry; typed-lines-1: `fx :x, ...`
        # on a playing track landed in a block that compiled 1,600 blocks of
        # Carry's and every node class's snapshot code, ~0.1 s on the render
        # thread, a dropout every time, since warm-ups only ever started and
        # spilled graphs).  Waits (up to a bar) for a Synth voice to sound,
        # so there are notes to carry.
        def warm_carry(box, name, graph)
          warm_carry_exercise
          warm_until_sounding(box, name)
          Session.with_context(session: box) {
            box.add(graph, name: name, start_time: box.transport.position + warm_mid_buffer(box), carry: true, spill: true)
          }
          CARRY_BUFFERS.times { box.process_buffer }
        end

        # Plays sandbox +box+ until a Synth voice of player +name+ sounds,
        # for up to a bar.
        def warm_until_sounding(box, name)
          bar = (box.transport.frames_of(box.transport.bar_length, box.sample_rate) / box.buffer_size.to_f).ceil
          bar.times do
            break if box.send(:voices_sounding?, name)
            box.process_buffer
          end
        end

        # Half a buffer of sandbox +box+, in whole notes (where warm-ups
        # land their changes: inside a buffer, as bar lines do).
        def warm_mid_buffer(box)
          box.transport.whole_notes_of(Rational(box.buffer_size, box.sample_rate)) / 2
        end

        # Seconds a one-shot's warm-up plays on after its clips end.
        GRAPH_END_SECONDS = 1.2

        # True if the clips of a graph (+nodes+, or +found+: all its nodes)
        # all end, within GRAPH_END_BARS (a demo phrase, a one-shot line).
        def warm_one_shot?(nodes, found)
          clips = (found || nodes.flat_map { |n| n.graph }).grep(MIDI::ClipSource)
          longest = @transport.bar_length * GRAPH_END_BARS
          !clips.empty? && clips.none? { |c| c.looping? || c.clip.length > longest }
        end

        # Plays a copy of a one-shot graph (set up in a sandbox by the
        # block, as in #warm) until its notes have run out: there its voices
        # play unfused and are taken down, code nothing before it runs
        # (dropouts-real-1: the first AUDITION of a session compiled 3,000
        # blocks in the buffer where its phrase ended, 100 ms on a Ryzen
        # 7950X, the longest dropout of the maintainer's evening).  Once per
        # signature, apart from the graph's own (a loop of the same
        # instrument never ends).  The change doesn't wait for it: a
        # realtime session runs it on a thread of its own once the change
        # may land.
        def warm_end(name, nodes, at, live, found, &setup)
          return unless warm_one_shot?(nodes, found)
          return if Warming.known!(Warming.signature(:end, buffer_size, nodes, found))

          stale = []
          worker = warm_worker { warm_round(:end, name, at, 0, live, stale, ->(box) { play_to_end(box, name) }, &setup) }
          finish = -> {
            begin
              worker.join
            rescue LockOrderError => e
              warn "#{e.class}: #{e.message} (warming the end of #{name.inspect})"
            rescue StandardError
              nil
            ensure
              drop_stale(stale)
            end
          }
          return finish.call unless @realtime

          Thread.new {
            Thread.current.report_on_exception = false
            Thread.current.name = 'mb-sound-warm-wait'
            finish.call
          }
          nil
        end

        # Plays sandbox +box+ until the clips of its player +name+ have
        # ended, and GRAPH_END_SECONDS more.
        def play_to_end(box, name)
          name = :warm unless name.is_a?(Symbol)
          player = box.instance_variable_get(:@players).each_value.find { |p| p.name == name && p.current? } or return
          clips = player.timeline_nodes.grep(MIDI::ClipSource)
          stop = box.transport.position + box.transport.bar_length * (GRAPH_END_BARS + 1)
          box.process_buffer until clips.all?(&:ended?) || box.transport.position >= stop
          (GRAPH_END_SECONDS * box.sample_rate / box.buffer_size).ceil.times { box.process_buffer }
        end

        # Buffers a graph's warm-up plays after its copy spills (see
        # #warm_spill).
        SPILL_BUFFERS = 16

        # Spills the copy playing as +name+ in sandbox +box+ (see
        # #warm_graph): a stand-in replaces it with spill: true in the
        # middle of a buffer, so the copy's clips go silent with its voices
        # choked and it rings out under the stand-in (Session#add_now,
        # Tails), as the live graph will when a new instrument or a
        # rebuild replaces it (load-lag-1: the first spill in a session
        # compiled the choke path in the landing buffer, 13-29 iseqs, 30-42
        # ms).  It waits (up to a bar) for a Synth voice to sound, so the
        # choke has voices to stop.  Then plays SPILL_BUFFERS buffers.
        # Does nothing if the copy has no clip sources (it would crossfade
        # instead).
        def warm_spill(box, name)
          warm_spill_exercise
          return unless box.send(:spillable_name?, name)
          warm_until_sounding(box, name)
          at = box.transport.position + warm_mid_buffer(box)
          # (with the knobs turning there, as a patch block typed again turns
          # its instrument's param knobs where it lands: TrackKnobs)
          warm_turns(box, at)
          box.add(warm_noise, name: name, start_time: at, spill: true)
          SPILL_BUFFERS.times { box.process_buffer }
        end

        # Turns every knob of sandbox +box+ (its copies of the session's
        # knobs and the spill exercise's) to another value at timeline
        # position +at+, landing with their declick glides (see
        # #warm_spill).
        def warm_turns(box, at)
          box.knobs.each do |kname, k|
            sp = k.spec
            lo = sp.range.begin.to_f
            hi = sp.range.end.to_f
            v = k.value.to_f
            box.turn(kname, (v - lo).abs > (hi - v).abs ? lo + (hi - lo) * 0.25 : lo + (hi - lo) * 0.75, start_time: at)
          rescue StandardError
            next
          end
        end

        # Spills in a process's spill exercise (see #warm_spill_exercise):
        # more than MB::Sound::JIT's call threshold (5), so the code a spill
        # runs once per spilled graph or voice compiles.
        SPILL_EXERCISES = 6

        # Once per process, on a graph warm-up's thread: a small clip-driven
        # Synth (three-note chords) spilled by the next one SPILL_EXERCISES
        # times in a sandbox, so the spill's code that runs once per graph
        # or voice (the landing's spill branch, the ring's start, the clip
        # sources' choke, the allocator's chokes, the all-sound-off events)
        # has been called often enough to compile before a live spill
        # (load-lag-1: one spill per warm-up round left the allocator's
        # #choke and the CC events to compile in the live landing buffer).
        def warm_spill_exercise
          return if Warming.spill_exercised!
          box = exercise_sandbox
          clip = MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3], [MB::Sound::D3, MB::Sound::F3, MB::Sound::A3]).n8.loop
          # (param knobs of both scales, read by the voices and turned
          # where each spill lands, as a new instrument's are)
          cut = box.knob(:"warm/cutoff", 2000, range: 20..20_000, curve: :exp)
          mix = box.knob(:"warm/mix", 0.5, range: 0.0..1.0)
          voice = proc { |v| v.hz.saw.lp4(cut, resonance: 0.2).at(0.1) * v.amp_env(0.002, 0.05, 0.6, 0.05) * mix }
          GraphNode::Recipe.quietly {
            box.add(clip.synth(voices: 3, &voice), name: :warm_spill, start_time: 0r)
            4.times { box.process_buffer }
            SPILL_EXERCISES.times do
              at = box.transport.position + warm_mid_buffer(box)
              warm_turns(box, at)
              box.add(clip.synth(voices: 3, &voice), name: :warm_spill, start_time: at, spill: true)
              4.times { box.process_buffer }
            end
          }
        ensure
          box&.close
        end

        # A sandbox for an exercise: this session's size, rate, and tempo,
        # none of its knobs or racks (see #warm_sandbox).
        def exercise_sandbox
          box = Session.new(output: NullOutput.new(channels: @channels, sample_rate: sample_rate, buffer_size: buffer_size, sleep: false),
                            transport: Sequence::Transport.new(bpm: @transport.bpm, bar_length: @transport.bar_length), channels: @channels,
                            buffer_size: buffer_size, realtime: false, raise_errors: true, master_gain: 1)
          box.send(:sandbox!)
          box
        end

        # Rounds of a process's carry exercise (see #warm_carry_exercise),
        # seven landings each: past MB::Sound::JIT's call threshold (5), and
        # each kind of handover once more after it (six rounds took twice
        # as long, 1.7 s of CPU, for 25 fewer blocks at a landing).
        CARRY_EXERCISES = 2

        # How many times it turns a number of voices.
        VOICE_TURNS = 6

        # About how long the carry exercise takes (see #warm_estimate).
        CARRY_EXERCISE_SECONDS = 1.25

        # Once per process (the console's MB::Sound.warm_up, else a carrying
        # graph's first warm-up): a small chord Synth rebuilt in a sandbox
        # with each kind of handover a carry has (Session#add_now), so the
        # code that runs once per landing has been called often enough to
        # compile: an effect added (crossfaded), the same effect again (a
        # cut), another in its place (the old one spills), none (its tail
        # spills), and more voices, then one (the others
        # spill), and voices that hold less (they hand over in the synth).  Then
        # voices that join and leave as their number is turned (Synth::Growth):
        # the first turn of a session took 17 ms of the render thread.
        def warm_carry_exercise
          return if Warming.carry_exercised!
          box = exercise_sandbox
          clip = MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3], [MB::Sound::D3, MB::Sound::F3, MB::Sound::A3]).n8.loop
          thin = proc { |v| v.hz.saw.lp4(1500, resonance: 0.2) * v.amp_env(0.002, 0.05, 0.6, 0.05) * 0.1 }
          voice = proc { |v| (v.hz.saw.lp4(1500, resonance: 0.2) + v.hz.sine) * v.amp_env(0.002, 0.05, 0.6, 0.05) * 0.1 }
          room = ->(g) { g.reverb(:room, mix: 0.2) }
          landings = [[room, 3], [room, 3], [->(g) { g.delay(0.01, feedback: 0.3) }, 3], [->(g) { g }, 3], [->(g) { g }, 5], [->(g) { g }, 1], [->(g) { g }, 3, thin]]
          GraphNode::Recipe.quietly {
            box.add(clip.synth(voices: 3, &voice), name: :warm_carry, start_time: 0r)
            4.times { box.process_buffer }
            CARRY_EXERCISES.times do
              landings.each do |fx, voices, other|
                box.add(fx.(clip.synth(voices: voices, &(other || voice))), name: :warm_carry, start_time: box.transport.position + warm_mid_buffer(box), carry: true, spill: true)
                3.times { box.process_buffer }
              end
            end
            # (values spread over the count: each turn builds them all again, and
            # the old ones leave as soon as they are quiet)
            turned = clip.synth(voices: 3) { |v| v.hz.saw.lp4(MB::Sound.per_voice(900.0..1500.0)) * v.amp_env(0.002, 0.02, 0.6, 0.01) * 0.1 }
            box.add(turned, name: :warm_voices, start_time: box.transport.position + warm_mid_buffer(box))
            3.times { box.process_buffer }
            VOICE_TURNS.times { |i| turned.exercise_voices([5, 3][i % 2]) { box.process_buffer } }
          }
        ensure
          box&.close
        end

        # The WarmHold for a new graph #add starts now, or nil to warm it
        # where the command runs (see Warming): the console command's hold
        # (one per command) on a session that warms in the background,
        # outside scheduled blocks and replays.
        def warm_hold_for_add
          return nil unless warming?
          return nil unless @warm_background == true || (@warm_background == :auto && @realtime && MB::Sound.live?)
          context = Session.context
          return nil if context&.time_for(self) || context&.replaying? || context&.batch
          group = context&.command
          return WarmHold.new unless group && group.session.equal?(self)
          group.warm_hold ||= WarmHold.new
        end

        # The group hold graphs #add starts now join (see #group_hold), or
        # nil.
        def group_hold_for_add
          hold = Session.context&.group_hold
          hold if hold&.session.equal?(self)
        end

        # Lets the changes held by +hold+ land (on the warm-up thread, when
        # its last warm-up is done): a change whose time has passed is
        # re-timed by its Proc (the launch point's next alignment from now).
        def release_warm_hold(hold)
          # (a start re-timed below lands at another position than the one
          # its generator clips were made ahead for: they make what their
          # first reads need there too, now, outside the render lock;
          # #prepare_clips, bg-latency-2)
          hold.changes.each do |c, retime|
            prepare_clips(c.starts, retime.call.to_r) if c.starts && c.time < @transport.position
          end

          @render_lock.synchronize {
            hold.changes.each do |c, retime|
              next unless @changes.include?(c) # (cancelled or undone meanwhile)
              next unless c.time < @transport.position

              t = retime.call.to_r
              t = @transport.position if t < @transport.position
              @changes.delete(c)
              c.given += t - c.time if c.given # (a lead keeps its distance)
              c.time = t
              queue_change(c)
              c.entry = @journal.add(c.entry.with(lands: stamp(t)))
            end
            hold.release!
          }
        end

        # The nodes of the graphs sandbox +box+'s changes of +kind+ wait
        # to start.
        def pending_nodes(box, kind)
          box.instance_variable_get(:@changes).select { |c| c.kind == kind }.flat_map { |c| c.graph&.graph || [] }
        end

        # A copy of the graph whose outputs are +nodes+ from its recipe, or
        # nil if it has none (or the recipe can't be loaded back).  The copy
        # is the graph's document, as saving writes it: its header declares
        # the Session knobs it reads (racks-r3-2: a graph reading
        # `knob(:busy)` printed only the body, whose `knob(...)` the loader
        # refuses outside the header, so its warm-up failed; SessionFuzz
        # seeds 36 and 78), and named racks load from the sandbox's copies
        # (see #warm_sandbox).  A library instrument's document asks for the
        # notes it plays: it gets the clip this graph plays (`bg :x,
        # L.inst.init` failed its warm-up; dropouts-real-1).
        def recipe_copy(nodes)
          root = nodes.length == 1 ? nodes[0] : GraphNode::Channels.new(nodes)
          return nil unless root.respond_to?(:to_ruby) && GraphNode::Recipe.record_of(nodes[0])
          text = GraphIO.dump(root)
          return nil if text.include?('FIXME')
          return GraphIO.load(text) unless text.match?(/^inputs midi: :notes$/)

          clips = nodes.flat_map { |n| n.graph.grep(MIDI::ClipSource) }.map(&:clip).uniq(&:object_id)
          clips.length == 1 ? GraphIO.load(text, inputs: { midi: clips[0] }) : nil
        end

        # The least time a scheduled block's warm-up must leave before
        # the block's time, as a multiple of the last warm-up of its kind
        # (else it is skipped: a late block lands its changes late).  The
        # rest is for what the block still builds after it: a warm-up let
        # start whenever it was expected to end in time left 0.25 s, and a
        # scene of five tracks lost two (review of warm-wait-1).
        WARM_MARGIN = 2

        # The time a warm-up of a kind not done yet is expected to take
        # (seconds; see WARM_MARGIN).
        WARM_GUESS = 0.5

        # Runs a warm-up of +kind+ for +name+ (see Warming), whose change
        # is expected to land at timeline position +at+ (or nil): the block gets
        # the sandbox (current while it runs), the timeline position where
        # its change should land (inside the buffer after WARM_LEAD
        # buffers, so the code that runs while a change waits and where it
        # lands is compiled by then: a change landing on the sandbox's
        # first buffer left the landing paths to compile live), and a
        # position half of WARM_BUFFERS later (where a bus's stand-in
        # senders start), and sets it up, returning
        # :played (then WARM_LEAD + WARM_BUFFERS buffers play), :built, or
        # [:failed, reason].  Notes and returns the Warm.
        #
        # With +background+ (a WarmHold), the warm-up thread isn't joined:
        # it releases the hold when it and the hold's other warm-ups are
        # done, and the hold is returned (see Warming).
        def warm(kind, name, nodes, at, background: nil, spill: nil, found: nil, &setup)
          # (never stall a render thread; an offline render runs scheduled
          # blocks holding the render lock, so the warm-up thread never
          # takes it: see Changes::RenderLock)
          return note_warm(Warm.new(kind: kind, name: name, ms: 0.0, result: :skipped, reason: 'the render lock is held')) if @realtime && @render_lock.mon_owned?
          t0 = MB::U.clock_now
          if !Warming.always && (left = scheduled_time_left)
            why =
              if warm_given_up?
                'its block had gone on without an earlier one'
              elsif left < WARM_MARGIN * warm_estimate(kind)
                format('%.2f s before the block\'s time', left)
              end
            return note_warm(Warm.new(kind: kind, name: name, ms: 0.0, result: :skipped, reason: why)) if why
          end
          sig = Warming.signature(kind, buffer_size, nodes, found)
          if Warming.known!(sig) && !Warming.always
            warm_end(name, nodes, at, warm_node_set(nodes, found), found, &setup) if kind == :graph
            return note_warm(Warm.new(kind: kind, name: name, ms: (MB::U.clock_now - t0) * 1000, result: :known, reason: nil))
          end

          result = reason = nil
          live = warm_node_set(nodes, found)
          stale = [] # (branches the copies made on live Tees: see #warm_round)
          worker = warm_worker {
            { carry: CARRY_ROUNDS, bus: CHAIN_ROUNDS, master: CHAIN_ROUNDS }.fetch(kind, WARM_ROUNDS).times do |round|
              result, reason = warm_round(kind, name, at, round, live, stale, spill, &setup)
              break unless result == :played
            end
          }
          if background
            background.started!
            Thread.new {
              Thread.current.report_on_exception = false
              Thread.current.name = 'mb-sound-warm-wait'
              begin
                worker.join
              rescue LockOrderError => e
                result = :failed
                reason = "#{e.class}: #{e.message}"
                warn "#{reason} (warming #{kind} #{name.inspect})"
              rescue StandardError
                nil
              ensure
                drop_stale(stale)
                note_warm(Warm.new(kind: kind, name: name, ms: (MB::U.clock_now - t0) * 1000, result: result || :failed, reason: reason))
                release_warm_hold(background) if background.finished!
                warm_end(name, nodes, at, live, found, &setup) if kind == :graph && result == :played
              end
            }
            return background
          end
          error = nil
          gave_up = false
          begin
            unless join_in_time(worker)
              gave_up = true
              @warm_given_up = Session.context.time
              finish_later(worker, stale) { |e|
                ended = e ? :failed : result || :failed
                note_warm(Warm.new(kind: kind, name: name, ms: (MB::U.clock_now - t0) * 1000, result: ended == :played ? :late : ended, reason: e ? "#{e.class}: #{e.message}" : reason))
                warm_end(name, nodes, at, live, found, &setup) if kind == :graph && ended == :played
              }
              return note_warm(Warm.new(kind: kind, name: name, ms: (MB::U.clock_now - t0) * 1000, result: :skipped,
                                        reason: format('still running %.2f s before the block\'s time, which went on without it', scheduled_time_left || 0)))
            end
          rescue LockOrderError => e
            error = e
          ensure
            # (on this thread, which may hold the render lock already; or
            # by #finish_later)
            drop_stale(stale) unless gave_up
          end
          w = note_warm(Warm.new(kind: kind, name: name, ms: (MB::U.clock_now - t0) * 1000, result: error ? :failed : result, reason: error ? "#{error.class}: #{error.message}" : reason))
          MB::Sound.live_error(error) if error
          warm_end(name, nodes, at, live, found, &setup) if kind == :graph && result == :played
          w
        end

        # A warm-up's thread, running the block (see Warming).
        def warm_worker
          worker = Thread.new {
            Thread.current.report_on_exception = false
            Thread.current.name = 'mb-sound-warm'
            Thread.current[:mb_sound_warming_for] = self
            # (a copy nobody hears says nothing of where its branches were made)
            GCQuiet.during { Internal.strictly { Internal.with_private_rng(0) { Internal.one_trace { yield } } } }
          }
          worker.priority = WARM_PRIORITY
          MB::Sound::UI::Yielding.join(worker, render: render_thread) if defined?(MB::Sound::UI::Yielding) # (a sandbox render: hands the GVL to the render thread; ui-perf-2)
          worker
        end

        # Seconds of the timeline that a scheduled block keeps for its own
        # work after a warm-up (see #warm_landing).
        WARM_LANDING = 0.25

        # What a scheduled block with +left+ seconds left keeps of them as a
        # warm-up starts: WARM_LANDING, at most half.  A warm-up starts only
        # if it is expected to end before that (#warm).
        def warm_landing(left)
          MB::M.min(WARM_LANDING, left / 2)
        end

        # True once the scheduled block running on this thread has gone on
        # without a warm-up: it skips its others, whose copies would play
        # beside the one still running and take what it kept for its own work
        # (five new tracks in a scene: the fifth missed its bar).
        def warm_given_up?
          !@warm_given_up.nil? && @warm_given_up == Session.context&.time_for(self)
        end

        # Called as a scheduled block starts (Scheduler#run): it may have the
        # time of an earlier one (after a seek back).
        def warm_block_starts
          @warm_given_up = nil
        end

        # How often #join_in_time looks at the timeline, in seconds.
        WARM_JOIN_POLL = 0.01

        # Waits for warm-up thread +worker+: true once it is done, false when
        # a scheduled block that waits here has only WARM_LANDING left before
        # its time.  A warm-up mustn't cost its change the bar, and how long it
        # was expected to take (#warm) is a guess: tunnel_vision's riser came
        # 115 ms late behind one on a busy machine.  By the timeline, which is
        # what the change lands on.  A render's stands still meanwhile, so it
        # waits to the end, as do a line typed at the console and
        # Warming.always.
        def join_in_time(worker)
          left = scheduled_time_left if @realtime && !Warming.always
          keep = left && warm_landing(left)
          until worker.join(left && WARM_JOIN_POLL)
            return false if left && scheduled_time_left < keep
          end
          true
        end

        # Lets warm-up thread +worker+ end by itself, before its next round
        # (#warm_round), then destroys its +stale+ branches and calls the block
        # with the error that ended it, if any.
        def finish_later(worker, stale)
          worker[:mb_sound_warm_stop] = true
          Thread.new {
            Thread.current.name = 'mb-sound-warm-wait'
            error = nil
            begin
              worker.join
            rescue StandardError => e
              error = e
            ensure
              drop_stale(stale)
              yield error
            end
            # (as for one that was waited for; not live, the thread reports it)
            MB::Sound.live_error(error) if error.is_a?(LockOrderError)
          }
        end

        # Seconds a warm-up of +kind+ is expected to take: the last one's
        # time (WARM_GUESS before one).  A :carry one before any was played
        # takes about twice a :graph one's (two copies, played in turn), and
        # the carry exercise's time if the process hasn't run it.
        def warm_estimate(kind)
          last = ->(k) { @warm_lock.synchronize { @warm_log.reverse_each.find { |w| w.kind == k && w.result == :played } } }
          seconds = last.(kind)&.ms&./(1000.0)
          return seconds || WARM_GUESS unless kind == :carry

          seconds ||= 2 * warm_estimate(:graph)
          Warming.carry_exercised? ? seconds : seconds + CARRY_EXERCISE_SECONDS
        end

        # Destroys the branches warm-up copies made on live Tees (see
        # #warm_round), under the render lock, on the thread that waited
        # for the warm-up thread.
        def drop_stale(stale)
          @render_lock.synchronize { stale.each(&:destroy) } unless stale.empty?
        end

        # One round of #warm for +name+ in a new sandbox, its timeline placed so the
        # change lands at +at+ (when there is room for the lead), with
        # +live+ the live graph's nodes (see #warm_node_set).  Branches the
        # copy made on live nodes (a node its block captured; the copy is
        # then only built, or fails to load) are added to +stale+, for the
        # thread that waits for the warm-up to destroy (#drop_stale), so
        # the live Tees stay in lockstep.  Returns the result and reason.
        # Raises LockOrderError if the warm-up took the session's render
        # lock (Changes::RenderLock).
        def warm_round(kind, name, at, round, live, stale, spill = nil)
          return [:played, 'its last round left out: its change had gone on'] if Thread.current[:mb_sound_warm_stop]

          box = warm_sandbox(for_player: name)
          copy_clocks(box)
          # (inside a buffer, as changes landing on a bar line do, and
          # where the change is expected to land live, so clips that
          # follow the timeline start where they will: mid-loop, say)
          per_buffer = box.transport.whole_notes_of(Rational(box.buffer_size, box.sample_rate))
          lead = (WARM_LEAD + 1/2r) * per_buffer
          land = at && at > lead ? at : lead
          box.transport.seek(land - lead)
          later = land + WARM_BUFFERS / 2 * per_buffer
          result = error = nil
          made = GraphNode::Tee.collect_branches {
            result = begin
              Session.with_context(session: box) { yield box, land, later, live }
            rescue LockOrderError => e
              error = e
            rescue StandardError, ScriptError => e
              [:failed, "#{e.class}: #{e.message.lines.first&.chomp}"]
            end
          }
          made.each_key { |b| stale << b if b.reader && live.include?(b.owner_tee) }
          raise error if error
          result, reason = result if result.is_a?(Array)
          if result == :played
            after = WARM_BUFFERS
            if (kind == :graph || kind == :carry) && round == 0
              # (a graph's notes: half a bar reaches a clip's next notes,
              # voices reused and released, as Arrangement#warm_up plays;
              # the second round only needs the graph's first buffers)
              bar = box.transport.frames_of(box.transport.bar_length, box.sample_rate)
              after = MB::M.max(after, (bar * GRAPH_BARS / box.buffer_size).ceil)
            end
            (WARM_LEAD + after).times { box.process_buffer }
            # (then the copy spills, as it will when something replaces
            # it live: see #warm_spill)
            spill&.call(box)
          end
          [result, reason]
        rescue LockOrderError
          raise
        rescue StandardError, ScriptError => e
          [:failed, "#{e.class}: #{e.message.lines.first&.chomp}"]
        ensure
          box&.close
        end

        # Where a change at LaunchPoint +point+ (or +start_time+) would
        # land if issued now, for placing a warm-up (looping clips' grid
        # left out: a prediction, never the change's time, which is taken
        # after the warm-up).
        def warm_time(point, start_time)
          return nil unless warming?
          start_time ? start_time.to_r : launch_time(point, [])
        rescue StandardError
          nil
        end

        # Seconds of timeline left before the time of the scheduled block
        # running on this thread for this session (nil outside one).
        def scheduled_time_left
          time = Session.context&.time_for(self) or return nil
          @transport.seconds_of(time.to_r - @transport.position).to_f
        end

        def note_warm(w)
          @warm_lock.synchronize {
            @warm_log << w
            @warm_log.shift while @warm_log.length > WARM_LOG
          }
          w
        end

        # Gives sandbox +box+ this session's clocks (speeds that follow a
        # node become 1).
        def copy_clocks(box)
          clocks.each do |name, c|
            box.define_clock(name, c.base, speed: c.speed.is_a?(Numeric) || c.speed.is_a?(Symbol) ? c.speed : 1)
          end
        end

        # A stand-in player for warm-ups: noise at WARM_LEVEL.
        def warm_noise
          GraphNode::Recipe.quietly { MB::Sound.noise.at(WARM_LEVEL) }
        end

        # The nodes of the graphs of +nodes+, as a Hash compared by
        # identity (numbers left out).
        def warm_node_set(nodes, found = nil)
          set = {}.compare_by_identity
          (found || GraphNode.graphs(Array(nodes))).each { |n| set[n] = true unless n.is_a?(Numeric) }
          set
        end

        # True if any of +copy+ (an Array of nodes) is in +live+ (see
        # #warm_node_set).
        def warm_shares?(copy, live)
          copy.any? { |n| live.include?(n) }
        end
      end
    end
  end
end
