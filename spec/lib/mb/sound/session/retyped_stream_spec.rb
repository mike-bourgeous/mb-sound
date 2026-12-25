# A line with a stream transform (`c.stream.snap(:minor)`) typed again while a
# note is held: the new transform never saw the note start, so it lost its end,
# and the note stayed on until the track was stopped.  Now it has what its clip
# (or the keys) sent before the landing, so a note both lines have plays on,
# one that only the old line has ends, and one that only the new line has starts.
#
# Each voice plays its note's number while its note is on, so the sum says which
# notes sound: from the landing on, the same as if the new line had been there
# from the start.
RSpec.describe('A line with stream transforms typed again under a held note', :aggregate_failures) do
  after { MB::Sound.rewind }

  block = 240 # (5 ms: 400 to a bar)
  pad = 'seq([A1, C2, E2]).n1.stretch(3).loop'
  riff = 'seq(A1, C2, E2, R).n4.legato(1).loop'
  on = ->(n, t) { MB::Sound::MIDI::Event.note_on(n, 0.8, time: t.to_r) }
  off = ->(n, t) { MB::Sound::MIDI::Event.note_off(n, time: t.to_r) }
  # (seconds; the keys' line lands as it is typed, at 2.2)
  keys = [on.(33, 0.3), on.(36, 0.5), on.(40, 2.3), off.(40, 2.5), off.(36, 2.7), off.(33, 3.2)]

  # The sum in the middle of each block of a track with the transforms
  # +lines[0]+, then from the block 433 on +lines[1]+.
  define_method(:sums) do |lines, clip: nil, voices: 'voices: 12', blocks: (clip ? 1250 : 760), how: :track, again: clip|
    MB::Sound.rewind
    MB::Sound.seed(5)
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: block, channels: 1,
                               output: MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: block), transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    b = MB::Sound::Take.console_binding
    type = ->(code) { MB::Sound::Session.with_context(session: s) { b.eval(code) } }
    patch = ->(l) { "c.stream#{l}.synth(#{voices}) { |v| v.number * v.gate }" }
    line = ->(l, of) { type.(how == :bg ? "bg :x, #{of}.then { |c| #{patch.(l)} }" : "track(:x#{", #{of}" if of}) { |c| #{patch.(l)} }") }
    if clip
      line.(lines[0], clip)
      type.('bg :x') if how == :track
    else
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*keys))
      line.(lines[0], nil)
      type.('arm :x')
    end
    Array.new(blocks) { |i|
      line.(lines[1], again) if i == 433 && lines[1]
      s.process_buffer(block)[0][block / 2].round(1)
    }
  ensure
    s&.close
  end

  transforms = {
    snap: ['.snap(:minor)', '.snap(:major)'],
    chord: ['.chord(:maj)', '.chord(:min)'],
    echo: ['.echo(1.n8, 3)', '.echo(1.n16, 5)'],
    transpose: ['.transpose(12)', '.transpose(5)'],
    arp: ['.arp(:up, 16)', '.arp(:down, 8)'],
  }
  more = {
    echo_gate: ['.echo(1.n4, 3, pitch: 12, gate: 0.5)', '.echo(1.n4, 2, pitch: 7)'],
    strum: ['.strum(0.03)', '.strum(0.1, :up)'],
    within: ['.within(E1..E2)', '.within(E3..E4)'],
    quantize: ['.quantize(1.n16)', '.quantize(1.n8)'],
    swing: ['.swing(0.55)', '.swing(0.7)'],
    legato: ['.legato(0.9)', '.legato(0.5)'],
    ratchet: ['.ratchet(2, rate: 1.n32)', '.ratchet(3, rate: 1.n32)'],
    sustain: ['.sustain', '.sustain.transpose(2)'],
    restrike: ['.restrike', '.restrike.transpose(2)'],
    keys: ['.keys(0..127)', '.keys(33..36)'],
    two: ['.chord(:min).echo(1.n8, 2)', '.chord(:maj).arp(:up, 16)'],
  }

  cases = { 'typed again' => [0, 0], 'changed' => [0, 1], 'added' => [nil, 1], 'taken out' => [0, nil] }
  sources = { 'a pad' => pad, 'a riff' => riff, 'the keys' => nil }
  all = transforms.merge(more).keys.product(cases.keys)
  few = transforms.keys.product(['changed']) + [[:snap, 'added'], [:snap, 'taken out'], [:echo, 'typed again']]
  (few + SlowTier.slow_tier(all - few, keep: 0)).each do |name, what|
    it "plays the new line's notes, once each: #{name}, #{what}" do
      lines = transforms.merge(more)[name]
      old, new = cases[what].map { |i| i ? lines[i] : '' }
      sources.each do |of, clip|
        next if clip.nil? && name == :legato # (it takes clips' notes only)
        next if clip == riff && few.include?([name, what]) && name != :echo
        got = sums([old, new], clip: clip)
        want = sums([new], clip: clip)
        wrong = ((clip ? 802 : 440)...got.length).select { |i| got[i] != want[i] }
        expect(wrong).to eq([]), "#{of}: #{wrong.length} blocks, first #{wrong[0]}: #{got[wrong[0] || 0]} for #{want[wrong[0] || 0]}"
      end
    end
  end

  it 'does so with other notes on the line, on one voice, and without a synth' do
    other = 'seq([A1, D2, E2]).n1.stretch(3).loop'
    expect(sums(['.snap(:chromatic)'] * 2, clip: pad, again: other)[802..]).to eq(sums(['.snap(:chromatic)'], clip: other)[802..])
    mono = 'voices: 1, mono: true'
    expect(sums(['.snap(:minor)', '.snap(:major)'], clip: riff, voices: mono)[802..]).to eq(sums(['.snap(:major)'], clip: riff, voices: mono)[802..])
  end

  # (a player's line starts its clip anew: the note sounds with the clip's next)
  transforms.each do |name, (a, b)|
    it "leaves nothing on where a bg line is typed again: #{name}" do
      expect(sums([a, b], clip: riff, how: :bg)[1000..]).to eq(sums([b], clip: riff, how: :bg)[1000..])
    end
  end
end
