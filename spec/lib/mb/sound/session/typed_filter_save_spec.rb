# A four-pole filter made by its type (`filter(:lp4, cutoff: 900)`) saved
# with the cutoff printed over the type, `filter(900.0, cutoff: 900)`: the
# set loaded as another sound without a word, or with a resonance or a
# slope didn't load (found by the review of filter-drive-output-1,
# 2026-12-23).  The printer put a declared parameter where lp4 takes it,
# whatever call made the node (GraphNode::Declared's place_in).  Envelopes
# by keyword, acid_env, and one channel of a stereo filter had the same.
RSpec.describe('settings saved and printed where their call takes them', :aggregate_failures) do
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

  # A session with +filter+ (a call's text; a whole voice where it names v)
  # on a track, its inner knobs turned up a quarter (a drive from 0 to 0.3)
  # with +turned+.
  def set_up(filter, turned: false)
    s = session
    voice = filter.match?(/\bv\./) ? "c.synth(voices: 2) { |v| #{filter} }" : "c.hz.saw.#{filter} * c.amp_env(0.005, 0.2)"
    run(s, "track(:lead, seq(C3, E3).n8.loop) { |c| #{voice} }")
    turn_up(s) if turned
    s
  end

  def filter_knobs(s) = s.container?(:lead).knobs.select { |k| k.name.to_s.match?(%r{\A(?!.*amp_env/(attack|decay|sustain)).*/(cutoff|resonance|quality|drive|attack|decay|sustain|release|scan|time|base)\z}) }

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
     'lp4(900, quality: 3)', 'lp4(900, resonance: 0.6, drive: 2)', 'diode(900, quality: 3)', 'four_pole(900)', 'lp1(900)', 'hp1(900)',
     'filter(800, cutoff: 0.5.hz.lfo.at(200..2000))', 'filter(800, cutoff: 500)', 'filter(:lp4, cutoff: 900).filter(:hp4, cutoff: 200)',
     # (other calls that make a node with settings of its own: the console's
     # `ruby` and a set put them where another call takes them)
     'stereo.lp4(900).left', 'stereo.filter(:diode, cutoff: 900)[1]',
     'v.hz.saw.lp4(900) * v.acid_env(decay: 0.3)', 'v.hz.saw.lp4(v.acid_env.around(500, 2.oct)) * v.amp_env',
     'v.hz.saw.lp4(v.accent_sweep(v.acid_env, resonance: 0.7).around(500, 2.oct)) * v.amp_env',
     'v.hz.saw * v.amp_env(release: 0.5)', 'v.hz.saw * v.env(0.01, 0.2, sustain: 0.5, release: 0.4)', 'v.hz.saw * v.env(attack: 0.02, decay: 0.2)',
     'v.hz.saw.lp4(stereo(3.hz.lfo, 5.hz.lfo).around(900, 1.oct)[1]) * v.amp_env', 'v.hz.saw.lp4(900.hz * 2 ** v.keytrack) * v.amp_env',
     'v.hz.glide(0.05).saw * v.amp_env', 'v.hz.wavetable(:basic_norm, scan: 0.4) * v.amp_env', 'stereo(v.hz, v.hz * 2).wavetable(:basic_norm, scan: 0.4) * v.amp_env']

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

  it 'prints the quality its code gives now while a re-run waits to land' do
    s = set_up('lp4(900, quality: 3)')
    heard(s, buffers: 2)
    run(s, 'track(:lead, seq(C3, E3).n8.loop) { |c| c.hz.saw.lp4(900, quality: 5) * c.amp_env(0.005, 0.2) }')
    s.process_buffer
    expect(s.container?(:lead).to_ruby).not_to match(/quality: 3/)
  end

  it "keeps what a rack's last filter was set to, on its knob lines" do
    s = session
    run(s, 'rack(:wob, in: :audio) { |sig| sig.lp4(900) }')
    run(s, 'track(:lead, seq(C3, E3).n8.loop) { |c| (c.hz.saw * c.amp_env(0.005, 0.2)).then(&rack(:wob)) }')
    heard(s, buffers: 2)
    knob = ->(sess, name) { sess.container?(:lead).knobs.find { |k| k.name.to_s.end_with?("/#{name}") } }
    paths = { 'resonance' => 0.3, 'drive' => 0.5, 'cutoff' => 700.0 }
    within(s) { MB::Sound.update!(:lead, **paths.to_h { |n, v| [knob.(s, n).name.to_s.delete_prefix('lead/').to_sym, v] }) }
    2.times { s.process_buffer }
    text = io.dump(s.arrangement, name: 'x')
    b = session
    run(b, 'rack(:wob, in: :audio) { |sig| sig.lp4(900) }')
    io.load(text, session: b)
    heard(b, buffers: 2)
    paths.each { |n, v| expect(knob.(b, n).latest_value).to eq(v), n }
  end

  it "saves an envelope's setting updated to its declared default, where its call has another" do
    s = set_up('v.hz.saw * v.acid_env')
    run(s, 'bg :lead')
    2.times { s.process_buffer }
    within(s) { MB::Sound.update!(:lead, :'acid_env/attack' => 0.01) }
    2.times { s.process_buffer }
    expect(reloaded(s)[0]).to match(/acid_env\(.*attack: 0\.01/)
  end

  # (the code `ruby :lead` prints for a track being designed, and a
  # player: the turns of nodes a call makes inside its own were lost)
  ['filter(:lp4, cutoff: 900, resonance: 0.6)', 'stereo.filter(:diode, cutoff: 900)', 'lp4(900, quality: 3)', 'adsr(0.02, 0.2, 0.3, 0.1)', 'stereo.lp4(900)',
   'stereo.lp4(900).right', 'v.hz.saw.lp4(900) * v.acid_env(decay: 0.3)', 'v.hz.saw * v.amp_env(release: 0.5)', 'v.hz.saw * v.env(0.01, 0.2, sustain: 0.5, release: 0.4)',
   'stereo(v.hz, v.hz * 2).wavetable(:basic_norm, scan: 0.4) * v.amp_env'].each do |call|
    it "prints #{call} with its turned values as code that plays the same" do
      s = set_up(call, turned: true)
      was = heard(s, from: 10240)
      text = s.container?(:lead).to_ruby
      b = session
      run(b, text.sub(/track :lead do \|(\w+)\|/, 'track :lead, seq(C3, E3).n8.loop do |\1|'))
      # (turn lines glide in, and print six digits)
      expect((heard(b, from: 10240) - was).abs.max).to be < 1e-3, text
    end
  end

  it 'says at the console where a filter made by type takes its cutoff' do
    s = session
    expect { run(s, 'track(:lead, seq(C3).n4.loop) { |c| c.hz.saw.filter(:lp4, cutoff: 900).cutoff(500) }') }
      .to raise_error(/filter\(\.\.\., cutoff: 500\)/)
    # (what only lp4 takes, and a filter object's settings, by lp4's words)
    expect { MB::Sound.module_eval { 220.hz.saw.filter(:lp4, cutoff: 900).drive(2) } }.to raise_error(/lp4\(\.\.\., drive: 2\)/)
    expect { MB::Sound.module_eval { 220.hz.saw.filter(MB::Sound::Filter::FourPole.new(cutoff: 900)).cutoff(500) } }.to raise_error(/lp4's argument 1/)
  end

  describe 'a set saved before the fix' do
    def set_text(call, header = '')
      voice = call.match?(/\bv\./) ? "c.synth(voices: 2) { |v| #{call} }" : "c.hz.saw.#{call} * c.amp_env(0.005, 0.2)"
      "graph 37, name: \"s\", kind: :set\n#{header}\nbpm 120\nline = seq(C3, E3, key: :c).n8.loop\ntrack(:lead) { |c| #{voice} }\nscene :a, lead: line\n"
    end

    def sound(call, header = '')
      s = session
      io.load(set_text(call, header), session: s)
      run(s, 'go :a, at: :now')
      Numo::SFloat.hstack(Array.new(20) { s.process_buffer[0].dup })
    end

    plain = 'filter(:lowpass, cutoff: 900'
    {
      'filter(900.0, cutoff: 900)' => "#{plain})", 'filter(900.0, cutoff: 900.hz)' => "#{plain})", 'filter(900.0, cutoff: 900, resonance: 0.7)' => "#{plain}, resonance: 0.7)",
      'filter(900.0, cutoff: 700, quality: 3, resonance: 0.4)' => "#{plain}, resonance: 0.4)", 'filter(900.0, resonance: 0.3)' => "#{plain}, resonance: 0.3)",
    }.each do |call, plays|
      it "loads #{call} as a plain lowpass, saying once that its type was lost" do
        was = sound(plays)
        out = nil
        expect { out = sound(call) }.to output(/\A[^\n]*:5: warning: filter\(900[^\n]*lost this filter's type[^\n]*:lp4[^\n]*plain lowpass at 900[^\n]*\n\z/).to_stderr
        expect(out).to eq(was)
      end
    end

    it 'says it of each filter on a line, and of the values turned on them' do
      expect { sound('filter(900.0, cutoff: 900).filter(200.0, cutoff: 200)') }.to output(/\A[^\n]*lowpass at 900[^\n]*\n[^\n]*lowpass at 200[^\n]*\n\z/).to_stderr
      knob = "knob :\"lead/filter/cutoff\", (20.hz..20000.hz).at(1080.hz), written: 900.0\n"
      expect { sound('filter(900.0, cutoff: 900)', knob) }.to output(%r{without the values turned on it \(of :"lead/filter/cutoff"\)}).to_stderr
    end

    it 'says a drive that filter takes no word for is lost' do
      expect { sound('filter(900.0, cutoff: 900, drive: 2.0)') }.to output(/its drive, 2\.0/).to_stderr
      ['filter(900.0, cutoff: 900, slope: 24, drive: 2.0)', 'filter(:hp4, cutoff: 0.5.hz.lfo.at(420..2220), drive: 0.3)'].each do |call|
        was = sound(call.sub('900.0', ':lowpass').sub(/, drive: [\d.]+/, ''))
        out = nil
        expect { out = sound(call) }.to output(/without the drive it was set to/).to_stderr
        expect(out).to eq(was), call
      end
    end

    it 'loads one channel of a stereo filter as the first, saying the channel was lost' do
      { 'v.hz.saw.stereo.lp4(900)[900] * v.amp_env' => 'v.hz.saw.stereo.lp4(900)[0] * v.amp_env',
        'v.hz.saw.lp4(stereo(3.hz.lfo, 5.hz.lfo).around(900, 1.oct)[900, 1.0.oct]) * v.amp_env' => 'v.hz.saw.lp4(3.hz.lfo.around(900, 1.oct)) * v.amp_env' }.each do |old, plays|
        was = sound(plays)
        out = nil
        expect { out = sound(old) }.to output(/over which channel this was/).to_stderr
        expect(out).to eq(was), old
      end
    end

    it 'says a setting it finds no place for is lost' do
      { 'v.hz.saw.then(720.0) { |sig| sig.lp4(900) } * v.amp_env' => /not 720/,
        'v.hz.saw.then(900.0, resonance: 0.3) { |sig| sig.lp4(900) } * v.amp_env' => /resonance: 0\.3/,
        'v.hz.saw * v.acid_env(0.003, nil, 0.3, 0.02, decay: 0.3)' => /acid_env takes no sustain.*0\.3/ }.each { |old, said| expect { sound(old) }.to output(said).to_stderr }
    end

    it "leaves a drum hit's env as written, whose first argument is its decay" do
      hits = [0.0005, 0.05].map { |a|
        s = session
        text = "graph 37, name: \"s\", kind: :set\n\nbpm 120\ntrack :lead, kit(grid(16, hat: 'x...x...x...x...').loop) { voice(:hat) { |h| h.metal * h.env(0.2, attack: #{a}) } }\n"
        io.load(text, session: s)
        run(s, 'bg :lead')
        Numo::SFloat.hstack(Array.new(20) { s.process_buffer[0].dup })
      }
      expect(hits[0].abs.max).to be > 0.01
      expect((hits[0] - hits[1]).abs.max).to be > 0.01
    end

    # (all of it is still in the text)
    {
      'filter(900.0, cutoff: 900, slope: 24)' => "#{plain}, slope: 24)",
      'lp4(900, quality: 3, resonance: 0.4)' => 'lp4(900, resonance: 0.4)',
      'v.hz.saw * v.amp_env(0.005, 0.2, nil, 0.5, release: 0.4)' => 'v.hz.saw * v.amp_env(release: 0.5)',
      'v.hz.saw * v.acid_env(0.003, nil, 0.0, 0.02, decay: 0.3)' => 'v.hz.saw * v.acid_env(decay: 0.3)',
      'v.hz.saw * v.env(nil, 0.125, -6.db, attack: 10.ms, decay: 1.n8, sustain: -6.db)' => 'v.hz.saw * v.env(10.ms, 1.n8, -6.db)',
      'v.hz.saw(scan: 0.6).wavetable(:basic_norm, scan: 0.4) * v.amp_env' => 'v.hz.wavetable(:basic_norm, scan: 0.6) * v.amp_env',
      'v.hz.saw.then(900.0) { |sig| sig.lp4(900) } * v.amp_env' => 'v.hz.saw.lp4(900) * v.amp_env',
    }.each do |old, meant|
      it "loads #{old} as #{meant}, without a word" do
        was = sound(meant)
        out = nil
        expect { out = sound(old) }.not_to output.to_stderr
        expect(out).to eq(was)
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
