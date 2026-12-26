require_relative '../../../support/ruby_value_check'

RSpec.describe(MB::Sound::Take) do
  # 120 BPM at 48kHz: one bar (a whole note) is 96000 frames
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:null_output) { MB::Sound::NullOutput.new(channels: 2, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 0.5, output: null_output, transport: transport, channels: 2, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:take) { MB::Sound::Take.new(session: session) }

  after { session.close }

  # The performance: console lines typed after the given number of
  # 800-frame buffers (a few land mid-bar, as typing does).
  def performance(tones:)
    voice = tones ? 'c.tone.saw.lp4(900, resonance: 0.3) * c.amp_env * 0.3' : 'c.number * 0.01'
    pad = tones ? '220.hz.triangle * 0.1' : '0.1.constant'
    {
      0 => [
        'a = seq(C3, E3, G3, B3).n8.loop',
        'b = seq(A2, C3, E3, G3).n8.loop',
        "track(:bass, q: 1) { |c| #{voice} }",
        "track :pad, #{pad}",
        'scene :intro, pad: :on',
        'scene :verse, pad: :on, bass: a',
        'scene :turn, pad: :on, bass: b',
        'go :intro, at: :now',
      ],
      97 => ['go :verse'],
      250 => ['mute :pad'],
      300 => ['unmute :pad, at: :bar'],
      371 => ['bg :spark, 0.05.constant, fade: 1/4r'],
      450 => ['go :turn', 'swap :bass, a, on: 4'], # two queued changes for one track
      470 => ['undo'],                                # cancels the swap (not landed yet)
      530 => ['solo :bass, fade: 1/8r'],
      600 => ['solo'],
      650 => ['stop :spark, fade: 1/2r'],
      700 => ['undo at: :now'],
      760 => ['mutes :breakdown, :pad, :spark', 'mute :breakdown, at: :bar, fade: 1'],
    }
  end

  # Plays the performance live (lines evaluated between buffers, like the
  # console), returning the mix (left channel) and the take.
  def perform(tones:, buffers: 960)
    lines = performance(tones: tones)
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    buffers.times do |i|
      lines.fetch(i, []).each do |code|
        MB::Sound::Session.with_context(session: session) { t.line(code, b) }
      end
      out << session.process_buffer[0].dup
    end
    [SpecBuffers.join(out), t]
  end

  def replay(replay, sizes)
    out = []
    replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: sizes, tail: 0) { |mix| out << mix[0].dup }
    SpecBuffers.join(out)
  end

  it 'writes values as MB::Sound::RubyValue prints them, which the script reads back as the same values (printers-1)' do
    _, t = perform(tones: false, buffers: 400)
    text = t.to_ruby
    expect(text).to match(/^  r\.line \d+(\/\d+)?r, \[/)
    expect(text).to include("  bar_length: 1r,\n")
    expect(text).to include('fade: 1/4r')
    expect(text).not_to match(%r{\d+r/\d})

    # (a take is a trusted script: eval is how it runs)
    script = eval(text.sub(/\.main\(ARGV, __FILE__\)\n\z/, "\n")[/^MB::Sound::Take::Replay\.new.*/m], TOPLEVEL_BINDING) # rubocop:disable Security/Eval
    direct = t.replay
    start = ->(r) { r.instance_variable_get(:@start) }
    start.(direct).each { |k, v| expect(RubyValueCheck.same?(start.(script)[k], v)).to eq(true), "#{k}: #{v.inspect} read back as #{start.(script)[k].inspect}" }
    rows = ->(r) { r.lines.map { |l| l.to_h.merge(code: l.code.chomp) } } # (heredocs end lines)
    expect(rows.(script)).to eq(rows.(direct))
    expect(script.ends).to eql(direct.ends)

    # A debug take (take.save_debug: console output as comments) reads
    # back as the same replay (take-output-1)
    t.add_printed(t.lines.first, "printed by a line, with RUBY and 'quotes'")
    t.add_printed(nil, 'printed between lines =begin')
    debug = t.to_ruby(printed: true)
    expect(debug).to include('  # printed: printed by a line', '  # printed at ')
    script = eval(debug.sub(/\.main\(ARGV, __FILE__\)\n\z/, "\n")[/^MB::Sound::Take::Replay\.new.*/m], TOPLEVEL_BINDING) # rubocop:disable Security/Eval
    start.(direct).each { |k, v| expect(RubyValueCheck.same?(start.(script)[k], v)).to eq(true), "#{k}: #{v.inspect} read back as #{start.(script)[k].inspect}" }
    expect(rows.(script)).to eq(rows.(direct))
    expect(script.ends).to eql(direct.ends)
  end

  it 'records lines with their issue times and where their changes landed' do
    data, t = perform(tones: false, buffers: 120)
    expect(data.abs.max).to be > 0
    go = t.lines.find { |l| l.code == 'go :verse' }
    expect(go.issued.frame).to eq(97 * 800)
    expect(go.lands).to eq([1r, 1r]) # the scene and the bass track, on bar 2
    expect(t.entries.map(&:kind)).to include(:scene, :bg)
    expect(t.inspect).to include('go :verse')
  end

  it 'replays bit for bit at the same and at other buffer sizes', render_budget: { seconds: 120, reason: 'one performance rendered and replayed at several buffer sizes (offline, ~80 s)' } do
    live, t = perform(tones: false)
    expect(live.abs.max).to be > 0.1

    path = tmp_path('take.rb')
    expect { t.save(path) }.to output(/Saved the take to/).to_stdout
    load path
    r = MB::Sound::Take::Replay.last
    expect(r.lines.length).to eq(t.lines.length)

    [[800], [367, 368], [64], [1001, 13]].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      expect(data.length).to be >= live.length
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  # pause-tails-1: the timeline stands still while paused, so lines typed
  # during a pause record their frames into it (held:) and replays run them
  # there; the tails rendered meanwhile replay too
  it 'replays a pause, the lines typed during it, and the resume, bit for bit at other buffer sizes' do
    lines = {
      0 => [
        'track(:bass, q: 1, fx: ->(sig) { sig.delay(0.1, feedback: 0.5) }) { |c| c.number * c.amp_env(0, 0, 1, 0.05) * 0.01 }',
        'track :pad, 0.05.constant',
        'scene :verse, pad: :on, bass: seq(C3, E3, G3, B3).n8.loop',
        'go :verse, at: :now',
      ],
      100 => ['pause'],
      110 => ['mute :bass'], # (audible: it cuts the delay's tail)
      121 => ['unmute :bass'],
      190 => ['start'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    300.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(t.lines.map(&:held)).to eq([nil, nil, nil, nil, nil, 10 * 800, 21 * 800, 90 * 800])
    # the delay rang on into the pause (the bass's notes released at its start)
    expect(live[(100 * 800 + 4800)...(100 * 800 + 8000)].abs.max).to be > 0
    expect(live[(121 * 800 + 2000)...(121 * 800 + 4000)].abs.max).to be > 0 # (unmuted: the tail again)
    expect(t.to_ruby).to include(', held: 8000')

    path = tmp_path('take.rb')
    expect { t.save(path) }.to output(/Saved the take to/).to_stdout
    load path
    r = MB::Sound::Take::Replay.last
    [[800], [367, 368]].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      expect(data.length).to be >= live.length
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it 'replays played MIDI, controller moves, learn, monitors, and recorded and captured clips bit for bit' do
    ev = MB::Sound::MIDI::Event
    played = [[60, 2.1r, 2.35r], [64, 2.6r, 2.9r], [67, 3.3r, 4.5r], [72, 3.99r, 4.2r], [48, 4.25r, 4.5r], [55, 5r, 5.8r]]
    events = played.flat_map { |n, on, off| [ev.parse([0x90, n, 90], time: on), ev.parse([0x80, n, 64], time: off)] }
    events += (0..20).map { |i| ev.parse([0xb0, 74, 6 * i], time: 1 + Rational(i, 40)) } # a sweep after learn
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))

    lines = {
      0 => [
        'track(:lead, q: 1) { |c| c.number * c.gate * 0.01 }',
        'track(:bass, q: 1) { |c| c.number * c.gate * 0.001 }',
        'knob :cut, 0.5, takeover: :jump, smooth: 0',
        'bg :k, knob(:cut) * 0.1, on: :now',
      ],
      10 => ['arm :lead', 'rec 1'],
      30 => ['learn :cut'],
      250 => ['capture :bass, 1, quantize: 16'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    480.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.3
    expect(session.arrangement.captures.keys).to eq([:lead_1, :bass_1])
    expect(session.controls.binding(:cut).address).to eq(MB::Sound::Controls::Address.new(kind: :cc, number: 74, channel: 1)) # (learn: the set's binding, live knobs M2)
    expect(session.journal.changes.map(&:kind)).to include(:learn, :rec, :capture, :cc)
    expect(t.midi[nil].length).to eq(events.length)
    expect(t.to_s).to include("#{events.length} MIDI events")

    path = tmp_path('midi_take.rb')
    expect { t.save(path) }.to output(/Saved the take/).to_stdout
    expect(File.read(path)).to include('r.midi [', '[0, 21/20r, [144, 60, 90]],')
    load path
    saved = MB::Sound::Take::Replay.last

    [[t.replay, [800]], [saved, [800]], *slow_tier([[saved, [367, 368]], [saved, [64]]], keep: 0)].each do |r, sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  # (the wheel stood where the replay can't know: Session::MidiInput#reset_pairs!)
  it 'replays a track that reads a controller moved before the take as it played' do
    ev = MB::Sound::MIDI::Event
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(ev.parse([0xb0, 1, 100], time: 0.2r), ev.parse([0x90, 60, 90], time: 3r), ev.parse([0xb0, 1, 50], time: 3.5r)))
    100.times { session.process_buffer }
    b = MB::Sound::Take.console_binding
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    lines = { 0 => ['$n = MB::Sound::Notes.new(MB::Sound::Session.current.midi_in.stream)'], 50 => ['bg :a, $n.synth(voices: 2, seed: 4) { |v| (v.cc(1) + 0.1) * v.gate * 0.5 }, on: :now', 'bg :k, $n.cc(1) * 0.25, on: :now'] }
    out = 500.times.map { |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      session.process_buffer[0].dup
    }
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.04
    MB::Sound.seed(5)
    data = replay(t.replay, [800])
    # (the replay begins where the first track does)
    a, b = data, live[40_000..]
    n = [a.length, b.length].min
    expect(n).to be > 48_000
    expect((a[0...n] - b[0...n]).abs.max).to be < 1e-6
  end

  # midi-params-1: a knob learned on an NRPN follows its 14-bit values,
  # decoded again in the replay from the logged controllers on the same
  # frames (complete 99, 98, 6, 38 sequences, as a control surface sends
  # them, a few lone MSBs, and a 14-bit pair learned with bits: 14)
  it 'replays a knob learned on an NRPN and one on a 14-bit pair bit for bit' do
    ev = MB::Sound::MIDI::Event
    events = []
    (0..24).each do |i|
      t = 1 + Rational(i, 37)
      v = 300 * i + 7
      events += [[99, 1], [98, 23], [6, v >> 7]].map { |n, b| ev.parse([0xb0, n, b], time: t) }
      events << ev.parse([0xb0, 38, v & 127], time: t) unless i % 7 == 3 # (some lone MSBs)
      w = 9000 + 3 * i
      events += [ev.parse([0xb1, 7, w >> 7], time: t + 1), ev.parse([0xb1, 39, w & 127], time: t + 1)]
    end
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))

    lines = {
      0 => ['knob :cut, 0.5, takeover: :jump, smooth: 0', 'knob :vol, 0.5, takeover: :jump, smooth: 0', 'bg :k, (knob(:cut) + knob(:vol)) * 0.1, on: :now'],
      30 => ['learn :cut'],
      110 => ['learn :vol, bits: 14'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    200.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(session.controls.binding(:cut).address).to eq(MB::Sound::Controls::Address.from({ nrpn: [1, 23] }, channel: 1))
    expect(session.controls.binding(:vol).address).to eq(MB::Sound::Controls::Address.from([7, 39], channel: 2))
    expect(session.knobs[:cut].value).to be_within(1e-12).of(((300 * 24 + 7) >> 7 << 7) / 16383.0) # (the last was a lone MSB: LSB 0)
    expect(session.knobs[:vol].value).to be_within(1e-12).of((9000 + 3 * 24) / 16383.0)
    expect(t.midi[nil].length).to eq(events.length) # (the controllers, not the decoded values)

    path = tmp_path('nrpn_take.rb')
    expect { t.save(path) }.to output(/Saved the take/).to_stdout
    load path
    saved = MB::Sound::Take::Replay.last
    [[t.replay, [800]], [saved, [800]], *slow_tier([[saved, [367, 368]]], keep: 0)].each do |r, sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  # midi-params-2: a stepping encoder (CC 96/97 bursts after an NRPN
  # selection) learned by a knob moves it by every step, and a replay
  # decodes the same steps on the same frames
  it 'replays a knob learned on a stepping encoder bit for bit' do
    ev = MB::Sound::MIDI::Event
    events = (0..40).flat_map { |i|
      t = 1 + Rational(i, 29)
      n = [1, 4, 20, 2, 64][i % 5]
      dir = i % 3 == 2 ? 0x61 : 0x60
      [ev.parse([0xb0, 99, 0], time: t), ev.parse([0xb0, 98, 2], time: t)] + Array.new(n) { ev.parse([0xb0, dir, 1], time: t) }
    }
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    lines = {
      0 => ['knob :enc, 0.5', 'bg :k, knob(:enc) * 0.1, on: :now'],
      30 => ['learn :enc'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    200.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(session.controls.binding(:enc).address).to eq(MB::Sound::Controls::Address.from({ nrpn: 2 }, channel: 1))
    expect(live.abs.max).to be > 0.05

    path = tmp_path('steps_take.rb')
    expect { t.save(path) }.to output(/Saved the take/).to_stdout
    load path
    saved = MB::Sound::Take::Replay.last
    [[t.replay, [800]], [saved, [800]], *slow_tier([[saved, [367, 368]]], keep: 0)].each do |r, sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  # midi-params-1 follow-up: a knob on a plain controller follows its
  # 14-bit pair once the decoder holds the two as one.  A take that starts
  # with the pair already detected replays from an empty classifier, so
  # the take start forgets the classification live too.
  it 'replays a knob following a 14-bit pair detected before the take began bit for bit' do
    ev = MB::Sound::MIDI::Event
    events = (0..60).flat_map { |i|
      t = Rational(1, 10) + Rational(i, 31)
      w = 9000 + 40 * i + (i % 3) # (slow: the MSB is re-sent unchanged, a pair from its 2nd change)
      [ev.parse([0xb0, 7, w >> 7], time: t), ev.parse([0xb0, 39, w & 127], time: t)]
    }
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    b = MB::Sound::Take.console_binding
    40.times { session.process_buffer } # (0.67 s of the pair moving slowly: detected before the take)
    expect(session.midi_in.param_decoder.detected?(0, 7)).to eq(true)

    out = []
    vals = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    lines = { 0 => ['knob :vol, 0.5, cc: 7, takeover: :jump, smooth: 0', 'bg :k, knob(:vol) * 0.1, on: :now'] }
    100.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
      vals << session.knobs[:vol].value
    end
    live = SpecBuffers.join(out)
    expect(session.knobs[:vol].cc).to eq(7)
    expect(session.knobs[:vol].following_pair?).to eq(true)
    expect(vals.last).to be_within(1e-12).of((9000 + 40 * 60) / 16383.0) # (the pair's value, not 7 bits)

    path = tmp_path('pair_take.rb')
    expect { t.save(path) }.to output(/Saved the take/).to_stdout
    load path
    saved = MB::Sound::Take::Replay.last
    [[t.replay, [800]], [saved, [800]], *slow_tier([[saved, [367, 368]]], keep: 0)].each do |r, sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it "keeps ux-1's screen commands out of replays (keys, fg, jobs, debug_dump)" do
    %w[keys fg jobs debug_dump].each { |c| expect(MB::Sound::Take::Foreground.skipped?(c)).to eq(true), c }
  end

  it "records the UI's capture and swap (KEYS Enter, step entry's w) as take lines that replay bit for bit" do
    ev = MB::Sound::MIDI::Event
    played = [[60, 1.1r, 1.35r], [64, 1.6r, 1.9r], [67, 2.3r, 2.8r]]
    events = played.flat_map { |n, on, off| [ev.parse([0x90, n, 90], time: on), ev.parse([0x80, n, 64], time: off)] }
    session.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    before = MB::Sound::Take.active
    MB::Sound::Take.instance_variable_set(:@current, t)
    480.times do |i|
      if i == 0
        ['track(:lead, q: 1) { |c| c.number * c.gate * 0.01 }', 'track(:bass, q: 1) { |c| c.number * c.gate * 0.001 }', 'arm :lead'].each do |code|
          MB::Sound::Session.with_context(session: session) { t.line(code, b) }
        end
      end
      MB::Sound::UI.run_line('capture', session) if i == 200 # from a UI thread's Enter
      MB::Sound::UI.run_line('bg :bass, seq(C3, E3).n8.loop', session) if i == 300 # step entry's w
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.3
    expect(session.arrangement.captures.keys).to eq([:lead_1])
    expect(t.lines.map(&:code)).to include('capture', 'bg :bass, seq(C3, E3).n8.loop')
    expect(t.lines.find { |l| l.code == 'capture' }.lands).not_to be_empty

    MB::Sound.seed(5)
    data = replay(t.replay, [800])
    expect((data[0...live.length] - live).abs.max).to eq(0)
  ensure
    MB::Sound::Take.instance_variable_set(:@current, before)
  end

  # (knobs-fixes-1: his take couldn't tell the surface's turn and COMPARE
  # lines, or the sound pane's l key's learn, from lines he typed)
  it 'marks lines a surface or a screen key ran with # from:, typed lines without, and replays them unchanged' do
    b = MB::Sound::Take.console_binding
    t = MB::Sound::Take.new(session: session)
    before = MB::Sound::Take.active
    MB::Sound::Take.instance_variable_set(:@current, t)
    MB::Sound::Session.with_context(session: session) { t.line('knob :p, 0.5', b) }
    MB::Sound::UI.run_line('turn :p, 0.25', session, from: MB::Sound::Surface::SessionSide::FROM)
    MB::Sound::UI.from_key('ui :sound key l') { MB::Sound::UI.run_line('turn :p, 0.75', session) }
    MB::Sound::UI.run_line('turn :p, 0.5', session) # (no key around it: no from)
    4.times { session.process_buffer }
    text = t.to_ruby
    expect(text).to include("    turn :p, 0.25\n  RUBY\n  # from: surface\n", "    turn :p, 0.75\n  RUBY\n  # from: ui :sound key l\n")
    expect(text.scan('# from:').length).to eq(2)
    expect(t.to_ruby(printed: true).scan('# from:').length).to eq(2)
    expect(t.lines.map(&:from)).to eq([nil, 'surface', 'ui :sound key l', nil])

    # (what a screen's key says: the key its pane binds to the action)
    tiles = MB::Sound::UI::Tiles.allocate
    pane = MB::Sound::UI::Panes::Inspector.new
    tiles.instance_variable_set(:@panes, { pane.name => pane })
    expect(tiles.send(:key_from, pane.name, :learn)).to eq('ui :inspector key m')
  ensure
    MB::Sound::Take.instance_variable_set(:@current, before)
  end

  it 'replays key and mode changes, scale locks, and params (knobs, choices, LFOs) bit for bit' do
    lines = {
      0 => [
        'key :d, :dorian',
        'knob :p, 0.9',
        'knob :style, 0',
        'riff = seq(C4, Db4, D4, Eb4, E4, F4, Gb4, G4, A4, B4, C5).n16.loop',
        'bg :keys, riff.chance(knob(:p)).stream.lock(knob(:style).choose(:mash, :play)).swing(2.bars.lfo.at(0.5..0.6)).synth { |v| v.hz.saw.at(0.2) * v.amp_env }, at: :now',
      ],
      97 => ['mode :lydian, on: :bar'],
      151 => ['turn :p, 0.3, over: 1'],
      240 => ['key :ab', 'turn :style, 1'],
      300 => ['undo'],
      333 => ['mode knob(:style)'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    480.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.01
    expect(t.entries.map(&:kind)).to include(:key, :turn, :restore)
    expect(t.to_ruby).to include('key: ["D", :dorian]').or include('key: ["C", :major]')

    r = t.replay
    [[800], *slow_tier([[367, 368], [64]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it 'replays knob turns, ramps, snapshots, crossfades, and undo bit for bit' do
    lines = {
      0 => [
        'knob :g, 0.5, range: 0.01..1, curve: :exp',
        'knob :lvl, 0.2',
        'a = seq(C3, E3, G3, B3).n8.loop',
        'track(:bass, q: 1) { |c| c.number * 0.01 * knob(:g) }',
        'track :pad, knob(:lvl) * 1',
        'scene :one, pad: :on, bass: a, g: 0.25',
        'scene :two, pad: :on, bass: a, g: [1, over: 1/2r], lvl: 0.4',
        'go :one, at: :now',
        'snap :start',
      ],
      97 => ['turn :g, 0.05, over: 1.beat, curve: :smooth'],
      151 => ['move :lvl, 0.6, in: 1.beat'],
      240 => ['go :two'],
      333 => ['snap :wide', 'recall :start, over: 1/2r'],
      400 => ['undo'],
      470 => ['knob :morph, 0', 'xfade :start, :wide, :morph', 'turn :morph, 1, over: 1, on: :bar'],
      620 => ['turn :lvl, 0.9, at: bar(8, beat: 2)'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    720.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.1
    expect(t.entries.map(&:kind)).to include(:turn, :snap, :restore)

    r = t.replay
    [[800], *slow_tier([[367, 368], [64]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it 'replays clip launches and tweaks (the clip matrix) bit for bit' do
    lines = {
      0 => [
        'a = seq(C3, E3, G3, B3).n8.loop.named(:riff_a)',
        'b = seq(A2, C3, E3, G3).n8.loop',
        'track(:bass, q: 1) { |c| c.number * 0.01 }',
        'scene :one, bass: a',
        'scene :two, bass: b',
        'go :one, at: :now',
      ],
      97 => ['launch :bass, 1'],
      230 => ['tweak :bass, transpose: 5'],
      330 => ['tweak :bass, :reverse, on: :beat'],
      420 => ['launch :bass, :riff_a', 'undo'],
      500 => ['tweak :bass, :double'],
      560 => ['launch :bass, 3, in: 1.beat'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    680.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.1
    expect(session.arrangement.slots(:bass).map(&:name)).to eq([:riff_a, nil, :bass_slot1_v2, :bass_slot1_v3, :bass_slot1_v4])

    r = t.replay
    [[800], *slow_tier([[367, 368]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  # (clip-editor-1: the clip editor's keys run these lines)
  it 'replays note edits (literal clip versions), their undo, and an edited kit bit for bit' do
    lines = {
      0 => [
        'a = seq(C3, E3, G3, B3).n8.loop.named(:riff_a)',
        'k = grid(16, kick: "x...x...").loop',
        'track(:bass, q: 1) { |c| c.number * 0.01 * c.gate }',
        'track(:drums, q: 1) { |k| k[:kick].gate * 0.2 }',
        'scene :one, bass: a, drums: k',
        'go :one, at: :now',
      ],
      97 => ['tweak :bass, move: 1/16r, notes: 1', 'tweak :bass, add: [3/8r, 1/16r, D4]'],
      230 => ['tweak :bass, :delete, notes: 0, on: :now', 'tweak :drums, add: [1/8r, 1/16r, 36], row: :kick'],
      330 => ['tweak :bass, transpose: 12, notes: [0, 2], on: :beat', 'undo'],
      # (clip-editor-2: the editor's lines land now, its undo too)
      371 => ['tweak :bass, velocity: 0.3, notes: 0, on: :now'],
      390 => ['undo on: :now'],
      420 => ['tweak :bass, shift: -1/8r, from: 1/8r', 'tweak :bass, lengthen: 1/16r, notes: 0..1'],
      # (a stopped track's edit sets the clip its next launch plays)
      500 => ['stop :bass, on: :now'],
      510 => ['tweak :bass, transpose: 2, notes: 0, on: :now'],
      530 => ['bg :bass, on: :now'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    560.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.01
    expect(session.arrangement.tracks[:bass].clip.to_ruby).to match(/\A(seq|events)\(/)
    expect(session.arrangement.tweak_history(session.arrangement.tracks[:bass].clip)[1].last).to eq('transpose: 2, notes: 0')
    expect(session.journal.changes.select { |c| c.subject == :bass }.map(&:kind).last(2)).to eq(%i[stop bg]) # (the edit while stopped started nothing)

    r = t.replay
    [[800], *slow_tier([[367, 368]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it 'replays buses, sends, feeds, bus readers, bus mutes and solos, and undo bit for bit' do
    lines = {
      0 => [
        'knob :space, 0.3',
        'bus(:echo) { |sig| sig.delay(0.3, feedback: 0.5) }',
        'bus(:grp) { |sig| sig * 0.8 }',
        'a = seq(C3, E3, G3, B3).n8.loop',
        'track(:keys, q: 1, send: { echo: :space }) { |c| c.number * 0.01 * c.gate }',
        'track(:kick, to: :grp) { |c| c.gate * 0.5 }',
        'bg :pad, 0.2.constant.duck(:kick, amount: -12.db), send: { echo: 0.1 }',
        'scene :one, keys: a, kick: grid(4, "x...").loop',
        'go :one, at: :now',
      ],
      97 => ['feed :keys, :echo, 0.8, over: 1.beat'],
      151 => ['mute :echo'],
      200 => ['unmute :echo, on: :bar'],
      260 => ['solo :keys'],
      330 => ['solo'],
      380 => ['feed :pad, :echo, 0.5, on: :bar'],
      420 => ['undo'],
      470 => ['bus(:echo, on: :bar) { |sig| sig.delay(0.2, feedback: 0.3) }'],
      560 => ['stop :keys, :kick'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    720.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.abs.max).to be > 0.05
    expect(t.entries.map(&:kind)).to include(:bus, :send, :mute, :solo)

    r = t.replay
    [[800], *slow_tier([[367, 368], [64]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it 'replays trigger tracks (sidechain lines), their scenes, launches, stops, and undo bit for bit' do
    lines = {
      0 => [
        'a = grid(16, "x...x...x...x.x.").loop',
        'b = grid(16, "x.......x.......").loop.named(:half)',
        'sidechain :pump, q: 1',
        'sidechain(:hats, q: 1) { |c| c.env(0, 0.05) }',
        'bg :pad, 0.2.constant.duck(:pump, amount: -12.db).duck(:hats, amount: -3.db)',
        'scene :one, pump: a, hats: b',
        'scene :two, pump: b, hats: :off', # (trigger tracks play on through scenes that don't name them: omnibus17, M5)
        'go :one, at: :now',
      ],
      97 => ['go :two'],
      151 => ['bg :pump, a'],
      200 => ['undo'],
      230 => ['turn :"pump/level", 0.4, over: 1.beat'],
      245 => ['undo'],
      250 => ['turn :"pump/level", 0'],
      260 => ['stop :pump'],
      330 => ['sidechain :pump, b, on: :beat, shape: :impulse', 'turn :"pump/level", 1'],
    }
    b = MB::Sound::Take.console_binding
    out = []
    MB::Sound.seed(5)
    t = MB::Sound::Take.new(session: session)
    480.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, b) } }
      out << session.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    expect(live.min).to be < 0.2 * 0.5 * 0.9 # (master gain 0.5) ducked
    expect(live.max).to be_within(1e-6).of(0.1)

    r = t.replay
    [[800], *slow_tier([[367, 368], [64]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  it 'replays tones exactly at the same buffer size and within 1e-6 at others' do
    live, t = perform(tones: true)
    r = t.replay

    MB::Sound.seed(5)
    d = (replay(r, [800])[0...live.length] - live).abs
    expect(d.max).to eq(0)

    MB::Sound.seed(5)
    expect((replay(r, [367, 368])[0...live.length] - live).abs.max).to be < 1e-6
  end

  it 'replays a song form performance (labels, weighted goto, pick, loop!, a re-decided commit, goto a label, seek, skip, undo, a meter change) bit for bit', render_budget: { seconds: 120, reason: 'a song form recorded and replayed (offline, ~75 s)' } do
    lines = {
      0 => [
        'k = grid(16, kick: "x...x...x...x...").fill(snare: grid(16, "....x.x.xxxxxxxx", value: 38)).loop',
        'a = seq(C3, E3, G3, B3).n8.loop',
        'b = seq(A2, C3, E3, G3).n8.loop',
        'track(:bass) { |c| c.notes.number * 0.01 }',
        'track(:drums) { |c| c[:kick].notes.velocity * 0.5 + c[:snare].notes.velocity * 0.25 }',
        'scene :intro, drums: k',
        'scene :verse, drums: k, bass: a',
        'scene :chorus, drums: k, bass: b',
        'scene :bridge, drums: k, bass: b.transpose(5)',
        'scene :roll, bass: a.transpose(12), others: :keep',
        'flow(seed: 9) { fill :small, every: 2; intro 2; label :v; verse 2, fill: :roll; goto c: 1, v: 1; label :c; chorus 2; pick { |p| p.option(1) { }; p.option(1) { bridge 1 } }; goto :v }',
      ],
      290 => ['loop!'],         # verse pass 1, before its commit point (bar 4)
      650 => ['onward'],        # after the second pass's commit point: the next boundary
      # Inside the scheduler's half-bar lookahead before the third verse
      # pass's commit point (bar 8): the commit block already ran live,
      # so this re-decides it (replays run the line first)
      820 => ['goto :chorus'],
      1000 => ['meter 3, 4'],   # from bar 10
      1100 => ['goto :c'],      # a label: the chorus next
      1180 => ['seek :v, on: :bar'], # the timeline back to the verse's last start (bar 3)
      1290 => ['undo'],         # back to bar 12 (a seek too) at the next bar line
      1420 => ['skip in: 1.beat, on: :beat'], # (not an undo step)
    }
    run = lambda {
      bnd = MB::Sound::Take.console_binding
      MB::Sound.seed(5)
      t = MB::Sound::Take.new(session: session)
      out = []
      1500.times do |i|
        lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, bnd) } }
        out << session.process_buffer[0].dup
      end
      [SpecBuffers.join(out), t]
    }
    live, t = run.call
    expect(live.abs.max).to be > 0.1
    history = session.arrangement.playback.history
    # loop! (verse x3), goto :chorus, goto :c (the label: chorus again),
    # seek :v (the verse from bar 3), undo (back into the chorus at bar
    # 12, not a new pass), the pick's bridge, skip
    expect(history).to eq([:intro, :verse, :verse, :verse, :chorus, :chorus, :verse, :bridge])
    timeline = session.journal.changes.select { |e| [:seek, :skip, :restore].include?(e.kind) }.map(&:to_s)
    expect(timeline).to eq(['seek :v landed 12:1', 'restore :timeline landed 4:1', 'skip :form landed 13:1'])
    expect(t.to_ruby).to include("ends_epoch: 2,\n", ", epoch: 1\n")
    expect(session.transport.meters.length).to eq(2)

    r = t.replay
    [[800], *slow_tier([[367, 368]], keep: 0)].each do |sizes|
      MB::Sound.seed(5)
      data = replay(r, sizes)
      diff = (data[0...live.length] - live).abs.max
      expect(diff).to eq(0), "max difference #{diff} at buffer sizes #{sizes}"
    end
  end

  # Plays +lines+ (a Hash from buffer index to console lines) live for
  # +buffers+ buffers of +size+ frames.  Returns the mix (left channel)
  # and the take.
  def perform_lines(lines, buffers:, size: 800, seed: 5)
    bnd = MB::Sound::Take.console_binding
    MB::Sound.seed(seed)
    t = MB::Sound::Take.new(session: session)
    out = []
    buffers.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: session) { t.line(code, bnd) } }
      out << session.process_buffer(size)[0].dup
    end
    [SpecBuffers.join(out), t]
  end

  [
    ['a tempo set by the first line', 'cut: 3500', nil],
    ['a scene knob ramp', 'cut: [3500, from: 350, over: 1]', nil],
    ['section knob values', 'cut: 16000', 'b 2, cut: [3500, over: 1.beat]'],
    ['a track with lead: launched by the first section', 'cut: 3500', nil, 'lead: 1.beat'],
    ['a track with lead: 0.3.attack', 'cut: 3500', nil, 'lead: 0.3.attack'],
  ].each do |label, b_knob, b_section, lead|
    it "replays #{label} bit for bit at the same buffer size and within 1e-4 at others" do
      lines = {
        0 => [
          'bpm 165',
          'knob :cut, 16000, range: 200..16000, curve: :exp',
          "track(:t#{lead ? ", #{lead}" : ''}) { |c| c.synth(voices: 10) { |v| v.hz.unison(3, detune: 0.12) { |p, _i| p.saw } * v.env(0.6, 0.5, 0.8, 1.2, gm: false) * 0.25 }.filter(:lowpass, cutoff: knob(:cut), quality: 0.9) * 0.3 }",
          # (align: :launch: a lead launched now counts the clip from
          # before the first sample)
          'scene :a, t: seq(A2.n2.d, E3.n4).loop(align: :launch), cut: 16000',
          "scene :b, t: seq(A2, C3).n8.loop, #{b_knob}",
          "flow { a 1; #{b_section || 'b 2'} }",
        ],
      }
      live, t = perform_lines(lines, buffers: 200)
      expect(live.abs.max).to be > 0.02

      # Through the saved script (a lead's launch saves [landing, time])
      path = tmp_path('take.rb')
      expect { t.save(path) }.to output(/Saved/).to_stdout
      expect(File.read(path)).to match(/r\.line 0r, \[.*\[0r, -\d+\/\d+r\]/) if lead
      load path
      r = MB::Sound::Take::Replay.last
      [[800], *slow_tier([[367, 368]], keep: 0)].each do |sizes|
        MB::Sound.seed(5)
        data = replay(r, sizes)
        expect(data.length).to be >= live.length
        diff = (data[0...live.length] - live).abs.max
        # (Tones accumulate their phase per buffer; see Take::Replay)
        expect(diff).to be <= (sizes == [800] ? 0 : 1e-4), "max difference #{diff} at buffer sizes #{sizes}"
      end
    end
  end

  # form-knobs-1: a scene's and a section's track hashes (`t: { clip:
  # ..., cut: [3500, over: :section] }`), a turn of several track knobs
  # with over:, and an undo, replayed from the saved script
  it 'replays track hashes in scenes and sections, over: :section, and a track turn bit for bit' do
    lines = {
      0 => [
        'bpm 150',
        'knob :"t/cut", 16000, range: 200..16000, curve: :exp',
        'knob :"t/amp", 0.2, range: 0..1',
        "track(:t) { |c| c.synth(voices: 4) { |v| v.hz.saw * v.env(0.01, 0.2, 0.8, 0.3, gm: false) }.filter(:lowpass, cutoff: knob(:\"t/cut\"), quality: 0.9) * knob(:\"t/amp\") }",
        'scene :a, t: { clip: seq(A2, E3).n8.loop, cut: 800, amp: 0.3 }',
        'scene :b, t: { cut: [6000, over: :section] }',
        'flow { a 1; b 2, t: { amp: [0.6, over: :section] }; a 1 }',
      ],
      150 => ['turn :t, cut: 2000, amp: 0.4, over: 1.beat'],
      180 => ['undo'],
    }
    live, t = perform_lines(lines, buffers: 300)
    expect(live.abs.max).to be > 0.02
    expect(t.entries.count { |e| e.kind == :turn }).to be >= 4

    path = tmp_path('take.rb')
    expect { t.save(path) }.to output(/Saved/).to_stdout
    expect(File.read(path)).to include('t: { cut: [6000, over: :section] }')
    load path
    r = MB::Sound::Take::Replay.last
    MB::Sound.seed(5)
    data = replay(r, [800])
    diff = (data[0...live.length] - live).abs.max
    expect(diff).to eq(0), "max difference #{diff}"
  end

  # (sf2-levels-1: the maintainer's take typed `go :breakdown` while the
  # flow played, which seeks the flow back live; its replay launched the
  # scene instead, never reached the seek's pass, and ran nothing after)
  it 'replays a go typed during a flow as the flow seek it was live' do
    lines = {
      0 => [
        'track(:t) { |c| c.notes.number * 0.01 }',
        'scene :a, t: seq(C3).n4.loop',
        'scene :b, t: seq(E3).n4.loop',
        'scene :c, t: seq(G3).n4.loop',
        'flow { a 2; b 2; c 2 }',
      ],
      530 => ['go :a'], # in c (bar 5): seeks back to a at 6:1
    }
    live, t = nil
    expect { live, t = perform_lines(lines, buffers: 900) }.to output(/go :a: at 6:1 the flow seeks back to its section :a/).to_stdout
    expect(session.journal.changes.count { |e| e.kind == :seek }).to eq(1)
    expect(t.to_ruby).to include("ends_epoch: 1,\n")

    MB::Sound.seed(5)
    data = nil
    expect { data = replay(t.replay, [800]) }.to output(/flow seeks back/).to_stdout
    diff = (data[0...live.length] - live).abs.max
    expect(diff).to eq(0), "max difference #{diff}"
  end

  # The class of the bug above: a command that acts differently when typed
  # at the console tells so through ArrangementMethods.console_line?, which
  # counts a replayed console line as typed, never by a bare context time.
  it 'decides "typed at the console" only through ArrangementMethods.console_line?' do
    root = File.expand_path('../../../../lib', __dir__)
    raw = Dir.glob(File.join(root, '**/*.rb')).flat_map { |f|
      File.readlines(f).each_with_index.filter_map { |l, i| f.delete_prefix("#{root}/") if l =~ /\b(context|ctx)&?\.time\.nil\?/ && l !~ /^\s*#/ }
    }
    expect(raw).to eq(['mb/sound/arrangement_methods.rb'])
  end

  it 'replays a take that ends (players ring out) to where its timeline stops, at any buffer size' do
    # Live in 1000-frame buffers: the timeline stops at the end of the
    # buffer in which the last player ends (bar 2 + 1000 frames), which a
    # replay in other buffer sizes may never reach
    _live, t = perform_lines({ 0 => ['bg :x, 0.1.constant.until(1.bar)'] }, buffers: 120, size: 1000)
    expect(t.replay.ends).to eq(97000r / 96000)
    expect(t.to_ruby).to include("seconds: 2.5,\n")

    [[800], [367, 368], [1000]].each do |sizes|
      frames = 0
      expect {
        frames = t.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: sizes, tail: 0) { |mix| }
      }.not_to output.to_stderr
      expect(frames).to be_between(96000, 98000)
    end
  end

  it 'replays takes saved before replace_declick with hard-cut replacements, and newer ones with the declick crossfade' do
    render = ->(**opts) {
      r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil, ends: 2r, **opts) { |rp|
        rp.line(0r, [0r], 'bg :x, 1.constant, on: :now')
        rp.line(0r, [1r], 'bg :x, 2.constant')
      }
      out = []
      r.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, tail: 0) { |mix| out << mix[0].dup }
      SpecBuffers.join(out)
    }
    old = render.()
    expect(old[95999]).to eq(1)
    expect(old[96000]).to eq(2)
    new = render.(replace_declick: true)
    expect(new[96000]).to eq(1)
    expect(new[96000 + 240]).to eq(2)
    s = MB::Sound::Session.new(realtime: false, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1)
    expect(MB::Sound::Take.new(session: s).send(:start_state)[:replace_declick]).to eq(true)
    s.close
  end

  # (ux-notes-1: the maintainer's second take of 2026-10-31 began with a
  # failed `bg`, then foreground plays the replay skips, then `design` 7.7
  # whole notes in; the replay went quiet at 1:1 with 448 lines left.  A
  # line typed further along means the live timeline moved there.)
  it 'keeps the timeline moving to take lines still to run, as it moved live' do
    r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 6r) { |rp|
      rp.line(0r, [0r], 'bg :x, 0.1.constant.until(1.bar)')
      rp.line(5r, [5r], 'bg :y, 0.1.constant')
    }
    out = []
    frames = 0
    expect {
      frames = r.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, tail: 0) { |mix| out << mix[0].dup }
    }.not_to output.to_stderr
    mix = SpecBuffers.join(out)
    expect(frames).to be >= 6 * 96000
    expect(mix[96000 * 3].abs).to eq(0) # (silent between them)
    expect(mix[96000 * 5 + 48000].abs).to be > 0.01 # (:y plays from 5r, where it was typed)
  end

  it 'keeps the timeline moving while recorded MIDI is still to play, then pauses when idle' do
    # Live, something the take doesn't hold (the keyboard's default patch)
    # kept the timeline moving while notes were played into an idle Set
    r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 3r) { |rp|
      rp.midi [[0, 1r, [0x90, 60, 100]], [0, 2r, [0x80, 60, 64]]]
    }
    played = nil
    allow(MB::Sound::Session).to receive(:new).and_wrap_original { |m, *a, **k|
      m.call(*a, **k).tap { |s| played = -> { s.midi_in.history(0r, 3r).map { |pos, e| [pos, e.note] } } }
    }
    frames = 0
    expect {
      frames = r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0)
    }.not_to output.to_stderr
    expect(played.call).to eq([[1r, 60], [2r, 60]])
    expect(frames).to be_between(192000, 193600)
  end

  # (midi-one-based-1: console lines count MIDI channels from 1; takes
  # saved before it say nothing and typed them counted from 0)
  it 'replays MIDI channels of takes saved before midi_one_based counted from 0, and of newer takes counted from 1' do
    seen = []
    stub_const('MB::Sound::TakeChannelProbe', seen)
    replay = ->(code, **opts) {
      MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1r, **opts) { |rp|
        rp.line(0r, [], code)
      }
    }
    line = 'MB::Sound::TakeChannelProbe << [cc(1, channel: %d).channel, C4.to_midi(channel: %d).channel, seq(C4).n4.stream(channel: %d).source.channel, seq(C4).n4.stream.source.channel]'
    out = -> { MB::Sound::NullOutput.new(channels: 2, sleep: false) }
    # old (no midi_one_based:): channel 0 was the first; defaults stay channel 1
    expect { replay.(format(line, 0, 9, 1)).render(out.(), tail: 0) }.not_to output.to_stderr
    expect(seen).to eq([[1, 9, 1, 0]])
    seen.clear
    expect { replay.(format(line, 1, 10, 2), midi_one_based: true).render(out.(), tail: 0) }.not_to output.to_stderr
    expect(seen).to eq([[1, 9, 1, 0]])
    seen.clear
    expect { replay.(format(line, 0, 1, 1), midi_one_based: true).render(out.(), tail: 0) }.to output(/Take line 1 raised ArgumentError.*channels count from 1/).to_stderr
    expect(seen).to eq([])

    # midi_out came after channels counted from 1: always 1-based
    expect(MB::Sound::MIDI::Channel.zero_based { MB::Sound::MIDI::Destination.check_channel(1) }).to eq(1)
    expect(MB::Sound::MIDI::Channel.zero_based? ).to eq(false)
    expect(MB::Sound::Take.new.send(:start_state)).to include(midi_one_based: true)
  end

  # (ux-friction-3: `seek 0` is the start, as seek 1, since the
  # maintainer asked for it back)
  it 'replays seek 0 as a seek to the start' do
    r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 4r) { |rp|
      rp.line(0r, [0r], 'bg :x, 0.1.constant')
      rp.line(2r, [2r], 'seek 0')
    }
    seeks = nil
    allow(MB::Sound::Session).to receive(:new).and_wrap_original { |m, *a, **k|
      m.call(*a, **k).tap { |s| seeks = -> { s.journal.changes.select { |c| c.kind == :seek }.map(&:to_s) } }
    }
    r.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0)
    expect(seeks.call).to eq(['seek 1 landed 3:1'])
  end

  it 'stops a replay that never reaches its end after its length plus EXTRA_SECONDS, or MAX_SECONDS' do
    stub_const('MB::Sound::Take::Replay::EXTRA_SECONDS', 0.5)
    stub_const('MB::Sound::Take::Replay::MAX_SECONDS', 0.25)
    make = ->(seconds) {
      MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 0.5, fade_in: nil, fade_out: nil, rng: nil, ends: 1000r, seconds: seconds) { |rp|
        # A seek back to the start every half bar: the timeline never gets
        # past bar 1
        rp.line(0r, [0r], 'bg :x, 0.1.constant; every(1/2r) { seek 1 }')
      }
    }

    count = 0
    expect {
      expect(make.(1).render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0) { |_| count += 1 }).to eq(72000)
    }.to output(/Stopped replaying the take after 1.5 seconds without reaching its end.*pass max_seconds:/).to_stderr
    expect(count).to eq(90)

    expect {
      expect(make.(nil).render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0)).to eq(12000)
    }.to output(/after 0.25 seconds/).to_stderr

    expect {
      expect(make.(nil).render(MB::Sound::NullOutput.new(channels: 2, sleep: false), tail: 0, max_seconds: 0.5)).to eq(24000)
    }.to output(/after 0.5 seconds/).to_stderr
  end

  it 'keeps foreground commands out of replays' do
    t = MB::Sound::Take.new(session: session)
    b = MB::Sound::Take.console_binding
    MB::Sound::Session.with_context(session: session) do
      t.line('x = 1', b)
      t.line('players', b)
      t.line('take', b) rescue nil
    end
    expect(t.lines.map(&:skipped)).to eq([false, true, true])
    expect(t.to_ruby).to include('# skipped (foreground): players')
  end

  it 'keeps ui commands out of replays (a replay would open the terminal UI)' do
    t = MB::Sound::Take.new(session: session)
    ['ui :keys', 'ui.keys', 'ui off', 'uix = 1'].each do |code|
      t.begin_line(code)
      t.end_line
    end
    expect(t.lines.map(&:skipped)).to eq([true, true, true, false])
    expect(t.to_ruby).to include('# skipped (foreground): ui :keys').and include('# skipped (foreground): ui.keys')
  end

  it 'leaves out blank lines (Enter on nothing; ux-friction-1)' do
    t = MB::Sound::Take.new(session: session)
    ['x = 1', '', "  \n", 'y = 2'].each do |code|
      t.begin_line(code)
      t.end_line
    end
    expect(t.lines.map(&:code)).to eq(['x = 1', 'y = 2'])
    expect(t.recent_lines.map(&:last)).to eq(['x = 1', 'y = 2'])
  end

  # fixes-25: line ids counted from 1 in every take while the journal is
  # the session's, so a second take on one session (Take.restart in the
  # console) claimed the first take's changes in #entries, and undo steps
  # and hand-tune history rows (which carry Take.current_line_id) could
  # point at either take's line.
  it 'keeps line ids unique across takes on one session, so #entries holds only its own changes' do
    b = MB::Sound::Take.console_binding
    MB::Sound::Session.with_context(session: session) do
      first = MB::Sound::Take.new(session: session)
      first.line('bg :a, 0.1.constant', b)
      first.line('mute :a', b)
      second = MB::Sound::Take.new(session: session)
      second.line('unmute :a', b)
      session.process_buffer(800)

      expect(first.entries.map(&:kind)).to eq([:bg, :mute])
      expect(second.entries.map(&:kind)).to eq([:unmute])
      expect((first.lines + second.lines).map(&:id).uniq.length).to eq(3)
    end
  end

  it "keeps a line open past with_context until end_line, which the spec guard does for an example that forgot (take_line_guard.rb)" do
    t = MB::Sound::Take.new(session: session)
    MB::Sound::Session.with_context(session: session) { t.begin_line("tempo 100\nbpm 90") }
    id = t.lines.first.id
    expect(MB::Sound::Take.current_line_id).to eq(id) # (changes on this thread would be journaled as this line's)
    expect(TakeLineGuard.close_open_line).to eq("line #{id} (\"tempo 100\")")
    expect(MB::Sound::Take.current_line_id).to be_nil
    expect(TakeLineGuard.close_open_line).to be_nil
  end

  it 'saves to the user data directory by default, or a set home' do
    allow(described_class).to receive(:data_dir).and_return(tmp_path('takes'))
    path = nil
    expect { path = take.save }.to output(/Saved the take to .*takes\/take_\d+_\d+\.rb/).to_stdout
    expect(File.executable?(path)).to eq(true)

    take.home = tmp_path('sets')
    expect { path = take.save }.to output(/sets\/take_/).to_stdout
  end

  it 'expands ~ in a given path to the home directory (it used to make a folder named ~)' do
    home = tmp_path('home')
    old = ENV['HOME']
    ENV['HOME'] = home
    path = nil
    expect { path = take.save('~/sets/mine.rb') }.to output(/Saved the take to .*home\/sets\/mine\.rb/).to_stdout
    expect(path).to eq(File.join(home, 'sets', 'mine.rb'))
    expect(File.exist?(path)).to eq(true)
  ensure
    ENV['HOME'] = old
  end

  # (the maintainer saved `tmp/sound design sunday`, 2026-11-02: "should that
  # have auto-added a file extension?")
  it 'adds .rb to a path without an extension and keeps one that has one' do
    path = nil
    expect { path = take.save(tmp_path('sound design sunday')) }.to output(/Saved the take to .*sound design sunday\.rb/).to_stdout
    expect(path).to end_with('/sound design sunday.rb')
    expect(File.read(path)).to eq(take.to_ruby)
    expect { path = take.save(tmp_path('verse.take')) }.to output(/verse\.take/).to_stdout
    expect(path).to end_with('/verse.take')
  end

  it "loads the checkout's bundle in a checkout, the installed gems from an installed gem (release-1)" do
    expect(take.to_ruby).to include("ENV['BUNDLE_GEMFILE'] ||= #{File.join(MB::Sound::Internal::GEM_ROOT, 'Gemfile').inspect}\nrequire 'bundler/setup'\nrequire 'mb-sound'\n")
    allow(MB::Sound::Internal).to receive(:checkout_dir).and_return(nil)
    text = take.to_ruby
    expect(text).not_to include('bundler')
    expect(text).to include("\nrequire 'mb-sound'\n")
  end

  it 'saves to tmp/takes with take.save :tmp, even with a set home' do
    ENV.delete('MB_SOUND_CHECKOUT_TMP') # (the default; spec_helper sets it; EnvRestore puts it back)
    expect(described_class.tmp_dir).to end_with('/tmp/takes')
    allow(described_class).to receive(:tmp_dir).and_return(tmp_path('tmp_takes'))
    take.home = tmp_path('sets')
    path = nil
    expect { path = take.save(:tmp) }.to output(/Saved the take to .*tmp_takes\/take_\d+_\d+\.rb/).to_stdout
    expect(File.read(path)).to eq(take.to_ruby)
    expect { take.save(:temp) }.to raise_error(ArgumentError, /:tmp/)
  end

  # (ux-notes-1: the maintainer typed `take.save :tmp, 'UX friction'`)
  it 'keeps a note in the header and the file name: take.save :tmp, "UX friction" (or note:)' do
    allow(described_class).to receive(:tmp_dir).and_return(tmp_path('tmp_takes'))
    path = nil
    expect { path = take.save(:tmp, 'UX friction') }.to output(/Saved the take \(UX friction\) to .*take_\d+_\d+_ux_friction\.rb/).to_stdout
    text = File.read(path)
    expect(text.lines[1]).to start_with('# Replay of a live mb-sound take')
    expect(text.lines[2]).to eq("# Note: UX friction\n")
    expect(text).to eq(take.to_ruby(note: 'UX friction'))

    other = tmp_path('x.rb')
    expect { take.save(other, note: "two\nlines") }.to output(/Saved the take \(two\) to .*x\.rb/).to_stdout
    expect(File.read(other).lines[2, 2]).to eq(["# Note: two\n", "#       lines\n"])
    expect(described_class.file_words('  A/B: the  Bass!  ')).to eq('_a_b_the_bass')
    expect(described_class.file_words(nil)).to eq('')
    expect { take.save(:temp, 'x') }.to raise_error(ArgumentError, /then a note/)
  end

  it 'autosaves to one file, keeping the newest AUTOSAVE_KEEP, and saves once more when stopped' do
    dir = tmp_path('auto')
    FileUtils.mkdir_p(dir)
    12.times { |i| File.write(File.join(dir, "autosave_old#{i}.rb"), '').then { File.utime(Time.at(1000 + i), Time.at(1000 + i), File.join(dir, "autosave_old#{i}.rb")) } }
    path = take.autosave!(every: 0.02, dir: dir)
    expect(Dir[File.join(dir, 'autosave_*.rb')].length).to eq(described_class::AUTOSAVE_KEEP - 1)
    expect(File.basename(path)).to match(/\Aautosave_\d+_\d+_\d+\.rb\z/)
    # (the first write waits for the versions lookup autosave! starts: at
    # most STATUS_TIMEOUT; versions_spec has the race this closed)
    wait_until!('the first autosave', timeout: MB::Sound::Take::Versions::STATUS_TIMEOUT + 5) { File.exist?(path) }
    expect(File.read(path)).to eq(take.to_ruby)
    File.delete(path)
    take.stop_autosave
    expect(File.read(path)).to eq(take.to_ruby)
    expect(Thread.list.map(&:name)).not_to include('take autosave')
  ensure
    take.stop_autosave(save: false)
  end

  # (dropouts-real-1: an evening's take has 19 000 MIDI rows, and writing
  # them all again every minute stopped the render thread each time)
  it 'writes only what was played since the last save, with the same text as writing it all' do
    log = session.instance_variable_get(:@midi_log)
    played = ->(from, n) { n.times { |i| log << [i.even? ? nil : 'keys', 0, Rational(from + i, 375), [176, 1, i % 128]] } }
    steps = [[0, 0.25], [1024, 0.5]].freeze
    gestures = [[:cut, 0, 3/375r, steps]]
    take.define_singleton_method(:gestures) { gestures }
    fresh = -> { MB::Sound::Take.new(session: session).tap { |t| t.instance_variable_set(:@midi_from, 0); t.instance_variable_set(:@start, take.start); t.define_singleton_method(:gestures) { gestures } }.to_ruby }

    played.(0, 10)
    first = take.to_ruby
    expect(first).to eq(fresh.call)
    expect(first).to include("r.midi [\n    [0, 0r, [176, 1, 0]],", '], input: "keys"', '[:cut, 0, 1/125r, [[0, 0.25], [1024, 0.5]]],')

    played.(10, 2000)
    gestures << [:cut, 0, 5/375r, [[0, 0.5], [512, 0.75]].freeze]
    expect(take.to_ruby).to eq(fresh.call)
    expect(take.to_ruby.scan('[176, 1,').length).to eq(2010)

    count = -> { a = GC.stat(:total_allocated_objects); take.to_ruby; GC.stat(:total_allocated_objects) - a }
    before = count.call
    log.concat(Array.new(10) { [nil, 0, 7r, [176, 1, 0]] })
    expect(count.call).to be < before + 400 # (10 rows, not 2020: about 11 objects a row)
  end

  it 'keeps every row when a save is cut off partway, and starts over for another session' do
    log = session.instance_variable_get(:@midi_log)
    row = ->(i) { [nil, 0, Rational(i, 375), [176, 1, i % 128]] }
    take # (it starts before the first row)
    log.concat(Array.new(50, &row))
    take.to_ruby
    log.concat(Array.new(50) { |i| row.(50 + i) })
    n = 0
    allow(take).to receive(:ruby_value).and_wrap_original { |m, v| raise Interrupt if v.is_a?(Rational) && (n += 1) == 30; m.call(v) }
    expect { take.to_ruby }.to raise_error(Interrupt)
    positions = ->(t) { t.to_ruby.scan(/^    \[0, (\S+)r, \[176/).map { |(p)| Rational(p) } }
    expect(positions.(take)).to eq(Array.new(100) { |i| Rational(i, 375) })

    other = MB::Sound::Session.new(output: null_output, transport: MB::Sound::Sequence::Transport.new, channels: 2, buffer_size: 800, realtime: false)
    other.instance_variable_get(:@midi_log) << row.(7)
    take.instance_variable_set(:@midi_from, 0)
    take.instance_variable_set(:@session, other)
    expect(positions.(take)).to eq([7/375r])
  ensure
    other&.close
  end

  it 'gives the user data directory per platform' do
    ENV.delete('MB_SOUND_CHECKOUT_TMP') # (the default; spec_helper sets it; EnvRestore puts it back)
    expect(described_class.data_dir).to end_with('mb-sound/takes')
  end

  # take-replay-1: a console started with MB_SOUND_CHECKOUT_TMP (an
  # agent's, a console replay's) autosaves and saves its takes there, so
  # it never pushes the user's own autosaves out
  it 'keeps takes under MB_SOUND_CHECKOUT_TMP when it is set' do
    dir = tmp_path('scratch')
    ENV['MB_SOUND_CHECKOUT_TMP'] = dir
    expect(described_class.data_dir).to eq(File.join(dir, 'takes'))
    expect(described_class.tmp_dir).to eq(File.join(dir, 'takes'))
    ENV.delete('MB_SOUND_CHECKOUT_TMP')
    expect(described_class.data_dir).to end_with('mb-sound/takes')
    expect(described_class.tmp_dir).to end_with('/tmp/takes')
  end
end
