require_relative '../../../../support/surface_rehearsal'

# What `bind` does to the rest of the sound: nothing, though the graph is
# built again and a cell can stand for another number in it.
RSpec.describe 'the sound after a bind', :aggregate_failures, render_budget: { seconds: 120, reason: 'plays a kit before and after each bind' } do
  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    @r = SurfaceRehearsal.new
  end

  after { @r.close }

  # RMS of the difference between samples (the highs) over +seconds+.
  def highs(seconds = 4)
    x = Numo::SFloat.hstack(Array.new((seconds * 50).round) { @r.session.process_buffer(960)[0].dup })
    Math.sqrt(((x[1..-1] - x[0...-1])**2).mean)
  end

  # (a snare's tone at its own number doubled its noise's cutoff: the filter's
  # number, 11080 Hz, stayed in the cell that is the base of `2 ** tone *
  # 9000` from then on; its tune the same with its upper ping.  The next
  # rebuild put it right, so later touches changed the drum again)
  it 'is the same with a drum setting a knob, turned nowhere' do
    line = "track(:t, grid(snare: 'x.x.').loop) { |c| tr808(c, snare: { tune: 205, tone: 0.8, snappy: 0.8 }) }"
    @r.type "#{line}; bg :t"
    before = highs
    %w[tone tune snappy].each do |s|
      @r.type "bind :t, tr808: :snare_#{s}", 4
      expect(highs).to be_within(0.05 * before).of(before), s
    end
    @r.type 'bind :t, tr808: :snare_level; turn :"t/snare_level", 0.9', 4
    @r.type 'undo', 1
    (1..4).each { @r.type 'undo', 1 }
    @r.run(4)
    expect(highs).to be_within(0.05 * before).of(before)
  end

  # (the cutoff he had turned stayed as the base under the tone's part of it)
  it 'is the same with a number turned that the setting works out' do
    @r.type "track(:t, grid(snare: 'x.x.').loop) { |c| tr808(c, snare: { tune: 205, tone: 0.8, snappy: 0.8 }) }; bg :t"
    @r.type 'turn :"t/snare/filter/cutoff", 5000', 1
    before = highs
    @r.type 'bind :t, tr808: :snare_tone', 4
    expect(highs).to be_within(0.05 * before).of(before)
    @r.type 'undo', 4
    expect(highs).to be_within(0.05 * before).of(before)
    expect(@r.value(:'t/snare/filter/cutoff')).to be_within(1).of(5000)
  end

  # (the shift was a turn, which ended a link, an LFO, and a ramp under way)
  it 'leaves a number that moves by itself moving' do
    snare = "track(:t, grid(snare: 'x.x.').loop) { |c| tr808(c, snare: { tune: 205, tone: 0.8, snappy: 0.8 }) }; bg :t"
    cut = ':"t/snare/filter/cutoff"'
    { 'a link' => "knob :m, 0.5, range: 0.0..1.0; link :m, #{cut} => 2000..8000",
      'an LFO' => "turn #{cut}, 2.hz.lfo.at(3000..6000)",
      'a ramp' => "turn #{cut}, 2000, over: 8.bars" }.each do |what, line|
      @r.type snare, 2.2
      @r.type line, what == 'a ramp' ? 0.1 : 2.6
      @r.type 'bind :t, tr808: :snare_tone', 2.6
      expect(@r.knob(:'t/snare/filter/cutoff')).to be_moving, what
      @r.type 'stop :t, fade: 0; untrack :t', 0.5
    end
  end

  # (the refusal came while the bind's command ran, and its dropped knob made
  # an undo step: the next undo did nothing he could see)
  it 'leaves undo and redo alone when it is refused' do
    changed = false
    @r.here do
      MB::Sound.track(:t, MB::Sound.seq(MB::Sound::C3).n4.loop) do |c|
        s = c.tone.saw.at(0.3)
        changed ? s.softclip(0.3, 0.9) : s.compress(threshold: -20.db, ratio: 4)
      end
    end
    @r.type 'bg :t', 1
    @r.type 'level :t, -6.db', 1
    changed = true
    expect { @r.type 'bind :t, compress: :lookahead' }.to raise_error(/fixed when the patch builds/)
    changed = false
    expect(@r.knob(:'t/lookahead')).to be_nil
    @r.type 'undo', 2.5
    expect(@r.value(:'t/level')).to be_within(1e-3).of(1)
  end

  # (refused as "live already", with the other's knob)
  it 'leaves the same number of a call before it to bind' do
    @r.type 'track :t, seq(C3).n1.loop, L.inst.chord_stab; bg :t', 1
    @r.type 'bind :t, aquantize: :dither, nth: 1; turn :"t/dither", 0.7', 4
    @r.type 'bind :t, aquantize: :dither, as: :"t/first"', 2.6
    expect(@r.knob(:'t/first')).not_to be_nil
    expect { @r.type 'bind :t, aquantize: :dither, nth: 1' }.to raise_error(/live already/)
  end

  # (two channels, two calls' worth of nodes: "isn't an argument of
  # compress(...)", at every move of its fader)
  it 'has a knob for what a stereo call left out' do
    @r.type 'track :t, seq(C3).n1.loop, L.inst.house_piano; bg :t'
    %w[max_gain lookahead].each do |s|
      @r.type "bind :t, compress: :#{s}", 2.6
      expect(@r.knob(:"t/#{s}")).not_to be_nil
    end
    a = highs(2)
    @r.type 'turn :"t/max_gain", 1; bind :t, compress: :upward_ratio; turn :"t/upward_ratio", 4', 4
    expect(highs(2)).to be > 0
    expect(a).to be > 0
  end
end
