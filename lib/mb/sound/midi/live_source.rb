module MB
  module Sound
    module MIDI
      # A Source over live MIDI input (a MIDI::Input: JACK MIDI on the
      # script's shared JACK client, else RtMidi's CoreMIDI or ALSA
      # sequencer).  Each #read polls the input and gives its messages stream
      # times, as Events (see Source; read it through a Stream, e.g.
      # `MIDI::Stream.live` or `MIDI::Stream.for(source)`).
      #
      # Timing (+:timing+, or MIDI_TIMING, which takes precedence):
      #
      # :exact (default) keeps the spacing of the input's timestamps and
      # plays every event a constant latency after it arrived, so rhythms
      # come through sample-exactly instead of snapped to buffers:
      #
      # - JACK input with a JACK +:output+ (a DeviceOutput on JACK): both use
      #   JACK's frame clock.  An event at JACK frame F is placed on the
      #   output sample that reaches the ports at frame F + L (see
      #   DeviceOutput#jack_clock).  Exact to the sample, with no drift.
      # - RtMidi input, or JACK input without a JACK output: the input's
      #   clock (RtMidi's deltas added up, or unwrapped JACK frames) is
      #   anchored to stream time when the first events arrive: the newest
      #   event of that read is placed at "now" plus L (with an +:output+,
      #   now is the stream time playing at the moment, `from - queued`;
      #   without one, the start of the read, and L is one buffer, the
      #   read's length), and later events keep their spacing from it.  If
      #   the mapping drifts by more than L (clock drift, a paused session,
      #   or an offline render running faster than real time), the source
      #   re-anchors the same way (#reanchors counts these).  A DLL that
      #   follows drift smoothly can replace this later (see #track_drift).
      #
      # L is +:latency+ if given, else the smallest constant latency that
      # keeps events from arriving too late with the output's queue: the
      # queue limit plus one device period plus one read (buffer).  Audio
      # already queued for output plays before anything rendered after the
      # event, so the queue depth is the latency floor (DeviceOutput tops up
      # steadily, one write at a time; reads are about a buffer plus a period
      # apart when rendering keeps up).  With DeviceOutput's :default profile
      # (50 ms queue, 128-frame period, 512-sample buffers) L is about 63 ms;
      # :low is about 18 ms.  (Measured on the dummy JACK server with
      # 256-frame periods and 512-sample buffers, events sent at cycle
      # starts needed up to the queue plus 416 frames; L allowed the queue
      # plus 768.)  L follows the output's (adaptive) queue limit;
      # event times never go backwards when it changes.
      #
      # :asap places every event at the start of the read that polled it
      # (lower average latency, but timing snapped to buffers and jittered by
      # the output queue).
      #
      # Events that would land before the start of the read (#late_events;
      # e.g. after a session stall) are moved to the start of the read.
      # Events after the end of the read wait for later reads.
      #
      # Live input has no content position: #seek and #restart do nothing,
      # and the source never ends while open (#ended? is true once it has
      # been closed and every event read).
      #
      # Examples:
      #     out = MB::Sound::DeviceOutput.new
      #     src = MB::Sound::MIDI::LiveSource.new(connect: 'Launchkey', output: out)
      #     stream = MB::Sound::MIDI::Stream.new(src)
      #     MB::Sound::MIDI::Stream.live(connect: 'Launchkey', timing: :asap)
      class LiveSource
        include Source

        # The timing modes (see the class comment).
        TIMINGS = [:exact, :asap].freeze

        # About how long :exact timing puts between a key and its sound
        # with DeviceOutput's latency profiles, in seconds, from the
        # measurement in the class comment (only the profiles measured),
        # for messages (PlaybackMethods#live_midi_latency).
        TYPICAL_LATENCY = { low: 0.018, default: 0.063 }.freeze

        # The MIDI::Input (or a compatible object with #read_raw,
        # #frame_times?, #frame_rate, and #close) being read.
        attr_reader :input

        # :exact or :asap (see the class comment).
        attr_reader :timing

        # The output whose clock :exact timing follows (nil for none).
        attr_reader :output

        # Events moved to the start of a read because they would have been
        # earlier.
        attr_reader :late_events

        # Times a free-running input clock was re-anchored after the mapping
        # drifted (see the class comment).
        attr_reader :reanchors

        # Reads +input+ (a MIDI::Input), or opens one with +:connect+ and
        # +input_options+ (see MIDI::Input.new), which #close then closes.
        # +:output+ is the output the events will play on (a DeviceOutput),
        # whose clock :exact timing follows.  +:latency+ (seconds or a
        # Length) overrides the automatic constant latency.
        def initialize(input = nil, connect: nil, timing: nil, output: nil, latency: nil, **input_options)
          timing = ENV['MIDI_TIMING'] if ENV['MIDI_TIMING'] && !ENV['MIDI_TIMING'].empty?
          @timing = (timing || :exact).to_s.delete_prefix(':').to_sym
          raise ArgumentError, "Unknown MIDI timing #{timing.inspect} (#{TIMINGS.join(', ')})" unless TIMINGS.include?(@timing)

          @owned = input.nil?
          # (a source opened by name shares its port with every other
          # opener of that source: Input::Share)
          @input = input || Input.shared(connect: connect, **input_options)
          @output = output
          if latency
            latency = Length.seconds(latency)
            @fixed_latency = latency.is_a?(Float) ? latency.rationalize : latency.to_r
          end

          @pending = []
          @last_time = nil
          @late_events = 0
          @reanchors = 0
          @closed = false

          # Free-running input clocks (see #free_times)
          @anchor = nil
          @input_us = 0
          @frame_total = nil
          @last_frame = nil
          @latency = nil
          @read_length = 0r
          @frames = nil
          @timing_carry = 0 # (see #drop_timing)
          @flood_from = nil # (see #check_flood)
          @flood_count = 0
          @flood_dropped = 0
          @flood_timing = 0
          @flood_warned = false

          @node_type_name = 'MIDI Live'
        end

        # Frames #keep_frames! keeps at most (the oldest drop).
        MAX_FRAMES = 4096

        # Messages a second (timing messages the input dropped included)
        # above which the source warns once that its port is flooded (see
        # #check_flood): more than a MIDI cable carries (31,250 baud: about
        # 3,100 single-byte messages a second), so only a loop or a device
        # in trouble reaches it (midi-clock-flood-1: a loop sent 12,000
        # clocks a second).
        FLOOD_RATE = 4000

        # Timing messages a second (clock, active sensing, MIDI time code)
        # above which the port counts as flooded too: clock at ten times
        # 300 BPM is 1,200 a second (24 a beat); MIDI time code runs at 120
        # quarter frames a second, active sensing at about 3.
        TIMING_FLOOD_RATE = 1200

        # True once this source has warned of a flood (see FLOOD_RATE).
        attr_reader :flood_warned

        class << self
          # Called (on the render thread) with the detector's numbers when
          # a source floods (#check_flood: :port, :rate, :timing, :total,
          # :span, :time); returns the folder a capture will be written to,
          # or nil.  The console's MIDI::FloodCapture.install! sets it;
          # nil (the default) saves nothing.
          attr_accessor :on_flood
        end

        # Starts keeping each message's JACK frame (the input's own 32-bit
        # stamp, when it has frame times) for #take_frame: for logs of what
        # arrived (MIDI::EventLog), not the render path.  Returns self.
        def keep_frames!
          @frames ||= []
          self
        end

        # The JACK frame a message with +bytes+ (a String) arrived at: the
        # oldest kept one with those bytes, dropping older kept messages
        # that weren't asked for; nil if none is kept (no frame times, or
        # #keep_frames! not called).
        def take_frame(bytes)
          return nil unless @frames && bytes

          idx = @frames.index { |_, b| b == bytes }
          return nil unless idx

          frame = @frames[idx][0]
          @frames.shift(idx + 1)
          frame
        end

        # The constant latency (Rational seconds from an event's arrival to
        # when it plays) used by the latest read with :exact timing, or nil
        # before then (and for :asap).
        def latency
          @latency
        end

        # Follows a new +output+'s clock from the next read (e.g. after the
        # background session switched outputs; see
        # PlaybackMethods#use_output).  A free-running input clock is
        # anchored again at the next events.
        def output=(output)
          @output = output
          @anchor = nil
        end

        # True if :exact timing currently places JACK events by the output's
        # JACK frame clock (see the class comment).
        def frame_exact?
          @timing == :exact && @input.frame_times? && !jack_clock.nil?
        end

        # The :exact or :asap timing in use (see the class comment).
        attr_reader :timing

        # How much coarser than a message's arrival this source's stamps
        # may be (Rational seconds), for MIDI::ParamDecoder's window: with
        # :asap every message of a read is stamped at the read's start, so
        # two halves of a pair sent together can land a read apart (the
        # length of the latest read); with :exact the input's own stamps
        # are kept (JACK frames, RtMidi deltas): 0.
        def stamp_quantum
          @timing == :asap ? @read_length : 0r
        end

        # Live input has no content position, so this does nothing (the
        # stream's notes are left alone).
        def seek(_time)
          self
        end

        # Does nothing (see #seek).
        def restart
          self
        end

        # True once the source has been closed and every event was read.
        def ended?
          @closed && @pending.empty?
        end

        # Stops reading, and closes the input if this source opened it.  Safe
        # to call more than once.
        def close
          return nil if @closed

          @closed = true
          @input.close if @owned
          nil
        end

        def closed?
          @closed
        end

        # Live input (see Source#realtime_input?).
        def realtime_input?
          true
        end

        def to_s
          port = @input.respond_to?(:port) ? " #{@input.port}" : ''
          "#{node_type_name}#{port}"
        end

        private

        # Polls the input, gives new messages stream times, and returns the
        # waiting events before +to+ (see Source#read_events).
        def read_events(from, to)
          @read_length = to - from if @timing == :asap
          raw = @closed ? [] : @input.read_raw
          check_flood(to, raw.length) unless @flood_warned
          raw = drop_timing(raw)
          stamp(raw, from, to).each_with_index do |time, idx|
            time = @last_time if @last_time && time < @last_time
            @last_time = time

            if time < from
              time = from
              @late_events += 1
            end

            parsed = Event.parse_all(raw[idx][1], time: time)
            @pending.concat(parsed)
            if @frames && @input.frame_times?
              parsed.each { |e| @frames << [raw[idx][0], e.bytes] }
              @frames.shift(@frames.length - MAX_FRAMES) if @frames.length > MAX_FRAMES
            end
          end

          count = @pending.bsearch_index { |e| e.time >= to } || @pending.length
          @pending.shift(count)
        end

        # Counts +count+ messages read before stream time +to+ and, once a
        # second of stream time, the timing messages the input dropped
        # (MIDI::Input#timing_dropped), warning once if they came faster
        # than FLOOD_RATE (or the timing ones faster than
        # TIMING_FLOOD_RATE), naming the port, and calling .on_flood
        # (the console saves the state of things: MIDI::FloodCapture):
        # a clock flood is dropped
        # cheaply, but whatever floods the port is worth fixing at its
        # source (a MIDI loop).  An offline render runs faster than real
        # time, so it can only underestimate the rate.
        def check_flood(to, count)
          if @flood_from.nil?
            @flood_from = to
            @flood_dropped = timing_dropped
            return
          end
          @flood_count += count
          span = to - @flood_from
          return if span < 1

          dropped = timing_dropped
          timing = dropped - @flood_dropped + @flood_timing
          total = @flood_count + dropped - @flood_dropped
          rate = total / span
          @flood_from = to
          @flood_count = 0
          @flood_timing = 0
          @flood_dropped = dropped
          return if rate <= FLOOD_RATE && timing / span <= TIMING_FLOOD_RATE

          @flood_warned = true
          port = @input.respond_to?(:port) ? @input.port : @input.to_s
          share = timing > 0 ? ", #{(100r * timing / total).round}% of them clock or other timing messages (dropped)" : ''
          # (the console's capture, on a thread of its own: .on_flood)
          dir = self.class.on_flood&.call(port: port, rate: rate, timing: timing, total: total, span: span, time: to)
          saved = dir ? "  Saving what was going on (pw-dump, debug_dump, console history) to #{dir}" : ''
          warn "MIDI input #{port} is receiving #{rate.round} messages a second#{share}: a MIDI loop?  bin/midi/midi_events.rb shows what arrives.#{saved}"
        end

        # Timing messages the input dropped so far (0 for an input that
        # doesn't count them).
        def timing_dropped
          @input.respond_to?(:timing_dropped) ? @input.timing_dropped.to_i : 0
        end

        # +raw+ without timing messages (clock, active sensing, MIDI time
        # code; MIDI::Input.timing_message?) unless the input keeps them
        # (MIDI::Input#realtime?): MIDI::Input's C readers drop them as they
        # arrive, and this drops them from stand-ins (anything else with
        # #read_raw) before any per-message work.  An RtMidi-style input's
        # dropped deltas carry into the next kept message's, so kept times
        # stay exact.
        def drop_timing(raw)
          return raw if raw.empty? || (@input.respond_to?(:realtime?) && @input.realtime?)

          i = 0
          i += 1 while i < raw.length && !Input.timing_message?(raw[i][1])
          return raw if i == raw.length && @timing_carry == 0

          deltas = !@input.frame_times?
          kept = []
          raw.each do |stamp, bytes|
            if Input.timing_message?(bytes)
              @timing_carry += stamp if deltas
              @flood_timing += 1 unless @flood_warned
            elsif @timing_carry != 0
              kept << [stamp + @timing_carry, bytes]
              @timing_carry = 0
            else
              kept << [stamp, bytes]
            end
          end
          kept
        end

        # Stream times (Rationals, before the late and monotonic clamps) for
        # the +raw+ messages polled by a read of [+from+, +to+).
        def stamp(raw, from, to)
          return [] if raw.empty?
          return Array.new(raw.length, from) if @timing == :asap

          clock = @input.frame_times? ? jack_clock : nil
          clock ? frame_times(raw, clock, from, to) : free_times(raw, from, to)
        end

        # The output's JACK clock, if both it and the input are on JACK.
        def jack_clock
          @output.respond_to?(:jack_clock) ? @output.jack_clock : nil
        end

        # Places JACK events by the JACK output's clock: the event at frame
        # F goes on the queued frame that reaches the ports at F + L.  The
        # read's +from+ is the next frame the output will queue (the Session
        # writes each buffer after reading it), so queued frame x is at
        # stream time from + (x - write_pos) / rate.
        def frame_times(raw, clock, from, to)
          rate = Integer(@input.frame_rate)
          latency = latency_frames(from, to, rate)
          @latency = Rational(latency, rate)
          base = clock[:read_pos] - clock[:write_pos] + latency

          raw.map { |frame, _|
            delta = ((frame - clock[:frame_time] + 0x8000_0000) & 0xffff_ffff) - 0x8000_0000
            from + Rational(base + delta, rate)
          }
        end

        # The constant latency in frames at +rate+ (see the class comment).
        def latency_frames(from, to, rate)
          return (@fixed_latency * rate).round if @fixed_latency

          buffer = ((to - from) * rate).ceil
          clock_output? ? @output.queue_limit + @output.period + buffer : buffer
        end

        # True if the output reports its queue (DeviceOutput).
        def clock_output?
          @output.respond_to?(:queue_limit) && @output.respond_to?(:stats) &&
            @output.respond_to?(:period) && @output.respond_to?(:device_rate)
        end

        # Places events by a free-running input clock (RtMidi deltas, or JACK
        # frames without a JACK output) anchored to stream time (see the
        # class comment).
        def free_times(raw, from, to)
          inputs = raw.map { |stamp, _| input_seconds(stamp) }
          newest = inputs.last

          if clock_output?
            rate = @output.device_rate.round
            latency = Rational(latency_frames(from, to, rate), rate)
            target = from - Rational(@output.stats[:queued], rate) + latency
          else
            latency = @fixed_latency || (to - from)
            target = from + latency
          end
          @latency = latency

          if @anchor
            mapped = newest + @anchor
            if mapped > target + latency || mapped < from - latency
              @anchor = nil
              @reanchors += 1
            end
          end
          @anchor ||= target - newest
          track_drift(newest, target)

          inputs.map { |t| t + @anchor }
        end

        # Hook for drift correction between the input clock and the output
        # (later: a delay-locked loop that adjusts @anchor smoothly).  Called
        # with the input time of the newest event of each read and the stream
        # time where an event arriving now would be placed.  Does nothing
        # yet; the re-anchoring in #free_times bounds the drift by the
        # latency.
        def track_drift(input_time, target)
        end

        # Converts a raw timestamp to Rational seconds on the input's clock:
        # RtMidi deltas are added up (to whole microseconds), and JACK frame
        # times are unwrapped (JACK's frame counter is 32 bits).
        def input_seconds(stamp)
          if @input.frame_times?
            if @last_frame
              @frame_total += ((stamp - @last_frame + 0x8000_0000) & 0xffff_ffff) - 0x8000_0000
            else
              @frame_total = 0
            end
            @last_frame = stamp
            Rational(@frame_total, Integer(@input.frame_rate))
          else
            @input_us += (stamp * 1_000_000).round
            Rational(@input_us, 1_000_000)
          end
        end
      end
    end
  end
end
