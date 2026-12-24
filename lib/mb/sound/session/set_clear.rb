module MB
  module Sound
    class Session
      # Clearing the set (fixes-15; the maintainer, 2026-11-18: "A new demo
      # should replace the entire previous demo"): #clear_set stops what
      # plays and takes the set's definitions out of the Session in one
      # undo step, so a demo (DemoMethods#demo) or a set document loads
      # into an empty set instead of on top of the last one, whose names
      # would clash (Night Bus's knob :echo, Tunnel Vision's bus :echo).
      #
      # The set is the state a set document declares: the Arrangement
      # (tracks, scenes, sections, the flow, the clip matrix, the demo
      # document), the namespace (Names), knobs (those the tracks' sounds own
      # with their Containers) and knob snapshots, racks,
      # markers, metadata, clocks, mutes, solos, and mute groups, buses,
      # routes, sends, and sidechain triggers, the pictures on the stage, and
      # the master chain.  The
      # tempo, meter, key, tuning, master gain, monitor trim, and takes stay.
      #
      # Undo swaps the whole set back (SetSwap: the same objects, so the
      # undone set's graphs and knobs come back as they were, like #resume)
      # and its players come back at the undo's launch point; redo swaps
      # the cleared one in again.
      module SetClear
        # Everything #clear_set takes out, by reference (see the module
        # comment): what SetSwap puts back.
        SetState = Data.define(
          :arrangement, :names, :knobs, :containers, :container_tracks, :snapshots, :racks, :markers, :metadata, :clocks,
          :muted, :soloed, :mute_groups,
          :buses, :bus_defs, :routes, :trigger_routes, :trigger_shapes, :send_knobs, :dropped_sends,
          :master_block, :master_preset, :pictures
        )

        # The undo participant of #clear_set (see Undo#note_undo_extra):
        # puts a SetState in.
        class SetSwap
          def initialize(session)
            @session = session
          end

          def restore_undo_state(state)
            @session.send(:install_set_state, state)
          end
        end

        # Stops everything (players now, without fades; queued changes,
        # scheduled blocks, and the flow dropped, as #panic does) and takes
        # the set out of the Session (see SetClear), as one undo step
        # labeled +label+.  Refused, with why, while a track is armed or
        # wired (disarm or unwire it first).
        #
        # With a block, runs it after clearing as part of the same step
        # (what it changes is not undone on its own: undo swaps the whole
        # set back, redo puts in the set the block made); DemoMethods#demo
        # loads its set document there.  Returns the block's value (true
        # without a block), or nil when refused live.
        def clear_set(label: 'clear_set')
          raise IOError, 'Session is closed' if @closed
          arr = arrangement
          held = arr.arms
          unless held.empty?
            what = held.map { |n, a| "#{n.inspect} is #{a.wired? ? 'wired (unwire' : 'armed (disarm'} #{n.inspect} first)" }
            return MB::Sound.live_error(ArgumentError.new("#{label}: #{what.join('; ')}"))
          end

          swap = SetSwap.new(self)
          result = true
          error = nil
          Session.with_context(session: self) do
            arr.drop_keys # (a keyboard `design` moved: Arrangement::Keys)
            command(label) do
              reset_scheduler
              waiting = queued
              cancel_changes(*waiting.map(&:seq)) unless waiting.empty?
              stopping = @mutex.synchronize { !@players.empty? }
              remove(fade: 0)
              forget
              before = set_state
              install_set_state(empty_set_state)
              note_undo_extra(swap, before, set_state)
              if block_given?
                # (the stops land first, so what the block launches lands
                # now, as in a quiet Session, not at the next bar)
                settle_stops if stopping
                # (the block's own commands join a group nobody keeps: undo
                # swaps the set they made out whole)
                begin
                  result = Session.with_context_fields(command: Undo::CommandGroup.new(self)) { yield }
                rescue StandardError => e
                  error = e # (raised after the step is kept: undo puts the set back)
                end
                note_undo_extra(swap, before, set_state)
              end
            end
          end
          raise error if error

          result
        end

        # What the set holds, for messages: "12 tracks, 12 scenes, 5 knobs,
        # a master chain, and a flow", led by the demo it came from ("demo
        # :night_bus: ..."); empty for an empty set.
        def set_summary
          text = SetClear.join_parts(set_parts)
          doc = arrangement.demo_document&.path
          doc && !text.empty? ? "demo #{File.basename(doc, GraphIO::EXTENSION).to_sym.inspect} (#{text})" : text
        end

        # What closing this Session would lose that a new one wouldn't
        # have, as counted parts for messages ("1 track (:piano)", "2
        # knobs", "a master chain"): #set_summary's parts, the other kinds
        # of names (racks, clocks, mute groups, slots; see Names), markers,
        # set metadata, players (playing, starting, or stopped for resume),
        # and scheduled blocks.  Empty when nothing would be lost
        # (arm-low-1: an implicit output switch, as live MIDI's switch to
        # the :low latency profile, happens only then, see
        # PlaybackMethods#live_midi_latency; Session.use_output keeps what
        # an explicit one dropped for its message, Session.dropped).  With
        # +names+, track, knob, and player names follow their counts.
        def held_parts(names: false)
          parts = set_parts(names: names)
          kinds = self.names.to_h.values.reject { |k| COUNTED_KINDS.include?(k) }.tally
          kinds.each { |kind, n| parts << SetClear.count_part(n, KIND_LABELS.fetch(kind) { kind.to_s.tr('_', ' ') }) }
          parts << 'markers' unless @markers.nil? || @markers.to_h.empty?
          parts << 'set metadata' unless @metadata.empty?
          playing = @mutex.synchronize { @players.each_value.map(&:name).uniq } # (keyed by serial)
          parts << SetClear.count_part(playing.length, 'player', names && playing) unless playing.empty?
          parts << 'a queued start' if playing.empty? && queued_start?
          stopped = @mutex.synchronize { @stopped.keys }
          parts << SetClear.count_part(stopped.length, 'stopped player', names && stopped) unless stopped.empty?
          blocks = @scheduler.scheduled.length
          parts << SetClear.count_part(blocks, 'scheduled block') unless blocks.zero?
          parts
        end

        # Joins parts ("2 tracks", "1 knob", "a flow") into "2 tracks, 1
        # knob, and a flow" ("2 tracks and 1 knob" for two, "" for none).
        def self.join_parts(parts)
          return parts.join(' and ') if parts.length <= 2

          "#{parts[0..-2].join(', ')}, and #{parts.last}"
        end

        # "2 tracks (:lead, :pad)" for +n+ +what+, with +names+ (the first
        # NAMES_SHOWN of them) if given.
        def self.count_part(n, what, names = nil)
          text = "#{n} #{what}#{'s' unless n == 1}".sub(/buss\z/, 'buses')
          return text unless names && !names.empty?

          shown = names.first(NAMES_SHOWN).map(&:inspect)
          shown << '...' if names.length > NAMES_SHOWN
          "#{text} (#{shown.join(', ')})"
        end

        # The most names #count_part lists.
        NAMES_SHOWN = 4

        # Name kinds #set_parts counts from their own tables (#held_parts
        # counts the other kinds from the names).
        COUNTED_KINDS = [:track, :knob, :bus].freeze

        # How #held_parts says name kinds whose Symbol isn't the word.
        KIND_LABELS = { group: 'mute group' }.freeze

        private

        # The parts of #set_summary: tracks, scenes, knobs, buses, the
        # master chain, and the flow, counted (+names+ as in #held_parts).
        def set_parts(names: false)
          arr = arrangement
          tracks = arr.tracks.keys
          knobs = set_knob_names # (a track's fader and pan count with the track)
          buses = @mutex.synchronize { @buses.length }
          [
            (SetClear.count_part(tracks.length, 'track', names && tracks) unless tracks.empty?),
            (SetClear.count_part(arr.scenes.length, 'scene') unless arr.scenes.empty?),
            (SetClear.count_part(knobs.length, 'knob', names && knobs) unless knobs.empty?),
            (SetClear.count_part(buses, 'bus') unless buses.zero?),
            (@master_block || @master_preset) && 'a master chain', arr.last_form && 'a flow',
          ].select { |p| p }
        end

        # The set as it is now (see SetState).
        def set_state
          @render_lock.synchronize {
            SetState.new(
              arrangement: arrangement, names: @names, knobs: @knobs, containers: @containers, container_tracks: @container_tracks,
              snapshots: @snapshots, racks: @racks,
              markers: @markers, metadata: @metadata, clocks: @clocks,
              muted: @muted, soloed: @soloed, mute_groups: @mute_groups,
              buses: @buses, bus_defs: @bus_defs, routes: @routes, trigger_routes: @trigger_routes,
              trigger_shapes: @trigger_shapes, send_knobs: @send_knobs, dropped_sends: @dropped_sends,
              master_block: @master_block, master_preset: @master_preset, pictures: Stage::Board.of(self).elements
            )
          }
        end

        # Lets the stops #clear_set issued land: a buffer at a time
        # without a render thread (as DemoMethods#demo did before), else
        # waiting for the render thread, up to SETTLE_SECONDS.
        def settle_stops
          if realtime?
            deadline = MB::U.clock_now + SETTLE_SECONDS
            Internal.wait_audio(self, 0.005) until @mutex.synchronize { @players.empty? } || MB::U.clock_now > deadline
          else
            SETTLE_BUFFERS.times do
              break if @mutex.synchronize { @players.empty? }
              process_buffer
            end
          end
        end

        # How long #settle_stops waits for a render thread.
        SETTLE_SECONDS = 1.0

        # The most buffers #settle_stops renders without one.
        SETTLE_BUFFERS = 4

        # A set with nothing in it (new objects every time).
        def empty_set_state
          SetState.new(
            arrangement: Arrangement.new(self), names: Names.new(self), knobs: {}, containers: {}, container_tracks: ::Set.new, snapshots: {}, racks: Racks.new(self),
            markers: nil, metadata: Meta::Store.new, clocks: {},
            muted: ::Set.new, soloed: ::Set.new, mute_groups: {},
            buses: {}, bus_defs: {}, routes: {}, trigger_routes: false, trigger_shapes: {}, send_knobs: [], dropped_sends: {},
            master_block: nil, master_preset: nil, pictures: {}.freeze
          )
        end

        # Puts +state+ (a SetState) in as the Session's set, under the
        # render lock (the next buffer renders it), then its master chain
        # (now, no fade) if it differs.  The master change is kept out of
        # any undo step: SetSwap carries the chain.
        def install_set_state(state)
          # (each field one assignment, under the render lock and the
          # session's mutex; readers holding the knob or clock lock see
          # the old Hash or the new one)
          @render_lock.synchronize {
            @mutex.synchronize {
              @arrangement = state.arrangement
              @names = state.names
              @knob_lock.synchronize { change_walk(*@knobs.values, *state.knobs.values) { @knobs = state.knobs } }
              @containers = state.containers
              @container_tracks = state.container_tracks
              @snapshots = state.snapshots
              @racks = state.racks
              @markers = state.markers
              @metadata = state.metadata
              @clocks = state.clocks
              @muted = state.muted
              @soloed = state.soloed
              @mute_groups = state.mute_groups
              @buses = state.buses
              @bus_defs = state.bus_defs
              @routes = state.routes
              @trigger_routes = state.trigger_routes
              @trigger_shapes = state.trigger_shapes
              @send_knobs = state.send_knobs
              @dropped_sends = state.dropped_sends
              @bus_order = nil
              Stage::Board.of(self).install(state.pictures)
            }
          }
          sounds_changed!
          knobs_changed! # (the panel columns look again; Controls::Layer)
          return if @master_block.equal?(state.master_block) && @master_preset.equal?(state.master_preset)

          @master_block = state.master_block
          @master_preset = state.master_preset
          Session.with_context_fields(command: Undo::CommandGroup.new(self)) {
            chain = build_master(@master_block, preset: @master_preset, sound: container?(ChainSounds::MASTER))
            adopt_knobs(chain.nodes) unless chain.bypass?
            start_chain(ChainSounds::MASTER, chain, now, fade: 0)
          }
        end
      end
    end
  end
end
