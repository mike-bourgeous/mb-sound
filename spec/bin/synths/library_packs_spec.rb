# What every sound of the library packs (bin/save_presets.rb's
# LIBRARY_PATCH_TABLES after the song voices) keeps on a track, and the
# levels of the ones whose knobs would otherwise be volume knobs.  Each
# table's own spec has its sounds' playing.
require_relative '../../support/library_pack_sounds'

RSpec.describe('the library packs', :aggregate_failures) do
  after { MB::Sound.rewind }

  # The level in dB of a chord or note of +name+, held for half a second.
  def level(name, notes = [36], **knobs)
    clip = MB::Sound.events(*notes.map { |n| [0r, 1 / 4r, n, 0.8] }, length: 1r)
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
    %i[organ_bass hypno_pluck].each do |name|
      expect(level(name, [48, 55, 63, 70]).abs.max / level(name, [48]).abs.max).to be < 2.5, name.to_s
    end
  end

  it 'blends the bamboo flute from clear to windy at one loudness' do
    treble = ->(x) { rms_db(x[1..] - x[0..-2]) - rms_db(x) }
    plays = [0.0, 0.25, 0.5, 0.75, 1.0].map { |b| level(:bamboo_flute, [69], blend: b) }
    levels = plays.map { |x| rms_db(x) }
    expect(levels.max - levels.min).to be < 1.5
    expect(plays.map(&treble).each_cons(2)).to all(satisfy { |a, b| b > a })
  end

  it 'gives the foghorn a rougher top on the bands knob, at one loudness' do
    treble = ->(x) { rms_db(x[1..] - x[0..-2]) - rms_db(x) }
    one, split = [0.0, 1.0].map { |b| level(:foghorn, [29], bands: b, width: 0.0) }
    expect(rms_db(split)).to be_within(1.5).of(rms_db(one))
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
    [4.0, 6.0, 8.0].each do |u|
      with, without = [0.5, 0.0].map { |m| level(:club_organ, [36], upper: u, mix: m, cutoff: 6000.0) }
      # (a triangle has no even harmonics)
      expect(power.(with, u)).to be > power.(without, u) * 10, u.to_s
    end
  end

  it 'opens the harpsichord\'s quill over the whole knob' do
    treble = ->(x) { rms_db(x[1..] - x[0..-2]) - rms_db(x) }
    leather, home, hard = [0.0, 0.6, 1.0].map { |b| treble.(level(:harpsichord, [60], bright: b)) }
    expect(home).to be > leather + 6
    expect(hard).to be > home
    expect(rms_db(level(:harpsichord, [60], bright: 1.0) - level(:harpsichord, [60], bright: 0.8))).to be > -60
  end
end
