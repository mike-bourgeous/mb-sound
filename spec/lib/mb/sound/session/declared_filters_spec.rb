require_relative '../../../../support/setting_states'
require_relative '../../../../support/setting_examples/filters'

# Live knobs M5, the filters, shaping, and mixing family: each setting of its
# examples (spec/support/setting_examples/filters.rb; setting_states_spec
# runs them through every state) turned, then printed, and saved: the code
# printed and the set loaded play what the turned sound did.  A setting whose
# `place:` is wrong makes a set nobody can load.
RSpec.describe('live knobs M5: filters, shaping, and mixing, printed and saved', :aggregate_failures) do
  FILTER_EXAMPLES = SettingStates::EXAMPLES.select { |e| e.patch.source_location[0].end_with?('setting_examples/filters.rb') }.freeze
  FILTER_BLOCKS = 12

  before { @sessions = [] }

  after do
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  end

  # A Session after +make+ ran in it and played, and its samples.
  def played(blocks = FILTER_BLOCKS, &make)
    s = session
    console = $stdout
    $stdout = StringIO.new
    MB::Sound::Session.with_context(session: s) { make.call(s); MB::Sound.bg(:x) }
    blocks.times { s.process_buffer }
    [s, Numo::DFloat.cast(@out.captured[0])]
  ensure
    $stdout = console
  end

  def cells(s) = s.container?(:x).entries.filter_map { |p, e| [p, e.knob.latest_value] if e.knob&.cell }.to_h

  # (a ninth of them in every suite, a quarter in the slow tier: SweepSample)
  SweepSample.rows(FILTER_EXAMPLES, daily: FILTER_EXAMPLES.length / 9, full: FILTER_EXAMPLES.length / 4) do |e, i, tier|
    it "#{e.holder} (#{e.key}, #{i})", **tier, render_budget: { seconds: 600, reason: 'every setting turned, printed, and loaded' } do
      code = SettingStates.code(e)
      make = ->(_) { MB::Sound.track(:x, SettingStates::RIFF.call, &code) }
      s, still = played(1, &make)
      list = s.container?(:x).entries.filter_map { |p, x| [p, x.knob.spec, x.knob.cell.written] if x.knob&.cell && p.to_s.match?(%r{\A#{Regexp.escape(e.key)}[/.]}) }
      expect(list).not_to be_empty
      expect(still.isfinite.all?).to be(true)
      list.each do |path, spec, was|
        to = spec.choices? ? (was == 0 ? 1.0 : 0.0) : MB::M.sigfigs(spec.value(0.6), 6) # (what a call prints)
        s, turned = played { |x| make.(x); x.turn(:"x/#{path}", to, smooth: 0) }
        printed, text = MB::Sound::Session.with_context(session: s) { [s.container?(:x).to_ruby, MB::Sound::GraphIO.dump(s.arrangement, name: 'm5')] }
        held = cells(s)

        _, again = played { MB::Sound.module_eval(printed.sub('track :x do', 'track :x, SettingStates::RIFF.call do').gsub(/^turn .*/) { "#{$&}, smooth: 0" }) }
        expect((again - turned).abs.max).to be < 2e-4, "#{path}: what it prints plays otherwise\n#{printed}"
        l, loaded = played { |x| MB::Sound::GraphIO.load(text, session: x) }
        expect(l.container?(:x).mismatches).to eq([])
        expect(cells(l).keys).to eq(held.keys)
        cells(l).each { |n, v| expect(v).to be_within(1e-9 * v.abs).of(held[n]), "#{path}: #{n} loaded as #{v}, not #{held[n]}" }
        expect((loaded - turned).abs.max).to be < 1e-6, "#{path}: the loaded set plays otherwise"
      end
    end
  end

  # (a loop's program holds a filter's type in its words: they are written
  # again, in C and Ruby alike, and its pitch is worked out for the new type)
  it "turns a filter's type inside a feedback loop as the code that wrote it" do
    patch = ->(type, structure = nil) {
      ->(c) { MB::Sound.synth(c, voices: 1) { |v| v.hz.saw.feedback { |fb, x| x + fb.delay(v.hz.period).filter(type, cutoff: 900, quality: 2, structure: structure) * 0.6 } * v.amp_env(0.01, 0.2, 0.6, 0.1) } }
    }
    [nil].each do |structure|
      _, wrote = played { MB::Sound.track(:x, SettingStates::RIFF.call, &patch.(:bandpass, structure)) }
      _, code = played { MB::Sound.track(:x, SettingStates::RIFF.call, &patch.(:lowpass, structure)) }
      _, turned = played { |s| MB::Sound.track(:x, SettingStates::RIFF.call, &patch.(:lowpass, structure)); s.turn(:'x/filter/filter_type', :bandpass) }
      expect((turned - code).abs.max).to be > 0.01
      expect((turned - wrote).abs.max).to be < 1e-6
    end
  end

  # (a filter makes its cutoff and quality Constants, which a loop reads as
  # their float samples; its gain stays a number)
  it 'rests in a feedback loop at the numbers the code gave, bit for bit' do
    {
      svf: ->(x) { x.filter(:lowpass, cutoff: 1234.567, quality: 0.7071067811865476) },
      peak: ->(x) { x.filter(:peak, cutoff: 1234.567, quality: 0.7, gain: -1.7.db) },
      biquad: ->(x) { x.filter(:lowpass, cutoff: 1234.567, quality: 0.7071, structure: :biquad) },
      lp4: ->(x) { x.lp4(1234.567, resonance: 0.13) },
      softclip: ->(x) { x.softclip(0.031, 0.77) },
    }.each do |what, filter|
      patch = ->(c) {
        MB::Sound.synth(c, voices: 2) { |v|
          (MB::Sound.noise * v.env(0, 0.01, 0, 0.01)).feedback { |fb, x| filter.((fb + x).delay(v.period, smooth: false) * 0.99) } * v.amp_env(0.01, 0.1, 0.5, 0.1)
        }
      }
      cells, plain = [true, false].map { |on|
        MB::Sound::Session::Containers.every_track = on
        played(30) { MB::Sound.track(:x, SettingStates::RIFF.call, &patch) }[1]
      }
      expect(plain.abs.max).to be > 0.005
      expect((cells - plain).abs.max).to eq(0), what.to_s
    ensure
      MB::Sound::Session::Containers.every_track = true
    end
  end
end
