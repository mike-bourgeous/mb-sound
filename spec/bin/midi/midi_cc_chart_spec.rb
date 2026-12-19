require 'open3'
require_relative '../../support/midi_writer'
require_relative '../../support/pty_script'

# bin/midi/midi_cc_chart.rb (midi-charts-1): the last value of each MIDI
# controller on a screen of UI panes (:midi_ccs over the :midi event log) at
# 120x40 and 80x24, q and the file's end ending it, a summary line after
# it, and plain lines (ending with the chart) without a terminal or with --no-ui.
RSpec.describe('bin/midi/midi_cc_chart.rb', :aggregate_failures) do
  include PtyScript

  let(:script) { 'bin/midi/midi_cc_chart.rb' }

  # CC 74 = 100 and CC 7 = 90 on channel 1, CC 1 = 64 on channel 2, all
  # within 0.2 s; the file ends at +ends+ seconds (a last CC 2 = 1).
  def cc_file(name, ends)
    MidiWriter.write(tmp_path(name), tracks: [
      { channel: 0, cc: [[96, 74, 100], [192, 7, 90], [(ends * 1920).round, 2, 1]] },
      { channel: 1, cc: [[144, 1, 64]] },
    ])
  end

  it 'charts controllers ten to a row over the event log at 120x40, lists its keys, and quits on q' do
    path = cc_file('ccs.mid', 30)
    after = nil
    status = pty_script(script, path, rows: 40, cols: 120, after: ->(t) { after = t }) do |text, w, wait|
      %w[MIDI\ CCS MIDI\ IN MESSAGES].each { |s| expect(wait.(s)).to eq(true), "#{s}\n#{text.call}" }
      expect(wait.(/^ 70 +(· +){4}100 /)).to eq(true), text.call # (row 70, column 4: CC 74)
      expect(wait.(/^  0 +· +64 +· +· +· +· +· +90 /)).to eq(true), text.call
      expect(wait.('cc 1 Mod Wheel = 64 ch2 file')).to eq(true), text.call
      expect(text.call).to include('cc 74 Brightness = 100 ch1 file', 'last cc 7 Volume = 90 ch1', 'ccs.mid · all channels', 'CC HISTORY')
      expect(text.call).to match(/│cc 7 +Volume .* 90 ch1/).and match(/│cc 74 +Brightness .* 100 ch1/) # (the history beside the chart, newest first)
      expect(text.call.index(/│cc 7 /)).to be < text.call.index(/│cc 1 /)
      w.write('?')
      expect(wait.(/MIDI chart.*q Esc +quit/m)).to eq(true), text.call
      w.write("\e") # (closes the list: back to the chart's keys)
      sleep 0.2 # (the overlay's Esc, then q)
      w.write('q')
    end
    expect(status).to be_success
    expect(after).to match(/Charted \d+ controllers? on \d+ channels?; --no-ui ends with the table/) # (a line after the screen, not the table)
    expect(after).not_to include('CCs │')
  end

  it 'fits 80x24, shows one channel with --channel, and ends at the end of the file' do
    path = cc_file('short.mid', 3)
    after = nil
    status = pty_script(script, '--channel', '2', path, rows: 24, cols: 80, after: ->(t) { after = t }) do |text, _w, wait|
      expect(wait.('MIDI CCS CH2')).to eq(true), text.call
      expect(wait.(/^  0 +· +64( +·){8} *$/)).to eq(true), text.call # (channel 2's CC 1; channel 1's CC 7 left out)
      expect(wait.('cc 1 Mod Wheel = 64 ch2 file')).to eq(true), text.call
      expect(text.call).to include('MIDI IN', 'showing ch2 only')
      expect(text.call).not_to include('ch1 file') # (the log shows channel 2 only too)
      expect(text.call).not_to include('CC HISTORY') # (80x24: the chart needs the room)
      expect(text.call.lines.length).to eq(24)
    end
    expect(status).to be_success # (it exits by itself after the file)
    expect(after).to include('Charted 1 controller on channel 2; --no-ui ends with the table') # (a line after it)
    expect(after).not_to include('│')
  end

  it 'says a terminal is too small for the chart without raising' do
    path = cc_file('tiny.mid', 1)
    status = pty_script(script, path, rows: 12, cols: 40) do |text, _w, wait|
      expect(wait.('too small')).to eq(true), text.call
    end
    expect(status).to be_success
  end

  it 'prints plain lines and the chart without a terminal, and with --no-ui' do
    path = cc_file('plain.mid', 0.5)
    out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, path)
    expect(status).to be_success, err
    expect(out).not_to include("\e[?1049h") # (no screen)
    expect(out).to include("Reading MIDI from #{path} (all channels)")
    expect(out).to match(/^ +0\.\d{3}  cc 74 Brightness = 100 ch1$/).and match(/^ +0\.\d{3}  cc 1 Mod Wheel = 64 ch2$/)
    expect(out).to match(/^ 70 +│ +│ +│ +│ +│ 100/)

    out, err, status = Open3.capture3({ 'OUTPUT_TYPE' => 'null' }, script, '--channel', '2', path)
    expect(status).to be_success, err
    expect(out).to include('(channel 2)')
    expect(out).to match(/^ +0\.\d{3}  cc 1 Mod Wheel = 64 ch2$/)
    expect(out).not_to match(/ch1$/) # (plain lines: channel 2's events only)
    expect(out).to match(/^ +0 │ +│ 64 │[ │]*$/) # (channel 2's CC 1 only, not channel 1's CC 7)
    expect(out).not_to match(/│ 100/)

    status = pty_script(script, '--no-ui', path) do |text, _w, wait|
      expect(wait.('cc 74 Brightness = 100 ch1')).to eq(true), text.call
    end
    expect(status).to be_success
  end
end
