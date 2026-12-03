# ux-friction-5: after `capture :piano` while armed, the loop plays on the
# track and the live monitor stays (by design: he plays on over the loop);
# the console says so and names disarm and stop.
RSpec.describe(MB::Sound::RecordMethods, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:session) {
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
  }

  after { session.close }

  def console(line)
    MB::Sound::Session.with_context(session: session) { MB::Sound::Take.console_binding.eval(line) }
  end

  it 'says the monitor stays armed over the captured loop, naming disarm and stop' do
    events = [ev.parse([0x90, 60, 100], time: 0.1r), ev.parse([0x80, 60, 64], time: 0.5r)]
    session.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    console('track(:lead, q: 1) { |c| c.number * c.gate }')
    console('arm :lead')
    60.times { session.process_buffer(800) }
    expect { console('capture :lead') }.to output(
      /capture :lead: the loop plays on :lead from its launch point, and it stays armed, so the keys play over it \(disarm :lead stops the live monitor; stop :lead stops the loop\)/
    ).to_stdout
    console('disarm :lead')
    expect { console('capture :lead') }.not_to output(/stays armed/).to_stdout
  end
end
