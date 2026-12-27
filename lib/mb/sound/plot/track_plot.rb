module MB
  module Sound
    module Plot
      # What `plot` shows for the name of something in the set, as it is now: a
      # track's sound (TrackSound) or a drawn curve or wave in it (TrackCurve).
      # The plot pane asks for #current each time it draws, so the picture follows
      # the knobs (the maintainer, 2026-12-27: "the wave plot is not updating",
      # with `plot wave`, the curve he had typed, and a fader on its points).
      module TrackPlot
        # The one for +name+ (:bass, 1, :"bass/wave", :"bass/wave/3") in +session+.
        # Raises ArgumentError where there is none, saying what there is.
        def self.of(name, session, samples: 960)
          return TrackCurve.new(name, session) if Session::Name.path?(name)
          return TrackSound.new(name, session, samples: samples) if session.ui_graph(name) && !session.chain_name?(name)

          curves = TrackCurve.names(session)
          playing = session.ui_graphs.keys
          why = "#{name.inspect} is #{name == :master ? 'the whole mix' : 'a bus'} (ui.show :scope shows the mix)" if session.chain_name?(name)
          why ||= session.arrangement.tracks.key?(name) ? "#{name.inspect} isn't playing (bg #{name.inspect})" : "nothing called #{name.inspect} plays#{GraphIO.suggest(name, playing)}"
          raise ArgumentError, "plot: #{why}; plot takes a sound, data, a track that plays (its sound), " \
                               "or a curve of one (#{curves.empty? ? ':"bass/wave"' : curves.first(3).map(&:inspect).join(', ')})"
        end

        # The sound of a player: its last +samples+ samples in the mix.
        class TrackSound
          # Seconds #current waits for the first samples.
          WAIT = 0.3

          def initialize(name, session, samples: 960)
            @name = name
            @session = session
            @samples = samples
            @scope = session.watch_track(name)
            @top = UI::WaveView::HeldEnd.new
          end

          # The chart now.
          def current
            data = @scope.latest(@samples, @session.frame)
            data = [data[0]] if data && data.length == 2 && data[0] == data[1]
            peak = data ? data.map { |d| d.abs.max.to_f }.max : 0.0
            top = peak > 0 ? @top.hold(peak, false) : @top.size || 1.0
            title = "#{@name}#{': silent' unless peak > 0}"
            Plot.chart(title: title, legend: false) { |c|
              c.x :time, sample_rate: @session.sample_rate
              c.y Scale::Linear.new(-top..top)
              (data || [Numo::SFloat.zeros(@samples)]).each { |d| c.line d }
            }
          end

          # Waits (a playing session's clock, WAIT at most) for enough to draw.
          def wait
            return self unless @session.realtime?

            from = nil
            stop = MB::U.clock_now + WAIT
            until MB::U.clock_now > stop
              heard = @scope.heard
              from ||= heard
              break if heard && heard - from >= @samples
              sleep 0.005
            end
            self
          end

          def close = @session.unwatch_track(@scope)
        end

        # A drawn curve whose points are knobs (Curve::Handles), as they stand.
        class TrackCurve
          # Every curve with knobs in +session+: [:"bass/wavetable/wave", ...].
          def self.names(session, owner = nil)
            session.knobs.keys.filter_map { |k| Curve::Handles.point_of(k)&.first }.uniq.select { |n| owner.nil? || Session::Name[n].owner == owner }
          end

          attr_reader :name

          def initialize(name, session)
            @session = session
            owner = Session::Name[name].owner
            @name = path_of(name) or raise ArgumentError, "plot: #{name.inspect} is no curve or wave with points#{others(owner)}; plot #{owner.inspect} shows its sound"
            @owner = owner
            find or raise ArgumentError, "plot: #{@name.inspect} is in nothing that plays"
          end

          # The chart now.
          def current
            look_again
            @points.each { |knob, kind, i| (v = knob.latest_value).is_a?(Numeric) && @handles[kind, i] && (@handles[kind, i] = v) }
            return @chart if @chart && @drawn == @handles.turns

            @drawn = @handles.turns
            d = @handles.preview
            @chart = Plot.chart(title: @name.to_s, legend: false, grid: true) { |c| Panels::CurveView.draw(d, c) }
          end

          def wait = self
          def close = nil

          private

          # The curve's whole path for +name+, a short one or a point of it too.
          def path_of(name)
            [name, Curve::Handles.name_of(name, 0, :height)].each do |n|
              k = @session.heard_view { @session.knob!(n) }
              at = Curve::Handles.point_of(k.name) and return at[0]
            rescue Session::Knobs::AmbiguousPath => e
              raise ArgumentError, "plot: #{e.message}"
            rescue ArgumentError
              next # (no knob of that name)
            end
            nil
          end

          def others(owner)
            list = TrackCurve.names(@session, owner)
            list.empty? ? " (#{owner.inspect} has none)" : " (#{owner.inspect} has #{list.map(&:inspect).join(', ')})"
          end

          # The track plays another graph now (its line typed again): the curve in
          # that one, or the last picture where it has none.
          def look_again
            now = @session.ui_graph(@owner)
            find(now) if now && !now.equal?(@graph)
          end

          def find(graph = @session.ui_graph(@owner) || @session.arrangement.idle_graph(@owner))
            @graph = graph or return false
            knobs = @session.knobs.select { |k, _| Curve::Handles.point_of(k)&.first == @name }
            node = UI::Inspect.roots(graph).lazy.flat_map { |r| UI::Inspect.nodes_of(r) }.find { |n| plays?(n, knobs) } or return false
            @handles = node.curve_handles.dup
            @points = knobs.map { |n, k| [k, *Curve::Handles.point_of(n).values_at(2, 1)] }
            @chart = nil
            true
          end

          # True for the node whose points are +knobs+.
          def plays?(node, knobs)
            return false unless node.respond_to?(:curve_handles) && node.curve_handles && node.respond_to?(:cell_of)
            %i[wave curve].any? { |w| (k = node.cell_of(Curve::Handles.name_of(w, 0, :height))) && knobs.each_value.any? { |x| x.equal?(k) } }
          end
        end
      end
    end
  end
end
