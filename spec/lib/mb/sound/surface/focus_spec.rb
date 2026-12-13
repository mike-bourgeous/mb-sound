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

  it 'keeps a page encoder\'s ring, the set\'s rings, and when rings change, reading back what it prints' do
    text = <<~RUBY
      focus :mine do
        page :drums do
          encoder 1, :"kick/pan", ring: :pan
          encoder 2, :"kick/decay"
        end
      end

      ring_styles :pages

      rings kick: { decay: :level }, "dub/fx": { width: :width }
    RUBY
    m = described_class.read(text)
    expect(m.focuses.first.pages.first.rings).to eq(1 => :pan)
    expect(m.rings).to eq(kick: { decay: :level }, 'dub/fx': { width: :width })
    expect(m.ring_styles).to eq(:pages)
    expect(described_class.to_ruby(m.focuses, rings: m.rings, ring_styles: m.ring_styles)).to eq(text)
    expect(described_class.read("focus :x do\nend\n").ring_styles).to be_nil
    expect(described_class.to_ruby(m.focuses, rings: {}, ring_styles: :design)).not_to include('rings', 'ring_styles')

    expect { described_class.read('rings kick: { decay: :bar }') }.to raise_error(StandardError, /ring kinds are .* \(got :bar; did you mean :level\?\)/)
    expect { described_class.read("focus :x do\n page :p do\n encoder 1, :a, ring: '2d'\n end\nend") }.to raise_error(StandardError, /did you mean :generic/)
    expect { described_class.read('ring_styles :always') }.to raise_error(StandardError, /ring_styles are :design/)
    expect { described_class.read('rings kick: :pan') }.to raise_error(StandardError, /rings for :kick are \{ param => kind \}/)
  end
end
