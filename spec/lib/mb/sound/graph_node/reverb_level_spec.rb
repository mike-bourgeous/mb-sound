# A reverb's `mix:` and `wet:` count from the dry sound's own loudness, the
# same for every preset (the maintainer, 2026-12-25: "I do think it's worth
# normalizing the wet level across reverb presets"; a steady saw at mix: 1 came
# back 19 dB down from :hall and 9 dB up from :shimmer), and what was saved
# before plays as it did.
RSpec.describe(MB::Sound::GraphNode::Reverb, 'how loud it is (reverb-level-1)', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:first) { io::FORMATS.key(:even_reverbs) }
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

  let(:own) { described_class::OldLevels::OWN }

  it 'gives the presets one level where they were 20 dB and more apart' do
    names = %i[hall room plate drone]
    now, before = [described_class::OldLevels::EVEN, own].map { |m| names.map { |n| mean(gains(n, %i[pluck noise], mix: 1, makeup: m)) } }
    expect(before.max - before.min).to be > 20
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
  it 'plays the dry sound and a reverb as loud when a preset is used plainly, and its old balance in an old set' do
    x = [phrases[:pluck][0][0...24_000]] * 2
    [*described_class.presets.keys, nil].each do |name|
      opts = { output_channels: 2, extra_time: 0, **(name ? {} : { decay: 3 }) }
      plain, given = [{}, { dry: 1, wet: 1 }].map { |o| rendered(described_class.reverb(name, input: input(x), **opts, **o)) }
      expect(plain).to eq(given), name.inspect
      old = described_class.reverb(name, input: input(x), makeup: own, **opts).outputs[0].sources[:reverb]
      want = described_class::OLD_LEVELS[name]
      expect([old.wet, old.level]).to eq([want[:wet].to_f, want[:lines] ? described_class.classic_level(*want[:lines]) : 1.0]), name.inspect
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
      off = make.(makeup: own)
      off.follow_makeup(:decay, 2.0.constant)
      expect(off.makeup_law).to be_nil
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
        now, before = [described_class::OldLevels::EVEN, own].map { |m| rendered(described_class.reverb(:hall, input: input([phrases[:pluck][0]]), output_channels: 2, mix: 1, extra_time: 0, makeup: m, **o), 2)[0].abs.max }
        expect(now).to be_between(before, before * 30), o.inspect # (the old hall is 29 dB down)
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

  describe 'what was saved before' do
    it 'loads graphs with the levels they had, and saves them so' do
      src = -> { 220.hz.saw.at(0.1) }
      load = ->(version, call) { io.load("graph #{version}, name: \"s\"\ninputs :input\ninput.#{call}\n", inputs: { input: src.() }) }
      ['reverb(:hall, mix: 0.4)', 'reverb', 'reverb(room_size: 0.4, wet: 0.5)', 'reverb(:plate, level: 2)'].each do |call|
        old = load.(first - 1, call)
        same = -> { described_class.with_makeup(false) { src.().instance_eval(call) } }
        expect(rendered(old, 1)).to eq(rendered(same.(), 1)), call
        text = io.dump(old)
        # (in numbers, to the 0.00005 dB they are written with)
        expect(text).to match(/level: -?[\d.]+\.db/)
        expect(old.to_ruby).to match(/level: -?[\d.]+\.db/)
        a, b = [rendered(same.(), 1), rendered(io.load(text, inputs: { input: src.() }), 1)]
        expect((a[0] - b[0]).abs.max).to be < a[0].abs.max * 0.0001
        # (and is a reverb of today's from there on)
        again = io.dump(io.load(text, inputs: { input: src.() }))
        expect(again.lines.last).to eq(text.lines.last)
        expect(io.dump(load.(first, call))).not_to match(/level: -/)
      end
    end

    it 'loads library files with the levels they had, and copies them so' do
      lib = MB::Sound::Library
      up = ->(text) { lib::FileLoader.upgrade("library 9\n#{text}\n", 9).lines.drop(1).join.chomp }
      expect(up.('reverb :mine, room_size: 0.6, wet: -8.db, tags: %i[big]')).to eq('reverb :mine, room_size: 0.6, wet: -8.db, tags: %i[big], level: 9.2955.db')
      expect(up.('chain(:x) { |s| s.reverb(:hall, mix: 0.2).at(-3.db) }')).to eq('chain(:x) { |s| s.reverb(:hall, mix: 0.2, level: -18.6068.db).at(-3.db) }')
      expect(up.('chain(:x) { |s| s.reverb.at(1) }')).to eq('chain(:x) { |s| s.reverb(level: -4.9078.db).at(1) }')
      expect(up.('chain(:x) { |s| s.reverb() }')).to eq('chain(:x) { |s| s.reverb(level: -4.9078.db) }')
      expect(up.('chain(:x) { |s| L.fx.hall.(s, mix: 1) + L.fx.reverb.plate.(s) + L.fx.dub.(s) }')).to eq('chain(:x) { |s| L.fx.hall.with(level: -18.6068.db).(s, mix: 1) + L.fx.reverb.plate.with(level: 5.09.db).(s) + L.fx.dub.(s) }')
      Dir.mktmpdir do |d|
        old, new = [9, 10].map { |v| File.join(d, "v#{v}.rb").tap { |f| File.write(f, "library #{v}\nreverb :mine, room_size: 0.6, wet: -8.db\n") } }
        expect(lib::FileLoader.load(old, shelf: lib::Shelf.new(name: :user))[0].settings[:makeup]).to equal(own)
        expect(lib::FileLoader.load(new, shelf: lib::Shelf.new(name: :user))[0].settings).not_to have_key(:makeup)
      end
    end

    it 'loads sets with the levels they had, a library reverb too, its turned mix where the set is of then' do
      set = ->(version, fx, mix = "knob :\"a/fx/mix\", 0.6\n") {
        "graph #{version}, name: \"s\", kind: :set\n#{mix}\ntrack :a, seq(A3).n4.loop, fx: #{fx} do |c|\n  c.hz.sine.at(0.2)\nend\n"
      }
      play = ->(text) {
        s = session
        MB::Sound::Session.with_context(session: s) { io.load(text) }
        run(s, 'bg :a')
        [s, heard(s, 1)]
      }
      now = play.(set.(first, ':hall'))[1]
      [':hall', 'L.fx.hall', '{ reverb: :hall }'].each do |fx|
        s, was = play.(set.(first - 1, fx))
        want = play.(set.(first, fx).sub(', kind:', ', reverbs: { a: 49 }, kind:'))[1]
        expect(was).to eq(want), fx
        expect(was).not_to eq(now)
        # (saved, it has its level in numbers)
        s, was = play.(set.(first - 1, fx, ''))
        text = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
        expect(text).to match(/fx: L\.fx\.hall\.with\(wet: -20\.db, level: 1\.3932\.db\)\) { /)
        expect((play.(text)[1][0] - was[0]).abs.max).to be < was[0].abs.max * 0.0001
      end
    end

    # (a copied line against the one it came from: the reverb of a new session
    # beside one in an old one)
    it 'copies library lines whose settings are written another way at the levels they had' do
      up = ->(text) { MB::Sound::Library::FileLoader.upgrade("library 9\nx = 0.5\nd = 2.0\nr = #{text}\n", 9).lines[3..].join.sub('r = ', '') }
      play = ->(code, on) {
        s = input([phrases[:pluck][0][0...48_000]] * 2)
        s = MB::Sound::GraphNode::Channels.new(s)
        x = 0.5
        d = 2.0
        described_class.with_makeup(on) { rendered(binding.tap { |b| [s, x, d] && b }.eval(code), 2) }
      }
      ['s.reverb(:hall, wet: x, dry: 0)', 's.reverb(:hall, wet: 0.5 * 1.0)', 's.reverb(:hall, level: x, mix: 1)', 's.reverb(:room, level: 0.5, mix: 1)',
       's.reverb(damping: x)', 's.reverb(:hall, decay: d, mix: x)', 's.reverb(:plate, mix: 0.4, seed: 3)',
       'MB::Sound::L.fx.hall.with(level: 0.5, mix: 1).(s)', 'MB::Sound::L.fx.hall.with(wet: 1, dry: 0).(s)', 'MB::Sound::L.fx.hall.with(decay: 8, mix: 1).(s)'].each do |code|
        was = play.(code.sub('L.fx.hall.with(', 'L.fx.hall.with(makeup: MB::Sound::GraphNode::Reverb::OldLevels::OWN, '), false)
        new = up.(code.sub('MB::Sound::', '')).sub('L.fx', 'MB::Sound::L.fx')
        expect(lufs(play.(new, true))).to be_within(code.match?(/decay: d|damping: x/) ? 1 : 0.05).of(lufs(was)), new
        expect(new.include?('# this level fits')).to eq(code.match?(/decay: d|mix: x|damping: x/)), new
      end
    end

    it "keeps the library's own rooms as they are inside an old take" do
      b = MB::Sound
      sounds = {
        boom: -> { b.boom(b::C2, :cinematic) },
        smash: -> { MB::Sound::GraphNode::Channels.new(input([phrases[:pluck][0]] * 2)).room_smash },
        kick: -> { b::L.kit.dnb_kick.(b.grid(16, kick: 'x...x...')) },
      }
      sounds.each do |name, make|
        now, old = [true, false].map { |on| b.rewind; b.seed(1); described_class.with_makeup(on) { n = make.(); rendered(n.respond_to?(:outputs) ? n : MB::Sound::GraphNode::Channels.new([n]), 1) } }
        expect(old).to eq(now), name.to_s
      end
    end

    it 'gives a moving decay the level of where it is' do
      [0.5, 9].each do |t|
        want = described_class::OldLevels.level(:room, { decay: t })
        expect(described_class::OldLevels.level(:room, { decay: t.constant })).to eq(want)
        expect(described_class::OldLevels.level(nil, { room_size: 0.4, decay: t.constant })).to eq(described_class::OldLevels.level(nil, { room_size: 0.4, decay: t }))
      end
    end

    it "reads a new library file's own reverb as it says, in an old set too" do
      l = MB::Sound::Library
      Dir.mktmpdir do |d|
        File.write(File.join(d, 'mine.rb'), "library 10\nreverb :lvl_mine, room_size: 0.6, wet: 0.5\n")
        e = l::FileLoader.load(File.join(d, 'mine.rb'), shelf: l::Shelf.new(name: :user))[0]
        allow(described_class).to receive(:preset_entry).and_call_original
        allow(described_class).to receive(:preset_entry).with(:lvl_mine).and_return(e)
        x = [phrases[:pluck][0][0...24_000]] * 2
        a, b = [{}, { makeup: own }].map { |o| rendered(described_class.reverb(:lvl_mine, input: input(x), output_channels: 2, **o)) }
        expect(a).to eq(b)
      end
    end

    it 'prints a saved document with the levels it says, and refuses a line it cannot read' do
      text = "graph #{first}, name: \"s\", reverbs: #{first - 1}\ninputs :input\ninput.reverb(:hall, mix: 1)\n"
      expect(MB::Sound::Library::Source::DocumentText.current(text)).to include('reverb(:hall, mix: 1, level: -18.6068.db)')
      expect(MB::Sound::Library::Source::DocumentText.current(text.sub(/, reverbs: \d+/, ''))).not_to include('level:')
      [':hall', '"x"', '{ a: nil }', '{ pad: "x" }'].each do |v|
        expect { io.load(text.sub(/reverbs: \d+/, "reverbs: #{v}"), inputs: { input: 1.constant }) }.to raise_error(MB::Sound::GraphIO::LoadError, /reverbs: says which/), v
      end
    end

    it 'plays on, saved again, with a mix that moves, and says where a decay does' do
      old = <<~TEXT
        graph #{first - 1}, name: "s", kind: :set
        knob :size, (0.5..20.0).at(2.0)
        bus :verb do |sig|
          sig.reverb(:hall, mix: 1, decay: knob(:size))
        end
        track :a, seq(A3).n4.loop, fx: :hall, send: { verb: 0.5 } do |c|
          c.hz.sine.at(0.2).reverb(:room, mix: 0.3)
        end
        master L.fx.room.limit
      TEXT
      load = ->(text) { session.tap { |s| MB::Sound::Session.with_context(session: s) { io.load(text) } } }
      play = ->(s) {
        run(s, 'bg :a')
        a = heard(s, 0.7)
        run(s, 'turn :size, 9; turn :"a/reverb/mix", 0.9')
        [a, heard(s, 1.5)]
      }
      s = load.(old)
      text = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
      # (the level fits where the decay starts: it says so)
      expect(text).to include('level: -22.592.db # this level fits', 'reverb(:room, mix: 0.3, level: -15.0959.db)', 'L.fx.hall.with(wet: -20.db, level: 1.3932.db)')
      a, b = [text, old].map { |x| play.(load.(x))[0][0] }
      expect((a - b).abs.max).to be < b.abs.max * 0.0001
      expect(MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO::SetWriter.new(s.arrangement).piece(:verb) }).to match(/level: -22\.592\.db # this level fits/)
    end

    it 'saves the reverbs, echoes, and samples of a scene\'s block as they played' do
      text = <<~TEXT
        graph 23, name: "s", kind: :set

        bpm 120
        track :a, seq(A3).n4.loop do |c|
          c.hz.sine.at(0.1)
        end
        scene(:x) { bg :b, seq(A3).n4.loop.tone.saw.at(0.1).lp4(900, drive: 2).reverb(:hall, mix: 1).delay(0.02, feedback: 0.3); bg :c, seq(C4).n4.loop.tone.at(0.1).reverb }
        scene(:y) { |t| s = seq(A3).n4.loop.sampler(Sample['sounds/piano0.flac'].instrument); bg :d, s.at(0.1) }
      TEXT
      load = ->(t) { session.tap { |s| MB::Sound::Session.with_context(session: s) { io.load(t) } } }
      play = ->(s) { run(s, 'go :x'); heard(s, 1).tap { |x| expect(x[0].abs.max).to be > 0.01 } }
      s = load.(text)
      again = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
      expect(again).to include('lp4(900, drive: 2, drive_mode: :input).reverb(:hall, mix: 1, level: -18.6068.db).delay(0.02, feedback: 0.3, dry: 0)', '.reverb(level: -4.9078.db) }',
                               ".instrument(one_shot: true)); bg :d")
      l = load.(again)
      expect(MB::Sound::Session.with_context(session: l) { io.dump(l.arrangement) }.lines.grep(/^scene/)).to eq(again.lines.grep(/^scene/))
      a, b = [text, again].map { |x| play.(load.(x))[0] }
      expect((a - b).abs.max).to be < a.abs.max * 0.0001
    end

    it 'loads a set\'s buses and master with the levels they had' do
      text = "graph #{first - 1}, name: \"s\", kind: :set\n\nbus :verb do |sig|\n  sig.reverb(:hall, mix: 1)\nend\nmaster L.fx.room.limit\ntrack :a, seq(A3).n4.loop do |c|\n  c.hz.sine.at(0.2)\nend\n"
      s = session
      MB::Sound::Session.with_context(session: s) { io.load(text) }
      again = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
      expect(again).to include('reverb(:hall, mix: 1, level: -18.6068.db)').and match(/^master L\.fx\.room\.with\(wet: -10\.db, level: -[\d.]+\.db\)\.limit$/)
    end

    it 'replays takes with the levels they had' do
      heard = ->(line, **opts) {
        r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil, ends: 1r, midi_one_based: true, drive_mode: :output, touching_strikes: true, **opts) { |rp| rp.line(0r, Array.new(line.scan(/(?:bg|turn) /).length, 0r), line) }
        out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
        r.render(out, tail: 0)
        out.captured
      }
      line = ->(o) { "bg :a, seq(C4, E4).n8.loop.tone.saw.at(0.1).reverb(:hall, mix: 1#{o})" }
      was = heard.(line.(''))
      expect((was[0] - heard.(line.(', level: -18.6068.db'), reverb_makeup: true)[0]).abs.max).to be < was[0].abs.max * 0.002
      expect((was[0]**2).mean).to be < (heard.(line.(''), reverb_makeup: true)[0]**2).mean / 10
      fx = 'track(:a, seq(C4, E4).n8.loop, fx: L.fx.hall) { |c| c.tone.saw.at(0.1) }; turn :"a/fx/mix", 0.9; bg :a'
      expect(heard.(fx)).not_to eq(heard.(fx, reverb_makeup: true))
      expect(MB::Sound::Take.new.send(:start_state)).to include(reverb_makeup: true)
    end
  end

  it 'keeps the levels of an old take that plays on into the live session, and saves them' do
    s = session
    s.reverb_makeup = false # (Take::Replay#play while it runs)
    run(s, 'track(:a, seq(C4, E4).n8.loop, fx: ->(x) { x.reverb(:room, mix: 0.5) }) { |c| c.tone.saw.at(0.1).reverb(:hall, mix: 1) }; ' \
           'bus(:verb) { |x| x.reverb(:hall, mix: 1) }; master { |x| x.reverb(:hall, mix: 0.2) }')
    s.reverb_makeup = true
    text = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
    expect(text.scan(/reverb\([^)]*\)/).length).to eq(4)
    expect(text.scan(/reverb\([^)]*level: -[\d.]+\.db\)/).length).to eq(4)
    # (one sound with both kinds: the new one says nothing)
    run(s, 'fx :a, L.fx.reverb.plate')
    mixed = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
    expect(mixed).to match(/fx: { reverb: :plate }/).and match(/reverb\(:hall, mix: 1, level: -18\.6068\.db\)/)
    # (and what is typed from here is new)
    run(s, 'track(:a, seq(C4, E4).n8.loop, fx: :off) { |c| c.tone.saw.at(0.1).reverb(:hall, mix: 1) }; bus(:verb) { |x| x.reverb(:hall, mix: 1) }; master { |x| x.reverb(:hall, mix: 0.2) }')
    expect(MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }).not_to match(/level: -|makeup/)
  end

  it 'plays a new document and a genre as themselves inside an old take' do
    s = session
    s.reverb_makeup = false
    text = "graph #{first}, name: \"s\", kind: :set\n\ntrack :a, seq(A3).n4.loop, fx: :hall do |c|\n  c.hz.sine.reverb(:room, mix: 1)\nend\n"
    MB::Sound::Session.with_context(session: s) { io.load(text) }
    expect(s.arrangement.tracks[:a].fx).to eq([MB::Sound::L.fx.hall])
    expect(MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }).to match(/reverb\(:room, mix: 1\)$/)
    levels = [false, true].map { |on|
      s.reverb_makeup = on
      x = MB::Sound::Session.with_context(session: s) { MB::Sound.genre(:dnb).bus_chain(:hall, MB::Sound::GraphNode::Channels.new(input([phrases[:pluck][0]] * 2))) }
      lufs(rendered(x, 2))
    }
    expect(levels[0]).to eq(levels[1])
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

    it "isn't said of a bus that means it, one that tracks play into, or a set or an old take" do
      ['s.reverb(:hall, mix: 1)', 's.reverb(:hall, dry: 0)', 's.reverb(:hall, mix: 0.3)', 's.reverb(:room).compress(threshold: -20.db)', 's.delay(0.2, mix: 1).reverb(:hall)'].each do |fx|
        s = session
        expect { run(s, "bus(:verb) { |s| #{fx} }; #{track}; feed :p, :verb, -6.db") }.not_to output.to_stderr
      end
      s = session
      expect { run(s, "bus(:verb) { |s| s.reverb(:room) }; #{track.sub('n4.loop', 'n4.loop, to: :verb')}; track(:q, seq(C3).n1.loop) { |c| c.tone }; feed :q, :verb, -6.db") }.not_to output.to_stderr
      s = session
      text = "graph #{first}, name: \"s\", kind: :set\n\nbus :verb do |sig|\n  sig.reverb(:hall)\nend\ntrack :a, seq(A3).n4.loop, send: { verb: 0.5 } do |c|\n  c.hz.sine\nend\n"
      expect { MB::Sound::Session.with_context(session: s) { io.load(text) } }.not_to output.to_stderr
      s = session
      s.reverb_makeup = false
      expect { run(s, "bus(:verb) { |s| s.reverb(:hall) }; #{track}; feed :p, :verb, -6.db") }.not_to output.to_stderr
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
