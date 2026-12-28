require_relative '../../../../support/midi_list_source'

# A key let go just after its track was muted: the mute's short ramp ends
# inside a block, the graph sleeps from there, and the note-off in the rest of
# the block was lost once another key was played, so the note came back with
# the unmute and never ended (MidiInput::Tap#hand_out; last-fixes-1).
RSpec.describe('A key let go as its track goes silent', :aggregate_failures) do
  after { MB::Sound.rewind }

  # Peaks of 360 blocks of 800 frames (60 a second).  +keys+ are [note, on, off]
  # and [:pedal, on, off] in seconds, +steps+ { seconds => lines }.
  def levels(steps, keys)
    MB::Sound.rewind
    ev = MB::Sound::MIDI::Event
    events = keys.flat_map { |n, on, off|
      next [ev.cc(64, 127, time: on.to_r), ev.cc(64, 0, time: off.to_r)] if n == :pedal
      [ev.note_on(n, 0.8, time: on.to_r), ev.note_off(n, time: off.to_r)]
    }
    s = MB::Sound::Session.new(master_gain: 1, realtime: false, raise_errors: true, buffer_size: 800, channels: 1,
                               output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events.sort_by(&:time)))
    b = MB::Sound::Take.console_binding
    steps = steps.to_h { |t, lines| [(t * 60).round, lines] }
    Array.new(360) { |i|
      MB::Sound::Session.with_context(session: s) { Array(steps[i]).each { |code| b.eval(code) } }
      s.process_buffer(800)[0].abs.max
    }
  ensure
    s&.close
  end

  armed = ['track(:x) { |c| c.synth(voices: 8) { |v| v.gate } }', 'arm :x']
  other = [67, 3.1, 3.9] # (another key, played and let go in the silence)
  offs = [2.0, 2.002, 2.006, 2.01, 2.016, 2.02, 2.05] # (the mute lands at 2.0, its ramp ends at 2.005)

  {
    'mute' => [[], 'mute :x, on: :now', 'unmute :x, on: :now'],
    'solo of another track' => [['track(:y) { |c| c.gate * 0 }', 'bg :y, seq(C4).loop, on: :now'], 'solo :y, on: :now', 'unsolo :y, on: :now'],
  }.each do |what, (setup, off, on)|
    it "ends by the time it is heard again: #{what}" do
      offs.each do |up|
        heard = levels({ 0 => armed + setup, 2 => off, 4 => on }, [[64, 0.5, up], other, [64, 5, 5.5]])
        expect(heard[100]).to be > 0.5
        expect(heard[130...240].max).to eq(0)
        expect(heard[245...298].max).to eq(0), "let go at #{up}: still on"
        expect(heard[310]).to be > 0.5
        expect(heard[340..].max).to eq(0)
      end
    end
  end

  it 'ends with a pedal let go in the mute' do
    offs.each do |up|
      heard = levels({ 0 => armed, 2 => 'mute :x, on: :now', 4 => 'unmute :x, on: :now' }, [[64, 0.5, 1.5], [:pedal, 1, up], other])
      expect(heard[100]).to be > 0.5
      expect(heard[245..].max).to eq(0), "pedal up at #{up}: still on"
    end
  end

  it 'ends with a pedal held over the mute' do
    offs.each do |up|
      heard = levels({ 0 => armed, 2 => 'mute :x, on: :now', 4 => 'unmute :x, on: :now' }, [[64, 0.5, up], [:pedal, 1, 5], other])
      expect(heard[245...298].min).to be > 0.5 # (on the pedal)
      expect(heard[305..].max).to eq(0), "let go at #{up}, pedal up at 5: still on"
    end
  end

  it 'plays on after the unmute while it is still down' do
    heard = levels({ 0 => armed, 2 => 'mute :x, on: :now', 4 => 'unmute :x, on: :now' }, [[64, 0.5, 5], other])
    expect(heard[245...298].min).to be > 0.5
    expect(heard[305..].max).to eq(0)
  end

  it 'ends in a sound that reads the keyboard itself' do
    offs.each do |up|
      heard = levels({ 0 => 'bg :k, midi.synth(voices: 8) { |v| v.gate }, on: :now', 2 => 'mute :k, on: :now', 4 => 'unmute :k, on: :now' }, [[64, 0.5, up], other])
      expect(heard[100]).to be > 0.5
      expect(heard[245..].max).to eq(0), "let go at #{up}: still on"
    end
  end
end
