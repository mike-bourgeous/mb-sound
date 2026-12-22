# `wire` with no track: MIDI into the keyboard's input (the default MIDI
# input the terminal keyboard plays into; Session::DeviceWires;
# ux-friction-5, the maintainer: "pressing enter on a midi port should bind
# it to the keyboard even if no track is armed", spelled `wire
# midi('jack-keyboard')`, "and just wire the existing JACK MIDI port").  The
# JACK port connection itself is in midi_ports_pane_spec's JACK group.
RSpec.describe(MB::Sound::RecordMethods, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  # (the default input reads an empty stand-in, so `arm` opens no device)
  def new_session
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    s = MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
    s.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    sessions << s
    s
  end

  # A stand-in keyboard: [note, on seconds, off seconds].
  def keyboard(*notes)
    events = notes.flat_map { |n, on, off| [ev.parse([0x90, n, 100], time: on.to_r), ev.parse([0x80, n, 64], time: off.to_r)] }
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
  end

  # Runs console +lines+ in +session+, then renders +buffers+ 800-frame
  # buffers.  Returns the first channel.
  def run(session, lines, buffers = 30)
    b = MB::Sound::Take.console_binding
    MB::Sound::Session.with_context(session: session) { lines.each { |l| b.eval(l) } }
    SpecBuffers.join(Array.new(buffers) { session.process_buffer(800)[0].dup })
  end

  def notes_on(session, input = nil)
    session.midi_log.select { |i, _, _, bytes| i == input && bytes[0] & 0xF0 == 0x90 }.map { |_, _, _, bytes| bytes[1] }
  end

  it 'merges a stream of a named source into the keyboard input, so an armed track plays it (one wire per source), and unwires it' do
    s = new_session
    s.midi_in('x').input = keyboard([60, 0.1, 0.4], [64, 0.6, 0.9])
    sig = nil
    expect {
      sig = run(s, ['track(:lead, q: 1) { |c| c.number * c.gate }', 'arm :lead', 'wire midi("x").transpose(12)'], 50)
    }.to output(/wire midi\("x"\)\.transpose\(12\): now plays into the keyboard's input: the armed tracks \(:lead\); unwire midi\("x"\)\.transpose\(12\) takes it out/).to_stdout
    expect(sig[6000]).to eq(72)  # 0.125 s: C4 an octave up
    expect(sig[31200]).to eq(76) # 0.65 s
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }).to eq('x' => %q{midi("x").transpose(12) into the keyboard's input})

    MB::Sound::Session.with_context(session: s) { MB::Sound.unwire(MB::Sound.midi('x').transpose(12)) }
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }).to eq({})
    expect(s.midi_in(nil).sources).to eq([])

    MB::Sound::Session.with_context(session: s) { s.undo }
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }.keys).to eq(['x'])
    expect(s.midi_in(nil).sources.length).to eq(1)
  end

  it 'replaces a source wired as it is with a stream of it (one wire per source)' do
    s = new_session
    s.midi_in('x').input = keyboard([60, 0.1, 0.4])
    dw = MB::Sound::Session::DeviceWires.for(s)
    # (a source as it is needs a port: stand in for the connection)
    allow(MB::Sound::MIDI::Ports).to receive(:find).and_return(Struct.new(:name).new('x:out'))
    allow(dw).to receive(:connect) { |name, port| MB::Sound::Session::DeviceWires::Entry.new(name: name, port: port, how: :jack, stream: nil, text: MB::Sound::Session::DeviceWires.source_text(name)) }
    expect { run(s, ['wire "x"'], 1) }.to output(/wire midi\("x"\): x:out now plays into/).to_stdout
    expect { run(s, ['wire "x"'], 1) }.to output(/already wired/).to_stdout
    expect { run(s, ['wire midi("x").transpose(1)'], 1) }.to output(/it replaces wire midi\("x"\)/).to_stdout
    expect(dw.entries.keys).to eq(['x'])
    expect(dw['x'].how).to eq(:merge)
  end

  it 'wires two merged sources as one stream, and unwires it' do
    s = new_session
    s.midi_in('x').input = keyboard([60, 0.1, 0.4])
    s.midi_in('y').input = keyboard([64, 0.6, 0.9])
    sig = nil
    expect {
      sig = run(s, ['track(:lead, q: 1) { |c| c.number * c.gate }', 'arm :lead', 'wire midi("x").merge(midi("y"))'], 50)
    }.to output(/wire midi\("x"\)\.merge\(midi\("y"\)\): now plays into the keyboard's input/).to_stdout
    expect(sig[6000]).to eq(60)
    expect(sig[31200]).to eq(64)
    expect { run(s, ['unwire midi("x").merge(midi("y"))'], 1) }.to output(/out of the keyboard's input/).to_stdout
    expect(s.midi_in(nil).sources).to eq([])
  end

  it 'refuses a merge holding the keyboard input itself' do
    s = new_session
    s.midi_in('x').input = keyboard([60, 0.1, 0.4])
    expect { run(s, ['wire midi("x").merge(MB::Sound::Session.current.midi_in.stream)'], 1) }.to raise_error(ArgumentError, /keyboard's input itself/)
  end

  it 'keeps a String that names a track meaning the track' do
    s = new_session
    expect {
      run(s, ['track(:lead, q: 1) { |c| c.number * c.gate }', 'wire "lead"'], 1)
    }.to raise_error(ArgumentError, /wire takes a track name and a stream/)
  end

  it "refuses a stream of the keyboard's own input (it would feed itself), naming arm input:" do
    s = new_session
    expect { run(s, ['wire midi.transpose(12)'], 1) }.to raise_error(ArgumentError, /keyboard's input itself.*arm :lead, input: midi\.transpose/)
    expect(s.midi_in(nil).sources).to eq([])
  end

  it 'merges a MIDI file into the keyboard input' do
    s = new_session
    sig = run(s, ['track(:lead, q: 1) { |c| c.number * c.gate }', 'arm :lead', "wire midi_file('spec/test_data/c_major.mid')"], 30)
    expect(sig.max).to be > 0
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }.keys).to eq(['midi_file("spec/test_data/c_major.mid")'])
  end

  it 'replays the merged notes from the take log' do
    s = new_session
    s.midi_in('x').input = keyboard([60, 0.1, 0.4])
    run(s, ['wire midi("x").transpose(12)'], 20)
    expect(notes_on(s)).to eq([72])
  end

  it 'connects nothing while a take replays (the log has the notes), and says nothing' do
    s = new_session
    s.replay_midi!
    expect(MB::Sound::MIDI::Ports).not_to receive(:find)
    expect { run(s, ['wire midi("x")', 'wire midi("y").transpose(3)'], 1) }.not_to output.to_stdout
    expect(MB::Sound::Session::DeviceWires.for(s).entries.values.map(&:how)).to eq([:replay, :replay])
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }.keys).to eq(['x', 'y'])
  end

  it "names a named live input in a track wire's text (wires showed live MIDI Stream)" do
    s = new_session
    s.midi_in('x').input = keyboard([60, 0.1, 0.4])
    run(s, ['track(:lead, q: 1) { |c| c.number * c.gate }', 'wire :lead, midi("x")', 'wire :lead, midi("x").transpose(2)'], 1)
    expect(MB::Sound::Session.with_context(session: s) { MB::Sound.wires }).to eq(lead: 'live midi("x").transpose(2)')
  end

  # (the pty replay: opening live MIDI switched to the :low profile, which
  # replaced the default Session, and the ports pane's Enter again wired
  # anew instead of unwiring)
  it 'keeps the wires when an output switch replaces the default Session' do
    old = MB::Sound::Session.default
    old.midi_in(nil).input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    old.midi_in('x').input = keyboard([60, 0.1, 0.4])
    MB::Sound.wire(MB::Sound.midi('x').transpose(12))
    expect(MB::Sound.wires.keys).to eq(['x'])
    input_stream = old.midi_in(nil).input
    # (since ux-friction-10 a switch changes the output in place, keeping
    # the session and its wires; an output that can't change in place
    # still replaces the session, handing the wires over)
    MB::Sound::Session.use_output(nil, chosen: false)
    expect(MB::Sound::Session.default).to equal(old)
    expect(MB::Sound.wires.keys).to eq(['x'])
    MB::Sound::Session.use_output(MB::Sound::NullOutput.new(channels: 4, sleep: false), chosen: false)
    fresh = MB::Sound::Session.default
    expect(fresh).not_to equal(old)
    expect(MB::Sound.wires.keys).to eq(['x'])
    expect(fresh.midi_in(nil).sources.length).to eq(1)
    MB::Sound.unwire('x')
    expect(MB::Sound.wires).to eq({})
    expect(input_stream).not_to be_nil
  ensure
    MB::Sound::Session.default.close
    MB::Sound.close_midi
  end
end
