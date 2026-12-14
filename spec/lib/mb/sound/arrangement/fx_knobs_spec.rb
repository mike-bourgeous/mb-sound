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
    # (a preset with a shift passes its knob's node from the start: 0.7 Hz
    # read as float32, so within -96 dB of the preset's Float)
    _, spin_ref = run(pad(->(sig) { lib.fx.spin.(sig) }), buffers: 20)
    _, spin = run(pad(lib.fx.spin), buffers: 20)
    expect(10 * Math.log10(((spin - spin_ref)**2).sum / (spin_ref**2).sum + 1e-300)).to be < -96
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

  it "rebuilds an armed track's monitor and a cued copy when a moved insert knob turns" do
    s, = run(pad(lib.fx.hall), buffers: 2)
    s.midi_in.input = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
    within(s) { MB::Sound.arm(:pad) }
    within(s) { MB::Sound.cue(:pad, MB::Sound.seq(MB::Sound::E3).n4.loop) }
    s.process_buffer
    live = s.ui_graphs[:"pad/live"]
    cue = s.ui_graphs[:"pad/cue"]
    within(s) { MB::Sound.turn(:"pad/fx/room_size", 0.9) }
    s.process_buffer
    expect(s.ui_graphs[:"pad/live"]).not_to equal(live)
    expect(s.ui_graphs[:"pad/cue"]).not_to equal(cue)
    expect(s.arrangement.copy_problems).to be_empty
    within(s) { MB::Sound.undo(on: :now) }
    4.times { s.process_buffer }
    expect(s.arrangement.copy_problems).to be_empty
    within(s) { MB::Sound.disarm(:pad) }
  end
end
