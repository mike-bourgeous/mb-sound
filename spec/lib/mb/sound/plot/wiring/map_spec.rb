# The wiring map: boxes that are scopes, fitted to a size.
RSpec.describe(MB::Sound::Plot::Wiring::Map) do
  bass = MB::Sound::Plot.wiring(MB::Sound::L.inst.house_bass.(MB::Sound.seq(MB::Sound::A1).n1))
  layout = MB::Sound::Plot::Wiring::Layout

  def text(drawing, **opts) = drawing.lines(color: :none, **opts)

  it 'fits the size it is given, every box with its title and settings' do
    [[236, 63], [120, 40], [100, 33]].each do |w, h|
      d = described_class.draw(bass, w, h)
      expect(d.width).to be <= w
      expect(d.height).to be <= h
      expect(d.places.length).to eq(8)
      all = text(d).join("\n")
      ['saw', 'lp4', 'softclip', 'cutoff', '200…', '-3.1 dB', '55 ♪', 'out', '-0.6 dB', 'note'].each { |s| expect(all).to include(s) }
      expect(all).to match(/[⠁-⣿]/)
    end
  end

  it 'uses the largest faces that fit' do
    [bass, bass.near(3)].product([[120, 40], [150, 63], [236, 30]]).each do |snap, (w, h)|
      m = layout.fit(snap, w, h)
      b = m.boxes[-1]
      face = [m.boxes.map(&:fw).max, m.boxes.map(&:fh).max]
      wider = layout.probe(snap, face[0] + 1, face[1])
      taller = layout.probe(snap, face[0], face[1] + 1)
      expect(wider.width > w || face[0] == layout::MOST[0]).to eq(true), "#{w}x#{h}: #{face} could be wider (#{b.title})"
      expect(taller.height > h || taller.width > w || face[1] == [layout::MOST[1], face[0] / 2].min).to eq(true), "#{w}x#{h}: #{face} could be taller"
    end
  end

  it 'measures a handful of layouts to find the size' do
    count = 0
    allow(layout).to receive(:new).and_wrap_original { |m, *a, **o| count += 1; m.call(*a, **o) }
    layout.fit(bass, 236, 63)
    expect(count).to be <= 12
  end

  it 'gives nil for a size too small, and any height without one' do
    expect(described_class.draw(bass, 60, 40)).to eq(nil)
    expect(described_class.draw(bass, 120, 10)).to eq(nil)
    expect(described_class.draw(bass, 120, nil).height).to be > 10
  end

  it 'leaves out modulators, then sums and products, where the whole is too big' do
    [[bass.parts.length, 120], [6, 80], [4, 60]].each do |count, w|
      d = described_class.draw(bass, w, 40, less: true)
      expect(d).not_to be_nil, "#{w} columns"
      expect(d.places.compact.length).to eq(count), "#{w} columns: #{d.title}"
      expect(d.width).to be <= w
    end
    d = described_class.draw(bass, 80, 40, less: true)
    out = text(d).join("\n")
    expect(out).to include('6 of 8 boxes, without modulators', '200…911').and satisfy { |t| !t.include?('env') }
    expect(d.places[bass.index(:env)]).to be_nil
  end

  it 'counts a gesture that never crosses zero as a modulator, however fast' do
    gate = (30.hz.sine * 2).clip(0, 1)
    snap = MB::Sound::Plot.wiring(110.hz.saw.softclip(0.5, 1) * gate)
    expect(snap.parts.map(&:one_sided?).count(true)).to eq(1)
    least = MB::Sound::Plot::Wiring::Layout.least(snap)
    small = described_class.draw(snap, least[0] - 1, 40, less: true)
    expect(text(small).join("\n")).to include('without modulators and mixing', 'softclip').and satisfy { |t| !t.match?(/clip 0/) }
  end

  it 'spills a wave over full scale out of its box, with its level in the title' do
    loud = MB::Sound::Plot.wiring(110.hz.sine.at(10**(8.2 / 20)))
    d = described_class.draw(loud, 60, 20)
    expect(text(d)[0]).to include('+8.2 dB').and match(/[⠁-⣿]/)
    inks = MB::Term::Cells.new(d.width, d.height)
    d.draw(inks, x: 0, y: 0)
    red = MB::Term::Cells.pack(MB::Sound::Plot::Wiring::Canvas::INKS[:hot][0])
    expect(inks.instance_variable_get(:@fg)).to include(red)

    quiet = described_class.draw(MB::Sound::Plot.wiring(110.hz.sine.at(0.9)), 60, 20)
    expect(text(quiet)[0]).to include('±1').and satisfy { |t| !t.match?(/[⠁-⣿]/) }
  end

  it 'draws in ASCII, in every theme, and into a native grid alike' do
    d = described_class.draw(bass, 120, 40)
    expect(text(d, glyphs: :ascii).join).to be_ascii_only
    grids = [MB::Term::Cells, MB::Sound::Kernels.cell_grid].map { |c| c.new(d.width, d.height).tap { |g| d.draw(g, x: 0, y: 0) } }
    expect(grids[1].lines(:truecolor)).to eq(grids[0].lines(:truecolor))
    before = MB::Term::Themes.current.name
    begin
      MB::Term::Themes.names.each { |n| MB::Term::Themes.use(n); expect { d.lines(color: :truecolor) }.not_to raise_error }
    ensure
      MB::Term::Themes.use(before)
    end
  end

  it 'can be kept by any thread' do
    expect(Ractor.shareable?(described_class.draw(bass, 120, 40))).to eq(true)
  end
end
