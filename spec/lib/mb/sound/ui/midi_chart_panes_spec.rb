require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/midi_list_source'

# The MIDI chart panes (midi-charts-1): :midi_ccs and :midi_notes draw the
# Session's MIDI::Chart (Snapshot#midi_chart) for all channels or one; the
# :midi pane is their event log.
RSpec.describe('UI MIDI chart panes', :aggregate_failures) do
  include UIHelpers

  let(:ui) { MB::Sound::UI }
  let(:ev) { MB::Sound::MIDI::Event }
  let(:chart) { MB::Sound::MIDI::Chart.new }

  def feed(bytes, frame)
    chart.event(ev.parse(bytes, time: 0r), frame)
  end

  # Draws +pane+ (a Pane) at +w+ x +h+ (title row included); returns [text
  # lines, the grid].
  def draw(pane, snap, w, h, state = {})
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), snap, state)
    [grid.to_text(:none).lines.map(&:rstrip), grid]
  end

  def snap(frame: 100_000)
    ui_fake_snapshot.with(midi_chart: chart, frame: frame, sample_rate: 48_000, playing: false)
  end

  # The cells of the +number+'s value: [row, first column, width] in the
  # body (title row first).
  def attrs(grid, x, y, n)
    a = grid.instance_variable_get(:@attr)
    (x...(x + n)).map { |i| a[y * grid.width + i] }
  end

  def fg(grid, x, y)
    grid.instance_variable_get(:@fg)[y * grid.width + x]
  end

  it 'draws the 128 controllers ten to a row, the one that just moved reversed, and names the last' do
    feed([0xB0, 74, 100], 99_000) # (moved 1000 frames ago: marked)
    feed([0xB0, 1, 64], 1_000)    # (long ago)
    feed([0xB0, 127, 5], 2_000)
    lines, grid = draw(ui.panes.fetch(:midi_ccs), snap, 64, 17)
    expect(lines[0]).to eq('MIDI CCS')
    expect(lines[1]).to match(/\Acc +0 +1 +2 +3 +4 +5 +6 +7 +8 +9\z/)
    expect(lines[2]).to match(/\A  0 +· +64( +·){8}\z/)
    row70 = lines[2 + 7]
    expect(row70).to start_with(' 70 ')
    expect(row70.split[1 + 4]).to eq('100') # (row 70, column 4: CC 74)
    expect(lines[2 + 12]).to match(/\A120( +·){7} +5\z/)
    expect(lines[15]).to start_with('last cc 127 = 5 ch1')
    cw = 6
    x74 = 4 + 4 * cw
    expect(attrs(grid, x74, 9, cw)).to all(satisfy { |a| a & MB::Term::Cells::REVERSE != 0 })
    expect(attrs(grid, 4 + cw, 2, cw)).to all(satisfy { |a| a & MB::Term::Cells::REVERSE == 0 }) # (CC 1: not marked)

    # A second later the mark is gone
    _, grid = draw(ui.panes.fetch(:midi_ccs), snap(frame: 99_000 + 48_000), 64, 17)
    expect(attrs(grid, x74, 9, cw)).to all(satisfy { |a| a & MB::Term::Cells::REVERSE == 0 })
  end

  it 'draws note velocities by octave and pitch class, a released note dim and negative' do
    feed([0x90, 60, 100], 10) # C4 held
    feed([0x90, 64, 90], 20)
    feed([0x80, 64, 33], 30)  # E4 released at 33
    lines, grid = draw(ui.panes.fetch(:midi_notes), snap, 64, 15)
    expect(lines[0]).to eq('MIDI NOTES')
    expect(lines[1].split).to eq(%w[C C# D D# E F F# G G# A A# B])
    row4 = lines[2 + 5] # (octave -1 is the first row)
    expect(row4).to start_with(' 4 ')
    expect(row4.split[1]).to eq('100')
    expect(row4.split[5]).to eq('-33')
    expect(lines[2 + 10]).to start_with(' 9 ') # (G9 = 127 ends the last row)
    expect(lines[13]).to start_with('last E4 64 off v33 ch1').and include('1 held')
    cw = 5
    x_e = 3 + 4 * cw
    expect(fg(grid, x_e + cw - 1, 7)).to eq(MB::Term::Cells.pack(ui::Theme.rgb(:dim)))
    expect(fg(grid, 3 + cw - 1, 7)).to eq(MB::Term::Cells.pack(ui::Theme.rgb(:key)))
  end

  it 'shows one channel when made for it, all channels merged by default' do
    feed([0xB0, 7, 100], 10)
    feed([0xB9, 7, 20], 20) # (channel 10)
    feed([0x99, 36, 127], 30)
    all, = draw(ui.panes.fetch(:midi_ccs), snap, 64, 17)
    one, = draw(ui::Panes::MidiCCs.new(channel: 1), snap, 64, 17)
    ten, = draw(ui::Panes::MidiNotes.new(channel: 10), snap, 64, 15)
    first, = draw(ui::Panes::MidiNotes.new(channel: 1), snap, 64, 15)
    expect(all[2].split[1 + 7]).to eq('20')
    expect(one[0]).to eq('MIDI CCS CH1')
    expect(one[2].split[1 + 7]).to eq('100')
    expect(one[15]).to include('showing ch1')
    expect(ten[2 + 3].split[1]).to eq('127') # (C2 = 36: octave -1 is the first row)
    expect(first[2 + 3].split[1]).to eq('·')
    expect { ui::Panes::MidiCCs.new(channel: 0) }.to raise_error(ArgumentError, /1 to 16/)
  end

  it 'fits its cells to the width, and says what size it needs when too small' do
    lines, = draw(ui.panes.fetch(:midi_ccs), snap, 44, 15)
    expect(lines[2].length).to be <= 44
    expect(lines[1]).to match(/\Acc {5}0 {3}1 /) # (4-column cells)
    small, = draw(ui.panes.fetch(:midi_ccs), snap, 30, 10)
    expect(small[1]).to eq('too small: needs 44x15')
    expect(small[2]).to eq('(this pane: 30x10)')
    notes, = draw(ui.panes.fetch(:midi_notes), snap, 40, 20)
    expect(notes[1]).to eq('too small: needs 51x13')
    none, = draw(ui.panes.fetch(:midi_notes), ui_fake_snapshot, 60, 15)
    expect(none[1]).to start_with('no Session MIDI here')
  end

  it 'draws from a Session and keeps the event log across chart redraws, seconds while the timeline stands' do
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    events = (0...40).map { |i| ev.parse([0xB0, 1, i], time: Rational(i, 100)) }
    session.midi_in.add_source(MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events, ev.parse([0xF8], time: 1/5r))), label: :file)
    poll = ui::Poll.new(session)
    log_lines = []
    3.times do
      45.times { session.process_buffer(160) } # (0.15 s)
      midi = poll.call[0].midi
      s = ui_fake_snapshot.with(midi_chart: session.midi_chart, playing: false).then { |x| x.with(slow: x.slow.with(midi: midi, knob_specs: {}.freeze)) }
      ccs, = draw(ui.panes.fetch(:midi_ccs), s, 64, 17)
      log, = draw(ui.panes.fetch(:midi), s.with(knobs: [].freeze), 50, 41)
      log_lines << log
      expect(ccs[2].split[2]).to eq(midi.ccs[1].to_s)
    end
    # The first events stay in the log while later ones arrive
    expect(log_lines[0][1]).to eq('0.00   cc 1 = 0 ch1 file')
    expect(log_lines[2][1]).to eq(log_lines[0][1])
    expect(log_lines[2].grep(/cc 1 = 39 ch1 file/)).not_to be_empty
    expect(session.midi_log.map(&:last)).to include([0xF8])
    expect(log_lines[2].join("\n")).not_to include('F8') # (realtime messages are left out)
    expect(session.midi_chart.cc(1)).to eq(39)
    poll.close
  ensure
    session&.close
  end
end
