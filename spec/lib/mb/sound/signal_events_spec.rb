require_relative '../../../support/allocation_budget'

# Signal events: the detector core (SignalEvents::Detector through
# SignalEvents.find), onsets, the notes adapter (NoteSource / EventStream
# from SignalDetector#notes), and the reactive builder GraphNode#on.  The
# bundle's outputs are in graph_node/signal_detector_spec.rb.
RSpec.describe(MB::Sound::SignalEvents, :aggregate_failures) do
  rate = 48000
  define_method(:rate) { rate }

  # A sine of +hz+ at +amp+ with phase +phase+ (cycles) as a Float Array.
  def sine(hz, seconds, amp: 1.0, phase: 0.0)
    n = (seconds * rate).round
    Array.new(n) { |i| amp * Math.sin(2 * Math::PI * (hz * i / rate.to_f + phase)) }
  end

  def find(data, *kinds, **opts)
    MB::Sound::SignalEvents.find(data, *kinds, **opts)
  end

  # Renders +node+ for +frames+ in buffers cycling through +sizes+.
  def render(node, frames, sizes)
    out = []
    n = 0
    i = 0
    while n < frames
      c = [sizes[i % sizes.length], frames - n].min
      b = node.sample(c)
      break if b.nil?
      out << b.dup
      n += b.length
      i += 1
    end
    SpecBuffers.join(out)
  end

  def nonzero(buf) = buf.ne(0).where.to_a

  after do
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  describe MB::Sound::SignalEvents::Detector do
    it 'finds zero crossings at their interpolated times' do
      # 110 Hz: a period of 436.36... samples, so crossings fall between samples
      hits = find(sine(110, 0.1, phase: 0.1), :both)
      ups = hits.select { |h| h.kind == :up }
      downs = hits.select { |h| h.kind == :down }
      period = rate / 110.0
      # sin(2 pi (f t + 0.1)) rises through zero at t = (k - 0.1) / f (a
      # signal starting above zero has no crossing until it comes back)
      ups.each_with_index do |h, k|
        expect(h.time).to be_within(0.002).of((k + 0.9) * period)
      end
      downs.each_with_index do |h, k|
        expect(h.time).to be_within(0.002).of((k + 0.4) * period)
      end
      expect(ups.length).to eq(11)
      expect(ups[2].hz).to be_within(0.01).of(110)
      expect(ups[2].amplitude).to be_within(0.001).of(1.0) # (the trough before it)
      expect(ups.map(&:late)).to all(be >= 0)
    end

    it 'ignores chatter inside the hysteresis band' do
      x = sine(100, 0.05).each_with_index.map { |v, i| v.abs < 0.2 ? 0.0004 * (i.even? ? 1 : -1) : v }
      noisy = find(x, :up, hysteresis: 0.001)
      plain = find(sine(100, 0.05), :up)
      expect(noisy.length).to eq(plain.length)
      # Without hysteresis, every wiggle counts
      expect(find(x, :up, hysteresis: 0.0).length).to be > plain.length * 3
    end

    it 'drops events closer than the holdoff, keeping the frequency of the period' do
      # (a sine starting at zero rises from the silence before it: a crossing at 0)
      expect(find(sine(1000, 0.02), :up, holdoff: 0).length).to eq(20)
      thin = find(sine(1000, 0.02), :up, holdoff: 60.samples)
      expect(thin.length).to eq(10) # (1.25 periods: every other)
      expect(thin[1].interval).to be_within(1e-9).of(0.002)
      expect(thin[1].hz).to be_within(1e-6).of(1000) # (the period, not the spacing)
    end

    it 'finds the exact extreme of each half-cycle with a lookahead, on time, with its curvature' do
      lat = 480
      hits = find(sine(50, 0.1, amp: 0.7), :extremes, lookahead: lat.samples)
      peaks = hits.select { |h| h.kind == :peak }
      troughs = hits.select { |h| h.kind == :trough }
      period = rate / 50.0
      peaks.each_with_index do |h, k|
        expect(h.time).to be_within(0.01).of((k + 0.25) * period)
        expect(h.value).to be_within(1e-6).of(0.7)
        expect(h.frame).to eq(h.time.round + lat)
        expect(h.late).to eq(0)
        expect(h.accel).to be_within(0.001 * 0.7 * (2 * Math::PI * 50)**2).of(-0.7 * (2 * Math::PI * 50)**2)
      end
      expect(troughs.map(&:value)).to all(be_within(1e-6).of(-0.7))
      expect(troughs.drop(1).map(&:swing)).to all(be_within(1e-5).of(1.4))
      # (the sine starts at zero: its first half-cycle counts)
      expect(peaks.length).to eq(5)
    end

    it 'lands extremes late without a lookahead (at the next crossing), and says so' do
      hits = find(sine(50, 0.05, phase: 0.5), :trough, lookahead: 0)
      expect(hits.map(&:late)).to all(be > 0)
      expect(hits.map(&:value)).to all(be_within(1e-6).of(-1.0))
      # the trough at 240 is known when the signal passes 0.001 after the
      # upward crossing at 480 (a sample later)
      expect(hits[0].frame).to eq(481)
    end

    it 'confirms local extremes of half-cycles longer than the lookahead' do
      # A 2 Hz sine with a 20 Hz wiggle: one half-cycle lasts 250 ms
      n = (0.25 * rate).round
      x = [0.0] + Array.new(n) { |i| 0.8 * Math.sin(2 * Math::PI * 2 * i / rate) + 0.1 * Math.sin(2 * Math::PI * 20 * i / rate) } + [-0.1]
      long = find(x, :peak, lookahead: 480.samples, hysteresis: 0.01)
      exact = find(x, :peak, lookahead: n.samples, hysteresis: 0.01)
      expect(long.map(&:late)).to all(eq(0))
      expect(long.length).to be > exact.length
      expect(long.map(&:value).max).to be_within(1e-9).of(exact.map(&:value).max)
    end

    it 'finds turning points with their curvature and swing, and the middle of the travel with its slope' do
      hits = find(sine(80, 0.1, amp: 0.5), :mid, :turns, lookahead: 480.samples)
      rises = hits.select { |h| h.kind == :mid_up }
      falls = hits.select { |h| h.kind == :mid_down }
      turns = hits.select { |h| h.kind == :local_peak }
      period = rate / 80.0
      rises.each_with_index do |h, k|
        expect(h.time).to be_within(0.05).of((k + 1) * period)
        expect(h.amplitude).to be_within(0.01).of(0.5)
        expect(h.slope).to be_within(0.01 * 0.5 * 2 * Math::PI * 80).of(0.5 * 2 * Math::PI * 80)
        expect(h.value.abs).to be < 0.01
      end
      falls.each_with_index do |h, k|
        expect(h.time).to be_within(0.05).of((k + 0.5) * period)
      end
      expect(turns.drop(1).map(&:swing)).to all(be_within(1e-4).of(1.0))
      expect(turns.map(&:accel)).to all(be_within(0.01 * 0.5 * (2 * Math::PI * 80)**2).of(-0.5 * (2 * Math::PI * 80)**2))
    end

    it 'reports excursions past a limit with releases' do
      hits = find(sine(100, 0.03, amp: 1.0), :above, level: 0.5, lookahead: 100.samples)
      ons = hits.reject(&:release)
      offs = hits.select(&:release)
      period = rate / 100.0
      expect(ons.length).to eq(3)
      expect(offs.length).to eq(3)
      ons.each_with_index do |h, k|
        expect(h.time).to be_within(0.01).of((k + 1 / 12.0) * period) # asin(0.5) = pi / 6
        expect(h.amplitude).to be_within(0.01).of(1.0) # (the excursion's top within the lookahead)
      end
      offs.each_with_index do |h, k|
        expect(h.time).to be_within(0.01).of((k + 5 / 12.0) * period)
        expect(h.frame).to eq(h.time.ceil + 100)
      end
    end

    it 'gives the same Hits whatever the buffer sizes' do
      x = sine(73, 0.2, amp: 0.6).each_with_index.map { |v, i| v + 0.2 * Math.sin(i * 0.05) }
      kinds = %i[both extremes mid turns limit onset]
      whole = find(x, *kinds, lookahead: 300.samples, level: 0.5)
      expect(whole.map(&:kind).uniq.sort).to eq(%i[above below down local_peak local_trough mid_down mid_up onset peak trough up])
      [[1], [128], [800], [367, 368]].each do |sizes|
        hits = []
        c = MB::Sound::SignalEvents::Collector.new(MB::Sound::SignalEvents.kinds_of(kinds), sample_rate: rate, lookahead: 300.samples, level: 0.5) { |h| hits << h }
        i = 0
        pos = 0
        while pos < x.length
          n = sizes[i % sizes.length]
          c.run(x[pos, n])
          pos += n
          i += 1
        end
        c.finish
        expect(hits.sort_by { |h| [h.frame, h.time] }).to eq(whole)
      end
    end

    it 'suggests a kind for a misspelled one' do
      expect { find([0.0], :peek) }.to raise_error(ArgumentError, /did you mean :peak/)
    end
  end

  describe 'onsets' do
    # A synthetic kick: a sine sweeping from 150 Hz down to 50 Hz with an
    # exponential decay of +decay+ seconds, starting at sample +at+ in +x+
    def kick!(x, at, amp: 1.0, decay: 0.3)
      phase = 0.0
      (x.length - at).times do |i|
        t = i / rate.to_f
        f = 50 + 100 * Math.exp(-t / 0.03)
        phase += f / rate
        x[at + i] += amp * Math.exp(-t / decay) * Math.sin(2 * Math::PI * phase)
      end
      x
    end

    it 'gives one event per kick where a level crossing with a holdoff retriggers on the body' do
      # The maintainer's Bench note (2026-12-04): "The 150ms holdoff
      # retriggered mid-kick" (a TR-808 kick at 112 BPM, level 0.3)
      MB::Sound.bpm(112)
      kick = MB::Sound.tr808(MB::Sound.grid(16, kick: 'X...x...X..x.x..').loop) * 1.5
      x = render(kick, 192_000, [800])
      sixteenth = 60r / 112 / 4 * rate
      starts = (0...32).select { |i| 'X...x...X..x.x..'[i % 16] != '.' }.map { |i| i * sixteenth }.select { |t| t < 192_000 }

      onsets = find(x, :onset, level: 0.3, lookahead: 50.ms)
      expect(onsets.length).to eq(starts.length)
      onsets.zip(starts).each { |h, t| expect(h.time).to be_within(16).of(t) }
      expect(onsets.map(&:late)).to all(eq(0))
      expect(onsets.map(&:amplitude)).to all(be > 0.8)

      levels = find(x, :level, level: 0.3, hysteresis: 0.05, holdoff: 150.ms, lookahead: 50.ms)
      expect(levels.length).to be > starts.length * 2
    end

    it 'places each hit at the foot of its attack, also over the ring of the last one' do
      x = Array.new(rate * 2, 0.0)
      starts = [100, 6429, 9643]
      starts.each { |s| kick!(x, s, amp: 1.2) }
      onsets = find(x, :onset, level: 0.3)
      expect(onsets.map(&:time)).to eq([100.0, 6428.0, 9642.0])
    end

    it 'fires again for a quieter hit over the ring of a louder one (a jump), and re-arms after the hold' do
      x = Array.new(rate, 0.0)
      kick!(x, 0, amp: 1.0, decay: 0.5)
      kick!(x, 9600, amp: 0.8, decay: 0.5) # (the first still rings at 0.67)
      onsets = find(x, :onset, level: 0.2, lookahead: 50.ms)
      expect(onsets.map(&:time).map { |t| (t / 100).round * 100 }).to eq([0, 9600])

      # A steady tone is one hit
      expect(find(sine(100, 0.3), :onset, level: 0.3).length).to eq(1)
      # Bursts separated by more than the hold are hits
      b = sine(100, 0.03) + Array.new(4800, 0.0) + sine(100, 0.03)
      expect(find(b, :onset, level: 0.3, hold: 20.ms).length).to eq(2)
    end
  end

  describe MB::Sound::SignalEvents::PitchFollower do
    # A sung-like line (a saw with vibrato through a formant): several
    # upward crossings a period, so the time since the last one jumps by
    # octaves and fifths
    def voice_line
      MB::Sound.seq(MB::Sound::A3.n4, MB::Sound::E4.n4).loop.synth(voices: 1) { |v|
        v.hz.vibrato(5.5, depth: 0.15).saw.formant(:a) * v.amp_env(0.01, 0.2, 0.8, 0.05)
      }
    end

    # Cents from the line's notes (A3 for the first half second, E4 for
    # the next) for each [time, hz], away from the note changes.
    def cents(pairs)
      pairs.filter_map { |t, hz|
        sec = t / rate.to_f
        ph = sec % 0.5
        next if hz.nil? || ph < 0.06 || ph > 0.45
        target = sec % 1.0 < 0.5 ? 220.0 : 440 * 2**(-5 / 12.0)
        (1200 * Math.log2(hz / target)).abs
      }.sort
    end

    it 'follows a voice over several crossings, where the crossing rate jumps by octaves' do
      hits = find(render(voice_line, rate * 2, [800]), :up, hysteresis: 0.01)
      follower = cents(hits.map { |h| [h.time, h.pitch] })
      raw = cents(hits.map { |h| [h.time, h.hz] })
      expect(follower[follower.length / 2]).to be < 15 # (the vibrato is 15 cents)
      expect(follower[(follower.length * 0.9).floor]).to be < 25
      expect(raw[raw.length / 2]).to be > 300
    end

    it 'is an output of the detector' do
      ev = voice_line.detect(hysteresis: 0.01, lookahead: 0)
      p = render(ev.pitch, rate, [800])
      expect(p[20000]).to be_within(220 * 0.02).of(220)
      expect(p[44000]).to be_within(330 * 0.02).of(440 * 2**(-5 / 12.0))
    end
  end

  describe MB::Sound::SignalEvents::EventStream do
    it 'puts note events on the exact frames of the Hits, the same at 1, 128, and 800-sample buffers' do
      make = -> { 61.hz.sine.at(0.8).detect(lookahead: 7.ms).notes(:extremes, :both) }
      expected = find(sine(61, 0.25, amp: 0.8), :extremes, :both, lookahead: 7.ms)
      expected_frames = expected.map(&:frame).select { |f| f < 0.25 * rate }

      renders = [[1], [128], [800]].map do |sizes|
        notes = MB::Sound::Notes.new(make.call, sustain: false)
        render(notes.trigger, (0.25 * rate).round, sizes)
      end

      renders.each { |r| expect(r).to eq(renders[2]) }
      expect(nonzero(renders[2])).to eq(expected_frames.uniq)
    end

    it 'maps kinds to notes, velocity to an attribute, and adds poly pressure' do
      ev = 100.hz.sine.at(0.5).detect.notes(:peak, :trough, notes: { peak: MB::Sound::C2, trough: 50 }, velocity: :amplitude, scale: 0.5, pressure: :hz)
      events = ev.reader.events(0r, 0.1r)
      ons = events.select(&:note_on?)
      expect(ons.map(&:note).first(2)).to eq([MB::Sound::C2.number, 50])
      expect(ons.map(&:velocity)).to all(be_within(1e-6).of(1.0))
      press = events.select { |e| e.type == :poly_pressure }
      expect(press.length).to eq(ons.length)
      expect(press.map(&:time)).to eq(ons.map(&:time))
      # Notes last LENGTH (30 ms)
      off = events.find(&:note_off?)
      expect(off.time - ons[0].time).to eq(Rational(1440, 48000))
    end

    it 'plays the detected frequency with note: :pitch' do
      ons = 220.hz.sine.detect(lookahead: 0).notes(:up, note: :pitch).reader.events(0r, 0.05r).select(&:note_on?)
      expect(ons.length).to be > 5
      expect(ons.map(&:note)).to all(be_within(0.01).of(MB::Sound::A3.number))
    end

    it 'holds a pitch follower note while the pitch stays, ending it after the crossings stop' do
      line = MB::Sound.seq(MB::Sound::A3.n8, MB::Sound::C4.n8).synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.001, 0.01, 1, 0.001) }
      events = line.detect(lookahead: 0).notes(:up, note: :pitch, length: :next).reader.events(0r, 1r)
      ons = events.select(&:note_on?)
      expect(ons.map { |e| e.note.round }).to eq([MB::Sound::A3.number, MB::Sound::C4.number])
      off = events.select(&:note_off?).last
      # (the line ends after two eighths at 120 BPM: 0.5 s, plus its release)
      expect(off.time.to_f).to be_within(0.06).of(0.5 + 0.05)
    end

    it 'gives the detector input delayed by the latency as #dry, lined up with the events' do
      ev = 50.hz.sine.detect(lookahead: 10.ms).notes(:peak)
      notes = MB::Sound::Notes.new(ev, sustain: false)
      trig = notes.trigger
      dry = ev.dry
      t = render(trig, 9600, [512])
      d = render(dry, 9600, [512])
      hits = nonzero(t)
      expect(hits).not_to be_empty
      hits.each { |i| expect(d[i]).to be_within(0.001).of(1.0) }
    end

    it 'holds each note until just after the next starts with length: :next (legato)' do
      events = 100.hz.sine.detect(lookahead: 0).notes(:up, length: :next).reader.events(0r, 0.035r)
      expect(events.map(&:type)).to eq(%i[note_on note_on note_off note_on note_off note_on note_off])
      expect(events[1].time).to eq(events[2].time)
    end

    it 'lasts as long as the excursion past a limit' do
      ev = 100.hz.sine.detect(lookahead: 2.ms).notes(:above, level: 0.5)
      events = ev.reader.events(0r, 0.03r)
      ons = events.select(&:note_on?)
      offs = events.select(&:note_off?)
      expect(ons.length).to eq(3)
      expect(offs.length).to eq(3)
      ons.zip(offs).each { |on, off| expect((off.time - on.time) * 48000).to be_within(2).of(160) } # a third of a period
    end

    it 'plays a kick on every onset by default (General MIDI)' do
      ons = 100.hz.sine.until(0.05).detect.notes(:onset, level: 0.3).reader.events(0r, 0.2r).select(&:note_on?)
      expect(ons.map(&:note)).to eq([36])
    end

    it 'captures the events into a clip lined up with the input' do
      MB::Sound.bpm(120)
      riff = 2.hz.sine.detect.notes(:peak).clip(1)
      expect(riff).to be_a(MB::Sound::Sequence::Clip)
      # Peaks of a 2 Hz sine every half second from 125 ms: at 120 BPM a
      # whole note is 2 s (the first is at the start: the signal starts at
      # zero, so its first half-cycle counts)
      starts = riff.events.map { |e| e.start.to_f }
      expect(starts.length).to eq(4)
      starts.each_with_index { |s, k| expect(s).to be_within(0.001).of((0.125 + 0.5 * k) / 2) }
    end

    it 'ends when the signal ends' do
      ev = 100.hz.sine.until(0.05).detect(lookahead: 0).notes(:up)
      r = ev.reader
      r.events(0r, 0.1r)
      expect(r.ended?).to eq(true)
    end
  end

  describe 'GraphNode#on' do
    it 'mixes the delayed input with a voice per event, the same at any buffer size' do
      make = -> {
        MB::Sound.seed(3)
        55.hz.sine.at(0.5).on(:extremes, lookahead: 5.ms, voices: 4) { |e| e.trigger.ping(2400, decay: 0.01) }
      }
      a = render(make.call, 9600, [800])
      b = render(make.call, 9600, [128])
      c = render(make.call, 9600, [1])
      # (the same events; the pings' kernel rounds differently by buffer)
      expect((b - a).abs.max).to be < 1e-6
      expect((c - a).abs.max).to be < 1e-6
      # The pings add to the dry sine
      dry = render(55.hz.sine.at(0.5).delay(240.samples), 9600, [800])
      expect((a - dry).abs.max).to be > 0.1
    end

    it 'gives only the voices with dry: 0' do
      out = render(55.hz.sine.on(:peak, dry: 0) { |e| e.trigger }, 4800, [800])
      # (peaks of 55 Hz at 4.5, 22.7, ... ms, landing 50 ms later)
      expect(out.to_a.count { |v| v > 0 }).to eq(3)
    end

    it 'prints itself back as Ruby, also as on_event' do
      g = 55.hz.sine.on(:extremes, lookahead: 5.ms) { |e| e.trigger.ping(2400, decay: 0.01) }
      expect(g.to_ruby).to include('.on(:extremes, lookahead: 5.ms) { |e|')
      expect(g.to_ruby).to include('e.trigger.ping(2400, decay: 0.01)')
      # (an alias prints as the canonical name)
      expect(55.hz.sine.on_event(:up) { |e| e.trigger }.to_ruby).to include('.on(:up) { |e|')
    end

    it 'saves and loads as a graph document with the same sound' do
      make = -> { MB::Sound.seed(77); 55.hz.sine.at(0.5).on(:extremes, lookahead: 5.ms) { |e| e.trigger.ping(2400, decay: 0.01) * (MB::Sound.noise * 0.1 + 1) } }
      text = MB::Sound::GraphIO.dump(make.call)
      MB::Sound.rewind
      ref = render(make.call, 4800, [800])
      MB::Sound.rewind
      MB::Sound.seed(77)
      got = render(MB::Sound::GraphIO.load(text), 4800, [800])
      expect(got).to eq(ref)
    end

    it 'says how to call it without a block, and what the latency is called' do
      expect { 55.hz.sine.on(:peak) }.to raise_error(ArgumentError, /on\(:peak\) \{ \|e\|/)
      expect { 55.hz.sine.on(:peak, latency: 5.ms) { |e| e.trigger } }.to raise_error(ArgumentError, /lookahead:/)
    end
  end

  describe 'allocation (torn-woofer-1)' do
    # A sink as the bundle's: named parameters (a splat would allocate)
    let(:sink) do
      Class.new { def signal_event(kind, n, idx, t, value, amplitude, slope, accel) = nil }.new
    end

    it 'allocates no object per buffer in steady state, turns and all' do
      buf = Numo::SFloat.new(800).seq.map { |i| Math.sin(i * 0.05) * 0.8 + 0.3 }
      d = MB::Sound::SignalEvents::Detector.new(sink, turns: true)
      d.add_level(0.5)
      d.add_limit(0.9)
      200.times { d.run(buf, 800) }
      m = AllocationBudget.measure(buffers: 100) { d.run(buf, 800) }
      expect(m.objects_per_buffer).to be <= 1, m.report
    end
  end
end
