# One LFO that several live cables read, one of them resting meanwhile
# (review of knobs-own-1): it kept its place in the LFO, so it came back late,
# and after a second its first read stopped the player.
RSpec.describe 'live cables that share a source', :aggregate_failures do
  before { MB::Sound.rewind }
  after do
    @session&.close
    MB::Sound.rewind
  end

  # Knobs a and b in one graph, whose output is a - b: 0 while both cables read
  # the LFO at one place.
  def session
    @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    MB::Sound::Session.with_context(session: @session) {
      a, b = %i[a b].map { |n| MB::Sound.knob(n, 0.5, range: 0..1) }
      MB::Sound.bg(:x, a - b)
    }
    @session
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&code) }
  def play(s, n) = n.times.map { s.process_buffer[0].abs.max }

  rests = {
    'muted' => [-> { mute :'b/lfo' }, -> { unmute :'b/lfo' }],
    'unwired, then back with undo' => [-> { unwire :'b/lfo' }, -> { undo }],
    'undone, then redone' => [-> { undo }, -> { redo! }],
  }
  { 'an LFO' => ->(l) { l }, 'what is made from one' => ->(l) { l * 0.5 } }.each do |what, from|
    rests.each do |name, (rest, back)|
      it "plays #{what} in step again after two seconds #{name}" do
        s = session
        lfo = 1.7.hz.lfo
        run(s, -> { wire :a, from.(lfo), 0.3 })
        run(s, -> { wire :b, from.(lfo), 0.3 })
        play(s, 10)
        expect(play(s, 5).max).to be < 1e-6
        run(s, rest)
        play(s, 10)
        expect(play(s, 110).max).to be > 0.03 # (b rests)
        run(s, back)
        play(s, 10) # (its fade)
        expect(play(s, 20).max).to be < 1e-6
      end
    end
  end

  # (inside, a branch waits for the oversampled one beside it on purpose)
  it 'leaves a playing sound that a cable follows as it is, muted and unmuted' do
    # (a plan that fused what the cable reads says so and is made again: not
    # looked at here)
    enabled = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = false
    { oversampled: ->(v) { v.softclip(0.2, 0.5).oversample(4) }, buffered: ->(v) { (v * 1).with_buffer(4096) } }.each do |name, wet|
      out = [false, true].map { |rests|
        MB::Sound.rewind
        s = session
        sound = 110.hz.saw.then { |v| v * 0.5 + wet.(v) * 0.5 }
        run(s, -> { bg :y, sound * 0.3 })
        run(s, -> { wire :b, sound.abs.smooth(0.05), 0.1 })
        s.process_buffer
        run(s, -> { level :x, -120.db })
        play(s, 40)
        cable = :"b/#{s.knob_named(:b).cables[0].name}"
        run(s, -> { mute cable }) if rests
        play(s, 20)
        run(s, -> { unmute cable }) if rests
        r = 20.times.map { s.process_buffer[0].dup }
        s.close
        r
      }
      expect(out[0].zip(out[1]).map { |a, b| (a - b).abs.max }.max).to be < 1e-5, name.to_s
    end
  ensure
    MB::Sound::Plan.enabled = enabled
  end

  it 'plays what was made from a running LFO seconds before it was wired, or waits for a later bar' do
    s = session
    lfo = 1.7.hz.lfo
    half = lfo * 0.5
    run(s, -> { wire :a, lfo, 0.15 })
    play(s, 110)
    s.wire_param(:b, half, 0.3, start_time: s.now.floor + 2)
    play(s, 250)
    expect(play(s, 20).max).to be < 1e-6
  end

  # (the other cable's branch counted as a reader though it rested too, and
  # what `half` is made from stayed behind; so did the branch of a cable that
  # was unwired)
  {
    'its cables rested apart' => [-> { mute :'a/half' }, 12, -> { mute :'b/half' }, 130, -> { unmute :'a/half' }, 20, -> { unmute :'b/half' }],
    'one was wired anew and muted' => [-> { unwire :'b/half' }, 18, :wire, 12, -> { mute :'b/half' }, 12, -> { unmute :'b/half' }],
    'both were unwired apart' => [-> { unwire :'a/half' }, 12, -> { unwire :'b/half' }, 130, -> { undo }, 20, -> { undo }]
  }.each do |name, steps|
    it "plays what is made from an LFO in step after #{name}" do
      s = session
      lfo = 1.7.hz.lfo
      half = (lfo * 0.5).named(:half)
      place = {}
      run(s, -> { bg :l, (lfo * 1e-6).proc { |b| place[:lfo] = b.to_a.last * 1e6; b } })
      run(s, -> { wire :a, half, 0.3 })
      run(s, -> { wire :b, half, 0.3 })
      play(s, 10)
      steps.each do |x|
        case x
        when Integer then play(s, x)
        when :wire then run(s, -> { wire :b, half, 0.3 })
        else run(s, x)
        end
      end
      %i[a b].each do |k|
        c = s.knob_named(k).cables[0]
        allow(c.source).to receive(:sample).and_wrap_original { |m, n| m.call(n).tap { |b| place[k] = b.to_a.last * 2 } }
      end
      play(s, 10)
      %i[a b].each { |k| expect(place[k]).to be_within(1e-3).of(place[:lfo]), "#{k}: #{place}" }
    end
  end

  it 'moves nothing for a cable on no knob' do
    a, b = 1.7.hz.lfo.tee
    cable = MB::Sound::GraphNode::Knob::Cable.new(name: :lfo, source: b, amount: 1, curve: :linear)
    3.times { a.sample(800) }
    cable.catch_up
    expect(b.unread).to eq(2400)
  end

  # (a new track moves to where the cable is before the cable reads the block)
  it 'starts a track and a cable at one place in an LFO' do
    s = session
    count = 0
    ramp = MB::Sound::GraphNode::ProcNode.new(0.constant, sample_rate: 48000) { |b| (Numo::DFloat.new(b.length).seq + count).tap { count += b.length } }
    half = ramp * 1.0
    place = {}
    run(s, -> { bg :l, (ramp * 1e-12).proc { |b| place[:l] = (b.to_a.last * 1e12).round; b } })
    run(s, -> { wire :a, half, 1e-9 })
    allow(s.knob_named(:a).cables[0].source).to receive(:sample).and_wrap_original { |m, n| m.call(n).tap { |b| place[:a] = b.to_a.last.round } }
    play(s, 5)
    expect(place).to eq(l: 3999, a: 3999)
  end

  # (what a knob's cable reads is in no player's graph: the muted track read
  # the LFO no more, and overflowed as it came back; the knob of an untracked
  # one read nothing)
  rests = {
    'the track that reads it muted' => ['mute :p, fade: 0', 'unmute :p, fade: 0'],
    'its track muted, then the cable' => ["mute :k; mute :'k/lp4/cutoff/lfo'", "unmute :'k/lp4/cutoff/lfo'; unmute :k"],
    'both tracks and the cable muted' => ["mute :p, fade: 0; mute :k; mute :'k/lp4/cutoff/lfo'", "unmute :p, fade: 0; unmute :k; unmute :'k/lp4/cutoff/lfo'"],
    'the track with the cable untracked, then back with undo' => ['untrack :k', 'undo'],
  }
  rests.each do |name, (rest, back)|
    it "plays an LFO in step in a track and a cable after two seconds with #{name}" do
      # (a plan that fused the LFO says so as it is wired, and is made again)
      enabled = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = false
      heard = [0.3, 2.0].map { |seconds|
        MB::Sound.rewind
        MB::Sound.seed(1)
        s = @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
        lfo = 1.7.hz.lfo
        # (each place in the LFO, as numbers: p's buffer and the cable's)
        places = {}
        run(s, -> { track(:k, seq(48).loop) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(700) * v.amp_env(0.01, 0.1, 0.5, 0.05) } }; bg :k })
        run(s, -> { bg :p, (lfo * 0.02).proc { |b| places[:p] = b.to_a.last / 0.02; b } })
        play(s, 5)
        run(s, -> { wire :'k/lp4/cutoff', lfo, 1.oct })
        cable = s.knob_named(:'k/lp4/cutoff').cables[0]
        allow(cable.source).to receive(:sample).and_wrap_original { |m, n| m.call(n).tap { |b| places[:cable] = b.to_a.last } }
        play(s, 10)
        MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(rest) }
        play(s, (seconds * 60).round)
        MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(back) }
        play(s, 150) # (untrack's undo starts at the bar)
        s.close
        places
      }
      heard.each { |h| expect(h[:p]).to be_within(1e-4).of(h[:cable]) }
    ensure
      MB::Sound::Plan.enabled = enabled
    end
  end

  # Tracks :p (what is made from the LFO) and :q (the LFO), and :k with a cable
  # from what is made from it.  +place+ gets where each is.
  def three_tracks(place)
    s = @session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, raise_errors: true)
    lfo = 1.7.hz.lfo
    half = lfo * 0.5
    at = ->(name, by) { proc { |b| place[name] = b.to_a.last * by; b } }
    run(s, -> { track(:k, seq(48).loop) { |c| c.synth(voices: 1) { |v| v.hz.saw.lp4(700) * v.amp_env(0.01, 0.1, 0.5, 0.05) } }; bg :k })
    run(s, -> { bg :p, (half * 0.02).proc(&at.(:p, 100)); bg :q, (lfo * 0.02).proc(&at.(:q, 50)) })
    play(s, 5)
    run(s, -> { wire :'k/lp4/cutoff', half, 1.oct })
    play(s, 10)
    s
  end

  context 'with plans off' do
    around do |ex|
      enabled = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = false
      ex.run
    ensure
      MB::Sound::Plan.enabled = enabled
    end

    # (the old sound plays to its bar and reads the cable of a knob that the
    # Session has no more; the muted track read what is behind the cable too,
    # and the LFO ran twice as fast)
    { 'run again without the knob' => -> { track(:k) { |c| c.synth(voices: 1) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) } } },
      'untracked' => -> { untrack :k } }.each do |name, line|
      it "keeps tracks in step while one is muted and the track with the cable is #{name}" do
        s = three_tracks(place = {})
        run(s, -> { mute :p, fade: 0 })
        play(s, 20)
        run(s, line)
        play(s, 200)
        run(s, -> { unmute :p, fade: 0 })
        play(s, 5)
        expect(place[:p]).to be_within(1e-3).of(place[:q])
        expect(s.instance_variable_get(:@left_knobs)).to be_empty
      end
    end

    it 'keeps its list of what a muted track reads in step with an unwired cable' do
      s = three_tracks({})
      run(s, -> { mute :p, fade: 0; mute :q, fade: 0 })
      play(s, 5)
      run(s, -> { unwire s.knob_named(:'k/lp4/cutoff').cables[0].then { |c| :"k/lp4/cutoff/#{c.name}" } })
      expect { s.send(:check_structure!) }.not_to raise_error
      play(s, 2)
      expect { s.send(:check_structure!) }.not_to raise_error
    end

    # (as before cables counted: takes with these lines play the same)
    it 'rests an LFO that only a muted track and a muted cable read' do
      s = three_tracks(place = {})
      run(s, -> { bg :q, 0.constant })
      cable = :"k/lp4/cutoff/#{s.knob_named(:'k/lp4/cutoff').cables[0].name}"
      play(s, 130) # (:q changes on its bar)
      run(s, -> { mute cable })
      play(s, 3)
      was = place[:p]
      run(s, -> { mute :p, fade: 0 })
      play(s, 40)
      run(s, -> { unmute :p, fade: 0 })
      play(s, 1)
      expect(place[:p]).to be_within(0.3).of(was)
    end
  end
end
