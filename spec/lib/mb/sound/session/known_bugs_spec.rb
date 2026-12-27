# Faults he'd meet in ordinary playing, from the live-knobs milestones' list of
# known bugs: each plays his lines in an offline Session.
RSpec.describe('ordinary lines that went wrong', :aggregate_failures) do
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

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    s = MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800, master_gain: 1, fade_out: 4, raise_errors: true)
    @sessions << s
    MB::Sound::Session.instance_variable_set(:@default, s)
    s
  end

  # Types +line+ and plays +bars+; returns what it printed.
  def type(s, line, bars = 1.25)
    said = +''
    expect {
      expect { MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(line) } }.to output(satisfy { |t| said << t }).to_stdout
    }.to output(satisfy { |t| said << t }).to_stderr
    (bars * 120).round.times { s.process_buffer }
    said.gsub(/\e\[[0-9;]*m/, '')
  end

  def x = Numo::DFloat.cast(@out.captured[0])
  # The RMS of the last +bars+.
  def rms(bars = 0.25) = Math.sqrt((x[-(bars * 96_000).round..]**2).mean)

  echo = 'track(:x, %s) { |c| (c.synth { |v| v.hz.saw * v.amp_env(0.001, 0.05, 0.3, 0.05) } * 0.2).delay(0.2, feedback: 0.7) }'

  describe 'bg of a one-shot that is over but for its echo' do
    ['bg :x', 'bg :x, $known_riff'].each do |again|
      it "plays it again, over what rings (#{again})" do
        $known_riff = MB::Sound.module_eval('seq(C3, E3).n8')
        s = session
        type(s, format(echo, '$known_riff'), 0)
        type(s, 'bg :x', 1.6)
        tail = rms(0.1)
        expect(type(s, again, 0.6)).not_to include('already')
        expect(rms(0.1)).to be > 4 * tail
        expect(s.spills).to eq(1)
        type(s, 'undo', 0.8)
        expect(s.undo_steps.length).to eq(1)
      ensure
        $known_riff = nil
      end
    end

    it 'still changes nothing while its notes play' do
      s = session
      MB::Sound.live = true
      type(s, format(echo, 'seq(C3, E3).n2'), 0)
      type(s, 'bg :x', 0.4)
      expect(type(s, 'bg :x', 0.1)).to include('already playing')
      expect(s.undo_steps.length).to eq(1)
    end
  end

  it 'plays the line, or the effect, typed since when a track that rings out starts again' do
    { format(echo, 'seq(E4, G4).n8.loop') => [64, 67], 'fx :x, ->(s) { s * 0 }' => [45, 48] }.each do |line, notes|
      s = session
      type(s, format(echo, 'seq(A2, C3).n8.loop'), 0)
      type(s, 'bg :x')
      type(s, 'stop :x, ring: true', 0.9)
      type(s, line, 0.1)
      type(s, 'bg :x', 1.2)
      expect(s.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource).map { |n| n.clip.events.map { |e| e.value.to_i } }).to eq([notes])
      expect(rms).to(line.start_with?('fx') ? be < 0.02 : be > 0.03)
    end
  end

  it 'loads the rest of a set whose playing track cannot be made here' do
    s = session
    type(s, 'track(:x, seq(A2).n4.loop) { |c| c.synth { |v| v.hz.saw.lp4(600) * v.amp_env } * 0.2 }', 0)
    type(s, 'track :y, seq(A2).n4.loop, L.inst.acid', 0)
    type(s, 'bg :x; bg :y', 0.5)
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'z')
    expect(text).to include("playing :x, :y\n")
    MB::Sound.live = true
    s = session
    said = type(s, "MB::Sound::GraphIO.load(#{text.sub('lp4(600)', 'no_such(600)').dump}, session: Session.current)", 0)
    expect(said).to include('no_such', 'playing leaves out :x')
    expect(s.arrangement.tracks.keys).to eq([:y])
    expect(s.arrangement.start_tracks).to eq([:y])
  end

  plain = 'track(:x, seq(A2).n1.loop%s) { |c| c.synth { |v| v.hz.saw * v.amp_env } * 0.2 }'

  [[], ['bg :x']].each do |start|
    it "takes back a send, and trigger: true, with their line (#{start.empty? ? 'not playing' : 'playing'})" do
      s = session
      type(s, 'bus(:verb) { |b| b * 0.5 }', 0)
      type(s, format(plain, ''), 0)
      start.each { |l| type(s, l) }
      # (where the routes print none, nothing was routed yet)
      seen = [{ to: :master, send: {} }]
      [', send: { verb: -6.db }', ', trigger: true', ''].each { |o| type(s, format(plain, o)); seen << s.routes[:x] }
      expect(seen[1]).to eq({ to: :master, send: { verb: -6.db.to_f } })
      expect(seen[2]).to eq({ to: nil, trigger: true })
      2.times do
        [2, 1, 0].each { |i| type(s, 'undo'); expect(s.routes[:x]).to eq(seen[i]), "undo to #{i}: #{s.routes[:x]}" }
        [1, 2, 3].each { |i| type(s, 'redo!'); expect(s.routes[:x]).to eq(seen[i]), "redo to #{i}: #{s.routes[:x]}" }
      end
    end
  end

  it 'refuses a turn to what gets silence, a track or bus nobody else hears' do
    MB::Sound.live = true
    s = session
    type(s, 'track(:k, seq(C2, R).n4.loop) { |c| c.synth { |v| v.hz.sine * v.amp_env } * 0.5 }; bg :k', 0)
    type(s, format(plain, ''), 0)
    type(s, 'bg :x')
    expect(type(s, 'level :x, bus(:k).mono.abs')).to include("can't follow :k", 'the knob stays')
    expect(s.level(:x)).to eq(0.db)
    expect(type(s, 'turn :"x/amp_env/sustain", 1.hz.lfo.at(0.2..0.9)')).not_to include("can't follow")
    # (heard: a track's own code reads it)
    type(s, '$known_tap = bus(:k).mono.abs', 0)
    type(s, 'track(:y, seq(A2).n1.loop) { |c| c.tone.saw * $known_tap }; bg :y')
    expect(type(s, 'level :x, $known_tap')).not_to include("can't follow")
  ensure
    $known_tap = nil
  end

  it "unwires an effect's knob by its short name, as wire takes it" do
    s = session
    type(s, 'track :o, seq(A3, C4).n2.loop, L.inst.house_bass, fx: ->(s) { s.delay(0.2, feedback: 0.3) }', 0)
    type(s, 'bg :o')
    type(s, 'bind :o, delay: :feedback', 1.1)
    type(s, 'wire :"o/feedback", 1.hz.lfo, 0.2', 0.2)
    expect(s.knobs[:"o/fx/feedback"].cables.length).to eq(1)
    type(s, 'unwire :"o/feedback"', 0.2)
    expect(s.knobs[:"o/fx/feedback"].cables).to eq([])
  end

  it 'takes the cables off the fader and pan with untrack, their numbers staying' do
    s = session
    type(s, format(plain, ', level: -3.db'), 0)
    type(s, 'bg :x')
    type(s, 'wire :"x/level", 1.hz.lfo, 0.3; wire :"x/pan", 2.hz.lfo, 0.3', 0.2)
    cables = -> { %i[x/level x/pan].map { |n| s.knobs[n].cables.map(&:name) } }
    type(s, 'untrack :x')
    expect(cables.()).to eq([[], []])
    expect(s.level(:x)).to be_within(0.01).of(-3.db)
    type(s, 'undo')
    expect(cables.()).to eq([[:lfo], [:lfo]])
    expect(s.knobs).to have_key(:"x/level/lfo.amount")
  end

  it "keeps a line and an effect typed in a fill's bar when the form skips on" do
    ['track(:x, seq(A2).n1.loop) { |c| c.synth { |v| v.hz.saw.lp4(4321) * v.amp_env } * 0.2 }', 'fx :x, ->(s) { s.lp4(4321) }'].each do |line|
      s = session
      type(s, format(plain, '') + "; track(:d, seq(A2).n4.loop) { |c| c.synth { |v| v.hz.saw * v.amp_env } * 0.1 }; " \
              'scene :a, x: :on, d: seq(A2).n4.loop; scene :b, x: :on, d: seq(C3).n4.loop; scene :f, d: seq(E3).n8.loop, others: :keep', 0)
      type(s, 'flow { a 2, fill: [:f, 1]; b 8 }', 1.3)
      type(s, line, 0.1)
      type(s, 'skip', 1.5)
      expect(type(s, 'ruby :x', 0)).to include('4321'), line
      expect(s.arrangement.tracks[:d].clip.events.first.value.to_i).to eq(48)
    end
  end

  it "refuses the wet of a delay inside a feedback loop, whose rebuild stopped the track" do
    MB::Sound.live = true
    [true, false].each do |playing|
      s = session
      type(s, 'track :x, seq(A3, C4).n4.loop, L.inst.nylon_pluck', 0)
      type(s, 'bg :x', 0.5) if playing
      expect(type(s, 'bind :x, delay: :wet', 1.5)).to include('inside a feedback loop')
      expect(s.knobs.keys.grep(/wet/)).to eq([])
      expect(s.playing_after_queue?(:x)).to be(playing)
    end
  end

  it 'brings a sound back without a click by undo of a stop, or of untrack' do
    steepest = ->(from, to) { y = x[from...to]; (y[1..] - y[0..-2]).abs.max }
    ['stop :x, fade: 0', 'untrack :x'].each do |stop|
      s = session
      type(s, 'track(:x, seq(A1).n1.loop) { |c| c.tone.saw.lp4(300) * 0.3 }', 0)
      type(s, 'bg :x', 1.6)
      want = steepest.(105_600, 153_600)
      type(s, stop, 1)
      from = x.length
      type(s, 'undo', 1.2)
      expect(steepest.(from, x.length)).to be < 1.3 * want, stop
      expect(rms).to be > 0.05
    end
  end

  # A take of +lines+ ([line, bars], ...) played back, against what was heard.
  def replayed(*lines)
    s = session
    take = MB::Sound::Take.new(session: s)
    b = MB::Sound::Take.console_binding
    s.advance_idle = true
    quiet = ->(&blk) { expect { expect(&blk).to output(/.*/).to_stdout }.to output(satisfy { |t| (@said ||= +'') << t }).to_stderr }
    lines.each do |line, bars|
      # (a refused one is in the take)
      quiet.() { MB::Sound::Session.with_context(session: s) { take.line(line, b) } rescue ArgumentError }
      quiet.() { (bars * 120).round.times { s.process_buffer } }
    end
    live = x.dup
    @said = +''
    r = session
    quiet.() {
      take.replay.schedule(r)
      (r.advance_idle = true) && r.process_buffer while r.frame < s.frame
    }
    [live, x[0...live.length]]
  end

  it 'replays an untrack that takes cables with it, and a turn that was refused' do
    MB::Sound.live = true
    line = format(plain, '')
    [['wire :"x/level", 1.hz.lfo, 0.3', 'untrack :x'], ['level :x, bus(:k).mono.abs']].each do |more|
      live, again = replayed([line, 0], ['bg :x', 1.25], *more.map { |l| [l, 1] }, [format(plain.sub(':x', ':y'), ''), 0], ['bg :y', 1.2])
      expect(@said).not_to include('raised'), more.last
      expect(live[120_000..160_000].abs.max).to be > 0.05
      expect((live - again).abs.max).to eq(0), more.last
    end
  end

  it 'loads a set whose level follows what a track of it reads' do
    s = session
    type(s, 'track(:k, seq(C2, R).n4.loop) { |c| c.synth { |v| v.hz.sine * v.amp_env } * 0.5 }', 0)
    type(s, '$known_tap = bus(:k).mono.abs', 0)
    type(s, 'track(:q, seq(A2).n1.loop) { |c| c.tone.saw * $known_tap }', 0)
    type(s, format(plain, '') + '; bg :k; bg :q; bg :x', 1.2)
    type(s, 'level :x, $known_tap', 0.1)
    text = MB::Sound::GraphIO.dump(s.arrangement, name: 'z')
    expect(text).to include('turn :"x/level", bus(:k)')
    s = session
    type(s, "MB::Sound::GraphIO.load(#{text.dump}, session: Session.current)", 0)
    expect(s.arrangement.start_tracks).to contain_exactly(:k, :q, :x)
    expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'z')).to include('turn :"x/level", bus(:k)')
  ensure
    $known_tap = nil
  end

  it 'strikes each note once where undo, or redo!, comes back into a humanized loop' do
    ons = []
    allow_any_instance_of(MB::Sound::MIDI::ClipSource).to receive(:read).and_wrap_original do |m, *a|
      m.call(*a).each { |e| ons << [m.receiver.__id__, e.note, e.time] if e.respond_to?(:note_on?) && e.note_on? }
    end
    s = session
    human = 'track(:x, seq(A1, A1, C2, A1).n8.loop.humanize) { |c| c.synth { |v| v.hz.saw.lp4(%d) * v.amp_env } * 0.2 }'
    type(s, format(human, 600), 0)
    type(s, 'bg :x')
    type(s, format(human, 900))
    %w[undo redo! undo].each { |word| type(s, word) }
    expect(ons.length).to be > 30
    expect(ons.tally.select { |_, n| n > 1 }).to eq({})
  end

  it 'strikes a held chord again where undo or redo! brings an echo back after it' do
    s = session
    type(s, 'track(:x, seq([C3, E3, G3]).n1.loop) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(300) * v.amp_env(0.05, 0.1, 0.7, 0.2) } * 0.3 }; bg :x', 1)
    type(s, 'fx :x, ->(s) { s.delay(0.2, feedback: 0.6, dry: 1) }', 1.1)
    was = rms(0.1)
    # (all inside one bar, whose chord started before them)
    3.times { ['undo on: :now', 'redo! on: :now'].each { |l| type(s, l, 0.12); expect(rms(0.03)).to be > was * 0.3 } }
  end

  it 'goes on in a held chord where a line is typed after an undo in the middle of it' do
    s = session
    type(s, 'track(:x, seq([C3, E3, G3]).n1.loop) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(300) * v.amp_env } * 0.3 }; bg :x', 1)
    type(s, 'track(:x) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(600) * v.amp_env } * 0.3 }', 1.1)
    type(s, 'undo on: :now', 0.3)
    was = rms(0.1)
    type(s, 'track(:x, on: :now) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(500) * v.amp_env } * 0.3 }', 0.3)
    expect(rms(0.1)).to be > was * 0.5
  end

  it "doesn't strike a pluck in the middle of its note" do
    s = session
    type(s, 'track :x, events([0r, 4r, 57, 0.8], length: 4r, loop: true), L.inst.nylon_pluck', 0)
    type(s, 'bg :x', 0.5)
    type(s, 'track :x, L.inst.house_bass', 1)
    type(s, 'undo', 1)
    expect(rms(0.4)).to be < 0.01
  end

  # (the rest found by undo_fuzz_spec.rb)
  it "takes back a send and a mute while nothing plays, when no bar comes" do
    s = session
    type(s, 'bus(:verb) { |b| b * 0.5 }; bus(:dub) { |b| b * 0.5 }', 0)
    type(s, format(plain, ', send: { verb: -9.db }'), 0)
    type(s, 'bg :x')
    type(s, 'stop :x, fade: 0')
    was = [s.routes[:x], s.bus_sends, s.muted?(:x)]
    ['feed :x, :verb, -3.db', 'feed :dub, :verb, -10.db', 'mute :x'].each do |line|
      type(s, line, 1)
      expect([s.routes[:x], s.bus_sends, s.muted?(:x)]).not_to eq(was), line
      type(s, 'undo', 1)
      expect([s.routes[:x], s.bus_sends, s.muted?(:x)]).to eq(was), line
    end
    # (what starts a sound still waits for its bar)
    type(s, 'undo')
    expect(s.arrangement.clip_playing?(:x)).to be(true)
  end

  it "starts nothing where a track's sound can't play the clip, or a scene's can't" do
    s = session
    type(s, 'track :x, 220.hz.saw.at(0.1)', 0)
    expect { type(s, 'bg :x, seq(A2).n1.loop', 0) }.to raise_error(ArgumentError, /doesn't play any clips/)
    type(s, format(plain.sub(':x', ':y'), ''), 0)
    type(s, 'scene :a, y: :on, x: seq(A2).n1.loop', 0)
    expect { type(s, 'go :a', 0) }.to raise_error(ArgumentError, /doesn't play any clips/)
    type(s, '', 1.2)
    expect(x.abs.max).to eq(0)
    expect(s.undo_steps).to eq([])
  end

  it 'plays a graph typed over an instrument, whose clip it has no use for' do
    s = session
    type(s, 'track :x, seq(A2).n1.loop, L.inst.house_bass', 0)
    type(s, 'track :x, 220.hz.saw.at(0.1)', 0)
    type(s, 'bg :x')
    expect(rms).to be > 0.03
    expect(s.undo_steps.length).to eq(2)
  end

  it 'undoes two scenes launched before one bar, one by one' do
    s = session
    type(s, format(plain, '') + '; scene :a, x: :on; scene :b, x: :off; bg :x', 1.4)
    type(s, 'go :b', 0)
    type(s, 'go :a', 2)
    [false, true].each { |plays|
      type(s, 'undo', 2)
      expect(s.arrangement.clip_playing?(:x)).to be(plays)
    }
    expect(rms).to be > 0.03
  end

  it "keeps a link's knob on the sound that undo brings back to a track still without a clip" do
    s = session
    type(s, 'track :x, 220.hz.saw.at(0.1); track :y, seq(A2).n1.loop, L.inst.house_bass; bg :x', 1.2)
    type(s, 'track :x, L.inst.acid', 1)
    type(s, 'link :"x/cutoff", :"y/cutoff"', 0.1)
    type(s, 'track :x, seq(A2).n1.loop, L.inst.house_bass')
    type(s, 'undo')
    type(s, 'turn :"x/cutoff", 700', 0.2)
    expect(s.knobs[:"y/cutoff"].value).to eq(700)
  end

  it 'plays the graph typed last, over a stopped instrument or a melody before it' do
    graphs = { '331.hz.sine.at(0.2)' => 331, 'seq(E4).n1.loop.tone.sine.at(0.2)' => 329.6 }
    ['track :x, seq(A2).n1.loop, L.inst.house_bass', 'track :x, seq(A2).n1.loop.tone.sine.at(0.2)'].product(graphs.keys, [true, false]).each do |old, graph, played|
      s = session
      type(s, old, 0)
      (type(s, 'bg :x', 0.5); type(s, 'stop :x, fade: 0', 0.7)) if played
      type(s, "track :x, #{graph}", 0.1)
      type(s, 'bg :x', 1.4)
      y = x[-9600..]
      expect(((y[0..-2] * y[1..]) < 0).count_true / 0.4).to be_within(6).of(graphs[graph]), "#{old}, #{graph}, #{played}"
    end
  end

  it 'swaps a clip into the instrument that plays on under a graph typed over it' do
    s = session
    type(s, 'track :x, seq(A2).n1.loop, L.inst.house_bass; bg :x', 0.5)
    type(s, 'track :x, 330.hz.saw.at(0.1)', 0.1)
    type(s, 'bg :x, seq(E3).n1.loop', 1.4)
    expect(s.timeline_nodes_of(:x).grep(MB::Sound::MIDI::ClipSource).map { |n| n.clip.events.first.value.to_i }).to eq([52])
  end

  it "launches a scene whole or not at all where typed, and all but the track that can't in a form" do
    lines = "track :a, seq(A2).n1.loop, L.inst.house_bass; track :b, seq(E2).n1.loop, L.inst.house_bass; "
    ['track :x, L.inst.acid; scene :s, a: :on, x: :on', '$known_riff = seq(A2).n1.loop; track :x, $known_riff, L.inst.acid; scene :s, a: :on, x: $known_riff; track :x, 220.hz.saw.at(0.1)'].each do |set|
      s = session
      type(s, lines + set, 0)
      steps = s.undo_steps.length
      expect { type(s, 'go :s', 0) }.to raise_error(ArgumentError, /has a patch|doesn't play any clips/)
      expect(s.players).to be_empty
      expect(s.undo_steps.length).to eq(steps)
    end
    MB::Sound.live = true
    s = session
    type(s, "#{lines}track :x, 220.hz.saw.at(0.1); scene :i, a: :on; scene :s, b: :on, x: seq(A2).n1.loop; scene :o, a: :on, b: :on", 0)
    expect { type(s, 'flow { i 1; s 2; o 1 }', 1.6) }.to output(/doesn't play any clips/).to_stderr
    expect(%i[a b x].map { |n| s.arrangement.clip_playing?(n) }).to eq([false, true, false])
  ensure
    $known_riff = nil
  end

  it 'leaves a trigger track, or the sends of a plain one, where a line is refused for its bus' do
    [', trigger: true', ', send: { verb: -6.db }'].zip([', to: :nope', ', trigger: true, to: :nope']).each do |was, line|
      s = session
      type(s, 'bus(:verb) { |b| b * 0.5 }', 0)
      type(s, format(plain, was), 0)
      routes = s.routes[:x]
      expect { type(s, format(plain, line), 0) }.to raise_error(ArgumentError)
      expect(s.routes[:x]).to eq(routes)
    end
  end

  it "gives the next instrument the clip a track had before a plain sound, played or not" do
    riff = 'seq(A2, C3).n2.loop'
    [[], ['bg :x'], ['bg :x', 'stop :x, fade: 0']].each do |played|
      s = session
      type(s, "track :x, #{riff}, L.inst.house_bass", 0)
      played.each { |l| type(s, l, 0.7) }
      type(s, 'track :x, 220.hz.saw.at(0.1)', 0.1)
      type(s, 'track :x, 330.hz.saw.at(0.1)', 0.1)
      expect(s.arrangement.tracks[:x].clip).to be_nil
      type(s, 'track :x, L.inst.house_bass', 0.1)
      expect(s.arrangement.tracks[:x].clip&.to_ruby).to include('A2, C3')
      expect(MB::Sound::GraphIO.dump(s.arrangement, name: 'z')).to include('A2, C3').and match(/^track :x, \w+, :house_bass/)
      type(s, 'bg :x', 1.2) unless played == ['bg :x']
      expect(s.arrangement.clip_playing?(:x)).to be(true)
      type(s, 'undo', 0.1) unless played == ['bg :x']
      type(s, 'undo 3', 0.1)
      expect(s.arrangement.tracks[:x].clip&.to_ruby).to include('A2, C3')
    end
  end

  it 'replays a refused scene as refused, and one at its bar without the track that cannot' do
    MB::Sound.live = true
    set = ['track :a, seq(A2).n1.loop, L.inst.house_bass', 'track :x, L.inst.acid', 'scene :s, a: :on, x: :on']
    [['go :s', 0], ['at_bar(1) { go :s }', 0.05]].each do |line, least|
      live, again = replayed(*set.map { |l| [l, 0] }, ["bg :k, 110.hz.sine.at(0.01), on: :now", 0], [line, 2])
      expect(live[120_000..].abs.max).to(least == 0 ? be < 0.02 : be > least)
      expect((live - again).abs.max).to eq(0), line
    end
  end

  it "saves an instrument's clip while a plain sound is in its place, and has it once loaded" do
    ['220.hz.saw.at(0.1)', 'seq(E4).n1.loop.tone.saw.at(0.1)'].each do |graph|
      s = session
      type(s, 'track :x, seq(A2, C3).n2.loop, L.inst.house_bass', 0)
      type(s, "track :x, #{graph}", 0)
      text = MB::Sound::GraphIO.dump(s.arrangement, name: 'z')
      expect(text).to match(/^x\w* = seq\(A2, C3/)
      s = session
      type(s, "MB::Sound::GraphIO.load(#{text.dump}, session: Session.current)", 0)
      again = MB::Sound::GraphIO.dump(s.arrangement, name: 'z')
      expect(again.sub(/saved: "[^"]*"/, '')).to eq(text.sub(/saved: "[^"]*"/, ''))
      type(s, 'track :x, L.inst.house_bass', 0)
      expect(s.arrangement.tracks[:x].clip&.to_ruby).to include('A2, C3'), graph
    end
  end
end
