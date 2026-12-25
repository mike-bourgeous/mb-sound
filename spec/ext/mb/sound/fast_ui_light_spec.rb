RSpec.describe MB::Sound::Stage::LightRuby do
  let(:c) { MB::Sound::FastUI::Light }
  let(:ruby) { described_class }
  let(:random) { Random.new(412) }

  # Light with solid parts, soft edges, lone dots, and values outside 0..1.
  def light(columns, rows)
    r = random
    a = Array.new(rows * 4) { |y|
      Array.new(columns * 2) { |x|
        case (x / 7 + y / 9) % 5
        when 0 then [0.0, 0.0, 0.0]
        when 1 then [0.4, 0.8, 1.0]
        when 2 then r.rand < 0.1 ? [r.rand, r.rand, r.rand] : [0.0, 0.0, 0.0]
        when 3 then [r.rand * 0.05, 0.0, 0.02]
        else [r.rand * 1.4 - 0.2, x / (columns * 2.0), y / (rows * 4.0)]
        end
      }
    }
    Numo::SFloat[*a]
  end

  # (a picture small enough to hold Ruby's lock, and one that lets go of it)
  [[17, 9], [90, 26]].each do |columns, rows|
    context "at #{columns}x#{rows}" do
      let(:pic) { light(columns, rows) }

      it 'gives the same cells in C and Ruby, clipped at every edge' do
        [[0, 0], [-3, -2], [5, 4]].each do |x, y|
          native = MB::Sound::Plot::Text::NativeCells.new(columns, rows)
          mirror = MB::Term::Cells.new(columns, rows)
          [native, mirror].each { |g| g.text(0, 0, 'under', fg: [9, 9, 9]) }
          c.cells(native, pic, x, y, 0x0e1016, 6)
          ruby.cells(mirror, pic, x, y, 0x0e1016, 6)
          expect(native.lines(:truecolor)).to eq(mirror.lines(:truecolor))
        end
      end

      it 'gives the same stamp, trace, fuzz, dust, and brighter of two' do
        pairs = {
          stamp: ->(m) {
            out = pic.dup
            cover = Numo::SFloat[[0, 0.5, 1], [1, 0.25, 0]]
            [[2.25, 3.5], [-1.5, -0.75], [columns * 2 - 1.5, rows * 4 - 1.25], [1e9, 0], [Float::NAN, 1]].each { |x, y| m.stamp(out, cover, x, y, [1.0, 0.5, 0.75]) }
            out
          },
          trace: ->(m) {
            out = pic.new_zeros
            data = Numo::SFloat[*Array.new(300) { |i| i == 40 ? Float::NAN : Math.sin(i / 9.0) * 1.2 }]
            m.trace(out, data, -2, 1, columns * 2, rows * 4 - 3, -1.0, 1.0, 5.5, [0.25, 1.0, 0.5])
            m.trace(out, data[0...5].dup, 3, 0, columns, rows * 4, -1.0, 1.0, 1, [1.0, 0.0, 0.0])
            out
          },
          fuzz: ->(m) { pic.new_zeros.tap { |out| m.fuzz(out, pic, 0.8, 9.5, 7, -13, [1.0, 0.5, 0.25]) } },
          crumble: ->(m) { pic.new_zeros.tap { |out| m.crumble(out, pic, 0.6, 2**40 + 5) } },
          over: ->(m) { pic.new_zeros.tap { |out| m.over(out, pic, pic.reverse(1).dup, [0.9, 0, 0.1, 0.2, 0.6, 0, 0.35, 0, 0.85]) } },
        }
        pairs.each { |name, f| expect(f.(c).to_a).to eq(f.(ruby).to_a), "#{name} differs" }
      end
    end
  end

  it 'draws solid light as blocks, lone dots as Braille, and dark as the terminal\'s own' do
    pic = MB::Sound::Stage::Picture.new(4, 1)
    pic.light[true, 0..1, true] = 1.0
    pic.light[0..1, 2..3, true] = 1.0
    pic.light[2, 5, true] = 1.0
    expect(pic.lines(:none)).to eq(['█▀⠠ '])
  end

  it 'refuses light it could not work on' do
    ok = Numo::SFloat.zeros(8, 8, 3)
    grid = MB::Sound::Plot::Text::NativeCells.new(4, 2)
    [c, ruby].each do |m|
      expect { m.cells(grid, Numo::DFloat.zeros(8, 8, 3), 0, 0, 0, 1) }.to raise_error(ArgumentError, /SFloat/)
      expect { m.cells(grid, Numo::SFloat.zeros(7, 8, 3), 0, 0, 0, 1) }.to raise_error(ArgumentError, /whole number of cells/)
      expect { m.cells(grid, ok[true, 0..3, true], 0, 0, 0, 1) }.to raise_error(ArgumentError, /contiguous/)
      expect { m.cells(grid, ok, 0, 0, 0, 0) }.to raise_error(ArgumentError, /step/)
      expect { m.fuzz(ok, ok, 1, 5, 0, 0, [1, 1, 1]) }.to raise_error(ArgumentError, /its own/)
      expect { m.fuzz(ok.dup, ok, 1, 0, 0, 0, [1, 1, 1]) }.to raise_error(ArgumentError, /reach/)
      expect { m.over(ok, ok, Numo::SFloat.zeros(4, 8, 3), [1] * 9) }.to raise_error(ArgumentError, /sizes/)
      expect { m.crumble(ok.dup.freeze, ok, 1, 0) }.to raise_error(FrozenError)
      expect { m.trace(ok, Numo::SFloat[1], 0, 0, 4, 4, -1, 1, 0, [1, 1, 1]) }.to raise_error(ArgumentError, /pen/)
      expect(m.stamp(ok, Numo::SFloat.zeros(0, 0), 0, 0, [1, 1, 1])).to be_nil
    end
  end
end
