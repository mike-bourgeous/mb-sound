module MB
  module Sound
    class Session
      # Master effects for a Session: a chain of graph nodes that the whole
      # mix runs through before it reaches the output and taps (see #master).
      #
      # A new chain takes over from the old one at its start time.  By
      # default the old chain "spills over": from that sample on it gets
      # silence instead of the mix, so reverb and delay tails ring out
      # naturally while the new chain processes everything after the switch.
      # The old chain is dropped once it is quiet (or after
      # MAX_TAIL_SECONDS).  A +:fade+ crossfades the two chains' outputs
      # instead, both fed the mix; 0 cuts over on the switch sample.
      module Master
        # (A tail counts as ended once it has stayed below QuietRun::QUIET,
        # -90 dB, for QuietRun::QUIET_SECONDS.)

        # The longest a replaced chain may spill over, or #render may add
        # after the last player stops.
        MAX_TAIL_SECONDS = 10

        # Seconds to fade out a spillover tail that reaches MAX_TAIL_SECONDS.
        TAIL_FADE_SECONDS = 0.1

        # Processing load (fraction of the buffer's time) above which chains
        # are switched with a cut instead of running two chains at once.
        OVERLOAD = 0.6

        # The name of the master trim knob (see #master_trim_knob!).
        TRIM = :"master/trim"

        # Undo subject of the master chain's changes (subject :master): its
        # Undo::MasterState.
        MasterSubject = Data.define
        Undo.subject MasterSubject, snapshot: :master_undo_snapshot, restore: :restore_master_change, symbol: :master

        # A master effects chain.  +nodes+ has one node per channel (nil for
        # a bypass chain, which passes the mix through).  +mode+ is how it
        # takes over from older chains: :spill, :fade, or :cut.  +feeding+
        # is false once a newer chain has taken its input.  +gain+ and
        # +gain_step+ are its current output level and per-frame change.
        #
        # In the buffer where chains switch, +input_from+ and +input_until+
        # are the frames where the chain's input starts and stops, and
        # +ramp_from+ is the frame where its gain starts changing.
        #
        # +skip+ is the frame where a chain starts in its first buffer (nil
        # after it, or when it starts on the buffer's first frame): it is
        # sampled from there, so its state (softclip's ADAA and half-sample
        # allpass, filters) starts from its first real input, as for a
        # chain landing on a buffer edge (omnibus16: zeros before its start
        # primed it, 8 frames differing between buffer sizes).
        #
        # +read_to+ is the session frame a bus's chain has read its branches
        # of shared nodes up to (nil before its first span; see
        # Buses#bus_read_shared).
        #
        # +cpu+ is the seconds its nodes took since the terminal UI's feed
        # last read it (see UIFeed).
        #
        # +preset+ is the Mastering::Preset given to #master (nil for a
        # plain block), +mastering+ every preset built into the chain (also
        # `mix.master(:club)` inside a block), +capture+ what a render's
        # first pass records of it (see Mastering::Targeting), and +rng+ the
        # root random generator's state when it was built (for rebuilding
        # it with the same seeds).
        Chain = Struct.new(
          :block, :source, :nodes, :timeline_nodes, :description,
          :start, :launch, :started, :mode, :fade, :feeding, :gain, :gain_step,
          :tail_start, :quiet, :tail_done, :slow_warned, :loads,
          :input_from, :input_until, :ramp_from, :skip, :read_to, :cpu,
          :preset, :mastering, :capture, :rng,
          :container, # (the sound its numbers are knobs of; see Session::ChainSounds)
          :recipe, # (a slot content's recorded `slot` call; see GraphNode::Slot)
          :instance, # (a rack instance slot's content: the Rack applied; see Session::Slots)
          :ring, # (seconds the chains this one replaces by spill-over ring at most, nil for MAX_TAIL_SECONDS; slot swaps' ring:, racks-r3-2)
          :knob_readers, # (a reader of each knob its nodes read, or nil; see WireOrder#knob_readers_of)
          :max_tail, # (seconds this chain's spill-over tail rings at most, nil for MAX_TAIL_SECONDS; see Handover.start)
          :label, # ('master' or its bus's name; nil for a slot's)
          :bad_warned, # (true once its bad numbers were reported; BadNumbers)
          keyword_init: true
        ) do
          def bypass?
            nodes.nil?
          end

          # The Synths in the chain (Session#align_grids), listed as it is
          # built, so that the render thread doesn't walk the graph.
          def synths
            @synths ||= (nodes ? GraphNode.graphs(nodes).uniq.grep(MB::Sound::Synth) : []).freeze
          end

          # The frames this chain hears its input late: how far its nodes
          # read ahead of their output (a #resample's filter lookahead; see
          # GraphNode::ReadAhead), 0 for most chains.  The same at any
          # buffer size.  A track playing the same graph reads its sources
          # ahead instead and isn't late (fix-bus-resample-1).
          def latency
            source.read_ahead
          end

          # The chain's nodes as one graph (a ChainGraph, the same object
          # for the chain's life), for the shared-node bookkeeping of
          # Strip#span_graphs and Strip#catch_up_waiting.
          def chain_graph
            @chain_graph ||= ChainGraph.new(self)
          end
        end

        # A master chain's nodes as one graph: #graph lists every node
        # upstream of them (none for a bypass, or a chain bypassed after an
        # error).  Running chains count as Session graphs for sleeping,
        # kept, and waiting players' shared nodes, and a chain waiting to
        # start keeps its branches of nodes it shares with them in step
        # (see Strip#catch_up_waiting; fixes-12).  Bus chains do the same,
        # and a sleeping bus's chains read their shared branches like a
        # sleeping player (fixes-13; see Buses#bus_read_shared):
        # +asleep_reads+ caches Strip#asleep_reads, and #input is the graph
        # itself (Strip#asleep_reads takes a player-like object).
        ChainGraph = Struct.new(:chain, :asleep_reads) do
          def input
            self
          end

          # The nodes at the chain's output, as a player's input gives its
          # graph's (UI::Inspect.roots).
          def nodes = chain.nodes || []

          def knob_readers = chain.knob_readers
          def knob_readers=(list)
            chain.knob_readers = list
          end

          def graph(include_tees: true)
            nodes = chain.nodes
            return [] if nodes.nil?

            nodes.uniq(&:__id__).flat_map { |n| n.graph(include_tees: include_tees) }.uniq
          end
        end

        # Sets the master effects chain, which starts at the same launch
        # points as #add (the next bar by default while anything is playing).
        # With no block, the mix passes through unchanged (bypass).  Returns
        # a description of the chain.
        #
        # A block with one parameter gets the whole mix as a channel bundle
        # (GraphNode::Channels), so most methods run on every channel (e.g.
        # `mix.softclip`) while multichannel methods like #reverb take all of
        # them.  A block with one parameter per channel (or a splat) gets each
        # channel separately.  Either returns a bundle, an Array with one node
        # per channel, or a single node for every channel.
        #
        # +:fade+ - nil (default) to let the old chain's tails spill over,
        #           a number of bars to crossfade, or 0 to cut over.
        #
        # A mastering preset (+preset+: :club, :streaming, :quiet, :vinyl,
        # or a Mastering::Preset, with +options+; see Mastering) ends the
        # chain: the block's result (or the mix, without a block) runs
        # through it.
        #
        # Examples:
        #     session.master { |mix| mix.softclip(0.5, 0.95) }
        #     session.master { |l, r| [l, r.delay(0.01)] }
        #     session.master(:club, lufs: -9)
        #     session.master(:streaming) { |mix| mix.reverb(:hall, wet: -14.db) }
        #     session.master # bypass
        #
        # An effect rack instead of a preset (+preset+: a Rack, its name, or
        # a library effect; see MasterRack) runs the mix through the rack:
        #     session.master(:glue)
        #     session.master(arack { |sig| sig.hp1(30).softclip })
        #
        # The chain's knobs join the Session (rack knobs as :"glue/cut"; see
        # Knobs#adopt_knobs), so `turn` reaches them.
        #
        # The change goes through the change queue (see Changes), so several
        # master changes can wait for different times.
        def master(preset = nil, at: nil, on: nil, in: nil, fade: nil, start_time: nil, description: nil, **options, &block)
          raise IOError, 'Session is closed' if @closed
          point = LaunchPoint.of(binding) or return nil
          if (effect = MasterRack.effect(preset, self))
            raise ArgumentError, "master #{MasterRack.label(effect)} takes no block (the rack is the chain)" if block
            raise ArgumentError, "master #{MasterRack.label(effect)} takes no options (#{options.keys.map(&:inspect).join(', ')} go with a mastering preset)" unless options.empty?
            block = MasterRack.block(effect)
            preset = nil
          end
          raise ArgumentError, "master options #{options.keys.map(&:inspect).join(', ')} go with a mastering preset (master :club, ...)" if preset.nil? && !options.empty?
          preset = Mastering.from_preset(preset, **options) if preset
          preset = mastering_override_for(preset, block)

          chain = build_master(block, description: description, preset: preset, sound: new_chain_sound(ChainSounds::MASTER))
          adopt_knobs(chain.nodes) unless chain.bypass? # (rack knobs and documents' knobs join the Session, as a player's do)
          chain.mode, chain.fade = master_mode(fade)
          warm_master_chain(block, preset, chain, warm_time(point, start_time)) # (its code compiled here, not where it lands; see Warming)

          time = start_time ? start_time.to_r : launch_time(point, chain.timeline_nodes)
          command('master') {
            c = change(:master, :master, time, data: { description: chain.description, fade: fade }, graph: chain.chain_graph) { |t|
              start_master(chain, t)
            }
            take_chain_sound(c, chain, [block, preset].freeze)
          }

          start_thread if @realtime
          chain.description
        end

        # What #master_info adds to "bypass" while the live output's safety
        # limiter stands in for a chain (see SafetyLimiter), with the way to
        # the mix unprocessed (an empty chain; with `master_gain 0.db` and
        # the monitor trim at 0 dB, a -10 dBFS sine reaches the sound card
        # as it is, up to full scale).
        SAFETY_NOTE = ' (live output: a safety limiter at -1 dBFS until a master chain is set; master { it } plays the mix unprocessed)'

        # True if no master chain runs or waits to start (#master_info is
        # "bypass", with or without SAFETY_NOTE).
        def master_bypassed?
          master_info.delete_suffix(SAFETY_NOTE) == 'bypass'
        end

        # Returns a description of the master chain, noting when a new chain
        # is waiting to start.
        def master_info
          waiting = @render_lock.synchronize { @changes.select { |c| c.kind == :master } }
          unless waiting.empty?
            return "#{waiting.last.entry.data[:description]} (starts at bar #{bar_of(waiting.last.time)})"
          end

          @mutex.synchronize {
            chain = @master_chains&.last
            # The live output's safety limiter (see SafetyLimiter)
            safety = @safety_limiter ? SAFETY_NOTE : ''
            next "bypass#{safety}" if chain.nil?
            next "#{chain.description}#{safety}" if chain.bypass? && (chain.started || chain.start <= @transport.position)
            next "#{chain.description}#{rider_info(chain)}" if chain.started
            next "#{chain.description} (starting)" if chain.start <= @transport.position
            "#{chain.description} (starts at bar #{bar_of(chain.start)})"
          }
        end

        # " (ride +3.2 dB)" for a chain with a loudness rider (see
        # GraphNode::Rider), else ''.
        def rider_info(chain)
          return '' unless chain.preset&.ride
          rider = chain.chain_graph.graph.find { |n| n.is_a?(GraphNode::Rider::Output) }&.owner_rider
          rider ? format(' (ride %+.1f dB)', rider.gain) : ''
        end
        private :rider_info

        # The master trim knob (:"master/trim"), or nil if none was made.
        #
        # The trim is a pre-effects gain stage (console-answers-1, the
        # maintainer's 2026-12-06 "add pre-fx trim now", for a demo whose
        # master chain saturated): a Session knob, a linear gain (0 to
        # Faders::MAX_LEVEL, +12 dB, with the level knobs' fader taper; 1
        # until turned), that the whole mix
        # goes through right before the master chain, whichever side of
        # the chain #master_gain_post? puts the master gain.  Being a knob,
        # it turns at launch points and over ramps, follows nodes, learns a
        # MIDI controller, is journaled, undoable, replayed by takes, kept
        # in snapshots and scenes, and saved by set documents as a knob
        # line.  It is made the first time something turns or defines it,
        # so a Session that never does renders and saves as before.  Like
        # the chain, it reaches the output, renders, and taps but not
        # stems (each part times the master gain) or the CUE mix.
        #
        # How it differs from #master_gain: the master gain is the bus
        # level (-10 dB of headroom by default, a plain number, before or
        # after the chain); the trim is a knob that always feeds the chain,
        # for riding how hard the mix drives it.  Without a chain both are
        # plain gains on the mix.
        def master_trim_knob
          @knob_lock.synchronize { @knobs[TRIM] }
        end

        # The master trim knob (see #master_trim_knob), made at unity if
        # there is none (Knobs#knob! makes it when :"master/trim" is
        # turned).  Returns nil if the name is taken by something else
        # (after MB::Sound.live_error).
        def master_trim_knob!
          master_trim_knob || knob(TRIM, 1.0, range: Faders::LEVEL_RANGE, curve: :fader)
        end

        # The block given to the latest #master call (whether its chain
        # started or still waits), or nil for bypass (graph documents save it; see
        # GraphIO::SetWriter).
        def master_block
          @master_block
        end

        # The Mastering::Preset given to the latest #master call (nil for a
        # plain block or bypass; graph documents save it).
        def master_preset
          @master_preset
        end

        # A mastering preset that replaces the one every #master call gives
        # (and is added after master blocks that give none): a
        # Mastering::Preset, false to drop presets from #master calls, or nil
        # (default) for none.  `render(master: :club)` and scripts'
        # `--master club` set it (see PlaybackMethods#render).
        attr_reader :mastering_override

        # Sets #mastering_override (a preset name or Preset, false, or nil).
        def mastering_override=(preset)
          @mastering_override = preset.nil? || preset == false ? preset : Mastering.from_preset(preset)
        end

        # The gain renders give the trim of targeted mastering presets (see
        # Mastering::Targeting), or nil for their drive.
        attr_accessor :mastering_trim

        # The tilt correction (dB per octave) renders give presets that
        # measure one (:match), or nil for none.
        attr_accessor :mastering_tilt

        # A Mastering::Targeting::Capture recording what targeted master
        # chains get and give (a render's first pass), or nil.
        attr_accessor :mastering_capture

        # Rebuilds the latest master chain from its block, cutting over at
        # +time+ (whole notes; now if nil).  Clears reverb and delay tails
        # without removing the effects (see PlaybackMethods#panic).
        def reset_master(time: nil)
          chain = @mutex.synchronize { @master_chains&.last }
          return if chain.nil? || chain.bypass? && @master_chains.length == 1

          time = nil if time && time <= @transport.position
          rebuild_chain(ChainSounds::MASTER, time: time || now, fade: 0)
        rescue => e
          raise if @raise_errors
          warn "Could not rebuild the master chain (#{e.class}: #{e.message}); bypassing it"
          master(on: :now, start_time: time, fade: 0)
        end

        # Returns true if the mix runs through any effects (not just bypass),
        # including old chains whose tails are still ringing.
        def master_active?
          @mutex.synchronize { !!@master_chains&.any? { |c| !c.bypass? } }
        end

        # Returns true if every channel of +data+ is below QuietRun::QUIET.
        def quiet?(data)
          data.all? { |d| d.empty? || abs_peak(d) < QuietRun::QUIET } # (no Numo temporaries; Tails#abs_peak)
        end

        private

        # The master chain's state for undo (see Undo::MasterState).
        def master_undo_snapshot(_subject)
          chain = @mutex.synchronize { @master_chains&.last }
          Undo::MasterState.new(block: chain&.block, description: chain&.description || 'bypass', preset: chain&.preset, sound: chain&.container, builds: build_numbers(ChainSounds::MASTER))
        end

        # Rebuilds the chain from before +original+ and starts it at +time+.
        def restore_master_change(_subject, original, time)
          state = original.before
          chain = state.is_a?(Undo::MasterState) ? with_build_numbers(state.builds) { build_master(state.block, description: state.description, preset: state.preset, sound: state.sound) } : nil
          adopt_knobs(chain.nodes) if chain && !chain.bypass? # (as #master does)
          change(:restore, :master, time, data: { description: state&.description }, undoes: original.seq, graph: chain&.chain_graph) { |t|
            if chain.nil?
              st = original.before
              chain = build_master(st&.block, description: st&.description, preset: st&.preset)
            end
            start_master(chain, t)
          }.tap { |c| c.container = chain&.container }
        end

        # Hands a chain built by #master to the mix at timeline position
        # +time+ (applied by the change queue).
        def start_master(chain, time)
          @mutex.synchronize {
            hand_over(@master_chains ||= [], chain, time, label: 'master')
          }
        end

        # Builds a Chain from a master block (a bypass chain for nil).
        # +label+ names the chain in its default description ("master: ...";
        # a bus's name for buses, see Buses).
        #
        # +sound+ is the Container whose knobs its numbers become (nil: they
        # stay numbers).
        def build_master(block, description: nil, label: 'master', preset: nil, sound: nil)
          source = GraphNode::MixSource.new(channels: @channels, sample_rate: output.sample_rate)
          rng = @mastering_capture ? Internal.root_rng.dup : nil

          chain = Chain.new(
            block: block,
            source: source,
            timeline_nodes: [],
            started: false,
            feeding: true,
            gain: 1.0,
            gain_step: 0.0,
            tail_start: nil,
            quiet: nil,
            tail_done: false,
            slow_warned: false,
            preset: preset,
            rng: rng,
            container: sound,
            label: label
          )

          if block.nil? && preset.nil?
            chain.description = description || 'bypass'
            return chain
          end

          chans = source.outputs
          capturing = !@mastering_capture.nil?
          in_sound = sound ? ->(&b) { building_chain_sound(sound, &b) } : ->(&b) { b.call }
          result, built = Mastering.building(trim: @mastering_trim, tilt: @mastering_tilt, capture: capturing) {
            in_sound.call { chain_result(block, chans, label, preset) }
          }
          chain.mastering = capturing ? built.map(&:preset) : built
          chain.capture = @mastering_capture&.chain(chain, built) if chain.mastering.any?(&:targeted?)

          list = master_nodes(result)
          list *= @channels if list.length == 1
          unless list.length == @channels
            raise ArgumentError, "The #{label == 'master' ? 'master block' : "bus(#{label.to_sym.inspect}) block"} returned #{list.length} channels for a #{@channels}-channel session"
          end
          # (a branch of each, as a player's strip reads its nodes: the block may
          # give a sound that something else plays too, `master { |m|
          # channels(m.left, $y.left) }` beside a track with $y, and read
          # directly it ran once more each buffer, at double speed)
          branches = {}.compare_by_identity
          chain.nodes = list.map { |n| n.is_a?(GraphNode::MixSource::Channel) ? n : branches[n] ||= n.get_sampler }
          # Nodes that read ahead of their output (resamplers) find written
          # frames (see GraphNode::ReadAhead; fix-bus-resample-1)
          # (resamplers given no mode read nothing ahead instead, live and
          # offline)
          source.read_ahead = GraphNode::ReadAhead.prepare(list, source, source.sample_rate)

          with_render_lock { listen_to_held(chain.nodes.uniq) } if Container::Run.enabled
          chain.timeline_nodes = GraphNode.graphs(chain.nodes.uniq).grep(Sequence::TimelineNode).uniq
          chain.synths
          found = graph_nodes(chain.nodes.uniq).uniq(&:__id__)
          read_by_name(found, chain.container&.name)
          knob_readers_of(chain, found) if @wire_taps
          bind_bus_taps(chain.nodes, :master) if label == 'master' # readers of buses and players (see Buses)
          chain.description = description || shorten(
            if block.is_a?(MasterRack::Block)
              "#{label}: #{[*(preset && preset.call_ruby), block.label].join(', ')}"
            elsif preset && block.nil?
              "#{label}: #{preset.call_ruby}"
            else
              "#{label}: #{[*(preset && preset.call_ruby), *chain.nodes.uniq.map { |n| MB::Sound.send(:playback_info, n) }.uniq].join(', ')}"
            end
          )
          chain
        end

        # What a chain's +block+ makes of the mix's channels +chans+ (all of them
        # for no block), run through mastering preset +preset+ if there is one.
        # +label+ is as for #build_master.
        def chain_result(block, chans, label, preset)
          r = begin
                if block.nil?
                  GraphNode::Channels.new(chans)
                elsif block.arity == 0 || block.arity == 1
                  block.call(GraphNode::Channels.new(chans))
                elsif block.arity < 0 || block.arity == @channels
                  block.call(*chans)
                else
                  raise ArgumentError, "Give the master block one parameter (the whole mix) or #{@channels} (one per channel); got #{block.arity}"
                end
              rescue NameError => e
                # (`master { reverb }`: the block has no receiver; omnibus15)
                raise BlockHints.with_hint(e, call: label == 'master' ? 'master' : "bus(#{label.to_sym.inspect})", param: label == 'master' ? 'mix' : 'sig')
              end
          return r unless preset

          list = master_nodes(r)
          list *= @channels if list.length == 1
          GraphNode::Channels.new(list).master(preset)
        end

        # The preset a #master call uses after #mastering_override: the
        # override (if set and the call gives a preset or a block), none
        # (override false), or +preset+.
        def mastering_override_for(preset, block)
          return preset if @mastering_override.nil?
          return nil if @mastering_override == false
          return preset if preset.nil? && block.nil? # bypass stays bypass

          @mastering_override
        end

        # Converts a master block's result to an Array of GraphNodes.
        def master_nodes(result)
          case result
          when Array
            result.flat_map { |r| master_nodes(r) }
          when GraphNode, GraphNode::MultiOutput
            result.outputs
          else
            raise ArgumentError, "The master block must return a GraphNode or an Array of them (got #{result.class})"
          end
        end

        # Returns the switch mode and crossfade length in bars for a +:fade+
        # value given to #master.
        def master_mode(fade)
          return [:spill, nil] if fade.nil?
          fade = fade_or_nil(fade)
          fade ? [:fade, fade] : [:cut, nil]
        end

        # Marks a chain as started at timeline position +time+ (the start of
        # its first sample), launched at the exact time +launch+ (see
        # Sequence::TimelineNode#start_at).  Called with @mutex held.
        def start_master_chain(chain, time, launch: time)
          chain.start = time
          chain.launch = launch
          chain.started = true
        end

        # Scales +mix+ (the span's own buffers) by the master trim over the
        # span's +count+ frames (see #master_trim_knob), in place where the
        # kernel takes them; nothing at unity or without a trim knob.
        def apply_master_trim(mix, count)
          k = master_trim_knob or return
          v = k.read(@frame, count)
          if v.is_a?(Numeric)
            return if v == 1
            v = v.to_f
          elsif !v.is_a?(Numo::SFloat)
            v = Numo::SFloat.cast(v)
          end
          i = 0
          while i < mix.length
            c = mix[i]
            mix[i] = c * v unless Kernels.scale(c, v)
            i += 1
          end
        end

        # Runs +mix+ through the master chains and returns the result (the mix
        # itself if there are no chains).  +playing+ is true if any player is
        # playing, for keeping clips in master chains on the timeline.
        def process_master(mix, from, to, per_sample, count, playing:, seeked:)
          # (a reused copy, taken under the lock)
          chains = @mutex.synchronize { @master_chains.nil? || @master_chains.empty? ? nil : (@master_copy ||= []).replace(@master_chains) }
          return mix if chains.nil? || chains.empty?

          # Keep clips in effects on the timeline, which pauses while idle
          resync = seeked || (playing && !@master_playing)
          @master_playing = playing

          rate = output.sample_rate.to_f
          activate_master(chains, from, to, per_sample, rate)

          out = master_out(count)
          chains.each do |c|
            # Like players' clips: timeline loops follow the new position,
            # launch-aligned loops keep their anchor, and non-looping clips
            # count from the chain's start
            if resync && c.feeding
              at = c.skip ? Sequence::Transport.position_at(from, c.skip, per_sample) : from
              c.timeline_nodes.each { |n| n.start_at(at, origin: c.start, launch: c.launch, transport: @transport) }
            end

            # Tempo-synced LFOs freeze while the timeline is paused
            c.timeline_nodes.each(&:pause_timeline) unless playing

            render_master_chain(c, mix, out, count, rate)
          end

          gone = drop_done_chains(chains, @master_chains)
          @mutex.synchronize {
            if @master_chains.length == 1 && @master_chains[0].bypass? && @master_chains[0].gain_step == 0
              @master_chains.clear
              gone = true
            end
          }
          sounds_changed! if gone

          out
        end

        # Zeroed buffers for the master chains' output: reused on the
        # render thread (see Session#process_buffer), else new (callers
        # keep what #process_buffer returns).
        def master_out(count)
          return Array.new(@channels) { Numo::SFloat.zeros(count) } unless @reuse_mix

          bufs = @master_out_bufs
          if bufs.nil? || bufs.length != @channels || bufs[0].length != count
            return @master_out_bufs = Array.new(@channels) { Numo::SFloat.zeros(count) }
          end
          bufs.each { |b| BufferHelper.zero(b) }
          bufs
        end

        # Starts a chain whose time has come, handing over from the older
        # chains at the frame where it starts in this buffer.
        # +frame+ is the Session's at the buffer's start.
        def activate_master(chains, from, to, per_sample, rate, frame = @frame)
          # (the lock taken only when a chain may start: the return from
          # inside the block made an imemo every buffer)
          chain = chains.last
          return if chain.started
          @mutex.synchronize { activate_master_locked(chains, from, to, per_sample, rate, frame) }
        end

        # #activate_master with the lock held.
        def activate_master_locked(chains, from, to, per_sample, rate, frame)
          begin
            chain = chains.last
            return if chain.started || (chain.start >= to && @players.any?)

            # While idle the timeline doesn't advance, so start right away
            offset = chain.start >= to ? 0 : MB::M.max(Sequence::Transport.frame_at(chain.start, from, per_sample), 0)
            start = Sequence::Transport.position_at(from, offset, per_sample)
            launch = chain.start >= to ? start : MB::M.max(chain.start, start)
            start_master_chain(chain, start, launch: launch)
            # (a synth in a bus frees its voices as a player's does)
            align_grids(chain, frame + offset)
            chain.skip = offset > 0 ? offset : nil
            chain.timeline_nodes.each { |n| n.start_at(start, origin: start, launch: launch, transport: @transport) }

            mode = chain.mode
            if mode != :cut && @realtime && (@load || 0) > OVERLOAD
              warn "Audio processing is busy (#{(@load * 100).round}%); switching master effects without #{mode == :spill ? 'spillover' : 'a crossfade'}"
              mode = :cut
            end
            chain.mode = mode

            step = mode == :fade ? fade_step(chain.fade, rate) : 1.0
            Handover.start(chain, chains[0...-1], offset, mode, step)
          end
        end

        # Renders one chain's output into +out+.
        #
        # +frame+ is the session frame of the first of +count+ frames (a bus
        # renders its chains in segments of a span).
        def render_master_chain(c, mix, out, count, rate, frame = @frame)
          return unless c.started
          return render_master_chain_from(c, mix, out, count) if c.skip

          input = mix
          if c.input_from || c.input_until
            input = mix.map { |m|
              d = m.dup
              d[0...c.input_from] = 0 if c.input_from && c.input_from > 0
              d[c.input_until..] = 0 if c.input_until && c.input_until < count
              d
            }
          elsif !c.feeding
            input = Array.new(@channels) { Numo::SFloat.zeros(count) }
          end

          data = master_chain_output(c, input, count)
          # (a spillover tail ends on its exact frame: see #track_master_tail)
          n = c.feeding && !c.input_until ? count : track_master_tail(c, data, count, rate, frame)

          ramp = master_ramp(c, count, c.ramp_from || 0)
          if c.capture
            c.capture.add(@frame, input, data, ramp)
            @mastering_capture&.note_sections(self, @frame, count, @span.pos)
          end
          idx = -1
          while (idx += 1) < out.length # (no each_with_index: an imemo a call)
            o = out[idx]
            d = data[idx]
            next if d.length == count && (ramp.nil? || ramp.length == count) && Kernels.add_at(o, 0, d, n, ramp)
            next if n == 0
            d = d[0...n] if n < d.length
            d = d * (ramp.length == n ? ramp : ramp[0...n]) if ramp
            o[0...n].inplace + d
          end

          c.input_from = c.input_until = c.ramp_from = nil
        end

        # #render_master_chain for a chain's first buffer when it starts
        # inside it (Chain#skip): its nodes are sampled from the start frame
        # on (the frames before it get nothing from the chain; a spillover
        # chain's input started there, a fading or cutting chain's gain was
        # 0 before it), and its shared branches catch up with the frames
        # before it, as a player starting inside a buffer does (see
        # Strip#catch_up_started).  A first-pass capture records the part
        # from the start frame, so Mastering::Targeting runs it the same way.
        def render_master_chain_from(c, mix, out, count)
          skip = c.skip
          c.skip = nil
          n = count - skip
          input = mix.map { |m| m[skip..].dup }
          if c.input_until && c.input_until < count
            input.each { |d| d[[c.input_until - skip, 0].max..] = 0 }
          end
          catch_up_chain(c, skip)

          data = master_chain_output(c, input, n)
          ramp = master_ramp(c, n, [(c.ramp_from || 0) - skip, 0].max)
          if c.capture
            c.capture.add(@frame + skip, input, data, ramp)
            @mastering_capture&.note_sections(self, @frame, count, @span.pos)
          end
          data.each_with_index do |d, idx|
            o = out[idx]
            next if d.length == n && (ramp.nil? || ramp.length == n) && Kernels.add_at(o, skip, d, n, ramp)
            d = d * ramp if ramp
            o[skip..].inplace + d
          end
          c.input_from = c.input_until = c.ramp_from = nil
        end

        # Samples a chain's nodes (each node once, even if it feeds several
        # channels).  A chain that raises or ends is replaced by a bypass.
        def master_chain_output(c, input, count)
          return input if c.bypass?

          c.source.write(input)
          t = MB::U.clock_now
          gc = GC.stat(:time)
          # (a reused Hash and, per chain, a reused Array: every buffer)
          results = (@chain_results ||= {})
          results.clear
          data = (@chain_data[c] ||= [])
          data.clear
          c.nodes.each do |n|
            d = (results[n.__id__] ||= n.sample(count))
            raise "The master chain ended (got #{d&.length.inspect} of #{count} samples)" if d.nil? || d.length < count
            d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
            # (the mix is SFloat: a DFloat output, e.g. a Ruby-mode
            # resampler's, added through `o[skip..].inplace + d` made a new
            # array and was lost, so the chain played silence;
            # fix-bus-resample-1)
            d = Numo::SFloat.cast(d) unless d.is_a?(Numo::SFloat)
            data << d
          end
          elapsed = MB::U.clock_now - t
          c.cpu = (c.cpu || 0.0) + elapsed if @ui_feed
          check_master_speed(c, Session.without_gc(elapsed, gc), count)
          finite_data(data, c)

        rescue => e
          raise if @raise_errors
          warn "The master chain (#{c.description}) stopped with an error, so it is bypassed: #{e.class}: #{e.message}\n\t#{e.backtrace&.first(5)&.join("\n\t")}"
          old = c.nodes
          c.nodes = nil
          # (its ChainGraph lost its nodes: the Session's node-set caches
          # refresh; found by Strip.structure_check, bench-fixes-1)
          old&.each { |n| Plan.changed(n) }
          c.timeline_nodes = []
          c.description = 'bypass (the master chain stopped with an error)'
          input
        end

        # Returns per-frame gains for a chain that is fading (holding its
        # level until frame +offset+), or nil at full level.
        def master_ramp(c, count, offset)
          Handover.ramp(c, count, offset)
        end

        # Follows a spillover chain's tail (+data+, +count+ frames from
        # session frame +frame+): it began where the chain's input stopped
        # (Chain#input_until in the switch buffer), is done once it has been
        # quiet for QuietRun::QUIET_SECONDS (a QuietRun on session frames,
        # ending on the exact frame: session-2, the maintainer's "Exact
        # frame"; whole buffers counted before), and fades out over
        # TAIL_FADE_SECONDS from the exact frame it has rung
        # MAX_TAIL_SECONDS.  Returns how many of the frames to mix: all of
        # them, or fewer when the tail ends inside them (the chain is then
        # dropped).
        def track_master_tail(c, data, count, rate, frame)
          Handover.track_tail(c, data, count, rate, frame)
        end

        # Returns true if a chain can be dropped: it was replaced and has
        # faded out or gone quiet.  +list+ is the chains it belongs to (a
        # bus's, see Buses).
        def master_chain_done?(c, list)
          Handover.done?(c, list)
        end

        # Warns once if a master chain takes most of the time available for
        # its buffer.
        def check_master_speed(c, elapsed, frames)
          return unless @realtime && !c.slow_warned && Session.speed_warnings

          load = sustained_load(c, elapsed, frames)
          if load
            c.slow_warned = true
            warn "The master chain (#{c.description}) is taking #{(100 * load).round}% of its audio buffer time; it may cause dropouts"
          end
        end
      end
    end
  end
end
