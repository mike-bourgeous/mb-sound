require 'tmpdir'
require_relative '../../../../support/midi_writer'

# The RPN / NRPN / 14-bit controller decoder (midi-params-1): the
# maintainer's rule as a table of cases, both kinds and both orders, then
# read boundaries, a MIDI file round trip, and the selection rule shared
# with the bend range tracker.
RSpec.describe(MB::Sound::MIDI::ParamDecoder, :aggregate_failures) do
  let(:w) { described_class::WINDOW }

  # A raw controller at +ms+ milliseconds on +ch+ (0-based).
  def cc(n, v, ms, ch: 0)
    MB::Sound::MIDI::Event.cc_raw(n, v, channel: ch, time: Rational(ms, 1000))
  end

  # The decoded Events of +events+ read in one go to +to_ms+, as
  # [kind, number, value, time ms, flags].
  def decoded(events, to_ms: 1000, decoder: described_class.new)
    decoder.decode(events, Rational(to_ms, 1000)).select { |e| e.type == :param }.map { |e|
      p = e.param
      flags = []
      flags << :msb_only unless p.lsb_received || p.step
      flags << :lsb_only unless p.msb_received || p.step
      flags << :step if p.step
      [p.kind, e.note, e.raw, e.time * 1000, flags, e.channel]
    }
  end

  def nrpn(msb, lsb, ms, ch: 0) = [cc(99, msb, ms, ch: ch), cc(98, lsb, ms, ch: ch)]
  def rpn(msb, lsb, ms, ch: 0) = [cc(101, msb, ms, ch: ch), cc(100, lsb, ms, ch: ch)]

  describe 'complete sequences (a control surface that sends every half every time)' do
    it 'gives one value per change of 99, 98, 6, 38, at the LSB, without waiting' do
      evs = (0...4).flat_map { |i| [*nrpn(1, 23, i * 10), cc(6, 64 + i, i * 10), cc(38, i * 7, i * 10)] }
      expect(decoded(evs)).to eq((0...4).map { |i| [:nrpn, 151, ((64 + i) << 7) | (i * 7), i * 10, [], 0] })
    end

    it 'gives RPNs the same way, each value right after its LSB in the stream' do
      evs = [*rpn(0, 0, 0), cc(6, 12, 0), cc(38, 50, 0)]
      out = described_class.new.decode(evs, 1r)
      expect(out.map { |e| e.type == :param ? :param : e.note }).to eq([101, 100, 6, 38, :param])
      expect(out.last.param.to_h.slice(:kind, :msb, :lsb, :value, :msb_received, :lsb_received, :step)).to eq(
        kind: :rpn, msb: 0, lsb: 0, value: (12 << 7) | 50, msb_received: true, lsb_received: true, step: false
      )
      expect(out.last.to_s).to include('param/ch1 rpn 0 (0:0) Bend Range = 1586') # (names: UI::Poll.param_text)
    end

    it 'detects a controller pair whose MSB is re-sent unchanged: two controllers for the first change, one value from the second' do
      evs = (0...5).flat_map { |i| [cc(0, 1, i * 20), cc(32, i, i * 20)] }
      expect(decoded(evs)).to eq((1...5).map { |i| [:cc14, 0, (1 << 7) | i, i * 20, [], 0] })
    end

    it 'detects pairs whose LSB comes first, and decodes an opted-in pair from its first change' do
      evs = (0...4).flat_map { |i| [cc(39, i, i * 20 + 1), cc(7, 100, i * 20 + 2)] }
      expect(decoded(evs).map(&:first)).to eq([:cc14, :cc14, :cc14])
      expect(decoded(evs, decoder: described_class.new(pairs: [7])).map { |r| r[2] }).to eq((0...4).map { |i| (100 << 7) | i })
    end
  end

  describe 'the rule, row by row (window W, event times)' do
    before { @sel = nrpn(1, 23, 0) }

    it 'MSB then LSB within W: one value at the LSB' do
      expect(decoded([*@sel, cc(6, 10, 1), cc(38, 3, 1 + 5)])).to eq([[:nrpn, 151, 1283, 6, [], 0]])
    end

    it 'an LSB not yet matched, then the MSB within W: one value, the LSB kept' do
      expect(decoded([*@sel, cc(38, 3, 1), cc(6, 10, 4)])).to eq([[:nrpn, 151, 1283, 4, [], 0]])
    end

    it 'an MSB and no LSB by the end of W: LSB 0 at the end of the window' do
      expect(decoded([*@sel, cc(6, 10, 1)])).to eq([[:nrpn, 151, 1280, 1 + w * 1000, [:msb_only], 0]])
    end

    it 'an LSB alone: the remembered MSB with the new LSB at the end of W, nothing without a value' do
      expect(decoded([*@sel, cc(38, 9, 1)])).to eq([])
      expect(decoded([*@sel, cc(6, 10, 1), cc(38, 2, 2), cc(38, 9, 50)])).to eq(
        [[:nrpn, 151, 1282, 2, [], 0], [:nrpn, 151, 1289, 50 + w * 1000, [:lsb_only], 0]]
      )
    end

    it 'pairs an LSB exactly W after the MSB, not one sample later' do
      expect(decoded([*@sel, cc(6, 10, 0), MB::Sound::MIDI::Event.cc_raw(38, 1, time: w)]).map { |r| r[2] }).to eq([1281])
      late = MB::Sound::MIDI::Event.cc_raw(38, 1, time: w + 1r / 48000)
      expect(decoded([*@sel, cc(6, 10, 0), late]).map { |r| [r[2], r[4]] }).to eq([[1280, [:msb_only]], [1281, [:lsb_only]]])
    end

    it 'a second MSB before the first paired: the first goes at once, alone; the new one waits for its LSB' do
      expect(decoded([*@sel, cc(6, 10, 1), cc(6, 11, 2), cc(38, 4, 3)])).to eq(
        [[:nrpn, 151, 1280, 2, [:msb_only], 0], [:nrpn, 151, (11 << 7) | 4, 3, [], 0]]
      )
    end

    it 'a second LSB before the first paired: the first is a fine adjustment at once' do
      evs = [*@sel, cc(6, 10, 0), cc(38, 0, 0), cc(38, 1, 20), cc(38, 2, 21)]
      expect(decoded(evs)).to eq([[:nrpn, 151, 1280, 0, [], 0], [:nrpn, 151, 1281, 21, [:lsb_only], 0], [:nrpn, 151, 1282, 21 + w * 1000, [:lsb_only], 0]])
    end

    it 'a new selection or a reset sends anything waiting first, for the old parameter' do
      expect(decoded([*@sel, cc(6, 10, 1), *nrpn(1, 24, 2)])).to eq([[:nrpn, 151, 1280, 2, [:msb_only], 0]])
      expect(decoded([*@sel, cc(6, 10, 1), cc(121, 0, 2), cc(6, 20, 3)])).to eq([[:nrpn, 151, 1280, 2, [:msb_only], 0]])
    end

    it 'ignores data with nothing selected, only one number half, the null parameter, and after a reset' do
      expect(decoded([cc(6, 10, 1), cc(38, 1, 1)])).to eq([])
      expect(decoded([cc(99, 1, 0), cc(6, 10, 1), cc(38, 1, 1)])).to eq([])
      expect(decoded([cc(98, 23, 0), cc(6, 10, 1), cc(38, 1, 1)])).to eq([])
      expect(decoded([*nrpn(127, 127, 0), cc(6, 10, 1), cc(38, 1, 1)])).to eq([])
      expect(decoded([*rpn(127, 127, 0), cc(6, 10, 1), cc(38, 1, 1)])).to eq([])
      expect(decoded([*@sel, cc(121, 0, 1), cc(6, 10, 2), cc(38, 1, 2)])).to eq([])
    end

    it 'takes the number halves in either order, and a lone half later changes only that half' do
      expect(decoded([cc(98, 23, 0), cc(99, 1, 0), cc(6, 1, 1), cc(38, 0, 1)]).map { |r| r[1] }).to eq([151])
      evs = [*@sel, cc(6, 1, 1), cc(38, 0, 1), cc(98, 24, 10), cc(6, 2, 11), cc(38, 0, 11), cc(99, 2, 20), cc(6, 3, 21), cc(38, 0, 21)]
      expect(decoded(evs).map { |r| r[1] }).to eq([151, 152, 280])
    end

    it 'needs both halves again after a switch between RPN and NRPN' do
      evs = [*@sel, cc(101, 0, 1), cc(6, 5, 2), cc(38, 0, 2), cc(100, 0, 3), cc(6, 6, 4), cc(38, 0, 4)]
      expect(decoded(evs)).to eq([[:rpn, 0, 6 << 7, 4, [], 0]])
    end

    it 'keeps channels apart' do
      evs = [*nrpn(1, 23, 0, ch: 2), cc(6, 9, 1, ch: 2), cc(6, 9, 1, ch: 3), cc(38, 1, 1, ch: 2), cc(38, 1, 1, ch: 3)]
      expect(decoded(evs)).to eq([[:nrpn, 151, (9 << 7) | 1, 1, [], 2]])
    end

    it 'remembers values per channel and parameter, until #reset' do
      d = described_class.new
      d.decode([*@sel, cc(6, 9, 1), cc(38, 1, 1), *rpn(0, 0, 5), cc(6, 2, 6), cc(38, 0, 6)], 1r)
      expect(d.value({ nrpn: [1, 23] })).to eq((9 << 7) | 1)
      expect(d.value({ rpn: [0, 0] })).to eq(2 << 7)
      expect(d.value({ rpn: 0 }, channel: 2)).to be_nil
      expect(d.selection(1)).to eq(MB::Sound::MIDI::ParamNumber.of({ rpn: [0, 0] }))
      d.reset
      expect(d.value({ nrpn: [1, 23] })).to be_nil
      expect(d.selection(1)).to be_nil
    end
  end

  describe 'increment and decrement (RP-018)' do
    # Steps from +start+: each of +dirs+ :+ or :- (data byte 0), or
    # [:+ or :-, data byte].
    def steps(sel, start, *dirs, decoder: described_class.new)
      evs = [*sel, cc(6, start >> 7, 0), cc(38, start & 127, 0)]
      dirs.each_with_index { |(d, b), i| evs << cc(d == :+ ? 96 : 97, b || 0, 10 + i) }
      decoded(evs, decoder: decoder).drop(1).map { |r| [r[2] >> 7, r[2] & 127, r[4]] }
    end

    it 'steps pitch bend sensitivity in cents, wrapping at 100 into semitones' do
      expect(steps(rpn(0, 0, 0), (2 << 7) | 99, :+, :-, :-)).to eq([[3, 0, [:step]], [2, 99, [:step]], [2, 98, [:step]]])
      expect(steps(rpn(0, 0, 0), 0, :-)).to eq([[0, 0, [:step]]])
    end

    it 'steps coarse tuning, tuning program, and tuning bank by the MSB' do
      [2, 3, 4].each { |n| expect(steps(rpn(0, n, 0), (64 << 7) | 5, :+, :-, :-)).to eq([[65, 5, [:step]], [64, 5, [:step]], [63, 5, [:step]]]) }
    end

    it 'steps fine tuning and other RPNs by one, clamped, ignoring the data byte' do
      expect(steps(rpn(0, 1, 0), (64 << 7) | 127, :+)).to eq([[65, 0, [:step]]])
      expect(steps(rpn(0, 1, 0), (64 << 7) | 127, [:+, 5], [:-, 127])).to eq([[65, 0, [:step]], [64, 127, [:step]]])
      expect(steps(rpn(0, 5, 0), 0, :-)).to eq([[0, 0, [:step]]])
      expect(steps(rpn(0, 0, 0), (2 << 7) | 99, [:+, 50])).to eq([[3, 0, [:step]]]) # (RP-018 rules whatever the byte)
      expect(steps(rpn(0, 2, 0), 64 << 7, [:+, 9])).to eq([[65, 0, [:step]]])
    end

    # (the maintainer, 2026-12-12: "why not use the value sent for 96 and
    # 97 as the increment value?"; RP-018 leaves NRPNs to each maker)
    it 'steps NRPNs by the data byte (0 as 1), clamped, or by one with nrpn_step: :one' do
      v = ->(x) { [x >> 7, x & 127, [:step]] }
      expect(steps(nrpn(1, 23, 0), 8192, [:+, 1], [:+, 5], [:+, 0], [:-, 5], [:-, 127])).to eq([8193, 8198, 8199, 8194, 8067].map(&v))
      expect(steps(nrpn(1, 23, 0), 16380, [:+, 127], [:-, 0])).to eq([16383, 16382].map(&v))
      expect(steps(nrpn(1, 23, 0), 100, [:-, 127], [:+, 127])).to eq([0, 127].map(&v))
      one = described_class.new(nrpn_step: :one)
      expect(one.nrpn_step).to eq(:one)
      expect(steps(nrpn(1, 23, 0), 8192, [:+, 127], [:-, 5], decoder: one)).to eq([8193, 8192].map(&v))
      expect(steps(nrpn(1, 23, 0), 16383, :+, :-, decoder: one)).to eq([16383, 16382].map(&v))
      old = described_class.nrpn_step
      described_class.nrpn_step = :one
      expect(described_class.new.nrpn_step).to eq(:one)
      expect { described_class.nrpn_step = :byte }.to raise_error(ArgumentError, /:data or :one/)
    ensure
      described_class.nrpn_step = old if old
    end

    it 'steps nothing without a selection' do
      expect(decoded([cc(96, 0, 1)])).to eq([])
      expect(decoded([*nrpn(127, 127, 0), cc(96, 0, 1)])).to eq([])
    end
  end

  # midi-params-2: an encoder that only ever steps (the maintainer's
  # control surface sends CC 96/97 with data byte 1 per click, any number
  # in one burst after one selection, on one timestamp)
  describe 'stepping parameters' do
    def steps_of(events, decoder: described_class.new)
      decoder.decode(events, 10r).select { |e| e.type == :param }.map { |e| [e.note, e.raw, e.value, e.param.step, e.time * 1000] }
    end

    [1, 4, 20, 64].each do |n|
      it "gives every step of a burst of #{n} as its own relative step, both ways, with no value known" do
        up = [*nrpn(0, 2, 0)] + Array.new(n) { cc(96, 1, 0) }
        down = [*nrpn(0, 2, 10)] + Array.new(n) { cc(97, 1, 10) }
        out = steps_of(up + down)
        expect(out.length).to eq(2 * n)
        expect(out.first(n)).to all(eq([2, nil, nil, 1, 0]))
        expect(out.last(n)).to all(eq([2, nil, nil, -1, 10]))
        expect(out.sum { |r| r[3] }).to eq(0)
      end
    end

    it 'steps a known value, giving the step it asked for even where the value stops at an end' do
      out = steps_of([*nrpn(0, 2, 0), cc(6, 127, 0), cc(38, 126, 0), cc(96, 1, 1), cc(96, 1, 1), cc(96, 5, 2), cc(97, 3, 3)])
      expect(out.map { |r| [r[1], r[3]] }).to eq([[16382, false], [16383, 1], [16383, 1], [16383, 5], [16380, -3]])
    end

    it 'gives a stepping parameter and two data-entry parameters interleaved on one channel each their own events' do
      evs = []
      4.times do |i|
        t = i * 20
        evs.concat(nrpn(0, 0, t)) << cc(6, 10 + i, t) << cc(38, i, t)       # (14-bit)
        evs.concat(nrpn(0, 2, t + 1)) << cc(96, 1, t + 1) << cc(96, 1, t + 1) # (an encoder)
        evs.concat(nrpn(0, 1, t + 2)) << cc(6, 20 + i, t + 2)                # (7-bit)
      end
      out = described_class.new.decode(evs, 10r).select { |e| e.type == :param }
      by = out.group_by(&:note)
      expect(by[0].map(&:raw)).to eq((0...4).map { |i| ((10 + i) << 7) | i })
      expect(by[2].map { |e| [e.raw, e.param.step] }).to all(eq([nil, 1]))
      expect(by[2].length).to eq(8)
      expect(by[1].map { |e| [e.raw >> 7, e.param.bits] }).to eq((0...4).map { |i| [20 + i, 7] })
    end

    it "leaves Data Entry from other controls to the selected parameter, as the standard says (a value dump's order)" do
      # (a unit's "send all values" burst: each parameter's selection and
      # value, the last parameter left selected, then plain controllers 6
      # and 38 of other controls)
      evs = [*nrpn(0, 0, 0), cc(6, 0, 0), cc(38, 0, 0), *nrpn(0, 1, 0), cc(6, 3, 0), *nrpn(0, 2, 5), cc(0, 64, 6), cc(32, 0, 6),
             cc(6, 0, 10), cc(38, 0, 20)]
      out = described_class.new.decode(evs, 1r).select { |e| e.type == :param }
      expect(out.map { |e| [e.note, e.param.msb_received, e.param.lsb_received] }).to eq([[0, true, true], [1, true, false], [2, true, false], [2, false, true]])
    end
  end

  # midi-params-2: the maintainer's "Treat as 7-bit"
  describe '7-bit parameters' do
    it 'gives a parameter that has only sent MSBs a 7-bit value reaching the whole range, 14 bits for good from its first LSB' do
      evs = [*nrpn(0, 1, 0), cc(6, 0, 0), cc(6, 64, 10), cc(6, 127, 20), cc(6, 100, 30), cc(38, 5, 31), cc(6, 127, 40)]
      out = described_class.new.decode(evs, 1r).select { |e| e.type == :param }
      expect(out.map { |e| [e.raw, e.param.bits, e.value] }).to eq([
        # (the fourth MSB alone goes at once, the LSB after it a fine
        # adjustment: from it the parameter is 14-bit)
        [0, 7, 0.0], [64 << 7, 7, 64 / 127.0], [127 << 7, 7, 1.0], [100 << 7, 7, 100 / 127.0],
        [(100 << 7) | 5, 14, ((100 << 7) | 5) / 16383.0], [127 << 7, 14, (127 << 7) / 16383.0],
      ])
      expect(MB::Sound::MIDI::EventFormat.param_text(out[1])).to eq('nrpn 1 (0:1) = 64 7-bit cc 6')
      expect(MB::Sound::MIDI::EventFormat.param_text(out[5])).to include('= 16256 (msb only)')
    end

    it 'treats a pair that has only sent MSBs the same way, and forgets it all with #reset' do
      d = described_class.new(pairs: [7])
      out = d.decode([cc(7, 127, 0), cc(7, 127, 10)], 1r).select { |e| e.type == :param }
      expect(out.map { |e| [e.param.bits, e.value] }).to eq([[7, 1.0], [7, 1.0]])
      out = d.decode([cc(7, 1, 20), cc(39, 2, 20), cc(7, 127, 30)], 1r).select { |e| e.type == :param }
      expect(out.map { |e| e.param.bits }).to eq([14, 14])
      d.reset
      out = d.decode([cc(7, 127, 40)], 2r).select { |e| e.type == :param }
      expect(out.map { |e| e.param.bits }).to eq([7])
    end
  end

  describe 'senders without LSBs' do
    it 'stops waiting after LONE_LIMIT MSBs alone in a row, and any LSB re-arms the wait' do
      evs = [*nrpn(1, 23, 0)]
      5.times { |i| evs << cc(6, 10 + i, 10 + i * 10) }
      evs << cc(38, 5, 100) << cc(6, 20, 120)
      times = decoded(evs).map { |r| [r[2] >> 7, r[3], r[4]] }
      ms = w * 1000
      expect(times).to eq([
        [10, 10 + ms, [:msb_only]], [11, 20 + ms, [:msb_only]], [12, 30 + ms, [:msb_only]],
        [13, 40, [:msb_only]], [14, 50, [:msb_only]],
        [14, 100 + ms, [:lsb_only]],
        [20, 120 + ms, [:msb_only]],
      ])
    end
  end

  # (the maintainer, 2026-12-12: "Per parameter")
  describe 'senders without LSBs, per parameter' do
    it 'stops waiting for one parameter that sends MSBs alone, while another keeps pairing and a new one waits' do
      evs = []
      6.times do |i|
        t = i * 20
        evs.concat(nrpn(1, 1, t)) << cc(6, 10 + i, t)                       # (A: 7-bit data, MSBs alone)
        evs.concat(nrpn(1, 2, t + 2)) << cc(6, 50, t + 2) << cc(38, i, t + 2) # (B: pairs)
      end
      evs.concat(nrpn(1, 3, 200)) << cc(6, 70, 200)                           # (C: new, MSB alone)
      out = decoded(evs)
      a = out.select { |r| r[1] == 129 }
      b = out.select { |r| r[1] == 130 }
      c = out.select { |r| r[1] == 131 }
      # A's first three wait until B's selection sends them (2 ms, inside
      # the window); from the fourth they go at once
      expect(a.map { |r| r[3] }).to eq([2, 22, 42, 60, 80, 100])
      expect(a.map { |r| r[4] }).to all(eq([:msb_only]))
      expect(b.map { |r| [r[2], r[3], r[4]] }).to eq((0...6).map { |i| [(50 << 7) | i, i * 20 + 2, []] })
      expect(c.map { |r| [r[3], r[4]] }).to eq([[200 + w * 1000, [:msb_only]]]) # (a new parameter waits again)
    end

    it 're-arms a parameter at any LSB for it, and counts pairs per controller' do
      evs = [*nrpn(1, 1, 0)]
      4.times { |i| evs << cc(6, 10 + i, 10 + i * 10) }
      evs << cc(38, 1, 60) << cc(6, 20, 80)
      times = decoded(evs).map { |r| [r[3], r[4]] }
      expect(times.last).to eq([80 + w * 1000, [:msb_only]]) # (waiting again)
      d = described_class.new(pairs: [7])
      pairs = (0...4).map { |i| cc(7, 10 + i, i * 10) } + [cc(7, 20, 50, ch: 1)]
      out = d.decode(pairs, 1r).select { |e| e.type == :param }
      expect(out.map { |e| [e.channel, e.time * 1000] }).to eq([[0, 5], [0, 15], [0, 25], [0, 30], [1, 55]]) # (channel 2's controller 7 counts on its own)
    end
  end

  describe 'pair detection' do
    # A control surface's bursts: every control that changed, sent
    # together about every 21 ms with one timestamp (the last burst
    # straddling two JACK periods, 5.3 ms apart).
    def bursts(values, start: 0, every: 21, straddle: nil)
      values.each_with_index.flat_map { |pairs, i|
        t = start + i * every
        pairs.each_with_index.map { |(n, v), j| cc(n, v, t + (straddle == i && j > 0 ? 16 / 3r : 0)) }
      }
    end

    it 'never takes two faders on 1 and 33 moved together for a pair (the shape of a capture)' do
      evs = bursts((0...12).map { |i| [[1, 40 + 2 * i], [33, 70 + 2 * i]] }, straddle: 9)
      d = described_class.new
      expect(decoded(evs, decoder: d)).to eq([])
      expect(d.pair_state(0, 1)).to eq(:independent)
      # (moved apart again, still two controls)
      more = bursts((0...6).map { |i| [[1, 64 - i], [33, 94 + 3 * i]] }, start: 400)
      expect(decoded(more, decoder: d)).to eq([])
    end

    it 'never takes faders moved at their own rates for a pair' do
      evs = (0...40).map { |i| cc(1, i, i * 3) } + (0...20).map { |i| cc(33, i, i * 7 + 1) }
      d = described_class.new
      expect(decoded(evs.sort_by.with_index { |e, i| [e.time, i] }, decoder: d)).to eq([])
      expect(d.pair_state(0, 1)).not_to eq(:pair)
    end

    it 'detects a real pair moving slowly at once (the MSB re-sent unchanged)' do
      vals = [5000, 5003, 5007, 5012, 5020]
      out = decoded(bursts(vals.map { |v| [[1, v >> 7], [33, v & 127]] }))
      expect(out.map { |r| r[2] }).to eq(vals.drop(1))
    end

    it 'detects a real pair sweeping fast by its slow ends and its wraps, and keeps it through the fast middle' do
      # (an eased sweep 0 -> 16383: slow, fast, slow)
      vals = (0..30).map { |i| (16383 * (1 - Math.cos(Math::PI * i / 30)) / 2).round }
      d = described_class.new
      out = decoded(bursts(vals.map { |v| [[1, v >> 7], [33, v & 127]] }), decoder: d)
      expect(out.length).to be >= vals.length - 3
      expect(out.last[2]).to eq(16383)
      expect(d.pair_state(0, 1)).to eq(:pair)
    end

    it 'detects a real pair with an unrelated fader in the same bursts' do
      vals = [9000, 9001, 9004, 9010, 9030, 9100]
      evs = bursts(vals.each_with_index.map { |v, i| [[7, v >> 7], [10, 20 + i], [39, v & 127]] })
      out = decoded(evs)
      expect(out.map { |r| [r[1], r[2]] }).to eq(vals.drop(1).map { |v| [7, v] })
    end

    it 'detects a pair by a wrap of the LSB as the MSB steps' do
      evs = bursts([[[1, 10], [33, 120]], [[1, 11], [33, 3]]])
      expect(decoded(evs).map { |r| r[2] }).to eq([(11 << 7) | 3])
    end

    it 'drops a detected pair at a lone half, and detects it again on new evidence' do
      evs = bursts([[[1, 1], [33, 0]], [[1, 1], [33, 1]], [[1, 1], [33, 2]]])
      evs += [cc(1, 2, 100)]
      evs += bursts([[[1, 3], [33, 0]], [[1, 3], [33, 9]]], start: 200)
      d = described_class.new
      expect(decoded(evs, decoder: d).map { |r| [r[2], r[3], r[4]] }).to eq([
        [129, 21, []], [130, 42, []], [256, 100 + w * 1000, [:msb_only]], [(3 << 7) | 9, 221, []],
      ])
    end

    it 'classifies without decoding with detect: :hint, and does neither with :off; claims only opted-in pairs' do
      evs = (0...5).flat_map { |i| [cc(0, 1, i * 20), cc(32, i, i * 20)] }
      hint = described_class.new(detect: :hint)
      expect(decoded(evs, decoder: hint)).to eq([])
      expect(hint.pair_state(0, 32)).to eq(:pair)
      off = described_class.new(detect: :off)
      expect(decoded(evs, decoder: off)).to eq([])
      expect(off.pair_state(0, 0)).to eq(:unknown)
      d = described_class.new
      d.decode(evs, 1r)
      expect(d.detected?(0, 32)).to eq(true)
      expect(d.claims?(0, 0)).to eq(false)
      d.pair(0)
      expect(d.claims?(0, 32)).to eq(true)
      expect(d.claims?(0, 99)).to eq(true)
      expect(d.claims?(0, 6)).to eq(false)
    end

    it 'takes its default from the one switch, ParamDecoder.pair_detection' do
      old = described_class.pair_detection
      described_class.pair_detection = :hint
      expect(described_class.new.detect).to eq(:hint)
      expect { described_class.pair_detection = :maybe }.to raise_error(ArgumentError, /merge/)
    ensure
      described_class.pair_detection = old
    end
  end

  describe 'in a Stream' do
    let(:events) {
      list = []
      t = 0
      16.times do |i|
        list.concat(nrpn(1, 23, t))
        list << cc(6, i * 7, t)
        list << cc(38, i, t + (i % 3)) unless i % 4 == 3 # (some lone MSBs)
        list << cc(38, i + 1, t + 30) if i % 5 == 2 # (fine adjustments)
        list << cc(96, 0, t + 40) if i % 6 == 1
        list.concat([cc(0, 1, t + 45), cc(32, i, t + 45)])
        t += 50 + (i % 4) * 3
      end
      list
    }

    def read_all(buffer, rate: 48000)
      stream = MB::Sound::MIDI::Stream.new(MIDIListSource.new(events))
      r = stream.reader
      out = []
      (Rational(6, 5) * rate / buffer).ceil.times { out.concat(r.next(Rational(buffer, rate))) }
      out
    end

    it 'gives the same decoded events at the same times read in 64, 256, 800, and 4096 frames' do
      ref = read_all(64)
      params = ref.select { |e| e.type == :param }
      expect(params.length).to be > 20
      expect(params.map { |e| e.param.kind }.uniq.sort).to eq([:cc14, :nrpn])
      [256, 800, 4096].each do |n|
        got = read_all(n)
        expect(got.map { |e| [e.type, e.note, e.raw, e.time] }).to eq(ref.map { |e| [e.type, e.note, e.raw, e.time] })
      end
    end

    it 'passes the controllers through unchanged and decodes nothing with params: false' do
      raw = read_all(256).reject { |e| e.type == :param }
      expect(raw.map { |e| [e.note, e.raw, e.time] }).to eq(events.map { |e| [e.note, e.raw, e.time] })
      st = MB::Sound::MIDI::Stream.new(MIDIListSource.new(events), params: false)
      expect(st.reader.next(10r).count { |e| e.type == :param }).to eq(0)
      expect(st.param_decoder).to be_nil
    end

    it 'gives a lone half on the window end when the read ends there exactly or later' do
      st = MB::Sound::MIDI::Stream.new(MIDIListSource.new([*nrpn(1, 2, 0), cc(6, 5, 0)]))
      r = st.reader
      expect(r.next(w).count { |e| e.type == :param }).to eq(0)
      got = r.next(1r / 48000)
      expect(got.map { |e| [e.type, e.time] }).to eq([[:param, w]])
    end

    it 'reads the parameters of a MIDI file' do
      path = File.join(Dir.mktmpdir, 'nrpn.mid')
      cc = [[0, 99, 1], [0, 98, 23], [0, 6, 64], [0, 38, 0], [480, 99, 1], [480, 98, 23], [480, 6, 100], [480, 38, 5]]
      cc += [[960, 101, 0], [960, 100, 0], [960, 6, 12], [960, 38, 0], [960, 101, 127], [960, 100, 127]]
      MidiWriter.write(path, ppqn: 960, tracks: [{ name: 'Params', channel: 2, notes: [[0, 1920, 60, 100]], cc: cc }])
      stream = MB::Sound::MIDI::Stream.new(MB::Sound::MIDI::FileSource.new(path))
      got = stream.reader.next(4r).select { |e| e.type == :param }
      expect(got.map { |e| [e.param.kind, e.param.msb, e.param.lsb, e.raw, e.time, e.channel] }).to eq([
        [:nrpn, 1, 23, 64 << 7, 0r, 2], [:nrpn, 1, 23, (100 << 7) | 5, 1/4r, 2], [:rpn, 0, 0, 12 << 7, 1/2r, 2],
      ])
    ensure
      FileUtils.rm_rf(File.dirname(path)) if path
    end
  end

  # A sweep (midi-params-1, "a fix adds its case to a sweep"): random
  # controller streams decoded in one read and in random reads give the
  # same decoded events at the same times.
  it 'decodes random controller streams the same in one read and in random reads' do
    rng = Random.new(1212)
    numbers = [99, 98, 99, 98, 101, 100, 6, 38, 6, 38, 6, 38, 96, 97, 121, 0, 32, 0, 32, 1, 33, 7, 39, 74]
    total = 0
    40.times do |round|
      t = 0r
      events = Array.new(80) {
        t += [0, 0, 1, 2, 3, 6, 11, 25].sample(random: rng) * 1/1000r
        cc(numbers.sample(random: rng), [0, 1, 23, 64, 127, rng.rand(128)].sample(random: rng), 0, ch: rng.rand(2)).at(t)
      }
      whole = described_class.new.decode(events, t + 1).select { |e| e.type == :param }
      total += whole.length
      d = described_class.new
      split = []
      from = 0r
      i = 0
      while from <= t
        to = from + Rational(rng.rand(1..40), 1000)
        seg = []
        seg << events[(i += 1) - 1] while i < events.length && events[i].time < to
        split.concat(d.decode(seg, to).select { |e| e.type == :param })
        from = to
      end
      split.concat(d.decode([], t + 1).select { |e| e.type == :param })
      expect(split.map { |e| [e.note, e.raw, e.time, e.param.to_h] }).to eq(whole.map { |e| [e.note, e.raw, e.time, e.param.to_h] }), "round #{round}"
    end
    expect(total).to be > 100
  end

  describe 'the selection shared with the bend range tracker' do
    # The tracker's rule before midi-params-1, kept here as the oracle.
    def old_rpn0(events)
      rpn = Array.new(16) { [127, 127] }
      events.map { |e|
        ch = e.channel
        case e.note
        when 101 then rpn[ch] = [e.raw, rpn[ch][1]]
        when 100 then rpn[ch] = [rpn[ch][0], e.raw]
        when 99, 98, 121 then rpn[ch] = [127, 127]
        end
        rpn[ch] == [0, 0]
      }
    end

    it 'selects RPN 0 exactly when the old rule did, over random controller streams' do
      rng = Random.new(1212)
      500.times do
        evs = Array.new(30) { cc([101, 100, 99, 98, 121, 6].sample(random: rng), [0, 0, 0, 1, 127].sample(random: rng), 0, ch: rng.rand(2)) }
        sel = described_class::Selection.new
        now = evs.map { |e| sel.follow(e.channel, e.note, e.raw); sel.rpn?(e.channel, 0) }
        expect(now).to eq(old_rpn0(evs))
      end
    end
  end

  it 'allocates nothing for controllers it does not read, or with nothing waiting' do
    d = described_class.new
    plain = [MB::Sound::MIDI::Event.note_on(60, channel: 0), cc(74, 1, 0)].freeze
    d.decode(plain, 1r)
    GC.disable
    before = GC.stat(:total_allocated_objects)
    1000.times { d.decode(plain, 1r) }
    expect(GC.stat(:total_allocated_objects) - before).to be < 5
  ensure
    GC.enable
  end
end
