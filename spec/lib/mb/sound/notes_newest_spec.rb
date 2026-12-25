# What the newest note says, for what a track's notes share (Notes::Newest; the
# maintainer, 2026-12-24: "whatever the most recent event was").
RSpec.describe(MB::Sound::Notes::Newest, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }

  # The values of +word+ over half a second at 48 kHz, read +size+ samples at a time.
  def values(word, events, mono: false, size: 800)
    n = MB::Sound::Notes.new(MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events)), sustain: false).newest(word, mono: mono)
    Numo::SFloat.hstack(Array.new((24000.0 / size).ceil) { n.sample(size).dup })[0...24000]
  end

  # The value +ms+ milliseconds in, to 7-bit steps.
  def at(v, ms) = v[(ms * 48).round].round(2)

  let(:three) {
    [ev.note_on(48, 0.9, time: 0.05r), ev.note_on(60, 0.4, time: 0.1r), ev.note_on(55, 0.6, time: 0.15r), ev.note_off(55, time: 0.2r), ev.note_off(60, time: 0.25r), ev.note_off(48, time: 0.3r)]
  }

  it 'follows the newest note, and a release moves nothing' do
    v = values(:velocity, three)
    expect([at(v, 80), at(v, 130), at(v, 180), at(v, 230), at(v, 280), at(v, 400)]).to eq([0.9, 0.4, 0.6, 0.6, 0.6, 0.6])
    k = values(:key, three)
    expect([at(k, 80), at(k, 130), at(k, 180), at(k, 230), at(k, 280), at(k, 400)]).to eq([-1.0, 0.0, -0.42, -0.42, -0.42, -0.42])
  end

  it 'follows the note that sounds on one voice: letting go returns to the key still held' do
    k = values(:key, three, mono: true)
    expect([at(k, 180), at(k, 230), at(k, 280), at(k, 400)]).to eq([-0.42, 0.0, -1.0, -1.0])
  end

  it 'is an open gate while any note is held' do
    g = values(:gate, three)
    expect([at(g, 20), at(g, 80), at(g, 180), at(g, 280), at(g, 350)]).to eq([0.0, 1.0, 1.0, 1.0, 0.0])
  end

  it 'takes the key pressure moved last, of whichever key, and a new key leaves it' do
    list = [ev.note_on(48, 0.9, time: 0.05r), ev.note_on(60, 0.4, time: 0.06r), ev.poly_pressure(48, 0.8, time: 0.1r), ev.poly_pressure(60, 0.3, time: 0.15r),
            ev.note_on(62, 0.4, time: 0.2r), ev.note_off(60, time: 0.25r)]
    v = values(:pressure, list)
    expect([at(v, 130), at(v, 180), at(v, 230), at(v, 280)]).to eq([0.8, 0.3, 0.3, 0.3])
    # (one voice: each note has its own)
    expect(at(values(:pressure, list, mono: true), 230)).to eq(0.0)
  end

  it 'takes the highest note of a chord, in whatever order its notes came' do
    chord = [[48, 0.9], [60, 0.4], [55, 0.6]].map { |n, v| ev.note_on(n, v, time: 0.05r) }
    chord.permutation.each do |list|
      expect(at(values(:velocity, list), 100)).to eq(0.4)
      expect(at(values(:key, list), 100)).to eq(0.0)
    end
  end

  it 'moves smoothly, as a controller, and alike at any buffer size' do
    %i[velocity key gate].each do |word|
      v = values(word, three)
      expect(v.diff.abs.max).to be < 0.01
      [1, 37, 1000].each { |size| expect((values(word, three, size: size) - v).abs.max).to be < 1e-5 }
    end
  end
end
