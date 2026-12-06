require_relative '../../../../support/ui_helpers'

# term-detect-1 (the maintainer, 2026-12-06: "The console prints warnings
# about konsole even when run in xterm, which does work at 120fps ... So
# terminal detection should apply here and only show the warning for
# affected konsole versions"): an xterm started from Konsole inherits
# KONSOLE_VERSION, so the screens go by the terminal's own name
# (XTVERSION: the tiles' start probe, else the console's startup answer,
# MB::Sound::TerminalInfo) and fall back to the environment only without
# an answer.
RSpec.describe(MB::Sound::UI::FrameRate, :aggregate_failures) do
  let(:ui) { MB::Sound::UI }

  # The environment of a shell inside Konsole 23.08.5, outside tmux.
  around do |example|
    keys = %w[KONSOLE_VERSION TMUX STY]
    old_env = keys.to_h { |k| [k, ENV[k]] }
    info = MB::Sound::TerminalInfo
    old_info = %i[@version @queried @no_tty].to_h { |v| [v, info.instance_variable_get(v)] }
    unasked!
    old_out = $stdout
    $stdout = StringIO.new
    ENV['KONSOLE_VERSION'] = '230805'
    ENV.delete('TMUX')
    ENV.delete('STY')
    ui::FrameRate.pace_noticed = false
    example.run
  ensure
    old_info&.each { |v, x| info.instance_variable_set(v, x) }
    old_env.each { |k, v| v ? ENV[k] = v : ENV.delete(k) }
    $stdout = old_out
    ui::FrameRate.pace = :terminal
    ui::FrameRate.pace_noticed = false
  end

  # TerminalInfo as if the console never asked (+answer+ nil), or as if
  # its startup query got +answer+ (:none: asked, no answer).
  def unasked!(answer = nil)
    info = MB::Sound::TerminalInfo
    info.instance_variable_set(:@queried, !answer.nil?)
    info.instance_variable_set(:@no_tty, false)
    info.instance_variable_set(:@version, answer == :none ? nil : answer)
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
      expect(@tiles.frame_rate[:text]).not_to include('XTerm', 'terminal', 'paced') # (NAV f's row: only a paced terminal is named)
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

  # (a guard: every kind of screen that paces frames goes by the
  # console's startup answer, so a new one can't trust the environment
  # alone)
  it 'goes by the console\'s startup answer on every screen that paces frames' do
    # (named classes that include it themselves: other specs' anonymous
    # subclasses of a screen don't count)
    screens = ObjectSpace.each_object(Class).select { |c| c < described_class && c.name && !(c.superclass < described_class) }
    expect(screens).to include(ui::Band, ui::Tiles)
    term = UIHelpers::FakeTerminal.new(30, 100)
    build = {
      ui::Band => -> { ui::Band.new(layout: ui.layouts.fetch(:band), io: StringIO.new, size: [30, 120]) },
      ui::Tiles => -> { ui::Tiles.new(layout: ui.tiles_layout_named(:tiles), input: term.slave, output: term.slave, repl: :none, probe: false) },
    }
    screens.each do |c|
      expect(build).to have_key(c), "#{c.name}: add it to this guard"
      unasked!('XTerm(390)')
      expect(build[c].call.terminal_profile).to be_nil, "#{c.name} with XTerm(390) answered"
      unasked!(:none)
      expect(build[c].call.terminal_profile&.name).to eq('Konsole 23.08'), "#{c.name} with no answer"
      unasked!('Konsole 23.08.5')
      expect(build[c].call.pacer.min_gap).to be_within(1e-9).of(0.012), "#{c.name} with Konsole 23.08.5 answered"
    end
  ensure
    term&.close
  end

  # The band shares the terminal with Reline and probes nothing: it goes by
  # the console's startup answer (bin/sound.rb, TerminalInfo.query!).
  describe 'the band' do
    {
      'XTerm(390)' => [nil, 'terminal: XTerm(390), unpaced'],
      'Konsole 23.08.5' => [0.012, 'terminal: Konsole 23.08.5, paced 12 ms'],
      :none => [0.012, 'terminal: Konsole 23.08 (KONSOLE_VERSION, no XTVERSION answer), paced 12 ms'],
      nil => [0.012, 'terminal: Konsole 23.08 (KONSOLE_VERSION), paced 12 ms'],
    }.each do |answer, (gap, text)|
      it "paces by #{answer.nil? ? 'the environment when the console never asked' : answer == :none ? 'the environment when the terminal did not answer' : answer.inspect}" do
        unasked!(answer)
        band = ui::Band.new(layout: ui.layouts.fetch(:band), io: StringIO.new, size: [30, 120])
        expect(band.pacer.min_gap&.round(6)).to eq(gap)
        expect(band.terminal_info[:text]).to eq(text)
        band.target_fps = 120
        expect($stdout.string.include?('Konsole before 26.04')).to eq(!gap.nil?)
      end
    end
  end
end
