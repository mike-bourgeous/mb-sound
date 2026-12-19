module MB
  module Sound
    # bin/midi/midi_cc_chart.rb's and midi_note_chart.rb's screen
    # (midi-charts-1, 2026-12-12; the maintainer: "update the visualization
    # scripts in bin/midi/ (CC chart, note chart) to do what they do using
    # the new UI system"): live MIDI, or a MIDI file played in real time,
    # read by a Session's default MIDI input (on a NullOutput paced by the
    # wall clock: nothing plays), shown on a console-less tiled screen as a
    # chart pane (UI::Panes::MidiCCs or MidiNotes, which draw the Session's
    # MIDI::Chart) over the MIDI pane's event log, or as plain lines
    # without a terminal or with ui: false.
    #
    #     MB::Sound::MidiViewer.new('spec/test_data/c_major.mid', chart: :notes).run
    #     MB::Sound::MidiViewer.new(nil, chart: :ccs).run   # a port to connect a source to
    #
    # A file's end ends it (as the old scripts ended), and so do q, Esc,
    # and Ctrl-C.  After the screen, one line says what was charted
    # (#summary); plain lines end with the chart as a table (#table).
    class MidiViewer
      # The charts: { chart => [the screen's layout and chart pane, the
      # pane's class] }.
      CHARTS = {
        ccs: [:midi_ccs, 'UI::Panes::MidiCCs'],
        notes: [:midi_notes, 'UI::Panes::MidiNotes'],
      }.freeze

      # The actions the screen's keys send (UI::Keys::MIDI_SCREEN; a spec
      # checks the keymap binds no others).
      ACTIONS = %i[quit help].freeze

      # Seconds between checks for the file's end, keys, and new events
      # (plain lines).
      POLL = 0.02

      # The Session reading the MIDI (nil before #run and after it).
      attr_reader :session

      # :ccs or :notes; the channel shown (1..16, or nil for all).
      attr_reader :chart, :channel

      # The screen (UI::Tiles) while it's up.
      attr_reader :tiles

      # +midi+: a MIDI file's name (.mid or .midi), part of a live MIDI
      # source's name to connect to, or nil for a port to connect a source
      # to (MIDI::RealtimeReader.source).  +chart+: :ccs or :notes.
      # +channel+: one channel to chart (1..16; nil: all, merged).  +ui+:
      # true (a screen), false (plain lines), or :auto (a screen when both
      # ends are terminals).  +audio+: a Proc making the Session's output
      # (default: a NullOutput paced by the wall clock; specs give a
      # virtual clock).
      def initialize(midi = nil, chart:, channel: nil, ui: :auto, input: $stdin, output: $stdout, err: $stderr, audio: nil)
        raise ArgumentError, "Charts are #{CHARTS.keys.map(&:inspect).join(' and ')} (got #{chart.inspect})" unless CHARTS.key?(chart)
        @midi = midi
        @chart = chart
        @channel = MIDI::Chart.channel!(channel)
        @ui = ui
        @input = input
        @output = output
        @err = err
        @audio = audio
        @session = nil
        @tiles = nil
        @source = nil
        @stream = nil
        @quit = false
        @screened = false
      end

      # True if this run draws a screen (see #initialize's +ui+).
      def screen?
        return @ui == true if @ui != :auto
        @input.respond_to?(:tty?) && @input.tty? && @output.respond_to?(:tty?) && @output.tty? && ColorPolicy.animate?(@output)
      end

      # True when reading a MIDI file.
      def file?
        MIDI::RealtimeReader.file?(@midi)
      end

      # True once the file has played to its last event (never for live
      # input).
      def ended?
        !@stream.nil? && @source.is_a?(MIDI::FileSource) && @stream.ended?
      end

      # Asks #run to stop (the screen's q, Ctrl-C).
      def quit!
        @quit = true
      end

      # Reads MIDI until the file's end, q, or Ctrl-C, on a screen or as
      # plain lines, then prints the chart.  Returns the Session's
      # MIDI::Chart (nil if Ctrl-C came before the Session opened).
      #
      # Ctrl-C quits the same way from the moment live input's line says
      # so (MB::Sound::CtrlC.quits around the setup too; midi-ctrl-c-1:
      # one between that line and the plain lines' trap or the screen's
      # keys ended the chart scripts by SIGINT with a backtrace).
      def run
        CtrlC.quits do
          open_session
          screen? ? run_screen : run_plain
        end
        return nil unless @session

        @screened ? @output.puts(summary(@session.midi_chart)) : print_chart
        @session.midi_chart
      ensure
        close
      end

      # One line saying what +chart+ (a MIDI::Chart) holds, printed after
      # the screen in place of the table (the maintainer, 2026-12-18: the
      # table looked like the old script drawing behind the new screen):
      # "Charted 12 controllers and 1 parameter on 2 channels; --no-ui ends
      # with the table", "Charted 3 notes on channel 1, 1 still held; ...".
      def summary(chart)
        ch = @channel
        held = 0
        if @chart == :ccs
          ccs = 0
          params = 0
          channels = {}
          chart.recent(1 << 20, channel: ch) { |kind, _n, c, *| kind == :cc ? ccs += 1 : params += 1; channels[c] = true }
          parts = []
          parts << count_text(ccs, 'controller') if ccs > 0
          parts << count_text(params, 'parameter') if params > 0
        else
          notes = 0
          channels = {}
          (ch ? [ch] : (1..16)).each do |c|
            MIDI::Chart::NUMBERS.times do |n|
              next if chart.velocity(n, channel: c).nil?
              notes += 1
              held += 1 if chart.held?(n, channel: c)
              channels[c] = true
            end
          end
          parts = notes > 0 ? [count_text(notes, 'note')] : []
        end
        return "Nothing charted#{" on channel #{ch}" if ch}" if parts.empty?

        where = ch ? "channel #{ch}" : count_text(channels.length, 'channel')
        held_text = held > 0 ? ", #{held} still held" : ''
        "Charted #{parts.join(' and ')} on #{where}#{held_text}; --no-ui ends with the table"
      end

      # The chart as a MB::Sound::Table (CCs: ten to a row; notes: an octave
      # to a row; a released note's velocity negative).
      def table
        chart = @session.midi_chart
        ch = @channel
        if @chart == :ccs
          rows = (0...MIDI::Chart::NUMBERS).each_slice(10).map { |ns| [ns[0]] + ns.map { |n| chart.cc(n, channel: ch) } }
          Table.new(rows, header: ['CCs'] + (0..9).to_a, separate_rows: true)
        else
          rows = (0...MIDI::Chart::NUMBERS).each_slice(12).map.with_index { |ns, i|
            [i - 1] + ns.map { |n| v = chart.velocity(n, channel: ch); v.nil? || chart.held?(n, channel: ch) ? v : "-#{v}" }
          }
          Table.new(rows, header: ['###', *UI::Panes::MidiNotes::NAMES], separate_rows: true)
        end
      end

      private

      # A fresh default Session, its live MIDI input attached (a file waits
      # for #attach_file, so it starts once the screen is up).
      def open_session
        @source = MIDI::RealtimeReader.source(@midi, note: channel_text)
        @stream = MIDI::Stream.new(@source)
        Session.use_output(@audio ? @audio.call : NullOutput.new(channels: 2, sleep: true), chosen: false)
        @session = Session.default
        @session.midi_in.input = @stream unless @source.is_a?(MIDI::FileSource)
        @session.ensure_running
      end

      # Starts the file playing into the Session's default MIDI input (as
      # an added source labeled :file, so the event log says "file").
      def attach_file
        @session.midi_in.add_source(@stream, label: :file) if @source.is_a?(MIDI::FileSource)
      end

      def close
        s = @session
        @session = nil
        if s
          hub = s.midi_in
          @source.is_a?(MIDI::FileSource) ? hub.remove_source(@stream) : (hub.input = nil)
          s.close
        end
        unless @source.nil? || @source.is_a?(MIDI::FileSource)
          @source.close
          @source.input.close
        end
      end

      # What is read, for the status line: "Reading MIDI from PATH", or
      # live "Reading live MIDI" (from the source it connected to).
      def what
        return "Reading MIDI from #{@midi}" if file?

        from = @source && !@source.is_a?(MIDI::FileSource) ? @source.input.connected_to : nil
        "Reading live MIDI#{" from #{from}" if from}"
      end

      def count_text(n, word)
        "#{n} #{word}#{'s' unless n == 1}"
      end

      def channel_text
        @channel ? "channel #{@channel}" : 'all channels'
      end

      # Plain lines (no terminal, or ui: false): every event as the MIDI
      # pane shows it, with the seconds it landed at (only the channel's
      # with a channel); Ctrl-C stops.
      def run_plain
        # (live input printed its line when it opened: MIDI::Input.open_live)
        @output.puts MIDI::Input.reading_text(nil, file: @midi, note: channel_text) if file?
        old = Signal.trap('INT') { quit! }
        attach_file
        seen = 0
        rate = @session.sample_rate.to_f
        params = UI::Poll::LogParams.new
        loop do
          done = @quit || ended?
          rows = @session.midi_log(seen)
          frames = @session.midi_log_frames(seen)
          # (RPN, NRPN, and 14-bit pairs as one line each: Poll::LogParams)
          line = ->(_kind, text, ch, f) { @output.puts "#{format('%.3f', f.to_i / rate).rjust(8)}  #{text}" if text && !(@channel && ch != @channel) }
          rows.each_with_index { |(_name, _epoch, _pos, bytes), i| params.row(bytes, frames[i], rate, &line) }
          params.finish(@session.frame, rate, &line)
          seen += rows.length
          break if done
          sleep POLL
        end
      ensure
        Signal.trap('INT', old || 'DEFAULT')
      end

      # The screen: UI::Tiles without a console, with the chart pane for
      # the channel and the MIDI pane's event log.
      def run_screen
        name, kind = CHARTS.fetch(@chart)
        UI.warm_up
        TerminalInfo.query!
        # (the chart, the controller history, and the log made for the
        # channel: a smaller screen's layout, chosen by size, keeps them)
        panes = UI.panes.merge(
          name => UI.const_get(kind.delete_prefix('UI::')).new(channel: @channel),
          midi_cc_history: UI::Panes::MidiCCHistory.new(channel: @channel),
          midi: UI::Panes::Midi.new(channel: @channel)
        )
        on_action = ->(a) {
          if a.name == :help
            @tiles&.key_help
          elsif a.name == :quit
            quit!
          end
        }
        on_key = ->(k) { quit! if k == :interrupt }
        @tiles = UI::Tiles.new(layout: UI.show_layouts.fetch(name), repl: :none, session: @session, panes: panes,
                               play_keys: UI::Keys::MIDI_SCREEN, on_action: on_action, on_key: on_key, probe: @input.tty?,
                               input: @input, output: @output)
        UI.instance_variable_set(:@tiles, @tiles) # (UI.screen: warnings go to its messages pane)
        out = $stdout
        $stdout = UI::Messages::Writer.new(UI.messages, out)
        @tiles.start
        @screened = true
        @tiles.status_note = "#{file? ? File.basename(@midi) : what} · #{channel_text}"
        attach_file
        sleep POLL until @quit || ended?
      ensure
        $stdout = out if out
        UI.off if @tiles
        @tiles = nil
      end

      # The chart as a table after the plain lines (#summary's line after
      # the screen).
      def print_chart
        return if @session.midi_chart.empty?
        @output.puts
        table.print(@output)
      end
    end
  end
end
