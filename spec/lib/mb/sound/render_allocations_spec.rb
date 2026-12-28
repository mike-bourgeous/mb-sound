require_relative '../../../support/allocation_budget'
require_relative '../../../support/sf2_writer'

# Guards for allocation-free rendering (alloc-1, 2026-10-21; per-buffer
# budgets since alloc-2, 2026-10-25; measure the whole picture with
# bin/alloc_audit.rb).  Every object a buffer allocates costs GC time on
# the render thread (a minor collection every second or two at these
# rates, and allocation is what eventually starts a major one, which
# stops the render thread for 45-80 ms), so render paths shouldn't build
# throwaway objects: these specs fail when recipe recording runs while
# sampling, or when a representative graph's steady-state allocation per
# 128-frame buffer grows past its budget, naming the top allocators.
#
# Budgets are a little above what alloc-2 measured (in the comments; no
# YJIT, as specs run).  When one fails: look at the named sites first
# (reused buffers, cached Arrays, no per-buffer Hashes/Procs/Rationals;
# see design/notes/graph_nodes.md), and raise a budget only with a reason.
#
# One pass: the Sessions here run #process_buffer, never a mastered
# render's loudness targeting (Mastering::Targeting's pass 1 records every
# buffer, which would show up as old objects and major GCs).
RSpec.describe('render-path allocations') do
  let(:transport) { MB::Sound::Sequence::Transport.new(bpm: 120) }
  let(:output) { MB::Sound::NullOutput.new(channels: 2, buffer_size: 128, sleep: false) }
  let(:session) {
    MB::Sound::Session.new(output: output, transport: transport, channels: 2, buffer_size: 128, realtime: false, raise_errors: true)
  }

  # (as played: the specs' check of sleeping knobs allocates each block)
  around do |example|
    walk = MB::Sound::Session::Knobs.walk
    MB::Sound::Session::Knobs.walk = :woken
    example.run
  ensure
    MB::Sound::Session::Knobs.walk = walk
  end

  after { session.close }

  def ctx(&block)
    MB::Sound::Session.with_context(session: session, &block)
  end

  # A small song: a looping clip on an 8-voice synth with re-strikes that
  # add energy, a drum grid, and a filtered drone.
  def start_song
    ctx do
      riff = MB::Sound.seq(MB::Sound::C3, MB::Sound::E3, MB::Sound::G3, MB::Sound::Rest).n8.loop
      MB::Sound.bg(:keys, riff.synth(voices: 8) { |v|
        v.hz.saw * v.amp_env(0.01, 0.1, 0.5, 0.1).retrigger(:add)
      })
      MB::Sound.bg(:drums, MB::Sound.tr808(MB::Sound.grid(kick: 'x...x...', closed_hat: '..x...x.')))
      MB::Sound.bg(:drone, 55.hz.ramp.filter(:lowpass, cutoff: 400, quality: 2) * 0.1)
    end
  end

  def render(buffers)
    ctx { buffers.times { session.process_buffer } }
  end

  # Steady-state allocation per buffer of the session after +warm+
  # buffers, checked against +objects+ and +bytes+ per buffer.
  def expect_budget(objects:, bytes:, warm: 1500, buffers: 400)
    render(warm)
    m = ctx { AllocationBudget.measure(buffers: buffers) { session.process_buffer } }
    puts "\n\e[1m#{RSpec.current_example.description}\e[0m\n#{m.report}" if ENV['ALLOC_REPORT']
    expect(m.objects_per_buffer).to be <= objects, "over the budget of #{objects} objects per buffer:\n#{m.report}"
    expect(m.bytes_per_buffer).to be <= bytes, "over the budget of #{bytes} bytes per buffer:\n#{m.report}"
    m
  end

  it 'records no graph recipe calls while sampling (swaps and seeks included)' do
    # (kernel check mode snapshots and restores each envelope's state around
    # its mirror comparison, through the same methods the spy records)
    k = MB::Sound::Kernels
    if k.mode == :check || k.overrides.value?(:check)
      skip 'with MB_SOUND_KERNELS=check its envelope state snapshots (state_layout, restore_state) are recorded as recipe calls'
    end

    start_song
    render(50)

    recipe = MB::Sound::GraphNode::Recipe
    calls = []
    sampling = false
    allow(recipe).to receive(:call).and_wrap_original { |m, *args, **kwargs, &block|
      calls << [args[0].class, args[1]] if sampling
      m.call(*args, **kwargs, &block)
    }

    ctx { MB::Sound.swap(:keys, MB::Sound.seq(MB::Sound::D3, MB::Sound::F3).n8.loop) }
    sampling = true
    render(800)
    sampling = false
    ctx { MB::Sound.seek(2) }
    sampling = true
    render(400)
    sampling = false

    expect(calls.tally).to eq({})
  end

  describe 'budgets per 128-frame buffer' do
    # (before the warm-ups: under MB_SOUND_KERNELS=check a piano's 1500
    # warm-up buffers take half a minute, and AllocationBudget.measure
    # would skip the example anyway)
    before { (reason = AllocationBudget.unmeasurable) and skip(reason) }

    # Plans without check mode, also under MB_SOUND_PLAN_CHECK=1: its
    # unfused rerun and state snapshots of every block allocate on their
    # own, and these budgets are for what a render allocates (omnibus13)
    around do |ex|
      old = MB::Sound::Plan.check
      MB::Sound::Plan.check = nil
      ex.run
    ensure
      MB::Sound::Plan.check = old
    end

    it 'a small song: synth, drum kit, filtered drone' do
      start_song
      expect_budget(objects: 40, bytes: 3_500) # (master-ai before alloc-2: 87.9 objects, 4.5 kB; alloc-2: 42.7, 3.2 kB; dropouts-2: 30.7, 2.6 kB)
    end

    # (knobs-fx2-analytics: the console's per-second levels copy each
    # buffer on the render thread; their worker, drained here between
    # buffers outside the window, measures elsewhere)
    it 'a small song with the console\'s per-second levels (Session::AudioStats\' copies)' do
      start_song
      stats = MB::Sound::Session::AudioStats.new(channels: 2, sample_rate: session.sample_rate, buffer_size: 128, worker: false)
      session.instance_variable_set(:@audio_stats, stats)
      ctx { 1500.times { session.process_buffer; stats.drain } }
      m = ctx { AllocationBudget.measure(buffers: 200) { session.process_buffer } }
      puts "\n\e[1m#{RSpec.current_example.description}\e[0m\n#{m.report}" if ENV['ALLOC_REPORT']
      expect(stats.stats[:dropped]).to eq(0)
      expect(m.objects_per_buffer).to be <= 40, m.report
      expect(m.top(30).map(&:first).grep(/audio_stats/)).to be_empty, m.report
    end

    it 'a routed mix: a bus with a reverb, sends, a ducked bass, a master limiter' do
      ctx do
        MB::Sound.bus(:verb) { |sig| sig.reverb(:room, mix: 1) }
        MB::Sound.sidechain(:pump, MB::Sound.grid(16, 'x...x...x...x...').loop)
        MB::Sound.bg(:keys, MB::Sound.seq(MB::Sound::C4, MB::Sound::G4).n8.loop.synth(voices: 4) { |v| v.hz.triangle * v.amp_env(0.01, 0.1, 0.5, 0.1) }, send: { verb: -6.db })
        MB::Sound.bg(:bass, (MB::Sound.seq(MB::Sound::C2).n4.loop.synth(voices: 1) { |v| v.hz.saw * v.amp_env }).duck(:pump), to: :verb)
        MB::Sound.master { |mix| mix.limit }
      end
      expect_budget(objects: 45, bytes: 3_800) # (before: 475, 33 kB; alloc-2: 126, 6.2 kB; dropouts-2: 34.0, 2.7 kB)
    end

    # (jit-gc-1: in a demo song, a Rational per note per read of a
    # generator's first cycle, and new lists and views every buffer in each
    # delay network)
    it 'a generator with notes off the beat, through a ping-pong delay' do
      ctx do
        gen = MB::Sound.generate(1.bar, values: [60], seed: 1) { |_cycle, _dice|
          Array.new(12) { |i| [(2 * i + 1) / 32r, 1 / 32r, 60 + i % 7, 1] }
        }
        MB::Sound.bg(:gen, gen.synth(voices: 4) { |v| v.hz.triangle * v.amp_env(0.005, 0.05, 0.3, 0.05) }.ping_pong(0.15, feedback: 0.4))
      end
      expect_budget(objects: 55, bytes: 4_700) # (jit-gc-1: 71.0 objects, 5.4 kB before its fixes; 49.0, 4.2 kB after)
    end

    it 'a modulated synth on dense_modulated.mid (8 busy voices, controllers and bend every 10 ms)' do
      MB::Sound.seed(0)
      ctx do
        MB::Sound.bg(:fm, MB::Sound.synth('spec/test_data/dense_modulated.mid', voices: 8) { |v|
          base = v.hz.glide(50.ms)
          mod = v.cc(1, range: 1.0..2.0)
          e = v.fm_env(0, 1, 0.5, 0.3) * base.transpose(12).sine.pm(mod * base.sine)
          (v.amp_env * base.sine.pm(e * mod + v.bend) * 0.1).filter(:lowpass, cutoff: 2000 + 1000 * mod, quality: 2)
        })
      end
      expect_budget(objects: 150, bytes: 11_300, warm: 400, buffers: 300) # (at 11.0 kB since MIDI::Standing, how notes meet takes 75 bytes; before: 172.5, 10.1 kB; alloc-2: 138.5, 9.2 kB; dropouts-2: 126.5, 8.6 kB; MIDI events' Rationals lead)
    end

    it 'a MIDI out track on 16ths (clip notes to a destination, the level as CC 7; offline, so nothing reaches a port)' do
      ctx do
        session.arrangement.track(:hw, MB::Sound.midi_out(log: true, channel: 2))
        session.arrangement.play(:hw, MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n16.loop, start_time: 0)
        session.level(:hw, -6.db)
      end
      d = MB::Sound::Arrangement::InstrumentPatch.voice_of(session.arrangement.tracks[:hw].patch)
      expect_budget(objects: 24, bytes: 2_600) # (midi-out-1: 18.8 objects, 2.0 kB, none from the MIDI out node in the top allocators: the Session's own)
      expect(d.log.length).to be > 60 # (it played: about 40 notes)
    end

    it 'key-synced 7-voice unison saws on 32nds (a band-limited phase jump per copy and note)' do
      ctx do
        riff = MB::Sound.seq(MB::Sound::A2, MB::Sound::C3, MB::Sound::E3, MB::Sound::G3).n32.loop
        MB::Sound.bg(:reese, riff.synth(voices: 2) { |v|
          v.hz.unison(7, detune: 0.2) { |p, _| p.saw.reset(v.key_trigger) } * v.amp_env(0.005, 0.1, 0.6, 0.05) * 0.2
        })
      end
      expect_budget(objects: 36, bytes: 3_100) # (omnibus18: before 43.4 objects, 3.7 kB: Tone.jump_residual per reset; after 30.1, 2.6 kB; gen-midi-2's unfused Unison::Detune 81, 6.3 kB; fix-alloc-1 planned it: 30.1, 2.6 kB)
    end

    # A live screen's Feed (UI::Feed) runs on the render thread: per buffer
    # it meters and fills the scope ring, and per snapshot (at most one a
    # buffer, here every buffer: the worst case, a painter always waiting)
    # it builds the frozen Snapshot.  ui-perf-2 round 3 (objects per buffer;
    # the song alone 24.3): the sound screen's feed with two knobs 67.2 ->
    # 59.3 (KnobValues kept while unchanged), the tiles' 138.0 -> 79.3 (the
    # scope copied by Kernels.circular_read instead of Numo's concatenate,
    # the meters' intervals refilled).  What is left is mostly the
    # Session's side (the stamp, the parts list, the held notes), the
    # meters' K-weighting biquads, and the Snapshot's Data objects.
    describe 'with a screen up' do
      def with_feed(needs)
        start_song
        session.knob(:cut, 800, range: 100..8000, curve: :exp)
        session.knob(:drive, 0.3, range: 0.0..1.0)
        feed = MB::Sound::UI::Feed.new
        feed.needs = needs
        feed.knob_refs = session.knobs.to_a
        session.ui_feed = feed
        render(1500)
        feed.take
        m = ctx { AllocationBudget.measure(buffers: 400) { session.process_buffer; feed.take } }
        puts "\n\e[1m#{RSpec.current_example.description}\e[0m\n#{m.report}" if ENV['ALLOC_REPORT']
        m
      end

      it 'the sound screen\'s feed (knobs, no meters or scope)' do
        m = with_feed(%i[inspect render])
        expect(m.objects_per_buffer).to be <= 68, m.report
        expect(m.top(60).map(&:first).grep(/KnobValue/)).to be_empty # (no knob turned: the last snapshot's KnobValues)
      end

      it 'the tiles\' feed (meters and the scope)' do
        m = with_feed(%i[meters scope])
        expect(m.objects_per_buffer).to be <= 90, m.report
      end
    end

    # A SoundFont drum kit as a patch track (sf2-cost-1, the maintainer's
    # acoustic kit): mono hits in two velocity layers, a pan (so stereo
    # voices), a hat choke group, and acoustic kits' ~100 s release, so
    # every lane's envelope is still releasing long after its hit ended.
    # The 512-frame case crosses an 800-sample grid point in most blocks.
    describe 'a SoundFont kit' do
      def kit_font
        path = tmp_path('kit.sf2')
        samples = []
        zones = []
        [36, 38, 42, 46].each do |k|
          2.times do |l|
            data = Array.new(3000) { |i| Math.sin(2 * Math::PI * (60 + 150 * (k - 36)) * i / 44100.0) * Math.exp(-i / 600.0) * (0.4 + 0.4 * l) }
            samples << { name: "k#{k}l#{l}", data: data, rate: 44100, pitch: 60 }
            zones << { key_range: [k, k], vel_range: l == 0 ? [0, 63] : [64, 127], sample_id: samples.length - 1, pan: k == 38 ? 200 : 0,
                       exclusive_class: [42, 46].include?(k) ? 1 : 0 }
          end
        end
        SF2Writer.write(path, samples: samples, instruments: [{ name: 'Kit', global: { release_vol_env: 8000 }, zones: zones }],
                              presets: [{ name: 'Kit', program: 0, zones: [{ instrument: 0 }] }])
      end

      def start_kit(sess, ends: nil)
        font = MB::Sound.sf2(kit_font, **(ends ? { ends: ends } : {}))
        beat = MB::Sound.grid(16, kick: 'x...x...x...x...', snare: '....x.......x..x', closed_hat: 'xx.xxx.xxx.xxx.x', open_hat: '..x...x...x...x.').to_clip.loop
        MB::Sound::Session.with_context(session: sess) {
          MB::Sound.track(:drums, font)
          MB::Sound.bg(:drums, beat)
        }
      end

      # (voice-ends-1: voices ending with their sound let lanes sleep and
      # wake on the grid, reading Notes in pieces of a few lengths; before
      # Notes kept constant buffers of other lengths and made one Rational
      # a new length, and sleeping stereo lanes reused their Array, the
      # :envelope kit made 112.1 objects, 8.5 kB at 128 frames and 369.6,
      # 48.8 kB at 512; after, 86.9, 6.7 kB and 303.0, 40.0 kB)
      # (nil: the default, :envelope since voice-ends-1)
      [nil, :sample].each do |ends|
        it "at 128 frames#{" with ends: #{ends.inspect}" if ends}" do
          start_kit(session, ends: ends)
          # (one synth for clip and keys and trunk's numbered blocks each add under 0.2 kB: 7.1 kB with both)
          expect_budget(objects: 95, bytes: 7_300) # (sf2-cost-1, no YJIT: before 333.5 objects, 26.8 kB; after 117.8, 8.3 kB; piano-cost-1: 81.9, 5.6 kB, sleeping lanes' settled smoothers no longer render their steady event lists: Notes and MIDI stream Rationals lead; voice-ends-1: 86.9, 6.7 kB by default, ends: :envelope; 70.9, 4.9 kB with :sample)
        end
      end

      it 'at 512 frames (blocks crossing grid points)' do
        expect_kit_512(nil)
      end

      it 'at 512 frames with ends: :sample' do
        expect_kit_512(:sample)
      end

      def expect_kit_512(ends)
        out = MB::Sound::NullOutput.new(channels: 2, buffer_size: 512, sleep: false)
        s = MB::Sound::Session.new(output: out, transport: transport, channels: 2, buffer_size: 512, realtime: false, raise_errors: true)
        start_kit(s, ends: ends)
        MB::Sound::Session.with_context(session: s) { 400.times { s.process_buffer } }
        m = MB::Sound::Session.with_context(session: s) { AllocationBudget.measure(buffers: 200) { s.process_buffer } }
        puts "\n\e[1m#{RSpec.current_example.description}\e[0m\n#{m.report}" if ENV['ALLOC_REPORT']
        # (sf2-cost-1, no YJIT: before 1219 objects, 159 kB, a lane's block
        # split at each grid point while its envelope released; after 376,
        # 44.7 kB: the pieces left are note events, Notes' Rationals lead)
        # (piano-cost-1: 335, 38.5 kB; voice-ends-1: 303.0, 40.0 kB by default, ends: :envelope; 273.9, 30.6 kB with :sample)
        expect(m.objects_per_buffer).to be <= 380, m.report
        expect(m.bytes_per_buffer).to be <= 45_000, m.report
      ensure
        s&.close
      end
    end

    # A looped SoundFont piano as a patch track (piano-cost-1, the
    # maintainer's FluidR3_GM piano): velocity layers, every zone looped,
    # lost-link left and right zones joined, a 100 s modulation release,
    # four notes in eighths; voices ending with their sound or not.
    describe 'a looped SoundFont piano' do
      # (nil: the default, :envelope since voice-ends-1)
      [nil, :sample, :envelope].each do |ends|
        it "with ends: #{ends ? ends.inspect : 'the default'}" do
          font = MB::Sound.sf2(SF2Writer.layered_piano(tmp_path('piano.sf2')), 0, **(ends ? { ends: ends } : {}))
          ctx {
            MB::Sound.track(:piano, font)
            MB::Sound.bg(:piano, MB::Sound.seq(MB::Sound::C4, MB::Sound::E4, MB::Sound::G4, MB::Sound::C5).n8.loop)
          }
          # (piano-cost-1, no YJIT: 68.4 objects, 4.6 kB with :sample, 68.8,
          # 5.2 kB with :envelope; a sleeping lane's settled wheel and
          # pressure smoothers rendered their steady event lists in Ruby
          # before: 107.8 and 206.7 objects; MIDI stream Rationals lead)
          expect_budget(objects: 80, bytes: 6_500)
        end
      end
    end

    it 'a hard-synced lead through a delay (sync pulses, delay lines)' do
      ctx do
        lead = MB::Sound.seq(MB::Sound::A3, MB::Sound::C4, MB::Sound::E4).n8.loop.synth(voices: 2) { |v|
          m = v.hz.saw
          v.hz.transpose(7).ramp.sync(m.wraps) * v.amp_env(0.01, 0.2, 0.6, 0.2)
        }
        MB::Sound.bg(:lead, lead.delay(3.n16, feedback: 0.4, wet: 0.3))
      end
      expect_budget(objects: 65, bytes: 5_500) # (before: 558, 67 kB; alloc-2: 107, 12.7 kB; dropouts-2: 52.6, 4.2 kB)
    end
  end
end
