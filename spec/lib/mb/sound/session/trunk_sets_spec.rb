# Sets of the trunk before live knobs M5 sound the same, and say only what is
# news (Linux loaded 200 of them, 2026-12-24).
RSpec.describe('sets from before live knobs M5', :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # (a track's kit has a voice for every drum, for its keys: the hats' shared
  # oscillators ran on between a lone hat's hits, so each came at another phase)
  it "plays a lone hat of an 808 the same with a track's keys as without" do
    {
      "a grid" => -> { track :k, grid(hat: 'x.x.x.x.').loop, MB::Sound::L.kit.tr808 },
      "a grid with both hats" => -> { track :k, grid(hat: 'x.x.x.x.', open_hat: '.x').loop, MB::Sound::L.kit.tr808 },
      "a clip" => -> { track :k, seq(MB::Sound::Fs2).n8.loop, MB::Sound::L.inst.jungle_perc },
    }.each do |what, code|
      keyless, keys = [false, true].map do |one|
        s = session
        s.arrangement.one_synth = one
        run(s, &code)
        run(s) { bg :k, on: :now }
        SpecBuffers.join(45.times.map { s.process_buffer[0].dup })
      end
      expect(keys.abs.max).to be > 0.01
      expect(keys).to eq(keyless), what
    end
  end

  # (an 808's envelopes are inside its builder now; they had a sustain of 0,
  # which every set of one said)
  it "says nothing of a number inside a builder that plays anyway, and once that a turned one is gone" do
    load = lambda do |line|
      s = session
      text = <<~RUBY
        graph 37, kind: :set
        #{line}
        bass = seq(C2, E2).n8.loop
        track :lead, bass, L.inst.clean_808.with("env[1]": { sustain: 0.0 }, env: { sustain: 0.0 })
        playing :lead
      RUBY
      run(s) { MB::Sound::GraphIO.load(text, session: s) }
      4.times { s.process_buffer }
      s.container?(:lead).mismatches.select { |m| m.path.end_with?('sustain') }.map(&:reason)
    end
    knob = ->(at) { %(knob :"lead/env/sustain", (0.0..1.0).at(#{at}), written: 0.0) }
    expect(load.(knob.(0.0))).to eq([])
    expect(load.(knob.(0.5))).to match([/\Athe set's 0\.5 .*not applied/])
  end

  # Loads set +text+, plays a little, and saves it: [what the console said,
  # the text saved].
  def resave(text, scene: nil)
    s = session
    out = StringIO.new
    was = $stdout
    $stdout = out
    saved = run(s) do
      MB::Sound::GraphIO.load(text, session: s)
      go(scene, at: :now) if scene
      4.times { s.process_buffer }
      MB::Sound::GraphIO.dump(s.arrangement)
    end
    [out.string, saved]
  ensure
    $stdout = was
  end

  # (+body+: `knob` lines, then the rest)
  def set_text(body, format: 37)
    knobs, rest = body.lines(chomp: true).partition { |l| l.start_with?('knob ') }
    ["graph #{format}, kind: :set", *knobs, 'bass = seq(C2, E2).n8.loop', *rest, 'playing :lead', ''].join("\n")
  end

  def track_line(text) = text[/^track :lead, .*/]

  not_applied = /not applied/

  # (saved until 2026-12-24 with the `with` the line had, and then refused)
  describe 'a `with` that names what the sound has no more' do
    {
      clean_808: %w[env env[1] env[2]],
      cinematic: %w[env env[2] env[3] env[4] env[5]],
      impact: %w[env env[2] env[3] env[4] env[5]],
      sub_drop: %w[env env[2] env[3] env[4] env[5]],
      trailer: %w[env env[2] env[3] env[4] env[5]],
    }.each do |name, envs|
      it "is said once, and left out of the next save (#{name})" do
        knobs = envs.map { |e| %(knob :"lead/#{e}/sustain", (0.0..1.0).at(0.5), written: 0.0) }
        with = envs.map { |e| %("#{e}": { sustain: 0.0 }) }.join(', ')
        said, saved = resave(set_text([*knobs, "track :lead, bass, L.inst.#{name}.with(#{with})"].join("\n")))
        expect(said.scan(not_applied).length).to eq(envs.length)
        expect(track_line(saved)).to end_with(", :#{name}")

        said, again = resave(saved)
        expect(said).not_to match(not_applied)
        expect(track_line(again)).to eq(track_line(saved))
      end
    end

    it 'keeps the rest of the `with`' do
      _, saved = resave(set_text('track :lead, bass, L.inst.clean_808.with(decay: 5.0, env: { sustain: 0.3 })'))
      expect(track_line(saved)).to end_with('L.inst.clean_808.with(decay: 5.0)')
      expect(resave(saved).first).not_to match(not_applied)
    end

    it "keeps a kit's, and what is for a drum not built yet" do
      said, saved = resave(set_text("d = grid(kick: 'x...').loop\ntrack :lead, d, L.kit.tr808.with(kick: { env: { sustain: 0.3 }, gone: { sustain: 0.2 } }, snare: { env: { sustain: 0.1 } })"))
      expect(said).to match(%r{lead/kick/gone/sustain: the set's 0\.2 .*not applied})
      expect(track_line(saved)).to include('kick: { env: { sustain: 0.3 } }', 'snare: { env: { sustain: 0.1 } }')
      expect(track_line(saved)).not_to include('gone')
      expect(track_line(resave(saved).last)).to eq(track_line(saved))
    end

    # (this sound's envelopes have other names now: a line that gives what its
    # code says, as after taking the edits back, was saved with the old ones)
    it 'is not saved by its old name where the sound still has it by another' do
      given = '"env[1]": { attack: 0.0, decay: 0.12 }, env: { attack: 0.0, decay: 1.2 }'
      said, saved = resave(set_text("track :lead, bass, L.inst.tine_piano.with(#{given})"))
      expect(said).not_to match(not_applied)
      expect(track_line(saved)).to end_with(', :tine_piano')

      _, saved = resave(set_text("track :lead, bass, L.inst.tine_piano.with(#{given.sub('0.12', '0.2')})"))
      expect(track_line(saved)).to match(/L\.inst\.tine_piano\.with\(.*decay: 0\.2/)
      expect(track_line(saved)).not_to include('env[1]')
      expect(track_line(resave(saved).last)).to eq(track_line(saved))
    end

    # (master-ai saved these, format 44)
    it 'is left out of a later set too, where an old set would have had the name' do
      said, saved = resave(set_text('track :lead, bass, L.inst.clean_808.with("env[1]": { sustain: 0.0 }, env: { sustain: 0.0 })', format: 44))
      expect(said).not_to match(not_applied) # (it plays 0 there)
      expect(track_line(saved)).to end_with(', :clean_808')

      said, = resave(set_text('track :lead, bass, L.inst.clean_808.with(env: { sustain: 0.3 })', format: 44))
      expect(said).to match(%r{lead/env/sustain: the set's 0\.3 .*not applied})
    end

    it 'is an error where it is a mistyped name, in a set or typed' do
      ['envv: { sustain: 0.3 }', 'env: { sustian: 0.3 }', 'env: { sustain: 0.3 }, envv: { sustain: 0.1 }'].each do |with|
        wrong = with[/envv|sustian/]
        expect { resave(set_text("track :lead, bass, L.inst.clean_808.with(#{with})", format: 44)) }.to raise_error(/names .*#{wrong}.*doesn't have/)
      end
      s = session
      text = set_text('track :lead, bass, :clean_808', format: 44)
      run(s) { MB::Sound::GraphIO.load(text, session: s) }
      expect { run(s) { track :lead, seq(MB::Sound::C2).n8.loop, MB::Sound::L.inst.clean_808.with(env: { sustain: 0.3 }) } }.to raise_error(/doesn't have/)
    end
  end

  it "saves again none of an old set's lines about a number the sound has no more" do
    k = %(knob :"lead/env/sustain", (0.0..1.0).at(0.5), written: 0.0\n)
    t = "track :lead, bass, :clean_808\n"
    {
      'a scene' => t + 'scene :a, lead: { "env/sustain": 0.4 }',
      "a scene's path" => t + 'scene :a, "lead/env/sustain": 0.4',
      'a section' => t + 'section :a, 4.bars, "lead/env/sustain": 0.4',
      'a turn' => t + 'turn :"lead/env/sustain", 0.4',
      'a follower' => t + %(track :b, bass, :house_bass\nturn :"b/cutoff", :"lead/env/sustain"),
      'a controller' => k + t + 'assign :"lead/env/sustain", cc: 22',
      'a cable' => k + t + %(wire :"lead/env/sustain", 3.hz.lfo, 0.1\nmute :"lead/env/sustain/lfo"),
    }.each do |what, body|
      said, saved = resave(set_text(body))
      expect(said).to match(not_applied), what
      expect(saved).not_to include('lead/env', 'env/sustain":'), what
      expect(resave(saved).first).not_to match(not_applied), what
    end
  end

  it "saves a scene's block without its lines for such a number" do
    block = ->(lines) { set_text("track :lead, bass, :clean_808\n#{lines}") }
    said, saved = resave(block.(%(scene(:a) { |t| turn :"lead/env/sustain", 0.4; turn :"lead/tone", 0.7 })))
    expect(said).to match(not_applied)
    expect(saved).to include('scene(:a) { |t| turn :"lead/tone", 0.7 }')
    expect(resave(saved, scene: :a).first).not_to match(not_applied)

    _, saved = resave(block.(%(scene :a do |t|\n  turn :"lead/tone", 0.7\n  mute :"lead/env/sustain/lfo"\n  turn :"lead/env/sustain", 0.4\nend)))
    expect(saved).to match(/do \|t\|\n\s*turn :"lead\/tone", 0\.7\n\s*end/)
    expect(resave(saved, scene: :a).first).not_to match(not_applied)

    # (one saved with it until 2026-12-24: the scene plays without that line)
    said, = resave(set_text(%(track :lead, bass, :clean_808\nscene(:a) { |t| turn :"lead/env/sustain", 0.4; turn :"lead/tone", 0.7 }), format: 44), scene: :a)
    expect(said).to match(/turn line names no knob of the sound: not applied/)
  end
end
