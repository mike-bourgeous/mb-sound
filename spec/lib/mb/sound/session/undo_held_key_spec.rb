# An undo of an instrument swap brings back the armed track's earlier voice
# as it stopped (device model slice 1's study): with a key or a pedal down
# then and let go since, it rang for good.
RSpec.describe('undoing a swap made with a key down', :aggregate_failures) do
  let(:event) { MB::Sound::MIDI::Event }

  before { allow(MB::Sound).to receive(:attach_session_midi) }
  after do
    @s&.close
    MB::Sound.rewind
  end

  # The peak of each of 300 buffers (60 a second): the voice's gain doubles
  # at buffer 90 and comes back by undo at 180.  +rows+ are [bytes, seconds],
  # +more+ lines for a buffer.
  def levels(rows, code, more = {})
    MB::Sound.rewind
    @s = s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 800, realtime: false, raise_errors: true,
                                    transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    s.midi_in('K').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*rows.map { |b, t| event.parse(b, time: t.to_r) }, realtime: true))
    run = ->(line) { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(line) } }
    ['bg :clock, 0.constant, on: :now', format(code, 1), "arm :pad, input: 'K'"].each(&run)
    (0...300).map { |i|
      run.(format(code, 2)) if i == 90
      run.('undo on: :now') if i == 180
      (more[i] || []).each(&run)
      s.process_buffer[0].abs.max
    }
  end

  voice = 'track(:pad) { |c| c.synth(voices: 4) { |v| v.gate * v.number * %d } }'

  it 'ends the note where the voice comes back, and plays the next' do
    heard = levels([[[0x90, 42, 90], 1], [[0x80, 42, 0], 2], [[0x90, 50, 90], 4], [[0x80, 50, 0], 4.2]], voice)
    expect(heard[60...90].uniq).to eq([42])
    expect(heard[181...240].uniq).to eq([0])
    expect(heard[241...251].uniq).to eq([50])
    expect(heard[254..].uniq).to eq([0])
  end

  it 'lets the pedal up' do
    heard = levels([[[0x90, 42, 90], 1], [[0xb0, 64, 127], 1.1], [[0x80, 42, 0], 1.2], [[0xb0, 64, 0], 2], [[0x90, 50, 90], 4], [[0x80, 50, 0], 4.2]], voice)
    expect(heard[74...90].uniq).to eq([42]) # (on the pedal)
    expect(heard[181...240].uniq).to eq([0])
    expect(heard[254..].uniq).to eq([0])
  end

  it 'plays on with a key still down' do
    heard = levels([[[0x90, 42, 90], 1], [[0x80, 42, 0], 4]], voice)
    expect(heard[182...239].uniq).to eq([42])
    expect(heard[242..].uniq).to eq([0])
  end

  # (the voice redo! brings back rang out as undo took it: the key had ended there)
  it 'plays on after redo! too, until it is let go, and so does a line after the undo' do
    row = [[[0x90, 42, 90], 1], [[0x80, 42, 0], 4]]
    heard = levels(row, voice, { 200 => ['redo! on: :now'] })
    expect(heard[202...239].uniq).to eq([84])
    expect(heard[242..].uniq).to eq([0])
    heard = levels(row, voice, { 200 => [format(voice, 3).sub('(:pad)', '(:pad, on: :now)')] })
    expect(heard[202...239].uniq).to eq([126])
    expect(heard[242..].uniq).to eq([0])
  end

  it 'ends a key pressed again in the block the voice comes back in once, and strikes it' do
    heard = levels([[[0x90, 42, 90], 1], [[0x80, 42, 0], 2], [[0x90, 42, 90], 3.005], [[0x80, 42, 0], 4]], voice)
    expect(heard[182...239].uniq).to eq([42])
    expect(heard[242..].uniq).to eq([0])
  end
end
