# A reverb's `mix:` and `wet:` count from the dry sound's own loudness, the
# same for every preset (the maintainer, 2026-12-25: "I do think it's worth
# normalizing the wet level across reverb presets"; a steady saw at mix: 1 came
# back 19 dB down from :hall and 9 dB up from :shimmer), and what was saved
# before plays as it did.
RSpec.describe(MB::Sound::GraphNode::Reverb, 'how loud it is (reverb-level-1)', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:sessions) { [] }

  # Phrases of a few seconds, made once: a pluck, soft keys, a pad, a beat,
  # and pink-like noise, each an Array of channels.
  attr_reader :phrases
  before(:context) do
    n = ->(*names) { names.map { |x| MB::Sound.const_get(x) } }
    l = MB::Sound::L.inst
    @phrases = MB::Sound.with_seed(3) {
      {
        pluck: l.drop_pluck.(MB::Sound.seq(*n.(:C4, :E4, :G4, :B4, :A4, :G4, :E4, :D4)).n8.repeat(3)),
        keys: l.tine_piano.(MB::Sound.seq(n.(:C3, :E3, :B3), n.(:A2, :G3, :C4), n.(:F2, :A3, :E4)).n2),
        pad: l.low_fifth_pad.(MB::Sound.seq(n.(:A2, :E3, :C4), n.(:F2, :C3, :A3)).n1),
        beat: MB::Sound.tr909(MB::Sound.grid(16, kick: 'x...x...x...x...', snare: '....x.......x...', closed_hat: 'x.x.x.x.x.x.x.x.').loop),
        noise: MB::Sound.noise.at(0.1).lp1(300),
      }.transform_values { |g| rendered(g, 6) }
    }
  end

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true).tap { |s| sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  def heard(s, seconds) = Array.new((seconds * 60).round) { s.process_buffer.map(&:dup) }.transpose.map { |c| Numo::DFloat.hstack(c) }

  # +node+'s channels to its end (or +seconds+).
  def rendered(node, seconds = 60)
    outs = node.is_a?(MB::Sound::GraphNode::MultiOutput) ? node.outputs.to_a : [node]
    bufs = outs.map { [] }
    (seconds * 10).ceil.times do
      b = outs.map { |o| o.sample(4800) }
      break if b.any? { |x| x.nil? || x.empty? }
      b.each_with_index { |x, i| bufs[i] << x.dup.not_inplace! }
    end
    bufs.map { |b| Numo::SFloat.hstack(b) }
  end

  def lufs(channels) = MB::Sound.loudness(channels, true_peak: false).lufs

  def input(data) = data.map { |d| MB::Sound::ArrayInput.new(data: [d]) }.then { |i| i.length == 1 ? i[0] : i }

  # How much louder (dB) each phrase is through the reverb than it was.
  def gains(preset, names = phrases.keys, outputs: 2, channels: nil, **opts)
    names.map { |n|
      x = phrases[n]
      x = [(x[0] + x[-1]) * 0.5] * channels if channels
      dry = outputs > x.length ? [x[0], x[0]] : outputs < x.length ? [x.sum] : x
      lufs(rendered(input(x).then { |i| described_class.reverb(preset, input: i, output_channels: outputs, **opts) })) - lufs(dry)
    }
  end

  def mean(list) = list.sum / list.length

  described_class.presets.each_key do |name|
    it "gives a phrase back about as loud as it was at mix: 1, tail in: #{name}", slow: !%i[hall room plate shimmer].include?(name) do
      g = gains(name, mix: 1)
      expect(mean(g)).to be_within(1.3).of(0), g.inspect
      # (one phrase is off by more: a room has favorite notes, and a cut in
      # its loop takes a kick)
      expect(g.map(&:abs).max).to be < 6.5, g.inspect
    end
  end

  it 'gives the presets one level' do
    now = %i[hall room plate drone].map { |n| mean(gains(n, %i[pluck noise], mix: 1)) }
    expect(now.max - now.min).to be < 3
  end

  it 'keeps the level whatever the decay and the room, from mono or stereo, by mix: or wet:' do
    [{ decay: 0.5 }, { decay: 6 }, { room_size: 0.1, decay: 1 }, { room_size: 1.0 }, { damping: 0.9 }].each do |o|
      expect(mean(gains(nil, %i[pluck keys noise], mix: 1, **o))).to be_within(1.5).of(0), o.inspect
    end
    # (one output carries both sides' energy: his rule, .channel_trim)
    [[1, 1, 3], [1, 2, 0], [2, 2, 0]].each do |i, o, more|
      expect(mean(gains(:hall, %i[pluck keys noise], mix: 1, channels: i, outputs: o))).to be_within(1.3).of(more), "#{i} in, #{o} out"
    end
    expect(gains(:hall, [:pluck], wet: 1, dry: 0)).to eq(gains(:hall, [:pluck], mix: 1))
  end

  # (his pick on :hall, :plate, and :shimmer, 2026-12-26: a plain reverb is as
  # loud as the dry sound; until then each preset had a balance of its own)
  it 'plays the dry sound and a reverb as loud when a preset is used plainly' do
    x = [phrases[:pluck][0][0...24_000]] * 2
    [*described_class.presets.keys, nil].each do |name|
      opts = { output_channels: 2, extra_time: 0, **(name ? {} : { decay: 3 }) }
      plain, given = [{}, { dry: 1, wet: 1 }].map { |o| rendered(described_class.reverb(name, input: input(x), **opts, **o)) }
      expect(plain).to eq(given), name.inspect
    end
  end

  it 'leaves no dry sound with mix: 1 or dry: 0 (what a send wants), and all of it without' do
    x = [phrases[:pluck][0]] * 2
    opts = { input: input(x), output_channels: 2, extra_time: 0, predelay: 0.05 }
    first = ->(o) { rendered(described_class.reverb(:hall, **opts, input: input(x), **o))[0][0...2400] } # (before the reverb begins)
    expect(first.({ mix: 1 }).abs.max).to eq(0)
    expect(first.({ dry: 0 }).abs.max).to eq(0)
    expect(first.({})).to eq(x[0][0...2400])
    expect(gains(:hall, [:pluck], dry: 0)).to eq(gains(:hall, [:pluck], mix: 1))
  end

  it 'plays the guide\'s reverb bus at the level its send says' do
    level = ->(preset) {
      s = session
      run(s, "bus(:verb) { |s| s.reverb(#{preset.inspect}, mix: 1) }; track(:p, seq(C4, E4, G4, B4).n8.loop) { |c| c.tone.saw.at(0.1) }; bg :p; level :p, 0; feed :p, :verb, 1, pre: true")
      lufs(heard(s, 6))
    }
    s = session
    run(s, 'track(:p, seq(C4, E4, G4, B4).n8.loop) { |c| c.tone.saw.at(0.1) }; bg :p')
    dry = lufs(heard(s, 6))
    %i[hall room plate].each { |n| expect(level.(n)).to be_within(3).of(dry), n.to_s }
  end

  describe 'a decay that turns' do
    it 'takes its level along, at rest exactly the built one, and as one written with that time' do
      make = ->(**o) { described_class.reverb(:hall, input: input([phrases[:pluck][0]] * 2), output_channels: 2, mix: 1, **o).outputs[0].sources[:reverb] }
      r = make.(decay: 2)
      follow = -> { r.instance_variable_set(:@makeup_law, nil); r.follow_makeup(:decay, 2.0.constant) && r.makeup_law }
      at = ->(t) { [t, *r.instance_variable_get(:@makeup_settings).values_at(:highpass, :lowpass)] }
      expect(follow.().gain(at.(2.0), 100)).to eq(1.0)
      [0.5, 6.0, 20.0].each do |t|
        want = make.(decay: t).makeup / r.makeup
        expect(follow.().gain(at.(t), 100)).to be_within(want * 0.02).of(want) # (from the start: a knob turned before)
        law = follow.()
        law.gain(at.(2.0), 100)
        g = law.gain(at.(t), 480)
        expect(g[0]).to be_within(0.01).of(1) # (from where it was, as fast as the new time decays)
        20.times { g = law.gain(at.(t), 48_000) }
        expect(g).to be_within(want * 0.02).of(want)
      end
      # (at every buffer size the same)
      whole, parts = [[960], [100, 460, 400]].map { |ns| l = follow.(); l.gain(at.(2.0), 10); ns.map { |n| l.gain(at.(5.0), n) }.reduce { |x, y| x.concatenate(y) } }
      expect((whole - parts).abs.max).to be < 1e-12
    end

    it 'keeps the tail that rings when it turns in one move' do
      [[20, 0.3], [0.5, 20]].each do |from, to|
        s = session
        run(s, "track(:p, seq(C4, E4, G4, B4).n8.loop) { |c| c.tone.saw.at(0.1).reverb(room_size: 0.8, decay: #{from}, mix: 1) }; bg :p")
        heard(s, 4)
        was = heard(s, 0.5)
        run(s, "turn :\"p/reverb/decay\", #{to}")
        10.times do
          x = heard(s, 0.1)
          expect(10 * Math.log10((x[0]**2).mean / (was[0]**2).mean)).to be_between(-7, 4), "#{from} to #{to}"
        end
      end
    end

    it 'has a level where nothing decays' do
      [{ feedback_gain: 1 }, { feedback_gain: -1.0 }, { feedback_gain: 0.99999999 }, { decay: 1e6 }, { decay: Float::INFINITY }].each do |o|
        make = ->(**l) { rendered(described_class.reverb(:hall, input: input([phrases[:pluck][0]]), output_channels: 2, mix: 1, extra_time: 0, **l, **o), 2)[0].abs.max }
        network = make.(level: described_class.own_level(:hall, **o))
        expect(make.()).to be_between(network * 0.03, network * 1.1), o.inspect
      end
    end

    it 'stays as loud on a track, without a rebuild or a step' do
      s = session
      run(s, 'track(:p, seq(C4, E4, G4, B4).n8.loop) { |c| c.tone.saw.at(0.1).reverb(room_size: 0.5, decay: 1, mix: 1) }; bg :p')
      before = lufs(heard(s, 4))
      graph = s.player_graph(:p)
      run(s, 'turn :"p/reverb/decay", 8')
      heard(s, 6)
      expect(s.player_graph(:p)).to eq(graph)
      expect(lufs(heard(s, 4))).to be_within(2.5).of(before)
    end
  end

  # (the reverbs' settings by what the level is worked out from: a new one
  # that turns has to be in Makeup::TURNS, or in the second list)
  describe 'a setting that turns' do
    counted = described_class::Makeup::TURNS
    uncounted = %i[wet dry mix level predelay drive crush shimmer freeze threshold gate stretch shift diffusion_shift duck].freeze
    call = '.reverb(room_size: 0.4, decay: 1.5, highpass: 123.4, lowpass: 6543.2, predelay: 0.01, gate: 0.4, stretch: 1.1, max_stretch: 2, duck: -6.db'

    def turned(code, turn = nil)
      s = session
      run(s, "track(:p, seq(C3, R, G4, R).n8.loop) { |c| c.tone.saw.at(0.1)#{code} }; bg :p")
      run(s, turn) if turn
      [s, heard(s, 2)[0][24_000..]]
    end

    def saved(s) = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
    def loaded(text) = session.tap { |s| MB::Sound::Session.with_context(session: s) { io.load(text) } }

    it 'is counted or not, all of them' do
      names = ['', ', mix: 0.7'].flat_map { |o| turned("#{call}#{o})")[0].container?(:p).entries.keys.filter_map { |k| k.to_s[%r{\Areverb/(\w+)\z}, 1]&.to_sym } }.uniq
      expect(names - uncounted).to match_array(counted)
      expect(names).to include(:stretch, :shift, :predelay)
    end

    it 'sounds alike turned, saved, printed, and typed, and at rest as with no knobs' do
      MB::Sound::Session::Containers.every_track = false
      plain = turned("#{call})")[1]
      MB::Sound::Session::Containers.every_track = true
      expect(turned("#{call})")[1]).to eq(plain)

      { decay: [5.0], highpass: [1204.0, 2000.0], lowpass: [400.0, 15_000.0], drive: [3.0], stretch: [1.7], predelay: [0.03] }.each do |name, tos|
        tos.each do |to|
          s, live = turned("#{call})", "turn :\"p/reverb/#{name}\", #{to}, smooth: 0")
          level = ->(x) { 10 * Math.log10((x**2).mean / (live**2).mean) }
          l = loaded(saved(s))
          run(l, 'bg :p')
          expect(level.(heard(l, 2)[0][24_000..])).to be_within(0.05).of(0), "#{name} #{to}, saved"
          printed = MB::Sound::Session.with_context(session: s) { s.container?(:p).to_ruby }
          expect(printed).to match(/#{name}: #{to.to_i}/)
          p = session
          run(p, printed.sub('track :p do', 'track :p, seq(C3, R, G4, R).n8.loop do') + "\nbg :p")
          expect(level.(heard(p, 2)[0][24_000..])).to be_within(0.1).of(0), "#{name} #{to}, printed"
        end
      end
    end

    it 'has a level with a bound, however far a filter is turned' do
      make = ->(**o) { described_class.reverb(input: input([phrases[:pluck][0]] * 2), output_channels: 2, mix: 1, **o).outputs[0].sources[:reverb].makeup }
      [0.2, 2.0, 20.0].each do |decay|
        # (nothing kept from pass to pass: a line gives its input once, 3 dB
        # for the two outputs' energy)
        expect(make.(decay: decay, highpass: 20_000)).to be_between(0.7, 0.73)
        expect(make.(decay: decay, lowpass: 20)).to be_between(0.7, 0.73)
        expect(make.(decay: decay, highpass: 8000)).to be < 0.73
      end
    end

    it 'goes on from the sound before when its line is typed again with another filter' do
      s = session
      line = ->(hz) { "track(:p, seq(C3, G3, C4, G4).n8.loop) { |c| c.tone.saw.at(0.1).reverb(room_size: 0.8, decay: 6, mix: 1, highpass: #{hz}) }; bg :p" }
      run(s, line.(50))
      heard(s, 6)
      was = heard(s, 0.5)[0]
      run(s, line.(2000))
      20.times { expect(10 * Math.log10((heard(s, 0.1)[0]**2).mean / (was**2).mean)).to be < 3 }
    end
  end

  # (sounds tuned before the make-up gain: Boom, RoomSmash, the dnb kick)
  it 'says the level at which a reverb plays at its network\'s own' do
    expect(described_class.own_level(:hall, level: described_class.classic_level(8, 4) * -20.db)).to eq(-18.6068.db)
    [0.5, 9].each { |t| expect(described_class.own_level(:room, decay: t.constant)).to eq(described_class.own_level(:room, decay: t)) }
    x = [phrases[:pluck][0]]
    at = ->(o) { rendered(described_class.reverb(nil, input: input(x), output_channels: 2, dry: 0, wet: 1, level: described_class.own_level(nil, **o), **o), 2) }
    node = described_class.reverb(nil, input: input(x), output_channels: 2, room_size: 0.4, decay: 3).outputs[0].sources[:reverb]
    expect(described_class.own_level(nil, room_size: 0.4, decay: 3).to_f * node.makeup).to be_within(1e-4).of(1)
    expect(lufs(at.({ room_size: 0.4, decay: 8 })) - lufs(at.({ room_size: 0.4, decay: 0.5 }))).to be > 3
  end

  # (the maintainer, 2026-12-26: "it should be clear from docs or usage that dry is included")
  describe 'a plain reverb on a send' do
    let(:said) { /bus :verb: its reverb plays the dry sound too, so :p is heard twice.*mix: 1/ }
    let(:track) { 'track(:p, seq(C4).n4.loop) { |c| c.tone.saw.at(0.1) }' }

    it 'is said once for each time the bus is defined, by feed, by send:, and when the bus comes last' do
      s = session
      run(s, "bus(:verb) { |s| s.hp1(200).reverb(:hall) }; #{track}")
      expect { run(s, 'feed :p, :verb, -6.db') }.to output(said).to_stderr
      expect { run(s, 'feed :p, :verb, -9.db') }.not_to output.to_stderr
      expect { run(s, 'bus(:verb) { |s| L.fx.reverb.plate.(s) }') }.to output(said).to_stderr
      s = session
      run(s, 'bus(:verb) { |s| s.reverb }')
      expect { run(s, track.sub('n4.loop', 'n4.loop, send: { verb: -6.db }')) }.to output(said).to_stderr
      s = session
      run(s, "bus(:verb) { |l, r| [l.reverb(:hall), r.reverb(:hall)] }; #{track}")
      expect { run(s, 'feed :p, :verb, -6.db') }.to output(said).to_stderr
    end

    it 'follows undo, a to: that waits for its bar, and a send at 0' do
      s = session
      run(s, "bus(:verb) { |s| s.reverb(:hall, mix: 1) }; #{track}; bg :p")
      heard(s, 0.5)
      run(s, 'bus(:verb, on: :now) { |s| s.reverb(:hall) }')
      heard(s, 0.5)
      run(s, 'undo')
      heard(s, 0.5)
      expect { run(s, 'feed :p, :verb, -6.db') }.not_to output.to_stderr
      s = session
      run(s, "bus(:verb) { |s| s.reverb(:hall) }; #{track}; track(:q, seq(C3).n1.loop) { |c| c.tone }; bg :p; bg :q")
      heard(s, 0.5)
      run(s, 'bg :r, seq(C2).n1.loop.tone.at(0.1), to: :verb, on: :bar')
      expect { run(s, 'feed :p, :verb, -6.db') }.not_to output.to_stderr
      s = session
      run(s, "bus(:verb) { |s| s.reverb(:hall, mix: 1) }; #{track}; feed :p, :verb, 0")
      expect { run(s, 'bus(:verb) { |s| s.reverb(:hall) }') }.not_to output.to_stderr
      expect { run(s, 'feed :p, :verb, -6.db') }.to output(said).to_stderr
    end

    it "isn't said of a bus that means it, one that tracks play into, or a set" do
      ['s.reverb(:hall, mix: 1)', 's.reverb(:hall, dry: 0)', 's.reverb(:hall, mix: 0.3)', 's.reverb(:room).compress(threshold: -20.db)', 's.delay(0.2, mix: 1).reverb(:hall)'].each do |fx|
        s = session
        expect { run(s, "bus(:verb) { |s| #{fx} }; #{track}; feed :p, :verb, -6.db") }.not_to output.to_stderr
      end
      s = session
      expect { run(s, "bus(:verb) { |s| s.reverb(:room) }; #{track.sub('n4.loop', 'n4.loop, to: :verb')}; track(:q, seq(C3).n1.loop) { |c| c.tone }; feed :q, :verb, -6.db") }.not_to output.to_stderr
      s = session
      text = "graph #{io::FORMAT}, name: \"s\", kind: :set\n\nbus :verb do |sig|\n  sig.reverb(:hall)\nend\ntrack :a, seq(A3).n4.loop, send: { verb: 0.5 } do |c|\n  c.hz.sine\nend\n"
      expect { MB::Sound::Session.with_context(session: s) { io.load(text) } }.not_to output.to_stderr
    end
  end

  it 'takes an insert from dry to the reverb alone, as loud, with its mix knob' do
    tk = MB::Sound::Arrangement::TrackKnobs
    described_class.presets.each_value do |e|
      mix = tk.insert_specs(e).find { |x| x.name == :mix }
      at = ->(m) { v = mix.convert.call(m); (v.respond_to?(:values) ? v.values : v).values_at(:dry, :wet) }
      expect(at.(0)).to eq([1, 0])
      expect(at.(1)).to eq([0, 1])
      expect(at.(mix.start)).to match([be_within(1e-9).of(1), 1.0])
    end
  end

  it 'takes settings on a library reverb' do
    e = MB::Sound::L.fx.hall.with(decay: 3, mix: 0.4)
    expect(e.given_path).to eq('L.fx.hall.with(decay: 3, mix: 0.4)')
    x = [phrases[:pluck][0]]
    expect(rendered(e.(input(x)))).to eq(rendered(input(x).reverb(:hall, decay: 3, mix: 0.4)))
    expect(e.settings).not_to include(:wet) # (`ruby` prints them all)
    expect(e.limit.to_ruby).to eq('L.fx.hall.with(decay: 3, mix: 0.4).limit')
    expect { MB::Sound::L.fx.hall.with(decya: 3) }.to raise_error(ArgumentError, /no setting :decya.*decay/m)
    expect { MB::Sound::L.fx.hall.with(mix: 1.hz.lfo) }.to raise_error(ArgumentError, /plain value/)
    expect { 1.constant.reverb(:hall, makeup: false) }.to raise_error(ArgumentError, /Unknown reverb options: makeup/)
    expect { MB::Sound::L.fx.hall.with(makeup: false) }.to raise_error(ArgumentError, /no setting :makeup/)
  end
end
