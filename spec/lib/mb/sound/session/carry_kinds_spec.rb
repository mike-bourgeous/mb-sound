require_relative '../../../../support/graph_sweep'

# A rebuilt graph's nodes take the state of the old one's at the same place
# (Session::Carry), and only where it fits (#carry_fits?): `.smooth(...)`
# replaced by a highpass, two filters in the same wrapper, or a compressor's
# lookahead taken out of the line, raised where the rebuild landed, on the
# render thread (carry-kinds-1).
RSpec.describe('Session::Carry between every two kinds of state', :aggregate_failures) do
  after { MB::Sound.rewind }

  let(:carry) { MB::Sound::Session::Carry }

  # The outputs of sweep graph +factory+, played for +blocks+.
  def graph(factory, blocks = 0)
    MB::Sound.rewind
    MB::Sound.seed(1)
    g = factory.call(GraphSweep::Context.new)
    outs = g.respond_to?(:outputs) && !g.respond_to?(:sample) ? g.outputs : [*g]
    [outs, play(outs, blocks)]
  end

  def play(outs, blocks) = Array.new(blocks) { outs.map { |o| o.sample(128)&.dup } }.flatten.compact

  def nodes(outs) = carry.graph_nodes(outs).select { |n| carry.stateful?(n) }

  # A plain form of what kind of state node +n+ holds, which tells apart
  # settings that keep it differently.
  def form(n)
    ivars = carry.adopt?(n) ? n.instance_variables.to_h { |iv| [iv, n.instance_variable_get(iv)] } : { snap: n.plan_snapshot }
    shape = ->(v, depth) {
      case v
      when Numo::NArray then [v.class, v.shape]
      when Array then depth > 2 ? v.length : v.map { |x| shape.(x, depth + 1) }.uniq.first(4) + [v.length]
      when MB::Sound::Plan::Snapshot then v.data.transform_values { |x| shape.(x, depth + 1) }
      when Float, Integer then Numeric
      else v.class
      end
    }
    [n.respond_to?(:base_filter) && n.base_filter.class, ivars.transform_values { |v| shape.(v, 0) }]
  end

  # { class => [[factory name, place among the graph's nodes with state], ...] },
  # one for each form.
  def kinds(factories)
    found = Hash.new { |h, k| h[k] = {} }
    factories.each { |name, f| nodes(graph(f, 2)[0]).each_with_index { |n, i| found[n.class][form(n)] ||= [name, i] } }
    found.transform_values(&:values)
  end

  it 'carries state only where it fits, and plays on either way', render_budget: { seconds: 600, reason: 'every two forms of each kind of node, a graph of the sweep each' } do
    factories = GraphSweep.factories.to_h
    all = kinds(factories)
    expect(all.length).to be > 60
    most = SPEC_SLOW ? 12 : 2
    all.each_value do |list|
      list.first(most).product(list.first(most)).each do |(a, i), (b, j)|
        old = nodes(graph(factories[a], 4)[0])[i]
        outs, = graph(factories[b])
        new = nodes(outs)[j]
        what = "#{new.class}: #{a} to #{b}"
        fits = carry.fits?(old, new)
        expect(fits).to eq(true), "#{what}: doesn't fit itself" if a == b && i == j
        next unless fits

        if carry.adopt?(new)
          new.carry_adopt(old)
        elsif (snap = old.plan_snapshot)
          carry.restore_carried(new, snap, chase: true, rate: old.sample_rate)
        end
        play(outs, 6).each { |x| expect((x.is_a?(Numo::SComplex) || x.is_a?(Numo::DComplex) ? x.abs : x).isfinite.all?).to eq(true), what }
      rescue StandardError => e
        raise "#{what}: #{e.class}: #{e.message}"
      end
    end
  end

  describe 'in a line typed again under a held note' do
    lines = {
      'a smoother to a highpass' => ['v.hz.sine.smooth(0.0005)', 'v.hz.sine.filter(:highpass, cutoff: 300)'],
      'a highpass to a smoother' => ['v.hz.sine.filter(:highpass, cutoff: 300)', 'v.hz.sine.smooth(0.0005)'],
      'a smoothing time to a range of them' => ['v.hz.sine.smooth(0.0005)', 'v.hz.sine.smooth(0.0002..0.0005)'],
      'a dual delay to a ping-pong' => ['v.hz.sine.dual_delay(0.1, 0.15).mono', 'v.hz.sine.ping_pong(0.1).mono'],
      'a lookahead taken out' => ['v.hz.sine.compress(threshold: -20.db, ratio: 4, lookahead: 0.005)', 'v.hz.sine.compress(threshold: -20.db, ratio: 4)']
    }.freeze

    def session(raise_errors: true)
      MB::Sound.seed(1)
      s = MB::Sound::Session.new(realtime: false, raise_errors: raise_errors, channels: 1, buffer_size: 256, output: MB::Sound::Sampler::CaptureOutput.new(channels: 1, buffer_size: 256))
      yield s, ->(voice) { MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, q: :now) { |c| c.synth(voices: 2) { |v| eval(voice, binding) * v.gate } } } } # rubocop:disable Security/Eval
    ensure
      s&.close
    end

    lines.each do |name, (from, to)|
      it "plays on from #{name}" do
        session do |s, type|
          type.(from)
          MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3).n1.loop, on: :now) }
          40.times { s.process_buffer }
          type.(to)
          expect(Array.new(20) { s.process_buffer[0].abs.max }.last).to be > 0.02
          expect([s.last_carry.full?, s.last_carry.matched < s.last_carry.stateful || !s.last_carry.unfit.empty?]).to eq([false, true]), s.last_carry.to_s
        end
      end
    end

    # (one kind with other numbers, or the same line, is a cut as before)
    it 'still cuts where the state fits' do
      heard = ->(line, again) {
        session do |s, type|
          MB::Sound.rewind
          type.(line)
          MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3).n1.loop, on: :now) }
          40.times { s.process_buffer }
          type.(again) if again
          [SpecBuffers.join(Array.new(20) { s.process_buffer[0].dup }), s.last_carry]
        end
      }
      {
        'v.hz.saw.smooth(0.0005)' => 'v.hz.saw.smooth(0.0005)',
        'v.hz.saw.filter(:highpass, cutoff: 300)' => 'v.hz.saw.filter(:highpass, cutoff: 400)',
        'v.hz.saw.compress(threshold: -20.db, ratio: 4, lookahead: 0.005)' => 'v.hz.saw.compress(threshold: -30.db, ratio: 3, lookahead: 0.005)',
        'v.hz.saw.dual_delay(0.1, 0.15).mono' => 'v.hz.saw.dual_delay(0.1, 0.2).mono'
      }.each do |line, changed|
        plain, = heard.(line, nil)
        same, carry = heard.(line, "(#{line}) * 1.0")
        expect(carry).to be_full, "#{line}: #{carry}"
        expect(same).to eq(plain), line
        carry = heard.(line, "(#{changed}) * 1.0")[1]
        expect(carry).to be_full, "#{changed}: #{carry}"
      end
    end

    it 'lets a delay ring out that a filter takes the place of' do
      session do |s, type|
        MB::Sound::Session.with_context(session: s) {
          MB::Sound.track(:x, q: :now) { |c| c.synth(voices: 2) { |v| v.hz.sine * v.amp_env(0.001, 0, 1, 0.01) }.delay(0.3, feedback: 0, dry: 0) }
          MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3).n1.loop, on: :now)
        }
        80.times { s.process_buffer }
        MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, q: :now) { |c| c.synth(voices: 2) { |v| v.hz.sine * v.amp_env(0.001, 0, 1, 0.01) }.filter(:highpass, cutoff: 300) } }
        20.times { s.process_buffer }
        expect([s.last_carry.left, s.spills]).to eq([1, 1])
      end
    end

    # (what a setting decides is the setting's: the running phase holds the one
    # it started at)
    it 'moves a tone that runs on by as much as its starting phase changed' do
      played = ->(from, to) {
        session do |s, type|
          MB::Sound.rewind
          type.(from)
          MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3).n1.loop, on: :now) }
          40.times { s.process_buffer }
          type.(to) if to
          SpecBuffers.join(Array.new(20) { s.process_buffer[0].dup })[512..] # (past the crossfade)
        end
      }
      tone = ->(phase, gain = '') { "200.hz.sine.with_phase(#{phase})#{gain}" }
      expect((played.(tone.(0), tone.(0.25)) - played.(tone.(0.25), nil)).abs.max).to be < 1e-5
      expect(played.(tone.(0.25), tone.(0.25, ' * 1.0'))).to eq(played.(tone.(0.25), nil))
      # (in time with the bar too)
      expect((played.('1.bar.lfo.with_phase(0)', '1.bar.lfo.with_phase(0.25)') - played.('1.bar.lfo.with_phase(0.25)', nil)).abs.max).to be < 1e-5
    end

    it 'asks the same where the number of voices changes too, of each voice' do
      session do |s, _|
        line = ->(n, voice) { MB::Sound::Session.with_context(session: s) { MB::Sound.track(:x, q: :now) { |c| c.synth(voices: n) { |v, i| voice.(v, i) * v.gate } } } }
        line.(2, ->(v, _) { v.hz.sine.smooth(0.0005) })
        chord = MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3]).n1.loop
        MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:x, chord, on: :now) }
        40.times { s.process_buffer }
        line.(4, ->(v, _) { v.hz.sine.filter(:highpass, cutoff: 300) })
        expect(Array.new(20) { s.process_buffer[0].abs.max }.last).to be > 0.02
        expect([s.last_carry.full?, s.last_carry.lanes.length]).to eq([false, 1])
      end
    end

    it 'finds a changed phase in the voices that have it, not only in the first' do
      session do |s, _|
        line = ->(n, later) {
          MB::Sound::Session.with_context(session: s) {
            MB::Sound.track(:x, q: :now) { |c| c.synth(voices: n) { |v, i| 2.hz.sine.with_phase(i == 0 ? 0.25 : later) * v.gate } }
          }
        }
        line.(4, 0.25)
        MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:x, MB::Sound.seq([MB::Sound::C3, MB::Sound::E3, MB::Sound::G3]).n1.loop, on: :now) }
        40.times { s.process_buffer }
        line.(5, 0.5)
        expect(s.last_carry.stateful - s.last_carry.matched).to eq(2) # (of three that sound)
        10.times { s.process_buffer }
        line.(6, 0.5)
        expect(s.last_carry).to be_full, s.last_carry.to_s
      end
    end

    # (it was given back the state it had as the new line was built,
    # up to a bar before)
    it 'leaves an LFO alone that a knob reads too and both graphs share' do
      session do |s, _|
        MB::Sound::Session.with_context(session: s) {
          lfo = 0.7.hz.lfo
          values = []
          line = -> { MB::Sound.track(:x) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4((v.velocity * lfo).around(800, 1.oct)) * v.amp_env(0.01, 0.1, 0.6, 0.1) }.oversample(2) } }
          MB::Sound.knob(:a, 0, range: -1..1)
          MB::Sound.wire(:a, lfo, 0.5)
          line.()
          MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop)
          last = nil
          # (one buffer may be told twice, by the node and by its plan)
          lfo.spy { |b| b.nil? || (b = b.to_a) == last || values.concat(last = b) }
          200.times { s.process_buffer }
          values.clear # (a spy's first buffers aren't all of it)
          line.()
          300.times { s.process_buffer }
          expect(values.length).to be > 10_000
          expect(values.each_cons(2).map { |x, y| (y - x).abs }.max).to be < 2 * 2 * Math::PI * 0.7 / 48_000
        }
      end
    end

    it 'starts a node fresh whose state raises on the way, and says so' do
      session(raise_errors: false) do |s, type|
        type.('v.hz.sine.lp4(900)')
        MB::Sound::Session.with_context(session: s) { MB::Sound.bg(:x, MB::Sound.seq(MB::Sound::C3).n1.loop, on: :now) }
        40.times { s.process_buffer }
        tried = []
        allow(carry).to receive(:restore_carried).and_wrap_original { |m, n, snap, **o|
          next m.call(n, snap, **o) unless n.is_a?(MB::Sound::GraphNode::FourPole)
          tried << o[:chase]
          raise 'no' if o[:chase]
          m.call(n, snap, **o)
        }
        last = nil
        expect {
          type.('v.hz.sine.lp4(900) * 0.9') # (it lands here)
          x = SpecBuffers.join(Array.new(20) { s.process_buffer[0].dup })
          step = (x[1..240] - x[0...240]).abs.max # (the graphs crossfade: no click)
          usual = (x[2401..] - x[2400...-1]).abs.max
          expect(step).to be < 3 * usual
          last = x[-256..].abs.max
        }.to output(/Player :x: .*\(and 3 more\) started fresh, as its state didn't carry over: RuntimeError: no/).to_stderr
        expect(last).to be > 0.02
        expect(tried).to include(true, false) # (put back as it was built)
        expect(s.players.keys).to eq([:x])
      end
    end
  end
end
