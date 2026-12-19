require 'open3'
require_relative '../../support/midi_writer'
require_relative '../../support/pty_script'

# bin/midi/midi_note_chart.rb (midi-charts-1): note velocities by octave and
# pitch class on a screen of UI panes (:midi_notes over the :midi event log)
# at 120x40 and 80x24, a released note's release velocity negative, q and
# the file's end ending it, and plain lines without a terminal.
RSpec.describe('bin/midi/midi_note_chart.rb', :aggregate_failures) do
  include PtyScript

  let(:script) { 'bin/midi/midi_note_chart.rb' }

  # C4 at velocity 100 from 0.05 s to 0.15 s (released at 64), E4 at 90 on
  # channel 2 from 0.1 s held to +held+ seconds, and a last C2 near +ends+
  # seconds.
  def note_file(name, held, ends)
    t = ->(s) { (s * 1920).round }
    MidiWriter.write(tmp_path(name), tracks: [
      { channel: 0, notes: [[t.(0.05), t.(0.15), 60, 100], [t.(ends - 0.1), t.(ends), 36, 50]] },
      { channel: 1, notes: [[t.(0.1), t.(held), 64, 90]] },
    ])
  end

  it 'charts held notes bright and released ones negative over the event log at 120x40, and quits on q' do
    path = note_file('notes.mid', 25, 30)
    status = pty_script(script, path, rows: 40, cols: 120) do |text, w, wait|
      %w[MIDI\ NOTES MIDI\ IN].each { |s| expect(wait.(s)).to eq(true), "#{s}\n#{text.call}" }
      expect(wait.(/^ 4 +-64 +(· +){3}90 /)).to eq(true), text.call # (C4 released at 64, E4 held at 90)
      expect(wait.('E4 64 v90 ch2 file')).to eq(true), text.call
      expect(text.call).to include('C4 60 v100 ch1 file', 'C4 60 off ch1 file', '1 held', 'notes.mid · all channels')
      w.write('q')
    end
    expect(status).to be_success
  end

  it 'fits 80x24, shows one channel with --channel, and ends at the end of the file' do
    path = note_file('short.mid', 2.5, 3)
    after = nil
    status = pty_script(script, '-c', '1', path, rows: 24, cols: 80, after: ->(t) { after = t }) do |text, _w, wait|
      expect(wait.('MIDI NOTES CH1')).to eq(true), text.call
      expect(wait.(/^ 4 +-64( +·){11} *$/)).to eq(true), text.call # (channel 2's E4 left out)
      expect(text.call).to include('MIDI IN')
    end
    expect(status).to be_success # (it exits by itself after the file)
    expect(after).to match(/Charted \d+ notes? on channel 1(, \d+ still held)?; --no-ui ends with the table/) # (a line after it)
    expect(after).not_to include('  9 │')
  end

  it 'prints plain lines and the chart without a terminal' do
    path = note_file('plain.mid', 0.3, 0.5)
    out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, path)
    expect(status).to be_success, err
    expect(out).not_to include("\e[?1049h")
    expect(out).to match(/^ +0\.\d{3}  C4 60 v100 ch1$/).and match(/^ +0\.\d{3}  E4 64 off ch2$/)
    expect(out).to match(/^ +4 │ -64 │/).and include('-64 │    │') # (C4 and E4 released at 64)
  end
end
