# A line typed again with another number of voices keeps its notes
# (Session::Carry::Voices, m7-handover-1): `synth(voices: 12)` typed over 8
# while a chord sounded left the chord on until the track was stopped, and to
# or from one voice too.
#
# Each voice plays its note's number while its note is on, so the sum says
# which notes sound: the same as if the line hadn't been typed again.
RSpec.describe(MB::Sound::Session::Carry::Voices, :aggregate_failures) do
  after { MB::Sound.rewind }

  BLOCK = 240 # 5 ms
  NOTES_PATCH = '{ |v| v.number * v.gate }'

  # Plays +list+ ([[note, from, to], ...] in seconds) from a clip, or from the
  # keys with +pedal+ ([[time, down], ...]), on a track with the synth
  # +lines[0]+, typing the others (:undo too) at the blocks of +at+.  Returns
  # the value in the middle of each block, and the Session's last carry.
  def notes(lines, list, at: [], keys: false, pedal: [], blocks: 340, patch: NOTES_PATCH)
    MB::Sound.rewind
    MB::Sound.seed(5)
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: BLOCK, channels: 1,
                               output: MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: BLOCK), transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    b = MB::Sound::Take.console_binding
    type = ->(code) { MB::Sound::Session.with_context(session: s) { b.eval(code) } }
    line = ->(l) { type.(l.is_a?(Symbol) || l.start_with?('track') ? l.to_s : "track(:x, q: :now) { |c| c.synth(#{l}) #{patch} }") }
    if keys
      events = list.flat_map { |n, from, to| [MB::Sound::MIDI::Event.note_on(n, 0.8, time: from.to_r), MB::Sound::MIDI::Event.note_off(n, time: to.to_r)] } +
        pedal.map { |t, down| MB::Sound::MIDI::Event.cc(64, down ? 127 : 0, time: t.to_r) }
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      line.(lines[0])
      type.('arm :x')
    else
      line.(lines[0])
      b.local_variable_set(:clip, MB::Sound.events(*list.map { |n, from, to| [(from / 2).rationalize(1/1000r), ((to - from) / 2).rationalize(1/1000r), n, 0.8] }))
      type.('bg :x, clip, on: :now')
    end
    out = blocks.times.map { |i|
      at.each_with_index { |t, k| line.(lines[k + 1]) if i == t }
      s.process_buffer(BLOCK)[0][BLOCK / 2].round(1)
    }
    [out, s.last_carry]
  ensure
    s&.close
  end

  # Up to +voices+ notes at once at random, no key struck while it is down.
  def random_notes(rng, voices, until_: 1.3)
    pool = (36..84).to_a.shuffle(random: rng)
    Array.new(voices) {
      t = 0.02 + rng.rand * 0.3
      line = []
      while t < until_
        to = t + 0.05 + rng.rand * 0.5
        line << [pool.pop, t.round(3), to.round(3)]
        t = to + 0.03 + rng.rand * 0.2
      end
      line
    }.flatten(1)
  end

  CHORD = [[48, 0.1, 1.2], [52, 0.12, 1.0], [55, 0.14, 0.9]].freeze

  it 'plays a held chord on, and ends it, from 8 voices to 12 and back' do
    [false, true].each do |keys|
      plain, = notes(['voices: 8'], CHORD, keys: keys)
      expect(plain.max).to eq(155)
      expect(notes(['voices: 8', 'voices: 12'], CHORD, at: [100], keys: keys)[0]).to eq(plain)
      expect(notes(['voices: 8', 'voices: 12', :undo], CHORD, at: [100, 140], keys: keys)[0]).to eq(plain)
      expect(notes(['voices: 12', 'voices: 8', 'voices: 5'], CHORD, at: [100, 140], keys: keys)[0]).to eq(plain)
    end
  end

  # A line that waits for its bar holds the voices as they are.  Called off by
  # `undo`, it let those come or go that a turn had asked for, and `redo!` brought
  # it back with what it had found before: a TypeError stopped the sound
  # (last-fixes-1).
  it 'plays a held chord on when redo! brings back a line whose voices came or went since' do
    chord = [48, 52, 55, 59, 62]
    # (a bar is 400 blocks, 2 s: the line lands at the next one, over the chord)
    [
      [3, 5, 3, [300, 301, 310, 390]], # (the new ones join after the undo)
      [3, 5, 3, [300, 301, 310, 312]],
      [3, 5, 8, [300, 301, 310, 390]],
      [8, 3, 8, [10, 12, 20, 600]], # (those past the count leave, 2 s after it)
      [3, 2, 3, [10, 12, 20, 600]],
    ].each do |from, turned, typed, at|
      bar = at.last < 400 ? 400 : 800
      held = chord.first(turned)
      list = held.each_with_index.map { |n, i| [n, (bar * 0.005 - 0.2 + i * 0.01).round(3), bar * 0.005 + 0.5] }
      line = ->(n) { "track(:x) { |c| c.synth(voices: #{n}) #{NOTES_PATCH} }" }
      lines = [line.(from), :"turn :\"x/voices\", #{turned}", line.(typed), :undo, :redo!]
      got, plan = notes(lines, list, at: at, blocks: bar + 140)
      what = "#{from} turned to #{turned}, #{typed} typed, at #{at}"
      expect(plan).not_to be_nil, what
      expect(got[bar - 20...bar].uniq).to eq([held.sum]), what
      expect(got[bar + 5...bar + 95].uniq).to eq([held.last(typed).sum]), what
      expect(got[bar + 105..].uniq).to eq([0]), what
    end
  end

  it 'leaves the notes as they were with Carry.counts off (the A/B: MB_SOUND_CARRY_COUNTS=0)' do
    old = MB::Sound::Session::Carry.counts
    MB::Sound::Session::Carry.counts = false
    expect(notes(['voices: 8', 'voices: 12'], CHORD, at: [100])[0].last).to be > 0
  ensure
    MB::Sound::Session::Carry.counts = old
  end

  it 'keeps the newest held notes when there are fewer voices, before released ones, and lets the others go as stolen ones' do
    five = [[40, 0.1, 1.4], [44, 0.12, 1.3], [47, 0.14, 1.2], [50, 0.16, 1.1], [54, 0.18, 1.0]]
    out, carry = notes(['voices: 8', 'voices: 4'], five, at: [100])
    expect(out[99]).to eq(235)
    expect([out[101], out[210], out[230], out[250], out[270], out[-1]]).to eq([195, 141, 91, 44, 0, 0])
    expect(carry.left).to eq(1)
    expect(carry.matched).to eq(carry.stateful)

    # (one let go, still ringing: it goes first)
    ringing = [[40, 0.1, 1.4], [44, 0.12, 1.3], [47, 0.14, 0.48]]
    out, = notes(['voices: 8', 'voices: 2'], ringing, at: [100], patch: '{ |v| v.number * v.amp_env(0.001, 0, 1, 0.3).no_velocity }')
    expect(out[101]).to be_within(0.5).of(84)
  end

  it 'goes on to mono as if it had been mono, and from mono with the note that sounds' do
    chord = [[52, 0.1, 1.0], [45, 0.2, 1.3], [59, 0.3, 0.8]]
    { last: [59, 45], low: [45, 45], high: [59, 52] }.each do |priority, (now, then_)|
      [false, true].each do |keys|
        mono = notes(["voices: 1, priority: :#{priority}"], chord, keys: keys)[0]
        out, = notes(['voices: 8', "voices: 1, priority: :#{priority}"], chord, at: [100], keys: keys)
        expect(out[101..]).to eq(mono[101..])
        expect([out[101], out[170]]).to eq([now, then_])

        out, = notes(["voices: 1, priority: :#{priority}", 'voices: 8'], [*chord, [64, 0.7, 0.75]], at: [100], keys: keys)
        ends = chord.find { |n, _, _| n == now }[2]
        expect([out[101], out[145], out[(ends * 200).round + 2]]).to eq([now, now + 64, 0])
      end
    end
  end

  it 'ends a note struck again while it was held, going on to mono' do
    # (:string keeps one voice a key, which then holds two strikes)
    twice = [[48, 0.1, 0.52], [48, 0.45, 0.9]]
    out, = notes(['voices: 8, retrigger: :string', 'voices: 1'], twice, at: [100])
    expect([out[101], out[175], out[185], out[-1]]).to eq([48, 48, 0, 0])
  end

  it 'plays the line typed twice in one block, and ends its notes' do
    plain, = notes(['voices: 8'], CHORD)
    ['voices: 12', 'voices: 8'].each do |line|
      expect(notes(['voices: 8', line, line], CHORD, at: [100, 100])[0]).to eq(plain)
    end
  end

  it 'keeps a synth in each lane of a synth to its notes, its own voices counted anew' do
    inner = ->(n) { "{ |v| v.synth(voices: #{n}) { |w| w.number * w.gate } }" }
    line = ->(n) { "track(:x, q: :now) { |c| c.synth(voices: 8) #{inner.(n)} }" }
    [[2, 3], [1, 2], [2, 1]].each do |from, to|
      [false, true].each do |keys|
        plain, = notes(['voices: 8'], CHORD, keys: keys, patch: inner.(from))
        expect(plain.max).to eq(155)
        expect(notes(['voices: 8', line.(to)], CHORD, at: [100], keys: keys, patch: inner.(from))[0]).to eq(plain), "#{from} to #{to}"
      end
    end
  end

  it 'glides new voices from the last note, as the ones that were there' do
    glide = '{ |v| v.hz.glide(0.1).freq * v.gate }'
    list = [[48, 0.1, 0.4], [60, 0.6, 1.0]]
    plain, = notes(['voices: 8'], list, patch: glide, keys: true)
    got, = notes(['voices: 1', 'voices: 8'], list, at: [50], patch: glide, keys: true)
    expect(plain[125]).to be_between(140, 250)
    expect(got[125]).to be_within(1).of(plain[125])
  end

  # (60 of 60 wrong before, both kinds)
  it 'plays the same notes at random, from a clip or keys with a pedal, however often the count changes',
     render_budget: { seconds: SPEC_SLOW ? 900 : 60, reason: '1.7 s of a track played twice for each random case, 200 of them with SLOW=1' } do
    (SPEC_SLOW ? 200 : 12).times do |seed|
      rng = Random.new(seed)
      keys = rng.rand < 0.6
      list = random_notes(rng, rng.rand(1..6))
      t = 0
      pedal = keys && rng.rand < 0.6 ? Array.new(6) { |i| [(t += 0.05 + rng.rand * 0.35).round(3), i.even?] } : []
      # (a pedal holds more notes than there are lines)
      counts = Array.new(rng.rand(2..4)) { "voices: #{rng.rand((pedal.empty? ? 7 : 24)..(pedal.empty? ? 16 : 32))}" }
      at = Array.new(counts.length - 1) { 20 + rng.rand(230) }.uniq.sort
      plain, = notes(counts[0, 1], list, keys: keys, pedal: pedal)
      got, = notes(counts[0, at.length + 1], list, at: at, keys: keys, pedal: pedal)
      expect(got).to eq(plain), "seed #{seed}: #{keys ? 'keys' : 'clip'} #{counts.join(' -> ')} at #{at}, pedal #{pedal}: " \
                                "first other notes in block #{got.zip(plain).index { |x, y| x != y }}"
    end
  end

  describe 'heard' do
    SOUND = ->(n, &fx) { ->(c) { x = c.synth(voices: n, seed: 1) { |v| v.hz.saw.lp4(1500.hz, resonance: 0.2) * v.amp_env(0.01, 0.2, 0.6, 0.3) }; fx ? fx.(x) : x } }
    # (three notes held across bar 2:1, where the line lands, and nothing after)
    HELD = MB::Sound.events([1/2r, 1r, 48, 0.8], [1/2r, 1r, 52, 0.8], [9/16r, 7/8r, 55, 0.8], length: 2r, loop: true)

    def retyped(from, to, **options)
      CarryCheck.compare(from, clip: HELD, frames: 170_000, act: ->(_) { MB::Sound.track(:lead, &to) }, **options)
    end

    it 'is a cut, sample for sample, while every note has a voice' do
      hall = ->(x) { x.reverb(:hall, mix: 0.5).delay(0.1, feedback: 0.4) }
      [[8, 12, nil], [12, 8, hall], [5, 6, hall]].each do |a, z, fx|
        r = retyped(SOUND.(a, &fx), SOUND.(z, &fx))
        expect(r.plan).to be_full
        expect(r).to be_exact, "#{a} to #{z}: #{r}"
      end
      # (where the swap splits a buffer too)
      expect(retyped(SOUND.(8), SOUND.(12), size: 367)).to be_exact
    end

    it 'keeps what the voices share going: an LFO outside, from many voices to one' do
      patch = ->(n) { ->(c) { lfo = 0.7.hz.lfo.at(300..2000); c.synth(voices: n, seed: 1) { |v| lfo * v.gate } } }
      one = MB::Sound.events([1/2r, 1r, 48, 0.8], length: 2r, loop: true)
      [[8, 1], [1, 8], [3, 6]].each do |a, z|
        r = CarryCheck.compare(patch.(a), clip: one, frames: 170_000, act: ->(_) { MB::Sound.track(:lead, &patch.(z)) })
        expect(r.plan).to be_full
        expect(r.worst_db).to be < -100, "#{a} to #{z}: #{r}"
      end
    end

    it 'allows voices whose graphs differ, each going on in one like it' do
      patch = ->(n) { ->(c) { c.synth(voices: n, seed: 1) { |v, i| (i.even? ? v.hz.saw : v.hz.saw.lp4(900)) * v.amp_env(0.01, 0, 1, 0.1) } } }
      [[4, 9], [16, 5]].each do |a, z|
        r = retyped(patch.(a), patch.(z))
        expect(r.plan).to be_full, r.to_s
        expect(r).to be_exact, "#{a} to #{z}: #{r}"
      end
    end
  end
end
