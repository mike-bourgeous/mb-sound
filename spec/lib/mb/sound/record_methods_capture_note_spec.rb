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

  # (his hardware test, 2026-12-20: after `capture :larp` he looked for
  # the clip with `clips`; the line names it, before it lands)
  it 'names the clip each capture makes, two queued in one bar too' do
    allow(MB::Sound).to receive(:attach_session_midi) # (live: no device opened)
    events = [ev.parse([0x90, 60, 100], time: 0.1r), ev.parse([0x80, 60, 64], time: 0.5r)]
    session.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    console('track(:lead, q: 1) { |c| c.number * c.gate }')
    console('arm :lead')
    60.times { session.process_buffer(800) }
    allow(MB::Sound).to receive(:live?).and_return(true)
    expect { console('capture :lead') }.to output(/\A\e\[2mcapture :lead: captures\[:lead_1\] holds the 1 bar before 2:1 \(1:1-2:1, the last phrase; capture :lead, 2 keeps the last 2\) \(bg :name, captures\[:lead_1\] plays it on another track; save keeps it with the set\); the loop plays on :lead/).to_stdout
    expect { console('capture :lead') }.to output(/captures\[:lead_2\] holds the 1 bar before 2:1/).to_stdout
    200.times { session.process_buffer(800) }
    expect(session.arrangement.captures.keys).to eq(%i[lead_1 lead_2])
    expect { console('capture :lead') }.to output(/captures\[:lead_3\] holds/).to_stdout
  end

  # (hardware test 2 of live knobs M4, note 9: "I still do not know what
  # time range capture captures"; the line said "holds the clip from its
  # launch point", which read as starting there)
  it 'says which bars a capture keeps: the last phrase, or the length given' do
    allow(MB::Sound).to receive(:attach_session_midi)
    # (notes 0.7 bars apart in bars 2-4 of 4/4 at 120 bpm, 2 s a bar, after an
    # empty bar 1: 2.9 bars back from 5:1, rounded up to 4)
    events = [2.2r, 3.6r, 5.0r, 6.4r].flat_map { |t| [ev.parse([0x90, 60, 100], time: t), ev.parse([0x80, 60, 64], time: t + 0.3r)] }
    session.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    console('track(:lead, q: 1) { |c| c.number * c.gate }')
    console('arm :lead')
    session.process_buffer(800) while session.transport.position < 3.5r && session.frame < 48000 * 10
    allow(MB::Sound).to receive(:live?).and_return(true)
    expect { console('capture :lead') }.to output(/captures\[:lead_1\] holds the 4 bars before 5:1 \(1:1-5:1, the last phrase; capture :lead, 2 keeps the last 2\)/).to_stdout
    expect { console('capture :lead, 2') }.to output(/captures\[:lead_2\] holds the 2 bars before 5:1 \(3:1-5:1\) \(bg :name/).to_stdout
  end
end
