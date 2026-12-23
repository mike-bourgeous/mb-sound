# A four-pole filter made by its type (`filter(:lp4, cutoff: 900)`) saved
# with the cutoff printed over the type, `filter(900.0, cutoff: 900)`: the
# set loaded as another sound without a word, or with a resonance or a
# slope didn't load (found by the review of filter-drive-output-1,
# 2026-12-23).  The printer put a declared parameter where lp4 takes it,
# whatever call made the node (GraphNode::Declared's place_in).
RSpec.describe('filters by type, saved and printed', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    MB::Sound::Session.new(
      master_gain: 1, output: MB::Sound::NullOutput.new(channels: 2, sleep: false), channels: 2, buffer_size: 512, realtime: false, raise_errors: true
    ).tap { |s| sessions << s }
  end

  def within(s, &) = MB::Sound::Session.with_context(session: s, &)
  def run(s, code) = within(s) { MB::Sound.module_eval(code) }

  # (sessions share a playhead: hear one before making the next)
  def heard(s, from: 0, buffers: 40)
    run(s, 'bg :lead')
    out = Numo::SFloat.hstack(Array.new(buffers) { s.process_buffer[0].dup })
    from > 0 ? out[from..].dup : out
  end

  # A session with +filter+ (a call's text) on a track, its inner knobs
  # turned up a quarter (a drive from 0 to 0.3) with +turned+.
  def set_up(filter, turned: false)
    s = session
    run(s, "track(:lead, seq(C3, E3).n8.loop) { |c| c.hz.saw.#{filter} * c.amp_env(0.005, 0.2) }")
    turn_up(s) if turned
    s
  end

  def filter_knobs(s) = s.container?(:lead).knobs.select { |k| k.name.to_s.match?(%r{\A(?!.*amp_env).*/(cutoff|resonance|quality|drive|attack|decay|sustain|release)\z}) }

  def turn_up(s)
    filter_knobs(s).each { |k| within(s) { MB::Sound.turn(k.name, k.latest_value == 0 ? 0.3 : k.latest_value * 1.25, smooth: 0) } }
  end

  def reloaded(s)
    text = io.dump(s.arrangement, name: 'x')
    b = session
    io.load(text, session: b)
    [text, b]
  end

  four_poles = MB::Sound::GraphNode::FilterMethods::FOUR_POLE_TYPES
  one_poles = MB::Sound::Filter::SVF::FIRST_ORDER_TYPES
  svfs = MB::Sound::Filter::SVF::FILTER_TYPES - one_poles
  gain = ->(t) { t.to_s.match?(/shelf|peak/) ? ', gain: 2' : '' }
  # (every type, with each keyword it takes)
  calls = four_poles.flat_map { |t| ['', ', resonance: 0.6', ', quality: 3'].map { |o| "filter(#{t.inspect}, cutoff: 900#{o})" } } +
    svfs.flat_map { |t| ['', ', quality: 3'].map { |o| "filter(#{t.inspect}, cutoff: 900#{o}#{gain.(t)})" } } +
    one_poles.map { |t| "filter(#{t.inspect}, cutoff: 900#{gain.(t)})" } +
    ['filter(:lowpass, cutoff: 900, slope: 24)', 'filter(:lowpass, cutoff: 900, slope: 24, resonance: 0.5)', 'filter(cutoff: 900, slope: 24, quality: 2)',
     'filter(:lowpass, cutoff: 900, slope: 12, resonance: 0.5)', 'filter(:lp4, cutoff: 900.hz)', 'stereo.filter(:lp4, cutoff: 900, resonance: 0.4)', 'filter(900)',
     'filter(900.hz.lowpass(quality: 2))', 'filter(MB::Sound::Filter::FourPole.new(cutoff: 900, resonance: 0.3))',
     'filter(:lp4, cutoff: c.env(0.01, 0.2, 0.1, 0.1).around(500, 2.oct))',
     'lp4(900, quality: 3)', 'lp4(900, resonance: 0.6, drive: 2)', 'diode(900, quality: 3)', 'four_pole(900)', 'lp1(900)', 'hp1(900)']

  calls.each do |call|
    it "saves and loads #{call} as it plays, and turned" do
      s = set_up(call)
      was = heard(s)
      _, b = reloaded(s)
      expect(heard(b)).to eq(was)

      s = set_up(call, turned: true)
      next if filter_knobs(s).empty?
      was = heard(s)
      _, b = reloaded(s)
      expect(heard(b)).to eq(was)
    end
  end

  it 'prints the type first, the cutoff by keyword, and a turn line for a drive it has no keyword for' do
    s = set_up('filter(:lp4, cutoff: 900, quality: 3)')
    expect(reloaded(s)[0]).to include('filter(:lp4, cutoff: 900, quality: 3)')

    turn_up(s)
    text = s.container?(:lead).to_ruby
    expect(text).to match(/filter\(:lp4, cutoff: 1125, resonance: 0\.\d+\)/)
    expect(text).to include('turn :"lead/filter/drive", 0.3')
    expect(text).not_to match(/quality:|drive:/)
  end

  it 'saves an updated cutoff in the code, and an updated drive on its knob line' do
    s = set_up('filter(:lp4, cutoff: 900, quality: 3)')
    run(s, 'bg :lead')
    2.times { s.process_buffer }
    within(s) { MB::Sound.update!(:lead, :'filter/cutoff' => 1200, :'filter/drive' => 2) }
    2.times { s.process_buffer }
    text, b = reloaded(s)
    expect(text).to include('filter(:lp4, cutoff: 1200, quality: 3)').and match(%r{^knob :"lead/filter/drive", .*at\(2\.0\)})
    run(b, 'bg :lead')
    2.times { b.process_buffer }
    expect(b.container?(:lead).knobs.to_h { |k| [k.name.to_s, k.latest_value] }).to include('lead/filter/cutoff' => 1200.0, 'lead/filter/drive' => 2.0)
  end

  # (the code `ruby :lead` prints for a track being designed, and a
  # player: the turns of nodes a call makes inside its own were lost)
  ['filter(:lp4, cutoff: 900, resonance: 0.6)', 'stereo.filter(:diode, cutoff: 900)', 'lp4(900, quality: 3)', 'adsr(0.02, 0.2, 0.3, 0.1)', 'stereo.lp4(900)'].each do |call|
    it "prints #{call} with its turned values as code that plays the same" do
      s = set_up(call, turned: true)
      was = heard(s, from: 10240)
      text = s.container?(:lead).to_ruby
      b = session
      run(b, text.sub('track :lead do |clip|', 'track :lead, seq(C3, E3).n8.loop do |clip|'))
      # (turn lines glide in, and print six digits)
      expect((heard(b, from: 10240) - was).abs.max).to be < 1e-3, text
    end
  end

  it 'says at the console where a filter made by type takes its cutoff' do
    s = session
    expect { run(s, 'track(:lead, seq(C3).n4.loop) { |c| c.hz.saw.filter(:lp4, cutoff: 900).cutoff(500) }') }
      .to raise_error(/filter\(\.\.\., cutoff: 500\)/)
  end

  describe 'a set saved before the fix' do
    def load_set(call)
      s = session
      io.load("graph 37, name: \"s\", kind: :set\n\nbpm 120\nline = seq(C3, E3, key: :c).n8.loop\n" \
              "track(:lead) { |c| c.hz.saw.#{call} * c.amp_env(0.005, 0.2) }\nscene :a, lead: line\n", session: s)
      run(s, 'go :a, at: :now')
      s
    end

    def sound(s) = Numo::SFloat.hstack(Array.new(20) { s.process_buffer[0].dup })

    ['filter(900.0, cutoff: 900)', 'filter(900.0, cutoff: 900, resonance: 0.7)', 'filter(900.0, cutoff: 900, quality: 3, resonance: 0.4)', 'filter(900.0, cutoff: 900, drive: 2.0)'].each do |call|
      it "loads #{call} as a plain lowpass, once saying that its type was lost" do
        s = nil
        expect { s = load_set(call); sound(s) }.to output(/\A[^\n]*:5: warning: [^\n]*lost this filter's type[^\n]*:lp4[^\n]*plain lowpass now[^\n]*\n\z/).to_stderr
        plain = sound(load_set(call.sub('900.0', ':lowpass').sub('quality: 3, ', '').sub(', drive: 2.0', '')))
        again = nil
        expect { again = load_set(call) }.to output.to_stderr
        expect(sound(again)).to eq(plain)
      end
    end

    it 'knows the type where a slope says it, and a resonance beside the quality that said it' do
      { 'filter(900.0, cutoff: 900, slope: 24)' => 'filter(:lowpass, cutoff: 900, slope: 24)', 'lp4(900, quality: 3, resonance: 0.4)' => 'lp4(900, resonance: 0.4)' }.each do |old, meant|
        a = nil
        expect { a = sound(load_set(old)) }.not_to output.to_stderr
        expect(a).to eq(sound(load_set(meant))), old
      end
    end
  end

  # (a take holds the lines as typed, so it never had the fault)
  it 'records and replays a patch with a filter by type' do
    s = session
    take = MB::Sound::Take.new(session: s)
    run_line = ->(code) { within(s) { take.line(code, MB::Sound::Take.console_binding) } }
    run_line.('track(:lead, seq(C3, E3).n8.loop) { |c| c.hz.saw.filter(:lp4, cutoff: 900, resonance: 0.7) * c.amp_env(0.005, 0.2) }')
    run_line.('bg :lead')
    live = Numo::SFloat.hstack(Array.new(60) { s.process_buffer[0].dup })
    text = take.to_ruby
    expect(text).to include('filter(:lp4, cutoff: 900, resonance: 0.7)')

    replay = nil
    allow(MB::Sound::Take::Replay).to receive(:new).and_wrap_original { |m, **o, &b| replay = m.call(**o, &b) }
    MB::Sound.module_eval(text[/^MB::Sound::Take::Replay\.new.*^end/m])
    heard = []
    replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [512], tail: 0) { |b| heard << Numo::SFloat.cast(b[0]).dup }
    out = Numo::SFloat.hstack(heard)
    n = [out.length, live.length].min
    expect(n).to be > 20000
    expect(live.abs.max).to be > 0.05
    expect((out[0...n] - live[0...n]).abs.max).to be < 1e-6
  end
end
