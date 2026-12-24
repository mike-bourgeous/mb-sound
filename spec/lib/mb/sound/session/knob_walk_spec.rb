# Live knobs M5: a Session looks only at the knobs something woke
# (Session::Knobs#advance_knobs, GraphNode::Knob#wake).  A knob at rest is
# never touched; each thing that can move one wakes it; and what renders is
# bit for bit what looking at every knob each block renders.
RSpec.describe('the knob walk', :aggregate_failures) do
  before do
    @sessions = []
    @walk = MB::Sound::Session::Knobs.walk
  end

  after do
    MB::Sound::Session::Knobs.walk = @walk
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  def session(walk)
    MB::Sound::Session::Knobs.walk = walk
    MB::Sound.rewind
    MB::Sound.seed(3)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 200, raise_errors: true)
    @sessions << s
    s
  end

  def awake(s) = s.instance_variable_get(:@awake_knobs).map(&:name)

  def play(s)
    run(s) {
      knob :a, 0.5, range: 0.0..1.0
      knob :b, 400.0, range: 100.0..4000.0, curve: :exp
      knob :c, 0.25, range: 0.0..1.0
      bg :p, 110.hz.saw.lp4(knob(:b)) * knob(:a) + 220.hz.sine * knob(:c), on: :now
    }
  end

  it 'puts knobs at rest to sleep and never looks at them again' do
    s = session(:woken)
    play(s)
    3.times { s.process_buffer }
    k = s.knobs
    expect(awake(s)).to eq([])
    expect(k.values.map(&:awake?)).to all(be(false))
    k.each_value { |x|
      expect(x).not_to receive(:begin_span)
      expect(x).not_to receive(:end_span)
    }
    20.times { s.process_buffer }
  end

  # What can move a knob: each { name => proc(session, buffer index) }, its
  # setup before the first buffer (:before) and its changes ({ buffer =>
  # proc }).  +wakes+ is the knob each first change wakes.
  walk_moves = {
    'a turn' => { at: { 20 => -> { turn :b, 900 } }, wakes: :b },
    'a ramp and a turn over it' => { at: { 20 => -> { turn :b, 3000, over: 1 }, 40 => -> { turn :b, 200 } }, wakes: :b },
    'a followed LFO, then a turn' => { at: { 20 => -> { turn :a, 3.hz.lfo.at(0.2..0.8) }, 60 => -> { turn :a, 0.4 } }, wakes: :a },
    'a knob following another, which turns' => { at: { 20 => -> { turn :a, :c }, 60 => -> { turn :c, 0.9 } }, wakes: :a },
    'a cable, its undo, and its redo' => { at: { 20 => -> { wire :b, 2.hz.lfo, 1.oct }, 60 => -> { undo }, 90 => -> { redo! } }, wakes: :b },
    'an undone turn' => { at: { 20 => -> { turn :b, 900 }, 60 => -> { undo } }, wakes: :b },
    'a controller' => { at: { 20 => ->(s) { s.knob_named(:b).controller_move(s.frame + 30, 0.0, takeover: :jump) } }, wakes: :b },
    'a controller step' => { at: { 20 => ->(s) { s.knob_named(:a).controller_move(s.frame + 30, nil, delta: 0.1) } }, wakes: :a },
    'a snapshot, recalled and crossfaded' => {
      at: { 5 => -> { snap :one }, 10 => -> { turn :a, 0.1; turn :b, 200 }, 30 => -> { snap :two }, 40 => -> { recall :one }, 80 => -> { xfade :one, :two, 1.0, over: 1 } }, wakes: :b,
    },
    'a knob made while others sleep' => { at: { 20 => -> { knob :d, 0.3, range: 0.0..1.0; bg :q, 330.hz.sine * knob(:d), on: :now }, 50 => -> { turn :d, 0.8 } }, wakes: :d },
  }

  def render(walk, moves, count: 130)
    s = session(walk)
    play(s)
    out = count.times.map { |i|
      m = moves[i]
      run(s) { m.arity == 1 ? instance_exec(s, &m) : instance_exec(&m) } if m
      s.process_buffer.map(&:dup)
    }
    [s, out]
  end

  walk_moves.each do |what, move|
    it "wakes for #{what}, and renders as looking at every knob does" do
      first = move[:at].keys.min
      s, = render(:woken, move[:at], count: first)
      expect(s.knob_named(move[:wakes])&.awake?).to be_falsey
      m = move[:at].values.first
      m = move[:at][10] if what.start_with?('a snapshot')
      run(s) { m.arity == 1 ? instance_exec(s, &m) : instance_exec(&m) }
      # (a turn lands with the next buffer; a controller wakes at once)
      s.process_buffer
      expect(s.knob_named(move[:wakes]).awake?).to be(true) unless s.knob_named(move[:wakes]).resting?

      _, all = render(:all, move[:at])
      _, woken = render(:woken, move[:at])
      _, checked = render(:check, move[:at])
      expect(all.flatten(1).map { |c| c.abs.max }.max).to be > 0.05
      expect(woken).to eq(all)
      expect(checked).to eq(all)
      expect(all[first..]).not_to eq(render(:all, {})[1][first..])
    end
  end

  it 'wakes a knob a member cable follows, and for learning and listening' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:b)
    expect(k.awake?).to be(false)
    k.follows_begin(Struct.new(:n) { def fused?(_f) = (self.n -= 1) <= 0 }.new(3))
    s.process_buffer
    expect(awake(s)).to eq([:b])
    4.times { s.process_buffer }
    expect(awake(s)).to eq([])

    k.listen(MB::Sound::MIDI::Stream.new(MIDIListSource.new))
    s.process_buffer
    expect(awake(s)).to eq([:b])
    k.learn
    s.process_buffer
    expect(awake(s)).to eq([:b])
    k.cc = nil
    k.listen(nil)
    2.times { s.process_buffer }
    expect(awake(s)).to eq([])
  end

  it 'keeps the walk right across drops, undo, and clear_set' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:c)
    dropped = s.drop_knobs([:c])
    expect(dropped.keys).to eq([:c])
    k.set(0.7, frame: s.frame) # (moved while out of the set)
    s.process_buffer
    expect(awake(s)).to eq([])
    s.put_back_knob(:c, k, [])
    s.process_buffer
    expect(k.value).to be > 0.25
    20.times { s.process_buffer }
    expect(k.value).to eq(0.7)
    expect(awake(s)).to eq([])

    run(s) { clear_set }
    3.times { s.process_buffer }
    expect(s.knobs).to eq({})
    run(s) { undo }
    3.times { s.process_buffer }
    run(s) { turn :a, 0.9 }
    s.process_buffer
    expect(awake(s)).to eq([:a])
  end

  # (the adversarial review of this change, finding 1: the end of the span
  # listed the knobs again, so one taken out meanwhile kept "read me in C")
  it 'lets a knob taken out of the Session in the middle of a block move on in the graph still playing it' do
    %i[woken all].each do |walk|
      s = session(walk)
      play(s)
      3.times { s.process_buffer }
      k = s.knob_named(:a)
      k.set(0.0, frame: s.frame + 1000, smooth: 0) # (waiting: awake, and holding meanwhile)
      s.process_buffer
      gone = false
      allow(s).to receive(:end_knob_spans).and_wrap_original { |m| s.drop_knobs([:a]) unless gone; gone = true; m.call }
      12.times { s.process_buffer }
      expect(k.plan_param_state[0]).to eq(0), "#{walk}: still read in C"
      expect(k.value).to eq(0.0), walk.to_s
    end
  end

  # (review 3: the list made again emptied the queue, and a knob woken and
  # taken out between two blocks was in neither)
  it 'lands a turn whose knob leaves the Session before the next block' do
    %i[woken all].each do |walk|
      s = session(walk)
      play(s)
      3.times { s.process_buffer }
      k = s.knob_named(:a)
      expect(k.plan_param_state[0]).to eq(1), walk.to_s # (at rest: plans read it in C)
      k.set(0.9, frame: s.frame, smooth: 0)
      s.drop_knobs([:a])
      run(s) { knob :later, 0.5 } # (the list is made again)
      20.times { s.process_buffer }
      expect(k.value).to eq(0.9), walk.to_s
      expect(k.plan_param_state[0]).to eq(0), "#{walk}: still read in C"
    end
  end

  it 'lets the only knob go the same way, and keeps no knobs once there are none' do
    s = session(:woken)
    run(s) { knob :a, 0.5, range: 0.0..1.0; bg :p, 110.hz.sine * knob(:a), on: :now }
    3.times { s.process_buffer }
    k = s.knob_named(:a)
    k.set(0.0, frame: s.frame + 1000, smooth: 0)
    s.process_buffer
    allow(s).to receive(:end_knob_spans).and_wrap_original { |m| s.drop_knobs([:a]) if s.knobs.key?(:a); m.call }
    12.times { s.process_buffer }
    expect(k.plan_param_state[0]).to eq(0)
    expect(k.value).to eq(0.0)
    expect(awake(s)).to eq([])
    expect(s.instance_variable_get(:@walked_knobs)).to be_nil
  end

  it 'finds a knob renamed while it sleeps, woken in the middle of the rename' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:a)
    names = s.instance_variable_get(:@names)
    allow(names).to receive(:release).and_wrap_original { |m, *a|
      s.process_buffer
      k.controller_move(s.frame, 0.9, takeover: :jump)
      s.process_buffer
      m.call(*a)
    }
    s.send(:rename_knob, k, :z)
    20.times { s.process_buffer }
    expect(k.value).to be_within(1e-9).of(0.9)
    expect(awake(s)).to eq([])
  end

  it 'moves a knob that another one\'s source turns on the block the full walk does' do
    render_spied = lambda { |walk, first, second|
      s = session(walk)
      run(s) { knob first, 0.5, range: 0.0..1.0, smooth: 0; knob second, 0.5, range: 0.0..1.0, smooth: 0 }
      a = s.knob_named(:a)
      b = s.knob_named(:b)
      run(s) { bg :p, 110.hz.saw * knob(:a) + 220.hz.sine * knob(:b), on: :now }
      3.times { s.process_buffer }
      n = 0
      src = 2.hz.lfo.at(0.2..0.8).spy { |_| n += 1; b.set(0.1 * (n % 9), frame: s.frame) }
      a.follow(src, frame: s.frame)
      30.times.map { s.process_buffer.map(&:dup) }
    }
    [%i[a b], %i[b a]].each { |o| expect(render_spied.(:woken, *o)).to eq(render_spied.(:all, *o)), o.inspect }
  end

  it 'decides to sleep under the knob\'s lock, so a wake at that moment waits and is kept' do
    s = session(:woken)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:a)
    k.set(0.7, frame: s.frame, smooth: 0)
    t = nil
    k.define_singleton_method(:resting?) do
      r = super()
      if r && t.nil?
        t = Thread.new { controller_move(0, 0.2, takeover: :jump) }
        Thread.pass until t.stop? # (waiting for the lock, or done without it)
      end
      r
    end
    s.process_buffer
    t.join
    expect(k.awake?).to be(true)
    20.times { s.process_buffer }
    expect(k.value).to be_within(1e-9).of(0.2)
  end

  it 'loses no wake from another thread' do
    s = session(:check)
    play(s)
    ks = %i[a b c].map { |n| s.knob_named(n) }
    stop = false
    t = Thread.new {
      i = 0
      until stop
        i += 1
        ks[i % 3].controller_move(0, (i % 7) / 7.0, takeover: :jump)
        Thread.pass
      end
      i
    }
    300.times { s.process_buffer; Thread.pass }
    stop = true
    expect(t.value).to be > 100
    ks.each_with_index { |k, i| k.controller_move(0, 0.25 * (i + 1), takeover: :jump) }
    30.times { s.process_buffer }
    expect(ks.map { |k| k.spec.position(k.value).round(6) }).to eq([0.25, 0.5, 0.75])
    expect(awake(s)).to eq([])
  end

  it 'fails in check mode when something moves a knob without waking it' do
    s = session(:check)
    play(s)
    3.times { s.process_buffer }
    k = s.knob_named(:a)
    k.instance_variable_get(:@pending) << MB::Sound::GraphNode::Knob::Hold.new(s.frame, 0.1)
    expect { s.process_buffer }.to raise_error(/:a doesn't rest but sleeps/)
  end

  # (knob-cost-1: every cell of a track being built had the render thread list
  # and sort every knob of the set again)
  describe 'without a list of every knob' do
    let(:l) { MB::Sound::L.inst }

    def notes = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop

    # What the walk is, listed anew: the knobs awake, in order.
    def listed(s) = s.instance_variable_get(:@knob_lock).synchronize { s.send(:walked_knobs) }.select(&:awake?)

    it 'lists none while a track builds and lands' do
      s = session(:woken)
      i = l
      n = notes
      run(s) { track :a, n, i.acid; bg :a, on: :now }
      3.times { s.process_buffer }
      expect(s).not_to receive(:walked_knobs)
      run(s) { track :b, n, i.init; bg :b, on: :now }
      5.times { s.knobs_changed!; s.process_buffer }
      # (the walk is what it would be, seen without asking for it)
      expect(s.instance_variable_get(:@awake_knobs)).to all(be_awake)
      expect(s.knob_named(:"b/cutoff")).not_to be_awake # (it came, was heard of, and went to sleep)
    end

    it 'counts a landing in the walk, and not a sound nobody has yet' do
      s = session(:woken)
      play(s)
      s.process_buffer
      sound = MB::Sound::Session::Container.allocate
      table = {}
      allow(sound).to receive_messages(table: table, name: :z)
      n = s.walk_generation
      g = s.knob_generation
      s.own_knob(MB::Sound::GraphNode::Knob.new(:"z/x", 0.5, session: s, frame: s.frame), sound)
      expect(s.walk_generation).to eq(n)
      expect(s.knob_generation).to be > g
      run(s) { knob :more, 0.1 }
      expect(s.walk_generation).to be > n
    end

    # (its review: a pane that listed the knobs as the count moved kept the
    # old sound's as the new count's until the next change)
    it 'counts a landing only once the names mean the new sound' do
      s = session(:woken)
      a, b = l.acid, l.house_bass
      n = notes
      run(s) { track :a, n, a; bg :a, on: :now }
      3.times { s.process_buffer }
      seen = []
      landings = []
      s.define_singleton_method(:change_walk) { |*k, &blk| super(*k, &blk).tap { seen << @heard_sounds[:a] } }
      s.define_singleton_method(:sounds_changed!) {
        was = heard_sound(:a)
        seen.clear
        super().tap { landings << seen.dup unless heard_sound(:a).equal?(was) }
      }
      run(s) { track :a, n, b }
      500.times { s.process_buffer } # (its bar)
      expect(landings.length).to eq(1)
      expect(landings[0]).to all(equal(s.heard_sound(:a)))
      expect(landings[0]).not_to be_empty
    end

    # Random lines of an evening, a block or a few between them: after each
    # block the knobs walked are those a list made anew has, in its order, and
    # the sound is that of looking at every knob.
    seeds = ENV['KNOB_WALK_SEEDS'] ? Range.new(*ENV['KNOB_WALK_SEEDS'].split('..').map(&:to_i)) : 1..4
    seeds.each do |seed|
      it "walks what a new list has through random lines (seed #{seed})" do
        play_lines = ->(walk) {
          s = session(walk)
          rng = Random.new(seed)
          said = []
          insts = [l.acid, l.init, l.house_bass]
          n = notes
          run(s) { track :a, n, insts[0]; track :b, n, insts[1]; bg :a, on: :now; bg :b, on: :now }
          out = []
          30.times do
            line = %i[inst inst turn turn wire undo undo redo knob drop mute untrack move patch].sample(random: rng)
            t = %i[a b c].sample(random: rng)
            x = rng.rand
            i = insts.sample(random: rng)
            said << [line, t, x.round(2)]
            begin
              run(s) {
                case line
                when :inst then track t, n, i; bg t, on: (x < 0.5 ? :now : :beat)
                when :turn then turn :"#{t}/cutoff", 200 + 3000 * x, over: (x < 0.5 ? 0.1 : nil)
                when :wire then wire :"#{t}/cutoff", (1 + x * 5).hz.lfo, 1.oct
                when :undo then undo
                when :redo then redo!
                when :knob then knob :"k#{(x * 4).to_i}", x
                when :drop then s.drop_knobs([:"#{t}/cutoff"])
                when :mute then x < 0.5 ? mute(t) : unmute(t)
                when :untrack then untrack t
                when :move then s.knob_named(:"#{t}/cutoff")&.controller_move(s.frame + 50, x, takeover: :jump)
                when :patch then track(t, n) { |v| v.tone.saw.lp4(knob(:"#{t}/cut", 500 + x, range: 100..5000)) }
                end
              }
            rescue ArgumentError, KeyError, RuntimeError => e
              raise if e.message.include?('knob walk')
              said << e.class # (a line that is refused, the same in every walk)
            end
            rng.rand(1..6).times {
              out << s.process_buffer.map(&:dup)
              next unless walk == :woken
              # (one whose sound ended with this block is let go of in the next)
              here = s.instance_variable_get(:@awake_knobs).select { |k| s.send(:walked?, k) }
              expect(here.map(&:name)).to eq(listed(s).map(&:name)), said.inspect
            }
          end
          [out, said]
        }
        all, lines = play_lines.(:all)
        woken, same = play_lines.(:woken)
        expect(same).to eq(lines)
        expect(all.flatten(1).map { |c| c.abs.max }.max).to be > 0.01
        expect(woken == all).to be(true), lines.inspect
      end
    end
  end
end
