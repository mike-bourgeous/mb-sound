# The house organ and its amps (each is also a preset, checked against its
# document in save_presets_spec.rb).
require File.expand_path('../../../bin/synths/house_organ.rb', __dir__)
require File.expand_path('../../../bin/save_presets.rb', __dir__)

RSpec.describe('bin/synths/house_organ.rb') do
  after { MB::Sound.rewind }

  ORGAN_BASSLINE = [[33, 0, 0.12], [33, 0.24, 0.36], [45, 0.36, 0.48], [36, 0.6, 0.72], [43, 0.84, 0.96]].freeze
  ORGAN_CHORDS = [[[45, 48, 52], 0, 0.45], [[43, 47, 50], 0.5, 0.95]].flat_map { |ns, a, b| ns.map { |n| [n, a, b] } }.freeze

  # The organ at the library's level, as its preset plays.
  def organ(notes, seconds = 1.0, **knobs)
    notes = patch_notes(*notes.map { |n, a, b| [n, a, b, 0.8] })
    MB::Sound.with_seed(0) { render_patch(MB::Sound.library_level(MB::Sound.house_organ(notes, **knobs), :house_organ), seconds)[0] }
  end

  def amped(dry, amp, **options)
    input = MB::Sound::ArrayInput.new(data: [dry])
    render_patch(MB::Sound.organ_amp(input, amp, **options), dry.length / 48000.0)[0]
  end

  def lufs(x) = MB::Sound.loudness([x, x], sample_rate: 48000).lufs

  # The spectra of +x+'s windows (4096 samples, half overlapped).
  def spectra(x)
    w = Numo::DFloat.new(4096).seq.then { |i| 0.5 - 0.5 * Numo::NMath.cos(i * 2 * Math::PI / 4096) }
    (0..(x.length - 4096) / 2048).map { |k| MB::Sound.real_fft(Numo::DFloat.cast(x[(k * 2048)...(k * 2048 + 4096)]) * w) }
  end

  # [rough, bright] of +wet+ in dB: the power no filter of +dry+ explains,
  # and the power over 2 kHz, against the whole.
  def measures(dry, wet)
    a, b = [dry, wet].map { |x| spectra(x[0...[dry.length, wet.length].min]) }
    pxx = a.map { |s| s.abs**2 }.sum
    pyy = b.map { |s| s.abs**2 }.sum
    pxy = a.zip(b).map { |s, t| s.conj * t }.sum
    # (over 200 Hz, where the amps' low cuts don't move the whole)
    from, high = [200, 2000].map { |f| (f * 4096 / 48000.0).ceil }
    whole = pyy[from..].sum
    [(pyy - pxy.abs**2 / (pxx + 1e-12))[from..].sum, pyy[high..].sum].map { |v| 10 * Math.log10(v / whole) }
  end

  { 'the bassline' => ORGAN_BASSLINE, 'chords' => ORGAN_CHORDS }.each do |part, notes|
    it "goes from gentle to screaming, rougher and brighter at every step, on #{part}" do
      dry = organ(notes)
      rough, bright = MB::Sound::ORGAN_AMPS.keys.map { |name| measures(dry, amped(dry, name)) }.transpose
      expect(rough.each_cons(2).map { |a, b| b - a }).to all(be > 0.8), rough.inspect
      expect(bright.each_cons(2).map { |a, b| b - a }).to all(be > 1.0), bright.inspect
    end
  end

  it 'gets rougher as the drive goes up, giving back most of its 24 dB' do
    dry = organ(ORGAN_CHORDS)
    MB::Sound::ORGAN_AMPS.each_key do |name|
      outs = [0.25, 1.0, 4.0].map { |drive| amped(dry, name, drive: drive) }
      rough = outs.map { |y| measures(dry, y)[0] }
      expect(rough).to eq(rough.sort), "#{name} #{rough.inspect}"
      expect(rough.last - rough.first).to be > 3, name.to_s
      levels = outs.map { |y| lufs(y) }
      expect(levels.max - levels.min).to be < 8, "#{name} #{levels.inspect}" # (16 times the drive: 24 dB)
      expect(levels[1]).to be_within(4).of(lufs(dry)), "#{name} #{levels.inspect}, dry #{lufs(dry)}"
    end
  end

  it 'adds grit at the zero crossings, more with the amount, and none at 0' do
    dry = organ(ORGAN_BASSLINE)
    gritty = ->(amount) { render_patch(MB::Sound.organ_grit(MB::Sound::ArrayInput.new(data: [dry]), amount: amount), dry.length / 48000.0)[0] }
    clean, some, more = [0.0, 0.1, 0.4].map { |a| gritty.(a) }
    brights = [clean, some, more].map { |y| measures(dry, y)[1] }
    expect(brights[0]).to be_within(0.5).of(measures(dry, dry)[1])
    expect(brights[1]).to be > brights[0] + 3
    expect(brights[2]).to be > brights[1] + 3
    expect(lufs(some)).to be_within(0.5).of(lufs(dry))
  end

  it 'reads every knob: turning one changes the sound' do
    plain = organ(ORGAN_BASSLINE)
    MB::Sound::HOUSE_ORGANS[:house_organ][:knobs].each do |knob, (default, range, _about)|
      [range.begin, range.end].each do |other|
        diff = rms_db(organ(ORGAN_BASSLINE, knob => other) - plain) - rms_db(plain)
        expect(diff).to be > -50, "#{knob} #{default} -> #{other}"
      end
    end
    expect { MB::Sound.house_organ(patch_notes([45, 0, 0.1]), drawbars: 1) }.to raise_error(ArgumentError, /no knob :drawbars \(bars, perc/)
  end

  it 'rings the percussive overtone longer with perc_decay, and leaves the held tone alone' do
    note = [[45, 0, 0.9]]
    sixth = ->(x, at) { # (the level of harmonic 6 of A2, 100 ms from +at+)
      s = Numo::DFloat.cast(x[(at * 48000).round...((at * 48000).round + 4800)])
      t = Numo::DFloat.new(4800).seq * (2 * Math::PI * 660 / 48000)
      20 * Math.log10(Math.hypot((s * Numo::NMath.cos(t)).sum, (s * Numo::NMath.sin(t)).sum) + 1e-9)
    }
    short, long = [0.12, 0.4].map { |d| organ(note, perc_decay: d) }
    expect(sixth.(long, 0.05) - sixth.(short, 0.05)).to be > 4
    expect(sixth.(long, 0.7)).to be_within(0.2).of(sixth.(short, 0.7))
    # (the overtone is harmonic 6 with a little 18: a twelfth sounds an octave higher)
    spectrum = MB::Sound.real_fft(Numo::DFloat.cast((long - short)[4800...9600])).abs
    peak = ->(hz) { bin = (hz / 10.0).round; spectrum[(bin - 2)..(bin + 2)].max }
    expect(20 * Math.log10(peak.(1320) / peak.(660))).to be < -30
    expect(20 * Math.log10(peak.(1980) / peak.(660))).to be_within(2).of(-22)
  end
end
