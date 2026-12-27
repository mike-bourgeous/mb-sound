require_relative '../../../../support/surface_rehearsal'

# The eight faders as a wave (the maintainer, 2026-12-26), on a pretended
# BCF2000: heights on the faders, the joint to the next point on the encoder
# above each, SHIFT + an encoder all of them; places in x on the next page.
RSpec.describe 'A drawn curve on the control surface', :aggregate_failures do
  before { @r = SurfaceRehearsal.new }
  after { @r.close }

  def eight = "Curve[#{[0.1, 0.9, 0.5, 0.7, -0.6, -0.2, -0.9, -0.4].each_with_index.map { |v, i| "#{i / 8.0} => #{v}" }.join(', ')}]"

  # The track with voice +code+, playing, on the unit.
  def play(code)
    @r.type "track(:bass, seq(A1, A2).n4.loop) { |c| c.synth(voices: 2) { |v| #{code} } }; bg :bass"
    @r.bar
    @r.here { @r.mapper.track = :bass }
    @r.run(0.3)
  end

  def encoder(n, *values)
    values.each do |v|
      @r.here { @r.model.input(:"encoder#{n}", :value, v) }
      @r.run(0.02)
    end
    @r.run(1.5)
  end

  def value(name) = @r.session.knobs[:"bass/wavetable/wave/#{name}"].value
  def joints = (1..8).map { |i| value("#{i}/joint").round(3) }
  def rings = (1..8).map { |n| @r.model.value(:"encoder#{n}").round(3) }

  it 'has the heights on the faders, the joints above them, and the places on the next page' do
    play("v.hz.wavetable(#{eight}).lp4(1200) * v.amp_env")
    expect(@r.pages.map(&:first)).to eq(['WAVE', 'WAVE X', 'SOURCE', 'FILTER', 'ENV', 'AMP'])
    @r.menu(:page1, :upper1)
    expect(@r.title).to include('SOURCE WAVE')
    expect(@r.columns).to eq((1..8).map { |i| :"bass/wavetable/wave/#{i}" })
    expect(@r.mapper.column_knobs.map(&:last)).to eq((1..8).map { |i| :"bass/wavetable/wave/#{i}/joint" })
    expect(@r.mapper.columns[7]).to eq([8, '8', '8-1'])
    expect((1..8).map { |n| @r.at(n).round(3) }).to eq([0.55, 0.95, 0.75, 0.85, 0.2, 0.4, 0.05, 0.3])
    expect(rings).to eq([0.5] * 8)
    expect(@r.mapper.texts[:encoders].values).to eq(['line'] * 8)

    @r.fader(3, 0.1)
    expect([value('3').round(2), rings]).to eq([-0.8, [0.5] * 8]) # (the encoder above stays)
    encoder(3, 0.7, 1.0)
    expect([value('3/joint'), @r.at(3).round(3)]).to eq([1, 0.1])
    expect(@r.mapper.texts[:encoders][3]).to eq('smooth')

    @r.menu(:page1, :upper2)
    expect(@r.columns).to eq((1..8).map { |i| :"bass/wavetable/wave/#{i}/x" })
    @r.fader(5, 0.55)
    expect(value('5/x').round(2)).to eq(0.55)
  end

  it 'turns every joint with SHIFT, the eighth encoder too, as one undo step' do
    play("v.hz.wavetable(#{eight}) * v.amp_env")
    @r.menu(:page1, :upper1)
    encoder(2, 0.8)
    bpm = @r.session.transport.bpm
    [2, 8].each do |n|
      before = joints
      @r.press(:user4)
      encoder(n, 0.4, 0.3, 0.2)
      @r.release(:user4)
      @r.run(0.3)
      expect([joints, rings]).to eq([[0.2] * 8] * 2)
      @r.type 'undo'
      @r.run(0.5)
      expect([joints, rings]).to eq([before] * 2)
    end
    expect(@r.session.transport.bpm).to eq(bpm)
    @r.menu(:page3, :upper1)
    expect(@r.mapper.joints?).to be(false)
  end

  it 'leaves the rest dark under eight points, and takes another page over' do
    play('v.hz.saw.lp4(Curve[0 => 300.hz, 0.4 => 2000.hz, 0.7 => 600.hz].lfo(1.bar)) * v.amp_env')
    @r.menu(:page4, :upper1)
    expect(@r.title).to include('LFO CURVE')
    expect(@r.columns.map { |k| k && k.to_s[%r{curve/.*}] }).to eq(['curve/1', 'curve/2', 'curve/3', *[nil] * 5])
    expect(@r.mapper.columns.map(&:last)).to eq(['1-2', '2-3', '3-1', *[nil] * 5])
    expect((4..8).map { |n| @r.at(n) }).to eq([0] * 5)

    play("v.hz.wavetable(Curve[#{(0..9).map { |i| "#{i / 10.0} => #{i.odd? ? -0.5 : 0.5}" }.join(', ')}]) * v.amp_env")
    expect(@r.pages.map(&:first).first(4)).to eq(['WAVE', 'WAVE 2', 'WAVE X', 'WAVE X 2'])
    @r.menu(:page1, :upper2)
    expect(@r.labels).to eq(['9', '10', *[nil] * 6])
  end
end
