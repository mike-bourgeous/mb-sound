# Live knobs M5's sweep, oscillators, envelopes, and players: their settings
# turned at the console with no compile, heard, printed where the code has
# them (or as a `turn` line), saved, loaded, and undone.  What each does in
# every other state: setting_states_spec, by the examples in
# support/setting_examples/sources.rb.
RSpec.describe('live knobs M5: settings of oscillators, envelopes, and players', :aggregate_failures) do
  SOURCE_RIFF = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.named(:riff)

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
  def play(s, n) = n.times { s.process_buffer }
  def samples = Numo::DFloat.cast(@out.captured[0])

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  end

  def playing(patch, blocks)
    code = ->(c) { MB::Sound.synth(c, voices: 2) { |v| patch.call(v) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    s = session
    run(s) { track(:x, SOURCE_RIFF, &code); bg :x, SOURCE_RIFF }
    play(s, blocks)
    s
  end

  def cells(s) = s.container?(:x).entries.filter_map { |p, e| [p, e.knob.latest_value] if e.knob&.cell }.to_h

  def replans
    count = 0
    allow_any_instance_of(MB::Sound::Plan::Installation).to receive(:stale!).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    allow_any_instance_of(MB::Sound::Plan::Region).to receive(:compile).and_wrap_original { |m, *a, **k| count += 1; m.call(*a, **k) }
    yield
    count
  end

  # What `ruby :x` prints.
  def printed(s)
    was = $stdout
    $stdout = StringIO.new
    run(s) { ruby :x }
    $stdout.string.gsub(/\e\[[\d;]*m/, '')
  ensure
    $stdout = was
  end

  # What it is => [path, value, what the cell holds, the printed code, patch]
  SOURCE_TURNS = {
    'a pulse width' => ['saw/width', 0.7, 0.7, /\.pwm\(0\.7, dc: false\)/, ->(v) { v.hz.saw.pwm(0.3, dc: false) }],
    "a warp's DC" => ['pulse/keep_dc', true, 1.0, /\.pulse\(0\.3, dc: true\)/, ->(v) { v.hz.pulse(0.3) }],
    "a warp's pivot" => ['triangle/pivot', 0.4, 0.4, /\.pwm\(0\.2, pivot: 0\.4\)/, ->(v) { v.hz.triangle.pwm(0.2) }],
    'an oscillator level in dB' => ['saw/amplitude', -12.db, (-12.db).to_f, /\.at\(-12(\.0)?\.db\)/, ->(v) { v.hz.saw.at(-6.db) }],
    'an oscillator gain' => ['saw/gain', 0.2, 0.2, /\.gain\(0\.2\)/, ->(v) { v.hz.saw.gain(0.5) }],
    'operator feedback' => ['sine/feedback', 0.3, 0.3, /\.fm_feedback\(0\.3\)/, ->(v) { v.hz.sine.fm_feedback(0.1) }],
    'its loop gain' => ['sine/feedback_gain', 0.4, 0.4, /\.fm_feedback\(0\.2, gain: 0\.4\)/, ->(v) { v.hz.sine.fm_feedback(0.2) }],
    'a sync ratio' => ['saw/sync_ratio', 3.1, 3.1, /\.sync\(nil, ratio: 3\.1\)/, ->(v) { v.hz.saw.sync(ratio: 2) }],
    'an FM index' => ['sine/fm[0]/index', 700, 700.0, /\.fm\(.*, 700\)/, ->(v) { v.hz.sine.fm(v.hz.sine, 200) }],
    'a second FM index, in semitones' => ['sine/fm[1]/index', 2, 2.0, /\.log_fm\(.*, 2(\.0)?\)/, ->(v) { v.hz.sine.fm(v.hz.sine, 200).log_fm(v.hz.sine, 0.5) }],
    'a PM index' => ['sine/phase_mod/sine.amount', 0.6, 0.6, /\.pm\(.*0\.6/, ->(v) { v.hz.sine.pm(v.hz.sine * 0.2) }],
    'noise in an oscillator' => ['saw/noise', 1e-3, 1e-3, /\.noise\(0\.001, seed: 4\)/, ->(v) { v.hz.saw.noise(1e-5, seed: 4) }],
    "an envelope's hardest peak" => ['env/velocity_high', 0.4, 0.4, %r{turn :"x/env/velocity_high", 0\.4}, ->(v) { v.hz.saw * v.env(0.01, 0.1, 0.5, 0.1) }],
    "a filter envelope's depth" => ['lp4/cutoff/filter_env/octaves', 5, 5.0, /filter_env\(.*octaves: 5/, ->(v) { v.hz.saw.lp4(v.filter_env(0.01, 0.2, 0.2, 0.1, octaves: 2) * 200) }],
    "a struck envelope's decay" => ['adsr/decay', 0.3, 0.3, /adsr\(0\.001, 0\.3, /, ->(v) { v.hz.saw * MB::Sound.adsr(0.001, 0.05, 0, 0.01, trigger: v.trigger, velocity: v.trigger, hold: false) }],
    'a transposition' => ['square/transpose', 12, 12.0, %r{turn :"x/square/transpose", 12}, ->(v) { v.hz.transpose(7.03).square }],
    "a glide's overshoot" => ['glide/overshoot', 0.8, 0.8, %r{turn :"x/glide/overshoot", 0\.8}, ->(v) { v.hz.glide(0.1, from: 40).saw }],
    'a start phase' => ['saw/phase', 0.3, 0.3, %r{turn :"x/saw/phase", 0\.3}, ->(v) { v.hz.saw.with_phase(0.1) }],
    "an LFO's rate" => ['lfo/frequency', 11, 11.0, %r{turn :"x/lfo/frequency", 11}, ->(v) { v.hz.saw * 5.hz.lfo }],
    "a drift's rate" => ['lp4/cutoff/drift/rate', 4, 4.0, /drift\(4, range: 0\.3\.\.1/, ->(v) { v.hz.saw.lp4(MB::Sound.drift(9, range: 0.3..1.0, seed: 3) * 1500) }],
    "a drift's lowest value" => ['lp4/cutoff/drift/low', 0.1, 0.1, /drift\(9, range: 0\.1\.\.1/, ->(v) { v.hz.saw.lp4(MB::Sound.drift(9, range: 0.3..1.0, seed: 3) * 1500) }],
    'how a drift joins its points' => ['lp4/cutoff/drift/smooth', :step, 0.0, /drift\(.*smooth: :step/, ->(v) { v.hz.saw.lp4(MB::Sound.drift(9, range: 0.3..1.0, seed: 3) * 1500) }],
    'a harmonic' => ['harmonics/harmonic[1]/amplitude', 0.1, 0.1, /harmonics\(\[1, 0\.1, 0\.2\]/, ->(v) { v.hz.harmonics([1, 0.5, 0.2]) }],
  }.freeze

  SOURCE_TURNS.each do |what, (path, value, held, code, patch)|
    it "#{what}: turned with no compile, heard, printed, saved, loaded, undone" do
      name = :"x/#{path}"
      plain = playing(patch, 22)
      still = samples
      was = cells(plain)[path.to_sym]
      expect(was).not_to be_nil, "#{path} isn't one of #{cells(plain).keys}"

      s = playing(patch, 6)
      expect(replans { run(s) { turn name, value }; play(s, 16) }).to eq(0)
      expect(s.knob_named(name).latest_value).to be_within(1e-12).of(held)
      expect(samples[0...4800]).to eq(still[0...4800])
      expect((samples[4800..] - still[4800..]).abs.max).to be > 1e-4

      expect(code.source.start_with?('turn') ? printed(s) : s.container?(:x).to_ruby).to match(code)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'm5')
      turned = cells(s)
      l = session
      run(l) { MB::Sound::GraphIO.load(text, session: l); bg :x }
      play(l, 4)
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to eq(turned)

      run(s) { undo }
      play(s, 3)
      expect(s.knob_named(name)&.latest_value || was).to eq(was)
    end
  end

  # A builder's method called without its DSL word (a kit's voices call
  # Bass808.voice) printed its settings into the last call it made:
  # `filter(:lowpass, click: 0.1)`, which no filter takes.
  it "prints a setting of a builder's plain method as a line, and a repeat's gain in its list" do
    bass = ->(v) { MB::Sound::Bass808.voice(v, MB::Sound::Bass808.settings(:trap_808)) }
    s = playing(bass, 2)
    run(s) { turn :'x/bass808/click', 0.1 }
    play(s, 2)
    expect(s.container?(:x).to_ruby).not_to match(/filter\(.*click/)
    expect(printed(s)).to include('turn :"x/bass808/click", 0.1')

    s = playing(->(v) { MB::Sound::Drums::Repeats.new(v.trigger, [[0, 1], [0.03, 0.6]]).ping(300, decay: 0.05) }, 2)
    run(s) { turn :'x/new/repeat_tap[1]/gain', 0.2 }
    play(s, 2)
    expect(s.container?(:x).to_ruby).to match(/\[\[0, 1\], \[0\.03, 0\.2\]\]/)
  end

  # A set of what plays, loaded in a Session of its own: [the Session, its
  # code].
  def reload(s)
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'm5')
    l = session
    run(l) { MB::Sound::GraphIO.load(text, session: l); bg :x }
    play(l, 4)
    [l, text]
  end

  # tr909's toms have an envelope from a peak of 0: `:db` was refused, the
  # knob stayed there, and the saved set raised as it loaded; the other order
  # stopped the player.
  it 'scales velocity in dB from a peak of 0, whichever is turned first, and loads the set' do
    env = ->(v) { v.hz.saw * v.env(0.01, 0.1, 0.5, 0.1) }
    turns = [[:'x/env/velocity_low', 0], [:'x/env/velocity_scale', :db]]
    outs = [turns, turns.reverse].map { |list|
      s = playing(env, 2)
      list.each { |name, v| run(s) { turn name, v, smooth: 0 } }
      expect { play(s, 40) }.not_to output.to_stderr
      expect(s.players).to have_key(:x)
      expect(s.knob_named(:'x/env/velocity_scale').inspect).to include(':db')
      l, = reload(s)
      expect(cells(l)).to eq(cells(s))
      expect(l.container?(:x).mismatches).to eq([])
      samples
    }
    expect(outs[0]).to eq(outs[1])
    e = MB::Sound.adsr(0, 0, 1, 0, sensitivity: 0..1, velocity_scale: :db)
    expect(e.velocity_peak(0)).to be_within(1e-9).of(1e-3)
    expect(e.velocity_peak(1)).to eq(1)
  end

  # What a node printed was its own number now, not the definition's, and
  # `antialias` off printed another word, whose paths no knob line named.
  it 'saves the definition update! made beside a later turn, under the same paths' do
    {
      ->(v) { (v.hz.saw * 1.3).softclip(0.4, 0.83) } => ['softclip/threshold', 0.7, 0.2, 'softclip(0.7, 0.83)'],
      ->(v) { v.hz.saw.clip(-0.4, 0.8) } => ['clip/max', 0.5, 0.3, 'clip(-0.4, 0.5)'],
      ->(v) { v.hz.saw.ease(MB::Sound::Curve[-1 => -0.5, 0 => 0.4, 1 => 0.2]) } => ['ease/in_high', 0.5, 0.7, 'ease(Curve[-1 => -0.5, 0 => 0.4, 1 => 0.2], in: -1.0..0.5)'],
      ->(v) { v.hz.saw.ease(:sine, in: -0.9..0.8, out: -1..1) } => ['ease/in_high', 0.3, 0.5, 'ease(:sine, in: -0.9..0.3, out: -1..1)'],
      ->(v) { v.hz.square.integral(leak: 0.013, range: -0.0006..0.0005) * 500 } => ['integral/low', -0.0001, -0.0003, 'range: -0.0001..0.0005'],
      ->(_v) { 3.hz.lfo.at(50..900).within(100.hz..200.hz).tone.saw } => ['within/low', 150, 120, /within\(150(\.0)?\.hz\.\.200(\.0)?\.hz\)/],
      ->(v) { v.hz.saw.lp4(40.hz.square.sample_hold(range: 200..3000, seed: 3)) } => ['lp4/cutoff/sample_hold/low', 300, 400, 'range: 300.0..3000'],
    }.each do |patch, (path, defined, now, code)|
      s = playing(patch, 2)
      name = :"x/#{path}"
      run(s) { turn name, defined; }
      play(s, 2)
      run(s) { update! :x }
      run(s) { turn name, now }
      play(s, 2)
      l, text = reload(s)
      expect(text).to match(code.is_a?(Regexp) ? code : Regexp.new(Regexp.escape(code))), text.lines.last(8).join
      expect(l.container?(:x).mismatches).to eq([])
      expect(l.knob_named(name).latest_value).to be_within(1e-9).of(now)
      run(l) { revert :x }
      play(l, 2)
      expect(l.knob_named(name).latest_value).to be_within(1e-9).of(defined)
    end
  end

  it 'keeps the word of a shaper whose antialiasing turned, so what follows it loads and its printed Ruby runs' do
    { softclip: ->(v) { (v.hz.saw * 1.3).softclip(0.4, 0.83).lp4(900) }, ease: ->(v) { v.hz.saw.ease(:sine, in: -1..1, out: -1..1).lp4(900) } }.each do |word, patch|
      s = playing(patch, 2)
      run(s) { turn :"x/#{word}/antialias", false }
      play(s, 2)
      run(s) { update! :x }
      run(s) { turn :"x/lp4/input/#{word}.level", 0.1 }
      run(s) { wire word == :ease ? :'x/ease/in_high' : :'x/softclip/threshold', 3.hz.lfo, 0.1 }
      play(s, 3)
      l, = reload(s)
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to include("lp4/input/#{word}.level": 0.1, "#{word}/antialias": 1.0)

      text = printed(s)
      expect(text).to match(/#{word}\(.*0\.83\)|in: -1\.\.1, out/) # (the knob's number, not where the cable has it)
      p = session
      run(p) { track(:x, SOURCE_RIFF) { |c| c.synth { |v| v.hz.sine } } }
      expect { run(p) { MB::Sound.module_eval(text) } }.not_to raise_error
      play(p, 2)
      expect(cells(p)).to include("#{word}/antialias": 1.0)
    end
  end

  it "prints a stereo track as the call that gave it, and a bank whose type turned as code that builds" do
    s = playing(->(v) { v.hz.saw.filter_bank([300, 800], type: %i[bandpass highpass], response: %i[matched matched]) }, 2)
    run(s) { turn :'x/filter_bank/band[0]/type', :lowshelf }
    play(s, 2)
    text = s.container?(:x).to_ruby
    expect(text).to include('type: [:lowshelf, :highpass]')
    expect { run(session) { track(:x, SOURCE_RIFF) { |c| c.synth { |v| v.hz.sine } }; MB::Sound.module_eval(text) } }.not_to raise_error
    expect { 110.hz.saw.filter_bank([300], type: :lowshelf, response: :matched) }.to raise_error(ArgumentError, /matched/)

    s = session
    run(s) { track(:x, SOURCE_RIFF) { |c| c.synth { |v| v.hz.saw * v.amp_env }.filter_bank([310, 870], pan: [-0.4, 0.55]) }; bg :x, SOURCE_RIFF }
    play(s, 2)
    expect(s.container?(:x).to_ruby).not_to match(/\[0\]/)
  end

  # The knob said 0.375 while a highpass played 0, and one step on it was 8
  # dB up.
  it "plays the ladder's compensation as its knob says after a mode turn, and prints both" do
    s = playing(->(v) { v.hz.saw.lp4(300, resonance: 0.9) }, 2)
    run(s) { turn :'x/lp4/mode', :hp4 }
    play(s, 12)
    here = samples[-4800..].abs.max
    expect(s.container?(:x).to_ruby).to include('lp4(300, resonance: 0.9, mode: :hp4, compensation: 0.375)')
    run(s) { turn :'x/lp4/compensation', 0.376, smooth: 0 }
    play(s, 12)
    expect(samples[-4800..].abs.max / here).to be_between(0.8, 1.25)
    run(s) { turn :'x/lp4/compensation', 0 }
    play(s, 2)
    expect(s.container?(:x).to_ruby).to include('lp4(300, resonance: 0.9, mode: :hp4)')

    s = playing(->(v) { v.hz.saw.filter(:lp4, cutoff: 300, resonance: 0.9) }, 2)
    run(s) { turn :'x/filter/mode', :hp4 }
    play(s, 2)
    expect(printed(s)).to match(/filter\(:lp4.*turn :"x\/filter\/mode", :hp4/m)
  end

  it "keeps a singing filter's level as its drive goes to 0" do
    s = session
    run(s) {
      long = seq(MB::Sound::A3).n1.loop
      track(:x, long) { |c| c.synth(voices: 2) { |v| v.hz.saw.at(0.1).lp4(800, resonance: 1.0, self_oscillate: true, drive: 2.0) } }
      bg :x, long
    }
    play(s, 60)
    run(s) { turn :'x/lp4/drive', 0, over: 1.n2 }
    play(s, 80)
    levels = samples[-48000..].reshape(20, 2400).abs.max(1)
    expect(levels.max).to be < 1.2 * levels[-1]
    expect(MB::Sound::Filter::FourPole.new(self_oscillate: true, drive: 0.3).drive_floor(0.3)).to eq(0.3)
  end

  # Declaring an input that is only sometimes a setting once took the amounts
  # of a sum there away (digibrass's pitch envelope, an envelope's hold).
  it 'keeps a knob for every number in a sum into an oscillator or an envelope' do
    {
      ->(v) { (v.hz.freq + v.env(0.01, 0.1, 0.2, 0.1) * 20).tone.saw } => %w[tone/frequency/env.amount],
      ->(v) { v.hz.sine.pm(v.hz.sine * 0.2 + 5.hz.lfo * 0.1) } => %w[sine/phase_mod/sine.amount sine/phase_mod/lfo.amount],
      ->(v) { v.hz.pulse(v.env(0.01, 0.1, 0.2, 0.1) * 0.3 + 0.2) } => %w[pulse/width pulse/width/env.amount],
      ->(v) { v.hz.phasor.phase_table(:basic, wrap: 3.hz.lfo * 0.5 + 0.5) } => %w[phase_table/wrap/lfo.amount],
      ->(v) { v.hz.saw * MB::Sound.adsr(0.01, 0.1, 0.5, 0.1, trigger: v.trigger, hold: v.velocity * 0.2 + 0.1) } => %w[adsr/hold adsr/hold/velocity.amount],
    }.each do |patch, names|
      expect(cells(playing(patch, 1)).keys.map(&:to_s)).to include(*names)
    end
  end

  # How notes play an envelope is read as one starts: a turn while a note
  # sounds must not start it again (the coordinator's ask, 2026-12-22).
  describe 'a turn while a note sounds' do
    # One voice, each note struck while the last still rings.
    def ringing(planned, blocks: 60, **turns)
      was = MB::Sound::Plan.enabled
      MB::Sound::Plan.enabled = planned
      clip = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4).n4.legato(1).loop.named(:riff)
      s = session
      run(s) { track(:x, clip) { |c| synth(c, voices: 1) { |v| v.hz.saw * v.env(0.05, 0.2, 0.5, 0.4) } }; bg :x, clip }
      play(s, 10) # (a third of the way into the first note)
      run(s) { turns.each { |n, v| turn :"x/env/#{n}", v } }
      play(s, blocks - 10)
      samples
    ensure
      MB::Sound::Plan.enabled = was
    end

    [[:retrigger, :zero, true], [:retrigger, :add, true], [:velocity_high, 0.3, true], [:velocity_scale, :db, true], [:legato, :touching, true], [:hold_last, true, false]].each do |name, value, heard|
      it "#{name} #{value.inspect} waits for the next note, planned and unplanned" do
        still = ringing(true)
        a, b = [true, false].map { |planned| ringing(planned, name => value) }
        note = 30 * 800
        expect((a[0...note] - still[0...note]).abs.max).to eq(0)
        expect((a - b).abs.max).to be < 1e-3
        expect((a[note..] - still[note..]).abs.max).to heard ? be > 0.01 : eq(0)
      end
    end
  end

  it "one voice's rules turn between notes, and the cut under a synth" do
    patch = ->(c) { MB::Sound.synth(c, voices: 1, highpass: 30) { |v| v.hz.saw * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    clip = MB::Sound.seq([MB::Sound::A2, MB::Sound::E4]).n4.loop.named(:chords)
    out = [{}, { priority: :low }, { highpass: 900 }].map { |turns|
      s = session
      run(s) { track(:x, clip, &patch); bg :x, clip }
      play(s, 10)
      expect(replans { run(s) { turns.each { |n, v| turn :"x/synth/#{n}", v } }; play(s, 60) }).to eq(0)
      samples
    }
    expect((out[1][24_000..] - out[0][24_000..]).abs.max).to be > 0.1
    expect((out[1][0...24_000] - out[0][0...24_000]).abs.max).to eq(0)
    expect((out[2] - out[0]).abs.max).to be > 0.1
  end

  it "a drum's own envelope turns" do
    hits = MB::Sound.grid(kick: 'x...').loop.named(:hits)
    out = [nil, 0.05].map { |decay|
      s = session
      run(s) { track(:x, hits) { |c| tr808(c) }; bg :x, hits }
      play(s, 6)
      run(s) { turn :'x/kick/env/decay', decay } if decay
      play(s, 40)
      samples
    }
    expect((out[1] - out[0]).abs.max).to be > 1e-3
  end

  # An instrument or a kit that is its own synth: [what the track plays,
  # a path in it, a value, what its cell holds].
  WHOLE_TURNS = {
    'a melodic 808' => [->(c) { MB::Sound.bass808(c, :trap_808, settle: 40) }, 'bass808/decay', 0.4, 0.4],
    'a boom' => [->(c) { MB::Sound.boom(c, :impact) }, 'boom/drop', 0.5, 0.5],
    "a kit's accent" => [->(c) { MB::Sound.tr909(c, map: { kick: [57, 64], snare: [60] }) }, 'tr909/accent', 18.db, 18.db.to_f],
    "a library kit's velocity curve" => [MB::Sound::L.kit.tr808, 'tr808/velocity_curve', :midi, 1.0],
  }.freeze

  WHOLE_TURNS.each do |what, (patch, path, value, held)|
    it "#{what}: turned with no compile, heard, saved, loaded, undone" do
      kit = path.start_with?('tr808')
      clip = kit ? MB::Sound.grid(kick: 'x...3...').loop.named(:riff) : SOURCE_RIFF
      start = -> {
        s = session
        patch.is_a?(Proc) ? run(s) { track(:x, clip, &patch) } : run(s) { track(:x, clip, patch) }
        run(s) { bg :x, clip }
        play(s, 6)
        s
      }
      still = start.().then { |s| play(s, 40); samples }
      s = start.()
      name = :"x/#{path}"
      was = cells(s).fetch(path.to_sym)
      expect(replans { run(s) { turn name, value }; play(s, 40) }).to eq(0)
      expect(s.knob_named(name).latest_value).to be_within(1e-9).of(held)
      expect(samples[0...4800]).to eq(still[0...4800])
      expect((samples - still).abs.max).to be > 1e-3
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'm5')
      turned = cells(s)
      l = session
      run(l) { MB::Sound::GraphIO.load(text, session: l); bg :x }
      play(l, 4)
      expect(l.container?(:x).mismatches).to eq([])
      expect(cells(l)).to eq(turned)
      run(s) { undo }
      play(s, 3)
      expect(s.knob_named(name)&.latest_value || was).to be_within(1e-12).of(was)
    end
  end

  it "says why a part a 0 leaves out doesn't turn" do
    s = session
    run(s) { track(:x, SOURCE_RIFF) { |c| bass808(c, :clean_808, cutoff: 0) }; bg :x, SOURCE_RIFF }
    play(s, 2)
    expect { run(s) { turn :'x/bass808/cutoff', 500 } }.to raise_error(ArgumentError, /cutoff: 0 leaves it out/)
    expect { run(s) { turn :'x/bass808/level', 0.5 } }.to raise_error(ArgumentError, /after the voices/)
  end

  # A clip plays its flams early by their spacing, so the grace comes before
  # the step: turned in the drum alone, the hit would leave its step.
  it "gives a flam's spacing a knob only where no clip plays it early" do
    keys = ->(source) {
      s = session
      run(s) { track(:x, source) { |c| tr909(c) }; bg :x, source }
      play(s, 2)
      expect(ObjectSpace.each_object(MB::Sound::Drums::Flams).count { |f| f.ahead? }).to be > 0
      cells(s).keys.map(&:to_s).grep(/spacing/)
    }
    expect(keys.(MB::Sound.grid(snare: 'f...x...').loop.named(:hits))).to eq([])
    flams = MB::Sound::Drums::Flams.new(0.constant, 0.constant, spacing: 0.02)
    expect(flams[:spacing].value).to eq(0.02)
  end
end
