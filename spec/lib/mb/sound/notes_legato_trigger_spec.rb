# Notes#trigger(legato: true) (melodic-808-1): the trigger without legato
# note-ons, so slides and overlapping notes glide on without a new strike
# (the melodic 808's strikes).
RSpec.describe(MB::Sound::Notes::LegatoTrigger, :check_shared) do
  let(:ev) { MB::Sound::MIDI::Event }

  def notes_for(*events)
    MB::Sound::Notes.new(MIDIListSource.new(events, ev.cc(99, 0, time: 1000r)))
  end

  # The [sample, value] pairs of +node+'s impulses over +buffers+ buffers of
  # +size+, calling +before+ with the buffer index before each.
  def hits(node, buffers: 60, size: 800, before: nil)
    out = []
    buffers.times do |k|
      before&.call(k)
      b = node.sample(size)
      break unless b
      b.to_a.each_with_index { |x, i| out << [k * size + i, x] if x > 0 }
    end
    out
  end

  it 'leaves out note-ons that start while another note is held' do
    v = notes_for(
      ev.note_on(40, 1.0), ev.note_on(43, 0.5, time: 1/10r), ev.note_off(40, time: 2/10r), ev.note_off(43, time: 3/10r),
      ev.note_on(45, 0.75, time: 4/10r), ev.note_off(45, time: 5/10r),
      # (touching: a note-off and the next note-on at one time is not legato)
      ev.note_on(47, 0.25, time: 5/10r), ev.note_off(47, time: 6/10r)
    )
    expect(v.trigger(legato: true)).to be_a(described_class)
    expect(v.trigger(legato: true)).to equal(v.trigger(legato: true))
    expect(hits(v.trigger(legato: true))).to eq([[0, 1.0], [19200, 0.75], [24000, 0.25]])
    expect(hits(notes_for(ev.note_on(40, 1.0), ev.note_on(43, 0.5, time: 1/10r)).trigger).length).to eq(2) # (#trigger keeps both)
  end

  it 'leaves out note-ons marked legato, as a mono Synth lane gets them' do
    v = notes_for(ev.note_on(40, 1.0, time: 1/10r).with(legato: true), ev.note_off(40, time: 15/100r), ev.note_on(43, 1.0, time: 2/10r), ev.note_off(43, time: 3/10r))
    expect(hits(v.trigger(legato: true))).to eq([[9600, 1.0]])

    # A slide in a clip on a mono Synth: E1 and G1 strike, the slid A1
    # (a legato note-on on the lane) doesn't
    clip = MB::Sound.seq(MB::Sound::E1.n4, (~MB::Sound::G1).n4, MB::Sound::A1.n4)
    strikes = hits(MB::Sound.synth(clip, voices: 1) { |lane| lane.trigger(legato: true) }, buffers: 80)
    expect(strikes.map(&:first)).to eq([0, 24000]) # (quarters at 120 BPM)
    expect(hits(MB::Sound.synth(clip, voices: 1) { |lane| lane.trigger }, buffers: 80).map(&:first)).to eq([0, 24000, 48000])
  end

  it 'forgets held notes at a choke or all notes off' do
    v = notes_for(ev.note_on(40, 1.0), ev.choke(40, time: 1/10r), ev.note_on(43, 1.0, time: 2/10r), ev.cc(123, 0, time: 3/10r), ev.note_on(45, 1.0, time: 4/10r))
    expect(hits(v.trigger(legato: true)).map(&:first)).to eq([0, 9600, 19200])
  end

  it 'counts a note sounding at a content jump as held' do
    e = MB::Sound::Sequence::Event
    clip = MB::Sound::Sequence::Clip.new([e.new(start: 0r, length: 1r, value: 40, velocity: 1.0), e.new(start: 1/2r, length: 1/4r, value: 43, velocity: 1.0)], length: 2r)
    v = clip.notes
    src = v.stream.source
    # (from 2.33 s nothing is held; the seek back into note 40 chases it, so
    # 43, which overlaps it, gives no strike)
    expect(hits(v.trigger(legato: true), buffers: 200, before: ->(k) { src.seek(1/2r) if k == 140 })).to eq([[0, 1.0]])
  end
end
