require_relative '../../../../support/ui_helpers'

# term-detect-1 (the maintainer, 2026-12-06: "The console prints warnings
# about konsole even when run in xterm, which does work at 120fps ... So
# terminal detection should apply here and only show the warning for
# affected konsole versions"): an xterm started from Konsole inherits
# KONSOLE_VERSION, so the screens ask the terminal's own name (XTVERSION)
# when they start and fall back to the environment only without an answer.
RSpec.describe(MB::Sound::UI::FrameRate, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  # The environment of a shell inside Konsole 23.08.5, outside tmux.
  around do |example|
    keys = %w[KONSOLE_VERSION TMUX STY]
    old_env = keys.to_h { |k| [k, ENV[k]] }
    old_out = $stdout
    $stdout = StringIO.new
    ENV['KONSOLE_VERSION'] = '230805'
    ENV.delete('TMUX')
    ENV.delete('STY')
    ui::FrameRate.pace_noticed = false
    example.run
  ensure
    old_env.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    $stdout = old_out
    ui::FrameRate.pace = :terminal
    ui::FrameRate.pace_noticed = false
  end

  # A tiled screen started on +term+ with its start probe (no threads, no
  # REPL: the probe runs in #start either way).
  def probed_tiles(term)
    t = ui::Tiles.new(layout: ui.tiles_layout_named(:tiles), input: term.slave, output: term.slave, repl: :none, probe: true)
    t.start(thread: false)
    t
  end

  describe 'the tiled screen' do
    after do
      @tiles&.stop
      @term&.close
    end

    it 'treats a terminal answering XTerm(390) as xterm, not Konsole, whatever KONSOLE_VERSION says: no gap, no notice' do
      @term = UIHelpers::FakeTerminal.new(30, 100, xtversion: 'XTerm(390)')
      @tiles = probed_tiles(@term)
      expect(@tiles.terminal_answer).to eq('XTerm(390)')
      expect(@tiles.terminal_profile).to be_nil
      expect(@tiles.pacer.min_gap).to be_nil
      @tiles.target_fps = 120
      expect($stdout.string).to eq('')
      expect(@tiles.terminal_info[:text]).to eq('terminal: XTerm(390), unpaced')
      expect(@tiles.frame_rate[:terminal]).to eq('terminal: XTerm(390), unpaced')
      expect(@tiles.frame_rate[:text]).to end_with(' · XTerm(390)')
    end

    it 'paces Konsole 23.08 by its answer and says once that it shows at most about 83 frames a second' do
      ENV.delete('KONSOLE_VERSION') # (the answer alone decides)
      @term = UIHelpers::FakeTerminal.new(30, 100, xtversion: 'Konsole 23.08.5')
      @tiles = probed_tiles(@term)
      expect(@tiles.terminal_profile&.name).to eq('Konsole 23.08')
      expect(@tiles.pacer.min_gap).to be_within(1e-9).of(0.012)
      @tiles.target_fps = 120
      expect($stdout.string).to include('Konsole before 26.04 shows at most about 83 frames a second')
      expect(@tiles.terminal_info[:text]).to eq('terminal: Konsole 23.08.5, paced 12 ms')
      expect(@tiles.frame_rate[:text]).to end_with(' · Konsole 23.08.5 paced')
      ui::FrameRate.pace = :exact
      @tiles.apply_timing
      expect(@tiles.terminal_info[:text]).to eq('terminal: Konsole 23.08.5, unpaced (ui.pace :exact)')
    end

    it 'falls back to KONSOLE_VERSION when the terminal does not answer XTVERSION' do
      @term = UIHelpers::FakeTerminal.new(30, 100)
      @tiles = probed_tiles(@term)
      expect(@tiles.terminal_answer).to be_nil
      expect(@tiles.terminal_profile&.name).to eq('Konsole 23.08')
      expect(@tiles.pacer.min_gap).to be_within(1e-9).of(0.012)
      expect(@tiles.terminal_info[:text]).to eq('terminal: Konsole 23.08 (KONSOLE_VERSION, no XTVERSION answer), paced 12 ms')
      @tiles.target_fps = 120
      expect($stdout.string).to include('Konsole before 26.04 shows at most about 83 frames a second')
    end

    it 'detects nothing behind tmux, even with a Konsole answer' do
      ENV['TMUX'] = '/tmp/tmux-0/default,1,0'
      @term = UIHelpers::FakeTerminal.new(30, 100, xtversion: 'Konsole 23.08.5')
      @tiles = probed_tiles(@term)
      expect(@tiles.terminal_profile).to be_nil
      expect(@tiles.pacer.min_gap).to be_nil
      expect(@tiles.terminal_info[:text]).to eq('terminal: behind tmux, unpaced')
      @tiles.target_fps = 120
      expect($stdout.string).to eq('')
    end

    it 'keeps a profile set before the start (the bench\'s model terminal) over the answer' do
      @term = UIHelpers::FakeTerminal.new(30, 100, xtversion: 'XTerm(390)')
      @tiles = ui::Tiles.new(layout: ui.tiles_layout_named(:tiles), input: @term.slave, output: @term.slave, repl: :none, probe: true)
      @tiles.terminal_profile = ui::TerminalProfile.konsole_bulk
      @tiles.start(thread: false)
      expect(@tiles.pacer.min_gap).to be_within(1e-9).of(0.012)
      expect(@tiles.terminal_info[:text]).to eq('terminal: Konsole (set), paced 12 ms')
    end
  end

  # (a guard: a new kind of screen pacing frames asks the terminal too,
  # rather than trusting the environment alone)
  it 'is asked by every screen that paces frames' do
    screens = ObjectSpace.each_object(Class).select { |c| c < described_class }
    expect(screens).to include(ui::Band, ui::Tiles)
    screens.each do |c|
      expect(File.read(c.instance_method(:start).source_location[0])).to include('terminal_identified('), c.name
    end
  end

  # The band shares the terminal with Reline: it asks XTVERSION in the
  # cursor report exchange it already makes at its start (the report
  # fences the answer).
  describe 'the band' do
    def band_on(tty)
      ui::Band.new(layout: ui.layouts.fetch(:band), io: tty, size: [30, 120]).tap { |b| b.instance_variable_set(:@starter, Thread.current) }
    end

    around do |example|
      was = ui::Band.cursor_unanswered
      ui::Band.cursor_unanswered = false
      example.run
    ensure
      ui::Band.cursor_unanswered = was
    end

    {
      'XTerm(390)' => [nil, 'terminal: XTerm(390), unpaced'],
      'Konsole 23.08.5' => [0.012, 'terminal: Konsole 23.08.5, paced 12 ms'],
      nil => [0.012, 'terminal: Konsole 23.08 (KONSOLE_VERSION, no XTVERSION answer), paced 12 ms'],
    }.each do |answer, (gap, text)|
      it "reads #{answer ? answer.inspect : 'no answer'} with the cursor report, keys typed around it going back to the input" do
        require 'pty'
        PTY.open do |master, tty|
          master.write("x#{answer && "\eP>|#{answer}\e\\"}\e[12;5Ry")
          band = band_on(tty)
          expect(band.send(:cursor_row, tty, identify: true)).to eq(12)
          expect(tty.read_nonblock(100)).to eq('xy')
          expect(master.read_nonblock(4096)).to include("\e[>0q\e[6n")
          expect(band.pacer.min_gap&.round(6)).to eq(gap)
          expect(band.terminal_info[:text]).to eq(text)
        end
      end
    end

    it 'keeps the environment when the terminal does not answer the cursor report either' do
      require 'pty'
      stub_const('MB::Sound::UI::Band::CURSOR_TIMEOUT', 0.05)
      PTY.open do |_master, tty|
        band = band_on(tty)
        expect(band.send(:cursor_row, tty, identify: true)).to be_nil
        expect(band.terminal_answer).to be_nil
        expect(band.terminal_info[:text]).to eq('terminal: Konsole 23.08 (KONSOLE_VERSION), paced 12 ms')
      end
    end
  end
end
