# A track's line typed again while it plays hands over what is running (phases,
# envelopes, delay lines, the place in a clip or a tween), never what the line
# says: from the bar it lands on, the new line is what plays.
#
# The table types a line again with one thing changed and compares it with a
# session that had the new line from the start, three bars after the landing, once the
# running state it began with has died away: sample for sample.
RSpec.describe("A playing track's line typed again", :aggregate_failures) do
  after { MB::Sound.rewind }

  bar = 96_000

  # An offline Session that +steps+ (a Proc given a Player) plays; the mono mix.
  # Player#to(bars) renders up to there.
  player = Struct.new(:session, :sound) do
    def to(bars) = (session.process_buffer while session.frame < bars * 96_000)
    def source = sources.last
    def sources = session.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource)
    def notes(clip = source.clip) = clip.events.map { |e| e.value.to_i }
    def track = session.arrangement.tracks[:x]
  end

  define_method(:play) do |bars, size: 800, &steps|
    MB::Sound.rewind
    MB::Sound.seed(1)
    out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: size, raise_errors: true)
    pl = player.new(s, MB::Sound)
    MB::Sound::Session.with_context(session: s) do
      instance_exec(pl, &steps)
      pl.to(bars)
    end
    Numo::DFloat.cast(out.captured[0])[0...bars * bar]
  ensure
    s&.close
    MB::Sound.rewind
  end

  s = MB::Sound
  a1, c2, d2, e2, r = s::A1, s::C2, s::D2, s::E2, s::R
  voice = ->(c) { c.synth(voices: 2) { |v| v.hz.saw.lp4(1500, resonance: 0.2) * v.amp_env(0.01, 0.2, 0.6, 0.1) } }
  riff = s.seq(a1, r, c2, !a1).n8.loop
  # (a line: its clip, instrument, or options, and its block)
  line = ->(*values, **options, &patch) { ->(_) { s.track(:x, *values, **options, &patch) } }
  notes = ->(clip) { line.(clip, &voice) }
  after_voice = ->(&fx) { line.(riff) { |c| fx.(voice.(c)) } }
  in_voice = ->(&v) { line.(riff) { |c| c.synth(voices: 1, mono: true, &v) } }
  cc = ->(number, *more) { riff.with_controls([s::Sequence::ControlLane.new(:cc, number, [[0, 0.7], *more])]) }
  mod = ->(clip, number, **options) { line.(clip) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(v.cc(number, **options)) * v.amp_env } } }
  chain = ->(low, high) { s::Filter::FilterChain.new(low.hz.lowpass, high.hz.highpass) }

  # { what changed => [the line, the line typed again] }
  retypes = {
    'a note' => [notes.(riff), notes.(s.seq(a1, r, d2, !a1).n8.loop)],
    "a library instrument's note" => [line.(riff, s::L.inst.acid), line.(s.seq(a1, r, d2, !a1).n8.loop, s::L.inst.acid)],
    "a tween's end" => [after_voice.() { |x| x.lp4(s.tween([300.hz, 3000.hz], 7.bars)) }, after_voice.() { |x| x.lp4(s.tween([300.hz, 6000.hz], 7.bars)) }],
    "a tween's length" => [after_voice.() { |x| x.lp4(s.tween([300.hz, 3000.hz], 7.bars)) }, after_voice.() { |x| x.lp4(s.tween([300.hz, 3000.hz], 10.bars)) }],
    "a tween's start" => [after_voice.() { |x| x.lp4(s.tween([300.hz, 3000.hz], 7.bars)) }, after_voice.() { |x| x.lp4(s.tween([800.hz, 3000.hz], 7.bars)) }],
    'a setting' => [in_voice.() { |v| v.hz.saw.lp4(1500) * v.amp_env }, in_voice.() { |v| v.hz.saw.lp4(700) * v.amp_env }],
    "a controller's smoothing" => [mod.(cc.(1, [1/4r, 0.1]), 1, range: 200..800), mod.(cc.(1, [1/4r, 0.1]), 1, range: 200..800, smooth: 0.3)],
    'nudge:' => [line.(riff, &voice), line.(riff, nudge: 10.ms, &voice)],
  }
  more = {
    'a length' => [notes.(s.seq(a1, r, c2, r).n8.loop), notes.(s.seq(a1, r, c2.n4).n8.loop)],
    'an accent' => [notes.(s.seq(a1, r, c2, a1).n8.loop), notes.(riff)],
    "the loop's length" => [notes.(s.seq(a1, r, c2, a1).n8.loop), notes.(s.seq(a1, r, c2).n8.loop)],
    'no loop' => [notes.(riff), notes.(s.seq(a1, r, c2, !a1).n8)],
    'a note of a line that plays once' => [notes.(s.seq(*[a1, c2] * 16).n4), notes.(s.seq(*[a1, d2] * 16).n4)],
    'humanize' => [notes.(riff), notes.(riff.humanize(5.ms, seed: 3))],
    'the instrument' => [in_voice.() { |v| v.hz.saw * v.amp_env }, in_voice.() { |v| v.hz.square * v.amp_env }],
    'an instrument setting' => [line.(riff, s::L.inst.acid), line.(riff, s::L.inst.acid.with(cutoff: 900))],
    "a clip of the block's own" => [line.(riff) { |_| voice.(s.seq(a1, c2).n8.loop) }, line.(riff) { |_| voice.(s.seq(a1, d2).n8.loop) }],
    'a tween where a number was' => [after_voice.() { |x| x.lp4(3000) }, after_voice.() { |x| x.lp4(s.tween([300.hz, 3000.hz], 7.bars)) }],
    "a looping tween's values" => [after_voice.() { |x| x.lp4(s.tween([300.hz, 3000.hz], 2.bars, loop: 4.bars)) }, after_voice.() { |x| x.lp4(s.tween([300.hz, 2000.hz], 1.bars, loop: 2.bars)) }],
    "an LFO's rate" => [after_voice.() { |x| x * 1.bars.lfo.at(0.2..1) }, after_voice.() { |x| x * 2.bars.lfo.at(0.2..1) }],
    "an LFO's range" => [after_voice.() { |x| x * 1.bars.lfo.at(0.2..1) }, after_voice.() { |x| x * 1.bars.lfo.at(0.5..1) }],
    "a delay's time and feedback" => [after_voice.() { |x| x.delay(0.2, feedback: 0.3) }, after_voice.() { |x| x.delay(0.1, feedback: 0.1) }],
    "a reverb's mix" => [after_voice.() { |x| x.reverb(:room, mix: 0.5, decay: 0.2) }, after_voice.() { |x| x.reverb(:room, mix: 0.2, decay: 0.2) }],
    'an envelope' => [in_voice.() { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.6, 0.1) }, in_voice.() { |v| v.hz.saw * v.amp_env(0.05, 0.1, 0.3, 0.2) }],
    'retrigger: of a glide' => [in_voice.() { |v| v.hz.glide(100.ms, retrigger: 0).saw * v.amp_env(0.002, 0.1, 0.5, 0.001) }, in_voice.() { |v| v.hz.glide(100.ms).saw * v.amp_env(0.002, 0.1, 0.5, 0.001) }],
    "a controller's range" => [mod.(cc.(1), 1, range: 200..800), mod.(cc.(1), 1, range: 200..4000)],
    'the controller' => [mod.(cc.(1), 1, range: 200..800), mod.(cc.(1), 74, range: 200..800)],
    'an adaptive smooth' => [after_voice.() { |x| x.smooth(1.ms..5.ms) }, after_voice.() { |x| x.smooth(3.ms..9.ms) }],
    'the filters of a chain' => [after_voice.() { |x| x.filter(chain.(800, 100)) }, after_voice.() { |x| x.filter(chain.(300, 50)) }],
    'level:' => [line.(riff, level: -6.db, &voice), line.(riff, level: -12.db, &voice)],
    'lead:' => [line.(riff, &voice), line.(riff, lead: 1.n16, &voice)],
  }
  slow = SlowTier.slow_tier(more.keys, keep: 0)

  retypes.merge(more.slice(*slow)).each do |what, (old, new)|
    it "plays the new line with #{what} changed" do
      kept = play(6) { |p| old.(p); s.bg(:x) }
      fresh = play(6) { |p| new.(p); s.bg(:x) }
      again = play(6) { |p| old.(p); s.bg(:x); p.to(1.5); new.(p) }
      last = 5 * bar...6 * bar
      # (-100 dB: what a filter's or a delay's old tail still leaves)
      expect((again[last] - fresh[last]).abs.max).to be < 1e-5 * [fresh[last].abs.max, 1e-2].max
      expect((again[last] - kept[last]).abs.max).to be > 1e-3
      expect(again[0...(1.8 * bar).to_i]).to eq(kept[0...(1.8 * bar).to_i]) unless what == 'level:' # (as a fader: at once)
    end
  end

  it 'plays on, sample for sample, when the same line is typed again' do
    again = -> { line.(s.seq(a1, r, c2, !a1).n8.loop) { |c| voice.(c).lp4(s.tween([300.hz, 3000.hz], 4.bars)) }.(nil) }
    kept = play(4) { |_| again.(); s.bg(:x) }
    expect(play(4) { |p| again.(); s.bg(:x); p.to(1.5); again.() }).to eq(kept)
  end

  # (a build knob's rebuild makes the block's own clips again as well)
  it "plays a build knob's new number in a tween, and a cue's copy the new line's" do
    ends = ->(p, name) { p.session.timeline_nodes_of(name).grep(s::Sequence::Tween).map { |n| n.curve.rows.last[1].round } }
    tween = ->(hz) { s.track(:x) { |c| voice.(c).lp4(s.tween([300.hz, hz.is_a?(Numeric) ? hz.hz : s::GraphNode.build_value(hz).hz], 4.bars)) } }
    play(2) do |p|
      s.knob(:end, 3000, range: 100..9000)
      tween.(s.knob(:end))
      s.bg(:x, riff)
      p.to(1.2)
      s.turn(:end, 6000)
      p.to(2.5)
      expect(ends.(p, :x)).to eq([6000])
    end
    play(2) do |p|
      tween.(3000)
      s.cue(:x, riff)
      p.to(1.2)
      tween.(6000)
      p.to(2.5)
      expect(ends.(p, s::Session::Name.cue(:x))).to eq([6000])
    end
  end

  one = s.seq(a1, r, c2, !a1).n8.loop
  two = s.seq(a1, r, d2, !a1).n8.loop
  three = s.seq(a1, r, e2, !a1).n8.loop
  type = ->(clip, cutoff = 1500, **options) { s.track(:x, *[clip].compact, **options) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(cutoff) * v.amp_env } } }

  # What the track says it plays is what plays, after each of these.
  {
    'typed twice in one bar' => [->(p) { type.(two); p.to(1.7); type.(three) }, 40],
    'then an effect in the same bar' => [->(_) { type.(two); s.fx(:x, ->(x) { x.lp4(900) }) }, 38],
    'then its block without a clip in the same bar' => [->(_) { type.(two); type.(nil, 800) }, 38],
    'then another clip in the same bar' => [->(_) { type.(two); s.bg(:x, three) }, 40],
    'with the clip it had, after another was launched' => [->(p) { s.bg(:x, two); p.to(2.5); type.(one, 800) }, 36],
    'without a clip, after another was launched' => [->(p) { s.bg(:x, two); p.to(2.5); type.(nil, 800) }, 38],
    'and taken back' => [->(p) { type.(two); p.to(2.5); s.undo }, 36],
    'taken back, and typed again by redo!' => [->(p) { type.(two); p.to(2.5); s.undo; p.to(3.2); s.redo! }, 38],
    'then stopped with a ring, and started as it rings' => [->(p) { type.(two); p.to(2.5); s.stop(:x, ring: true); p.to(2.52); s.bg(:x) }, 38],
    'with a clip queued for later' => [->(_) { s.bg(:x, three, in: 2.bars); type.(two) }, 40],
    'with another cutoff, and a clip queued for later' => [->(_) { s.bg(:x, three, in: 2.bars); type.(one, 700) }, 40],
    'while muted' => [->(p) { s.mute(:x); p.to(2.2); type.(two); p.to(3.2); s.unmute(:x) }, 38],
    'before a seek' => [->(_) { type.(two); s.seek(6.bars) }, 38],
  }.each do |what, (steps, note)|
    it "plays what the track says: #{what}" do
      play(4) do |p|
        type.(one)
        s.bg(:x)
        p.to(1.3)
        steps.(p)
        p.to(5)
        expect(p.notes).to eq([33, note, 33])
        expect(p.notes(p.track.clip)).to eq(p.notes)
        expect(p.source.pending_clip).to be_nil
        # (and once more: nothing is left of it that a new launch would trip on)
        s.bg(:x, one)
        p.to(6.2)
        expect(p.notes).to eq([33, 36, 33])
      end
    end
  end

  # (what rebuilds the track before the line lands was built for the clip to come)
  {
    'an effect' => ->(_) { s.fx(:x, ->(x) { x.lp4(900) }) }, 'its block without a clip' => ->(_) { type.(nil, 800) },
    'a knob its effect reads' => ->(p) { p.to(1.4); s.turn(:cross, 0.3) },
  }.each do |what, again|
    it "plays the typed notes until a clip queued for later, with #{what} in the same bar" do
      play(4) do |p|
        s.knob(:cross, 0.8, range: 0.05..1.0)
        type.(one)
        s.fx(:x, ->(x) { x.shape_db({ -80.db => -80.db, 0.db => -1.db }, mix: s.knob(:cross)) })
        s.bg(:x)
        p.to(1.3)
        s.bg(:x, three, in: 3.bars)
        type.(two)
        again.(p)
        p.to(3)
        expect(p.notes).to eq([33, 38, 33])
        p.to(6)
        expect(p.notes).to eq([33, 40, 33])
      end
    end
  end

  it 'plays the same samples at any buffer size' do
    a, b = [800, 367].map { |size|
      play(4, size: size) { |p| type.(one); s.bg(:x); p.to(1.5); type.(two) }
    }
    expect((a - b).abs.max).to be < 1e-6
  end

  # A chord of four bars, retyped halfway with one note changed.
  it 'plays held notes on, ends the one that went, and starts the one that came' do
    play(5) do |p|
      hold = ->(*chord) { type.(s.seq(chord).n1.stretch(4).loop) }
      hold.(a1, c2, e2)
      s.track(:x) { |c| c.synth(voices: 4) { |v| v.hz.saw * v.amp_env } }
      s.bg(:x)
      held = -> {
        a = p.session.timeline_nodes_of(:x) && p.session.players[:x] && p.session.instance_variable_get(:@players).each_value.find { |x| x.name == :x && x.current? }.input.synths[0].allocator
        a.lanes.each_index.map { |i| a.lane_state(i) }.select { |v| v.state == :sounding }.to_h { |v| [v.note.to_i, v.on_seq] }
      }
      p.to(1.5)
      before = held.()
      expect(before.keys).to contain_exactly(33, 36, 40)
      s.track(:x, s.seq([a1, d2, e2]).n1.stretch(4).loop) { |c| c.synth(voices: 4) { |v| v.hz.saw * v.amp_env } }
      p.to(2.5)
      after = held.()
      expect(after.keys).to contain_exactly(33, 38, 40)
      expect(after.slice(33, 40)).to eq(before.slice(33, 40)) # (not struck again)
      # (each ends with the clip: nothing hangs)
      s.track(:x, s.seq(r).n1.loop) { |c| c.synth(voices: 4) { |v| v.hz.saw * v.amp_env } }
      p.to(4.5)
      expect(held.()).to eq({})
    end
  end

  # What the clip of :x sends from the landing on: [bar, +1 or -1, note].
  define_method(:sent) do |bars, &steps|
    log = []
    play(bars) do |p|
      steps.(p)
      p.to(1.5)
      allow_any_instance_of(s::MIDI::ClipSource).to receive(:read).and_wrap_original do |m, from, to|
        m.call(from, to).each { |e| log << [(p.session.frame / 96_000.0).round(2), e.note_on? ? 1 : -1, e.note.to_i] if %i[note_on note_off].include?(e.type) }
      end
      # (and what a synth's stream makes of the notes at the landing)
      allow_any_instance_of(s::MIDI::Stream).to receive(:notes_taken_over).and_wrap_original do |m, from|
        m.call(from).each { |e| log << [(p.session.frame / 96_000.0).round(2), e.note_on? ? 1 : -1, e.note.to_i] }
      end
      p.again.()
      p.to(bars)
    end
    log
  end
  player.attr_accessor(:again)

  # (the review: each of these was cut, struck again, or silent)
  it 'holds a note over the landing in a generated clip, in another key, and in a loop on a clock' do
    made = {
      'another key' => ->(p) {
        s.key(:c)
        keyed = ->(*n) { s.track(:x, s.seq(*n, key: :c).n1.stretch(3).loop, &voice) }
        keyed.(s::C3, s::E3)
        s.bg(:x)
        p.to(1)
        s.key(:d)
        p.again = -> { keyed.(s::C3, s::G3) }
      },
      'a clock' => ->(p) {
        on = ->(n) { s.track(:x, s.seq(a1, n).n1.stretch(3).loop(align: :launch), clock: 5.seconds, &voice) }
        on.(c2)
        s.bg(:x)
        p.again = -> { on.(d2) }
      },
    }
    expect(sent(2.4, &made['another key'])).to eq([])
    expect(sent(2.4, &made['a clock'])).to eq([[2.0, -1, 36], [2.0, 1, 38]])
    # (a generator that reads a knob decides its notes as it plays)
    pad = sent(3.5) { |p|
      s.knob(:busy, 0.5, range: 0..1)
      p.again = -> { s.track(:x, s.generate(4.bars, busy: s.knob(:busy), values: [33], seed: 1) { |c, _d, busy:| [[0r, 4r, 33 + c, busy]] }, &voice) }
      p.again.()
      s.bg(:x)
    }
    expect(pad).to eq([])
  end

  it 'starts a clip that plays once and would be over where the line lands' do
    once = ->(clip) { s.track(:x, clip, &voice) }
    log = sent(3) { |p|
      once.(s.seq(a1, a1, a1, a1, a1, a1, a1, a1, a1).n4)
      s.bg(:x)
      p.again = -> { once.(s.seq(*[c2] * 8).n4) }
    }
    expect(log.select { |_, on, n| on == 1 && n == 36 }.first[0]).to eq(2.0)
  end

  it 'keeps where a controller stands, over an effect or a clip without its lane' do
    value = ->(p) { p.session.instance_variable_get(:@players).each_value.find(&:current?).input.nodes.flat_map { |n| [n, *n.graph] }.grep(s::Notes::Control).map(&:value).uniq }
    play(4) do |p|
      line.(cc.(1)) { |c| c.synth(voices: 2) { |v| v.hz.saw.lp4(v.cc(1, range: 200..1200)) * v.amp_env } }.(p)
      s.bg(:x)
      p.to(1.2)
      s.bg(:x, riff)
      p.to(2.5)
      expect(value.(p)).to include(be_within(10).of(900))
      s.fx(:x, ->(x) { x.lp4(5000) })
      p.to(3.5)
      expect(value.(p)).to include(be_within(10).of(900))
    end
  end

  # (a block without a clip makes its own clip of the one that plays)
  it "plays the block's new transposition of the clip that plays, launched since or not" do
    [false, true].each do |launched|
      play(5) do |p|
        moved = ->(clip, by) { s.track(:x, *[clip].compact) { |c| voice.(c.transpose(by)) } }
        moved.(one, 12)
        s.bg(:x)
        p.to(1.2)
        s.bg(:x, two) if launched
        p.to(2.5)
        moved.(nil, 7)
        p.to(4)
        expect(p.notes).to eq([40, launched ? 45 : 43, 40])
      end
    end
  end

  # A setting a node keeps in an instance variable is not state, whichever node
  # it is: a line typed again with another strike rule kept the old one, and a
  # bass went silent (a review of touching notes that strike).
  it "keeps each notes node's settings, and takes the state of the one before" do
    kind = Class.new(MB::Sound::Notes::Trigger) do
      def initialize(stream, legato:)
        super(stream)
        @legato = legato
        @count = 0
      end
      attr_accessor :legato, :count
    end
    stream = one.stream
    old = kind.new(stream, legato: true)
    old.count = 5
    new = kind.new(stream, legato: false)
    new.carry_restore(old.plan_snapshot)
    expect([new.legato, new.count]).to eq([false, 5])
  end
end
