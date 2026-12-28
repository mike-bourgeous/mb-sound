# The jungle voices (library-pack-1; each is also a preset, checked against
# its document in save_presets_spec.rb): every one plays, turns, answers the
# playing, and saves.
require File.expand_path('../../../bin/synths/jungle_voices.rb', __dir__)

RSpec.describe('bin/synths/jungle_voices.rb') do
  after { MB::Sound.rewind }

  def root(name) = MB::Sound::JUNGLE_VOICES.fetch(name)[:tags].include?(:bass) ? 36 : 60

  # Two overlapping notes (legato for the mono voices' glide), then a chord
  # released at 0.45 s.
  def phrase(name)
    base = root(name)
    patch_notes([base, 0, 0.2, 1.0], [base + 7, 0.18, 0.3, 0.7], [base, 0.32, 0.45, 0.9], [base + 4, 0.32, 0.45, 0.9], [base + 7, 0.32, 0.45, 0.9])
  end

  # (at most four voices, enough for the phrases: building a voice takes as
  # long as playing it here; the presets below have all of theirs)
  def render(name, seconds = 0.6, source: phrase(name), **knobs)
    voices = [MB::Sound::JUNGLE_VOICES.fetch(name)[:voices], 4].min
    MB::Sound.with_seed(0) { render_patch(MB::Sound.jungle_voice(source, name, voices: voices, **knobs), seconds) }
  end

  # A held note at +velocity+ with the wheel or aftertouch up, as a clip.
  def held(name, velocity: 0.75, **controls)
    lanes = controls.transform_values { |v| { points: [[0r, v]] } }
    MB::Sound.events([0r, 1 / 2r, root(name), velocity], length: 1 / 2r, controls: lanes)
  end

  # How far +a+ is from +b+, in dB under +a+ (the louder channel's).
  def difference_db(a, b)
    a.zip(b).map { |x, y| n = [x.length, y.length].min; rms_db(x[0...n] - y[0...n]) - rms_db(x[0...n]) }.max
  end

  # The power spectrum of the channels' sum and its bins' frequencies
  # (windowed: the render ends while the note sounds, and an abrupt end
  # reads as brightness).
  def spectrum(data)
    x = data.sum
    window = 0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(x.length).seq * (2 * Math::PI / x.length))
    m = MB::Sound.real_fft(x * window).abs**2
    [m, Numo::DFloat.new(m.length).seq * (24000.0 / (m.length - 1))]
  end

  # The spectral centroid in Hz.
  def brightness(data) = spectrum(data).then { |m, hz| (m * hz).sum / m.sum }

  # The share of the power over +hz+, in dB.
  def share_over(data, hz) = spectrum(data).then { |m, f| 10 * Math.log10(m[(f > hz).where].sum / m.sum) }

  MB::Sound::JUNGLE_VOICES.each do |name, s|
    it "plays #{name}: finite, without DC, at a usable level, over the keyboard" do
      [phrase(name), *[-24, 0, 24].map { |t| patch_notes([root(name) + t, 0, 0.4, 0.8]) }].each_with_index do |source, i|
        data = render(name, source: source)
        expect(data.length).to be_between(1, 2)
        data.each do |c|
          expect(c.isfinite.all?).to be(true)
          expect(peak_db(c)).to be_between(-30, 7), "#{name} source #{i}: #{peak_db(c).round(1)}"
          expect(c.mean.abs).to be < 0.02 * c.abs.max, "#{name} source #{i}"
        end
      end
    end

    it "reads every knob of #{name}, at both ends of its range" do
      plain = render(name)
      s[:knobs].each do |knob, (default, range, _description)|
        expect(range).to cover(default)
        [range.begin, range.end].each do |value|
          next if value == default

          turned = render(name, **{ knob => value })
          expect(turned.all? { |c| c.isfinite.all? && peak_db(c) < 14 }).to be(true), "#{name} #{knob} #{value}"
          expect(difference_db(plain, turned)).to be > -60, "#{name} #{knob} #{default} -> #{value}"
        end
      end
    end

    it "plays #{name} louder and brighter with velocity, and the wheel or aftertouch changes it" do
      soft, hard = [0.3, 1.0].map { |v| render(name, source: held(name, velocity: v)) }
      expect(rms_db(hard[0])).to be > rms_db(soft[0]) + 2
      expect(brightness(hard)).to be > brightness(soft) * 1.02
      plain = render(name, source: held(name))
      wheel, touch = %i[cc1 pressure].map { |c| difference_db(plain, render(name, source: held(name, c => 1.0))) }
      expect([wheel, touch].max).to be > -30
      # (what its description promises)
      expect(wheel).to be > -40 if s[:about].match?(/mod wheel/)
      expect(touch).to be > -40 if s[:about].match?(/aftertouch/)
    end
  end

  it 'saves presets that play from a clip as from a Notes' do
    MB::Sound::JUNGLE_VOICES.each_key do |name|
      [held(name), MB::Sound::Notes.new(held(name))].each do |midi|
        data = render_patch(MB::Sound.preset(name, midi: midi), 0.3)
        expect(data.map { |c| c.abs.max }.max).to be > 0, "#{name} from #{midi.class}"
      end
    end
  end

  it 'opens the one-voice sounds with aftertouch while the pitch wheel bends them' do
    MB::Sound::JUNGLE_VOICES.select { |_, s| s[:voices] == 1 }.each_key do |name|
      bent = render(name, source: held(name, bend: 0.5))
      expect(difference_db(bent, render(name, source: held(name, bend: 0.5, pressure: 1.0)))).to be > -30, name.to_s
    end
  end

  # (a cable whose amount has no unit moves its base by Hz, not octaves: it
  # turns without error and does nothing audible)
  # (the maintainer, 2026-12-27: "Could the joined version be made to sound
  # like hammer-on and lift-off on an actual fretless neck?")
  it 'puts fingers down and pulls them off with hammer, on joined notes only' do
    line = ->(share, up) { MB::Sound.seq(*(up ? [36, 43] : [43, 36]).map { |n| MB::Sound::Note.new(n) }).n4.legato(share) }
    bass = ->(share, up, hammer) { render(:fretless_bass, 1.0, source: line.(share, up), hammer: hammer)[0] }
    at = ->(x, from, to) { rms_db(x[(from * 48_000).round...(to * 48_000).round]) }

    # struck notes have no finger
    expect((bass.(0.99, true, 1) - bass.(0.99, true, 0)).abs.max).to be < 1e-6
    [true, false].each do |up|
      slid, fingered = [0, 1].map { |h| bass.(1, up, h) }
      # the level goes on, where a struck note's jumps
      expect(at.(fingered, 0.5, 0.54) - at.(fingered, 0.46, 0.5)).to be_between(-2, 2.5), up.to_s
      # (its pitch is there in 10 ms: the cycles from then on are the new note's)
      period = 48_000 / MB::Sound::Note.new(up ? 43 : 36).frequency
      cycle = ->(x) { a, b = [24_480, (24_480 + period).round].map { |i| x[i...(i + period.round)] }; (a * b).sum / Math.sqrt((a**2).sum * (b**2).sum) }
      expect(cycle.(fingered)).to be > cycle.(slid), up.to_s
    end
  end

  it 'moves as described: the mwah closes slowly, the pad opens while held, a roll keeps the pan sounding' do
    from = ->(data, a, b) { data.map { |c| seconds(c, a, b) } }
    # (the share over twelve times the note: how far the filter is open)
    top = ->(mwah) {
      bass = render(:fretless_bass, source: held(:fretless_bass), mwah: mwah)
      [[0.0, 0.05], [0.12, 0.2], [0.45, 0.55]].map { |a, b| share_over(from.(bass, a, b), 65.4 * 12) }
    }
    # (it opened slowly on every note: "opens slowly instead of closing slowly")
    pluck, mwah, later = top.(0.6)
    expect([pluck, mwah, later]).to eq([pluck, mwah, later].sort.reverse)
    expect(mwah).to be > later + 10
    plain = top.(0)
    expect(plain[1]).to be < plain[0] # (no mwah: closed after the pluck)
    expect(mwah).to be > plain[1] + 5

    pad = render(:dawn_pad, 1.0, source: held(:dawn_pad), rise: 0.8, attack: 0.005)
    expect(brightness(from.(pad, 0.7, 0.9))).to be > brightness(from.(pad, 0.0, 0.2)) * 1.2

    pan, rolled = [0, 1].map { |r| render(:steel_pan, 1.0, source: held(:steel_pan), roll: r, decay: 0.5) }
    expect(rms_db(from.(rolled, 0.6, 0.9)[0])).to be > rms_db(from.(pan, 0.6, 0.9)[0]) + 12
  end

  it 'refuses an unknown voice or knob' do
    expect { MB::Sound.jungle_voice(phrase(:dawn_pad), :nope) }.to raise_error(ArgumentError, /Unknown jungle voice/)
    expect { MB::Sound.jungle_voice(phrase(:dawn_pad), :dawn_pad, nope: 1) }.to raise_error(ArgumentError, /no knob :nope/)
  end
end
