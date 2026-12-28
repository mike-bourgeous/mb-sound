module MB
  module Sound
    module Plot
      module Panels
        # A drawn curve whose points turn (Curve::Handles#preview), as it is
        # now: the line, a cross at every point, and the one touched last (or
        # picked in the inspector) between two rules, its numbers in the title.
        module CurveView
          module_function

          # Points of the line.
          COUNT = 385

          # Draws preview data +d+ onto +chart+.  +focus+: the inspector's picked
          # setting (:"wave/3/joint"), or nil.
          def draw(d, chart, focus: nil)
            x = d[:x]
            y = d[:y]
            low, high = d[:range]
            chart.x :linear, x.first..x.last, label: d[:x_label]
            d[:log] ? chart.y(:log, low..high, label: d[:unit]) : chart.y(Scale::Linear.new(low..high, label: d[:unit], nice: false))
            i, kind = picked(focus) || d[:touched]
            if i && i < d[:points].length
              px, py = d[:points][i]
              chart.rule(x: px, color: 2)
              chart.rule(y: py, color: 2, dash: [1, 2])
              chart.title "▸#{i + 1}#{" #{kind}" unless kind.nil? || kind == :height}  #{d[:texts][i]}"
            end
            chart.line Numo::DFloat.cast(y), x: Numo::DFloat.cast(x), label: 'curve'
            crosses(chart, d, low, high)
            chart
          end

          # Each point as a small cross.
          def crosses(chart, d, low, high)
            wide = (d[:x].last - d[:x].first) / 150.0
            up = ->(y, n) { d[:log] ? y * (high / low)**(n / 40.0) : y + (high - low) * n / 40.0 }
            list = d[:points].flat_map { |x, y| (-2..2).flat_map { |k| [[x + k * wide, y], [x, up.(y, k)]] } }
            list = list.select { |x, y| x.between?(d[:x].first, d[:x].last) && y.between?(low, high) }
            chart.points Numo::DFloat.cast(list.map(&:last)), x: Numo::DFloat.cast(list.map(&:first)), color: 3, label: 'points'
          end

          # [index, kind] of setting +name+ of a curve's point, or nil.
          def picked(name)
            m = name.to_s.match(%r{(?:\A|/)(?:wave|curve)/(\d+)(?:/(x|joint))?\z}) or return nil
            [m[1].to_i - 1, (m[2] || 'height').to_sym]
          end
        end
      end
    end
  end
end
