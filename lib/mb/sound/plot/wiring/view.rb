module MB
  module Sound
    module Plot
      module Wiring
        # What `sound.draw(waves: true)` returns: the wiring diagram, which
        # prints itself in the console at the terminal's size.
        #
        #     d = L.inst.house_bass.(seq(A1).n1).draw(waves: true)
        #     d.near(:lp4)          # that box, what feeds it, and what it feeds
        #     d.near(:lp4).right    # the box it feeds (left: what feeds it)
        #     d.lens(:lp4)          # that box, large
        #     d.strips              # one above the other, for a narrow, tall terminal
        #
        # A map too big for the terminal leaves out its modulators, then its
        # sums and products; one still too wide shows the last box with its
        # neighbors.  Each says so above the drawing.
        class View
          # The Snapshot shown.
          attr_reader :snapshot

          # The index of the box picked, or nil for the whole map.
          attr_reader :picked

          # +show+ is :map, :near, :lens, or :strips.
          def initialize(snapshot, show: :map, picked: nil)
            @snapshot = snapshot
            @show = show
            @picked = picked
            freeze
          end

          # The box +which+ (a name, the start of a title, or a number from
          # 0) with what feeds it and what it feeds.
          def near(which = @picked || -1) = with(:near, @snapshot.index(which))

          # The box +which+, large: a shaper's curve between its input and
          # output, FM as pitch, wave, and partials, a filter's response
          # over its partials.
          def lens(which = @picked || -1) = with(:lens, @snapshot.index(which))

          # Every module as a strip, one above the other on one time axis,
          # its cables at the left: fits a narrow terminal, and is tall.
          def strips = with(:strips, nil)

          # The box that the picked one feeds (itself at the output).
          def right = step(:right)

          # The box that feeds the picked one (its main input).
          def left = step(:left)

          # The index of the box one step from box +i+: :right what it
          # feeds, :left what feeds it, :up and :down the next above or
          # below in +places+ (a Drawing's), +i+ when there is none.
          def self.neighbor(snapshot, i, way, places = nil)
            case way
            when :right then snapshot.out_of(i).min_by { |c| c.feedback ? 1 : 0 }&.to || i
            when :left then snapshot.into(i).min_by { |c| [c.feedback ? 1 : 0, c.row ? 1 : 0] }&.from || i
            else
              x, y, w, = places&.[](i)
              return i unless x

              places.each_with_index.select { |(x2, y2, w2, _), k| x2 && k != i && x2 < x + w && x < x2 + w2 && (way == :up ? y2 < y : y2 > y) }
                    .min_by { |(_, y2, _, _), k| [(y2 - y).abs, k] }&.last || i
            end
          end

          # The Drawing at most +width+ x +height+ cells (default: the
          # terminal's; a map that isn't as tall as that but fits its width
          # may be taller).
          def drawing(width: Terminal.width, height: [Terminal.height - 2, 12].max)
            case @show
            when :strips then Strips.draw(@snapshot, width)
            when :lens then Lens.draw(@snapshot, @picked, [width, 100].min, [height, 32].min)
            when :near then map(@snapshot.near(@picked), width, height, kept: [@picked]) || Lens.draw(@snapshot, @picked, width, [height, 24].min)
            else Map.draw(@snapshot, width, height, less: true) || Map.draw(@snapshot, width, nil, less: true) || too_wide(width, height)
            end
          end

          def size(**opts) = drawing(**opts).size

          def lines(width: nil, height: nil, **opts) = drawing(**{ width: width, height: height }.compact).lines(**opts)

          def to_s(**opts) = lines(**opts).join("\n")

          # Prints the drawing.  Returns nil.
          def show(io: $stdout, **opts)
            io.puts lines(**opts)
            nil
          end

          # Writes the drawing to +path+ (.txt, .ans, .html).  Returns
          # +path+.
          def save(path, width: nil, height: nil, **opts) = drawing(**{ width: width, height: height }.compact).save(path, **opts)

          # Shows the drawing when the console prints it.
          def pretty_print(q)
            q.text("\n" + to_s)
          end

          def inspect = "#<MB::Sound::Plot::Wiring::View #{@show}#{" #{@snapshot.parts[@picked].title.inspect}" if @picked} of #{@snapshot.parts.length} boxes>"

          private

          def with(show, picked) = View.new(@snapshot, show: show, picked: picked)

          def step(way) = with(@show == :lens ? :lens : :near, View.neighbor(@snapshot, @picked || @snapshot.parts.length - 1, way))

          def map(snap, w, h, kept: nil)
            picked = kept && snap.parts.index { |p| p.equal?(@snapshot.parts[kept[0]]) }
            Map.draw(snap, w, h, picked: picked) || Map.draw(snap, w, nil, picked: picked)
          end

          def too_wide(w, h)
            need = Layout.least(@snapshot)
            last = @snapshot.parts.length - 1
            say = "the last of #{last + 1} boxes (the map needs #{need[0]} columns)"
            near = @snapshot.near(last).with(title: say)
            Map.draw(near, w, h) || Map.draw(near, w, nil) || Lens.draw(@snapshot, last, w, [h, 24].min)
          end
        end
      end
    end
  end
end
