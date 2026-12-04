# Stream transforms that count played notes (signal events: detections as a clock):
# divide (a clock divider), euclid (a Euclidean pattern over notes), step
# (a step sequencer clocked by the notes).
RSpec.describe(MB::Sound::MIDI::Transform::Counted, :aggregate_failures) do
  after { MB::Sound.rewind }

  let(:clock) { MB::Sound.seq(*[60] * 8).n8 }

  def ons(stream)
    MB::Sound::MIDI::Stream.for(stream).reader.events(0r, 10r).select(&:note_on?)
  end

  it 'divide keeps every nth note' do
    expect(ons(clock.stream.divide(3)).map(&:time)).to eq(ons(clock.stream).values_at(0, 3, 6).map(&:time))
    expect(ons(clock.stream.divide(3, phase: 1)).length).to eq(3)
  end

  it 'euclid keeps the notes on a Euclidean pattern counted over notes' do
    times = ons(clock.stream).map(&:time)
    expect(ons(clock.stream.euclid(3, 8)).map(&:time)).to eq(times.values_at(0, 3, 6))
  end

  it 'step plays the next note of a list at each note' do
    notes = ons(clock.stream.step(MB::Sound::C3, nil, 64)).map(&:note)
    expect(notes).to eq([48, 64, 48, 64, 48]) # (steps 1, 4, and 7 are silent)
  end

  it 'keeps counting through every reader of the stream once' do
    s = clock.stream.divide(2)
    a = MB::Sound::MIDI::Stream.for(s).reader
    b = MB::Sound::MIDI::Stream.for(s).reader
    expect(a.events(0r, 10r).select(&:note_on?).length).to eq(4)
    expect(b.events(0r, 10r).select(&:note_on?).length).to eq(4)
  end
end
