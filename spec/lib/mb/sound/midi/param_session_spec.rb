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
      expect(k.spec.to_ruby).to eq('knob :cut, 0.5, cc: { nrpn: [1, 23] }, takeover: :jump, smooth: 0.0')
    end

    it 'learn an NRPN as itself, never its selection or Data Entry controllers' do
      k = session.knob(:cut, 0.5, takeover: :jump, smooth: 0)
      k.listen(session.midi_in)
      session.learn(:cut)
      12.times { session.process_buffer(800) }
      expect(k.cc).to eq(MB::Sound::MIDI::ParamNumber.of({ nrpn: [1, 23] }))
      expect(session.knob_info[:cut]).to include('nrpn 1:23')
    end

    it 'learn a plain controller as 7 bits, hinting at a pair it belongs to, and the pair with bits: 14' do
      events = (0...6).flat_map { |i| t = Rational(10 + i * 21, 1000); [cc(1, 40, t), cc(33, i * 10, t)] }
      s = session_with(events)
      k = s.knob(:mod, 0.5, takeover: :jump, smooth: 0)
      k.listen(s.midi_in)
      s.learn(:mod)
      8.times { s.process_buffer(800) }
      expect(k.cc).to eq(1)
      expect(s.knob_info[:mod]).to include('cc1 (sends 14-bit pairs: learn :mod, bits: 14)')

      s2 = session_with(events)
      k2 = s2.knob(:mod, 0.5, takeover: :jump, smooth: 0)
      k2.listen(s2.midi_in)
      s2.learn(:mod, bits: 14)
      8.times { s2.process_buffer(800) }
      expect(k2.cc).to eq(MB::Sound::MIDI::ParamNumber.of([1, 33]))
      expect(s2.midi_in.param_decoder.pair?(1)).to eq(true) # (opted in for the knob)
      expect(k2.value).to be_within(1e-12).of(((40 << 7) | 50) / 16383.0)
      expect { s2.learn(:mod, bits: 12) }.to raise_error(ArgumentError, /7 or 14/)
    ensure
      s&.close
      s2&.close
    end

    it 'take the parameter spellings, refuse others with the forms, and print and load them in documents' do
      expect(MB::Sound::GraphIO.since?(MB::Sound::GraphIO::FORMAT, :midi_params)).to eq(true)
      k = session.knob(:a, 0.5, cc: { rpn: 0 })
      expect(k.cc.to_ruby).to eq('{ rpn: [0, 0] }')
      expect(MB::Sound::MIDI::ParamNumber.of([1, 33]).label).to eq('cc 1+33 Mod Wheel')
      expect { session.knob(:b, 0.5, cc: [1, 34]) }.to raise_error(ArgumentError, /\[1, 33\].*got \[1, 34\]/)
      expect { session.knob(:c, 0.5, cc: { nprn: [1, 2] }) }.to raise_error(ArgumentError, /nrpn: \[1, 23\]/)
      session.bind_cc(:a, { nrpn: [2, 3] })
      expect(session.knobs[:a].cc.label).to eq('nrpn 2:3')

      path = tmp_path('knobs.mbg.rb')
      MB::Sound::Session.with_context(session: session) do
        g = session.knob(:cut, 800.hz, range: 100.hz..8000.hz, cc: { nrpn: [1, 23] }) + session.knob(:mod, 0.5, cc: [1, 33])
        MB::Sound::GraphIO.save(path, g)
      end
      text = File.read(path)
      expect(text).to include('knob :cut, (100.hz..8000.hz).at(800.hz), cc: { nrpn: [1, 23] }', 'knob :mod, 0.5, cc: [1, 33]')
      s2 = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
      MB::Sound::Session.with_context(session: s2) do
        knobs = MB::Sound::GraphIO.load(path).graph.grep(MB::Sound::GraphNode::Knob)
        expect(knobs.map { |kn| [kn.name, kn.cc.to_ruby] }).to contain_exactly([:cut, '{ nrpn: [1, 23] }'], [:mod, '[1, 33]'])
      end
    ensure
      s2&.close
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
      expect(lines[2]).to match(/\Arpn 0:0 Bend Range +\S* +1586 ch1\z/)
      expect(lines[3]).to match(/\Anrpn 1:23 +\S* +307 ch1\z/)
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
      expect(lines[2]).to match(/\A→ :cut nrpn 1:23 +\S* +7 ch1\z/)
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
      expect(e.map { |x| ui::Poll.param_text(x) }).to eq([[:param, 'nrpn 1:23 = 7 ch1'], [:param, 'rpn 0:0 Bend Range = 1586 (12.50) ch1']])
      rows = []
      log = ui::Poll::LogParams.new
      [[[0xb0, 99, 1], 100], [[0xb0, 98, 23], 100], [[0xb0, 6, 64], 100], [[0xb0, 38, 0], 101], [[0x90, 60, 90], 200], [[0xb0, 6, 65], 300]].each { |b, f| log.row(b, f, 48000) { |*r| rows << r } }
      log.finish(300 + 239, 48000) { |*r| rows << r }
      log.finish(300 + 241, 48000) { |*r| rows << r }
      expect(rows).to eq([[:param, 'nrpn 1:23 = 8192 ch1', 1, 101], [:on, 'C4 60 v90 ch1', 1, 200], [:param, 'nrpn 1:23 = 8320 (msb only) ch1', 1, 540]])
    end

    it "prints a MIDI file's NRPN as one plain line in the viewer" do
      path = tmp_path('nrpn.mid')
      MidiWriter.write(path, ppqn: 960, tracks: [{ name: 'P', channel: 0, notes: [[0, 960, 60, 100]], cc: [[96, 99, 1], [96, 98, 23], [96, 6, 64], [96, 38, 0]] }])
      out = StringIO.new
      MB::Sound::MidiViewer.new(path, chart: :ccs, ui: false, output: out).run
      text = out.string
      expect(text).to match(/^ +\d+\.\d{3}  nrpn 1:23 = 8192 ch1$/)
      note, param = text.lines.grep(/^ +[\d.]+  (C4 60 v100|nrpn)/).map(&:to_f)
      expect(param - note).to be_within(0.0011).of(0.05)
      expect(text).not_to include('NRPN MSB')
    end
  end
end
