RSpec.describe(MB::Sound::Session) do
  # 120 BPM at 48kHz: a whole note (one bar) is 2 seconds = 96000 frames, a
  # quarter note is 24000 frames, a sixteenth is 6000 frames.
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:output) { MB::Sound::NullOutput.new(channels: 2, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false, raise_errors: true) }

  # Renders +frames+ frames (in 800-frame buffers) and returns channel 0.
  def run(frames)
    bufs = []
    (frames / 800).times { bufs << session.process_buffer[0].dup }
    SpecBuffers.join(bufs)
  end

  def nonzero(data)
    data.to_a.each_index.select { |i| data[i] != 0 }
  end

  describe '#process_buffer' do
    # dropouts-2: only the realtime render thread reuses its mix; callers
    # of #process_buffer keep what it returns (a 0-frame buffer's empty
    # mix is render_window_spec's "preroll: false" case)
    it 'returns new buffers to its callers' do
      session.add(220.hz.saw.at(0.1), name: :a)
      a = session.process_buffer
      b = session.process_buffer
      expect(a[0]).not_to equal(b[0])
      expect(a[0].to_a).not_to eq(b[0].to_a)
    ensure
      session.close
    end
  end

  describe '#sample_rate' do
    it "is the output's rate" do
      expect(session.sample_rate).to eq(48000)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sample_rate: 44100, sleep: false), transport: transport, realtime: false)
      expect(s.sample_rate).to eq(44100)
    ensure
      s&.close
    end
  end

  describe '#add' do
    it 'describes a player limited with #until (or rung down) by the graph it limits' do
      session.add(220.hz.saw.lp4(800).until(2.bars), name: :pad)
      session.add(220.hz.saw.ringdown.until(1.5), name: :saw)
      expect(session.players[:pad]).to match(%r{\Alp4/id=\d+ until 2 bars -- lp4\(800})
      expect(session.players[:saw]).to match(%r{\ATone/id=\d+ ringdown until 1.5s -- saw})
    end

    it "sets graphs at another rate to the session's rate" do
      tone = 1000.hz.saw.at_rate(44100)
      session.add(tone)
      expect(tone.sample_rate).to eq(48000)

      # A 1 kHz ramp at 48 kHz repeats every 48 samples
      data = run(4800)
      expect(data[100]).to be_within(1e-4).of(data[148])
    end

    # Full cycles in +data+, counted with hysteresis so that resampler noise
    # in silence doesn't count
    def cycles(data)
      state = 0
      data.to_a.count { |v|
        if v > 0.1 && state != 1
          state = 1
          true
        elsif v < -0.1
          state = -1
          false
        end
      }
    end

    let(:sine_file) { 'sounds/sine/sine_100_1s_mono.flac' }

    it 'resamples nodes that cannot change their rate' do
      session.add(MB::Sound.file_input(sine_file, resample: 44100))

      # The same cycles over the same time as the file read at 48 kHz
      data = run(49600)
      expected = MB::Sound.read(sine_file)[0]
      expect(cycles(data)).to be_within(1).of(cycles(expected))
      expect((0...data.length).select { |i| data[i].abs > 0.1 }.last).to be_within(100).of(
        (0...expected.length).select { |i| expected[i].abs > 0.1 }.last
      )
    end

    it 'opens files at the session rate' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sample_rate: 44100, sleep: false), transport: transport, realtime: false, master_gain: 1)
      s.add(sine_file)
      data = SpecBuffers.join(Array.new(56) { s.process_buffer[0].dup })
      expect(data[0...44100]).to eq(MB::Sound.read(sine_file, sample_rate: 44100)[0])
    ensure
      s&.close
    end

    it 'starts the first graph right away' do
      session.add(1.constant)
      expect(run(800)[0]).to eq(1)
    end

    it 'starts later graphs on the next bar by default' do
      session.add(0.constant)
      run(4000)
      session.add(1.constant)
      data = run(96000)
      expect(nonzero(data).first).to eq(96000 - 4000)
    end

    it 'supports other launch points' do
      { now: 0, beat: 24000 - 4000, 1.n16 => 6000 - 4000, 2 => 192000 - 4000 }.each do |on, expected|
        t = MB::Sound::Sequence::Transport.new(bpm: 120)
        s = MB::Sound::Session.new(master_gain: 1, output: output, transport: t, buffer_size: 800, realtime: false, raise_errors: true)
        s.add(0.constant)
        5.times { s.process_buffer }
        s.add(10.constant, on: on)
        data = SpecBuffers.join(Array.new(250) { s.process_buffer[0].dup })
        expect(nonzero(data).first).to eq(expected), "launch point #{on.inspect}"
      end
    end

    it 'launches :clip graphs when all of their looping clips line up' do
      session.add(0.constant)
      run(4000)
      clip = MB::Sound.grid(16, 'x.x') # 3/16 whole notes
      session.add(clip.loop.trigger + clip.loop.transpose(2).trigger * 0, at: :clip)
      data = run(40000)
      expect(nonzero(data).first).to eq(18000 - 4000)
    end

    it 'accepts Durations for launch points and fades' do
      session.add(0.constant)
      run(4000)
      session.add(1.constant, on: 1.beat, fade: 1.n16)
      data = run(24000)
      expect(nonzero(data).first).to eq(24000 - 4000 + 1) # the fade starts from 0
      expect(data[24000 - 4000 + 3000]).to be_within(0.001).of(0.5) # halfway through a sixteenth-note fade
    end

    it 'starts every TimelineNode in a graph on the session transport' do
      node_class = Class.new do
        include MB::Sound::GraphNode
        include MB::Sound::Sequence::TimelineNode
        attr_reader :starts
        def sample_rate = 48000
        def sources = {}
        def sample(count) = Numo::SFloat.ones(count)
        def timeline_start(time, origin) = (@starts ||= []) << [time, origin]
      end
      node = node_class.new

      session.add(0.constant)
      run(4000)
      session.add(node * 1, at: :beat)
      run(24000)
      expect(node.starts).to eq([[1/4r, 1/4r]])
      expect(node.transport).to equal(transport)

      transport.seek(2)
      run(800)
      expect(node.starts.last).to eq([2r, 1/4r])
    end

    it 'rejects unknown launch points' do
      session.add(0.constant)
      expect { session.add(1.constant, at: :later) }.to raise_error(ArgumentError, /Unknown launch point/)
    end

    it 'keeps graphs that share a looping clip in sync whenever they start' do
      clip = MB::Sound.grid(16, 'x...x...x.x.x...').loop
      session.add(clip.trigger)
      run(40000)
      session.add(clip.trigger * 2)
      data = run(96000 * 2)

      hits = nonzero(data)
      joined = 96000 - 40000
      expect(hits.select { |i| i >= joined }.map { |i| data[i] }.uniq).to eq([2.25])
      expect(hits.select { |i| i < joined }.map { |i| data[i] }.uniq).to eq([0.75])
    end

    it 'plays one-shot clips from their start when launched' do
      session.add(0.constant)
      run(4000)
      session.add(MB::Sound.grid(16, '.x').trigger)
      expect(nonzero(run(100000))).to eq([96000 - 4000 + 6000])
    end

    it 'starts held note numbers at the note playing at the launch phase' do
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n2.loop
      session.add(0.constant)
      run(48000 + 800) # into the E3 half of the bar
      session.add(clip.number, at: :now)
      expect(run(800)[0]).to eq(52)
    end

    it 'reuses the lowest free number' do
      expect(session.add(0.constant)).to eq(1)
      expect(session.add(0.constant)).to eq(2)
      session.remove(1)
      expect(session.add(0.constant)).to eq(1)
    end

    it 'replaces a named graph with a 5 ms crossfade from the exact new start time' do
      session.add(1.constant, name: :pad)
      run(4000)
      expect(session.add(2.constant, name: :pad)).to eq(:pad)
      data = run(96000)
      switch = 96000 - 4000
      expect(data[switch - 1]).to eq(1)
      expect(data[switch]).to eq(1)
      expect(data[switch + 120]).to be_within(1e-6).of(1.5)
      expect(data[switch + 240]).to eq(2)
      expect(session.players.keys).to eq([:pad])
    end

    it 'replaces a named graph exactly at the new start time with fade: 0' do
      session.add(1.constant, name: :pad)
      run(4000)
      session.add(2.constant, name: :pad, fade: 0)
      data = run(96000)
      switch = 96000 - 4000
      expect(data[switch - 1]).to eq(1)
      expect(data[switch]).to eq(2)
    end
  end

  describe 'fading' do
    it 'fades in' do
      session.add(1.constant, fade: 1/20r)
      data = run(9600)
      expect(data[0]).to eq(0)
      expect(data[2400]).to be_within(0.01).of(0.5)
      expect(data[4800..].to_a.uniq).to eq([1])
    end

    it 'fades out and then removes the player' do
      session.add(1.constant, name: :drone)
      run(800)
      session.remove(:drone, fade: 1/20r)
      data = run(9600)
      expect(data[0]).to be_within(0.001).of(1)
      expect(data[2400]).to be_within(0.01).of(0.5)
      expect(data[4800..].to_a.uniq).to eq([0])
      expect(session).to be_idle
    end

    # fuzz-fixes-1 (the Session fuzzer's find): a fade-out landing inside
    # a buffer while a fade-in was still running replaced the fade-in's
    # ramp for the whole buffer, so the frames before the stop got the
    # fade-out's start level, differing by buffer size
    it 'keeps a fade-in running up to a fade-out that lands inside a buffer, at any buffer size' do
      data = [800, 128, 367].map { |size|
        s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), buffer_size: size, realtime: false, raise_errors: true)
        s.add(1.constant, name: :drone, fade: 1/20r) # 4800 frames
        s.remove(:drone, fade: 1/20r, time: 3000/96000r) # (frame 3000, inside 800's buffer 2400...3200)
        bufs = []
        bufs << s.process_buffer[0].dup while bufs.sum(&:length) < 9600
        s.close
        SpecBuffers.join(bufs)[0...9600]
      }
      expect(data[0][2900]).to be_within(1e-6).of(2900 / 4800.0)
      expect(data[0][3000]).to be_within(1e-6).of(0.625)
      expect(data[0][4500]).to be_within(1e-6).of(0.3125) # (fading out at a full fade's speed: 3000 frames from 0.625)
      expect(data[1]).to eq(data[0])
      expect(data[2]).to eq(data[0])
    end

    it 'crossfades when replacing with a fade' do
      session.add(1.constant, name: :pad)
      run(4000)
      session.add(3.constant, name: :pad, fade: 1/20r)
      data = run(96000 + 9600)
      switch = 96000 - 4000
      expect(data[switch - 1]).to eq(1)
      expect(data[switch + 2400]).to be_within(0.2).of(2)
      expect(data[switch + 6000]).to eq(3)
      expect(session.players.keys).to eq([:pad])
    end

    it 'shows fading players' do
      session.add(1.constant, name: :drone)
      run(800)
      session.remove(fade: 1/2r)
      expect(session.players[:drone]).to end_with('(fading out)')
    end

    it 'treats 0 and false as no fade and rejects invalid fades' do
      session.add(1.constant, fade: 0)
      expect(session.process_buffer[0][0]).to eq(1)
      session.remove(fade: false)
      expect(session).to be_idle
      expect { session.add(1.constant, fade: -1) }.to raise_error(ArgumentError, /Fade/)
    end

    it 'follows the tempo' do
      transport.bpm = 240
      session.add(1.constant, fade: 1/20r) # 0.05 seconds at 240 BPM
      data = run(4800)
      expect(data[1200]).to be_within(0.01).of(0.5)
      expect(data[2400..].to_a.uniq).to eq([1])
    end

    context 'with default fades' do
      let(:session) { MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false, raise_errors: true, fade_in: 1/20r, fade_out: 1/10r) }

      it 'fades new graphs in and removed graphs out' do
        session.add(1.constant, name: :a)
        data = run(9600)
        expect(data[0]).to eq(0)
        expect(data[2400]).to be_within(0.01).of(0.5)

        session.remove(:a)
        expect(session.players[:a]).to end_with('(fading out)')
        data = run(9600)
        expect(data[4800]).to be_within(0.01).of(0.5)
        expect(session).to be_idle
      end

      it 'crossfades replacements over the declick time unless a fade is given' do
        session.add(1.constant, name: :pad)
        run(4000)
        session.add(2.constant, name: :pad)
        data = run(96000)
        expect(data[96000 - 4000 - 1]).to eq(1)
        expect(data[96000 - 4000 + 240]).to eq(2)
        expect(data[(96000 - 4000)...(96000 - 4000 + 240)].to_a).to all(be_between(1, 2))
      end

      it 'can be changed or turned off' do
        session.fade_in = 0
        session.fade_out = nil
        session.add(1.constant)
        expect(session.process_buffer[0][0]).to eq(1)
        session.remove
        expect(session).to be_idle
      end
    end

    it 'uses a half bar fade in and a four bar fade out for the default session' do
      expect(MB::Sound::Session::DEFAULT_FADE_IN).to eq(1/2r)
      expect(MB::Sound::Session::DEFAULT_FADE_OUT).to eq(4)
    end
  end

  describe '#remove and #remove_last' do
    it 'removes named, numbered, last, and all players' do
      session.add(0.constant)
      session.add(0.constant, name: :b)
      session.add(0.constant)

      expect(session.remove_last).to eq(2)
      expect(session.remove(:b)).to eq([:b])
      expect(session.remove(:nope)).to eq([])
      expect(session.remove).to eq([1])
      expect(session.remove_last).to be_nil
    end
  end

  describe 'timeline' do
    it 'advances only while something is playing' do
      run(800)
      expect(transport.position).to eq(0)
      session.add(1.constant)
      run(9600)
      expect(transport.position).to eq(9600r / 96000)
      session.remove
      run(9600)
      expect(transport.position).to eq(9600r / 96000)
    end

    it 'keeps moving while idle with advance_idle (offline sessions only)' do
      expect(session.advance_idle?).to eq(false)
      session.advance_idle = true
      run(9600)
      expect(transport.position).to eq(9600r / 96000)
      expect(session.transport_record[:playing]).to eq(true)
      session.advance_idle = false
      run(800)
      expect(transport.position).to eq(9600r / 96000)

      live = MB::Sound::Session.new(output: output, transport: transport, realtime: true)
      expect { live.advance_idle = true }.to raise_error(ArgumentError, /offline/)
    ensure
      live&.close
    end

    it 'tells whether something scheduled is still to come' do
      expect(session.schedule_waiting?).to eq(false)
      h = session.schedule(1) { }
      expect(session.schedule_waiting?).to eq(true)
      expect(session.schedule_waiting?(before: 1)).to eq(false)
      h.cancel
      expect(session.schedule_waiting?).to eq(false)

      session.schedule(1, period: 1) { }
      expect(session.schedule_waiting?).to eq(true)
      expect(session.schedule_waiting?(repeating: false)).to eq(false)
    end

    it 'moves playing clips when the timeline is seeked' do
      clip = MB::Sound.grid(4, 'x...').loop  # one hit per bar
      session.add(clip.trigger)
      run(48000)
      transport.seek(1 - 800r / 96000) # 800 frames before the next bar
      data = run(1600)
      expect(nonzero(data)).to eq([800])
    end

    context 'with launch-aligned loops' do
      # A 3-beat loop of one hit, which a timeline loop would play a beat
      # into its cycle when launched on bar 2
      let(:ball) { MB::Sound.grid(4, 'x..').vel(1) }

      # Starts the session, then launches +graphs+ (name => graph) on the
      # next bar (frame 96000), returning the frames from 0.
      def launch(graphs, frames)
        session.add(0.constant)
        first = run(800)
        graphs.each { |name, g| session.add(g, name: name, at: :bar) }
        first.concatenate(run(frames - 800))
      end

      it 'starts them at their beginning when launched, staying in that phase' do
        data = launch({ ball: ball.loop(align: :launch).trigger, timeline: ball.loop.trigger * 2 }, 96000 * 4)
        # The timeline loop hits every 72000 frames from 0
        expect(nonzero(data).map { |i| [i, data[i]] }).to eq([
          [96000, 1], [144000, 2], [168000, 1], [216000, 2], [240000, 1], [288000, 2], [312000, 1], [360000, 2],
        ])
      end

      it 'keeps their anchor through seeks and rewinds, like a timeline loop rotated by the launch time' do
        launch({ ball: ball.loop(align: :launch).trigger, rotated: ball.rotate(1.bar).loop.trigger * 2 }, 96000 + 40000)

        [1/4r, 7.3, 2r].each do |pos|
          transport.seek(pos) # a rewind before the launch, then later
          data = run(96000 * 2)
          expect(nonzero(data).map { |i| data[i] }.uniq).to eq([3]), "seek to #{pos}"
          expect(nonzero(data).length).to be >= 2
        end
      end

      it 'counts them from the bar line when the launch falls between samples' do
        transport.bpm = 112 # a bar is 102857 1/7 frames
        bar = 96000 * 120 / 112r
        session.add(0.constant)
        first = run(800)
        session.add(MB::Sound.grid(4, 'x').vel(1).loop(align: :launch).trigger, name: :beat, at: :bar)
        session.add(MB::Sound.grid(4, 'x').vel(1).loop.trigger * 2, name: :grid, at: :bar)
        data = first.concatenate(run(800 * 400))
        hits = nonzero(data)
        expect(hits.map { |i| data[i] }.uniq).to eq([3])
        expect(hits.first).to eq(bar.floor)
        expect(hits).to eq(hits.map { |i| ((i / (bar / 4)).round * bar / 4).floor })
      end

      it 'leaves them out of the :clip launch grid' do
        session.add(0.constant)
        run(800)
        session.add(MB::Sound.grid(4, 'x...x.').loop(align: :launch).trigger + MB::Sound.grid(4, 'x.').loop.trigger, name: :p, at: :clip)
        expect(session.queued(:p).first.lands.pos).to eq(1/2r)
      end
    end
  end

  it 'removes graphs that end' do
    session.add(MB::Sound.grid(16, 'x').trigger)
    run(9600)
    expect(session).to be_idle
  end

  it 'removes a graph that raises an error and keeps playing the rest' do
    quiet = MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false)
    bad = 1.constant.proc { |_v| raise 'broken graph' }
    quiet.add(1.constant)
    quiet.add(bad, at: :now)
    expect(quiet).to receive(:warn).with(/Player 2 .*broken graph/m)
    expect(quiet.process_buffer[0][0]).to eq(1)
    expect(quiet.players.keys).to eq([1])
  end

  describe '#resume' do
    it 'keeps stopped named graphs and plays the same graph again' do
      graph = 1.constant
      session.add(graph, name: :pad)
      run(800)
      session.remove(:pad)
      expect(session.stopped.keys).to eq([:pad])
      expect(session).to be_idle

      expect(session.resume(:pad, at: :now)).to eq(:pad)
      expect(session.stopped).to be_empty
      expect(session.players.keys).to eq([:pad])
      expect(run(800)[0]).to eq(1)
    end

    it 'does not keep numbered players' do
      session.add(1.constant)
      session.remove(1)
      expect(session.stopped).to be_empty
      expect(session.resume(1)).to be_nil
    end

    # (fix-bufsize-1107, SessionFuzz seed 394532: at 367 frames the stop
    # landed inside the span whose start had started the relaunch, so the
    # stopped graph was kept after it, beside the one playing)
    [800, 367].each do |size|
      it "doesn't keep a graph stopped on the frame a relaunch of its name starts (#{size}-frame buffers)" do
        s = MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: size, realtime: false, raise_errors: true)
        s.add(1.constant, name: :pad)
        s.process_buffer
        s.remove(:pad, time: 1/4r)
        s.add(2.constant, name: :pad, start_time: 1/4r, fade: 0)
        s.process_buffer while s.frame < 30_000
        expect(s.stopped).to be_empty
        expect(s.players.keys).to eq([:pad])
      ensure
        s&.close
      end
    end

    it 'keeps a fading graph only once the fade finishes' do
      session.add(1.constant, name: :pad)
      run(800)
      session.remove(:pad, fade: 1/20r)
      expect(session.stopped).to be_empty
      run(9600)
      expect(session.stopped.keys).to eq([:pad])
    end

    it 'starts on the next bar when something else is playing, and can fade in' do
      session.add(0.constant)
      session.add(1.constant, name: :pad)
      run(4000)
      session.remove(:pad)

      session.resume(:pad, fade: 1/20r)
      data = run(96000 + 4800)
      start = 96000 - 4000
      expect(data[start - 1]).to eq(0)
      expect(data[start + 2400]).to be_within(0.01).of(0.5)
      expect(data[start + 4799]).to be_within(0.01).of(1)
    end

    it 'brings looping clips back in phase with the timeline' do
      clip = MB::Sound.grid(4, 'x...').loop # one hit per bar
      session.add(0.constant)
      session.add(clip.trigger, name: :click)
      run(40000)
      session.remove(:click)
      run(80000)                            # stopped through the next bar line
      session.resume(:click, at: :now)      # mid-bar
      data = run(96000)
      expect(nonzero(data)).to eq([96000 * 2 - 120000])
    end

    # (knobs-pane-keys-1 round 2: the tracks pane's Space during a stop's
    # fade got "No background player to resume")
    describe 'while a stop is still fading it out' do
      # Plays :pad (1.0), stops it with a one-bar fade at 1/16 (frame
      # 6000), resumes it (asked at frame 52000, landing on the next bar,
      # 96000, with a quarter-bar fade-in), and stops it again at bar 3
      # (288000) with a quarter-bar fade.  Returns [channel 0, the session].
      def stop_resume(size)
        s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120),
                                   buffer_size: size, realtime: false, raise_errors: true)
        @sessions << s
        out = []
        s.add(1.constant, name: :pad, fade: 0)
        s.remove(:pad, fade: 1, time: 1/16r)
        events = { 52_000 => -> { expect(s.resume(:pad, fade: 1/4r, start_time: 1r)).to eq(:pad) },
                   200_000 => -> { s.remove(:pad, fade: 1/4r, time: 3r) } }
        done = []
        while s.frame < 420_000
          events.each { |f, ev| next if done.include?(f) || s.frame < f; ev.call; done << f }
          out << s.process_buffer[0].dup
        end
        [SpecBuffers.join(out), s]
      end

      before { @sessions = [] }
      after { @sessions.each(&:close) }

      it 'turns the gain around from where it is, on the next bar, never stopping or restarting the graph, and a later stop still works' do
        data, s = stop_resume(800)
        expect(data[50_000]).to be_between(0.2, 0.9) # (fading)
        bar = 96_000
        expect(data[bar - 1]).to be < 0.2
        up = data[bar...(bar + 24_000)].to_a
        expect(up.each_cons(2).all? { |x, y| y >= x }).to eq(true) # (the quarter-bar fade-in, from where the fade was)
        expect(up.first).to be_within(0.01).of(data[bar - 1])
        expect(data[bar + 24_000]).to be_within(1e-6).of(1.0)
        expect(data[(bar + 24_000)...288_000].to_a.uniq).to eq([1.0]) # (the stop's end never comes)
        expect(data[-1]).to eq(0)
        expect(s.stopped.keys).to eq([:pad]) # (the second stop ended it, kept for resume)
        expect(s.players).to be_empty
      end

      it 'keeps the player in the players list the whole time' do
        s = MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false, raise_errors: true)
        @sessions << s
        s.add(1.constant, name: :pad, fade: 0)
        10.times { s.process_buffer }
        s.remove(:pad, fade: 1)
        5.times { s.process_buffer }
        s.resume(:pad, at: :now, fade: 1/8r)
        200.times { s.process_buffer; expect(s.players.keys).to eq([:pad]); expect(s.stopped).to be_empty }
      end

      it 'gives the same samples at 800- and 367-frame buffers' do
        a, = stop_resume(800)
        b, = stop_resume(367)
        n = [a.length, b.length].min
        expect((a[0...n] - b[0...n]).abs.max).to be < 1e-4 # (-80 dB)
      end

      it 'undoes each step, and a take of stop and resume inside the fade replays the same' do
        s = MB::Sound::Session.new(master_gain: 1, output: output, transport: transport, buffer_size: 800, realtime: false, raise_errors: true)
        @sessions << s
        b = MB::Sound::Take.console_binding
        t = MB::Sound::Take.new(session: s)
        line = ->(code) { MB::Sound::Session.with_context(session: s) { t.line(code, b) } }
        lines = { 0 => 'bg :pad, 1.constant', 130 => 'stop :pad, fade: 1', 150 => 'resume :pad, fade: 1/4r' }
        out = []
        300.times do |i|
          line.(lines[i]) if lines[i]
          out << s.process_buffer[0].dup
        end
        live = SpecBuffers.join(out)
        expect(s.players.keys).to eq([:pad])
        expect(live[-1]).to eq(1.0)
        [[800], [367, 368]].each do |sizes|
          rep = []
          t.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: sizes, tail: 0) { |mix| rep << mix[0].dup }
          rep = SpecBuffers.join(rep)
          n = [rep.length, live.length].min
          expect(n).to be > 250 * 800
          expect((rep[0...n] - live[0...n]).abs.max).to be < 1e-4, "replay at #{sizes.inspect} differs"
        end

        # Undo the resume: stopped again (a declick fade), kept for resume
        MB::Sound::Session.with_context(session: s) { s.undo(on: :now) }
        100.times { s.process_buffer }
        expect(s.players).to be_empty
        expect(s.stopped.keys).to eq([:pad])
        # Undo the stop: playing again
        MB::Sound::Session.with_context(session: s) { s.undo(on: :now) }
        100.times { s.process_buffer }
        expect(s.players.keys).to eq([:pad])
      end
    end

    it 'resumes the most recently stopped graph with no name' do
      session.add(1.constant, name: :a)
      session.add(2.constant, name: :b, at: :now)
      session.remove(:a)
      session.remove(:b)
      expect(session.resume).to eq(:b)
      expect(session.resume).to eq(:a)
      expect(session.resume).to be_nil
    end

    it 'does nothing if the graph is already playing' do
      session.add(1.constant, name: :pad)
      session.remove(:pad)
      session.resume(:pad)
      expect(session.resume(:pad)).to be_nil
    end

    it 'does not keep graphs that end or versions that were replaced' do
      session.add(MB::Sound.grid(16, 'x').trigger, name: :hit)
      run(9600)
      expect(session.stopped).to be_empty

      session.add(1.constant, name: :pad)
      run(800)
      session.add(2.constant, name: :pad, at: :now)
      run(800)
      session.remove(:pad)
      session.resume(:pad, at: :now)
      expect(run(800)[0]).to eq(2)
    end

    it 'drops a stopped graph when a new graph is added under its name' do
      session.add(1.constant, name: :pad)
      session.remove(:pad)
      session.add(2.constant, name: :pad)
      expect(session.stopped).to be_empty
    end

    it 'can forget stopped graphs' do
      session.add(1.constant, name: :a)
      session.add(1.constant, name: :b, at: :now)
      session.remove
      expect(session.forget(:a, :nope)).to eq([:a])
      expect(session.forget).to eq([:b])
      expect(session.stopped).to be_empty
    end
  end

  describe 'taps' do
    it 'calls taps with each new mix buffer until removed' do
      seen = []
      tap = session.add_tap { |mix| seen << mix }
      session.add(1.constant)
      2.times { session.process_buffer }
      session.remove_tap(tap)
      session.process_buffer

      expect(seen.length).to eq(2)
      expect(seen[0]).not_to equal(seen[1])
      expect(seen[0].map { |c| c[0] }).to eq([1, 1])
    end

    it 'removes taps that raise errors' do
      calls = 0
      session.add_tap { calls += 1; raise 'bad tap' }
      expect(session).to receive(:warn).with(/bad tap/)
      2.times { session.process_buffer }
      expect(calls).to eq(1)
    end
  end

  describe 'slow player warnings' do
    around do |ex|
      was = MB::Sound::Session.speed_warnings
      MB::Sound::Session.speed_warnings = true
      ex.run
    ensure
      MB::Sound::Session.speed_warnings = was
    end

    before do
      session.instance_variable_set(:@realtime, true)
      allow(session).to receive(:start_thread)
    end

    # A node that sleeps for +seconds+ on each call to #sample for which the
    # block returns true.
    def sleepy(seconds, &when_slow)
      calls = 0
      1.constant.proc { |d| sleep(seconds) if when_slow.call(calls += 1); d }
    end

    it 'ignores a slow start' do
      session.add(sleepy(0.1) { |call| call == 1 })
      expect(session).not_to receive(:warn)
      16.times { session.process_buffer }
    end

    it 'ignores a single spike just after the warm-up' do
      session.add(sleepy(0.1) { |call| call == 7 })
      expect(session).not_to receive(:warn)
      16.times { session.process_buffer }
    end

    # (his take, 2026-12-27: "Player :pad is taking 531% of its audio buffer
    # time" at `tempo 90, on: :bar`, which lands on a frame of its own)
    it 'counts a span of one frame by its time, not its share' do
      rate = session.output.sample_rate
      record = Struct.new(:loads).new
      spans = [[0.003, 400]] * 20 + [[0.003, 1], [0.003, 399]] + [[0.003, 400]] * 12
      expect(spans.map { |t, n| session.send(:sustained_load, record, t * 0.5, n) }.compact).to eq([])
      slow = Array.new(12) { session.send(:sustained_load, record, 0.9 * 400 / rate, 400) }
      expect(slow.last).to be_within(1e-6).of(0.9)
    end

    # ux-fix-1 item 21: GC pauses landed in whichever player allocated
    it 'leaves garbage collection out of a player\'s load' do
      session.add(sleepy(0.02) { true })
      gc = 0
      allow(GC).to receive(:stat).and_call_original
      allow(GC).to receive(:stat).with(:time) { gc += 20 } # every read "spends" 20 ms collecting
      expect(session).not_to receive(:warn)
      16.times { session.process_buffer }
    end

    # ux-fix-2: at priority 0 the render thread lost the GVL at timer
    # ticks inside players' reads while the scheduler thread built a scene
    # (a 0.7 ms read took 10.7 ms), which these warnings blamed on the player
    it 'renders on a thread above the scheduler thread\'s Ruby priority' do
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: :virtual), channels: 1, realtime: true)
      s.add(0.constant, name: :x)
      s.ensure_running
      thread = s.instance_variable_get(:@thread)
      expect(thread.priority).to eq(MB::Sound::Session::RENDER_THREAD_PRIORITY).and eq(3)
      expect(MB::Sound::Session::Scheduler::THREAD_PRIORITY).to be < thread.priority
    ensure
      s&.close
    end

    it 'warns once about a player that stays slow' do
      session.add(sleepy(0.02) { true }) # 800 frames are 16.7 ms
      expect(session).to receive(:warn).with(/is taking \d+% of its audio buffer time/).once
      16.times { session.process_buffer }
    end
  end

  describe '#graph_view' do
    it 'draws each player feeding the output' do
      session.add(440.hz.sine.named('lead'), name: :lead)
      session.add(MB::Sound.stereo(1.constant, 2.constant), name: :pair)
      text = session.graph_view.draw.to_s(color: :none)

      expect(text).to include('┌ session output ┐', '┌ players ┐', '┌ lead ')
      expect(text).to include('▸lead', 'pair[0] 1', 'pair[1] 2', '▸mix')
    end

    it 'draws the players feeding the master chain' do
      session.add(440.hz.sine.named('lead'), name: :lead)
      session.master { |mix| mix.softclip }
      g = session.graph_view.draw
      text = g.to_s(color: :none)

      expect(text).to include('┌ players ┐', '┌ softclip ┐', '▸master[0]', '▸master[1]')
      expect(text).not_to include('mix source') # (the players' mix stands where the chain reads its input)
      players = g.boxes.index { |b| b.title == 'players' }
      clips = g.boxes.each_index.select { |i| g.boxes[i].title == 'softclip' }
      expect(g.wires.select { |w| w.from == players }.map(&:to)).to include(*clips)
    end
  end

  it 'mixes mono graphs to every channel and arrays to separate channels' do
    session.add([1.constant, 2.constant])
    session.add(4.constant, at: :now)
    mix = session.process_buffer
    expect([mix[0][0], mix[1][0]]).to eq([5, 6])
  end

  # fx-recipes-1, the maintainer's "Live error, until we have multichannel
  # well defined": the mix read channel c of a graph for its channel c, so
  # a 12-channel graph in a stereo mix played its first two, silently.
  # Mono and stereo convert ("Stereo and mono should be handled differently
  # and upconvert automatically in most cases"); wider graphs are refused.
  it 'refuses a graph wider than stereo and the mix: raising in scripts, warning and playing nothing live' do
    wide = [1.constant, 2.constant, 3.constant]
    expect { session.add(wide, name: :w) }.to raise_error(
      MB::Sound::Session::WideGraph,
      'player :w: the graph has 3 channels, more than stereo, and the mix 2, so only the first 2 would be heard ' \
      '(mono and stereo convert; wider graphs wait for multichannel output); ' \
      'fit it to the mix first: .mono (a mixdown), .mono.stereo, or .matrix(rows) (2 rows of 3 gains)'
    )
    old = MB::Sound.live?
    MB::Sound.live = true
    err = StringIO.new
    begin
      $stderr = err # (this file's `output` is the session's NullOutput)
      expect(session.add(wide, name: :w)).to be_nil
    ensure
      $stderr = STDERR
    end
    expect(err.string).to match(/WideGraph: player :w: the graph has 3 channels, more than stereo, .* \(live mode: ignored\)/)
    MB::Sound.live = old
    expect(session.players).to be_empty
    session.add(MB::Sound::GraphNode::Channels.new(wide.map { |c| c.dup }).mono.stereo, name: :w)
    expect(session.process_buffer.map { |c| c[0] }).to eq([2, 2])
  ensure
    MB::Sound.live = old unless old.nil?
  end

  it 'plays a mono graph on both sides of a stereo mix' do
    session.add(220.hz.sine, name: :m)
    l, r = session.process_buffer.map(&:dup)
    expect(l.abs.max).to be > 0.1
    expect(r).to eq(l)
  end

  it 'mixes a stereo graph down into a mono mix ((L + R) / 2, as .mono does), and refuses three channels there' do
    mono = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, transport: transport,
                                  buffer_size: 800, realtime: false, raise_errors: true)
    ref = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, transport: transport,
                                 buffer_size: 800, realtime: false, raise_errors: true)
    mono.add([1.constant, 3.constant], name: :s)
    expect(mono.process_buffer.map { |c| c[0] }).to eq([2])
    mono.add(MB::Sound.stereo(220.hz.sine, 330.hz.saw), name: :t)
    ref.add([1.constant, 3.constant], name: :s)
    ref.add(MB::Sound.stereo(220.hz.sine, 330.hz.saw).mono, name: :t)
    got = Array.new(4) { mono.process_buffer[0].dup }
    want = Array.new(4) { ref.process_buffer[0].dup }
    expect(got).to eq(want)
    expect { mono.add([1.constant, 2.constant, 3.constant], name: :w) }.to raise_error(MB::Sound::Session::WideGraph, /3 channels, more than stereo, and the mix 1/)
  ensure
    mono&.close
    ref&.close
  end

  it 'pauses a realtime render thread (silence written, frames held) and refuses to pause a render' do
    out = MB::Sound::NullOutput.new(channels: 2, buffer_size: 256)
    s = MB::Sound::Session.new(output: out, realtime: true, transport: MB::Sound::Sequence::Transport.new(bpm: 120))
    s.add(0.5.constant, name: :c, at: :now)
    deadline = MB::U.clock_now + 2
    sleep 0.01 until s.frame > 0 || MB::U.clock_now > deadline
    s.paused = true
    expect(s.paused?).to eq(true)
    sleep 0.05
    held = s.frame
    sleep 0.1
    expect(s.frame).to eq(held)
    s.paused = false
    deadline = MB::U.clock_now + 2
    sleep 0.01 until s.frame > held || MB::U.clock_now > deadline
    expect(s.frame).to be > held
    expect { MB::Sound::Session.new(output: out, realtime: false).paused = true }.to raise_error(ArgumentError, /realtime/)
  ensure
    s&.close
  end
end
