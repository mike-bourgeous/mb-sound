require 'open3'
require 'rbconfig'

# Loading a library instrument onto a playing track (load-lag-1; the
# maintainer's "Loading something from the library is pretty glitchy and
# laggy", 2026-10-31: `track :bowl, L.inst.acid` with the sound screen up).
# Measured (Mac container, YJIT, 800-frame realtime Session): the first
# spill in a session compiled the replaced graph's choke path in the
# landing buffer (30-53 ms, 13-29 iseqs), and Session#add held the render
# lock 7-23 ms walking the new graph for its bus taps (a digibrass or
# SQ-80 load) or, when the build ran past the launch point, landing the
# change on the console thread.  The guards: nothing walks a graph while
# the render lock is held, and a warmed spill leaves little to compile
# where it lands.
RSpec.describe('Loading a library instrument onto a playing track', :aggregate_failures) do
  after { MB::Sound.rewind }

  # An offline Session at +frames+ playing track :lead on +first+ (an
  # instrument) with a looping clip, for +buffers+ buffers.
  def playing_session(first, frames: 256, buffers: 200)
    out = MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: frames)
    s = MB::Sound::Session.new(master_gain: 1, output: out, transport: MB::Sound::Sequence::Transport.new(bpm: 120), channels: 2, buffer_size: frames,
                               realtime: false, raise_errors: true)
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:lead, first, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop)
      MB::Sound.bg(:lead)
      buffers.times { s.process_buffer }
    end
    s
  end

  it 'walks no graph while the render lock is held, on the console thread or where the change lands' do
    s = playing_session(:init)
    lock = s.instance_variable_get(:@render_lock)
    walks = []
    allow(MB::Sound::GraphNode).to receive(:graph_with_sources).and_wrap_original { |m, *a, **k|
      if lock.mon_owned?
        trace = caller_locations(1, 16).map(&:to_s)
        # (the specs' structure check, Strip.structure_check, walks the
        # session's graphs on purpose)
        walks << trace.grep(%r{lib/mb/sound}).first(3) unless trace.any? { |l| l.include?('check_structure') }
      end
      m.call(*a, **k)
    }
    MB::Sound::Session.with_context(session: s) do
      MB::Sound.track(:lead, MB::Sound::L.inst.acid)
      400.times { s.process_buffer }
      expect(s.spills).to eq(1)
      MB::Sound.track(:lead, MB::Sound::L.kit.tr909)
      400.times { s.process_buffer }
      expect(s.spills).to eq(2)
      # (its hats share a metal bank)
      MB::Sound.track(:lead, MB::Sound::L.kit.tr808)
      400.times { s.process_buffer }
    end
    expect(walks).to eq([])
  ensure
    s&.close
  end

  # Arrangement#track checks a patch by building it; for a playing track's
  # new instrument that build is the rebuild's (PatchCheck#check_build),
  # so a preset builds once (a digibrass build is ~100-200 ms), drawing
  # the seeds one build draws.
  it "builds a playing track's new instrument once, drawing one build's seeds" do
    s = playing_session(:init)
    builds = 0
    allow(MB::Sound).to receive(:preset).and_wrap_original { |m, *a, **k, &b| builds += 1; m.call(*a, **k, &b) }
    MB::Sound::Session.with_context(session: s) do
      before = MB::Sound::Internal.root_rng.dup
      MB::Sound.track(:lead, MB::Sound::L.inst.digibrass)
      expect(builds).to eq(1)
      # (a library preset's seeds are saved in its document: no draws)
      expect(MB::Sound::Internal.root_rng).to eq(before)

      # An instrument whose build draws seeds (rain's random phases): the
      # generator moves on as one build of it moves it
      entry = MB::Sound::L.inst.rain
      clip = s.arrangement.tracks[:lead].clip
      MB::Sound::Internal.restore_rng(Random.new(5), 5)
      MB::Sound.track(:lead, entry)
      after = MB::Sound::Internal.root_rng.dup
      MB::Sound::Internal.restore_rng(Random.new(5), 5)
      MB::Sound::Arrangement::InstrumentPatch.patch(entry).call(clip)
      expect(after).to eq(MB::Sound::Internal.root_rng)
      expect(after).not_to eq(Random.new(5))
    end
  ensure
    s&.close
  end

  # Typing a line again over its playing track carries the sound on
  # (Session::Carry), so its build draws the playing build's seeds; the check
  # draws them too, and is the build that plays (PatchCheck#carry_check).
  # Built twice, a retyped jungle_keys took 290 ms, now 180.
  describe 'the same line typed again over its playing track' do
    let(:builds) { [] }
    let!(:session) { playing_session(:init) }

    after { session.close }

    def in_session(&block) = MB::Sound::Session.with_context(session: session, &block)

    # A patch block that notes each build (its clip, and a seed it draws).
    def patch(list = builds)
      ->(c) { list << [c, MB::Sound.next_seed]; MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.unison(3).lp4(900) * v.amp_env } }
    end

    def type(clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop, code = patch)
      builds.clear
      in_session { MB::Sound.track(:lead, clip, &code) }
      200.times { session.process_buffer }
      builds.dup
    end

    it "builds once, from the line's clip and the seeds that play, and leaves the generator" do
      seed = type.last[1]
      root = MB::Sound::Internal.root_rng.dup
      2.times do
        clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop
        expect(type(clip)).to eq([[clip, seed]])
      end
      expect(MB::Sound::Internal.root_rng).to eq(root)
    end

    it 'builds a library instrument once' do
      count = 0
      allow(MB::Sound).to receive(:preset).and_wrap_original { |m, *a, **k, &b| count += 1; m.call(*a, **k, &b) }
      in_session { MB::Sound.track(:lead, MB::Sound::L.inst.init) }
      expect(count).to eq(1)

      root = MB::Sound::Internal.root_rng.dup
      in_session { MB::Sound.track(:lead, MB::Sound.seq(MB::Sound::G2).n4.loop, MB::Sound::L.inst.init) }
      expect(MB::Sound::Internal.root_rng).to eq(root)
    end

    # (it was built twice: once to check it with the new notes, and once for the
    # old ones, which played on; retyped_line_spec.rb has what plays now)
    it 'builds other notes on the line once too, which are the ones that play, and leaves the generator' do
      seed = type.last[1]
      root = MB::Sound::Internal.root_rng.dup
      other = MB::Sound.seq(MB::Sound::A2).n4.loop
      expect(type(other)).to eq([[other, seed]])
      400.times { session.process_buffer } # (past the bar it lands on)
      expect(session.timeline_nodes_of(:lead).grep(MB::Sound::MIDI::ClipSource).map(&:clip)).to all(equal(other))
      expect(MB::Sound::Internal.root_rng).to eq(root)
    end

    # (review of knobs-m5-build-1: the knob the new code reads as it builds
    # wasn't known before the check, whose build read it before its turn)
    it "plays a build knob's turn that waits for the bar, also where the new code is the first to read it" do
      read = []
      in_session { MB::Sound.knob(:w, 0.0, range: 0..1) }
      code = ->(c) { read << MB::Sound::GraphNode.build_value(MB::Sound.knob(:w)); MB::Sound.synth(c, voices: 2) { |v| v.hz.saw.sync(ratio: 1.5, enabled: MB::Sound.knob(:w)).lp4(2000) * v.amp_env } }
      in_session { MB::Sound.turn(:w, 1.0, on: :bar) }
      type(MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop, code)
      expect(read.map(&:to_f)).to eq([0.0, 1.0])
      600.times { session.process_buffer }
      read.clear
      type(MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop, code)
      expect(read.map(&:to_f)).to eq([1.0])
    end

    it "keeps the effect insert's nodes marked as the insert's" do
      fx = [MB::Sound::L.fx.hall, ->(g) { g.lp4(3000) }]
      count = -> { MB::Sound::Arrangement::Fx.insert_nodes(MB::Sound::UI::Inspect.roots(session.arrangement.instance_variable_get(:@built)[:lead])).length }
      in_session { MB::Sound.track(:lead, MB::Sound::L.inst.init, fx: fx) }
      n = count.call
      expect(n).to be > 0
      in_session { MB::Sound.track(:lead, MB::Sound::L.inst.init) }
      expect(count.call).to eq(n)
    end

    # (review of knobs-m5-build-1: `turn :"x/mix"` found no knob, for the
    # insert is built after the patch, whose knobs alone were listed)
    it 'has the knobs of an effect the line adds' do
      clip = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop
      type(clip)
      code = patch
      builds.clear
      in_session { MB::Sound.track(:lead, clip, fx: MB::Sound::L.fx.hall, &code) }
      expect(builds.length).to eq(1)
      c = session.container?(:lead)
      expect(c.entries.keys.grep(%r{\Afx/}).length).to be >= 5
      in_session { MB::Sound.turn(:'lead/mix', 0.9) }
      400.times { session.process_buffer }
      expect(session.knob_named(:'lead/fx/mix').latest_value).to eq(0.9)
      in_session { MB::Sound.track(:lead, clip, &code) }
      400.times { session.process_buffer }
      expect(session.knob_named(:'lead/fx/mix').latest_value).to eq(0.9)
    end

    it 'tells the same notes from others without printing them' do
      same = MB::Sound::Arrangement::PatchCheck.method(:same_notes?)
      make = {
        seq: ->(n) { MB::Sound.seq(MB::Sound::C3, n).n8.loop },
        kit: ->(n) { MB::Sound.grid(kick: 'x...x...', snare: n.number == 52 ? '....x...' : '......x.').loop },
        numbers: ->(n) { MB::Sound.seq(1, n.number).n4.loop }
      }
      make.each_value do |m|
        clip = m.call(MB::Sound::E3)
        allow(clip).to receive(:to_ruby).and_raise('printed')
        expect(same.call(clip, m.call(MB::Sound::E3))).to be(true)
        expect(same.call(clip, m.call(MB::Sound::G3))).to be(false)
      end
      expect(same.call(make[:seq].call(MB::Sound::E3), make[:kit].call(MB::Sound::E3))).to be(false)
      expect(same.call(make[:seq].call(MB::Sound::E3), MB::Sound.seq(MB::Sound::C3, MB::Sound::E3).n4.loop)).to be(false)
    end

    it 'refuses a broken line with nothing changed, the generator included' do
      type
      root = MB::Sound::Internal.root_rng.dup
      graph = session.timeline_nodes_of(:lead)
      expect { type(MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop, ->(c) { MB::Sound.next_seed; c.no_such_thing }) }.to raise_error(MB::Sound::Arrangement::PatchCheck::PatchError)
      expect(MB::Sound::Internal.root_rng).to eq(root)
      400.times { session.process_buffer } # (past the bar it lands on)
      expect(session.timeline_nodes_of(:lead)).to eq(graph)
    end
  end

  # GraphNodeInput#prime (Session#add, on the building thread) calls
  # #prime_render on nodes that respond to it: a private one is skipped
  # without a word (Drums::Voice's was, from alloc-2 to load-lag-1, so
  # every kit voice set up its skipping in its first buffer, on the render
  # thread).
  it 'finds every prime_render public, so Session#add primes it' do
    hidden = ObjectSpace.each_object(Class).select { |c| c.private_method_defined?(:prime_render) || c.protected_method_defined?(:prime_render) }
    expect(hidden.map(&:name)).to eq([])
  end

  # With YJIT (in a subprocess: specs run without it), as compiled blocks
  # (they don't depend on machine load the way compile milliseconds do; see
  # warming_spec.rb): the landing of a new instrument whose warm-up ran
  # (Session::Warming#warm_spill: the copy spilled in the sandbox with the
  # knobs turning, and the spill exercise) against one that didn't.
  it 'leaves little for YJIT to compile where a warmed instrument change spills the playing graph' do
    skip 'needs YJIT' unless defined?(RubyVM::YJIT) && RubyVM::YJIT.respond_to?(:enable)

    script = <<~'RUBY'
      require 'mb/sound'
      out = MB::Sound::NullOutput.new(channels: 2, sleep: false, buffer_size: 256)
      s = MB::Sound::Session.new(output: out, realtime: false, buffer_size: 256, channels: 2, raise_errors: true)
      s.warm_changes = ENV['WARM'] == '1'
      compiled = -> { RubyVM::YJIT.runtime_stats[:compiled_block_count] }
      MB::Sound::Session.with_context(session: s) do
        MB::Sound.track(:lead, :init, MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n8.loop)
        MB::Sound.bg(:lead)
        600.times { s.process_buffer }
        MB::Sound.track(:lead, MB::Sound::L.inst.acid)
        landing = nil
        600.times do
          c = compiled.call
          spills = s.spills
          s.process_buffer
          next if s.spills == spills
          landing = compiled.call - c
          break
        end
        abort 'no spill' unless landing
        puts "landing #{landing}"
      end
      s.close
    RUBY
    # (both at once: each is a few seconds of building and warming)
    runs = %w[0 1].map { |w|
      Thread.new { Open3.capture2e({ 'MB_SOUND_YJIT' => '1', 'WARM' => w }, RbConfig.ruby, '-I', File.expand_path('../../../../../lib', __dir__), '-e', script) }
    }.map(&:value)
    landing = runs.map { |out, status|
      expect(status).to be_success, out
      Integer(out[/landing (\d+)/, 1])
    }
    # (Mac container, 2026-11-01: cold 3149-3197 blocks, warm 46; before
    # load-lag-1 a warmed change still compiled 662-776 there: the choke
    # path and the reused knobs' turns; 149 on 2026-12-27, 258 since acid's
    # envelopes ask how its notes meet and what struck them)
    expect(landing[1]).to be < [300, landing[0] / 8].min
  end
end
