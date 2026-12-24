module MB
  module Sound
    # bin/record.rb's recorder (record-inputs-1, 2026-12-23; the maintainer:
    # "record.rb would be really useful if it could choose a device and
    # pause and resume recording to the same file"): every input of a sound
    # card on a console-less tiled screen (a scrolling waveform and a meter
    # each: UI::RecorderPanes), the ones to record armed with the cursor
    # keys, and one file that pauses and resumes; or plain lines without a
    # terminal or with ui: false.
    #
    #     MB::Sound::InputRecorder.new(device: 'USB').run                    # look first, arm, Space records
    #     MB::Sound::InputRecorder.new('organ.flac', device: 'USB', arm: [5, 6]).run
    #
    # Inputs count from 1.  On JACK (and PipeWire's) they are the capture
    # ports whose names contain +device+ (Jack.capture_ports), so one name
    # can cover two sound cards; elsewhere the channels of one device.
    #
    # A pause fades out over FADE seconds and a resume fades in, so the
    # joint doesn't click.  Files are written and finished on threads of
    # their own, so a slow or stuck disk holds up neither the input nor the
    # keys.
    #
    # Splitting (+split+, or the screen's `a`) records by level: Space
    # listens, and every sound on the armed inputs becomes a file of its own
    # (SoundSplitter), numbered from _01.
    #
    # While the sound card or the JACK server is away nothing is written:
    # the file goes on when they are back (Reconnector), and says where it
    # was interrupted.
    class InputRecorder
      # The actions the screen's keys send (UI::Keys::RECORDER_SCREEN; a
      # spec checks the keymap binds no others).
      ACTIONS = %i[quit help up down left right arm arm_pair record finish name_next auto_split threshold_up threshold_down keep zoom_in zoom_out clear].freeze

      # The most channels a .flac holds.
      FLAC_CHANNELS = 8

      # Bytes from which most programs misread a .wav (its sizes are 32
      # bits); a .w64 has no such limit.
      WAV_BYTES = 4_000_000_000

      # Seconds of every input kept for #keep.
      KEEP = 20

      # Seconds of the fades at a pause and a resume.
      FADE = 0.005

      # Seconds of audio the input may hold while Ruby is busy.
      LATENCY = 1.0

      # Waveform columns per second, and how many are kept.
      COLUMN_RATE = 24
      COLUMNS = 2048

      # Frames read at a time.
      BLOCK = 800

      # Seconds between looks at whether the chosen ports are still there.
      PORT_CHECK = 1.0

      # Seconds after connecting a port again in which its connection going
      # away is taken as someone's wish.
      HANDS_OFF = 10.0

      # Seconds a quit waits before another q or Ctrl-C leaves files behind,
      # and how long one without a screen waits for a disk that takes
      # nothing.
      QUIT_WAIT = 2.0
      STUCK = 5.0

      # Seconds of audio waiting for the disk before the screen says so.
      BEHIND = 3.0

      # What a file may be called.
      EXTENSIONS = %w[.flac .wav .w64 .aif .aiff .caf .ogg .opus .mp3 .m4a].freeze

      # A file being written: +inputs+ are indexes from 0, +frames+ and
      # +peak+ what was written so far, +pauses+ the seconds into the file
      # where it was paused, +breaks+ where the input went away.
      Take = Struct.new(:path, :out, :inputs, :frames, :peak, :pauses, :breaks, :written, :queue, :thread, :error, :warned, keyword_init: true)

      # A finished file.
      Written = Data.define(:path, :inputs, :seconds, :peak, :pauses, :breaks) do
        def clipped? = peak >= 0.999
      end

      # The names of the inputs +device+ matches (see #initialize): JACK's
      # capture ports, or the other backends' devices.
      def self.list_inputs(device = nil)
        device = ENV['INPUT_DEVICE'] || ENV['DEVICE'] || device
        if DeviceOutput.backends.first == :jack
          begin
            Jack.open
            return Jack.capture_ports(device)
          rescue FastAudio::Error
            nil # (no server: the other backends)
          end
        end
        DeviceInput.devices.map { |d| d[:name] }.select { |n| device.nil? || n.downcase.include?(device.to_s.downcase) }
      end

      # The input numbers in +text+: "5,6" or "1-8,11".
      def self.parse_inputs(text)
        text.split(',').flat_map { |t|
          m = t.strip.match(/\A(\d+)(?:-(\d+))?\z/) or
            raise ScriptRunner::InputError, "--arm takes input numbers like 5,6 or 1-8 (got #{text.inspect})"
          list = (m[1].to_i..(m[2] || m[1]).to_i).to_a
          raise ScriptRunner::InputError, "--arm #{t.strip} goes backward; write #{m[2]}-#{m[1]}" if list.empty?
          list
        }
      end

      # True when recording splits into a file per sound, and the level (dB)
      # that starts one.
      attr_reader :split, :threshold

      # Input names; the armed inputs (indexes from 0, rising); the input
      # under the cursor; :ready, :recording, or :paused; files finished.
      attr_reader :names, :armed, :cursor, :state, :files

      # The waveforms' magnification in dB, and the current Take (or nil).
      attr_reader :zoom_db, :take

      # What went wrong with the last file, until the next one starts (or
      # nil), and the files that broke off: [path, message].
      attr_reader :failure, :failed

      # Inputs per column on the screen, for Left and Right (set by the
      # inputs pane as it draws).
      attr_accessor :per_column

      # +file+: where to record, starting at once unless +paused+ (nil:
      # wait for Space, and name files by input and time in +folder+).
      # +overwrite+: whether that file may be written over.
      # +device+: part of a device's or port's name (INPUT_DEVICE or DEVICE
      # wins).  +arm+: inputs to record, from 1 (nil: the first two
      # with a +file+, else none yet).
      # +count+: how many channels to open where the backend doesn't say
      # (not JACK).  +split+: a file per sound, each from where the level
      # reaches +threshold+ (dB) to +gap+ seconds of silence.  +ui+: true, false, or :auto.  +source+: an opened
      # input to read instead (specs).
      def initialize(file = nil, overwrite: false, device: nil, arm: nil, count: nil, paused: false, folder: '.', ui: :auto, source: nil,
                     split: false, threshold: SoundSplitter::DEFAULTS[:threshold], gap: SoundSplitter::DEFAULTS[:gap],
                     input: $stdin, output: $stdout, err: $stderr)
        @file = file
        @overwrite = overwrite
        @takes = {}.compare_by_identity # (files taking what is heard now, until they are finished)
        @listening_to = {} # (paths of this listening's files)
        @device = ENV['INPUT_DEVICE'] || ENV['DEVICE'] || device
        @count = count
        @paused = paused
        @folder = File.expand_path(file ? File.dirname(file) : folder)
        @ui = ui
        @source = source
        @input = input
        @output = output
        @err = err
        @wanted = arm
        @split = split
        @threshold = SoundSplitter.db(threshold)
        @gap = gap
        @splitter = nil # (while listening)
        @pieces = 0 # (files of this listening)
        @piece_base = nil
        @ports = nil
        @unsure = @screened = false
        @lock = Monitor.new
        @state = :ready
        @take = nil
        @files = []
        @cursor = 0
        @zoom_db = 0
        @per_column = nil
        @resumed = @pausing = @quit = false
        @tiles = nil
        @seq = @frames = 0
        @last = nil
        @named = 0
        @lost = 0
        @names = @armed = [].freeze
        @rate = 48000.0
        @levels = @levels_at = @power = nil
        @lo = @hi = @bin_lo = @bin_hi = @level = @hold = @ring = @meter = nil
        @column = @bin_frames = 0
        @kept = []
        @kept_frames = 0
        @failure = nil
        @card_away = false
        @off = [].freeze # (inputs whose ports are gone or disconnected, from 0)
        @retaken = {} # (port => when it was connected again, or :left)
        @quit_at = nil
        @written = 0 # (blocks the disk has taken)
        @failed = [] # ([path, message] of files that broke off, for the end)
        @closing = [] # (threads finishing files)
        @finishing = {} # (their paths)
        @used = Set.new # (every path given out: ffmpeg may not have made the file yet)
        @ports_checked_at = nil
        @behind_said = false
      end

      # True if this run draws a screen (see #initialize's +ui+).
      def screen?
        return @ui == true if @ui != :auto
        @input.respond_to?(:tty?) && @input.tty? && @output.respond_to?(:tty?) && @output.tty? && ColorPolicy.animate?(@output)
      end

      # Records until q or Ctrl-C, on a screen or as plain lines.  Returns
      # the finished files (Written).
      def run
        raise ScriptRunner::InputError, 'Without a screen, name a file to record (or --list the inputs)' if @file.nil? && !screen?
        check_name(@file) if @file
        CtrlC.quits do
          open_input
          screen? ? run_screen : run_plain
        end
        @files
      ensure
        finish(wait: false)
        CtrlC.quits { settle } unless @quit == :now # (Ctrl-C again leaves without them)
        @source&.close
        @files.each { |f| @output.puts describe(f) }
        @failed.each { |path, message| @err.puts "#{path} BROKE OFF: #{message}" }
        @lock.synchronize { @finishing.keys }.each { |path| @err.puts "#{path} was not finished: the disk is not answering" }
      end

      # Opens the inputs and arms the ones asked for.  Returns self.
      def open_input
        @source ||= open_source
        n = @source.channels
        @rate = @source.sample_rate.to_f
        ports = @source.respond_to?(:jack_ports) && @source.jack_ports ? @ports : nil
        @names = (ports || Array.new(n) { |i| "input #{i + 1}" }).freeze
        bad = (@wanted || []).reject { |i| i.between?(1, n) }
        raise ScriptRunner::InputError, "Inputs go from 1 to #{n} (got #{bad.join(', ')})" unless bad.empty?

        @lo = Array.new(n) { Array.new(COLUMNS, 0.0) }
        @hi = Array.new(n) { Array.new(COLUMNS, 0.0) }
        @bin_lo = Array.new(n, 0.0)
        @bin_hi = Array.new(n, 0.0)
        @level = Array.new(n, 0.0)
        @hold = Array.new(n, 0.0)
        @ring = UI::ScopeRing.new(n, UI::Feed::SCOPE_LENGTH)
        arm_only(@wanted ? @wanted.map { |i| i - 1 } : @file ? [0, 1].first(n) : [])
        @cursor = @armed.first || 0
        check_room(@file) if @file
        self
      end

      # Does +action+ (one of ACTIONS), as the screen's keys do.
      def act(action)
        case action
        when :quit then quit
        when :help then @tiles&.key_help
        when :up then move(-1)
        when :down then move(1)
        when :left then move(-(@per_column || 0))
        when :right then move(@per_column || 0)
        when :arm then toggle([@cursor])
        when :arm_pair then toggle([@cursor / 2 * 2, @cursor / 2 * 2 + 1].select { |i| i < @names.length })
        when :record then record
        when :name_next then @tiles&.ask(:take, UI::PaneKeys::Ask['Next file: ', @file ? File.basename(@file) : '', :name_file, select: true])
        when :auto_split then toggle_split
        when :threshold_up then threshold_by(3)
        when :threshold_down then threshold_by(-3)
        when :finish then @take || @splitter ? finish(wait: @tiles.nil?) : say('nothing is recording (Space records)', :warn)
        when :keep then keep(wait: @tiles.nil?)
        when :zoom_in then @zoom_db = [@zoom_db + 6, 60].min
        when :zoom_out then @zoom_db = [@zoom_db - 6, 0].max
        when :clear then @lock.synchronize { @hold.fill(0.0) }
        else raise ArgumentError, "Unknown action #{action.inspect} (#{ACTIONS.map(&:inspect).join(', ')})"
        end
        nil
      end

      # Arms all of +inputs+ (indexes from 0), or disarms them if they all
      # are.  An open file keeps the inputs it started with.
      def toggle(inputs)
        return say('this file has its inputs; s finishes it, then arm others', :warn) if @take || @splitter
        arm_only((inputs - @armed).empty? ? @armed - inputs : @armed | inputs)
      end

      # Records the armed inputs, pauses, or resumes into the same file;
      # splitting, starts and stops listening.
      def record
        return @splitter ? finish(wait: @tiles.nil?) : listen if @split
        case @state
        when :ready then start
        when :recording
          @lock.synchronize do
            # (a resume that no block has heard yet is just taken back)
            @resumed ? @resumed = false : @pausing = true
            @state = :paused if @take # (its writing may just have failed)
          end
        when :paused then @lock.synchronize { @resumed = !@pausing; @pausing = false; @state = :recording if @take }
        end
      end

      # Finishes the file, so the next #record starts another.  Returns the
      # Written (nil if none was open or it broke off), or with +wait+ false
      # the Thread that finishes it.
      def finish(wait: true)
        t = @lock.synchronize { drop_take }
        in_background(t.path, wait: wait) { close_take(t) } if t
      end

      # Writes the last KEEP seconds of the armed inputs, heard whether or
      # not they were being recorded, to a file of its own.  Returns as
      # #finish does.
      def keep(wait: true)
        inputs, blocks = @lock.synchronize { [@take&.inputs || @armed, @kept.dup] }
        return say('no input is armed (Enter arms one, p a pair)', :warn) if inputs.empty?
        return say('nothing heard yet', :warn) if blocks.empty?
        path = auto_path(inputs, 'kept')
        claim(path) # (before its thread starts: k again may come first)
        in_background(path, wait: wait) do
          t = open_take(path, inputs)
          blocks.each { |b| put(t, inputs.map { |i| b[i] }) }
          close_take(t)
        end
      end

      # What is away, for the screen, or nil.
      def away
        return 'sound card away, waiting' if @card_away
        "#{list(@off)} away" if @off.any?
      end

      # True if input +i+ isn't arriving.
      def off?(i) = @card_away || @off.include?(i)

      # The files being finished (names without their folders).
      def finishing = @lock.synchronize { @finishing.keys.map { |p| File.basename(p) } }

      # Seconds of what was recorded still waiting for the disk.
      def behind = @lock.synchronize { @takes.each_key.sum { |t| t.frames - t.written } / @rate }

      # True while splitting waits for the next sound.
      def listening? = !@splitter.nil? && @take.nil?

      # One block of every input (an Array of Numo::SFloat), from the loop
      # that reads them.
      def push(data)
        n = data[0].length
        return self if n == 0
        @lock.synchronize do
          measure(data, n)
          @kept << data
          @kept_frames += n
          @kept_frames -= @kept.shift[0].length while @kept_frames - @kept[0][0].length > KEEP * @rate
          if @splitter
            split_block(data)
          elsif @take
            write_take(data)
          end
        end
        self
      end

      # [level, held peak] of input +i+ (0..1).
      def level(i) = @lock.synchronize { [@level[i], @hold[i]] }

      # The last +count+ waveform columns of input +i+, oldest first: [low,
      # high], or nil before the start.
      def columns(i, count)
        @lock.synchronize do
          from = @column - count
          lo = @lo[i]
          hi = @hi[i]
          Array.new(count) { |k| (at = from + k) < 0 || count - k > COLUMNS ? nil : [lo[at % COLUMNS], hi[at % COLUMNS]] }
        end
      end

      # Seconds in the current file.
      def seconds = (t = @take) ? t.frames / @rate : 0.0

      # What #record would write to, for the screen.
      def next_name
        return File.basename(piece_path(*free_piece)) if @split
        File.basename(first_path || next_path(@armed))
      end

      # Where files go, with ~ for his home.
      def folder_text = @folder.sub(/\A#{Regexp.escape(Dir.home)}(?=\/|\z)/, '~')

      # Names the next file +text+ (the ending is optional: .flac, or .w64
      # for more than 8 inputs); splitting, the next sounds are +text+_01
      # and on.  It goes into #folder, or a folder in +text+ becomes that;
      # only a folder (`~/samples/`) moves there and names files by input
      # and time, as nothing at all does.  Returns what to tell him.
      def name_file(text)
        text = text.strip
        to = Pathname(File.expand_path(text.empty? ? '.' : text, @folder))
        if text.empty? || text.end_with?('/') || (text.match?(%r{/|\A[~.]+\z}) && to.directory?)
          raise ScriptRunner::InputError, "There is no folder #{to}" unless to.directory?
          folder = to.to_s
          path = nil
        else
          path = to.to_s
          path += @armed.length > FLAC_CHANNELS ? '.w64' : '.flac' unless EXTENSIONS.include?(File.extname(path).downcase)
          check_name(path)
          check_room(path)
          raise ScriptRunner::InputError, "#{path} exists; choose another name" if !@split && (File.exist?(path) || claimed?(path))
          folder = File.dirname(path)
        end
        @lock.synchronize do
          @folder = folder
          @file = path
          @named = 0
          @overwrite = false
          @failure = nil unless @splitter || @take
          @piece_base = split_base if @splitter
          @pieces = 0
        end
        "#{'after this one: ' if @take}#{next_name} in #{folder_text}"
      rescue ScriptRunner::InputError => e
        say(e.message, :bad)
      end

      # A UI::Snapshot of the armed inputs (the screen's scope, spectrum,
      # and meters); nil before the first block.
      def snapshot
        @lock.synchronize do
          return @last if @frames == 0
          levels = armed_levels
          all = @ring.to_a
          @seq += 1
          @last = UI::Snapshot.fake(
            seq: @seq, time: MB::U.clock_now, frame: @frames, playing: true, bar: nil, sample_rate: @rate, buffer_size: BLOCK,
            master: levels, scope: @armed.map { |i| all[i] }
          )
        end
      end

      private

      # The armed inputs' MasterLevels (under @lock).  The screen looks more
      # often than audio arrives, which comes in bursts: the meter is taken
      # only when it heard something (one that heard nothing reads empty, and
      # the maintainer saw it flicker), the peaks fall as the inputs' own
      # meters do, and the RMS is smoothed so its digits can be read.
      def armed_levels
        return @levels = nil if @meter.nil?
        if @levels.nil? || @frames != @levels_at
          @levels_at = @frames
          @levels = @meter.take
          power = @levels.rms.map { |db| 10.0**(db / 10.0) }
          @power = @power ? @power.zip(power).map { |a, b| a + (b - a) * 0.15 } : power
        end
        @levels.with(
          peak: @armed.map { |i| UI::RecorderPanes.dbfs(@level[i]) },
          rms: @power.map { |v| @card_away ? -Float::INFINITY : UI::RecorderPanes.dbfs(Math.sqrt(v)) }
        )
      end

      def open_source
        return NullInput.new(channels: @count || 2, sample_rate: 48000) if Internal.detect_input(@device) == :null

        if DeviceOutput.backends.first == :jack
          @ports = begin
            Jack.open
            Jack.capture_ports(@device)
          rescue FastAudio::Error
            nil # (no server: the other backends)
          end
          if @ports
            raise ScriptRunner::InputError, "No input's name contains #{@device.inspect} (--list shows them)" if @ports.empty?
            return DeviceInput.new(channels: @ports.length, device: @ports, latency: LATENCY)
          end
        end

        # (a card opened with another number of channels than its own gets
        # them mixed together, and the backend doesn't tell its number)
        if @count.nil? && (@wanted || []).any? { |i| i > 2 }
          raise ScriptRunner::InputError, 'Without JACK, give the sound card\'s own number of inputs too (--inputs 8): with another number they arrive mixed'
        end
        @unsure = @count.nil?
        DeviceInput.new(channels: @count || 2, device: @device, latency: LATENCY)
      end

      # The first q stops recording; one more, once the screen has shown for
      # QUIT_WAIT what it waits for, leaves without it (a double tap doesn't).
      def quit
        now = MB::U.clock_now
        @quit_at ||= now
        @quit = @quit && now - @quit_at >= QUIT_WAIT ? :now : true
      end

      # Waits for the files being finished, as long as the disk takes
      # something every STUCK seconds.
      def settle
        written = @written
        since = MB::U.clock_now
        while @closing.any?(&:alive?)
          sleep 0.01
          written, since = @written, MB::U.clock_now if @written != written
          break if MB::U.clock_now - since > STUCK
        end
      end

      # Runs the block, which writes the file at +path+: here and now, or
      # on a thread of its own, which it returns.
      def in_background(path, wait:)
        return yield if wait
        @lock.synchronize { @finishing[path] = true }
        th = Thread.new do
          yield
        rescue StandardError => e
          broke_off(path, e)
        ensure
          @lock.synchronize { @finishing.delete(path) }
        end
        th.name = 'recorder finish'
        @closing << th
        th
      end

      # Takes the open file away from the input (under @lock).
      def drop_take
        # (the last sound's end comes out of the splitter)
        splitter = @splitter
        @splitter = nil
        splitter&.finish { |event, value| piece(event, value) }
        @piece_base = nil
        @pieces = 0
        t = @take
        @take = nil
        @state = :ready
        @pausing = @resumed = @behind_said = false
        t
      end

      # Listens for sounds on the armed inputs.
      def listen
        return say('no input is armed (Enter arms one, p a pair)', :warn) if @armed.empty?
        @failure = nil
        check_room(@file) if @file
        @lock.synchronize do
          @piece_base = split_base
          @pieces = 0
          @listening_to = {}
          @splitter = SoundSplitter.new(sample_rate: @rate, threshold: @threshold, gap: @gap)
          @state = :recording
        end
        nil
      rescue ScriptRunner::InputError => e
        raise unless @tiles
        say(e.message, :warn)
      end

      # What the splitter found (under @lock): a file per sound.  Its ffmpeg
      # starts on the file's own thread, so the input doesn't wait for it.
      def piece(event, value)
        case event
        when :start
          base, n = free_piece
          path = piece_path(base, n)
          @pieces = n + 1
          claim(path)
          @listening_to[path] = true
          @take = open_take(path, @armed, later: true)
          @takes[@take] = true
        when :data then put(@take, value) if @take
        when :stop
          t = @take or return
          @take = nil
          in_background(t.path, wait: false) { close_take(t) }
        end
      end

      # [folder and name, extension] of the pieces.
      def split_base
        return [@file.delete_suffix(File.extname(@file)), File.extname(@file)] if @file
        path = auto_path(@armed)
        ext = File.extname(path)
        [path.delete_suffix(ext), ext]
      end

      # Notes that +path+ is given out, however it is spelled (./x and x;
      # X and x are one file on a Mac's disk): ffmpeg makes a file only
      # after some seconds of audio, so File.exist? can't tell yet.
      def claim(path) = @used << File.expand_path(path).downcase

      def claimed?(path) = @used.include?(File.expand_path(path).downcase)

      # The base and number of the next piece: the first that is free.
      def free_piece
        base = @piece_base || split_base
        n = @pieces
        n += 1 while claimed?(path = piece_path(base, n)) || File.exist?(path)
        [base, n]
      end

      def piece_path((name, ext), index) = format('%s_%02d%s', name, index + 1, ext)

      def toggle_split
        return say('s finishes this first', :warn) if @take || @splitter
        @split = !@split
        say(@split ? "Space listens: a file for each sound over #{@threshold.round} dB" : 'Space records one file')
      end

      def threshold_by(db)
        @lock.synchronize do
          @threshold = (@threshold + db).clamp(-90.0, -6.0)
          @splitter&.threshold = @threshold
        end
        nil
      end

      def run_plain
        if @split
          listen
          @output.puts "Listening to #{list(@armed)}: a file for each sound over #{@threshold.round} dB, " \
            "from #{piece_path(*free_piece)} (Ctrl-C stops)"
          read_block until @quit || @splitter.nil?
          return
        end
        start
        @output.puts "Recording #{list(@armed)} to #{@take.path} (Ctrl-C stops)" if @take
        read_block until @quit || @take.nil?
      end

      def run_screen
        @screened = true
        UI.warm_up
        TerminalInfo.query!
        on_action = ->(a) { act(a.name) if ACTIONS.include?(a.name) }
        on_key = ->(k) { act(:quit) if k == :interrupt }
        record if @file && !@paused
        @tiles = UI::Tiles.new(
          layout: UI.show_layouts.fetch(:record), repl: :none, session: nil, panes: UI.panes.merge(UI::RecorderPanes.for(self)),
          source: method(:snapshot), play_keys: UI::Keys::RECORDER_SCREEN, on_action: on_action, on_key: on_key,
          probe: @input.tty?, input: @input, output: @output
        )
        UI.instance_variable_set(:@tiles, @tiles) # (UI.screen: warnings go to its messages pane)
        out = $stdout
        $stdout = UI::Messages::Writer.new(UI.messages, out)
        @tiles.start
        warn 'Two inputs are open.  If the sound card has more, start again with --inputs and their number: these two are a mix of them.' if @unsure
        read_block until @quit
        finish(wait: false)
        sleep 0.02 until @closing.none?(&:alive?) || @quit == :now
      ensure
        $stdout = out if out
        UI.off if @tiles
        @tiles = nil
      end

      def read_block
        return away_for_a_block if @source.respond_to?(:reconnect_needed?) && @source.reconnect_needed?
        check_ports
        data = @source.read(BLOCK)
        # (it went away while waiting: that was silence made up by #read)
        return away_for_a_block if @source.respond_to?(:stopped?) && @source.stopped?
        came_back if @card_away
        push(data.map { |c| Numo::SFloat.cast(c) })
        sleep(BLOCK / @rate) if @source.is_a?(NullInput) # (nothing else paces it)
        late = behind
        if late > BEHIND && !@behind_said
          @behind_said = true
          say("the disk is #{late.round} s behind; nothing is lost while there is memory", :bad)
        end
        lost = @source.respond_to?(:stats) ? @source.stats[:skipped].to_i : 0
        return if lost <= @lost
        say("#{lost - @lost} samples of input were lost (Ruby was busy for over #{LATENCY} s)", :bad)
        @lost = lost
      end

      # Waits a block's time without the input, writing nothing.
      def away_for_a_block
        # (reading a stopped input starts Reconnector, and returns at once)
        @source.read(BLOCK)
        card_went_away unless @card_away
        sleep(BLOCK / @rate)
      end

      def card_went_away
        @lock.synchronize do
          @card_away = true
          note_break
          @splitter&.finish { |event, value| piece(event, value) } # (a sound can't go on over it)
          @level.fill(0.0)
        end
        say('the sound card is away: nothing is written until it is back', :bad)
      end

      def came_back
        @lock.synchronize do
          @card_away = false
          @resumed = true if @state == :recording && !@pausing # (fades in)
        end
        say('the sound card is back', :ok)
      end

      # Notes in the open file that its inputs went away here.
      def note_break
        return unless @take && @state == :recording
        at = @take.frames / @rate
        @take.breaks << at unless @take.breaks.last == at
      end

      # Connects the chosen ports again when they went away and returned: a
      # card unplugged and plugged in, or a session manager started again,
      # while the server stays up (Reconnector watches only outputs' ports).
      # Whoever disconnects one by hand does it twice: the second time
      # stands.
      def check_ports
        return if @ports.nil?
        now = MB::U.clock_now
        return if @ports_checked_at && now - @ports_checked_at < PORT_CHECK
        @ports_checked_at = now

        there = Jack.present(@ports)
        mine = @source.jack_ports
        off = @ports.each_index.reject { |i| port_connected?(@ports[i], mine[i], there, now) }
        return if off == @off
        gone = off - @off
        @lock.synchronize do
          @off = off.freeze
          note_break if @take && (gone & @take.inputs).any?
        end
        gone.any? ? say("#{list(gone)} away: silence until connected again", :bad) : say('connected again', :ok)
      rescue FastAudio::Error
        nil # (the server went away just now: the next block sees it)
      end

      # True if +port+ feeds our port +own+, connecting it if it may.
      def port_connected?(port, own, there, now)
        unless there.include?(port)
          @retaken.delete(port)
          return false
        end
        if Jack.connections(own).include?(port)
          @retaken.delete(port) if @retaken[port] == :left
          return true
        end
        last = @retaken[port]
        @retaken[port] = :left if last.is_a?(Numeric) && now - last < HANDS_OFF
        return false if @retaken[port] == :left
        return false if Jack.connect([own], [port], output: false).empty? # (tried again at the next look)
        @retaken[port] = now
        # (it may have been silent since the last look: the file says so)
        @lock.synchronize { note_break if @take&.inputs&.include?(@ports.index(port)) } unless @off.include?(@ports.index(port))
        true
      end

      def measure(data, n)
        @ring.write(data)
        @meter&.process(@armed.map { |i| data[i] })
        fall = 0.1**(n / @rate * 4) # (20 dB in a quarter second)
        data.each_with_index do |c, i|
          lo, hi = c.minmax
          @bin_lo[i] = lo if lo < @bin_lo[i]
          @bin_hi[i] = hi if hi > @bin_hi[i]
          a = -lo > hi ? -lo : hi
          l = @level[i] * fall
          @level[i] = a > l ? a : l
          @hold[i] = a if a > @hold[i]
        end
        @frames += n
        @bin_frames += n
        return if @bin_frames < @rate / COLUMN_RATE

        at = @column % COLUMNS
        data.length.times do |i|
          @lo[i][at] = @bin_lo[i]
          @hi[i][at] = @bin_hi[i]
        end
        @bin_lo.fill(0.0)
        @bin_hi.fill(0.0)
        @column += 1
        @bin_frames = 0
      end

      # Gives a block to the splitter; a file that broke off ends the
      # listening, as the disk is likely to refuse the next one too.
      def split_block(data)
        if @take&.error
          t = drop_take # (nil: the splitter's end closed it)
          in_background(t.path, wait: false) { close_take(t) } if t
          return
        end
        @splitter.push(@armed.map { |i| data[i] }) { |event, value| piece(event, value) }
      end

      # Writes a block of the current take, fading at a pause and a resume.
      def write_take(data)
        if @take.error
          t = drop_take
          return in_background(t.path, wait: false) { close_take(t) }
        end
        return if @state == :paused && !@pausing

        d = @take.inputs.map { |i| data[i] }
        n = [(FADE * @rate).round, d[0].length].min
        ramp = (Numo::SFloat.new(n).seq + 1) / n if @pausing || @resumed
        if @pausing
          d = d.map { |c| c[0...n] * (1 - ramp) }
          @pausing = false
          put(@take, d)
          @take.pauses << @take.frames / @rate
        else
          d = d.map { |c| c = c.dup; c[0...n] = c[0...n] * ramp; c } if @resumed
          @resumed = false
          put(@take, d)
        end

        return if @take.warned || File.extname(@take.path).downcase != '.wav' || @take.frames * 4 * d.length < WAV_BYTES * 0.95
        @take.warned = true
        say('this .wav is near 4 GB, where most programs stop reading: s finishes it (a .w64 has no limit)', :bad)
      end

      # Adds +data+ to +take+'s file, on its writing thread.
      def put(take, data)
        take.frames += data[0].length
        data.each { |c| (a = c.abs.max) > take.peak and take.peak = a }
        take.queue << data
      end

      def start
        return say('no input is armed (Enter arms one, p a pair)', :warn) if @armed.empty?
        @failure = nil
        path = first_path || next_path(@armed)
        check_room(path)
        claim(path)
        t = open_take(path, @armed)
        @named += 1
        @lock.synchronize { @take = t; @takes[t] = true; @state = :recording }
        nil
      rescue ScriptRunner::InputError => e
        raise unless @tiles
        say(e.message, :warn)
      end

      # Opens a file at +path+, or with +later+ on its writing thread.
      def open_take(path, inputs, later: false)
        open = -> {
          MB::Sound.file_output(path, sample_rate: @rate, channels: inputs.length, overwrite: path == @file && @overwrite,
                                loglevel: @screened ? 'quiet' : nil) # (its errors would land on the screen)
        }
        t = Take.new(path: path, out: later ? nil : open.call, inputs: inputs, frames: 0, peak: 0.0, pauses: [], breaks: [],
                     written: 0, queue: Queue.new)
        t.thread = Thread.new do
          begin
            t.out ||= open.call
          rescue StandardError => e
            t.error = e
          end
          while (d = t.queue.pop)
            next if t.error
            begin
              t.out.write(d)
              t.written += d[0].length
              @written += 1
            rescue StandardError => e
              t.error = e # (#write_take drops the file at the next block)
            end
          end
        end
        t.thread.name = 'recorder file'
        t
      end

      def close_take(take)
        take.queue << nil
        take.thread.join
        @lock.synchronize { @takes.delete(take) }
        begin
          take.out&.close
        rescue StandardError => e
          take.error ||= e
        end
        return broke_off(take.path, take.error) if take.error
        f = Written.new(path: take.path, inputs: take.inputs, seconds: take.frames / @rate, peak: take.peak,
                        pauses: take.pauses.freeze, breaks: take.breaks.freeze)
        @files << f
        say(describe(f), f.clipped? ? :bad : :ok)
        f
      end

      # Notes a file that couldn't be written to its end.
      def broke_off(path, error)
        @failed << [path, error.message]
        @failure = "#{File.basename(path)}: #{error.message}"
        say("#{path} broke off: #{error.message}", :bad)
        # (the next sound's file would fare no better: stop, so it's seen)
        finish(wait: false) if @splitter && @listening_to[path]
        nil
      end

      def describe(f)
        joints = { 'paused' => f.pauses, 'input away' => f.breaks }.reject { |_, at| at.empty? }
          .map { |what, at| ", #{what} at #{at.map { |s| format('%.1f', s) }.join(', ')} s" }.join
        "#{f.path}: #{list(f.inputs)}, #{format('%.1f', f.seconds)} s, peak #{UI::Panes.db(f.peak > 0 ? 20 * Math.log10(f.peak) : -Float::INFINITY)} dB" \
          "#{' (clipped)' if f.clipped?}#{joints}"
      end

      def list(inputs) = "input#{'s' unless inputs.length == 1} #{inputs.map { |i| i + 1 }.join(', ')}"

      def move(by)
        to = @cursor + by
        @cursor = to if to.between?(0, @names.length - 1)
      end

      def arm_only(inputs)
        @lock.synchronize do
          @armed = inputs.uniq.sort.freeze
          @meter = @armed.empty? ? nil : UI::MasterMeter.new(@armed.length, @rate)
          @levels = @power = nil
        end
        nil
      end

      # Refuses a name ffmpeg can't write, and a folder that isn't there.
      def check_name(path)
        folder = File.dirname(File.expand_path(path))
        raise ScriptRunner::InputError, "There is no folder #{folder}" unless File.directory?(folder)
        return if EXTENSIONS.include?(File.extname(path).downcase)
        raise ScriptRunner::InputError, "#{path} needs an ending that says its format: #{EXTENSIONS.join(' ')}"
      end

      # Refuses a file that can't hold the armed inputs.
      def check_room(path)
        return unless File.extname(path).downcase == '.flac' && @armed.length > FLAC_CHANNELS
        raise ScriptRunner::InputError, "a .flac holds #{FLAC_CHANNELS} channels at most (#{@armed.length} are armed): name a .wav or .w64"
      end

      # The name given, for its first file, or nil: used, or there already
      # and not to be written over.
      def first_path
        @file if @file && @named == 0 && !claimed?(@file) && (@overwrite || !File.exist?(@file))
      end

      # The next file's name: the given one numbered, else by input and time.
      def next_path(inputs)
        return auto_path(inputs) unless @file
        ext = File.extname(@file)
        unused(@file.delete_suffix(ext), ext, first: 2)
      end

      def auto_path(inputs, tag = nil)
        numbers = inputs.map { |i| i + 1 }
        # (a run of inputs by its ends: in_1-16)
        text = numbers.length > 2 && numbers.last - numbers.first == numbers.length - 1 ? "#{numbers.first}-#{numbers.last}" : numbers.join('-')
        name = ['in', text, tag, Time.now.strftime('%Y%m%d_%H%M%S')].compact.join('_')
        unused(File.join(@folder, name), inputs.length > FLAC_CHANNELS ? '.w64' : '.flac')
      end

      def unused(base, ext, first: nil)
        n = first || 1
        path = first ? "#{base}_#{n}#{ext}" : "#{base}#{ext}"
        path = "#{base}_#{n += 1}#{ext}" while File.exist?(path) || claimed?(path)
        path
      end

      # Tells the screen's status line, or a terminal without one.
      def say(text, role = :text)
        if @tiles
          @tiles.say(text, role)
        elsif %i[warn bad].include?(role)
          @err.puts text
        end
        nil
      end
    end
  end
end
