# An envelope's time is scaled by a GM2 controller (CC 72, 73, 75), read
# through a Tee's branch: a cable there replaces the scaling, branch and
# all, in a voice that was built with the old one (cable-rest-1).
RSpec.describe(MB::Sound::GraphNode::Knob::MemberCable, 'on an envelope time that follows a controller', :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # Blocks of two short notes a bar, the decay controller moving in the
  # rests, with +at+ { block index => proc run at the console }.
  def rests(voices:, plans: true, count: 1150, at: {}, resting: true)
    enabled = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = plans
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run(s) {
      clip = events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 52, 0.4], length: 1r, controls: { cc75: { points: [[0r, 0.5], [1/4r, 0.7], [3/4r, 0.4]] } }).loop
      track(:lead, clip) { |c|
        c.synth(voices: voices, seed: 3) { |v|
          # (the proc keeps the lanes out of lane groups, which never sleep)
          v.hz.saw.lp4(v.env(0.002, 0.1, 0, 0.05).around(500, 2.oct)).proc { |b| b } * v.amp_env(0.002, 0.15, 0.1, 0.05) * 0.3
        }
      }
      bg :lead
    }
    asleep = 0
    out = count.times.map { |i|
      if at[i]
        asleep += 1 if s.container_track(:lead).synths.any? { |y| y.skipped_lanes.length == y.lanes.length }
        run(s, &at[i])
      end
      s.process_buffer.map(&:dup)
    }
    expect(asleep).to eq(at.length) if resting # (each in a rest)
    s.close
    @sessions.delete(s)
    out
  ensure
    MB::Sound::Plan.enabled = enabled
  end

  # (before, the first rest after the landing stopped the track:
  # "BranchDestroyedError: Branch 2 has been destroyed")
  [[1, true], [3, true], [3, false]].each do |voices, plans|
    it "plays on, in step with the controller, through wire, unwire, undo, and redo in rests (#{voices == 1 ? 'one voice' : "#{voices} voices"}#{', plans off' unless plans})" do
      plain = rests(voices: voices, plans: plans)
      [:"lead/amp_env/decay", :"lead/lp4/cutoff/env/decay"].each do |path|
        # (a cable whose amount is 0 changes nothing)
        at = {
          150 => proc { wire path, :velocity, 0 }, 330 => proc { unwire :"#{path}/velocity" }, 520 => proc { undo }, 710 => proc { redo! },
          900 => proc { wire path, :aftertouch, 0 },
        }
        got = rests(voices: voices, plans: plans, at: at)
        diff = got.zip(plain).map { |a, b| a.zip(b).map { |x, y| (x - y).abs.max }.max }
        first = diff.index { |d| d > 0 }
        expect(first).to be_nil, "#{path}: differs from block #{first}, by #{diff.max} at most"
      end
    end
  end

  # (until the plan's rebuild lands, it reads the controller through the
  # old branch and nothing reads the new one, which then stayed behind)
  it 'keeps the controller on time after a cable that landed or left while a note sounds, on one voice' do
    plain = rests(voices: 1)
    [190, 194, 202].each do |on|
      at = { on => proc { wire :"lead/amp_env/decay", :velocity, 0 }, on + 375 => proc { unwire :"lead/amp_env/decay/velocity" } }
      got = rests(voices: 1, at: at, resting: false)
      [(on + 100)...(on + 375), (on + 475)...1150].each do |later|
        expect(later.find { |i| got[i] != plain[i] }).to be_nil, "wired at block #{on}: blocks #{later} differ"
      end
    end
  end

  # (the voice sleeps, its plan not rebuilt yet: the old branch, which
  # that plan reads when a note wakes it, has to keep up too)
  it 'plays a note right that starts before the worker has rebuilt the plan' do
    plain = rests(voices: 3, count: 400)
    MB::Sound::Plan.rebuilds = :background
    held = []
    allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| held << job }
    # (the controller moves at block 375, with the note)
    got = rests(voices: 3, count: 400, at: { 270 => proc { wire :"lead/amp_env/decay", :velocity, 0 } })
    expect(held).not_to be_empty unless containers? # (which rebuild no plan for it)
    expect(got.each_index.find { |i| got[i] != plain[i] }).to be_nil
  end

  # (each held the cable's nodes for as long as the voice lived)
  it 'lets go of the branches of cables taken out, on a voice that never sleeps' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    in_s = ->(&b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&b) } }
    in_s.() {
      track(:held, events([0r, 1/8r, 45, 0.5], length: 1/2r).loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(900) * v.amp_env(0.01, 0.1, 0.5, 0.05, gm: true) } }
      bg :held
    }
    alive = -> { GC.start; ObjectSpace.each_object(MB::Sound::GraphNode::MapNode).count }
    rounds = ->(n) {
      n.times do
        in_s.() { wire :"held/amp_env/decay", :velocity, 0.1 }
        4.times { s.process_buffer }
        in_s.() { unwire :"held/amp_env/decay/velocity" }
        4.times { s.process_buffer }
      end
    }
    rounds.(5)
    before = alive.()
    rounds.(50)
    # (two voices, a map node each a round: 100 when all were held)
    expect(alive.() - before).to be < 20
    # (nor does the build of the track that never plays hold the branches)
    open = s.container_track(:held).synths.flat_map { |syn| (syn.instance_variable_get(:@handovers) || []).compact.map(&:length) }
    expect(open.max || 0).to be <= 2
  ensure
    s&.close
  end

  # (the same with voices that share the controller, every one of them
  # with the cable: once the old branches were gone, the controller itself
  # stayed behind, by what of a buffer the voices had slept)
  it 'keeps the controller on time after a cable that landed as a voice falls asleep inside a buffer, on two voices' do
    render = ->(at) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
      @sessions << s
      run(s) {
        clip = events(
          [0r, 1/16r, 48, 0.9], [3/16r, 1/16r, 72, 0.4], [1/2r, 1/16r, 50, 0.4], [9/16r, 1/16r, 74, 0.6], length: 1r,
          controls: { cc75: { points: [[0r, 0.5], [1/4r, 0.8], [3/4r, 0.3]] }, cc74: { points: [[0r, 0.2], [1/2r, 0.8]] }, pressure: { points: [[0r, 0.0], [7/16r, 0.9], [5/8r, 0.1]] } }
        ).loop
        track(:lead, clip) { |c|
          c.synth(voices: 2) { |v|
            (v.hz.saw.proc { |b| b }.lp4(v.cc(74).at(300..3000), resonance: 0.3) * (v.mod * 0.2 + 0.5) * v.amp_env(0.001, 0.1, 0.0, 0.05) * v.pressure.at(0.2..0.4)).pan(v.mod * 0.5)
          }
        }
        bg :lead
      }
      out = 470.times.map { |i|
        run(s) { wire :"lead/amp_env/decay", :velocity, 0 } if i == at
        s.process_buffer[0].dup
      }
      s.close
      @sessions.delete(s)
      out
    }
    plain = render.call(nil)
    [95, 140, 164].each do |at|
      got = render.call(at)
      first = (187...470).find { |i| (got[i] - plain[i]).abs.max > 1e-4 }
      expect(first).to be_nil, "wired at block #{at}: differs from block #{first}"
    end
  end

  # (a cable's own branches stayed on the list of what a sleeping voice
  # reads once it was unwired: about four seconds on, "Read of Branch 4
  # of 8" overflowed its Tee and stopped the track; and an envelope's
  # sustain or a filter's drive, read through a Tee, kept the unwired
  # cable's nodes, so a second wire found no voice reading the knob)
  it 'plays on for seconds after every knob of the voice was wired, unwired, and wired again' do
    [1, 2].each do |voices|
      plain = rests(voices: voices, count: 1700)
      knobs = %w[lp4/cutoff lp4/resonance lp4/drive lp4/cutoff/env/attack lp4/cutoff/env/sustain amp_env/attack amp_env/decay amp_env/sustain amp_env/release].map { |k| :"lead/#{k}" }
      each = ->(&block) { proc { knobs.each { |k| instance_exec(k, &block) } } }
      got = rests(voices: voices, count: 1700, at: {
        150 => each.call { |k| wire k, :aftertouch, k.to_s.end_with?('cutoff') ? 0.oct : 0 },
        330 => each.call { |k| unwire :"#{k}/aftertouch" },
        520 => each.call { |k| wire k, :aftertouch, k.to_s.end_with?('cutoff') ? 0.oct : 0 },
      })
      diff = got.zip(plain).map { |a, b| a.zip(b).map { |x, y| (x - y).abs.max }.max }
      first = diff.index { |d| d > 1e-6 }
      expect(first).to be_nil, "#{voices} voices: differs from block #{first}, by #{diff.max} at most"
    end
  end

  # A session playing two short notes a bar on track :lead, its voice from
  # the block.
  def two_notes(voices, &voice)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run(s) {
      track(:lead, events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 60, 0.4], length: 1r).loop) { |c| c.synth(voices: voices, seed: 3, &voice) }
      bg :lead
    }
    s
  end

  # (a glide reads its time itself, asleep too; listed on its own as well,
  # the knob was read twice as fast)
  it 'leaves a glide its knob after a cable on its time has come and gone' do
    moved = [false, true].map { |cabled|
      s = two_notes(1) { |v| v.hz.glide(0.02).saw.proc { |b| b } * v.amp_env(0.002, 0.15, 0.3, 0.05) * 0.3 }
      out = 1000.times.map { |i|
        run(s) { wire :"lead/glide/time", :velocity, 0 } if cabled && i == 60
        run(s) { unwire :"lead/glide/time/velocity" } if cabled && i == 120
        run(s) { turn :"lead/glide/time", 0.25, over: 2.bars } if i == 150
        s.process_buffer[0].dup
      }
      s.close
      @sessions.delete(s)
      out
    }
    expect(moved[1].each_index.find { |i| moved[1][i] != moved[0][i] }).to be_nil
  end

  # (the voices built with a cable on kept its map node in their graph
  # once it was unwired, and the next cable went into that one too)
  it 'puts a cable only where the voice reads the knob, in voices built with one that is gone' do
    voice = proc { |v| v.hz.saw.lp4(700).proc { |b| b } * v.amp_env(0.002, 0.15, 0.3, 0.05) * 0.3 }
    s = two_notes(2, &voice)
    steps = {
      60 => proc { wire :"lead/lp4/cutoff", :aftertouch, 0.5.oct }, 120 => proc { track(:lead) { |c| c.synth(voices: 2, seed: 3, &voice) } },
      450 => proc { unwire :"lead/lp4/cutoff/aftertouch" }, 500 => proc { wire :"lead/lp4/cutoff", :aftertouch, 0.5.oct },
    }
    520.times do |i|
      run(s, &steps[i]) if steps[i]
      s.process_buffer
    end
    cable = s.knob_named(:"lead/lp4/cutoff").cables.first
    expect(cable.lanes.map { |l| l.node.class }.uniq).to eq([MB::Sound::GraphNode::FourPole]) unless containers?
    expect(cable.places.length).to be >= 2
    expect(cable.places.map { |l| [l.synth, l.lane] }.uniq.length).to eq(cable.places.length)
  end

  # (on trunk the sleeping voices never read the pressure they share with
  # the one that plays, so it overflowed their branches of its Tee)
  it 'plays an aftertouch cable while one voice holds a note and the others sleep through it, plans off' do
    enabled = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = false
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run(s) {
      clip = events([0r, 5/8r, 48, 0.9], [1/16r, 1/16r, 60, 0.5], [1/8r, 1/16r, 64, 0.5], [13/16r, 1/16r, 60, 0.5], length: 1r, controls: { pressure: { points: [[0r, 0.0], [1/2r, 0.5], [7/8r, 0.1]] } }).loop
      track(:lead, clip) { |c| c.synth(voices: 3) { |v| v.hz.saw.proc { |b| b }.lp4(700) * v.amp_env(0.002, 0.1, 0.5, 0.05) * 0.3 } }
      bg :lead
    }
    out = 900.times.map { |i|
      run(s) { wire :"lead/lp4/cutoff", :aftertouch, 0.3.oct } if i == 100
      s.process_buffer[0].dup
    }
    expect(out[750..770].map { |b| b.abs.max }.max).to be > 0.05
  ensure
    MB::Sound::Plan.enabled = enabled
  end

  # (a build finds its lanes' graphs, plans them, and only then what they
  # read asleep; a cable may land in between, from another thread)
  it 'keeps up with a change that lands while the voices are being built' do
    play = ->(late) {
      MB::Sound.rewind
      clip = MB::Sound.events([0r, 1/16r, 48, 0.9], [1/2r, 1/16r, 52, 0.4], length: 1r, controls: { cc75: { points: [[0r, 0.5], [1/4r, 0.7], [3/4r, 0.4]] } }).loop
      envs = []
      if late
        allow_any_instance_of(MB::Sound::Synth).to receive(:setup_idle_skipping).and_wrap_original { |m, *args|
          envs.each_with_index { |e, i| m.receiver.rewire_lane(i, e) { e.decay = 0.25 } }
          m.call(*args)
        }
      end
      syn = clip.synth(voices: 2, spares: 0) { |v|
        envs << (e = v.amp_env(0.002, late ? 0.1 : 0.25, 0, 0.05))
        v.hz.saw.proc { |b| b }.lp4(v.env(0.002, 0.1, 0, 0.05).around(500, 2.oct)) * e
      }
      out = 1000.times.map { syn.sample(256).dup }
      [out, syn.skipped_lanes.length]
    }
    # (plans hand the lanes the controllers they share themselves)
    enabled = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = false
    late, asleep = play.call(true)
    expect(asleep).to eq(2)
    expect(late).to eq(play.call(false)[0])
  ensure
    MB::Sound::Plan.enabled = enabled
  end

  # Blocks of a track of short notes whose envelope times follow moving
  # controllers, with +at+ { block index => proc run at the console }: the
  # cables have amounts of 0, so they change nothing.
  def controlled(at = {}, count:, notes: [[0r, 48, 0.9], [1/2r, 55, 0.6]], voices: 3, size: 256, decay: [[0r, 0.3], [1/4r, 0.8], [1/2r, 0.2], [3/4r, 0.9]], &voice)
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
    @sessions << s
    run(s) {
      clip = events(*notes.map { |on, note, vel| [on, 1/16r, note, vel] }, length: 1r, controls: {
        cc75: { points: decay }, cc72: { points: [[0r, 0.4], [1/3r, 0.7], [7/8r, 0.45]] },
        cc73: { points: [[0r, 0.6], [1/2r, 0.4]] }, pressure: { points: [[0r, 0.0], [7/16r, 0.9], [5/8r, 0.1]] }
      }).loop
      track(:lead, clip) { |c| c.synth(voices: voices, seed: 3, &voice) }
      bg :lead
    }
    count.times.map { |i|
      at[i]&.then { |op| run(s, &op) }
      s.process_buffer[0].dup
    }
  end

  def expect_unchanged(got, plain, label = nil)
    expect(plain.last(plain.length * 3 / 4).map { |b| b.abs.max }.max).to be > 0.01
    first = got.each_index.find { |i| got[i] != plain[i] }
    expect(first).to be_nil, "#{label}: differs from block #{first}"
  end

  sleeper = proc { |v| v.hz.saw.lp4(v.env(0.001, 0.1, 0, 0.05, gm: true).around(500, 2.oct)).proc { |b| b } * v.amp_env(0.001, 0.1, 0.0, 0.05, gm: true) * 0.3 }

  # (stopped the track, about three seconds after the last: a branch
  # replaced by a cable was kept in step only while its voice slept)
  it 'plays on after many cables on envelope times that follow controllers' do
    at = {
      63 => proc { wire :"lead/lp4/cutoff/env/attack", :velocity, 0 }, 136 => proc { wire :"lead/amp_env/release", :velocity, 0 },
      156 => proc { wire :"lead/amp_env/decay", :velocity, 0 }, 158 => proc { undo; redo! },
      343 => proc { wire :"lead/lp4/cutoff/env/release", :aftertouch, 0 }, 425 => proc { wire :"lead/lp4/cutoff/env/decay", :velocity, 0 },
      625 => proc { wire :"lead/amp_env/decay", :aftertouch, 0 }
    }
    notes = [[0r, 48, 0.9], [3/16r, 72, 0.4], [1/2r, 50, 0.4], [9/16r, 74, 0.6]]
    expect_unchanged(controlled(at, count: 1350, notes: notes, &sleeper), controlled(count: 1350, notes: notes, &sleeper))
  end

  # (the note then began with the controller's value of a block or more
  # before: the new branch was brought up to time only once the rebuilt
  # plan was reading it)
  it 'has the controller on time in a note that starts as a cable lands' do
    voice = proc { |v| v.hz.saw.lp4(900) * v.amp_env(0.002, 0.15, 0.0, 0.05, gm: true) * 0.4 }
    plain = controlled(count: 700, &voice)
    # (the note starts at block 562.5)
    (560..564).each { |on| expect_unchanged(controlled({ on => proc { wire :"lead/amp_env/decay", :velocity, 0 } }, count: 700, &voice), plain, "wired at #{on}") }
  end

  # (played with its controller 7 ms early from the last on: once a Tee has
  # one branch left, that reads the source itself, and the frames others
  # had buffered for it are not still to come)
  it 'has the controller on time after a cable that lands as the one voice falls asleep' do
    voice = proc { |v| v.hz.saw.proc { |b| b }.lp4(900) * v.amp_env(0.001, 0.1, 0.0, 0.05, gm: true) * v.pressure.at(0.2..0.4) }
    opts = { count: 600, voices: 1, size: 512, notes: [[0r, 48, 0.9], [3/16r, 72, 0.4], [1/2r, 50, 0.4], [9/16r, 74, 0.6]] }
    at = {
      38 => proc { wire :"lead/amp_env/release", :velocity, 0 }, 45 => proc { wire :"lead/amp_env/decay", :aftertouch, 0 },
      93 => proc { wire :"lead/amp_env/attack", :velocity, 0 }, 219 => proc { wire :"lead/amp_env/release", :aftertouch, 0 },
      296 => proc { unwire :"lead/amp_env/decay/aftertouch" }, 329 => proc { wire :"lead/amp_env/decay", :aftertouch, 0 }
    }
    expect_unchanged(controlled(at, **opts, &voice), controlled(**opts, &voice))
  end

  # Runs for #controlled: a cable of amount 0 on +path+ at block +on+ (or,
  # with +off+, one there since block 20 taken out), the plan worker held
  # back from then until block +release+.
  def wired_with_late_worker(path, on, release, off: false)
    MB::Sound::Plan.rebuilds = :background
    held = []
    hold = -> { allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| held << job } }
    let_go = -> {
      expect(held).not_to be_empty unless containers? # (which rebuild no plan for it)
      allow(MB::Sound::Plan::Worker).to receive(:submit).and_call_original
      held.each { |job| MB::Sound::Plan::Worker.submit(job) }
    }
    at = { on => proc { hold.call; off ? unwire(:"#{path}/velocity") : wire(path, :velocity, 0) }, release => proc { let_go.call } }
    # (blocks render faster than the worker builds)
    (1..20).each { |i| at[release + i] = proc { sleep 0.01 } }
    if off
      at[20] = proc { wire path, :velocity, 0 }
      (21..30).each { |i| at[i] = proc { sleep 0.01 } }
    end
    at
  end

  # (the controller, which the voices share, stayed behind for good by what
  # of that buffer they had slept)
  it 'has the controller on time after a cable that lands as every voice falls asleep' do
    voice = proc { |v| v.hz.saw.proc { |b| b }.lp4(900) * v.amp_env(0.001, 0.1, 0.0, 0.05, gm: true) * v.pressure.at(0.2..0.4) }
    opts = { count: 500, size: 512, notes: [[0r, 48, 0.9], [3/16r, 72, 0.4], [1/2r, 50, 0.4], [9/16r, 74, 0.6]] }
    plain = controlled(**opts, &voice)
    [266, 326].each { |on| expect_unchanged(controlled(wired_with_late_worker(:"lead/amp_env/decay", on, on + 5), **opts, &voice), plain, "wired at #{on}") }
  end

  # A voice that never sleeps; those that do, falling asleep and waking
  # inside a buffer; and a layer that sleeps while its voice rings on.
  late = {
    never: [3, 256, :"lead/amp_env/decay", proc { |v| v.hz.saw.lp4(500) * v.amp_env(0.002, 0.15, 0.3, 0.05, gm: true) * 0.3 }],
    'one voice' => [1, 256, :"lead/amp_env/decay", sleeper],
    sleepers: [3, 800, :"lead/amp_env/decay", sleeper],
    layer: [1, 800, :"lead/lp4/cutoff/env/decay", proc { |v|
      MB::Sound::GraphNode::SubLane.new(sleeper.call(v), notes: v, wake: ->(e) { e.type != :note_on || e.note > 45 }).outputs[0] + v.hz.sine * v.amp_env(0.01, 0.1, 0.5, 2.5) * 0.1
    }],
  }
  late.each do |label, (voices, size, path, voice)|
    # (the first stopped the Session: the new branch had overflowed)
    it "plays on, the controller on time, when the plan worker is more than a second late (#{label})" do
      block = ->(n) { (n * 256.0 / size).round }
      notes = [[0r, 40, 0.9], [3/16r, 72, 0.4], [1/2r, 43, 0.4], [9/16r, 74, 0.6], [13/16r, 76, 0.8]]
      opts = { count: block.(900), notes: notes, voices: voices, size: size, decay: 64.times.map { |i| [Rational(i, 64), i.even? ? 0.1 : 0.9] } }
      plain = controlled(**opts, &voice)
      # (375 blocks of 256 are 2 s)
      { wire: false, unwire: true }.each do |what, off|
        at = wired_with_late_worker(path, block.(100), block.(475), off: off)
        expect_unchanged(controlled(at, **opts, &voice), plain, "#{label}, #{what}")
      end
    end
  end

  it 'ends as it would without a cable where an input the voices share ends as the cable lands' do
    # (the level ends inside block 469, with every voice)
    voice = -> {
      level = 3.hz.lfo.at(0.4..1.0).for(2.503)
      proc { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.15, 0.2, 0.05, gm: true) * level * 0.3 }
    }
    notes = [[0r, 48, 0.9], [1/4r, 72, 0.4], [7/16r, 50, 0.7], [15/32r, 74, 0.6]]
    plain = controlled(count: 520, notes: notes, &voice.call)
    expect(plain[460..468].map { |b| b.abs.max }.max).to be > 0.004
    expect(plain.last(40).map { |b| b.abs.max }.max).to eq(0)
    [439, 467, 468, 469, 470].each do |on|
      at = { on => proc { wire :"lead/amp_env/decay", :velocity, 0 } }
      expect_unchanged(controlled(at, count: 520, notes: notes, &voice.call), plain, "wired at #{on}")
    end
  end

  it 'plays a new instrument swapped in while a cable is on' do
    swap = proc { track(:lead) { |c| c.synth(voices: 1) { |v| v.hz.square.proc { |b| b } * v.amp_env(0.002, 0.15, 0.1, 0.05) * 0.2 } } }
    out = rests(voices: 1, at: { 150 => proc { wire :"lead/amp_env/decay", :velocity, 0.2 }, 330 => swap })
    peak = ->(range) { out[range].flatten(1).map { |c| c.abs.max }.max }
    expect(peak.(930..960)).to be > 0.01
    expect(peak.(1120..1149)).to be > 0.01
  end
end
