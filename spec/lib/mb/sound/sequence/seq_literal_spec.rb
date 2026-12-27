# Clips without a recipe as Ruby (clip-editor-2; the maintainer's "seq when
# possible"): seq(...) when the notes fit one (Sequence::SeqLiteral), else
# events(...) with note names; either loads back (graph documents and
# Ruby) to the same clip and prints the same text again.  The random edit
# walk in note_edit_spec.rb sweeps the same round trip over edited clips.
RSpec.describe(MB::Sound::Sequence::SeqLiteral) do
  let(:s) { MB::Sound }
  let(:riff) { s.seq(s::C3, s::E3, s::G3, s::B3, s::C4, s::B3, s::G3, s::E3).n8.loop }

  # The text of +clip+ (a literal: no recipe), checked to load back the
  # same through the document loader and Ruby and to print the same again.
  def text_of(clip)
    text = clip.to_ruby
    [MB::Sound::GraphIO.load(text), MB::Sound.module_eval(text)].each do |back|
      expect(back.events).to eq(clip.events), text
      expect([back.length, back.looping?, back.seed, back.align]).to eq([clip.length, clip.looping?, clip.seed, clip.align]), text
      expect(back.to_ruby).to eq(text)
    end
    text
  end

  # A clip of +rows+ without a recipe (as a capture or Clip.new makes;
  # a typed events(...) call prints as typed).
  def lit(*rows, **opts) = MB::Sound::GraphNode::Recipe.quietly { s.events(*rows, **opts) }

  it 'prints edited one-note-at-a-time clips as seq(...): default lengths, rests, marks, velocities, loops' do
    expect(text_of(riff.edit(velocity: 0.9, notes: 2))).to eq('seq(C3, E3, G3.n8.vel(0.9), B3, C4, B3, G3, E3, key: :c).n8.loop')
    expect(text_of(riff.edit(lengthen: -1/16r, notes: 3))).to eq('seq(C3, E3, G3, B3.n16, Rest.n16, C4, B3, G3, E3, key: :c).n8.loop')
    expect(text_of(riff.edit(:delete, notes: 0).edit(accent: true, notes: 0))).to eq('seq(Rest, !E3, G3, B3, C4, B3, G3, E3, key: :c).n8.loop')
    expect(text_of(riff.edit(slide: true, notes: 4))).to eq('seq(C3, E3, G3, B3, ~C4, B3, G3, E3, key: :c).n8.loop')
    expect(text_of(riff.edit(velocity: 0.5))).to eq('seq(C3, E3, G3, B3, C4, B3, G3, E3, key: :c).n8.vel(0.5).loop')
    expect(text_of(riff.edit(flam: true, notes: 1).named(:riff_v2))).to eq('seq(C3, E3.flam, G3, B3, C4, B3, G3, E3, key: :c).n8.loop.named(:riff_v2)')
  end

  it 'writes lengths as divisions, dotted, triplet, double dotted, or len on a 128th or 96th grid' do
    expect(text_of(lit([0r, 3/16r, 48, 0.75], [3/16r, 1/16r, 52, 0.75], [1/4r, 1/12r, 55, 0.75], [1/3r, 7/32r, 57, 0.75], [9/16r, 5/16r, 59, 0.75], length: 1r)))
      .to eq('seq(C3.n8.d, E3, G3.n8.t, A3.n8.dd, Rest.n64.t, B3.len(5/16r), Rest.n8, key: nil).n16.legato(1)') # (A3 ends at 53/96; the default: the shortest of the most common; key: nil: events(...) clips are atonal, a seq of notes without key: written in C, Sequence::Keyed)
    expect(described_class.length_calls(1/3r)).to eq([[:n2], [:t]])
    expect(described_class.length_calls(1/5r)).to eq([[:n5]])
    expect(described_class.length_calls(5/16r)).to eq([[:len, 5/16r]])
    expect(described_class.length_calls(1/512r)).to be_nil
  end

  it 'keeps slides (into a rest too), probabilities, conditions, fills, pitch marks, seeds, and launch alignment' do
    c = s.seq(s::C3, (~s::E3), s::G3.chance(0.5), s::A3.every(2, from: 2), s::B3.fill(:big).pitch(2), s::C4.slide(3/2r), s::D4, s::Rest, s::E4.slide, s::Rest).n8
    expect(text_of(c.loop(seed: 3, align: :launch).edit(transpose: 12, notes: 0)))
      .to eq('seq(C4, ~E3, G3.chance(0.5), A3.every(2, from: 2), B3.fill(:big).pitch(2.0), C4.slide(3/2r), D4, Rest, ~E4, Rest, seed: 3, key: :c).n8.loop(align: :launch)')
  end

  it 'prints events(...) with note names when the notes overlap, start early, or stack, or values are not notes' do
    overlap = riff.edit(move: 1/16r, notes: 3)
    expect(text_of(overlap)).to start_with('events(').and include('[7/16r, 1/8r, B3, 0.75]')
    expect(text_of(riff.edit(move: -1/128r, notes: 0))).to start_with('events(').and include('[-1/128r, 1/8r, C3, 0.75]')
    expect(text_of(lit([0r, 1/4r, 48, 0.75], [0r, 1/4r, 52, 0.75], length: 1/4r))).to eq('events([0r, 1/4r, C3, 0.75], [0r, 1/4r, E3, 0.75], length: 1/4r)')
    # (semitone offsets: numbers throughout, as Clip#to_s prints them)
    expect(text_of(lit([0r, 1/8r, 0, 0.75], [1/8r, 1/8r, 60, 0.75], length: 1/4r))).to eq('events([0r, 1/8r, 0, 0.75], [1/8r, 1/8r, 60, 0.75], length: 1/4r)')
    expect(text_of(lit([0r, 1/8r, 48, 0.75, { reverse: true }], length: 1/4r))).to start_with('events(')
    expect(text_of(lit([0r, 1/8r, 48, 0.75], length: 1/4r, performed: true))).to start_with('events(')
    expect(text_of(lit([0r, 1/8r, 48, 0.75], length: 1/4r, controls: { cc1: [[0r, 0.5]] }))).to start_with('events(')
    expect(text_of(lit([0r, 1/8r, 48.5, 0.75], length: 1/4r))).to eq('events([0r, 1/8r, 48.5, 0.75], length: 1/4r)')
    expect(text_of(lit([0r, 1/2r, 48, 0.75], length: 1/4r))).to start_with('events(') # (past the end)
  end

  it 'reads Notes in events rows as their numbers, and older documents with numbers as before' do
    expect(lit([0r, 1/8r, s::C3, 0.75], [1/8r, 1/8r, s::Note.new('A4+20'), 0.75], length: 1/4r).events.map(&:value)).to eq([48, 69.2])
    old = "graph 24\nevents([0r, 1/8r, 48, 0.75], [1/8r, 1/8r, 52, 0.75], length: 1/2r, loop: true)\n"
    back = MB::Sound::GraphIO.load(old)
    expect(back.events.map(&:value)).to eq([48, 52])
    expect(back.to_ruby).to eq('events([0r, 1/8r, 48, 0.75], [1/8r, 1/8r, 52, 0.75], length: 1/2r, loop: true)') # (a typed call prints as typed)
    expect(back.edit(velocity: 0.9, notes: 1).to_ruby).to eq('seq(C3, E3.n8.vel(0.9), Rest.n4, key: nil).n8.legato(1).loop') # (atonal, as the events were)
    expect(MB::Sound::GraphIO.since?(MB::Sound::GraphIO::FORMAT, :seq_literals)).to eq(true)
  end
end
