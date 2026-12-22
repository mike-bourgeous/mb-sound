require_relative '../../../../support/ui_helpers'
require_relative '../../../../support/midi_list_source'

# The :midi_events pane (midi-events-1): a MIDI monitor on the Session's MIDI
# log (Snapshot#midi_log), its rows formatted by MIDI::EventFormat as
# bin/midi/midi_events.rb prints its lines, timing messages summarized, and
# keys that pause, scroll back, clear, list timing messages, and change the
# channel.
RSpec.describe('UI :midi_events pane', :aggregate_failures) do
  include UIHelpers

  let(:ui) { MB::Sound::UI }
  let(:pane) { ui::Panes::MidiEvents.new }
  let(:fmt_class) { MB::Sound::MIDI::EventFormat }

  # A MidiLogView's reads over a plain list of [bytes, frame] rows.
  class FakeMidiLog
    attr_reader :rows_read

    def initialize
      @rows = []
      @frames = []
      @rows_read = 0
    end

    # Timing messages each input dropped ({ name => count }; MidiLogView).
    attr_accessor :timing_dropped

    def add(bytes, seconds, input: nil)
      @rows << [input, 0, 0r, bytes.freeze].freeze
      @frames << (seconds * 48_000).round
      self
    end

    def length = @rows.length

    def rows(from)
      @rows_read += @rows.length - from
      @rows[from..] || []
    end

    def frames(from) = @frames[from..] || []
  end

  let(:log) { FakeMidiLog.new }

  def snap(seconds = 10.0)
    ui_fake_snapshot.with(midi_log: log, frame: (seconds * 48_000).round, sample_rate: 48_000, playing: false)
  end

  # Draws the pane at +w+ x +h+ (title row included); returns text lines
  # (without the empty ones at the bottom).
  def draw(w, h, state, seconds = 10.0)
    grid = MB::Term::Cells.new(w, h)
    pane.draw(ui::Canvas.new(grid, 0, 0, w, h), snap(seconds), state)
    lines = grid.to_text(:none).lines.map(&:rstrip)
    lines.pop while lines.last&.empty?
    lines
  end

  it 'shows one row per event, newest at the bottom, in the formatter\'s text at the pane\'s width' do
    log.add([0xB0, 74, 90], 1.0).add([0x90, 60, 100], 1.0).add([0x80, 60, 64], 1.021).add([0xE1, 0, 0x40], 2.5)
    state = {}
    lines = draw(100, 10, state)
    expect(lines[0]).to eq('MIDI EVENTS')
    expect(lines[1]).to eq('no clock')
    expect(lines[2]).to match(/\A +time +since ch +kind +number value name +bytes\z/)

    # (the same rows the script prints at that width)
    fmt = fmt_class.new(width: 100)
    expected = [
      fmt.row([0xB0, 74, 90], time: 1.0), fmt.row([0x90, 60, 100], time: 1.0),
      fmt.row([0x80, 60, 64], time: 1.021), fmt.row([0xE1, 0, 0x40], time: 2.5),
    ].map(&:plain)
    expect(lines[3..6]).to eq(expected)
    expect(lines[3]).to include('cc             74    90 Brightness', ' B0 4A 5A')
    expect(lines[4]).to include('+0.000 ch1  note on        60  v100 C4 ↓', '90 3C 64')
    expect(lines[5]).to include('+0.021 ch1  note off')
    expect(lines[6]).to include('ch2  bend                  0', 'E1 00 40')
  end

  it 'summarizes clock and active sensing on its top row and as notices, and lists them on r' do
    t = 1.0
    log.add([0xFA], t)
    25.times { |i| log.add([0xF8], t + i * 0.02) } # (24 a beat: 125 BPM)
    log.add([0xFE], t + 0.1)
    log.add([0x90, 64, 80], t + 0.5)
    state = {}
    lines = draw(90, 12, state, t + 0.55)
    expect(lines[1]).to start_with('clock 125.0 BPM · sensing · start at 1.000')
    body = lines[3..].join("\n")
    expect(body).to include('start', '-- clock running, about 125.0 BPM', '-- active sensing seen', 'note on        64   v80 E4')
    expect(body).not_to match(/ clock  /) # (no clock rows)

    # Half a second later with nothing new: both stopped
    lines = draw(90, 12, state, t + 1.2)
    expect(lines.join("\n")).to include('-- clock stopped', '-- active sensing stopped')
    expect(lines[1]).to start_with('clock stopped · start at 1.000')

    expect(pane.key_realtime(state)).to include('listing')
    3.times { |i| log.add([0xF8], t + 2 + i * 0.02) }
    lines = draw(90, 12, state, t + 2.05)
    expect(lines.count { |l| l.include?(' clock ') && l.include?('F8') }).to eq(3)
  end

  # (his hardware test of live knobs M4, note 2: "would be nice if MIDI
  # EVENTS panel showed which device an event came from")
  it 'shows which input each row came from once a named input sends, in a short device column' do
    log.add([0x90, 60, 100], 1.0, input: 'KRONOS').add([0xB0, 7, 90], 1.1, input: 'Midi-Bridge:BCF2000 8:(capture_0) BCF2000 MIDI 1')
    log.add([0x80, 60, 0], 1.2).add([0xB0, 14, 3], 1.3, input: 'mioXL Korg KRONOS')
    state = {}
    lines = draw(100, 10, state)
    expect(lines[2]).to match(/\Adevice  +time +since ch +kind/)
    fmt = fmt_class.new(width: 92)
    expect(lines[3]).to eq("KRONOS  #{fmt.row([0x90, 60, 100], time: 1.0, delta: nil).plain}")
    expect(lines[4]).to start_with('BCF2000 ').and include('cc              7    90 Volume')
    expect(lines[5]).to start_with('midi    ').and include('note off')
    expect(lines[6]).to start_with('KRONOS  ') # (hardware test 2, note 6: it said mioXL, the interface)
    expect(ui::Panes::MidiEvents.device_tag(nil)).to eq('midi')
    expect(ui::Panes::MidiEvents.device_tag('a_long_device_name')).to eq('a_long_')
    expect(ui::Panes::MidiEvents.device_tag('mioXL Korg KRONOS')).to eq('KRONOS')
    expect(ui::Panes::MidiEvents.device_tag('mioXL BCF2000')).to eq('BCF2000')
    expect(ui::Panes::MidiEvents.device_tag('Midi-Bridge:BCF2000 8:(capture_0) BCF2000 MIDI 1')).to eq('BCF2000')
    expect(ui::Panes::MidiEvents.device_tag('USB MIDI 2')).to eq('USB 2')
    expect(ui::Panes::MidiEvents.device_tag('MIDI 1')).to eq('MIDI 1')
    # (knobs fixes 3, the round's second adversarial review, findings 17
    # and 18: a blank name raised at draw time; ALSA's client:port numbers,
    # a parenthesized port, and the cut took or lost the port number, so
    # two ports of one KRONOS looked alike)
    {
      '' => 'midi', '   ' => 'midi',
      'Korg KRONOS:Korg KRONOS MIDI 1 28:0' => 'KRONO 1', 'Korg KRONOS:Korg KRONOS MIDI 2 28:1' => 'KRONO 2',
      'mioXL Korg KRONOS (port 2)' => 'KRONO 2', 'Korg KRONOS MIDI 1' => 'KRONO 1', 'mioXL MIDI 4' => 'mioXL 4',
      'BCF2000 Port 1' => 'BCF20 1', 'nanoKONTROL2 SLIDER/KNOB' => 'SLIDER/',
    }.each do |name, tag|
      expect(ui::Panes::MidiEvents.device_tag(name)).to eq(tag), name.inspect
    end

    # (too narrow for it: the rows as before)
    lines = draw(39, 8, {})
    expect(lines[3]).not_to start_with('KRONOS')
  end

  # (his answer, 2026-12-20: timing messages stay dropped at the inputs;
  # the monitor's r key shows "clock dropped, about 52/s")
  it 'shows what each input dropped of the timing messages while r lists them' do
    log.add([0x90, 60, 100], 1.0, input: 'KRONOS')
    log.timing_dropped = { 'KRONOS' => 1000 }
    state = {}
    clock = 100.0
    allow(MB::U).to receive(:clock_now) { clock }
    expect(draw(100, 8, state)[1]).not_to include('dropped')

    expect(pane.key_realtime(state)).to include('listing', 'what each input drops')
    expect(draw(100, 8, state)[1]).to include('KRONOS clock dropped: 1000')
    clock = 101.0
    log.timing_dropped = { 'KRONOS' => 1052, nil => 3 }
    expect(draw(100, 8, state)[1]).to include('KRONOS clock dropped, about 52/s', 'midi clock dropped: 3')
    clock = 103.5
    expect(draw(100, 8, state)[1]).to include('KRONOS clock dropped: 1052, none lately')

    expect(pane.key_realtime(state)).to include('summarizing')
    expect(draw(100, 8, state)[1]).not_to include('dropped')
  end

  it 'pauses with Space, counts what arrives meanwhile, and resumes' do
    log.add([0xB0, 1, 1], 1.0)
    state = {}
    draw(80, 8, state)
    expect(pane.key_pause(state)).to start_with('paused')
    log.add([0xB0, 1, 2], 1.1).add([0xB0, 1, 3], 1.2)
    lines = draw(80, 8, state)
    expect(lines[1]).to include('PAUSED: 2 new (Space)')
    expect(lines.join("\n")).not_to include('1     2 Mod Wheel')
    expect(pane.key_pause(state)).to eq('resumed (2 arrived while paused)')
    lines = draw(80, 8, state)
    expect(lines.last).to include('1     3 Mod Wheel')
    expect(lines[1]).not_to include('PAUSED')
  end

  it 'scrolls back within what it keeps, stays on its rows while more arrive, and follows again on End' do
    40.times { |i| log.add([0xB0, 7, i], 1.0 + i * 0.01) }
    state = {}
    lines = draw(80, 8, state) # (5 rows)
    expect(lines.last).to include('Volume', ' 39 ')
    expect(pane.key_scroll(state, 1)).to include('scrolled back')
    lines = draw(80, 8, state)
    expect(lines.last).to include(' 38 ')
    expect(lines[1]).to include('scrolled back (End: newest)')

    pane.key_scroll(state, :page_up)
    expect(draw(80, 8, state).last).to include(' 33 ')
    log.add([0xB0, 7, 99], 2.0) # (the view stays on its rows)
    expect(draw(80, 8, state).last).to include(' 33 ')

    pane.key_scroll(state, :oldest)
    lines = draw(80, 8, state)
    expect(lines[3]).to include('Volume', ' 0 ') # (never past the oldest page)
    expect(lines.last).to include(' 4 ')
    pane.key_scroll(state, :oldest)
    expect(draw(80, 8, state)[3]).to include(' 0 ')

    pane.key_scroll(state, :page_down)
    expect(draw(80, 8, state).last).to include(' 9 ')
    expect(pane.key_scroll(state, :newest)).to eq('following the newest rows')
    expect(draw(80, 8, state).last).to include(' 99 ')
    pane.key_scroll(state, -1) # (already at the newest)
    expect(state[:anchor]).to be_nil
  end

  it 'keeps the last HISTORY rows' do
    stub_const('MB::Sound::UI::MidiEventLog::HISTORY', 50)
    120.times { |i| log.add([0x90, i, 1], 1.0 + i * 0.001) }
    state = {}
    draw(80, 8, state)
    l = state[:log]
    expect([l.first, l.total]).to eq([0, 50]) # (the last HISTORY rows read at first, not the whole log)
    expect(log.rows_read).to eq(50)
    pane.key_scroll(state, :oldest)
    expect(draw(80, 8, state)[3]).to include(' 70 ')

    30.times { |i| log.add([0x90, i, 2], 2.0 + i * 0.001) }
    draw(80, 8, state)
    expect([l.first, l.total]).to eq([30, 80])
    expect(draw(80, 8, state)[3]).to include(' 100 ') # (scrolled back past what is kept: the oldest kept)
  end

  it 'clears, and cycles the channel shown with n (system messages on every channel)' do
    log.add([0x90, 60, 100], 1.0).add([0x91, 62, 100], 1.1).add([0xFA], 1.2)
    state = {}
    draw(80, 8, state)
    expect(pane.key_next_channel(state)).to eq('showing ch1')
    lines = draw(80, 8, state)
    expect(lines[1]).to include('ch1')
    body = lines[3..].join("\n")
    expect(body).to include('60  v100 C4', 'start')
    expect(body).not_to include('D4')
    expect(pane.key_next_channel(state)).to eq('showing ch2')
    expect(draw(80, 8, state)[3..].join("\n")).to include('62  v100 D4').and include('start')
    15.times { pane.key_next_channel(state) }
    expect(state[:ch]).to be_nil

    expect(pane.key_clear(state)).to eq('cleared')
    lines = draw(80, 8, state)
    expect(lines[3]).to include('no events shown')
    log.add([0xB0, 1, 5], 2.0)
    lines = draw(80, 8, state)
    expect(lines[3]).to include('Mod Wheel')
    expect(lines.length - 3).to eq(1)
  end

  it 'reads a Session\'s MIDI log through the snapshots its feed publishes' do
    ev = MB::Sound::MIDI::Event
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, realtime: false)
    feed = ui::Feed.new
    session.ui_feed = feed
    events = [ev.parse([0x90, 62, 90], time: 1/10r), ev.parse([0xB2, 74, 33], time: 1/10r), *(0..30).map { |i| ev.parse([0xF8], time: Rational(i, 48)) }]
    session.midi_in.add_source(MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events)), label: :file)
    snaps = Array.new(40) { session.process_buffer(800); feed.take }.compact # (0.67 s)
    snap = snaps.last
    expect(snap.midi_log).to be_a(ui::MidiLogView)
    expect(snaps.map { |x| x.midi_log }.uniq.length).to eq(1) # (one view per Session)
    grid = MB::Term::Cells.new(100, 10)
    state = {}
    pane.draw(ui::Canvas.new(grid, 0, 0, 100, 10), snap, state)
    text = grid.to_text(:none)
    expect(text).to include('note on        62   v90 D4', 'ch3  cc             74    33 Brightness          B2 4A 21')
    # (the Session's inputs drop clock from every source, so its log has
    # none to summarize: midi-clock-flood-1; the pane's own summary of a
    # log with clock is checked above)
    expect(text).not_to include('BPM', 'clock running')
    expect(text).not_to match(/ clock +F8/)

    # (what the inputs dropped: Session#midi_timing_dropped, by input name)
    src = MIDIListSource.new
    def src.timing_dropped = 52
    session.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(src)
    expect(session.midi_timing_dropped).to eq({ 'KRONOS' => 52 })
    expect(snap.midi_log.timing_dropped).to eq({ 'KRONOS' => 52 })
  ensure
    session&.close
  end

  it 'takes a channel: placement option, says when it is too small, and waits without a log' do
    log.add([0x90, 60, 100], 1.0).add([0x91, 62, 100], 1.1)
    lines = draw(80, 8, { opts: { channel: 2 } })
    expect(lines[1]).to include('ch2')
    expect(lines.join("\n")).not_to include('C4 60')
    expect(draw(20, 8, {})[1]).to start_with('too small: needs 24')
    narrow = draw(30, 8, {})
    expect(narrow.last).to eq('    1.100 ch2  note on       …') # (cut at the pane's edge)

    grid = MB::Term::Cells.new(60, 6)
    pane.draw(ui::Canvas.new(grid, 0, 0, 60, 6), ui_fake_snapshot, {})
    expect(grid.to_text(:none)).to include('waiting for MIDI')
  end

  it 'fits 80 columns with the bytes cut and 44 without the time since' do
    log.add([0xB0, 74, 90], 1.0).add([0xF0, *Array.new(30, 1), 0xF7], 1.5)
    lines = draw(80, 6, {})
    expect(lines.map(&:length).max).to be <= 80
    expect(lines.last).to match(/sysex +32 bytes +F0 01 01 01…\z/)
    lines = draw(44, 6, {})
    expect(lines[2]).to eq(fmt_class.new(width: 44).header.plain)
    expect(lines[2]).not_to include('since')
  end
end
