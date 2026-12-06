require_relative '../../../../support/allocation_budget'
RSpec.describe(MB::Sound::Plot::Live, :aggregate_failures) do
  let(:plot) { MB::Sound::Plot }
  let(:looks) { MB::Sound::Plot::Text::LOOKS.keys }
  let(:modes) { %i[truecolor ansi256 ansi16 none] }

  # Charts of every mark kind, scale kind, and layout feature
  def corpus
    rng = Random.new(7)
    t = Numo::DFloat.new(800).seq / 48000
    saw = (t * 220 % 1.0) - 0.5
    sine = Numo::NMath.sin(t * 2 * Math::PI * 330) * 0.7
    noisy = sine + Numo::DFloat.cast(Array.new(800) { rng.rand(-0.1..0.1) })
    noisy[400] = Float::NAN
    [
      plot.waveform([saw, sine], range: -1.0..1.0),
      plot.waveform(noisy),
      plot.waveform(saw, fill: true, title: 'filled'),
      plot.spectrum(sine + saw * 0.01, range: -90..0, floor: -90),
      plot.spectrum([saw, sine]),
      plot.spectrogram(Numo::DFloat.cast(Array.new(9600) { |i| Math.sin(i * i * 1e-5) }), fft: 256, hop: 128),
      plot.envelope(Numo::DFloat.linspace(0, 1, 300) ** 2),
      plot.chart(title: 'marks') {
        x :linear, 0..10
        line [0, 3, 1, 4, 1, 5, 9, 2, 6, 5, 3], label: 'step', step: true
        points [5, 3, 5, 8, 9, 7, 9, 3, 2, 3, 8], label: 'pts'
        stems [1, -2, 3, -4, 5, -6, 7, -8, 9, -10, 1], label: 'stems'
        band [-3, -2, -1, 0, 1, 2, 1, 0, -1, -2, -3], [0, 1, 2, 3, 4, 5, 4, 3, 2, 1, 0], label: 'band'
        area [1, 2, 3, 2, 1, 2, 3, 2, 1, 2, 3], label: 'area', base: 0.0
        line [2] * 11, dash: [2, 2], label: 'dashed'
        rule y: -6, dash: [2, 2]
      },
      plot.chart(title: 'polar') {
        polar
        line Numo::DFloat.linspace(0, 1, 200), x: 0..1
      },
      plot.figure(title: 'two panels') {
        chart(title: 'a') { line [1, 2, 3] }
        chart(title: 'b') { x :frequency, 20..20000, notes: true; line [1, 2, 3, 2], x: [100, 1000, 5000, 15000] }
      },
    ]
  end

  it 'draws exactly what Plot::Text.render draws, with the C kernels and their Ruby mirrors' do
    charts = corpus
    # (every color mode for two looks, two for the rest: color codes are
    # the same for every look)
    [[60, 16], [37, 11]].each do |w, h|
      looks.each do |look|
        modes.each do |mode|
          next if look == :ascii && mode != :none
          next if !%i[scope blocks].include?(look) && !%i[truecolor none].include?(mode)

          native = charts.map { |c| MB::Sound::Kernels.set(fast_ui: :c); plot::Text.render(c, width: w, height: h, look: look, color: mode) }
          ruby = charts.map { |c| MB::Sound::Kernels.set(fast_ui: :ruby); plot::Text.render(c, width: w, height: h, look: look, color: mode) }
          charts.each_index do |i|
            expect(native[i]).to eq(ruby[i]), "chart #{i} #{w}x#{h} #{look} #{mode}"
          end

          [true, false].each do |nat|
            MB::Sound::Kernels.set(fast_ui: nat ? :c : :ruby)
            live = described_class.new(width: w, height: h, look: look, color: mode)
            # Each chart twice (the second reuses the layout), in order
            (charts + charts.reverse).each do |c|
              expect(live.redraw(c)).to eq(ruby[charts.index(c)].join("\n")), "live #{c.inspect} #{w}x#{h} #{look} #{mode} native=#{nat}"
            end
          end
        end
      end
    end
  end

  it 'reuses the layout while scales and titles stay the same' do
    live = described_class.new(width: 60, height: 16, look: :scope, color: :none)
    5.times { |k| live.redraw(plot.waveform(Numo::DFloat.new(800).rand(-1, 1) * 0.3 * k, range: -1.0..1.0)) }
    expect(live.layouts).to eq(1)

    # A fitted scale changes with the data: a new layout when its domain does
    live.redraw(plot.waveform(Numo::DFloat[0.1, -0.1, 0.1]))
    live.redraw(plot.waveform(Numo::DFloat[0.1, -0.1, 0.1]))
    expect(live.layouts).to eq(2)
    live.redraw(plot.waveform(Numo::DFloat[3, -3, 3]))
    expect(live.layouts).to eq(3)

    # A title's text alone (no legend on its row) redraws only the header
    # (ui-wave-perf-1: live previews put a moving cutoff in their titles)
    live.redraw(plot.waveform(Numo::DFloat[3, -3, 3], title: 'other'))
    expect(live.layouts).to eq(3)
    live.redraw(plot.waveform(Numo::DFloat[3, -3, 3], title: nil))
    expect(live.layouts).to eq(4)
    expect(live.inspect).to include('60x16', 'braille', '4 layouts')
  end

  it 'blits the same chart again without drawing it, and draws a new one' do
    live = described_class.new(width: 40, height: 10, look: :scope)
    a = plot.waveform(Numo::DFloat.linspace(-1, 1, 300), range: -1.0..1.0)
    b = plot.waveform(Numo::DFloat.linspace(1, -1, 300), range: -1.0..1.0)
    g = MB::Sound::Plot::Text::NativeCells.new(50, 12)
    live.draw(a, g, x: 2, y: 1)
    first = g.lines(:truecolor)
    frame = live.instance_variable_get(:@frame)
    expect(frame).not_to receive(:update)
    g.clear
    live.draw(a, g, x: 2, y: 1)
    expect(g.lines(:truecolor)).to eq(first)
    RSpec::Mocks.space.proxy_for(frame).reset
    live.draw(b, g, x: 2, y: 1)
    expect(g.lines(:truecolor)).not_to eq(first)
    live.redraw(a) # (another path draws into the frame: the next #draw of b draws it again)
    live.draw(b, g, x: 2, y: 1)
    expect(g.lines(:truecolor)).to eq(MB::Sound::Plot::Text::NativeCells.new(50, 12).tap { |h| h.blit(MB::Sound::Plot::Live.new(width: 40, height: 10, look: :scope).instance_variable_get(:@frame).tap { |f| f.update(b) }.cells, 2, 1) }.lines(:truecolor))
  end

  it 'draws what a new layout draws when only titles change' do
    t = Numo::DFloat.new(400).seq / 48000
    titles = ['lp4 ~2580 Hz reso 0.25', 'lp4 ~312 Hz reso 0.25', 'a much longer title than the pane is wide, cut at its edge', 'x']
    [[60, 16], [30, 5], [44, 4]].each do |w, h|
      %i[scope blocks ascii].each do |look|
        [true, false].each do |nat|
          MB::Sound::Kernels.set(fast_ui: nat ? :c : :ruby)
          live = described_class.new(width: w, height: h, look: look, color: :truecolor)
          (titles * 2).each_with_index do |title, k|
            chart = plot.chart(title: title) {
              x :frequency, 20.0..24000.0
              y :linear, -60..30, label: 'dB'
              line Numo::NMath.sin(t * 2 * Math::PI * (110 + k)) * 30, x: Numo::DFloat.logspace(Math.log10(20), Math.log10(24000), 400)
            }
            expect(live.redraw(chart)).to eq(plot::Text.render(chart, width: w, height: h, look: look, color: :truecolor).join("\n")), "#{w}x#{h} #{look} #{title.inspect} native=#{nat}"
          end
          expect(live.layouts).to eq(1)
        end
      end
    end
    fig = ->(a, b) { plot.figure { chart(title: a) { line [1, 2, 3] }; chart(title: b) { line [3, 2, 1] } } }
    live = described_class.new(width: 70, height: 12, look: :scope, color: :none)
    [%w[a b], %w[a c], %w[dd c]].each do |a, b|
      expect(live.redraw(fig.(a, b))).to eq(plot::Text.render(fig.(a, b), width: 70, height: 12, look: :scope, color: :none).join("\n"))
    end
    expect(live.layouts).to eq(1)
  end

  # Replays terminal bytes (cursor moves, SGR, synchronized output) onto a
  # screen of characters and returns its rows
  def replay(screen, bytes)
    s = bytes.dup.force_encoding('UTF-8')
    row = col = 0
    i = 0
    while i < s.length
      if s[i] == "\e"
        m = s[i..].match(/\A\e\[(\??)([\d;]*)([A-Za-z])/)
        raise "bad escape at #{i}: #{s[i, 10].inspect}" unless m

        if m[3] == 'H'
          r, c = m[2].split(';').map(&:to_i)
          row = r - 1
          col = c - 1
        end
        i += m[0].length
      else
        screen[row][col] = s[i]
        col += 1
        i += 1
      end
    end
    screen
  end

  it 'sends only changed cells that rebuild the screen exactly' do
    [true, false].each do |nat|
      MB::Sound::Kernels.set(fast_ui: nat ? :c : :ruby)
      look = :scope
      live = described_class.new(width: 50, height: 12, look: look, color: :truecolor)
      plain = described_class.new(width: 50, height: 12, look: look, color: :none)
      screen = Array.new(14) { ' ' * 60 }
      sizes = []
      8.times do |k|
        d = Numo::DFloat.new(800).seq.map { |j| Math.sin(j * 0.02 + k * 0.4) * 0.8 }
        chart = plot.waveform([d, d * 0.5], range: -1.0..1.0)
        bytes = live.frame(chart, row: 2, col: 3)
        sizes << bytes.bytesize
        expect(bytes).to start_with("\e[?2026h").and end_with("\e[?2026l")
        replay(screen, bytes)
        expected = plain.lines(chart)
        expect(screen[1, 12].map { |r| r[2, 50] }).to eq(expected), "frame #{k} native=#{nat}"
      end
      expect(sizes[1..].max).to be < sizes[0]

      # The same chart again: nothing to send but the frame markers
      d = Numo::DFloat.new(800).seq.map { |j| Math.sin(j * 0.02 + 7 * 0.4) * 0.8 }
      expect(live.frame(plot.waveform([d, d * 0.5], range: -1.0..1.0), row: 2, col: 3)).to eq("\e[?2026h\e[0m\e[?2026l")
      live.invalidate
      fresh = described_class.new(width: 50, height: 12, look: look, color: :truecolor)
      chart = plot.waveform([d, d * 0.5], range: -1.0..1.0)
      expect(live.frame(chart, row: 2, col: 3, sync: false)).to eq(fresh.frame(chart, row: 2, col: 3, sync: false))
      expect(live.frame(chart, row: 2, col: 3, full: true)).to eq(fresh.frame(chart, row: 2, col: 3, full: true))
    end
  end

  it 'writes frames to an IO' do
    [true, false].each do |nat|
      MB::Sound::Kernels.set(fast_ui: nat ? :c : :ruby)
      live = described_class.new(width: 30, height: 8, look: :blocks, color: :ansi256)
      other = described_class.new(width: 30, height: 8, look: :blocks, color: :ansi256)
      chart = plot.waveform(Numo::DFloat.new(100).seq.map { |j| Math.sin(j * 0.1) }, range: -1.0..1.0)
      r, w = IO.pipe
      n = live.write(w, chart, row: 4)
      w.close
      bytes = r.read
      r.close
      expect(n).to eq(bytes.bytesize)
      expect(bytes.force_encoding('UTF-8')).to eq(other.frame(chart, row: 4))
    end
  end

  # (the :plot_trace and :plot_copy kernels, FastUI.trace and FastUI.copy, against their mirrors)
  describe '#retrace (the live scope; ui-perf-2)' do
    def scope_case(w, h, look, mode)
      MB::Sound::Kernels.with(mode) do
        a = MB::Sound::UI::Panes::Scope.new(look: look)
        b = MB::Sound::UI::Panes::Scope.new(look: look)
        ga = MB::Sound::Kernels.cell_grid.new(w + 4, h + 2)
        gb = MB::Sound::Kernels.cell_grid.new(w + 4, h + 2)
        ca = MB::Sound::UI::Canvas.new(ga, 2, 1, w, h)
        cb = MB::Sound::UI::Canvas.new(gb, 2, 1, w, h)
        state = {}
        rng = Random.new(7)
        [800, 800, 801, 800].each do |n|
          4.times do |i|
            data = [Numo::SFloat.cast(Array.new(n) { rng.rand(-1.2..1.2) }), Numo::SFloat.cast(Array.new(n) { rng.rand(-1.0..1.0) })]
            data[0][5] = Float::NAN if i == 3
            snap = Struct.new(:scope, :sample_rate).new(data, 48000)
            a.draw(ca, snap, state) # (traced after its first frame of each length)
            b.draw(cb, snap, {}) # (the chart path every time)
            expect(ga.lines(:truecolor)).to eq(gb.lines(:truecolor)), "#{mode} #{w}x#{h} #{look} n=#{n} frame #{i}"
          end
        end
      end
    end

    it 'draws the scope\'s cells exactly as its chart does, with the C kernels and their mirrors' do
      [[80, 12], [140, 8], [30, 20]].each do |w, h|
        %i[scope quad spark ascii blocks].each do |look|
          %i[c ruby].each { |mode| scope_case(w, h, look, mode) }
        end
      end
    end

    it 'allocates nothing in a steady scope frame' do
      AllocationBudget.c_kernels_only
      pane = MB::Sound::UI::Panes::Scope.new
      g = MB::Sound::Kernels.cell_grid.new(80, 12)
      c = MB::Sound::UI::Canvas.new(g, 0, 0, 80, 12)
      data = [Numo::SFloat.new(800).rand(-1, 1), Numo::SFloat.new(800).rand(-1, 1)]
      snap = Struct.new(:scope, :sample_rate).new(data, 48000)
      state = {}
      3.times { pane.draw(c, snap, state) }
      a = GC.stat(:total_allocated_objects)
      i = 0
      while i < 100
        pane.draw(c, snap, state)
        i += 1
      end
      expect(GC.stat(:total_allocated_objects) - a).to be <= 3
    end
  end
end
