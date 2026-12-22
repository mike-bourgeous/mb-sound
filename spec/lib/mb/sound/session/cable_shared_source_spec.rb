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
end
