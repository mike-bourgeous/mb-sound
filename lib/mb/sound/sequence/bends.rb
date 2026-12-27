module MB
  module Sound
    module Sequence
      # What a clock has done, written down once for all who ask it (tween-
      # clock-2; the maintainer, 2026-12-26: "Tweens should be pure functions of
      # their clock, with the default clock being the session"): a Row wherever
      # its line bends or jumps.  Between two rows it is straight, so the place
      # at any frame is one multiplication away, whoever asks and in whatever
      # order.
      #
      # The Session writes a row at the start of a span whose tempo, pause, or
      # place isn't what the last row leads to (Session::Clocks#note_bend): a
      # tempo change, a pause and its end, a seek, and in a ramp every
      # TempoMap::CELL frames.  The Transport answers from them (#position,
      # #pieces, through Places) and foretells what comes after them.
      class Bends
        # Rows kept: a whole set at steady tempos, 68 s of a tempo that never
        # rests.  Playing asks for the block it renders.
        LIMIT = 4096

        # From frame +frame+ (run frame +run+, +odometer+ whole notes run) the
        # clock is at +pos+ whole notes and +seconds+ seconds of the song, and
        # moves +step+ whole notes a frame (0: it stands).  +tempo+ is the
        # tempo point in effect ([run frame, odometer, whole notes per frame],
        # one Array for all rows of a tempo), +generation+ the seek it follows,
        # +meters+ the meter map there was, and +ruler+ the Ruler its seconds
        # count from (one for all rows until a seek).  +notes+ and +bars+ are
        # what a move in bars counts (BarMove): whole notes and bars run, which
        # no seek takes back and only a +paused+ timeline stops (one that stands
        # because nothing plays lets them run on at its tempo).
        Row = Struct.new(:frame, :run, :odometer, :pos, :seconds, :step, :tempo, :generation, :meters, :ruler, :notes, :bars, :paused) do
          def moves? = step != 0
          def pos_at(frame) = pos + (frame - self.frame) * step
          def run_at(frame) = moves? ? run + (frame - self.frame) : run
          def seconds_at(frame, rate) = moves? ? seconds + (frame - self.frame) / rate : seconds

          # The whole notes a frame that moves in bars count, at +rate+ frames a
          # second.
          def pace(rate) = paused ? 0r : tempo&.last || ruler.pace / rate

          # Whole notes and bars run at +frame+.
          def run_on(frame, rate)
            n = (frame - self.frame) * pace(rate)
            [notes + n, bars + (moves? ? Bends.bar_at(meters, pos + n) - Bends.bar_at(meters, pos) : n / Bends.meter_at(meters, pos).bar_length)]
          end
        end

        # The entry of meter map +meters+ in effect at +pos+, and the bar there.
        def self.meter_at(meters, pos) = meters.reverse_each.find { |m| m.pos <= pos } || meters[0]
        def self.bar_at(meters, pos) = (m = meter_at(meters, pos)) && m.bar + (pos - m.pos) / m.bar_length

        # The seconds of the song by tempo map +map+ (nil: +pace+ whole notes a
        # second), as it was at frame +frame+: after a seek the song is where a
        # song played through that map would be, and counts on from there.
        Ruler = Struct.new(:map, :pace, :frame) do
          def seconds(pos) = map.nil? || map.static? ? pos / pace : map.seconds_between(0r, pos)
        end

        # The rows, earliest first.
        attr_reader :rows

        # The frame up to which the last row is known to hold (the end of the
        # span being rendered), and the frames per second.
        attr_reader :to, :rate

        def initialize
          @rate = 48000r
          clear
        end

        # Forgets everything (a replay's start, another session's frames).
        def clear
          @rows = []
          @to = 0
          @expects = nil # (the position object the last span ended on)
          @resettle = false
          @told = false
          self
        end

        # Notes that +count+ frames from +frame+ start at +pos+ with
        # +per_frame+ whole notes a frame, +moving+ or standing, with meter map
        # +meters+; +paused+ if `pause` holds it.  The block gives the Ruler of
        # +frame+, asked after a seek.
        def note(frame, count, run, odometer, pos, per_frame, moving, generation, rate, meters, paused: false)
          last = @rows.last
          notes, bars = last && frame < last.frame ? last.run_on(@to, @rate) : [0r, 0r]
          clear && last = nil if last && frame < last.frame
          @to = frame + count
          @rate = rate if @rate != rate
          return if last && !@resettle && pos.equal?(@expects) && last.moves? == moving && last.paused == paused && last.generation == generation && last.tempo[2] == per_frame && last.meters.equal?(meters)

          tempo = last && last.tempo[2] == per_frame ? last.tempo : [run, odometer, per_frame].freeze
          ruler = last.nil? || last.generation != generation || @resettle ? yield(frame).freeze : last.ruler
          seconds = ruler.equal?(last&.ruler) ? last.seconds_at(frame, @rate) : ruler.seconds(pos).to_r
          notes, bars = last.run_on(frame, @rate) if last
          @resettle = false
          @rows.pop if last && last.frame == frame
          @rows << Row.new(frame, run, odometer, pos, seconds, moving ? per_frame : 0r, tempo, generation, meters, ruler, notes, bars, paused).freeze
          @rows.shift while @rows.length > LIMIT
        end

        # Notes that the span ended at +pos+, having moved or not: what a
        # change inside it decided after #note.
        def done(pos, moved)
          @expects = pos
          last = @rows.last
          return if last.nil? || last.moves? == moved

          @expects = nil # (the next span's row says where it is)
        end

        # The song's seconds are read from the tempo map again with the next
        # row (the map's past was set right: Transport#tempo_from).
        def resettle = @resettle = true

        # The row in effect at +frame+.  A frame before the first row is
        # refused (MB::Sound.live_error: scripts and specs raise; live it is
        # said once, and the first row answers).
        def at(frame)
          i = @rows.bsearch_index { |r| r.frame > frame } || @rows.length
          return @rows[i - 1] if i > 0
          tell_old(frame)
          @rows[0]
        end

        # The last row, if it says all of frames [+a+, +b+), else nil.
        def holds(a, b)
          r = @rows.last
          r if r && a >= r.frame && b <= @to
        end

        # Yields each row in effect over [+a+, +b+), up to #to, with the frames
        # it is asked for: from, to, row.
        def each(a, b)
          b = @to if b > @to
          return if a >= b
          at(a)
          i = [(@rows.bsearch_index { |r| r.frame > a } || @rows.length) - 1, 0].max
          while a < b
            nxt = @rows[i + 1]
            e = nxt && nxt.frame < b ? nxt.frame : b
            yield a, e, @rows[i] if e > a
            a = e
            i += 1
          end
        end

        # The tempo point in effect at run frame +run+, or nil without rows.
        def tempo_at_run(run)
          return nil if @rows.empty?
          i = @rows.bsearch_index { |r| r.run > run } || @rows.length
          @rows[[i - 1, 0].max].tempo
        end

        # The run frame of the first tempo point after +run+, or nil.
        def next_tempo_run(run) = @rows.bsearch { |r| r.tempo[0] > run }&.tempo&.first

        # The tempo point in effect now, or nil.
        def tempo = @rows.last&.tempo

        # The song's seconds at +pos+ as +row+ counts them: as it was played
        # there since the last seek before the row, by the map of then where it
        # wasn't, and along the row's own line for what comes after it.
        def seconds_at(pos, row)
          if pos >= row.pos
            pace = row.moves? ? row.step : row.tempo&.last
            return pace.nil? || pace == 0 ? row.ruler.seconds(pos) : row.seconds + (pos - row.pos) / pace / @rate
          end

          first = row.ruler.frame
          i = @rows.bsearch_index { |r| r.frame > row.frame || (r.frame >= first && r.pos > pos) }
          r = @rows[i - 1] if i && i > 0
          return row.ruler.seconds(pos) unless r && r.ruler.equal?(row.ruler) && r.moves?
          r.seconds + (pos - r.pos) / r.step / @rate
        end

        # The run frame at which the song was last at +pos+ (or will be, as it
        # runs now), or nil if no row knows.
        def run_when_at(pos)
          to = nil
          @rows.reverse_each do |r|
            return r.run + (pos - r.pos) / r.step if r.moves? && r.pos <= pos && (to.nil? || pos <= r.pos_at(to))
            to = r.frame
          end
          nil
        end

        private

        def tell_old(frame)
          return if @told
          @told = true if MB::Sound.live?
          first = @rows[0]
          MB::Sound.live_error(ArgumentError.new("The clock remembers its last #{LIMIT} tempo changes, pauses, and seeks: from frame #{first.frame} (#{first.pos.to_f.round(3)} whole notes) on, so it can't say where it was at frame #{frame.to_f.round(3)}"))
        end
      end

      # "Where are you at frame n, and how fast?" (see Bends), for a clock that
      # yields its straight stretches from #each_stretch(a, b) as [from, to,
      # position, step, row].
      module Places
        UNITS = %i[whole_notes bars seconds run notes_run bars_run].freeze

        # The timeline between +frames+ (a Range of session frames, a...b) as
        # straight lines: yields from, to, the position at from, and the step
        # per frame for each (0 while it stands), or returns them as an Array.
        # +unit+ is what positions are in: whole notes, bars (9 is the start of
        # bar 9, through the meter map), the song's seconds, or run frames
        # (frames in which it moved: what a Clock counts), or whole notes or
        # bars run (what a move counts: BarMove, Bends::Row).  With +since+ (whole
        # notes) seconds count from that place, 0 there.  Frames still
        # to come are foretold from the tempo map; see Transport#position.
        def pieces(frames, unit: :whole_notes, since: nil, &block)
          return enum_for(:pieces, frames, unit: unit, since: since).to_a unless block
          raise ArgumentError, "A place is in #{UNITS.join(', ')} (got #{unit.inspect})" unless UNITS.include?(unit)

          each_stretch(frames.begin, frames.end) do |from, to, pos, step, row|
            case unit
            when :whole_notes then yield from, to, pos, step
            when :run then yield from, to, row.run_at(from), step == 0 ? 0r : 1r
            when :seconds
              yield from, to, row.seconds_at(from, bend_rate) - (since.nil? ? 0r : bends.seconds_at(since, row)), step == 0 ? 0r : 1 / bend_rate
            when :notes_run, :bars_run
              notes, bars = row.run_on(from, bend_rate) unless row.moves?
              if row.moves? && unit == :bars_run
                bar_pieces(row.meters, from, to, pos, step, row.bars - Bends.bar_at(row.meters, row.pos), &block)
              elsif unit == :bars_run
                yield from, to, bars, row.pace(bend_rate) / Bends.meter_at(row.meters, row.pos).bar_length
              else
                yield from, to, notes || row.notes + pos - row.pos, row.moves? ? step : row.pace(bend_rate)
              end
            else bar_pieces(row.meters, from, to, pos, step, &block)
            end
          end
        end

        private

        # A stretch in bars, split where the meter changes (+list+), +more+
        # bars on.
        def bar_pieces(list, from, to, pos, step, more = 0)
          i = list.rindex { |m| m.pos <= pos } || 0
          while from < to
            m = list[i]
            nxt = list[i + 1]
            e = nxt && step > 0 ? from + (nxt.pos - pos) / step : to
            e = to if e > to
            yield from, e, more + m.bar + (pos - m.pos) / m.bar_length, step / m.bar_length if e > from
            pos += (e - from) * step
            from = e
            i += 1
          end
        end
      end
    end
  end
end
