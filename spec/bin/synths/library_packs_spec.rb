# What every sound of the library packs (bin/save_presets.rb's
# LIBRARY_PATCH_TABLES after the song voices) keeps on a track, and the
# levels of the ones whose knobs would otherwise be volume knobs.  Each
# table's own spec has its sounds' playing.
require_relative '../../support/library_pack_sounds'

RSpec.describe('the library packs', :aggregate_failures) do
  after { MB::Sound.rewind }

  # The level in dB of a chord or note of +name+, held for half a second.
  def level(name, notes = [36], velocity: 0.8, **knobs)
    clip = MB::Sound.events(*notes.map { |n| [0r, 1 / 4r, n, velocity] }, length: 1r)
    data = MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.preset(name, midi: MB::Sound::Notes.new(clip), **knobs), 0.5) }
    Numo::DFloat.cast(data[0])
  end

  # One in sixteen here; library_packs_slow_spec.rb plays them all.
  LibraryPackSounds.names.each_with_index.select { |_, i| (i % 16).zero? }.each do |name, _|
    include_examples 'a pack sound on a track', name
  end

  # (the dulcimer stopped its player: Tee::BranchBufferOverflow)
  include_examples 'a pack sound after its clip', :hammered_dulcimer

  it 'keeps drive from being a volume knob' do
    %i[organ_bass hypno_pluck].each do |name|
      range = MB::Sound::CLUB_VOICES.fetch(name)[:knobs][:drive][1]
      home = rms_db(level(name))
      expect(rms_db(level(name, drive: range.end))).to be_within(5).of(home), name.to_s
      expect(rms_db(level(name, drive: range.begin))).to be_within(6).of(home), name.to_s
    end
  end

  it 'rounds the peaks of a chord whose strikes line up' do
    %i[organ_bass club_organ hypno_pluck].each do |name|
      expect(level(name, [48, 55, 63, 70]).abs.max / level(name, [48]).abs.max).to be < 2.5, name.to_s
    end
  end

  it 'blends the bamboo flute from clear to windy at one loudness' do
    treble = ->(x) { rms_db(x[1..] - x[0..-2]) - rms_db(x) }
    [0.3, 0.8].each do |vel|
      levels = [0.0, 0.5, 1.0].map { |b| rms_db(level(:bamboo_flute, [69], velocity: vel, blend: b)) }
      expect(levels.max - levels.min).to be < 1.5, "velocity #{vel}: #{levels}"
    end
    plays = [0.0, 0.25, 0.5, 0.75, 1.0].map { |b| level(:bamboo_flute, [69], blend: b) }
    expect(plays.map(&treble).each_cons(2)).to all(satisfy { |a, b| b > a })
  end

  it 'gives the foghorn a rougher top on the bands knob, at one loudness' do
    treble = ->(x) { rms_db(x[1..] - x[0..-2]) - rms_db(x) }
    [2.0, 16.0].each do |drive|
      a, b = [0.0, 1.0].map { |x| rms_db(level(:foghorn, [29], bands: x, width: 0.0, drive: drive)) }
      expect(b).to be_within(1.5).of(a), "drive #{drive}"
    end
    one, split = [0.0, 1.0].map { |b| level(:foghorn, [29], bands: b, width: 0.0) }
    expect(treble.(split)).to be > treble.(one) + 3
  end

  it 'holds more of each pulse as the tension pulse\'s curve rises' do
    levels = [-1.0, 0.0, 1.0].map { |c| rms_db(level(:tension_pulse, [38], curve: c)) }
    expect(levels.each_cons(2)).to all(satisfy { |a, b| b > a + 1 })
  end

  it 'plays the plain organ\'s bright wave at the harmonic it is asked for' do
    power = ->(x, n) {
      p = Numo::Pocketfft.rfft(x * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(x.length).seq * (2 * Math::PI / x.length)))).abs
      bin = (n * 440 * 2**((36 - 69) / 12.0) * x.length / 48_000).round
      p[(bin - 2)..(bin + 2)].max
    }
    without = level(:club_organ, [36], mix: 0.0, cutoff: 6000.0)
    [4, 6, 8].each do |u|
      with = level(:club_organ, [36], upper: u.to_f, mix: 0.5, cutoff: 6000.0)
      # (a triangle has no even harmonics, and a wave lower down would bring
      # its own overtones to the asked one)
      expect(power.(with, u)).to be > power.(without, u) * 10, u.to_s
      (2...u).step(2) { |n| expect(power.(with, n)).to be < power.(with, u) * 0.05, "#{u}: #{n}" }
    end
    expect(level(:club_organ, [36], upper: 5.6)).to eq(level(:club_organ, [36], upper: 6.0))
  end

  # (vary: 0, or a key's own quill counts too)
  it 'opens the harpsichord\'s quill over the whole knob' do
    treble = ->(x) { rms_db(x[1..] - x[0..-2]) - rms_db(x) }
    leather, home, hard = [0.0, 0.6, 1.0].map { |b| treble.(level(:harpsichord, [60], vary: 0.0, bright: b)) }
    expect(home).to be > leather + 6
    expect(hard).to be > home
    expect(rms_db(level(:harpsichord, [60], vary: 0.0, bright: 1.0) - level(:harpsichord, [60], vary: 0.0, bright: 0.8))).to be > -60
  end

  # The share of a play's power above +hz+, in dB.
  def above(x, hz)
    p = Numo::Pocketfft.rfft(x)
    p = p.real**2 + p.imag**2
    10 * Math.log10(p[((hz * x.length / 48_000.0).round)..].sum / p.sum + 1e-12)
  end

  it 'strikes the steel pan without noise, whatever its tap' do
    [0.0, 1.0].each { |t| expect(above(level(:steel_pan, [62], thunk: t), 6000)).to be < -45 }
  end

  it 'keeps the dub chord\'s drive among its lower harmonics' do
    expect(above(level(:dub_chord, [57, 60, 64], echo: 0.0), 5000)).to be < -30
  end

  it 'breathes through the whole chant lead note on its breath knob, to a whisper' do
    share = [0.0, 0.5, 1.0].map { |b|
      x = seconds(level(:chant_lead, [62], breath: b), 0.2, 0.45)
      # (a saw repeats each period; air doesn't)
      period = (48_000 / (440 * 2**((62 - 69) / 12.0)) * 2).round
      a, c = x[0...-period], x[period..]
      rms_db(a - c) - rms_db(x)
    }
    expect(share.each_cons(2)).to all(satisfy { |a, b| b > a })
    expect(share.last).to be > share.first + 6
  end

  it 'moves the color stab slowly through the middle of its color knob' do
    at = [0.0, 0.4, 0.6, 1.0].map { |c| level(:color_stab, [53, 56, 60], color: c) }
    apart = at.each_cons(2).map { |x, y| rms_db(x - y) }
    expect(apart[1]).to be < apart[0] - 6
    expect(apart[1]).to be < apart[2] - 6
  end

  # (three slow sweeps at one speed pulsed the level near 4 Hz)
  it 'sweeps the string machine\'s three delays at three slow speeds' do
    rates = MB::Sound.string_ensemble(MB::Sound.silence(1)).graph.grep(MB::Sound::Tone).map { |t| t.frequency.to_f }.uniq
    expect(rates.count { |r| r < 1 }).to eq(3), rates.inspect
  end

  # (its filter rose to open and stayed open, so only the first note of a
  # line was dark, and he would have compared the same sound twice)
  it 'gives him hoover versions that differ on every note, touching or not' do
    require_relative '../../../bin/synths/pack_picks'
    line = MB::Sound.events([0r, 1 / 4r, 62, 0.8], [1 / 4r, 1 / 4r, 65, 0.8], [1 / 2r, 1 / 4r, 62, 0.8], length: 1r)
    plays = { plain: nil, hoover_glide: 0, hoover_dark: 0, hoover_both: 0 }.to_h { |n, pick|
      data = MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(pick ? MB::Sound.pack_pick(MB::Sound::Notes.new(line), n) : MB::Sound.preset(:hoover, midi: MB::Sound::Notes.new(line)), 1.5) }
      [n, Numo::DFloat.cast(data[0])]
    }
    [0.0, 0.5, 1.0].each do |at|
      strike = plays.transform_values { |x| seconds(x, at + 0.01, at + 0.06) }
      strike.to_a.combination(2) { |(a, x), (b, y)| expect(rms_db(x - y) - rms_db(x)).to be > -20, "#{a} and #{b} at #{at} s" }
    end
  end
end
