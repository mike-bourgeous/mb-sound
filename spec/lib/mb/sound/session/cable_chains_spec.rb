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
  OCT = { velocity: 0.7, keytrack: 0.45, aftertouch: 0.9, lfo: 0.6 }.freeze
  PLAIN = { velocity: 0.3, keytrack: 0.2, aftertouch: 0.25, lfo: 0.35 }.freeze
  CABLE_PLACES = {
    cutoff: [:"lead/lp4/cutoff", 600.0, ->(v, x) { v.hz.saw.lp4(x) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, OCT, :oct],
    # (inside a cable the code wrote)
    inside_written: [:"lead/lp4/cutoff", 600.0, ->(v, x) { v.hz.saw.lp4(v.env(0.01, 0.05, 0.3, 0.02).around(x, 1.oct)) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, OCT, :oct],
    stereo: [:"lead/lp4/cutoff", 600.0, ->(v, x) { v.hz.saw.stereo.lp4(x) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, OCT, :oct],
    resonance: [:"lead/lp4/resonance", 0.2, ->(v, x) { v.hz.saw.lp4(900, resonance: x) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, PLAIN, nil],
    base: [:"lead/around/base", 0.3, ->(v, x) { v.hz.saw * 0.5.constant.around(x, 0.1) * v.amp_env(0.005, 0.05, 0.7, 0.02) }, PLAIN, nil],
    # (an envelope keeps its time itself and reads it through a node of its own)
    decay: [:"lead/amp_env/decay", 0.06, ->(v, x) { v.hz.saw.lp4(900) * v.amp_env(0.005, x, 0.1, 0.02) }, { velocity: 0.05, keytrack: -0.02, aftertouch: 0.04, lfo: 0.03 }, nil],
  }.freeze

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }

  # The last pass of the clip (47 blocks of 200) of a render in which every op of +ops+
  # ({ block => [[op, source], ...] }) ran before its block, with the
  # +written+ sources' cables in the code.
  def play(place, ops, voices:, written: [])
    path, base, voice, amounts, unit = CABLE_PLACES.fetch(place)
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
    out = Array.new(200) { |i|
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
  def expect_cables(place, ops, want, voices:, label:)
    got = play(place, ops, voices: voices)
    ref = (@written[[place, voices, want]] ||= play(place, {}, voices: voices, written: want))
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
      'first unwired, the track rebuilt' => with.([b], b40: [[:unwire, a]], b50: [[:rebuild]]),
      'the track rebuilt, first unwired' => with.([b], b40: [[:rebuild]], b60: [[:unwire, a]]),
      'both from one line' => [{ 10 => [[:wire, a], [:wire, b]], 40 => [[:unwire, a]] }, [b]],
      'both for a later bar' => [{ 10 => [[:wire_later, a], [:wire_later, b]] }, [a, b]],
      'second for a later bar, first unwired before it' => [{ 10 => [[:wire, a], [:wire_later, b]], 40 => [[:unwire, a]] }, [b]],
      'first unwired on the surface' => with.([b], b40: [[:surface_unwire, a]]),
      'first muted on the surface' => with.([b], b40: [[:surface_mute, a]]),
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

  it 'leaves one playing when the other is taken out, muted, undone, or rebuilt' do
    pair(:velocity, :aftertouch).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: 2, label: label) }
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

  describe 'every pair and order of sources, and three at once', :slow do
    OCT.keys.permutation(2) do |a, b|
      it "with #{a}, then #{b}" do
        # (one voice and several: every combination has both somewhere)
        voices = a < b ? 1 : 3
        pair(a, b).each { |label, (ops, want)| expect_cables(:cutoff, ops, want, voices: voices, label: label) }
      end
    end

    CABLE_PLACES.each_key do |place|
      it "on #{place}" do
        # (what lands in other ways than by `wire` and `unwire` now)
        pair(:keytrack, :velocity).slice('both for a later bar', 'first unwired, the track rebuilt', 'reverted, undone').each { |label, (ops, want)|
          expect_cables(place, ops, want, voices: 3, label: label)
        }
        triple(:velocity, :keytrack, :aftertouch).each { |label, (ops, want)| expect_cables(place, ops, want, voices: 3, label: "three: #{label}") }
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
