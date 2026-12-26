# Library effects' params as a track's knobs (fx-knobs-2; the maintainer,
# 2026-12-13: "numbers in a track's fx chain become knobs the way an
# instrument preset's params do, so the FX page can show and turn them",
# then "Really things should be fully tunable"): `fx :pad, lib.fx.vintage`
# makes every declared param of the effect the knob :"pad/fx/rate" (mix2,
# rate2 for a repeat), starting where the preset plays, so the insert
# sounds the same until a knob turns.
RSpec.describe(MB::Sound::Arrangement::TrackKnobs, :aggregate_failures) do
  def riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop
  def lib = MB::Sound::L
  let(:tk) { described_class }

  before { @sessions = [] }
  after {
    @sessions.each(&:close)
    MB::Sound.rewind
  }

  # A Session that runs +setup+, then plays +buffers+ buffers (+acts+ {
  # buffer => Proc } on the way); returns [session, left channel].
  def run(setup, buffers: 40, acts: {})
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: out, realtime: false)
    @sessions << s
    MB::Sound::Session.with_context(session: s) { setup.call(s) }
    buffers.times do |i|
      (a = acts[i]) && MB::Sound::Session.with_context(session: s) { a.call(s) }
      s.process_buffer
    end
    [s, Numo::DFloat.cast(out.captured[0])]
  end

  def pad(fx, q: nil)
    ->(_s) {
      MB::Sound.track(:pad, q: q) { |c| c.synth { |v| v.hz.saw.lp1(2400) * v.amp_env } }
      MB::Sound.fx(:pad, fx)
      MB::Sound.bg(:pad, riff)
    }
  end

  def within(s, &block) = MB::Sound::Session.with_context(session: s, &block)

  def fx_knobs(s, track = :pad) = s.knobs.keys.select { |k| k.to_s.start_with?("#{track}/fx/") }

  it "makes every declared param of a library effect the track's knob, playing the preset bit for bit until one turns" do
    _, ref = run(pad(->(sig) { lib.fx.vintage.(sig) }))
    s, got = run(pad(lib.fx.vintage))
    expect(got).to eq(ref)
    expect(ref.abs.max).to be > 0.01
    names = lib.fx.vintage.params.keys.map { |n| :"pad/fx/#{MB::Sound::Param.full_name(n)}" }
    expect(fx_knobs(s)).to match_array(names)
    # (the preset's own values, a count's and a choice's too)
    expect(s.knobs[:"pad/fx/rate"].value).to eq(lib.fx.vintage.settings[:rate])
    expect(s.knobs[:"pad/fx/stages"].value).to eq(4)
    expect(s.knobs[:"pad/fx/shape"].value).to eq(MB::Sound::GraphNode::Phaser.preset_params[:shape].range.index(:sine))
  end

  it "starts a classic hall's knobs where the hall plays (its mix and room size given only once turned)" do
    _, ref = run(pad(->(sig) { lib.fx.hall.(sig) }))
    s, got = run(pad(lib.fx.hall))
    expect(got).to eq(ref)
    # (reverb-shift-1's frequency shifts are knobs too, off at their 0)
    expect(fx_knobs(s)).to match_array(%i[pad/fx/room_size pad/fx/decay pad/fx/damping pad/fx/mix pad/fx/shift pad/fx/diffusion_shift])
    expect(tk.insert_specs(lib.fx.hall).map { [_1.name, _1.mode] }).to eq(
      [[:room_size, :moved], [:decay, :moved], [:damping, :moved], [:mix, :moved], [:shift, :moved], [:diffusion_shift, :moved]]
    )
  end

  it "engages a reverb's frequency shift when its knob turns from 0, and plays a hall bit for bit until then (reverb-shift-1)" do
    _, ref = run(pad(->(sig) { lib.fx.hall.(sig) }), buffers: 60)
    _, turned = run(pad(lib.fx.hall, q: 1/16r), buffers: 60, acts: { 4 => ->(_s) { MB::Sound.turn(:"pad/fx/shift", 2) } })
    expect(turned[0...3200]).to eq(ref[0...3200])
    expect((turned - ref).abs.max).to be > 0.001
    # (a preset with a shift passes its knob's node from the start, read as
    # its exact double)
    _, spin_ref = run(pad(->(sig) { lib.fx.spin.(sig) }), buffers: 20)
    _, spin = run(pad(lib.fx.spin), buffers: 20)
    expect(spin).to eq(spin_ref)
  end

  it "turns a reverb preset's Range or Array of shifts by its size, keeping its shape (reverb-shift-4)" do
    specs = ->(e) { tk.insert_specs(e).to_h { [_1.name, _1] } }
    rise = specs.(lib.fx.rise)[:shift]
    expect([rise.mode, rise.start]).to eq([:moved, 20.0])
    expect(rise.convert.call(10)).to eq(7.0..13.0)
    fall = specs.(lib.fx.fall)[:shift]
    expect([fall.start, fall.convert.call(40)]).to eq([20.0, -52.0..-28.0])
    reverb = MB::Sound::GraphNode::Reverb
    expect([reverb.shift_size(-2..2), reverb.shift_at(-2..2, 5)]).to eq([2.0, -5.0..5.0])
    expect([reverb.shift_size(-10..10.5), reverb.shift_at(-10..10.5, 21)]).to eq([10.5, -20.0..21.0])
    expect([reverb.shift_size(2.hz..6.hz), reverb.shift_at(2.hz..6.hz, 2)]).to eq([4.0, 1.0..3.0])
    expect([reverb.shift_size([1, -4, 0]), reverb.shift_at([1, -4, 0], 2)]).to eq([4.0, [0.5, -2.0, 0.0]])
    [2, nil, [0], 0..0, [0.constant], [1, 0.constant]].each { |v| expect(reverb.shift_size(v)).to be_nil, v.inspect }

    _, ref = run(pad(->(sig) { lib.fx.rise.(sig) }), buffers: 40)
    s, turned = run(pad(lib.fx.rise, q: 1/16r), buffers: 40, acts: { 4 => ->(_s) { MB::Sound.turn(:"pad/fx/shift", 60) } })
    expect(s.knobs[:"pad/fx/shift"].value).to eq(60)
    expect(turned[0...3200]).to eq(ref[0...3200])
    expect((turned - ref).abs.max).to be > 0.001
  end

  # (reverb-mix-1; the maintainer: "Derive initial mix from wet/dry and vice
  # versa depending on which was specified, so knobs bound to either don't
  # jump": until then a reverb preset's mix knob started at the family's
  # 0.5, and its first turn dropped the output about 6 dB)
  describe 'a mix knob on a wet/dry preset' do
    it 'inverts the mix laws: levels and mix_of round trip' do
      bm = MB::Sound::GraphNode::BlendMethods
      [[1.0, 0.1], [1.0, 0.5], [0.3, 1.0], [0.0, 0.7], [0.4, 0.0], [1.0, 1.0]].each do |d, w|
        %i[linear power balance].each do |law|
          m, sc = bm.mix_of(d, w, law)
          got = bm.levels(m, sc, law)
          expect(got[0]).to be_within(1e-12).of(d), "#{law} #{d} #{w}"
          expect(got[1]).to be_within(1e-12).of(w), "#{law} #{d} #{w}"
          expect(m).to be_between(0.0, 1.0)
        end
      end
      expect(bm.mix_of(0, 0, :linear)).to eq([0.5, 0.0])
    end

    it "starts every reverb preset's mix knob at the mix its wet and dry give, and turns it into wet: and dry: along the law" do
      MB::Sound::Library.index.entries(kind: :effect, family: :reverb).each do |e|
        sp = tk.insert_specs(e).find { _1.name == :mix }
        dry, wet = MB::Sound::GraphNode::Reverb.preset_levels(e.settings)
        m0, = MB::Sound::GraphNode::BlendMethods.mix_of(dry, wet, :linear)
        expect(sp.mode).to eq(:moved)
        expect(sp.start).to be_within(1e-12).of(m0), e.name.inspect
        v = sp.convert.call(m0)
        expect(v.values[:dry]).to be_within(1e-12).of(dry)
        expect(v.values[:wet]).to be_within(1e-12).of(wet)
        # (at the ends one sound alone, as loud as the other: reverb-level-1)
        expect(sp.convert.call(1.0).values).to eq(dry: 0.0, wet: 1.0)
        expect(sp.convert.call(0.0).values).to eq(dry: 1.0, wet: 0.0)
        old = tk.insert_specs(e.with(makeup: MB::Sound::GraphNode::Reverb::OldLevels::OWN)).find { _1.name == :mix }
        expect(old.convert.call(1.0).values).to eq(dry: 0.0, wet: 1.0 + MB::Sound::GraphNode::Reverb.old_levels(e.name, {})[:wet].to_f)
      end
    end

    it 'keeps a preset that gives mix: at that mix (the mix it gives is what plays)' do
      q = MB::Sound::GraphNode::Reverb.preset_params[:mix]
      sp = tk.insert_spec(:reverb, :mix, q, { wet: -20.db, dry: 1, mix: 0.3 })
      expect(sp.start).to eq(0.3)
      expect(sp.convert).to be_nil
    end

    it "doesn't step the output when the mix knob first moves (hall and plate as inserts, rendered)" do
      [lib.fx.reverb.hall, lib.fx.reverb.plate].each do |fx|
        start = tk.insert_specs(fx).find { _1.name == :mix }.start
        _, ref = run(pad(fx), buffers: 80)
        _, moved = run(pad(fx, q: 1/16r), buffers: 80, acts: { 4 => ->(_s) { MB::Sound.turn(:"pad/fx/mix", start + 0.002) } })
        rms = ->(x) { Math.sqrt((x[48_000..]**2).mean) }
        step = 20 * Math.log10(rms.(moved) / rms.(ref))
        expect(step.abs).to be < 0.1, "#{fx.name}: #{step.round(3)} dB"
        expect((moved - ref).abs.max).to be > 0 # (the turn did reach the effect)
      end
    end
  end

  it 'numbers a repeated param by its place in the chain, and gives each track its own (dub_echo too)' do
    s, = run(->(_s) {
      pad([lib.fx.vintage, lib.fx.sweep]).call(nil)
      MB::Sound.track(:keys) { |c| c.synth { |v| v.hz.saw * v.amp_env } }
      MB::Sound.fx(:keys, :dub_echo)
      MB::Sound.fx(:pad, [lib.fx.vintage, lib.fx.sweep, :dub_echo])
    }, buffers: 2)
    expect(fx_knobs(s)).to include(:"pad/fx/mix", :"pad/fx/mix2", :"pad/fx/rate2", :"pad/fx/space", :"pad/fx/tone")
    expect(fx_knobs(s, :keys)).to eq(%i[keys/fx/space keys/fx/tone])
    expect(s.knobs.keys.grep(/dub_echo/)).to eq([])
    links = tk.insert_names(:pad, s.arrangement.tracks[:pad].fx)
    expect(links.map { |l| l.names[:mix] }).to eq([:"pad/fx/mix", :"pad/fx/mix2", nil])
  end

  it 'turns a live knob at once, and a moved one rebuilds the track at its launch point, one undo step each' do
    s, = run(pad(lib.fx.hall), buffers: 4)
    old = s.ui_graphs[:pad]
    within(s) { MB::Sound.turn(:"pad/fx/mix", 0.9) }
    expect(s.arrangement.build_knob?(:"pad/fx/mix")).to eq(true) # (a classic hall's mix: given once turned, read while it builds)
    130.times { s.process_buffer } # (bar 2 at 120 bpm)
    expect(s.ui_graphs[:pad]).not_to equal(old)
    expect(s.knobs[:"pad/fx/mix"].value).to be_within(1e-6).of(0.9)
    within(s) { MB::Sound.undo(on: :now) }
    4.times { s.process_buffer }
    expect(s.knobs[:"pad/fx/mix"].value).to be_within(1e-6).of(tk.insert_specs(lib.fx.hall).find { _1.name == :mix }.start)

    s2, = run(pad(lib.fx.vintage), buffers: 4)
    old = s2.ui_graphs[:pad]
    within(s2) { MB::Sound.turn(:"pad/fx/mix", 0.9, smooth: 0) }
    expect(s2.arrangement.build_knob?(:"pad/fx/mix")).to eq(false)
    4.times { s2.process_buffer }
    expect(s2.ui_graphs[:pad]).to equal(old)
  end

  it 'moves the output when a live or a moved knob turns (rendered)' do
    _, ref = run(pad(lib.fx.vintage), buffers: 60)
    _, live = run(pad(lib.fx.vintage), buffers: 60, acts: { 4 => ->(_s) { MB::Sound.turn(:"pad/fx/feedback", 0.9, smooth: 0) } })
    _, moved = run(pad(lib.fx.vintage, q: 1/16r), buffers: 60, acts: { 4 => ->(_s) { MB::Sound.turn(:"pad/fx/stages", 12) } })
    expect(live[0...3200]).to eq(ref[0...3200])
    expect((live - ref).abs.max).to be > 0.01
    expect((moved - ref).abs.max).to be > 0.01
  end

  it "keeps an effect's turned knobs when it stays in its place, and resets a new effect's" do
    s, = run(pad(lib.fx.vintage), buffers: 2)
    within(s) { MB::Sound.turn(:"pad/fx/mix", 0.8, smooth: 0) }
    2.times { s.process_buffer }
    within(s) { MB::Sound.fx(:pad, [lib.fx.vintage, lib.fx.sweep]) }
    40.times { s.process_buffer }
    expect(s.knobs[:"pad/fx/mix"].value).to be_within(1e-6).of(0.8)
    within(s) { MB::Sound.fx(:pad, lib.fx.swirl) }
    130.times { s.process_buffer }
    expect(s.knobs[:"pad/fx/mix"].value).to eq(lib.fx.swirl.settings[:mix])
  end

  it 'saves turned insert knobs in set documents, which load to play them' do
    s, = run(pad(lib.fx.vintage), buffers: 2)
    within(s) { MB::Sound.turn(:"pad/fx/mix", 0.8, smooth: 0) }
    2.times { s.process_buffer }
    text = within(s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement).to_s }
    expect(text).to include('knob :"pad/fx/mix", ')
    expect(text).to include('fx: :vintage')
    s2 = MB::Sound::Session.new(realtime: false)
    @sessions << s2
    within(s2) { MB::Sound::GraphIO.load(text, session: s2) }
    within(s2) { s2.arrangement.idle_graph(:pad) }
    expect(s2.knobs[:"pad/fx/mix"].value).to be_within(1e-6).of(0.8)
  end

  it "rebuilds an armed track's synth and a cued copy when a moved insert knob turns" do
    s, = run(pad(lib.fx.hall), buffers: 2)
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    within(s) { MB::Sound.arm(:pad) }
    within(s) { MB::Sound.cue(:pad, MB::Sound.seq(MB::Sound::E3).n4.loop) }
    s.process_buffer
    expect(s.ui_graphs[:"pad/live"]).to be_nil # (the keys play the track's own)
    live = s.ui_graphs[:pad]
    cue = s.ui_graphs[:"pad/cue"]
    within(s) { MB::Sound.turn(:"pad/fx/room_size", 0.9) }
    121.times { s.process_buffer } # (the synth both play at the bar, its cue copy at once)
    expect(s.ui_graphs[:pad]).not_to equal(live)
    expect(s.ui_graphs[:"pad/cue"]).not_to equal(cue)
    expect(s.arrangement.copy_problems).to be_empty
    within(s) { MB::Sound.undo(on: :now) }
    4.times { s.process_buffer }
    expect(s.arrangement.copy_problems).to be_empty
    within(s) { MB::Sound.disarm(:pad) }
  end
end
