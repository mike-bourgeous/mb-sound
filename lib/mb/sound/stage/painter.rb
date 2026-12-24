module MB
  module Sound
    module Stage
      # Paints a Board into a Picture, once a frame, for one place on one
      # screen: it keeps that place's pictures, the echoes in them, and where
      # chasing letters were.
      class Painter
        # How much later each letter of a chasing line is than the one before
        # it, in beats.
        BEHIND = 1 / 3.0

        # The most seconds of a chase kept.
        CHASE = 8.0

        attr_reader :board, :picture

        def initialize(board)
          @board = board
          @memory = {}
          @picture = nil
        end

        # The Board's elements in +columns+ x +rows+ cells at +moment+, with
        # +channels+ (the latest samples of the mix, or nil) for scopes.  The
        # same Picture each time while the size stays.
        def paint(columns, rows, moment, channels = nil)
          elements = @board.elements
          unless @picture&.columns == columns && @picture.rows == rows
            @picture = Picture.new(columns, rows)
            @memory = {}
          end
          @memory.delete_if { |n, _| !elements.key?(n) } if @memory.length > elements.length
          @picture.clear
          elements.each_value { |e| paint_element(e, moment, channels) }
          @picture
        end

        private

        def paint_element(e, moment, channels)
          m = (@memory[e.name] ||= {})
          m.clear unless m[:kind] == e.kind
          m[:kind] = e.kind
          pic = e.fx.empty? ? @picture : Effects.room(m, @picture).clear
          light = @board.value(e, :light)
          public_send_kind(e, pic, light, moment, channels, m) if light > 0.001
          return if e.fx.empty?

          steps = (m[:steps] ||= {})
          e.fx.words.zip(e.fx.steps).each do |word, step|
            pic = Effects.apply(step, pic, @board.value(e, word), moment, steps[word] ||= {})
          end
          @picture.add(pic)
        end

        def public_send_kind(e, pic, light, moment, channels, memory)
          case e.kind
          when :big_scope then scope(e, pic, light, channels, memory)
          when :code then code(e, pic, light, memory)
          else big(e, pic, light, moment, memory)
          end
        end

        # The place (in dots) of what is +w+ x +h+ dots, by its x and y.
        def corner(e, pic, w, h)
          [(pic.width - w) / 2.0 + @board.value(e, :x) / 100.0 * pic.width, (pic.height - h) / 2.0 - @board.value(e, :y) / 100.0 * pic.height]
        end

        def big(e, pic, light, moment, memory)
          size = @board.value(e, :size)
          text = e.text == :typed ? UI.typed_line.to_s.rstrip : e.text
          return if text.strip.empty?

          chase = moved(memory, @board.value(e, :chase), moment)
          if e.text == :typed
            rows, (w, h) = Letters.lay(text.lines.first.chomp, pic.width, pic.height * 0.5)
            roles = Letters.ruby_roles(text.lines.first.chomp)
          else
            w, h = Letters.fit(text, pic.width, pic.height)
            at = 0
            rows = text.split("\n", -1).map { |l| [at, l, (rows_wide(text) - l.length) / 2.0].tap { at += l.length } }
          end
          # (whole dots: a size that moves makes few different letters)
          w = [(w * size).round, 1].max
          h = [(h * size).round, 1].max
          x, y = corner(e, pic, w * rows.map { |_, l, i| l.length + i * 2 }.max, h * rows.length)
          rows.each_with_index do |(start, line, indent), i|
            pic.write(line, x + indent * w, y + i * h, w, h, color: e.color, roles: roles && roles[start, line.length], light: light) { |k|
              [0, chase ? -chase.call((start + k) * BEHIND * 60 / moment.bpm) / 100.0 * pic.height : 0]
            }
          end
        end

        # A line of Ruby (or a few) as if typed, from when it was first drawn.
        def code(e, pic, light, memory)
          memory.merge!(code: e.text, since: MB::U.clock_now) if memory[:code] != e.text
          size = @board.value(e, :size)
          wide = (pic.width * size.clamp(0.1, 1.0)).round
          high = (pic.height * 0.5 * size).round
          x, y = corner(e, pic, wide, high)
          Letters.write_ruby(pic, e.text, x: x, y: y, w: wide, h: high, typed: ((MB::U.clock_now - memory[:since]) * Show::TYPING * [e.text.length / Show::TYPING / Show::MOST_TYPING, 1].max).ceil, light: light)
        end

        def rows_wide(text) = text.split("\n", -1).map(&:length).max

        # Where the chase knob was some seconds ago, as a Proc of the seconds,
        # or nil while it rests at 0.
        def moved(memory, value, moment)
          list = (memory[:chase] ||= [])
          list.clear if list.any? && moment.seconds < list.last[0]
          list.pop if list.any? && list.last[0] == moment.seconds
          list << [moment.seconds, value]
          list.shift while list.length > 2 && moment.seconds - list[1][0] > CHASE
          return nil if list.all? { |_, v| v.abs < 0.01 }

          ->(ago) {
            t = moment.seconds - ago
            i = list.bsearch_index { |s, _| s >= t }
            next list.first[1] if i.nil? || i == 0

            (a, u), (b, v) = list[i - 1], list[i]
            u + (v - u) * (t - a) / (b - a)
          }
        end

        def scope(e, pic, light, channels, memory)
          size = @board.value(e, :size)
          w = (pic.width * 0.94 * size).round
          h = (pic.height * 0.5 * size).round
          x, y = corner(e, pic, w, h)
          data = (memory[:wave] ||= Wave.new).of(channels)
          pic.trace(data, x: x.round, y: y.round, w: w, h: h, pen: (pic.height / 28.0 * size).clamp(2.0, 14.0), rgb: Stage.rgb(e.color).map { |v| v * light })
        end
      end
    end
  end
end
