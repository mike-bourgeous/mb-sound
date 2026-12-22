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
end
