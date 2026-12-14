# A sweep over every shipped library effect as a link of a track's effect
# insert (fx-knobs-2; the maintainer, 2026-12-13: "Really things should be
# fully tunable"): every declared param is a knob (:"pad/fx/<param>"),
# the link at its knobs' start values plays what the effect alone plays,
# and turning each knob moves the output.  Links build as Track#build
# builds them (Arrangement::Fx.for_track and .call_link) in a Session of
# their own, on one test sound; a turned knob is set as Session#turn sets
# one before the rebuild it causes (Knob#build_value).
RSpec.describe(MB::Sound::Arrangement::TrackKnobs, :aggregate_failures) do
  FXK_BUFFER = 800

  # Knobs turned first so the param under test has something to shape
  # ({ family => { param => { knob => value } } }; the presets have those
  # parts off): a torn woofer's port tuning needs a port, a phaser's lean
  # needs feedback.
  FXK_ENABLE = {
    torn_woofer: {
      port_tone: { port: 2.0 }, box: { port: 2.0 }, screech_rate: { screech: 2.0 }, screech_tone: { screech: 2.0 },
      rub_tone: { rub: 2.0, misalign: 0.9 }, winding: { rub: 2.0, misalign: 0.9 }, rub: { misalign: 0.9 }, misalign: { rub: 2.0 },
      flaps: { flap_count: 4 }, flap_count: { flaps: 2.0 }, tear: { flaps: 2.0, flap_count: 4 }, hole: { wind: 2.0 },
      pop_tone: { pops: 2.0 }, pop_start: { pops: 2.0 }, damage: { pops: 2.0 }, xmax: { pops: 2.0 }, stop: { drive: 8.0 },
    },
    phaser: { lean: { feedback: 0.7 }, oscillate: { feedback: 0.7 }, level: { oscillate: 0.5, feedback: 0.7 } },
    flanger: { noise: { feedback: 0.5 } },
    # (a classic hall's layout has no damping: the room-size layout,
    # which room_size switches to, has)
    reverb: { damping: { room_size: 0.7 } },
  }.freeze

  # Longer renders for effects whose repeats come late (buffers by entry
  # name): feedback is heard from the second echo, 1.5 s in.
  FXK_BUFFERS = { dub: 130, dotted_ping_pong: 130 }.freeze

  # Params whose turn the test sound can't hear, with why ({ family => {
  # param => reason } }); each still starts where the preset plays.
  FXK_QUIET = {
    rotary: { ramp: 'scales the rotors\' spin-up and slow-down: heard when the speed changes' },
    shape_db: {
      above: 'the curve past its last point: heard only above it', below: 'the curve before its first point: heard only below it',
    },
    flanger: { spread: "the right channel's LFO offset: heard with a stereo input" },
    phaser: { spread: "the right channel's LFO offset: heard with a stereo input" },
  }.freeze

  # Params heard only in some presets, with why ({ entry => { param =>
  # reason } }).
  FXK_QUIET_ENTRY = {
    barberpole: { shape: 'a barber pole moves one way: no LFO shape' },
    funk_dub_loop: { dub: 'records into a 4-bar loop', keep: "the loop's feedback per 4-bar pass" },
  }.freeze

  def source = (55.hz.saw.at(0.6) + 220.hz.saw.at(0.3) + MB::Sound.noise.at(0.1)) * (2.hz.square.at(0.5) + 0.5)

  def render(g, buffers)
    outs = g.is_a?(MB::Sound::GraphNode::Channels) ? g.to_a : [g]
    bufs = outs.map { [] }
    buffers.times { outs.each_with_index { |o, i| (b = o.sample(FXK_BUFFER)) && bufs[i] << b.dup } }
    bufs.map { |l| SpecBuffers.join(l) }
  end

  # The level of +b+ - +a+ against +a+ in dB (-Float::INFINITY when equal).
  def diff_db(a, b)
    num = 0.0
    den = 1e-30
    a.zip(b).each do |x, y|
      return Float::INFINITY if y.nil? || x.length != y.length
      d = Numo::DFloat.cast(x) - Numo::DFloat.cast(y)
      num += (d * d).sum
      den += (Numo::DFloat.cast(x)**2).sum
    end
    num == 0 ? -Float::INFINITY : 10 * Math.log10(num / den)
  end

  # Effect +e+ built as track :pad's insert link in a new Session, with
  # +turns+ ({ param => value }) set first; [rendered channels, spec].
  def link_render(e, buffers, turns = {})
    s = MB::Sound::Session.new(realtime: false)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.with_seed(5) do
        link = described_class.insert_names(:pad, [e])[0]
        turns.each do |name, v|
          sp = link.specs.fetch(name)
          k = described_class.inserting(:pad, s, link) { described_class.knob_for(s, :pad, sp.param) }
          k.set(v, frame: k.next_frame)
          k.build_value = v
        end
        render(MB::Sound::Arrangement::Fx.for_track(:pad, s, [e]) { MB::Sound::Arrangement::Fx.call_link(e, source, 0) }, buffers)
      end
    end
  ensure
    s&.close
  end

  # +e+ alone on the test sound (in a Session of its own: a rack document
  # places its rack there).
  def plain(e, buffers)
    s = MB::Sound::Session.new(realtime: false)
    MB::Sound::Session.with_context(session: s) { MB::Sound.with_seed(5) { render(e.call(source), buffers) } }
  ensure
    s&.close
  end

  # A value of +sp+'s knob away from its start, toward the far end of its
  # range (+far+: the near end instead; a lean heard on one half of a slow
  # sweep only).
  def turned(sp, far)
    spec = MB::Sound::GraphNode::Knob::Spec.new(name: :x, default: described_class.knob_default(sp.param), curve: described_class.curve_of(sp.param))
    pos = spec.position(spec.default).to_f
    spec.value(far ? (pos > 0.5 ? 1.0 : 0.0) : (pos > 0.5 ? 0.15 : 0.85)).to_f
  end

  def entries = MB::Sound::Library.index.entries(kind: :effect)

  # Problems turning each knob of +e+ (Strings).
  def turn_problems(e, buffers: 60)
    specs = described_class.insert_specs(e)
    quiet = FXK_QUIET.fetch(e.family, {}).merge(FXK_QUIET_ENTRY.fetch(e.name, {}))
    bases = {}
    specs.filter_map do |sp|
      next if quiet.key?(sp.name)
      enable = FXK_ENABLE.dig(e.family, sp.name) || {}
      base = bases[enable] ||= enable.empty? ? plain(e, buffers) : link_render(e, buffers, enable)
      moved = diff_db(base, link_render(e, buffers, enable.merge(sp.name => turned(sp, false))))
      moved = diff_db(base, link_render(e, buffers, enable.merge(sp.name => turned(sp, true)))) if moved < -60 # (the other side)
      "#{e.head_path} #{sp.name} (#{sp.mode}): turning it moved the output only #{moved.round(1)} dB" if moved < -60
    rescue StandardError => err
      "#{e.head_path} #{sp.name} (#{sp.mode}): #{err.class}: #{err.message.lines.first.chomp}"
    end
  end

  it 'makes every declared param of every shipped effect a knob that starts where the preset plays' do
    expect(entries.length).to be >= 80
    problems = entries.filter_map do |e|
      specs = described_class.insert_specs(e)
      declared = e.family == :preset ? e.params.select { |_, q| q.numeric? }.keys : e.params.keys
      missing = declared - specs.map(&:name) - described_class::INSERT_CONFLICTS.fetch(e.family, {}).keys
      start = diff_db(plain(e, 12), link_render(e, 12))
      # (bit for bit, or float32 knob readings against the preset's Float
      # numbers: -102 dB at most, the jet flanger's rate)
      "#{e.head_path}: #{"no knob for #{missing.inspect} " unless missing.empty?}#{"start #{start.round(1)} dB" if start > -96}" if !missing.empty? || start > -96
    end
    expect(problems).to eq([])
  end

  # (one preset of each family here; every preset in the slow tier)
  families = MB::Sound::Library.index.entries(kind: :effect).group_by(&:family)
  families.each do |family, list|
    it "moves the output when each knob of #{family} effects turns" do
      problems = slow_tier(list, keep: 1).flat_map { |e| turn_problems(e, buffers: FXK_BUFFERS.fetch(e.name, 60)) }
      expect(problems).to eq([])
    end
  end
end
