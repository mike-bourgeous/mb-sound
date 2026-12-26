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

  it 'gives the presets one level where they were 20 dB and more apart' do
    names = %i[hall room plate drone]
    now, before = [true, false].map { |m| names.map { |n| mean(gains(n, %i[pluck noise], mix: 1, makeup: m)) } }
    expect(before.max - before.min).to be > 20
    expect(now.max - now.min).to be < 3
  end

  it 'keeps the level whatever the decay and the room, mono or stereo, plainly or by wet:' do
    [{ decay: 0.5 }, { decay: 6 }, { room_size: 0.1, decay: 1 }, { room_size: 1.0 }, { damping: 0.9 }].each do |o|
      expect(mean(gains(nil, %i[pluck keys noise], mix: 1, **o))).to be_within(1.5).of(0), o.inspect
    end
    [[1, 1], [1, 2], [2, 2]].each do |i, o|
      expect(mean(gains(:hall, %i[pluck keys noise], mix: 1, channels: i, outputs: o))).to be_within(1.3).of(0), "#{i} in, #{o} out"
    end
    expect(gains(:hall, [:pluck], wet: 1, dry: 0)).to eq(gains(:hall, [:pluck], mix: 1))
  end

  it 'leaves a preset used plainly as it was, whatever goes in and comes out' do
    [*described_class.presets.keys, nil].each do |name|
      [[1, 1], [1, 2], [2, 2]].each do |i, o|
        x = [phrases[:pluck][0][0...24_000]] * i
        opts = { output_channels: o, extra_time: 0, **(name ? {} : { room_size: 0.5 }) }
        now, was = [{}, { makeup: false }].map { |m| rendered(described_class.reverb(name, input: input(x), **opts, **m)) }
        expect((now[0] - was[0]).abs.max).to be < was[0].abs.max * 0.012, "#{name.inspect} #{i} in, #{o} out" # (0.1 dB)
      end
    end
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
      law = r.decay_law(2.0)
      expect(law.(2.0)).to eq(1.0)
      [0.5, 6.0, 20.0].each do |t|
        want = make.(decay: t).makeup / r.makeup
        expect(law.(t)).to be_within(want * 0.02).of(want)
        expect(law.(Numo::SFloat[t])[0]).to be_within(want * 0.03).of(want)
      end
      expect(law.(6.0)).to be < 0.7
      expect(make.(makeup: false).decay_law(2.0)).to be_nil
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

  describe 'what was saved before' do
    it 'loads graphs with the levels they had, and saves them so' do
      src = -> { 220.hz.saw.at(0.1) }
      load = ->(version, call) { io.load("graph #{version}, name: \"s\"\ninputs :input\ninput.#{call}\n", inputs: { input: src.() }) }
      ['reverb(:hall, mix: 0.4)', 'reverb', 'reverb(room_size: 0.4, wet: 0.5)', 'reverb(:plate, level: 2)'].each do |call|
        old = load.(first - 1, call)
        same = -> { src.().instance_eval(call.include?('(') ? call.sub(/\)\z/, ', makeup: false)') : 'reverb(makeup: false)') }
        expect(rendered(old, 1)).to eq(rendered(same.(), 1)), call
        text = io.dump(old)
        expect(text).to include('makeup: false')
        expect(rendered(io.load(text, inputs: { input: src.() }), 1)).to eq(rendered(same.(), 1)), text
        expect(io.dump(load.(first, call))).not_to include('makeup')
      end
    end

    it 'loads library files with the levels they had, and copies them so' do
      lib = MB::Sound::Library
      up = ->(text) { lib::FileLoader.upgrade("library 9\n#{text}\n", 9).lines.drop(1).join.chomp }
      expect(up.('reverb :mine, room_size: 0.6, wet: -8.db, tags: %i[big]')).to eq('reverb :mine, room_size: 0.6, wet: -8.db, tags: %i[big], makeup: false')
      expect(up.('chain(:x) { |s| s.reverb(:hall, mix: 0.2).at(-3.db) }')).to eq('chain(:x) { |s| s.reverb(:hall, mix: 0.2, makeup: false).at(-3.db) }')
      expect(up.('chain(:x) { |s| s.reverb.at(1) }')).to eq('chain(:x) { |s| s.reverb(makeup: false).at(1) }')
      expect(up.('chain(:x) { |s| s.reverb() }')).to eq('chain(:x) { |s| s.reverb(makeup: false) }')
      expect(up.('chain(:x) { |s| L.fx.hall.(s, mix: 1) + L.fx.reverb.plate.(s) + L.fx.dub.(s) }')).to eq('chain(:x) { |s| L.fx.hall.with(makeup: false).(s, mix: 1) + L.fx.reverb.plate.with(makeup: false).(s) + L.fx.dub.(s) }')
      Dir.mktmpdir do |d|
        old, new = [9, 10].map { |v| File.join(d, "v#{v}.rb").tap { |f| File.write(f, "library #{v}\nreverb :mine, room_size: 0.6, wet: -8.db\n") } }
        expect(lib::FileLoader.load(old, shelf: lib::Shelf.new(name: :user))[0].settings[:makeup]).to eq(false)
        expect(lib::FileLoader.load(new, shelf: lib::Shelf.new(name: :user))[0].settings).not_to have_key(:makeup)
      end
    end

    it 'loads sets with the levels they had, a library reverb and its turned mix too' do
      set = ->(version, fx) {
        "graph #{version}, name: \"s\", kind: :set\nknob :\"a/fx/mix\", 0.6\n\ntrack :a, seq(A3).n4.loop, fx: #{fx} do |c|\n  c.hz.sine.at(0.2)\nend\n"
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
        want = play.(set.(first, 'L.fx.hall.with(makeup: false)'))[1]
        expect(was).to eq(want), fx
        expect(was).not_to eq(now)
        text = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
        expect(text).to include('fx: L.fx.hall.with(makeup: false)')
        expect(play.(text)[1]).to eq(want), text
      end
    end

    it 'loads a set\'s buses and master with the levels they had' do
      text = "graph #{first - 1}, name: \"s\", kind: :set\n\nbus :verb do |sig|\n  sig.reverb(:hall, mix: 1)\nend\nmaster L.fx.room.limit\ntrack :a, seq(A3).n4.loop do |c|\n  c.hz.sine.at(0.2)\nend\n"
      s = session
      MB::Sound::Session.with_context(session: s) { io.load(text) }
      again = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }
      expect(again).to include('reverb(:hall, mix: 1, makeup: false)', 'master L.fx.room.with(makeup: false).limit')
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
      expect(was).to eq(heard.(line.(', makeup: false'), reverb_makeup: true))
      expect((was[0]**2).mean).to be < (heard.(line.(''), reverb_makeup: true)[0]**2).mean / 10
      fx = 'track(:a, seq(C4, E4).n8.loop, fx: L.fx.hall) { |c| c.tone.saw.at(0.1) }; turn :"a/fx/mix", 0.9; bg :a'
      expect(heard.(fx)).to eq(heard.(fx.sub('L.fx.hall', 'L.fx.hall.with(makeup: false)'), reverb_makeup: true))
      expect(MB::Sound::Take.new.send(:start_state)).to include(reverb_makeup: true)
    end
  end

  it 'takes settings on a library reverb' do
    e = MB::Sound::L.fx.hall.with(decay: 3, mix: 0.4)
    expect(e.given_path).to eq('L.fx.hall.with(decay: 3, mix: 0.4)')
    x = [phrases[:pluck][0]]
    expect(rendered(e.(input(x)))).to eq(rendered(input(x).reverb(:hall, decay: 3, mix: 0.4)))
    expect(e.limit.to_ruby).to eq('L.fx.hall.with(decay: 3, mix: 0.4).limit')
    expect { MB::Sound::L.fx.hall.with(decya: 3) }.to raise_error(ArgumentError, /no setting :decya.*decay/m)
    expect { MB::Sound::L.fx.hall.with(mix: 1.hz.lfo) }.to raise_error(ArgumentError, /plain value/)
    expect { 1.constant.reverb(:hall, makeup: 3) }.to raise_error(ArgumentError, /true or false/)
  end
end
