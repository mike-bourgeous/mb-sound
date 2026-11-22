module MB
  module Sound
    module GraphNode
      class LoopPlayer
        # Reads a looped stretch at the loop phases of another tempo with
        # its pitch kept, and moves from one stretch to another without a
        # glide (stretch-live-2).  Nothing is made ahead, so it plays from
        # the first sample of a tempo change.
        #
        # A stretch made for another tempo plays by WSOLA (:grains): the
        # time-domain overlap-add of grains read at the stretch's own
        # speed, each placed where the timeline says the loop is (so it
        # stays on the bar) and moved within REACH to where its waveform
        # best continues the grain before (so tones stay in phase across
        # the seams).  A LoopPlayer reads the stretch it was playing this
        # way until the stretch for the new tempo is ready (the :hold
        # interim), then #switch es to it: the next grain reads the new
        # stretch where it best continues what played, which is up to
        # REACH early or late against the new stretch's own read, and
        # from there the read follows the new stretch itself (:drift),
        # that offset shrinking at DRIFT (a few cents fast or slow, cubic
        # interpolation) until it is gone (#done?): the output is then the
        # new stretch's own read, sample for sample, and the player reads
        # it directly again.
        #
        # The maintainer, on the stretch-live-1 Bench set, heard the old
        # stretch read at the new speed (the pitch moving with the tempo:
        # 84-120 cents on the set's jumps) at every change; decided: a
        # time-stretched loop never changes pitch through a tempo change.
        # The 50 ms crossfades between stretches this replaces bent the
        # pitch too: two stretches' phases are unrelated, and a crossfade
        # turns a phase step into a glide (a 55 Hz bass up to +62 cents
        # for 40 ms); lining up at once over a grain did the same (+50
        # cents), hence the slow drift.
        #
        # Grains of GRAIN seconds (Hann, half overlapping: they sum to
        # one) start on a grid of the player's own frames from the read's
        # first frame, each made whole when it starts, and the drift is a
        # function of the frame, so the output is the same at any buffer
        # size.  Every channel's player chooses the same places from the
        # guides (the channels' mix), so a stereo image doesn't wobble.
        class Retime
          # The grain length in seconds (2048 samples at 48 kHz: two
          # periods of a 41 Hz E1).
          GRAIN = 2048 / 48000r

          # How far a grain may move from where the timeline says, as a
          # fraction of the grain (over half the period of a 41 Hz tone,
          # so a matching phase is always in reach).
          REACH = 0.3

          # How much lower a grain's match (normalized correlation) may be
          # than the best in reach to be taken for being nearer where the
          # timeline says (Sample::Lofi::MATCH_TIE, 0.002, took the best:
          # a drum loop moving to a new stretch offline lined up 6-8 ms
          # off the beat, drifting back over 2-3 s).
          TIME_FIRST = 0.05

          # How fast (in cents of speed) a read that moved to the stretch
          # for the tempo playing closes its offset from that stretch's
          # own read (13 ms, the most, in 5.5 s; half a 55 Hz period in
          # 3.9 s).
          DRIFT = 4

          # The data being read (nil before the first read).
          attr_reader :data

          # :off, :grains (WSOLA), or :drift (following a stretch at its
          # own tempo, an offset shrinking).
          attr_reader :mode

          # +align+ false: a move to the stretch for the tempo playing
          # lands on its own read at once, crossfading over half a grain,
          # instead of lining up in phase and drifting (for slices and
          # other time-domain stretches: their hits sit where the timeline
          # says, and a drum loop lined up in phase came 4-8 ms off the
          # beat).
          def initialize(sample_rate: 48000, align: true)
            @align = align
            @grain = 2 * (GRAIN * sample_rate / 2).round.to_i
            @hop = @grain / 2
            @reach = (REACH * @grain).round.to_i
            @rate = 2 ** (DRIFT / 1200.0) - 1
            @window = Numo::DFloat.new(@grain).seq.map { |i| 0.5 - 0.5 * Math.cos(2 * Math::PI * i / @grain) }
            @rise = @window[0...@hop].dup
            @fall = @window[@hop..].dup
            @mode = :off
            @data = nil
            @guide = nil
            @next = nil
            @acc = Numo::DFloat.zeros(@grain * 2)
            @acc_frame = 0
            @next_grain = 0
            @prev_src = 0
            @frame = nil
            @drift_frame = nil
            @delta0 = 0
            @done = false
          end

          # Cubic (Catmull-Rom) interpolation of +x+ (looping) at
          # positions +pos+ (a DFloat), as a DFloat.
          def self.cubic(x, pos)
            n = x.length
            i = pos.floor
            t = pos - i
            i = Numo::Int64.cast(i)
            x0 = Numo::DFloat.cast(x[(i - 1) % n])
            x1 = Numo::DFloat.cast(x[i % n])
            x2 = Numo::DFloat.cast(x[(i + 1) % n])
            x3 = Numo::DFloat.cast(x[(i + 2) % n])
            a = -0.5 * x0 + 1.5 * x1 - 1.5 * x2 + 0.5 * x3
            b = x0 - 2.5 * x1 + 2 * x2 - 0.5 * x3
            c = -0.5 * x0 + 0.5 * x2
            ((a * t + b) * t + c) * t + x1
          end

          # True if this read continues at +frame+ (it read the buffer
          # before).
          def active?(frame) = !@frame.nil? && @frame == frame

          # True once the read is the stretch's own read at its own tempo
          # (the drift closed): the player reads that directly from the
          # next buffer.
          def done? = @done

          # Stops reading (the next read starts afresh).
          def stop
            @mode = :off
            @frame = nil
            @next = nil
            @done = false
            nil
          end

          # Starts reading +data+ (+guide+: the channels' mix, or nil for
          # +data+ itself) at +frame+, where it is at position +pos+: the
          # second half of a grain that read +data+ at its own speed up to
          # there, so the read continues what played.
          def start(data, guide, frame, pos)
            @data = data
            @guide = guide || data
            @next = nil
            BufferHelper.zero(@acc)
            @acc_frame = frame
            @frame = frame
            @done = false
            to_grains(frame, (pos + 1e-6).floor)
          end

          # Reads +data+ (+guide+ as for #start) from here on, placed where
          # it best continues what plays (at the next grain, or at the next
          # read while drifting).
          def switch(data, guide)
            @next = [data, guide || data] unless data.equal?(@data) && @next.nil?
            @done = false
            nil
          end

          # Fills +buf+ (count = +phase+.length) at loop +phase+s (0..1)
          # for the player's frames from +frame+ (where the last read
          # ended), the loop moving +inc+ of a cycle per frame.  +exact+:
          # the data read (after a #switch, the new data) is the stretch
          # for this tempo, so the read drifts onto its own read.
          def read(buf, phase, frame, inc, exact)
            raise ArgumentError, "a re-timed read continues at frame #{@frame} (asked for #{frame})" unless active?(frame)

            count = phase.length
            last = frame + count
            if @mode == :drift && (@next || !exact)
              # (a new stretch, or a tempo for which this one isn't made:
              # grains again from where the drift is)
              n = @data.length
              base = (phase[0] * n + 1e-6).floor
              pos = base + drift_delta(frame)
              fade_out_drift(frame, base)
              to_grains(frame, pos.round, tail: false)
            end
            grains(phase, frame, last, inc, exact) if @mode == :grains

            off = frame - @acc_frame
            out = @acc[off...(off + count)]
            if @mode == :drift
              n = @data.length
              base = Numo::DFloat.cast(Numo::Int64.cast((phase * n + 1e-6).floor))
              t = Numo::DFloat.new(count).seq(frame)
              from = MB::M.max(0, @drift_frame - frame)
              if from < count
                y = Retime.cubic(@data, base[from..] + drift_delta(t[from..]))
                rise = (t[from..] - @drift_frame).clip(0, @hop)
                k = rise.lt(@hop)
                if k.any?
                  w = 0.5 - 0.5 * Numo::NMath.cos(rise * (Math::PI / @hop))
                  y = y * w
                end
                out = out.dup
                out[from..] += y
              end
              @done = drift_delta(last - 1).zero? && last >= @drift_frame + @hop
            end
            buf[true] = out

            keep = @acc.length - (off + count)
            rest = @acc[(off + count)..].dup
            @acc[0...keep] = rest
            @acc[keep..] = 0
            @acc_frame = last
            @frame = last
            buf
          end

          private

          # WSOLA from +frame+ on: grains from the next one at +frame+,
          # continuing a read that is at +pos+ there; +tail+: the read so
          # far as the second half of a grain (unless it is fading out
          # already).
          def to_grains(frame, pos, tail: true)
            @mode = :grains
            @prev_src = (pos - @hop) % @data.length
            add_grain(frame - @hop, @prev_src, @hop, @grain) if tail
            @next_grain = frame
          end

          # Adds grains starting before +last+ (see #read).
          def grains(phase, frame, last, inc, exact)
            while @next_grain < last
              t = @next_grain
              tguide = @guide
              if @next
                @data, @guide = @next
                @next = nil
              end
              n = @data.length
              i = t - frame
              ideal = (phase[i] * n + (inc * n - 1) * @hop + 1e-6).floor % n
              src = exact && !@align ? ideal : place(tguide, @prev_src + @hop, ideal, @reach) % n
              if exact
                # (the stretch for this tempo: follow it from here,
                # drifting onto its own read)
                d = (src - ideal) % n
                d -= n if d > n / 2
                @mode = :drift
                @drift_frame = t
                @delta0 = d
                return
              end
              add_grain(t, src, 0, @grain)
              @prev_src = src
              @next_grain += @hop
            end
          end

          # The drift's offset (samples) at frame(s) +t+.
          def drift_delta(t)
            left = @delta0.abs - @rate * (t - @drift_frame)
            if left.is_a?(Numo::NArray)
              left.clip(0, @delta0.abs) * (@delta0 <=> 0)
            else
              MB::M.clamp(left, 0, @delta0.abs) * (@delta0 <=> 0)
            end
          end

          # Adds the drift's next half grain from +frame+, fading out, to
          # the output (+base+: the stretch's own read position there).
          def fade_out_drift(frame, base)
            t = Numo::DFloat.new(@hop).seq(frame)
            y = Retime.cubic(@data, Numo::DFloat.new(@hop).seq(base) + drift_delta(t)) * @fall
            # (still fading in: the rest of its rise too)
            rise = (t - @drift_frame).clip(0, @hop)
            y *= 0.5 - 0.5 * Numo::NMath.cos(rise * (Math::PI / @hop)) if rise.lt(@hop).any?
            off = frame - @acc_frame
            grow(off + @hop)
            @acc[off...(off + @hop)] += y
          end

          # Adds the part +from+...+to+ of the grain reading @data from
          # +src+ to the output at +t+ (the grain's first frame).
          def add_grain(t, src, from, to)
            n = @data.length
            idx = Numo::Int64.new(to - from).seq(src + from) % n
            g = Numo::DFloat.cast(@data[idx]) * @window[from...to]
            off = t + from - @acc_frame
            grow(off + to - from)
            @acc[off...(off + to - from)] += g
          end

          def grow(len)
            return if len <= @acc.length
            a = Numo::DFloat.zeros(MB::M.max(len, @acc.length * 2))
            a[0...@acc.length] = @acc
            @acc = a
          end

          # The place within +reach+ of +ideal+ where @guide best continues
          # +tguide+ (the guide of what played) from +next_src+ (the
          # natural continuation of the grain before) over half a grain:
          # of the normalized correlation's peaks (Sample::Lofi.match_scores)
          # within TIME_FIRST of the highest, the one nearest +ideal+.
          def place(tguide, next_src, ideal, reach)
            n = @guide.length
            win = @hop
            span = 2 * reach + 1
            lo = ideal - reach
            x = Numo::DFloat.zeros(span + win - 1 + win)
            x[0...(span + win - 1)] = @guide[Numo::Int64.new(span + win - 1).seq(lo) % n]
            x[(span + win - 1)..] = tguide[Numo::Int64.new(win).seq(next_src) % tguide.length]
            energy = Numo::DFloat.zeros(x.length + 1)
            energy[1..] = (x * x).cumsum
            _, score = Sample::Lofi.match_scores(x, energy, span + win - 1, 0, span - 1, win)
            return ideal if score.nil?

            # (peaks: a steady tone's every period, a drum loop's hits)
            near = score.ge(score.max - TIME_FIRST).where.to_a
            last = span - 1
            k = near.select { |i| (i == 0 || score[i] >= score[i - 1]) && (i == last || score[i] >= score[i + 1]) }.min_by { |i| (i - reach).abs }
            lo + k
          end
        end
      end
    end
  end
end
