RSpec.describe(MB::Sound::MIDI::EventFormat, :aggregate_failures) do
  let(:full) { described_class.new }

  it 'shows every kind of message in the full format, with names, values, and bytes' do
    rows = [
      [[0xB0, 74, 90], 12.345], [[0x90, 60, 100], 12.345], [[0x90, 61, 0], 12.4], [[0x82, 61, 64], 12.5],
      [[0xA3, 48, 20], 13], [[0xC9, 0], 14], [[0xDF, 77], 15], [[0xE0, 0, 0], 16], [[0xE0, 0x7F, 0x7F], 16],
      [[0xF2, 0x10, 0x01], 17], [[0xFA], 18], [[0xF8], 18], [[0xFE], 18], [[0xF1, 0x35], 18], [[0xB0, 3, 1], 19],
    ].map { |b, t| full.row(b, time: t).plain }
    expect(rows).to eq([
      '   12.345          ch1  cc             74    90 Brightness          B0 4A 5A',
      '   12.345   +0.000 ch1  note on        60  v100 C4 ↓                90 3C 64',
      '   12.400   +0.055 ch1  note off       61    v0 C#4 ↑               90 3D 00',
      '   12.500   +0.100 ch3  note off       61   v64 C#4 ↑               82 3D 40',
      '   13.000   +0.500 ch4  poly pres      48    20 C3                  A3 30 14',
      '   14.000   +1.000 ch10 program         1                           C9 00',
      '   15.000   +1.000 ch16 pressure             77                     DF 4D',
      '   16.000   +1.000 ch1  bend              -8192                     E0 00 00',
      '   16.000   +0.000 ch1  bend              +8191                     E0 7F 7F',
      '   17.000   +1.000      song pos            144 sixteenths          F2 10 01',
      '   18.000   +1.000      start                                       FA',
      '   18.000   +0.000      clock                                       F8',
      '   18.000   +0.000      sensing                                     FE',
      '   18.000   +0.000      mtc qf                5 seconds hi          F1 35',
      '   19.000   +1.000 ch1  cc              3     1                     B0 03 01',
    ])
  end

  it 'counts the time since the previous row between the shown milliseconds' do
    a = full.row([0xB0, 1, 1], time: 0.1004).plain
    b = full.row([0xB0, 1, 2], time: 0.1016).plain
    expect(a).to start_with('    0.100          ch1')
    expect(b).to start_with('    0.102   +0.002 ch1')
    expect(described_class.delta(0.1004, 0.1016)).to eq(0.002)
    expect(described_class.delta(nil, 1)).to be_nil
    expect(described_class.delta(0.26, 0.3125)).to eq(0.052) # (0.3125 shows as 0.312: 0.312 - 0.260)
    expect(described_class.ms(-0.5)).to eq(-500)
    expect(full.row([0xB0, 1, 3], time: 1500.25).plain).to include('+1500 ') # (long gaps in whole seconds)
    full.reset!
    expect(full.row([0xB0, 1, 3], time: 2000).plain).to start_with(' 2000.000          ch1')
  end

  it 'always shows a time since that is the difference of the two times shown (a sweep of random times)' do
    rng = Random.new(1234)
    # (odd sixteenths of a second are exact half milliseconds in binary)
    times = Array.new(2000) { |i| i.even? ? rng.rand(4000) / 16.0 : rng.rand * 250 }.sort
    prev = nil
    times.each do |t|
      text = full.row([0xB0, 1, 1], time: t).plain
      shown = text[0, 9].to_r
      if prev
        expect(text[10, 8].strip.to_r).to eq(shown - prev), text
      end
      prev = shown
    end
  end

  it 'fits a terminal width: the bytes, then names, then the name column, then the time since; never the number' do
    sysex = [0xF0, *Array.new(30, 1), 0xF7]
    texts = ->(w) {
      f = described_class.new(width: w)
      [f.header, f.row([0xB0, 5, 3], time: 1), f.row([0xB0, 37, 127], time: 1.25), f.row(sysex, time: 2)].map(&:plain)
    }

    wide = texts.(120)
    expect(wide[0]).to eq('     time    since ch   kind       number value name                bytes')
    expect(wide[1]).to eq('    1.000          ch1  cc              5     3 Portamento Time     B0 05 03')
    expect(wide[2]).to eq('    1.250   +0.250 ch1  cc             37   127 Portamento Time LSB B0 25 7F')
    expect(wide[3]).to eq("    2.000   +0.750      sysex                   32 bytes            #{(['F0'] + ['01'] * 15).join(' ')} … 3…")
    expect(wide[3].length).to eq(120)
    expect(full.row(sysex, time: 2).plain).to end_with('01 01 … 32 bytes') # (the full format: 16 bytes, then the count)

    f80 = texts.(80)
    expect(f80.map(&:length).max).to be <= 80
    expect(f80[0]).to end_with('value name                bytes')
    expect(f80[2]).to end_with('127 Portamento Time LSB B0 25 7F')
    expect(f80[3]).to end_with('F0 01 01 01…')

    f60 = texts.(60)
    expect(f60.map(&:length).max).to be <= 60
    expect(f60[0]).not_to include('bytes')
    expect(f60[2]).to eq('    1.250   +0.250 ch1  cc             37   127 Portamento …')

    f50 = texts.(50) # (no names: the number stays)
    expect(f50[0]).to eq('     time    since ch   kind       number value')
    expect(f50[2]).to eq('    1.250   +0.250 ch1  cc             37   127')

    f44 = texts.(44)
    expect(f44.map(&:length).max).to be <= 44
    expect(f44[0]).not_to include('since')
    expect(f44[2]).to eq('    1.250 ch1  cc             37   127')
    expect(described_class.new(width: 46).delta?).to eq(false)
    expect(described_class.new(width: 47).delta?).to eq(true)
    expect(described_class.new(width: 53).name?).to eq(false)
    expect(described_class.new(width: 54).name?).to eq(true)
    expect(described_class.new(width: 75).hex?).to eq(false)
    expect(described_class.new(width: 76).hex?).to eq(true)
  end

  it 'colors rows in the UI theme\'s roles, and leaves them plain without color' do
    row = full.row([0x90, 60, 100], time: 1)
    on = full.ansi(row)
    expect(on).to include("\e[")
    expect(MB::Sound::ColorPolicy.strip(on)).to eq(row.plain)
    expect(on).to include(MB::Sound::ColorPolicy.sgr('note on  ', :name), MB::Sound::ColorPolicy.sgr('     60', :key), MB::Sound::ColorPolicy.sgr('C4 ↓               ', :text))
    expect(full.ansi(row, color: false)).to eq(row.plain)
    expect(row.segments).to all(satisfy { |s| s.is_a?(String) || (s.is_a?(Array) && s[1].is_a?(Symbol)) })
  end

  it 'shows an event it does not decode by its own text, with a kind and channel given' do
    rpn = full.row(nil, time: 3, kind: 'rpn', channel: 2, text: 'Pitch Bend Range = 12.00 st')
    expect(rpn.plain).to eq('    3.000          ch2  rpn       Pitch Bend Range = 12.00 st')
    # (the text fills the number, name, and value columns)
    decoded = full.row([0xB1, 6, 12], time: 3, kind: 'rpn', text: 'Pitch Bend Range = 12')
    expect(decoded.plain).to eq('    3.000   +0.000 ch2  rpn       Pitch Bend Range = 12             B1 06 0C')
    meta = MB::Sound::MIDI::Event.new(type: :tempo, value: 120, time: 4r)
    expect(full.row(nil, time: 4, text: meta.to_s).plain).to include('event     tempo 120 @4.0s')
    expect(full.row([0x12, 0x34], time: 5).plain).to include('event     12 34')

    narrow = described_class.new(width: 60)
    expect(narrow.row(nil, time: 3, kind: 'nrpn', channel: 1, text: 'a long decoded parameter name that goes on = 1').plain.length).to eq(60)
  end

  it 'makes notices between rows' do
    expect(full.notice('clock running, about 120.0 BPM', time: 2).plain).to eq('    2.000          -- clock running, about 120.0 BPM')
    expect(described_class.new(width: 40).notice('clock stopped', time: 2).plain).to eq('    2.000 -- clock stopped')
  end
end

RSpec.describe(MB::Sound::MIDI::RealtimeSummary, :aggregate_failures) do
  it 'announces a running clock with its tempo, tempo changes, and a stop' do
    s = described_class.new
    notes = []
    25.times { |i| expect(s.feed(0xF8, 1 + i * 0.025) { |n| notes << n }).to eq(true) } # (24 a beat at 100 BPM)
    expect(notes).to eq(['clock running, about 100.0 BPM'])
    expect(s.status).to eq('clock 100.0 BPM')
    expect(s.clock_running?).to eq(true)

    # A beat at 120 BPM
    t0 = 1 + 24 * 0.025
    24.times { |i| s.feed(0xF8, t0 + (i + 1) / 48.0) { |n| notes << n } }
    expect(notes.last).to eq('clock now about 120.0 BPM')
    count = notes.length
    s.feed(0xF8, t0 + 25 / 48.0) { |n| notes << n } # (steady: nothing new)
    expect(notes.length).to eq(count)

    s.tick(t0 + 25 / 48.0 + 0.6) { |n| notes << n }
    expect(notes.last).to eq('clock stopped')
    s.tick(t0 + 2) { |n| notes << n } # (once)
    expect(notes.last(2).first).not_to eq('clock stopped')
    expect(s.status).to eq('clock stopped')
    expect(s.clocks).to eq(50)
  end

  it 'announces active sensing and MTC when they arrive and stop, and remembers transport messages' do
    s = described_class.new
    notes = []
    expect(s.status).to eq('no clock')
    s.feed(0xFE, 1) { |n| notes << n }
    s.feed(0xFE, 1.3) { |n| notes << n }
    s.feed(0xF1, 1.3) { |n| notes << n }
    expect(s.feed(0xFA, 1.4) { |n| notes << n }).to eq(false) # (start: a row, remembered)
    expect(s.feed(0x90, 1.4)).to eq(false)
    expect(notes).to eq(['active sensing seen', 'MTC quarter frames running'])
    expect(s.status).to eq('no clock · sensing · MTC · start at 1.400')
    s.tick(1.7) { |n| notes << n }
    expect(notes.length).to eq(2)
    s.tick(1.85) { |n| notes << n }
    expect(notes.last(2)).to eq(['active sensing stopped', 'MTC stopped'])
    s.feed(0xFC, 2)
    expect(s.last_transport).to eq(['stop', 2.0])
    expect(described_class.timing?(0xF8)).to eq(true)
    expect(described_class.timing?(0xFA)).to eq(false)
  end
end
