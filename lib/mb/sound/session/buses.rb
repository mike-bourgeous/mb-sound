require 'set'

module MB
  module Sound
    class Session
      # Named buses with their own effect chains, sends from players, and
      # graphs that read buses and players by name (sidechains).  See
      # design/notes/buses.md.
      #
      #     session.bus(:verb) { |sig| sig.reverb(:hall, mix: 1) }
      #     session.route(:keys, send: { verb: -12.db })
      #     session.feed(:keys, :verb, -6.db, over: 2)
      #     bass.duck(:drums, only: :kick)
      #
      # A bus is a master-like chain (Master::Chain) fed by the players
      # (and buses) routed to it, rendered after them in each span.  Its
      # output goes into the master mix or another bus.  It keeps
      # processing after its senders stop, so tails ring out, and sleeps
      # (no CPU) once its input and output have been quiet for
      # QuietRun::QUIET_SECONDS, deciding on a fixed frame grid so its
      # output is the same at any buffer size.
      #
      # Routing belongs to player names, like mutes: each name has a main
      # out (the master, or a bus) and sends, post-fader, pre-fader
      # (`pre_send:`: after the fades and mute, before the level), or
      # pre-mute (`pre_mute_send:`: before the mute too; see
      # Faders#pre_fader_levels).  Send levels are Session knobs
      # (:"keys>verb"), so they ramp on exact frames and undo like knob
      # turns.
      #
      # Players and buses render in dependency order (senders before their
      # buses, sources before graphs reading them with GraphNode::BusTap);
      # without buses or readers nothing changes.
      module Buses
        # Frames between the moments a quiet bus may fall asleep (the same
        # grid as idle Synth lanes), so sleeping is the same at any buffer
        # size.
        SLEEP_GRID = QuietRun::GRID

        # The loudest send level (+24 dB).
        MAX_SEND = Rows::SEND_RANGE.end

        # (#bus_chain_graphs without buses)
        NO_GRAPHS = [].freeze

        # A bus (its main out and sends are rows of its name: Rows): +chains+
        # its effect chains (Master::Chain, the newest last), +input+
        # the span's input (one SFloat per channel, nil if nothing was sent),
        # +strip_level+/+strip_ramp+ its mute/solo level (see Strip),
        # +asleep+ true while it isn't processed, +quiet+ the QuietRun of its
        # input and output (session frames: it may fall asleep once both have
        # been quiet for QuietRun::QUIET_SECONDS, on the SLEEP_GRID; see
        # #new_bus_quiet), +wake_at+ a frame to
        # wake on (a chain change landing while it sleeps), +playing+
        # whether the timeline moved last span (for its clips), and +rows+ its
        # own rows once it is on its way out (nil before; BusRemoval).
        Bus = Struct.new(
          :name, :chains, :block, :input, :strip_level, :strip_ramp,
          :asleep, :quiet, :wake_at, :playing, :frames, :out_bufs, :in_bufs, :rows,
          keyword_init: true
        )

        Row = Rows::Row
        Route = Rows::Route
        RoutePlan = Rows::RoutePlan

        # The keyword of each tap point a send can have (#route), by mode
        # knob value: post-fader, pre-fader, pre-mute.
        SEND_KEYWORDS = %i[send pre_send pre_mute_send].freeze

        # #feed's +pre:+ values, by mode knob value.
        FEED_MODES = { false => 0.0, true => 1.0, mute: 2.0 }.freeze

        # Undo subjects: a bus's chain, and one send of a player name.
        BusSubject = Data.define(:name)
        SendSubject = Data.define(:name, :bus)
        Undo.subject BusSubject, snapshot: :bus_undo_snapshot, restore: :restore_bus_change
        Undo.subject SendSubject, snapshot: :send_undo_snapshot, restore: :restore_send_change
        Undo.claim :bus_undo_subject, order: 20

        # A bus around a change, for undo: its chain's block (nil for
        # none), description, and destination.
        # +sound+ is the chain's Container (ChainSounds), and +builds+ the numbers
        # of the knobs read as it was built.
        BusState = Struct.new(:block, :description, :to, :sound, :builds, keyword_init: true)

        # A send around a change, for undo: its level knob's state (a
        # Knobs::KnobState) and mode (0.0 post-fader, 1.0 pre-fader, 2.0
        # pre-mute).
        # +made+: true where the change made the send, whose undo takes it out.
        SendState = Struct.new(:level, :pre, :made, keyword_init: true)

        # Defines (or redefines) bus +name+: its effect chain is built from
        # the block like a master chain (see Master#master: one parameter
        # gets the bus input as a channel bundle, one per channel gets the
        # channels; no block passes the input through), and its output goes
        # to +to:+ (:master, or another bus's name).  A new chain for an
        # existing bus takes over at the launch point (+on:+, +in:+, +at:+;
        # the next bar while anything plays) with the old one's tails
        # spilling over, or crossfading over +fade:+ bars (0 cuts).
        # Returns the Change.
        def bus(name, to: :master, at: nil, on: nil, in: nil, fade: nil, start_time: nil, description: nil, &block)
          raise IOError, 'Session is closed' if @closed
          point = LaunchPoint.of(binding) or return nil
          raise ArgumentError, "Bus names must be Symbols (got #{name.inspect})" unless name.is_a?(Symbol)
          raise ArgumentError, "to: must be :master or a bus name (got #{to.inspect})" unless to.is_a?(Symbol)
          to = nil if to == :master
          check_bus_name(to, "bus #{name.inspect}'s to:") if to
          return nil unless @names.claim(name, :bus)

          chain = build_master(block, description: description, label: name.to_s, sound: new_chain_sound(name))
          chain.mode, chain.fade = master_mode(fade)
          prepare_bus_chain(name, chain)
          adopt_knobs(chain.nodes, player: name) unless chain.bypass? # (rack knobs, as a player's)

          created = bus_entry(name)

          plan = RoutePlan.new(name: name, to: to)
          if route_loops?(plan)
            @mutex.synchronize { @buses.delete(name) } if created
            return MB::Sound.live_error(ArgumentError.new("bus #{name.inspect} to: #{to.inspect} would make a loop of buses"))
          end
          place_rows(plan) if created

          warm_bus_chain(name, block, chain, warm_time(point, start_time)) # (its code compiled here, not where it lands; see Warming)

          time = start_time ? start_time.to_r : launch_time(point, chain.timeline_nodes)
          c = nil
          command("bus #{name.inspect}") {
            c = change(:bus, name, time, data: { description: chain.description, fade: fade, to: to || :master }, graph: chain.chain_graph) { |t|
              # (an `unbus` in the same block took the one there was)
              if bus_entry(name)
                @names.claim(name, :bus) if @names.kind(name).nil?
                define_chain(name, [block, to || :master, description].freeze)
              end
              start_bus_chain(name, chain, block, t)
              land_rows(plan, t) # (its new destination with its new chain)
            }
            take_chain_sound(c, chain, [block, to || :master, description].freeze)
          }

          say_dry_send(name, chain: chain)
          start_thread if @realtime
          c
        end

        # Says that what is sent to +bus+ is heard twice, dry from its track and
        # dry from the bus, where the bus's newest chain ends with a reverb that
        # plays the dry sound too, unasked: a plain `reverb(:hall)` (the
        # maintainer, 2026-12-26: "it should be clear from docs or usage that dry
        # is included").  +from+ is the name whose send is being made, else one
        # that sends already.  Once for each time the bus is defined
        # (Reverb#dry_unsaid).  Not for a bus that a track plays into (to:, or
        # will at its bar), which is right to keep its dry sound, nor for what a
        # document or an old take makes.
        def say_dry_send(bus, from = nil, chain: nil)
          # (what the bus is defined as: an undo puts the chain back at its bar)
          code = bus_definitions[bus]&.first
          chain ||= @mutex.synchronize { @buses[bus]&.chains&.reverse&.find { |c| c.block.equal?(code) } }
          outs = chain&.nodes or return
          # (past the branch that the chain reads: Master#build_master)
          reverbs = outs.map { |n| GraphNode.climb_tee_tree(n) }.map { |n| n.instance_variable_get(:@owner) || n }.uniq(&:__id__)
          return unless !reverbs.empty? && reverbs.all? { |r| r.is_a?(GraphNode::Reverb) && r.dry_on? }

          coming = routed_names.to_h { |n| [n, coming_route(n)] }
          return if coming.any? { |_, (to, _)| to == bus }
          from ||= coming.find { |_, (_, sends)| (level, _, muted = sends[bus]) && level != 0 && !muted }&.first or return
          reverbs.each { |r| r.dry_unsaid = false }
          warn "bus #{bus.inspect}: its reverb plays the dry sound too, so #{from.inspect} is heard twice; for only the reverb: " \
               "bus(#{bus.inspect}) { |s| s.reverb(:hall, mix: 1) } (with your preset)"
        end
        private :say_dry_send

        # The buses: a Hash from name to a description, e.g.
        # "verb: reverb (to master)" (noting its sends, sleep, and mutes).
        def bus_info
          list = @mutex.synchronize { @buses.values }
          list.to_h { |b|
            desc = b.chains.last&.description || 'bypass'
            state = b.asleep ? ', asleep' : ''
            state += ', muted' if muted?(b.name)
            late = b.chains.last&.latency.to_i
            state += ", #{late} frames late" if late > 0
            sends = (@mutex.synchronize { @routes[b.name] }&.kept_sends || []).map { |row| ", #{row.to} at #{row.muted? ? 'off' : "#{level_db(row.level.value).db_value} dB"}" }.join
            [b.name, "#{desc} (to #{bus_out(b.name) || :master}#{sends}#{state})"]
          }
        end

        # What each bus was last defined with (whether its chain started or
        # still waits; graph documents save them, see GraphIO::SetWriter):
        # name => [block (nil for a plain bus), destination (:master or a
        # bus name), description given (or nil)], in the order the buses
        # were first defined.
        def bus_definitions
          back = returning_buses.transform_values(&:definition)
          @mutex.synchronize { @buses.keys.to_h { |n| [n, @bus_defs[n]] } }.merge(back).compact
        end

        # The newest effect chain (a Master::Chain, waiting or playing) of
        # :master and of each bus that has one, by name.
        def newest_chains
          @mutex.synchronize { { master: @master_chains&.last, **@buses.transform_values { |b| b.chains.last } }.compact }
        end

        # The routing of every player name for saving: name => { to: a bus
        # name or nil (the master), send: { bus => level } }, each level the
        # send's held value (a linear gain), or the name of the Session knob
        # it follows (a Symbol), or the node it follows.  Sends that will be
        # pre-fader or pre-mute after the changes queued so far go under
        # +pre_send:+ or +pre_mute_send:+ (keys present only when used).
        def route_definitions
          names = routed_names.reject { |n| bus?(n) }
          names.filter_map { |n|
            r = @mutex.synchronize { @routes[n] }
            next [n, { to: nil, send: {}, trigger: true }] if r&.trigger
            next if r.nil? && waiting_routes(n).empty?

            to, sends = coming_route(n) # (with what a line still waiting for its launch point asks for)
            h = { to: to, send: {} }
            sends.each { |b, (level, mode)| (h[SEND_KEYWORDS[mode.round.clamp(0, 2)]] ||= {})[b] = level }
            [n, h]
          }.to_h
        end

        # True if player name +name+ is a trigger track (see #route's +trigger:+;
        # an armed trigger track's monitor is one too).
        def trigger_track?(name)
          @mutex.synchronize { route_of(name)&.trigger } || false
        end

        # The shape a trigger track was defined with (SidechainMethods
        # #sidechain's +shape:+; nil for a patch block), for warnings.
        def trigger_shape(name)
          @mutex.synchronize { @trigger_shapes[name] }
        end

        # Records trigger track +name+'s +shape+ (see #trigger_shape).
        def note_trigger_shape(name, shape)
          @mutex.synchronize { @trigger_shapes[name] = shape }
        end

        # The trigger track names (see #route).
        def trigger_tracks
          @mutex.synchronize { @routes.select { |_, r| r.trigger }.keys }
        end

        # Who reads each source: source name => the names of the players,
        # buses, or :master whose graphs read it (`duck(:pump)`,
        # `bus(:drums, only: :kick)`).
        def bus_readers_of
          out = Hash.new { |h, k| h[k] = [] }
          @mutex.synchronize {
            heard_rows.each { |row| out[row.from] |= [row.to] }
          }
          out.default_proc = nil
          out
        end

        # The bus names.
        def bus_names
          @mutex.synchronize { @buses.keys }
        end

        # True if +name+ is a bus.
        def bus?(name)
          @mutex.synchronize { @buses.key?(name) }
        end

        # True if any bus is awake (processing), so a render's tail goes on
        # (see PlaybackMethods#render).
        def buses_awake?
          @mutex.synchronize { @buses.each_value.any? { |b| !b.asleep } }
        end

        # Sets the routing of player name +name+ (a track or `bg` name;
        # see the module comment): +to:+ the bus its main out feeds
        # (:master or nil for the master), +send:+ a Hash from bus name to a
        # level (a linear gain such as `-12.db`, 0 for off, or a knob name or
        # Knob to follow), post-fader; +pre_send:+ the same for pre-fader
        # sends (after the fades and mute, before the level: a track at
        # level 0 still feeds them), +pre_mute_send:+ for pre-mute sends
        # (before the mute and solo too: a muted track still feeds them).
        # A bus may appear in only one of the three.  Giving any of them
        # replaces all of the name's sends.  While the name is heard the rows
        # land as one change at +start_time+ (whole notes; now when nil) with a
        # glide, undone as one; else they are in place at once (Rows).  See
        # #feed for one send.  Returns the name.
        #
        # +trigger: true+ makes +name+ a trigger track (SidechainMethods#sidechain;
        # design/notes/dynamics.md): its sound goes nowhere (not the master,
        # buses, sends, stems, CUE, or meters) and only readers hear it
        # (`duck(:pump)`, `bus(:pump)`, `compress(sidechain: :pump)`), so a
        # line of impulses or a muted hat pattern can key a ducker.  A trigger
        # route takes no to: or send:; +trigger: false+ makes it an ordinary
        # route again (to the master).
        def route(name, to: :keep, send: nil, pre_send: nil, pre_mute_send: nil, trigger: nil, start_time: nil)
          plan = plan_route(name, to: to, send: send, pre_send: pre_send, pre_mute_send: pre_mute_send, trigger: trigger)
          plan && apply_route(plan, time: start_time)
          name
        rescue RouteLoop => e
          MB::Sound.live_error(ArgumentError.new(e.message))
        end

        # A loop of routing (said and left out in live mode: #route).
        class RouteLoop < ArgumentError; end

        # Checks what #route is given and returns the RoutePlan for
        # #apply_route, or nil where only +trigger:+ was given (done here).
        def plan_route(name, to: :keep, send: nil, pre_send: nil, pre_mute_send: nil, trigger: nil)
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          groups = [send, pre_send, pre_mute_send]
          groups.each_with_index do |h, i|
            raise ArgumentError, "#{SEND_KEYWORDS[i]}: takes a Hash from bus name to level (got #{h.inspect})" unless h.nil? || h.is_a?(Hash)
          end
          raise ArgumentError, "trigger: is true or false (got #{trigger.inspect})" unless [nil, true, false].include?(trigger)
          # Every send with its mode (0 post-fader, 1 pre-fader, 2 pre-mute)
          if groups.any?
            send = {}
            modes = {}
            groups.each_with_index do |h, i|
              h&.each do |bus, level|
                if modes.key?(bus)
                  raise ArgumentError, "#{name.inspect} sends to #{bus.inspect} in both #{SEND_KEYWORDS[modes[bus]]}: and #{SEND_KEYWORDS[i]}: " \
                                       '(one send per bus: pick where it taps the track)'
                end
                send[bus] = Decibels.typed_gain(level, SEND_KEYWORDS[i].to_s)
                modes[bus] = i
              end
            end
          end
          was_trigger = trigger_track?(name)
          if (trigger || (trigger.nil? && was_trigger)) && (!(to == :keep || to.nil?) || send&.any?)
            raise ArgumentError, "#{name.inspect} is a trigger track: its sound goes only to readers (duck(#{name.inspect})), so it takes no to: or send:"
          end
          unless to == :keep
            to = nil if to == :master
            raise ArgumentError, "to: must be :master or a bus name (got #{to.inspect})" unless to.nil? || to.is_a?(Symbol)
            check_bus_name(to, "#{name.inspect}'s to:") if to
          end
          send&.each_key { |k| check_bus_name(k, "#{name.inspect}'s send:") }

          send&.each_value { |level| check_send_level(level) }

          unless trigger.nil?
            # A trigger track's level (Faders): `level :pump, 0` stops the
            # pump, so it is made with the route (before the routes lock)
            (fader!(name) or return nil) if trigger
            old = @mutex.synchronize { @routes[name] }
            put_route(name) { |r| trigger ? Route.new(outs: [], sends: [], trigger: true) : (r&.trigger || r.nil? ? plain_route(name) : r) }
            drop_rows(old.outs + old.sends) if trigger && old
            return nil if to == :keep && send.nil?
          end

          plan = RoutePlan.new(name: name, to: to, sends: send&.to_h { |bus, level| [bus, [level, modes[bus]]] })
          raise RouteLoop, "routing #{name.inspect} there would make a loop (a bus can't feed what it reads)" if route_loops?(plan)

          plan
        end

        # The routing of every player name: name => { to:, send: { bus =>
        # level } } (levels as linear gains, or "knob(:x)" for follows),
        # with pre-fader and pre-mute sends under +pre_send:+ and
        # +pre_mute_send:+ (keys present only when used).
        def routes
          @mutex.synchronize { @routes.reject { |n, _| @buses.key?(n) } }.transform_values { |r|
            next { to: nil, trigger: true } if r.trigger

            h = { to: r.to || :master, send: {} }
            r.kept_sends.each { |row| (h[send_keyword(row)] ||= {})[row.to] = send_level_value(row.level) }
            h
          }
        end

        # The sends of the buses themselves (`feed :slap, :verb, -6.db`):
        # name => { bus => level }, the buses without any left out; with
        # +saved+, the levels as #route_definitions has them.
        def bus_sends(saved: false)
          @mutex.synchronize { @routes.select { |n, r| @buses.key?(n) && r.kept_sends.any? } }
                .transform_values { |r| r.kept_sends.to_h { |row| [row.to, saved ? saved_level(row.level) : send_level_value(row.level)] } }
        end

        # A send's level for saving: its held value (a ramp's end), the name of
        # the Session knob it follows, or the node.
        def saved_level(k)
          mode, v = k.queued_state
          mode == :hold ? v : saved_follow(v)
        end

        # What a send following +node+ saves: a Session knob's name, or it.
        def saved_follow(node)
          node = ValueSource.knob_of(node) || node
          knobs.key(node) || node
        end

        # Changes the send from player name +name+ to bus +bus+ to +value+
        # (a linear gain such as `-6.db`, 0 for off, or a knob name or node
        # to follow), right away with a short glide (+smooth:+) or at a
        # launch point (+on:+, +in:+, +at:+), over +over:+ (bars, a Duration,
        # or a Length; linear in gain, shaped by +curve:+, from where it is or
        # +from:+).  Journaled (`send :keys lands 9:1`), undoable, and
        # replayed exactly by takes.  Returns the Change.
        #
        # +pre: true+ makes the send pre-fader: it taps the player after its
        # fades and before its level, so a track at level 0 still feeds the
        # bus (a reverb lead-in with no dry sound); a muted or soloed-away
        # track still sends nothing.  +pre: :mute+ makes it pre-mute: before
        # the mute and solo too, so a muted track keeps feeding the bus.
        # +pre: false+ makes it post-fader again, nil keeps its mode.  The
        # switch lands on the same frame as the level, gliding like a level
        # change (+smooth:+), and +value+ may be nil to switch only the mode.
        def feed(name, bus, value, at: nil, on: nil, in: nil, over: nil, curve: nil, from: nil, smooth: nil, start_time: nil, pre: nil)
          point = LaunchPoint.of(binding) or return nil
          raise ArgumentError, "Player names must be Symbols or Integers (got #{name.inspect})" unless name.is_a?(Symbol) || name.is_a?(Integer)
          check_bus_name(bus, 'feed')
          unless pre.nil? || FEED_MODES.key?(pre)
            raise ArgumentError, "pre: is true (pre-fader), :mute (pre-mute), or false (post-fader) (got #{pre.inspect})#{pre.is_a?(Symbol) ? Form.suggest(pre, [:mute]) : ''}"
          end
          if value.nil?
            raise ArgumentError, 'feed needs a level (e.g. -6.db), or pre: true/:mute/false to switch only where it taps' if pre.nil?
            raise ArgumentError, 'over: and from: ramp a level: give one' if over || from
          else
            value = Decibels.typed_gain(value, 'feed')
            check_send_level(value)
          end
          from = Decibels.typed_gain(from, 'feed from')
          if trigger_track?(name)
            raise ArgumentError, "#{name.inspect} is a trigger track (heard only by readers such as duck(#{name.inspect})); it has no sends"
          end
          raise ArgumentError, 'from: needs over: (a ramp)' if from && !over
          raise ArgumentError, "from: must be a gain of 0 or more (got #{from.inspect})" unless from.nil? || (from.is_a?(Numeric) && from.real? && from >= 0)

          if pre && bus?(name)
            raise ArgumentError, "#{name.inspect} is a bus: it has no fader or mute to tap before (pre: is for tracks)"
          end

          # The send exists (at its old level) from now on, so the routing
          # order counts it before it lands
          row = send_row(name, bus) or
            return MB::Sound.live_error(ArgumentError.new("feed #{name.inspect} to #{bus.inspect} would make a loop (a bus can't feed what it reads)"))
          # (a mode knob, post-fader until the change lands, for a send
          # leaving post-fader the first time)
          row.point ||= tap_knob(name, bus, 0.0) if pre

          time = start_time ? start_time.to_r : launch_time(point, [], default: nil)
          data = { bus: bus }
          data.merge!(turn_data(value, over, curve)) unless value.nil?
          data[:from] = from if from
          data[:pre] = pre unless pre.nil?
          say_dry_send(bus, name) unless value.nil? || value == 0
          keep_send(name, bus, time)
          change(:send, name, time, data: data) { |t|
            frame = @landing_frame || @frame
            row = send_row(name, bus) or next # (a new line for the track may have taken it out meanwhile)
            row.gate&.set(1.0, frame: frame) if row.ends
            row.ends = row.made = false
            solo_rows
            apply_turn(row.level, value, frame, t, over: over, curve: curve, smooth: smooth, from: from) unless value.nil?
            m = row.point ||= (tap_knob(name, bus, 0.0) if pre)
            m.set(FEED_MODES[pre], frame: frame, smooth: smooth) if m && !pre.nil?
          }
        end

        # A node reading bus or player +name+ in graphs (see
        # GraphNode::BusTap): a bundle of the Session's channels, or with
        # +only:+ one channel, the node of that name inside the named
        # track's graph.
        def bus_tap(name, only: nil)
          GraphNode::BusTap.new(name, only: only, channels: @channels, sample_rate: output_open? ? sample_rate : 48000).node
        end

        # Increased before each graph read (a player's buffer, a bus's
        # chain), so BusTap channels know when to start a new read.
        def bus_read_serial
          @bus_read_serial
        end

        # The first frame of the read in progress within the span (see
        # #bus_read_serial).
        def bus_read_offset
          @bus_read_offset
        end

        # A number that changes with every routed span (see BusTap, whose
        # readers ahead of the span append a span at a time).
        def bus_span
          @bus_span
        end

        # The frames in the routed span being rendered.
        def bus_span_frames
          @bus_span_count
        end

        # The session frame the routed span being rendered starts at.
        def bus_span_start
          @frame
        end

        # Gives +tap+ (a GraphNode::BusTap whose graph reads ahead) every
        # routed span from now on, including spans its graph doesn't read
        # in, until it says to stop (see BusTap#keep_spans, #catch_up).
        def keep_tap_spans(tap)
          @mutex.synchronize { @ahead_taps[tap] = true }
        end

        # The signal of bus or player +name+ (or the node +only+ in its
        # graph) in the span being rendered: an Array of one SFloat per
        # channel (the span's length), or nil if it didn't play.
        def bus_signal(name, only = nil)
          # (the [name, only] key made once: readers ask every buffer)
          key = only ? ((@only_keys[name] ||= {})[only] ||= [name, only].freeze) : name
          @bus_signal_span[key] == @bus_span ? @bus_signals[key] : nil
        end

        # Rebuilds every bus's chain (see Master#reset_master), clearing
        # their tails, at +time+ (whole notes; now if nil).  Called by
        # PlaybackMethods#panic.
        def reset_buses(time: nil)
          list = @mutex.synchronize { @buses.values }
          time = nil if time && time <= @transport.position
          list.each do |b|
            rebuild_chain(b.name, time: time || now, fade: 0)
          rescue => e
            raise if @raise_errors
            warn "Could not rebuild bus #{b.name.inspect} (#{e.class}: #{e.message})"
          end
        end

        private

        def init_buses
          @buses = {}
          @bus_defs = {}
          @definition_steps = {} # (one a name: #note_undo_extra finds it by identity; ChainSounds)
          init_rows
          init_bus_removal
          @trigger_routes = false
          @trigger_shapes = {}
          @bus_order = nil
          @bus_only = Hash.new { |h, k| h[k] = ::Set.new }
          @bus_spied = {}.compare_by_identity
          @bus_only_missing = ::Set.new # ([name, only] warned as missing; see #attach_bus_spies)
          @bus_signals = {}
          @bus_signal_span = {}
          @bus_span = 0
          @bus_read_serial = 0
          @bus_read_offset = 0
          @ahead_taps = {}.compare_by_identity
          @bus_only_pos = {}
          @bus_only_pending = {}
          @send_knobs = []
          @bus_cycle_warned = false
          @routed_span = false
          @bus_tapped = ::Set.new
          @bus_sources = ::Set.new
          @bus_always_read = ::Set.new # (sources a bus or the master chain reads; see #bus_read_from)
          @bus_owners_of = {} # (source name => player names reading it; see #bus_read_from)
          @bus_read_started = ::Set.new # (sources a player's reader has started reading; see #bus_read_from)
          @bus_tapped_for = nil # (the bus_ranks these sets were made for)
          @routed_order = nil # (see #routed_order)
          @stem_shadows = {}
          @ui_bus_meter = nil # (see #render_routed)
        end

        # True if anything needs the routed render (buses, or graphs that
        # read players or buses).
        def routed?
          !@buses.empty? || !@read_rows.empty? || @trigger_routes || !@leaving_buses.empty? || !@wire_order.nil?
        end

        # Makes bus +name+, with no chain yet, unless it is there.  Returns
        # true if it wasn't.
        def bus_entry(name)
          b = @render_lock.synchronize { @mutex.synchronize {
            next if @buses.key?(name)

            @buses[name] = Bus.new(
              name: name, chains: [], block: nil, input: nil,
              strip_level: 1.0, strip_ramp: nil, asleep: false, quiet: new_bus_quiet,
              wake_at: nil, playing: false, frames: nil
            )
          } } or return false
          b.strip_level = @render_lock.synchronize { audible_unlocked?(name) ? 1.0 : 0.0 }
          true
        end

        # Raises unless +name+ is a bus.
        def check_bus_name(name, what)
          return if @mutex.synchronize { @buses.key?(name) } || returning_buses.key?(name)
          known = bus_names
          raise ArgumentError, "#{what}: no bus #{name.inspect}#{known.empty? ? ' (define it with `bus :name do |sig| ... end`)' : " (buses: #{known.map(&:inspect).join(', ')})#{Form.suggest(name, known)}"}"
        end

        def check_send_level(value)
          ValueSource.coerce(value, 'A send level', numbers: 0..MAX_SEND, number_hint: "is a linear gain from 0 to #{MAX_SEND.round} (write -6.db for -6 dB)", names: :check, knobs: self)
        end

        # The keyword (SEND_KEYWORDS) of send +row+ now (where its mode lands,
        # while it glides), or with +queued+, after the changes queued so far.
        def send_keyword(row, queued: false)
          m = row.point or return :send
          SEND_KEYWORDS[(queued ? m.queued_state : m.state_at(@frame))[1].to_f.round.clamp(0, 2)]
        end

        # True if player name +name+ has a pre-mute send on at the end of
        # the routed span being rendered (see #pre_mute_from).
        def pre_mute_on?(name)
          r = route_of(name)
          return false if r.nil?

          r.sends.each do |row|
            m = row.point or next
            v = m.read(@frame, @bus_span_count)
            return true if (v.is_a?(Numeric) ? v : v[-1]) > 1
          end
          false
        end

        # The frame of the span (from +offset+, before +offset+ + +frames+)
        # from which none of route +r+'s pre-mute sends is on again within
        # those frames, or nil if one is still on at their end (see
        # #pre_mute_from).
        def pre_mute_off_at(r, offset, frames)
          off = offset
          r.sends.each do |row|
            m = row.point or next
            v = m.read(@frame, @bus_span_count)
            if v.is_a?(Numeric)
              return nil if v > 1
            else
              on = (v[offset...(offset + frames)] > 1).where
              next if on.size == 0
              return nil if on[-1] == frames - 1
              off = offset + on[-1] + 1 if offset + on[-1] + 1 > off
            end
          end
          off
        end

        # The first frame of the span (from +offset+, before +offset+ +
        # +frames+) where any of route +r+'s pre-mute sends is on (its mode
        # past pre-fader), or nil: a muted player renders from there, as for
        # a reader (Session#render_player).
        def pre_mute_from(r, offset, frames)
          first = nil
          r.sends.each do |row|
            m = row.point or next
            v = m.read(@frame, @bus_span_count)
            if v.is_a?(Numeric)
              return offset if v > 1
            else
              on = (v[offset...(offset + frames)] > 1).where
              first = offset + on[0] if on.size > 0 && (first.nil? || offset + on[0] < first)
            end
          end
          first
        end

        # A send's level for listings: its value, or what it follows.
        def send_level_value(k)
          src = k.following
          src ? GraphNode::Knob.label_of(src) : k.value
        end

        # Binds the BusTaps in +nodes+ (a graph's outputs) to this Session
        # and records what +owner+ (a player name, bus name, or :master)
        # reads, attaching spies for `only:` readers.  Returns false (after
        # MB::Sound.live_error) if the readers would make a loop.  +found+
        # is the graph's nodes when listed already (Session#graph_nodes:
        # #add lists them before taking the render lock).
        def bind_bus_taps(nodes, owner, found: nil)
          taps = (found || GraphNode.graphs(nodes)).grep(GraphNode::BusTap::Channel).map(&:original_source).uniq
          return true if taps.empty?

          give_taps(taps, nodes)
          added = []
          @mutex.synchronize {
            taps.each do |t|
              added << add_read(t.source_name, owner, t.only)
              @bus_only[t.source_name] << t.only if t.only
            end
            @bus_order = nil
          }

          unless owner == :master || bus_acyclic?
            @mutex.synchronize { added.compact.each { |row| remove_read(row) }; @bus_order = nil }
            return !!MB::Sound.live_error(ArgumentError.new("#{owner.inspect} reads #{(sources = added.compact.map(&:from).uniq).map(&:inspect).join(', ')}, which #{sources.length == 1 ? 'depends' : 'depend'} on #{owner.inspect} (a loop)"))
          end

          spy_for(taps)
          true
        end

        # Gives +taps+, which the graph +nodes+ reads, this Session's sound.
        # A graph reading one ahead (a resampler after it) gets its frames
        # late enough to read written ones (fix-bus-resample-1).
        def give_taps(taps, nodes)
          taps.each { |t| t.bind(self) }
          taps.each do |t|
            k = GraphNode::ReadAhead.prepare(nodes, t, sample_rate)
            t.read_ahead = k if k > t.read_ahead
          end
        end

        # Attaches spies for the `only:` readers among +taps+ to the graphs
        # already playing under a name they name (graphs starting later get
        # theirs as they start: see #start_player_spies).
        def spy_for(taps)
          taps.select(&:only).each do |t|
            players = @mutex.synchronize { @players.values.select { |p| p.name == t.source_name } + [@stopped[t.source_name]].compact }
            players.each { |p| attach_bus_spies(t.source_name, p.input.nodes) }
          end
        end

        # Attaches spies for `only:` readers of +name+ to the nodes they name
        # in +nodes+ (a graph about to play under +name+).  +locked+ when
        # called with @mutex held; +found+ as for #bind_bus_taps.
        def attach_bus_spies(name, nodes, locked: false, found: nil)
          onlys = locked ? (@bus_only.key?(name) ? @bus_only[name].to_a : []) : @mutex.synchronize { @bus_only.key?(name) ? @bus_only[name].to_a : [] }
          return if onlys.empty?

          all = (found || GraphNode.graphs(nodes)).uniq
          onlys.each do |only|
            node = all.find { |n| bus_named?(n, only) }
            # A drum kit whose design has the voice, built for a clip that
            # doesn't play it (a scene's grid without the kick), reads
            # silence as it should: no notice, and the cause's state stays
            # (fixes-25: a scene's cymbal-only grid and a kick grid taking
            # turns on one tr808 track said so at every cymbal launch)
            next if node.nil? && all.any? { |n| n.is_a?(Drums::Kit) && n.design_voice?(only) }

            if node.nil?
              # (once per cause: a scene launch or rebuild of the same graph
              # kind warned again each time, four times in one take; it warns
              # again after the name was found once more)
              next unless @bus_only_missing.add?([name, only])
              warn bus_only_missing_text(name, only, all)
              next
            end
            @bus_only_missing.delete([name, only])
            spied = (@bus_spied[node] ||= ::Set.new)
            next if spied.include?([name, only])
            spied << [name, only]

            key = [name, only]
            node.spy(handle: [:bus_tap, name, only], phase: :pre) { |count| @bus_only_pending[key] = count }
            node.spy(handle: [:bus_tap, name, only], phase: :post) { |data| bus_only_write(key, data) }
          end
        end

        # Attaches the spies of `only:` readers of +name+ to graph +input+
        # as it starts playing under that name (Session#start_player, with
        # @mutex held): every graph that starts under a read name gets them
        # (idempotent), whatever queued it.  Before (omnibus17), spies were
        # attached when a graph was queued and when a reader was bound to
        # the graphs then playing, so a graph queued before its reader
        # (a scene swapping the drums' kit on the bar as it starts the
        # ducked bass) or kept for undo/resume played unread: `duck(:drums,
        # only: :kick)` read silence after the swap (Munro's M3).
        def start_player_spies(name, input)
          return unless @bus_only.key?(name) && input.respond_to?(:nodes)
          attach_bus_spies(name, input.nodes, locked: true)
        end

        # True if graph node +n+ is the one `only: name` means.
        # The line saying +name+'s graph (its nodes +all+) has no node
        # named +only+ for an `only:` reader (sf2-friction-1): a SoundFont
        # kit plays every drum in one sampler, so it has no drum voices to
        # read; the line names what works there.
        def bus_only_missing_text(name, only, all)
          base = "#{name.inspect} has no node named #{only.inspect} for a sidechain"
          kit = all.any? { |n| n.is_a?(GraphNode::SamplerVoice) && n.instrument.drum_map }
          if kit
            "#{base}: it plays a SoundFont kit, which plays every drum in one sampler, so no drum voice is named #{only.inspect}; " \
              "the sidechain reads silence (duck(#{name.inspect}) without only: follows the whole kit, or play the #{only} from a drum machine track: " \
              "tr909, tr808, and kit { voice ... } name their voices)"
          else
            "#{base} (a drum voice, or a node given .named(#{only.inspect})); it reads silence"
          end
        end

        def bus_named?(n, name)
          return true if n.is_a?(Drums::Voice) && n.name == name
          n.respond_to?(:named?) && n.named? && n.graph_node_name == name.to_s
        end

        # Adds a spied node's buffer to its `only:` signal (see
        # #attach_bus_spies) at the position of the read in progress, times
        # the track's key level (Faders#key_level).  Adding (the signal is
        # zeroed on its first use in a span) makes same-named players
        # playing at once, a crossfade's old and new graphs, sum into the
        # reader (the maintainer, 2026-10-31: "Add them"); a player's own
        # reads never overlap.
        def bus_only_write(key, data)
          count = @bus_only_pending.delete(key) || data&.length || 0
          pos = @bus_only_pos[key]
          return if pos.nil? || count == 0

          buf = bus_signal_buffer(key, 1)[0]
          n = MB::M.min(count, buf.length - pos)
          data = Finite.clean(data) if data # (heard before the strip's check; see BadNumbers)
          if n > 0 && data
            m = MB::M.min(n, data.length)
            if m > 0
              k = key_fader_levels(key[0], @frame, @bus_span_count)
              # (without views for SFloat data; dropouts-2)
              unless MB::Sound::Kernels.accumulate(buf, pos, data, 0, m, k, pos, nil, 0)
                d = data[0...m]
                d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
                d = d * (k.is_a?(Numeric) ? k : k[pos...(pos + m)]) if k
                buf[pos...(pos + m)] = buf[pos...(pos + m)] + d
              end
            end
          end
          @bus_only_pos[key] = pos + count
        end

        # The span's signal buffer for +key+ (a name, or [name, only]),
        # zeroed on its first use in a span.
        def bus_signal_buffer(key, channels = @channels)
          return @bus_signals[key] if @bus_signal_span[key] == @bus_span

          count = @bus_span_count
          bufs = @bus_signals[key]
          if bufs && bufs.length == channels && bufs[0].length == count
            bufs.each { |b| BufferHelper.zero(b) }
          else
            bufs = @bus_signals[key] = Array.new(channels) { Numo::SFloat.zeros(count) }
          end
          @bus_signal_span[key] = @bus_span
          bufs
        end

        # True if a reader reads player or bus +name+ (or a node inside
        # it) this span: it keeps rendering while muted.
        def bus_source?(name)
          @bus_sources.include?(name)
        end

        # The first frame of this span (an offset from +offset+ on) from
        # which player +name+ keeps rendering while muted because a reader
        # reads it (Session#render_player), or nil if it doesn't yet (+from+,
        # +to+, +per_sample+ as for #render_player).  A bus or the master
        # chain reads from its binding; a player's reader from its graph's
        # first start, and from then on, as readers stay bound (a stopped
        # reader's source keeps rendering while muted, as before).  Readers
        # are bound when their graph is added (Session#add), which a
        # scheduled block does ahead of its time on a buffer that depends on
        # the buffer size: before fix-bufsize-1107 the binding woke a held
        # track there, so it chased its clip from a different frame at 800
        # and 367 frames (SessionFuzz seed 611891: an 808 track held until a
        # beat, ducked from a later bar).
        def bus_read_from(name, from, to, per_sample, offset)
          return offset if @bus_always_read.include?(name) || @bus_read_started.include?(name)

          owners = @bus_owners_of[name]
          return nil if owners.nil?

          players = @span_players
          best = nil
          i = 0
          while i < players.length
            pl = players[i]
            i += 1
            next unless owners.include?(pl.name) && pl.start < to

            f = pl.started ? offset : Sequence::Transport.frame_at(pl.start, from, per_sample)
            f = offset if f < offset
            best = f if best.nil? || f < best
          end
          @bus_read_started << name if best
          best
        end

        # True if some reader reads +key+ (a name, or [name, only]).
        def bus_tapped?(key)
          @bus_tapped.include?(key)
        end

        # The span's input of bus +name+ (zeroed on first use), or nil if
        # there is no such bus.
        def bus_input(name)
          b = @bus_span_buses[name] or return nil
          b.input ||= bus_input_buffers(b)
        end

        # Bus +b+'s input buffers for this span, zeroed: reused from span to
        # span (Bus#in_bufs; the chains copy what they keep, see
        # GraphNode::MixSource), while #input says whether anything was sent.
        def bus_input_buffers(b)
          n = @bus_span_count
          bufs = b.in_bufs
          if bufs.nil? || bufs.length != @channels || bufs[0].length != n
            return b.in_bufs = Array.new(@channels) { Numo::SFloat.zeros(n) }
          end
          bufs.each { |x| BufferHelper.zero(x) }
          bufs
        end

        # The routing of player name +name+ (an armed track's monitor uses
        # its track's), or nil.
        def route_of(name)
          @routes[name] || ((t = Session::Name.monitored(name)) && @routes[t])
        end

        # Before a graph read in the span (a player at +offset+ frames in, a
        # bus segment): readers start a new read there, and `only:` spies of
        # the player write from there.
        def begin_bus_read(offset, name = nil)
          @bus_read_serial += 1
          @bus_read_offset = offset
          return unless name && @bus_only.key?(name)
          @bus_only[name].each { |only| @bus_only_pos[[name, only]] = offset }
        end

        # Every edge of the routing graph: [from, to] name pairs (senders
        # into buses, buses into buses, sources into their readers).
        def bus_edges(except: nil)
          edges = @routes.flat_map { |name, r| name == except ? [] : r.edges }
          @leaving_buses.each { |b| edges.concat(b.rows.edges) if b.rows } # (rendered before what it goes to)
          edges += read_rows.filter_map { |row| [row.from, row.to] unless row.to == :master }
          @wire_order ? edges + @wire_order.edges : edges
        end

        # True if the routing graph has no loop.
        def bus_acyclic?(more = [])
          more += typed_wire_edges
          @mutex.synchronize { !bus_ranks_for(bus_edges + more).nil? }
        end

        # The rank (longest path from a source) of every name in +edges+,
        # or nil if there is a loop.
        def bus_ranks_for(edges)
          preds = Hash.new { |h, k| h[k] = [] }
          nodes = ::Set.new
          edges.each { |a, b| preds[b] << a; nodes << a << b }

          ranks = {}
          state = {}
          visit = ->(n) {
            return ranks[n] if state[n] == :done
            return :loop if state[n] == :active
            state[n] = :active
            r = 0
            preds[n].each do |p|
              pr = visit.(p)
              return :loop if pr == :loop
              r = pr + 1 if pr + 1 > r
            end
            state[n] = :done
            ranks[n] = r
          }
          nodes.each { |n| return nil if visit.(n) == :loop }
          ranks
        end

        # The routing order's ranks (cached until routing changes), breaking
        # loops if one slipped through (readers then read silence).
        def bus_ranks
          @mutex.synchronize {
            @bus_order ||= begin
              edges = bus_edges
              ranks = bus_ranks_for(edges)
              if ranks.nil?
                warn 'Bus routing has a loop; some readers read silence' unless @bus_cycle_warned
                @bus_cycle_warned = true
                kept = []
                edges.each { |e| kept << e if bus_ranks_for(kept + [e]) }
                ranks = bus_ranks_for(kept)
              end
              ranks.freeze
            end
          }
        end

        # Players and buses in routing order, as sorted [rank, kind, index,
        # player or bus] rows, kept while the players, buses, and ranks are
        # the same objects under the same names (most spans), with the
        # span's bus Hash: [ranks, players, buses, rows, buses by name,
        # player names] (alloc-2).
        def routed_order(players, buses, ranks)
          c = @routed_order
          return c if c && c[0].equal?(ranks) && same_objects?(c[1], players) && same_objects?(c[2], buses) && same_names?(c[5], players)

          items = players.each_with_index.map { |p, i| [rank_of(ranks, p.name), 0, i, p] } +
            buses.each_with_index.map { |b, i| [ranks[b.name] || 0, 1, i, b] }
          @wire_order&.waiting&.each_with_index { |x, i| items << [ranks[x] || 0, 2, i, x] } # (WireOrder)
          items.sort_by! { |r, kind, i, _| [r, kind, i] }
          @routed_order = [ranks, players.dup, buses.dup, items, buses.to_h { |b| [b.name, b] }, players.map(&:name)]
        end

        # True if +players+ still have +names+ (a cue launch renames its
        # player; see Cue).
        def same_names?(names, players)
          i = 0
          while i < names.length
            return false unless names[i].equal?(players[i].name)
            i += 1
          end
          true
        end

        # True if Arrays +a+ and +b+ hold the same objects in order.
        def same_objects?(a, b)
          return false unless a.length == b.length
          i = 0
          while i < a.length
            return false unless a[i].equal?(b[i])
            i += 1
          end
          true
        end

        def rank_of(ranks, name)
          ranks[name] || ((t = Session::Name.monitored(name)) && ranks[t]) || 0
        end

        # Renders a span's players and buses in routing order (see the
        # module comment), adding main outs and bus outputs into +mix+.
        # Called by #render_span with the render lock held.
        def render_routed(players, mix, from, to, per_sample, count, frame, playing)
          buses = @routed_buses
          settle_leaving_buses unless @leaving_buses.empty?
          # (those on their way out first: a new bus of the name gets the input)
          @mutex.synchronize { buses.clear; buses.concat(@leaving_buses); @buses.each_value { |b| buses << b } }
          settle_rows unless @gliding_rows.empty?
          ranks = bus_ranks
          order = routed_order(players, buses, ranks)
          @bus_span += 1
          @bus_span_count = count
          @bus_span_buses = order[4]
          buses.each { |b| b.input = nil }
          # Stems: each track's own copy of every bus it reaches (see
          # #stem_shadow), following its bus's mute
          @stem_shadows.each_value do |list|
            list.each do |bus, sh|
              b = @bus_span_buses[bus]
              sh.input = nil
              sh.strip_level = b ? b.strip_level : 0.0
              sh.strip_ramp = b&.strip_ramp
            end
          end
          # (readers change only with the routing, which makes new ranks)
          unless @bus_tapped_for.equal?(ranks)
            @bus_tapped = @mutex.synchronize { heard_rows.to_set { |row| row.point ? [row.from, row.point] : row.from } }
            @bus_sources = @bus_tapped.to_set { |k| k.is_a?(Array) ? k[0] : k }
            # (who reads each source, for #bus_read_from)
            @bus_always_read = ::Set.new
            @bus_owners_of = {}
            @mutex.synchronize {
              heard_rows.each do |row|
                if row.to == :master || @buses.key?(row.to) then @bus_always_read << row.from
                else (@bus_owners_of[row.from] ||= []) << row.to
                end
              end
            }
            @bus_tapped_for = ranks
          end
          @send_knobs.each { |k| k.read(frame, count) unless waits?(k) } unless @send_knobs.empty?
          # Bus and send meters for the terminal UI (UI::BusMeter), while a
          # pane shows them
          @ui_bus_meter = @ui_feed&.bus_meter(self)

          items = order[3]

          parts = @stems ? {} : nil
          prepare_stem_shadows(players, to) if parts
          items.each do |_, kind, _, x|
            if kind == 2
              run_waiting(x, frame, count)
            elsif kind == 0
              if parts && route_of(x.name)&.trigger
                render_player(x, mix, from, to, per_sample, count) # (a trigger track: no stem)
              elsif parts
                own = Array.new(@channels) { Numo::SFloat.zeros(count) }
                stem = Array.new(@channels) { Numo::SFloat.zeros(count) }
                render_player(x, own, from, to, per_sample, count, stem: stem)
                own.each_with_index { |o, c| mix[c] = mix[c] + o }
                name = stem_name(x)
                parts[name] = parts[name] ? parts[name].each_with_index.map { |a, c| a + stem[c] } : stem
              else
                render_player(x, mix, from, to, per_sample, count)
              end
            else
              render_bus(x, mix, from, to, per_sample, count, frame, playing, parts)
              # Each track's share of this bus, into the track's stem (or its
              # copy of the next bus)
              if parts
                @stem_shadows.each do |track, list|
                  sh = list[x.name] or next
                  stem = (parts[track] ||= Array.new(@channels) { Numo::SFloat.zeros(count) })
                  render_bus(sh, nil, from, to, per_sample, count, frame, playing, nil, into: bus_targets(x.name, stem, track: track))
                end
              end
            end
          end

          # Taps whose graphs read ahead keep spans their graphs skipped
          @mutex.synchronize { @ahead_taps.delete_if { |t, _| !t.catch_up(self) } } unless @ahead_taps.empty?

          parts&.each { |name, data| @stems.add(name, @master_gain == 1 ? data : data.map { |d| d * @master_gain }, frame) }
          @ui_bus_meter&.end_span(count)
        end

        # Adds a player's buffer (+data+, after its fades and mute: +ramp+)
        # to its destinations: its main out (+mix+ or a bus), its sends, a
        # reader's signal, and +stem+.  Called by #render_player.
        #
        # A reader's signal hears the player pre-fader, before its mute and
        # solo (+reader+: its fade and key level, and a trigger track's
        # fader; Faders#reader_levels), so soloing a bass keeps it ducking by
        # a muted kick, and pulling the kick's fader down doesn't change the
        # duck.
        #
        # Post-fader sends hear the player through +ramp+ (fade, level,
        # mute/solo, CUE's MAIN share), pre-fader sends through +pre+ (the
        # same without the level; nil for unity), pre-mute sends through
        # +pre_mute+ (without the mute and solo too; see
        # Session#render_player and Faders#pre_fader_levels).
        #
        # With stems, +stem+ gets the player's main out if it goes to the
        # master; what it sends or plays into buses goes through its own
        # copies of those buses into its stem (see #stem_shadow), so each
        # stem is the track as heard before the master chain.
        def deliver_player(p, data, ramp, mix, stem, offset, frames, reader: nil, pre: nil, pre_mute: nil, pans: nil)
          route = route_of(p.name)
          return deliver_trigger(p, route, data, offset, frames, reader) if route&.trigger
          # (its main out: the whole of it into one place, or, while it moves,
          # rows beside the sends)
          glides = route && route.whole_out.nil?
          main_bus = glides ? nil : route&.to && bus_input(route.to)
          dest = glides ? nil : main_bus || mix
          tap = bus_tapped?(p.name) ? bus_signal_buffer(p.name) : nil
          track = stem && stem_name(p)
          meter = @ui_bus_meter
          sends = route ? send_rows(p, route, track, meter, ramp, pre, pre_mute, offset, frames, glides ? mix : nil, stem) : NO_SENDS
          if stem && main_bus
            stem = stem_shadow_input(track, route.to)
          end
          stem = nil if glides # (each row has its own)

          c = -1
          while (c += 1) < mix.length # (no each_with_index: an imemo a call)
            m = dest && dest[c]
            d = data[c % data.length]
            next if d.nil? || d.empty?
            d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
            d = Numo::SFloat.cast(d) unless d.is_a?(Numo::SFloat) # (a DFloat added `inplace` to an SFloat view was lost; fix-bus-resample-1)
            len = MB::M.min(d.length, frames)
            # (+post+: this side's post-fader product, +ramp+ times its pan
            # gain when panned; Faders#pan_ramps)
            post = pans && c < 2 ? pans[c] : ramp
            @audio_stats&.add(p.name, c, d, @frame + offset, len, post) # (a copy for the per-second levels; Session::AudioStats)
            @track_scope&.add(p.name, c, d, @frame + offset, len, post) # (`plot :bass`)
            next if meter.nil? && deliver_fast(d, len, post, reader, m, stem&.[](c), tap&.[](c), sends, c, offset)
            raw = d[0...len]
            d = post ? raw * post[0...len] : raw
            r = offset...(offset + len)
            m[r].inplace + d if m
            stem[c][r].inplace + d if stem
            tap[c][r].inplace + (reader.equal?(post) ? d : (reader.is_a?(Numeric) ? raw * reader : (reader ? raw * reader[0...len] : raw))) if tap
            sends.each do |input, v, shadow, bus, f, at_post|
              # (+f+: what the send hears the player through; +at_post+ for
              # a post-fader send, which hears +post+)
              base = at_post ? d : (f.nil? ? raw : (f.is_a?(Numeric) ? raw * f : raw * f[0...len]))
              x = v.is_a?(Numeric) ? (v == 1 ? base : base * v) : base * v[r]
              input[c][r].inplace + x
              shadow[c][r].inplace + x if shadow
              bus && meter&.send_signal(p.name, bus, c, x, v.is_a?(Numeric) ? v : v[r])
            end
          end
        end

        NO_SENDS = [].freeze

        # #deliver_player's sends of player +p+ (routed by +route+): rows of
        # [bus input, level, stem shadow input, bus name, what the send
        # hears the player through, post-fader?] for the sends that are on,
        # in Arrays reused per route (dropouts-2: the filter_map's rows were
        # ~1500 objects a second).  The fifth is +ramp+ for post-fader
        # sends, +pre+ for pre-fader ones, +pre_mute+ for pre-mute ones, and
        # a blend (frames from 0, like +ramp+) while a send's mode knob
        # glides; the last is true for a post-fader send, which hears each
        # side's post-fader product (panned with the main out; see
        # Faders#pan_ramps) in place of +ramp+.
        def send_rows(p, route, track, meter, ramp, pre, pre_mute, offset, frames, mix = nil, stem = nil)
          return NO_SENDS if route.sends.empty? && mix.nil?

          rows = (@send_rows[route] ||= [])
          n = 0
          mix && route.outs.each do |o|
            v = o.read(@frame, @bus_span_count)
            next if v.is_a?(Numeric) && v == 0

            row = (rows[n] ||= Array.new(6))
            row[0] = o.to && bus_input(o.to) || mix
            row[1] = v
            row[2] = stem && (o.to && bus_input(o.to) ? stem_shadow_input(track, o.to) : stem)
            row[3] = nil
            row[4] = ramp
            row[5] = true
            n += 1
          end
          route.sends.each do |send|
            bus = send.to
            input = bus_input(bus) or next
            v = send.read(@frame, @bus_span_count)
            if v.is_a?(Numeric) && v == 0
              meter&.send_seen(p.name, bus, 0)
              next
            end
            row = (rows[n] ||= Array.new(6))
            row[0] = input
            row[1] = v
            row[2] = track && stem_shadow_input(track, bus)
            row[3] = bus
            mode = send.point&.read(@frame, @bus_span_count)
            row[4] = mode.nil? ? ramp : send_factor(mode, ramp, pre, pre_mute, offset, frames)
            # (a post-fader send hears each side's post-fader product, panned
            # with the main out: Faders#pan_ramps)
            row[5] = mode.nil? || (mode.is_a?(Numeric) && mode <= 0)
            n += 1
          end
          rows.pop while rows.length > n
          rows
        end

        # What a send with mode +m+ (its mode knob's values for the span: 0
        # post-fader, 1 pre-fader, 2 pre-mute) hears over the player's
        # frames [+offset+, +offset+ + +frames+): +ramp+, +pre+,
        # +pre_mute+, or a blend of neighboring tap points while it glides.
        def send_factor(m, ramp, pre, pre_mute, offset, frames)
          if m.is_a?(Numeric)
            return ramp if m <= 0
            return pre if m == 1
            return pre_mute if m >= 2
            m = Numo::SFloat.new(frames).fill(m)
          else
            m = m[offset...(offset + frames)]
          end
          w_post = (1 - m).clip(0, 1)
          w_mute = (m - 1).clip(0, 1)
          w_pre = 1 - w_post - w_mute
          Numo::SFloat.cast(tap_part(ramp, w_post, frames) + tap_part(pre, w_pre, frames) + tap_part(pre_mute, w_mute, frames))
        end

        # Tap point gains +g+ (nil for unity, a number, or per-frame) times
        # weights +w+ (see #send_factor).
        def tap_part(g, w, frames)
          g.nil? ? w : (g.is_a?(Numeric) ? w * g : g[0...frames] * w)
        end

        # #deliver_player's additions for one channel without Numo views or
        # temporaries (Kernels.accumulate: the same float steps as
        # its Numo code), for SFloat data, ramps, and send levels that are
        # Floats, Integers, or SFloats.  Returns false (having added
        # nothing) for anything else.
        def deliver_fast(d, len, ramp, reader, m, stem, tap, sends, c, offset)
          return false unless d.is_a?(Numo::SFloat) && acc_factor?(ramp) && acc_factor?(reader)
          return false unless sends.all? { |row| acc_factor?(row[1]) && acc_factor?(row[4]) } # (not a return inside the block: an imemo each)

          acc_add(m, offset, d, len, ramp, nil, 0) if m
          acc_add(stem, offset, d, len, ramp, nil, 0) if stem
          acc_add(tap, offset, d, len, reader, nil, 0) if tap
          sends.each do |input, v, shadow, _, f, at_post|
            g = v.is_a?(Numeric) && v == 1 ? nil : v
            f = ramp if at_post # (this side's post-fader product; see #deliver_player)
            acc_add(input[c], offset, d, len, f, g, offset)
            acc_add(shadow[c], offset, d, len, f, g, offset) if shadow
          end
          true
        end

        def acc_factor?(f)
          f.nil? || f.is_a?(Float) || f.is_a?(Integer) || f.is_a?(Numo::SFloat)
        end

        # out[offset, len] += d[0, len] * a[0, len] * b[b_offset, len]
        # (factors nil, numbers, or SFloats), with Numo if the kernel can't.
        def acc_add(out, offset, d, len, a, b, b_offset)
          return if Kernels.accumulate(out, offset, d, 0, len, a, 0, b, b_offset)

          x = d[0...len]
          x = x * (a.is_a?(Numeric) ? a : a[0...len]) if a
          x = x * (b.is_a?(Numeric) ? b : b[b_offset...(b_offset + len)]) if b
          out[offset...(offset + len)].inplace + x
        end

        # A trigger track's buffer (see #route's +trigger:+) goes only to its
        # readers' signal (after its fades, level, and key level, before its
        # mute: +reader+): no mix, bus, send, stem, or meter.
        def deliver_trigger(p, route, data, offset, frames, reader)
          return unless bus_tapped?(p.name)
          tap = bus_signal_buffer(p.name)
          tap.each_with_index do |t, c|
            d = data[c % data.length]
            next if d.nil? || d.empty?
            d = d.real if d.is_a?(Numo::SComplex) || d.is_a?(Numo::DComplex)
            d = Numo::SFloat.cast(d) unless d.is_a?(Numo::SFloat) # (a DFloat added `inplace` to an SFloat view was lost; fix-bus-resample-1)
            len = MB::M.min(d.length, frames)
            acc_add(t, offset, d, len, reader, nil, 0) # (t[offset, len] += d[0, len] * reader)
          end
        end

        # Renders bus +b+ for the span: wakes it on its first loud input (or
        # a chain change, or an unmute), runs its chains, and adds its output
        # to its destination, its reader signal, and +parts+ (stems).
        #
        # +into+ renders a track's stem copy of the bus (see #stem_shadow)
        # into that Array instead (the track's stem, or its copy of the next
        # bus), with no reader signal or bus stem.
        def render_bus(b, mix, from, to, per_sample, count, frame, playing, parts, into: nil)
          rate = output.sample_rate.to_f
          input = b.input
          s = 0
          e = count
          meter = into ? nil : @ui_bus_meter
          meter&.bus_input(b.name, input)

          # A bus a sidechain reads keeps processing while muted
          read = into.nil? && bus_tapped?(b.name)
          muted = b.strip_level <= 0 && b.strip_ramp.nil? && !read
          if b.asleep || muted
            wake = bus_wake_index(b, input, frame, count, read: read)
            if wake.nil? || muted
              b.asleep = true
              b.wake_at = nil if b.wake_at && b.wake_at < frame + count
              bus_read_shared(b, frame + count)
              return
            end
            s = wake
            b.asleep = false
            b.wake_at = nil
            b.quiet.reset(frame + s)
            # Clips and tempo-synced nodes in the chain catch up with the
            # timeline, as players do when they wake
            pos = Sequence::Transport.position_at(from, s, per_sample)
            b.chains.each { |c| c.timeline_nodes.each { |n| n.start_at(pos, origin: c.start, launch: c.launch, transport: @transport) } if c.started }
          end

          # A mute ramp ending in this span: the bus stops on its last frame
          if b.strip_ramp && b.strip_ramp.to <= 0 && !read
            silent_from = b.strip_ramp.arrival(frame + s, frame + count)
            e = silent_from - frame if silent_from
          end

          # Keep clips in the chains on the timeline, which pauses while idle
          resync = (playing && !b.playing)
          b.playing = playing
          pos0 = s == 0 ? from : Sequence::Transport.position_at(from, s, per_sample) # (no Rationals for the usual whole span)
          b.chains.each do |c|
            c.timeline_nodes.each { |n| n.start_at(pos0, origin: c.start, launch: c.launch, transport: @transport) } if resync && c.started && c.feeding
            c.timeline_nodes.each(&:pause_timeline) unless playing
          end

          dests = into || bus_targets(b.name, mix, rows: b.rows)
          tap = read ? bus_signal_buffer(b.name) : nil
          stem = parts && @stems.buses ? Array.new(@channels) { Numo::SFloat.zeros(count) } : nil

          p0 = s
          while p0 < e
            f = frame + p0
            if b.quiet.complete_at?(f) && bus_settled?(b)
              # Quiet long enough to sleep at this grid frame, but input
              # from here on in the span wakes it on its first loud frame
              # (session-2: it slept through the rest of the span, so a send
              # turned up on a grid frame reached the bus a buffer late,
              # where the next buffer started: SessionFuzz seed 16)
              w = bus_wake_index(b, input, frame, count, from: p0, read: read)
              if w.nil? || w >= e
                b.asleep = true
                break
              end
              b.quiet.reset(frame + w)
              if w > p0
                pos = Sequence::Transport.position_at(from, w, per_sample)
                b.chains.each { |c| c.timeline_nodes.each { |n| n.start_at(pos, origin: c.start, launch: c.launch, transport: @transport) } if c.started }
                p0 = w
                next
              end
            end

            # Split at the first grid frame where it could fall asleep
            g = b.quiet.next_point(f)
            p1 = g < frame + e ? g - frame : e

            out = run_bus_chains(b, input, p0, p1, from, per_sample, rate, to)
            track_bus_quiet(b, input, out, p0, p1, frame)

            ramp = ramp_levels(b, :strip_level, :strip_ramp, frame + p0, p1 - p0)
            n = p1 - p0
            c = -1
            while (c += 1) < out.length # (no each_with_index: an imemo a call)
              o = out[c]
              acc_add(tap[c], p0, o, n, nil, nil, 0) if tap # (readers hear it before its mute)
              (Kernels.scale(o, ramp) || o.inplace * ramp) if ramp
              dests.each { |to_bufs, v| acc_add(to_bufs[c], p0, o, n, nil, v, p0) }
              acc_add(stem[c], p0, o, n, nil, nil, 0) if stem
              meter&.bus_output(b.name, c, o)
            end
            p0 = p1
          end

          if e < count && !b.asleep
            b.strip_level = 0.0
            b.strip_ramp = nil
            b.asleep = true
          end

          # Frames it slept through after p0 (falling asleep, a mute ramp's end)
          bus_read_shared(b, frame + count)

          if stem
            key = b.name.to_s.gsub(%r{[/\\\0]}, '_')
            parts[key] = parts[key] ? parts[key].each_with_index.map { |a, c| a + stem[c] } : stem
          end
        end

        # Makes the stem copies of buses (see #stem_shadow) that +players+
        # will feed this span before any of them renders (the sends
        # #deliver_player would make them for), so a copy's branches of
        # nodes it shares with players start on the span's first frame: made
        # while delivering, after a player had read the span, a copy of
        # `bus(:fx) { |sig| sig * lfo }` read the LFO a span ahead (0.039
        # off in a 0.25 stem, fixes-13).
        def prepare_stem_shadows(players, to)
          players.each do |p|
            next if p.start >= to

            route = route_of(p.name) or next
            track = stem_name(p)
            route.outs.each { |o| stem_shadow(track, o.to) if o.to && @bus_span_buses.key?(o.to) }
            route.sends.each do |send|
              bus = send.to
              next unless @bus_span_buses.key?(bus)
              v = send.level.read(@frame, @bus_span_count)
              next if v.is_a?(Numeric) && v == 0

              stem_shadow(track, bus)
            end
          end
        end

        # The input of track stem +track+'s copy of bus +bus+ this span
        # (see #stem_shadow), zeroed on first use.
        def stem_shadow_input(track, bus)
          sh = stem_shadow(track, bus) or return nil
          sh.input ||= Array.new(@channels) { Numo::SFloat.zeros(@bus_span_count) }
        end

        # A stem's own copy of bus +bus+ (and, through +to+, of the buses it
        # feeds): a Bus with a chain built from the bus's block, fed only
        # that track's sends, so its stem holds the track as heard in the
        # mix, bus effects included (maintainer, 2026-10-13: "Use final
        # versions of stems through all non-mastering processing").  Made
        # when the track first sends to the bus during a stems render.
        def stem_shadow(track, bus)
          list = (@stem_shadows[track] ||= {})
          return list[bus] if list.key?(bus)

          b = @bus_span_buses[bus] or return nil
          # The newest chain (a swap still waiting for a later span: the one
          # playing now)
          chain = b.chains.last
          chain = b.chains.reverse.find(&:started) if chain && !chain.started && chain.start > @transport.position
          block = chain&.block
          sh = Bus.new(
            name: bus, chains: [], block: block, input: nil,
            strip_level: b.strip_level, strip_ramp: b.strip_ramp, asleep: false, quiet: new_bus_quiet,
            wake_at: nil, playing: b.playing, frames: nil
          )
          # (built on the render thread: commands in the block use this Session)
          c = Session.with_context(session: self) { build_master(block, description: chain&.description, label: bus.to_s, sound: chain&.container) }
          c.bad_warned = true # (its bus says so)
          prepare_bus_chain(bus, c)
          start_master_chain(c, @transport.position)
          align_grids(c, @frame) # (as #activate_master does its bus's)
          sh.chains << c
          list[bus] = sh
          @routes[bus]&.edges&.each { |_, to| stem_shadow(track, to) } # (what it feeds)
          sh
        end

        # Where a sleeping bus wakes in this span: its first input frame at
        # or above QuietRun::QUIET, an unmute ramp's start, or a chain
        # change's landing frame; nil to keep sleeping.  +from+: the first
        # frame of the span to look at (a bus falling asleep inside it).
        # +read+: something reads the bus, which plays on for it while muted
        # (its input wakes it as ever).
        def bus_wake_index(b, input, frame, count, from: 0, read: false)
          candidates = []
          if b.strip_level <= 0 && !read
            # Muted: only the unmute ramp's start wakes it (input before it
            # is dropped, whatever the buffer size)
            return nil unless b.strip_ramp && b.strip_ramp.to > 0
            w = MB::M.max(b.strip_ramp.start - frame, 0)
            return w < count ? w : nil
          end
          candidates << MB::M.max(b.wake_at - frame, 0) if b.wake_at && (from == 0 || b.wake_at - frame >= from)
          if input
            input.each do |x|
              idx = (from == 0 ? x : x[from..]).abs.ge(QuietRun::QUIET).where
              candidates << idx[0] + from if idx.length > 0
            end
          end
          w = candidates.min
          w && w < count ? w : nil
        end

        # True if bus +b+ has one chain running with no switch in progress
        # (a bus mid-switch keeps processing).
        def bus_settled?(b)
          b.chains.length <= 1 && b.chains.all? { |c| c.started && c.gain_step == 0 }
        end

        # Moves bus +b+'s quiet stretch past any loud input or output frame
        # in [+p0+, +p1+) of the span starting at session frame +frame+.
        def track_bus_quiet(b, input, out, p0, p1, frame)
          q = b.quiet
          input&.each { |x| q.track(x, frame + p0, p0, p1 - p0) }
          out.each { |x| q.track(x, frame + p0) }
        end

        # A bus's QuietRun (see Bus), quiet from now.
        def new_bus_quiet
          QuietRun.new((QuietRun::QUIET_SECONDS * output.sample_rate).round, grid: SLEEP_GRID, from: @frame)
        end

        # Where bus +name+'s output goes this span: [[buffers, level], ...] for
        # its main out and sends (level nil at unity), into +mix+ for the
        # master; with +track+, that track's own share (stems): into its copies
        # of the buses, +mix+ its stem.  +rows+: its rows, for one on its way out.
        def bus_targets(name, mix, track: nil, rows: nil)
          r = rows || @routes[name] or return [[mix, nil]]
          (r.outs + r.sends).filter_map { |row|
            v = row.read(@frame, @bus_span_count)
            next if v.is_a?(Numeric) && v == 0

            bufs = row.to && (track ? stem_shadow_input(track, row.to) : bus_input(row.to))
            [bufs || mix, v == 1 ? nil : v]
          }
        end

        # Runs bus +b+'s chains over frames [+p0+, +p1+) of the span and
        # returns their output (one SFloat per channel).
        def run_bus_chains(b, input, p0, p1, from, per_sample, rate, to = nil)
          n = p1 - p0
          chains = @mutex.synchronize { (@bus_chain_copies[b] ||= []).replace(b.chains) } # (reused per bus, as Master#process_master's)
          seg =
            if input.nil?
              # (frozen zeros, reused: chains copy their input; dropouts-2)
              z = @bus_zero_seg
              z = @bus_zero_seg = Array.new(@channels) { Numo::SFloat.zeros(n).freeze }.freeze if z.nil? || z[0].length != n || z.length != @channels
              z
            elsif p0 == 0 && input.all? { |x| x.length == n }
              input # (the whole span: no views)
            else
              input.map { |x| x[p0...p1] }
            end
          out = bus_out_buffers(b, n)

          if chains.empty?
            seg.each_with_index { |x, c| out[c].inplace + x }
            return out
          end

          # (the span's own ends where the segment has them: no Rationals)
          seg_from = p0 == 0 ? from : Sequence::Transport.position_at(from, p0, per_sample)
          seg_to = to && p1 == @bus_span_count ? to : Sequence::Transport.position_at(from, p1, per_sample)
          activate_master(chains, seg_from, seg_to, per_sample, rate, @frame + p0)
          # Shared branches catch up with frames the chains didn't read
          # (asleep, or not started yet) before the segment
          bus_read_shared(b, @frame + p0, chains)
          begin_bus_read(p0)
          chains.each { |c| render_master_chain(c, seg, out, n, rate, @frame + p0) }
          chains.each { |c| c.read_to = @frame + p1 if c.started }

          sounds_changed! if drop_done_chains(chains, b.chains)
          out
        end

        # Zeroed output buffers for a segment of +n+ frames of bus +b+,
        # reused from segment to segment (#render_bus is done with them
        # before the next; meters and stems copy what they keep).
        def bus_out_buffers(b, n)
          bufs = b.out_bufs
          if bufs.nil? || bufs.length != @channels || bufs[0].length != n
            return b.out_bufs = Array.new(@channels) { Numo::SFloat.zeros(n) }
          end
          bufs.each { |x| BufferHelper.zero(x) }
          bufs
        end

        # Reads the branches of shared nodes (see Strip#asleep_reads) of bus
        # +b+'s started chains (or +chains+) from where each read up to (the
        # span's first frame for a chain starting in this span) to session
        # frame +upto+, like a sleeping player: a bus sleeps (nothing sent,
        # or muted) and runs in segments of a span, and a chain starting
        # later in a span skips the segments before it, so before fixes-13 a
        # chain sharing a node with a player (`lfo = 3.hz.lfo; bg :a, lfo;
        # bus(:fx) { |sig| sig * lfo }`) read it late after sleeping, and
        # raised BranchBufferOverflow after a second.  The chains' own nodes
        # still sleep.
        def bus_read_shared(b, upto, chains = nil)
          chains ||= @mutex.synchronize { (@bus_shared_copies[b] ||= []).replace(b.chains) }
          chains.each do |c|
            next unless c.started && !c.bypass?

            read_while_asleep(c.chain_graph, upto - (c.read_to || @frame))
            c.read_to = upto
          end
        end

        # The ChainGraphs of every bus chain that isn't a bypass (only those
        # that haven't started with +waiting+), stem copies' included, for Strip#span_graphs and
        # Strip#catch_up_waiting (fixes-13).
        def bus_chain_graphs(waiting: false)
          return NO_GRAPHS if @buses.empty?

          # (no lambda, and no new Array without any: called every span)
          list = nil
          @mutex.synchronize {
            @buses.each_value do |b|
              b.chains.each { |c| (list ||= []) << c.chain_graph unless c.bypass? || (waiting && c.started) }
            end
          }
          @stem_shadows.each_value do |l| # (stems renders)
            l.each_value do |b|
              b.chains.each { |c| (list ||= []) << c.chain_graph unless c.bypass? || (waiting && c.started) }
            end
          end
          list || NO_GRAPHS
        end

        # Prepares a chain built for bus +name+: binds its readers and
        # installs its plans.
        def prepare_bus_chain(name, chain)
          return if chain.bypass?
          with_render_lock { listen_to_held(chain.nodes.uniq) } if Container::Run.enabled
          read_by_name(graph_nodes(chain.nodes.uniq).uniq(&:__id__), name)
          bind_bus_taps(chain.nodes, name) or raise ArgumentError, "bus #{name.inspect} reads itself"
          Plan.install(chain.nodes.uniq)
        end

        # Hands a chain built by #bus to bus +name+ (applied by the change
        # queue), like Master#start_master.
        #
        # +fresh+: the bus has no input before it, so nothing passes through it
        # until this chain plays.
        def start_bus_chain(name, chain, block, time, fresh: false)
          @mutex.synchronize {
            b = @buses[name] or raise "No bus #{name.inspect}"
            hand_over(b.chains, chain, time, label: name.to_s, fresh: fresh)
            b.block = block
            if b.asleep
              b.wake_at = @landing_frame || @frame
            end
          }

          # Stem copies of the bus switch chains with it
          @stem_shadows.each_value do |list|
            sh = list[name] or next
            c = Session.with_context(session: self) { build_master(block, description: chain.description, label: name.to_s, sound: chain.container) }
            prepare_bus_chain(name, c)
            c.mode, c.fade = chain.mode, chain.fade
            hand_over(sh.chains, c, time, label: name.to_s, fresh: true)
            sh.wake_at = @landing_frame || @frame if sh.asleep
          end
        end

        # --- Strip rules and steps (Strip.rule/.step), undo subjects ---

        Strip.rule :bus_solo_strip_rule, order: 40
        Strip.step :bus_strip_step, order: 20

        # Strip rule: solo in place through the routing (see
        # design/notes/buses.md): a soloed track keeps the buses it feeds
        # audible, and a soloed bus keeps what feeds it audible (after the
        # mute and solo rules, so only for names they left silent).
        def bus_solo_strip_rule(name)
          return nil if @soloed.empty? || (@buses.empty? && @routes.empty?)
          track = Session::Name.monitored(name)
          reach = solo_reach
          reach.include?(name) || (!track.nil? && reach.include?(track)) ? true : nil
        end

        # Names audible because of a solo elsewhere in the routing: buses
        # downstream of a soloed name, and names upstream of a soloed bus.
        # (Called with or without @mutex held: copies without locking.)
        def solo_reach
          edges = @routes.values.flat_map(&:edges)
          down = Hash.new { |h, k| h[k] = [] }
          up = Hash.new { |h, k| h[k] = [] }
          edges.each { |a, b| down[a] << b; up[b] << a }

          reach = ::Set.new
          walk = ->(start, map) {
            stack = [start]
            until stack.empty?
              map[stack.pop].each { |n| stack << n if reach.add?(n) }
            end
          }
          @soloed.each { |s| walk.(s, down); walk.(s, up) }
          reach
        end

        # Strip step: the buses' mute/solo ramps.
        def bus_strip_step(frame, length)
          return if @buses.empty?

          @mutex.synchronize { @buses.values }.each do |b|
            target = audible_unlocked?(b.name) ? 1.0 : 0.0
            current = b.strip_ramp ? b.strip_ramp.to : b.strip_level
            next if current == target
            b.strip_ramp = Fades::Ramp.after(b.strip_ramp, b.strip_level, target, frame, length)
          end
        end

        # The undo subject of a bus or send change (see
        # Undo#snapshot_subject).
        def bus_undo_subject(c)
          case c.kind
          when :bus then BusSubject.new(c.subject)
          when :unbus then BusRemoval::BusPresenceSubject.new(c.subject)
          when :send then SendSubject.new(c.subject, c.entry.data[:bus])
          when :route, :send_row then Rows::RouteSubject.new(c.subject)
          end
        end

        # A bus's chain and destination, for undo (a BusState).
        def bus_undo_snapshot(subject)
          b = @mutex.synchronize { @buses[subject.name] }
          chain = b&.chains&.last
          BusState.new(block: b&.block, description: chain&.description || 'bypass', to: bus_out(subject.name), sound: chain&.container, builds: build_numbers(subject.name))
        end

        # Rebuilds the bus chain from before +original+ at +time+.
        def restore_bus_change(subject, original, time)
          state = original.before
          chain = with_build_numbers(state&.builds) { build_master(state&.block, description: state&.description, label: subject.name.to_s, sound: state&.sound) }
          prepare_bus_chain(subject.name, chain)
          change(:bus, subject.name, time, data: { description: state&.description, to: state&.to || :master }, undoes: original.seq, graph: chain.chain_graph) { |t|
            next unless @mutex.synchronize { @buses.key?(subject.name) } # (an undone `unbus` that couldn't bring it back)

            start_bus_chain(subject.name, chain, state&.block, t)
            land_rows(RoutePlan.new(name: subject.name, to: state&.to), t)
          }.tap { |c| c.container = chain.container }
        end

        # A send's level knob state and mode (a SendState), for undo (nil
        # without the send).
        def send_undo_snapshot(subject)
          row = @mutex.synchronize { @routes[subject.name]&.row_to(subject.bus) }
          return nil unless row
          frame = @landing_frame || @frame
          mode, value = row.level.state_at(frame)
          SendState.new(level: Knobs::KnobState.new(mode: mode, value: value), pre: row.point ? row.point.state_at(frame)[1].to_f : 0.0, made: row.made)
        end

        # Puts a send level and mode back to before +original+ at +time+.
        def restore_send_change(subject, original, time)
          state = original.before
          unkeep_send(subject.name, subject.bus)
          change(:send, subject.name, time, data: { bus: subject.bus }, undoes: original.seq) { |t|
            frame = @landing_frame || @frame
            if state.nil? || state.made
              (row = @mutex.synchronize { @routes[subject.name]&.row_to(subject.bus) }) && end_send(row, frame)
              next
            end
            row = send_row(subject.name, subject.bus) or next
            row.gate&.set(1.0, frame: frame) if row.ends
            row.ends = row.made = false
            set_row_level(row.level, state.level, frame: frame, time: t)
            row.point ||= tap_knob(subject.name, subject.bus, 0.0) if state.pre > 0
            row.point&.set(state.pre, frame: frame)
            solo_rows
          }
        end
      end
    end
  end
end
