# What a synth's voices share, controllers and sounds from outside, read once a
# block for all of them (MB::Sound::Synth::Inlet): with plans as without.
# (Against the same read once after the voices: voice_port_fuzz_spec.)
RSpec.describe(MB::Sound::Synth::Inlets) do
  around do |ex|
    old = MB::Sound::Plan.precision
    MB::Sound::Plan.precision = :exact
    ex.run
  ensure
    MB::Sound::Plan.precision = old
  end

  # The block without plans.
  def unplanned
    old = MB::Sound::Plan.enabled
    MB::Sound::Plan.enabled = false
    yield
  ensure
    MB::Sound::Plan.enabled = old
  end

  # A synth whose lanes read the mod wheel and bend in several places;
  # +extra+ adds to each lane's graph.
  def make_synth(file = 'spec/test_data/dense_modulated.mid', voices: 4, skip_idle: true, &extra)
    MB::Sound.seed(0)
    MB::Sound.synth(file, voices: voices, skip_idle: skip_idle) { |v|
      base = v.hz.glide(50.ms)
      mod = v.cc(1, range: 1.0..2.0)
      e = v.fm_env(0, 1, 0.5, 0.3) * base.transpose(12).sine.pm(mod * base.sine)
      out = v.amp_env * base.sine.pm(e * mod + v.bend) * 0.1
      extra ? extra.call(v, out) : out
    }
  end

  def render(synth, sizes, &each_block)
    out = []
    sizes.each_with_index do |n, i|
      each_block&.call(synth, i)
      b = synth.sample(n)
      break if b.nil?

      out.concat(b.to_a)
    end
    out
  end

  let(:sizes) { [128, 1, 37, 512, 800, 128, 64] * 6 }

  it 'reads what the voices share once a block, whichever of them sleep' do
    # (the block keeps the voices out of lane groups, which never sleep)
    s = make_synth('spec/test_data/c_major.mid') { |_, out| out.proc { |b| b } }
    sources = s.inlets.map { |i| i.tee.sources[:input] }
    expect(sources.map { |x| MB::Sound::Plan.class_label(x) }).to include('Notes::Control', 'Notes::Bend')
    reads = Hash.new(0)
    sources.each { |src| allow(src).to receive(:sample).and_wrap_original { |m, n| (reads[src] += n) && m.call(n) } }
    40.times { s.sample(800) }
    expect(s.skipped_lanes).not_to be_empty
    expect(reads.values).to all(eq(32_000))
  end

  # Lines of synth/port.rb run in a block of 64 frames, for each Port, with what each
  # of +nodes+ copies of a source's block; +nodes+: Synths or drums, playing.
  def port_work(session, nodes, blocks: 200)
    lines = 0
    copies = 0
    nodes.each { |x| x.inlets.each { |i| allow(i).to receive(:own).and_wrap_original { |m, b| (copies += 1) && m.call(b) } } }
    trace = TracePoint.new(:line) { |t| lines += 1 if t.path.end_with?('sound/synth/port.rb') }
    trace.enable(target_thread: Thread.current) { blocks.times { session.process_buffer } }
    ports = nodes.sum { |x| x.inlets.sum { |i| i.ports.length } }
    [lines / (blocks * ports).to_f, copies / blocks.to_f, ports]
  end

  # The 808 took 5 to 14% more of a core at 64 frames than before the Ports: each of
  # its 16 drums read the kit's accent curve by a place of its own, copied it, and
  # looked through it, asleep or not.
  it 'does little for a drum or a voice that reads only what every one of its kind does' do
    play = ->(line) {
      MB::Sound.rewind
      s = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 64)
      MB::Sound::Session.with_context(session: s) { MB::Sound::Take.console_binding.eval(line) }
      300.times { s.process_buffer }
      [s, s.player_graph(:x).flat_map(&:graph).uniq(&:__id__)]
    }
    s, graph = play.("track(:x) { |k| tr808(k) }; bg :x, grid(16, kick: 'X...X...', snare: '..X.', ch: 'x.x.').loop, on: :now")
    drums = graph.grep(MB::Sound::Drums::Kit).flat_map { |k| [*k.voices.values, *k.instance_variable_get(:@for_keys)] }.flat_map { |v| [v, *v.graph] }.uniq(&:__id__).grep(MB::Sound::Drums::Voice)
    lines, copies, ports = port_work(s, drums)
    s.close
    expect(ports).to be >= 16
    expect(lines).to be < 28 # (21; 39 before)
    # (the metal bank that two parts of the cymbal read; no drum's accents)
    expect(copies).to be <= 1

    s, graph = play.('track(:x) { |c| c.synth(voices: 8) { |v| v.hz.saw.lp4(2000) * v.env(0.01, 0.2, 0.5, 0.4) } }; bg :x, seq(C3, E3, G3, B3).n16.loop, on: :now')
    lines, _, ports = port_work(s, graph.grep(MB::Sound::Synth))
    s.close
    expect(ports).to be >= 8
    expect(lines).to be < 15 # (11; 21 before)

    # Voices that sleep leave their Ports where they are.
    s, graph = play.('track(:x) { |c| c.synth(voices: 12) { |v| (v.hz.saw * v.env(0.001, 0.05, 0, 0.01, gm: false) * (v.mod + 1)).proc { |b| b } } }; bg :x, seq(C3, nil, nil, nil).n4.loop, on: :now')
    synths = graph.grep(MB::Sound::Synth)
    lines, _, ports = port_work(s, synths)
    expect(synths[0].skipped_lanes.length).to be > 8
    s.close
    expect(ports).to be >= 12
    expect(lines).to be < 4 # (2; 10 before)
  ensure
    MB::Sound.rewind
  end

  # `$l` plays on while the lines that read it are typed again: each one's
  # voices were kept for as long as it did.
  it 'leaves nothing at a source that keeps a synth no longer used' do
    lfo = 2.hz.lfo
    kept = ObjectSpace::WeakKeyMap.new
    make = -> {
      s = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n8.loop.synth(voices: 2) { |v| v.hz.saw.lp4(lfo * 300 + 900) * v.amp_env }
      s.sample(256)
      kept[s] = true
      nil
    }
    8.times { make.() }
    4.times { GC.start }
    expect(lfo.sample(16)).not_to be_nil
    # (the stack may hold one or two)
    expect(kept.inspect[/size=(\d+)/, 1].to_i).to be < 4
  end

  # The thread that types the turn builds the voices, beside the block that
  # plays.  Their Ports' readers had the plans of what is behind the Ports
  # rebuilt there, in the middle of that block: the track stopped.
  it 'leaves the plans that play alone as voices are built beside them' do
    session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
    lfo = nil
    MB::Sound::Session.with_context(session: session) do
      MB::Sound.track(:x, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop) { |c|
        lfo = 3.hz.lfo
        c.synth(voices: 3) { |v| v.hz.saw.lp4(900) * lfo * v.amp_env(0.01, 0.1, 0.6, 0.1) }
      }
      MB::Sound.bg(:x, on: :now)
    end
    40.times { session.process_buffer }
    playing = ObjectSpace.each_object(MB::Sound::Plan::Installation).select { |i| i.played? && i.settled? && i.regions.any? }
    expect(playing).not_to be_empty
    was = playing.map(&:rebuilds)
    MB::Sound::Session.with_context(session: session) { MB::Sound.turn(:'x/voices', 7) }
    expect(playing.map(&:rebuilds)).to eq(was)
    expect(playing.reject(&:settled?)).to eq([])
    60.times { session.process_buffer }
    expect(session.players).to have_key(:x)
    synth = ObjectSpace.each_object(MB::Sound::Synth).find { |y| y.inlets.any? { |i| i.tee.original_source.equal?(lfo) } }
    expect(synth.voices).to eq(7)
  ensure
    session&.close
    MB::Sound.rewind
  end

  # What a line does to the plans of tracks that play on an LFO it reads or read.
  # Every one of them had all its regions compiled again in one block, for each Port
  # that took a reader's place there: 79 ms as a synth was typed again beside three
  # others, 60 for a kit, in a block of 5.  (GraphNode::Tee tells of the reader that
  # moved; only the plan that reads by it follows: Plan.reader_moved.)
  #
  # Those that do rebuild, by name: the LFO's own (it has a new reader, the block's
  # `* $l`), and with a wire that no Port brings, the voices it is put on.
  synth_line = ->(name) { "track(:#{name}, seq(C3, E3).n8.loop) { |c| c.synth(voices: 4) { |v| v.hz.saw.lp4(900) * $inlets_lfo * v.amp_env(0.01, 0.1, 0.6, 0.1) } }" }
  kit_line = 'track(:k, grid(16, kick: "X...X...", hat: "xxxx").loop) { |c| kit(c, seed: 3) { voice(:kick) { |h| 60.hz.sine * h.env(0.2) * $inlets_lfo }; voice(:hat) { |h| h.noise * h.env(0.03) * $inlets_lfo } } }'
  tr808_line = 'track(:d, grid(16, kick: "X...X...", closed_hat: "xxxx", open_hat: "...x").loop) { |c| tr808(c) * ($inlets_lfo * 0.3 + 0.6) }'
  wire_line = 'wire :"x/lp4/cutoff", $inlets_lfo, 1.oct'
  {
    'a count is turned' => [[], ['turn :"x/voices", 7'], []],
    'a synth is typed again' => [[], [synth_line.(:x)], [:lfo]],
    'a kit is typed again' => [[], [kit_line], [:lfo]],
    'an 808 is typed again' => [[], [tr808_line], [:lfo]],
    'a new track reads it' => [[], [synth_line.(:z), 'bg :z, on: :now'], [:lfo]],
    'it is wired to a knob' => [[], [wire_line], [:lfo]],
    'its wire is taken off' => [[wire_line], ['unwire :"x/lp4/cutoff"'], []],
    'a typed synth is undone' => [[synth_line.(:x)], ['undo'], []],
    'a typed kit is undone' => [[kit_line], ['undo'], []],
    'the velocity is wired' => [[], ['wire :"x/amp_env/release", :velocity, 0.1'], [:x]],
  }.each do |what, (before, lines, rebuilt)|
    it "rebuilds #{rebuilt.empty? ? 'no plan that plays' : "only the plans of #{rebuilt.join(', ')}"} as #{what}" do
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: 256)
      type = ->(line) { MB::Sound::Session.with_context(session: session) { MB::Sound::Take.console_binding.eval(line) } }
      type.('$inlets_lfo = 2.hz.lfo')
      [synth_line.(:x), synth_line.(:y), kit_line, tr808_line].each(&type)
      %w[x y k d].each { |n| type.("bg :#{n}, on: :now") }
      400.times { session.process_buffer }
      before.each(&type)
      300.times { session.process_buffer }

      playing = ObjectSpace.each_object(MB::Sound::Plan::Installation).select { |i| i.regions.any? { |r| r.planned_blocks > 100 } }
      synths = session.player_graph(:x).flat_map(&:graph).grep(MB::Sound::Synth).uniq
      name = ->(i) { i.equal?($inlets_lfo.instance_variable_get(:@plan_region)&.installation) ? :lfo : (synths.any? { |y| y.plans.any? { |p| p.equal?(i) } } ? :x : :other) }
      expect(playing.count { |i| name.(i) == :x }).to be >= 4
      expect(playing.count { |i| name.(i) == :other }).to be >= 4
      was = playing.map { |i| [i, i.rebuilds, name.(i)] }
      lines.each(&type)
      300.times { session.process_buffer }
      expect(was.select { |i, n, _| i.rebuilds != n }.map(&:last).uniq).to eq(rebuilt)
      expect(session.players.keys).to include(:x, :y, :k, :d)
    ensure
      session&.close
      $inlets_lfo = nil
      MB::Sound.rewind
    end
  end

  # A voice that wakes inside a block took the number as its samples have it, in 32
  # bits.
  it 'plays a Constant that the voices share as the number, also in a voice that wakes inside a block' do
    play = ->(size, shared) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      cut, res, rel = [812.3, 0.37, 0.0531].map { |x| shared ? x.constant : x }
      s = MB::Sound.seq(MB::Sound::C3, MB::Sound::R, MB::Sound::E3).n16.loop.synth(voices: 2) { |v|
        (v.hz.saw.lp4(cut, resonance: res) * v.env(0.003, 0.05, 0.3, rel, gm: false)).proc { |b| b }
      }
      Array.new(48_000 / size) { s.sample(size).to_a }.flatten
    }
    [800, 333].each { |size|
      got, ref = [true, false].map { |shared| play.(size, shared) }
      expect(got.each_index.reject { |i| got[i] == ref[i] }.first(3)).to eq([]), "blocks of #{size}"
    }
  end

  # The synth reads the bend and the wheel for all voices, on the voices' own note
  # stream.  A jump in it (a clip put in another's place, a seek) that this reading
  # came to first woke the voices at the start of the block it was in: another start
  # at each buffer size.
  {
    'a swap and its undo' => { 1.2 => proc { swap :x, @other }, 1.6 => proc { undo } },
    'a swap at once, and its undo' => { 1.2 => proc { swap :x, @other, on: :now }, 1.6 => proc { undo } },
    'a seek' => { 2.3 => proc { seek bar(5.3) } },
  }.each do |what, ops|
    [1, 3].each do |voices|
      it "wakes a sleeping voice where the notes jump, at any block size: #{what}, #{voices} voice#{'s' if voices > 1}" do
        play = ->(size) {
          MB::Sound.rewind
          MB::Sound.seed(1)
          session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size)
          session.exact_lanes = true
          MB::Sound::Session.with_context(session: session) {
            MB::Sound.instance_exec {
              notes = [[0r, 1/16r, 45, 0.8], [3/16r, 1/16r, 57, 0.5], [5/8r, 1/8r, 50, 0.7]]
              @other = events(*notes.map { |at, len, note, vel| [at + 1/16r, len, note + 5, vel] }, length: 1r).loop
              track(:x, events(*notes, length: 1r).loop) { |c|
                c.synth(voices: voices, seed: 3) { |v|
                  (v.hz.saw.lp4((v.env(0.002, 0.12, 0.1, 0.05, gm: false) + v.mod * 0.1 + v.bend * 0.01).around(500, 2.oct)) * v.env(0.001, 0.1, 0.0, 0.05, gm: false)).proc { |b| b }
                }
              }
              bg :x, on: :now
              ops.each { |bars, op| after(bars.bars) { instance_exec(&op) } }
            }
          }
          out = Array.new(5 * 96_000 / size) { session.process_buffer[0].to_a }.flatten
          session.close
          out.first(4 * 96_000)
        }
        ref = play.(800)
        expect(ref.last(96_000).map(&:abs).max).to be > 0.01
        [128, 367].each { |size|
          got = play.(size)
          expect(got.each_index.find { |i| (got[i] - ref[i]).abs > 1e-6 }).to be_nil, "blocks of #{size}"
        }
      ensure
        MB::Sound.rewind
      end
    end
  end

  # A drum asleep played on what the others read of it, and moved the Port behind that
  # as well: it ran away from `$l`, and the track stopped.
  it "keeps what a sleeping drum plays on for two others in step with an LFO behind it" do
    play = lambda do |size|
      MB::Sound.rewind
      MB::Sound.seed(1)
      session = MB::Sound::Session.new(output: MB::Sound::NullOutput.new(channels: 2, sleep: false), realtime: false, buffer_size: size, raise_errors: true)
      MB::Sound::Session.with_context(session: session) {
        MB::Sound.instance_exec {
          lfo = 2.hz.lfo
          track(:x, grid(16, kick: 'X...X...', snare: '..X.', hat: 'xxxx').loop) { |c|
            tone = nil
            kit(c, seed: 3) {
              voice(:hat) { |h| (tone = (900.hz.sine * (lfo * 0.3 + 0.5)).softclip(0.2, 0.4)) * h.env(0.03) }
              voice(:snare) { |h| tone * h.env(0.04) * lfo }
              voice(:kick) { |h| 60.hz.sine * h.env(0.05) * tone }
            }
          }
          bg :x, on: :now
        }
      }
      Array.new(153_600 / size) { session.process_buffer[0].to_a }.flatten
    ensure
      session&.close
      MB::Sound.rewind
    end
    ref = play.(800)
    expect(ref.map(&:abs).max).to be > 0.05
    got = play.(128)
    expect(got.each_index.find { |i| (got[i] - ref[i]).abs > 1e-6 }).to be_nil
  end

  # A voice that sleeps leaves its Port where it is.  As it skips part of a block the
  # Port comes to that block first; one that is told how far to go (a voice that rested:
  # Synth#wake_lane) goes that far and no farther: it read an LFO 0.4 s ahead.
  it 'moves a Port left behind to the block at hand only as its voice skips a part of it' do
    lfo = 2.hz.lfo
    s = MB::Sound.seq(MB::Sound::C3, MB::Sound::R).n8.loop.synth(voices: 2) { |v| (v.hz.sine * lfo * v.env(0.001, 0.05, 0, 0.01, gm: false)).proc { |b| b } }
    40.times { s.sample(800) }
    inlet = s.inlets.find { |i| i.tee.original_source.equal?(lfo) }
    port = inlet.ports[0]
    expect(inlet.base).to eq(39 * 800)
    port.pass_to(800)
    port.advance(5000)
    expect(port.next_frame).to eq(5800)
    port.pass_to(800)
    port.skip(100)
    expect(port.next_frame).to eq(39 * 800 + 100)
    port.skip(50)
    expect(port.next_frame).to eq(39 * 800 + 150)
  end

  # What one voice has read far ahead was dropped after 64 blocks, and the next
  # one to wake stopped the track.
  it 'keeps what a `.with_buffer` in a voice has read ahead until all have heard it' do
    play = ->(size) {
      MB::Sound.rewind
      MB::Sound.seed(1)
      lfo = 3.hz.lfo
      s = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::R, MB::Sound::G3).n8.loop.synth(voices: 3) { |v|
        (v.hz.sine.unison(2, detune: 0.1) * (lfo * 0.3 + 0.5)).with_buffer(4096) * v.amp_env(0.01, 0.1, 0.5, 0.05)
      }
      Array.new(61_440 / size) { s.sample(size).to_a }.flatten
    }
    expect(play.(32)).to eq(play.(128))
  end

  it 'gives the same samples as unplanned, at any block sizes' do
    a = render(make_synth, sizes)
    b = unplanned { render(make_synth, sizes) }
    expect(a.length).to be > 10000
    expect(a).to eq(b)
  end

  it 'gives the same samples with idle lanes skipped and not' do
    %w[spec/test_data/c_major.mid spec/test_data/dense_modulated.mid].each do |f|
      [true, false].each do |skip|
        a = render(make_synth(f, skip_idle: skip), sizes)
        b = unplanned { render(make_synth(f, skip_idle: skip), sizes) }
        expect(a).to eq(b)
      end
    end
  end

  it "leaves a lane's own nodes with the lane (skipped lanes advance them)" do
    # A lane's trigger read by two regions (two key-synced tones and a
    # boundary shaper between them); c_major.mid leaves lanes idle, so
    # they are skipped (a double advance once changed the sound and kept
    # the synth from ending: bin/synths/fm_kick.rb)
    make = -> {
      MB::Sound.seed(0)
      MB::Sound.synth('spec/test_data/c_major.mid', voices: 4) { |v|
        a = (v.freq * 1.01).tone.sine.reset(v.trigger).filter(:lowpass, cutoff: 3000) * v.env(0, 0.2, 0, 0.1)
        b = v.freq.tone.saw.reset(v.trigger) * v.amp_env(0, 0.3, 0, 0.1)
        a * 0.3 + b * 0.2
      }
    }
    s = make.call
    s.sample(128)
    expect(s.inlets.map { |i| i.tee.sources[:input] }.grep(MB::Sound::Notes::Node).select(&:notes)).to be_empty
    expect(render(make.call, [128] * 300)).to eq(unplanned { render(make.call, [128] * 300) })
  end

  it 'gives the same samples in check mode' do
    old = MB::Sound::Plan.check
    MB::Sound::Plan.check = :raise
    a = render(make_synth, sizes.first(12))
    MB::Sound::Plan.check = old
    b = unplanned { render(make_synth, sizes.first(12)) }
    expect(a).to eq(b)
  end

  it 'stays exact when a region stops planning in the middle of a block' do
    stop = ->(s, i) { s.plans[2].regions.last.disable('spec') if i == 5 }
    a = render(make_synth, sizes.first(20), &stop)
    b = unplanned { render(make_synth, sizes.first(20)) }
    expect(a).to eq(b)
  end

  it 'stays exact when a lane rebuilds its plans in the middle of a block' do
    rebuild = ->(s, i) { s.plans[1].stale! if i == 4 || i == 9 }
    a = render(make_synth, sizes.first(20), &rebuild)
    b = unplanned { render(make_synth, sizes.first(20)) }
    expect(a).to eq(b)
  end

  it "hands a lane read in a window its part of a guarded block (protos-1: a whole block's replay for a 600-sample piece)" do
    # A shared Constant (a preset param) read in every lane, a boundary
    # (decimate) before the filter, and the stream's end running regions
    # unfused while other lanes read pieces
    make = -> {
      MB::Sound.seed(0)
      c = 150.constant.named('cutoff')
      MB::Sound.synth('spec/test_data/c2_sustain.mid', voices: 2) { |v|
        mix = v.hz.saw.decimate(38461.5)
        mix.lp4(c * 2 ** (v.number / 40.0), resonance: 0.4) * v.env(0, 0.1, 0.5, 0.1)
      }
    }
    blocks = [800] * 107 + [600] + [800] * 10
    a = render(make.call, blocks)
    expect(a.length).to be > 48000
    expect(unplanned { render(make.call, blocks) }).to eq(a)
  end

  # shared-input-end-1: the shared input ends inside a block, so each lane's
  # last block is short, and the Tee both channels read it through asks for
  # the rest.  The lanes got the same short buffer again: "Tried to truncate
  # inputs more than once" (which stopped the player), or up to 0.6 off.
  {
    'a unison' => ->(v, gate) { v.hz.unison(3, spread: 0.5) { |p| p.saw }.lp4(800) * (v.env(0.01, 0.2, 0.6, 0.3, gm: false) * gate) },
    'channels of one signal' => ->(v, gate) {
      x = (v.hz.saw * gate * v.env(0.01, 0.2, 0.6, 0.3, gm: false)).peq({ 400 => 6.db })
      [x * 0.5, x.filter(:highpass, cutoff: 300) * 0.4]
    },
  }.each do |name, voice|
    it "ends voices with a shared input that ends inside a block as unplanned (#{name})" do
      old = MB::Sound::Plan.enabled
      play = ->(planned, seconds, size) {
        MB::Sound::Plan.enabled = planned
        MB::Sound.rewind
        MB::Sound.with_seed(1) {
          gate = 0.7.constant.until(seconds)
          clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E4, [MB::Sound::C4, MB::Sound::G4]).n16.loop
          outs = clip.synth(voices: 4) { |v| instance_exec(v, gate, &voice) }.outputs
          blocks = []
          60.times do
            blocks << outs.map { |o| o.sample(size)&.to_a }
            break if blocks.last.any?(&:nil?)
          end
          [blocks, outs[0].graph.grep(MB::Sound::Synth).first]
        }
      }
      [[0.301, 800], [0.31, 333], [0.3, 800]].each do |seconds, size|
        ref, = play.(false, seconds, size)
        got, synth = play.(true, seconds, size)
        expect(synth.inlets).not_to be_empty
        expect(ref.last).to eq([nil, nil])
        expect(got).to eq(ref), "#{seconds} s, blocks of #{size}"
      end
    ensure
      MB::Sound::Plan.enabled = old
      MB::Sound.rewind
    end
  end

  # Voices ending in a Ruby block may sleep and wake inside a block, which
  # they then read in windows; their envelopes' attack time ends with the
  # shared input or before it, which takes them off the plans.  (Inputs made
  # of samples: `.until` keeps every lane awake.)
  it 'ends sleeping and waking voices as unplanned when their shared inputs end' do
    old = MB::Sound::Plan.enabled
    ramp = ->(level, seconds) {
      n = (seconds * 48000).round
      MB::Sound::GraphNode::NodeSequence.new(Numo::SFloat.new(n).seq * (0.2 * level / n) + 0.8 * level)
    }
    play = ->(seed, planned, rebuilds = nil) {
      MB::Sound::Plan.enabled = planned
      MB::Sound.rewind
      r = Random.new(seed)
      MB::Sound.with_seed(1) {
        seconds = r.rand(0.1..1.0)
        level = ramp.(0.7, seconds)
        attack = ramp.(0.004, seconds - r.rand(0..3) * 0.02)
        notes = Array.new(r.rand(3..8)) { r.rand < 0.45 ? MB::Sound::R : [MB::Sound::C3, MB::Sound::G3, MB::Sound::C4].sample(random: r) }
        clip = MB::Sound.seq(MB::Sound::C3, *notes).public_send([:n16, :n8, :n4].sample(random: r))
        outs = clip.synth(voices: r.rand(2..4)) { |v|
          e = v.env(attack, 0.05, 0, 0.01, gm: false)
          [v.hz.saw * e, v.hz.saw.lp4(700) * level * e].map { |x| x.proc { |b| b } }
        }.outputs
        size = [800, 3000, 9000].sample(random: r)
        blocks = []
        (72000 / size).times do
          rebuilds&.apply
          blocks << outs.map { |o| o.sample(size)&.to_a }
          break if blocks.last.any?(&:nil?)
        end
        blocks
      }
    }
    bad = (0...40).select { |seed|
      ref = play.(seed, false)
      (play.(seed, true) rescue $!.message) != ref ||
        PlanSpecHelpers.late_rebuilds(seed) { |r| play.(seed, true, r) rescue $!.message } != ref
    }
    expect(bad).to eq([])
  ensure
    MB::Sound::Plan.enabled = old
    MB::Sound.rewind
  end

  # A level all voices share that itself moves with a riser they read too,
  # and that riser ending.  Rebuilt inline, or landing blocks later as on the
  # live worker (the level's region then runs unfused while the shared inputs
  # are being sampled).  Before: the level sampled first read the riser's
  # last block (from the first sample on), and a guard in the middle of the
  # sampling told the voices that inputs not sampled yet were over, so voices
  # or the whole synth ended for good, or raised.
  {
    'the level first' => ->(v, riser, level, e) { v.hz.saw * level * riser * e },
    'the riser first' => ->(v, riser, level, e) { v.hz.saw * riser * level * e },
    'the level as a cutoff' => ->(v, riser, level, e) { (v.hz.saw * 0.5).lp4(level * 2000 + 200) * riser * e },
    'two channels' => ->(v, riser, level, e) {
      x = (v.hz.saw * 0.5 + v.hz.sine * riser * 0.4) * e
      [x * level, x.lp4(900)]
    },
    'a filter in the voice' => ->(v, riser, level, e) { (v.hz.saw.lp4(1200) * 0.5 + v.hz.sine * riser * 0.5).lp4(level * 3000) * e * level },
  }.each do |name, voice|
    it "plays voices sharing a level and the riser it moves with as unplanned, rebuilt at once or later (#{name})" do
      old = MB::Sound::Plan.enabled
      landed = 0
      play = ->(seed, planned, late) {
        MB::Sound::Plan.enabled = planned
        MB::Sound.rewind
        r = Random.new(seed)
        PlanSpecHelpers.late_rebuilds(seed) do |rebuilds|
          Thread.current[:mb_sound_plan_deferral] = nil unless late
          MB::Sound.with_seed(1) {
            riser = (2.hz.lfo.sine * 0.3 + 0.5).until(r.rand(0.05..0.4))
            level = 3.hz.lfo.sine * 0.2 + 0.3 + riser * 0.3
            clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n16
            clip = clip.loop if r.rand < 0.5
            g = clip.synth(voices: r.rand(2..4)) { |v| instance_exec(v, riser, level, v.env(0.01, 0.1, 0.6, 0.1, gm: false), &voice) }
            outs = g.respond_to?(:outputs) ? g.outputs : [g]
            size = [128, 800, 512].sample(random: r)
            out = []
            (30000 / size).times do
              rebuilds.apply if late
              out << outs.map { |o| o.sample(size)&.to_a }
              break if out.last.any?(&:nil?)
            end
            landed += rebuilds.landed
            out
          }
        end
      }
      bad = (0...6).flat_map { |seed|
        ref = play.(seed, false, false)
        [false, true].reject { |late| (play.(seed, true, late) rescue $!.message) == ref }.map { |late| [seed, late ? :late : :inline] }
      }
      expect(bad).to eq([])
      expect(landed).to be > 0
    ensure
      MB::Sound::Plan.enabled = old
      MB::Sound.rewind
    end
  end
end
