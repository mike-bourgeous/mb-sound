# Knobs and params declared over phases (`(0.cycles..1.cycles).at(0.25.cycles)`)
# hold cycles, what every node reads a plain number as.  Param.magnitude gave
# radians: the knob played 1.57 cycles for a quarter, a typed turn too, and a
# set saved it out of its own range and didn't load.
RSpec.describe('knobs over phases', :aggregate_failures) do
  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 1, sleep: false), channels: 1, buffer_size: 512, realtime: false, raise_errors: true)
    @sessions << s
    s
  end

  # The sound of a track whose block is given a voice and `index` (evaluated in
  # the session after +before+ and with +turned+ after the start), and knob
  # +name+'s value.
  def heard(index, before: nil, turned: nil, name: :k, start: false)
    MB::Sound.rewind
    s = session
    run = ->(b) { MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&b) } if b }
    run.(before)
    run.(-> {
      track(:t, seq(MB::Sound::C3).n4.loop) { |m| (start ? m.hz.sine.with_phase(instance_exec(&index)) : m.hz.sine.pm(m.hz.sine, instance_exec(&index))) * m.amp_env(0.001, 0.1, 1, 0.1) }
      bg :t
    })
    4.times { s.process_buffer }
    run.(turned || -> {})
    [SpecBuffers.join(Array.new(40) { s.process_buffer[0].dup }), s.knob_named(name)&.latest_value]
  end

  quarter = [0.25.cycles, 90.degrees, (Math::PI / 2).radians]
  wide = [0.cycles..1.cycles, 0.degrees..360.degrees, 0.radians..6.3.radians]

  it 'play what the same phase written there plays: a knob, a track\'s param, a starting phase' do
    ref = heard(-> { 0.25.cycles })[0]
    start = heard(-> { 0.25.cycles }, start: true)[0]
    expect((ref - heard(-> { 0.5.cycles })[0]).abs.max).to be > 0.05
    wide.zip(quarter).each do |range, at|
      got = { knob: heard(-> { knob(:k) }, before: -> { knob :k, range.at(at) }), param: heard(-> { param(:ix, range.at(at)) }, name: :'t/ix') }
      got.each do |how, (sound, value)|
        expect(value).to be_within(1e-12).of(0.25), "#{how} #{at.inspect}"
        expect((sound - ref).abs.max).to be < 1e-6, "#{how} #{at.inspect}"
      end
      sound, value = heard(-> { param(:ph, range.at(at)) }, name: :'t/ph', start: true)
      expect(value).to be_within(1e-12).of(0.25)
      expect((sound - start).abs.max).to be < 1e-6, "start #{at.inspect}"
    end
  end

  it 'turn to a phase as to its cycles, and by a control\'s position in the range' do
    before = -> { knob :k, (0.cycles..1.cycles).at(0.5.cycles) }
    ref, = heard(-> { knob(:k) }, before: before, turned: -> { turn :k, 0.25 })
    [*quarter.map { |q| -> { turn :k, q } }, -> { turn :k, knob(:k).spec.value(0.25) }].each do |turned|
      sound, value = heard(-> { knob(:k) }, before: before, turned: turned)
      expect(value).to be_within(1e-12).of(0.25)
      expect((sound - ref).abs.max).to be < 1e-6
    end
    expect(heard(-> { knob(:k) }, before: before)[1]).to eq(0.5)
  end

  it 'refuse a phase that is a signal, saying so' do
    s = session
    MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_exec { knob :k, (0.cycles..1.cycles).at(0.1.cycles) }
      [-> { turn :k, 3.hz.lfo.at(0..0.5).cycles }, -> { knob :j, (0.cycles..1.cycles).at(3.hz.lfo.cycles) }].each { |b|
        expect { MB::Sound.instance_exec(&b) }.to raise_error(ArgumentError, /a phase that is a signal/)
      }
    }
    expect(s.knob_named(:k).latest_value).to eq(0.1)
  end

  it 'print a track\'s param at the end its range leaves out' do
    s = session
    printed = MB::Sound::Session.with_context(session: s) {
      MB::Sound.instance_exec {
        track(:t, seq(MB::Sound::C3).n4.loop) { |m| m.hz.sine.pm(m.hz.sine, param(:ix, (0.degrees...360.degrees).at(0.degrees))) * m.amp_env }
        bg :t
        turn :'t/ix', 360.degrees
      }
      3.times { s.process_buffer }
      s.container_track(:t).to_ruby
    }
    expect(printed).to include('param(:ix, (0.degrees..360.degrees).at(1.0.cycles))')
  end

  # (the number such a set has is the one that was heard, as cycles)
  it 'load from a set saved before: the number heard where it is in the range, and a refusal naming the knob where it isn\'t' do
    load = ->(at) { session.tap { |s| MB::Sound::GraphIO.load("graph 37, kind: :set\nknob :k, (0.cycles..1.cycles).at(#{at}.cycles)\n", session: s) } }
    expect(load.(0.6283185307179586).knob_named(:k).latest_value).to be_within(1e-12).of(0.6283185307179586)
    expect { load.(6.283185307179586) }.to raise_error(MB::Sound::GraphIO::LoadError, /:2: knob k: .*outside 0\.cycles\.\.1\.cycles/)
  end
end
