require_relative '../../../../support/setting_states'
require_relative '../../../../support/setting_examples/effects'

# Live knobs M5, the effects family.  Each setting of its examples
# (spec/support/setting_examples/effects.rb; setting_states_spec runs them
# through every state) turned, printed, and saved: the code printed and the set
# loaded hold what was turned.  And each builder's `param` line turns or says
# why it doesn't.
RSpec.describe('live knobs M5: effects, printed and saved', :aggregate_failures) do
  EFFECT_EXAMPLES = SettingStates::EXAMPLES.select { |e| e.patch.source_location[0].end_with?('setting_examples/effects.rb') }
    .reject { |e| e.key == 'convolve' }.freeze # (an impulse made of samples has no Ruby)
  EFFECT_BLOCKS = 14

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
  def played(blocks = EFFECT_BLOCKS, &make)
    s = session
    console = $stdout
    $stdout = StringIO.new
    MB::Sound::Session.with_context(session: s) { make.call(s); MB::Sound.bg(:x) }
    blocks.times { s.process_buffer }
    [s, Numo::DFloat.cast(@out.captured[0])]
  ensure
    $stdout = console
  end

  def track(code) = ->(_ = nil) { MB::Sound.track(:x, SettingStates::RIFF.call, &code) }
  def effect(&patch) = SettingStates.code(SettingStates::Example.new(holder: nil, key: nil, patch: patch, after: true, silent: {}, leaves: {}, fixed_rate: false))
  def cells(s) = s.container?(:x).entries.filter_map { |p, e| [p, e.knob.latest_value] if e.knob&.cell }.to_h
  def saved(s) = MB::Sound::Session.with_context(session: s) { MB::Sound::GraphIO.dump(s.arrangement, name: 'm5') }

  # Expects +sound+, what the code +printed+ after a turn plays, to be what
  # the set +loaded+ plays: one has the number in the code, the other its knob
  # there.  (The code prints six digits.)  A line of its own (`turn ...`) turns
  # as it starts, so its last blocks are compared; a plain delay's time glides
  # to where a knob holds it, for longer than this plays.
  def expect_alike(sound, loaded, printed, share, what)
    return if printed.match?(/\.delay\((?!.*feedback)/)
    from, share = -2400, share * 5 if printed.include?("\nturn ")
    apart = (sound[(from || 0)..] - loaded[(from || 0)..]).abs.max
    expect(apart).to be < share * [loaded.abs.max, 0.05].max, "#{what}: the code printed sounds #{apart} from the set saved\n#{printed}"
  end

  # (a ninth of them in every suite, a seventh in the slow tier: SweepSample)
  SweepSample.rows(EFFECT_EXAMPLES, daily: EFFECT_EXAMPLES.length / 9, full: EFFECT_EXAMPLES.length / 7) do |e, i, tier|
    it "#{e.holder} (#{e.key}, #{i})", **tier, render_budget: { seconds: 600, reason: 'every setting turned, printed, and loaded' } do
      make = track(SettingStates.code(e))
      s, = played(1, &make)
      list = s.container?(:x).entries.filter_map { |p, x| [p, x.knob.spec, x.knob.cell.written] if x.knob&.cell && p.to_s.match?(%r{\A#{Regexp.escape(e.key)}/((tap|edge|split)\[\d\]/)?[^/]+\z}) }
      expect(list).not_to be_empty

      sec = MB::Sound.const_get(e.holder)
      (sec.is_a?(Class) ? [] : sec.preset_params.keys).each do |n|
        expect(s.cell_at(:"x/#{e.key}/#{n}")).to be_a(MB::Sound::GraphNode::Knob), "#{e.key}/#{n} neither turns nor says why"
      rescue ArgumentError => err
        expect(err.message).to match(/doesn't turn as the code wrote it: \S/)
      end

      list.each do |path, spec, was|
        to = spec.choices? ? (was == 0 ? 1.0 : 0.0) : spec.value(0.6)
        s, = played { |x| make.(x); x.turn(:"x/#{path}", to, smooth: 0) }
        printed = MB::Sound::Session.with_context(session: s) { s.container?(:x).to_ruby }
        held = cells(s)

        # (printed with six digits; the numbers are compared, since a time
        # that turned glides where one written starts)
        again, sound = played { MB::Sound.instance_eval(printed.sub('track :x do', 'track :x, SettingStates::RIFF.call do')) }
        expect(cells(again).keys).to eq(held.keys)
        cells(again).each { |n, v| expect(v).to be_within(2e-5 * v.abs).of(held[n]), "#{path}: #{n} is #{v} as printed, not #{held[n]}\n#{printed}" }
        expect(sound.isfinite.all?).to be(true)
        text = saved(s)
        l, loaded = played { |x| MB::Sound::GraphIO.load(text, session: x) }
        expect(l.container?(:x).mismatches).to eq([])
        expect(cells(l).keys).to eq(held.keys)
        cells(l).each { |n, v| expect(v).to be_within(1e-9 * v.abs).of(held[n]), "#{path}: #{n} loaded as #{v}, not #{held[n]}" }
        expect(loaded.isfinite.all?).to be(true)
        expect_alike(sound, loaded, printed, 2e-3, path)
      end

      # All of them turned in one block, in either order: the same sound, and
      # code and a set that play the same.
      ends = list.to_h { |path, spec, was| [path, spec.choices? ? (was == 0 ? 1.0 : 0.0) : spec.value(0.6)] }
      (s, there), (_, back) = [ends, ends.to_a.reverse].map { |t| played { |x| make.(x); t.each { |path, v| x.turn(:"x/#{path}", v, smooth: 0) } } }
      expect((there - back).abs.max).to be < 1e-5, 'turned in the other order it sounds otherwise'
      printed = MB::Sound::Session.with_context(session: s) { s.container?(:x).to_ruby }
      text = saved(s)
      _, sound = played { MB::Sound.instance_eval(printed.sub('track :x do', 'track :x, SettingStates::RIFF.call do')) }
      _, loaded = played { |x| MB::Sound::GraphIO.load(text, session: x) }
      expect_alike(sound, loaded, printed, 5e-3, 'all turned')
    end
  end

  describe 'an echo' do
    it 'plays a musical length as its cell, at rest as written, turned as a length, and at another tempo' do
      [1.n16, 1.n32.triplet, 1.n16.dotted].each do |len|
        code = effect { |x| x.delay(len, feedback: 0.37, dry: 0.7) }
        MB::Sound::Session::Containers.every_track = false
        _, plain = played(30, &track(code))
        MB::Sound::Session::Containers.every_track = true
        _, still = played(30, &track(code))
        expect((plain - still).abs.max).to be <= 1e-6, len.to_s
      end
      code = effect { |x| x.delay(1.n16, feedback: 0.37, dry: 0.7) }
      s, turned = played(40) { |x| track(code).(x); x.turn(:'x/delay/time', 1.n32) }
      expect(s.container?(:x).to_ruby).to include('.delay(1.n32, feedback: 0.37')
      _, wrote = played(40, &track(effect { |x| x.delay(1.n32, feedback: 0.37, dry: 0.7) }))
      expect((turned[-8000..] - wrote[-8000..]).abs.max).to be < 0.05
      l, = played { |x| MB::Sound::GraphIO.load(saved(s), session: x) }
      expect(l.knob_named(:'x/delay/delay').latest_value).to eq(1 / 32.0)
    ensure
      MB::Sound::Session::Containers.every_track = true
    end

    it 'has one set of knobs for both sides of a stereo signal, and prints its call only' do
      s, = played(&track(effect { |x| x.stereo.delay(0.05, feedback: 0.37) }))
      expect(cells(s).keys.grep(/feedback/)).to eq([:'delay/feedback'])
      MB::Sound::Session.with_context(session: s) { s.turn(:'x/delay/time', 0.07); s.process_buffer }
      expect(s.container?(:x).to_ruby).to match(/\.delay\(0\.07, feedback: 0\.37\)\nend\z/)
    end

    it 'names what its insert block built, and nothing the library wired' do
      s, = played(&track(effect { |x| x.lp4(500).delay(0.05, feedback: 0.37) { |d| d.lp4(900) } }))
      expect(cells(s).keys.grep(/cutoff|level/)).to contain_exactly(:'delay/lp4/cutoff', :'delay/lp4/input/delay.level', :'lp4/cutoff', :'lp4/input/synth.level')
    end

    it 'says why a setting it left out does not turn' do
      s, = played(&track(effect { |x| x.delay(0.05, mix: 0.3) }))
      expect { s.turn(:'x/delay/feedback', 0.2) }.to raise_error(ArgumentError, /builds no loop/)
      expect { s.turn(:'x/delay/dry', 0.2) }.to raise_error(ArgumentError, /mix: sets the balance/)
      s, = played(&track(effect { |x| x.stereo.delay(MB::Sound.channels(0.05, 0.07), feedback: 0.3) }))
      expect { s.turn(:'x/delay/delay', 0.2) }.to raise_error(ArgumentError, /each channel has its own/)
    end

    it 'gives numbers back outside a track, so scripts build the graph they did' do
      g = 110.hz.saw.delay(0.05, feedback: 0.37, mix: 0.3)
      expect(g.graph.grep(MB::Sound::GraphNode::BuilderSection::Setting)).to eq([])
      expect(g.builder_section).to be_nil
    end
  end

  it 'rides up and down as fast as it is turned to' do
    { up: [-10, 0.1, 5.0], down: [-40, 0.1, 5.0] }.each do |name, (target, fast, slow)|
      wrote = ->(t) { effect { |x| x.ride(target, range: 20.db, name => t) } }
      _, a = played(20, &track(wrote.(fast)))
      _, b = played(20, &track(wrote.(slow)))
      _, turned = played(20) { |s| track(wrote.(slow)).(s); s.turn(:"x/ride/#{name}", fast, smooth: 0) }
      expect((a - b).abs.max).to be > 0.05, name.to_s
      expect((turned - a).abs.max).to be < 1e-6, name.to_s
    end
  end

  it "glides a rotor to each speed at its ramp, and holds that speed's exact number there" do
    r = MB::Sound::GraphNode::Rotary::RotorSpeed.new(0.8, rise: 59.0, fall: 30.0, sample_rate: 48000)
    r.turn(0.67)
    expect(r.plan_param(800)).to eq(0.67) # (nothing played yet: it starts there)
    r.turn(6.7)
    up = Array.new(8) { r.plan_param(800) }
    moving = up.grep(Numo::NArray).flat_map(&:to_a)
    expect(moving.each_cons(2).map { |x, y| y - x }.max).to be_within(1e-6).of(59.0 / 48000)
    expect(moving.length).to be_within(800).of((6.7 - 0.67) / 59.0 * 48000)
    expect(up.last).to eql(6.7)
    expect([r.plan_param_state[0], r.plan_param_state[1]]).to eq([1, 6.7])
    r.turn(0.0)
    r.turn(6.7)
    expect(r.sample(100).to_a.uniq).to eq([6.7.to_f.then { |x| Numo::SFloat[x][0] }])
  end

  it 'turns a rotary by its words, and says why a number does not' do
    code = ->(w) { effect { |x| x.rotary(speed: w, ramp: 0.05) } }
    _, slow = played(40, &track(code.(:slow)))
    s, turned = played(40) { |x| track(code.(:chorale)).(x); x.turn(:'x/rotary/speed', :fast) }
    expect((turned - slow).abs.max).to be > 0.01
    expect(s.container?(:x).to_ruby).to include('speed: :fast')
    s, = played(&track(code.(0.3)))
    expect { s.turn(:'x/rotary/speed', :fast) }.to raise_error(ArgumentError, /a number between the words: write speed: knob\(:speed, 0\.3\)/)
    s, = played(&track(effect { |x| x.rotary(speed: MB::Sound.knob(:speed, 0.3)) })) # (what it suggests)
    expect { s.turn(:speed, 1) }.not_to raise_error
  end

  it "turns a reverb's shifts from 0 as from a number, and says why a list, a Range, and the cuts don't" do
    code = ->(**o) { effect { |x| x.reverb(room_size: 0.2, decay: 0.4, **o) } }
    _, written = played(20, &track(code.(shift: 7.3, diffusion_shift: 0.7)))
    _, turned = played(20) { |x| track(code.()).(x); x.turn(:'x/reverb/shift', 7.3, smooth: 0); x.turn(:'x/reverb/diffusion_shift', 0.7, smooth: 0) }
    _, without = played(20, &track(code.()))
    expect((written - without).abs.max).to be > 0.01
    expect((turned - written).abs.max).to be < 1e-6
    s, = played(&track(code.(shift: 14..26, diffusion_shift: [2, -2], low_cut: 90)))
    expect { s.turn(:'x/reverb/shift', 3) }.to raise_error(ArgumentError, /its own shift in the code \(a Range\): write one number/)
    expect { s.turn(:'x/reverb/diffusion_shift', 3) }.to raise_error(ArgumentError, /\(an Array\)/)
    %i[low_cut shift_low_cut].each { |n| expect { s.turn(:"x/reverb/#{n}", 50) }.to raise_error(ArgumentError, /highpass: cuts the loops' bass as it plays/) }
    expect { s.turn(:'x/reverb/input_low_cut', 90) }.to raise_error(ArgumentError, /another one is a new reverb/)
    expect { s.turn(:'x/reverb/shift_dc_block', 9) }.to raise_error(ArgumentError, /built into the loops/)
    # (what the message suggests)
    expect { played(&track(effect { |x| x.reverb(room_size: 0.2, shift: [MB::Sound.knob(:up, 3, range: 0..9), -2]) })) }.not_to raise_error
  end

  it 'gives a delay the library wires for itself no knobs' do
    s, = played(&track(effect { |x| x.blend(0.3) { |w| w.limit(ceiling: -3.db) } }))
    expect(cells(s).keys.grep(/delay|sample_wrapper\//)).to eq([])
  end
end
