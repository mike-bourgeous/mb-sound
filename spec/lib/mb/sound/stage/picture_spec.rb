RSpec.describe MB::Sound::Stage do
  let(:letters) { MB::Sound::Stage::Letters }

  describe described_class::Picture do
    it 'writes letters where they are asked for, at any size' do
      pic = described_class.new(24, 6)
      pic.write('I', 10, 2, 12, 20, color: [255, 255, 255])
      rows = pic.light.max(axis: 2)
      expect(rows[true, 0..7].max).to eq(0)
      expect(rows[true, 24..].max).to eq(0)
      expect(rows[2..21, 10..21].max).to be > 0.9
    end

    it 'lets a block move each letter, and leaves out what falls outside' do
      still = described_class.new(24, 6).write('ii', 4, 2, 12, 20)
      moved = described_class.new(24, 6).write('ii', 4, 2, 12, 20) { |i| [i * 100, 0] }
      expect(moved.light[true, 0..15, true]).to eq(still.light[true, 0..15, true])
      expect(moved.light[true, 16.., true].max).to eq(0)
    end

    it 'gives the same cells in a native grid and its Ruby mirror' do
      pic = described_class.new(30, 5).write('Ab', 3, 1, 11, 18, color: :key)
      native, mirror = [MB::Sound::Plot::Text::NativeCells, MB::Term::Cells].map { |k| pic.draw(k.new(30, 5)).lines(:truecolor) }
      expect(native).to eq(mirror)
    end
  end

  describe described_class::Letters do
    it 'fits a title to the picture, by its longest line and by its height' do
      w, h = letters.fit('Sample title', 400, 224)
      expect(w * 12).to be_within(0.01).of(400 * 0.86)
      expect(h / w).to eq(letters::SHAPE)
      expect(letters.fit("a\nb\nc", 400, 90)[1] * 3).to be_within(0.01).of(45)
    end

    it 'breaks a long line of Ruby before a method so that its letters grow, and says where each row came from' do
      line = 'bg :a, C2.saw.lp4(2.hz.lfo.at(100..1500)).at(-12.db)'
      rows, (w,) = letters.lay(line, 400, 224)
      expect(rows.length).to be > 1
      expect(rows.map { |at, text, _| [at, text] }).to eq(rows.map { |at, text, _| [at, line[at, text.length]] })
      expect(rows.map { |_, text, _| text }.join).to eq(line)
      expect(rows.map { |_, text, i| (text.rstrip.length + i) * w }.max).to be <= 400
      expect(w).to be > 1.5 * 400 * 0.94 / line.length
      expect(rows.map { |_, text, _| text }.join("\n")).not_to match(/\.\n/)
    end

    it 'lays out an empty line, one word, and one longer than any row' do
      ['', 'stop', 'x' * 300].each { |t| expect(letters.lay(t, 160, 40)[0].map { |r| r[1] }.join).to eq(t) }
    end

    it 'colors notes, numbers, names, and methods' do
      roles = letters.ruby_roles('bg :a, C2.saw(100..1500) # hi')
      expect(roles.each_with_index.chunk_while { |a, b| a[0] == b[0] }.map { |c| c[0][0] }).to eq(
        %i[text title dim text key dim name dim key dim key dim text dim]
      )
    end
  end

  describe described_class::Wave do
    let(:wave) { described_class.new }
    let(:saw) { ->(from, level) { [Numo::SFloat[*Array.new(4096) { |i| (((i + from) / 734.0) % 1 * 2 - 1) * level }]] } }

    it 'holds a steady note still, whenever it is looked at' do
      a, b = [0, 500].map { |from| described_class.new.of(saw.(from, 0.9)) }
      expect(a.length).to eq(2048)
      expect((a - b).abs.sort[-20]).to be < 0.01 # (all but the few samples beside its three edges)
    end

    it 'magnifies a quiet sound by doublings, and only as far as it fits' do
      expect(wave.of(saw.(0, 0.09)).abs.max).to be_within(0.02).of(0.72)
      wave.of(saw.(0, 0.12))
      expect(wave.zoom).to eq(8)
      wave.of(saw.(0, 0.9))
      expect(wave.zoom).to eq(1)
    end

    it 'draws silence, nothing, and broken samples as a flat line' do
      [nil, [], [Numo::SFloat.zeros(1024)], [Numo::SFloat.new(1024).fill(Float::NAN)]].each { |d| expect(wave.of(d).abs.max).to eq(0) }
    end
  end
end
