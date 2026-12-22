require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/midi_list_source'
require_relative '../../../../support/midi_writer'

# Decoded RPNs, NRPNs, and 14-bit pairs where people see and use them
# (midi-params-1): a Session's MIDI input, its taps and chart, knobs that
# learn and follow them, the controller history and MIDI panes, the
# viewer's plain lines, and documents.
RSpec.describe('MIDI parameters in a Session', :aggregate_failures) do
  include UIHelpers

  let(:ev) { MB::Sound::MIDI::Event }
  let(:ui) { MB::Sound::UI }

  def cc(n, v, t, ch: 0) = ev.parse([0xb0 | ch, n, v], time: t)

  # Complete NRPN sequences (99, 98, 6, 38) at +times+, values 300 i + 7;
  # a lone MSB where +lone+ says.
  def nrpn_moves(times, lone: ->(_i) { false })
    times.each_with_index.flat_map { |t, i|
      v = 300 * i + 7
      list = [cc(99, 1, t), cc(98, 23, t), cc(6, v >> 7, t)]
      list << cc(38, v & 127, t) unless lone.(i)
      list
    }
  end

  def session_with(events)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    s
  end

  # The decoded parameters a Session input put on its spans read at
  # +buffer+ frames: [frame, kind, number, value, channel].
  def decoded_frames(events, buffer, seconds: 1.2)
    s = session_with(events)
    tap = s.midi_in.stream.reader
    out = []
    tapped = []
    (seconds * 48000 / buffer).ceil.times do
      s.process_buffer(buffer)
      s.midi_in.span.events.each { |st| out << [st.frame, st.event.param.kind, st.event.note, st.event.raw, st.event.channel] if st.event.type == :param }
      tapped.concat(tap.next(Rational(buffer, 48000)).select { |e| e.type == :param })
    end
    [out, tapped, s]
  ensure
    s&.close
  end

  it "decodes a Session input's parameters on the same frames at any buffer size, once for every tap" do
    times = (0...12).map { |i| Rational(i * 37 + 3, 1000) }
    events = nrpn_moves(times, lone: ->(i) { i % 5 == 2 })
    events += (0...5).flat_map { |i| [cc(7, 70, Rational(500 + i * 21, 1000), ch: 1), cc(39, i * 9, Rational(500 + i * 21, 1000), ch: 1)] }
    ref, tapped, = decoded_frames(events, 64)
    expect(ref.length).to eq(12 + 4) # (the pair from its second change, when its MSB came again unchanged)
    expect(ref.first).to eq([144, :nrpn, 151, 7, 0])
    lone = ref[2]
    expect(lone).to eq([(Rational(77, 1000) * 48000).to_i + 240, :nrpn, 151, (607 >> 7) << 7, 0]) # (W = 240 frames later, LSB 0)
    expect(tapped.length).to eq(ref.length) # (taps don't decode again)
    [256, 800, 4096].each { |n| expect(decoded_frames(events, n)[0]).to eq(ref) }
  end

  it 'charts one row per parameter, leaving out the controllers it came from' do
    events = nrpn_moves([1/100r, 2/100r]) + [cc(74, 5, 3/100r)]
    s = session_with(events)
    4.times { s.process_buffer(800) }
    rows = []
    s.midi_chart.recent(10) { |*r| rows << r }
    expect(rows.map { |r| r[0..3] }).to eq([[:cc, 74, 1, 5], [:nrpn, 151, 1, 307]])
    ccs = []
    s.midi_chart.recent_ccs(10) { |n, *| ccs << n }
    expect(ccs).to contain_exactly(74, 6, 38, 98, 99) # (the plain list keeps every controller)
    expect(s.midi_chart.cc(99)).to eq(1) # (the grid too)
  ensure
    s&.close
  end

  it 'allocates nothing charting a parameter' do
    chart = MB::Sound::MIDI::Chart.new
    d = MB::Sound::MIDI::ParamDecoder.new
    e = d.decode(nrpn_moves([0r]), 1r).last
    chart.event(e, 1)
    GC.disable
    before = GC.stat(:total_allocated_objects)
    1000.times { |i| chart.event(e, i) }
    expect(GC.stat(:total_allocated_objects) - before).to be < 5
  ensure
    GC.enable
  end

  describe 'knobs' do
    let(:session) { session_with(nrpn_moves((0...10).map { |i| Rational(10 + i * 20, 1000) })) }
    after { session.close }

    it 'follow an NRPN at full resolution' do
      k = session.knob(:cut, 0.5, takeover: :jump, smooth: 0, cc: { nrpn: [1, 23] })
      k.listen(session.midi_in)
      12.times { session.process_buffer(800) }
      expect(k.value).to be_within(1e-12).of((300 * 9 + 7) / 16383.0)
      expect(k.control_specs).to eq([]) # (no ControlSpec for parameters yet)
      expect(k.spec.to_ruby).to eq('knob :cut, 0.5, cc: { nrpn: 151 }, takeover: :jump, smooth: 0.0') # (typed as halves: printed as the 14-bit number)
    end

    it 'learn an NRPN as itself, never its selection or Data Entry controllers' do
      k = session.knob(:cut, 0.5, takeover: :jump, smooth: 0)
      session.learn(:cut)
      12.times { session.process_buffer(800) }
      # (a set binding in the controller layer, on the channel it came on;
      # live knobs M2: the knob's own cc: stays the sound's)
      expect(session.controls.binding(:cut).address).to eq(MB::Sound::Controls::Address.from({ nrpn: [1, 23] }, channel: 1))
      expect(k.cc).to be_nil
      expect(session.knob_info[:cut]).to include('nrpn 151 (1:23)')
    end

    # (the maintainer, 2026-12-12: "I'd kind of want 14-bit to happen
    # automatically for e.g. cc: 1 and for learn")
    it 'learn a plain controller that then follows its 14-bit pair; bits: 7 pins 7 bits, bits: 14 asks for the pair' do
      events = (0...6).flat_map { |i| t = Rational(10 + i * 21, 1000); [cc(1, 40, t), cc(33, i * 10, t)] }
      learned = ->(**opts) {
        s = session_with(events)
        k = s.knob(:mod, 0.5, takeover: :jump, smooth: 0)
        s.learn(:mod, **opts)
        8.times { s.process_buffer(800) }
        [s, k]
      }
      s, k = learned.()
      b = s.controls.binding(:mod)
      expect([b.address, b.bits]).to eq([MB::Sound::Controls::Address.new(kind: :cc, number: 1, channel: 1), nil])
      expect(k.value).to be_within(1e-12).of(((40 << 7) | 50) / 16383.0) # (the pair, from its 2nd change)
      expect(s.knob_info[:mod]).to include('cc1 following 14-bit pairs')
      expect(b.to_ruby).to eq('assign :mod, cc: 1, channel: 1')
      s.close

      s, k = learned.(bits: 7)
      b = s.controls.binding(:mod)
      expect([b.address.to_ruby, b.bits]).to eq(['cc: 1, channel: 1', 7])
      expect(k.value).to be_within(1e-12).of(40 / 127.0)
      expect(s.knob_info[:mod]).to include('cc1 (7-bit)')
      expect(s.knob_info[:mod]).not_to include('following')
      expect(b.to_ruby).to eq('assign :mod, cc: 1, channel: 1, bits: 7')
      s.close

      s, k = learned.(bits: 14)
      expect(s.controls.binding(:mod).address).to eq(MB::Sound::Controls::Address.from([1, 33], channel: 1))
      expect(s.midi_in.param_decoder.pair?(1)).to eq(true) # (opted in for the binding)
      expect(k.value).to be_within(1e-12).of(((40 << 7) | 50) / 16383.0)
      expect(s.knob_info[:mod]).to include('cc 1+33 Mod Wheel')
      expect { s.learn(:mod, bits: 12) }.to raise_error(ArgumentError, /7 or 14/)
    ensure
      s&.close
    end

    it 'learn the LSB controller of a detected pair as its MSB controller' do
      events = (0...3).flat_map { |i| t = Rational(10 + i * 21, 1000); [cc(1, 40, t), cc(33, i * 10, t)] }
      events << cc(33, 99, 200/1000r) << cc(1, 40, 200/1000r) # (an LSB first, after the learn)
      s = session_with(events)
      s.knob(:mod, 0.5, takeover: :jump, smooth: 0)
      3.times { s.process_buffer(800) }
      s.learn(:mod)
      8.times { s.process_buffer(800) }
      expect(s.controls.binding(:mod).address.to_ruby).to eq('cc: 1, channel: 1')
    ensure
      s&.close
    end

    it 'follow the pair of a plain controller while it decodes, 7 bits otherwise, never jumping more than 1/128 at the switch' do
      # A pair moving slowly (a pair from its 2nd change), then a lone MSB
      # (dropped: 7 bits), then pairs again (back from its 2nd change).
      values = (0...13).map { |i| 5000 + 37 * i } + (1..10).map { |i| 5444 + 41 * i }
      events = []
      lone_at = 12
      values.each_with_index do |v, i|
        t = Rational(10 + i * 23, 1000)
        events << cc(1, v >> 7, t)
        events << cc(33, v & 127, t) unless i == lone_at
      end
      [256, 800].each do |buf|
        s = session_with(events)
        k = s.knob(:mod, 0.5, takeover: :jump, smooth: 0, cc: 1)
        k.listen(s.midi_in)
        seen = []
        ((0.6 * 48000) / buf).ceil.times do
          s.process_buffer(buf)
          seen << k.value if seen.last != k.value && k.value != 0.5
        end
        # (7 bits for the first change; the pair from the 2nd, its MSB
        # re-sent unchanged; the lone MSB with LSB 0, which drops the pair;
        # the next change is a pair again at once, its MSB re-sent
        # unchanged beside the lone one)
        expected = [(values[0] >> 7) / 127.0, *values[1...lone_at].map { |v| v / 16383.0 },
                    ((values[lone_at] >> 7) << 7) / 16383.0, *values[(lone_at + 1)..].map { |v| v / 16383.0 }]
        expect(seen.length).to eq(expected.length)
        seen.zip(expected).each { |a, e| expect(a).to be_within(1e-12).of(e) }
        # (the switches: 7 -> 14 bits moved 6/16383 where the controller
        # moved 37; the drop to LSB 0 and back moved under 1/128 more than
        # the controller did, 31 down and 109 up where it moved 37 and 41)
        steps = seen.each_cons(2).map { |a, b| (b - a).abs }
        expect(steps.max).to be < 1.0 / 128 + 41.0 / 16383
        expect((seen[1] - seen[0]).abs).to be < 1.0 / 128
        s.close
      end
    end

    it 'follow 7 bits only with pair_detection :hint or :off, unless the pair is asked for' do
      old = MB::Sound::MIDI::ParamDecoder.pair_detection
      events = (0...6).flat_map { |i| t = Rational(10 + i * 21, 1000); [cc(1, 40, t), cc(33, i * 10, t)] }
      %i[hint off].each do |mode|
        MB::Sound::MIDI::ParamDecoder.pair_detection = mode
        s = session_with(events)
        k = s.knob(:mod, 0.5, takeover: :jump, smooth: 0, cc: 1)
        k.listen(s.midi_in)
        8.times { s.process_buffer(800) }
        expect(k.value).to be_within(1e-12).of(40 / 127.0)
        expect(k.following_pair?).to eq(false)
        s.knob(:mod, cc: 1, bits: 14)
        expect(s.knobs[:mod].cc).to eq(MB::Sound::MIDI::ParamNumber.of([1, 33])) # (cc: 1, bits: 14 is the pair)
        s.close
      end
    ensure
      MB::Sound::MIDI::ParamDecoder.pair_detection = old
    end

    it 'take the parameter spellings, refuse others with the forms, and print and load them in documents' do
      expect(MB::Sound::GraphIO.since?(MB::Sound::GraphIO::FORMAT, :midi_params)).to eq(true)
      k = session.knob(:a, 0.5, cc: { rpn: 0 })
      expect(k.cc.to_ruby).to eq('{ rpn: 0 }')
      expect(MB::Sound::MIDI::ParamNumber.of({ nrpn: [1, 23] })).to eq(MB::Sound::MIDI::ParamNumber.of({ nrpn: 151 }))
      expect { session.knob(:d, 0.5, cc: { nrpn: 16_384 }) }.to raise_error(ArgumentError, /0\.\.16383.*\{ nrpn: 151 \}.*each 0\.\.127.*\{ nrpn: \[1, 23\] \}/)
      expect { session.knob(:d, 0.5, cc: { nrpn: [128, 0] }) }.to raise_error(ArgumentError, /got \{nrpn: \[128, 0\]\}|got \{:nrpn=>\[128, 0\]\}/)
      expect(MB::Sound::MIDI::ParamNumber.of([1, 33]).label).to eq('cc 1+33 Mod Wheel')
      expect { session.knob(:b, 0.5, cc: [1, 34]) }.to raise_error(ArgumentError, /\[1, 33\].*got \[1, 34\]/)
      expect { session.knob(:c, 0.5, cc: { nprn: [1, 2] }) }.to raise_error(ArgumentError, /nrpn: 151.*nrpn: \[1, 23\]/)
      session.bind_cc(:a, { nrpn: [2, 3] })
      expect(session.knobs[:a].cc.label).to eq('nrpn 259 (2:3)')

      path = tmp_path('knobs.mbg.rb')
      MB::Sound::Session.with_context(session: session) do
        g = session.knob(:cut, 800.hz, range: 100.hz..8000.hz, cc: { nrpn: [1, 23] }) + session.knob(:mod, 0.5, cc: [1, 33])
        MB::Sound::GraphIO.save(path, g)
      end
      text = File.read(path)
      expect(text).to include('knob :cut, (100.hz..8000.hz).at(800.hz), cc: { nrpn: 151 }', 'knob :mod, 0.5, cc: [1, 33]')
      # (a document written with the halves loads too, printing back as the number)
      File.write(path, text.sub('cc: { nrpn: 151 }', 'cc: { nrpn: [1, 23] }'))
      s2 = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
      MB::Sound::Session.with_context(session: s2) do
        knobs = MB::Sound::GraphIO.load(path).graph.grep(MB::Sound::GraphNode::Knob)
        expect(knobs.map { |kn| [kn.name, kn.cc.to_ruby] }).to contain_exactly([:cut, '{ nrpn: 151 }'], [:mod, '[1, 33]'])
      end
    ensure
      s2&.close
    end
  end

  # midi-params-2: an encoder that only steps (CC 96/97 after an NRPN
  # selection, any number in one burst), and parameters that only send
  # MSBs (the maintainer's "Steps move the knob" and "Treat as 7-bit")
  describe 'stepping encoders and 7-bit parameters' do
    def burst(t, n, dir, number: 2)
      [cc(99, number >> 7, t), cc(98, number & 127, t), *Array.new(n) { cc(dir > 0 ? 96 : 97, 1, t) }]
    end

    def knob_through(events, seconds: 1.0, buf: 800, **opts)
      s = session_with(events)
      k = s.knob(:cut, 0.5, takeover: :jump, smooth: 0, cc: { nrpn: 2 }, **opts)
      k.listen(s.midi_in)
      vals = []
      (seconds * 48000 / buf).ceil.times { s.process_buffer(buf); vals << k.value }
      [s, k, vals]
    end

    it 'moves a knob by the sum of every burst of steps, 1/128 of its range each, staying at its ends' do
      # (bursts of 1, 4, 20, and 64 steps up, then down past the bottom)
      sizes = [1, 4, 20, 64]
      events = sizes.each_with_index.flat_map { |n, i| burst(Rational(10 + 40 * i, 1000), n, +1) }
      events += sizes.each_with_index.flat_map { |n, i| burst(Rational(200 + 40 * i, 1000), n, -1) } + burst(400/1000r, 64, -1)
      s, k, vals = knob_through(events, seconds: 0.5)
      ups = sizes.inject([0.5]) { |a, n| a << [a.last + n / 128.0, 1.0].min }
      expect(vals.uniq.first(4)).to eq(ups.drop(1)) # (from 0.5: +1, +4, +20 steps; +64 stops at the top)
      expect(ups.last).to eq(1.0)
      expect(vals.last).to eq(0.0) # (89 down and 64 more: at the bottom, and it stays there)
      expect(k.cc).to eq(MB::Sound::MIDI::ParamNumber.of({ nrpn: 2 }))
    ensure
      s&.close
    end

    it 'takes its step from step: on the binding, printed and saved with it' do
      s, k, vals = knob_through(burst(10/1000r, 3, +1), seconds: 0.1, step: 1/64r)
      expect(vals.last).to eq(0.5 + 3 / 64.0)
      expect(k.spec.to_ruby).to eq('knob :cut, 0.5, cc: { nrpn: 2 }, step: 1/64r, takeover: :jump, smooth: 0.0')
      expect { s.knob(:bad, 0.5, step: 2) }.to raise_error(ArgumentError, /step: is a fraction/)
    ensure
      s&.close
    end

    it 'moves the same at any buffer size, smoothing included' do
      events = (0...12).flat_map { |i| burst(Rational(10 + 23 * i, 1000), 1 + i % 5, i.even? ? 1 : -1) }
      ref = nil
      [64, 256, 800].each do |buf|
        s, k, = knob_through(events, seconds: 0.4, buf: buf)
        k.respec(smooth: 0.005)
        ref ||= k.value
        expect(k.value).to eq(ref)
        s.close
      end
    end

    it 'is caught by learn, shown in the history with its last step, and written to an event log line per step' do
      s = session_with(burst(10/1000r, 4, +1) + burst(60/1000r, 1, -1))
      k = s.knob(:cut, 0.5, takeover: :jump, smooth: 0)
      s.learn(:cut)
      4.times { s.process_buffer(800) }
      expect(s.controls.binding(:cut).address.to_ruby).to eq('nrpn: 2, channel: 1')
      expect(k.value).to eq(0.5 + 3 / 128.0) # (learned at the first step, which counts as a controller learned moves the knob; 4 up, 1 down)
      rows = []
      s.midi_chart.recent(4) { |*r| rows << r }
      expect(rows.first.values_at(0, 1, 3, 5)).to eq([:nrpn, 2, nil, -1])
      expect(MB::Sound::MIDI::EventFormat.param_text(MB::Sound::MIDI::ParamDecoder.new.decode(burst(0r, 1, +1), 1r).last)).to eq('nrpn 2 (0:2) +1')
      path = tmp_path('steps.jsonl')
      log = MB::Sound::MIDI::EventLog::Writer.create(path, script: 'spec', timing: :file)
      d = MB::Sound::MIDI::ParamDecoder.new
      burst(0r, 3, +1).each { |e| log.event(e); d.feed(e); d.emitted.each { |pe| log.derived(pe) } }
      log.close
      derived = File.readlines(log.path).map { |l| JSON.parse(l) }.select { |h| h['derived'] }
      expect(derived.map { |h| h.values_at('number', 'value', 'step') }).to eq([[2, nil, 1]] * 3)
      expect(derived.map { |h| h['from'] }).to eq([[1, 2, 3], [5], [7]]) # (the selection and each step's own line)
    ensure
      s&.close
    end

    it 'saves and loads step: and bits: 7 in graph documents' do
      path = tmp_path('steps.mbg.rb')
      s = session_with([])
      MB::Sound::Session.with_context(session: s) do
        MB::Sound::GraphIO.save(path, s.knob(:cut, 0.5, cc: { nrpn: 2 }, step: 1/64r) + s.knob(:mod, 0.5, cc: 1, bits: 7))
      end
      expect(File.read(path)).to include('knob :cut, 0.5, cc: { nrpn: 2 }, step: 1/64r', 'knob :mod, 0.5, cc: 1, bits: 7')
      s2 = session_with([])
      MB::Sound::Session.with_context(session: s2) do
        knobs = MB::Sound::GraphIO.load(path).graph.grep(MB::Sound::GraphNode::Knob).to_h { |k| [k.name, [k.cc, k.bits, k.spec.step]] }
        expect(knobs).to eq(cut: [MB::Sound::MIDI::ParamNumber.of({ nrpn: 2 }), nil, 1/64r], mod: [1, 7, nil])
      end
    ensure
      s&.close
      s2&.close
    end

    it 'lets a knob following a parameter that only sends MSBs reach its whole range (it stopped at 0.992 before)' do
      events = [cc(99, 0, 10/1000r), cc(98, 1, 10/1000r), cc(6, 0, 10/1000r), cc(6, 127, 40/1000r)]
      s = session_with(events)
      k = s.knob(:lvl, 0.5, takeover: :jump, smooth: 0, cc: { nrpn: 1 })
      k.listen(s.midi_in)
      4.times { s.process_buffer(800) }
      expect(k.value).to eq(1.0) # (16256 / 16383 = 0.992 before midi-params-2)
      rows = []
      s.midi_chart.recent(2) { |*r| rows << r }
      expect(rows.first.values_at(1, 3, 6)).to eq([1, 127 << 7, 7])
    ensure
      s&.close
    end
  end

  describe 'panes and lines' do
    let(:chart) { MB::Sound::MIDI::Chart.new }

    def draw(pane, snap, w, h)
      grid = MB::Term::Cells.new(w, h)
      pane.draw(ui::Canvas.new(grid, 0, 0, w, h), snap, {})
      grid.to_text(:none).lines.map(&:rstrip)
    end

    def snap(knobs: [])
      ui_fake_snapshot.with(midi_chart: chart, frame: 100_000, sample_rate: 48_000, playing: false, knobs: knobs.freeze)
    end

    def chart_events(events)
      d = MB::Sound::MIDI::ParamDecoder.new
      d.pair_sink = chart
      d.decode(events, 10r).each_with_index { |e, i| chart.event(e, 1000 + i) }
    end

    it 'shows a parameter as one row in the controller history, with its 14-bit value' do
      chart_events(nrpn_moves([0r, 1/100r]) + [*[cc(101, 0, 2/100r), cc(100, 0, 2/100r)], cc(6, 12, 2/100r), cc(38, 50, 2/100r)] + [cc(74, 9, 3/100r)])
      lines = draw(ui.panes.fetch(:midi_cc_history), snap, 60, 6)
      expect(lines[1]).to match(/\Acc 74 +Brightness +\S* +9 ch1\z/)
      expect(lines[2]).to match(/\Arpn 0 \(0:0\) Bend Range +\S* +1586 ch1\z/)
      expect(lines[3]).to match(/\Anrpn 151 \(1:23\) +\S* +307 ch1\z/)
      expect(lines[4..]).to all(eq(''))
    end

    it 'says when a learn waits and marks the controller or parameter a knob is bound to' do
      chart_events(nrpn_moves([0r]) + [cc(74, 9, 3/100r)])
      spec = MB::Sound::GraphNode::Knob::Spec.new(name: :cut, default: 0.5)
      waiting = [ui::KnobValue.new(name: :cut, value: 0.5, spec: spec, learning: true)]
      lines = draw(ui.panes.fetch(:midi_cc_history), snap(knobs: waiting), 60, 5)
      expect(lines[1]).to eq('learning :cut: move a controller (or an NRPN)')
      expect(lines[2]).to start_with('cc 74')
      bound = [ui::KnobValue.new(name: :cut, value: 0.5, spec: spec, cc: MB::Sound::MIDI::ParamNumber.of({ nrpn: [1, 23] })),
               ui::KnobValue.new(name: :b, value: 0.5, spec: spec, cc: 74)]
      lines = draw(ui.panes.fetch(:midi_cc_history), snap(knobs: bound), 60, 5)
      expect(lines[1]).to match(/\Acc 74 +→ :b Brightness/)
      expect(lines[2]).to match(/\A→ :cut nrpn 151 \(1:23\) +\S* +7 ch1\z/)
    end

    it 'hints at a pair it classified without merging (pair_detection :hint)' do
      old = MB::Sound::MIDI::ParamDecoder.pair_detection
      MB::Sound::MIDI::ParamDecoder.pair_detection = :hint
      chart_events((0...4).flat_map { |i| [cc(1, 40, Rational(i * 21, 1000)), cc(33, i, Rational(i * 21, 1000))] })
      lines = draw(ui.panes.fetch(:midi_cc_history), snap, 60, 4)
      expect(lines[1..2]).to all(include('(14-bit pair?)'))
    ensure
      MB::Sound::MIDI::ParamDecoder.pair_detection = old
    end

    it "writes a parameter's line as the MIDI pane and plain lines show it" do
      d = MB::Sound::MIDI::ParamDecoder.new
      e = d.decode([*nrpn_moves([0r]), cc(101, 0, 0r), cc(100, 0, 0r), cc(6, 12, 0r), cc(38, 50, 0r)], 1r).select { |x| x.type == :param }
      expect(e.map { |x| ui::Poll.param_text(x) }).to eq([[:param, 'nrpn 151 (1:23) = 7 ch1'], [:param, 'rpn 0 (0:0) Bend Range = 1586 (12.50) ch1']])
      rows = []
      log = ui::Poll::LogParams.new
      [[[0xb0, 99, 1], 100], [[0xb0, 98, 23], 100], [[0xb0, 6, 64], 100], [[0xb0, 38, 0], 101], [[0x90, 60, 90], 200], [[0xb0, 6, 65], 300]].each { |b, f| log.row(b, f, 48000) { |*r| rows << r } }
      log.finish(300 + 239, 48000) { |*r| rows << r }
      log.finish(300 + 241, 48000) { |*r| rows << r }
      expect(rows).to eq([[:param, 'nrpn 151 (1:23) = 8192 ch1', 1, 101], [:on, 'C4 60 v90 ch1', 1, 200], [:param, 'nrpn 151 (1:23) = 8320 (msb only) cc 6 ch1', 1, 540]])
    end

    it "prints a MIDI file's NRPN as one plain line in the viewer" do
      path = tmp_path('nrpn.mid')
      MidiWriter.write(path, ppqn: 960, tracks: [{ name: 'P', channel: 0, notes: [[0, 960, 60, 100]], cc: [[96, 99, 1], [96, 98, 23], [96, 6, 64], [96, 38, 0]] }])
      out = StringIO.new
      MB::Sound::MidiViewer.new(path, chart: :ccs, ui: false, output: out).run
      text = out.string
      expect(text).to match(/^ +\d+\.\d{3}  nrpn 151 \(1:23\) = 8192 ch1$/)
      note, param = text.lines.grep(/^ +[\d.]+  (C4 60 v100|nrpn)/).map(&:to_f)
      expect(param - note).to be_within(0.0011).of(0.05)
      expect(text).not_to include('NRPN MSB')
    end
  end
end
