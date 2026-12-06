# Drum maps (drum-grid-1): drum names to a kit's notes, both ways, GM
# built in, other kits from map files read as plain values (synthetic maps
# in a temp folder; never a user's folder).
RSpec.describe(MB::Sound::Sequence::DrumMap) do
  let(:s) { MB::Sound }
  let(:dm) { described_class }

  # A kit with GM's layout an octave up, with variants (a made-up map)
  let(:studio_text) {
    <<~RUBY
      # A test kit
      {
        title: 'Studio',
        notes: 'made up for specs',
        drums: { kick: [48, 36, 37], snare: [50, 52], closed_hat: 54, open_hat: 58, crash: 61, ride: 63 },
        labels: { 36 => 'kick, tight', 37 => 'kick, long' },
      }
    RUBY
  }

  def map_dir(files)
    dir = File.dirname(tmp_path('maps/x'))
    FileUtils.mkdir_p(dir)
    files.each { |name, text| File.write(File.join(dir, "#{name}.rb"), text) }
    dm.only = [dir]
    dir
  end

  describe 'General MIDI' do
    it 'names each GM note by its first GM_DRUMS name, as midi_kit names rows' do
      gm = dm.gm
      expect(gm.gm?).to eq(true)
      expect(dm.of(nil)).to equal(gm)
      expect(dm[:gm]).to equal(gm)
      expect(dm[:general_midi]).to equal(gm)
      MB::Sound::Sequence::Grid::GM_DRUMS.each_value do |n|
        expect(gm.name_of(n)).to eq(MB::Sound::MIDI::Import.drum_name(n))
      end
      expect(gm.name_of(35)).to be_nil
    end

    it 'plays every grid row name its GM note, aliases and extended roles too' do
      gm = dm.gm
      (MB::Sound::Sequence::Grid::GM_DRUMS.keys + MB::Sound::Sequence::Grid::ROW_ALIASES.keys).each do |name|
        expect(gm.note(name)).to eq(MB::Sound::Sequence::Grid.row_value(name)), name.inspect
      end
      beat = { kick: 'x...', hat: 'x.x.', half_open_hat: '...x', 61 => '..x.' }
      expect(s.grid(16, map: :gm, **beat).to_clip.events).to eq(s.grid(16, **beat).to_clip.events)
      expect { s.grid(16, kik: 'x', map: :gm) }.to raise_error(ArgumentError, /Unknown grid row :kik.*Did you mean\?  :kick/m)
    end
  end

  describe 'map files' do
    it 'loads a map by name from a drum map folder, with variants, labels, and GM names' do
      map_dir(studio: studio_text)
      m = dm[:studio]
      expect(m.name).to eq(:studio)
      expect(m.title).to eq('Studio')
      expect(m.notes).to eq('made up for specs')
      expect(m.entries.first(4)).to eq([[:kick, 48], [:kick2, 36], [:kick3, 37], [:snare, 50]])
      expect([m.note(:kick), m.note(:kick3), m.note(:snare2)]).to eq([48, 37, 52])
      expect([m.note(:hat), m.note(:hh), m.note(:bd), m.note(:closed_hat)]).to eq([54, 54, 48, 54])
      expect(m.note(:clap)).to be_nil
      expect([m.name_of(36), m.name_of(52), m.name_of(40)]).to eq([:kick2, :snare2, nil])
      expect(m.label(36)).to eq('kick, tight')
      expect(dm.names).to eq([:gm, :studio])
    end

    it 'finds folders in $MB_SOUND_DRUM_MAPS' do
      dir = map_dir(studio: studio_text)
      dm.only = nil
      ENV['MB_SOUND_DRUM_MAPS'] = [tmp_path('missing'), dir].join(File::PATH_SEPARATOR)
      expect(dm.dirs.first).to eq(dir)
      expect(dm[:studio].note(:kick)).to eq(48)
    ensure
      dm.only = []
    end

    it 'writes a map file that reads back to an equal map' do
      map_dir(studio: studio_text)
      m = dm[:studio]
      again = dm.parse(m.file_text, name: 'studio')
      expect(again).to eq(m)
      expect(again.entries).to eq(m.entries)
    end

    it 'reads a file again when it changes' do
      dir = map_dir(studio: studio_text)
      expect(dm[:studio].note(:kick)).to eq(48)
      File.write(File.join(dir, 'studio.rb'), "{ drums: { kick: 35, snare: 38 } }\n")
      expect(dm[:studio].note(:kick)).to eq(35)
    end

    it 'never runs the file: anything but plain values is refused' do
      map_dir(bad: "{ drums: { kick: system('true') } }\n", two: "x = 1\n{ drums: { kick: 36 } }\n")
      expect { dm[:bad] }.to raise_error(ArgumentError, /bad.rb holds plain values only/)
      expect { dm[:two] }.to raise_error(ArgumentError, /holds one Hash \(got 2 statements\)/)
    end

    it 'raises with what is there for bad names, keys, notes, and doubled variant names' do
      map_dir(studio: studio_text, keys: "{ drum: { kick: 36 } }\n", notes: "{ drums: { kick: 128 } }\n",
              twice: "{ drums: { kick: [36, 35], kick2: 40 } }\n")
      expect { dm[:stdio] }.to raise_error(ArgumentError, /No drum map :stdio .*maps: :gm, .*:studio.*Did you mean\?  :studio/m)
      expect { dm['some/where.rb'] }.to raise_error(ArgumentError, /DrumMap\.load\("some\/where\.rb"\)/)
      expect { dm['Studio Kit'] }.to raise_error(ArgumentError, /lower-case words/)
      expect { dm[:keys] }.to raise_error(ArgumentError, /unknown key :drum .*Did you mean\?  :drums/m)
      expect { dm[:notes] }.to raise_error(ArgumentError, /MIDI notes 0\.\.127 \(got 128\)/)
      expect { dm[:twice] }.to raise_error(ArgumentError, /names :kick2 twice/)
      expect { dm[3] }.to raise_error(ArgumentError, /A drum map is a name/)
    end

    it 'loads a file from a path' do
      path = tmp_path('elsewhere.rb')
      File.write(path, studio_text)
      m = dm.load(path)
      expect(m.name).to eq(:elsewhere)
      expect(m.path).to eq(path)
      expect(dm.of(m)).to equal(m)
    end
  end

  describe 'grids on a drum map' do
    it 'plays rows named by the map on its notes, printing and loading the map by name' do
      map_dir(studio: studio_text)
      beat = s.grid(16, kick: 'x...', kick2: '..x.', hat: 'x.x.', map: :studio)
      expect(beat.rows.transform_values { |c| c.events.map(&:value).uniq }).to eq(kick: [48], kick2: [36], hat: [54])
      expect(beat.to_ruby).to eq('grid(16, kick: "x...", kick2: "..x.", hat: "x.x.", map: :studio)')
      loaded = s::GraphIO.load("graph #{s::GraphIO::FORMAT}\ntr808(#{beat.loop.to_ruby})\n")
      expect(loaded.to_ruby).to include('map: :studio')

      expect(s.grid(16, kick: 'x', map: dm[:studio]).to_ruby).to eq('grid(16, kick: "x", map: :studio)')
      expect { s.grid(16, clap: 'x', map: :studio) }.to raise_error(ArgumentError, /:studio has no drum :clap \(kick, kick2,/)
    end

    it 'remaps a GM kit by row name and a clip by note' do
      map_dir(studio: studio_text)
      beat = s.grid(16, kick: 'x...', snare: '..x.', hat: 'xxxx', 49 => '...x').loop
      got = beat.remap(:studio)
      expect(got.rows.transform_values { |c| c.events.map(&:value).uniq }).to eq(kick: [48], snare: [50], hat: [54], 49 => [49])
      expect(got.rows.values.all?(&:looping?)).to eq(true)
      expect(got.to_ruby).to end_with('.loop.remap(:studio)')
      expect { s.grid(16, clap: 'x').remap(:studio) }.to raise_error(ArgumentError, /has no drum :clap/)

      clip = s.grid(16, kick: 'x...', snare: '..x.', clap: '.x..').to_clip
      moved = nil
      expect { moved = clip.remap(:studio) }.to output(/remap: note 39 \(clap\) stays as played/).to_stderr
      expect(moved.events.map(&:value)).to eq([48, 39, 50])
      expect(moved.source).to equal(clip)
      back = nil
      expect { back = s.grid(16, kick: 'x...', snare2: '.x..', map: :studio).to_clip.remap(:gm, from: :studio) }
        .to output(/note 52 \(snare2\) stays as played/).to_stderr
      expect(back.events.map(&:value)).to eq([36, 52])
    end
  end
end
