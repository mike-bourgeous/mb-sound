module MB
  module Sound
    class Session
      # The Session's side of the terminal UI's feed (MB::Sound::UI::Feed,
      # design/notes/terminal_ui.md): the render thread hands the feed each
      # buffer's mix and, when the feed wants a new snapshot, the players,
      # buses, and master chains with the CPU time each took since the last
      # one.  The UI never calls Session methods that take the render lock
      # (like #players) per frame; everything fast comes through here.
      module UIFeed
        # A player, bus, or master chain as the UI sees it: +name+, +kind+
        # (:player, :bus, :master), +state+ (:playing, :starting,
        # :stopping, :fading, :ringing, :muted, :asleep), and +cpu+ (seconds
        # its graph took since the feed last read it); for players, +muted+
        # and +soloed+ (its own `mute`/`solo` flags; knobs-pane-keys-1, the
        # tracks pane's m and s keys).
        UIPart = Data.define(:name, :kind, :state, :cpu, :muted, :soloed) do
          def initialize(name:, kind:, state:, cpu:, muted: false, soloed: false)
            super
          end
        end

        # The terminal UI feed attached to this Session (see UI::Feed), or
        # nil.
        attr_reader :ui_feed

        # Attaches (or with nil detaches) a terminal UI feed: the render
        # thread calls its #capture (with the render lock held, when it
        # #wants_capture?) and #publish (after each buffer is written).
        # Graphs' CPU times are counted only while a feed is attached.
        def ui_feed=(feed)
          @ui_feed = feed
        end

        # Each current player's graph by name (the GraphNodeInput the
        # Session renders), then each bus's and the master's effects (a
        # Master::ChainGraph), for the terminal UI's inspector
        # (UI::Inspect): read under the players' mutex only, never the
        # render lock, so a poll thread may call it while the render thread
        # renders.  Callers read settings only (Traversable#param_info,
        # #to_ruby), never sample.
        def ui_graphs
          @mutex.synchronize {
            graphs = @players.values.select(&:current?).to_h { |p| [p.name, p.input] }
            [*@buses.map { |n, b| [n, b.chains.last] }, [ChainSounds::MASTER, @master_chains&.last]].each { |n, c| graphs[n] = c.chain_graph unless c.nil? || c.bypass? }
            graphs
          }
        end

        # Track +name+'s graph of #ui_graphs, or nil.
        def ui_graph(name)
          @mutex.synchronize { @players.each_value { |p| return p.input if p.name == name && p.current? } }
          chain_name?(name) ? ui_graphs[name] : nil
        end

        # The players, buses, and master chains with their CPU time since
        # the last call, resetting the counts (an Array of UIPart).  Called
        # by the feed on the render thread with the render lock held.
        def ui_parts
          out = []
          players = @mutex.synchronize { @players.values }
          players.group_by(&:name).each do |name, list|
            p = list.find(&:current?) || list.first
            cpu = 0.0
            list.each { |q| cpu += q.cpu || 0.0; q.cpu = 0.0 }
            out << UIPart.new(name: name, kind: :player, state: ui_player_state(p), cpu: cpu, muted: @muted.include?(name), soloed: @soloed.include?(name))
          end

          (@buses || {}).each_value do |b|
            cpu = 0.0
            b.chains.each { |c| cpu += c.cpu || 0.0; c.cpu = 0.0 }
            out << UIPart.new(name: b.name, kind: :bus, state: b.asleep ? :asleep : :playing, cpu: cpu)
          end

          chains = @master_chains || []
          unless chains.empty? || chains.all?(&:bypass?)
            cpu = 0.0
            chains.each { |c| cpu += c.cpu || 0.0; c.cpu = 0.0 }
            out << UIPart.new(name: :master, kind: :master, state: :playing, cpu: cpu)
          end

          out
        end

        private

        # A player's state for #ui_parts (the same rules as #players).
        def ui_player_state(p)
          if !p.current? && p.stop_at > @transport.position
            :stopping
          elsif !p.current? && p.ring&.active
            :ringing
          elsif !p.current?
            :fading
          elsif !p.heard?
            :starting
          elsif p.asleep || p.strip_level == 0 && p.strip_ramp.nil?
            :muted
          else
            :playing
          end
        end
      end
    end
  end
end
