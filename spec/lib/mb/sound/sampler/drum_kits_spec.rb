require 'spec_helper'
require_relative '../../../../support/sf2_writer'

# SoundFont kits by name and role (drum-gen-1): the font search path,
# drum maps on SoundFont kits, and kit(:acoustic).  Synthetic fonts only;
# the system folders are stubbed out so installed fonts never play here.
RSpec.describe 'SoundFont kits by name and role', :aggregate_failures do
  let(:font_path) { MB::Sound::Sampler::FontPath }
  let(:dir) { File.dirname(tmp_path('fonts/x')) }

  before do
    FileUtils.mkdir_p(dir)
    font_path.only = [dir]
  end

  after do
    MB::Sound::Drums::InstalledKits.reset_notices
  end

  it 'searches $MB_SOUND_SOUNDFONTS, then the system folders, existing ones only; specs search none of them' do
    font_path.only = nil
    stub_const('MB::Sound::Sampler::FontPath::DIRS', [File.join(dir, 'missing'), dir].freeze)
    other = File.dirname(tmp_path('more/x'))
    FileUtils.mkdir_p(other)
    env = ENV['MB_SOUND_SOUNDFONTS']
    begin
      ENV['MB_SOUND_SOUNDFONTS'] = [other, dir].join(File::PATH_SEPARATOR)
      expect(font_path.dirs).to eq([other, dir])
    ensure
      ENV['MB_SOUND_SOUNDFONTS'] = env
    end
    expect(font_path::DIRS).to include(File.join(dir, 'missing'))
    expect(MB::Sound::Sampler::FontPath.const_get(:DIRS, false)).to be_frozen
  end

  it 'lists the system folders: Debian\'s, Homebrew\'s share folders, and macOS\'s Banks folder' do
    expect(font_path::DIRS).to include('/usr/share/sounds/sf2', '/usr/share/soundfonts', '/opt/homebrew/share/soundfonts', '~/Library/Audio/Sounds/Banks')
    font_path.only = []
    expect(font_path.dirs).to eq([])
    expect(MB::Sound::Drums::InstalledKits.found(:acoustic)).to be_nil
  end

  # (carols-answers-1: six musicians went looking for what was installed)
  it 'lists what is installed: names sf2 takes, where each is, and how to play one' do
    expect(MB::Sound.soundfonts).to eq([])
    expect(MB::Sound.soundfonts.to_s).to match(/\A\(no SoundFonts: searched #{Regexp.escape(dir)}; MB_SOUND_SOUNDFONTS adds folders, and sf2\('.*'\) opens any file\)\z/)
    other = File.dirname(tmp_path('more/x'))
    [[dir, 'Spec_Pearl'], [File.join(dir, 'gm'), 'Spec_GM'], [other, 'spec_pearl'], [other, 'Spec']].each do |folder, name|
      FileUtils.mkdir_p(folder)
      SF2Writer.drum_kit(File.join(folder, "#{name}.sf2"), keys: 35..40, name: name)
    end
    font_path.only = [dir, other]
    list = MB::Sound.soundfonts
    # (a name an earlier folder has, or one that starts two of its fonts', needs its path)
    expect(list).to eq(['Spec_GM', 'Spec_Pearl', File.join(other, 'Spec.sf2'), File.join(other, 'spec_pearl.sf2')])
    list.each { |x| expect(MB::Sound.sf2(x).presets.length).to eq(1) }
    lines = list.to_s.lines(chomp: true)
    expect(lines.length).to eq(5)
    expect(lines[0]).to match(%r{\ASpec_GM     +0\.\d MB  #{Regexp.escape(dir)}/gm\z})
    expect(lines[2]).to include("sf2(#{File.join(other, 'Spec.sf2').inspect})")
    expect(lines[4]).to eq('sf2("Spec_GM").presets lists the sounds in one; track :keys, sf2("Spec_GM", 0) plays its preset 0')
    expect(list.inspect).to eq(list.to_s)

    font_path.only = []
    expect(MB::Sound.soundfonts.to_s).to include('none of their folders exists')
  end

  # (the review: one name in Latin-1, from an old archive, and there was no
  # list; and `sf2('Good')` beside it failed)
  it 'lists and loads beside a badly encoded name, in a time that grows with the fonts' do
    bad = "Fl\xFCgel".dup.force_encoding(Encoding::UTF_8)
    ['Good', bad].each { |name| SF2Writer.drum_kit(File.join(dir, "#{name}.sf2"), keys: 35..40, name: 'x') }
    list = MB::Sound.soundfonts
    expect(list.length).to eq(2)
    list.each { |x| expect(MB::Sound.sf2(x).presets.length).to eq(1) }
    expect(list.to_s).to be_valid_encoding.and include("Fl\uFFFDgel", 'Good')
    expect(font_path.names.length).to eq(2)

    # (one name twice in a folder: no warning, the second by its path; a
    # folder reached by a link too: once)
    FileUtils.mkdir_p(File.join(dir, 'b'))
    FileUtils.cp(File.join(dir, 'Good.sf2'), File.join(dir, 'b', 'Good.sf2'))
    link = File.join(File.dirname(dir), 'link')
    File.symlink(dir, link)
    font_path.only = [dir, link]
    expect { list = MB::Sound.soundfonts }.not_to output.to_stderr
    good = list.reject { |x| MB::Sound::MediaIndex.clean(x).include?("\uFFFD") }
    expect(good.length).to eq(2)
    expect(good).to include('Good')

    # (each font found the others again: 1,000 took 2 s)
    paths = Array.new(2000) { |i| "/fonts/#{i % 40}/Font #{i}.sf2" }
    allow(font_path).to receive_messages(dirs: ['/a', '/b'], fonts: paths, find: nil)
    allow(MB::Sound::MediaIndex).to receive(:for).and_return(nil)
    expect(font_path).not_to receive(:find)
    expect(font_path.installed.length).to eq(2000)
  end

  # The level of the first hit of +note+ on +inst+ (a constant per key in
  # SF2Writer.drum_kit fonts; 0 when nothing plays).
  def hit(inst, note, velocity: 0.8)
    clip = MB::Sound.seq(MB::Sound::Note.new(note)).n4.vel(velocity)
    inst.sampler(clip, voices: 2).sample(2400).to_a.max
  end

  it 'finds fonts by name on the search path, keeps the name, and reports missing and ambiguous names' do
    SF2Writer.drum_kit(File.join(dir, 'Spec_Pearl_4_LV2.sf2'), keys: 35..61, name: 'Spec Pearl')
    FileUtils.mkdir_p(File.join(dir, 'gm'))
    SF2Writer.drum_kit(File.join(dir, 'gm', 'Spec_GM.sf2'), keys: 27..87, name: 'Standard', bank: 128)
    expect(font_path.dirs).to eq([dir])
    expect(font_path.names).to eq(%w[Spec_GM Spec_Pearl_4_LV2])
    expect(font_path.find('spec_pearl')).to eq(File.join(dir, 'Spec_Pearl_4_LV2.sf2'))
    expect(font_path.find('Spec_GM.sf2')).to eq(File.join(dir, 'gm', 'Spec_GM.sf2'))
    expect(font_path.find('Nothing')).to be_nil
    expect { font_path.find('Spec') }.to raise_error(font_path::Ambiguous, /Spec_GM, Spec_Pearl_4_LV2/)
    expect { MB::Sound.sf2('Spec_Perl') }.to raise_error(ArgumentError, /no SoundFont named "Spec_Perl".*did you mean "Spec_Pearl_4_LV2"/)
    # (sf2-friction-1: `sf2('GM', ...)` listed only the folder) a part of
    # a name lists the fonts holding it; a miss lists the fonts there
    expect { MB::Sound.sf2('GM') }.to raise_error(ArgumentError, /\Ano SoundFont named "GM" \(did you mean "Spec_GM"\?; searched /)
    expect { MB::Sound.sf2('pec') }.to raise_error(ArgumentError, /\Ano SoundFont named "pec" \(one of "Spec_GM", "Spec_Pearl_4_LV2"\?; searched /)
    expect { MB::Sound.sf2('Zzzz') }.to raise_error(ArgumentError, /\Ano SoundFont named "Zzzz" \(fonts here: Spec_GM, Spec_Pearl_4_LV2; searched /)
    stub_const('MB::Sound::Sampler::FontPath::MISSING_LIST', 1)
    expect { MB::Sound.sf2('Zzzz') }.to raise_error(ArgumentError, /fonts here: Spec_GM, and 1 more \(Sampler::FontPath.names\); searched /)

    inst = MB::Sound.sf2('Spec_Pearl', preset: [0, 0])
    expect(inst.lineage).to eq([:sf2, :sf2, ['Spec_Pearl'], { preset: [0, 0] }])
    expect(MB::Sound.sf2('Spec_Pearl').path).to eq('Spec_Pearl')

    # a document names the font, never its path
    g = MB::Sound.sf2('Spec_Pearl', preset: [0, 0]).sampler(MB::Sound.seq(MB::Sound::Note.new(36)).n4, voices: 2)
    text = MB::Sound::GraphIO.dump(g)
    expect(text).to include("sf2(\"Spec_Pearl\"")
    expect(text).not_to include(dir)
    doc = tmp_path('kit.mbg.rb')
    File.write(doc, text)
    back = MB::Sound::GraphIO.load(doc)
    expect(back.to_ruby).to include("sf2(\"Spec_Pearl\"")
    expect { MB::Sound::GraphIO.load(text.sub('"Spec_Pearl"', "\"#{dir}/Spec_Pearl_4_LV2.sf2\""), base_dir: File.dirname(doc)) }
      .to raise_error(MB::Sound::GraphIO::LoadError, /relative to the document/)
  end

  it 'plays drum roles on a kit with the acoustic layout: GM toms on its toms, its own articulations, silence for what it lacks' do
    SF2Writer.drum_kit(File.join(dir, 'Black_Pearl_Spec.sf2'), keys: 35..61, name: 'Black Pearl Spec')
    kit = MB::Sound.sf2('Black_Pearl_Spec', preset: [0, 0])
    raw = MB::Sound.sf2('Black_Pearl_Spec', preset: [0, 0], roles: false)
    expect(kit.drum_map.layout).to eq(:acoustic_kit)
    expect(raw.drum_map).to be_nil
    r = MB::Sound::Drums::Roles
    expect(hit(kit, 36)).to eq(hit(raw, 36))
    expect(hit(kit, r.note(:high_tom))).to eq(hit(raw, 45))      # GM 50: the rack tom, never the crash choke
    expect(hit(kit, r.note(:half_open_hat))).to eq(hit(raw, 46))
    expect(hit(kit, r.note(:hat_swish))).to eq(hit(raw, 48))
    expect(hit(kit, r.note(:crash_choke))).to eq(hit(raw, 50))
    expect(hit(kit, r.note(:ride_shank))).to eq(hit(raw, 59))
    expect(hit(kit, r.note(:high_bongo))).to eq(0)               # no bongos: silent, not the third crash
    expect(hit(raw, 60)).to be > 0
  end

  it 'recognizes the layout by key set when the name says nothing, and maps a GM bank by its fallbacks' do
    SF2Writer.drum_kit(File.join(dir, 'Mystery.sf2'), keys: 35..61, name: 'Kit', velocity_layers: 2)
    kit = MB::Sound.sf2('Mystery', preset: [0, 0])
    expect(kit.drum_map&.layout).to eq(:acoustic_kit)
    raw = MB::Sound.sf2('Mystery', preset: [0, 0], roles: false)
    # (both velocity layers move together)
    expect(hit(kit, 50, velocity: 0.3)).to eq(hit(raw, 45, velocity: 0.3))
    expect(hit(kit, 50, velocity: 0.9)).to eq(hit(raw, 45, velocity: 0.9))
    expect(hit(kit, 50, velocity: 0.9)).to be > hit(kit, 50, velocity: 0.3)

    SF2Writer.drum_kit(File.join(dir, 'Spec_GM.sf2'), keys: 27..87, name: 'Standard', bank: 128)
    gm = MB::Sound.sf2('Spec_GM', preset: [128, 0])
    graw = MB::Sound.sf2('Spec_GM', preset: [128, 0], roles: false)
    expect(gm.drum_map.layout).to be_nil
    expect(hit(gm, 50)).to eq(hit(graw, 50))
    expect(hit(gm, MB::Sound::Drums::Roles.note(:half_open_hat))).to eq(hit(graw, 46))
    expect(hit(gm, MB::Sound::Drums::Roles.note(:crash_choke))).to eq(0)

    # a melodic preset (bank 0, wide regions) keeps its keys
    SF2Writer.write(File.join(dir, 'Keys.sf2'), samples: [{ name: 's', data: [0.5] * 2400, rate: 48000, pitch: 60 }],
      instruments: [{ name: 'Keys', zones: [{ key_range: [0, 127], sample_id: 0 }] }], presets: [{ name: 'Keys', program: 0, zones: [{ instrument: 0 }] }])
    expect(MB::Sound.sf2('Keys', preset: 0).drum_map).to be_nil
  end

  it 'says how to install a missing kit: the apt package on Linux, the folder to copy fonts into on macOS' do
    kits = MB::Sound::Drums::InstalledKits
    stub_const('RUBY_PLATFORM', 'x86_64-linux')
    expect(kits.message(:acoustic)).to eq('kit(:acoustic): no acoustic SoundFont installed (apt install avldrums.lv2-soundfont; ' \
                                          'MB_SOUND_SOUNDFONTS adds folders); playing tr909')
    stub_const('RUBY_PLATFORM', 'x86_64-darwin24')
    expect(kits.message(:acoustic)).to eq('kit(:acoustic): no acoustic SoundFont installed (copy .sf2 files from avldrums.lv2-soundfont into ' \
                                          '~/Library/Audio/Sounds/Banks (Homebrew has no SoundFont package); MB_SOUND_SOUNDFONTS adds folders); playing tr909')
  end

  it 'plays kit(:acoustic) on the first installed kit of its list, else the TR-909 with one line in the console only' do
    kits = MB::Sound::Drums::InstalledKits
    e = MB::Sound.kit(:acoustic)
    expect(e).to equal(MB::Sound::L.kit.acoustic)
    expect(e.to_ruby).to eq('kit(:acoustic)')
    expect(MB::Sound::L.kit.installed.names).to include(:acoustic, :jazz, :hand_percussion, :gm)
    expect { MB::Sound.kit(:acustic) }.to raise_error(ArgumentError, /No kit :acustic.*:acoustic/m)

    expect(kits.found(:acoustic)).to be_nil
    expect(kits.instrument(:acoustic)).to eq(:tr909)
    clip = MB::Sound.seq(MB::Sound::Note.new(36)).n4
    expect { expect(kits.play(:acoustic, clip)).to be_a(MB::Sound::Drums::Kit) }.not_to output.to_stderr # (off in specs)
    # (the hint names this platform's way to install; both below)
    get = RUBY_PLATFORM.include?('darwin') ? 'copy \.sf2 files from avldrums\.lv2-soundfont into' : 'apt install avldrums\.lv2-soundfont'
    expect(kits.message(:acoustic)).to match(/\Akit\(:acoustic\): no acoustic SoundFont installed \(#{get}.*playing tr909\z/)
    begin
      # (scripts and renders say it too, not only the console; fixes-21)
      kits.enabled = true
      expect { kits.play(:jazz, clip) }.to output(/kit\(:jazz\): no jazz SoundFont installed/).to_stderr
      MB::Sound.live = true
      expect { kits.play(:acoustic, clip) }.to output(/#{get}/).to_stderr
      expect { kits.play(:acoustic, clip) }.not_to output.to_stderr # (once)
      # (a tune on the fallback machine tunes it, silently, as tr909(clip,
      # tune: -3) does; kit-tune-1: it kept its pitch with a line before)
      tuned = nil
      expect { tuned = kits.play(:acoustic, clip, tune: -3) }.not_to output.to_stderr
      expect(tuned).to be_a(MB::Sound::Drums::Kit)
    ensure
      MB::Sound.live = false
      kits.enabled = false
    end

    # a GM bank is on the list after the acoustic kits; Red Zeppelin before it
    SF2Writer.drum_kit(File.join(dir, 'TimGM6mb.sf2'), keys: 27..87, name: 'Standard', bank: 128)
    expect(kits.found(:acoustic)).to eq(['TimGM6mb', [128, 0]])
    SF2Writer.drum_kit(File.join(dir, 'Red_Zeppelin_4_LV2.sf2'), keys: 35..61, name: 'Red Zeppelin')
    expect(kits.found(:acoustic)).to eq(['Red_Zeppelin_4_LV2', [0, 0]])
    inst = kits.instrument(:acoustic)
    expect(inst.lineage).to eq([:sf2, :sf2, ['Red_Zeppelin_4_LV2'], { preset: [0, 0] }])
    expect(inst.drum_map.layout).to eq(:acoustic_kit)
    expect { kits.play(:acoustic, clip) }.not_to output.to_stderr
  end

  it 'says once which rows a SoundFont kit by kind has no sound for (fixes-21: bongos were silent)' do
    kits = MB::Sound::Drums::InstalledKits
    SF2Writer.drum_kit(File.join(dir, 'Buskmans_Holiday_LV2.sf2'), keys: 35..59, name: 'Buskmans Holiday')
    g = MB::Sound.grid(16, high_bongo: 'x...', low_bongo: '..x.', kick: 'x.x.')
    inst = kits.instrument(:hand_percussion)
    expect(kits.missing_notes(inst, g)).to eq([[60, :high_bongo], [61, :low_bongo]])
    expect { kits.play(:hand_percussion, g) }.not_to output.to_stderr # (off in specs)
    kits.enabled = true
    expect { kits.play(:hand_percussion, g) }.to output(/kit\(:hand_percussion\).* has no sound for high_bongo \(60\), low_bongo \(61\): those hits are silent/).to_stderr
    expect { kits.play(:hand_percussion, g) }.not_to output.to_stderr # (once a row)
    expect(kits.missing_notes(inst, MB::Sound.grid(16, kick: 'x...'))).to eq([])
  ensure
    kits.enabled = false
  end

  it 'plays a generator on kit(:acoustic) as a track, saving the kind' do
    SF2Writer.drum_kit(File.join(dir, 'Black_Pearl_4_LV2.sf2'), keys: 35..61, name: 'Black Pearl')
    MB::Sound.rewind
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    begin
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:drums, MB::Sound.kit(:acoustic))
        MB::Sound.scene(:a, drums: MB::Sound::L.gen.beat.techno)
        MB::Sound.go(:a, on: :now)
      }
      60.times { s.process_buffer }
      left = Numo::SFloat.cast(out.captured[0])
      expect(left.abs.max).to be > 0.001
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'g')
      expect(text).to include('track :drums, drums, :acoustic')
      expect(text).to include('L.gen.beat.techno(seed: 5)')
      expect(text).not_to include(dir)
    ensure
      s.close
      MB::Sound.rewind
    end
  end

  # (fixes-20: `bg :drums, grid(16, kick: ..., snare: ...)` on a SoundFont
  # kit track raised "Cannot make a MIDI stream from Kit"; a drum machine
  # plays a grid Kit row by row, a SoundFont kit plays its rows stacked,
  # Kit#to_clip, looping when the rows loop)
  it 'plays a multi-row grid on a kit(:acoustic) track, looping when its rows loop' do
    SF2Writer.drum_kit(File.join(dir, 'Black_Pearl_4_LV2.sf2'), keys: 35..61, name: 'Black Pearl')
    MB::Sound.rewind
    beats = { looped: MB::Sound.grid(16, kick: 'x...', snare: '..x.').loop, once: MB::Sound.grid(16, kick: 'x...', snare: '..x.') }
    peaks = beats.transform_values do |beat|
      out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s = MB::Sound::Session.new(output: out, realtime: false)
      begin
        MB::Sound::Session.with_context(session: s) {
          MB::Sound.track(:drums, MB::Sound.kit(:acoustic))
          MB::Sound.bg(:drums, beat)
        }
        120.times { s.process_buffer } # four beats at 120 bpm
        left = Numo::SFloat.cast(out.captured[0])
        # (the first 10 ms of each beat: the kick)
        Array.new(4) { |b| left[(b * 24000)...(b * 24000 + 480)].abs.max }
      ensure
        s.close
        MB::Sound.rewind
      end
    end
    expect(peaks[:looped]).to all(be > 0.001)
    expect(peaks[:once][0]).to be > 0.001
    expect(peaks[:once][2..]).to all(be < 1e-4)
  end

  # The frequency of +buf+ (a sine) from its upward zero crossings, in Hz
  # at 48 kHz.
  def sine_hz(buf)
    a = buf.to_a
    ups = (1...a.length).select { |i| a[i - 1] < 0 && a[i] >= 0 }
    return 0.0 if ups.length < 2
    (ups.length - 1) * 48000.0 / (ups.last - ups.first)
  end

  # save-reads-back-1: the set held `L.kit.jazz.with(env: { velocity_low: 1.0 })`
  # for a turned inner number, which `with` refused, so it didn't load.
  it "loads a set with a sampled kit's inner number turned" do
    SF2Writer.drum_kit(File.join(dir, 'Blonde_Bop_HR_LV2.sf2'), keys: 35..61, name: 'Blonde Bop')
    sessions = Array.new(2) { MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800) }
    s, loaded = sessions
    text = MB::Sound::Session.with_context(session: s) {
      MB::Sound.track(:drums, MB::Sound::L.kit.jazz, MB::Sound.grid(4, 'x.x.').loop)
      MB::Sound.bg(:drums)
      2.times { s.process_buffer }
      MB::Sound.turn(:"drums/env/velocity_low", 0.4)
      s.process_buffer
      MB::Sound::GraphIO.dump(s.arrangement, name: 'kit')
    }
    expect(text).to include('L.kit.jazz.with(env: { velocity_low: ')
    MB::Sound::Session.with_context(session: loaded) { MB::Sound::GraphIO.load(text, session: loaded) }
    expect(loaded.knobs[:"drums/env/velocity_low"].latest_value).to eq(0.4)
    expect { MB::Sound::L.kit.jazz.with(kick: { decay: 1 }) }.to raise_error(ArgumentError, /takes tune: only/)
  ensure
    sessions&.each(&:close)
    MB::Sound.rewind
  end

  it 'tunes a kit by kind: tune: pitches every drum (the same key, the same drum), the track knob :"drums/tune" rebuilds it' do
    # (a snare that is a 1 kHz sine at its key, so pitch shows)
    sine = Array.new(96_000) { |i| 0.5 * Math.sin(2 * Math::PI * 1000 * i / 48000.0) }
    SF2Writer.write(File.join(dir, 'Blonde_Bop_HR_LV2.sf2'), samples: [{ name: 'sn', data: sine, rate: 48000, pitch: 38 }],
      instruments: [{ name: 'Blonde Bop', zones: [{ key_range: [38, 38], sample_id: 0 }] }],
      presets: [{ name: 'Blonde Bop', program: 0, zones: [{ instrument: 0 }] }])
    e = MB::Sound::L.kit.jazz
    expect(e.params[:tune].default).to eq(0.0)
    clip = MB::Sound.seq(MB::Sound::Note.new(38)).n1
    font = MB::Sound.sf2('Blonde_Bop_HR_LV2', preset: [0, 0])
    plain = e.(clip).sample(9600).dup
    expect(plain).to eq(font.sampler(clip, voices: 16).sample(9600))
    low = e.(clip, tune: -3).sample(9600).dup
    expect(low).to eq(font.sampler(clip, voices: 16, transpose: -3).sample(9600))
    expect(sine_hz(plain[2400..])).to be_within(5).of(1000)
    expect(sine_hz(low[2400..])).to be_within(5).of(1000 * 2**(-3 / 12.0)) # (the same key's sample, 3 semitones down)
    expect { e.(clip, tun: -3) }.to raise_error(ArgumentError, /takes tune: only \(got tun:\).*tune/m)
    # (without a clip: the entry with its tune given, the knob's start on a
    # track; kit(:jazz, tune: -3) is the same; kit-tune-1)
    expect(e.(tune: -3)).to eq(e.tune(-3))
    expect(e.tune(-3).given).to eq(tune: -3)
    expect(MB::Sound.kit(:jazz, tune: -3)).to eq(e.tune(-3))
    expect(e.tune(-3).params[:tune].default).to eq(-3.0)
    expect(e.tune(-3).(clip).sample(9600)).to eq(low)

    MB::Sound.rewind
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    begin
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:drums, MB::Sound.kit(:jazz), q: 1)
        MB::Sound.bg(:drums, MB::Sound.seq(MB::Sound::Note.new(38)).n1.loop)
      }
      knob = s.knobs[:"drums/tune"]
      expect(knob).not_to be_nil
      expect(knob.value).to eq(0.0)
      expect(s.arrangement.build_knob?(:"drums/tune")).to eq(true)
      per_bar = (s.transport.seconds_of(1r) * 48000).round
      buffers = (per_bar / 800.0).ceil
      buffers.times { s.process_buffer }
      MB::Sound::Session.with_context(session: s) { MB::Sound.turn(:"drums/tune", -3) }
      (buffers * 2).times { s.process_buffer }
      left = Numo::SFloat.cast(out.captured[0])
      expect(sine_hz(left[2400...per_bar])).to be_within(5).of(1000)
      expect(sine_hz(left[(per_bar + 2400)...(2 * per_bar)])).to be_within(5).of(1000 * 2**(-3 / 12.0))
      expect(s.knobs[:"drums/tune"].value).to eq(-3)

      # (a set saves the knob with the kit's kind, and loads tuned)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'g')
      expect(text).to include('knob :"drums/tune", (-24.0..24.0).at(-3.0)')
      expect(text).to include('track :drums, ')
      expect(text).not_to include(dir)
      MB::Sound.rewind
      out2 = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
      s2 = MB::Sound::Session.new(output: out2, realtime: false)
      begin
        MB::Sound::GraphIO.load(text, session: s2)
        expect(s2.knobs[:"drums/tune"].value).to eq(-3)
        MB::Sound::Session.with_context(session: s2) { MB::Sound.bg(:drums) }
        buffers.times { s2.process_buffer }
        expect(sine_hz(Numo::SFloat.cast(out2.captured[0])[2400...per_bar])).to be_within(5).of(1000 * 2**(-3 / 12.0))
      ensure
        s2.close
      end
    ensure
      s.close
      MB::Sound.rewind
    end
  end

  it 'completes installed font names in sf2 quotes without a slash' do
    SF2Writer.drum_kit(File.join(dir, 'Black_Pearl_4_LV2.sf2'), keys: 35..61, name: 'Black Pearl')
    c = MB::Sound::UI::Completion
    expect(c.paths_for('Black', "kit = sf2('Black")).to include('Black_Pearl_4_LV2')
    expect(c.paths_for('black', "sf2 'black")).to include('Black_Pearl_4_LV2')
    expect(c.paths_for('Black', "read 'Black").to_a).not_to include('Black_Pearl_4_LV2')
  end
end
