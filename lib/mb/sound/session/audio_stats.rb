module MB
  module Sound
    class Session
      # Per-second levels of what a live Session played, for debugging
      # hand-offs (the maintainer, 2026-12-20: "lp4 drive seemed to make the
      # output quieter; is that my imagination?  Might be worth adding some
      # analytics to the audio ... that get saved with save_debug or
      # debug_dump"): a take records what was typed and turned, not what
      # came out, so Take#save_debug and `debug_dump` write these rows
      # beside the take's lines ("the level fell 12 dB when drive went to
      # 16").
      #
      # Every second (a Row, on the Session's frame grid: row k covers
      # frames k * rate up to (k + 1) * rate) holds, for the master (what
      # Session#process_buffer returns: after the master chain, before the
      # safety limiter and the monitor trim) and for each named track (what
      # it adds to the mix: after its fade, level, pan, and mute), the RMS
      # level (dBFS, the channels' mean power), the sample peak (dBFS), the
      # short-term loudness (LUFS, BS.1770 K-weighting over the 3 s ending
      # with the row), and the spectral tilt (dB per octave, the slope of
      # four octave bands at 125 Hz to 8 kHz, as Analysis::Spectrum.tilt_of
      # reads band levels: 0 for pink noise, +3 for white).  A bus silent
      # for a whole second is left out of that row.  The newest ROWS rows
      # are kept (ten minutes).
      #
      # Threads: the render thread only copies (#begin_buffer, #add,
      # #end_buffer: Kernels.add_at and .copy_range into preallocated slot
      # buffers; no objects once every slot has seen a track) into a ring
      # of slots that a worker thread (#drain, every INTERVAL seconds, at a
      # low priority and yielding the GVL to the render thread: UI::Yielding)
      # reads and measures.  The ring is single-producer single-consumer:
      # the render thread alone moves the write count, the worker alone the
      # read count (Integer instance variables, atomic under the GVL), and a
      # full ring drops the buffer (#stats counts them) rather than wait.
      class AudioStats
        # One second: its first session +frame+, the timeline position
        # (+pos+, whole notes) and Session#epoch at its first buffer, its
        # +frames+ (fewer than a second for a partial row), and +buses+, {
        # name => [rms, peak, lufs, tilt] } (:master first, then tracks in
        # the order they were first heard; dB rounded to 0.1, tilt to 0.01;
        # tilt nil when no band is above the gate).
        Row = Data.define(:frame, :pos, :epoch, :frames, :buses)

        # Rows kept (ten minutes of seconds).
        ROWS = 600

        # Seconds between the worker's reads.
        INTERVAL = 0.1

        # Seconds of audio the slot ring holds (the worker may fall this far
        # behind before buffers are dropped).
        RING_SECONDS = 0.75

        # Seconds a track may go unheard before its measurement state is
        # dropped (it starts over if heard again).
        FORGET_SECONDS = 2.0

        class << self
          # What realtime Sessions measure from when their render thread
          # starts: :master (the master only), :all (the master and every
          # track), or false (nothing; the default: scripts, renders, and
          # specs measure nothing unless asked).  bin/sound.rb sets it from
          # MB_SOUND_AUDIO_STATS (.console_mode).
          attr_accessor :console

          # The console's mode for MB_SOUND_AUDIO_STATS +value+: :master
          # when unset (the master costs the render thread about 0.25% of a
          # 256-frame buffer), :all for "1" or "all" (every track too: about
          # 1-1.7% with 8 tracks, over the 1% budget), false for "0".
          def console_mode(value)
            case value.to_s.strip.downcase
            when '0', 'off', 'false' then false
            when '1', 'all' then :all
            else :master
            end
          end
        end
        self.console = false

        # Octave band centers (Hz) for the tilt.
        TILT_BANDS = [125.0, 500.0, 2000.0, 8000.0].freeze

        # Bands more than this many dB under the loudest are left out of
        # the tilt (as BarStats::Measures::TILT_GATE).
        TILT_GATE = 40.0

        # Rows the short-term loudness spans (3 s).
        SHORT_TERM_ROWS = 3

        # Tracks measured at once (lanes; the master is lane 0).  A track
        # unheard for FORGET_SECONDS gives its lane to the next new one;
        # tracks past this many are left out (#stats counts their adds).
        MAX_LANES = 64

        # A render buffer's copy (see AudioStats): +seq+ (its write count),
        # +frame+, +count+, +pos+, +epoch+, +buf+ (the lanes, each
        # +cap+ frames per channel, lane-major: lane l's channel c starts at
        # (l * channels + c) * cap), +lanes+ (how many were copied), and
        # +names+ (lane => the track written into it in this buffer, or
        # nil; lane 0 is the master).
        Slot = Struct.new(:seq, :frame, :count, :pos, :epoch, :buf, :lanes, :cap, :names)

        attr_reader :channels, :sample_rate

        # True when tracks are measured besides the master.
        def tracks? = @tracks

        # +channels+ and +sample_rate+ of the Session's mix; +buffer_size+
        # (frames) sizes the slots (larger buffers reallocate them);
        # +worker+ false leaves #drain to the caller (specs).
        # +tracks+ false measures the master only (#add does nothing).
        def initialize(channels:, sample_rate:, buffer_size:, rows: ROWS, worker: true, ring_seconds: RING_SECONDS, tracks: true)
          @tracks = tracks ? true : false
          @channels = channels
          @sample_rate = sample_rate.to_f
          @rate = sample_rate.round
          @row_limit = rows
          @buffer_size = buffer_size
          n = (ring_seconds * @sample_rate / buffer_size).ceil
          n = 4 if n < 4
          # Render thread state: the buffer being copied (@cur), the lanes
          # it adds tracks into (@scratch: the same memory every buffer, so
          # it stays in cache; copied into the slot at once at the end),
          # and which track has which lane
          @cap = buffer_size
          @lane_cap = 9
          @scratch = Numo::SFloat.zeros(@lane_cap * channels * @cap)
          @lanes = 1
          @lane_of = {} # name => lane
          @lane_names = Array.new(MAX_LANES + 1) # (lane => name; 0 the master)
          @lane_names[0] = :master
          @lane_seq = Array.new(MAX_LANES + 1, -1) # (lane => the last buffer written)
          @forget_buffers = (FORGET_SECONDS * @sample_rate / buffer_size).ceil
          @slots = Array.new(n) { Slot.new(-1, 0, 0, 0r, 0, Numo::SFloat.zeros(@lane_cap * channels * @cap), 0, @cap, Array.new(MAX_LANES + 1)) }
          @written = 0 # (render thread only)
          @read = 0 # (worker only)
          @cur = nil
          @dropped = 0
          @buffers = 0
          @skipped_adds = 0

          # Worker state (under @lock)
          @lock = Mutex.new
          @chunk = (@sample_rate / 10).round
          @buses = {} # name => Bus
          @fill = 0 # (frames staged in every bus's chunk)
          @row = nil # the row being measured: [frame, pos, epoch, frames]
          @row_pos = nil # (see #fix_row_pos)
          @rows = []
          @worker_cpu = 0.0
          @closed = false
          @thread = worker ? start_worker : nil
        end

        # The render thread, before a buffer of +count+ frames starting at
        # session +frame+ (timeline position +pos+, Session#epoch +epoch+):
        # takes the next free slot, or drops the buffer if the worker is a
        # whole ring behind.
        def begin_buffer(frame, count, pos, epoch)
          # (a buffer that never ended, e.g. a render error: its adds go)
          Kernels.fill_range(@scratch, 0, @scratch.length, 0) if @cur
          w = @written
          if w - @read >= @slots.length
            @dropped += 1
            @cur = nil
            return
          end
          grow_scratch(@lane_cap, count) if count > @cap # (a larger buffer than any before: once)
          slot = @slots[w % @slots.length]
          slot.seq = w
          slot.frame = frame
          slot.count = count
          slot.pos = pos
          slot.epoch = epoch
          @cur = slot
        end

        # The render thread: adds +length+ frames of track +name+'s channel
        # +c+ (+data+, an SFloat; times +ramp+, an SFloat of gains, unless
        # nil) at session frame +frame+, as the mix gets them.  Only Symbol
        # names are kept (unnamed players reach the master only).
        def add(name, c, data, frame, length, ramp)
          return unless @tracks
          slot = @cur or return
          return unless name.is_a?(Symbol) && c < @channels

          lane = @lane_of[name] || new_lane(name) or return @skipped_adds += 1
          @lane_seq[lane] = slot.seq
          off = frame - slot.frame
          return @skipped_adds += 1 if off < 0 || off + length > slot.count

          Kernels.add_at(@scratch, (lane * @channels + c) * @cap + off, data, length, ramp) or (@skipped_adds += 1)
        end

        # The render thread, after a buffer: copies the master +mix+
        # (+count+ frames) into lane 0, the lanes into the slot (one
        # sequential copy), and hands the slot to the worker.
        def end_buffer(mix, count)
          slot = @cur or return
          @cur = nil
          slot.count = count if count < slot.count
          cap = @cap
          i = 0
          while i < @channels
            m = mix[i] || mix[0]
            unless m.is_a?(Numo::SFloat) && m.length >= count && Kernels.copy_range(@scratch, i * cap, m, 0, count)
              Kernels.fill_range(@scratch, i * cap, i * cap + count, 0)
            end
            i += 1
          end
          n = @lanes * @channels * cap
          slot.buf = Numo::SFloat.zeros(@lane_cap * @channels * cap) if slot.buf.length < n # (more lanes or frames than before: once a slot)
          Kernels.copy_range(slot.buf, 0, @scratch, 0, n)
          # (the tracks' lanes zeroed for the next buffer while they are in
          # cache; the master's is copied over)
          Kernels.fill_range(@scratch, @channels * cap, n, 0) if @lanes > 1
          slot.lanes = @lanes
          slot.cap = cap
          names = slot.names
          seq = slot.seq
          l = 1
          while l < @lanes
            names[l] = @lane_seq[l] == seq ? @lane_names[l] : nil
            l += 1
          end
          @buffers += 1
          @written = seq + 1
        end

        # Measures the slots the render thread has handed over (the worker
        # calls it every INTERVAL; specs and #rows call it too).  Returns
        # the number of slots read.
        def drain
          @lock.synchronize do
            n = 0
            t = Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID)
            while @read < @written
              slot = @slots[@read % @slots.length]
              measure_slot(slot)
              @read += 1
              n += 1
            end
            @worker_cpu += Process.clock_gettime(Process::CLOCK_THREAD_CPUTIME_ID) - t
            n
          end
        end

        # The finished rows (Row), oldest first, at or after session frame
        # +from+ (nil: all kept).  With +partial: true+ the second being
        # measured is included as a shorter row.  Drains first.
        def rows(from: nil, partial: false)
          drain
          @lock.synchronize do
            out = from ? @rows.select { |r| r.frame + r.frames > from } : @rows.dup
            if partial && @row && (r = partial_row)
              out << r
            end
            out
          end
        end

        # Counters: buffers handed over, buffers dropped (ring full), adds
        # skipped (data the kernels couldn't add), the worker's CPU seconds,
        # the slots waiting, and the rows kept.
        def stats
          {
            buffers: @buffers, dropped: @dropped, skipped_adds: @skipped_adds,
            worker_cpu: @worker_cpu, waiting: @written - @read, rows: @rows.length, slots: @slots.length,
          }
        end

        # Stops the worker.
        def close
          @closed = true
          t = @thread
          @thread = nil
          if t
            t.wakeup rescue nil
            t.join(1)
          end
          nil
        end

        def closed? = @closed

        # The rows as an aligned text table (debug_dump's levels.txt): one
        # line per bus per second, seconds counted from session frame
        # +start+ (a take's start: Take#start_frame) and the timeline
        # position.
        def self.table(rows, sample_rate:, start: 0, transport: nil)
          out = +"# Per-second levels (Session::AudioStats): rms and peak dBFS, short-term LUFS (3 s), tilt dB/octave\n"
          out << format("%9s  %-14s %-16s %7s %7s %7s %7s\n", 'seconds', 'position', 'bus', 'rms', 'peak', 'lufs_s', 'tilt')
          rows.each do |r|
            sec = (r.frame - start) / sample_rate.to_f
            where = transport ? Stamp.at(r.pos, transport).to_s : r.pos.to_s
            r.buses.each do |name, (rms, peak, lufs, tilt)|
              out << format("%9.1f  %-14s %-16s %7s %7s %7s %7s\n", sec, where[0, 14], name.to_s[0, 16], num(rms), num(peak), num(lufs), num(tilt))
            end
          end
          out
        end

        def self.num(v) = v.nil? ? '-' : format('%.1f', v)

        # Row +row+ as a take's `# levels` comment (Take#save_debug):
        # seconds since session frame +start+, the timeline position, the
        # epoch counted from the take's (+epoch+; written when not 0), and
        # the buses as a Hash literal.  The text after `# levels ` is a Ruby
        # argument list (.read).
        def self.comment(row, start:, sample_rate:, epoch: 0)
          sec = format('%.1f', (row.frame - start) / sample_rate.to_f)
          buses = row.buses.map { |name, v| "#{RubyValue.key(name)} #{RubyValue.to_ruby(v)}" }.join(', ')
          "  # levels #{sec}, #{RubyValue.to_ruby(row.pos)}, { #{buses} }#{epoch == 0 ? '' : ", epoch: #{epoch}"}\n"
        end

        # A row read back from a `# levels` comment: +seconds+ (since the
        # take began), +pos+, +buses+ ({ name => [rms, peak, lufs, tilt] }),
        # +epoch+.
        Read = Data.define(:seconds, :pos, :buses, :epoch)

        # The `# levels` rows of a saved debug take (a path or its text), read
        # with Prism (Meta.parse: plain values, never run).  Returns an Array
        # of Read.
        def self.read(path_or_text)
          text = path_or_text.to_s.include?("\n") || !File.exist?(path_or_text.to_s) ? path_or_text.to_s : File.read(path_or_text)
          text.each_line.filter_map do |l|
            args = l[/\A\s*# levels (.*)$/, 1] or next
            values = Meta.parse("[#{args}]")
            opts = values.last.is_a?(Hash) && values.length == 4 ? values.pop : {}
            sec, pos, buses = values
            Read.new(seconds: sec, pos: pos, buses: buses, epoch: opts[:epoch] || 0)
          end
        end

        private

        # A lane for track +name+ (the render thread): one unheard for
        # FORGET_SECONDS, else a new one (growing the lanes, once per lane),
        # or nil past MAX_LANES.
        def new_lane(name)
          seq = @cur.seq
          lane = nil
          l = 1
          while l < @lanes
            if seq - @lane_seq[l] > @forget_buffers
              lane = l
              break
            end
            l += 1
          end
          unless lane
            return nil if @lanes > MAX_LANES - 1

            grow_scratch(@lane_cap * 2 > MAX_LANES ? MAX_LANES : @lane_cap * 2, @cap) if @lanes == @lane_cap
            lane = @lanes
            @lanes += 1
          end
          @lane_of.delete(@lane_names[lane])
          @lane_of[name] = lane
          @lane_names[lane] = name
          @lane_seq[lane] = -1
          # (a reused lane's frames are this buffer's zeros already)
          lane
        end

        # New render-thread lanes for +lanes+ lanes of +cap+ frames, keeping
        # this buffer's frames so far (slot buffers follow in #end_buffer).
        def grow_scratch(lanes, cap)
          old = @scratch
          old_cap = @cap
          @scratch = Numo::SFloat.zeros(lanes * @channels * cap)
          (@lanes * @channels).times { |k| Kernels.copy_range(@scratch, k * cap, old, k * old_cap, old_cap) }
          @lane_cap = lanes
          @cap = cap
        end

        # The worker thread: reads every INTERVAL at a low priority, giving
        # the GVL to the render thread whenever it wants it.
        def start_worker
          t = Thread.new do
            Thread.current.name = 'audio stats'
            Thread.current.report_on_exception = true
            UI::Yielding.join(Thread.current) if defined?(UI::Yielding)
            until @closed
              sleep INTERVAL
              drain
            end
          rescue => e
            warn "Audio stats stopped: #{e.class}: #{e.message}"
          ensure
            UI::Yielding.leave(Thread.current) if defined?(UI::Yielding)
          end
          t.priority = -2
          t
        end

        # Stages one slot's frames into every bus's chunk, measuring chunks
        # as they fill and rows as they end.
        def measure_slot(slot)
          count = slot.count
          fix_row_pos(slot) if @row_pos
          pos = 0
          while pos < count
            row_frame = ((slot.frame + pos) / @rate) * @rate
            finish_row if @row && @row[0] != row_frame
            unless @row
              @row = [row_frame, slot.pos, slot.epoch, 0]
              # (a row starting inside a buffer: its position is found
              # between this buffer's and the next one's)
              @row_pos = [slot.pos, pos, count, slot.epoch] if pos > 0
            end
            n = count - pos
            k = row_frame + @rate - (slot.frame + pos)
            n = k if k < n
            k = @chunk - @fill
            n = k if k < n

            l = 0
            while l < slot.lanes
              name = slot.names[l]
              stage(l == 0 ? :master : name, slot, l, pos, n) if l == 0 || name
              l += 1
            end
            @buses.each_value do |b|
              b.silence(@fill, n) unless b.staged == @fill + n
            end
            @fill += n
            @row[3] += n
            pos += n
            flush_chunk if @fill == @chunk || (slot.frame + pos) % @rate == 0
          end
        end

        # The timeline position of the row that started +k+ frames into the
        # buffer before +slot+, from the two buffers' positions (unchanged
        # across a seek or while the timeline stands still).
        def fix_row_pos(slot)
          from, k, count, epoch = @row_pos
          @row_pos = nil
          return unless @row && slot.epoch == epoch && slot.pos > from

          @row[1] = from + (slot.pos - from) * k / count
        end

        # Copies +n+ frames from +pos+ of +slot+'s lane +lane+ into bus
        # +name+'s chunk.
        def stage(name, slot, lane, pos, n)
          b = @buses[name] ||= Bus.new(name, @channels, @sample_rate, @chunk, @fill)
          b.copy(slot.buf, (lane * @channels) * slot.cap + pos, slot.cap, n, @fill)
          b.seen = slot.frame + pos + n
        end

        # Measures every bus's staged frames.
        def flush_chunk
          return if @fill == 0
          @buses.each_value { |b| b.measure(@fill) }
          @fill = 0
        end

        # Ends the row being measured: one Row of the buses heard in it.
        def finish_row
          flush_chunk
          frame, pos, epoch, frames = @row
          buses = {}
          @buses.each { |name, b| v = b.finish_row(frames); buses[name] = v if v }
          @rows << Row.new(frame: frame, pos: pos, epoch: epoch, frames: frames, buses: buses.freeze)
          @rows.shift while @rows.length > @row_limit
          @row = nil
          # (tracks unheard for FORGET_SECONDS start over if heard again)
          last = frame + frames
          @buses.delete_if { |name, b| name != :master && last - b.seen > FORGET_SECONDS * @sample_rate }
        end

        # The row being measured as a Row so far, without ending it.
        def partial_row
          frame, pos, epoch, frames = @row
          return nil if frames == 0
          flush_chunk
          buses = {}
          @buses.each { |name, b| v = b.peek_row(frames); buses[name] = v if v }
          Row.new(frame: frame, pos: pos, epoch: epoch, frames: frames, buses: buses.freeze)
        end

        # One bus's measurements: staged chunks (SFloat per channel), their
        # filters (K-weighting and the tilt's octave bands, per channel),
        # and the sums of the row being measured.
        class Bus
          attr_accessor :seen
          attr_reader :staged

          def initialize(name, channels, sample_rate, chunk, fill)
            @name = name
            @channels = channels
            @rate = sample_rate
            @chunk = Array.new(channels) { Numo::SFloat.zeros(chunk) }
            @x = Numo::DFloat.zeros(chunk)
            @y = Numo::DFloat.zeros(chunk)
            @k = Array.new(channels) { Loudness.k_weighting(sample_rate) }
            @bands = Array.new(channels) { TILT_BANDS.map { |f| Filter::Cookbook.new(:bandpass, sample_rate, f, bandwidth_oct: 1.0) } }
            @weights = Loudness.default_weights(channels)
            @history = [] # ([k energy, frames] of the last rows)
            @result = [0.0, 0.0]
            @staged = 0
            @seen = 0
            reset_row
            silence(0, fill) if fill > 0
          end

          # Copies +n+ frames of each channel of +buf+ (channel c from
          # +start+ + c * +stride+) into the chunk at +at+.
          def copy(buf, start, stride, n, at)
            c = 0
            while c < @channels
              Kernels.copy_range(@chunk[c], at, buf, start + c * stride, n)
              c += 1
            end
            @staged = at + n
          end

          # Zeros +n+ frames of the chunk at +at+ (a bus not heard there).
          def silence(at, n)
            c = 0
            while c < @channels
              Kernels.fill_range(@chunk[c], at, at + n, 0)
              c += 1
            end
            @staged = at + n
          end

          # Measures the first +n+ staged frames.
          def measure(n)
            @staged = 0
            c = 0
            while c < @channels
              src = n == @chunk[c].length ? @chunk[c] : @chunk[c][0...n]
              Kernels.min_max(src, @result)
              lo, hi = @result
              peak = -lo > hi ? -lo : hi
              @peak = peak if peak > @peak
              x = n == @x.length ? @x : @x[0...n]
              y = n == @y.length ? @y : @y[0...n]
              Kernels.cast_copy(x, src)
              @sumsq += Kernels.sum_squares(x)
              if peak > 0
                if @weights[c] != 0
                  Kernels.cast_copy(y, src)
                  y.inplace!
                  shelf, hp = @k[c]
                  shelf.process(y)
                  hp.process(y)
                  @kenergy += Kernels.sum_squares(y) * @weights[c]
                end
                b = 0
                bands = @bands[c]
                while b < bands.length
                  Kernels.cast_copy(y, src)
                  y.inplace!
                  bands[b].process(y)
                  @band[b] += Kernels.sum_squares(y)
                  b += 1
                end
              else
                # (silence: the filters' state rings down without the work;
                # a silent chunk after sound leaves a short tail uncounted)
                @k[c].each(&:reset)
                @bands[c].each(&:reset)
              end
              c += 1
            end
          end

          # [rms, peak, lufs, tilt] of the row's +frames+, or nil if it was
          # silent; starts the next row.
          def finish_row(frames)
            v = peek_row(frames)
            @history << [@kenergy, frames]
            @history.shift while @history.length > SHORT_TERM_ROWS
            reset_row
            v
          end

          # The row's [rms, peak, lufs, tilt] so far, or nil if silent.
          def peek_row(frames)
            return nil if @sumsq <= 0 || frames <= 0

            rms = 10 * Math.log10(@sumsq / (frames * @channels))
            peak = 20 * Math.log10(@peak)
            e = @kenergy
            f = frames
            @history.each { |he, hf| e += he; f += hf }
            # (silence before a bus was first heard, as BS.1770's short term)
            f = SHORT_TERM_ROWS * @rate if f < SHORT_TERM_ROWS * @rate
            lufs = Loudness.lufs(e / f)
            levels = {}
            TILT_BANDS.each_with_index { |hz, i| levels[hz] = @band[i] > 0 ? 10 * Math.log10(@band[i]) : -Float::INFINITY }
            top = levels.values.max
            finite = levels.select { |_, l| l.finite? && l >= top - TILT_GATE }
            tilt = finite.length >= 2 ? Analysis::Spectrum.tilt_of(finite).round(2) : nil
            [rms.round(1), peak.round(1), lufs.finite? ? lufs.round(1) : nil, tilt]
          end

          private

          def reset_row
            @sumsq = 0.0
            @peak = 0.0
            @kenergy = 0.0
            @band = Array.new(TILT_BANDS.length, 0.0)
          end
        end
      end

      # A Session's AudioStats (see there): `session.audio_stats = true`
      # (or :all) measures the master and every track, :master the master
      # only, false stops (bin/sound.rb's console: AudioStats.console).
      module AudioStatsHooks
        # The Session's AudioStats, or nil.
        attr_reader :audio_stats

        # Starts (true or :all, :master) or stops (false/nil) the per-second
        # levels.
        def audio_stats=(on)
          old = @audio_stats
          if on
            tracks = on != :master
            return if old && !old.closed? && old.tracks? == tracks

            old&.close
            @audio_stats = AudioStats.new(channels: @channels, sample_rate: sample_rate, buffer_size: buffer_size, tracks: tracks)
          else
            @audio_stats = nil
            old&.close
          end
        end
      end
    end
  end
end
