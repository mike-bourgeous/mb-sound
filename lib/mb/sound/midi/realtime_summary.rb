module MB
  module Sound
    module MIDI
      # Keeps MIDI timing messages from flooding a MIDI monitor
      # (midi-events-1, 2026-12-12; bin/midi/midi_events.rb's old TODO:
      # "Somehow show realtime messages without them overwhelming other
      # messages"): clock ticks (0xF8, 24 a beat), active sensing (0xFE,
      # every 300 ms or less), and MIDI time code quarter frames (0xF1, 100
      # a second at 25 fps) are summarized instead of listed, as notices
      # when their state changes ("clock running, about 120.0 BPM", "clock
      # stopped", "active sensing seen", "active sensing stopped", "MTC
      # quarter frames running", "MTC stopped") and as a one-line #status
      # (the :midi_events pane's header).  Transport messages (start,
      # continue, stop, song position) are rare and still listed as rows;
      # the summary remembers the last one and when it came.
      #
      #     summary = MB::Sound::MIDI::RealtimeSummary.new
      #     summary.feed(0xF8, 12.0) { |note| puts note }   # => true (summarized)
      #     summary.tick(13.0) { |note| puts note }         # timeouts: "clock stopped"
      #     summary.status                                  # => "clock 120.0 BPM · sensing · start at 11.500"
      #
      # Times are seconds on any one clock (the monitor's event times).
      class RealtimeSummary
        # Statuses summarized instead of listed.
        TIMING = [0xF8, 0xFE, 0xF1].freeze

        # Transport statuses remembered (#last_transport).
        TRANSPORT = { 0xFA => 'start', 0xFB => 'continue', 0xFC => 'stop', 0xF2 => 'song pos' }.freeze

        # Seconds without a clock tick, sensing message, or quarter frame
        # before it counts as stopped (sensing comes at least every 300 ms).
        GAP = 0.5

        # Clock ticks a beat (the tempo is measured over one beat).
        PPQN = 24

        # The change in BPM that is announced again.
        TEMPO_CHANGE = 2.0

        # The clock's tempo in BPM over its last beat (nil before a beat of
        # ticks or once stopped), the ticks counted, active sensing and MTC
        # states (true while arriving).
        attr_reader :bpm, :clocks, :sensing, :mtc

        # [kind, time] of the last start, continue, stop, or song position
        # message, or nil.
        attr_reader :last_transport

        def initialize
          @ticks = Array.new(PPQN + 1, 0.0)
          @tick_count = 0
          @clocks = 0
          @clock_last = nil
          @running = false
          @bpm = nil
          @announced = nil
          @sensing = false
          @sensing_last = nil
          @mtc = false
          @mtc_last = nil
          @last_transport = nil
        end

        # True if +status+ (a status byte) is summarized rather than listed.
        def self.timing?(status) = TIMING.include?(status)

        # Takes a message's +status+ byte at +time+; yields each notice it
        # causes (a String).  Returns true if the message is a timing
        # message (summarized), false otherwise.
        def feed(status, time, &block)
          t = time.to_f
          case status
          when 0xF8 then clock(t, &block)
          when 0xFE
            block&.call('active sensing seen') unless @sensing
            @sensing = true
            @sensing_last = t
          when 0xF1
            block&.call('MTC quarter frames running') unless @mtc
            @mtc = true
            @mtc_last = t
          else
            kind = TRANSPORT[status]
            @last_transport = [kind, t].freeze if kind
            return false
          end
          true
        end

        # Checks for timing messages that stopped arriving by +time+;
        # yields each notice.  Returns self.
        def tick(time)
          t = time.to_f
          if @running && t - @clock_last > GAP
            @running = false
            @bpm = nil
            @announced = nil
            @tick_count = 0
            yield 'clock stopped' if block_given?
          end
          if @sensing && t - @sensing_last > GAP
            @sensing = false
            yield 'active sensing stopped' if block_given?
          end
          if @mtc && t - @mtc_last > GAP
            @mtc = false
            yield 'MTC stopped' if block_given?
          end
          self
        end

        # True while clock ticks arrive (after a beat of them).
        def clock_running? = @running

        # One line about what is arriving: "clock 120.0 BPM · sensing · MTC
        # · start at 11.500", or "no clock" when nothing has.
        def status
          parts = []
          parts << (@running && @bpm ? "clock #{format('%.1f', @bpm)} BPM" : @clocks > 0 ? 'clock stopped' : 'no clock')
          parts << 'sensing' if @sensing
          parts << 'MTC' if @mtc
          parts << "#{@last_transport[0]} at #{format('%.3f', @last_transport[1])}" if @last_transport
          parts.join(' · ')
        end

        private

        def clock(t)
          @clocks += 1
          @tick_count = 0 if @clock_last && t - @clock_last > GAP
          @clock_last = t
          @ticks[@tick_count % (PPQN + 1)] = t
          @tick_count += 1
          return true if @tick_count <= PPQN

          first = @ticks[(@tick_count - PPQN - 1) % (PPQN + 1)]
          beat = t - first
          return true unless beat > 0

          @bpm = 60.0 / beat
          if !@running
            @running = true
            @announced = @bpm
            yield "clock running, about #{format('%.1f', @bpm)} BPM" if block_given?
          elsif (@bpm - @announced).abs >= TEMPO_CHANGE
            @announced = @bpm
            yield "clock now about #{format('%.1f', @bpm)} BPM" if block_given?
          end
          true
        end
      end
    end
  end
end
