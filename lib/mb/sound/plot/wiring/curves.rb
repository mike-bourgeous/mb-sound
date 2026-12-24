module MB
  module Sound
    module Plot
      module Wiring
        # The curves modules draw (Wiring::Curve): a shaper's transfer, a
        # filter's response at the moment shown.
        module Curves
          POINTS = 400

          module_function

          # The curve of module draft +d+ (Reader#draft), or nil.
          def of(d, at, span, rate)
            case d[:kind]
            when :shaper then d[:node].is_a?(GraphNode::Shaper) ? transfer(d) : measured(d, at, span)
            when :filter then response(d, at, rate)
            end
          rescue StandardError
            nil # (a filter that can't be drawn at rest: its face shows the waves)
          end

          def curve(kind, x, y, **rest)
            Curve.new(kind: kind, x: Numo::DFloat.cast(x).freeze, y: Numo::DFloat.cast(y).freeze, **rest)
          end

          def transfer(d)
            s = d[:node].preview_data
            top = d[:input] ? [d[:input].abs.max.to_f, 1.0].max : 1.0
            x = Numo::SFloat.linspace(-top, top, POINTS)
            y = Kernels.shape(x.dup.inplace!, s[:mode], s[:p1], s[:p2], false, [0.0, 0.0, 0.0, 0]).not_inplace!
            curve(:transfer, x, y)
          end

          # A shaper with no curve of its own to read: what came out for
          # what went in, over the window (nil when it isn't one curve).
          def measured(d, _at, _span)
            i = d[:input]
            o = d[:wave]
            return nil unless i && o && i.abs.max > 0

            top = [i.abs.max.to_f, 1.0].max
            bins = 120
            k = Numo::Int32.cast(((i / top + 1) / 2 * (bins - 1)).round)
            x = []
            y = []
            bins.times do |b|
              hit = k.eq(b).where
              next if hit.empty?

              x << (b / (bins - 1.0) * 2 - 1) * top
              y << o[hit].median.to_f
            end
            x.length < 4 ? nil : curve(:transfer, x, y)
          end

          def response(d, at, rate)
            s = d[:node].preview_data
            wave = d[:cutoff]
            now = wave && wave.length > at ? wave[at].to_f : s[:cutoff].to_f
            lo, hi = wave&.minmax
            f, db = Presets.response_db(filter_at(d[:node], s, now.clamp(10.0, rate * 0.45), rate), rate)
            curve(:response, f, db, now: now, sweep: lo && hi - lo > 1e-3 * hi.abs ? [lo.to_f, hi.to_f].freeze : nil)
          end

          def filter_at(node, s, cutoff, rate)
            if node.is_a?(GraphNode::FourPole)
              Filter::FourPole.new(cutoff: cutoff, resonance: s[:resonance].clamp(0.0, 1.0), mode: s[:mode], self_oscillate: s[:self_oscillate], compensation: s[:compensation],
                                   resonance_curve: s[:resonance_curve], normalize: s[:normalize], tuning: s[:tuning], sample_rate: rate)
            elsif s[:structure] == :svf
              Filter::SVF.new(s[:filter_type], rate, cutoff, quality: s[:quality], gain: s[:gain])
            else
              Filter::Cookbook.new(s[:filter_type], rate, cutoff, quality: s[:quality], db_gain: s[:db_gain])
            end
          end
        end
      end
    end
  end
end
