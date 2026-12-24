# Live MIDI input dressed as a clip: what an armed or wired track's patch
# gets in place of a clip.  ux-friction-5: the maintainer's `track :piano,
# L.inst.fm_ep` then `wire :piano, midi(...)` printed "Track :piano can't
# monitor its wire (... humanize isn't a graph method of a
# Session::MidiInput::LiveClip)" and stayed silent, since fm_ep humanized
# its input.  His rule: "no library _instrument_ should use a
# future-looking stream processor like .humanize without a very good
# reason, and that belongs either on a generator itself or on a
# library-saved stream effect rack".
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

  # Stream processors that move notes in time and need to see notes ahead
  # (on a clip they move notes earlier too; live they can only delay, which
  # adds latency to everything played): they belong on the generator or
  # clip that makes the notes, or a saved stream effect rack, never on an
  # instrument's input.
  LOOK_AHEAD = %i[humanize swing groove quantize strum shift legato].freeze

  # Instrument entries allowed a look-ahead processor on their input, each
  # with its very good reason (none).
  ALLOWED_LOOK_AHEAD = {}.freeze

  # Instrument entries that can't play live input, with the reason (none).
  KNOWN_NOT_LIVE = {}.freeze

  let(:instruments) { MB::Sound::Library.index.entries(kind: :instrument) }

  # Builds each of +entries+ on live input and plays a chord through it;
  # returns what failed.  (Two halves: building 92 instruments takes ~6 s.)
  def live_failures(entries)
    s = new_session
    entries.filter_map do |e|
      next if KNOWN_NOT_LIVE.key?(e.name)
      input = s.midi_in(:"probe_#{e.name}")
      # (kick, rimshot, snare, C4, and a conga: kits play some of these)
      input.input = keyboard([36, 0.01, 0.2], [37, 0.01, 0.2], [38, 0.01, 0.2], [60, 0.01, 0.2], [64, 0.01, 0.2])
      begin
        s.arrangement.track(:probe, e)
        graph = s.arrangement.tracks[:probe].build(described_class.new(input))
        s.add(graph, name: :probe_player, on: :now, fade: 0)
        peak = Array.new(5) { s.process_buffer(800).map { |c| c.abs.max }.max }.max
        s.remove(:probe_player, fade: 0)
        "L.inst.#{e.name}: silent on live input" unless peak > 1e-4
      rescue => err
        "L.inst.#{e.name}: #{err.class}: #{err.message.lines.first.strip}"
      end
    end
  end

  4.times do |part|
    it "builds and plays every library instrument on live input (an armed or wired track monitors it; part #{part + 1} of 4)" do
      expect(live_failures(instruments.select.with_index { |_, i| i % 4 == part })).to eq([])
    end
  end

  # sf2-friction-1: `arm :smear` on N109 printed "Track :smear can't
  # monitor live MIDI (... sampler isn't a graph method of a
  # Session::MidiInput::LiveClip)": its patch calls `c.sampler(sample)`,
  # and demo sets' track patches weren't covered by the guard above.
  it 'builds and plays every demo set\'s track patches on live input (arm works on each)' do
    failures = []
    sounding = []
    MB::Sound::DemoMethods::DEMOS.each_key do |name|
      s = new_session
      MB::Sound::GraphIO.load(MB::Sound::DemoMethods.demo_file(name), session: s)
      s.arrangement.tracks.each do |tn, tr|
        input = s.midi_in(:"probe_#{tn}")
        input.input = keyboard([36, 0.01, 0.2], [38, 0.01, 0.2], [60, 0.01, 0.2], [64, 0.01, 0.2])
        begin
          graph = tr.build(described_class.new(input))
          s.add(graph, name: :probe_player, on: :now, fade: 0)
          peak = Array.new(5) { s.process_buffer(800).map { |c| c.abs.max }.max }.max
          s.remove(:probe_player, fade: 0)
          sounding << :"#{name}/#{tn}" if peak > 1e-4
        rescue => err
          failures << "#{name} :#{tn}: #{err.class}: #{err.message.lines.first.strip}"
        end
      end
    end
    expect(failures).to eq([])
    expect(sounding).to include(:"n109/smear", :"n109/vox", :"n109/answer")
  end

  it 'finds no look-ahead stream processor on an instrument document input (it belongs on the generator or clip, or a saved stream effect rack)' do
    found = instruments.filter_map { |e|
      path = e.location.to_s
      next unless path.end_with?('.rb') && File.file?(path) && !ALLOWED_LOOK_AHEAD.key?(e.name)
      text = File.read(path)
      names = text.scan(/^inputs\s+(.*)$/).join(' ').scan(/(\w+):\s*:notes/).flatten
      names.filter_map { |n|
        m = text.match(/\b#{Regexp.escape(n)}\s*\.\s*(#{LOOK_AHEAD.join('|')})\b/)
        if m
          "L.inst.#{e.name} (#{File.basename(path)}) calls #{n}.#{m[1]} on its input: an instrument plays the notes it is given; " \
            'feel that moves notes in time belongs on the generator or clip, or a saved stream effect rack ' \
            '(or list the entry in ALLOWED_LOOK_AHEAD with its very good reason)'
        end
      }
    }.flatten
    expect(found).to eq([])
  end

  # (fixes-24, the maintainer, 2026-12-06: "8, like streams"; it was 2, so
  # a chord played on an armed track stole its own notes)
  it 'gives synth as many voices by default as a stream\'s synth, so a five-note chord keeps every note' do
    s = new_session
    input = s.midi_in(:chord)
    live = described_class.new(input)
    voice = proc { |v| v.hz.sine * v.gate }
    expect(live.synth(&voice).voices).to eq(input.stream.synth(&voice).voices)
    expect(live.synth(&voice).voices).to eq(8)
    expect(live.synth(voices: 3, &voice).voices).to eq(3)

    # Five keys held together all sound: each note's sine is in the mix
    chord = [48, 52, 55, 59, 62]
    input.input = keyboard(*chord.map { |n| [n, 0.01, 0.5] })
    s.add(live.synth(&voice), name: :chord_player, on: :now, fade: 0)
    out = SpecBuffers.join(Array.new(12) { s.process_buffer(800)[0].dup })[4800..].dup
    spectrum = MB::Sound.real_fft(out).abs
    levels = chord.map { |n|
      bin = (440.0 * 2**((n - 69) / 12.0) * out.length / 48000.0).round
      spectrum[(bin - 2)..(bin + 2)].max
    }
    expect(levels.min).to be > spectrum.max * 0.3
  end

  it 'refuses a look-ahead clip method on live input' do
    live = described_class.new(new_session.midi_in(nil))
    expect { live.humanize(0.01) }.to raise_error(NoMethodError, /isn't available on live MIDI input/)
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
