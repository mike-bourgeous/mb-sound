# The studio voices (keys, strings, brass, and retro synths; each is also a
# preset, checked against its document in save_presets_spec.rb): what a
# player relies on in every one of them.
require File.expand_path('../../../bin/synths/studio_voices.rb', __dir__)

RSpec.describe('bin/synths/studio_voices.rb', :aggregate_failures) do
  after { MB::Sound.rewind }

  before { MB::Sound.bpm(120) }

  # A note at 0 s and one overlapping it (glides), at +velocity+, with a
  # controller step at the start (+controls+: Seq events' controls).
  def clip(velocity: 0.7, **controls)
    MB::Sound.events(
      [0r, 1 / 4r, 48, velocity], [3 / 16r, 1 / 4r, 55, velocity], length: 1 / 2r,
      controls: controls.transform_values { |v| { points: [[0r, v]] } }
    )
  end

  def render(name, source = clip, seconds: 0.8, **knobs)
    data = MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.studio_voice(source, name, **knobs), seconds) }
    Numo::DFloat.cast(data[0])
  end

  # The level of a signal's treble (its first difference) against its own,
  # in dB: higher is brighter.
  def brightness(x)
    rms_db(x[1..] - x[0..-2]) - rms_db(x)
  end

  MB::Sound::STUDIO_VOICES.each do |name, s|
    describe name.to_s do
      it 'sounds, without a jump at the start or a runaway level' do
        x = render(name)
        expect(rms_db(x)).to be > -40
        expect(x.abs.max).to be < 4
        expect(x[0].abs).to be < 0.05
      end

      it 'plays harder notes louder and brighter' do
        soft = render(name, clip(velocity: 0.3))
        hard = render(name, clip(velocity: 1.0))
        expect(rms_db(hard)).to be > rms_db(soft) + 2
        expect(brightness(hard)).to be > brightness(soft)
      end

      it 'answers the mod wheel and the pitch wheel' do
        still = render(name)
        { cc1: 1.0, bend: 0.5 }.each do |control, value|
          expect(rms_db(render(name, clip(**{ control => value })) - still)).to be > rms_db(still) - 30
        end
      end

      it 'plays at both ends of every knob' do
        s[:knobs].each do |knob, (default, range, about)|
          expect(range).to cover(default)
          expect(about).not_to be_empty
          [range.begin, range.end].each do |v|
            x = render(name, seconds: 0.5, knob => v)
            expect(x.isfinite.all?).to eq(true), "#{knob} #{v}"
            expect(x.abs.max).to be_between(1e-4, 6), "#{knob} #{v} peaks at #{x.abs.max}"
          end
        end
      end
    end
  end

  it 'opens the brass with aftertouch while the pitch wheel bends it' do
    bent = render(:brass_section, clip(bend: 0.5))
    both = render(:brass_section, clip(bend: 0.5, pressure: 1.0))
    expect(brightness(both)).to be > brightness(bent) + 1
  end

  # One channel of +notes+ (MIDI numbers) struck together at +velocity+.
  def chord(name, notes, velocity, **knobs)
    render(name, MB::Sound.events(*notes.map { |n| [0r, 1 / 4r, n, velocity] }, length: 1 / 2r), **knobs)
  end

  # (his words, 2026-12-22: "Too much distortion on the medium and soft
  # parts"; a clipper after the voices put a chord's intermodulation 12-20
  # dB under it)
  it 'plays a chord on the electric grand as its notes would sound together, at every velocity' do
    [0.4, 0.7, 0.9, 1.0].each do |vel| # (at full force the last clipper rounds the strike)
      together = chord(:electric_grand, [50, 57, 65], vel)
      apart = [50, 57, 65].map { |n| chord(:electric_grand, [n], vel) }.reduce(:+)
      expect(rms_db(together - apart) - rms_db(together)).to be < (vel < 1 ? -90 : -55), "velocity #{vel}"
    end
  end

  it 'growls on the electric grand from hard notes only' do
    change = ->(vel) { a = chord(:electric_grand, [48], vel, bark: 0.0); rms_db(chord(:electric_grand, [48], vel, bark: 1.0) - a) - rms_db(a) }
    expect(change.(0.65)).to be < -90
    expect(change.(1.0)).to be > -10
  end

  it 'keeps the brass mellow until it is pushed, whatever blare is' do
    change = ->(source) { a = render(:brass_section, source, blare: 0.0); brightness(render(:brass_section, source, blare: 1.0)) - brightness(a) }
    expect(change.(clip(velocity: 0.7)).abs).to be < 0.01
    expect(change.(clip(velocity: 0.7, cc1: 1.0))).to be > 6
    expect(change.(clip(velocity: 0.7, pressure: 1.0))).to be > 6
    expect(change.(clip(velocity: 1.0))).to be > 3
  end

  it 'plucks each harpsichord key in its own way, and no two plucks alike' do
    treble = ->(notes, **k) {
      line = MB::Sound.events(*notes.each_with_index.map { |n, i| [i.to_r / 8, 1 / 16r, n, 0.7] }, length: 1r)
      x = render(:harpsichord, line, seconds: 2.0, **k)
      notes.each_index.map { |i| brightness(x[(i * 12_000)...(i * 12_000 + 2400)]) }
    }
    spread = ->(list) { list.max - list.min }
    # (the first pluck finds still strings, so it is left out)
    expect(spread.(treble.([62] * 8)[1..])).to be > spread.(treble.([62] * 8, vary: 0.0)[1..]) + 0.5
    expect(spread.(treble.([60, 62, 64, 65, 67, 69, 71, 72]))).to be > spread.(treble.([60, 62, 64, 65, 67, 69, 71, 72], vary: 0.0)) + 0.5
  end

  it 'plays the short strings\' attack from velocity, or not at all with touch 0' do
    rise = ->(vel, **k) {
      x = chord(:short_strings, [50], vel, attack: 0.05, **k)
      e = Array.new(80) { |i| rms_db(x[(i * 240)...((i + 1) * 240)]) }
      e.index { |l| l > e.max - 6 }
    }
    expect(rise.(0.4)).to be > rise.(1.0) + 4
    expect((rise.(0.4, touch: 0.0) - rise.(1.0, touch: 0.0)).abs).to be <= 2
  end

  describe 'the electric reed and tine, and the chip lead\'s peaks' do

    def pick(name, notes, velocity, **knobs)
      source = MB::Sound.events(*notes.map { |n| [0r, 1 / 4r, n, velocity] }, length: 1 / 2r)
      data = MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.studio_voice(source, name, **knobs), 0.8) }
      Numo::DFloat.cast(data[0])
    end

    %i[plate_reed coil_tine].each do |name|
      it "keeps soft notes on #{name} clean and barks on hard ones, chords as their notes" do
        body = ->(x) { brightness(x[4800...16_800]) }
        expect(body.(pick(name, [48], 1.0))).to be > body.(pick(name, [48], 0.3)) + 4
        chord = pick(name, [50, 57, 65], 0.8)
        apart = [50, 57, 65].map { |n| pick(name, [n], 0.8) }.reduce(:+)
        expect(rms_db(chord - apart) - rms_db(chord)).to be < -90
      end
    end

    it 'evens the chip lead\'s peaks at a thin duty without changing its loudness; neither has DC' do
      plain, even, half = [0.0, 1.0, 0.6].map { |e| chord(:chip_lead, [69], 0.75, duty: 0.06, echo: 0.0, even: e)[4800...16_800] }
      expect(half).to eq(even) # (a switch: the two shapes mixed cancel)
      expect([plain.mean.abs, even.mean.abs]).to all(be < 0.001)
      expect(plain.max / -plain.min).to be > 4
      expect(even.max / -even.min).to be_within(0.25).of(1)
      expect(rms_db(even)).to be_within(0.3).of(rms_db(plain))
    end

    it 'restrikes a ringing reed and tine, or gives their voice to another key, without a jump' do
      %i[plate_reed coil_tine].each do |name|
        line = MB::Sound.events([0r, 1 / 4r, 50, 0.4], [1 / 4r, 1 / 4r, 50, 1.0], length: 1 / 2r)
        x = Numo::DFloat.cast(MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.studio_voice(line, name), 0.9) }[0])
        single = pick(name, [50], 1.0)
        expect(x.abs.max).to be < single.abs.max * 1.6
        # (one voice, taken over by another key while its damper falls)
        line = MB::Sound.events([0r, 1 / 8r, 50, 1.0], [9 / 64r, 1 / 8r, 57, 1.0], length: 1 / 2r)
        x = Numo::DFloat.cast(MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.studio_voice(line, name, voices: 1), 0.9) }[0])
        expect(x.abs.max).to be < single.abs.max * 1.6
      end
    end

    # (the pickup's resting level outlived the source by a moment, and the
    # coil heard the step: 30 dB over the notes at the end of a MIDI file)
    it 'ends a MIDI file, or plays an empty one, without a click' do
      %i[plate_reed coil_tine].each do |name|
        file = MB::Sound.midi_file(File.expand_path('../../test_data/c2_sustain.mid', __dir__))
        x = Numo::DFloat.cast(render_patch(MB::Sound.studio_voice(file, name), 4)[0])
        expect(x.abs.max).to be_between(0.01, 0.9), name.to_s
        empty = MB::Sound.midi_file(File.expand_path('../../test_data/empty.mid', __dir__))
        expect(Numo::DFloat.cast(render_patch(MB::Sound.studio_voice(empty, name), 1)[0]).abs.max).to eq(0), name.to_s
      end
    end

    # (his words, 2026-12-23: the inharmonic part "a bit too prominent"; it is
    # the bar's upper modes, not the pickup folding the fundamental)
    it 'keeps the metal\'s out-of-tune tones well under the note, and brings them back with clang' do
      stray = ->(x, note) {
        p = Numo::Pocketfft.rfft(x * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(x.length).seq * (2 * Math::PI / x.length)))).abs**2
        hz = Numo::DFloat.new(p.length).seq * (48_000.0 / x.length)
        f = 440 * 2**((note - 69) / 12.0)
        away = ((hz / f) - (hz / f).round).abs * f > 25
        10 * Math.log10(p[away & (hz > 60)].sum / p.sum)
      }
      { plate_reed: 43, coil_tine: 50 }.each do |name, note|
        home, full = [nil, 1.0].map { |c| stray.(pick(name, [note], 0.8, **{ clang: c }.compact)[0...5760], note) }
        expect(home).to be < -24, "#{name} #{home}"
        expect(full).to be > home + 6, "#{name} #{full}"
      end
    end
  end

  it 'keeps a full, hard chord within 6 dB of full scale, and medium ones untouched by that' do
    %i[electric_grand brass_section].each do |name|
      notes = [38, 45, 50, 53, 57, 62]
      gain = 10**({ electric_grand: 0.4, brass_section: -2.0 }.fetch(name) / 20.0)
      expect(chord(name, notes, 1.0).abs.max * gain).to be < 2.02, name.to_s
    end
  end

  it 'holds the string clav\'s level as the wah closes it' do
    levels = [0.0, 0.5, 1.0].map { |w| rms_db(chord(:string_clav, [50, 57, 62], 0.8, wah: w)) }
    expect(levels.max - levels.min).to be < 4
  end

  it 'keeps soft short strings audible with touch at its top' do
    soft, medium = [0.3, 0.7].map { |v| rms_db(render(:short_strings, clip(velocity: v), touch: 1.0, attack: 0.1)) }
    expect(soft).to be > medium - 20
  end

  it 'swells the brass section with aftertouch' do
    expect(rms_db(render(:brass_section, clip(pressure: 1.0)))).to be > rms_db(render(:brass_section)) + 2
  end

  it 'swells the brass gradually over the whole wheel, in level and brightness' do
    plays = [0.0, 0.25, 0.5, 0.75, 1.0].map { |w| render(:brass_section, clip(velocity: 0.6, cc1: w)) }
    levels, tones = plays.map { |x| rms_db(x) }, plays.map { |x| brightness(x) }
    expect(levels.each_cons(2).map { |a, b| b - a }).to all(be_between(0.8, 5))
    expect(tones.each_cons(2).map { |a, b| b - a }).to all(be_between(0.3, 8))
  end

  it 'names the knobs it has when given another' do
    expect { MB::Sound.studio_voice(clip, :neon_poly, shine: 1) }.to raise_error(ArgumentError, /no knob :shine.*cutoff/)
    expect { MB::Sound.studio_voice(clip, :neon_pony) }.to raise_error(ArgumentError, /Unknown studio voice :neon_pony/)
  end
end
