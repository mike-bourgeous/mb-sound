# `undo` takes back everything a track's line said, and `redo!` says it again:
# its options (level:, pan:, lead:, lead_max:, nudge:, fade:, q:, clock:) as
# well as its sound, whatever the track plays and whether it plays or not.
#
# The table types a track's line again with one option changed.
RSpec.describe("undo of a track's line typed again", :aggregate_failures) do
  before do
    @sessions = []
    allow(MB::Sound::UI).to receive(:show).and_return(nil)
  end

  after do
    MB::Sound.live = false
    MB::Sound::Session.instance_variable_set(:@default, nil)
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session(size: 4800, bpm: 120)
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: size)
    s = MB::Sound::Session.new(output: @out, realtime: false, buffer_size: size, master_gain: 1, raise_errors: true, transport: MB::Sound::Sequence::Transport.new(bpm: bpm))
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  # Types each line, playing +bars+ after it.
  def type(s, *lines, bars: 1.25)
    lines.map { |l|
      r = nil
      next if l == 'stop :x' && !s.playing_after_queue?(:x) # (it would warn)
      expect { r = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(l) } }.to output(/.*/).to_stdout
      play(s, bars)
      r
    }.last
  end

  # What fader +k+ holds, or the code of what it follows.
  def at_rest(k, none)
    return none if k.nil?
    k.mode == :follow ? k.follow_source[0].to_ruby : k.latest_value.to_f.round(6)
  end

  def play(s, bars) = (bars * 96_000 / s.buffer_size).round.times { s.process_buffer }

  # What the lines said of :x: its Track's own values, its fader, pan, and
  # routing, and the line `ruby` prints.
  def said(s)
    tr = s.arrangement.tracks[:x]
    text = nil
    expect { MB::Sound::Session.with_context(session: s) { MB::Sound.ruby(:x) } }.to output(satisfy { |t| text = t }).to_stdout
    # (each Session has clips of its own: the one laid by as it prints)
    tr.to_h.except(:build_rev, :clocked).merge(laid_by: tr.laid_by&.inspect, level: s.level(:x), pan: s.pan(:x), routes: s.routes[:x], ruby: text)
  end

  riff = 'seq(A2, R, C3, E3).n8.loop'
  # { what the track plays => its line, less the options }
  sounds = {
    'an instrument' => ->(o) { "track :x, #{riff}, L.inst.acid#{o}" },
    'a block' => ->(o) { "track(:x, #{riff}#{o}) { |c| c.synth { |v| v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1) } * 0.2 }" },
    'a plain sound' => ->(o) { "track :x, 220.hz.saw.lp4(900).at(0.1)#{o}" },
    'a melody on a synth of its own' => ->(o) { "track :x, #{riff}.synth { |v| v.hz.saw * v.amp_env }.at(0.1)#{o}" },
  }
  # { option => [as it was, as typed again] }
  options = {
    'level:' => ['', ', level: -20.db'],
    'pan:' => ['', ', pan: -0.5'],
    'lead:' => ['', ', lead: 1.n4'],
    'nudge:' => ['', ', nudge: 10.ms'],
    'fade:' => ['', ', fade: 2'],
    'q:' => ['', ', q: 2'],
    'clock:' => ['', ', clock: 3/2r'],
    'lead_max:' => [', lead: :attack', ', lead: :attack, lead_max: 1.n32'],
    'level: given before' => [', level: -6.db', ', level: -20.db'],
    'lead: taken away' => [', lead: 1.n8', ', lead: nil'],
    'clock: changed' => [', clock: 3/2r', ', clock: 2/3r'],
    'all of them' => [', level: -6.db, pan: 0.2, lead: 1.n8, nudge: 5.ms, fade: 1, q: 1, clock: 3/2r', ', level: -20.db, pan: -0.5, lead: 1.n4, nudge: 10.ms, fade: 2, q: 2, clock: 2/3r'],
  }
  states = { 'playing' => ['bg :x'], 'not playing' => [] }
  # (a clock: is for clips)
  table = sounds.keys.product(options.keys, states.keys).reject { |sound, option, _| sound == 'a plain sound' && (option.start_with?('clock:') || option == 'all of them') }
  kept = table.select { |sound, option, state| state == 'playing' && (['an instrument', 'a plain sound'].include?(sound) ? !option.include?(' ') : option == 'level:') }
  slow = SlowTier.slow_tier(table - kept, keep: 0)

  (kept + slow).each do |sound, option, state|
    it "brings back #{option} of #{sound}, #{state}" do
      old, new = options[option].map(&sounds[sound])
      s = session
      type(s, old, *states[state])
      was = said(s)
      type(s, new)
      typed = said(s)
      expect(typed.except(:patch, :graph, :clip)).not_to eq(was.except(:patch, :graph, :clip))
      2.times do
        type(s, 'undo')
        expect(said(s)).to eq(was)
        type(s, 'redo!')
        expect(said(s)).to eq(typed)
      end
      # (a turn, a mute, and a cable in between)
      type(s, 'level :x, -3.db', 'mute :x', 'wire :"x/pan", 1.hz.lfo, 0.3')
      type(s, 'undo 3')
      expect(said(s)).to eq(typed)
      type(s, 'undo')
      expect(said(s)).to eq(was)
      expect(s.playing_after_queue?(:x)).to eq(state == 'playing')
      type(s, 'redo!')
      expect(said(s)).to eq(typed)
      # (both before the bar)
      type(s, 'undo', new, 'undo', bars: 0.1)
      play(s, 1.25)
      expect(said(s)).to eq(was)
    end
  end

  # The same line typed again with something else in the place of the sound.
  [['an instrument', 'a plain sound'], ['a plain sound', 'an instrument'], ['a block', 'a melody on a synth of its own'], ['a melody on a synth of its own', 'a block'],
   ['a plain sound', 'a melody on a synth of its own']].product(states.keys).each do |(a, b), state|
    it "brings back #{a} after #{b}, #{state}" do
      s = session
      type(s, sounds[a].(', level: -6.db, lead: 1.n8'), *states[state])
      was = said(s)
      type(s, sounds[b].(', level: -20.db, lead: 1.n4'))
      typed = said(s)
      2.times do
        type(s, 'undo')
        expect(said(s)).to eq(was)
        type(s, 'redo!')
        expect(said(s)).to eq(typed)
      end
      type(s, 'undo')
      expect(s.playing_after_queue?(:x)).to eq(state == 'playing')
      type(s, 'bg :x') if state == 'not playing'
      expect(s.playing_after_queue?(:x)).to be(true)
    end
  end

  it "brings back a plain sound's own numbers at the console" do
    MB::Sound.live = true
    s = session
    line = ->(hz, o = '') { "track :x, 220.hz.saw.lp4(#{hz}).at(0.1)#{o}" }
    cutoff = -> { s.knobs.select { |n, _| n.to_s.include?('cutoff') || n.to_s.include?('lp4') }.transform_values(&:latest_value) }
    type(s, line.(900), 'bg :x')
    was = [said(s), cutoff.()]
    expect(was[1].values).to include(900)
    type(s, line.(700, ', level: -20.db'))
    typed = [said(s), cutoff.()]
    expect(typed[1].values).to include(700)
    type(s, 'undo')
    expect([said(s), cutoff.()]).to eq(was)
    type(s, 'redo!')
    expect([said(s), cutoff.()]).to eq(typed)
  end

  it 'is one undo step, and leaves the step before it alone' do
    s = session
    type(s, sounds['an instrument'].(''), 'bg :x')
    steps = s.undo_steps.length
    type(s, sounds['an instrument'].(', level: -20.db, pan: 0.3, lead: 1.n4'))
    expect(s.undo_steps.length).to eq(steps + 1)
    type(s, 'undo', 'undo')
    expect(s.playing_after_queue?(:x)).to be(false)
  end

  it 'plays the next clip on its beat after undo of a lead:' do
    s = session
    type(s, sounds['an instrument'].(''), 'bg :x', sounds['an instrument'].(', lead: 1.n4'), 'undo', bars: 1.25)
    type(s, 'bg :x, seq(C3).n4.loop', bars: 0)
    expect(s.queued(:x).last.lands.pos % 1).to eq(0)
  end

  it 'brings the level back with the sound, on the bar' do
    renders = [[], [sounds['a block'].(', level: -20.db'), 'undo']].map { |lines|
      s = session(size: 800)
      type(s, sounds['a block'].(''), 'bg :x')
      lines.each { |l| type(s, l) }
      play(s, 6 - s.frame / 96_000.0)
      Numo::DFloat.cast(@out.captured[0])
    }
    bar = 96_000
    expect(renders[1][(2.6 * bar).to_i...3 * bar].abs.max).to be < 0.2 * renders[0][(2.6 * bar).to_i...3 * bar].abs.max
    # (the voices of the graph that comes back stood still meanwhile: -60 dB)
    expect((renders[1][5 * bar...6 * bar] - renders[0][5 * bar...6 * bar]).abs.max).to be < 1e-3 * renders[0].abs.max
  end

  it 'turns the level back at once while the line still waits for its bar' do
    s = session(size: 800)
    type(s, sounds['a block'].(''), 'bg :x')
    type(s, sounds['a block'].(', level: 6.db'), 'undo', bars: 0.02)
    expect(s.level(:x)).to eq(0.db)
    expect(s.fader(:x).latest_value).to eq(1)
    expect(s.queued(:x)).to eq([])
  end

  it 'comes back with its options after clear_set and untrack' do
    s = session
    type(s, sounds['an instrument'].(', level: -6.db, lead: 1.n8, q: 2'))
    was = said(s)
    %w[clear_set untrack(:x)].each do |line|
      type(s, line)
      expect(s.arrangement.tracks).not_to have_key(:x)
      type(s, 'undo')
      expect(said(s)).to eq(was)
    end
  end

  describe 'and what the hands did since' do
    it 'turns the level of a plain sound back at once, whether it plays or stopped' do
      s = session(size: 800)
      type(s, sounds['a plain sound'].(''), 'bg :x', 'track :y, 330.hz.saw.at(0.1)', 'bg :y', bars: 1.25)
      type(s, sounds['a plain sound'].(', level: -20.db'))
      type(s, 'undo', bars: 0.02)
      expect(s.level(:x)).to eq(0.db)
      type(s, 'level :x, -3.db')
      expect(s.level(:x)).to eq(-3.db)
      type(s, 'undo', 'stop :x', sounds['a plain sound'].(', level: -20.db'))
      type(s, 'undo', bars: 0.02)
      expect(s.level(:x)).to eq(0.db)
    end

    it 'keeps a level typed while the undone one waits for its bar, and undoes that too' do
      s = session(size: 800)
      type(s, sounds['a block'].(''), 'bg :x', sounds['a block'].(', level: -20.db'))
      type(s, 'undo', 'level :x, -3.db', bars: 0.1)
      play(s, 1.5)
      expect(s.level(:x)).to eq(-3.db)
      type(s, 'undo')
      expect(s.level(:x)).to eq(0.db)
      type(s, 'redo!')
      expect(s.level(:x)).to eq(-3.db)
    end

    it 'goes back one line each, two undone inside a bar, with their levels and pans' do
      s = session(size: 800)
      type(s, sounds['a block'].(''), 'bg :x', *[-5, -10, -15].map { |l| sounds['a block'].(", level: #{l}.db, pan: #{l / -20.0}") })
      strip = -> { [s.level(:x), s.pan(:x)] }
      type(s, 'undo 2')
      expect(strip.()).to eq([-5.db, 0.25])
      type(s, 'undo')
      type(s, 'redo!', 'redo!', 'redo!', bars: 0.02)
      play(s, 1.25)
      expect(strip.()).to eq([-15.db, 0.75])
      type(s, 'undo', 'undo', 'undo', bars: 0.02)
      play(s, 1.25)
      expect(strip.()).to eq([0.db, 0])
    end

    # (at 120 bpm bars fall on a buffer's edge, at 128 inside one)
    [120, 128].each do |bpm|
      it "goes back to an LFO on the level and pan and on from it, two undone inside a bar (#{bpm} bpm)" do
        s = session(size: 800, bpm: bpm)
        faders = -> { [at_rest(s.fader(:x), 1.0), at_rest(s.pan_fader(:x), 0.0)] }
        type(s, sounds['a block'].(''), 'bg :x')
        type(s, 'level :x, 1.bar.lfo.at(0.2..1); pan :x, 1.bar.lfo.at(-0.5..0.5)')
        moving = faders.()
        type(s, sounds['a block'].(', level: -10.db, pan: 0.3'))
        typed = faders.()
        type(s, 'undo 3')
        expect(faders.()).to eq([1, 0])
        type(s, 'redo!', 'redo!')
        expect(faders.()).to eq(moving)
        type(s, 'redo!', 'undo', 'undo', bars: 0.02)
        type(s, 'redo!')
        play(s, 1.25)
        expect(faders.()).to eq(moving)
        type(s, 'redo!')
        expect(faders.()).to eq(typed)
      end
    end

    it 'takes back a level typed over an undone one, before the bar or long after' do
      s = session(size: 800)
      type(s, sounds['a block'].(''), 'bg :x', sounds['a block'].(', level: -20.db'))
      type(s, 'undo', 'level :x, -3.db', 'level :x, -6.db', 'undo', bars: 0.02)
      expect(s.level(:x)).to eq(-3.db)
      type(s, 'undo', bars: 0.02)
      play(s, 1.25)
      expect(s.level(:x)).to eq(0.db)
      type(s, 'level :x, -20.db', 'level :x, -10.db', 'undo')
      expect(s.level(:x)).to eq(-20.db)
    end

    it 'waits for the bar where the track stops with it' do
      s = session(size: 800)
      type(s, sounds['a plain sound'].(', level: -20.db'), sounds['a plain sound'].(', level: 0.db'), sounds['a plain sound'].(', level: -20.db'), 'bg :x')
      type(s, 'undo 2', bars: 0.02)
      expect(s.level(:x)).to eq(-20.db)
      play(s, 1.25)
      expect(s.level(:x)).to eq(0.db)
      expect(s.playing_after_queue?(:x)).to be(false)
    end
  end

  it 'steps back through solos and mutes, of one track and of all, with a line between' do
    s = session
    flags = -> { [s.level(:x), s.strip_info.values_at(:muted, :soloed).map(&:sort)] }
    type(s, sounds['a block'].(''), 'track :y, 330.hz.saw.at(0.1)', 'bg :x', 'bg :y', bars: 0.3)
    seen = [flags.()]
    lines = ['solo :x', 'unsolo', 'mute :y', 'solo :y', sounds['a block'].(', level: -20.db'), 'unmute', 'unsolo :y']
    lines.each { |l| type(s, l, bars: l.include?('level:') ? 1.1 : 0.3); seen << flags.() }
    expect(seen.uniq.length).to be > 4
    lines.length.downto(1) { |n| type(s, 'undo', bars: 1.1); expect(flags.()).to eq(seen[n - 1]), "undo of #{lines[n - 1]}" }
    (1..lines.length).each { |n| type(s, 'redo!', bars: 1.1); expect(flags.()).to eq(seen[n]), "redo of #{lines[n - 1]}" }
    # (several steps at once, and inside a bar)
    type(s, 'undo 4')
    expect(flags.()).to eq(seen[-5])
    type(s, 'redo! 4', bars: 0.02)
    type(s, 'undo 7')
    expect(flags.()).to eq(seen[0])
  end

  it "keeps a line typed in a fill's bar when the form skips on" do
    s = session
    type(s, sounds['a plain sound'].(''), 'track(:d) { |c| c.synth { |v| v.hz.saw * v.amp_env } * 0.1 }',
         'scene :a, d: seq(A2).n4.loop, x: :on', 'scene :b, d: seq(C3).n4.loop, x: :on', 'scene :f, d: seq(E3).n8.loop, others: :keep', bars: 0)
    type(s, 'flow { a 2, fill: [:f, 1]; b 8 }', bars: 1.3)
    type(s, sounds['a plain sound'].(', lead: 1.n8, level: -6.db'), bars: 0.1)
    typed = said(s)
    type(s, 'skip')
    expect(said(s)).to eq(typed)
  end

  it "keeps the clip of an instrument typed over a plain sound in a fill's bar when the form skips on" do
    s = session
    type(s, sounds['a plain sound'].(''), 'track(:d) { |c| c.synth { |v| v.hz.saw * v.amp_env } * 0.1 }',
         'scene :a, d: seq(A2).n4.loop, x: :on', 'scene :b, d: seq(C3).n4.loop, x: :on', 'scene :f, d: seq(E3).n8.loop, others: :keep', bars: 0)
    type(s, 'flow { a 2, fill: [:f, 1]; b 8 }', bars: 1.3)
    type(s, sounds['an instrument'].(''), bars: 0.1)
    type(s, 'skip', bars: 2)
    expect(s.arrangement.tracks[:x].clip).not_to be_nil
    expect(s.playing_after_queue?(:x)).to be(true)
  end

  it 'gives the clips of one graph typed again the lead they had, over another graph' do
    s = session
    $undo_line_graphs = Array.new(2) { MB::Sound.module_eval(riff).synth { |v| v.hz.saw * v.amp_env }.at(0.1) }
    type(s, 'track :x, $undo_line_graphs[0]', 'track :x, $undo_line_graphs[1]', 'track :x, $undo_line_graphs[0], lead: 1.n4')
    aheads = -> { s.timeline_nodes_in($undo_line_graphs[0]).grep(MB::Sound::MIDI::ClipSource).map(&:ahead) }
    expect(aheads.()).to eq([1/4r])
    type(s, 'undo 2')
    expect(aheads.()).to eq([0])
  ensure
    $undo_line_graphs = nil
  end

  it 'takes out the knobs a plain sound made at the console' do
    MB::Sound.live = true
    s = session
    type(s, sounds['an instrument'].(''), 'bg :x')
    was = s.knobs.keys
    type(s, sounds['a plain sound'].(''))
    typed = s.knobs.keys
    expect(typed).not_to eq(was)
    type(s, 'undo')
    expect(s.knobs.keys).to match_array(was)
    type(s, 'redo!')
    expect(s.knobs.keys).to match_array(typed)
  end

  # What a take's lines say again: live, each undo as it was heard.
  it 'replays in a take as it was heard' do
    s = session(size: 800)
    s.advance_idle = true
    take = MB::Sound::Take.new(session: s)
    lines = [sounds['a block'].(''), 'bg :x', sounds['a block'].(', level: -20.db, lead: 1.n4'), 'undo', sounds['a block'].(', pan: 0.5'), 'redo!', 'undo']
    b = MB::Sound::Take.console_binding
    expect { lines.each { |l| MB::Sound::Session.with_context(session: s) { take.line(l, b) }; play(s, 0.7) } }.to output(/.*/).to_stdout
    play(s, 2)
    live = @out.captured.map(&:dup)
    r = session(size: 800)
    expect {
      take.replay.schedule(r)
      (r.advance_idle = true) && r.process_buffer while r.frame < s.frame
    }.to output(/.*/).to_stdout
    expect(said(r).except(:patch, :graph, :clip)).to eq(said(s).except(:patch, :graph, :clip))
    2.times { |c| expect(@out.captured[c][0...live[c].length]).to eq(live[c]) }
  end

  # (at the console a warm-up holds the first start past the paste's moment)
  it 'replays lines pasted at once with their undo, the first start held by its warm-up' do
    s = session(size: 800)
    s.advance_idle = true
    hold = MB::Sound::Session::Warming::WarmHold.new
    allow(s).to receive(:warm_graph).and_return(hold, nil)
    take = MB::Sound::Take.new(session: s)
    code = [sounds['a block'].(''), 'bg :x', sounds['a block'].(', level: -9.db').sub('E3', 'D3'), 'undo'].join("\n")
    expect { MB::Sound::Session.with_context(session: s) { take.line(code, MB::Sound::Take.console_binding) } }.to output(/.*/).to_stdout
    play(s, 0.2)
    s.send(:release_warm_hold, hold)
    play(s, 2)
    live = @out.captured[0].dup
    expect(live.abs.max).to be > 0.05
    r = session(size: 800)
    expect {
      take.replay.schedule(r)
      (r.advance_idle = true) && r.process_buffer while r.frame < s.frame
    }.to output(/.*/).to_stdout
    expect(@out.captured[0][0...live.length]).to eq(live)
  end

  # Lines typed at any pace, then some of them undone: what is left is what the
  # lines before them make alone.
  ops = [
    ->(r) { sounds.values_at('an instrument', 'a block', 'a melody on a synth of its own').sample(random: r).(options.values.sample(random: r)[1]) },
    ->(r) { sounds['a block'].([", level: #{r.rand(-20..0)}.db", ", pan: 0.#{r.rand(1..9)}", ", lead: 1.n#{2**r.rand(1..4)}", ''].sample(random: r)) },
    ->(r) { ["level :x, #{r.rand(-20..0)}.db", "pan :x, -0.#{r.rand(1..9)}"].sample(random: r) },
    ->(r) { ['level :x, 1.bar.lfo.at(0.2..1)', 'pan :x, 2.bars.lfo.at(-0.5..0.5)', 'level :x, 1.bar.lfo.at(0.5..1), over: 1.n4'].sample(random: r) },
    ->(r) { ['bg :x', 'stop :x', 'mute :x', 'unmute :x', 'go :a', 'go :b'].sample(random: r) },
  ]
  SlowTier.slow_tier((1..24).to_a, keep: 4).each do |seed|
    it "goes back to the lines before, typed at any pace (seed #{seed})" do
      r = Random.new(seed)
      lines = [sounds['a block'].(''), 'scene :a, x: :on, q: 1', 'scene :b, x: { clip: seq(C3).n8.loop, level: -3.db }', 'bg :x'] + Array.new(6) { ops.sample(random: r).(r) }
      plain = ->(s) { said(s).except(:patch, :graph, :clip, :build_rev, :fx, :ruby).merge(level: at_rest(s.fader(:x), 1.0), pan: at_rest(s.pan_fader(:x), 0.0), patch: s.arrangement.tracks[:x].patch?, playing: s.playing_after_queue?(:x), muted: s.muted?(:x)) }
      # (each line's own step, or none: a `bg` of a track that plays; half of
      # them at a tempo whose bars fall inside a buffer)
      bpm = seed.even? ? 128 : 120
      s = session(bpm: bpm)
      seen = lines.map { |l| n = s.undo_steps.length; type(s, l); [plain.(s), s.undo_steps.length > n] }
      steps = seen.each_index.select { |i| seen[i][1] }
      s = session(bpm: bpm)
      lines.each { |l| type(s, l, bars: [0, 0.1, 1.25].sample(random: r)) }
      back = r.rand(1..steps.length - 1)
      again = r.rand(0..back)
      back.times { type(s, 'undo', bars: [0, 0.1, 1.25].sample(random: r)) }
      again.times { type(s, 'redo!', bars: [0, 0.1, 1.25].sample(random: r)) }
      play(s, 2.5)
      left = steps.length - back + again
      want = left == steps.length ? seen.last[0] : seen[steps[left] - 1][0]
      expect(plain.(s)).to eq(want), "#{lines.join("\n")}\n#{back} undone, #{again} redone:\n#{plain.(s).to_a - want.to_a}\nnot #{want.to_a - plain.(s).to_a}"
    end
  end
end
