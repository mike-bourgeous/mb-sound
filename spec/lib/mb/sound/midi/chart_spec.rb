# MIDI::Chart (midi-charts-1): the last value of every controller and the
# last velocity of every note, per channel and merged, as bin/midi's chart
# screens and the :midi_ccs and :midi_notes panes show them.
RSpec.describe(MB::Sound::MIDI::Chart, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:chart) { described_class.new }

  def feed(bytes, frame)
    chart.event(ev.parse(bytes, time: 0r), frame)
  end

  it 'keeps the last value of each controller per channel and for all channels, with the frame it moved on' do
    expect(chart).to be_empty
    feed([0xB0, 7, 100], 10)
    feed([0xB3, 7, 20], 20) # (channel 4)
    expect(chart.cc(7)).to eq(20) # (the last on any channel)
    expect(chart.cc(7, channel: 1)).to eq(100)
    expect(chart.cc(7, channel: 4)).to eq(20)
    expect(chart.cc(7, channel: 2)).to be_nil
    expect(chart.cc_frame(7)).to eq(20)
    expect(chart.cc_frame(7, channel: 1)).to eq(10)
    expect(chart.last_cc).to eq(7)
    expect(chart.last_cc_channel).to eq(4)
    expect(chart.ccs).to eq(7 => 20)
    expect(chart.ccs(channel: 1)).to eq(7 => 100)
    expect(chart.version).to eq(2)
  end

  it 'keeps attack velocities while notes are held and release velocities after' do
    feed([0x90, 60, 100], 5)
    expect(chart.held?(60)).to eq(true)
    expect(chart.velocity(60)).to eq(100)
    feed([0x80, 60, 33], 9)
    expect(chart.held?(60)).to eq(false)
    expect(chart.velocity(60)).to eq(33)
    expect(chart.note_frame(60)).to eq(9)
    feed([0x99, 38, 90], 12)
    feed([0x99, 38, 0], 13) # (a note-on at velocity 0 releases at 64, as MIDI::Event reads it)
    expect(chart.velocity(38, channel: 10)).to eq(64)
    expect(chart.held?(38, channel: 10)).to eq(false)
    expect(chart.velocity(38, channel: 1)).to be_nil
    expect([chart.last_note, chart.last_note_channel]).to eq([38, 10])
  end

  # (midi-charts-2: the controller history for MIDI learning)
  it 'lists the controllers that moved most recent first, each once, per channel' do
    recent = ->(limit = 10, **o) { out = []; chart.recent_ccs(limit, **o) { |*a| out << a }; out }
    expect(recent.()).to eq([])
    feed([0xB0, 1, 10], 1)
    feed([0xB0, 74, 20], 2)
    feed([0xB2, 74, 30], 3) # (channel 3: its own entry)
    50.times { |i| feed([0xB0, 1, 11 + i], 10 + i) } # (a wheel moving all the time: one entry, at the top)
    expect(recent.()).to eq([[1, 1, 60, 59], [74, 3, 30, 3], [74, 1, 20, 2]])
    expect(recent.(2)).to eq([[1, 1, 60, 59], [74, 3, 30, 3]])
    expect(recent.(channel: 3)).to eq([[74, 3, 30, 3]])
    expect(recent.(channel: 2)).to eq([])
    feed([0xB0, 74, 21], 70)
    expect(recent.().map { |n, c, *| [n, c] }).to eq([[74, 1], [1, 1], [74, 3]])
    chart.clear
    expect(recent.()).to eq([])
    feed([0xB5, 7, 1], 80)
    expect(recent.()).to eq([[7, 6, 1, 80]])
    expect { chart.recent_ccs(1, channel: 0) {} }.to raise_error(ArgumentError, /1 to 16/)
  end

  it 'ignores other events and forgets everything on #clear' do
    feed([0xE0, 0, 64], 1)
    feed([0xF8], 2)
    expect(chart).to be_empty
    feed([0xB0, 1, 1], 3)
    chart.clear
    expect(chart).to be_empty
    expect(chart.cc(1)).to be_nil
    expect(chart.last_cc).to be_nil
  end

  it 'counts channels from 1 and raises for anything else' do
    expect { chart.cc(1, channel: 0) }.to raise_error(ArgumentError, /channels are 1 to 16/)
    expect { chart.cc(1, channel: 17) }.to raise_error(ArgumentError, /channels are 1 to 16/)
    expect { chart.cc(128) }.to raise_error(ArgumentError, /0 to 127/)
    expect(described_class.channel!(16)).to eq(16)
  end

  it 'allocates nothing per event' do
    on = ev.parse([0x90, 60, 100], time: 0r)
    cc = ev.parse([0xB0, 7, 100], time: 0r)
    cc2 = ev.parse([0xB3, 9, 1], time: 0r)
    10.times { chart.event(on, 1); chart.event(cc, 2); chart.event(cc2, 3) }
    GC.disable
    before = GC.stat(:total_allocated_objects)
    1000.times { |i| chart.event(on, i); chart.event(cc, i); chart.event(cc2, i) } # (moving to the front of the recent list too)
    expect(GC.stat(:total_allocated_objects) - before).to be < 10
  ensure
    GC.enable
  end

  it 'is written by every MIDI input of a Session from the events it reads, on their frames' do
    require_relative '../../../../support/midi_list_source'
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0xB0, 74, 99], time: 1/100r), ev.parse([0x90, 60, 80], time: 2/100r)))
    session.midi_in(:other).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0xB1, 74, 3], time: 3/100r)))
    4.times { session.process_buffer(800) }
    c = session.midi_chart
    expect(c.cc(74, channel: 1)).to eq(99)
    expect(c.cc(74, channel: 2)).to eq(3)
    expect(c.cc(74)).to eq(3)
    expect(c.cc_frame(74, channel: 1)).to eq(480)
    expect(c.held?(60)).to eq(true)
    expect(session.midi_log_frames).to eq([480, 1440, 960]) # (in the order the inputs are read: named ones before the default)
  ensure
    session&.close
  end
end
