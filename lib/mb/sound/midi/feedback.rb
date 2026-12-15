module MB
  module Sound
    module MIDI
      # Values sent back to a MIDI device's controls: 14-bit NRPNs, 14-bit
      # controller pairs, 7-bit controllers, and note-on LEDs, coalesced
      # (the latest value per control wins) and limited to a rate per kind
      # of control, so a stream of changes (an LFO on a knob, a fader
      # following automation) never floods the device or a motor.  An
      # NRPN's four messages (99, 98, 6, 38) and a pair's two always leave
      # together, in that order.
      #
      # Used by the control surface (MB::Sound::Surface) and by anything
      # with a MIDI::Output (`midi_out(...).feedback`):
      #
      #     fb = MIDI::Feedback.new(output, rates: { ring: 30, motor: 20 })
      #     fb.nrpn(16, 257, 8192, kind: :ring)  # channel 16 (counted from 1)
      #     fb.note(16, 33, true)                # note-on 127 (an LED on); false: note-on 0
      #     fb.flush                              # sends what is due (or #start: a thread does)
      #
      # Kinds name rate limits (+rates+: updates a second per control;
      # missing kinds have no limit): a control's next value waits until
      # 1/rate seconds after its last one went out, and only the latest
      # waiting value goes.  #flush sends what is due; #start runs a thread
      # that does (the console's surface does it from its own thread).
      #
      # On a timed output (MIDI::Output#timed?: JACK) a plain write leaves
      # at the start of the next JACK cycle, so values sent within one cycle
      # would reach the device together (a motor follow at 200 positions a
      # second became ~47 bursts a second at a 1024-frame period).  There
      # each value goes with #write_group_at on the JACK frame of the moment
      # it was due (when it was queued, or when its rate let it go) plus
      # LEAD periods: the device gets them spaced as they were made, one
      # period later, at any period.  A control's messages (an NRPN's four)
      # are one group in the timed queue: queued all or none, they leave
      # together and in order, never split by another control's messages,
      # even when JACK's thread places them late or a cycle's buffer fills
      # (surface-jack-timed-2: written one by one, an NRPN written late
      # could leave in two cycles, and another control's earlier-framed
      # NRPN could land between its halves).  A value the full queue
      # refuses waits for the next flush (#refused counts them); without a
      # JACK clock (the client closed) values go with a plain write.
      class Feedback
        # Default updates a second per control, by kind.
        RATES = { ring: 30, motor: 20, cc: 50 }.freeze

        # JACK periods between the moment a value was due and the frame it
        # leaves on, on a timed output: one period, so a value written in
        # any part of a cycle still finds its frame ahead (the maintainer's
        # choice, 2026-12-14: spacing kept at any period for one period of
        # delay).
        LEAD = 1

        attr_reader :output, :rates

        # Messages written so far.
        attr_reader :sent

        # Values replaced by a later one before they went out.
        attr_reader :coalesced

        # Values sent with a plain write on a timed output because JACK had
        # no clock (see the class description).
        attr_reader :untimed

        # Values the full timed queue refused, kept for the next flush.
        attr_reader :refused

        # +output+: anything with #write(bytes) (a MIDI::Output); one that
        # is #timed? also needs #write_group_at, #frame_time, #frame_rate, and
        # #period (see the class description).  +rates+: updates a second
        # by kind (merged over RATES); +clock+ gives seconds (on a timed
        # output the monotonic clock JACK's frame time runs beside).
        def initialize(output, rates: {}, clock: nil)
          @output = output
          @timed = output.respond_to?(:timed?) && output.timed? ? true : false
          @untimed = 0
          @refused = 0
          @rates = RATES.merge(rates)
          @clock = clock || -> { MB::U.clock_now }
          @lock = Mutex.new
          @pending = {}
          @last = {}
          @sent = 0
          @coalesced = 0
          @thread = nil
          @stop = false
          @wake = ConditionVariable.new
          @base_frame = nil # (a timed flush's JACK frame for its clock reading, rate, and lead: #timed_base)
          @base_rate = nil
          @base_lead = nil
        end

        # Sets +kind+'s limit to +rate+ updates a second per control (nil:
        # none), for values queued from now (a surface's motor follow rate).
        def set_rate(kind, rate)
          @lock.synchronize { @rates = @rates.merge(kind => rate) }
          nil
        end

        # A 14-bit NRPN +number+ (0..16383; or [MSB, LSB]) on +channel+
        # (1..16) to +value+ (0..16383): CC 99, 98, 6, 38.
        def nrpn(channel, number, value, kind: nil)
          number = (number[0] << 7) | number[1] if number.is_a?(Array)
          ch = status(channel)
          check(number, 16_383, 'NRPN numbers')
          check(value, 16_383, 'NRPN values')
          queue([:nrpn, ch, number], kind, [[ch, 99, number >> 7], [ch, 98, number & 127], [ch, 6, value >> 7], [ch, 38, value & 127]])
        end

        # A 14-bit controller pair: controller +number+ (0..31) and +number+
        # + 32 on +channel+ to +value+ (0..16383), MSB first.
        def cc14(channel, number, value, kind: nil)
          ch = status(channel)
          check(number, 31, '14-bit controller numbers')
          check(value, 16_383, '14-bit controller values')
          queue([:cc, ch, number], kind, [[ch, number, value >> 7], [ch, number + 32, value & 127]])
        end

        # A 7-bit controller +number+ (0..127) on +channel+ to +value+ (0..127).
        def cc(channel, number, value, kind: :cc)
          ch = status(channel)
          check(number, 127, 'Controller numbers')
          check(value, 127, 'Controller values')
          queue([:cc, ch, number], kind, [[ch, number, value]])
        end

        # A note-on for an LED: +on+ true sends +velocity+ (127), false
        # velocity 0 (devices light their buttons by note-on velocity and
        # ignore note-offs).  Never rate-limited unless +kind+ says so.
        def note(channel, note, on, velocity: 127, kind: nil)
          ch = status(channel) & 0x0F | 0x90
          check(note, 127, 'Note numbers')
          v = on == true ? velocity : (on == false || on.nil? ? 0 : on.to_i)
          check(v, 127, 'Velocities')
          queue([:note, ch, note], kind, [[ch, note, v]])
        end

        # Sends what is due now.  Returns the number of messages written.
        def flush
          return 0 if @pending.empty? # (idle: nothing to do, nothing allocated)

          now = @clock.call
          due = @lock.synchronize do
            list = @pending.select { |key, (k, _)| due?(key, k, now) }
            list.each do |key, entry|
              @pending.delete(key)
              if @timed
                # (the moment it was due: queued, or let go by its rate; the
                # device sees it then, a lead later)
                last = @last[key]
                at = entry[2]
                at = last + interval(entry[0]) if last && last + interval(entry[0]) > at
                entry[2] = at
                @last[key] = at
              else
                @last[key] = now
              end
            end
            list
          end
          timed = @timed && timed_base
          n = 0
          due.each do |key, entry|
            msgs = entry[1]
            # (one control's messages together: an NRPN's four never interleave)
            @lock.synchronize do
              if timed
                if @output.write_group_at((@base_frame + ((entry[2] - now) * @base_rate).round + @base_lead) & 0xffff_ffff, msgs)
                  n += msgs.length
                else
                  # (the timed queue is full: none of it went; it waits for
                  # the next flush unless a newer value took its place)
                  @refused += 1
                  @pending[key] = entry unless @pending.key?(key)
                end
              else
                @untimed += 1 if @timed
                msgs.each { |m| @output.write(m) }
                n += msgs.length
              end
            end
          end
          @lock.synchronize { @sent += n }
          n
        end

        # Seconds until the next waiting value is due (nil: none waiting).
        def next_due
          now = @clock.call
          @lock.synchronize do
            @pending.map { |key, (k, _)| [interval(k) - (now - (@last[key] || -Float::INFINITY)), 0].max }.min
          end
        end

        # True while values wait.
        def pending? = @lock.synchronize { !@pending.empty? }

        # Forgets waiting values and rate history (a device that went away).
        def clear
          @lock.synchronize do
            @pending.clear
            @last.clear
          end
        end

        # Starts a thread that flushes as values come due.  Returns self.
        def start
          return self if @thread

          @stop = false
          @thread = Thread.new do
            Thread.current.name = 'midi feedback'
            until @stop
              flush
              wait = next_due
              @lock.synchronize { @wake.wait(@lock, wait.nil? ? 0.5 : [wait, 0.001].max) unless @stop }
            end
          end
          self
        end

        # Stops the thread (what waits is sent first).
        def stop
          return self unless @thread

          @lock.synchronize do
            @stop = true
            @wake.signal
          end
          @thread.join(1)
          @thread = nil
          flush
          self
        end

        private

        # The controller status byte for a channel counted from 1 (the
        # count-from-1 edge: MIDI::Channel.of).
        def status(user)
          0xB0 | Channel.of(user)
        end

        def check(v, max, what)
          raise ArgumentError, "#{what} are 0..#{max} (got #{v.inspect})" unless v.is_a?(Integer) && v.between?(0, max)
        end

        # JACK's frame time now, its rate, and the lead in frames for a
        # timed flush (in ivars: nothing allocated), or false without a
        # clock (the client closed: plain writes, as before).
        def timed_base
          f = @output.frame_time
          rate = f && @output.frame_rate
          period = rate && @output.period
          return false unless period

          @base_frame = f
          @base_rate = rate
          @base_lead = LEAD * period
          true
        end

        def queue(key, kind, msgs)
          @lock.synchronize do
            @coalesced += 1 if @pending.key?(key)
            @pending[key] = [kind, msgs, @clock.call]
            @wake.signal if @thread
          end
          flush unless @thread
          nil
        end

        def interval(kind)
          r = kind && @rates[kind]
          r ? 1.0 / r : 0.0
        end

        def due?(key, kind, now)
          last = @last[key]
          # (within a nanosecond: 10.015 - 10.01 is under 0.005 in Floats)
          last.nil? || now - last >= interval(kind) - 1e-9
        end
      end
    end
  end
end
