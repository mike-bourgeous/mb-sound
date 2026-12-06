require_relative '../../../../support/ui_helpers'
require 'pty'
require 'io/console'
require 'pry'
require 'mb/sound/ui/nudge_keys'
require 'mb/sound/ui/repl_history'

# The console's history in the order lines ran (repl-history-1): Pry's
# history with UI::ReplHistory::Order (this session's repeats stay, the
# file's lines at their newest place only), and Reline in a pty with
# KeepRecalled (a recalled line edited and left goes back as it ran when
# the next line is accepted or the edit is interrupted).  The whole console
# in a pty, band and tiles, is spec/bin/sound_history_spec.rb.
RSpec.describe(MB::Sound::UI::ReplHistory, :aggregate_failures) do
  before { MB::Sound::UI::ReplHistory.install! }

  after do
    MB::Sound::UI::NudgeHistory.flush
    MB::Sound::UI::NudgeHistory.pending = nil
  end

  describe MB::Sound::UI::ReplHistory::Order do
    # The maintainer's 2026-12-05 notes, synthesized: a line run again
    # several lines later, then Up
    it "keeps this session's repeated lines where they ran, newest first under Up" do
      h = Pry::History.new(history: [])
      saved = []
      h.saver = ->(line) { saved << line }
      lines = ['track :d, kit(:a)', 'track :d, L.kit.b', 'track :d, midi_out(/x/)', 'track :d, L.kit.b', 'track :d, midi_out(/x/)', 'ui.note "up"']
      lines.each { |l| h << l }
      expect(h.to_a).to eq(lines)
      expect(saved).to eq(lines)

      # A repeat of the newest line is one entry (Pry's rule, a shell's)
      h << 'ui.note "up"'
      expect(h.to_a).to eq(lines)
    end

    it "keeps the file's lines at their newest place, and takes a line run again out of them only" do
      path = tmp_path('pry_history')
      File.write(path, ['a = 1', 'b = 2', 'exit', 'a = 1', 'c = 3', 'exit'].join("\n") + "\n")
      h = Pry::History.new(history: [], file_path: path)
      h.load
      expect(h.to_a).to eq(['b = 2', 'a = 1', 'c = 3', 'exit'])
      expect(h.mb_sound_loaded).to eq(4)

      # b = 2 run now: its file copy goes; run again later: both stay
      h << 'b = 2'
      h << 'd = 4'
      h << 'b = 2'
      expect(h.to_a).to eq(['a = 1', 'c = 3', 'exit', 'b = 2', 'd = 4', 'b = 2'])
      expect(h.mb_sound_loaded).to eq(3)
      expect(File.readlines(path, chomp: true).last(3)).to eq(['b = 2', 'd = 4', 'b = 2'])

      # A nudged line (UI::NudgeKeys) equal to a file line: that copy goes too
      MB::Sound::UI::NudgeKeys.install!
      MB::Sound::UI::NudgeKeys.submitting('c = 3')
      h << 'c = 3'
      expect(h.to_a).to eq(['a = 1', 'exit', 'b = 2', 'd = 4', 'b = 2', 'c = 3'])
      expect(h.mb_sound_loaded).to eq(2)
    end

    it 'adds lines the screen ran (palette, pane keys) where they show, writing the file only when asked' do
      saved = []
      h = Pry::History.new(history: [])
      h.saver = ->(line) { saved << line }
      h << 'a = 1'
      MB::Sound::UI::ReplHistory.ran("mute :drums\n", history: h)
      MB::Sound::UI::ReplHistory.ran('show :scope', save: false, history: h)
      h << 'a = 1'
      expect(h.to_a).to eq(['a = 1', 'mute :drums', 'show :scope', 'a = 1'])
      expect(saved).to eq(['a = 1', 'mute :drums', 'a = 1'])
      MB::Sound::UI::ReplHistory.ran('', history: h)
      expect(h.to_a.length).to eq(4)
    end

    it 'counts a line Reline added itself once (a Pry on its own thread reads with add_history)' do
      arr = []
      path = tmp_path('pry_history')
      File.write(path, "x = 1\ny = 2\n")
      h = Pry::History.new(history: arr, file_path: path)
      h.load
      arr << 'x = 1' # (Reline's readline(prompt, true))
      h << 'x = 1'
      expect(h.to_a).to eq(['y = 2', 'x = 1'])
      arr << 'z = 3'
      h << 'z = 3'
      arr << 'x = 1'
      h << 'x = 1'
      expect(h.to_a).to eq(['y = 2', 'x = 1', 'z = 3', 'x = 1'])
    end

    # The rule as an invariant over seeded random walks: whatever mix of
    # typed lines, repeats, nudge runs, and screen-run lines comes, this
    # session's entries are the lines as they ran (adjacent repeats once,
    # a nudge run one entry) and the file's lines keep only those not run
    it 'keeps the lines as they ran over random walks of typed, repeated, nudged, and screen-run lines' do
      MB::Sound::UI::NudgeKeys.install!
      pool = %w[a b c d e f]
      20.times do |seed|
        rng = Random.new(seed)
        file = Array.new(8) { pool.sample(random: rng) }
        path = tmp_path("pry_history_#{seed}")
        File.write(path, file.join("\n") + "\n")
        h = Pry::History.new(history: [], file_path: path)
        h.saver = ->(_line) {}
        h.load
        ran = []
        nudging = nil
        30.times do
          case rng.rand(4)
          when 0, 1
            l = pool.sample(random: rng)
            h << l
            ran << l
            nudging = nil
          when 2
            # (a nudge run: its steps are one entry, the newest version)
            l = "#{pool.sample(random: rng)}#{rng.rand(3)}"
            MB::Sound::UI::NudgeKeys.submitting(l)
            h << l
            nudging ? ran[-1] = l : ran << l
            nudging = true
          else
            l = pool.sample(random: rng)
            MB::Sound::UI::ReplHistory.ran(l, save: false, history: h)
            ran << l
            nudging = nil
          end
        end
        want = ran.chunk_while { |x, y| x == y }.map(&:first)
        loaded = file.reverse.uniq.reverse - ran
        got = h.to_a
        expect(got.last(want.length)).to eq(want), "seed #{seed}: #{ran.inspect}"
        expect(got.first(got.length - want.length)).to eq(loaded), "seed #{seed}: file #{file.inspect}, ran #{ran.inspect}"
        MB::Sound::UI::NudgeHistory.flush
      end
    end

    it 'keeps the count of file lines right when an inputrc history-size drops the oldest' do
      config = Reline::Config.new
      config.instance_variable_set(:@history_size, 4)
      arr = Reline::History.new(config)
      path = tmp_path('pry_history')
      File.write(path, "a\nb\nc\n")
      h = Pry::History.new(history: arr, file_path: path)
      h.load
      expect(h.mb_sound_loaded).to eq(3)
      h << 'd'
      h << 'e' # (a goes)
      expect(h.to_a).to eq(%w[b c d e])
      expect(h.mb_sound_loaded).to eq(2)
      h << 'b' # (the file's b goes, not a session line)
      expect(h.to_a).to eq(%w[c d e b])
      expect(h.mb_sound_loaded).to eq(1)
    end
  end

  # Reline reading +lines+ lines in a pty, each pushed into a Pry::History
  # on Reline::HISTORY as the console's Pry does (readmultiline without
  # add_history, then Pry's push); +keys+ typed (:wait waits a moment).
  # Returns [what each read returned (:interrupt for Ctrl-C), the history
  # at the end].
  def read_lines(*keys, lines:, history: [])
    script = <<~RUBY
      $LOAD_PATH.unshift #{File.expand_path('../../../../../lib', __dir__).inspect}, #{File.expand_path('../../../../../gems/mb-term/lib', __dir__).inspect}
      require 'reline'
      require 'prism'
      require 'pry'
      require 'json'
      require 'mb/term'
      require 'mb/sound/ui/prompt'
      require 'mb/sound/ui/nudge_keys'
      require 'mb/sound/ui/repl_history'
      MB::Sound::UI::EnterSubmits.install!
      MB::Sound::UI::NudgeKeys.install!
      MB::Sound::UI::ReplHistory.install!
      Pry.config.history_save = false
      h = Pry::History.new(history: Reline::HISTORY)
      #{history.inspect}.each { |l| h << l }
      $stdout.sync = true
      #{lines}.times do
        text = begin
          Reline.readmultiline('> ', false) { |t| Prism.parse(t).success? }
        rescue Interrupt
          :interrupt
        end
        puts "RESULT:\#{text.inspect}"
        h << text if text.is_a?(String)
      end
      puts "HISTORY:\#{JSON.generate(Reline::HISTORY.to_a)}"
      puts 'DONE'
    RUBY
    path = tmp_path('history.rb')
    File.write(path, script)
    r, w, pid = PTY.spawn({ 'TERM' => 'xterm', 'INPUTRC' => '/dev/null' }, RbConfig.ruby, path)
    w.winsize = [24, 80]
    out = +''
    lock = Mutex.new
    reader = Thread.new { loop { d = r.readpartial(4096); lock.synchronize { out << d }; w.write("\e[1;1R") if d.include?("\e[6n") } rescue nil }
    wait_until!('the script\'s prompt') { lock.synchronize { out.include?('> ') } }
    keys.each { |k| k == :wait ? sleep(0.2) : (w.write(k); sleep 0.05) }
    wait_until!('DONE', timeout: 15) { lock.synchronize { out.include?('DONE') } }
    text = lock.synchronize { out.dup }
    [text.scan(/RESULT:(.*)/).flatten.map(&:strip), JSON.parse(text[/HISTORY:(.*)/, 1])]
  ensure
    Process.kill(:KILL, pid) rescue nil
    Process.wait(pid) rescue nil
    reader&.join(1)
  end

  up = "\e[A"
  down = "\e[B"

  it 'puts a recalled line edited and left back as it ran when the next line runs, and walks the lines in order' do
    # b = 2 recalled and changed to b = 9, left with Up and Down, then c = 3
    # recalled and emptied with Ctrl-U; d = 4 runs.  Then Up four times
    # and Enter: the line before a = 1 ran
    results, hist = read_lines(up, up, "\x7f9", up, down, down, "\x15", "d = 4\r", up, up, up, up, "\r",
                               lines: 2, history: ['a = 1', 'b = 2', 'c = 3'])
    expect(results).to eq(['"d = 4"', '"a = 1"'])
    expect(hist).to eq(['a = 1', 'b = 2', 'c = 3', 'd = 4', 'a = 1'])
  end

  it 'puts recalled lines back when Ctrl-C ends the edit' do
    results, hist = read_lines(up, "\x7f7", up, "\x03", :wait, up, up, "\r", lines: 2, history: ['a = 1', 'b = 2'])
    expect(results).to eq([':interrupt', '"a = 1"'])
    expect(hist).to eq(['a = 1', 'b = 2', 'a = 1'])
  end

  it 'keeps an edit while the prompt is open: back on the edited entry, it is there to run' do
    results, hist = read_lines(up, "\x7f5", up, down, "\r", lines: 1, history: ['a = 1', 'b = 2'])
    expect(results).to eq(['"b = 5"'])
    expect(hist).to eq(['a = 1', 'b = 2', 'b = 5'])
  end

  it 'walks repeats in order under Up, and PgUp finds the previous line starting with the text before the cursor' do
    # Up three times from the empty line: c, then the second b = 2, then d
    results, = read_lines(up, up, up, "\r", lines: 1, history: ['b = 2', 'd = 4', 'b = 2', 'c = 3'])
    expect(results).to eq(['"d = 4"'])

    # "b" PgUp: the newest b line; PgUp again: the one before it; PgDn:
    # back to the newer one; Up goes on from where PgUp landed (a = 1)
    hist = ['a = 1', 'b = 1', 'c = 3', 'b = 2']
    expect(read_lines('b', "\e[5~", "\r", lines: 1, history: hist)[0]).to eq(['"b = 2"'])
    expect(read_lines('b', "\e[5~", "\e[5~", "\r", lines: 1, history: hist)[0]).to eq(['"b = 1"'])
    expect(read_lines('b', "\e[5~", "\e[5~", "\e[6~", "\r", lines: 1, history: hist)[0]).to eq(['"b = 2"'])
    expect(read_lines('b', "\e[5~", "\e[5~", up, "\r", lines: 1, history: hist)[0]).to eq(['"a = 1"'])
  end
end
