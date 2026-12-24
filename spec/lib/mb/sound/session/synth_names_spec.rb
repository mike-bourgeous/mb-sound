# Two synths added in one track have knobs of their own (synth-names-1):
# `synth(c) { ...lp4(9000) } + synth(c) { ...lp4(500) }` shared
# :"lead/lp4/cutoff", so both played 9000 and `ruby :lead` printed 9000 twice.
RSpec.describe('the names of several synths in one track', :aggregate_failures) do
  before { @sessions = [] }

  after do
    MB::Sound::Session::Containers.every_track = true
    @sessions.each(&:close)
    MB::Sound.rewind
  end

  def session
    MB::Sound.rewind
    MB::Sound.seed(1)
    @out = MB::Sound::Sampler::CaptureOutput.new(channels: 2, buffer_size: 800)
    MB::Sound::Session.new(output: @out, realtime: false, buffer_size: 800).tap { |s| @sessions << s }
  end

  def run(s, &block) = MB::Sound::Session.with_context(session: s) { MB::Sound.instance_eval(&block) }
  def play(s, n) = n.times { s.process_buffer }
  def samples = Numo::DFloat.cast(@out.captured[0])

  def riff = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.named(:riff)

  # One synth of two voices through lp4 at +cutoff+, or as the block builds it.
  def voice(c, cutoff = nil, &block)
    block ||= proc { |v| v.hz.saw.lp4(cutoff) * v.amp_env(0.01, 0.2, 0.5, 0.2) }
    MB::Sound.synth(c, voices: 2, seed: 5, &block)
  end

  def playing(blocks: 6, &patch)
    s = session
    clip = riff
    run(s) { track(:x, clip, &patch); bg :x }
    play(s, blocks)
    s
  end

  def cells(s, match = /cutoff\z/)
    s.container?(:x).entries.filter_map { |p, e| [p, e.knob.latest_value] if e.knob&.cell && p.match?(match) }.to_h
  end

  def dump(s) = MB::Sound::GraphIO.dump(s.arrangement, name: 'synths')

  def reloaded(text, blocks: 4)
    l = session
    run(l) { MB::Sound::GraphIO.load(text, session: l); bg :x }
    play(l, blocks)
    l
  end

  def code(s) = s.container?(:x).to_ruby

  # The sound with every number as the code wrote it, no cells.
  def plain(blocks: 14, &patch)
    MB::Sound::Session::Containers.every_track = false
    playing(blocks: blocks, &patch)
    samples
  ensure
    MB::Sound::Session::Containers.every_track = true
  end

  it 'plays, prints, turns, undoes, saves, and loads each of two at its own numbers' do
    patch = ->(c) { voice(c, 9000) + voice(c, 500) }
    ref = plain(&patch)
    s = playing(blocks: 14, &patch)
    expect((samples - ref).abs.max).to eq(0)
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 500.0)
    expect(code(s).scan(/lp4\((\d+)\)/).flatten).to eq(%w[9000 500])

    run(s) { turn :'x/lp4[1]/cutoff', 3000 }
    play(s, 2)
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 3000.0)
    run(s) { turn :'x/lp4/cutoff', 7000 }
    play(s, 2)
    expect(code(s).scan(/lp4\((\d+)\)/).flatten).to eq(%w[7000 3000])
    l = reloaded(dump(s))
    expect(cells(l)).to eq('lp4/cutoff': 7000.0, 'lp4[1]/cutoff': 3000.0)
    expect(l.container?(:x).mismatches).to eq([])

    run(s) { undo }
    play(s, 2)
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 3000.0)
    run(s) { undo }
    play(s, 2)
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 500.0)
  end

  it 'keeps the names of one synth, and of what was there when another is added' do
    s = playing { |c| voice(c, 9000) }
    alone = cells(s, //).keys
    run(s) { turn :'x/lp4/cutoff', 4000 }
    s = playing { |c| voice(c, 9000).lp4(3000) }
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 3000.0)
    s = playing { |c| (voice(c, 9000) + voice(c, 500)).lp4(3000) }
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 3000.0, 'lp4[2]/cutoff': 500.0)
    expect(alone - cells(s, //).keys).to eq([])
  end

  it 'names a synth by its place in the sound, not by when it was built' do
    s = playing { |c|
      a = voice(c, 500)
      b = voice(c, 9000)
      b + a
    }
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 500.0)
    run(s) { turn :'x/lp4[1]/cutoff', 700 }
    play(s, 2)
    expect(cells(reloaded(dump(s)))).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 700.0)
  end

  it "doesn't count a synth the patch built and threw away" do
    s = playing { |c|
      voice(c, 100)
      voice(c, 200)
      voice(c, 9000)
    }
    expect(cells(s)).to eq('lp4/cutoff': 9000.0)
  end

  it 'names three, each whole: what is in the second filter goes by its name' do
    swept = ->(c, base) { voice(c) { |v| v.hz.saw.lp4(v.env(0.01, 0.2, 0.3, 0.2) * 1000 + base) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    s = playing { |c| swept.(c, 300) + swept.(c, 500) + voice(c, 800) }
    expect(cells(s)).to eq('lp4/cutoff': 300.0, 'lp4[1]/cutoff': 500.0, 'lp4[2]/cutoff': 800.0)
    expect(cells(s, /cutoff\/env\/attack/).keys).to eq(%i[lp4/cutoff/env/attack lp4[1]/cutoff/env/attack])
    expect(cells(s, /amp_env.*decay/).keys).to eq(%i[amp_env/decay amp_env[1]/decay amp_env[2]/decay])
    run(s) { turn :'x/lp4[1]/cutoff/env/attack', 0.5 }
    play(s, 2)
    expect(cells(reloaded(dump(s)), /env\/attack/)).to include('lp4/cutoff/env/attack': 0.01, 'lp4[1]/cutoff/env/attack': 0.5)
  end

  it "gives two unisons a name for their copies each" do
    s = playing { |c|
      b = voice(c) { |v| v.hz.unison(3, detune: 0.2) { |p| p.saw.lp4(500) } }
      voice(c) { |v| v.hz.unison(2, detune: 0.2) { |p| p.saw.lp4(9000) } } + b
    }
    values = -> { cells(s).select { |k, _| k.match?(/\Alp4/) }.values }
    expect(values.()).to eq([9000.0] * 2 + [500.0] * 3)
    run(s) { turn :'x/unison/lp4/cutoff', 8000 }
    play(s, 2)
    expect(values.()).to eq([8000.0] * 2 + [500.0] * 3)
    run(s) { turn :'x/unison[1]/lp4/cutoff', 600 }
    play(s, 2)
    expect(values.()).to eq([8000.0] * 2 + [600.0] * 3)
  end

  it 'gives two synths with the same cutoff written a knob each' do
    s = playing { |c| voice(c, 900) + voice(c, 900) }
    run(s) { turn :'x/lp4/cutoff', 2000 }
    play(s, 2)
    expect(cells(s)).to eq('lp4/cutoff': 2000.0, 'lp4[1]/cutoff': 900.0)
    expect(code(s).scan(/lp4\((\d+)\)/).flatten).to eq(%w[2000 900])
    expect(cells(reloaded(dump(s)))).to eq('lp4/cutoff': 2000.0, 'lp4[1]/cutoff': 900.0)
  end

  it "keeps a name the code gave, and counts on where both synths have it" do
    named = ->(c, hz, name) { voice(c) { |v| v.hz.saw.lp4(hz).named(name) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    s = playing { |c| voice(c, 9000) + named.(c, 500, 'low') }
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'low/cutoff': 500.0)
    run(s) { turn :'x/low/cutoff', 600 }
    play(s, 2)
    expect(cells(reloaded(dump(s)))).to eq('lp4/cutoff': 9000.0, 'low/cutoff': 600.0)

    patch = ->(c) { named.(c, 9000, 'low') + named.(c, 500, 'low') }
    ref = plain(&patch)
    s = playing(blocks: 14, &patch)
    expect((samples - ref).abs.max).to eq(0)
    expect(cells(s)).to eq('low/cutoff': 9000.0, 'low[1]/cutoff': 500.0)
    run(s) { turn :'x/low[1]/cutoff', 600 }
    play(s, 2)
    expect(cells(reloaded(dump(s)))).to eq('low/cutoff': 9000.0, 'low[1]/cutoff': 600.0)
  end

  it "gives a synth inside another's voices one set of names, for all its copies" do
    patch = ->(c) { voice(c) { |v| (v.hz.saw.lp4(9000) + voice(c, 500)) * v.amp_env(0.01, 0.2, 0.5, 0.2) } }
    ref = plain(&patch)
    s = playing(blocks: 14, &patch)
    expect((samples - ref).abs.max).to eq(0)
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 500.0)
    run(s) { turn :'x/lp4[1]/cutoff', 700 }
    play(s, 2)
    filters = MB::Sound::Session::Container.walk(s.player_graph(:x)).grep(MB::Sound::GraphNode::FourPole)
    values = filters.map { |f| MB::Sound::GraphNode::Declared.knob_of(f.declared_value(:cutoff))&.latest_value }
    expect(values.tally.keys).to contain_exactly(9000.0, 700.0)
    # (the printer's own words about a synth in a synth, older than this)
    text = nil
    expect { text = dump(s) }.to output(/built 2 different graphs/).to_stderr
    expect(cells(reloaded(text))).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 700.0)
  end

  it 'names a synth beside a kit, each as it is alone' do
    clip = MB::Sound.grid(kick: 'x...x...', snare: '..x...x.').loop
    kit = ->(c) { MB::Sound.tr909(c) }
    beside = ->(&patch) {
      s = session
      run(s) { track(:x, clip, &patch); bg :x }
      play(s, 60)
      s
    }
    alone = cells(beside.() { |c| kit.(c) }, //)
    s = beside.() { |c| kit.(c) + voice(c, 500) + voice(c, 900) }
    expect(alone).not_to be_empty
    expect(alone.keys - cells(s, //).keys).to eq([])
    expect(cells(s)).to include('lp4/cutoff': 500.0, 'lp4[1]/cutoff': 900.0)
    run(s) { turn :'x/lp4[1]/cutoff', 1200 }
    play(s, 2)
    expect(cells(s)).to include('lp4/cutoff': 500.0, 'lp4[1]/cutoff': 1200.0)
    expect(cells(reloaded(dump(s)))).to include('lp4/cutoff': 500.0, 'lp4[1]/cutoff': 1200.0)
  end

  it 'shares what the code shares: a filter both synths read keeps one name' do
    s = playing { |c|
      hiss = MB::Sound.noise.lp4(700)
      voice(c) { |v| (v.hz.saw + hiss) * v.amp_env } + voice(c) { |v| (v.hz.square + hiss) * v.amp_env }
    }
    expect(cells(s)).to eq('lp4/cutoff': 700.0)
  end

  it "leaves a synth the patch renders as it builds out of the track's knobs" do
    peak = nil
    s = playing { |c|
      peak = voice(c, 9000).bounce(0.1.seconds).data.abs.max
      voice(c, 500)
    }
    expect(peak).to be > 0.01
    expect(cells(s)).to eq('lp4/cutoff': 500.0)
  end

  it 'names a synth the patch reads and then returns, playing as its code does' do
    { bounce: ->(v) { v.get_sampler.bounce(0.05.seconds) }, samples: ->(v) { v.multi_sample(480, 2) }, skipped: ->(v) { v.skipped_lanes }, parts: ->(v) { v.sub_lanes } }.each do |what, read|
      patch = ->(c) {
        a = voice(c, 9000)
        read.(a)
        a + voice(c, 500)
      }
      ref = plain(&patch)
      s = playing(blocks: 14, &patch)
      expect((samples - ref).abs.max).to eq(0), what.to_s
      expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 500.0)
      run(s) { turn :'x/lp4/cutoff', 700 }
      play(s, 2)
      expect(cells(s)).to include('lp4/cutoff': 700.0)
    end
  end

  it 'names what the patch returns first where a synth it built is not in it' do
    s = playing { |c|
      voice(c, 9000)
      110.hz.saw.lp4(700)
    }
    expect(cells(s)).to include('lp4/cutoff': 700.0)
    run(s) { turn :'x/lp4/cutoff', 300 }
    play(s, 2)
    expect(cells(reloaded(dump(s)))).to eq('lp4/cutoff': 300.0)
  end

  it 'gives a synth three deep one set of names' do
    s = playing { |c|
      voice(c) { |v|
        inner = voice(c) { |w| w.hz.saw.lp4(4000) + voice(c, 500) }
        (v.hz.saw.lp4(9000) + inner) * v.amp_env(0.01, 0.2, 0.5, 0.2)
      }
    }
    expect(cells(s)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 4000.0, 'lp4[2]/cutoff': 500.0)
  end

  it 'keeps the second synth\'s live cable and turn when the code runs again' do
    patch = ->(c) { voice(c, 9000) + voice(c, 500) }
    s = playing(&patch)
    run(s) { wire :'x/lp4[1]/cutoff', 2.hz.lfo, 1.oct }
    play(s, 2)
    clip = riff
    run(s) { track(:x, clip, &patch) }
    play(s, 130)
    expect(cells(s).keys).to eq(%i[lp4/cutoff lp4[1]/cutoff])
    expect(s.knob_named(:'x/lp4[1]/cutoff').cables.length).to eq(1)
    expect(s.knob_named(:'x/lp4/cutoff').cables).to be_empty
  end

  it 'replays a take with a turn of the second synth' do
    lines = {
      0 => ['track(:x, seq(A3, C4, E4).n8.loop) { |c| synth(c, voices: 2) { |v| v.hz.saw.lp4(9000) } + synth(c, voices: 2) { |v| v.hz.saw.lp4(500) } }', 'bg :x'],
      6 => ['turn :"x/lp4[1]/cutoff", 3000, smooth: 0'],
      9 => ['turn :"x/lp4/cutoff", 1000, smooth: 0'],
    }
    s = session
    b = MB::Sound::Take.console_binding
    take = MB::Sound::Take.new(session: s)
    out = []
    15.times do |i|
      lines.fetch(i, []).each { |line| MB::Sound::Session.with_context(session: s) { take.line(line, b) } }
      out << s.process_buffer[0].dup
    end
    expect(cells(s)).to eq('lp4/cutoff': 1000.0, 'lp4[1]/cutoff': 3000.0)
    heard = SpecBuffers.join(out)
    again = []
    MB::Sound.seed(1)
    take.replay.render(MB::Sound::NullOutput.new(channels: 2, sleep: false), buffer_sizes: [800], tail: 0) { |mix| again << mix[0].dup }
    again = SpecBuffers.join(again)
    expect(heard.abs.max).to be > 0.01
    expect((again[0...heard.length] - heard).abs.max).to be < 1e-6
  end

  describe 'a set saved while they shared names' do
    # (as format 37 wrote it: the second synth printed at the first's numbers)
    def old_set(format, lines: '', after: '', chain: '')
      <<~SET
        graph #{format}, name: "synths", kind: :set
        #{lines}
        bpm 120
        riff = seq(A3, C4, E4).n8.loop.named(:riff)
        track(:x, riff) { |c|
          voice = synth(c, voices: 2) { |v| v.hz.saw.lp4(9000) }
          voice2 = synth(riff, voices: 2) { |v| v.hz.saw.lp4(9000) }
          (voice + voice2)#{chain}
        }
        #{after}
        playing :x
      SET
    end

    [36, 37].each do |format|
      it "moves both with a line of format #{format}, as it did, and saves them apart" do
        written = format == 37 ? ', written: 9000.0' : ''
        l = reloaded(old_set(format, lines: %(knob :"x/lp4/cutoff", (20.hz..20000.hz).at(3000.hz)#{written})))
        expect(cells(l)).to eq('lp4/cutoff': 3000.0, 'lp4[1]/cutoff': 3000.0)
        expect(l.container?(:x).mismatches).to eq([])
        expect(cells(reloaded(dump(l)))).to eq('lp4/cutoff': 3000.0, 'lp4[1]/cutoff': 3000.0)
      end

      it "moves both with the wire, assign, and scene lines of format #{format}" do
        l = reloaded(old_set(format, after: <<~SET))
          wire :"x/lp4/cutoff", 2.hz.lfo, 1.oct
          scene :low, x: { "lp4/cutoff": 400 }
        SET
        expect(%w[lp4 lp4[1]].map { |n| l.knob_named(:"x/#{n}/cutoff").cables.length }).to eq([1, 1])
        run(l) { launch :low }
        play(l, 150)
        expect(cells(l)).to eq('lp4/cutoff': 400.0, 'lp4[1]/cutoff': 400.0)
      end
    end

    it "moves both with a scene's short path, and an entry's `with`" do
      l = reloaded(old_set(37, after: 'scene :low, x: { cutoff: 400 }'))
      run(l) { launch :low }
      play(l, 150)
      expect(cells(l)).to eq('lp4/cutoff': 400.0, 'lp4[1]/cutoff': 400.0)

      patch = ->(c) { voice(c, 9000) + voice(c, 500) }
      %w[lp4/cutoff cutoff].each do |path|
        s = session
        old = s.container_track(:x).legacy!(:routes)
        clip = riff
        run(s) { MB::Sound::Session::Container.adopting(old) { old.override(path => 700.0); patch.(clip) } }
        expect(old.entries.select { |p, _| p.match?(/cutoff\z/) }.transform_values { |e| e.knob.latest_value }).to eq('lp4/cutoff': 700.0, 'lp4[1]/cutoff': 700.0)
      end
    end

    it 'gives a line to the synth it was for, of three' do
      set = old_set(37, lines: %(knob :"x/lp4[1]/cutoff", (20.hz..20000.hz).at(200.hz), written: 900.0)).gsub('9000', '900')
      set = set.sub('  (voice + voice2)', "  voice3 = synth(riff, voices: 2) { |v| v.hz.saw.lp4(900).lp4(900) }\n  (voice + voice2 + voice3)")
      l = reloaded(set)
      expect(cells(l)).to eq('lp4/cutoff': 900.0, 'lp4[1]/cutoff': 900.0, 'lp4[2]/cutoff': 900.0, 'lp4[3]/cutoff': 200.0)
    end

    it "gives each number of a sum into both filters' its line, and a number the second left out the first's" do
      set = old_set(37, lines: <<~SET)
        knob :"x/lp4/input/saw.level", (0.0..2.0).at(0.28), written: 0.5
        knob :"x/lp4/input/square.level", (0.0..2.0).at(0.17), written: 0.3
      SET
      sum = '(v.hz.saw * 0.5 + v.hz.square * 0.3).lp4(9000)'
      set = set.sub('v.hz.saw.lp4(9000)', "#{sum} * v.amp_env(0.02, 0.2)").sub('v.hz.saw.lp4(9000)', "#{sum} * v.amp_env(nil, 0.2)")
      l = reloaded(set)
      expect(cells(l, /input.*level/).values).to eq([0.28, 0.17] * 2)
      expect(cells(l, /amp_env.*attack/).values).to eq([0.02, 0.02])
      expect(cells(reloaded(dump(l)), //)).to eq(cells(l, //))
    end

    it 'gives the second synth a line for a number only it has' do
      set = old_set(37, lines: %(knob :"x/lp4/input/square.level", (0.0..2.0).at(0.25), written: 1.0), after: 'wire :"x/lp4/input/square.level", 2.hz.lfo, 0.1')
      l = reloaded(set.sub('voice2 = synth(riff, voices: 2) { |v| v.hz.saw', 'voice2 = synth(riff, voices: 2) { |v| v.hz.square'))
      expect(cells(l, /square/)).to include('lp4[1]/input/square.level': 0.25)
      expect(l.knob_named(:'x/lp4[1]/input/square.level').cables.length).to eq(1)
    end

    it 'keeps an assign line with the first synth, and says so' do
      l = nil
      expect { l = reloaded(old_set(37, after: 'assign :"x/lp4/cutoff", cc: 20')) }.to output(/x\/lp4\[1\]\/cutoff" is a knob of its own/).to_stdout
      expect(dump(l).scan(/^assign .*/)).to contain_exactly(start_with('assign :"x/lp4/cutoff", cc: 20'))
    end

    it "saves a scene block's line for both, as it plays" do
      l = reloaded(old_set(37, after: 'scene(:low) { |t| turn :"x/lp4/cutoff", 600 }'))
      2.times do
        l = reloaded(dump(l))
        run(l) { launch :low }
        play(l, 150)
        expect(cells(l)).to eq('lp4/cutoff': 600.0, 'lp4[1]/cutoff': 600.0)
      end
    end

    it "says when a line's number isn't the code's, and moves neither" do
      l = nil
      expect { l = reloaded(old_set(37, lines: %(knob :"x/lp4/cutoff", (20.hz..20000.hz).at(3000.hz), written: 8000.0))) }.to output(/not applied/).to_stdout
      expect(cells(l)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 9000.0)
    end

    it 'keeps the name and value of the chain after them' do
      l = reloaded(old_set(37, chain: '.lp4(2000)', lines: %(knob :"x/lp4[1]/cutoff", (20.hz..20000.hz).at(1000.hz), written: 2000.0)))
      expect(cells(l)).to eq('lp4/cutoff': 9000.0, 'lp4[1]/cutoff': 1000.0, 'lp4[2]/cutoff': 9000.0)
    end
  end

  # (dub_chord of library-pack-1: the lowpass after its voices had the clip of
  # the bandpass in them, since the library labels both (`aclip 40..12000`),
  # so the voices' band never went under the lowpass's 300 Hz)
  it 'numbers two filters or clips after a synth apart, each with its knobs' do
    s = playing { |c| voice(c, 500).lp4(600).lp4(700) }
    expect(cells(s)).to eq('lp4/cutoff': 500.0, 'lp4[1]/cutoff': 600.0, 'lp4[2]/cutoff': 700.0)
    run(s) { turn :'x/lp4[2]/cutoff', 2000 }
    play(s, 2)
    expect(code(s).scan(/lp4\((\d+)\)/).flatten).to eq(%w[500 600 2000])
    expect(cells(reloaded(dump(s)))).to eq('lp4/cutoff': 500.0, 'lp4[1]/cutoff': 600.0, 'lp4[2]/cutoff': 2000.0)

    s = playing { |c| voice(c) { |v| (v.hz.saw * 0.8).aclip(-0.5, 0.5) * v.amp_env }.aclip(-0.4, 0.4).lp4(3000).aclip(-0.3, 0.3) }
    expect(cells(s, /aclip.*max\z/).values).to eq([0.5, 0.4, 0.3])
    expect(cells(s, /aclip.*min\z/).values).to eq([-0.5, -0.4, -0.3])
  end

  it "gives a clip after a synth its own knobs, not those of the clip inside its voices" do
    MB::Sound.rewind
    s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 800)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C3).n1.loop) { |c|
        cut = MB::Sound.knob(:"x/cutoff", 350, range: 50..5000)
        c.synth(voices: 2) { |v| v.hz.saw.filter(:bandpass, cutoff: (cut * 2 ** v.env(0.002, 0.5, 0, 0.2, gm: false)).aclip(40, 12000), quality: 2) * v.amp_env }
          .filter(:highpass, cutoff: (cut * 0.4).aclip(40, 110), quality: 0.7)
      }
      MB::Sound.bg(:x)
    end
    2.times { s.process_buffer }
    tops = s.container?(:x).entries.select { |p, _| p.to_s.end_with?('/max') }
    expect(tops.values.map { |e| e.knob.value.to_f }).to contain_exactly(12000, 110)
    tops.each_value { |e| expect(e.nodes.map(&:first).uniq(&:__id__).map(&:p2).uniq).to eq([e.knob.value.to_f]) }
  ensure
    s&.close
    MB::Sound.rewind
  end
end
