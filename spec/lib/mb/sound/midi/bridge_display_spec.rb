require_relative '../../../../support/ui_helpers'

# The bridge host's status table (the maintainer's request, 2026-12-13):
# counts by kind of message, bold with an icon while recent.
RSpec.describe(MB::Sound::MIDI::Bridge::HostDisplay) do
  let(:now) { [100.0] }
  let(:header) { ['BCF2000:BCF2000 MIDI 1 48:0 (alsa)', 'hub up', '1 client', 'up 3 min', 'allow upload'] }
  let(:d) { described_class.new(StringIO.new, color: false, clock: -> { now[0] }) { header } }
  let(:row) { ->(bytes, dir, klass = nil) { described_class.row_of(bytes.pack('C*'), dir, klass) } }
  let(:policy) { MB::Sound::MIDI::Bridge::Policy.new('upload') }

  # A table row as the display writes it (the label, three right-aligned cells).
  def row_line(label, *cells) = "  #{label.ljust(32)}#{cells.map { |c| c.to_s.rjust(11) }.join}"

  it 'sorts messages into its rows, SysEx to the device by the policy\'s classes' do
    rows = described_class::ROWS.map(&:first)
    expect(rows[row.([0x90, 60, 100], :from)]).to eq(:note)
    expect(rows[row.([0x80, 60, 0], :to)]).to eq(:note)
    expect(rows[row.([0xB0, 7, 100], :to)]).to eq(:controller)
    expect(rows[row.([0xBF, 99, 1], :from)]).to eq(:parameter)
    expect(rows[row.([0xBF, 38, 1], :from)]).to eq(:parameter)
    expect(rows[row.([0xC0, 3], :to)]).to eq(:program)
    expect(rows[row.([0xE0, 0, 64], :from)]).to eq(:bend)
    expect(rows[row.([0xD0, 5], :from)]).to eq(:bend)
    expect(rows[row.([0xF8], :from)]).to eq(:system)
    identity = [0xF0, 0x7E, 0x7F, 0x06, 0x01, 0xF7]
    global = MB::Sound::BControl.request(:global)
    line = MB::Sound::BControl.line_bytes('$rev F1', index: 0)
    expect(rows[row.(identity, :to, policy.check(identity).klass)]).to eq(:sysex_read)
    expect(rows[row.(global, :to, policy.check(global).klass)]).to eq(:sysex_read)
    expect(rows[row.(line, :to, policy.check(line).klass)]).to eq(:sysex_write)
    expect(rows[row.([0xF0, 0x41, 0x10, 0x42, 0xF7], :to, :other)]).to eq(:sysex_other)
    expect(rows[row.(line, :from)]).to eq(:sysex_from)
  end

  it 'draws a table: counts per kind and way, the recent ones with their icon until RECENT passes' do
    d.count(described_class::ROW[:note], :from)
    d.count(described_class::ROW[:note], :from)
    d.count(described_class::ROW[:sysex_write], :to)
    now[0] += 0.5
    d.count(described_class::ROW[:sysex_write], :refused)
    head = "#{' ' * 34}#{'to device'.rjust(11)}#{'from it'.rjust(11)}#{'refused'.rjust(11)}"
    expect(d.lines).to eq([
      'midi bridge: BCF2000:BCF2000 MIDI 1 48:0 (alsa) | hub up | 1 client | up 3 min…', head, # (one row of 80 columns)
      row_line('notes', 0, '♪ 2', 0), row_line('controllers', 0, 0, 0), row_line('parameters (NRPN, RPN)', 0, 0, 0),
      row_line('program changes', 0, 0, 0), row_line('bend, pressure', 0, 0, 0), row_line('system (clock, start, ...)', 0, 0, 0),
      row_line('SysEx: read requests', 0, 0, 0), row_line('SysEx: uploads, stores, settings', '⇡ 1', 0, '⇡ 1'),
      row_line('SysEx: replies and dumps', 0, 0, 0), row_line('SysEx: other', 0, 0, 0),
    ])
    now[0] += 0.6 # (the first three past RECENT, the refusal not)
    expect(d.lines[2]).to eq(row_line('notes', 0, 2, 0))
    expect(d.lines[9]).to eq(row_line('SysEx: uploads, stores, settings', 1, 0, '⇡ 1'))
    expect(d[:note, :from]).to eq(2)
    expect(d.summary).to eq([head, row_line('notes', 0, 2, 0), row_line('SysEx: uploads, stores, settings', 1, 0, 1)])
  end

  it 'shows recent counts bold in color, and no SGR without color' do
    colored = described_class.new(StringIO.new, color: true, clock: -> { now[0] }) { header }
    colored.count(described_class::ROW[:controller], :to)
    line = colored.lines[3]
    expect(line).to include("\e[1;")
    expect(MB::Sound::ColorPolicy.strip(line)).to eq(row_line('controllers', '↕ 1', 0, 0))
    now[0] += 2
    expect(colored.lines[3]).not_to include("\e[1;")
    d.count(described_class::ROW[:controller], :to)
    expect(d.lines.join).not_to include("\e[")
  end

  it 'counts without allocating' do
    r = described_class::ROW[:note]
    b = [0x90, 1, 2].pack('C*')
    d.count(r, :from)
    described_class.row_of(b, :from)
    base = GC.stat(:total_allocated_objects)
    base = GC.stat(:total_allocated_objects) - base # (what reading the count costs)
    a = GC.stat(:total_allocated_objects)
    100.times { d.count(r, :from, 5.0) }
    expect(GC.stat(:total_allocated_objects) - a - base).to be < 5 # (none per message)
    a = GC.stat(:total_allocated_objects)
    100.times { described_class.row_of(b, :from) }
    expect(GC.stat(:total_allocated_objects) - a - base).to be < 5
  end

  it 'paints on a terminal: lines printed go above the table, and an idle table is not painted again' do
    term = UIHelpers::FakeTerminal.new(16, 80)
    disp = described_class.new(term.slave, color: false, clock: -> { now[0] }) { header }
    expect(disp.paint).to eq(true)
    expect(disp.paint).to eq(false) # (nothing changed)
    disp.say('midi bridge: the hub is up (a Unix socket)')
    disp.count(described_class::ROW[:note], :from)
    expect(disp.paint).to eq(true)
    expect(term.wait_for('♪ 1')).to eq(true), term.text
    text = term.text
    expect(text.index('the hub is up')).to be < text.index('midi bridge: BCF2000')
    expect(text.scan('midi bridge: BCF2000').length).to eq(1) # (one table, repainted in place)
    now[0] += 2
    expect(disp.paint).to eq(true) # (the recent mark ended)
    expect(disp.paint).to eq(false)
    disp.stop
  ensure
    term&.close
  end
end
