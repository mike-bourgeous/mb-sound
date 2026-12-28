# The number of voices turned while a synth plays (Synth::Growth).
RSpec.describe(MB::Sound::Synth::Growth) do
  before { @sessions = [] }
  after do
    @sessions.each(&:close)
    MB::Sound.bpm(120)
    MB::Sound.rewind
  end

  # A Session playing track :x (+patch+, a synth's voice block as text) with
  # +clip+, whose lines #type types.
  def playing(patch, voices: 8, clip: 'seq([C3, E3, G3, B3]).n1.loop', before: '', opts: ', seed: 1', locals: {})
    MB::Sound.rewind
    MB::Sound.seed(5)
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, raise_errors: true, channels: 2, master_gain: 1)
    @sessions << s
    @binding = MB::Sound::Take.console_binding
    locals.each { |k, v| @binding.local_variable_set(k, v) }
    type(s, "track(:x, #{clip}) { |c| #{before}; c.synth(voices: #{voices}#{opts}) { |v, i| #{patch} } }; bg :x, on: :now")
    s
  end

  def type(s, line) = MB::Sound::Session.with_context(session: s) { @binding.eval(line) }

  def synth(s) = MB::Sound::Session::Carry.graph_nodes(s.ui_graphs.fetch(:x).instance_variable_get(:@nodes)).grep(MB::Sound::Synth)[0]

  # The left channel of +blocks+ blocks of +n+, +turns+ ({ block => line, or a
  # Proc given the Session }) before theirs.
  def play(s, blocks, turns = {}, n: 256)
    (0...blocks).flat_map { |i|
      t = turns[i]
      t.respond_to?(:call) ? t.call(s) : (type(s, t) if t)
      s.process_buffer(n).first.to_a
    }
  end

  turn = ->(count) { "turn :\"x/synth/voices\", #{count}" }
  # (the knob moved as a hand or a controller does, with nothing built ahead)
  hand = ->(count) { ->(s) { s.knob_named(:'x/synth/voices').set(count.to_f, frame: s.frame) } }

  # What a voice can hold: regions run together, voices that sleep, an LFO all
  # of them read, controllers they share, a line, tempo lengths, random
  # numbers, a stereo bundle.
  {
    'a filtered saw' => ['v.hz.saw.lp4(v.env(0.01, 0.2, 0.4, 0.2) * 2000 + 300) * v.amp_env(0.01, 0.1, 0.8, 0.3)'],
    'an LFO outside and controllers' => ['v.hz.saw.lp4((v.cutoff(900) + l * 100) * 2 ** v.bend) * v.amp_env', { before: 'l = 3.hz.lfo' }],
    'free saws, panned' => ['(v.hz.saw.free * v.amp_env(0.01, 0.1, 0.4, 0.2)).pan(i.odd? ? -0.5 : 0.5)'],
    'noise and tempo lengths' => ['noise(seed: i).lp4(v.freq) * v.amp_env(0.01, 1.n8, 0.5, 0.2)'],
    'an echo in each voice' => ['(v.hz.triangle * v.amp_env(0.002, 0.05, 0.3, 0.02)).delay(0.09, feedback: 0.4)'],
    'values spread over the voices' => ['v.hz.saw.lp4(per_voice(500.0..3000.0)) * v.amp_env'],
  }.each do |what, (patch, opts)|
    it "goes on sample for sample under a held chord as voices join and leave: #{what}" do
      plain = play(playing(patch, **opts.to_h), 340)
      expect(plain.map(&:abs).max).to be > 0.03
      [[turn, 340], [hand, 340]].each do |by, blocks|
        got = play(s = playing(patch, **opts.to_h), blocks, { 60 => by.(12), 150 => by.(8), 200 => by.(20), 260 => by.(5) })
        expect(got == plain).to be(true), "#{by.equal?(turn) ? 'a line' : 'a hand'}: differs from sample #{got.zip(plain).index { |a, b| a != b }}"
        expect(synth(s).voices).to eq(5)
      end
    end
  end

  it 'starts at once from a line, and a fixed while after a hand rests, built once' do
    s = playing('v.hz.saw * v.amp_env')
    play(s, 20, { 19 => turn.(12) })
    play(s, 2)
    expect(synth(s).voices).to eq(12)
    expect(synth(s)).to receive(:build_batch).once.and_call_original
    play(s, 10, (0...10).to_h { |i| [i, hand.(13 + i)] }) # (a fader on its way: 53 ms)
    counts = Array.new(200) { play(s, 1); synth(s).voices }
    # (REST, LATENCY, and LATENCY_PER_VOICE for ten: 0.78 s)
    expect(counts.index(22)).to be_within(2).of(0.78 * 48000 / 256)
    expect(synth(s)).to have_attributes(voices: 22, wanted_voices: 22)
  end

  it 'has the voices from the first block where the turn is typed with the line that starts the track' do
    GC.start
    GC.disable # (the build the line was tried out on is still there, and gets none)
    s = playing('v.hz.saw * v.amp_env', voices: 4)
    built = []
    allow_any_instance_of(MB::Sound::Synth).to receive(:build_batch).and_wrap_original { |m, n| built << m.receiver.__id__; m.call(n) }
    type(s, 'turn :"x/voices", 9')
    play(s, 2)
    expect(synth(s).voices).to eq(9)
    expect(built).to eq([synth(s).__id__])
  ensure
    GC.enable
  end

  # Which notes sound: each voice plays its note's number.
  def notes(s, blocks, turns = {}) = play(s, blocks, turns).each_slice(256).map { |b| b[200].round }

  chord = 'events([0.0r, 1r, 40, 1.0], [0.01r, 1r, 44, 1.0], [0.02r, 1r, 47, 1.0], [0.03r, 1r, 50, 1.0]).loop'

  it 'stops the oldest notes when there are fewer voices than notes held, and plays the next ones on those there are' do
    s = playing('v.number * v.amp_env(0.001, 0, 1, 0.3).no_velocity', clip: chord)
    got = notes(s, 200, { 100 => turn.(2) })
    expect(got[99]).to eq(181)
    # (a stolen note's 3 ms)
    expect(got[102..].uniq).to eq([97])
    expect(synth(s).allocator.active_count).to eq(2)
  end

  it 'gives sounding voices their spread values on, and new notes those of the new count' do
    clip = 'events([0.0r, 0.4r, 60, 1.0], [0.5r, 0.4r, 60, 1.0]).loop' # (note 2 at 1 s)
    s = playing('per_voice(1.0..10.0) * v.gate', voices: 4, clip: clip, opts: ', spares: 0')
    expect(notes(s, 60, { 30 => turn.(10) }).last(50).uniq).to eq([1])
    expect(synth(s).voice_list.first(10).map(&:built_for)).to eq([10] * 10)
    held = synth(s).voice_list.first(10).map { |v| v.graph.grep(MB::Sound::GraphNode::Constant).map(&:constant) + [v.index] }
    typed = playing('per_voice(1.0..10.0) * v.gate', voices: 10, clip: clip, opts: ', spares: 0')
    play(typed, 1)
    expect(synth(typed).voice_list.map { |v| v.graph.grep(MB::Sound::GraphNode::Constant).map(&:constant) + [v.index] }).to eq(held)
    expect(notes(s, 200).last(20).uniq - (0..10).to_a).to eq([])
  end

  it 'builds voice i as a synth typed with that many has it' do
    patch = 'seeds[i] = next_seed; v.hz.saw * v.amp_env'
    s = playing(patch, voices: 4, locals: { seeds: grown = {} })
    play(s, 10, { 5 => turn.(9) })
    playing(patch, voices: 9, locals: { seeds: typed = {} })
    expect(grown).to eq(typed)
    expect(grown.values.uniq.length).to eq(11)
  end

  it 'gives a new voice the cables of its knobs, and what leaves is let go of' do
    s = playing('v.hz.saw.lp4(600) * v.amp_env', voices: 4)
    play(s, 40, { 10 => 'wire :"x/lp4/cutoff", :velocity, 1.oct' })
    cable = s.knob_named(:'x/lp4/cutoff').cables[0]
    tees = synth(s).voice_list[0].graph.grep(MB::Sound::GraphNode::Tee::Branch).map(&:owner_tee).uniq
    size = -> { [synth(s).voice_list.length, (cable.lanes.length if cable.respond_to?(:lanes)), tees.sum { |t| t.branches.length }, synth(s).inlets.map { |i| i.ports.length }] }
    before = size.()
    4.times do
      play(s, 30, { 0 => turn.(9) })
      expect(size.()[0]).to eq(11)
      expect(size.()[1]).to eq(11) if cable.respond_to?(:lanes)
      play(s, 700, { 0 => turn.(4) })
      expect(size.()).to eq(before)
    end
  end

  # (the choices CI3 to CI5 of the plan, each in one place, turned round)
  it 'waits for the bar if asked' do
    s = playing('v.hz.saw * v.amp_env')
    play(s, 20)
    type(s, 'turn :"x/voices", 12, on: :bar')
    counts = Array.new(400) { play(s, 1); synth(s).voices }
    expect(counts.index(12)).to be_within(3).of(2 * 48000 / 256 - 20)
  end

  it 'lets every held note ring with fewer voices, where .stop_order names none' do
    allow(described_class).to receive(:stop_order).and_return([])
    s = playing('v.number * v.amp_env(0.001, 0, 1, 0.3).no_velocity', clip: chord)
    got = notes(s, 390, { 100 => turn.(2) })
    expect(got[102..370].uniq).to eq([181])
  end

  it 'keeps the voices there are, whatever their spread values, where they are not built anew' do
    stub_const("#{described_class}::SPREAD_ANEW", false)
    s = playing('v.hz.saw.lp4(per_voice(500.0..3000.0)) * v.amp_env', voices: 4)
    play(s, 1)
    old = synth(s).voice_list.first(4)
    play(s, 20, { 5 => turn.(9) })
    expect(synth(s).voice_list.first(4).zip(old).all? { |a, b| a.equal?(b) }).to be(true)
    expect(synth(s).voices).to eq(9)
  end

  # (a review's finds: the carry was planned for the voices there were)
  it 'ends every note where a line typed again waits for its bar as the count turns' do
    patch = 'v.number * v.amp_env(0.001, 0, 1, 0.05).no_velocity'
    line = ->(n) { "track(:x, seq([C3, E3, G3, B3]).n1.loop) { |c| c.synth(voices: #{n}, seed: 1) { |v, i| #{patch} * 1.0 } }; bg :x, on: :bar" }
    # (a number typed anew in the line is what counts, as with any knob)
    [[8, 8, turn.(12), 12], [8, 8, hand.(12), 12], [8, 10, turn.(12), 10], [8, 8, turn.(9), 9], [12, 12, turn.(4), 4]].each do |from, typed, by, to|
      s = playing(patch, voices: from)
      got = notes(s, 900, { 100 => line.(typed), 101 => by })
      expect(got.values_at(99, 370, 700, 899)).to eq([214] * 4), "#{from}, typed #{typed}, to #{to}: #{got.values_at(99, 370, 700, 899)}"
      expect(synth(s).voices).to eq(to)
    end

    # (two lines before the same bar: the last one's count from its first
    # block, not the playing one's, which choked a note)
    s = playing(patch, voices: 4)
    play(s, 200, { 100 => line.(7), 150 => line.(9) })
    was = synth(s)
    counts = Array.new(400) { play(s, 1); [synth(s).equal?(was), synth(s).voices] }
    expect(counts.uniq).to eq([[true, 4], [false, 9]])

    # (voices on their way out as the line is typed)
    s = playing(patch, voices: 12)
    got = notes(s, 900, { 50 => turn.(5), 300 => line.(12) })
    expect(got.values_at(99, 370, 700, 899)).to eq([214] * 4)
  end

  it 'plays on where voices leave while others are built' do
    s = playing('v.hz.saw.lp4(600) * v.amp_env', voices: 12)
    play(s, 40, { 20 => turn.(5) })
    y = synth(s)
    blocks = nil
    allow(y).to receive(:prepare_voices).and_wrap_original { |m, list|
      m.call(list).tap { blocks ||= play(s, 420) } # (2.2 s go by in the build)
    }
    type(s, turn.(14))
    play(s, 200)
    expect(blocks).not_to be_nil
    expect(y.voices).to eq(14)
    expect(synth(s)).to equal(y)
  end

  it 'stops no note on a turn up where the keys brought more voices than the knob says' do
    s = playing('v.number * v.amp_env(0.001, 0, 1, 0.05).no_velocity', voices: 5, opts: ', reserve: 3', clip: 'seq([C3, E3, G3, B3, D4]).n1.loop')
    synth(s).allocator.open_reserve
    before = notes(s, 100).last
    expect(synth(s).voices).to eq(8)
    expect(notes(s, 40, { 0 => 'turn :"x/voices", 12' }).uniq).to eq([before])
    expect(synth(s).voices).to eq(12)
  end

  it 'keeps a protected note, as a stolen one does' do
    s = playing('v.number * v.amp_env(0.001, 0, 1, 0.3).no_velocity', opts: ', protect: :lowest', clip: chord)
    expect(notes(s, 140, { 100 => turn.(2) }).last).to eq(40 + 50)
  end

  it 'plays the old count on where a hand asks for voices that fail, and takes the next count' do
    ['raise("no more")', 'raise(NotImplementedError, "no more")'].each do |bad|
      s = playing("i > 7 ? #{bad} : v.hz.saw * v.amp_env", voices: 4)
      play(s, 5)
      expect { play(s, 200, { 0 => hand.(12) }) }.to output(/:x: no new voices, 4 play on: no more/).to_stderr
      expect(synth(s).voices).to eq(4)
      play(s, 200, { 0 => hand.(5) })
      expect(synth(s).voices).to eq(5)
    end
  end

  it 'builds for a hand on a thread of its own while a Session renders in real time, and joins on its frame' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, buffer_size: 800, sleep: true), realtime: true, channels: 2)
    @sessions << s
    @binding = MB::Sound::Take.console_binding
    type(s, 'track(:x, seq([C3, E3]).n1.loop) { |c| c.synth(voices: 4) { |v, i| v.hz.saw * v.amp_env } }; bg :x, on: :now')
    wait = ->(what, &ok) { (end_at = MB::U.clock_now + 20; sleep 0.02 until ok.() || MB::U.clock_now > end_at); expect(ok.()).to be(true), what }
    wait.('plays') { s.ui_graphs.key?(:x) && synth(s).rendered? }
    y = synth(s)
    builders = []
    allow(y).to receive(:build_voices).and_wrap_original { |m, n| (builders << Thread.current.name; m.call(n)) }
    [9, 6, 12].each do |n|
      s.knob_named(:'x/synth/voices').set(n.to_f, frame: s.frame)
      wait.("#{n} voices") { y.voices == n }
    end
    expect(builders.uniq).to eq(['MB::Sound::Synth voices'])
    wait.('no builder left') { Thread.list.none? { |t| t.name == 'MB::Sound::Synth voices' } }
    expect(synth(s)).to equal(y)
  end

  it 'turns in the warm-up too, voices joining and leaving, with nothing left behind' do
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, channels: 2)
    @sessions << s
    y = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop.synth(voices: 3) { |v| v.hz.saw.lp4(MB::Sound.per_voice(900.0..1500.0)) * v.amp_env(0.002, 0.02, 0.6, 0.01) }
    s.add(y, name: :warm)
    play(s, 3, n: 800)
    turns = MB::Sound::Session::Warming::VOICE_TURNS
    counts = Array.new(turns) { |i|
      y.exercise_voices([5, 3][i % 2]) { s.process_buffer(800) }
      y.voices
    }
    expect(counts).to eq([5, 3] * (turns / 2))
    play(s, 180, n: 800) # (those past the count rest for 2 s)
    expect(y.voice_list.length).to eq(5) # (three and the spares)
  end

  it 'lets go of voices built for a turn that never came' do
    s = playing('v.hz.saw.lp4(600) * v.amp_env', voices: 4)
    play(s, 40, { 10 => 'wire :"x/lp4/cutoff", :velocity, 1.oct' })
    cable = s.knob_named(:'x/lp4/cutoff').cables[0]
    [9, 12, 7].each { |n| synth(s).prepare_setting(:voices, n) } # (built, and no turn to it)
    play(s, 2)
    type(s, turn.(9))
    play(s, 20)
    expect(synth(s).voice_list.length).to eq(11)
    expect(cable.lanes.length).to eq(11) if cable.respond_to?(:lanes)
    expect(synth(s).instance_variable_get(:@built_branches).length).to eq(2)
  end

  it 'lets the voices another count spread its values over go while the count goes on moving' do
    s = playing('v.hz.saw.lp4(per_voice(500.0..3000.0)) * v.amp_env(0.01, 0.1, 0.5, 0.05)', voices: 4, clip: 'seq([C3, E3, G3]).n8.loop')
    most = 0
    24.times do |i|
      play(s, 40, { 0 => i.odd? ? hand.(4 + i % 5) : turn.(4 + i % 5) })
      most = [most, synth(s).voice_list.length].max
    end
    expect(most).to be <= 24
    play(s, 200)
    expect(synth(s).voice_list.none?(&:retired)).to be(true)
  end

  it 'moves the tempo lengths of new voices with the tempo' do
    s = playing('v.hz.saw * v.amp_env(0.01, 1.n4, 0.2, 0.2)', voices: 4)
    play(s, 40, { 10 => turn.(9), 20 => 'bpm 90' })
    lengths = synth(s).voice_list.map { |v| v.graph.grep(MB::Sound::Sequence::TempoNode).map(&:value) }.uniq
    expect(lengths.length).to eq(1)
    expect(lengths[0]).not_to be_empty
  end

  it 'is a knob as any other: undo, redo!, snap and recall, how a saved set writes it' do
    s = playing('v.hz.saw * v.amp_env', voices: 4)
    count = -> { play(s, 80); [synth(s).voices, s.knob_named(:'x/synth/voices').latest_value] }
    type(s, 'turn :"x/voices", 9') # (its short name)
    expect(count.()).to eq([9, 9])
    type(s, 'undo')
    expect(count.()).to eq([4, 4])
    type(s, 'redo!')
    expect(count.()).to eq([9, 9])
    type(s, 'snap :many; turn :"x/voices", 6.7')
    expect(count.()).to eq([7, 7]) # (whole voices)
    type(s, 'recall :many')
    expect(count.()).to eq([9, 9])
    text = MB::Sound::GraphIO::SetWriter.new(s.arrangement, name: 'many').to_s
    expect(text).to match(%r{^knob :"x/synth/voices", \(1\.\.32\)\.at\(9\)})
    type(s, 'turn :"x/voices", 1')
    expect(count.()).to eq([1, 1])
    expect(synth(s)).not_to be_mono
  end

  it 'follows an LFO, whole voices, up to its top' do
    s = playing('v.hz.saw * v.amp_env', voices: 4)
    type(s, 'turn :"x/voices", 1.hz.lfo.at(2..12)')
    play(s, 200)
    expect(Array.new(200) { play(s, 1); synth(s).voices }.minmax).to eq([2, 12])
  end

  it 'says in words where the count is fixed, and plays on when the new voices fail' do
    s = playing('v.hz.saw * v.amp_env', voices: 1)
    expect { type(s, turn.(4)) }.to raise_error(ArgumentError, /has no knob: it plays one note at a time.*type the line again/)
    s = playing('v.synth(voices: 2) { |w| w.hz.saw * w.amp_env }', voices: 2)
    expect { type(s, turn.(4)) }.to raise_error(ArgumentError, /has no knob: .*synth/)

    s = playing('i > 7 ? raise("no more") : v.hz.saw * v.amp_env', voices: 4)
    play(s, 5)
    expect { type(s, turn.(9)) }.to raise_error(/no more/)
    play(s, 60)
    expect(synth(s)).to have_attributes(voices: 4)
    expect(s.knob_named(:'x/synth/voices').latest_value).to eq(4)
  end
end
