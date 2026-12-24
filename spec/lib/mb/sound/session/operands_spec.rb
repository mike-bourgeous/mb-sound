# Live knobs M3 (plan.md section 5, "the map node behind operators"):
# operands of written arithmetic are map nodes, so a designed sound's
# `env * 1500 + 250` and plain `at(lo..hi)` turn (the knob at 250 or at
# the range's center, the cable's amount 1500 or half the span), print
# back as written, and play the samples today's Multiplier and Mixer play.
RSpec.describe('operands as map nodes', :aggregate_failures) do
  let(:map) { MB::Sound::GraphNode::MapNode }
  RIFF_M3 = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
  end

  after do
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  # A designed (inner) container adopting while the block builds
  def designing(&block)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false)
    @sessions << s
    c = MB::Sound::Session::Container.new(s, :t, inner: true)
    MB::Sound::Internal.with_local(:mb_sound_container, c, &block)
  end

  def lfo = 0.37.hz.lfo.lp4(1000)

  describe 'plain at(lo..hi)' do
    it 'is a map node everywhere, the same samples as x * half + mid, in plans and in Ruby' do
      a = 220.hz.saw.lp4(lfo.at(300.3..1777.7))
      b = 220.hz.saw.lp4(lfo * 738.7 + 1039.0)
      expect(a.inputs.values.map { MB::Sound::GraphNode.climb_tee_tree(it) }.grep(map)).not_to be_empty
      expect(Array.new(20) { a.sample(256).to_a }).to eq(Array.new(20) { b.sample(256).to_a })
    end

    it 'on a tone keeps the range inside the oscillator until a declared parameter reads it in a designed sound' do
      expect(0.3.hz.lfo.at(400..2000)).to be_a(MB::Sound::Tone)
      # (live knobs M3b: built inside the oscillator everywhere, its kernel's
      # samples; the container hands the range to a map node only where a
      # declared parameter reads it straight, Tone#range_cable!)
      expect(designing { 0.3.hz.lfo.at(400..2000) }).to be_a(MB::Sound::Tone)
      t = 0.3.hz.lfo.at(400..2000)
      f = 220.hz.saw.lp4(t)
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), realtime: false)
      @sessions << s
      c = s.container(:t).tap { |x| x.inner = true }
      c.adopt(f)
      m = MB::Sound::GraphNode.climb_tee_tree(f.declared_value(:cutoff))
      expect(m).to be_a(map)
      expect([s.knob_named(:"t/lp4/cutoff").value, s.knob_named(:"t/lp4/cutoff/lfo.amount").value]).to eq([1200, 800])
      expect(t.range_cable).to equal(m)
    end
  end

  describe 'operators with numbers' do
    it 'build today\'s nodes outside a designed sound' do
      expect(lfo * 1500).to be_a(MB::Sound::GraphNode::Multiplier)
      expect(lfo * 1500 + 250).to be_a(MB::Sound::GraphNode::Mixer)
      expect(250 + lfo).to be_a(MB::Sound::GraphNode::Mixer)
    end

    it 'are map nodes in a designed sound, x * a + b composed into one' do
      designing do
        m = lfo * 1500 + 250
        expect([m.class, m.spelling, m.base, m.amount]).to eq([map, :ops, 250.0, 1500.0])
        expect(MB::Sound::GraphNode.climb_tee_tree(m.source)).to be_a(MB::Sound::GraphNode::FourPole)
        l = (250 + lfo * 1500)
        expect([l.class, l.base, l.amount]).to eq([map, 250.0, 1500.0]) # (b + x * a composes too: the sum is the same)
        d = 1 - lfo
        expect([d.base, d.amount]).to eq([1.0, -1.0])
        expect((lfo - 3).base).to eq(-3.0)
        expect((2 * lfo).amount).to eq(2.0)
      end
    end

    it 'play the samples today\'s Multiplier and Mixer play' do
      make = -> { s = 220.hz.saw.lp4(lfo * 1500 + 250, resonance: 1 - 0.2.hz.lfo.lp4(5).at(0.2..0.5)); (s * 0.6 + 330.hz.square * 0.4) * 0.5 }
      MB::Sound.rewind
      g = designing { make.() }
      mine = Array.new(16) { g.sample(128).to_a }.flatten
      MB::Sound.rewind
      t = make.()
      today = Array.new(16) { t.sample(128).to_a }.flatten
      expect(mine).to eq(today)
    end

    it 'leave an intermediate x * a usable after composing it (it takes a new branch)' do
      designing do
        x = lfo * 2
        a = x + 1
        b = x + 10
        out = (a - b)
        expect(out.sample(64).to_a).to all(be_within(1e-4).of(-9))
      end
    end
  end

  describe 'a designed track' do
    def track_session
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
      @sessions << s
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.instance_eval {
          track(:op, RIFF_M3) { |v|
            e = v.env(0.002, 0.3, 0, 0.2)
            v.hz.saw.lp4(e * 1500 + 250, resonance: 0.3.hz.lfo.at(0.1..0.6)) * v.amp_env(0.01, 0.1, 0.7, 0.2) * 0.5
          }
          design :op
        }
      }
      4.times { s.process_buffer }
      s
    end

    def ruby_text(s)
      MB::Sound::Session.with_context(session: s) { s.container?(:op).to_ruby }
    end

    it 'has the operands as cells: the knob and the cable\'s amount, and no cells for arithmetic that drives no parameter' do
      s = track_session
      paths = s.container?(:op).entries.keys.map(&:to_s)
      expect(paths).to include('lp4/cutoff', 'lp4/cutoff/env.amount', 'lp4/resonance', 'lp4/resonance/lfo.amount')
      expect(paths.grep(/\*|around|\bat\b\//)).to eq([])
      expect(s.knob_named(:"op/lp4/cutoff").value).to eq(250)
      expect(s.knob_named(:"op/lp4/cutoff/env.amount").value).to eq(1500)
      expect(s.knob_named(:"op/lp4/resonance").value).to be_within(1e-9).of(0.35)
      expect(s.knob_named(:"op/lp4/resonance/lfo.amount").value).to be_within(1e-9).of(0.25)
    end

    it 'keeps the driven parameter\'s unit and range on a chain\'s knob (an LFO range on resonance is no frequency)' do
      # (ux-test of live knobs M3, bug 1: the base's declaration came from
      # the name `base`, a frequency setting: 0.35..20000 Hz, exp)
      s = track_session
      k = s.knob_named(:"op/lp4/resonance")
      expect(k.spec.unit).to be_nil
      expect([k.range.begin, k.range.end]).to eq([0.0, 1.0])
      MB::Sound::Session.with_context(session: s) { s.turn(:"op/lp4/resonance", 0.2) }
      s.process_buffer
      expect(k.value).to be_within(1e-9).of(0.2)
      expect(s.knob_named(:"op/lp4/cutoff").spec.unit).to eq('Hz')
    end

    it 'makes a panel knob passed through arithmetic a cable named by the knob, around the inner knob (a macro of cables)' do
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
      @sessions << s
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.instance_eval {
          track(:pad, RIFF_M3) { |v|
            bright = param(:bright, (0.0..1.0).at(0.5))
            v.hz.square.lp4(300 + bright * 2000) * 0.4
          }
          design :pad
        }
      }
      4.times { s.process_buffer }
      expect(s.knob_named(:"pad/lp4/cutoff").value).to eq(300)
      expect(s.knob_named(:"pad/lp4/cutoff/bright.amount").value).to eq(2000)
      MB::Sound::Session.with_context(session: s) { s.turn(:"pad/lp4/cutoff", 500) }
      4.times { s.process_buffer }
      expect(MB::Sound::Session.with_context(session: s) { s.container?(:pad).to_ruby }).to include('500 + bright * 2000')
    end

    it 'makes each wire of a sum into an audio input a level (the input\'s mixer strip)' do
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
      @sessions << s
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.instance_eval {
          track(:st, RIFF_M3) { |v| (v.hz.saw * 0.6 + v.hz.transpose(7).square * 0.4 + v.hz.sine).lp4(900) * 0.5 }
          design :st
        }
      }
      4.times { s.process_buffer }
      paths = s.container?(:st).entries.keys.map(&:to_s)
      expect(paths).to include('lp4/input/saw.level', 'lp4/input/square.level')
      # (a wire written without a level gets one at 1: his answer, live knobs M3b)
      expect(s.knob_named(:"st/lp4/input/sine.level").value).to eq(1)
      expect(s.knob_named(:"st/lp4/input/sine.level").range).to eq(0.0..2.0)
      expect(s.knob_named(:"st/lp4/input/square.level").value).to eq(0.4)
      expect(MB::Sound::Session.with_context(session: s) { s.container?(:st).to_ruby }).not_to include('sine * 1')
      MB::Sound::Session.with_context(session: s) { s.turn(:"st/lp4/input/square.level", 0.1) }
      4.times { s.process_buffer }
      expect(MB::Sound::Session.with_context(session: s) { s.container?(:st).to_ruby }).to include('square * 0.1')
    end

    it 'prints turned operands back as written' do
      s = track_session
      expect(ruby_text(s)).to include('* 1500 + 250', 'at(0.1..0.6)')
      MB::Sound::Session.with_context(session: s) {
        s.turn(:"op/lp4/cutoff", 400)
        s.turn(:"op/lp4/cutoff/env.amount", 1800)
        s.turn(:"op/lp4/resonance/lfo.amount", 0.1)
      }
      4.times { s.process_buffer }
      t = ruby_text(s)
      expect(t).to include('* 1800 + 400', 'at(0.25..0.45)')
    end
  end

  # (ux-test of live knobs M3, bugs 4-6, and the maintainer's answer of
  # 2026-12-19, design item 3 / K15: arithmetic on arithmetic composes into
  # one knob, the constant part, plus one cable per source with its own
  # amount, printing back as written; live knobs M3b.)
  describe 'chains of arithmetic' do
    SHAPES_M3B = {
      inv: [->(e, _l) { 2000 - e * 1500 }, { 'lp4/cutoff' => 2000, 'lp4/cutoff/env.amount' => -1500 }],
      two: [->(e, l) { e * 1500 + l * 200 + 400 }, { 'lp4/cutoff' => 400, 'lp4/cutoff/env.amount' => 1500, 'lp4/cutoff/lfo.amount' => 200 }],
      chain: [->(e, _l) { (e * 1500 + 250) * 2 }, { 'lp4/cutoff' => 500, 'lp4/cutoff/env.amount' => 3000 }],
      twice: [->(e, _l) { e * 1500 * 2 + 250 }, { 'lp4/cutoff' => 250, 'lp4/cutoff/env.amount' => 3000 }],
      again: [->(e, _l) { e * 1500 + 250 + 100 }, { 'lp4/cutoff' => 350, 'lp4/cutoff/env.amount' => 1500 }],
      first: [->(e, l) { 400 + e * 1500 + l * 200 }, { 'lp4/cutoff' => 400, 'lp4/cutoff/env.amount' => 1500, 'lp4/cutoff/lfo.amount' => 200 }],
      bare: [->(e, l) { e * 1500 + l + 300 }, { 'lp4/cutoff' => 300, 'lp4/cutoff/env.amount' => 1500, 'lp4/cutoff/lfo.amount' => 1 }],
    }.freeze

    SHAPES_M3B.each do |name, (shape, want)|
      it "composes #{name} into one knob and a cable per source, the same samples as today's nodes" do
        MB::Sound.rewind
        s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
        @sessions << s
        MB::Sound::Session.with_context(session: s) {
          MB::Sound.instance_eval {
            track(name, RIFF_M3) { |v| v.hz.saw.lp4(shape.(v.env(0.002, 0.3, 0, 0.2), 2.hz.lfo)) * 0.5 }
            design name
          }
        }
        4.times { s.process_buffer }
        paths = s.container?(name).entries.keys.map(&:to_s)
        expect(paths.grep(%r{[*+]|(\A|/)-|multiplier|mixer|strip})).to eq([])
        got = want.keys.to_h { |p| [p, s.knob_named(:"#{name}/#{p}")&.value] }
        expect(got.transform_values { |v| v&.round(9) }).to eq(want.transform_values(&:to_f))

        make = -> { e = 0.5.hz.lfo.lp4(3); 220.hz.saw.lp4(shape.(e, 2.hz.lfo)) }
        MB::Sound.rewind
        g = designing { make.() }
        mine = Array.new(8) { g.sample(256).to_a }.flatten
        MB::Sound.rewind
        t = make.()
        expect(mine).to eq(Array.new(8) { t.sample(256).to_a }.flatten)
      end
    end

    it 'turns a chain\'s knob and amounts and prints them back as written' do
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
      @sessions << s
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.instance_eval {
          track(:ch, RIFF_M3) { |v| e = v.env(0.002, 0.3, 0, 0.2); v.hz.saw.lp4((e * 1500 + 250) * 2, resonance: 0.8 - 2.hz.lfo * 0.2) * 0.5 }
          design :ch
        }
      }
      4.times { s.process_buffer }
      MB::Sound::Session.with_context(session: s) {
        s.turn(:"ch/lp4/cutoff", 600)
        s.turn(:"ch/lp4/cutoff/env.amount", 3600)
        s.turn(:"ch/lp4/resonance/lfo.amount", -0.1)
      }
      4.times { s.process_buffer }
      t = MB::Sound::Session.with_context(session: s) { s.container?(:ch).to_ruby }
      expect(t).to include('* 1800 + 300) * 2', '0.8 - ').and match(/lfo\.lp4|lfo/)
      expect(t).to include('* 0.1')
    end

    it 'gives a chain\'s amount a range from the span of the parameter it moves' do
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 512)
      @sessions << s
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.instance_eval {
          track(:sp, RIFF_M3) { |v| v.hz.saw.lp4(v.env(0.002, 0.3, 0, 0.2) * 0 + 900, resonance: 0.3 + 2.hz.lfo * 0.1) * 0.5 }
          design :sp
        }
      }
      4.times { s.process_buffer }
      amt = s.knob_named(:"sp/lp4/cutoff/env.amount")
      expect(amt.value).to eq(0)
      expect(amt.range.end.to_f).to be_within(1).of(19980) # (lp4's cutoff spans 20..20000 Hz: never stuck at 0)
      expect(s.knob_named(:"sp/lp4/resonance/lfo.amount").range.end.to_f).to eq(1.0) # (resonance 0..1)
    end
  end
end
