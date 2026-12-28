require_relative '../../../../support/surface_rehearsal'

# A learned encoder's ring has its knob's value and pattern on every page and in
# every focus (the maintainer, 2026-12-27: "should learning an encoder also relink
# what writes to the LEDs?  And more importantly, change the LED pattern?").
RSpec.describe 'the ring of a learned encoder on a pretended BCF2000', :aggregate_failures, render_budget: { seconds: 120, reason: 'moves a learned encoder on every page and focus' } do
  # A B-Control whose partial uploads are noted, not sent.
  let(:profile) do
    Class.new(MB::Sound::BControl::Profile) {
      attr_reader :chains

      def initialize
        super
        @chains = []
        @unit_rings = base_rings
      end

      def send_rings(_link, changes)
        @chains << changes
        changes.each { |n, (style, _)| @unit_rings[n] = style }
        'sysex: sent 8 messages, every one acknowledged'
      end
    }.new
  end

  before do
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
    allow(MB::Sound::UI).to receive(:off).and_return(nil)
    allow(MB::Sound).to receive(:attach_live_midi).and_return(nil)
    allow(MB::Sound).to receive(:attach_session_midi).and_return(nil)
    @r = SurfaceRehearsal.new
    link = Struct.new(:profile, :model, :feedback).new(profile, r.model, Struct.new(:pending?).new(false))
    @restyler = MB::Sound::Surface::Restyler.new(link, clock: -> { r.instance_variable_get(:@now) }, thread: false)
    r.mapper.on_rings { |kinds, why, aligned| @restyler.want(kinds, why, aligned) }
    r.type(<<~'RUBY', 2.6)
      wave = Curve[0 => 0.1, 0.25 => 0.5, 0.5 => -0.6, 0.75 => -0.9]
      track(:bass, seq(A1, E2).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.wavetable(wave).lp4(1500, resonance: 0.3).at(-14.db) * v.amp_env } }
      track :pad, seq(C3).loop, L.inst.dawn_pad
      bg :bass
      design :bass
    RUBY
  end

  after { r.close }

  attr_reader :r

  # The rehearsal's time, with the restyler looking again as its thread does.
  def run(seconds) = (seconds / 0.1).ceil.times { r.run(0.1); r.here { @restyler.flush } }
  def ring(n = 3) = profile.unit_rings[n]
  def position(k) = r.knob(k).spec.position(r.value(k)).to_f

  # A hand turns encoder +n+ to +to+; no ring of it is changed meanwhile.
  def turn(n, to)
    from = r.model.value(:"encoder#{n}") || 0.0
    (1..6).each do |i|
      before = profile.chains.length
      r.here { r.model.input(:"encoder#{n}", :value, from + (to - from) * i / 6) }
      run(0.1)
      expect(profile.chains[before..].any? { |c| c.key?(n) }).to be(false), "restyled under the hand"
    end
    run(1.5)
  end

  # Encoder 3 shows +knob+, value and +style+, on every page and focus, and is
  # restyled on none of them.
  def everywhere(knob, style)
    before = profile.chains.length
    places = r.pages.map { |t, i, j| [t, -> { r.page!(i, j) }] } + %i[perform mix].flat_map { |f|
      [[f, -> { r.here { r.mapper.focus = f } }], ["#{f}, its next page", -> { r.here { r.mapper.page = 1 } }]]
    } + [['MOD', -> { r.here { r.mapper.focus = :design; r.mapper.mod = true } }], ['design', -> { r.here { r.mapper.mod = false } }], ['another track', -> { r.type 'design :pad' }]]
    places.each do |where, go|
      go.call
      run(1)
      expect(ring).to eq(style), "#{where}: #{ring}"
      expect(r.model.value(:encoder3)).to be_within(0.01).of(position(knob)), where.to_s
      expect(r.here { r.mapper.ring_kinds }[3][1]).to eq(:learned), where.to_s
    end
    turn(3, position(knob) < 0.5 ? 0.8 : 0.2)
    expect(profile.chains[before..].select { |c| c.key?(3) }).to eq([])
    r.type 'design :bass'
    run(1)
  end

  { 'bass/wave/1/joint' => 'pan', 'bass/lp4/cutoff' => 'bar', 'bass/lp4/resonance' => 'qual' }.each do |short, style|
    it "is #{style} for :\"#{short}\", learned, everywhere, and the page's after unlearn" do
      page = r.pages.find { |t, _, _| t == 'SOURCE' }
      r.page!(*page.drop(1))
      run(1)
      was = ring
      r.type "learn :'#{short}'"
      count = profile.chains.length
      turn(3, 0.7)
      knob = r.mapper.encoder_binding(3).knob
      expect(knob.to_s).to end_with(short.split('/').last)
      expect(ring).to eq(style)
      expect(profile.chains[count..].count { |c| c.key?(3) }).to eq(1)
      everywhere(knob, style)

      r.type "unlearn :'#{short}'"
      r.page!(*page.drop(1))
      run(1)
      expect(ring).to eq(was)
      expect(r.here { r.mapper.ring_kinds }[3][1]).not_to eq(:learned)
    end
  end

  it 'follows assign, in PERFORM too, and a knob whose track goes and comes back' do
    r.here { r.mapper.focus = :perform }
    run(1)
    was = ring
    r.type "assign :'bass/wave/1/joint', nrpn: 259, channel: 16, input: 'BCF2000'"
    run(1)
    expect(ring).to eq('pan')
    r.type 'untrack :bass, on: :now'
    run(3)
    expect(ring).to eq(was)
    r.type 'undo on: :now'
    run(3)
    expect(ring).to eq('pan')
    expect(r.model.value(:encoder3)).to be_within(0.01).of(position(:"bass/wavetable/wave/1/joint"))
  end

  it 'puts every joint of a curve\'s page on a centered ring' do
    r.page!(*r.pages.assoc('WAVE').drop(1))
    run(1)
    expect((1..4).map { |n| ring(n) }).to eq(['pan'] * 4)
  end
end
