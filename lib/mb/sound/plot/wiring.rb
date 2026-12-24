module MB
  module Sound
    module Plot
      # The wiring diagram (design/notes/drawing.md, "Modules that are
      # plots"): a graph as modules and cables, with what every module put
      # out while one note played.  This file is the plain data every view
      # draws from (the map, a box with its neighbors, the lens); it knows
      # no graph nodes and does no drawing.  MB::Sound::Plot.wiring reads a
      # graph into it.
      module Wiring
        # One module.  +title+ and +name+ (its title without the numbers),
        # +kind+ (:osc, :shaper, :filter, :env, :mix, :delay, :scope: picks
        # its face), +rows+ (its settings, [[name, text], ...]), +wave+
        # (what it put out: a frozen SFloat, nil if it couldn't be heard),
        # +input+ (what its main input got), +pitch+ (Hz, an oscillator
        # whose frequency moves), +slow+ (it hardly moves within the
        # window: drawn over the whole note), +curve+ (a Curve or nil),
        # +read_back+ (samples: where a delay reads), +copies+ (the waves
        # of the copies folded into it), +over+ (dB over full scale at the
        # sound's output, or nil), +full+ (the level that is full scale
        # there), +key+ (what names the module to whoever read the graph,
        # nil unless asked for: the sound-design screen's rows).
        Part = Data.define(:title, :name, :kind, :rows, :wave, :input, :pitch, :slow, :curve, :read_back, :copies, :over, :full, :key) do
          def initialize(title:, name: title, kind: :scope, rows: [], wave: nil, input: nil, pitch: nil, slow: false, curve: nil,
                         read_back: nil, copies: [], over: nil, full: 1.0, key: nil) = super

          # True for a wave that never crosses zero: a gate, a gesture, a
          # level, rather than sound.
          def one_sided? = !wave.nil? && wave.length > 0 && (wave.min >= 0 || wave.max <= 0)
        end

        # A cable from part +from+ into part +to+ (indexes): +row+ is the
        # settings row it drives (nil: a main input), +label+ the gain that
        # folded into it, +type+ (:audio, :control), +feedback+.
        Cable = Data.define(:from, :to, :row, :label, :type, :feedback) do
          def initialize(from:, to:, row: nil, label: nil, type: :audio, feedback: false) = super
        end

        # What a module does, as a curve: a shaper's transfer (+kind+
        # :transfer, +x+ in and +y+ out) or a filter's response (:response,
        # Hz and dB, +now+ its cutoff in the window, +sweep+ the cutoff's
        # [lowest, highest] over the note, nil when it holds still).
        Curve = Data.define(:kind, :x, :y, :now, :sweep) do
          def initialize(kind:, x:, y:, now: nil, sweep: nil) = super
        end

        # A whole diagram: +parts+ (sources first), +cables+, the sample
        # +rate+, the window the scopes show (+at+, +span+, in samples),
        # +period+ (samples of the note's period, nil when unpitched),
        # +title+, +total+ (nodes the graph has).  Everything in it is
        # frozen and holds no graph node, so any thread may keep it.
        Snapshot = Data.define(:parts, :cables, :rate, :at, :span, :period, :title, :total) do
          include MB::Sound::OneLinePrint # (pp prints the inspect below: Pry results in one line)

          # The samples of +wave+ the scopes show, or nil.
          def window(wave)
            wave && wave.length >= at + span ? wave[at...at + span].dup : nil
          end

          # The cables into part +i+.
          def into(i) = cables.select { |c| c.to == i }

          # The cables out of part +i+.
          def out_of(i) = cables.select { |c| c.from == i }

          # The index of part +which+: a number (from 0; negative counts
          # from the output), or a name or the start of a title (:lp4,
          # 'saw 110'; the one nearest the output).  Raises ArgumentError
          # naming the parts there are.
          def index(which)
            i = which.is_a?(Integer) ? (which.negative? ? which + parts.length : which) : named(which.to_s)
            return i if i&.between?(0, parts.length - 1)

            names = parts.map(&:name).uniq
            guess = DidYouMean::SpellChecker.new(dictionary: names).correct(which.to_s).first
            raise ArgumentError, "No box #{which.inspect} in this drawing#{" (did you mean #{guess.inspect}?)" if guess}: it has #{names.join(', ')}"
          end

          # Part +i+ with what feeds it and what it feeds, the rest left
          # out.
          def near(i)
            keep = ([i] + cables.flat_map { |c| c.from == i || c.to == i ? [c.from, c.to] : [] }).uniq.sort
            pick(keep, cables.select { |c| c.from == i || c.to == i })
          end

          # The parts (indexes) the sound itself goes through: from the
          # output back through main inputs, slow signals (an envelope
          # times the sound) left out.
          def heard
            ins = cables.reject(&:row).group_by(&:to)
            seen = {}
            stack = parts.each_index.select { |i| out_of(i).all?(&:feedback) }
            until stack.empty?
              i = stack.pop
              next if seen[i]

              seen[i] = true
              main = (ins[i] || []).map(&:from)
              fast = main.reject { |k| parts[k].slow || parts[k].kind == :env }
              stack.concat(fast.empty? ? main : fast)
            end
            seen.keys.sort
          end

          # Only parts +keep+ (indexes).  The others are left out; one
          # between two kept parts hands its cables on.
          def only(keep)
            wires = cables
            (parts.each_index.to_a - keep).each do |i|
              ins, rest = wires.partition { |c| c.to == i }
              outs, wires = rest.partition { |c| c.from == i }
              ins = ins.reject(&:row)
              wires += ins.reject { |a| a.from == i }.flat_map { |a| outs.reject { |b| b.to == i }.map { |b| b.with(from: a.from, label: nil, feedback: a.feedback || b.feedback) } }
            end
            pick(keep, wires.uniq { |c| [c.from, c.to, c.row, c.feedback] })
          end

          # Copies (a unison's saws, a filter a channel) as one part each:
          # parts of the same kind and name, wired the same way to parts
          # that are copies too.  By shape alone, so it needs no groups in
          # the graph; the copies' waves are kept (Part#copies).
          def fold_copies = folding[0]

          # #fold_copies' Snapshot, and the index in it of each part.
          def folding
            keys = copy_keys
            groups = parts.each_index.group_by { |i| keys[i] }.values.sort_by(&:first)
            return [self, parts.each_index.to_a] if groups.length == parts.length

            at = groups.each_with_index.flat_map { |g, k| g.map { |i| [i, k] } }.to_h
            folded = groups.map { |g| g.length == 1 ? parts[g[0]] : fold(g) }
            wires = cables.map { |c| c.with(from: at[c.from], to: at[c.to]) }.group_by { |c| [c.from, c.to, c.row, c.feedback] }.map { |_, l|
              labels = l.map(&:label).uniq
              labels.length == 1 ? l[0] : l[0].with(label: "#{labels.length} gains".freeze)
            }
            new = with(parts: folded.freeze, cables: wires.freeze)
            order = new.topological
            [new.sorted, parts.each_index.map { |i| order.index(at[i]) }]
          end

          # The same diagram with every part after what feeds it.
          def sorted
            order = topological
            back = order.each_with_index.to_h
            with(parts: order.map { |i| parts[i] }.freeze, cables: cables.map { |c| c.with(from: back[c.from], to: back[c.to]) }.freeze)
          end

          # Deepest first: a side chain ends just before what reads it.
          def topological
            waiting = Array.new(parts.length, 0)
            cables.each { |c| waiting[c.to] += 1 unless c.feedback }
            outs = cables.reject(&:feedback).group_by(&:from)
            ready = parts.each_index.select { |i| waiting[i] == 0 }
            order = []
            until ready.empty?
              i = ready.pop
              order << i
              outs[i]&.each { |c| ready << c.to if (waiting[c.to] -= 1) == 0 }
            end
            order | parts.each_index.to_a
          end

          def inspect = "#<MB::Sound::Plot::Wiring::Snapshot #{parts.length} modules, #{cables.length} cables#{" #{title.inspect}" if title}>"

          private

          def named(text)
            parts.rindex { |p| p.name == text } || parts.rindex { |p| p.title == text } || parts.rindex { |p| p.title.start_with?(text) }
          end

          def pick(keep, list)
            at = keep.each_with_index.to_h
            with(parts: keep.map { |k| parts[k] }.freeze, cables: list.map { |c| c.with(from: at[c.from], to: at[c.to]) }.freeze)
          end

          # Classes of parts that look alike, split until they hold still.
          def copy_keys
            ins = cables.group_by(&:to)
            outs = cables.group_by(&:from)
            keys = parts.map { |p| [p.title, p.kind, p.rows.map(&:first)].hash }
            loop do
              count = keys.uniq.length
              keys = parts.each_index.map { |i|
                [keys[i], (ins[i] || []).map { |c| [keys[c.from], c.row.to_i, c.feedback ? 1 : 0].hash }.uniq.sort,
                 (outs[i] || []).map { |c| [keys[c.to], c.row.to_i].hash }.uniq.sort].hash
              }
              return keys if keys.uniq.length == count
            end
          end

          # Parts +group+ (indexes) as one.
          def fold(group)
            first = parts[group[0]]
            rows = first.rows.each_with_index.map { |(name, text), k|
              texts = group.map { |i| parts[i].rows[k][1] }.uniq
              [name, texts.length == 1 ? text : "#{texts.length} values".freeze].freeze
            }
            first.with(title: "#{first.title} ×#{group.length}".freeze, rows: rows.freeze,
                       copies: (first.copies + group.drop(1).flat_map { |i| [parts[i].wave, *parts[i].copies].compact }).freeze, over: group.filter_map { |i| parts[i].over }.max)
          end
        end

        # +v+ in as few characters as say it: 3 digits, no trailing zeros.
        def self.number(v)
          return '?' unless v.is_a?(Numeric) && v.to_f.finite?

          a = v.abs
          a >= 100 ? v.round.to_s : a >= 10 ? format('%.1f', v).sub(/\.0\z/, '') : format('%.3g', v)
        end
      end
    end
  end
end
