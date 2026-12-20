module MB
  module Sound
    module MIDI
      # Reads a MIDI file or live MIDI input as it plays in real time,
      # without audio: for tools that show events as they happen (the
      # bin/midi charts and event printer).  Files play through a FileSource,
      # live input through a LiveSource (:exact timing unless MIDI_TIMING says
      # otherwise: each event keeps the input's own timestamp, JACK's frame
      # or RtMidi's delta, shown LIVE_LATENCY after it arrived), both read
      # through a Stream, with the wall clock deciding how far to read.
      #
      # (midi-params-1, 2026-12-12: these tools used :asap, which stamps
      # every message of a read with the read's start, so two messages sent
      # together showed the same time, or a read apart when a read fell
      # between them; the maintainer expected each event's own time.)
      #
      # Example:
      #     reader = MB::Sound::MIDI::RealtimeReader.new('spec/test_data/midi.mid')
      #     while (events = reader.read)
      #       events.each { |e| puts e }
      #     end
      class RealtimeReader
        # The Source being read (a FileSource or LiveSource).
        attr_reader :source

        # The Stream reading #source.
        attr_reader :stream

        # +input+ is a MIDI filename (.mid or .midi), part of a live MIDI
        # source's name to connect to, or nil for a port that other software
        # connects to (MIDI::Input.open_live prints where to connect).
        # #read checks for new events every +:poll+ seconds while waiting.
        # How long after it arrives a live event is shown (LiveSource's
        # +:latency+ for :exact timing): a few polls, so an irregular read
        # never finds an event's time already passed.
        LIVE_LATENCY = 10r / 1000

        # +:note+ and +:color+ go to MIDI::Input.open_live for live input
        # (what it prints), and +:realtime+ (true keeps the timing messages
        # a live input drops by default: clock, active sensing, MIDI time
        # code; the monitor's notices read them).  +:fast+ reads a file or
        # event log as fast as it can instead of in real time (#elapsed then
        # follows the file).
        def initialize(input = nil, poll: 0.002, note: nil, color: nil, fast: false, realtime: false)
          @source = RealtimeReader.source(input, latency: LIVE_LATENCY, note: note, color: color, realtime: realtime)
          @owned_input = @source.input unless @source.is_a?(FileSource)
          @fast = fast && @source.is_a?(FileSource)
          @input_name = input

          @stream = Stream.new(@source)
          @reader = @stream.reader
          @poll = poll
          @start = nil
        end

        # A FileSource for +input+ when it names a MIDI file (.mid or
        # .midi; an EventLogSource for a .jsonl MIDI event log), else a LiveSource (:exact timing, +:latency+ as
        # LiveSource takes it: nil for one read) on a live input opened
        # with MIDI::Input.open_live(+input+) (part of a source's name, or
        # nil for a port to connect to; +:note+, +:color+, and +:realtime+
        # as open_live takes them), which the caller closes with the
        # source's #input (see #close).  RealtimeReader and MidiViewer
        # (bin/midi's chart screens) read their input through this.
        def self.source(input, latency: nil, note: nil, color: nil, realtime: false)
          if file?(input)
            EventLog.path?(input) ? EventLogSource.new(input) : FileSource.new(input)
          else
            LiveSource.new(Input.open_live(input, note: note, color: color, realtime: realtime), timing: :exact, latency: latency)
          end
        end

        # True if +input+ names a MIDI file (.mid or .midi) or a MIDI event
        # log (.jsonl, MIDI::EventLog) that exists.
        def self.file?(input)
          !input.nil? && File.file?(input) && input.downcase.end_with?('.mid', '.midi', '.jsonl')
        end

        # True when reading a MIDI file.
        def file?
          @source.is_a?(FileSource)
        end

        # Seconds since the first #read (with +:fast+, how far the file has
        # been read).
        def elapsed
          return @reader.cursor.to_f if @fast
          @start ? MB::U.clock_now - @start : 0.0
        end

        # How much of a file a +:fast+ read covers at most.
        FAST_STEP = 1r / 10

        # What an event log's header says about this reader (see
        # MIDI::EventLog::Writer#initialize): { timing:, rate:, sources: }.
        def log_info
          if file?
            { timing: :file, rate: nil, sources: [File.basename(@input_name.to_s)] }
          else
            input = @source.input
            names = input.respond_to?(:connected_to) && input.connected_to ? [input.connected_to] : []
            { timing: @source.timing, rate: input.frame_times? ? Integer(input.frame_rate) : nil, sources: names }
          end
        end

        # Starts an event log (MIDI::EventLog::Writer.create) at +path+ for
        # what this reader reads, keeping live JACK frames for its lines.
        # +header+ adds to the header (+script:+, +names:+).
        def log_to(path, **header)
          @source.keep_frames! if @source.respond_to?(:keep_frames!)
          git = Internal.git_head(File.expand_path('../../../..', __dir__))
          EventLog::Writer.create(path, **log_info, git: git, **header)
        end

        # The JACK frame a live event arrived at, when this reader keeps
        # them (#log_to), else nil.
        def frame_of(event)
          @source.respond_to?(:take_frame) ? @source.take_frame(event.bytes) : nil
        end

        # Waits until events arrive (or are due, for a file), returning every
        # event up to now (a frozen Array of MIDI::Events, with times in
        # seconds since the first read), or nil once a file has ended.
        # Realtime messages (clock, active sensing, ...) are left out unless
        # +:realtime+ is true.  With +:wait+ false, returns an empty Array
        # instead of waiting.
        def read(wait: true, realtime: false)
          @start ||= MB::U.clock_now

          loop do
            return nil if @reader.ended?

            now = @fast ? @reader.cursor + FAST_STEP : Rational((elapsed * 1_000_000).round, 1_000_000)
            events = @reader.events(@reader.cursor, MB::M.max(now, @reader.cursor))
            events = events.reject { |e| e.type == :system && e.raw >= 0xf8 } unless realtime
            return events if !events.empty? || (!wait && !@fast)

            sleep @poll unless @fast
          end
        end

        # Closes live input opened by this reader.  Returns nil.
        def close
          return nil unless @owned_input

          @source.close
          @owned_input.close
          nil
        end
      end
    end
  end
end
