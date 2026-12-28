# How hard a shaper is driven, and the last seconds of glides, drifts, and
# sample and holds, in the live preview (ui-waves-2).
RSpec.describe('MB::Sound::UI::WaveView, displays of every buffer', :aggregate_failures) do
  let(:wv) { MB::Sound::UI::WaveView }

  after do
    wv.mode = :off
    wv.clear(nil)
    wv.feed = nil
    @session&.close
    MB::Sound.rewind
  end

  # A Session playing +patch+ (|v, hz| -> a voice's signal) with +voices+,
  # its Gatherer, and the InspectInfo.
  def play(voices: 2, notes: [MB::Sound::A2, MB::Sound::E3], &patch)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 256)
    @session = s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 256)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.instance_eval do
        riff = seq(*notes).n8.loop
        track(:t, riff) { |c| synth(c, voices: voices) { |v| patch.call(v) * v.amp_env(0.005, 0.2, 0.8, 0.1) } }
        bg(:t, riff)
      end
    end
    s.ui_feed ||= MB::Sound::UI::Feed.new
    wv.mode = :live
    @gatherer = MB::Sound::UI::Inspect::Gatherer.new
    @info = @gatherer.call(s, { track: :t })
    s
  end

  def row(label) = @info.nodes.index { |n| n.label == label } || raise("no row #{label}: #{@info.nodes.map(&:label)}")

  # Plays +buffers+ with row +label+ picked, polling and drawing as the
  # painter does; returns the pane's text.
  def watch(label, buffers, width: 60, height: 10)
    info = @info.with(node: row(label))
    snap = MB::Sound::UI::Snapshot.fake.then { |x| x.with(slow: x.slow.with(inspector: info)) }
    grid = MB::Sound::Plot::Text::NativeCells.new(width, height)
    canvas = MB::Sound::UI::Canvas.new(grid, 0, 0, width, height)
    @pane = MB::Sound::UI::Panes::Preview.new
    state = {}
    buffers.times do |k|
      wv.watch_for(@session, @gatherer, info) if k % 47 == 0
      @session.process_buffer
      @pane.draw(canvas, snap, state) if k % 3 == 0
    end
    @pane.draw(canvas, snap, state)
    grid.to_text(:none)
  end

  it 'marks how hard a shaper is driven, and widens the curve for more' do
    s = play { |v| (v.hz.sine * MB::Sound.knob(:drive, 0.5, range: 0.1..10.0)).softclip(0.25, 0.8) }
    text = watch('softclip', 60)
    expect(@pane.priority).to eq(:live)
    expect(text.lines.first).to match(/\Asoftclip: -?0\.(4\d|50) in, -\d\.\d dB, -?0\.\d\d out live/)
    view = wv.target.view
    expect(view.picture.mark).to be_between(0, 119)
    s.turn(:drive, 8.0, smooth: 0)
    text = watch('softclip', 60)
    expect(text.lines.first).to match(/\Asoftclip: -?[78]\.\d\d in, -20\.\d dB, -?0\.7\d out live/)
    expect(wv.target.view.picture.mark).to be_between(0, 119)
  end

  # (his note, 2026-12-27, with the threshold of an acid's softclip turned:
  # "turning the threshold made the live graph jump back and forth like it was
  # rescaling or something")
  it 'holds both axes of a shaper still while it is turned, grows once for more, and settles once the hand is off' do
    s = play { |v| (v.hz.sine * MB::Sound.knob(:drive, 0.9, range: 0.1..10.0)).softclip(MB::Sound.knob(:thr, 0.6, range: 0.05..1.0), MB::Sound.knob(:top, 1.0, range: 0.1..8.0)) }
    axes = lambda { |name, values|
      values.map { |x|
        MB::Sound::Session.with_context(session: s) { s.turn(name, x, smooth: 0); watch('softclip', 3) }
        view = wv.target.view
        [view.instance_variable_get(:@span), view.picture.lo, view.picture.hi]
      }.uniq
    }
    axes.call(:thr, [0.6])
    expect(axes.call(:thr, (0..40).map { |i| 0.12 + 0.88 * (i / 20.0 - 1).abs }).length).to eq(1)
    grown = axes.call(:top, (0..40).map { |i| 1 + i * 0.1 })
    expect(grown).to eq(grown.sort_by { |span, lo, hi| [span, -lo, hi] })
    expect(axes.call(:top, (0..40).map { |i| 5 - i * 0.1 }).length).to eq(1)
    MB::Sound::Session.with_context(session: s) { watch('softclip', 400) }
    expect(wv.target.view.instance_variable_get(:@span)).to eq(2)
  end

  it 'holds an end at a round size, up at once and down after a second without a turn' do
    ends = wv::HeldEnd.new
    expect([0.6, 0.9, 1.0, 1.2, 0.7, 3.0].map { |x| ends.hold(x, true) }).to eq([1, 1, 1, 2, 2, 4])
    expect(Array.new(wv::HeldEnd::FRAMES) { ends.hold(1.5, false) }.last(2)).to eq([4, 2])
    expect(Array.new(200) { ends.hold(0.97, false) }.last).to eq(2) # (just under 1: it would bounce)
    db = wv::HeldEnd.new(base: 12.0, step: 6.0)
    expect([3, 12, 13, 25, 14].map { |x| db.hold(x, true) }).to eq([12, 12, 18, 30, 30])
  end

  # (a tween was a glide until it became a node of its own: Sequence::Tween)
  it 'draws a tween as it does off, watching nothing, and the LFO row of a drawn curve without a fault' do
    wob = MB::Sound::Curve[0 => 200.hz, 0.2 => [3000.hz, :fast], 1 => 200.hz]
    play { |v| v.hz.saw.lp4(MB::Sound.tween([300.hz, 3000.hz], 2.bars, loop: 4.bars)).lp4(wob.lfo(1.bar)) }
    expect(watch('lfo', 60).strip).not_to be_empty
    live = watch('tween', 60)
    expect(wv.target).to be_nil
    wv.mode = :off
    expect(watch('tween', 4).lines.first).to eq(live.lines.first)
  end

  # (its picture is the curve with the points that turn: Plot::Panels::CurveView)
  it 'shows a wave that is a drawn curve, as its points turn, without a fault' do
    wave = MB::Sound::Curve[0 => 0.1, 0.25 => 0.9, 0.5 => -0.6, 0.75 => 0.3]
    s = play { |v| v.hz.wavetable(wave) }
    label = @info.nodes.map(&:label).grep(/wavetable/).first
    picture = -> { watch(label, 60).lines.drop(1).join } # (without the title, which has the note)
    before = picture.call
    expect(before).to match(/[⠁-⣿]/)
    expect(wv.target).to be_nil
    s.turn(s.knobs.keys.map(&:to_s).grep(%r{wave/2\z})[0], -0.9, smooth: 0)
    s.process_buffer
    @info = @gatherer.call(s, { track: :t })
    after = picture.call
    puts before, after if ENV['SHOW']
    expect(after).not_to eq(before)
  end

  # (it asked the session its rate, which opens the sound card at the default
  # latency: a keyboard armed after that couldn't have :low)
  it 'opens no output for a sound designed before anything plays' do
    @session = s = MB::Sound::Session.new(realtime: false)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:t, MB::Sound.seq(MB::Sound::A2).n8.loop) { |c| c.synth(voices: 2) { |v| v.hz.glide(0.1).saw.softclip(0.2, 0.8) * v.amp_env } }
    end
    s.ui_feed = MB::Sound::UI::Feed.new
    wv.mode = :live
    @gatherer = MB::Sound::UI::Inspect::Gatherer.new
    @info = @gatherer.call(s, { track: :t })
    %w[glide softclip].each { |label| wv.watch_for(s, @gatherer, @info.with(node: row(label))) }
    expect(s.output_open?).to eq(false)
    expect(wv.target).to be_nil
  end

  it 'draws the last seconds of a glide, a drift, and a sample and hold' do
    play { |v| v.hz.glide(0.1).saw.lp4(1000 * 2**(MB::Sound.drift(2)), resonance: 0.1) * (8.hz.lfo.square.sample_hold * 0.1 + 0.8) }
    { 'glide' => /\Aglide \d\d\.\d\d (A2|E3|[A-G]#?[23]) live, last 3 s/, 'drift' => /\Adrift -?[01]\.\d\d live, last 10 s/,
      'sample_hold' => /\Asample_hold -?0\.\d\d live, last 4 s/ }.each do |label, title|
      text = watch(label, 300)
      expect(text.lines.first).to match(title)
      expect(@pane.priority).to eq(:live)
      # (1.6 s at the right, nothing before it)
      drawn = text.lines.drop(1).map { |l| l.index(/[⠁-⣿]/) }.compact.min
      expect(drawn).to be_between(*{ 'glide' => [26, 29], 'drift' => [49, 51], 'sample_hold' => [35, 37] }[label])
    end
  end

  it 'keeps every voice\'s line, and one display as notes move between voices' do
    play(voices: 4) { |v| v.hz.saw * (MB::Sound.drift(3) * 0.1 + 0.8) }
    watch('drift', 100)
    view = wv.target.view
    lanes = []
    5.times { watch('drift', 48); lanes << view.lane }
    expect(wv.target.view).to equal(view)
    expect(lanes.uniq.length).to be > 1
    expect(view.nodes.length).to be >= 4
  end

  it 'lets go of the shaper with another row, the switch, or no row' do
    s = play { |v| v.hz.saw.softclip(0.25, 0.8) }
    info = @info.with(node: row('softclip'))
    on = -> { @gatherer.group_of(info).count { |n| !n.take_drive(1).nan? } }
    expect(on.()).to eq(0)
    wv.watch_for(s, @gatherer, info)
    expect(on.()).to eq(1)
    wv.watch_for(s, @gatherer, @info.with(node: @info.nodes.index { |n| n.what == 'amp env' }))
    expect(on.()).to eq(0)
    wv.watch_for(s, @gatherer, info)
    wv.mode = :off
    wv.watch_for(s, @gatherer, info)
    expect(on.()).to eq(0)
    expect(s.ui_feed.wave_tap.watch).to be_empty
    wv.mode = :live
    wv.watch_for(s, @gatherer, info)
    wv.watch_for(s, @gatherer, nil)
    expect(on.()).to eq(0)
  end

  it 'watches only while a preview pane is up, and lets go when the screen leaves the session' do
    s = play { |v| v.hz.saw.softclip(0.25, 0.8) }
    was = MB::Sound::UI::Inspect.target
    MB::Sound::UI::Inspect.target = { track: :t, node: @info.nodes[row('softclip')].key }
    poll = MB::Sound::UI::Poll.new(s)
    kind = ->(*needs) { poll.call(needs); wv.target&.kind }
    expect(kind.(:inspect, :preview)).to eq(:shaper)
    expect(kind.(:inspect)).to be_nil # (the wiring pane alone)
    expect(kind.(:inspect, :preview)).to eq(:shaper)
    other = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2), realtime: false)
    other.ui_feed = MB::Sound::UI::Feed.new
    MB::Sound::UI::Poll.new(other).tap { |p| p.call([:meters]); p.close }
    expect(wv.target&.kind).to eq(:shaper) # (another session's poll leaves it)

    node = wv.target.view.node
    screen = Class.new { include MB::Sound::UI::Follow }.new
    { feed: s.ui_feed, attached: s }.each { |k, v| screen.instance_variable_set(:"@#{k}", v) }
    screen.send(:detach)
    expect(wv.target).to be_nil
    expect(node.take_drive(1).nan?).to eq(true)
  ensure
    poll&.close
    other&.close
    MB::Sound::UI::Inspect.target = was
  end

  it 'gives a display every buffer since its last frame, and what is left after a long wait' do
    held = MB::Sound::GraphNode::SampleHold.new(nil, 100.hz.square, seed: 1)
    tap = wv::Tap.new
    list = [[held, :value].freeze].freeze
    tap.watch = list
    view = Struct.new(:seq, :got) { def take(_v, _b, frames) = got << frames }.new(0, [])
    3.times { held.sample(100); tap.publish(100) }
    expect(tap.feed(list, view)).to eq(true)
    expect(view.got).to eq([100, 200, 300])
    expect(tap.feed(list, view)).to eq(false)
    200.times { tap.publish(100) }
    view.got.clear
    tap.feed(list, view)
    expect(view.got.last).to eq(20_300)
    expect(view.got.length).to eq(wv::Tap::SLOTS - 1)
  end

  it 'leaves a gap where the sound stood still' do
    view = wv::HistoryDisplay.new(48000)
    view.nodes = [MB::Sound.drift(1)]
    view.take([0.5], 0, 480)
    view.take([0.7], 0, 96_000)
    line = view.draw('drift', 60).data
    expect(line.to_a.reject(&:nan?)).to match([be_within(1e-6).of(0.5), be_within(1e-6).of(0.7)])
  end

  it 'reads a drift\'s value as its next sample' do
    [:cubic, :cosine, :linear, :step, :elastic].each do |smooth|
      d = MB::Sound.drift(40, smooth: smooth, hold: 0.005, seed: 5)
      d.sample(777)
      now = d.value_now
      expect(now).to be_within(1e-6).of(d.sample(1)[0]), smooth.to_s
    end
  end
end
