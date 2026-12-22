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
    %i[organ_bass log_drum hypno_pluck].each do |name|
      range = MB::Sound::CLUB_VOICES.fetch(name)[:knobs][:drive][1]
      home = rms_db(level(name))
      expect(rms_db(level(name, drive: range.end))).to be_within(5).of(home), name.to_s
      expect(rms_db(level(name, drive: range.begin))).to be_within(6).of(home), name.to_s
    end
  end

  it 'rounds the peaks of a chord whose strikes line up' do
    %i[donk organ_bass hypno_pluck].each do |name|
      expect(level(name, [48, 55, 63, 70]).abs.max / level(name, [48]).abs.max).to be < 2.5, name.to_s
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
