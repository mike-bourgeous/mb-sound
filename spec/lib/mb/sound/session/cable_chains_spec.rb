# Several live cables on one parameter (two-cables-1).  A per-note cable
# (GraphNode::Knob::MemberCable) is a map node in every voice, and the
# cables on one knob nest.  Taking one out put the knob in its place and so
# dropped every cable inside it: `unwire` of the first of two silenced the
# second, still listed, for good; and two cables built for the same later
# bar each took the other's place.
#
# The sweep: whatever was wired, unwired, muted, turned, undone, and redone
# in whatever order, a voice plays what the cables still listed play written
# in code, bit for bit (every source holds still here, so when a cable
# landed can't be heard).
RSpec.describe('several cables on one knob', :aggregate_failures) do
  before do
    @sessions = []
    @rebuilds = MB::Sound::Plan.rebuilds
    MB::Sound::Plan.rebuilds = :next_span
    @written = {}
  end

  after do
    MB::Sound::Plan.rebuilds = @rebuilds
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # Where a cable goes: [its path, the parameter's number, the voice, each
  # source's amount, the amount's unit]
  CABLE_OCTAVES = { velocity: 0.7, keytrack: 0.45, aftertouch: 0.9, lfo: 0.6 }.freeze
  CABLE_AMOUNTS = { velocity: 0.3, keytrack: 0.2, aftertouch: 0.25, lfo: 0.35 }.freeze
  CABLE_PLACES = {
    cutoff: [:"lead/lp4/cutoff", 600.0, ->(v, x) { v.hz.saw.lp4(x) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, CABLE_OCTAVES, :oct],
    # (inside a cable the code wrote)
    inside_written: [:"lead/lp4/cutoff", 600.0, ->(v, x) { v.hz.saw.lp4(v.env(0.01, 0.05, 0.3, 0.02).around(x, 1.oct)) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, CABLE_OCTAVES, :oct],
    stereo: [:"lead/lp4/cutoff", 600.0, ->(v, x) { v.hz.saw.stereo.lp4(x) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, CABLE_OCTAVES, :oct],
    resonance: [:"lead/lp4/resonance", 0.2, ->(v, x) { v.hz.saw.lp4(900, resonance: x) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, CABLE_AMOUNTS, nil],
    base: [:"lead/around/base", 0.3, ->(v, x) { v.hz.saw * 0.5.constant.around(x, 0.1) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, CABLE_AMOUNTS, nil],
    # (an envelope keeps its time itself and reads it through a node of its own)
    decay: [:"lead/amp_env/decay", 0.06, ->(v, x) { v.hz.saw.lp4(900) * v.amp_env(0.005, x, 0.1, 0.02) }, { velocity: 0.05, keytrack: -0.02, aftertouch: 0.04, lfo: 0.03 }, nil],
  }.freeze

  # A filter's plain input, which gets a strip with a level as the voice is
  # adopted (the code has nowhere to write a cable on it).
  CABLE_LONE_LEVEL = [:"lead/lp4/input/saw.level", 1.0, ->(v, _) { v.hz.saw.lp4(900) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, CABLE_AMOUNTS, nil].freeze

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # The last pass of the clip (47 blocks of +count+) of a render in which every op of +ops+
  # ({ block => [[op, source], ...] }) ran before its block, with the
  # +written+ sources' cables in the code.
  def play(place, ops, voices:, written: [], count: 200)
    path, base, voice, amounts, unit = CABLE_PLACES.fetch(place, CABLE_LONE_LEVEL)
    amount = ->(w) { unit ? amounts[w].oct : amounts[w] }
    lfo = -> { 0.5.constant.named('lfo') }
    MB::Sound.rewind
    MB::Sound.seed(1)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    build = ->(c) {
      c.synth(voices: voices, seed: 3) { |v|
        # (an LFO moves the knob itself, so it is innermost)
        x = written.include?(:lfo) ? lfo.().around(base, amount.(:lfo)) : base
        (written - [:lfo]).reverse_each { |w| x = v.public_send(w).around(x, amount.(w)) }
        voice.(v, x) * 0.3
      }
    }
    run(s) {
      notes = Array.new(voices) { |i| [i * 1/32r, 1/32r, 40, 0.8] }
      clip = events(*notes, length: 1/8r, controls: { pressure: { points: [[0r, 0.6], [1/16r, 0.6]] } }).loop
      track(:lead, clip, &build)
      bg :lead
    }
    out = Array.new(count) { |i|
      ops.fetch(i, []).each do |op, w|
        cable = :"#{path}/#{w}"
        run(s) {
          case op
          when :wire then wire path, w == :lfo ? lfo.() : w, amount.(w)
          when :wire_later then at_bar(1.25) { wire path, w == :lfo ? lfo.() : w, amount.(w) }
          when :unwire then unwire cable
          when :mute then mute cable
          when :unmute then unmute cable
          when :zero then turn :"#{cable}.amount", 0
          when :back then turn :"#{cable}.amount", amounts[w]
          when :undo then undo
          when :redo then redo!
          when :compare then compare :lead
          when :revert then revert :lead
          when :rebuild then track(:lead, &build)
          # (the MOD page's push and SHIFT + push run these lines)
          when :surface_unwire, :surface_mute
            side = MB::Sound::Surface::SessionSide.new(s)
            c = side.cables(:lead).find { |x| x.path == cable }
            side.run("#{op == :surface_mute ? 'mute' : 'unwire'} #{c.path.inspect}")
          end
        }
      end
      s.process_buffer.first.dup
    }
    s.close
    @sessions.delete(s)
    out.last(47)
  end

  # What +ops+ leaves playing sounds like the cables +want+ written in code.
  def expect_cables(place, ops, want, voices:, label:, count: 200)
    got = play(place, ops, voices: voices, count: count)
    ref = (@written[[place, voices, want, count]] ||= play(place, {}, voices: voices, written: want, count: count))
    peak = ref.map { |b| b.abs.max }.max
    diff = got.zip(ref).map { |x, y| (x - y).abs.max }.max
    # (an LFO's cable takes the knob's own path: the same arithmetic in other steps)
    limit = want.include?(:lfo) || ops.values.flatten.include?(:lfo) ? peak * 1e-3 : 0
    expect(diff).to be <= limit, "#{place}, #{voices} voices, #{label}: #{diff} off the cables #{want} written in code"
  end

  # What can happen to two cables: { what => [ops, the ones left] }.
  def pair(a, b)
    w = { 10 => [[:wire, a]], 14 => [[:wire, b]] }
    with = ->(want, **ops) { [w.merge(ops.to_h { |k, v| [k.to_s.delete_prefix('b').to_i, v] }), want] }
    {
      'both' => with.([a, b]),
      'first unwired' => with.([b], b40: [[:unwire, a]]),
      'second unwired' => with.([a], b40: [[:unwire, b]]),
      'both unwired in one block' => with.([], b40: [[:unwire, a], [:unwire, b]]),
      'first muted' => with.([b], b40: [[:mute, a]]),
      'second muted, first unwired, second unmuted' => with.([b], b40: [[:mute, b]], b50: [[:unwire, a]], b60: [[:unmute, b]]),
      'first unwired, undone' => with.([a, b], b40: [[:unwire, a]], b50: [[:undo]]),
      'second unwired, undone' => with.([a, b], b40: [[:unwire, b]], b50: [[:undo]]),
      'first unwired, undone, redone' => with.([b], b40: [[:unwire, a]], b50: [[:undo]], b60: [[:redo]]),
      'first unwired, undone, second unwired' => with.([a], b40: [[:unwire, a]], b50: [[:undo]], b60: [[:unwire, b]]),
      'both undone and redone' => with.([a, b], b40: [[:undo]], b50: [[:undo]], b60: [[:redo]], b70: [[:redo]]),
      'first wired again' => with.([b, a], b40: [[:unwire, a]], b60: [[:wire, a]]),
      'first amount to 0' => with.([b], b40: [[:zero, a]]),
      'first unwired, second amount to 0 and back' => with.([b], b40: [[:unwire, a]], b50: [[:zero, b]], b60: [[:back, b]]),
      'compared and back' => with.([a, b], b40: [[:compare]], b50: [[:compare]]),
      'reverted, undone' => with.([a, b], b40: [[:revert]], b50: [[:undo]]),
      'both from one line' => [{ 10 => [[:wire, a], [:wire, b]], 40 => [[:unwire, a]] }, [b]],
      'both for a later bar' => [{ 10 => [[:wire_later, a], [:wire_later, b]] }, [a, b]],
      'second for a later bar, first unwired before it' => [{ 10 => [[:wire, a], [:wire_later, b]], 40 => [[:unwire, a]] }, [b]],
      'first unwired on the surface' => with.([b], b40: [[:surface_unwire, a]]),
      'first muted on the surface' => with.([b], b40: [[:surface_mute, a]]),
    }
  end

  # The same around a run of the track's code again, which lands on the
  # next bar, block 375 (CABLE_REBUILT_BLOCKS blocks in all).
  CABLE_REBUILT_BLOCKS = 560
  def rebuilt(a, b)
    {
      'first, rebuilt, second' => [{ 10 => [[:wire, a]], 40 => [[:rebuild]], 400 => [[:wire, b]] }, [a, b]],
      'both, first unwired, rebuilt' => [{ 10 => [[:wire, a]], 14 => [[:wire, b]], 40 => [[:unwire, a]], 50 => [[:rebuild]] }, [b]],
      'both, rebuilt, first unwired' => [{ 10 => [[:wire, a]], 14 => [[:wire, b]], 40 => [[:rebuild]], 400 => [[:unwire, a]] }, [b]],
      'both, rebuilt, first unwired, undone' => [{ 10 => [[:wire, a]], 14 => [[:wire, b]], 40 => [[:rebuild]], 400 => [[:unwire, a]], 410 => [[:undo]] }, [a, b]],
      # (it lands between the new voices' build and theirs)
      'first, second for later, rebuilt meanwhile' => [{ 10 => [[:wire, a], [:wire_later, b]], 40 => [[:rebuild]] }, [a, b]],
    }
  end

  # The same for three.
  def triple(a, b, c)
    w = { 10 => [[:wire, a]], 14 => [[:wire, b]], 18 => [[:wire, c]] }
    {
      'all' => [w, [a, b, c]],
      'first unwired' => [w.merge(40 => [[:unwire, a]]), [b, c]],
      'second unwired' => [w.merge(40 => [[:unwire, b]]), [a, c]],
      'third unwired' => [w.merge(40 => [[:unwire, c]]), [a, b]],
      'first, then second unwired' => [w.merge(40 => [[:unwire, a]], 50 => [[:unwire, b]]), [c]],
      'second, then first unwired' => [w.merge(40 => [[:unwire, b]], 50 => [[:unwire, a]]), [c]],
      'first and third unwired in one block' => [w.merge(40 => [[:unwire, a], [:unwire, c]]), [b]],
      'second unwired, undone' => [w.merge(40 => [[:unwire, b]], 50 => [[:undo]]), [a, b, c]],
      'first and second unwired, both undone' => [w.merge(40 => [[:unwire, a]], 50 => [[:unwire, b]], 60 => [[:undo]], 70 => [[:undo]]), [a, b, c]],
      'all undone and redone' => [w.merge(40 => [[:undo]] * 3, 60 => [[:redo]] * 3), [a, b, c]],
    }
  end

  it 'leaves one playing when the other is taken out, muted, or undone' do
    pair(:velocity, :aftertouch).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: 2, label: label) }
  end

  # (each of the others compares one unit, where the order is rounding)
  it 'nests the first wired around the others, which octaves over hertz let hear' do
    render = lambda { |x, wires = nil|
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) { track(:lead, seq(72).n8.loop) { |c| c.synth(voices: 1, seed: 3) { |v| v.hz.saw.lp4(x.(v)) * v.amp_env(0.01, 0.1, 0.6, 0.1) } }; bg :lead }
      run(s, &wires) if wires
      Array.new(120) { s.process_buffer.first.dup }.last(80)
    }
    live = render.(->(_) { 600.0 }, ->(*) { wire :"lead/lp4/cutoff", :velocity, 1.oct; wire :"lead/lp4/cutoff", :keytrack, 1500 })
    expect(live).to eq(render.(->(v) { v.velocity.around(v.keytrack.around(600.0, 1500), 1.oct) }))
    expect(live).not_to eq(render.(->(v) { v.keytrack.around(v.velocity.around(600.0, 1.oct), 1500) }))
  end

  # (the voices are built with the cables on them; each then has their map
  # nodes in the graph it was built with, where the next cable took them
  # for one more place that reads the knob, and landed twice)
  it 'plays each cable once in voices built with some of them' do
    rebuilt(:velocity, :aftertouch).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: 2, label: label, count: CABLE_REBUILT_BLOCKS) }
  end

  it 'plays them after a re-run on the level of the one oscillator in a filter' do
    wires = { 10 => [[:wire, :velocity]], 14 => [[:wire, :aftertouch]] }
    want = play(:lone_level, wires, voices: 1, count: CABLE_REBUILT_BLOCKS)
    expect(play(:lone_level, {}, voices: 1, count: CABLE_REBUILT_BLOCKS)).not_to eq(want)
    expect(play(:lone_level, wires.merge(40 => [[:rebuild]]), voices: 1, count: CABLE_REBUILT_BLOCKS)).to eq(want)
  end

  it 'keeps the amount of a cable that waits for its bar while the code is run again' do
    ops = { 10 => [[:wire_later, :aftertouch]], 40 => [[:rebuild]], 400 => [[:zero, :aftertouch]] }
    expect_cables(:cutoff, ops, [], voices: 1, label: 'turned to 0', count: CABLE_REBUILT_BLOCKS)
  end

  # (each voice built later still got its lanes, and each lane's amount cost
  # time in every block, for as long as undo or redo! remembered it)
  it 'forgets a cable that waits for its bar once it is canceled, fails, or lands', map_nodes: 'the lanes built for it' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    path = :"lead/amp_env/decay"
    code = proc { track(:lead) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) } } }
    run(s) { track(:lead, seq(MB::Sound::C3).loop) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) } }; bg :lead }
    4.times { s.process_buffer }
    k = s.knob_named(path)
    later = -> { s.wire_param(path, :velocity, 0.2, start_time: 2r) }
    readers = -> { (s.knob_named(:"#{path}/velocity.amount").instance_variable_get(:@state_mirrors) || []).length }

    later.()
    expect(k.waiting_cables.length).to eq(1)
    expect(readers.()).to be > 0
    run(s) { undo }
    expect(k.waiting_cables).to be_empty
    expect(readers.()).to eq(0)
    run(s, &code)
    4.times { s.process_buffer }
    expect(readers.()).to eq(0)
    # (those of the graphs that play or that undo holds; a line's check has
    # built others, which may be collected or not)
    held_here = s.send(:held_synths)
    streams = s.container_track(:lead).synths.select { |syn| held_here.key?(syn) }.flat_map(&:lanes)
    expect(streams.length).to be >= 4

    # (a `cancel` and its undo: it waits again, for the voices there are now)
    later.()
    s.cancel_queued(path, kind: :wire_param)
    expect([k.waiting_cables.length, readers.()]).to eq([0, 0])
    run(s) { undo }
    expect(k.waiting_cables.length).to eq(1)
    prepared = k.waiting_cables[0].instance_variable_get(:@prepared).map(&:stream)
    expect(streams.reject { |l| prepared.any? { |x| x.equal?(l) } }).to be_empty
    expect(readers.()).to eq(prepared.length)

    # (that one canceled in its turn)
    run(s) { redo! }
    expect([k.waiting_cables.length, readers.()]).to eq([0, 0])
    run(s) { undo }
    expect(k.waiting_cables.length).to eq(1)

    # (a line that fails after its cable was prepared)
    allow(s).to receive(:land_cable).and_raise(ArgumentError, 'no')
    held = readers.()
    expect { later.() }.to raise_error(ArgumentError, 'no')
    expect([k.waiting_cables.length, readers.()]).to eq([1, held])
    allow(s).to receive(:land_cable).and_call_original

    # (a second one, refused by a voice as it lands)
    later.()
    expect(k.waiting_cables.length).to eq(2)
    asked = 0
    allow_any_instance_of(MB::Sound::GraphNode::Knob::Reader).to receive(:follow!).and_wrap_original do |original, node|
      raise ArgumentError, 'refused' if node.live_cable.name == :'velocity[1]' && (asked += 1) == 3

      original.call(node)
    end
    expect { 800.times { s.process_buffer } }.to output(/refused/).to_stderr
    expect(k.cables.length).to eq(1)
    expect(k.waiting_cables).to be_empty
    expect(readers.()).to eq(k.cables[0].lanes.length)
  end

  # (it was prepared as it was issued again, for no voices or for a build
  # that doesn't play: listed, and moving nothing)
  it 'lands in the voices that play when it was issued again before they came back' do
    path = :"lead/lp4/cutoff"
    code = proc { track(:lead) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(500) * v.amp_env(0.01, 0.1, 0.5, 0.05) * 0.3 } } }
    render = ->(cancel, rerun) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) { track(:lead, seq(MB::Sound::C3).n8.loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(500) * v.amp_env(0.01, 0.1, 0.5, 0.05) * 0.3 } }; bg :lead }
      back = -> { run(s) { undo } }
      steps = {
        20 => -> { s.wire_param(path, :velocity, 2.oct, start_time: 3r) }, 40 => -> { run(s) { untrack :lead } },
        **(cancel ? { 60 => -> { s.cancel_queued(path, kind: :wire_param) }, 80 => back } : {}), 100 => back,
        **(rerun ? { 400 => -> { run(s, &code) }, 800 => back } : {})
      }
      out = 1400.times.map { |i|
        steps[i]&.call
        s.process_buffer[0].dup
      }
      [s.knob_named(path).cables.length, out.last(150)]
    }
    [false, true].each do |rerun|
      cables, sound = render.(true, rerun)
      _, plain = render.(false, rerun)
      expect(cables).to eq(1)
      expect(plain.map { |b| b.abs.max }.max).to be > 0.01
      expect(sound).to eq(plain), rerun ? 'run again and undone' : 'out of the set'
    end
  end

  # (the voices of a build under way are in no list yet; two voices and two
  # spares, and a line's check that never plays has let go of its own)
  it 'reaches the voices being built as it lands, wired once or issued again' do
    path = :"lead/amp_env/decay"
    [false, true].product([1, 3]).each do |again, lane|
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      code = proc { track(:lead) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) } } }
      run(s) { track(:lead, seq(MB::Sound::C3).loop) { |c| c.synth(voices: 2) { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.05) } }; bg :lead }
      4.times { s.process_buffer }
      s.wire_param(path, :velocity, 0.2, start_time: 1r)
      if again
        s.cancel_queued(path, kind: :wire_param)
        run(s) { undo }
      end
      # (the bar, at block 375, passes on another thread once the re-run has
      # built lane +lane+)
      built = -1
      container = s.container_track(:lead)
      allow(container).to receive(:wire_member_cables).and_wrap_original do |original, *args|
        original.call(*args)
        Thread.new { 400.times { s.process_buffer } }.join(20) if (built += 1) == lane
      end
      run(s, &code)
      expect(built).to be >= lane
      lanes = s.knob_named(path).cables.sum { |c| c.places.length }
      held = s.send(:held_synths)
      expect(lanes).to eq(container.synths.sum { |y| held.key?(y) ? y.lanes.length : 0 }), "#{again ? 'issued again' : 'wired once'}, landed after lane #{lane}: #{lanes} lanes"
    end
  end

  # (its amount counted twice in that voice)
  it 'is wired once in a voice whose build ends as it lands', map_nodes: 'the lanes built for it' do
    path = :"lead/lp4/cutoff"
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    run(s) { track(:lead, seq(MB::Sound::C3).loop) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(500) * v.amp_env(0.01, 0.1, 0.5, 0.05) } }; bg :lead }
    4.times { s.process_buffer }
    s.wire_param(path, :velocity, 1.oct, start_time: 1r)
    run(s) { untrack :lead }
    s.cancel_queued(path, kind: :wire_param)
    run(s) { undo } # (issued again)
    run(s) { undo }
    cable = s.knob_named(path).waiting_cables[0]
    # (the untracked sound knows its voices, so they were prepared then: a
    # build that came since has the landing look again)
    cable.instance_variable_get(:@prepared).each { |l| l.amount.release! }.clear
    allow(cable).to receive(:new_builds?).and_return(true)
    # (a build adds a lane once the landing has taken the prepared ones)
    added = nil
    allow(cable).to receive(:prepare_all).and_wrap_original do |original, *args, **opts|
      added = cable.add_lane(*cable.instance_variable_get(:@lanes_of).call.first)
      original.call(*args, **opts)
    end
    400.times { s.process_buffer }
    expect(added).not_to be_nil
    roots = cable.lanes.map { |l| [l.root[0].__id__, l.root[1]] }
    expect(roots.length).to be > 1
    expect(roots.uniq.length).to eq(roots.length)
    amount = s.knob_named(:"#{path}/velocity.amount")
    expect(amount.instance_variable_get(:@state_mirrors).length).to eq(roots.length)
  end

  # (left listed by the refusal, it went into the voices with the re-run)
  it 'keeps nothing of a cable that a voice refuses', map_nodes: 'no voice refuses a source it runs itself' do
    render = ->(refused) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      voice = proc { |v| v.hz.saw.lp4(700) * v.amp_env(0.01, 0.2, 0.3, 0.05) * 0.3 }
      run(s) { track(:lead, events([0r, 1/8r, 45, 0.4], [1/4r, 1/8r, 52, 0.9], length: 1/2r).loop) { |c| c.synth(voices: 2, seed: 3, &voice) }; bg :lead }
      300.times.map { |i|
        if i == 40 && refused
          # (the third voice it comes to; none refuses by itself any more)
          asked = 0
          allow_any_instance_of(MB::Sound::GraphNode::Knob::Reader).to receive(:follow!).and_wrap_original do |original, node|
            raise ArgumentError, 'refused' if (asked += 1) % 3 == 0

            original.call(node)
          end
          2.times { expect { run(s) { wire :"lead/amp_env/decay", :velocity, 0.3 } }.to raise_error(ArgumentError, 'refused') }
          k = s.knob_named(:"lead/amp_env/decay")
          expect(k.cables).to be_empty
          expect(s.knob_named(:"lead/amp_env/decay/velocity.amount").instance_variable_get(:@state_mirrors) || []).to be_empty
          expect(s.container_track(:lead).synths.flat_map { |y| (y.instance_variable_get(:@followers) || []).compact.flatten }).to be_empty
        end
        run(s) { track(:lead) { |c| c.synth(voices: 2, seed: 3, &voice) } } if i == 80
        s.process_buffer[0].dup
      }
    }
    plain = render.(false)
    expect(plain.last(100).map { |b| b.abs.max }.max).to be > 0.01
    expect(render.(true)).to eq(plain)
  end

  # (each `wire` of a block noted for `redo!` only the cables there already,
  # not those of the block that waited with it)
  it 'puts back every cable of a scheduled block with redo!' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    @sessions << s
    path = :"lead/lp4/cutoff"
    run(s) {
      track(:lead, seq(MB::Sound::C3).n8.loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.1, 0.2, 0.05) } }
      bg :lead
    }
    3.times { s.process_buffer }
    run(s) { at_bar(2) { wire path, 3.hz.lfo, 1.oct; wire path, :key, 0.5.oct; wire path, :velocity, 1.oct } }
    130.times { s.process_buffer }
    names = -> { s.knob_named(path).cables.map(&:name) }
    expect(names.()).to eq(%i[lfo key velocity])
    run(s) { undo 1, on: :now }
    3.times { s.process_buffer }
    expect(names.()).to eq([])
    run(s) { redo! 1, on: :now }
    3.times { s.process_buffer }
    expect(names.()).to eq(%i[lfo key velocity])
  end

  # (live each lands as typed; in a bigger replay buffer they wait together,
  # and the second took the first one's name)
  it 'replays two cables of one word typed on one line at any buffer size' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    binding = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: s)
    MB::Sound::Session.with_context(session: s) {
      take.line('track(:lead, seq(C3).n8.loop) { |c| c.synth(voices: 2, seed: 3) { |v| v.hz.saw.lp4(700) * v.amp_env(0.002, 0.1, 0.2, 0.05) } }', binding)
      take.line('bg :lead', binding)
      20.times { s.process_buffer }
      take.line('wire :"lead/lp4/cutoff", :velocity, 1.oct; wire :"lead/lp4/cutoff", :velocity, 0.5.oct', binding)
      40.times { s.process_buffer }
    }
    [256, 800].each do |size|
      names = nil
      allow_any_instance_of(MB::Sound::Session).to receive(:close).and_wrap_original { |m| names = m.receiver.knob_named(:"lead/lp4/cutoff")&.cables&.map(&:name); m.call }
      take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [size], tail: 0) { |_| }
      expect(names).to eq(%i[velocity velocity[1]]), "at #{size}: #{names}"
    end
  end

  # (the second was refused at the bar)
  it 'lands one source twice for one bar, each beside the other, and lets one go' do
    twice = { 10 => [[:wire_later, :velocity], [:wire_later, :velocity]] }
    expect_cables(:cutoff, twice, %i[velocity velocity], voices: 1, label: 'twice')
    expect_cables(:cutoff, twice.merge(120 => [[:unwire, :velocity]]), [:velocity], voices: 1, label: 'twice, unwired')
  end

  # (an envelope reads its time through a node of its own, so the inner
  # cable gains a reader as it takes the outer one's place: each lane was
  # planned again on the render thread, 10 ms at 8 voices)
  it 'has nothing planned on the render thread when the outer cable of an envelope\'s time goes' do
    urgent = 0
    counting = false
    allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:note_change).and_wrap_original { |m, node|
      urgent += 1 if counting && node.nil?
      m.call(node)
    }
    ops = { 10 => [[:wire, :velocity]], 14 => [[:wire, :aftertouch]], 40 => [[:unwire, :velocity]] }
    allow_any_instance_of(MB::Sound::GraphNode::Knob::MemberCable).to receive(:detach!).and_wrap_original { |m|
      counting = true
      m.call.tap { counting = false }
    }
    expect_cables(:decay, ops, [:aftertouch], voices: 2, label: 'first unwired')
    expect(urgent).to eq(0)
  end

  it 'keeps the nest\'s order as cables are undone back into it' do
    # (an octave and a plain amount don't commute: the order can be heard,
    # and is the order they print and rebuild in)
    path = :"lead/lp4/cutoff"
    renders = [[], [40, 50]].map { |at|
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        track(:lead, events([0r, 1/8r, 40, 0.8], length: 1/4r).loop) { |c| c.synth(voices: 1, seed: 3) { |v| v.hz.saw.lp4(600) * v.amp_env(0.005, 0.05, 0.7, 0.02) } }
        bg :lead
      }
      out = Array.new(200) { |i|
        run(s) { wire path, :velocity, 500.0; wire path, :keytrack, 1.oct } if i == 10
        run(s) { unwire :"#{path}/velocity" } if i == at[0]
        run(s) { undo } if i == at[1]
        s.process_buffer.first.dup
      }
      expect(s.knob_named(path).cables.map(&:name)).to eq(%i[velocity keytrack])
      out.last(94)
    }
    expect(renders[1]).to eq(renders[0])
  end

  it 'takes cables on an effect\'s knob out in any order' do
    left = ->(ops) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      @sessions << s
      run(s) {
        track(:lead, seq(MB::Sound::E2).n8.loop) { |c| c.synth(voices: 1, seed: 3) { |v| v.hz.saw * v.amp_env } }
        fx :lead, MB::Sound::L.fx.vintage
        bg :lead
      }
      Array.new(150) { |i|
        ops.fetch(i, []).each { |line| run(s) { instance_exec(&line) } }
        s.process_buffer.first.dup
      }.last(60)
    }
    k = :"lead/fx/mix"
    wire = ->(name, x) { ->(*) { wire k, x.constant.named(name), 0.3 } }
    a, b = wire.('one', -0.9), wire.('two', -0.4)
    alone = left.({ 10 => [b] })
    expect(left.({ 10 => [a, b], 40 => [->(*) { unwire :"#{k}/one" }] })).to eq(alone)
    expect(left.({ 10 => [a, b], 40 => [->(*) { mute :"#{k}/one" }] })).to eq(alone)
    expect(left.({ 10 => [a, b] })).not_to eq(alone)
  end

  describe 'other sources and places, and three at once', :slow do
    [%i[velocity keytrack], %i[lfo aftertouch], %i[keytrack lfo]].each do |a, b|
      it "with #{a}, then #{b}" do
        # (one voice and several: every combination has both somewhere)
        voices = a < b ? 1 : 3
        pair(a, b).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: voices, label: label) }
      end
    end

    CABLE_PLACES.each_key do |place|
      it "on #{place}" do
        # (what lands in other ways than by `wire` and `unwire` now)
        pair(:keytrack, :velocity).slice('both for a later bar', 'reverted, undone').each { |label, (ops, want)|
          expect_cables(place, ops, want, voices: 3, label: label)
        }
        triple(:velocity, :keytrack, :aftertouch).each { |label, (ops, want)| expect_cables(place, ops, want, voices: 3, label: "three: #{label}") }
      end

      it "on #{place}, in voices built with some of them" do
        rebuilt(:velocity, :aftertouch).each { |label, (ops, want)| expect_cables(place, ops, want, voices: 3, label: label, count: CABLE_REBUILT_BLOCKS) }
      end
    end

    %i[inline background].each do |mode|
      it "with plans rebuilt #{mode}" do
        MB::Sound::Plan.rebuilds = mode
        # (the worker: every build it is given runs before the next block)
        jobs = []
        if mode == :background
          allow(MB::Sound::Plan::Worker).to receive(:submit) { |job| jobs << job }
          allow_any_instance_of(MB::Sound::Session).to receive(:process_buffer).and_wrap_original { |m, *a, **k|
            jobs.shift(jobs.length).each { |job| MB::Sound::Plan::Worker.send(:run, job) }
            m.call(*a, **k)
          }
        end
        pair(:velocity, :aftertouch).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: 3, label: "#{mode}: #{label}") }
      end
    end

    it 'without plans' do
      enabled = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = false
      pair(:velocity, :keytrack).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: 3, label: "no plans: #{label}") }
    ensure
      MB::Sound::Plan.enabled = enabled
    end
  end
end
