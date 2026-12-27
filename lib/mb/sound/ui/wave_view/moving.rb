# frozen_string_literal: true

module MB
  module Sound
    module UI
      module WaveView
        # Live displays that need every buffer's values, not only the newest
        # (ui-waves-2; the maintainer, 2026-12-26: "ui.waves :live works well
        # for the things it supports; I'd like it extended further"): how
        # hard a shaper is driven (ShaperDisplay), and the last seconds of a
        # glide, a drift, or a sample and hold (HistoryDisplay).  Tap#feed
        # gives them each buffer published since the last frame; both draw
        # without allocating (wave_budgets_spec).

        # Target kinds drawn by the displays of this file.
        MOVING_KINDS = %i[shaper history].freeze

        # The kind of display +node+ gets here (:shaper, :history), or nil.
        def self.moving_kind(node)
          case node
          when GraphNode::Shaper then :shaper
          when GraphNode::Drift, GraphNode::SampleHold, Notes::Glide then :history
          end
        end

        # .watch_for for a row of a MOVING_KINDS +kind+: +group+ is its
        # copies, +lane+ the one of the newest note.
        def self.watch_moving(session, feed, info, kind, group, lane)
          label = info.nodes[info.node].label
          lane = 0 unless group[lane]
          # (every voice's line is kept, so another voice's note shows its own
          # last seconds; past the tap's size, those of the voices beside it)
          first = kind == :shaper ? lane : lane - lane % Tap::MAX
          nodes = group[first, kind == :shaper ? 1 : Tap::MAX]
          t = @target
          t = nil unless t && t.kind == kind && t.label == label
          unless t && same_nodes?(t.view.nodes, nodes)
            view = t.view if t && kind == :shaper && group.any? { |n| n.equal?(t.view.nodes[0]) } # (another voice of the same row: its zoom stays)
            view ||= (kind == :shaper ? ShaperDisplay : HistoryDisplay).new(session.sample_rate)
            view.nodes = nodes
            keys = KEYS.fetch(kind)
            t = @target = Target.new(label: label, kind: kind, watch: nodes.flat_map { |n| keys.map { |k| [n, k].freeze } }.freeze, keys: keys, view: view)
          end
          t.view.lane = lane - first
          attach_output(nil, 0)
          attach_drive(kind == :shaper ? nodes[0] : nil)
          t
        end

        def self.same_nodes?(a, b)
          a.length == b.length && a.each_index.all? { |i| a[i].equal?(b[i]) }
        end

        # Has +shaper+ (nil: none) keep its input's range, and the one before
        # it stop.
        def self.attach_drive(shaper)
          @driven.watch_drive(false) if @driven && !@driven.equal?(shaper)
          @driven = shaper
          shaper&.watch_drive(true)
        end

        # What the displays of this file share: the nodes they watch, the
        # voice shown, and the last buffer they were given.
        class MovingDisplay
          attr_reader :nodes, :picture, :rate

          # The tap's last buffer read (Tap#feed).
          attr_accessor :seq

          # The shown one of #nodes.
          attr_accessor :lane

          def initialize(rate)
            @rate = rate.to_f
            @nodes = [].freeze
            @lane = 0
            @seq = 0
            @picture = Picture.new(nil, -1.0, 1.0, -1, String.new(capacity: 96, encoding: Encoding::UTF_8))
          end

          def nodes=(nodes)
            @nodes = nodes.dup.freeze
          end

          def node = @nodes[@lane]
          def why = nil
          def supported? = true

          private

          # Appends +v+ with the decimals that show a change within +span+
          # (two for 1 to 100).
          def number(buf, v, span)
            dec = span >= 100 ? 0 : (span >= 1 ? 2 : (span >= 0.1 ? 3 : 4))
            Label.fixed(buf, v.abs * Label::POW10[dec] < 0.5 ? 0.0 : v, dec)
          end
        end

        # A shaper's transfer curve with a mark where its input reaches now:
        # the side of zero it goes further on, rising at once and falling
        # FALL_DB a second.  The curve is the shaper's own (its kernel,
        # without antialiasing) over an input range wide enough for its bend
        # and for the signal.  The title gives the input there, what the shaper
        # does to it in decibels, and the output.
        class ShaperDisplay < MovingDisplay
          POINTS = 257
          FALL_DB = 24.0
          SILENT = 1e-4

          # Bends above this shape numbers, not levels: no decibels.
          LEVELS = 8

          # Frames the input stays under 45 % of the range before the range
          # halves.
          RANGE_FRAMES = 60

          def initialize(rate)
            super
            @low = @high = 0.0
            @frames = nil
            @below = false # (the mark is on the negative side)
            @span = nil
            @quiet = 0
            @curve = Numo::SFloat.zeros(POINTS)
            @one = Numo::SFloat.zeros(1)
            @plain = [0.0, 0.0, 0.0, 0] # (the kernel's state argument, unused without antialiasing)
            @mm = [0.0, 0.0]
            @mode = @p1 = @p2 = @drawn = nil
          end

          # How far the input goes below and above zero now.
          attr_reader :low, :high

          # One buffer's lowest and highest input (Tap#feed).
          def take(values, base, frames)
            fall = @frames && frames > @frames ? Math.exp(-FALL_DB / 20 * Math.log(10) * (frames - @frames) / @rate) : 1.0
            @frames = frames
            lo = values[base]
            hi = values[base + 1]
            @low *= fall
            @high *= fall
            @low = lo if lo.finite? && lo < @low
            @high = hi if hi.finite? && hi > @high
          end

          # The Picture, +w+ cells wide.
          def draw(label, w)
            n = node
            @below = @below ? -@low * 1.05 >= @high : -@low > @high * 1.05
            x = @below ? @low : @high
            follow(n, x.abs)
            pic = @picture
            pic.data = @curve
            silent = x.abs < SILENT
            pic.mark = silent || w <= 0 ? -1 : ((x + @span) / (2 * @span) * (2 * w - 1)).round.clamp(0, 2 * w - 1)
            title = pic.title.clear << label
            return title << ': silent live' && pic if silent
            @one[0] = x
            y = Kernels.shape(@one.inplace!, n.mode, n.p1, n.p2, false, @plain).not_inplace![0]
            number(title << ': ', x, @span) << ' in, '
            if y != 0 && @least <= LEVELS # (not for a clip that keeps a frequency in range)
              db = 20 * Math.log10(y.abs / x.abs)
              title << '+' if db >= 0.05
              Label.fixed(title, db.abs < 0.05 ? 0.0 : db, 1) << ' dB, ' # (first of the two: a narrow pane cuts the end)
            end
            number(title, y, @span) << ' out live'
            pic
          end

          private

          # The input range that shows shaper +n+'s bend: twice its limit, or
          # eight of a quantizer's steps.
          def bend(n)
            case n.mode
            when :softclip then 2 * n.p2.abs
            when :clip
              a = n.p1.finite? ? n.p1.abs : 0.0
              b = n.p2.finite? ? n.p2.abs : 0.0
              2 * (a > b ? a : b)
            when :quantize then 8 * n.p1 < 2 ? 8 * n.p1 : 2.0
            else 1.0
            end
          end

          # Redraws the curve when the shaper was turned, or when input +peak+
          # needs a wider (at once) or a narrower range.
          def follow(n, peak)
            unless n.mode == @mode && n.p1 == @p1 && n.p2 == @p2
              @mode = n.mode
              @p1 = n.p1
              @p2 = n.p2
              @least = bend(n)
              @least = 1.0 unless @least > 0
              @span = @least
              @drawn = nil
            end
            @span *= 2 while peak > @span
            @quiet = peak < @span * 0.45 && @span > @least ? @quiet + 1 : 0
            if @quiet >= RANGE_FRAMES
              @span /= 2
              @quiet = 0
            end
            return if @drawn == @span
            @drawn = @span
            i = 0
            while i < POINTS
              @curve[i] = @span * (2.0 * i / (POINTS - 1) - 1)
              i += 1
            end
            Kernels.shape(@curve.inplace!, @mode, @p1, @p2, false, @plain).not_inplace!
            Kernels.min_max(@curve, @mm)
            @picture.lo = @mm[0]
            @picture.hi = @mm[1] > @mm[0] ? @mm[1] : @mm[0] + 1.0
          end
        end

        # The last seconds of a value as a line that moves left, the newest
        # at the right edge: a glide's note number, a drift, a sample and
        # hold.  A line for each voice (up to Tap::MAX), the newest note's
        # shown.  Time is the output's, by the frames published, so a slow
        # screen loses nothing up to Tap::SLOTS buffers.
        class HistoryDisplay < MovingDisplay
          BINS = 480

          # Seconds shown: glides take tenths of a second, drifts seconds.
          SECONDS = { glide: 3, hold: 4, drift: 10 }.freeze

          # Seconds without a buffer that leave a gap in the line.
          GAP = 0.25

          NOTES = (0..127).map { |n| "#{%w[C C# D D# E F F# G G# A A# B][n % 12]}#{n / 12 - 1}".freeze }.freeze

          def initialize(rate)
            super
            @win = Numo::SFloat.new(BINS)
            @mm = [0.0, 0.0]
            @bin = nil
          end

          attr_reader :kind, :seconds

          def nodes=(nodes)
            super
            @kind = case nodes[0]
                    when Notes::Glide then :glide
                    when GraphNode::SampleHold then :hold
                    else :drift
                    end
            @seconds = SECONDS.fetch(@kind)
            @bin_frames = (@rate * @seconds / BINS).round
            @bin_frames = 1 if @bin_frames < 1
            @lines = nodes.map { Numo::SFloat.new(BINS).fill(Float::NAN) }
            # (the same with the gaps filled in, for the range)
            @whole = nodes.map { Numo::SFloat.zeros(BINS) }
            @last = Array.new(nodes.length)
            @bin = nil
          end

          # One buffer's value for every node (Tap#feed).
          def take(values, base, frames)
            b = frames / @bin_frames
            was = @bin
            was = nil if was && b < was # (another output's count)
            steps = was ? b - was : 1
            gap = was && steps * @bin_frames > GAP * @rate && steps > 1
            i = 0
            while i < @last.length
              v = values[base + i]
              put(i, was || b - 1, b, v, gap) if v.finite?
              i += 1
            end
            @bin = b
          end

          def draw(label, _w)
            v = @last[@lane]
            return nil unless v
            at = (@bin + 1) % BINS
            Kernels.circular_read(@whole[@lane], at, BINS, @win)
            Kernels.min_max(@win, @mm)
            Kernels.circular_read(@lines[@lane], at, BINS, @win)
            pic = @picture
            pic.data = @win
            range(pic)
            title = pic.title.clear << label << ' '
            number(title, v, pic.hi - pic.lo)
            title << ' ' << NOTES[v.round] if @kind == :glide && v > -0.5 && v < 127.5
            title << ' live, last '
            Label.int(title, @seconds) << ' s'
            pic
          end

          private

          # Value +v+ of node +i+ from the bin after +was+ to +b+: straight
          # from the last value, a sample and hold's as a step.
          def put(i, was, b, v, gap)
            line = @lines[i]
            whole = @whole[i]
            last = @last[i]
            whole.fill(v) unless last
            last ||= v
            @last[i] = v
            n = b - was
            return line[b % BINS] = whole[b % BINS] = v if n <= 1
            k = n > BINS ? b - BINS + 1 : was + 1
            while k < b
              x = @kind == :hold ? last : last + (v - last) * (k - was) / n
              line[k % BINS] = gap ? Float::NAN : x
              whole[k % BINS] = x
              k += 1
            end
            line[b % BINS] = whole[b % BINS] = v
          end

          # The values shown: a drift's and a random hold's own range; for a
          # glide whole notes around what is in view, three at least.
          def range(pic)
            lo = @mm[0]
            hi = @mm[1]
            n = node
            if @kind == :glide
              lo = (lo - 1).floor.to_f
              hi = (hi + 1).ceil.to_f
            elsif @kind == :drift || n.source.nil?
              a = n.range.begin
              b = n.range.end
              a, b = b, a if b < a
              lo = a if a < lo
              hi = b if b > hi
            end
            unless hi - lo > 1e-6
              pad = lo.abs * 0.1 > 1e-3 ? lo.abs * 0.1 : 1e-3
              lo -= pad
              hi += pad
            end
            pic.lo = lo
            pic.hi = hi
          end
        end
      end
    end
  end
end
