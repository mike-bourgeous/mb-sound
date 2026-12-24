# What a set says of its sends and buses (the cold read of knobs-land-1,
# 2026-12-23): a send belongs to the track it comes from (Session::Name#whose),
# so its lines go with that track, and what an undo took back isn't saved.
RSpec.describe('sends and buses in a saved set', :aggregate_failures) do
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def empty
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2).tap { |s| sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_exec(&block) }

  # Track :k, which sends to :verb, and :o.
  def session
    s = empty
    run(s) do
      bus(:verb) { |x| x * 0.5 }
      bus(:slap) { |x| x * 0.3 }
      track(:k, seq(MB::Sound::C3).n4.loop, send: { verb: -6.db }) { |c| c.tone.sine * c.amp_env }
      track(:o, seq(MB::Sound::C3).n4.loop) { |c| c.tone.sine * c.amp_env }
      bg :k, on: :now
    end
    3.times { s.process_buffer }
    s
  end

  def dump(s, **options) = run(s) { MB::Sound::GraphIO.dump(s.arrangement, **options) }

  def load(text)
    s = empty
    run(s) { MB::Sound::GraphIO.load(text, session: s) }
    s
  end

  HANGS_ON_A_SEND = {
    'mute' => proc { mute :'k>verb' },
    'assign' => proc { assign :'k>verb', cc: 5 },
    'link' => proc { link :bright, 'k>verb' => 0.1..0.8 },
    'wire' => proc { wire :'k>verb', 1.hz.lfo, 0.2 },
    'turn' => proc { turn :'k>verb', 0.2.hz.lfo.at(0.1..0.4) },
  }.freeze

  HANGS_ON_A_SEND.each do |what, line|
    it "has a send's `#{what}` line with its track, and not without it" do
      s = session
      run(s, &line)
      s.process_buffer
      text = dump(s)
      expect(text).to match(/^#{what} .*k>verb/)
      expect(dump(load(text))).to match(/^#{what} .*k>verb/)
      expect { run(s) { puts ruby(:k) } }.to output(/^#{what} .*k>verb/).to_stdout unless what == 'assign' # (as for a track's other knobs)

      run(s) { untrack :k }
      text = dump(s)
      expect(text).not_to match(/k>verb/)
      expect(load(text).arrangement.tracks.keys).to eq([:o])
    end
  end

  it "leaves out a console player's muted send" do
    s = session
    run(s) { bg :wah, 100.hz.sine.at(0.1), on: :now; feed :wah, :verb, -6.db; mute :'wah>verb' }
    s.process_buffer
    text = dump(s)
    expect(text).not_to match(/wah/)
    expect(load(text).arrangement.tracks.keys).to eq(%i[k o])
  end

  it "saves a track, and a bus, whose send follows an LFO, at the level it had" do
    s = session
    run(s) { feed :slap, :verb, 0.5; turn :'slap>verb', 0.2.hz.lfo.at(0.1..0.4); turn :'k>verb', 0.2.hz.lfo.at(0.1..0.4) }
    3.times { s.process_buffer }
    l = load(dump(s))
    expect(l.arrangement.tracks.keys).to eq(%i[k o])
    3.times { l.process_buffer }
    %i[k>verb slap>verb].each { |n| expect([l.knob_named(n).following.nil?, l.knob_named(n).value]).to match([false, be_between(0.1, 0.4)]) }
  end

  it 'opens a set of a test build that kept the lines of a send it left out, and says so' do
    text = dump(session).lines.grep_v(/^playing/).join.sub(/^track\(:k.*?^}$/m, '')
    lines = ['mute :"k>verb"', 'assign :"k>verb", cc: 5', 'link :bright, "k>verb" => 0.1..0.8', 'turn :"k>verb", 0.3']
    s = nil
    expect { s = load("#{text}\n#{lines.join("\n")}\n") }.to output(/(.*left out `(mute|assign|link|turn) .*k>verb.*\n){4}/).to_stdout
    expect(s.arrangement.tracks.keys).to eq([:o])
  end

  # (the old chain played, and the undone one was saved: older than sends as
  # rows, on master-ai too)
  it 'saves a bus as an undo left it' do
    s = session
    body = -> { dump(s).sub(/^graph .*$/, '') } # (its line has the second it was saved)
    text = body.()
    run(s) { bus(:verb, to: :slap) { |x| x * 0.9 } }
    expect(body.()).not_to eq(text)
    run(s) { undo }
    expect(body.()).to eq(text)
    run(s) { redo! }
    expect(dump(s)).to match(/bus\(:verb, to: :slap\)/)
    run(s) { bus(:nu) { |x| x * 0.1 }; undo }
    expect(dump(s)).to match(/^bus :nu, to: :master$/) # (it stays, passing sound on; unbus :nu takes it out)
  end

  # (`>` is only a send where there is that send)
  it "keeps a track and a knob someone gave a name with a >" do
    s = empty
    run(s) do
      knob :'a>b', 3.0, range: 0..10
      track(:'t>u', seq(MB::Sound::C3).n4.loop) { |c| c.tone.sine.lp4(knob(:'a>b') * 100 + 200) * c.amp_env }
      turn :'t>u/lp4/resonance', 0.4
      assign :'t>u/lp4/resonance', cc: 9
      knob :'dark>bright', 0.5, range: 0..1
      link :'dark>bright', 't>u/level' => 0.1..0.8
      bg :'t>u', on: :now
    end
    s.process_buffer
    text = dump(s)
    expect(text).to match(/^track.*:"t>u"/).and match(/^knob :"a>b"/).and match(/^assign/).and match(/^link :"dark>bright"/)
    l = nil
    expect { l = load(text) }.not_to output(/left out/).to_stdout
    expect([l.knob_named(:'a>b').value, l.knob_named(:'t>u/lp4/resonance').value]).to match([3.0, be_within(1e-6).of(0.4)])
  end

  it 'keeps the knob of a send left out that a track kept reads' do
    s = session
    run(s) { track(:r, seq(MB::Sound::C3).n4.loop) { |c| c.tone.sine * knob(:'k>verb') * c.amp_env } }
    s.process_buffer
    text = nil
    expect { text = dump(s, without: :k) }.to output(/k>verb.*track :k, which is left out/).to_stderr
    expect(text).to match(/^knob :"k>verb"/)
    expect(load(text).arrangement.tracks.keys).to eq(%i[o r])
  end

  it "leaves a removed track's send out of a section, and a whole link that one led" do
    s = session
    run(s) { section :a, 4, 'k>verb': 0.3; untrack :k }
    s.process_buffer
    text = dump(s)
    expect(text).to match(/section :a/)
    expect(text).not_to match(/k>verb/)
    expect(load(text).arrangement.tracks.keys).to eq([:o])
    expect { load("#{text}\nlink :\"k>verb\", \"o/level\" => 0.1..0.8\n") }.to output(/left out `link/).to_stdout
  end

  # (a take from before format 44: its `controls.columns` line has the names
  # of then)
  it "turns the number an old name on a keyboard's column was for" do
    s = empty
    run(s) { track(:x, seq(MB::Sound::C3).n4.loop, MB::Sound::L.inst.dnb_reese); bg :x, on: :now; surface 'KRONOS', profile: :kronos, follow: :x }
    3.times { s.process_buffer }
    s.controls.columns('KRONOS', :x, 'FX', [:'x/sample_wrapper/quality', *[nil] * 7])
    a = MB::Sound::Controls::Profile.kronos.control(:slider1).address
    events = (0..20).flat_map { |i| a.messages(i / 20.0).map { |b| MB::Sound::MIDI::Event.parse(b, time: 0.01r + i * 0.005r) } }
    s.midi_in('KRONOS').input = MB::Sound::MIDI::Stream.new(MIDIListSource.new(*events))
    12.times { s.process_buffer }
    k = s.knob_named(:'x/filter/quality')
    expect(k.spec.position(k.latest_value).to_f).to be_within(0.02).of(1.0)
  end
end
