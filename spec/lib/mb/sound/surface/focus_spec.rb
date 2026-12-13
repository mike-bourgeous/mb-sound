RSpec.describe(MB::Sound::Surface::Mappings) do
  it 'builds focuses from the DSL and prints them as Ruby that reads back as data' do
    f = described_class.build do
      focus :organ, ui: :sound do
        page :drawbars, eight: true do
          fader 1, :"organ/16"
          fader 8, :"organ/1"
          encoder 1, :"organ/drive"
          push 2, :revert
        end
        section :filter, wide: true
        key :lower1, :prev
        key :lower2, :next, shift: true
        hold :lower7, :save, seconds: 1
      end
    end
    expect(f.length).to eq(1)
    text = described_class.to_ruby(f)
    expect(text).to eq(<<~RUBY)
      focus :organ, ui: :sound do
        page :drawbars, eight: true do
          fader 1, :"organ/16"
          fader 8, :"organ/1"
          encoder 1, :"organ/drive"
          push 2, :revert
        end
        section :filter, wide: true
        key :lower1, :prev
        key :lower2, :next, shift: true
        hold :lower7, :save, seconds: 1
      end
    RUBY
    expect(described_class.parse(text)).to eq(f)
    expect(f.first.pages.first.eight).to eq(true)
  end

  it 'has the decided DESIGN focus by default, and refuses what a mapping cannot hold' do
    d = described_class.defaults.first
    expect(d.name).to eq(:design)
    expect(d.pages.map(&:section)).to eq(%i[source filter amp mod fx])
    expect(d.keys.values_at(:upper1, :lower1, :lower3, :lower6)).to eq(%i[revert prev compare ab])
    expect(d.holds[:lower7]).to eq([1, :save])
    expect(d.shift_holds[:lower7]).to eq([1, :save_over])
    expect(described_class.parse(described_class.to_ruby(described_class.defaults))).to eq(described_class.defaults)
    expect { described_class.parse("focus :x do\n  system 'ls'\nend\n") }.to raise_error(MB::Term::DataFile::LoadError, /system/)
    expect { described_class.parse("File.delete('x')\n") }.to raise_error(MB::Term::DataFile::LoadError)
    expect { described_class.build { focus(:x) { page(:p) { fader 9, :a } } } }.to raise_error(ArgumentError, /1..8/)
  end
end
