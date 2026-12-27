# A track's legato knob, :"bass/legato" (legato-1; the maintainer,
# 2026-12-26: "I like the idea of turning legato well past 1 or 2 or 3 and
# feeding that into an arpeggiator"): how much of their lengths the notes of
# the track's clip sound for, read where each note ends.
RSpec.describe('Session legato knob', :aggregate_failures) do
  let(:s) { MB::Sound }
  let(:line) { s.seq(s::C3, s::G3, s::Eb3, s::Bb3).n4.loop }

  # The notes the clip of track :a plays over +seconds+ at 120 BPM (a quarter
  # note is half a second) on a synth outside (midi_out), as [time, :on or
  # :off, note], in buffers of +block+; +at+: { seconds => what is done then
  # with the Session }.  Checks that every note that starts ends once, but
  # those that still sound.
  def play(clip, seconds, block: 480, at: {})
    out = s::NullOutput.new(channels: 1, sleep: false, buffer_size: block)
    session = s::Session.new(output: out, transport: s::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: block, realtime: false, raise_errors: true)
    synth = nil
    within = ->(&b) { s::Session.with_context(session: session, &b) }
    within.() do
      s.quant(:now)
      synth = s.midi_out(log: true)
      s.track(:a, clip, synth)
      s.bg(:a, fade: 0)
    end
    todo = at.sort
    frame = 0
    while frame < seconds * 48000
      within.() { todo.shift[1].call(session) } while todo[0] && todo[0][0] * 48000 <= frame
      session.process_buffer(block)
      frame += block
    end
    log = synth.log.filter_map { |f, (status, note, _)| [(f / 48000.0).round(4), status == 0x90 ? :on : :off, note] if [0x80, 0x90].include?(status) }
    counts = Hash.new(0)
    log.each { |_, type, note|
      counts[note] += type == :on ? 1 : -1
      expect(counts[note]).to be_between(0, 1), "note #{note}: #{log.inspect}"
    }
    log
  ensure
    session&.close
  end

  def turn(value, **o) = ->(session) { session.turn(:"a/legato", value, **o) }
  def ons(log) = log.select { |_, t, _| t == :on }
  def offs(log) = log.select { |_, t, _| t == :off }

  it 'plays the clip as written until it is turned, starting where the clip is' do
    expect(play(line, 1.1)).to eq([[0.0, :on, 48], [0.495, :off, 48], [0.5, :on, 55], [0.995, :off, 55], [1.0, :on, 51]])
    ses = nil
    play(line.legato(0.5), 0.1, at: { 0 => ->(x) { ses = x; x.knob!(:"a/legato") } })
    expect(ses.legato_fader(:a).target).to eq(0.5)
    expect(play(line.legato(0.5), 1.1, at: { 0 => ->(x) { x.knob!(:"a/legato") } })).to eq(play(line.legato(0.5), 1.1))
  end

  it 'is heard on the note that sounds, and no note hangs when it goes down' do
    log = play(line, 4, at: { 0.6 => turn(0.5), 1.3 => turn(3), 2.6 => turn(0.2) })
    expect(ons(log).map(&:first)).to eq((0..7).map { |i| i * 0.5 })
    # (0.5 at 0.6 s: the G3 that began at 0.5 ends at 0.75; the Eb3 at 1.25;
    # with 3 the Bb3 of 1.5 s would sound until 3 s, and the C3 until 3.5:
    # at 0.2 all of them end as it lands)
    expect(offs(log).first(3)).to match([[0.495, :off, 48], [0.75, :off, 55], [1.25, :off, 51]])
    cut = offs(log).select { |t, _, _| t.between?(2.6, 2.61) }
    expect(cut.map(&:last)).to contain_exactly(58, 48, 55)
    expect(offs(log).last[0]).to be_within(0.001).of(3.6)
  end

  it 'overlaps across the end of the loop, however far' do
    log = play(line, 6.1, at: { 0 => turn(3.5) })
    # (each note 1.75 s long, until its key is struck again)
    sounding = ->(t) { log.take_while { |x, _, _| x <= t }.each_with_object(Hash.new(0)) { |(_, type, n), h| h[n] += type == :on ? 1 : -1 }.select { |_, c| c > 0 }.keys.sort }
    expect(sounding.(4.1)).to eq([48, 51, 55, 58]) # (the first of the third time round, over the last three)
    expect(sounding.(4.3)).to eq([48, 51, 58])
  end

  it 'plays alike at any buffer size, moving or not' do
    lfo = ->(x) { x.turn(:"a/legato", follow: 2.bars.lfo.at(0.3..2.5)) }
    [{ 0.7 => turn(2.4), 2.1 => turn(0.3), 3.3 => turn(1) }, { 0 => lfo }].each do |at|
      # (turned between blocks: frames that all these sizes have)
      logs = [120, 480, 800].map { |b| play(line, 4.5, block: b, at: at) }
      logs[1..].each do |log|
        expect(log.map { |_, *x| x }).to eq(logs[0].map { |_, *x| x })
        expect(log.zip(logs[0]).map { |a, b| (a[0] - b[0]).abs }.max).to be < 0.002
      end
    end
  end

  describe 'before an arpeggiator' do
    let(:arp) { line.arp(:up, 16, gate: 0.6) }

    # What sounds in each beat (4 steps), as a set of notes.
    def beats(log, from) = ons(log).select { |t, _, _| t >= from - 1e-6 }.group_by { |t, _, _| (t / 0.5 + 1e-6).floor }.values.select { |v| v.length == 4 }.map { |v| v.map(&:last).uniq.sort }

    it 'is the chord it walks: one note at 1, a sliding window of three at 3, all four at 4' do
      log = play(arp, 6.5, at: { 0 => turn(1) })
      expect(beats(log, 2)).to all(satisfy { |b| b.length == 1 })
      three = beats(play(arp, 8.5, at: { 0 => turn(3) }), 4)
      expect(three.first(4)).to eq([[48, 51, 58], [48, 55, 58], [48, 51, 55], [51, 55, 58]])
      four = beats(play(arp, 6.5, at: { 0 => turn(4) }), 4)
      expect(four).to all(eq([48, 51, 55, 58]))
      # (as the same share written there)
      written = play(line.legato(4).arp(:up, 16, gate: 0.6), 6.5)
      expect(beats(written, 4)).to eq(four)
    end

    it 'goes up and down with every step on its time and none hanging, by hand, by an LFO, and back by undo' do
      [{ 1.03 => turn(3), 2.6 => turn(4), 4.21 => turn(0.5) }, { 0 => ->(x) { x.turn(:"a/legato", follow: 2.bars.lfo.at(0.5..4)) } },
       { 1.03 => ->(_) { s.turn(:"a/legato", 4) }, 2.7 => ->(_) { s.undo } }].each do |at|
        log = play(arp, 6, at: at)
        times = ons(log).map(&:first)
        expect(times).to eq(times.map { |t| (t / 0.125).round * 0.125 })
        expect(offs(log).last[0]).to be > 5.6, log.inspect
      end
    end

    it 'goes through what follows the arpeggiator that streams can do too, and leaves the rest as made' do
      up = beats(play(arp.transpose(12), 6.5, at: { 0 => turn(4) }), 4)
      expect(up).to all(eq([60, 63, 67, 70]))
      expect(play(arp.reverse, 2, at: { 0 => turn(4) })).to eq(play(arp.reverse, 2))
      # (a legato said after the arpeggiator is the steps' own: the knob is theirs)
      short = play(arp.legato(0.25), 1, at: { 0 => ->(x) { x.knob!(:"a/legato") } })
      expect(offs(short).first(2).map(&:first)).to eq([0.0188, 0.1438])
    end
  end

  it 'leaves slides alone, and gives echoes the length of what they repeat' do
    slides = s.seq(~s::C3, s::G3).n4.loop
    expect(offs(play(slides, 1.1, at: { 0 => turn(0.5) })).map(&:first)).to eq([0.51, 0.75])
    echo = line.echo(1.n16, 1)
    expect(offs(play(echo, 0.6, at: { 0 => turn(0.2) })).map(&:first)).to eq([0.1, 0.225])
    strum = s.seq([s::C3, s::G3]).n4.loop.strum(10.ms)
    expect(strum.events.map(&:legato).uniq).to eq([99/100r])
    expect(offs(play(strum, 0.6, at: { 0 => turn(0.5) })).map(&:first)).to eq([0.25, 0.26])
  end

  it 'takes scenes, a track hash, tweak, and a swap, and stays with the track' do
    log = play(line, 4, at: {
                 0 => ->(_) { s.turn(:a, legato: 0.5) },
                 1.1 => ->(x) { x.arrangement.tweak(:a, legato: 0.8) },
                 2.1 => ->(_) { s.swap(:a, s.seq(s::C4, s::E4).n4.loop) },
               })
    gaps = ons(log).filter_map { |t, _, n| (o = offs(log).find { |u, _, m| m == n && u > t }) && [t, ((o[0] - t) * 2).round(2)] }.to_h
    expect(gaps.values_at(0.0, 0.5, 1.5, 2.5, 3.0)).to eq([0.5, 0.5, 0.8, 0.8, 0.8])
  end

  it 'is on every row of a kit, a generator, and a loop from its launch' do
    kit = s.grid(8, kick: 'x.x.', snare: '.x.x')
    ses = nil
    play(line.loop(align: :launch), 0.2, at: { 0 => ->(x) { ses = x } })
    expect(ses.written_legato(:a)).to eq(0.99)
    gen = s.motifs(s.scale(:minor), 4, seed: 3)
    log = play(gen, 4, at: { 0 => turn(0.1) })
    expect(log.length).to be > 6
    expect(play(line.loop(align: :launch), 1.1, at: { 0 => turn(0.5) })).to eq(play(line, 1.1, at: { 0 => turn(0.5) }))
    expect(kit.rows[:kick].events.map(&:legato).uniq).to eq([99/100r])
  end

  # (the last unheard note's end was counted, then asked about again)
  it 'takes an echo over wherever it comes, without a hanging note' do
    clip = s.seq(s::C3, s::G3).n4.loop.echo(s.module_eval('1.n16'), 3)
    (1..8).each { |i| expect(ons(play(clip, 3, block: 800, at: { 0.3 + i * 0.05 => turn(1.5) })).length).to be > 8 }
  end

  it "leaves a loop whose length its arpeggio made as it is" do
    line = s.seq(s::C3, s::G3, s::Eb3).n4.legato(3)
    clip = line.arp(:up, 16).loop
    expect(clip.length).to be > line.length
    expect(clip.played_through).to eq(nil)
    expect(ons(play(clip, 6, at: { 1 => turn(3) }))).to eq(ons(play(clip, 6)))
  end
end
