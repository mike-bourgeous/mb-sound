# Live MIDI input dressed as a clip: what an armed or wired track's patch
# gets in place of a clip, so the clip transforms a library instrument calls
# on its input must work live too (ux-friction-5: the maintainer's
# `track :piano, L.inst.fm_ep` then `wire :piano, midi(...)` printed "Track
# :piano can't monitor its wire (... humanize isn't a graph method of a
# Session::MidiInput::LiveClip)", since fm_ep humanizes its chords).
RSpec.describe(MB::Sound::Session::MidiInput::LiveClip, :aggregate_failures) do
  let(:ev) { MB::Sound::MIDI::Event }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def new_session
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 2, buffer_size: 800, realtime: false, raise_errors: true).tap { |s| sessions << s }
  end

  # A stand-in keyboard: [note, on seconds, off seconds].
  def keyboard(*notes)
    events = notes.flat_map { |n, on, off| [ev.parse([0x90, n, 100], time: on.to_r), ev.parse([0x80, n, 64], time: off.to_r)] }
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
  end

  # Instrument entries that can't play live input, with the reason (none
  # today; a new one needs its reason here, or a LiveClip method).
  KNOWN_NOT_LIVE = {}.freeze

  it 'builds every library instrument on live input (an armed or wired track monitors it)' do
    s = new_session
    live = described_class.new(s.midi_in(nil))
    failures = MB::Sound::Library.index.entries(kind: :instrument).filter_map do |e|
      next if KNOWN_NOT_LIVE.key?(e.name)
      begin
        s.arrangement.track(:probe, e)
        s.arrangement.tracks[:probe].build(live)
        nil
      rescue => err
        "L.inst.#{e.name}: #{err.class}: #{err.message.lines.first.strip}"
      end
    end
    expect(failures).to eq([])
  end

  it 'humanizes and swings live input as stream transforms, delaying notes only' do
    s = new_session
    live = described_class.new(s.midi_in(nil))
    h = live.humanize(0.01, velocity: 0.1, seed: 4, vary: false)
    expect(h).to be_a(described_class)
    expect(h.stream.source).to be_a(MB::Sound::MIDI::Transform::Humanize)
    expect(live.swing(0.6, 8).stream.source).to be_a(MB::Sound::MIDI::Transform::Swing)

    src = keyboard([60, 0.1, 0.3], [64, 0.5, 0.7])
    stream = src.humanize(MB::Sound::Sequence::Duration.new(0.01r), seed: 4)
    times = []
    reader = stream.reader
    5.times { |i| times.concat(reader.next(0.2).select(&:note_on?).map(&:time)) }
    expect(times.length).to eq(2)
    expect(times[0]).to be_between(0.1, 0.1 + 0.02 + 1e-9) # 0.01 whole notes at 120 bpm: up to 20 ms later
    expect(times[1]).to be_between(0.5, 0.5 + 0.02 + 1e-9)
  end

  it 'monitors a track wired from live MIDI on L.inst.fm_ep (his piano), with no notice' do
    s = new_session
    out = []
    expect {
      MB::Sound::Session.with_context(session: s) do
        b = MB::Sound::Take.console_binding
        b.eval('track :piano, L.inst.fm_ep')
        b.local_variable_set(:keys, keyboard([60, 0.1, 0.6], [67, 0.2, 0.6]))
        b.eval('wire :piano, keys')
      end
      60.times { out << s.process_buffer(800)[0].dup }
    }.not_to output(/can't monitor/).to_stderr
    sig = SpecBuffers.join(out)
    expect(sig[4800...48000].abs.max).to be > 0.01
  end
end
