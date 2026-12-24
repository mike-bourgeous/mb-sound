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
    %i[hypno_pluck].each do |name|
      range = MB::Sound::CLUB_VOICES.fetch(name)[:knobs][:drive][1]
      home = rms_db(level(name))
      expect(rms_db(level(name, drive: range.end))).to be_within(5).of(home), name.to_s
      expect(rms_db(level(name, drive: range.begin))).to be_within(6).of(home), name.to_s
    end
  end

  it 'rounds the peaks of a chord whose strikes line up' do
    %i[hypno_pluck].each do |name|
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

  # (its filter once rose to open and stayed open, so only the first note of
  # a line was dark)
  it 'darkens the hoover\'s dive on every note, touching or not' do
    line = MB::Sound.events([0r, 1 / 4r, 62, 0.8], [1 / 4r, 1 / 4r, 65, 0.8], [1 / 2r, 1 / 4r, 62, 0.8], length: 1r)
    open, dark = [0.0, 1.0].map { |d|
      data = MB::Sound.with_seed(0) { MB::Sound.rewind; render_patch(MB::Sound.preset(:hoover, midi: MB::Sound::Notes.new(line), dark: d, dive: 7.0, fall: 0.27), 1.5) }
      Numo::DFloat.cast(data[0])
    }
    [0.0, 0.5, 1.0].each { |at| expect(above(seconds(dark, at + 0.01, at + 0.06), 2000)).to be < above(seconds(open, at + 0.01, at + 0.06), 2000) - 6, "#{at} s" }
  end
end
