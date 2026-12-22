# Live knobs M3b (his answers of 2026-12-19 on the knobs card): console
# graphs build cables with knobs (K10), every wire into a sum or a
# declared input has a level at 1, and amounts range over the span of
# what they move.
RSpec.describe('live knobs M3b', :aggregate_failures) do
  RIFF_M3B = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3).n8.loop.named(:riff)

  before do
    @sessions = []
    @was_live = MB::Sound.instance_variable_get(:@live)
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound::UI::Design).to receive(:terminal?).and_return(true)
  end

  after do
    MB::Sound.live = @was_live
    MB::Sound::UI::Design.instance_variable_set(:@open, false)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    @sessions << s
    s
  end

  def values(s, name)
    s.container?(name).entries.to_h { |p, e| [p.to_s, e.knob&.value] }
  end

  it 'gives a console player\'s arithmetic a knob and a cable per source, and prints turns back (K10)' do
    s = session
    MB::Sound.live = true
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_eval {
        bg :wah, 220.hz.saw.lp4(0.5.hz.lfo * 1500 + 250, resonance: 0.3.hz.lfo.at(0.1..0.6)) * 0.3
        bg :st, (110.hz.saw + 165.hz.square * 0.4).lp4(2000 - 2.hz.lfo * 1500) * 0.2
      }
    }
    4.times { s.process_buffer }
    expect(values(s, :wah)).to include('lp4/cutoff' => 250, 'lp4/cutoff/lfo.amount' => 1500, 'lp4/resonance' => 0.35, 'lp4/resonance/lfo.amount' => 0.25)
    expect(values(s, :st)).to include('lp4/cutoff' => 2000, 'lp4/cutoff/lfo.amount' => -1500, 'lp4/input/saw.level' => 1, 'lp4/input/square.level' => 0.4)
    MB::Sound::Session.with_context(session: s) {
      s.turn(:"wah/lp4/cutoff/lfo.amount", 900)
      s.turn(:"st/lp4/input/saw.level", 0.5)
    }
    4.times { s.process_buffer }
    expect(MB::Sound::Session.with_context(session: s) { s.container?(:wah).to_ruby }).to include('lfo * 900 + 250')
    expect(MB::Sound::Session.with_context(session: s) { s.container?(:st).to_ruby }).to include('110.hz.saw * 0.5 + 165.hz.square * 0.4')
  end

  it 'gives a lone wire into lp4 a level at 1 that prints nothing until turned' do
    s = session
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_eval {
        track(:one, RIFF_M3B) { |v| v.hz.saw.lp4(900) * 0.5 }
        design :one
      }
    }
    4.times { s.process_buffer }
    k = s.knob_named(:"one/lp4/input/saw.level")
    expect(k.value).to eq(1)
    expect(k.range).to eq(0.0..2.0)
    expect(MB::Sound::Session.with_context(session: s) { s.container?(:one).to_ruby }).to include('saw.lp4(900)')
    MB::Sound::Session.with_context(session: s) { s.turn(:"one/lp4/input/saw.level", 0.5) }
    4.times { s.process_buffer }
    expect(MB::Sound::Session.with_context(session: s) { s.container?(:one).to_ruby }).to include('(clip.hz.saw * 0.5).lp4(900)').or include('saw * 0.5).lp4(900)')
  end

  # Train 127 (sine_sub, funk_talkbox, ambient_gong): a sum keyed before
  # the sum that wires it in got its levels twice, once by its own key and
  # once by the outer sum's walk; the second set of knobs turned nothing
  # (the slot keeps its first cell), and giving the preset again dropped
  # them as unread.
  it 'makes one knob per level of a sum wired into another sum, each one heard' do
    build = lambda do
      s = session
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.instance_eval {
          track(:nest) { |c|
            c.synth { |v|
              tone = v.hz.sine + v.hz.saw.lp4(300) * 0.5
              (tone + (v.hz.transpose(12).sine * 0.2 + v.hz.transpose(19).sine * 0.1)) * 0.3
            }
          }
          bg :nest, RIFF_M3B
        }
      }
      4.times { s.process_buffer }
      s
    end
    render = ->(s) { SpecBuffers.join(Array.new(8) { m = s.process_buffer; (m.is_a?(Array) ? m[0] : m).dup }) }
    s = build.()
    levels = s.knobs.keys.grep(/\Anest\/.*\.level\z/)
    base = render.(s)
    expect(base.abs.max).to be > 0.01
    # (the saw's level into lp4, the outer sum's sine and lp4, the inner
    # sum's two sines: not the inner sines again under the outer key)
    expect(levels.length).to eq(5)
    levels.each do |name|
      t = build.()
      MB::Sound::Session.with_context(session: t) { t.turn(name, 0, on: :now) }
      expect((render.(t) - base).abs.max).to be > 1e-3, "#{name} turns nothing"
    end
  end

  it 'ranges a pitch cable\'s amount over the parameter\'s span in octaves' do
    s = session
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_eval {
        track(:oc, RIFF_M3B) { |v| v.hz.saw.lp4(v.env(0.002, 0.3, 0, 0.2).around(600.hz, 2.oct)) * 0.5 }
        design :oc
      }
    }
    4.times { s.process_buffer }
    r = s.knob_named(:"oc/lp4/cutoff/env.amount").range
    expect(r.end.to_f).to be_within(0.01).of(Math.log2(20000.0 / 20)) # (lp4's cutoff, 20..20000 Hz)
    expect(r.begin.to_f).to be_within(0.01).of(-Math.log2(20000.0 / 20))
  end
end
