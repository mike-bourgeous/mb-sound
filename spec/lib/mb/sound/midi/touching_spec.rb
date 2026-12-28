# Which notes are legato, one rule for what goes on and what slides (the
# maintainer, 2026-12-26: "legato 1.0 (touching) and above, and overlapping
# midi notes, would be considered legato").
RSpec.describe(MB::Sound::MIDI::Touching, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }

  def notes_for(*events)
    MB::Sound::Notes.new(MIDIListSource.new(events, ev.cc(99, 0, time: 1000r)))
  end

  # 60 for a tenth of a second, then 72.
  let(:lines) {
    on = ev.note_on(60, 1.0)
    off = ->(t) { ev.note_off(60, time: t) }
    nxt = ev.note_on(72, 1.0, time: 1/10r)
    {
      touch: [on, off.(1/10r), nxt],
      touch_on_first: [on, nxt, off.(1/10r)],
      overlap: [on, nxt, off.(11/100r)],
      gap: [on, off.(9/100r), nxt],
      marked: [on, off.(1/10r), nxt.with(legato: true)],
    }
  }

  # Whether 72 (at 4800) strikes a decay to 0, made as the block has it.
  def strikes?(notes, size: 480, &block)
    e = block.call(notes)
    x = SpecBuffers.join((6000 / size.to_f).ceil.times.map { e.sample(size).dup })
    expect(x[4000]).to be < 0.05
    x[4900] > 0.3
  end

  describe '.ends_first' do
    def order(events, held = {})
      described_class.ends_first(events, ->(k) { held[k] || 0 }, &:time).map { |e| [e.type == :note_on ? :on : :off, e.note] }
    end

    it "puts a held note's end before a note that starts at the same time" do
      expect(order([ev.note_on(72), ev.note_off(60)], { [0, 60] => 1 })).to eq([[:off, 60], [:on, 72]])
      expect(order([ev.note_on(60), ev.note_on(72, time: 1r), ev.note_off(60, time: 1r)])).to eq([[:on, 60], [:off, 60], [:on, 72]])
      # (a chord into a chord)
      expect(order([ev.note_on(1), ev.note_on(2), ev.note_off(3), ev.note_off(4)], { [0, 3] => 1, [0, 4] => 1 })).to eq([[:off, 3], [:off, 4], [:on, 1], [:on, 2]])
    end

    it 'tells the same key struck again from a note that starts and ends at one time' do
      again = [ev.note_on(60), ev.note_off(60)]
      expect(order(again, { [0, 60] => 1 })).to eq([[:off, 60], [:on, 60]])
      expect(order(again)).to eq([[:on, 60], [:off, 60]])
      expect(order(again * 2)).to eq([[:on, 60], [:off, 60]] * 2)
    end

    it 'gives the events themselves where nothing moves' do
      l = [ev.note_on(60), ev.note_off(60, time: 1r), ev.note_on(72, time: 1r), ev.note_off(72, time: 2r)]
      expect(described_class.ends_first(l, ->(_) { 0 }, &:time)).to equal(l)
    end
  end

  # What strikes with `legato` false, unsaid, and true (a decay to 0: no
  # shape is an exception)
  strikes = {
    touch: [true, false, false], touch_on_first: [true, false, false], overlap: [true, false, false],
    gap: [true, true, true], marked: [true, false, false],
  }.freeze
  let(:strikes) { strikes }

  [true, false].each do |fast|
    it "goes on through notes that touch, overlap, or are marked, where it says so, #{fast ? 'planned inputs' : 'separate inputs'}" do
      MB::Sound::Kernels.set(notes_fast: fast ? :c : :ruby)
      strikes.each do |name, wanted|
        [false, nil, true].zip(wanted) do |mode, strike|
          [480, 800, 97].each do |size|
            got = strikes?(notes_for(*lines[name]), size: size) { |v| v.env(0, 0.02, 0, 0.001, gm: false).legato(mode) }
            expect(got).to eq(strike), "#{name}, legato #{mode}, buffers of #{size}: #{got}"
          end
        end
      end
    ensure
      MB::Sound::Kernels.set(notes_fast: :c)
    end
  end

  it 'is the same rule for triggers and glides' do
    strikes.each do |name, wanted|
      [false, true].zip(wanted.values_at(0, 2)) do |mode, strike|
        t = SpecBuffers.join((v = notes_for(*lines[name])).trigger(legato: mode).then { |n| 12.times.map { n.sample(480).dup } })
        expect(t[4800] > 0).to eq(strike), "trigger #{name} #{mode}"
        v = notes_for(*lines[name])
        g = v.hz.glide(0.05, legato: mode).freq
        x = SpecBuffers.join(12.times.map { g.sample(480).dup })
        slid = x[4900] < 500
        expect(slid).to eq(!strike), "glide #{name} #{mode}"
      end
    end
  end

  it 'holds for a one-voice synth, whose own ties count, and for lanes of a chord' do
    strikes.each_key do |name|
      next if name == :marked
      strike = strikes[name][2]
      env = ->(v) { v.env(0, 0.02, 0, 0.001, gm: false).legato }
      lane = ->(**o) { MB::Sound.synth(notes_for(*lines[name]), **o) { |v| env.(v) } }
      hit = ->(node) { SpecBuffers.join(13.times.map { node.sample(480).dup })[4900] > 0.4 }
      expect(hit.(lane.(voices: 1))).to eq(strike), name.to_s
      # (the voice's own word, for the parts that say nothing)
      plain = ->(**o) { MB::Sound.synth(notes_for(*lines[name]), voices: 1, **o) { |v| v.env(0, 0.02, 0, 0.001, gm: false) } }
      expect(hit.(plain.())).to eq(strike), "#{name}, unsaid"
      expect(hit.(plain.(legato: false))).to eq(true), "#{name}, by the voice"
      expect(hit.(lane.(voices: 4))).to eq(true), "#{name}, chord"
    end
  end

  it 'reads clips: written end to end, slid, tied, overlapping, and short' do
    m = MB::Sound
    d = m::D2
    # (which of the four eighths have an attack)
    {
      m.seq(d, d, m::F2, m::A1).n8 => [true, true, true, true],
      m.seq(d, d, m::F2, m::A1).n8.legato(1) => [true, false, false, false],
      m.seq(d, ~d, m::F2, m::A1).n8 => [true, true, false, true],
      m.seq(d, m::T, m::F2, m::A1).n8 => [true, false, true, true],
      m.seq(d, d, m::F2, m::A1).n8.legato(0.5) => [true, true, true, true],
      m.seq(d, d, m::F2, m::A1).n8.legato(1.2) => [true, false, false, false],
    }.each do |clip, wanted|
      e = m.synth(clip, voices: 1) { |v| v.env(0, 0.02, 0, 0.001, gm: false).legato }
      x = SpecBuffers.join(60.times.map { e.sample(800).dup })
      expect(Array.new(4) { |i| x[i * 12_000 + 100] > 0.4 }).to eq(wanted), clip.to_ruby
    end
  end

  # (`MIDI_TIMING=asap` gives every message of one read the same time)
  it 'takes live input in the order it came' do
    live = Class.new(MIDIListSource) { def realtime_input? = true }
    { touch: true, touch_on_first: false }.each do |name, strike|
      notes = -> { MB::Sound::Notes.new(live.new([*lines[name], ev.cc(99, 0, time: 1000r)])) }
      expect(strikes?(notes.()) { |v| v.env(0, 0.02, 0, 0.001, gm: false).legato }).to eq(strike), name.to_s
      expect(strikes?(notes.()) { |v| MB::Sound.synth(v, voices: 1) { |n| n.env(0, 0.02, 0, 0.001, gm: false).legato } }).to eq(strike), "#{name}, mono"
    end
  end

  # (its end came first, and was dropped: it sounded until the loop came
  # round.  A MIDI file with a doubled note has one, beside the real note)
  it 'ends a note of no length after it starts, and not the note beside it' do
    m = MB::Sound
    held = ->(rows, **o) {
      # (one gate, held: Notes#memo is weak, so `n.gate` in the loop was a new
      # one, from where the clip had got to, after a collection)
      g = m.events(*rows, length: 1r, loop: true).notes.gate
      x = SpecBuffers.join(120.times.map { g.sample(800).dup })
      [1000, 20_000, 30_000, 96_000 - 1].map { |i| x[i] }
    }
    expect(held.([[0r, 0r, 57, 0.8]])).to eq([0, 0, 0, 0])
    expect(held.([[0r, 0r, 57, 0.8], [0r, 1/4r, 57, 0.8]])).to eq([1, 1, 0, 0])
    expect(held.([[0r, 1/4r, 57, 0.8], [0r, 0r, 57, 0.8]])).to eq([1, 1, 0, 0])
    expect(held.([[0r, 1/4r, 57, 0.8], [1/4r, 0r, 57, 0.8]])).to eq([1, 1, 0, 0])

    # (each end once, after its own start, where a key counts once: MIDI out,
    # a merge with live input)
    c = m.events([0r, 1/4r, 57, 0.8], [0r, 0r, 57, 0.5], [3/4r, 1/4r, 57, 0.6], length: 1r, loop: true)
    seen = c.edges(1r, 5/4r + 1/8r).map { |t, type, e, *more| [t, type, e.length, *more] }
    expect(seen.map { |x| x[0..2] }).to eq([[1r, :off, 1/4r], [1r, :on, 0r], [1r, :off, 0r], [1r, :on, 1/4r], [5/4r, :off, 1/4r]])
    expect(c.edges(1r, 2r).map(&:length).uniq).to eq([4])

    # (a full pluck, then silence)
    e = m.synth(m.events([0r, 0r, 57, 0.8], length: 1r), voices: 1) { |v| v.env(0, 0.02, 0.5, 0.01, gm: false) }
    x = SpecBuffers.join(4.times.map { e.sample(800).dup })
    expect(x[100]).to be > 0.3
    expect(x[2400]).to eq(0)
  end

  it 'refuses another word by name' do
    v = notes_for(ev.note_on(60))
    expect { v.env.legato(:touching) }.to raise_error(ArgumentError, /Envelope legato.*true.*false.*is true now/)
    expect { v.env.legato(:touch) }.to raise_error(ArgumentError, /Envelope legato.*true.*false/)
    expect { v.trigger(legato: :touch) }.to raise_error(ArgumentError, /true.*false/)
    expect { v.hz.saw.legato(:touch) }.to raise_error(ArgumentError, /Wave legato/)
  end

  it "leaves an envelope with a gate and trigger of its own to its gate" do
    e = MB::Sound::Envelope.new(attack: 0, decay: 0.01, sustain: 0, release: 0, legato: true, gate: 1.constant, trigger: 100.hz.square)
    expect(e.legato?).to eq(true)
    expect(e.sample(4000).dup[3000]).to eq(0)
  end
end
