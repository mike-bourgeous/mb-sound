require_relative '../../../../support/allocation_budget'

RSpec.describe(MB::Sound::Session::Faders) do
  # 120 BPM at 48kHz: one bar (a whole note) is 96000 frames, a beat 24000
  def new_session(channels: 1)
    out = MB::Sound::NullOutput.new(channels: channels, sleep: false)
    MB::Sound::Session.new(
      master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120),
      channels: channels, buffer_size: 800, realtime: false, raise_errors: true
    )
  end

  before { @sessions = [] }
  after { @sessions.each(&:close) }

  def session
    @session ||= new_session.tap { |s| @sessions << s }
  end

  # Runs the block in +s+'s context, then renders +frames+ frames in
  # buffers of +sizes+ (cycled); returns the first channel of the mix.
  def run(frames, sizes = [800], s: session, &setup)
    MB::Sound::Session.with_context(session: s) do
      setup&.call(s)
      out = []
      left = frames
      sz = sizes.cycle
      while left > 0
        n = [sz.next, left].min
        out << s.process_buffer(n)[0].dup
        left -= n
      end
      SpecBuffers.join(out)
    end
  end

  it 'is unity until set: no level knob, the same samples' do
    data = run(9600) { |s| s.add(0.5.constant, name: :a, on: :now) }
    expect(data.to_a.uniq).to eq([0.5])
    expect(session.knobs).to be_empty
    expect(session.levels).to eq({})
    expect(session.level(:a)).to eq(0.db)
  end

  it 'sets, ramps, and follows on exact frames at any buffer size' do
    results = [[800], *slow_tier([[367, 368], [7, 128, 333]])].map { |sizes|
      s = new_session.tap { |x| @sessions << x }
      run(3 * 96000, sizes, s: s) { |ss|
        ss.add(1.constant, name: :a, on: :now)
        ss.level(:a, -6.db, start_time: 1/16r)
        ss.level(:a, 0, over: 1/4r, start_time: 1r)
        ss.level(:a, 2.0, start_time: 2r)
      }
    }
    results.each { |d| expect(d).to eq(results[0]) }
    d = results[0]
    expect(d[0]).to eq(1)
    expect(d[6000 + 480]).to be_within(1e-6).of(-6.db) # (after the 5 ms glide)
    expect(d[96000 + 12000]).to be_within(1e-4).of(-6.db / 4) # halfway down the ramp: half the travel, a quarter of the gain
    expect(d[96000 + 24000...192000].abs.max).to eq(0)
    expect(d[192000 + 480..].to_a.uniq).to eq([2.0])
  end

  # (lesson-fixes-1: help_spec's lessons found `level :x, -18.db` landing
  # with x's launch on a bar line gliding 5 ms from unity over the first
  # hit, up to +18 dB)
  it 'lands without the glide on or before a player\'s first frame, at 800 and 367 frames, in either order' do
    [[800], [367]].each do |sizes|
      [true, false].each do |level_first|
        s = new_session.tap { |x| @sessions << x }
        d = run(2 * 96000, sizes, s: s) { |ss|
          ss.level(:a, -18.db, start_time: 1r) if level_first
          ss.add(1.constant, name: :a, start_time: 1r)
          ss.level(:a, -18.db, start_time: 1r) unless level_first
          ss.add(1.constant, name: :b, start_time: 1r)
          ss.level(:b, -18.db, start_time: 1/2r) # (before it starts)
        }
        expect(d[0...96000].abs.max).to eq(0)
        expect(d[96000..].to_a.uniq.length).to eq(1), "#{sizes} level first: #{level_first}"
        expect(d[96000]).to be_within(1e-6).of(2 * -18.db)
      end
    end

    # A level its player has played at still glides, also on a relaunch's
    # frame (the old graph is heard)
    d = run(2 * 96000) { |ss|
      ss.add(1.constant, name: :a, on: :now)
      ss.add(1.constant, name: :a, start_time: 1r, fade: 0)
      ss.level(:a, -18.db, start_time: 1r)
    }
    expect(d[96000]).to be > 0.5
    expect(d[96000 + 480]).to be_within(1e-6).of(-18.db)
  end

  it 'moves along a dB taper: 0 dB mid-travel, silence at the bottom, +12 dB at the top' do
    MB::Sound::Session.with_context(session: session) do
      session.add(1.constant, name: :a, on: :now)
      session.level(:a, -6.db)
      session.key_level(:a, -6.db)
      [session.fader(:a), session.key_fader(:a)].each do |k|
        expect(k.spec.curve).to eq(:fader)
        expect(k.spec.position(1.0)).to eq(0.5)
        expect(k.spec.value(0.0)).to eq(0)
        expect(k.spec.value(1.0)).to eq(4.0)
        # (each step of the travel is a step in dB: 12 dB per halving)
        expect(20 * Math.log10(k.spec.value(0.25))).to be_within(1e-9).of(20 * Math.log10(4) + 40 * Math.log10(0.25))
        expect(k.spec.to_ruby).to include('curve: :fader')
      end
      # (a knob line of a level saved without its curve loads on the taper too)
      expect(session.knob(:"b/level", (0.0..4.0).at(0.5)).spec.curve).to eq(:fader)
      # (MIDI controllers move it along the taper)
      cs = MB::Sound::MIDI::ControlSpec.from_param(session.fader(:a).spec.param, number: 7)
      expect(cs.value(127)).to eq(4.0)
      expect(cs.value(0)).to eq(0)
      expect(cs.value(64)).to be_within(0.02).of(1.0)
    end
  end

  it 'turns by the track name, takes scene values in gains and level knob names (as the automation level), and lists them' do
    data = run(3 * 96000) { |s|
      MB::Sound.track(:pad, 1.constant)
      MB::Sound.scene(:a, pad: :on)
      MB::Sound.scene(:quiet, pad: -12.db, others: :keep)
      MB::Sound.scene(:half, "pad/level": [0.5, over: 1/4r], others: :keep)
      MB::Sound.go(:a, on: :now)
      MB::Sound.at_bar(2) { MB::Sound.go(:quiet) }
      MB::Sound.at_bar(3) { MB::Sound.go(:half) }
    }
    expect(data[1000]).to eq(1)
    expect(data[96000 + 960]).to be_within(1e-6).of(-12.db)
    expect(data[192000 + 24000 + 10]).to be_within(1e-6).of(0.5)
    expect(session.control_name(:pad)).to eq(:"pad/level")
    # (scenes set the automation level, track-strip-2: the level stays the
    # hand's)
    expect(session.scene_control_name(:pad)).to eq(:"pad/auto")
    expect(session.scene_control_name(:"pad/level")).to eq(:"pad/auto")
    expect(session.levels).to eq({})
    expect(session.auto_levels).to eq({ pad: MB::Sound::Decibels.new(-6.02) })
    expect(session.arrangement.track_info[:pad]).to include('auto -6.02.db')
    expect(session.arrangement.track_info[:pad]).not_to include('level')
    expect(MB::Sound::UI::Poll.level_db(session, :pad)).to be_nil # (the tracks pane's TrackInfo#level)
    expect(MB::Sound::UI::Poll.auto_db(session, :pad)).to eq(-6.0) # (TrackInfo#auto)
    expect(MB::Sound::UI::Poll.level_db(session, :other)).to be_nil
  end

  it 'is the console command `level`, journaled and undoable' do
    MB::Sound::Session.with_context(session: session) do
      session.add(1.constant, name: :a, on: :now)
      entry = MB::Sound.level(:a, 0.25)
      expect(entry.to_s).to match(/turn :"a\/level" landed/)
      session.process_buffer
      expect(MB::Sound.level(:a)).to eq(MB::Sound::Decibels.new(-12.04))
      expect(MB::Sound.level).to eq({ a: MB::Sound::Decibels.new(-12.04) })
      MB::Sound.undo(on: :now)
      session.process_buffer
      expect(MB::Sound.level(:a)).to eq(0.db)
      expect { MB::Sound.level(:a, -1) }.to raise_error(ArgumentError, /level: -1 is a linear gain.*write -1\.db/)
    end
  end

  it 'applies to monitors and cue players through their track; readers hear players pre-fader, before the mute' do
    data = run(48000) { |s|
      s.add(1.constant, name: :"lead/live", on: :now)
      s.add(0.5.constant, name: :kick, on: :now)
      s.add(MB::Sound.bus(:kick) * 0.1, name: :probe, on: :now)
      s.level(:lead, 0.5)
      s.level(:kick, 0.5)
      s.mute(:kick)
    }
    expect(data[24000]).to be_within(1e-6).of(0.5 + 0.05) # monitor at :lead's level, probe reading the muted kick before its level
  end

  it 'reads the key level, not the fader, for readers (whole-track and only:), on exact frames at any buffer size' do
    results = [[800], *slow_tier([[367, 368], [7, 128, 333]])].map { |sizes|
      s = new_session.tap { |x| @sessions << x }
      run(2 * 96000, sizes, s: s) { |ss|
        ss.add(0.5.constant, name: :kick, on: :now)
        ss.add(MB::Sound.bus(:kick) * 0.1, name: :probe, on: :now)
        ss.level(:kick, 0) # (the fader: the probe doesn't hear it)
        ss.key_level(:kick, 0.5, start_time: 1/16r)
        ss.key_level(:kick, 0, over: 1/4r, start_time: 1r)
      }
    }
    results.each { |d| expect(d).to eq(results[0]) }
    d = results[0]
    expect(d[1000]).to be_within(1e-7).of(0.05) # (the kick itself at its level 0 after the glide)
    expect(d[6000 + 480]).to be_within(1e-7).of(0.025)
    expect(d[96000 + 12000]).to be_within(1e-5).of(0.00625) # (along the taper: a quarter of the key level halfway)
    expect(d[96000 + 24000..].abs.max).to eq(0)
    s = @sessions.first
    expect(s.key_levels).to eq({ kick: MB::Sound::Decibels.new(-Float::INFINITY) })
    expect(s.key_level(:kick)).to eq(MB::Sound::Decibels.new(-Float::INFINITY))
    expect(s.key_level(:other)).to eq(0.db)
    expect(s.knobs.keys).to contain_exactly(:"kick/level", :"kick/key")
  end

  def inner(v)
    MB::Sound::GraphNode::Constant.new(v, sample_rate: 48000).named(:inner)
  end

  it 'scales only: readers by the key level, not the fader or the fade' do
    data = run(48000) { |s|
      s.add(inner(0.25) + 1, name: :src, on: :now)
      s.add(s.bus_tap(:src, only: :inner) * -4, name: :rd, on: :now)
      s.level(:src, 0.5)
      MB::Sound.key_level(:src, 0.5)
    }
    # src at its level (1.25 * 0.5), the reader at the key level: -4 * 0.25 * 0.5
    expect(data[24000]).to be_within(1e-6).of(0.625 - 0.5)
  end

  it 'sums same-named players crossfading into an only: reader' do
    data = run(2 * 96000) { |s|
      s.add(inner(0.25) * 0, name: :src, on: :now)
      s.add(s.bus_tap(:src, only: :inner), name: :rd, on: :now)
      s.add(inner(0.5) * 0, name: :src, start_time: 1r, fade: 1)
    }
    expect(data[48000]).to eq(0.25)
    expect(data[96000 + 48000]).to be_within(1e-7).of(0.75) # both graphs, halfway through the crossfade
  end

  it 'turns key level knobs by name in scenes and with turn before they exist' do
    data = run(2 * 96000) { |s|
      MB::Sound.track(:kick, 0.5.constant)
      MB::Sound.track(:probe, MB::Sound.bus(:kick) * 0.1)
      MB::Sound.scene(:a, kick: :on, probe: :on)
      MB::Sound.scene(:soft, "kick/key": 0.5, others: :keep)
      MB::Sound.go(:a, on: :now)
      MB::Sound.at_bar(2) { MB::Sound.go(:soft) }
    }
    expect(data[48000]).to be_within(1e-7).of(0.55)
    expect(data[96000 + 48000]).to be_within(1e-7).of(0.525)
    expect { session.knob!(:"other/key") }.to raise_error(ArgumentError, /No knob/)
  end

  it 'keeps a trigger track\'s level as its fader (`level :pump, 0` stops the pump)' do
    line = MB::Sound.grid(16, 'x...x...x...x.x.').loop
    data = run(2 * 96000) { |s|
      MB::Sound.sidechain(:pump, line, on: :now)
      s.add(MB::Sound.bus(:pump), name: :probe, on: :now)
      MB::Sound.at_bar(2) { MB::Sound.level(:pump, 0) }
    }
    expect(data[0]).to eq(0.75)
    expect(data[96000 + 960..].abs.max).to eq(0)
    expect(session.knobs.keys).to eq([:"pump/level"])
  end

  it 'goes into stems and set documents, which load it back' do
    text = nil
    run(9600) { |s|
      MB::Sound.track(:pad, 1.constant)
      MB::Sound.scene(:a, pad: :on)
      MB::Sound.go(:a, on: :now)
      MB::Sound.level(:pad, -6.db)
    }
    MB::Sound::Session.with_context(session: session) { text = MB::Sound::GraphIO::SetWriter.new(session.arrangement).to_s }
    # (on the track's line since format 21, track-strip-2; the taper is
    # implied by the name)
    expect(text.lines.map(&:strip)).to include('track :pad, 1.constant, level: -6.0.db')
    s2 = new_session.tap { |x| @sessions << x }
    data = run(9600, s: s2) { |s| MB::Sound::GraphIO.load(text, session: s); MB::Sound.go(:a, on: :now) }
    expect(data[4800]).to be_within(1e-6).of(-6.db)
    expect(s2.fader(:pad).spec.curve).to eq(:fader)
  end

  it 'replays from takes bit for bit' do
    lines = {
      0 => ['track :pad, 220.hz.triangle * 0.5', 'go_pad = scene(:a, pad: :on)', 'go :a, on: :now'],
      13 => ['level :pad, -9.db, over: 1/4r'],
      70 => ['level :pad, 0.1, on: :beat'],
    }
    s = new_session
    @sessions << s
    b = MB::Sound::Take.console_binding
    out = []
    t = MB::Sound::Take.new(session: s)
    120.times do |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: s) { t.line(code, b) } }
      out << s.process_buffer[0].dup
    end
    live = SpecBuffers.join(out)
    data = []
    t.replay.render(MB::Sound::NullOutput.new(channels: 1, sleep: false), buffer_sizes: [367], tail: 0) { |mix| data << mix[0].dup }
    data = SpecBuffers.join(data)
    expect((data[0...live.length] - live).abs.max).to be < 1e-6
  end

  # (track-strip-1, the maintainer, 2026-12-06: "Pipeline should be
  # instrument -> fx -> gain+pan (with pre/post-fader sends branching
  # appropriately) in a normal DAW")
  describe 'pan' do
    def stereo_session
      new_session(channels: 2).tap { |x| @sessions << x }
    end

    # Like #run, both channels: [left, right].
    def run2(frames, sizes = [800], s:, &setup)
      MB::Sound::Session.with_context(session: s) do
        setup&.call(s)
        out = [[], []]
        left = frames
        sz = sizes.cycle
        while left > 0
          n = [sz.next, left].min
          b = s.process_buffer(n)
          out[0] << b[0].dup
          out[1] << b[1].dup
          left -= n
        end
        out.map { |o| SpecBuffers.join(o) }
      end
    end

    let(:law) { MB::Sound::GraphNode::ChannelMixer::PanLaws }

    it 'is the center until set, and the center plays the same samples bit for bit' do
      plain = run2(9600, s: stereo_session) { |s| s.add(110.hz.triangle * 0.5, name: :a, on: :now) }
      centered = run2(9600, s: stereo_session) { |s| s.add(110.hz.triangle * 0.5, name: :a, on: :now); s.pan(:a, 0) }
      expect(centered).to eq(plain)
      expect(session.pan(:a)).to eq(0.0)
    end

    it 'places a mono player and balances a stereo one on the balance law, after the level' do
      s = stereo_session
      l, r = run2(9600, s: s) { |ss|
        ss.add(0.5.constant, name: :mono, on: :now)
        ss.add(MB::Sound::GraphNode::Channels.new([0.25.constant, 0.125.constant]), name: :st, on: :now)
        ss.pan(:mono, -0.5)
        ss.pan(:st, 0.25)
        ss.level(:st, -6.db)
      }
      ml, mr = law.balance(-0.5)
      sl, sr = law.balance(0.25)
      expect(l[4800]).to be_within(1e-6).of(0.5 * ml + 0.25 * -6.db * sl)
      expect(r[4800]).to be_within(1e-6).of(0.5 * mr + 0.125 * -6.db * sr)
      expect(ml).to eq(1)
      expect(sr).to eq(1)
      expect(s.pans).to eq({ mono: -0.5, st: 0.25 })
    end

    it 'ramps on exact frames at any buffer size' do
      results = [[800], *slow_tier([[367, 368], [7, 128, 333]])].map { |sizes|
        run2(2 * 96000, sizes, s: stereo_session) { |s|
          s.add(1.constant, name: :a, on: :now)
          s.pan(:a, -1, start_time: 1/16r)
          s.pan(:a, 1, over: 1/2r, start_time: 1r)
        }
      }
      results.each { |d| expect(d).to eq(results[0]) }
      l, r = results[0]
      expect(r[6000 + 480...96000].abs.max).to eq(0)
      expect(l[96000 + 24000]).to be_within(1e-4).of(1) # the ramp's middle: the center
      expect(r[96000 + 24000]).to be_within(1e-4).of(1)
      expect(l[96000 + 48000..].abs.max).to eq(0)
    end

    it 'turns by name in scenes (a track hash\'s pan:) before the knob exists' do
      s = stereo_session
      l, r = run2(2 * 96000, s: s) { |_ss|
        MB::Sound.track(:pad, 1.constant)
        MB::Sound.scene(:a, pad: :on)
        MB::Sound.scene(:left, pad: { pan: -1 }, others: :keep)
        MB::Sound.go(:a, on: :now)
        MB::Sound.at_bar(2) { MB::Sound.go(:left) }
      }
      expect([l[48000], r[48000]]).to eq([1, 1])
      expect([l[96000 + 4800], r[96000 + 4800]]).to eq([1, 0])
      expect(s.knobs.keys).to eq([:"pad/pan"])
    end

    it 'sends post-fader sends after the pan, pre-fader sends and readers before it' do
      s = stereo_session
      l, r = run2(9600, s: s) { |ss|
        MB::Sound.bus(:post) { |sig| sig * 0.5 }
        MB::Sound.bus(:pre) { |sig| sig * 0.25 }
        MB::Sound.track(:a, 1.constant, send: { post: 1 }, pre_send: { pre: 1 })
        MB::Sound.track(:probe, MB::Sound.bus(:a) * 0.125)
        MB::Sound.scene(:go, a: :on, probe: :on)
        MB::Sound.go(:go, on: :now)
        ss.pan(:a, -1)
        ss.level(:a, 0.5)
      }
      # main (panned, at its level) + post send (the same) + pre send (neither) + reader (neither)
      expect(l[4800]).to be_within(1e-6).of(0.5 + 0.5 * 0.5 + 0.25 + 0.125)
      expect(r[4800]).to be_within(1e-6).of(0.25 + 0.125)
    end

    # (per buffer within a margin: one window's exact count failed once in
    # a parallel run, 869 objects against 868; AllocationBudget.objects_per_call)
    it 'allocates nothing per buffer while it and the level hold still' do
      count = ->(pan) {
        s = stereo_session
        MB::Sound::Session.with_context(session: s) do
          s.add(0.5.constant, name: :a, on: :now)
          s.level(:a, -6.db)
          s.pan(:a, 0.3) if pan
          AllocationBudget.objects_per_call(calls: 50, warm: 20) { s.process_buffer(128) }
        end
      }
      base = count.(false)
      expect(count.(true)).to be < base + AllocationBudget::PER_CALL_MARGIN
    end

    it 'goes into set documents and takes, which bring it back' do
      text = nil
      s = stereo_session
      run2(9600, s: s) { |_ss|
        MB::Sound.track(:pad, 1.constant)
        MB::Sound.scene(:a, pad: :on)
        MB::Sound.go(:a, on: :now)
        MB::Sound.pan(:pad, -0.3)
      }
      MB::Sound::Session.with_context(session: s) { text = MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s }
      expect(text.lines.map(&:strip)).to include('track :pad, 1.constant, pan: -0.3') # (format 21)
      s2 = stereo_session
      l, r = run2(9600, s: s2) { |ss| MB::Sound::GraphIO.load(text, session: ss); MB::Sound.go(:a, on: :now) }
      expect([l[4800], r[4800]]).to eq([1, MB::Sound::GraphNode::ChannelMixer::PanLaws.balance(-0.3)[1].to_f.then { Numo::SFloat[_1][0] }])

      lines = {
        0 => ['track :pad, 220.hz.triangle * 0.5', 'go_pad = scene(:a, pad: :on)', 'go :a, on: :now'],
        13 => ['pan :pad, -0.7, over: 1/4r'],
        70 => ['pan :pad, 0.4, on: :beat'],
      }
      s3 = stereo_session
      b = MB::Sound::Take.console_binding
      out = []
      t = MB::Sound::Take.new(session: s3)
      120.times do |i|
        lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: s3) { t.line(code, b) } }
        out << s3.process_buffer[1].dup
      end
      live = SpecBuffers.join(out)
      data = []
      t.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [367], tail: 0) { |mix| data << mix[1].dup }
      data = SpecBuffers.join(data)
      expect((data[0...live.length] - live).abs.max).to be < 1e-6
      expect(live[50 * 800...60 * 800].abs.max).to be < 0.5 * 0.6 # (panned left: the right side is down)
    end
  end
end
