# What moves notes by a few ms, or onto a grid, keeps how they meet: the gap is
# all that says "struck", over MIDI too (the maintainer, 2026-12-27; of 64
# strikes a live humanize left 47, and of 47 a quantize 16).
RSpec.describe('the gaps between notes', :aggregate_failures) do
  m = MB::Sound

  before { m.bpm(120) }
  after { m.rewind }

  # 16 sixteenths as played, up to 4.5 ms off the grid, each let go +gap+
  # whole notes before the next (0: on it; less: after it), as a loop.
  def self.played(gap)
    r = Random.new(5)
    on = Array.new(16) { |i| [i / 16r + r.rand(-9..9) / 4000r, 0r].max }
    MB::Sound.events(*on.each_with_index.map { |s, i| [s, (on[i + 1] || 1r) - s - gap, [36, 38, 43, 41][i % 4], 0.8] }).loop
  end

  # How many of the notes of nearly eight cycles (or two) strike in one voice
  # (it stops between two notes: a humanized loop plays its next first one early).
  def strikes(source, blocks: 460)
    MB::Sound.rewind
    g = MB::Sound.synth(source, voices: 1) { |v| v.trigger(legato: true) }
    (0...blocks).sum { g.sample(800).gt(0).count_true }
  end

  lines = {
    'a plain line' => -> { m.seq(m::C2, m::D2, m::G2, m::F2).n16.loop }, 'a joined line' => -> { m.seq(m::C2, m::D2, m::G2, m::F2).n16.legato(1).loop },
    'an overlapping line' => -> { m.seq(m::C2, m::D2, m::G2, m::F2).n16.legato(1.1).loop }, 'a slide' => -> { m.seq(m::C2, ~m::D2, m::G2, m::F2).n16.loop },
    'played notes 2 ms apart' => -> { played(1 / 1000r) }, 'played notes that touch' => -> { played(0r) }, 'played notes that overlap' => -> { played(-1 / 1000r) },
  }
  groove = m.groove_template(16, offsets: [0r, 1 / 200r, -1 / 200r, 1 / 100r])
  moves = {
    humanize: ->(x) { x.humanize(seed: 3) }, wide: ->(x) { x.humanize(20.ms, seed: 3) }, quantize: ->(x) { x.quantize(16) }, half: ->(x) { x.quantize(16, amount: 0.5) },
    ends: ->(x) { x.quantize(16, ends: true) }, swing: ->(x) { x.swing(0.62) }, groove: ->(x) { x.groove(groove) },
  }

  lines.each do |name, line|
    it "stay in #{name}, whatever moves it" do
      own = strikes(instance_exec(&line))
      moves.each do |move, f|
        expect(strikes(f.(instance_exec(&line)))).to eq(own), "clip #{move}"
        live = strikes(f.(instance_exec(&line).stream))
        # (two notes a live grid moves to one step are one strike: notes only
        # go later there)
        merged = name.include?('2 ms') && %i[quantize ends groove].include?(move)
        merged ? expect(live).to(be_between(own * 0.8, own), "stream #{move}: #{live} of #{own}") : expect(live).to(eq(own), "stream #{move}")
      end
    end
  end

  def played(gap) = self.class.played(gap)

  it 'stay where a parameter moves the amount' do
    amount = m.seq(0.3, 0.7).n2.loop
    own = strikes(played(1 / 1000r))
    expect(strikes(played(1 / 1000r).quantize(16, amount: amount))).to eq(own)
    expect(strikes(played(1 / 1000r).humanize(m.seq(0.002, 0.02).n2.loop, seed: 2))).to eq(own)
  end

  # A stream learns of the next note when it comes: where that is on a read's
  # first sample, with no delay of its own, and the end before it was delayed
  # past it, the note goes out a sample later.  By its time alone, so that any
  # read size plays the same.
  it 'come out the same at any read size, and a note is late by at most a sample for it' do
    moves.each do |move, f|
      lists = [1 / 60r, 777 / 48_000r, 64 / 48_000r, 1 / 7r].map { |size|
        MB::Sound.rewind
        r = f.(lines['a plain line'].call.stream).reader
        list = []
        t = 0r
        while t < 2
          list.concat(r.next(size))
          t += size
        end
        list.select { |e| e.note? && e.time < 1.8 }.map { |e| [e.time, e.type, e.note] }
      }
      expect(lists.uniq.length).to eq(1), move.to_s
    end
    r = moves[:groove].(lines['a plain line'].call.stream).reader
    ons = Array.new(120) { r.next(1 / 60r) }.flatten.select(&:note_on?).map(&:time)
    late = ons.each_with_index.map { |t, i| t - i / 8r }
    expect(late.values_at(2, 6, 10)).to all(be_between(0, MB::Sound::MIDI::Transform::NoteMap::SAMPLE)) # (an offset before the beat: played on it)
    expect(MB::Sound::MIDI::Transform::NoteMap::SAMPLE).to be < 25e-6
  end

  # (review: a sample late, a note went to the next step of the next grid, and
  # an arpeggiator lost all but one of eight)
  it 'cost no step in a chain of grids' do
    straight = m.groove_template(16, offsets: [0r])
    late = m.groove_template(16, offsets: [0r, 1 / 200r])
    ons = ->(stream, blocks = 60) {
      r = stream.reader
      Array.new(blocks) { r.next(1 / 60r) }.flatten.select(&:note_on?).map { |e| (e.time * 8).to_f.round(2) }
    }
    line = -> { m.rewind; lines['a plain line'].call.stream }
    expect(ons.(line.().groove(late).groove(straight))).to eq([0, 2, 2, 4, 4, 6, 6])
    expect(ons.(line.().groove(late).quantize(16))).to eq([0, 2, 2, 4, 4, 6, 6])
    expect(ons.(line.().groove(late).arp(:up, 16), 120).length).to be >= 8
    expect(ons.(line.().groove(late).transpose(12).arp(:up, 16), 120).length).to be >= 8
  end

  it 'close with legato(1) after a move, as before one' do
    moves.each { |move, f| expect(strikes(f.(lines['a plain line'].call).legato(1))).to eq(1), move.to_s }
  end

  # An end that is out by the time the next note comes stays where it was.
  it 'come out the same at any read size for notes a ms apart' do
    40.times do |seed|
      r = Random.new(seed)
      t = 0r
      rows = Array.new(12) { |i| on = t; len = r.rand(20..60) / 1000r; t = on + len + r.rand(300..2500) / 1_000_000r; [on / 2, len / 2, 36 + i % 5, 0.8] }
      lists = [1 / 7r, 1 / 60r, 1 / 3000r].map { |size|
        m.rewind
        rd = m.events(*rows).stream.humanize(seed: seed).reader
        Array.new((0.8 / size).ceil) { rd.next(size) }.flatten.select { |e| e.note? && e.time < 0.6 }.map { |e| [e.time, e.type, e.note] }
      }
      expect(lists.uniq.length).to eq(1), seed.to_s
    end
  end

  it 'leave every note its own end' do
    moves.each_value do |f|
      MB::Sound.rewind
      r = f.(m.seq([m::C3, m::E3, m::G3], [m::D3, m::F3], m::C3).n8.stream).reader
      e = Array.new(90) { r.next(1 / 60r) }.flatten
      expect(e.count(&:note_on?)).to eq(6)
      expect(e.count { |x| x.type == :note_off }).to eq(6)
    end
  end
end
