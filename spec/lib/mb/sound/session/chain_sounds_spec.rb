# Knobs for a bus's and the master's effects, by the track's own code
# (bus-containers-1; the maintainer, 2026-12-23: "buses should be containers
# using the same code that gives tracks knobs, if at all possible").
RSpec.describe(MB::Sound::Session::ChainSounds, :aggregate_failures) do
  let(:s) do
    MB::Sound.rewind
    MB::Sound::Session.new(realtime: false, raise_errors: true)
  end

  after do
    s.close
    MB::Sound.rewind
  end

  def line(session = s, &block) = MB::Sound::Session.with_context(session: session) { MB::Sound.instance_eval(&block) }
  def run(blocks, session: s, size: 800) = Array.new(blocks) { session.process_buffer(size)[0].dup }.then { |list| SpecBuffers.join(list) }
  def value(name, session: s) = session.knob_named(name)&.latest_value
  def heard(name) = s.heard_view { value(name) }
  def rms(x) = Math.sqrt((x**2).mean)

  def capture_stdout
    was = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = was
  end

  # A saw on :keys into :verb, playing.
  def play(**routing)
    routing = { send: { verb: 0.db } } if routing.empty?
    line do
      bus(:verb) { |x| x.lp4(4000).reverb(:hall, mix: 1) }
      track(:keys, seq(MB::Sound::C3, MB::Sound::E3).n4.loop, **routing) { |c| c.tone.saw * c.amp_env(0.01, 0.1, 0.3, 0.1) }
      bg :keys
    end
    run(3)
  end

  it 'gives every number in a bus and in the master a knob, by the names a track has' do
    play
    line { master { |m| m.compress(threshold: -12.db).softclip(0.5, 0.9) } }
    line { track(:t) { |c| c.tone.saw.stereo.lp4(4000).reverb(:hall, mix: 1) } }
    names = ->(owner) { s.knobs.keys.map(&:to_s).select { |n| n.start_with?("#{owner}/") }.map { |n| n.delete_prefix("#{owner}/") } }
    own = ->(list) { list.grep(%r{\A(reverb|lp4)/(?!input)}) }
    expect(own.(names.(:verb))).to match_array(own.(names.(:t)))
    expect(names.(:master)).to include('compress/threshold', 'softclip/limit')
    expect(s.containers.keys).to contain_exactly(:verb, :keys, :t, :master)
  end

  it 'turns, compares, reverts, snaps, and follows a bus as a track' do
    play
    line { turn :"verb/reverb/decay", 1 }
    run(2)
    expect(value(:"verb/reverb/decay")).to eq(1)
    line { compare :verb }
    run(2)
    expect(value(:"verb/reverb/decay")).to be_within(0.1).of(7)
    line { compare :verb }
    run(2)
    expect(value(:"verb/reverb/decay")).to eq(1)
    line { snap :short; revert :"verb/reverb" }
    run(2)
    expect(value(:"verb/reverb/decay")).to be_within(0.1).of(7)
    line { recall :short; link :bright, 'verb/lp4/cutoff' => 400.hz..4000.hz; turn :bright, 0 }
    run(2)
    expect([value(:"verb/reverb/decay"), value(:"verb/lp4/cutoff").round]).to eq([1, 400])
    line { undo; undo }
    run(2)
    expect(value(:"verb/lp4/cutoff")).to eq(4000)
  end

  it 'plays a turned number: a shorter decay, an open filter wired to an LFO' do
    play(to: :verb)
    line { turn :"verb/lp4/cutoff", 40 }
    run(40)
    dark = rms(run(20))
    line { turn :"verb/lp4/cutoff", 4000 }
    run(40)
    expect(rms(run(20))).to be > dark * 1.5
    expect(line { wire :"verb/lp4/cutoff", 2.hz.lfo, 1.oct }).to eq(:"verb/lp4/cutoff/lfo")
    line { undo }
    expect(s.knob_named(:"verb/lp4/cutoff").cables).to be_empty
  end

  it 'refuses a per-note source on a bus, saying why' do
    play
    expect { line { wire :"verb/lp4/cutoff", :velocity, 1.oct } }.to raise_error(ArgumentError, /bus :verb plays no notes/)
  end

  describe 'a new line' do
    it 'has knobs of its own from its bar on, and undo and redo! bring each sound back whole' do
      play
      line { turn :"verb/reverb/decay", 1 }
      run(2)
      out = capture_stdout { line { bus(:verb) { |x| x.lp4(4000).reverb(:hall, mix: 1).delay(0.2) } } }
      expect(out).to include('verb/reverb/decay', 'puts it back')
      # (typed: the new one's; heard until the bar: the old one's, as it was)
      expect([value(:"verb/reverb/decay").round, heard(:"verb/reverb/decay"), value(:"verb/delay/delay")]).to eq([7, 1, 0.2])
      run(130)
      expect([heard(:"verb/reverb/decay").round, heard(:"verb/delay/delay")]).to eq([7, 0.2])
      line { undo }
      run(130)
      expect([heard(:"verb/reverb/decay"), value(:"verb/reverb/decay"), value(:"verb/delay/delay")]).to eq([1, 1, nil])
      line { redo! }
      run(130)
      expect([heard(:"verb/reverb/decay").round, value(:"verb/delay/delay")]).to eq([7, 0.2])
    end

    it 'keeps an edit of a param the code declares, and says what the code changed' do
      play
      code = ->(size, cut) { ->(x) { x.lp4(cut).reverb(:hall, mix: MB::Sound.param(:size, (0.0..1.0).at(size))) } }
      line { bus(:verb, on: :now, &code.(0.3, 4000)); turn :"verb/size", 0.8 }
      run(2)
      out = capture_stdout { line { bus(:verb, on: :now, &code.(0.3, 900)) } }
      expect([value(:"verb/size"), value(:"verb/lp4/cutoff")]).to eq([0.8, 900])
      expect(out).to include('kept your edit: size 0.8')
      out = capture_stdout { line { bus(:verb, on: :now, &code.(0.5, 900)) } }
      expect(value(:"verb/size")).to eq(0.5)
      expect(out).to include('the code changed it to 0.5')
    end

    it 'leaves the tail of the old effects at its own numbers' do
      play
      stub_const('MB::Sound::Session::Master::MAX_TAIL_SECONDS', 0.3)
      line { bus(:verb, on: :now) { |x| x.reverb(:plate, mix: 1) } }
      run(1)
      chains = s.instance_variable_get(:@buses)[:verb].chains
      expect(chains.map(&:container).uniq.length).to eq(chains.length)
      old = chains[0].container
      expect(old.table[:"verb/reverb/decay"].latest_value).to be_within(0.1).of(7)
      run(40)
      expect(s.instance_variable_get(:@walked_sounds)).not_to include(old)
    end

    it "doesn't turn the tail that rings on with the new effects' knob of its name" do
      out = [nil, 0.2].map { |decay|
        MB::Sound.rewind
        ses = MB::Sound::Session.new(realtime: false, raise_errors: true)
        line(ses) do
          bus(:verb) { |x| x.reverb(:hall, mix: 1) }
          track(:keys, seq(MB::Sound::C3).n4.loop, pre_send: { verb: 0.db }) { |c| c.tone.saw * c.amp_env(0.01, 0.1, 0.3, 0.1) }
          bg :keys
          level :keys, 0
        end
        run(60, session: ses)
        line(ses) { bus(:verb, on: :now) { |x| x.reverb(:hall, mix: 1) * 0 } }
        run(1, session: ses)
        line(ses) { turn :"verb/reverb/decay", decay } if decay
        run(90, session: ses).tap { ses.close }
      }
      expect(out.map { |x| rms(x[40_000..]) }).to all(be > 1e-4)
      expect(out[1]).to eq(out[0])
    end

    it 'gives another track that reads a knob of the bus the new one of its name' do
      play
      line { track(:lfo, 3.hz.sine * knob(:"verb/lp4/cutoff")); bg :lfo }
      run(130)
      line { bus(:verb, on: :now) { |x| x.lp4(500).reverb(:hall, mix: 1) } }
      run(5)
      k = s.player_graph(:lfo)[0].graph.grep(MB::Sound::GraphNode::Knob::Reader).map(&:knob)
      expect(k).to include(s.knob_named(:"verb/lp4/cutoff"))
      expect(value(:"verb/lp4/cutoff")).to eq(500)
    end
  end

  it 'takes the knobs out with `unbus`, and undo brings them back as they were' do
    play
    line { turn :"verb/reverb/decay", 1 }
    run(2)
    line { unbus :verb }
    expect(s.knobs.keys.grep(%r{\Averb/})).to be_empty
    run(4)
    line { undo }
    run(130)
    expect(value(:"verb/reverb/decay")).to eq(1)
    expect(s.instance_variable_get(:@buses)[:verb].chains.last.container).to equal(s.container?(:verb))
  end

  # (the older line's undo found no bus to put its code on, and the set saved
  # the newer one's)
  it 'saves the effects that play after `unbus` and two undos within the bar' do
    play
    line { turn :"verb/lp4/cutoff", 1500 }
    run(3)
    text = -> { MB::Sound::GraphIO.dump(s.arrangement).sub(/^graph .*$/, '') }
    before = text.()
    line { bus(:verb, on: :now) { |x| x.lp4(900).delay(0.2) } }
    run(130)
    line { unbus :verb }
    run(20)
    line { undo }
    run(2)
    line { undo }
    expect(text.()).to eq(before)
    run(260)
    expect(text.()).to eq(before)
    expect(heard(:"verb/lp4/cutoff")).to eq(1500)
    line { redo!; redo! }
    run(260)
    expect(s.bus?(:verb)).to eq(false)
  end

  it 'replays a take with turns, a wire, a new line, and undo on a bus and the master, sample for sample' do
    lines = {
      0 => ['bus(:verb) { |x| x.lp4(4000).reverb(:hall, mix: 1) }',
            'track(:keys, seq(C3, E3).n8.loop, send: { verb: 0.db }) { |c| c.tone.saw * c.amp_env(0.01, 0.1, 0.3, 0.1) }; bg :keys',
            'master { |m| m.compress(threshold: -20.db) }'],
      4 => ['turn :"verb/reverb/decay", 1.5', 'turn :"master/compress/threshold", -40.db'],
      9 => ['wire :"verb/lp4/cutoff", 3.hz.lfo, 1.oct'],
      15 => ['bus(:verb, on: :now) { |x| x.lp4(900).reverb(:plate, mix: 1) }'],
      20 => ['turn :"verb/lp4/cutoff", 2000'],
      26 => ['undo; undo'],
    }
    b = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: s)
    MB::Sound.seed(1)
    live = Array.new(150) { |i|
      lines.fetch(i, []).each { |code| MB::Sound::Session.with_context(session: s) { take.line(code, b) } }
      s.process_buffer(800)[0].dup
    }.then { |list| SpecBuffers.join(list) }
    data = []
    MB::Sound.seed(1)
    take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| data << mix[0].dup }
    data = SpecBuffers.join(data)
    n = [data.length, live.length].min
    expect(n).to be > 26 * 800
    expect(rms(live)).to be > 0.01
    expect((data[0...n] - live[0...n]).abs.max).to be < 1e-6
  end

  it 'keeps the numbers when panic clears the tails' do
    play
    line { master { |m| m.compress(threshold: -12.db) }; turn :"verb/reverb/decay", 1; turn :"master/compress/threshold", -30.db }
    run(130)
    s.reset_buses
    s.reset_master
    run(3)
    expect(value(:"verb/reverb/decay")).to eq(1)
    expect(value(:"master/compress/threshold")).to be_within(1e-6).of(-30.db.to_f)
    expect(s.instance_variable_get(:@master_chains).last.container).to equal(s.container?(:master))
  end

  it 'builds the effects again for a knob they read as they are built, there and back' do
    line { knob :size, 0.2, range: 0.0..1.0; bus(:room) { |x| x.reverb(room_size: knob(:size), mix: 1) } }
    play
    loops = -> { s.instance_variable_get(:@buses)[:room].chains.last.chain_graph.graph.grep(MB::Sound::GraphNode::Reverb)[0].feedback_delays.sum }
    small = loops.call
    line { turn :size, 1 }
    run(130)
    expect(loops.call).to be > small * 2
    line { undo }
    run(130)
    expect([loops.call, value(:size)]).to eq([small, 0.2])
    line { redo! }
    run(130)
    expect(loops.call).to be > small * 2
  end

  it 'saves and loads: turns, a wire, a link, `update!`, and the same text again' do
    play
    line do
      master(:club) { |m| m.compress(threshold: -12.db) }
      bus(:echo, to: :verb) { |x| x.delay(1.n8, feedback: 0.4) }
      turn :"verb/reverb/decay", 0.5
      turn :"master/compress/threshold", -20.db
      turn :"echo/delay/delay", 1.n4
      update! :echo
      wire :"echo/delay/feedback", 0.3.hz.lfo, 0.2
      link :"keys/amp_env/decay", :"verb/reverb/mix"
    end
    run(130)
    text = MB::Sound::GraphIO.dump(s.arrangement)
    expect(text).to include('x.delay(1.n4, feedback: 0.4)', 'written: 7.04', 'wire :"echo/delay/feedback"', 'link :"keys/amp_env/decay", :"verb/reverb/mix"')
    # (only what isn't as the code says)
    expect(text.scan(/^knob :"(\S+)"/).flatten).to contain_exactly('verb/reverb/decay', 'master/compress/threshold', 'echo/delay/feedback')
    other = MB::Sound::Session.new(realtime: false, raise_errors: true)
    begin
      line(other) { MB::Sound::GraphIO.load(text, session: other) }
      run(3, session: other)
      expect(value(:"verb/reverb/decay", session: other)).to eq(0.5)
      expect(other.knob_named(:"verb/reverb/decay").cell.written).to eq(7.04)
      plain = ->(t) { t.lines.grep_v(/^graph /) }
      expect(plain.(MB::Sound::GraphIO.dump(other.arrangement))).to eq(plain.(text))
    ensure
      other.close
    end
  end

  # (a set loaded over a bus of other code took over that code's number with the
  # bus's knob: saved again its line said `written: 6.0`, the shimmer's, and the
  # next load refused the 15; a wire of the other set's stayed on)
  describe 'a set loaded over buses and a master that play' do
    after { MB::Sound.bpm 120 }

    saved = 'bpm 480; bus(:verb) { |x| x.reverb(:hall, mix: param(:wet, (0.0..1.0).at(0.8))).lp4(3000) }; master { |m| m.compress(threshold: -20.db, ratio: 3) }; ' \
            'track(:keys, seq(48).n4.loop, send: { verb: 0.db }) { |c| c.tone.saw * c.amp_env }; bg :keys'
    edits = 'turn :"verb/reverb/decay", 15; turn :"verb/wet", 0.6; turn :"master/compress/ratio", 7; wire :"verb/lp4/cutoff", 0.3.hz.lfo, 1.oct; link :"master/compress/makeup", :"verb/lp4/resonance"'

    def typed(session, text) = line(session) { instance_eval(text) }
    def lines_of(session) = MB::Sound::GraphIO.dump(session.arrangement).lines.grep_v(/^graph |^playing /).sort

    let(:document) do
      other = MB::Sound::Session.new(realtime: false, raise_errors: true)
      typed(other, saved)
      run(3, session: other)
      typed(other, edits)
      run(8, session: other, size: 4000)
      MB::Sound::GraphIO.dump(other.arrangement)
    ensure
      other&.close
    end

    {
      'the same code' => '',
      'the same code, turned and wired' => 'turn :"verb/reverb/shimmer", 0.4; turn :"verb/reverb/decay", 3; turn :"verb/wet", 0.1; wire :"verb/reverb/mix", 2.hz.lfo, 0.1; turn :"master/compress/threshold", 0.5',
      'other code' => 'bus(:verb) { |x| x.reverb(:shimmer, mix: 1) }; master { |m| m.compress(threshold: -10.db, ratio: 5).softclip(0.5, 0.9) }; turn :"verb/reverb/decay", 2',
    }.each do |what, over|
      (what == 'other code' ? [false, true] : [false]).each do |waits|
        it "holds what it was saved with, over #{what}#{', waiting for its bar' if waits}, and undo brings the other back" do
          MB::Sound.live = true
          text = document
          session = s
          typed(s, saved)
          run(3)
          typed(s, over)
          waits ? run(1) : run(8, size: 4000)
          before = lines_of(s)
          expect(capture_stdout { line { MB::Sound::GraphIO.load(text, session: session) } }).not_to match(/puts it back|kept your/)
          run(8, size: 4000)
          expect(lines_of(s)).to eq(text.lines.grep_v(/^graph |^playing /).sort)
          expect(value(:"verb/reverb/decay")).to eq(15)
          line { revert :verb; revert :master }
          run(8, size: 4000)
          expect([value(:"verb/reverb/decay"), value(:"master/compress/ratio")]).to match([be_within(0.01).of(7.04), 3])
          steps = 0
          (line { undo }; run(8, size: 4000); steps += 1) until lines_of(s) == before || steps > 20
          expect(lines_of(s)).to eq(before)
        ensure
          MB::Sound.live = false
        end
      end
    end

    # (its bus line runs once the block is over; the review of bus-load-1)
    it "holds what it was saved with, loaded by a block at a bar, with no knob of the lines left over" do
      text = document
      typed(s, saved)
      typed(s, 'turn :"verb/reverb/decay", 3')
      run(8, size: 4000)
      session = s
      line { at_bar(session.send(:bar_of, session.transport.position).to_i + 2) { MB::Sound::GraphIO.load(text, session: session) } }
      run(24, size: 4000)
      expect(lines_of(s)).to eq(text.lines.grep_v(/^graph |^playing /).sort)
      expect([s.container?(:verb).table[:"verb/reverb/decay"].latest_value, s.loose_knob(:"verb/reverb/decay")]).to eq([15, nil])
    end

    it "leaves nothing for the next set where the block that loads one raises" do
      text = document
      typed(s, saved)
      run(8, size: 4000)
      session = s
      line { at_bar(session.send(:bar_of, session.transport.position).to_i + 2) { MB::Sound::GraphIO.load(text, session: session); raise 'after it' } }
      expect { run(24, size: 4000) }.to raise_error(/after it/)
      typed(s, 'bus(:verb) { |x| x.reverb(:hall, mix: 1, decay: 2) }')
      run(8, size: 4000)
      plain = MB::Sound::GraphIO.dump(s.arrangement)
      line { MB::Sound::GraphIO.load(plain, session: session) }
      run(8, size: 4000)
      expect([value(:"verb/reverb/decay"), s.loose_knob(:"verb/reverb/decay")]).to eq([2, nil])
    end

    it 'keeps the controller of a number, and gives one that only a track reads its value' do
      reads = 'track(:keys, seq(48).n4.loop, send: { verb: 0.db }) { |c| c.tone.saw * c.amp_env * knob(:"verb/size") }; bg :keys'
      other = MB::Sound::Session.new(realtime: false, raise_errors: true)
      typed(other, 'bpm 480; knob :"verb/size", 0.3, range: 0.0..1.0; bus(:verb) { |x| x.lp4(900) }; ' + reads)
      run(3, session: other)
      typed(other, 'turn :"verb/size", 0.7; turn :"verb/lp4/cutoff", 400')
      run(3, session: other)
      text = MB::Sound::GraphIO.dump(other.arrangement)
      typed(s, 'bpm 480; bus(:verb) { |x| x.lp4(900) * param(:size, (0.0..1.0).at(0.5)) }; ' + reads)
      run(3)
      s.knob_midi = MB::Sound::MIDI::Stream.new(MIDIListSource.new)
      typed(s, 'knob :"verb/lp4/cutoff", cc: 22')
      session = s
      line { MB::Sound::GraphIO.load(text, session: session) }
      run(8, size: 4000)
      expect([value(:"verb/size"), s.loose_knob(:"verb/size"), value(:"verb/lp4/cutoff"), s.knob_named(:"verb/lp4/cutoff").cc]).to eq([0.7, nil, 400, 22])
    ensure
      other&.close
    end
  end

  # (it named the level of what goes in `lp4/input/new.level`, by the input the
  # writer builds the block with, and left that knob in the set)
  it 'makes no knob as it saves a bus or a master whose first effect is a filter' do
    play
    line { master { |m| m.lp4(9000) } }
    run(130)
    before = s.knobs.keys
    MB::Sound::GraphIO.dump(s.arrangement)
    expect(s.knobs.keys - before).to eq([])
    expect(before).to include(:"verb/lp4/input/mix_source.level", :"master/lp4/input/mix_source.level")
  end

  it 'prints a bus and the master as the lines that play them as they are' do
    play
    line { master { |m| m.softclip(0.5, 0.9) }; turn :"verb/reverb/decay", 2; turn :"master/softclip/limit", 0.8 }
    run(2)
    expect(capture_stdout { line { puts ruby(:verb) } }).to include("bus(:verb) { |x|\n  x.lp4(4000).reverb(:hall, mix: 1)\n}", 'turn :"verb/reverb/decay", 2')
    expect(capture_stdout { line { puts ruby(:master) } }).to include("master { |m|", 'turn :"master/softclip/limit", 0.8')
  end

  it 'shows a bus and the master in the inspector and on the surface as a sound' do
    play
    line { master(on: :now) { |m| m.compress(threshold: -12.db) } }
    run(1)
    expect(MB::Sound::UI::Inspect.track_names(s)).to eq(%i[keys verb master])
    side = MB::Sound::Surface::SessionSide.new(s)
    expect(side.sections(:verb)[:fx].map(&:knob)).to include(:"verb/reverb/decay")
    expect(side.pages(:master)[:fx][0].bindings.compact.map(&:knob)).to include(:"master/compress/threshold")
    expect(side.container(:verb)).to equal(s.container?(:verb))
    expect([side.playing?(:verb), side.idle_actions(:verb)[1]]).to match([true, /effects/])
    expect(line { MB::Sound::UI::Design.open(:verb) }.to_s).to include('design :verb: bus :verb')
    expect { line { MB::Sound::UI::Design.open(:verb, :init) } }.to raise_error(ArgumentError, /takes no instrument/)
    line { MB::Sound::UI::Design.close }
  end
end
