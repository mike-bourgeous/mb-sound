# A delay with feedback: or mix: is an echo and plays the note it repeats, as
# ping_pong and tape_echo do (the maintainer, 2026-12-26: "Delay was originally
# a pure primitive with no mix or feedback, but now that it's a full effect,
# dry on by default makes sense"); one without is the sound, later; and what
# was saved before plays as it did.
RSpec.describe('#delay, when it plays the dry sound (carols-answers-1)', :aggregate_failures) do
  let(:io) { MB::Sound::GraphIO }
  let(:first) { io::FORMATS.key(:echoes_keep_dry) }
  let(:sessions) { [] }

  after do
    sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800, channels: 2, raise_errors: true).tap { |s| sessions << s }
  end

  def run(s, code) = MB::Sound::Session.with_context(session: s) { MB::Sound.module_eval(code) }

  def heard(s, seconds) = Array.new((seconds * 60).round) { s.process_buffer.map(&:dup) }.transpose.map { |c| Numo::DFloat.hstack(c) }

  # (without the time it was saved at)
  def saved(s) = MB::Sound::Session.with_context(session: s) { io.dump(s.arrangement) }.sub(/saved: "[^"]*", /, "")

  # A session with set +text+ loaded.
  def loaded(text) = session.tap { |s| MB::Sound::Session.with_context(session: s) { io.load(text) } }

  # What `sig.CALL` makes of a saw, 6000 samples of each channel.
  def played(call, stereo: false)
    sig = MB::Sound.module_eval(stereo ? 'stereo(330.hz.saw.at(0.1), 220.hz.saw.at(0.1))' : '330.hz.saw.at(0.1)')
    out = sig.instance_eval(call)
    outs = out.is_a?(MB::Sound::GraphNode::Channels) ? out.outputs : [out]
    Array.new(12) { outs.map { |o| o.sample(500).dup.not_inplace! } }.transpose.map { |c| Numo::SFloat.hstack(c) }
  end

  it 'plays the note and its echoes with feedback: or mix:, by the words and law of ping_pong' do
    {
      'delay(0.02, feedback: 0.5)' => 'delay(0.02, feedback: 0.5, dry: 1)',
      'delay(1.n64, feedback: -6.db)' => 'delay(1.n64, feedback: -6.db, dry: 1, wet: 1)',
      'delay(0.02, feedback: 0.5, wet: 0.3)' => 'delay(0.02, feedback: 0.5, dry: 1, wet: 0.3)',
      'delay(0.02, feedback: 0.4.constant)' => 'delay(0.02, feedback: 0.4.constant, dry: 1)',
      'delay(0.02, feedback: 0)' => 'delay(0.02, feedback: 0, dry: 1)', # (a knob saved at 0 keeps the note)
      'delay(0.02, feedback: 0.5, mix: 0.3)' => 'delay(0.02, feedback: 0.5, dry: 0.7 ** 0.5, wet: 0.3 ** 0.5)',
      'delay(0.02, mix: 0)' => 'itself',
      'delay(0.02, feedback: 0.5) { |d| d.lp1(900) }' => 'delay(0.02, feedback: 0.5, dry: 1) { |d| d.lp1(900) }',
      'delay(0.02, feedback: 0.5) { |d| d.wet { |w| w.lp1(900) } }' => 'delay(0.02, feedback: 0.5, dry: 1) { |d| d.wet { |w| w.lp1(900) } }',
      'feedback_delay(0.02, feedback: 0.5) { |d| d.lp1(900) }' => 'feedback_delay(0.02, feedback: 0.5, dry: 1) { |d| d.lp1(900) }',
    }.each { |call, said| expect(played(call)).to eq(played(said)), call }
    wide = 'delay(MB::Sound.channels(0.02, 0.03), feedback: MB::Sound.channels(0.5, 0.2))'
    expect(played(wide, stereo: true)).to eq(played(wide.sub(/\)\z/, ', dry: 1)'), stereo: true))

    # (the first note comes at once, as loud as ping_pong's)
    note, echo, pong = ['itself', 'delay(0.02, feedback: 0.5)', 'ping_pong(0.02, feedback: 0.5)'].map { |c| played(c)[0][0...900] }
    expect(echo).to eq(note)
    expect(pong).to eq(note)
  end

  it 'is the sound alone, later, without them' do
    dry = played('itself')[0]
    ['delay(100.samples)', 'delay(100.samples, wet: 1)', 'delay(100.samples, feedback: nil)', 'delay(100.samples, feedback: false)', 'delay(100.samples, feedback: 0, dry: 0)'].each do |call|
      x = played(call)[0]
      expect(x[0...100].abs.max).to eq(0), call
      expect(x[100..]).to eq(dry[0...-100]), call
    end
    expect(played('delay(100.samples, wet: 0.5)')[0][0...100].abs.max).to eq(0)
    expect(played('delay(0.02, feedback: 0.5, dry: 0)')[0][0...900].abs.max).to eq(0)
  end

  it 'saves what its knobs were turned to' do
    s = session
    run(s, 'track(:a, seq(A3).n4.loop) { |c| c.tone.saw.at(0.1).delay(0.05, feedback: 0.4) }; track(:b, seq(A3).n4.loop) { |c| c.tone.saw.at(0.1).delay(0.05) }; bg :a; bg :b')
    heard(s, 0.1)
    expect(s.knobs[:'a/delay/dry'].latest_value).to eq(1)
    run(s, 'turn :"a/delay/dry", 0; turn :"b/delay/wet", 0.5')
    heard(s, 0.2)
    [false, true].each do |defined|
      run(s, 'update! :a; update! :b') if defined
      again = loaded(saved(s))
      run(again, 'bg :a; bg :b')
      heard(again, 0.1)
      expect(%w[a/delay/dry b/delay/wet b/delay/dry].map { |k| again.knobs[k.to_sym].latest_value }).to eq([0, 0.5, 0]), saved(s)
    end
  end

  describe 'what was saved before' do
    it 'loads graphs as they played, and saves them so' do
      load = ->(version, call) { io.load("graph #{version}, name: \"s\"\n\n330.hz.saw.at(0.1).#{call}\n") }
      ['delay(0.02, feedback: 0.5)', 'delay(0.02, feedback: 0.5, wet: 0.3)', 'delay(0.02, feedback: 0.5) { |d| d.lp1(900) }', 'feedback_delay(0.02, feedback: 0.5) { |d| d.lp1(900) }'].each do |call|
        want = played(call.sub(')', ', dry: 0)'))
        old = load.(first - 1, call)
        text = io.dump(old)
        expect(text).to match(/^graph #{io::FORMAT},.*dry: 0/m)
        expect([old.multi_sample(500, 12)]).to eq(want), call
        expect([io.load(text).multi_sample(500, 12)]).to eq(want), text
        now = load.(first, call)
        expect(io.dump(now)).not_to include('dry')
        expect([now.multi_sample(500, 12)]).to eq(played(call))
      end
      ['delay(0.02)', 'delay(0.02, mix: 0.5)', 'delay(0.02, feedback: 0.5, mix: 0.5)', 'delay(0.02, feedback: 0.5, dry: 0.2)'].each do |call|
        old = load.(first - 1, call)
        expect(io.dump(old)).to include(".#{call}")
        expect([old.multi_sample(500, 12)]).to eq(played(call)), call
      end
    end

    it 'loads library files as they played, and copies them so' do
      lib = MB::Sound::Library
      up = ->(text) { lib::FileLoader.upgrade("library 9\n#{text}\n", 9).lines.drop(1).join.chomp }
      {
        's.delay(3.n16, feedback: 0.4)' => 's.delay(3.n16, feedback: 0.4, dry: 0)',
        's.delay 3.n16, feedback: 0.4' => 's.delay 3.n16, feedback: 0.4, dry: 0',
        's.delay(3.n16, feedback: 0.4, wet: 0.3,) { |d| d.lp1(900) }' => 's.delay(3.n16, feedback: 0.4, wet: 0.3, dry: 0,) { |d| d.lp1(900) }',
        's.delay(3.n16, feedback: 0.4, dry: nil)' => 's.delay(3.n16, feedback: 0.4, dry: 0)',
        's.delay(3.n16, feedback: 0.4, mix: nil)' => 's.delay(3.n16, feedback: 0.4, mix: nil, dry: 0)',
        's.feedback_delay(3.n16, feedback: 0.4) { |d| d }' => 's.feedback_delay(3.n16, feedback: 0.4, dry: 0) { |d| d }',
      }.each { |was, now| expect(up.("chain(:x) { |s| #{was} }")).to eq("chain(:x) { |s| #{now} }") }
      ['s.delay(3.n16)', 's.delay(3.n16, feedback: false)', 's.delay(3.n16, feedback: nil)', 's.delay(0.1, feedback: 0.4, mix: 0.2)', 's.ping_pong(0.1, feedback: 0.4)', 's.delay(0.1, feedback: 0.4, dry: 1)'].each do |same|
        expect(up.("chain(:x) { |s| #{same} }")).to eq("chain(:x) { |s| #{same} }")
      end

      Dir.mktmpdir do |d|
        s = session
        old, new = [9, lib::FORMAT].map { |v|
          path = File.join(d, "v#{v}.rb").tap { |f| File.write(f, "library #{v}\nchain(:x#{v}) { |s| s.delay(0.02, feedback: 0.5) }\n") }
          entry = lib::FileLoader.load(path, shelf: lib::Shelf.new(name: :user))[0]
          MB::Sound::Session.with_context(session: s) { entry.(MB::Sound.module_eval('330.hz.saw.at(0.1)')) }.multi_sample(500, 12)
        }
        expect(old).to eq(played('delay(0.02, feedback: 0.5, dry: 0)')[0])
        expect(new).to eq(played('delay(0.02, feedback: 0.5)')[0])
      end
    end

    it 'loads a set as it played: its tracks, effects, buses, and master' do
      text = ->(version, dry) {
        <<~RUBY
          graph #{version}, name: "s", kind: :set

          bus :echo do |sig|
            sig.delay(0.03, feedback: 0.3#{dry})
          end
          master do |mix|
            mix.delay(0.01, feedback: 0.2#{dry})
          end
          track :a, seq(A3).n4.loop, fx: ->(s) { s.delay(0.02, feedback: 0.5#{dry}) }, send: { echo: 0.5 } do |c|
            c.tone.saw.at(0.1).delay(0.05, feedback: 0.4#{dry})
          end
        RUBY
      }
      play = ->(s) { run(s, 'bg :a'); heard(s, 0.5) }
      want = play.(loaded(text.(first, ', dry: 0')))
      old = loaded(text.(first - 1, ''))
      again = saved(old)
      expect(again.scan(/delay\([^)]*\)/)).to all(include('dry: 0')).and have_attributes(length: 4)
      expect(play.(old)).to eq(want)
      expect(play.(loaded(again))).to eq(want)
      now = loaded(text.(first, ''))
      expect(saved(now)).not_to include('dry')
      expect(play.(now)).not_to eq(want)
    end

    it 'replays a take as it played' do
      heard = ->(line, **opts) {
        r = MB::Sound::Take::Replay.new(bpm: 120, bar_length: 1r, master_gain: 1, fade_in: nil, fade_out: nil, rng: nil, ends: 1/4r, midi_one_based: true, drive_mode: :output, touching_strikes: true, **opts) { |rp| rp.line(0r, [0r], line) }
        out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
        r.render(out, tail: 0)
        out.captured
      }
      line = ->(o) { "bg :a, seq(C4, E4).n8.loop.tone.saw.at(0.1).delay(0.05, feedback: 0.4#{o})" }
      expect(heard.(line.(''))).to eq(heard.(line.(', dry: 0'), echo_dry: 1))
      expect(heard.(line.(''), echo_dry: 1)).to eq(heard.(line.(', dry: 1')))
      expect(MB::Sound::Take.new.send(:start_state)).to include(echo_dry: 1)
    end
  end

  it 'keeps the echoes of an old take that plays on into the live session, and saves them' do
    s = session
    s.echo_dry = 0 # (Take::Replay#play while it runs)
    code = 'track(:a, seq(C4, E4).n8.loop, fx: ->(x) { x.delay(0.02, feedback: 0.2) }) { |c| c.tone.saw.at(0.1).delay(0.05, feedback: 0.4) }; ' \
           'bus(:echo) { |x| x.delay(0.1, feedback: 0.3) }; master { |x| x.delay(0.01, feedback: 0.2) }'
    run(s, code)
    s.echo_dry = nil
    run(s, 'bg :a')
    heard(s, 0.1)
    expect(s.knobs[:'a/delay/dry'].latest_value).to eq(0)
    expect(saved(s).scan(/delay\([^)]*\)/)).to all(include('dry: 0')).and have_attributes(length: 4)
    # (a line refused leaves it)
    expect { run(s, 'track(:a, seq(C4).n8.loop) { |c| c.tone.saw.nothing_like_this }') }.to raise_error(MB::Sound::Arrangement::PatchCheck::PatchError)
    expect(saved(s).scan('dry: 0').length).to eq(4)
    # (and what is typed from here is new)
    run(s, code)
    expect(saved(s)).not_to include('dry')
  end

  it 'keeps the echoes and the reverb levels of an old take together, also after a line it refused' do
    s = session
    s.echo_dry = 0
    s.reverb_makeup = false
    run(s, 'track(:a, seq(C4, E4).n8.loop) { |c| c.tone.saw.at(0.1).delay(0.05, feedback: 0.4).reverb(:hall) }')
    s.echo_dry = nil
    s.reverb_makeup = true
    was = saved(s)
    expect(was).to include('dry: 0').and match(/^graph \d+,.*reverbs: /)
    # (a width it can't have: refused once the sound is built)
    expect { run(s, 'track(:a, seq(C4).n8.loop, width: :wrong) { |c| c.tone.saw.reverb(:hall) }') }.to raise_error(StandardError)
    c = s.container?(:a)
    expect([c.echo_dry, c.reverb_makeup]).to eq([0, false])
    expect(saved(s)).to eq(was)
    expect(saved(loaded(was)).lines.grep(/reverb|delay/)).to eq(was.lines.grep(/reverb|delay/))
  end

  it 'copies a saved document whose reverbs alone are old with only their level' do
    text = "graph #{first}, name: \"s\", reverbs: 49\ninputs :input\ninput.delay(0.05, feedback: 0.4).reverb(:hall, mix: 1)\n"
    current = MB::Sound::Library::Source::DocumentText.method(:current)
    expect(current.(text)).to include('delay(0.05, feedback: 0.4).reverb(:hall, mix: 1, level: -18.6068.db)')
    # (one from between the two changes: its echo is old too)
    expect(current.(text.sub("graph #{first}", "graph #{first - 1}"))).to include('delay(0.05, feedback: 0.4, dry: 0).reverb(:hall, mix: 1, level: -18.6068.db)')
    expect(current.(text.sub(', reverbs: 49', ''))).to eq(text.sub(', reverbs: 49', ''))
  end

  it 'plays a new document as itself inside an old take' do
    s = session
    s.echo_dry = 0
    MB::Sound::Session.with_context(session: s) { io.load("graph #{first}, name: \"s\", kind: :set\n\ntrack :a, seq(A3).n4.loop do |c|\n  c.hz.sine.delay(0.05, feedback: 0.4)\nend\n") }
    expect(saved(s)).to include('delay(0.05, feedback: 0.4, dry: 1)')
  end
end
