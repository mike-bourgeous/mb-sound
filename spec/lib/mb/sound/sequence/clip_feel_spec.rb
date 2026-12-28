RSpec.describe(MB::Sound::Sequence::Clip, :midi_transforms) do
  let(:riff) { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::B4).n8 }

  # [value, start] of each note-on edge of +clip+ in +cycles+ loop cycles.
  def played(clip, cycles = 1)
    clip.edges(0r, clip.length * cycles).select { |_, type, _, _| type == :on }.map { |t, _, e, _| [e.value, t] }
  end

  describe '#humanize' do
    it 'moves notes both ways by up to the time, repeatably from the seed' do
      h = riff.humanize(1.n64, seed: 2)
      offsets = h.events.zip(riff.events).map { |a, b| a.start - b.start }
      expect(offsets.map(&:abs).max).to be <= 1/64r
      expect(offsets.any?(&:negative?) || h.events.first.start == 0).to eq(true)
      expect(riff.humanize(1.n64, seed: 2).events).to eq(h.events)
      expect(riff.humanize(1.n64, seed: 3).events).not_to eq(h.events)
      # (each still ends where the next begins)
      expect(h.events.each_cons(2).map { |a, b| b.start - a.end_time }.uniq).to eq([0])
      expect(h.events.map(&:legato).uniq).to eq([99/100r])
    end

    it 'keeps non-looping notes from starting before 0' do
      h = riff.humanize(1/16r, seed: 1)
      expect(h.events.map(&:start).min).to be >= 0
    end

    it 'humanizes loops per cycle, the same in every cycle with vary: false' do
      l = riff.loop.humanize(1/16r, seed: 1, vary: false)
      expect(l.variations.length).to eq(1)
      expect(l.to_s).to include('vary: false')
      expect(l.events_for(0)).not_to eq(riff.loop.events)
      expect(l.events_for(0)).to eq(l.events_for(5))
      # Starts stay relative to their own cycle (no wrapping)
      expect(l.events_for(0).map(&:start)).to all(be_between(-1/16r, riff.length + 1/16r))
      c1 = played(l, 3).select { |_, t| t >= riff.length && t < 2 * riff.length }
      c2 = played(l, 3).select { |_, t| t >= 2 * riff.length }.map { |v, t| [v, t - riff.length] }
      expect(c2).to eq(c1)
    end

    # Notes per grid step (an eighth) over +cycles+ cycles of +clip+: a
    # Hash of step index => played note values.
    def steps(clip, cycles)
      played(clip, cycles).group_by { |_, t| (t * 8).round }.transform_values { |l| l.map(&:first) }
    end

    [true, false].each do |vary|
      it "plays every note exactly once across loop boundaries (vary: #{vary})" do
        values = riff.events.map(&:value)
        30.times do |seed|
          l = riff.loop.humanize(1/32r, seed: seed, vary: vary)
          got = steps(l, 6).reject { |i, _| i >= 24 } # (the next cycle's early downbeat may land before 3)
          expected = (0...24).to_h { |i| [i, [values[i % 4]]] }
          expect(got).to eq(expected), "seed #{seed}: #{played(l, 6).inspect}"
        end
      end
    end

    it 'plays the default +/-4 ms feel of the round-2 riff with every downbeat (listening bug 2026-10-10)' do
      r = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::E4, MB::Sound::C4, MB::Sound::D4, MB::Sound::B3).n8.loop
      h = r.humanize(velocity: 0.3)
      got = h.edges(0r, 6r).select { |_, type, _, _| type == :on }.group_by { |t, *| (t * 8).round }
      expect(got.keys.sort).to eq((0...48).to_a)
      expect(got.values.map(&:length).uniq).to eq([1])
    end

    describe 'notes moved across the loop boundary' do
      let(:base) { MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::B4).n8.loop }
      # Odd cycles move their first note 1/64 earlier, every cycle moves its
      # last note 1/8 + 1/64 later (1/64 past the cycle's end)
      let(:moved) {
        v = MB::Sound::Sequence::Clip::Variation.new(name: 'test', block: ->(events, cycle, _clip) {
          events.each_with_index.map { |e, i|
            if i == 0 && cycle.odd?
              e.with(start: e.start - 1/64r)
            elsif i == 3
              e.with(start: e.start + 1/8r + 1/64r)
            else
              e
            end
          }
        })
        MB::Sound::Sequence::Clip.new(base.events, length: base.length, loop: true, variations: [v])
      }

      def ons(clip, from, to, early: false)
        clip.edges(from, to, early: early).select { |_, type, _, _| type == :on }.map { |t, _, e, c| [e.value, t, c] }
      end

      it 'plays early notes at the end of the previous cycle and late ones in the next, once each' do
        c, e, g, b = base.events.map(&:value)
        expect(ons(moved, 0r, 1r)).to eq([
          [c, 0r, 0], [e, 1/8r, 0], [g, 1/4r, 0],
          [c, 1/2r - 1/64r, 1], [b, 1/2r + 1/64r, 0], [e, 5/8r, 1], [g, 3/4r, 1],
        ])
        # Cycle 1's late note plays in the next read; cycle 3's early
        # downbeat in this one
        expect(ons(moved, 1r, 3/2r)).to eq([
          [c, 1r, 2], [b, 1r + 1/64r, 1], [e, 9/8r, 2], [g, 5/4r, 2], [c, 3/2r - 1/64r, 3],
        ])
      end

      it 'matches when read in any block sizes' do
        whole = ons(moved, 0r, 3r)
        [1/7r, 1/16r, 1/64r, 1/3r].each do |step|
          parts = (0...(3 / step).ceil).flat_map { |i| ons(moved, i * step, MB::M.min((i + 1) * step, 3r)) }
          expect(parts).to eq(whole), "step #{step}"
        end
      end

      it 'plays the first cycle\'s early notes at 0' do
        v = MB::Sound::Sequence::Clip::Variation.new(name: 'early', block: ->(events, _cycle, _clip) {
          events.map { |e| e.with(start: e.start - 1/64r) }
        })
        clip = MB::Sound::Sequence::Clip.new(base.events, length: base.length, loop: true, variations: [v])
        expect(ons(clip, 0r, 1/2r).map { |v_, t, _| [v_, t] }).to eq([
          [base.events[0].value, 0r], [base.events[1].value, 1/8r - 1/64r], [base.events[2].value, 1/4r - 1/64r],
          [base.events[3].value, 3/8r - 1/64r], [base.events[0].value, 1/2r - 1/64r],
        ])
      end

      it 'plays a launched cycle\'s early notes at the read start with early: true' do
        expect(ons(moved, 1/2r, 5/8r).map(&:first)).not_to include(base.events[0].value)
        expect(ons(moved, 1/2r, 5/8r, early: true).first).to eq([base.events[0].value, 1/2r, 1])
        # Notes of earlier cycles don't move
        expect(ons(moved, 1/2r + 1/32r, 5/8r, early: true).map(&:first)).not_to include(base.events[0].value)
      end

      it 'unrolls with #repeat and #| without notes before 0' do
        r = moved.send(:repeated, 3)
        expect(r.events.map(&:start).min).to eq(0)
        expect(r.events.length).to eq(12)
        expect(r.events.map(&:start)).to include(1/2r - 1/64r)
        expect((moved | base).events.map(&:start).min).to eq(0)
      end
    end

    it 'changes velocities with velocity:' do
      v = riff.humanize(0r + 1/1024r, velocity: 0.3, seed: 1).events.map(&:velocity)
      expect(v).to all(be_between(0.75 * 0.7, 0.75 * 1.3))
      expect(v.uniq.length).to be > 1
    end

    it 'defaults to +/-4 ms, varying every cycle of a loop' do
      h = riff.humanize(seed: 5)
      whole = 240.0 / MB::Sound::Sequence.transport.bpm
      offsets = h.events.zip(riff.events).map { |a, b| (a.start - b.start) * whole }
      expect(offsets.map(&:abs).max).to be <= 0.004 + 1e-9
      expect(offsets.map(&:abs).max).to be > 0.001
      l = riff.loop.humanize(seed: 5)
      expect(l.variations.length).to eq(1)
      expect(played(l, 2).first(4)).not_to eq(played(l, 2).last(4).map { |v, t| [v, t - riff.length] })
      expect(riff.humanize.variations).to be_empty
    end

    it 'varies every cycle with vary: true' do
      l = riff.loop.humanize(1.n32, seed: 4, vary: true)
      c0 = played(l, 2).first(4)
      c1 = played(l, 2).last(4).map { |v, t| [v, t - riff.length] }
      expect(c0).not_to eq(c1)
      expect(played(l, 2)).to eq(played(riff.loop.humanize(1.n32, seed: 4, vary: true), 2))
      expect(l.to_s).to include('varying humanize')
    end
  end

  describe '#quantize' do
    it 'moves notes to the nearest step, all or part of the way' do
      loose = MB::Sound::Sequence::Clip.new([
        MB::Sound::Sequence::Event.new(start: 1/64r, length: 1/8r, value: 60, velocity: 0.75),
        MB::Sound::Sequence::Event.new(start: 7/64r + 1/8r, length: 1/8r, value: 62, velocity: 0.75),
      ], length: 1/2r)
      expect(loose.quantize(16).events.map(&:start)).to eq([0r, 1/4r])
      expect(loose.quantize(16, amount: 0.5).events.map(&:start)).to eq([1/128r, 1/4r - 1/128r])
      expect(loose.quantize(8, ends: true).events.map(&:length)).to eq([1/8r, 1/8r])
    end
  end

  describe '#swing' do
    it 'moves every second step of each pair' do
      s = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::B4).n16.swing(2/3r)
      expect(s.events.map(&:start)).to eq([0r, 1/12r, 1/8r, 5/24r])
      expect(s.events.map(&:length)).to eq([1/12r, 1/24r, 1/12r, 1/24r])
      expect(riff.swing(0.5).events.map(&:start)).to eq(riff.events.map(&:start))
    end
  end

  describe '#chance, #every, and step marks' do
    it 'drops notes with a probability per cycle, repeatably' do
      c = riff.loop.chance(0.5)
      a = played(c, 8)
      expect(a.length).to be_between(8, 24)
      expect(played(riff.loop.chance(0.5), 8)).to eq(a)
    end

    it 'plays notes every nth cycle from a cycle (trig conditions)' do
      c = (MB::Sound.seq(MB::Sound::C4) | MB::Sound.seq(MB::Sound::E4.every(2, from: 2))).loop
      starts = played(c, 4).map { |v, t| [v, t / c.length] }
      expect(starts).to eq([[60, 0r], [60, 1r], [64, 3/2r], [60, 2r], [60, 3r], [64, 7/2r]])
      expect(MB::Sound.seq(MB::Sound::C4).every(3).events.first.condition).to eq([3, 1])
      expect(MB::Sound.seq(MB::Sound::C4.maybe(0.25)).events.first.probability).to eq(0.25)
      expect(riff.every(4, from: 4).events.map(&:condition).uniq).to eq([[4, 4]])
    end

    it 'validates' do
      expect { riff.chance(2) }.to raise_error(ArgumentError, /probability/)
      expect { MB::Sound::C4.every(0) }.to raise_error(ArgumentError, /every/)
    end
  end

  describe '#permute(vary: true)' do
    it 'plays a new order every cycle, repeatably' do
      c = riff.loop.permute(vary: true, seed: 5)
      orders = 4.times.map { |i| c.events_for(i).map(&:value) }
      expect(orders.uniq.length).to be > 1
      orders.each { |o| expect(o.sort).to eq([60, 64, 67, 71]) }
      expect(4.times.map { |i| riff.loop.permute(vary: true, seed: 5).events_for(i).map(&:value) }).to eq(orders)
      expect(c.events_for(1).map(&:start)).to eq(riff.events.map(&:start))
    end

    it 'keeps varying through transforms and loops, and unrolls in repeats' do
      c = riff.loop.permute(vary: true, seed: 5)
      t = c.transpose(12)
      expect(t.events_for(2).map(&:value)).to eq(c.events_for(2).map { |e| e.value + 12 })
      r = nil
      expect { r = c.repeat(2) }.not_to output.to_stderr # (bg and swap say it stops; take-friction-2)
      expect(r.events.map(&:value)).to eq(c.events_for(0).map(&:value) + c.events_for(1).map(&:value))
    end

    it 'turns a Seq into a varying Clip' do
      expect(riff.permute(vary: true)).not_to be_a(MB::Sound::Sequence::Seq)
    end
  end

  describe '#bake' do
    it 'bakes echoes of a non-looping clip into a longer clip' do
      b = MB::Sound.seq(MB::Sound::C4).n8.bake(MB::Sound.echo(1.n8, 2, pitch: 12, velocity: 0.5))
      expect(b.events.map { |e| [e.value, e.start, e.length, e.velocity] }).to eq([
        [60, 0r, 99/800r, 0.75], [72, 1/8r, 99/800r, 0.375], [84, 1/4r, 99/800r, 0.1875],
      ])
      expect(b.length).to eq(3/8r)
      expect(b.looping?).to eq(false)
    end

    it 'wraps echoes of a loop into the same loop length' do
      b = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.bake(MB::Sound.echo(3.n16, 2, pitch: 12, velocity: 0.5))
      expect(b.looping?).to eq(true)
      expect(b.length).to eq(3/8r)
      expect(b.events.map { |e| [e.value, e.start] }).to eq([
        [81, 0r], [57, 0r], [76, 1/16r], [84, 1/8r], [60, 1/8r], [69, 3/16r], [88, 1/4r], [64, 1/4r], [72, 5/16r],
      ])
    end

    it 'bakes arps and blocks, and remembers the derivation for swaps' do
      chord = (MB::Sound.seq(MB::Sound::A3.n2) & MB::Sound.seq(MB::Sound::C4.n2) & MB::Sound.seq(MB::Sound::E4.n2)).loop
      b = chord.bake(MB::Sound.arp(:up, 16))
      expect(b.events.map(&:value)).to eq([57, 60, 64, 57, 60, 64, 57, 60])
      expect(b.events.map(&:length).uniq).to eq([1/32r])

      s = MB::Sound.seq(MB::Sound::C4).n4.bake { |st| st.transpose(2) }
      expect(s.events.map(&:value)).to eq([62])
      expect(s.source).to be_a(MB::Sound::Sequence::Clip)
      expect(s.rederive(MB::Sound.seq(MB::Sound::D4).n4).events.map(&:value)).to eq([64])
    end

    it 'gives the same clip at any tempo for Duration lengths' do
      a = MB::Sound.seq(MB::Sound::C4).n8.bake(MB::Sound.echo(1.n8, 2))
      old = MB::Sound::Sequence.transport.bpm
      MB::Sound::Sequence.transport.bpm = 97
      b = MB::Sound.seq(MB::Sound::C4).n8.bake(MB::Sound.echo(1.n8, 2))
      expect(b.events).to eq(a.events)
    ensure
      MB::Sound::Sequence.transport.bpm = old
    end

    it 'bakes several cycles of a varying loop with cycles:, wrapping from the last' do
      line = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::B4).n8.loop.permute(vary: true, seed: 1)
      b = line.bake(MB::Sound.echo(1.n8, 1, pitch: 12), cycles: 3)
      expect(b.length).to eq(3 * line.length)
      dry = b.events.select { |e| e.velocity == 0.75 && e.value < 72 }.map(&:value)
      expect(dry).to eq((0..2).flat_map { |c| line.events_for(c).map(&:value) })
      # The first echo (at 1/8) comes from cycle 2's last note, wrapped around
      wrapped = b.events.find { |e| e.start == 0 && e.value >= 72 }
      expect(wrapped.value).to eq(line.events_for(2).last.value + 12)
    end

    it 'plays out cycle conditions per baked cycle' do
      c = MB::Sound.seq(MB::Sound::C4, MB::Sound::E4.every(2, from: 2)).n4.loop
      b = c.bake(->(s) { s }, cycles: 2)
      expect(b.events.map { |e| [e.value, e.start] }).to eq([[60, 0r], [60, 1/2r], [64, 3/4r]])
      r = nil
      expect { r = c.repeat(2) }.not_to output.to_stderr # (bg and swap say it stops; take-friction-2)
      expect(r.events.map { |e| [e.value, e.start] }).to eq([[60, 0r], [60, 1/2r], [64, 3/4r]])
    end

    it 'needs a transform' do
      expect { riff.bake }.to raise_error(ArgumentError, /transform/)
    end
  end

  # clip-baked-1 (the maintainer, 2026-12-06: `bg :keys,
  # L.gen.chord_pad.call.doubletime.strum` refused a Stream; "I'd like the
  # generator to be able to run and vary itself forever still with strum")
  describe 'baked clip transforms (Stream::CLIP_BAKED: echo, arp, strum, chord)' do
    let(:chords) { MB::Sound.seq([MB::Sound::C4, MB::Sound::E4, MB::Sound::G4], [MB::Sound::A3, MB::Sound::C4, MB::Sound::E4]).n2.loop }
    let(:transport) { MB::Sound::Sequence::Transport.new(bpm: MB::Sound::Sequence.current_transport.bpm) }
    let(:lfo) { 3.bars.lfo.at(0.01..1) }

    # [note, whole notes] of every note-on of +stream+ (a clip's live
    # stream) read from timeline 0 for +bars+ bars.
    def live_ons(stream, bars)
      [stream, *stream.graph].grep(MB::Sound::Sequence::TimelineNode).uniq.each { |n| n.start_at(0r, transport: transport) }
      reader = stream.reader
      out = []
      (transport.seconds_of(bars * transport.bar_length) * 4).ceil.times do
        out.concat(reader.next(1/4r).select(&:note_on?).map { |e| [e.note, transport.whole_notes_of(e.time)] })
      end
      out.sort_by { |n, t| [t, n] }
    end

    def expect_same_ons(a, b)
      expect(a.map(&:first)).to eq(b.map(&:first))
      a.zip(b).each { |(_, x), (_, y)| expect(x.to_f).to be_within(1e-9).of(y.to_f) }
    end

    it 'returns Clips equal to the bakes, wrapping a loop\'s notes to its start' do
      { strum: [30.ms, :up], arp: [:up, 16], chord: [:power] }.each do |name, args|
        c = chords.public_send(name, *args)
        expect(c).to be_a(MB::Sound::Sequence::Clip), name.to_s
        expect(c).to be_looping
        expect(c.length).to eq(chords.length)
        expect(c.events).to eq(chords.bake(MB::Sound.public_send(name, *args)).events), name.to_s
      end
      # A strum of the loop's last chord wraps to its start
      late = MB::Sound.seq(nil, [MB::Sound::C4, MB::Sound::E4, MB::Sound::G4]).n4.loop.strum(1.n4)
      expect(late.events.map { |e| [e.value, e.start] }.sort).to eq([[60, 1/4r], [64, 3/8r], [67, 0r]])
      # Tempo lengths: 30 ms at the tempo when the clip is made
      st = chords.strum(30.ms)
      expect(transport.seconds_of(st.events[2].start - st.events[0].start)).to be_within(1e-9).of(0.03)
      expect(chords.arp(:up, 16).events.map(&:start).each_cons(2).map { |a, b| b - a }.uniq).to eq([1/16r])
      expect(chords.chord(:power).events.length).to eq(12)
      # The live stream is still there
      expect(chords.stream.strum(30.ms)).to be_a(MB::Sound::MIDI::Stream)
    end

    it 'strums, arpeggiates, and chords each generated cycle, generating forever' do
      gen = MB::Sound::Sequence::Clip.generate(1.bar, seed: 3) { |cycle, dice|
        root = [48, 53, 55, 50][cycle % 4] + (dice.chance(0.5, :up) ? 12 : 0)
        [[0r, 1/2r, root, 0.5], [0r, 1/2r, root + 4, 0.5], [0r, 1/2r, root + 7, 0.5]]
      }
      { strum: [20.ms], arp: [:up, 8], chord: [12.st] }.each do |name, args|
        c = gen.public_send(name, *args)
        expect(c.send(:generated?)).to eq(true), name.to_s
        expect(c.events_for(16).map(&:value)).not_to eq(c.events_for(12).map(&:value)) if name != :arp
        expect_same_ons(played(c, 20).map { |v, t| [v, t] }.sort_by { |v, t| [t, v] }, live_ons(gen.stream.public_send(name, *args), 20))
      end
    end

    it 'plays the maintainer\'s chain: a generator strummed, every cycle different, every chord strummed' do
      c = MB::Sound::L.gen.chord_pad.call.doubletime.strum
      expect(c).to be_a(MB::Sound::Sequence::Clip)
      expect(c.send(:generated?)).to eq(true)
      cycles = (0...16).map { |k| c.events_for(k) }
      expect(cycles.map { |ev| ev.map(&:value) }.uniq.length).to be > 4
      cycles.each do |ev|
        starts = ev.sort_by(&:value).map(&:start)
        expect(starts).to eq(starts.sort)
        expect(transport.seconds_of(starts.last - starts.first)).to be_within(1e-9).of(0.03)
      end
    end

    it 'reads a moving strum spread once per chord at its clip position, per cycle, as the live stream does' do
      # A loop: each cycle reads the LFO anew (a bake would keep one cycle's reads)
      s = chords.strum(lfo)
      expect(s).to be_a(MB::Sound::Sequence::Clip)
      expect_same_ons(played(s, 6).sort_by { |v, t| [t, v] }, live_ons(chords.stream.strum(lfo), 6))
      wrapped = MB::Sound::MIDI::Param.wrap(lfo, 'x')
      spreads = (0...6).flat_map { |k|
        [0r, 1/2r].map { |at|
          notes = s.events_for(k).select { |e| e.start >= at && e.start < at + 1/2r }
          expected = MB::Sound::ValueSource.value_at(wrapped, k * chords.length + at, transport: transport)
          got = transport.seconds_of(notes.map(&:start).max - notes.map(&:start).min).to_f
          expect(got).to be_within(1e-6).of(expected) # (seconds as Rationals: Duration.rational)
          got
        }
      }
      expect(spreads.uniq.length).to be >= 3

      # The maintainer's line without the bake: a generator, 16+ cycles
      gen = MB::Sound::L.gen.chord_pad.call.doubletime
      g = gen.strum(lfo)
      expect(g.send(:generated?)).to eq(true)
      (0...18).each do |k|
        ev = g.events_for(k)
        expected = MB::Sound::ValueSource.value_at(wrapped, k * gen.length, transport: transport)
        expect(transport.seconds_of(ev.map(&:start).max - ev.map(&:start).min).to_f).to be_within(1e-6).of(expected)
      end
      expect_same_ons(played(g, 18).sort_by { |v, t| [t, v] }, live_ons(gen.stream.strum(lfo), 18))

      # And with the bake he wrote, cycles: 12 (now accepted)
      b = gen.bake(MB::Sound.strum(lfo), cycles: 12)
      expect_same_ons(played(b, 1).sort_by { |v, t| [t, v] }, played(g, 12).sort_by { |v, t| [t, v] })
    end

    # clip-baked-2 (the maintainer, 2026-12-06: `L.gen.chord_pad.call.doubletime.strum(..., :alternate)`
    # plays one chord per cycle, "so :alternate wouldn't alternate")
    describe 'counts over the run (an :alternate or :random strum, a :random arp)' do
      include BufferSizeHelpers

      let(:gen) { MB::Sound::L.gen.chord_pad.call.doubletime }
      let(:odd) { MB::Sound.seq([MB::Sound::C4, MB::Sound::E4, MB::Sound::G4], [MB::Sound::A3, MB::Sound::C4, MB::Sound::E4], [MB::Sound::F3, MB::Sound::A3, MB::Sound::C4]).n4.loop }

      # The notes of each chord (note-ons at one time, within +window+
      # whole notes of its first) in the order they're played.
      def strokes(ons, window = 1/16r)
        ons.sort_by { |v, t| [t, v] }.slice_when { |(_, a), (_, b)| b - a > window }.map { |c| c.sort_by { |v, t| [t, v] }.map(&:first) }
      end

      it 'plays one chord per cycle of the maintainer\'s generator (doubletime: one bar each)' do
        expect(gen.length).to eq(1r)
        (0...16).each do |k|
          expect(gen.events_for(k).map(&:start).uniq).to eq([0r])
        end
      end

      it 'alternates and shuffles chord after chord over 16+ cycles, as the live stream does' do
        cases = {
          'alternate strum on the generator' => [gen, :strum, [30.ms, :alternate]],
          'random strum on the generator' => [gen, :strum, [30.ms, :random], { seed: 4 }],
          'random arp on the generator' => [gen, :arp, [:random, 16], { seed: 5 }],
          'alternate strum on a loop of three chords' => [odd, :strum, [20.ms, :alternate]],
          'random strum on a loop' => [odd, :strum, [20.ms, :random], { seed: 6 }],
          'random arp on a loop' => [odd, :arp, [:random, 16], { seed: 7 }],
        }
        cases.each do |name, (clip, op, args, kwargs)|
          kwargs ||= {}
          c = clip.public_send(op, *args, **kwargs)
          expect(c).to be_a(MB::Sound::Sequence::Clip), name
          cycles = (16 / clip.length).ceil
          baked = played(c, cycles)
          live = live_ons(clip.stream.public_send(op, *args, **kwargs), cycles * clip.length)
          expect(baked.length).to be > 30, name
          expect_same_ons(baked.sort_by { |v, t| [t, v] }, live)
        end

        # Strokes really alternate cycle to cycle (they all went down before)
        s = strokes(played(gen.strum(30.ms, :alternate), 16))
        expect(s.length).to eq(16)
        s.each_with_index { |notes, i| expect(notes).to eq(i.even? ? notes.sort : notes.sort.reverse), "chord #{i}" }
        # Random steps differ from cycle to cycle (they repeated before)
        r = gen.arp(:random, 16, seed: 5)
        expect((0...8).map { |k| r.events_for(k).map(&:value) }.uniq.length).to be > 4
      end

      it 'gives a cycle a launch or seek lands on the counts of the cycles before it' do
        [[gen, [30.ms, :alternate]], [gen, [30.ms, :random, { seed: 4 }]], [odd, [20.ms, :alternate]]].each do |clip, (spread, dir, kw)|
          from_start = clip.strum(spread, dir, **(kw || {}))
          played(from_start, 16)
          [10, 3, 15, 10].each do |k|
            seeked = clip.strum(spread, dir, **(kw || {}))
            expect(seeked.events_for(k)).to eq(from_start.events_for(k)), "#{dir} cycle #{k}"
            expect(seeked.events_for(k - 1)).to eq(from_start.events_for(k - 1))
          end
        end
        # Late cycles (cycle-counters-1: counted from checkpoints and the
        # count-only pass, shared between clips) as every cycle baked from
        # the start (CycleCounters :bake, the reference: nothing shared)
        cc = MB::Sound::Sequence::Clip::CycleCounters
        cases = [[gen, :strum, [30.ms, :alternate]], [gen, :strum, [30.ms, :random], { seed: 4 }], [odd, :strum, [20.ms, :alternate]],
                 [gen, :arp, [:random, 16], { seed: 5 }]]
        # (cycle 1000 only for the alternate strum and the arp: the bakes
        # take ~0.5 s per thousand cycles)
        late = ->(i) { i == 0 || i == 3 ? slow_tier([400, 1000]) : [400] }
        begin
          cc.mode = :bake
          expected = cases.each_with_index.map { |(clip, op, args, kw), i| late.(i).map { |k| clip.public_send(op, *args, **(kw || {})).events_for(k) } }
          cc.mode = :count
          cases.each_with_index do |(clip, op, args, kw), i|
            want = expected[i]
            expect(late.(i).map { |k| clip.public_send(op, *args, **(kw || {})).events_for(k) }).to eq(want), "#{op} #{args} late"
            # (a second clip of the same Ruby: shared checkpoints)
            expect(late.(i).map { |k| clip.public_send(op, *args, **(kw || {})).events_for(k) }).to eq(want), "#{op} #{args} shared"
          end
        ensure
          cc.mode = :count
          cc::Shared.forget
        end

        # A seeded random strum draws from its one seed whatever the order
        a = gen.strum(30.ms, :random, seed: 4)
        b = gen.strum(30.ms, :random, seed: 4)
        expect((0..9).to_a.reverse.map { |k| b.events_for(k) }.reverse).to eq((0..9).map { |k| a.events_for(k) })
      end

      it 'plays the same at any buffer size' do
        quick = MB::Sound::Sequence::Clip.generate(1.n4, seed: 3) { |cycle, dice|
          root = [48, 53, 55, 50][cycle % 4] + (dice.chance(0.5, :up) ? 12 : 0)
          [[0r, 1/8r, root, 0.5], [0r, 1/8r, root + 4, 0.5], [0r, 1/8r, root + 7, 0.5]]
        }
        make = -> { quick.strum(1.n16, :alternate).synth(voices: 3) { |v| v.tone.sine * v.amp_env(0.001, 0.02, 0.5, 0.01) } }
        expect_invariant(make, seconds: 2.1, sizes: [[128], [1]], one_sample_seconds: 0.65)
      end

      # his-notes-2 (the maintainer, 2026-12-26, of
      # `seq([C3, E3, G3, B3, D4, F4]).n4.strum(1.n32, :alternate).loop`:
      # "alternate strum is only going :down"): the strum came before the
      # loop, so one chord was baked, going down, and repeated
      describe 'an :alternate strum looped after it' do
        let(:chord) { MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::B3]).n4 }
        let(:down) { [48, 52, 55, 59] }
        let(:values) { ->(clip) { clip.events.map(&:value) } }

        it 'goes down, up, down, each stroke as the one-way strum plays it, from any cycle' do
          c = chord.strum(1.n32, :alternate).loop
          both = chord.strum(1.n32, :down) | chord.strum(1.n32, :up)
          expect([c.length, c.events, c.looping?]).to eq([both.length, both.events, true])
          expect(played(c, 3).map(&:first)).to eq((down + down.reverse) * 3)
          expect(c.edges(c.length * 200, c.length * 201).select { |_, type, _, _| type == :on }.map { |_, _, e, _| e.value }).to eq(down + down.reverse) # (a seek)
          three = odd.repeat(1).strum(20.ms, :alternate).loop
          expect(strokes(played(three, 2)).map { |n| n == n.sort }).to eq([true, false] * 6)
          two = odd.repeat(2).strum(20.ms, :alternate) # (an even number: already right)
          expect([two.loop.length, two.loop.events]).to eq([two.length, two.events])
        end

        it 'keeps the strum through what comes after, a moving spread, and an uneven chord' do
          c = chord.strum(1.n32, :alternate).loop
          both = (chord.strum(1.n32, :down) | chord.strum(1.n32, :up)).loop
          { stretch: [2], retrograde: [], truncate: [1.n8], swing: [0.6], transpose: [12] }.each do |op, args|
            expect(c.public_send(op, *args).events).to eq(both.public_send(op, *args).events), op.to_s
          end
          spread = 4.bars.lfo.at(0.0..0.2)
          expect(chord.strum(spread, :alternate).loop.events).to eq((chord.strum(spread, :down) | chord.strum(spread, :up)).events)
          uneven = MB::Sound.seq(MB::Sound::C2).n2 & MB::Sound.seq([MB::Sound::E3, MB::Sound::G3]).n4
          u = uneven.strum(1.n16, :alternate).loop
          expect(u.events.map(&:end_time).max).to be <= u.length
        end

        # (its other stroke had lengths already cut to 0.99, and no share)
        it 'joins both strokes alike' do
          c = chord.strum(1.n32, :alternate).loop
          expect(c.events.map(&:legato).uniq.length).to eq(1)
          expect(c.legato(1).events.map(&:sounds).uniq).to eq([1/4r])
        end

        it 'does with a count, keeps its notes and the session\'s seeds, and leaves the other directions alone' do
          c = chord.strum(1.n32, :alternate).loop(3)
          expect(c).not_to be_looping
          expect(c.events.sort_by(&:start).map(&:value).each_slice(4).to_a).to eq([down, down.reverse, down])
          chancy = chord.chance(0.5).strum(1.n32, :alternate)
          expect(values.(chancy.loop)).to eq(values.(chancy) + values.(chancy).reverse)
          MB::Sound.seed(3)
          chord.strum(1.n32, :alternate)
          after = MB::Sound.next_seed
          MB::Sound.seed(3)
          chord.strum(1.n32, :alternate).loop
          expect(MB::Sound.next_seed).to eq(after)
          r = chord.strum(1.n32, :random, seed: 4)
          expect((0..3).map { |k| r.loop.events_for(k) }.uniq).to eq([r.events])
        end

        it 'reads back from its Ruby and plays the same at any buffer size' do
          c = chord.strum(1.n32, :alternate).loop
          expect(c.to_ruby).to end_with('.n4.strum(1.n32, :alternate).loop')
          expect(MB::Sound.module_eval(c.to_ruby).events).to eq(c.events)
          make = -> { chord.strum(1.n16, :alternate).loop.synth(voices: 4) { |v| v.tone.sine * v.amp_env(0.001, 0.02, 0.5, 0.01) } }
          expect_invariant(make, seconds: 2.1, sizes: [[128], [1]], one_sample_seconds: 0.65)
        end
      end
    end
  end
end
