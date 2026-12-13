require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/midi_list_source'
require_relative '../../../../support/midi_writer'

# One text for a decoded parameter everywhere people read MIDI (midi-events-1
# with midi-params-1): MIDI::EventFormat.param_text makes it; the :midi pane
# and MidiViewer's plain lines (UI::Poll.param_text, then the channel), the
# :midi_events pane's and bin/midi/midi_events.rb's rows (a derived "↳ nrpn"
# row), and the controller history (its label and 14-bit value) agree.
RSpec.describe('Decoded MIDI parameter text', :aggregate_failures) do
  include UIHelpers

  let(:ev) { MB::Sound::MIDI::Event }
  let(:ui) { MB::Sound::UI }
  let(:fmt) { MB::Sound::MIDI::EventFormat }

  def cc(n, v, t) = ev.parse([0xb0, n, v], time: t)

  # An NRPN (1:23 = 8192) and RPN 0 with its MSB only (12 semitones).
  let(:events) { [cc(99, 1, 1/10r), cc(98, 23, 1/10r), cc(6, 64, 1/10r), cc(38, 0, 1/10r), cc(101, 0, 2/10r), cc(100, 0, 2/10r), cc(6, 12, 2/10r)] }

  # The decoded parameter Events, as a decoder of the Session's kind makes them.
  def decoded
    d = MB::Sound::MIDI::ParamDecoder.new
    d.decode(events, 2r).select { |x| x.type == :param }
  end

  it 'is made once, by EventFormat.param_text, and Poll.param_text adds the channel' do
    texts = decoded.map { |e| fmt.param_text(e) }
    # (RPN 0 has sent only its MSB: a 7-bit value, 12 semitones; midi-params-2)
    expect(texts).to eq(['nrpn 151 (1:23) = 8192', 'rpn 0 (0:0) Bend Range = 12 7-bit cc 6'])
    expect(decoded.map { |e| ui::Poll.param_text(e) }).to eq(texts.map { |t| [:param, "#{t} ch1"] })
    # (a monitor row puts the same pieces in columns: number, name, value)
    expect(decoded.map { |e| fmt.param_fields(e) }).to eq([['nrpn', '151', '(1:23)', nil, '8192', '', nil], ['rpn', '0', '(0:0)', 'Bend Range', '12', '7-bit cc 6', nil]])
    expect(decoded.map { |e| fmt.param_text(e).split(' = ').first }).to eq(decoded.map { |e| MB::Sound::MIDI::ParamNames.label(e.param.kind, e.note) })
    row = fmt.new.row(decoded.first, time: 1)
    expect(row.plain).to eq('    1.000          ch1  ↳ nrpn        151  8192 (1:23)')
    expect(fmt.new.row(decoded.last, time: 1).plain).to eq('    1.000          ch1  ↳ rpn           0    12 (0:0) Bend Range    7-bit cc 6')
    expect(row.segments.find { |s| s.is_a?(Array) && s[0].start_with?('↳') }[1]).to eq(:dim) # (marked as derived)
  end

  # midi-params-2: an encoder that only steps, and a parameter that has
  # only sent MSBs (the maintainer's mockup: "↳ nrpn 1 (0:1) 94 7-bit")
  it 'shows a step with no known value as its signed size alone, and a 7-bit value as 0..127 marked 7-bit' do
    d = MB::Sound::MIDI::ParamDecoder.new
    out = d.decode([cc(99, 0, 0r), cc(98, 2, 0r), cc(96, 1, 0r), cc(97, 1, 0r), cc(99, 0, 1/10r), cc(98, 1, 1/10r), cc(6, 94, 1/10r)], 1r).select { |x| x.type == :param }
    expect(out.map { |e| fmt.param_text(e) }).to eq(['nrpn 2 (0:2) +1', 'nrpn 2 (0:2) -1', 'nrpn 1 (0:1) = 94 7-bit cc 6'])
    expect(out.map { |e| ui::Poll.param_text(e)[1] }).to eq(['nrpn 2 (0:2) +1 ch1', 'nrpn 2 (0:2) -1 ch1', 'nrpn 1 (0:1) = 94 7-bit cc 6 ch1'])
    expect(fmt.new.row(out[0], time: 1).plain).to eq('    1.000          ch1  ↳ nrpn          2    +1 (0:2)')
    expect(fmt.new.row(out[2], time: 1).plain).to eq('    1.000          ch1  ↳ nrpn          1    94 (0:1)               7-bit cc 6')
  end

  it 'shows a step (Data Increment or Decrement) as its signed change, the value it made beside' do
    d = MB::Sound::MIDI::ParamDecoder.new
    steps = d.decode([*events.first(4), cc(96, 1, 2/10r), cc(97, 3, 3/10r)], 2r).select { |x| x.type == :param && x.param.step }
    expect(steps.map { |e| [e.param.step, e.raw] }).to eq([[1, 8193], [-3, 8190]])
    expect(steps.map { |e| fmt.param_text(e) }).to eq(['nrpn 151 (1:23) +1 = 8193', 'nrpn 151 (1:23) -3 = 8190'])
    f = fmt.new
    expect(f.row(steps[0], time: 1).plain).to eq('    1.000          ch1  ↳ nrpn        151    +1 (1:23)              = 8193')
    expect(fmt.new(width: 60).row(steps[1], time: 1).plain).to eq('    1.000          ch1  ↳ nrpn        151    -3 (1:23)') # (no room for the value)
  end

  it 'reads the same in the :midi pane, the :midi_events pane, and the controller history of one Session' do
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    feed = ui::Feed.new
    session.ui_feed = feed
    session.midi_in.add_source(MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events)), label: :file)
    poll = ui::Poll.new(session)
    snap = Array.new(30) { session.process_buffer(800); feed.take }.compact.last # (0.5 s: the lone MSB's window passed)
    midi = poll.call[0].midi
    texts = decoded.map { |e| fmt.param_text(e) }

    pane_texts = midi.events.map { |e| e[3] }
    texts.each { |t| expect(pane_texts).to include("#{t} ch1") }

    grid = MB::Term::Cells.new(110, 16)
    ui.panes.fetch(:midi_events).draw(ui::Canvas.new(grid, 0, 0, 110, 16), snap, {})
    rows = grid.to_text(:none).lines.map(&:rstrip)
    decoded.each do |e|
      _word, number, halves, name, value, extra = fmt.param_fields(e)
      expect(rows).to include(a_string_matching(/ch1  ↳ \w+ +#{Regexp.escape(number)} +#{value} #{Regexp.escape(halves)}( #{Regexp.escape(name.to_s)})?#{" +#{Regexp.escape(extra)}" unless extra.empty?}\z/))
    end
    expect(rows.grep(/NRPN MSB/).length).to eq(1) # (the controllers too, above it)

    grid = MB::Term::Cells.new(60, 6)
    ui.panes.fetch(:midi_cc_history).draw(ui::Canvas.new(grid, 0, 0, 60, 6), snap.with(knobs: [].freeze), {})
    hist = grid.to_text(:none)
    decoded.each { |e| expect(hist).to match(/#{Regexp.escape(MB::Sound::MIDI::ParamNames.label(e.param.kind, e.note))} .* #{e.param.seven_bit? ? e.raw >> 7 : e.raw} ch1/) }
    poll.close
  ensure
    session&.close
  end

  # midi-params-2: an encoder's burst of steps (one scan of the control
  # surface: one time) is one summed row wherever rows are shown (the
  # maintainer: "summed row"), the history its sum too; events and logs
  # keep each step
  describe 'bursts of steps' do
    def burst(t, *dirs)
      [cc(99, 0, t), cc(98, 2, t), *dirs.map { |d| cc(d > 0 ? 96 : 97, 1, t) }]
    end

    def rows_of(events)
      d = MB::Sound::MIDI::ParamDecoder.new
      b = MB::Sound::MIDI::EventFormat::StepBursts.new
      out = []
      d.decode(events, 10r).each do |e|
        if e.type == :param
          b.param(e) { |it| out << it }
        else
          b.raw(e.channel, e.note, e.time) { |it| out << it }
          out << e
        end
      end
      b.flush { |it| out << it }
      out
    end

    def texts_of(items) = items.select { |it| it.is_a?(MB::Sound::MIDI::EventFormat::StepBurst) || it.type == :param }.map { |it| fmt.param_text(it) }

    it 'sums bursts of 1, 4, and 20 steps into one row each, after the controllers that carried them' do
      items = rows_of(burst(1/10r, 1) + burst(2/10r, *[1] * 4) + burst(3/10r, *[-1] * 20))
      expect(texts_of(items)).to eq(['nrpn 2 (0:2) +1', 'nrpn 2 (0:2) +4 (4 steps)', 'nrpn 2 (0:2) -20 (20 steps)'])
      expect(items.map { |it| it.is_a?(MB::Sound::MIDI::Event) ? it.note : :burst }).to eq([99, 98, 96, :burst, 99, 98, 96, 96, 96, 96, :burst, 99, 98, *[97] * 20, :burst])
      row = fmt.new.row(items[10], time: 0.2)
      expect(row.plain).to eq('    0.200          ch1  ↳ nrpn          2    +4 (0:2)               (4 steps)')
    end

    it 'shows a burst going both ways as its sum and count, with its value when one is known, and steps at another time apart' do
      known = [cc(99, 0, 0r), cc(98, 2, 0r), cc(6, 64, 0r), cc(38, 0, 0r)]
      items = rows_of(known + burst(1/10r, 1, 1, 1, -1) + burst(1/10r + 1/48000r, 1))
      expect(texts_of(items)).to eq(['nrpn 2 (0:2) = 8192', 'nrpn 2 (0:2) +2 = 8194 (4 steps)', 'nrpn 2 (0:2) +1 = 8195'])
    end

    it 'names the controller of a lone half or a 7-bit value' do
      d = MB::Sound::MIDI::ParamDecoder.new(pairs: [1])
      out = d.decode([cc(99, 0, 0r), cc(98, 1, 0r), cc(6, 3, 0r), cc(38, 5, 1r), cc(1, 9, 2r), cc(33, 4, 3r)], 5r).select { |e| e.type == :param }
      expect(out.map { |e| fmt.param_text(e) }).to eq([
        'nrpn 1 (0:1) = 3 7-bit cc 6', 'nrpn 1 (0:1) = 389 (lsb only) cc 38', 'cc 1+33 Mod Wheel = 9 7-bit cc 1', 'cc 1+33 Mod Wheel = 1156 (lsb only) cc 33',
      ])
    end

    it 'reads the same in the :midi pane, the :midi_events pane, the history, and the plain lines of one Session' do
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
      feed = ui::Feed.new
      session.ui_feed = feed
      evs = burst(1/10r, *[1] * 20) + burst(2/10r, -1, -1, 1)
      session.midi_in.add_source(MB::Sound::MIDI::Stream.new(MIDIListSource.new(*evs)), label: :file)
      poll = ui::Poll.new(session)
      snap = Array.new(20) { session.process_buffer(800); feed.take }.compact.last
      midi = poll.call[0].midi
      expect(midi.events.map { |e| e[3] }.grep(/nrpn/)).to eq(['nrpn 2 (0:2) +20 (20 steps) ch1', 'nrpn 2 (0:2) -1 (3 steps) ch1'])

      grid = MB::Term::Cells.new(110, 40)
      ui.panes.fetch(:midi_events).draw(ui::Canvas.new(grid, 0, 0, 110, 40), snap, {})
      rows = grid.to_text(:none).lines.map(&:rstrip).grep(/↳/)
      expect(rows.map { |r| r[/↳.*/] }).to eq(['↳ nrpn          2   +20 (0:2)               (20 steps)', '↳ nrpn          2    -1 (0:2)               (3 steps)'])

      grid = MB::Term::Cells.new(60, 4)
      ui.panes.fetch(:midi_cc_history).draw(ui::Canvas.new(grid, 0, 0, 60, 4), snap.with(knobs: [].freeze), {})
      expect(grid.to_text(:none)).to match(/nrpn 2 \(0:2\) +-1 ch1/) # (the last burst's sum)
      poll.close
    ensure
      session&.close
    end
  end

  it 'reads the same in the chart scripts\' plain lines' do
    path = tmp_path('params.mid')
    MidiWriter.write(path, tracks: [{ channel: 0, cc: [[96, 99, 1], [96, 98, 23], [96, 6, 64], [96, 38, 0]] }])
    out = StringIO.new
    MB::Sound::MidiViewer.new(path, chart: :ccs, ui: false, output: out).run
    expect(out.string).to match(/^ +\d+\.\d{3}  #{Regexp.escape(fmt.param_text(decoded.first))} ch1$/)
  end
end
