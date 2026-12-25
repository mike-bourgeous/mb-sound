# What a typed line makes is what starts the garbage collections that hold
# the sound up (line-garbage-1, 2026-12-24): a new sound's two lines made
# 304,000 objects, built from its library twice.  These count work (builds,
# walks, copies, files read), never time.
RSpec.describe('What a typed line builds', :aggregate_failures) do
  after { MB::Sound.rewind }

  def new_session(**opts)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: 256)
    MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 2, buffer_size: 256, realtime: false, raise_errors: true, **opts)
  end

  def within(s, &block) = MB::Sound::Session.with_context(session: s, &block)
  def clip(*notes) = MB::Sound.seq(*notes).n8.loop

  # `track :x, clip, instrument`, then `bg :x`.
  describe 'a new sound, defined and then played' do
    let!(:session) { new_session }
    let(:line) { clip(MB::Sound::C3, MB::Sound::E3) }

    after { session.close }

    # The rendered buffers and the generator after +between+ ran between the
    # two lines, and how often the instrument was built.
    def play(entry, s = session, on: line, between: -> {})
      builds = 0
      allow(MB::Sound::Arrangement::InstrumentPatch).to receive(:patch).and_wrap_original { |m, *a|
        made = m.call(*a)
        ->(c) { builds += 1; made.call(c) }
      }
      MB::Sound::Internal.restore_rng(Random.new(7), 7)
      sound = within(s) {
        MB::Sound.track(:x, line, entry)
        between.call
        on.equal?(line) ? MB::Sound.bg(:x) : MB::Sound.bg(:x, on)
        Array.new(120) { s.process_buffer.map(&:dup) }
      }
      [sound.map { |b| b.map(&:to_binary) }, MB::Sound::Internal.root_rng.dup, builds]
    end

    # (as before: the check's build thrown away)
    def played_twice_built(entry, **opts)
      s = new_session
      allow(s.arrangement).to receive(:keep_build)
      play(entry, s, **opts)
    ensure
      s&.close
    end

    # rain draws seeds as it builds; init's are saved in its document
    %i[init rain dnb_pad].each do |name|
      it "builds #{name} once, and sounds and draws as when it was built again" do
        entry = MB::Sound::L.inst.public_send(name)
        sound, rng, builds = play(entry)
        was, was_rng, was_builds = played_twice_built(entry)
        expect(builds).to eq(1)
        expect(was_builds).to eq(2)
        expect(sound == was).to eq(true)
        expect(rng).to eq(was_rng)
        expect(sound.flatten.any? { |b| b.bytes.any?(&:positive?) }).to eq(true)
      end
    end

    # What the build may depend on: a kept one isn't taken after any of them.
    {
      'a seed drawn' => -> { MB::Sound.next_seed },
      'a new tempo' => -> { MB::Sound.bpm(97) },
      'another key' => -> { MB::Sound.key(:g, :minor) },
      'another tuning' => -> { MB::Sound.tuning(a4: 432) },
      'another track' => -> { MB::Sound.track(:y, MB::Sound::L.inst.acid) ; MB::Sound.bg(:y, MB::Sound.seq(MB::Sound::C2).n4.loop) },
      'a knob turned' => -> { MB::Sound.turn(:'x/cutoff', 700) },
      'an effect' => -> { MB::Sound.fx(:x, ->(g) { g.lp4(800) }) },
      'a library reread' => -> { MB::Sound::Library.changed! },
    }.each do |what, change|
      it "builds it again after #{what}" do
        entry = MB::Sound::L.inst.rain
        entry = MB::Sound::L.inst.init if what == 'a knob turned'
        sound, rng, builds = play(entry, between: change)
        was, was_rng, was_builds = played_twice_built(entry, between: change)
        expect(builds).to eq(was_builds)
        expect(sound == was).to eq(true)
        expect(rng).to eq(was_rng)
      ensure
        MB::Sound.tuning(a4: 440)
      end
    end

    # (the review: what a build reads beside the changes issued since)
    it 'builds it again where an effect of his own may read something else by then' do
      cut = 4000
      fx = ->(g) { g.lp4(cut) }
      within(session) do
        MB::Sound.track(:x, line, MB::Sound::L.inst.init, fx: fx)
        expect(session.arrangement.instance_variable_get(:@kept_builds)).to eq({})
        MB::Sound.untrack(:x)
        MB::Sound.track(:x, line, MB::Sound::L.inst.init, fx: MB::Sound::L.fx.hall)
        expect(session.arrangement.instance_variable_get(:@kept_builds).keys).to eq([:x])
        MB::Sound.untrack(:x)
        expect(session.arrangement.instance_variable_get(:@kept_builds)).to eq({})
      end
    end

    it 'builds it again after a tempo that was on its way, a knob set by hand, or an edited file' do
      taken = lambda { |before: -> {}, &between|
        s = new_session
        within(s) do
          before.call
          MB::Sound.track(:x, line, MB::Sound::L.inst.init)
          tr = s.arrangement.tracks[:x]
          between.call(s)
          !!s.arrangement.send(:take_kept_build, tr, tr.clip)
        ensure
          s.close
        end
      }
      expect(taken.call { |s| 3.times { s.process_buffer } }).to eq(true)
      expect(taken.call(before: -> { MB::Sound.bg(:hum, 50.hz.at(0.1)); MB::Sound::Session.current.process_buffer; MB::Sound.tempo(60, on: 1) }) { |s| 500.times { s.process_buffer } }).to eq(false)
      expect(taken.call { |s| s.knob_named(:'x/sync').set(1.0, frame: 0) }).to eq(false)
      file = MB::Sound::L.inst.init.location
      stat = File.stat(file)
      expect(taken.call { |_| allow(File).to receive(:stat).with(file).and_return(double(mtime: stat.mtime + 1, size: stat.size)) }).to eq(false)
    end

    # (the second read: the refused line let go of the kept build's voices, and
    # `bg` played it: the cable was heard, and nothing moved it)
    {
      'unwire' => -> { MB::Sound.unwire(:'x/cutoff/key') },
      'mute' => -> { MB::Sound.mute(:'x/cutoff/key') },
      'turning its amount' => -> { MB::Sound.turn(:'x/cutoff/key.amount', -2.oct) },
    }.each do |what, change|
      it "has a cable of the track's voices answer #{what} after a refused line" do
        refused = [-> { MB::Sound.track(:x, line) { |_| raise 'no' } }, -> { MB::Sound.track(:x, nudge: 5) }]
        render = lambda { |s, bad, act|
          MB::Sound::Internal.restore_rng(Random.new(7), 7)
          within(s) {
            MB::Sound.track(:x, line, MB::Sound::L.inst.init)
            MB::Sound.bg(:x)
            30.times { s.process_buffer }
            MB::Sound.wire(:'x/cutoff', :key, 2.oct)
            60.times { s.process_buffer }
            MB::Sound.stop(:x)
            400.times { s.process_buffer }
            MB::Sound.track(:x, line, MB::Sound::L.inst.init)
            expect { bad.call }.to raise_error(ArgumentError)
            MB::Sound.bg(:x, on: :now)
            60.times { s.process_buffer }
            act&.call
            Array.new(100) { s.process_buffer.map(&:to_binary) }
          }
        }
        # (against the same lines with nothing kept)
        rendered = lambda do |bad, act: change, keep: true|
          s = new_session
          allow(s.arrangement).to receive(:keep_build) unless keep
          render.call(s, bad, act)
        ensure
          s&.close
        end
        refused.each do |bad|
          again = rendered.call(bad, keep: false)
          expect(again == rendered.call(bad, act: nil, keep: false)).to eq(false)
          expect(rendered.call(bad) == again).to eq(true)
        end
      end
    end

    it 'builds it again for another clip' do
      other = clip(MB::Sound::G2)
      sound, rng, builds = play(MB::Sound::L.inst.rain, on: other)
      expect([sound, rng]).to eq(played_twice_built(MB::Sound::L.inst.rain, on: other).first(2))
      expect(builds).to eq(2)
    end

    it 'keeps no build once another change was made' do
      within(session) do
        MB::Sound.track(:x, line, MB::Sound::L.inst.init)
        expect(session.arrangement.instance_variable_get(:@kept_builds).keys).to eq([:x])
        MB::Sound.bpm 99
        MB::Sound.track(:y, line, MB::Sound::L.inst.init)
        expect(session.arrangement.instance_variable_get(:@kept_builds).keys).to eq([:y])
      end
    end
  end

  # (a third more than measured 2026-12-24; before line-garbage-1 the three
  # made 303,000, 40,000, and 125,000)
  it 'makes no more objects than it did' do
    s = new_session
    poly = ->(n) { ->(c) { c.synth(voices: n) { |v| (v.tone.saw + v.tone.up(0.1).saw).lp4(1500) * v.env(0.01, 0.2, 0.6, 0.3) } } }
    made = lambda { |&line|
      was = GC.stat(:total_allocated_objects)
      within(s, &line)
      (GC.stat(:total_allocated_objects) - was).tap { 40.times { s.process_buffer } }
    }
    counts = nil
    2.times do # (the first time also reads the library and fills tables)
      counts = {
        new: made.call { MB::Sound.track(:x, clip(MB::Sound::C3), MB::Sound::L.inst.dnb_pad); MB::Sound.bg(:x) },
        again: made.call { MB::Sound.track(:y, clip(MB::Sound::C3), MB::Sound::L.inst.house_bass); MB::Sound.bg(:y) } && made.call { MB::Sound.track(:y, MB::Sound::L.inst.house_bass) },
        voices: made.call { MB::Sound.track(:z, clip(MB::Sound::C3), &poly.(12)); MB::Sound.bg(:z) } && made.call { MB::Sound.track(:z, &poly.(8)) },
      }
      within(s) { %i[x y z].each { |n| MB::Sound.untrack(n) } }
      200.times { s.process_buffer }
    end
    puts counts if ENV['LINE_COUNTS']
    expect(counts[:new]).to be < 130_000
    expect(counts[:again]).to be < 30_000
    expect(counts[:voices]).to be < 105_000
  ensure
    s&.close
  end

  # (its review: the voices after the first took the first one's cell for any
  # setting of the same number, whatever choices or range theirs had; a turn
  # then reached the voices whose list the first one's was)
  it "gives voices of another mode the choices and range of their own, as each voice's own look-up did" do
    s = new_session
    within(s) {
      MB::Sound.track(:x, clip(MB::Sound::C3)) { |c|
        c.synth(voices: 4) { |v, i|
          sig = v.hz.saw.lp4(800, resonance: 0.4, drive: 2, **(i == 0 ? {} : { mode: :diode }))
          sig.filter_bank([500, 1500], type: :bandpass, width: i == 0 ? 2.0 : 2.hz)
        }
      }
      MB::Sound.bg(:x)
      4.times { s.process_buffer }
      MB::Sound.turn(:'x/lp4/drive_mode', :feedback)
    }
    400.times { s.process_buffer }
    filters = s.arrangement.instance_variable_get(:@built)[:x].lane_graphs.flat_map { |g| g.grep(MB::Sound::GraphNode::FourPole) }
    modes = filters.group_by { |f| f.drive_modes.include?(:stages) }.transform_values { |l| l.map { |f| f.declared_value(:drive_mode) }.uniq }
    # (the last voice built says which list the knob has: the diode's)
    expect(modes).to eq(true => [:output], false => [:feedback])
    width = s.knobs.find { |n, _| n.to_s.end_with?('width') }&.last
    expect(width.spec.range.end.to_f).to eq(10_000)
  ensure
    s&.close
  end

  # The three biggest kinds of build (build-cost-1, 2026-12-25; a tenth over
  # what they made then): many plain nodes, many sums, many resonators.
  # Before it they made 1,443,000, 817,000, and 261,000 objects.  A cause that
  # comes back shows here: a walk for each voice, a list for each number.
  it 'makes no more objects for a big sound than it did' do
    limits = { overtone_dance: 1_045_000, felt_piano: 628_000, steel_pan: 225_000 }
    made = %i[acid overtone_dance felt_piano steel_pan].to_h { |name| # (the first fills the library's tables)
      s = new_session
      within(s) { MB::Sound.track(:x, clip(MB::Sound::C3), MB::Sound::L.inst.init); MB::Sound.bg(:x) }
      4.times { s.process_buffer }
      was = GC.stat(:total_allocated_objects)
      within(s) { MB::Sound.track(:x, MB::Sound::L.inst.public_send(name)) }
      now = GC.stat(:total_allocated_objects)
      s.close
      [name, now - was]
    }
    puts made if ENV['LINE_COUNTS']
    limits.each { |name, limit| expect(made[name]).to be < limit, "#{name} made #{made[name]} objects, over #{limit}" }
  end

  it 'builds an instrument once for an effect, also after its clip was swapped' do
    s = new_session
    within(s) do
      MB::Sound.track(:x, clip(MB::Sound::C3), MB::Sound::L.inst.init)
      MB::Sound.bg(:x)
      60.times { s.process_buffer }
      MB::Sound.bg(:x, clip(MB::Sound::G3))
      60.times { s.process_buffer }
      builds = 0
      allow(MB::Sound).to receive(:preset).and_wrap_original { |m, *a, **k, &b| builds += 1; m.call(*a, **k, &b) }
      MB::Sound.fx(:x, ->(g) { g.lp4(800) })
      expect(builds).to eq(1)
    end
  ensure
    s&.close
  end

  it 'copies into a warm-up only the knobs of its player and of none, and another on asking' do
    s = new_session
    within(s) do
      MB::Sound.track(:x, clip(MB::Sound::C3), MB::Sound::L.inst.init)
      MB::Sound.track(:y, clip(MB::Sound::C3), MB::Sound::L.inst.acid)
      MB::Sound.knob(:mine, 0.3, range: 0.0..1.0)
      MB::Sound.turn(:'y/cutoff', 777)
    end
    s.process_buffer
    box = s.warm_sandbox(for_player: :x)
    expect(box.knobs.keys.map { |n| s.sound_owner(n) }.uniq).to contain_exactly(:x, nil)
    expect(box.knobs.keys).to include(:mine, :'x/cutoff')
    expect(box.knob_named(:'y/cutoff').value).to eq(s.knob_named(:'y/cutoff').value)
    expect(box.knobs.keys).to include(:'y/cutoff')
    expect(box.knob_named(:'y/nothing')).to be_nil
    all = s.warm_sandbox
    expect(all.knobs.keys).to match_array(s.knobs.keys)
  ensure
    [box, all, s].compact.each(&:close)
  end

  it 'reads the headers of the other library documents once, however often something is saved' do
    dir = tmp_path('shelf')
    FileUtils.mkdir_p(dir)
    allow(MB::Sound::GraphIO).to receive(:user_presets_dir).and_return(dir)
    MB::Sound::Library.reload!
    MB::Sound::L.inst
    read = []
    allow(MB::Sound::Library).to receive(:document_entry).and_wrap_original { |m, path, shelf| read << File.basename(path); m.call(path, shelf) }
    MB::Sound::Library.reload!(saved: File.join(dir, 'a.mbg.rb'))
    MB::Sound::L.inst
    expect(read).to eq([])

    path = MB::Sound::GraphIO.save(File.join(dir, 'a.mbg.rb'), 220.hz.saw)
    MB::Sound::Library.reload!(saved: path)
    expect(MB::Sound::L.all.names).to include(:a)
    expect(read).to eq(['a.mbg.rb'])
    MB::Sound::Library.reload!
    MB::Sound::L.inst
    expect(read.length).to be > 100
  ensure
    RSpec::Mocks.space.proxy_for(MB::Sound::GraphIO).reset
    MB::Sound::Library.reload!
  end

  it 'gives the same head again while the library is the same' do
    expect(MB::Sound::L.inst).to equal(MB::Sound::L.inst)
    expect(MB::Sound::L.inst).not_to equal(MB::Sound::L.fx)
    expect(MB::Sound::L.inst.entries).to eq(MB::Sound::Library.index.entries(kind: :instrument))
  end

  it 'lists several graphs as each lists itself, asking a node they share for its sources once' do
    shared = 3.hz.lfo
    a = 110.hz.saw * shared
    b = (220.hz.sine + 1) * shared
    alone = [a, b].flat_map { |n| [n, *n.graph] }
    expect(MB::Sound::GraphNode.graphs([a, b]).map(&:__id__)).to eq(alone.map(&:__id__))
    expect(MB::Sound::GraphNode.graphs([a, b], itself: false).map(&:__id__)).to eq((a.graph + b.graph).map(&:__id__))
    asked = 0
    lfo = a.graph.find { |n| n.is_a?(MB::Sound::GraphNode::Tee) }
    allow(lfo).to receive(:sources).and_wrap_original { |m| asked += 1; m.call }
    MB::Sound::GraphNode.graphs([a, b])
    expect(asked).to eq(1)
  end

  it "reads a method's defaults from its signature as from its whole file" do
    file = File.expand_path('../../../../../lib/mb/sound/graph_node/filter_methods.rb', __dir__)
    checked = 0
    stack = [Prism.parse_file(file).value]
    until stack.empty?
      n = stack.pop
      if n.is_a?(Prism::DefNode)
        now = MB::Sound::Internal.signature_at(file, n.location.start_line)
        expect(now.name).to eq(n.name)
        expect(now.parameters&.slice).to eq(n.parameters&.slice)
        checked += 1
      end
      stack.concat(n.compact_child_nodes)
    end
    expect(checked).to be > 10
  end
end
