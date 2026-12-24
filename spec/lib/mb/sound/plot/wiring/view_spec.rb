# `draw(waves: true)`: the map, one box with its neighbors, and one box large.
RSpec.describe(MB::Sound::Plot::Wiring::View) do
  bass = MB::Sound::L.inst.house_bass.(MB::Sound.seq(MB::Sound::A1).n1).draw(waves: true)
  size = { width: 120, height: 40 }

  def text(view, **opts) = view.lines(color: :none, **{ width: 80, height: 30 }, **opts).join("\n")

  after { MB::Sound.rewind }

  it 'prints itself as Pry does' do
    out = +''
    PP.pp(bass, out)
    expect(out).to include('softclip')
  end

  it 'leaves out modulators in a narrow terminal, and shows the last box and its neighbors in a narrower one' do
    expect(text(bass, width: 60)).to include('4 of 8 boxes', 'saw', 'lp4', 'sine', 'softclip').and satisfy { |t| !t.include?('env') }
    out = text(bass, width: 42)
    expect(out).to include('the last of 8 boxes', 'softclip', 'times').and satisfy { |t| !t.include?('lp4') }
    expect(out.lines.map { |l| l.chomp.length }.max).to be <= 42
  end

  it 'shows a box with what feeds it and what it feeds, and steps along the cables' do
    near = bass.near(:lp4)
    expect(text(near)).to include('saw', 'env', 'lp4', 'sum')
    expect(text(near)).not_to include('softclip')
    title = ->(v) { v.snapshot.parts[v.picked].title }
    expect(title.(near.right)).to eq('sum')
    expect(title.(near.left)).to eq('saw')
    expect(title.(near.left.left)).to eq('saw')
    expect(title.(near.right.right.right.right)).to eq('softclip')
    expect(title.(bass.left)).to eq('times')
  end

  it 'moves up and down among boxes one above the other' do
    d = bass.drawing(**size)
    parts = bass.snapshot.parts
    saw = bass.snapshot.index(:saw)
    env = described_class.neighbor(bass.snapshot, saw, :down, d.places)
    expect(parts[env].name).to eq('env')
    expect(described_class.neighbor(bass.snapshot, env, :up, d.places)).to eq(saw)
    expect(described_class.neighbor(bass.snapshot, saw, :up, d.places)).to eq(saw)
  end

  describe '#lens' do
    it 'draws a shaper as a curve between its input and output' do
      out = text(110.hz.sine.at(4).softclip(0.25, 1).draw(waves: true).lens)
      expect(out).to include('softclip  in ±4', 'out ±0.875', 'over ±1 84% of the time', 'in (time runs down)')
    end

    it 'draws FM as pitch, wave, and partials' do
      out = text(110.hz.fm(220.hz.sine.at(500)).draw(waves: true).lens)
      expect(out).to include('pitch -390 to 610 Hz', 'wave ±1', 'partials')
      # partials at the odd multiples of 110 Hz only (a carrier of 110 with
      # sidebands 220 apart): a bar, then a gap
      expect(out.lines.last.strip).to match(/\A[▁-█]+(?: {5,}[▁-█]+){4,}\z/)
    end

    it "draws a filter's response over the partials in and out" do
      out = text(110.hz.saw.lp4(MB::Sound.adsr(0.005, 0.25, 0.2, 0.2) * 3500 + 150).draw(waves: true).lens(:lp4))
      expect(out).to match(/cutoff .* Hz \(150 Hz to 3.65 kHz\)/).and include('partials: in dim, out bright')
    end

    it 'draws anything else as a large scope with its settings' do
      expect(text(bass.lens(:env))).to include('the whole note')
      expect(text(bass.lens(:saw))).to include('54.5 ms', 'the whole note', '55 ♪')
    end

    it 'keeps to its size' do
      bass.snapshot.parts.each_index do |i|
        [[30, 12], [60, 20], [100, 32]].each { |w, h| expect(bass.lens(i).drawing(width: w, height: h).size).to eq([w, h]) }
      end
    end
  end

  it 'draws strips one above the other on one time axis, cables in the gutter' do
    d = bass.strips.drawing(width: 60)
    out = d.lines(color: :none)
    expect(d.width).to eq(60)
    expect(out.join("\n")).to include('▸lp4  cutoff 200…911', 'saw  frequency 55 ♪', '▸sum  in -3.1 dB', 'softclip', '±0.5')
    # every module once, each starting at the same column and none over another
    expect(d.places.length).to eq(8)
    expect(d.places.map(&:first).uniq.length).to eq(1)
    d.places.each_cons(2) { |a, b| expect(b[1]).to eq(a[1] + a[3]) }
    # a cable's arrow points at every module something feeds
    fed = bass.snapshot.cables.map(&:to).uniq
    expect(out.each_index.select { |r| out[r].include?('▸') }).to eq(fed.map { |i| d.places[i][1] }.sort)

    loop_ = 110.hz.saw.at(0.3).feedback { |fb, i| i + fb.delay(0.05) * 0.5 }.draw(waves: true).strips.lines(color: :none, width: 60)
    expect(loop_.join).to include('╔', '║', '╚')
  end

  it 'draws without waves what it cannot copy, saying why' do
    out = 110.hz.saw.proc { |b| puts b; b }.draw(waves: true).lines(color: :none).join("\n")
    expect(out).to include('proc', '(no waves: ')
  end

  it 'draws without waves a graph that fails as its copy plays' do
    allow_any_instance_of(MB::Sound::Plot::Wiring::Reader).to receive(:record).and_raise(NoMethodError, 'undefined method foo')
    expect(110.hz.saw.draw(waves: true).lines(color: :none).join).to include('(no waves: NoMethodError: undefined method foo)')
  end

  it 'never runs a Ruby block of the graph' do
    count = 0
    110.hz.saw.proc { |b| count += 1; b }.draw(waves: true)
    expect(count).to eq(0)
  end

  it 'saves as text, ANSI, and a page' do
    %w[txt ans html].each do |ext|
      path = tmp_path("wiring.#{ext}")
      expect(bass.save(path, **size)).to eq(path)
      expect(File.read(path)).to include('softclip')
    end
  end
end
