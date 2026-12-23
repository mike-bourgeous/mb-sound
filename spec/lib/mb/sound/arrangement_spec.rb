RSpec.describe(MB::Sound::Arrangement) do
  # 120 BPM at 48kHz: one bar (a whole note) is 96000 frames
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:null_output) { MB::Sound::NullOutput.new(channels: 1, sleep: false) }
  let(:session) { MB::Sound::Session.new(master_gain: 1, output: null_output, transport: transport, channels: 1, buffer_size: 800, realtime: false, raise_errors: true) }
  let(:set) { session.arrangement }

  # One note per bar, so a track's output is its note number
  let(:a1) { MB::Sound.seq(MB::Sound::C3).n1.loop }
  let(:a2) { MB::Sound.seq(MB::Sound::D3).n1.loop }
  let(:b1) { MB::Sound.seq(MB::Sound::C4).n1.loop }

  after { session.close }

  # Runs the block with +session+ as the current session.
  def within(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  def run(frames)
    SpecBuffers.join(Array.new(frames / 800) { session.process_buffer[0].dup })
  end

  # Returns [sample index, value] for each change in +data+.
  def changes(data)
    data.to_a.each_with_index.select { |v, i| i == 0 || v != data[i - 1] }.map { |v, i| [i, v.round(3)] }
  end

  # The knob +name+ of the current session (a sandbox's copy while a
  # warm-up builds).
  def within_knob(name)
    MB::Sound::Session.current.knob(name)
  end

  def player(name)
    session.instance_variable_get(:@players).values.select { |p| p.name == name && p.current? }.last
  end

  before do
    set.track(:a) { |c| c.number }
    set.track(:b) { |c| c.number * 100 }
    set.scene(:one, a: a1)
    set.scene(:two, a: a2, b: b1)
  end

  # sd-ux-fixes-1 (the review's #30): `ruby track(:ghost)` on a track with a
  # patch said "Give track :ghost a patch block..."
  it 'says a track exists, and where to see it, when track(:name) alone names one' do
    expect { set.track(:a) }.to raise_error(ArgumentError, /track :a has a patch block; track\(:a\) alone would define it again .*`ruby set` prints its track line/)
    expect { set.track(:nope) }.to raise_error(ArgumentError, /Give track :nope a patch block, an instrument, or a graph/)
  end

  it 'launches scenes on the next bar, changing only what differs' do
    set.go(:one, at: :now)
    run(1600)
    graph = player(:a).input

    entry = set.go(:two)
    expect(entry.to_s).to eq('scene :two lands 2:1 (queued)')

    data = run(96000)
    expect(changes(data)).to eq([[0, 48], [96000 - 1600, 50 + 6000]])
    expect(player(:a).input).to equal(graph) # swapped, not rebuilt

    # Launching the same scene again changes nothing
    set.go(:two)
    expect(session.queued.map(&:kind)).to eq([:scene])
    expect(set.current_scene).to eq(:two)
  end

  it 'silences kit rows the next scene\'s kit leaves out, swapping the rest' do
    full = MB::Sound.grid(4, kick: 'X...', hat: '..x.').loop
    hats = MB::Sound.grid(4, hat: '..x.').loop
    set.track(:k) { |kit| MB::Sound.tr808(kit, kick: { decay: 0.1 }) }
    set.scene(:full, k: full, others: :keep)
    set.scene(:hats, k: hats, others: :keep)
    within { set.go(:full, at: :now) }
    bar1 = run(96000)
    graph = player(:k).input
    within { set.go(:hats) }
    bar2 = run(96000)
    expect(player(:k).input).to equal(graph) # swapped, not rebuilt
    # (before patches-5 the kick row, missing from the new kit, played on)
    expect(bar1[0...12000].abs.max).to be > 0.3
    expect(bar2[1600...12000].abs.max).to be < 0.01
    expect(bar2[48000...60000].abs.max).to be > 0.01 # the hat
  end

  it 'stops tracks the scene leaves out, with a declick for others: :cut, unless others: :keep' do
    set.scene(:keep_a, b: b1, others: :keep)
    set.scene(:one_cut, a: a1, others: :cut)
    set.go(:two, at: :now)
    run(800)
    set.go(:one_cut)
    data = run(96000)
    bar = 96000 - 800
    expect(data[bar - 1]).to eq(50 + 6000)
    expect(data[bar + 240..].to_a.uniq).to eq([48]) # b faded out over 5 ms
    expect(session.stopped.keys).to eq([:b])

    set.go(:keep_a)
    run(96000)
    expect(run(800)[-1]).to eq(48 + 6000)
  end

  it 'uses each track\'s launch quantization, then the scene\'s, then the set\'s' do
    set.track(:b, q: 2) { |c| c.number * 100 }
    set.go(:one, at: :now)
    run(800)
    set.go(:two)
    data = run(96000 * 2)
    expect(changes(data)).to eq([[0, 48], [96000 - 800, 50], [192000 - 800, 50 + 6000]])
  end

  it 'lands launches inside scheduled blocks at the block time' do
    set.go(:one, at: :now)
    within { MB::Sound.at_bar(3) { MB::Sound.go(:two) } }
    data = run(96000 * 3)
    expect(changes(data)).to eq([[0, 48], [192000, 50 + 6000]])
  end

  it 'runs a scene block at the launch time' do
    set.scene(:three, a: a1) { |t| MB::Sound.bg(:x, 0.5.constant, fade: 0) }
    set.go(:one, at: :now)
    run(800)
    set.go(:three)
    data = run(96000)
    expect(changes(data)).to eq([[0, 48], [96000 - 800, 48.5]])
  end

  it 'plays a clip on a track with bg' do
    within do
      MB::Sound.bg(:b, b1)
    end
    expect(set.tracks[:b].clip).to equal(b1)
    expect(run(800)[0]).to eq(6000)
  end

  # (lesson-fixes-1: a console swap changed the player's clip but not the
  # track's, so a relaunch after a stop played the track's first clip
  # again; Arrangement#note_swap)
  describe 'a console swap on a track' do
    before do
      set.go(:one, at: :now)
      run(800)
      within { MB::Sound.swap(:a, a2, on: :now) }
      expect(run(800)[0]).to eq(50)
    end

    it 'is the track\'s clip: a relaunch by name or a scene\'s :on after a stop plays the swapped clip' do
      expect(set.tracks[:a].clip).to equal(a2)
      expect(set.slots(:a)).to include(a2)

      within { MB::Sound.stop(:a, fade: 0) }
      run(800)
      within { MB::Sound.bg(:a, on: :now) }
      expect(run(800)[0]).to eq(50)

      set.scene(:on_a, a: :on)
      within { MB::Sound.stop(:a, fade: 0) }
      run(800)
      set.go(:on_a, at: :now)
      expect(run(800)[0]).to eq(50)

      # A scene naming the track's clip still wins
      set.go(:one, at: :now)
      expect(run(800)[0]).to eq(48)
      expect(set.tracks[:a].clip).to equal(a1)
    end

    it 'is undone with the swap' do
      within { MB::Sound.undo(on: :now) }
      expect(set.tracks[:a].clip).to equal(a1)
      expect(run(800)[0]).to eq(48)
    end

    it 'follows old => new pairs and kit rows' do
      within { MB::Sound.swap(:a, a2 => a1, on: :now) }
      expect(set.tracks[:a].clip).to equal(a1)
      expect(run(800)[0]).to eq(48)

      kit = MB::Sound.grid(4, kick: 'x...', hat: '.x.x').loop
      kick = MB::Sound.grid(4, kick: 'xx..').loop
      swapped = set.send(:swapped_track_clip, kit, { kit[:kick] => kick[:kick] })
      expect(swapped.rows[:kick]).to equal(kick[:kick])
      expect(swapped.rows[:hat]).to equal(kit[:hat])
      expect(set.send(:swapped_track_clip, kit, { kit => kick })).to equal(kick)
      expect(set.send(:swapped_track_clip, kit, { a1 => a2 })).to be_nil
    end
  end

  it 'keeps tracks and mute groups in one namespace, raising for collisions in scripts' do
    expect { session.mute_group(:a, :b) }.to raise_error(ArgumentError, /:a is already a track/)
    session.mute_group(:both, :a, :b)
    expect { set.track(:both) { |c| c.number } }.to raise_error(ArgumentError, /:both is already a group/)
    expect { set.scene(:bad, both: a1) }.to raise_error(ArgumentError, /:both is a group, not a track/)
    expect { set.track(:master) { |c| c.number } }.to raise_error(ArgumentError, /reserved/)
  end

  it 'warns instead of raising in live mode' do
    MB::Sound.live = true
    expect { expect(set.track(:a, 1.constant)).to eq(:a) }.not_to output.to_stderr # same kind again is fine
    session.mute_group(:grp, :a)
    expect { expect(set.track(:grp) { |c| c.number }).to be_nil }.to output(/already a group/).to_stderr
    expect { expect(set.go(:nope)).to be_nil }.to output(/No scene :nope/).to_stderr
    # (desktop-notes-5: his `go :breackdown`)
    expect { set.go(:onee) }.to output(/No scene :onee \(did you mean :one\?\) \(scenes: :one, :two\)/).to_stderr
  ensure
    MB::Sound.live = false
  end

  it 'raises for scenes naming unknown tracks when launched' do
    set.scene(:typo, c: a1)
    expect { set.go(:typo) }.to raise_error(ArgumentError, /:c, which is not a track/)
  end

  it 'lists tracks and scenes' do
    a1.named(:a1)
    a2.named('a2')
    set.go(:one, at: :now)
    expect(set.track_info).to eq(a: 'q:1 a1 (playing)', b: 'q:1 no clip (stopped)')
    expect(set.scene_info).to eq(one: '▶ a:a1', two: 'a:a2 b:seq')
  end

  it 'lists Symbol values with a space after the colon' do
    # 2026-10-12: `pad: :on` was listed as "pad::on"
    set.scene(:three, a: :on, b: :off, q: :beat)
    set.quant = :beat
    expect(set.scene_info[:three]).to eq('a: :on b: :off q: :beat')
    expect(set.track_info[:a]).to start_with('q: :beat ')
  end

  it 'counts plain numbers as bars and accepts Durations for launch points' do
    transport.bar_length = 3/4r
    set.go(:one, at: :now)
    run(800)
    expect(set.resolve(2)).to eq(3/2r)
    expect(set.resolve(MB::Sound::Sequence::Duration.new(1/4r))).to eq(1/4r)
    expect(set.resolve(:bar)).to eq(3/4r)
  end

  describe 'a looped clip after a one-shot (omnibus15)' do
    # A patch whose tail rings for 1 s after the clip's last note
    before { set.track(:s) { |c| c.synth(voices: 1) { |v| v.number * v.env(0, 0, 1, 1.0).no_velocity } } }

    let(:one) { MB::Sound.seq(MB::Sound::C3).n4 }
    let(:looped) { MB::Sound.seq(MB::Sound::D3).n4.loop }

    it 'builds the patch again when the one-shot ended and its tail still rings' do
      within { set.play(:s, one, start_time: 0) }
      run(36000) # (the clip ended at 24000; the tail rings)
      expect(player(:s)).not_to be_nil

      entry = within { set.play(:s, looped) }
      expect(entry.to_s).to eq('bg :s lands 2:1 (queued)')
      data = run(96000 * 2 - 36000)
      expect(data[96000 - 36000 + 1000]).to be_within(1e-6).of(MB::Sound::D3.number)
      expect(data[-1]).to be_within(1e-6).of(MB::Sound::D3.number)
    end

    it 'builds the patch again when the one-shot will have ended by the landing' do
      within { set.play(:s, one, start_time: 0) }
      run(8000) # (still playing)
      within { set.play(:s, looped) }
      data = run(96000 * 2 - 8000)
      expect(data[96000 - 8000 + 1000]).to be_within(1e-6).of(MB::Sound::D3.number)
    end

    it 'builds the patch again for a one-shot queued to start before the landing' do
      set.go(:one, at: :now)
      run(1600)
      within { set.play(:s, one) } # (lands on bar 2)
      within { set.play(:s, looped, at: MB::Sound.bar(3)) }
      data = run(96000 * 3 - 1600)
      expect(data[96000 * 2 - 1600 + 1000]).to be_within(1e-6).of(MB::Sound::C3.number + MB::Sound::D3.number)
    end

    it 'still swaps when the one-shot plays past the landing' do
      long = MB::Sound.seq(MB::Sound::C3).n1 * 2
      within { set.play(:s, long, start_time: 0) }
      run(8000)
      graph = player(:s).input
      within { set.play(:s, looped) }
      data = run(96000 * 2 - 8000)
      expect(player(:s).input).to equal(graph) # swapped, not rebuilt
      expect(data[96000 - 8000 + 1000]).to be_within(1e-6).of(MB::Sound::D3.number)
    end
  end

  describe 'fills on launch-aligned loops' do
    # 126 BPM: bar lines fall between samples (91428.57 frames per bar), so a
    # launch lands on the sample before its exact time
    let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 126) }

    it 'plays a fill-marked note in the fill\'s bar after an off-sample launch (was a bar early)' do
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::C3, MB::Sound::C3, MB::Sound::D3.fill(:f)).n4.loop(align: :launch)
      set.track(:p) { |c| c.gate * c.number }
      set.scene(:pa, p: clip)
      session.add(MB::Sound::GraphNode::Constant.new(0, sample_rate: 48000), name: :clock, on: :now)
      transport.fills.add(3r, 4r, :f) # bar 4
      set.go(:pa, in: 1)
      d = run(800 * 500) # 4.4 bars
      bar = 48000 * 240 / 126r
      fill_frames = (0...d.length).select { |i| d[i] == 50 }
      expect(fill_frames).not_to be_empty
      expect(fill_frames.first).to be >= (bar * 3.75).floor
      expect(fill_frames.last).to be < (bar * 4).ceil
    end
  end

  describe 'lead: and nudge:' do
    # Note edges (gate * note number) of track :p over two scenes
    def edges_with(size: 800, **options)
      set.track(:p, **options) { |c| c.gate * c.number }
      quarter = ->(n) { MB::Sound.seq(n, MB::Sound::Rest).n8.loop }
      set.scene(:pa, p: quarter.(MB::Sound::C3))
      set.scene(:pb, p: quarter.(MB::Sound::D3))
      session.add(MB::Sound::GraphNode::Constant.new(0, sample_rate: 48000), name: :clock, on: :now)
      set.go(:pa, in: 1)
      d = []
      d << session.process_buffer(size)[0].dup while d.sum(&:length) < 96000 * 1.5
      set.go(:pb)
      d << session.process_buffer(size)[0].dup while d.sum(&:length) < 96000 * 3
      changes(SpecBuffers.join(d)).first(6)
    end

    it 'plays a track early, launching and swapping early, the same at any buffer size' do
      expected = [[0, 0], [72000, 48], [84000, 0], [96000, 48], [108000, 0], [120000, 48]]
      expect(edges_with(lead: 1.beat)).to eq(expected)
      expect(set.ahead(:p)).to eq(1/4r)
    end

    it 'is the same at other buffer sizes' do
      expect(edges_with(lead: 1.beat, size: 367)).to eq([[0, 0], [72000, 48], [84000, 0], [96000, 48], [108000, 0], [120000, 48]])
    end

    it 'leads by the attack of the patch\'s amplitude envelope with lead: :attack' do
      set.track(:p, lead: :attack) { |c| c.number * c.amp_env(0.25, 0.1, 1, 0.1) }
      set.scene(:pa, p: a1)
      session.add(MB::Sound::GraphNode::Constant.new(0, sample_rate: 48000), name: :clock, on: :now)
      set.go(:pa, in: 1)
      d = run(96000 * 2)
      expect(set.ahead(:p)).to eq(1/8r) # 0.25 s at 120 BPM
      start = 96000 - 12000
      expect(d[start - 1]).to eq(0)
      expect(d[start + 1]).to be > 0
      peak = d[start...(start + 20000)].max_index + start
      expect(peak).to be_within(2).of(96000) # peaks on the downbeat
    end

    it 'leads by a fraction of the attack with lead: 0.5.attack, the same at any buffer size' do
      firsts = [800, 367].map do |size|
        s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: size, realtime: false, raise_errors: true)
        a = s.arrangement
        a.track(:p, lead: 0.5.attack) { |c| c.number * c.amp_env(0.25, 0.1, 1, 0.1) }
        a.scene(:pa, p: a1)
        s.add(MB::Sound::GraphNode::Constant.new(0, sample_rate: 48000), name: :clock, on: :now)
        a.go(:pa, in: 1)
        d = []
        d << s.process_buffer(size)[0].dup while d.sum(&:length) < 96000 * 2
        d = SpecBuffers.join(d)
        expect(a.ahead(:p)).to eq(1/16r) # half of 0.25 s at 120 BPM
        expect(a.track_info[:p]).to include('ahead 125 ms')
        [(1...d.length).find { |i| d[i] != 0 }, d[0...96000 * 2].dup]
      ensure
        s&.close
      end
      expect(firsts[0][0]).to be_within(1).of(96000 - 6000)
      expect(firsts[1][0]).to eq(firsts[0][0])
      expect(firsts[1][1].to_a).to eq(firsts[0][1].to_a)

      expect { set.track(:q, lead: 0.attack) { |c| c.number } }.to raise_error(ArgumentError, /above 0/)
      expect { set.track(:q, lead: { attack: 0.5 }) { |c| c.number } }.to raise_error(ArgumentError, /0.5.attack/)
      expect { set.track(:q, lead: 0.5.attack, lead_max: 2) { |c| c.number } }.not_to raise_error
      expect(set.tracks[:q].lead).to eq(0.5.attack)
      set.track(:r, lead: :attack) { |c| c.number }
      expect(set.tracks[:r].lead).to eq(1.attack)
    end

    it 'measures a synth voice\'s GM2-scaled amp_env by its attack as given' do
      set.track(:v, lead: :attack) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.amp_env(0.5, 0.1, 1, 0.1) } }
      set.track(:w, lead: 0.5.attack) { |c| c.synth(voices: 1) { |v| v.hz.sine * v.amp_env(0.5, 0.1, 1, 0.1) } }
      set.scene(:all, v: a1, w: a1)
      session.add(MB::Sound::GraphNode::Constant.new(0, sample_rate: 48000), name: :clock, on: :now)
      set.go(:all, in: 1)
      run(800)
      expect(set.ahead(:v)).to eq(1/4r) # 0.5 s at 120 BPM (was 0: the attack is a node, time x CC 73)
      expect(set.ahead(:w)).to eq(1/8r)
    end

    it 'caps an attack lead at 1 bar unless lead_max: says otherwise' do
      set.track(:slow, lead: :attack) { |c| c.number * c.amp_env(4, 0.1, 1, 0.1) }
      set.track(:slower, lead: :attack, lead_max: 2) { |c| c.number * c.amp_env(5, 0.1, 1, 0.1) }
      set.track(:short, lead: :attack, lead_max: 1.beat) { |c| c.number * c.amp_env(0.25, 0.1, 1, 0.1) }
      set.scene(:all, slow: a1, slower: a1, short: a1)
      session.add(MB::Sound::GraphNode::Constant.new(0, sample_rate: 48000), name: :clock, on: :now)
      set.go(:all, in: 1)
      run(800)
      expect(set.ahead(:slow)).to eq(1r) # 4 s = 2 bars at 120 BPM, capped at 1
      expect(set.ahead(:slower)).to eq(2r) # 5 s capped at 2 bars
      expect(set.ahead(:short)).to eq(1/8r) # under its cap
      expect(set.track_info[:slow]).to include('ahead 2000 ms (attack capped)')
      expect(set.track_info[:short]).not_to include('capped')
      expect { set.track(:q, lead: 1, lead_max: 2) { |c| c.number } }.to raise_error(ArgumentError, /caps an attack lead/)
      expect { set.track(:q, lead: :attack, lead_max: 0) { |c| c.number } }.to raise_error(ArgumentError, /more than 0/)
    end

    it 'nudges notes late (or early) by a fixed time' do
      expect(edges_with(nudge: 10.ms)).to eq([[0, 0], [96480, 48], [108480, 0], [120480, 48], [132480, 0], [144480, 48]])
      expect { set.track(:q, nudge: 3) { |c| c.number } }.to raise_error(ArgumentError, /Length or Duration/)
      expect { set.track(:q, lead: :soon) { |c| c.number } }.to raise_error(ArgumentError, /:attack/)
    end
  end

  describe '#warm_up' do
    # (specs run without YJIT; the rehearsal and exercises run only with it)
    before { allow(MB::Sound::JIT).to receive(:compiling?).and_return(true) }

    it "builds and plays each patch per scene clip in a sandbox, and keeps the root generator's draws" do
      built = []
      set.track(:c) { |c| built << c; MB::Sound.synth(c, voices: 1) { |v| v.hz.saw.rnd * v.amp_env } }
      set.scene(:three, c: a1)
      set.scene(:four, c: b1, a: a1)
      built.clear # (track and scene checked the patch; see Arrangement::PatchCheck)

      MB::Sound.seed(42)
      expected = MB::Sound.with_seed(42) { MB::Sound.next_seed }
      result = set.warm_up
      expect(result.keys).to contain_exactly(:a, :b, :c)
      expect(result.values.map(&:last)).to all(eq(:played))
      expect(built).to eq([a1, a1, b1, b1]) # twice each, to look for shared nodes
      expect(MB::Sound.next_seed).to eq(expected)
      expect(session.players).to be_empty
      expect(session.journal.changes).to be_empty
      expect(transport.position).to eq(0)

      # Already warmed: skipped, unless again
      expect(set.warm_up).to eq({})
      expect(set.warm_up(:c, again: true, play: false).keys).to eq([:c])
      expect(built.length).to eq(6) # a1 and b1 once each

      # A redefined patch is warmed again
      set.track(:c) { |c| built << c; c.tone.saw }
      expect(set.warm_up.keys).to eq([:c])
    end

    it 'only builds patches that reach nodes made outside them, and reads copies of knobs' do
      lfo = 2.hz.lfo
      before_lfo = lfo.sample(10).dup
      cut = within { session.knob(:cut, 500, range: 100..5000, curve: :exp) }
      set.track(:shared) { |c| c.tone.saw * lfo }
      set.track(:knobbed) { |c| c.tone.saw.filter(:lowpass, cutoff: within_knob(:cut)) }
      set.scene(:five, shared: a1, knobbed: b1)

      result = set.warm_up(:shared, :knobbed)
      expect(result[:shared].last).to eq(:built)
      expect(result[:knobbed].last).to eq(:played)
      # Neither the captured node nor the live knob moved
      lfo2 = 2.hz.lfo
      lfo2.sample(10)
      expect(lfo.sample(10)).to eq(lfo2.sample(10))
      expect(cut.next_frame).to eq(0)
      expect(before_lfo.length).to eq(10)
    end

    it 'refuses while something plays' do
      within { set.go(:one) }
      run(800)
      expect { set.warm_up }.to raise_error(RuntimeError, /before anything plays/)
    end

    it 'renders the same with and without it' do
      render = ->(warm) {
        s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
        a = s.arrangement
        MB::Sound.seed(7)
        a.track(:n) { |c| MB::Sound.synth(c, voices: 2) { |v| (v.hz.saw.rnd + MB::Sound.noise * 0.1) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
        a.scene(:x, n: MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop)
        a.scene(:y, n: MB::Sound.seq(MB::Sound::G3).n8.loop)
        a.warm_up if warm
        MB::Sound::Session.with_context(session: s) { a.play_form(MB::Sound::Form.build { x 1; y 1 }, warm_up: false) }
        data = SpecBuffers.join(Array.new(240) { s.process_buffer[0].dup })
        s.close
        data
      }
      plain = render.(false)
      expect(plain.abs.max).to be > 0.1
      expect(render.(true)).to eq(plain)
    end

    it 'runs when a form starts only in an idle realtime session' do
      expect(set).not_to receive(:warm_up)
      within { set.play_form(MB::Sound::Form.build { one 1 }) }
    end

    # kit-live-1 (the maintainer's "Yes, always warm", 2026-11-02): the
    # builds fill caches (wavetables, the TR-909 ROM) a scene would make
    # as it lands, so they run without YJIT too; the rehearsal and the
    # exercises only compile code, so they don't
    it 'runs without YJIT too, building the tracks without rehearsing' do
      allow(MB::Sound::JIT).to receive(:compiling?).and_return(false)
      allow(session).to receive(:realtime?).and_return(true)
      built = []
      set.track(:c) { |c| built << c; MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.rnd * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
      set.scene(:three, c: a1)
      built.clear
      expect(set).to receive(:warm_up).and_call_original
      expect(set).not_to receive(:rehearse)
      expect(set).not_to receive(:warm_exercise)
      expect { within { set.play_form(MB::Sound::Form.build { one 1; three 1 }) } }.to output(
        /Warmed up 3 tracks in \d+\.\d s \(skip with warm_up: false\)/
      ).to_stdout
      expect(built).to eq([a1, a1]) # (twice, to look for shared nodes)
      expect(set.rehearsal).to be_nil
    end

    it 'runs when a form starts with warm_up: true, rehearsing the form, printing one line' do
      expect(set).to receive(:rehearse).and_call_original
      expect { within { set.play_form(MB::Sound::Form.build { one 1; two 1 }, warm_up: true) } }.to output(
        /Warmed up 2 tracks and 2 sections in \d+\.\d s \(skip with warm_up: false\)/
      ).to_stdout
      expect(set.rehearsal).to eq(2)
    end

    # alloc-2: the rehearsal's short sections reach only a synth's first
    # notes, so a form warm-up also plays each self-contained track alone
    # with an exercise of its clip's notes (reused, re-struck, and stolen
    # voices)
    it "plays each self-contained track's exercise with a form, leaving the session and seeds alone" do
      exercised = []
      set.track(:c) { |c| exercised << c; MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.rnd * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
      set.scene(:three, c: a1)
      expect(set).to receive(:warm_exercise).at_least(:once).and_call_original
      MB::Sound.seed(42)
      expected = MB::Sound.with_seed(42) { MB::Sound.next_seed }
      set.warm_up(:c, form: MB::Sound::Form.build { three 1 })

      ex = exercised.max_by { |c| c.events.length } # (the rehearsal builds with a1 after it)
      expect(ex).to be_a(MB::Sound::Sequence::Clip)
      expect(ex.events.length).to eq(MB::Sound::Arrangement::EXERCISE_ROUNDS * a1.values.first(MB::Sound::Arrangement::EXERCISE_NOTES).length)
      expect(ex.values).to eq(a1.values.first(MB::Sound::Arrangement::EXERCISE_NOTES))
      expect(MB::Sound.next_seed).to eq(expected)
      expect(session.players).to be_empty
      expect(transport.position).to eq(0)

      # A patch that can't take the exercise is skipped quietly
      set.track(:picky) { |c| raise 'not this clip' if c.events.length > 4; c.tone.saw }
      set.scene(:four, picky: a1)
      expect { set.warm_up(:picky, form: MB::Sound::Form.build { four 1 }) }.not_to output.to_stderr
      expect(set.exercise_skipped).to eq([:picky])
    end

    it 'names the tracks whose exercise was skipped' do
      set.track(:picky) { |c| raise 'not this clip' if c.events.length > 4; c.tone.saw }
      set.scene(:three, picky: a1)
      expect { within { set.play_form(MB::Sound::Form.build { three 1 }, warm_up: true) } }.to output(
        /Warmed up 3 tracks and 1 section in \d+\.\d s \(skipped picky; skip with warm_up: false\)/
      ).to_stdout
    end

    it 'says how many tracks were only built' do
      lfo = 2.hz.lfo
      set.track(:shared) { |c| c.tone.saw * lfo }
      set.scene(:three, shared: a1)
      expect { within { set.play_form(MB::Sound::Form.build { three 1 }, warm_up: true) } }.to output(
        /Warmed up 3 tracks and 1 section in \d+\.\d s \(1 only built, reaching nodes made outside their patch; skip with warm_up: false\)/
      ).to_stdout
    end

    it 'is skipped with warm_up: false from the console flow' do
      allow(session).to receive(:realtime?).and_return(true)
      expect(set).not_to receive(:warm_up)
      within { MB::Sound.flow(warm_up: false) { one 1 } }
      expect { within { MB::Sound.flow(warm_up: :maybe) { one 1 } } }.to raise_error(ArgumentError, /warm_up: must be/)
    end
  end

  describe '#rehearse' do
    before { allow(MB::Sound::JIT).to receive(:compiling?).and_return(true) }

    it "plays the form's transitions in a sandbox, leaving the session, seeds, and knobs as they were" do
      cut = within { session.knob(:cut, 500, range: 100..5000, curve: :exp) }
      lfo = 2.hz.lfo
      built = Hash.new(0)
      played = Hash.new(0)
      set.track(:c) { |c| built[:c] += 1; (c.number * within_knob(:cut)).proc { |b| played[:c] += 1; b } }
      set.track(:shared) { |c| built[:shared] += 1; (c.tone.saw * lfo).proc { |b| played[:shared] += 1; b } }
      set.scene(:three, c: a1, shared: b1, cut: 2000)
      set.scene(:four, c: b1, a: a1, b: b1)
      built.clear
      within { session.master { |mix| mix.proc { |b| played[:master] += 1; b } } }
      within { session.bus(:verb) { |sig| sig.proc { |b| played[:verb] += 1; b } } }
      session.route(:c, send: { verb: 0.5 })
      form = MB::Sound::Form.build { one 2; three 4, times: 3; four 8 }

      MB::Sound.seed(42)
      expected = MB::Sound.with_seed(42) { MB::Sound.next_seed }
      before_lfo = 2.hz.lfo.sample(10).dup
      journal = session.journal.changes.dup
      set.warm_up(form: form)
      expect(set.rehearsal).to eq(4) # one, three twice (at most), four
      expect(built[:shared]).to eq(2) # built twice to find the shared node, never played
      expect(played[:shared]).to eq(0)
      expect(played[:c]).to be > 0
      expect(played[:master]).to be > 0
      expect(played[:verb]).to be > 0
      expect(MB::Sound.next_seed).to eq(expected)
      expect(lfo.sample(10)).to eq(before_lfo)
      expect(cut.value).to eq(500)
      expect(session.players).to be_empty
      expect(session.journal.changes).to eq(journal)
      expect(transport.position).to eq(0)
      expect(set.playback).to be_nil
    end

    # fixes-17 (a merge train's console run of a demo, 2026-11-22: `start`
    # printed "Scene :weather names :"vinyl/level", which is not a track or
    # knob" for every section, and rehearsed none): a track hash's level:
    # for a track the rehearsal leaves out (only built: it reaches a node
    # made outside its patch) is the track's strip knob, which the sandbox
    # doesn't have
    it 'rehearses scenes and sections that set the level of a track it leaves out' do
      lfo = 2.hz.lfo
      within { session.knob(:"shared/cutoff", 500, range: 100..5000) }
      played = Hash.new(0)
      set.track(:c) { |c| (c.number * 0.1).proc { |b| played[:c] += 1; b } }
      set.track(:shared) { |c| (c.tone.saw * lfo).proc { |b| played[:shared] += 1; b } }
      set.scene(:three, c: a1, shared: { clip: b1, level: 1, cutoff: 900 }, others: :keep)
      set.scene(:four, c: b1, shared: { level: [0, over: 2.bars] }, others: :keep)
      expect(set.scenes[:four].values).to include(:"shared/level")
      form = within { MB::Sound::Form.build { three 2, shared: { level: 0.5 }; four 2, c: { level: 0.7 } } }
      expect(form.sections[:three].knobs).to include(:"shared/level")

      expect { set.warm_up(form: form) }.not_to output.to_stderr
      expect(set.rehearsal).to eq(2)
      expect(played[:c]).to be > 0
      expect(played[:shared]).to eq(0)
      expect(session.players).to be_empty
    end

    # (a scheduled block waits for its graph's warm-up: a riser that starts
    # late in a song held the block up for 0.2 s, though it had played here)
    { true => :known, false => :played }.each do |rehearsed, result|
      it "#{rehearsed ? 'counts what it played as warmed, so nothing is warmed again in the song' : 'leaves the song to warm what starts in it when it is skipped'}" do
        MB::Sound::Session::Warming.forget!
        session.warm_changes = true
        set.track(:rise) { |_c| 300.hz.saw.lp4(700).hp1(90) }
        set.scene(:three, a: a1)
        set.scene(:four, a: b1, rise: a1)
        form = MB::Sound::Form.build { three 1; four 1 }
        set.warm_up(form: form, rehearse: rehearsed)
        within { set.play_form(form, warm_up: false) }
        run(96_000 * 3)
        expect(session.warmed.select { |w| w.name == :rise }.map(&:result)).to eq([result])
      ensure
        MB::Sound::Session::Warming.forget!
      end
    end

    # (started so late in the last section that the rehearsal ended before it
    # was heard, or soon after: 28 ms of compiling where it landed in the song;
    # its sections last 7 sixteenths at 800 frames, the last one 3.5 more)
    { 2 => :known, 10 => :played, 12 => :played }.each do |sixteenths, result|
      it "#{result == :known ? 'counts' : "doesn't count"} what a scene starts #{sixteenths}/16 into the last section as warmed" do
        MB::Sound::Session::Warming.forget!
        session.warm_changes = true
        set.scene(:late) { MB::Sound.after(in: sixteenths.n16) { MB::Sound.bg(:rise, 300.hz.saw.lp4(700).hp1(90)) } }
        form = MB::Sound::Form.build { one 1; late 1 }
        set.warm_up(form: form, rehearse: true)
        within { set.play_form(form, warm_up: false) }
        run(96_000 * 3)
        expect(session.warmed.select { |w| w.name == :rise }.map(&:result)).to eq([result])
      ensure
        MB::Sound::Session::Warming.forget!
      end
    end

    it 'warns and gives up when a scene block raises, leaving the form to play' do
      set.scene(:bad) { raise 'nope' }
      form = MB::Sound::Form.build { one 1; bad 1 }
      expect { set.warm_up(form: form) }.to output(/warm_up: the form's rehearsal stopped \(RuntimeError: nope\)/).to_stderr
      expect(set.rehearsal).to be_nil
      expect(session.players).to be_empty
    end

    it 'refuses while something plays' do
      within { set.go(:one) }
      run(800)
      expect { set.rehearse(MB::Sound::Form.build { one 1 }) }.to raise_error(RuntimeError, /before anything plays/)
    end

    it 'renders the same with and without it' do
      render = ->(warm) {
        s = MB::Sound::Session.new(master_gain: 1, output: MB::Sound::NullOutput.new(channels: 1, sleep: false), transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 1, buffer_size: 800, realtime: false, raise_errors: true)
        a = s.arrangement
        MB::Sound.seed(7)
        a.track(:n) { |c| MB::Sound.synth(c, voices: 2) { |v| (v.hz.saw.rnd + MB::Sound.noise * 0.1) * v.amp_env(0.01, 0.1, 0.5, 0.1) } }
        a.scene(:x, n: MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop)
        a.scene(:y, n: MB::Sound.seq(MB::Sound::G3).n8.loop)
        form = MB::Sound::Form.build { x 1; y 1 }
        a.warm_up(form: form) if warm
        MB::Sound::Session.with_context(session: s) { a.play_form(form, warm_up: false) }
        data = SpecBuffers.join(Array.new(240) { s.process_buffer[0].dup })
        s.close
        data
      }
      plain = render.(false)
      expect(plain.abs.max).to be > 0.1
      expect(render.(true)).to eq(plain)
    end

  end
end
