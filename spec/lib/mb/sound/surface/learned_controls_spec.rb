require_relative '../../../../support/surface_rehearsal'

# A learned control is its knob's until `unlearn`, on every page and in every
# focus (the maintainer, 2026-12-27, faders 1-4 and encoder 1 learned to points of
# a wave: "the learned controls are fighting other surface behavior and the
# encoder leds flicker around when I move the fader").
RSpec.describe 'learned controls on a pretended BCF2000', :aggregate_failures, render_budget: { seconds: 200, reason: 'moves learned controls on every page and focus' } do
  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound).to receive(:attach_live_midi).and_return(nil)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    @r = SurfaceRehearsal.new
    @sent = []
    r.model.instance_variable_set(:@sink, ->(c, what, v) { @sent << [c.id, v] if what == :value })
    r.type(<<~'RUBY', 2.6)
      wave = Curve[0 => 0.1, 0.125 => 0.9, 0.25 => 0.5, 0.375 => 0.7, 0.5 => -0.6, 0.625 => -0.2, 0.75 => -0.9, 0.875 => -0.4]
      track(:bass, seq(A1, E2).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.wavetable(wave).at(-14.db).lp4(1500) * v.amp_env } }
      track :pad, seq(C3).loop, L.inst.dawn_pad
      bg :bass
      design :bass
    RUBY
    (1..4).each { |n| learn("bass/wave/#{n}", :"fader#{n}") }
    learn('bass/wave/1/joint', :encoder1)
  end

  after { r.close }

  attr_reader :r

  LEARNED = { fader1: :"bass/wavetable/wave/1", fader2: :"bass/wavetable/wave/2", fader3: :"bass/wavetable/wave/3", fader4: :"bass/wavetable/wave/4",
              encoder1: :"bass/wavetable/wave/1/joint" }.freeze

  def learn(knob, id)
    r.type "learn :'#{knob}'"
    move(id, 0.4, wait: 0.7)
  end

  # A hand moves control +id+ in steps and lets go; returns what the unit was
  # sent for it: { control => [values] }.
  def move(id, to, wait: 1.4)
    @sent.clear
    from = r.model.value(id) || 0.0
    (1..6).each { |i| r.here { r.model.input(id, :value, from + (to - from) * i / 6) }; r.run(0.08) }
    r.run(wait)
    @sent.group_by(&:first).transform_values { |l| l.map(&:last) }
  end

  def position(k) = r.knob(k).spec.position(r.value(k)).to_f

  # Every learned control moved: it moves its knob, and no other control that
  # doesn't show that knob is sent anything.
  def check(where)
    LEARNED.each do |id, k|
      to = position(k) < 0.5 ? 0.7 : 0.2
      sent = move(id, to)
      expect(position(k)).to be_within(0.02).of(to), "#{where}: #{id}"
      expect(r.model.value(id)).to be_within(0.02).of(to), "#{where}: #{id} stands at #{r.model.value(id)}"
      expect(sent).to eq({}), "#{where}: #{id} moved, and the unit was sent #{sent}"
    end
  end

  it 'move their knobs on every page of DESIGN, and nothing beside them moves' do
    r.pages.each do |title, i, j|
      r.page!(i, j)
      check(title)
      own = r.model.value(:encoder3)
      expect(move(:encoder2, 0.9)[:fader2]).to be_nil, title # (the page's encoder doesn't pull the learned fader)
      expect(r.model.value(:encoder3)).to eq(own)
    end
  end

  it 'move them with another track shown, in PERFORM and MIX, watched too, and on the MOD page' do
    r.type 'design :pad', 1
    check('another track')
    %i[perform mix].each do |f|
      r.here { r.mapper.focus = f }
      r.run(1)
      check(f)
    end
    r.tap(:upper8) # (WATCH: the faders show what is heard)
    expect(r.mapper.watching?).to be(true)
    r.run(1)
    check('watched')
    r.here { r.mapper.focus = :design; r.mapper.mod = true }
    r.run(1)
    check('MOD')
  end

  it 'keep their knob when SHIFT + an encoder turns every joint of a curve page' do
    r.page!(*r.pages.assoc('WAVE').drop(1))
    was = position(LEARNED[:encoder1])
    r.press(:user4)
    r.here { r.model.input(:encoder3, :value, 0.9) }
    r.release(:user4)
    r.run(1.5)
    expect(position(LEARNED[:encoder1])).to eq(was)
    expect(position(:"bass/wavetable/wave/3/joint")).to be_within(0.02).of(0.9)
  end

  it 'are the page\'s again after unlearn, and while their knob is gone' do
    page = r.columns.dup
    expect(page.first(4)).to eq(LEARNED.values.first(4))
    r.type "unlearn :'bass/wave/1'", 1
    expect(r.columns[0]).not_to eq(LEARNED[:fader1])
    r.type 'clear_set; track :bass, seq(C2).loop, L.inst.acid; bg :bass', 3
    expect(r.columns.compact).to all(satisfy { |k| r.knob(k) })
    expect(r.said.grep(/No knob/)).to eq([])
    r.type 'undo 3, on: :now', 1
  end
end
