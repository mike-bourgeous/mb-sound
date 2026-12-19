require_relative '../../../support/midi_writer'

# MidiViewer (midi-charts-1): bin/midi's chart screens' runner; its plain
# lines and the chart table here (the screens: spec/bin/midi/
# midi_cc_chart_spec.rb and midi_note_chart_spec.rb).
RSpec.describe(MB::Sound::MidiViewer, :aggregate_failures) do
  after { MB::Sound.rewind }

  # C4 at 100 (0.02-0.1 s), CC 74 = 100, and on channel 3 CC 74 = 7 and
  # E4 at 80 held to the end (0.3 s).
  def file
    t = ->(s) { (s * 1920).round }
    MidiWriter.write(tmp_path('view.mid'), tracks: [
      { channel: 0, notes: [[t.(0.02), t.(0.1), 60, 100]], cc: [[t.(0.03), 74, 100]] },
      { channel: 2, notes: [[t.(0.05), t.(0.3), 64, 80]], cc: [[t.(0.04), 74, 7]] },
    ])
  end

  def view(chart, **opts)
    out = StringIO.new
    v = described_class.new(file, chart: chart, ui: false, output: out, **opts)
    [v, v.run, out.string]
  end

  it 'reads a file in real time to its end as plain lines, charting every channel, then prints the chart' do
    v, chart, text = view(:notes)
    expect(chart).to be_a(MB::Sound::MIDI::Chart)
    expect(chart.velocity(60)).to eq(64) # (released)
    expect(chart.velocity(64, channel: 3)).to eq(64)
    expect(chart.cc(74)).to eq(7) # (the last on any channel)
    expect(text.lines[0]).to start_with('Reading MIDI from ').and include('(all channels)')
    expect(text).to match(/^ +0\.0\d\d  C4 60 v100 ch1$/).and match(/^ +0\.0\d\d  cc 74 Brightness = 7 ch3$/)
    expect(text).to match(/^ +4 │ -64 │/)
    expect(v.session).to be_nil # (closed)
  end

  it 'charts one channel when given one' do
    v, _chart, text = view(:ccs, channel: 1)
    expect(v.channel).to eq(1)
    expect(text).to include('(channel 1)')
    expect(text).not_to match(/ch3$/) # (the plain lines show channel 1 only)
    expect(text).to match(/^ 70 +│ +│ +│ +│ +│ 100/)
  end

  it 'sums up the chart in one line for after the screen' do
    v, chart, = view(:ccs)
    expect(v.summary(chart)).to eq('Charted 2 controllers on 2 channels; --no-ui ends with the table')
    v, chart, = view(:notes)
    expect(v.summary(chart)).to match(/\ACharted 2 notes on 2 channels(, 1 still held)?; --no-ui ends with the table\z/)
    v, chart, = view(:notes, channel: 3)
    expect(v.summary(chart)).to match(/\ACharted 1 note on channel 3(, 1 still held)?; /)
    expect(described_class.new(nil, chart: :ccs, channel: 5).summary(MB::Sound::MIDI::Chart.new)).to eq('Nothing charted on channel 5')
  end

  it 'takes only its charts and channels 1 to 16' do
    expect { described_class.new(nil, chart: :pads) }.to raise_error(ArgumentError, /:ccs and :notes/)
    expect { described_class.new(nil, chart: :ccs, channel: 0) }.to raise_error(ArgumentError, /1 to 16/)
  end

  it "binds the chart screen's keys only to its actions" do
    actions = MB::Sound::UI::Keys::MIDI_SCREEN.entries.map(&:action).uniq
    expect(actions.sort).to eq(described_class::ACTIONS.sort)
  end
end
