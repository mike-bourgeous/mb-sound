# `plot :bass` and `plot :"bass/wave"` (the maintainer, 2026-12-27: "the wave plot
# is not updating", then `plot :bass`: "Cannot plot type Symbol").
RSpec.describe(MB::Sound::Plot::TrackPlot, :aggregate_failures) do
  let(:s) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 800, realtime: false, master_gain: 1) }
  let(:pane) { MB::Sound::UI::Panes::PlotView.new }

  WAVE = 'Curve[0 => 0.1, 0.125 => 0.9, 0.25 => 0.5, 0.375 => 0.7, 0.5 => -0.6, 0.75 => -0.9]'.freeze

  before do
    @sink = MB::Sound::Plot::Plotter.sink
    MB::Sound::Internal.close_plotter # (another spec's may not print)
  end

  after do
    MB::Sound::Plot::Plotter.sink = @sink
    MB::Sound::Internal.close_plotter
    s.close
    MB::Sound.rewind
  end

  def type(text) = MB::Sound::Session.with_context(session: s) { MB::Sound::Take.console_binding.eval(text) }
  def run(n = 1) = Array.new(n) { s.process_buffer.map(&:dup) }
  def track(wave = WAVE) = type("track(:bass, seq(A1, E2).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.wavetable(#{wave}).at(-14.db) * v.amp_env } }")
  def heights(live) = live.current.then { live.instance_variable_get(:@handles).now[:height] }

  def drawn
    grid = MB::Sound::Plot::Text::NativeCells.new(70, 20)
    pane.draw(MB::Sound::UI::Canvas.new(grid, 0, 0, 70, 20), nil, @state ||= {})
    grid.to_text(:none)
  end

  it 'shows a wave as its knobs have it, at every turn, in the plot pane, by a short path or a point\'s' do
    track
    type('bg :bass')
    run(3)
    MB::Sound::Plot::Plotter.sink = ->(f) { pane.show(f) }
    expect { expect(type('plot :"bass/wave"')).to be_nil }.not_to output.to_stdout
    expect(pane.rate).to eq(15)
    before = drawn
    expect(before).to include('wavetable/wave').and match(/[⠁-⣿]/)
    expect(drawn).to eq(before)
    type('turn :"bass/wave/2", -0.8, smooth: 0')
    run
    expect(drawn).not_to eq(before)
    expect(pane.figure.current).to equal(pane.figure.current) # (nothing turned: the same chart)

    # (its line typed again with other points: the curve that plays now)
    track('Curve[0 => 0, 0.3 => 1, 0.6 => -1]')
    run(150)
    expect(heights(pane.figure).length).to eq(3)
    expect(pane.figure.name).to eq(described_class::TrackCurve.new(:"bass/wave/1", s).name)
    pane.show(nil)
    expect(pane.rate).to eq(4)
  end

  it 'shows the wave of a track that does not play yet' do
    track
    expect(heights(described_class.of(:"bass/wave", s))).to eq([0.1, 0.9, 0.5, 0.7, -0.6, -0.9])
  end

  it 'shows a track\'s sound as it reaches the mix, from a rising crossing, alone or with a send' do
    type('bg :tone, 100.hz.sine.at(0.5); bg :other, 330.hz.sine.at(0.2)')
    live = described_class.of(:tone, s)
    [nil, 'bus(:echo) { |sig| sig }; feed :tone, :echo, 0.5'].each do |line|
      type(line) if line
      [800, 367, 1024].each do |n|
        12.times { s.process_buffer(n) }
        d = s.instance_variable_get(:@track_scope).latest(960, s.frame)
        expect(d.length).to eq(2)
        want = Numo::SFloat[*Array.new(960) { |i| 0.5 * Math.sin(2 * Math::PI * 100 * i / 48_000) }]
        expect((d[0] - want).abs.max).to be < 0.01 # (from the sample after the crossing)
      end
    end
    expect(live.current.title).to eq('tone')
    type('level :tone, 0.0')
    40.times { run }
    expect(live.current.title).to eq('tone: silent')
    { 'level :tone, 1.0' => 'tone', 'mute :tone' => 'tone: silent', 'unmute :tone' => 'tone', 'stop :tone, fade: 0' => 'tone: silent' }.each do |line, title|
      type(line)
      run(150)
      expect(live.current.title).to eq(title), line
    end
    live.close
    expect(s.instance_variable_get(:@track_scope)).to be_nil
  end

  it 'lets the track go when another plot takes the pane, and keeps none without one' do
    type('bg :tone, 100.hz.sine.at(0.5)')
    run
    expect { type('plot :tone') }.to output(/tone/).to_stdout
    expect(s.instance_variable_get(:@track_scope)).to be_nil
    MB::Sound::Plot::Plotter.sink = ->(f) { pane.show(f) }
    2.times { type('plot :tone') }
    expect(s.instance_variable_get(:@track_scope)).not_to be_nil
    run(3)
    expect(drawn).to match(/[⠁-⣿]/)
    pane.show(MB::Sound::Plot.chart { |c| c.line [1, 2, 3] })
    expect(s.instance_variable_get(:@track_scope)).to be_nil
  end

  it 'says what there is to plot for a name it has none for' do
    track
    type('track :pad, seq(C3).loop, L.inst.dawn_pad; bus(:echo) { |sig| sig.softclip }')
    {
      ':pad' => /:pad isn't playing \(bg :pad\)/, ':bas' => /nothing called :bas plays.*:"bass\/wavetable\/wave"/m, ':"pad/wave"' => /no curve or wave with points \(:pad has none\)/,
      ':"bass/amp_env/attack"' => /no curve or wave with points \(:bass has :"bass\/wavetable\/wave"\)/, ':echo' => /:echo is a bus/, ':bass, spectrum: true' => /takes no spectrum:/,
    }.each { |what, why| expect { type("plot #{what}") }.to raise_error(ArgumentError, why) }
  end
end
