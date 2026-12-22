RSpec.describe(MB::Sound::RecordMethods) do
  # 120 BPM at 48kHz: one bar (a whole note, 2 s) is 96000 frames
  let(:ev) { MB::Sound::MIDI::Event }
  let(:sessions) { [] }

  after { sessions.each(&:close) }

  def new_session
    transport = MB::Sound::Sequence::Transport.new(bpm: 120)
    out = MB::Sound::NullOutput.new(channels: 1, sleep: false)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true).tap { |s| sessions << s }
  end

  # Notes played on a stand-in keyboard: [note, on seconds, off seconds].
  def keyboard(*notes)
    events = notes.flat_map { |n, on, off| [ev.parse([0x90, n, 100], time: on.to_r), ev.parse([0x80, n, 64], time: off.to_r)] }
    MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
  end

  # Plays +lines+ (buffer index => console lines) in buffers of +sizes+
  # (cycled; lines run before the buffer that starts at or after frame
  # 800 * index).  Returns the first channel.
  def perform(session, lines, frames, sizes = [800])
    b = MB::Sound::Take.console_binding
    pending = lines.sort.to_h
    out = []
    done = 0
    sizes.cycle do |n|
      break if done >= frames
      pending.keys.select { |i| i * 800 <= done }.each do |i|
        pending.delete(i).each { |code| MB::Sound::Session.with_context(session: session) { b.eval(code) } }
      end
      n = [n, frames - done].min
      out << session.process_buffer(n)[0].dup
      done += n
    end
    SpecBuffers.join(out)
  end

  def setup_lead(session, monitor: false)
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track(:lead, q: 1) { |c| c.number * c.gate }
    end
  end

  RECORDING_SIZES = [[800], [367, 368], [64], [1001, 13]].freeze
  RECORDING_PLAYED = [[60, 2.1r, 2.35r], [64, 2.6r, 2.9r], [67, 3.3r, 4.5r], [72, 3.99r, 4.2r]].freeze

  describe 'rec (MIDI looper)' do
    it 'keeps one channel with channel:, counted from 1 (midi-one-based-1)' do
      s = new_session
      # (the wire's channels 0 and 1: channels 1 and 2 for people)
      events = [[0x90, 60, 100, 2.1r], [0x80, 60, 64, 2.3r], [0x91, 64, 100, 2.5r], [0x81, 64, 64, 2.7r]].map { |a, b, c, t| ev.parse([a, b, c], time: t) }
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      setup_lead(s)
      perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['arm :lead, monitor: false', 'rec 1, channel: 2'] }, 96000 * 2 + 1600)
      expect(s.arrangement.captures[:lead_1].events.map(&:value)).to eq([64])
    end

    it 'records the next bars into an armed track, swapping the loop in on the frame where it closes, at any buffer size' do
      results = RECORDING_SIZES.map { |sizes|
        s = new_session
        s.midi_in.input = keyboard(*RECORDING_PLAYED)
        setup_lead(s)
        data = perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['arm :lead, monitor: false', 'rec 1'] }, 96000 * 4, sizes)
        [data, s.arrangement.captures, s]
      }

      clips = results.map { |_, c, _| c[:lead_1] }
      clips.each { |c| expect(c.events.map { |e| [e.start, e.length, e.value] }).to eq(clips[0].events.map { |e| [e.start, e.length, e.value] }) }

      # Bar 2 is 2..4 s: notes start at exact positions within the loop;
      # the note held past the window ends with it, and the hair-early 72 is
      # the next loop's downbeat (left out)
      expect(clips[0].events.map { |e| [e.start, e.length, e.value] }).to eq([
        [1/20r, 1/8r, 60], [3/10r, 3/20r, 64], [13/20r, 1 - 1/64r - 13/20r, 67], # held past the window: ends where it closes
      ])
      expect(clips[0].looping?).to eq(true)
      expect(clips[0].length).to eq(1r)

      results.each { |d, _, _| expect(d).to eq(results[0][0]) }
      d = results[0][0]
      expect(d[0...192000].abs.max).to eq(0) # nothing on :lead until the loop closes
      expect(d[192000 + 4799]).to eq(0)
      expect(d[192000 + 4800]).to eq(60)      # 1/20 whole note into bar 3

      s = results[0][2]
      kinds = s.journal.changes.select { |e| e.subject == :lead }.map { |e| [e.kind, e.lands.to_s] }
      expect(kinds).to eq([[:arm, '1:1.333'], [:rec, '2:1'], [:bg, '3:1'], [:capture, '3:1']])
      expect(s.arrangement.tracks[:lead].clip).to equal(clips[0])
      expect(clips[0].name).to eq(:lead_1)
    end

    it 'swaps into a track that is already playing, keeping its graph' do
      s = new_session
      s.midi_in.input = keyboard(*RECORDING_PLAYED)
      setup_lead(s)
      first = MB::Sound.seq(MB::Sound::C3).n1.loop
      MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:lead, first) }
      graph = s.instance_variable_get(:@players).values.last.input
      d = perform(s, { 10 => ['rec 1, :lead'] }, 96000 * 4)
      expect(s.instance_variable_get(:@players).values.find { |p| p.name == :lead }.input).to equal(graph)
      expect(d[96000 + 10]).to eq(48)            # still C3 in bar 2 while recording
      expect(d[192000 + 4800]).to eq(60)         # the recorded loop from bar 3
    end

    it 'quantizes and humanizes on request' do
      s = new_session
      s.midi_in.input = keyboard(*RECORDING_PLAYED)
      setup_lead(s)
      perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['arm :lead, monitor: false', 'rec 1, quantize: 16'] }, 96000 * 3)
      expect(s.arrangement.captures[:lead_1].events.map(&:start)).to eq([1/16r, 5/16r, 5/8r])
    end

    it 'keeps the loop when its track was stopped before it closed (e.g. a render ending mid-take)' do
      s = new_session
      s.midi_in.input = keyboard(*RECORDING_PLAYED)
      setup_lead(s)
      d = perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['arm :lead, monitor: false', 'rec 1'], 60 => ['stop :lead'] }, 96000 * 3)
      expect(s.arrangement.captures[:lead_1].events.length).to eq(3)
      expect(d.abs.max).to eq(0) # nothing to swap it into
    end

    it 'can be undone before it lands, and needs an armed or named track with a patch' do
      s = new_session
      s.midi_in.input = keyboard(*RECORDING_PLAYED)
      setup_lead(s)
      d = perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['rec 1, :lead'], 20 => ['undo'] }, 96000 * 3)
      expect(d.abs.max).to eq(0)
      expect(s.arrangement.captures).to be_empty

      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.rec(1) }.to raise_error(ArgumentError, /Arm a track/)
        MB::Sound.track(:pad, 0.constant)
        expect { MB::Sound.rec(1, :pad) }.to raise_error(ArgumentError, /patch/)
        expect { MB::Sound.rec(1, :nope) }.to raise_error(ArgumentError, /No track :nope/)
        expect { MB::Sound.rec(:lead) }.to raise_error(ArgumentError, /length in bars/)
        # Audio has its own command (omnibus6): rec alone or with a path is an error
        expect { MB::Sound.rec }.to raise_error(ArgumentError, /records MIDI.*use rec_audio$/)
        expect { MB::Sound.rec('x.flac') }.to raise_error(ArgumentError, /use rec_audio "x.flac"/)
        expect { MB::Sound.rec_audio(4) }.to raise_error(ArgumentError, /MIDI recording is rec 4/)
        expect(MB::Sound.respond_to?(:stop_rec)).to eq(false) # audio commands all say audio
      end
    end
  end

  describe 'drum kits' do
    # Hits on a stand-in drum pad: [note, seconds, velocity].
    def pads(*hits)
      events = hits.flat_map { |n, on, vel| [ev.parse([0x99, n, vel], time: on.to_r), ev.parse([0x89, n, 0], time: on.to_r + 0.1r)] }
      MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    end

    def peak_db(data)
      20 * Math.log10(data.abs.max)
    end

    it 'monitors and records a tr808 track, the loop playing at the level it was played' do
      s = new_session
      s.midi_in.input = pads([36, 2r, 100], [38, 3r, 60])
      MB::Sound::Session.with_context(session: s) { MB::Sound.track(:beat, q: 1) { |c| MB::Sound.tr808(c) } }
      d = perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['arm :beat', 'rec 2'] }, 96000 * 6)

      clip = s.arrangement.captures[:beat_1]
      expect(clip.performed?).to eq(true)
      # (recorded from bar 2: timeline phases, so it plays in phase from bar 4)
      expect(clip.events.map { |e| [e.start, e.value] }).to eq([[1r, 36], [3/2r, 38]])

      # Bar 2 (frame 96000) on the monitor, the same hits from bar 4 on the
      # loop (and bar 6): the same curve, the same level
      live_kick, loop_kick = [96000, 288000].map { |f| d[f...(f + 48000)] }
      live_snare, loop_snare = [144000, 336000].map { |f| d[f...(f + 48000)] }
      expect(peak_db(live_kick)).to be > -20
      expect(peak_db(loop_kick)).to be_within(0.01).of(peak_db(live_kick))
      # (and as the kit plays those hits outside a track, by the keys' curve:
      # the pads and the track's clip read one knob, which says :source)
      expect(peak_db(MB::Sound.tr808(pads([36, 0r, 100])).sample(48000))).to be_within(0.01).of(peak_db(live_kick))
      rms_db = ->(x) { 10 * Math.log10((x.cast_to(Numo::DFloat) ** 2).mean) }
      expect(rms_db.(loop_snare)).to be_within(0.5).of(rms_db.(live_snare)) # (the snare's noise differs)
      expect(peak_db(d[480000...(480000 + 48000)])).to be_within(0.01).of(peak_db(live_kick))
      expect(d[240000...288000].abs.max).to be < 1e-3 # late in bar 3: nothing played, the loop not yet in
    end

    it 'captures into a tr808 track playing a step clip, building the kit again for the recorded voices' do
      s = new_session
      s.midi_in.input = pads([42, 2r, 100], [42, 2.5r, 100])
      kicks = MB::Sound.seq(36).n4.loop
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:beat, q: 1) { |c| MB::Sound.tr808(c) }
        MB::Sound.scene(:a, beat: kicks)
        MB::Sound.go(:a)
      end
      perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 125 => ['capture :beat, 1'] }, 96000 * 4)
      graph = s.instance_variable_get(:@players).values.find { |p| p.name == :beat && p.current? }.input
      kit = MB::Sound::GraphNode.graph(graph).grep(MB::Sound::Drums::Kit).first
      expect(kit.names).to include(:closed_hat)
      expect(kit.plays_clip?(s.arrangement.captures[:beat_1])).to eq(true)
    end

    it 'gives a short error for a patch that cannot play live input' do
      s = new_session
      s.midi_in.input = pads
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:odd, q: 1) { |c| c.ghost_chords(1) }
        expect { MB::Sound.arm(:odd) }.to output(/can't monitor live MIDI \(NoMethodError: ghost_chords isn't available on live MIDI input.{0,200}\); recording still works\n\z/).to_stderr
        # (fixes-22: `tracks` said only "no monitor")
        expect(MB::Sound.tracks[:odd]).to match(/armed \(monitor failed: NoMethodError: ghost_chords isn't available on live MIDI input[^\n]*\)/)
        expect(s.arrangement.arms[:odd].state).to eq(:silent)

        # a patch that builds clears it
        MB::Sound.track(:odd, q: 1) { |c| c.number * c.gate }
        MB::Sound.arm(:odd)
        expect(MB::Sound.tracks[:odd]).to include('armed')
        expect(MB::Sound.tracks[:odd]).not_to include('monitor failed')
        expect(s.arrangement.arms[:odd].problem).to be_nil
      end
    end
  end

  describe 'align: :launch' do
    it 'records a loop that starts from what was played first, where it closes' do
      s = new_session
      s.midi_in.input = keyboard([60, 2.1r, 2.3r], [64, 4.1r, 4.3r]) # bars 2 and 3
      setup_lead(s)
      d = perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 10 => ['arm :lead, monitor: false', 'rec 2, align: :launch'] }, 96000 * 6)
      clip = s.arrangement.captures[:lead_1]
      expect(clip.align).to eq(:launch)
      expect(clip.events.map { |e| [e.start, e.value] }).to eq([[1/20r, 60], [21/20r, 64]])
      expect(d[288000 + 4800]).to eq(60) # bar 4: the first bar played (in timeline phase it would be 64)
      expect(d[384000 + 4800]).to eq(64)
      expect(d[480000 + 4800]).to eq(60)

      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.rec(1, :lead, align: :bar) }.to raise_error(ArgumentError, /align: is :timeline .* or :launch/)
      end
    end
  end

  describe 'capture' do
    it 'captures into every armed track whose patch builds, then reports the others with their line (ux-1 round 2)' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.1r, 0.3r])
      broken_line = __LINE__ + 4
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.bg(:clock, 0.constant, on: :now) # (the timeline moves)
        MB::Sound.track(:lead, q: 1) { |c| c.number * c.gate }
        MB::Sound.track(:l_bass, q: 1) { |c| c.equal?(MB::Sound::Arrangement::PatchCheck.probe) ? c.number : c.synth { |v| v.nosuch_patch_method } } # (passes the definition check)
        MB::Sound.arm(:lead, monitor: false)
        MB::Sound.arm(:l_bass, monitor: false)
      end
      50.times { s.process_buffer }
      err = nil
      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.capture }.to raise_error(MB::Sound::Arrangement::Recording::CaptureFailed) { |e| err = e }
      end
      expect(err.message).to match(/\Acapture into :l_bass failed: NoMethodError: undefined method 'nosuch_patch_method'.* \(at spec\/lib\/mb\/sound\/recording_spec\.rb:#{broken_line}\) \(:lead captured\)\z/)
      expect(err.entries.map(&:subject)).to eq([:lead])
      150.times { s.process_buffer }
      expect(s.arrangement.captures.keys).to eq([:lead_1])

      # Live: a warning, and the captures that went through come back
      live = MB::Sound.live?
      MB::Sound.live = true
      r = nil
      MB::Sound::Session.with_context(session: s) do
        expect { r = MB::Sound.capture(:lead, :l_bass, length: 1) }.to output(/capture into :l_bass failed.*\(live mode: ignored\)/).to_stderr
      end
      expect(r.subject).to eq(:lead)
    ensure
      MB::Sound.live = live unless live.nil?
    end

    it 'captures the last phrase into the track at its next launch point, playing on in phase' do
      s = new_session
      # A phrase in bars 3 and 4 (4..8 s); the note in bar 1 is more than a bar before it
      s.midi_in.input = keyboard([50, 0.0r, 0.1r], [60, 4.5r, 4.75r], [62, 5.5r, 5.75r], [64, 6.5r, 6.75r], [65, 7.5r, 7.75r])
      setup_lead(s)
      d = perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 400 => ['capture :lead'] }, 96000 * 6)
      clip = s.arrangement.captures[:lead_1]
      expect(clip.length).to eq(2r)
      expect(clip.events.map { |e| [e.start, e.length, e.value] }).to eq([[1/4r, 1/8r, 60], [3/4r, 1/8r, 62], [5/4r, 1/8r, 64], [7/4r, 1/8r, 65]])
      expect(s.journal.changes.find { |e| e.kind == :capture }.lands.to_s).to eq('5:1')
      expect(d[384000 - 1]).to eq(0)
      expect(d[384000 + 24000 - 1]).to eq(0)
      expect(d[384000 + 24000]).to eq(60) # bar 5 plays the loop's first bar, in phase
      expect(d[480000 + 24000]).to eq(64)
    end

    it 'takes a length in bars: the bars before the launch point' do
      s = new_session
      s.midi_in.input = keyboard(*RECORDING_PLAYED)
      setup_lead(s)
      perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 200 => ['capture :lead, 1'] }, 96000 * 4)
      clip = s.arrangement.captures[:lead_1]
      expect(clip.events.map { |e| [e.start, e.value] }).to eq([[1/20r, 60], [3/10r, 64], [13/20r, 67]])
    end

    describe 'controllers (cc:, gen-midi-2)' do
      # The keyboard of RECORDING_PLAYED with a mod wheel: 30 before the
      # captured bar (chased), 64 and 100 inside it, and a bend
      def wheel_keyboard
        notes = RECORDING_PLAYED.flat_map { |n, on, off| [ev.parse([0x90, n, 100], time: on.to_r), ev.parse([0x80, n, 64], time: off.to_r)] }
        moves = [[1.0r, [0xb0, 1, 30]], [2.5r, [0xb0, 1, 64]], [3.5r, [0xb0, 1, 100]], [3.0r, [0xe0, 0, 0x60]]]
        events = (notes + moves.map { |t, b| ev.parse(b, time: t) }).sort_by(&:time)
        MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      end

      it 'keeps the controllers in the captured clip with cc: true, at any buffer size' do
        clips = RECORDING_SIZES.map { |sizes|
          s = new_session
          s.midi_in.input = wheel_keyboard
          setup_lead(s)
          perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 200 => ['capture :lead, 1, cc: true'] }, 96000 * 4, sizes)
          s.arrangement.captures[:lead_1]
        }
        clip = clips.first
        expect(clip.events.map { |e| [e.start, e.value] }).to eq([[1/20r, 60], [3/10r, 64], [13/20r, 67]])
        g = MB::Sound::MIDI::Capture::GRACE
        # (bar 2 is positions 1...2: phase 0 still has the 30 played at 1 s)
        expect(clip.control(1).points.map { |p, v| [p, (v * 127).round] }).to eq([[0r, 30], [1/4r, 64], [3/4r, 100], [1 - g, 30]])
        expect(clip.control(:bend)).not_to be_nil
        clips.each { |c| expect(c.controls).to eq(clip.controls) }

        # Notes only by default
        s = new_session
        s.midi_in.input = wheel_keyboard
        setup_lead(s)
        perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 200 => ['capture :lead, 1'] }, 96000 * 4)
        expect(s.arrangement.captures[:lead_1].controls).to eq([])
        expect(s.arrangement.captures[:lead_1].events).to eq(clip.events)
      end

      it 'splits the controllers off into a clip of their own with cc: :split (the track plays the notes)' do
        s = new_session
        s.midi_in.input = wheel_keyboard
        setup_lead(s)
        perform(s, { 0 => ['bg :clock, 0.constant, on: :now'], 200 => ['capture :lead, 1, cc: :split'] }, 96000 * 4)
        caps = s.arrangement.captures
        expect(caps.keys).to eq(%i[lead_1 lead_1_cc])
        expect(caps[:lead_1].controls).to eq([])
        expect(caps[:lead_1].events.map(&:value)).to eq([60, 64, 67])
        expect(caps[:lead_1_cc].events).to eq([])
        expect(caps[:lead_1_cc].controls.map(&:name)).to eq(%i[cc1 bend])
        expect(caps[:lead_1_cc].name).to eq(:lead_1_cc)
        expect(caps[:lead_1_cc].length).to eq(caps[:lead_1].length)
        # The next capture numbers on from lead_1 (its lanes hold the chased wheel and bend)
        perform(s, { 0 => ['capture :lead, 1, cc: :split'] }, 96000 * 2)
        expect(s.arrangement.captures.keys).to eq(%i[lead_1 lead_1_cc lead_2 lead_2_cc])
        expect(s.arrangement.captures[:lead_2_cc].control(1).points.map { |p, v| [p, (v * 127).round] }).to eq([[0r, 100]])

        MB::Sound::Session.with_context(session: s) do
          expect { MB::Sound.capture(:lead, cc: :splt) }.to raise_error(ArgumentError, /cc: is false.*did you mean :split/)
          expect { MB::Sound.rec(1, :lead, cc: 3) }.to raise_error(ArgumentError, /cc: is false/)
        end
      end
    end

    it 'raises when nothing was played' do
      s = new_session
      s.midi_in.input = keyboard
      setup_lead(s)
      MB::Sound::Session.with_context(session: s) do
        expect { MB::Sound.capture(:lead) }.to raise_error(ArgumentError, /Nothing played/)
      end
    end
  end

  describe 'arm' do
    it "monitors live input through the track's patch, and disarm stops it" do
      s = new_session
      s.midi_in.input = keyboard([60, 0.5r, 0.75r], [62, 2.5r, 2.75r])
      setup_lead(s)
      d = perform(s, { 0 => ['arm :lead'], 40 => ['disarm :lead'] }, 96000 * 2)
      expect(s.players.keys).not_to include(:'lead/live')
      expect(d[24000 - 1]).to eq(0)
      expect(d[24000]).to eq(60)
      expect(d[120000]).to eq(0)
      expect(s.arrangement.armed).to be_empty
      expect(MB::Sound::Session.with_context(session: s) { MB::Sound.tracks[:lead] }).not_to include('armed')
    end

    it 'rebuilds the monitor when an armed track is redefined, so it plays the patch a capture will' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.5r, 0.75r], [62, 2.5r, 2.75r])
      setup_lead(s)
      redefine = 'track(:lead, q: 1) { |c| c.number * c.gate * 2 }'
      d = perform(s, { 0 => ['arm :lead'], 40 => [redefine] }, 96000 * 2)
      expect(d[24000]).to eq(60)
      expect(d[120000]).to eq(124)
      expect(s.players.keys).to eq([:'lead/live'])
    end

    # (arm-monitor-fx-1: the undo put the old patch back on the track but
    # left the monitor on the new one)
    it 'puts the old patch back in the monitor when a redefinition is undone' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.5r, 0.75r], [62, 2.5r, 2.75r], [64, 4.5r, 4.75r])
      setup_lead(s)
      redefine = 'track(:lead, q: 1) { |c| c.number * c.gate * 2 }'
      d = perform(s, { 0 => ['arm :lead'], 40 => [redefine], 180 => ['undo on: :now'] }, 96000 * 3)
      expect([d[24000], d[120000], d[216000]]).to eq([60, 124, 64])
      expect(s.arrangement.copy_problems).to be_empty
    end

    # arm-monitor-fx-1 (the maintainer, 2026-12-13: "modifying an armed
    # track's FX doesn't update the monitor copy the keyboard uses"): the
    # monitor kept the effects it was armed with until a re-arm.  Keys at
    # x.5 s; the playing track's clip plays note 1 for 1/64 of each bar,
    # silent there.
    [false, true].each do |playing|
      it "rebuilds the monitor when an armed track's effects change, and undo and redo put them back (#{playing ? 'playing' : 'stopped'})" do
        s = new_session
        s.midi_in.input = keyboard(*[60, 62, 64, 65, 67, 69].each_with_index.map { |n, i| [n, i * 2 + 0.5r, i * 2 + 0.75r] })
        setup_lead(s)
        lines = {
          0 => ['arm :lead', *('bg :lead, events([0r, 1/64r, 1, 1.0], length: 1r, loop: true)' if playing)],
          60 => ['fx :lead, ->(sig) { sig * 2 }'], # (1 s)
          180 => ['fx :lead, :off'], # (3 s)
          300 => ['fx :lead, [->(sig) { sig * 3 }]'], # (5 s)
          420 => ['undo on: :now'], # (7 s: no effect again)
          540 => ['redo! on: :now'], # (9 s: times 3)
        }
        d = perform(s, lines, 96000 * 6)
        expect([0, 1, 2, 3, 4, 5].map { |i| d[((i * 2 + 0.5r) * 48000).to_i + 400] }).to eq([60, 124, 64, 195, 67, 207])
        expect(s.arrangement.arm_problems).to be_empty
        expect(s.undo_steps.map(&:label).grep(/fx/).length).to eq(3)
      end
    end

    it 'starts no monitor when redefining a track armed without one, or a disarmed track' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.005r, 0.01r])
      setup_lead(s)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:solo, q: 1) { |c| c.number * c.gate }
        MB::Sound.arm(:lead, monitor: false)
        MB::Sound.track(:lead, q: 1) { |c| c.number * c.gate * 2 }
        MB::Sound.track(:solo, q: 1) { |c| c.number * c.gate * 2 }
      end
      s.process_buffer(800)
      expect(s.players.keys).to be_empty
    end

    it 'plays live input through MB::Sound.synth patches (the voices in bin/synths/ take any MIDI source)' do
      s = new_session
      s.midi_in.input = keyboard([60, 0.5r, 0.75r])
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, q: 1) { |c| MB::Sound.synth(c, voices: 1) { |v| v.number * v.gate } }
      end
      d = perform(s, { 0 => ['arm :lead'] }, 48000)
      expect(d[24000 - 1]).to eq(0)
      expect(d[24000]).to eq(60)
    end
  end

  describe 'MIDI inputs' do
    it "rec and capture open the armed tracks' inputs, not the default one" do
      s = new_session
      s.midi_in(:pads).input = keyboard(*RECORDING_PLAYED)
      setup_lead(s)
      opened = []
      allow(MB::Sound).to receive(:attach_live_midi) { |_session, connect = nil, **| opened << connect }
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.arm(:lead, input: :pads, monitor: false)
        MB::Sound.rec(1)
        MB::Sound.rec(1, :lead)
        MB::Sound.rec(1, input: :keys)
      end
      expect(opened).to eq([:pads, :pads, :pads, :keys])
    end
  end

  describe 'arm and disarm in scheduled blocks' do
    it "land at the block's time, not when the scheduler runs it (half a bar early)" do
      s = new_session
      ev = MB::Sound::MIDI::Event
      events = (0...16).flat_map { |i| [ev.parse([0x90, 60, 100], time: i * 0.5r + 0.01r), ev.parse([0x80, 60, 64], time: i * 0.5r + 0.49r)] }
      s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
      setup_lead(s)
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.bg(:clock, 0.constant, on: :now)
        MB::Sound.at_bar(2) { MB::Sound.arm(:lead) }
        MB::Sound.at_bar(3) { MB::Sound.disarm(:lead) }
      end
      d = perform(s, {}, 96000 * 4)
      nz = (d.ne 0).where
      expect(nz[0]).to eq(96000 + 480)     # the first note in bar 2
      expect(nz[-1]).to eq(191519)         # bar 2's last note (3.51..3.99 s) whole; none from bar 3
      kinds = s.journal.changes.select { |e| e.subject.to_s.start_with?('lead') }.map { |e| [e.kind, e.subject, e.lands.to_s] }
      expect(kinds).to eq([[:arm, :lead, '2:1'], [:bg, :'lead/live', '2:1'], [:stop, :'lead/live', '3:1'], [:disarm, :lead, '3:1']])
    end

    it "stops only an armed track's clips, saying its live monitor still plays; players marks monitors" do
      s = new_session
      s.midi_in.input = keyboard
      s.midi_in(:keys).input = keyboard
      setup_lead(s)
      hint = /\Astop :lead: its live monitor :"lead\/live" is still playing \(disarm :lead or stop :"lead\/live"\)\n\z/
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.arm(:lead, input: :keys)
        expect(MB::Sound.players[:'lead/live']).to start_with('lead: live monitor (armed; MIDI input :keys)')
        MB::Sound.disarm(:lead)
        MB::Sound.arm(:lead)
        expect(MB::Sound.players[:'lead/live']).to start_with('lead: live monitor (armed; live MIDI)')

        # Not playing: just the hint
        expect { MB::Sound.stop(:lead) }.to output(hint).to_stderr

        # Playing a clip: the clip stops, the monitor plays on
        MB::Sound.bg(:lead, MB::Sound.seq(MB::Sound::C3).n1.loop, on: :now)
        expect { MB::Sound.stop(:lead, fade: 0) }.to output(hint).to_stderr
        s.process_buffer(800)
        expect(MB::Sound.players.keys).to eq([:'lead/live'])

        # Naming the monitor too: no hint
        expect { MB::Sound.stop(:lead, :'lead/live', fade: 0) }.to output("No background player :lead is playing (nothing is playing)\n").to_stderr
      end
    end
  end

  describe 'monitors and the strip' do
    it "mutes and solos a track's monitor with the track" do
      s = new_session
      s.midi_in.input = keyboard([60, 0.5r, 3.5r])
      setup_lead(s)
      d = perform(s, {
        0 => ['arm :lead', 'bg :other, 0.constant, on: :now'],
        40 => ['mute :lead'],      # frame 32000
        60 => ['unmute :lead'],    # 48000
        80 => ['solo :other'],     # 64000
        100 => ['solo :lead'],     # 80000
        120 => ['unsolo', 'mute :"lead/live"'], # 96000: the monitor's own flag still works
      }, 104000)
      expect(d[31999]).to eq(60)
      expect(d[32000 + 240]).to eq(0) # after the 5 ms declick
      expect(d[48000 + 240]).to eq(60)
      expect(d[64000 + 240]).to eq(0)
      expect(d[80000 + 240]).to eq(60)
      expect(d[96000 + 240]).to eq(0)
      expect(s.muted?(:lead)).to eq(false)
    end
  end

  describe 'console names' do
    names = %i[rec record rec_audio record_audio stop_rec_audio stop_recording_audio arm arm_track disarm disarm_track armed armed_tracks capture capture_midi captures recorded_clips recordings wire connect unwire wires]

    it 'are RecordMethods, not Kernel or Object methods, GraphNode methods, or Pry commands' do
      require 'pry'
      pry_commands = Pry::Commands.keys.map(&:to_s)
      names.each do |n|
        expect(MB::Sound.method(n).owner).to eq(MB::Sound::RecordMethods), "#{n} is defined by #{MB::Sound.method(n).owner}"
        expect(Object.new.respond_to?(n, true)).to eq(false), "#{n} is an Object method"
        expect(pry_commands).not_to include(n.to_s)
        expect(MB::Sound::GraphNode.method_defined?(n)).to eq(false), "#{n} is a GraphNode method"
      end
    end
  end
end
