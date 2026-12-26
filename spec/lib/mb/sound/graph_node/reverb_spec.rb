require 'open3'

RSpec.describe(MB::Sound::GraphNode::Reverb) do
  # Renders +total+ samples of an impulse on input 0 (of +inputs+) through a
  # reverb (wet only), read in +block+-sample buffers.  Returns one SFloat
  # per output.
  def impulse(preset = nil, block: 512, total: 24000, inputs: 1, outputs: 1, **params)
    srcs = Array.new(inputs) { |i|
      imp = Numo::SFloat.zeros(total)
      imp[0] = 1 if i == 0
      MB::Sound::ArrayInput.new(data: [imp])
    }
    rev = MB::Sound::GraphNode::Reverb.reverb(preset, input: inputs == 1 ? srcs[0] : srcs, output_channels: outputs, dry: 0, extra_time: 0, **params)
    outs = outputs > 1 ? rev.to_a : [rev]
    bufs = []
    done = 0
    while done < total
      n = [block, total - done].min
      bufs << outs.map { |o| o.sample(n).dup }
      done += n
    end
    bufs.transpose.map { |c| c[0].concatenate(*c[1..]) }
  end

  def energy_db(c)
    10 * Math.log10((Numo::DFloat.cast(c)**2).sum)
  end

  # RT60 from Schroeder backward integration (T20 fit between -5 and -25
  # dB, times 3).
  def rt60(chans, rate: 48000)
    e = chans.map { |c| Numo::DFloat.cast(c)**2 }.sum
    edc = e.reverse.cumsum.reverse
    db = 10 * Numo::NMath.log10(edc / edc[0] + 1e-300)
    idx = ((db <= -5) & (db >= -25)).where
    t = Numo::DFloat.cast(idx) / rate
    y = db[idx]
    slope = ((t - t.mean) * (y - y.mean)).sum / ((t - t.mean)**2).sum
    -60.0 / slope
  end

  it 'has no node-graph feedback edges (the network runs in C either way)' do
    expect(100.hz.reverb.graph_edges(feedback: true)).to be_empty
  end

  # The network runs per sample, so its loops are the line delays at every
  # buffer size (until 2026-10-06 they were the line delays plus the
  # caller's buffer size; until 2026-10-10 plus a fixed 1024-sample block
  # read from the lines' inputs, which the classic presets keep as
  # +:loop_extra:+).
  describe 'buffer size independence' do
    [
      [:room, {}],
      [:hall, {}],
      [:space, { mod: :lush, diffusion_mod: :chorus }],
      [nil, { room_size: 0.2, decay: 0.5, shimmer: 0.4, drive: 3, crush: 9, highpass: 100 }],
      [:room, { loop_extra: 0, mod: { depth: 0.002, rate: 3, shape: :random }, lowpass: 2000 }],
    ].each do |preset, params|
      it "gives identical samples at every buffer size for #{preset.inspect} #{params}" do
        ref = impulse(preset, block: 1024, total: 12000, outputs: 2, **params)
        expect(ref[0].abs.max).to be > 0.0001
        [1, 32, 333, 12000].each do |block|
          next if block == 1 && preset != :room

          expect(impulse(preset, block: block, total: 12000, outputs: 2, **params)).to eq(ref), "buffer size #{block} differs"
        end
      end
    end

    it 'keeps the loop time in seconds at other sample rates' do
      rev = 100.hz.saw.reverb(:room)
      at48 = rev.feedback_delays
      rev.sample_rate = 96000
      expect(rev.feedback_delays.zip(at48).map { |a, b| a - 2 * b }).to all(be_between(-1, 1))
      expect(rev.network.kernel_config[:loop]).to eq(rev.feedback_delays.map(&:to_f))
    end

    it 'gives the classic presets loops of their taps plus 1024 samples at 48 kHz (:hall compact since 2026-10-10)' do
      [:room, :stadium, :space, :default].each do |preset|
        rev = 100.hz.saw.reverb(preset)
        taps = rev.network.kernel_config[:tap]
        expect(rev.feedback_delays.zip(taps).map { |l, t| l - t }).to all(eq(1024)), preset.inspect
      end

      rev = 100.hz.saw.reverb(:hall)
      expect(rev.feedback_delays).to eq(rev.network.kernel_config[:tap].map(&:round))
    end
  end

  describe 'gains' do
    # Wet output energy (no feedback) for any lines and stages is about the
    # input's with stereo in and out (the old network's level moved by up
    # to 30 dB with these), and follows Reverb.channel_trim for mono in or
    # out (+3 dB each, the pre-2026-10-10 levels).
    [1, 2].each do |inputs|
      [1, 2].each do |outputs|
        # (with 4 lines and 1-2 stages, copies of an input stay partly
        # coherent: up to +/-3 dB)
        [[8, 2], [8, 4], [16, 3], [2, 4]].each do |channels, stages|
          it "keeps each output near the input energy (channel trim included) with #{channels} lines, #{stages} stages, #{inputs} in, #{outputs} out" do
            irs = impulse(nil, inputs: inputs, outputs: outputs, total: 9600, channels: channels, stages: stages, diffusion_range: 0.01,
              feedback_range: 0.05, feedback_gain: 0.5, feedback_enabled: false, wet: 1, level: 1, seed: 1, makeup: described_class::OldLevels::OWN)
            irs.each do |c|
              expect(energy_db(c)).to be_within(1.5).of(10 * Math.log10(4.0 / (inputs * outputs)))
            end
          end
        end
      end
    end

    it 'trims mono inputs and outputs +3 dB each (total wet energy over the outputs kept)' do
      expect(described_class.channel_trim(2, 2)).to eq(1)
      expect(described_class.channel_trim(1, 2).to_db).to be_within(1e-4).of(3.0103)
      expect(described_class.channel_trim(1, 1).to_db).to be_within(1e-4).of(6.0206)
      # (a plain reverb too, with the make-up gain or without)
      [described_class::OldLevels::EVEN, described_class::OldLevels::OWN].each do |makeup|
        mono = impulse(:hall, total: 4800, outputs: 1, makeup: makeup)
        stereo = impulse(:hall, total: 4800, outputs: 2, makeup: makeup)
        expect(energy_db(mono[0]) - stereo.map { |c| energy_db(c) }.sum / 2).to be_within(1).of(3)
      end
    end

    it 'keeps the classic presets at their old level for stereo in and out' do
      # Old (unnormalized) structural gain over the new one
      expect(described_class.classic_level(8, 4).to_db).to be_within(0.01).of(-9.03)
      expect(described_class.classic_level(4, 3).to_db).to be_within(0.01).of(-15.56)
      expect(described_class.classic_level(16, 4).to_db).to be_within(0.01).of(-6.02)
      expect(described_class.old_levels(:hall, described_class.preset_settings(:hall))).to include(wet: -20.db, level: described_class.classic_level(8, 4))
    end

    it 'measures the requested decay time with the room-size layout' do
      [0.3, 0.8].each do |decay|
        irs = impulse(room_size: 0.4, decay: decay, damping: 0, mod: false, total: (decay * 1.2 * 48000).round, outputs: 2)
        expect(rt60(irs)).to be_within(decay * 0.1).of(decay)
      end
    end

    describe 'a decay time that turns' do
      # An impulse's tail through a reverb whose lines decay +power+.call (a
      # number or a node) times as fast as built (nil: as built).
      def tail(power, block: 512, total: 24000, **params)
        input = MB::Sound::ArrayInput.new(data: [Numo::SFloat.zeros(total).tap { |x| x[0] = 1 }])
        outs = MB::Sound::GraphNode::Reverb.reverb(nil, input: input, output_channels: 2, dry: 0, extra_time: 0, makeup: described_class::OldLevels::OWN, **params).to_a
        outs[0].graph.grep(described_class)[0].network.decay_power = power.call if power
        done = 0
        bufs = []
        while done < total
          n = [block, total - done].min
          bufs << outs.map { |o| o.sample(n).dup }
          done += n
        end
        bufs.transpose.map { |c| c[0].concatenate(*c[1..]) }
      end

      it 'decays as a reverb built with that time does, its damping too' do
        [[:exact, 0.4], [:jot, 0.4], [:exact, 1.6]].each do |design, t|
          params = { room_size: 0.4, damping: 0.5, damping_design: design, mod: false }
          built = tail(nil, decay: t, **params)
          turned = tail(-> { 0.8 / t }, decay: 0.8, **params)
          expect((turned[0] - built[0]).abs.max).to be < built[0].abs.max * 1e-5
          expect((tail(nil, decay: 0.8, **params)[0] - built[0]).abs.max).to be > built[0].abs.max * 0.05
        end
      end

      it 'plays the built gains exactly at the time it was built with' do
        plain = tail(nil, room_size: 0.4, decay: 0.8)
        expect(tail(-> { 1.0.constant }, room_size: 0.4, decay: 0.8)).to eq(plain)
        expect(tail(-> { 3.0.constant }, room_size: 0.4, decay: 0.8)).not_to eq(plain)
      end

      it 'gives the same samples at every buffer size while it moves, in C and in Ruby' do
        power = -> { 9.hz.lfo.at(0.2..5) }
        params = { room_size: 0.1, decay: 0.3, channels: 4, stages: 2, shimmer: 0.3, total: 1500 }
        ref = tail(power, block: 1500, **params)
        [1, 367].each { |b| expect(tail(power, block: b, **params)).to eq(ref), "buffer size #{b} differs" }
        expect(MB::Sound::Kernels.with(reverb_network: :ruby) { tail(power, block: 1500, **params) }).to eq(ref)
      end

      it 'never grows, whatever the number' do
        [0.0, -3.0, Float::NAN, 1e-9].each do |x|
          expect(tail(-> { x }, room_size: 0.4, decay: 60, total: 48000)[0].abs.max).to be < 1
        end
      end

      it 'is a knob of a track at the time the call or the preset has, and turns without a rebuild' do
        session = MB::Sound::Session.new(realtime: false)
        MB::Sound::Session.with_context(session: session) do
          MB::Sound.track(:a, MB::Sound.seq(MB::Sound::C4).n4.loop) { |c| c.tone.saw.reverb(:hall, mix: 1) }
          MB::Sound.track(:b, MB::Sound.seq(MB::Sound::C4).n4.loop) { |c| c.tone.saw.reverb(room_size: 0.4, decay: 1.5) }
          expect(session.knob_named(:"a/reverb/decay").latest_value).to be_within(0.1).of(7)
          expect(session.knob_named(:"b/reverb/decay").latest_value).to eq(1.5)
          MB::Sound.bg :a
          2.times { session.process_buffer }
          graph = session.player_graph(:a)
          MB::Sound.turn :"a/reverb/decay", 1
          4.times { session.process_buffer }
          expect(session.knob_named(:"a/reverb/decay").latest_value).to eq(1)
          expect(session.player_graph(:a)).to eq(graph)
        end
      ensure
        session.close
        MB::Sound.rewind
      end
    end

    it 'shortens the decay of high frequencies with damping' do
      irs = impulse(room_size: 0.4, decay: 0.6, damping: 0.7, mod: false, total: 36000)
      hi = MB::Sound::Filter::Cookbook.new(:highpass, 48000, 6000, quality: 0.7).process(irs[0].dup)
      lo = MB::Sound::Filter::Cookbook.new(:lowpass, 48000, 300, quality: 0.7).process(irs[0].dup)
      expect(rt60([hi])).to be < rt60([lo]) * 0.6
    end

    it 'keeps a mix: setting between dry and wet' do
      rev = 1.constant.reverb(:room, mix: 0.25)
      expect(rev.dry).to eq(0.75)
      expect(rev.wet).to eq(0.25) # (in place of the preset's own balance)
      old = 1.constant.reverb(:room, mix: 0.25, makeup: described_class::OldLevels::OWN)
      expect(old.wet).to be_within(1e-9).of(0.25 * -10.db) # (as before 2026-12-25: a share of the preset's wet)
    end

    # (delays-2, 2026-10-31: the maintainer's "Mix should just be a gain
    # control that can be adjusted with a knob, no rebuild needed")
    it 'reads mix, wet, dry, level, and predelay nodes every sample: the same samples at their constant values' do
      run = ->(**o) {
        src = (220.hz.saw * MB::Sound.adsr(0.01, 0.1, 0.5, 0.2, hold: 0.1)).and_then(MB::Sound.silence(0.05))
        rev = src.reverb(:hall, output_channels: 2, **o)
        bufs = Array.new(12) { rev.outputs.map { |c| c.sample(800).dup } }
        bufs.transpose.map { |b| SpecBuffers.join(b) }
      }
      [
        [{ mix: 0.25 }, { mix: 0.25.constant }],
        [{ wet: 0.5, dry: 0.75 }, { wet: 0.5.constant, dry: 0.75.constant }],
        [{ level: 0.5, mix: 0.75 }, { level: 0.5.constant, mix: 0.75 }],
        [{ predelay: 0.02 }, { predelay: 0.02.constant }],
      ].each do |a, b|
        expect(run.(**b)).to eq(run.(**a)), b.inspect
      end
      moving = run.(mix: MB::Sound::ArrayInput.new(data: [Numo::SFloat.linspace(0, 1, 9600)]))
      expect(moving).not_to eq(run.(mix: 0.5))
      expect((moving[0][0...100] - run.(mix: 0)[0][0...100]).abs.max).to be < 0.005 # (dry at the start: mix 0.01 by sample 100)
      expect((moving[0][9000...9600] - run.(mix: 1)[0][9000...9600]).abs.max).to be < 0.02 # (wet at the end)
    end
  end

  describe 'modulation' do
    it 'repeats from the seed and changes with it' do
      a = impulse(:hall, total: 9600, mod: :lush, diffusion_mod: :subtle)
      b = impulse(:hall, total: 9600, mod: :lush, diffusion_mod: :subtle)
      c = impulse(:hall, total: 9600, mod: :lush, diffusion_mod: :subtle, seed: 6)
      plain = impulse(:hall, total: 9600)
      expect(a).to eq(b)
      expect(a).not_to eq(c)
      expect(a).not_to eq(plain)
    end

    it 'moves its LFOs within -1..1 at the given rate' do
      rev = 0.constant.reverb(:room, mod: { depth: 0.001, rate: 2, shape: :sine, spread: 0 }, diffusion_mod: { depth: 0.0001, rate: 5, shape: :smooth })
      values = Array.new(100) { rev.sample(480); rev.network.lfo_values }
      fb = values.map { |d, f| f[0] }
      expect(fb.minmax).to all(be_between(-1, 1))
      expect(fb.max - fb.min).to be > 1.9
      # 2 Hz sine over 1 s: four zero crossings
      crossings = fb.each_cons(2).count { |a, b| (a <=> 0) != (b <=> 0) }
      expect(crossings).to be_between(3, 5)
      expect(values.flat_map(&:first).minmax).to all(be_between(-1, 1))
    end

    it 'swings gently with :chorus and wide with :seasick, and keeps :lofi\'s wobble (reverb-verdicts-1)' do
      m = described_class::MODULATION
      expect(m[:chorus]).to include(depth: 0.0004, rate: 1.5)
      expect(m[:seasick]).to include(depth: 0.015, rate: 0.6)
      lofi = ->(**o) { SpecBuffers.join(Array.new(20) { |i| (@r = 220.hz.at(0.3).reverb(:lofi, **o)) if i == 0; @r.sample(800).dup }) }
      expect(lofi.()).to eq(lofi.(mod: { depth: 0.002, rate: 1.5, shape: :sine, spread: 0.2 }, low_cut: true))
      # (a depth knob on :seasick reaches the preset's own depth)
      expect(0.constant.reverb(:room, mod: { preset: :seasick, depth: 0.015.constant }).network.config[:fdn_capacity])
        .to eq(0.constant.reverb(:room, mod: :seasick).network.config[:fdn_capacity])
    end

    it 'accepts presets, depths, Hashes, and nodes' do
      expect(0.constant.reverb(:room, mod: true).parameters[:modulation][:shape]).to eq(:smooth)
      expect(0.constant.reverb(:room, mod: 2.ms).network.kernel_config[:fdn_capacity].min).to be > 96
      expect { 0.constant.reverb(:room, mod: 0.001.constant).sample(10) }.not_to raise_error
      expect { 0.constant.reverb(:room, mod: { rate: 0.2.hz.lfo.at(1..2), depth: 1.ms, shape: :triangle }).sample(10) }.not_to raise_error
      expect { 0.constant.reverb(:room, mod: :wobbly) }.to raise_error(ArgumentError, /wobbly/)
      expect { 0.constant.reverb(:room, mod: { shape: :square }) }.to raise_error(ArgumentError, /square/)
      expect { 0.constant.reverb(:room, mod: { speed: 3 }) }.to raise_error(ArgumentError, /speed/)
    end
  end

  describe 'loop processing' do
    it 'holds the tail when frozen' do
      frozen = 0.constant.and_then(0.constant)
      src = MB::Sound::ArrayInput.new(data: [Numo::SFloat.new(48000).rand(-0.5, 0.5).tap { |v| v[4800..] = 0 }])
      rev = src.reverb(room_size: 0.3, decay: 0.3, freeze: (MB::Sound.silence(0.1).and_then(1.constant)), mod: false, extra_time: 0)
      out = Array.new(100) { rev.sample(480).dup }
      late = out[80..].map { |b| (b**2).sum }.sum
      mid = out[40...60].map { |b| (b**2).sum }.sum
      expect(late).to be_within(mid * 0.2).of(mid)
      expect(late).to be > 1e-3
      expect(frozen).to be_a(MB::Sound::GraphNode)
    end

    it 'adds energy an octave up with shimmer' do
      tone = 440.hz.at(0.5).until(0.2).and_then(MB::Sound.silence(2))
      plain = tone.reverb(room_size: 0.5, decay: 2, damping: 0, mod: false, dry: 0, extra_time: 2)
      tone2 = 440.hz.at(0.5).until(0.2).and_then(MB::Sound.silence(2))
      shim = tone2.reverb(room_size: 0.5, decay: 2, damping: 0, mod: false, dry: 0, extra_time: 2, shimmer: 0.8)
      a = Array.new(60) { plain.sample(800).dup }[30..].reduce(&:concatenate)
      b = Array.new(60) { shim.sample(800).dup }[30..].reduce(&:concatenate)
      band = ->(x, f) {
        w = 0.5 - 0.5 * Numo::NMath.cos(Numo::SFloat.new(x.length).seq * (2 * Math::PI / x.length))
        s = MB::Sound.real_fft(x * w).abs
        bin = (f * x.length / 48000.0).round
        s[(bin - 20)..(bin + 20)].max
      }
      expect(band.(b, 880) / band.(b, 440)).to be > 10 * band.(a, 880) / band.(a, 440)
    end

    it 'saturates loud tails with drive and leaves quiet ones alone' do
      quiet = impulse(room_size: 0.3, decay: 0.5, mod: false, total: 4800)
      driven = impulse(room_size: 0.3, decay: 0.5, mod: false, total: 4800, drive: 2)
      expect((driven[0] - quiet[0]).abs.max).to be < quiet[0].abs.max * 0.05

      loud = impulse(room_size: 0.3, decay: 0.5, mod: false, total: 4800, wet: 1).map { |c| c }
      expect(loud[0].abs.max).to be > 0
    end

    it 'raises for damping with a lowpass and unknown options' do
      expect { 1.constant.reverb(damping: 0.5, lowpass: 300) }.to raise_error(ArgumentError, /damping or a lowpass/)
      expect { 1.constant.reverb(:hall, roomsize: 0.5) }.to raise_error(ArgumentError, /roomsize/)
      expect { 1.constant.reverb(:cathedral) }.to raise_error(ArgumentError, /cathedral/)
      expect { 1.constant.reverb(room_size: 1.5) }.to raise_error(ArgumentError, /Room size/)
      expect { 1.constant.reverb(:hall, drive: 1, drive_mode: :fuzz) }.to raise_error(ArgumentError, /fuzz/)
    end

    it 'returns nil when a parameter node ends' do
      rev = 0.constant.reverb(:room, lowpass: 1000.constant.until(0.01))
      expect(Array.new(5) { rev.sample(480) }.last).to be_nil
    end
  end

  describe 'frequency shifters (reverb-shift-1)' do
    # Energy per second (dB) of a wet render of +secs+ seconds.
    def energy_per_second(rev, secs)
      Array.new(secs) {
        e = 0.0
        60.times { b = rev.sample(800); e += (Numo::DFloat.cast(b)**2).sum }
        10 * Math.log10(e + 1e-30)
      }
    end

    # Energy (dB) of +x+ between +lo+ and +hi+ Hz (a Hann-windowed FFT).
    def band_db(x, lo, hi)
      n = x.length
      w = Numo::DFloat.new(n).seq.map { |i| 0.5 - 0.5 * Math.cos(2 * Math::PI * i / n) }
      sp = MB::Sound.real_fft(x * w).abs**2
      df = 48000.0 / n
      10 * Math.log10(sp[(lo / df).ceil..[(hi / df).floor, sp.length - 1].min].sum / n + 1e-30)
    end

    it 'is off at 0: a number, a node held at 0, or no shift give the same samples for every preset' do
      described_class.preset_names.reject { |p| described_class.preset_settings(p)[:shift] }.each do |preset|
        ref = impulse(preset, total: 6000, outputs: 2)
        expect(impulse(preset, total: 6000, outputs: 2, shift: 0, diffusion_shift: 0)).to eq(ref), preset.inspect
        expect(impulse(preset, total: 6000, outputs: 2, shift: 0.constant, diffusion_shift: 0.constant, block: 333)).to eq(ref), preset.inspect
      end
    end

    it 'gives identical samples at every buffer size with shifts moving through 0' do
      build = -> { { shift: 7.hz.lfo.at(-300..300), diffusion_shift: 0.0.constant.until(0.05).and_then(400.constant), mod: :lush } }
      ref = impulse(:room, block: 800, total: 9000, outputs: 2, **build.())
      expect(ref[0].abs.max).to be > 0.0001
      [1, 367, 9000].each do |block|
        expect(impulse(:room, block: block, total: 9000, outputs: 2, **build.())).to eq(ref), "buffer size #{block} differs"
      end
    end

    it 'sounds the same in C and in the Ruby mirror' do
      params = { room_size: 0.1, decay: 0.2, channels: 4, stages: 2, shift: 0.0.constant.until(0.005).and_then(90.constant), diffusion_shift: [40, -12, 3], freeze: 0.3 }
      c = impulse(total: 1200, outputs: 2, **params)
      params[:shift] = 0.0.constant.until(0.005).and_then(90.constant)
      r = MB::Sound::Kernels.with(reverb_network: :ruby) { impulse(total: 1200, outputs: 2, **params) }
      expect(r).to eq(c)
    end

    it 'keeps the decay time within 10% and decays with shifts from 0.5 to 40 Hz' do
      plain = rt60(impulse(room_size: 0.4, decay: 1.0, total: 72000, outputs: 2))
      [0.5, 2, 40].each do |hz|
        t = rt60(impulse(room_size: 0.4, decay: 1.0, total: 72000, outputs: 2, shift: hz))
        expect(t).to be_within(plain * 0.1).of(plain), "#{hz} Hz: #{t} vs #{plain}"
      end
    end

    it 'breaks up the ringing modes of a small metallic room' do
      ring = ->(hz) {
        MB::Sound::Analysis::ImpulseResponse.new(impulse(room_size: 0.1, decay: 2.5, damping: 0.05, mod: false, shift: hz, total: 4 * 48000, outputs: 2)).tail_flatness
      }
      plain = ring.(0)
      shifted = ring.(2)
      expect(shifted[0]).to be > 5 * plain[0]
      expect(shifted[1]).to be > 5 * plain[1]
    end

    it 'holds frozen shifted tails steady for 30 s (reverb-shift-2)' do
      [[:hall, { shift: 2 }], [:hall, { shift: 28..52 }], [:hall, { shift: -39..-21 }], [nil, { room_size: 0.1, decay: 1, shift: 300 }]].each do |preset, opts|
        src = MB::Sound.noise(seed: 3).at(0.5).until(0.5)
        frozen = src.reverb(preset, dry: 0, wet: 1, extra_time: 40, freeze: 0.constant.until(1.0).and_then(1.constant), **opts)
        e = energy_per_second(frozen, 30)
        # (2 s in: the input has gone; every later second within 1 dB of
        # the third: "Frozen should mean infinite".  Before the drains and
        # guard a frozen :hall at 2 Hz grew 50 dB in 30 s; before the hold
        # it faded about 0.15 dB a second; a per-line hold, tried first,
        # grew 25 dB in 20 s)
        e[2..].each { |v| expect(v).to be_within(1.0).of(e[2]), "#{preset.inspect} #{opts}: #{e.map { |x| x.round(1) }}" }
      end
    end

    it 'keeps the sound of a frozen shifted tail with low_cut:, not only its level (reverb-shift-4)' do
      # (the lows kept in freeze were added back after the shifter, whose
      # output is an allpass of its input: the sum swelled near the
      # crossover, the guard and hold turned the rest down, and 150-1000 Hz
      # fell 17 dB within 3 s of freezing while the lows rose 44)
      [[:hall, 2], [:hall, 14..26], [:spin, nil]].each do |preset, shift|
        bands = ->(low_cut) {
          saws = (220.hz.saw + 277.18.hz.saw + 329.63.hz.saw).at(0.1).until(1.5)
          rev = saws.reverb(preset, dry: 0, wet: 1, extra_time: 10, freeze: 0.constant.until(2.0).and_then(1.constant), low_cut: low_cut, **{ shift: shift }.compact)
          x = Numo::DFloat.cast(SpecBuffers.join(Array.new(420) { rev.sample(800).dup }))
          [96000, 288000].map { |at| [band_db(x[at...(at + 48000)], 20, 150), band_db(x[at...(at + 48000)], 150, 1000), band_db(x[at...(at + 48000)], 150, 8000)] }
        }
        early, late = bands.(80)
        _, uncut = bands.(false)
        expect(late[2]).to be_within(3).of(early[2]), "#{preset} #{shift}: #{early} to #{late}"
        expect(late[0]).to be < late[2] - 15, "#{preset} #{shift}: #{late}"
        expect(late[1]).to be_within(6).of(uncut[1]), "#{preset} #{shift}: #{late}, uncut #{uncut}"
      end
    end

    it 'takes a new level for each freeze: an earlier loud one leaves no trace (reverb-shift-4)' do
      # One gate on freeze and shift, 1-2 s and again from 5 s, when the tail
      # is about 125 dB down: a reference left over from the first freeze
      # pulled the second up to -19 dB
      gate = ->(on) { 0.constant.until(1.0).and_then(on.constant.until(1.0)).and_then(0.constant.until(3.0)).and_then(on.constant) }
      rev = MB::Sound.noise(seed: 3).at(0.5).until(1.5).reverb(room_size: 0.4, decay: 1.5, dry: 0, wet: 1, extra_time: 20, freeze: gate.(1), shift: gate.(2))
      e = energy_per_second(rev, 14)
      expect(e[1]).to be > 0
      expect(e[6..].max).to be < e[4] - 20, e.map { |v| v.round(1) }.inspect
    end

    it 'cuts the bass while shifting when asked: no kick cancelling itself, no rumble from shifting down (reverb-shift-2/-3)' do
      # (120 bpm: a kick every 0.5 s)
      kick = -> { MB::Sound.tr808(MB::Sound.grid(16, kick: 'x...x...x...x...').loop).until(2.bars) }
      # The kick's 30-120 Hz level in the 200 ms after each beat, through
      # the small metallic room at mix 0.5: shifted +/- 2 Hz without the
      # cut, the reverb's lows beat against the kick and themselves, and
      # beats differ by 9.5 dB; cut at 150 Hz, by 1.5 dB (unshifted: 0.2;
      # measured over 16 beats)
      spread = ->(**opts) {
        rev = kick.().reverb(room_size: 0.1, decay: 2.5, damping: 0.05, mod: false, shift: 2, mix: 0.5, **opts)
        x = Numo::DFloat.cast(SpecBuffers.join(Array.new(270) { rev.sample(800).dup }))
        lv = (1...8).map { |k| band_db(x[(k * 24000)...(k * 24000 + 9600)], 30, 120) }
        lv.max - lv.min
      }
      expect(spread.()).to be > 5
      expect(spread.(shift_low_cut: 150)).to be < 2.5

      # Shifted down 30 Hz, energy below 0 Hz folds back up and stays
      # between 0 and 30 Hz: without the cut 83% of the wet tail was 10-40
      # Hz rumble (here, 10-40 Hz against everything above 10 Hz: above
      # -3 dB without the cut, -5.2 dB at 100 Hz, under -8 dB at 150 Hz)
      rumble = ->(**opts) {
        rev = kick.().reverb(:hall, shift: -39..-21, dry: 0, wet: 1, **opts)
        x = Numo::DFloat.cast(SpecBuffers.join(Array.new(240) { rev.sample(800).dup }))
        band_db(x, 10, 40) - band_db(x, 10, 24000)
      }
      expect(rumble.()).to be > -3
      expect(rumble.(shift_low_cut: true)).to be < -4
      expect(rumble.(shift_low_cut: 150)).to be < -8
    end

    it 'moves energy up and down with :rise and :fall' do
      centroid = ->(preset) {
        tone = 440.hz.at(0.5).until(0.3).and_then(MB::Sound.silence(4))
        rev = tone.reverb(preset, dry: 0, wet: 1, extra_time: 0)
        x = Array.new(240) { rev.sample(800).dup }[120..].reduce(&:concatenate)
        s = MB::Sound.real_fft(x).abs**2
        f = Numo::DFloat.new(s.length).seq * 48000.0 / x.length
        (s * f).sum / s.sum
      }
      plain = centroid.(:hall)
      expect(centroid.(:rise)).to be > plain
      expect(centroid.(:fall)).to be < centroid.(:rise)
    end

    # The feedback lines' shifts in Hz in line order (numbers only), or the
    # diffusion lines', stage by stage.
    def line_shifts(rev, group = nil)
      sh = rev.network.instance_variable_get(:@shift)
      from, scales, amounts = group ? [sh.diffusion_from, sh.diffusion_scales, sh.diffusion_amounts] : [sh.from, sh.scales, sh.amounts]
      from.zip(scales).map { |f, s| amounts[f] * s }
    end

    it 'spreads a number in +/- pairs around it (sum 0, mean magnitude the number)' do
      both = line_shifts(0.constant.reverb(:hall, shift: 2))
      expect(both.sum).to eq(0)
      expect(both.map(&:abs).sum / both.length).to be_within(1e-12).of(2)
      expect(both.map(&:abs).minmax).to eq([1.4, 2.6])
      expect(line_shifts(0.constant.reverb(:hall, shift: 2.hz))).to eq(both)
      # (which line gets which is part of a seed's sound: the hall he picked)
      expect(both.map { |v| v.round(3) }).to eq([2.2, -2.6, 1.8, -1.4, -2.2, -1.8, 1.4, 2.6])
      expect(described_class.preset_settings(:spin)[:shift]).to eq(0.7)
      expect(line_shifts(0.constant.reverb(:hall, diffusion_shift: 2), :diffusion).each_slice(both.length).map(&:sum)).to all(eq(0))
    end

    it 'spreads the lines evenly across a Range, ends included, shuffled (reverb-shift-4)' do
      [[15..25, 15, 25], [-25..-15, -25, -15], [-2..2, -2, 2], [-1..25, -1, 25], [2.hz..5.hz, 2, 5], [0..0, 0, 0]].each do |range, lo, hi|
        [[:shift, nil], [:diffusion_shift, :diffusion]].each do |key, group|
          rev = 0.constant.reverb(:hall, key => range)
          n = rev.network.config[:lines]
          line_shifts(rev, group).each_slice(n) do |lines|
            want = Array.new(n) { |i| lo + (hi - lo) * i / (n - 1.0) }
            lines.sort.zip(want).each { |a, w| expect(a).to be_within(1e-9).of(w), "#{key}: #{range}: #{lines}" }
          end
        end
      end
      up = line_shifts(0.constant.reverb(:hall, shift: 14..26))
      expect(up).not_to eq(up.sort)
      # (down is up mirrored line for line, and either end may come first)
      expect(line_shifts(0.constant.reverb(:hall, shift: -26..-14))).to eq(up.map(&:-@))
      expect(line_shifts(0.constant.reverb(:hall, shift: 26..14))).to eq(up)
      expect(line_shifts(0.constant.reverb(:hall, shift: 2..-2))).to eq(line_shifts(0.constant.reverb(:hall, shift: -2..2)))
      expect(line_shifts(0.constant.reverb(:hall, shift: MB::Sound::C2..MB::Sound::C3)).minmax.map { |v| v.round(6) }).to eq([MB::Sound::C2.frequency.round(6), MB::Sound::C3.frequency.round(6)])
      # A range isn't a number's pairs
      expect(line_shifts(0.constant.reverb(:hall, shift: -2..2)).map(&:abs).min).to be < 0.7
      # One line takes the middle
      expect(line_shifts(0.constant.reverb(:hall, channels: 1, stages: 0, shift: 15..25))).to eq([20.0])
    end

    it 'gives the lines an Array of amounts in order, repeating (reverb-shift-4)' do
      n = 0.constant.reverb(:hall).network.config[:lines]
      expect(line_shifts(0.constant.reverb(:hall, shift: [2, -2]))).to eq([2.0, -2.0] * (n / 2))
      expect(line_shifts(0.constant.reverb(:hall, shift: [20]))).to eq([20.0] * n)
      expect(line_shifts(0.constant.reverb(:hall, shift: [1, 0, -3.hz.frequency]))).to eq([1.0, 0.0, -3.0].cycle.first(n))
      full = Array.new(n) { |i| i - 3.5 }
      expect(line_shifts(0.constant.reverb(:hall, shift: full))).to eq(full)
      # (each diffusion stage starts the Array over)
      rev = 0.constant.reverb(:hall, diffusion_shift: [5, -4, 3])
      expect(line_shifts(rev, :diffusion)).to eq([5.0, -4.0, 3.0].cycle.first(n) * rev.network.config[:stages])

      expect { 0.constant.reverb(:hall, shift: [1] * (n + 2)) }.to raise_error(ArgumentError, /shift: has #{n + 2} amounts for #{n} feedback lines/)
      expect { 0.constant.reverb(:hall, diffusion_shift: [1] * (n + 1)) }.to raise_error(ArgumentError, /diffusion_shift: has #{n + 1} amounts for #{n} lines in each diffusion stage/)
      expect { 0.constant.reverb(:hall, shift: []) }.to raise_error(ArgumentError, /at least one/)
      expect { 0.constant.reverb(:hall, shift: [1, 'fast']) }.to raise_error(ArgumentError, /shift/)
      expect { 0.constant.reverb(:hall, shift: [1, 2..3]) }.to raise_error(ArgumentError, /shift/)
    end

    it 'moves an Array\'s nodes live, each on its own lines, at every buffer size (reverb-shift-4)' do
      build = -> { { shift: [7.hz.lfo.at(-300..300), 0, -40], diffusion_shift: [3, 0.0.constant.until(0.05).and_then(400.constant)] } }
      rev = 0.constant.reverb(:room, **build.())
      expect(rev.sources.keys).to include(:shift_1, :diffusion_shift_2)
      ref = impulse(:room, block: 800, total: 9000, outputs: 2, **build.())
      expect(ref[0].abs.max).to be > 0.0001
      [1, 367].each { |block| expect(impulse(:room, block: block, total: 9000, outputs: 2, **build.())).to eq(ref), "buffer size #{block} differs" }
      # A node held at the number sounds as the number
      expect(impulse(:room, total: 6000, outputs: 2, shift: [0.7.constant, -2.3], diffusion_shift: 0.1.constant)).to eq(impulse(:room, total: 6000, outputs: 2, shift: [0.7, -2.3], diffusion_shift: 0.1))
    end

    it 'is off with every line at 0 in a Range or an Array (reverb-shift-4)' do
      ref = impulse(:hall, total: 6000, outputs: 2)
      [{ shift: 0..0 }, { shift: [0, 0.0] }, { shift: [0.constant, 0], diffusion_shift: [0] }].each do |o|
        expect(impulse(:hall, total: 6000, outputs: 2, **o)).to eq(ref), o.inspect
      end
    end

    it 'keeps the network\'s state when the amounts change but not their form (reverb-shift-4)' do
      rev = ->(**o) { 0.constant.reverb(:hall, **o) }
      [[2, 5], [14..26, -3..9], [[2, -2], [5, 0]]].each { |a, b| expect(rev.(shift: b).carry_fits?(rev.(shift: a))).to be(true), "#{a} to #{b}" }
      expect(rev.(shift: [2]).carry_fits?(rev.(shift: 2))).to be(false)
    end

    it 'prints and loads a Range and an Array as written (reverb-shift-4)' do
      [
        '220.hz.saw.reverb(:hall, shift: 15..25)', '220.hz.saw.reverb(:hall, shift: -25..-15, diffusion_shift: -2..2)', '220.hz.saw.reverb(:hall, shift: 2.5.hz..5.hz)',
        '220.hz.saw.reverb(:hall, shift: [2, -2])', '220.hz.saw.reverb(:hall, shift: [20], diffusion_shift: [3, 0, -1.5])',
        '220.hz.saw.reverb(:hall, shift: [0.2.hz.lfo.at(-3..3), -2])', '220.hz.saw.reverb(:hall, low_cut: true)', '220.hz.saw.reverb(:hall, input_low_cut: true)',
      ].each do |code|
        node = MB::Sound.instance_eval(code)
        expect(node.to_ruby.strip).to end_with(code)
        loaded = MB::Sound::GraphIO.load(MB::Sound::GraphIO.dump(node))
        expect(loaded.to_ruby).to eq(node.to_ruby)
      end
    end

    it 'takes the DC drain as true, a cutoff, or false' do
      drain = ->(v) { 0.constant.reverb(:hall, shift: 1, shift_dc_block: v).network.config[:shift_drain] }
      expect(drain.(true)).to eq(MB::Sound::GraphNode::FrequencyShifter::DC_CUTOFF)
      expect(drain.(20)).to eq(20.0)
      expect(drain.(false)).to eq(0.0)
    end

    it 'raises for bad shift settings' do
      expect { 0.constant.reverb(:hall, shift: 'fast') }.to raise_error(ArgumentError, /shift/)
      expect { 0.constant.reverb(:hall, shift: 15..) }.to raise_error(ArgumentError, /both ends/)
      expect { 0.constant.reverb(:hall, shift: ..15) }.to raise_error(ArgumentError, /both ends/)
      expect { 0.constant.reverb(:hall, shift: 0.1.hz.lfo..0.2.hz.lfo) }.to raise_error(ArgumentError, /both ends.*Array/)
      expect { 0.constant.reverb(:hall, shift: 0..Float::INFINITY) }.to raise_error(ArgumentError, /both ends/)
      expect { 0.constant.reverb(:hall, shift: 'a'..'c') }.to raise_error(ArgumentError, /both ends/)
      expect { 0.constant.reverb(:hall, shift: 1, shift_direction: :up) }.to raise_error(ArgumentError, /shift_direction/)
      expect { 0.constant.reverb(:hall, shift: 1, shift_dc_block: -3) }.to raise_error(ArgumentError, /dc_block/)
      expect { 0.constant.reverb(:hall, shift: 1, shift_low_cut: -3) }.to raise_error(ArgumentError, /shift_low_cut/)
      expect { 0.constant.reverb(:hall, shift: 1, shift_low_cut: 'deep') }.to raise_error(ArgumentError, /shift_low_cut/)
    end

    it 'cuts the lows in every pass with low_cut:, so a modulated room stops swelling on a bass tone (reverb-shift-3)' do
      # A 52 Hz sine into the small undamped room with mod: :lush: the slow
      # random LFOs sweep the low modes across the tone, and the 30-120 Hz
      # level swells 8 dB over 1-8 s (unmodulated it holds within 0.3 dB);
      # a 12 dB/octave low cut in the loop holds it within about 3 dB
      swing = ->(**opts) {
        rev = 52.hz.at(0.3).until(8).reverb(room_size: 0.1, decay: 2.5, damping: 0.05, mod: :lush, dry: 0, wet: 1, **opts)
        x = Numo::DFloat.cast(SpecBuffers.join(Array.new(480) { rev.sample(800).dup }))
        lv = (4...32).map { |k| band_db(x[(k * 12000)...((k + 1) * 12000)], 30, 120) }
        lv.max - lv.min
      }
      expect(swing.(low_cut: false)).to be > 7
      expect(swing.(low_cut: true)).to be < 4
      # (built into :lush since reverb-cut-1)
      expect(swing.()).to be < 4
    end

    it 'cuts at 80 Hz by default with the deep modulations, unless told otherwise (reverb-cut-1)' do
      cfg = ->(preset = :hall, **o) { 0.constant.reverb(preset, **o).network.config.values_at(:shift_low, :low_always) }
      cut = cfg.(low_cut: 80)
      expect(cut[1]).to be(true)
      %i[lush chorus seasick].each do |m|
        expect(cfg.(mod: m)).to eq(cut), m.inspect
        expect(cfg.(mod: { preset: m, depth: 0.0005 })).to eq(cut), m.inspect
        expect(cfg.(mod: m, low_cut: false)).to eq([[], false]), m.inspect
        expect(cfg.(mod: m, low_cut: 150)).to eq(cfg.(low_cut: 150)), m.inspect
        # (a reverb runs one cut: the one asked for)
        expect(cfg.(mod: m, shift: 2, shift_low_cut: true)).to eq(cfg.(shift: 2, shift_low_cut: true)), m.inspect
        [false, 0, 0.0, 0.hz].each { |none| expect(cfg.(mod: m, shift_low_cut: none)).to eq(cut), "#{m} #{none.inspect}" }
        # (the table's own entry is a Hash without a name: no cut, as before)
        expect(cfg.(mod: described_class::MODULATION[m])).to eq([[], false]), m.inspect
        expect { cfg.(mod: m, low_cut: true, shift_low_cut: true) }.to raise_error(ArgumentError, /not both/)
      end
      [{}, { mod: true }, { mod: false }, { mod: :subtle }, { mod: 0.001 }, { mod: { depth: 0.001 } }, { mod: 0.001.constant }, { diffusion_mod: :lush }].each do |o|
        expect(cfg.(**o)).to eq([[], false]), o.inspect
      end
      expect(described_class.preset_names.select { |n| cfg.(n)[1] }).to contain_exactly(:shimmer, :lofi, :drone)
    end

    it 'takes the bass cut in Hz, as a Pitch, or true, and has none without a deep modulation (reverb-shift-2/-3)' do
      low = ->(v) { 0.constant.reverb(:hall, shift: 1, shift_low_cut: v).network.config[:shift_low] }
      # (opt-in since reverb-shift-3; true is 100 Hz while shifting, 80 Hz always)
      expect(0.constant.reverb(:hall, shift: 1).network.config[:shift_low]).to eq([])
      expect(low.(true)).to eq(low.(100))
      expect(low.(false)).to eq([])
      expect(low.(0)).to eq([])
      expect(low.(110.hz)).to eq(low.(110))
      expect(low.(110)).not_to eq(low.(150))
      cfg = ->(**o) { 0.constant.reverb(:hall, **o).network.config.values_at(:shift_low, :low_always) }
      expect(cfg.()).to eq([[], false])
      expect(cfg.(low_cut: true)).to eq([low.(80), true])
      expect(cfg.(low_cut: 110.hz)).to eq([low.(110), true])
      expect { cfg.(low_cut: 80, shift_low_cut: 100) }.to raise_error(ArgumentError, /not both/)
      expect { cfg.(low_cut: -1) }.to raise_error(ArgumentError, /low_cut/)
    end

    it 'keeps the bass out of the reverb with input_low_cut:, the dry sound untouched (reverb-verdicts-1)' do
      drums = -> { MB::Sound.with_seed(1) { MB::Sound.noise(seed: 3).at(0.1) + 55.hz.at(0.3) }.until(0.3) }
      room = { room_size: 0.1, decay: 0.5, mod: :seasick, seed: 2, extra_time: 0.5 }
      all = ->(node, block) { SpecBuffers.join(Array.new(40_000 / block) { node.sample(block)&.dup }.compact) }
      # (the form he picked, before the option)
      by_hand = drums.().filter(:highpass, cutoff: 150, quality: 0.7).reverb(**room, dry: 0, wet: 1)
      cut = drums.().reverb(**room, input_low_cut: true, dry: 0, wet: 1)
      ref = all.(by_hand, 800)
      wet = all.(cut, 800)
      expect(wet.length).to eq(ref.length)
      # (up to the input's end, where the hand-made filter stops instead of
      # ringing into the silence)
      expect((wet - ref)[0...14_400].abs.max).to be < 1e-6
      expect(ref[0...14_400].abs.max).to be > 0.01
      expect(all.(drums.().reverb(**room, input_low_cut: 150.hz, dry: 0, wet: 1), 125)).to eq(wet)
      expect(all.(drums.().reverb(**room, input_low_cut: true, dry: 1, wet: 0), 800)).to eq(all.(drums.().reverb(**room, dry: 1, wet: 0), 800))
      expect(all.(drums.().reverb(**room, input_low_cut: false), 800)).to eq(all.(drums.().reverb(**room), 800))
      # (past Nyquist it stops short of it, as low_cut: does)
      expect(drums.().reverb(:hall, input_low_cut: 30_000, dry: 0).input_cuts[0].sample(800).abs.max).to be_between(1e-4, 0.1)
      expect { drums.().reverb(:hall, input_low_cut: -1) }.to raise_error(ArgumentError, /input_low_cut/)
    end

    it 'keeps a kick\'s bass and the loop\'s rumble down with both cuts at every form of shift (reverb-verdicts-1)' do
      low = ->(**o) {
        kicks = 55.hz.at(0.5).adsr(0.001, 0.2, 0, 0.05, hold: 0.25).and_then(MB::Sound.silence(0.25))
        rev = kicks.reverb(room_size: 0.1, decay: 2.5, damping: 0.05, mod: false, dry: 0, wet: 1, extra_time: 3, **o)
        x = Numo::DFloat.cast(SpecBuffers.join(Array.new(150) { rev.sample(800).dup }))
        [band_db(x, 20, 120), band_db(x, 10, 45)]
      }
      [2, -4..4, [1, -3, 2, -4, 3, -1, 4, -2], [2, -2], 15..25, -25..-15].each do |shift|
        bass, rumble = low.(shift: shift).zip(low.(shift: shift, low_cut: true, input_low_cut: true)).map { |bare, cut| bare - cut }
        expect(bass).to be > 12, "#{shift.inspect}: #{bass}"
        expect(rumble).to be > 12, "#{shift.inspect}: #{rumble}"
      end
    end

    it 'keeps its state across a rebuild with input_low_cut: at another cutoff, and starts fresh when the cut comes or goes' do
      rev = ->(v) { 100.hz.at(0.5).reverb(:hall, input_low_cut: v) }
      a = rev.(150)
      a.sample(800)
      b = rev.(200)
      expect(b.carry_fits?(a)).to be(true)
      state = a.input_cuts[0].base_filter
      b.carry_adopt(a)
      expect(b.input_cuts[0].base_filter).to equal(state)
      expect(b.sample(800).abs.max).to be > 0
      expect(rev.(false).carry_fits?(a)).to be(false)
      expect(a.carry_fits?(rev.(false))).to be(false)
    end

    it 'lists shift nodes as sources' do
      lfo = 0.2.hz.lfo.at(0..3)
      rev = 0.constant.reverb(:hall, shift: lfo)
      expect(rev.sources.keys).to include(:shift)
    end
  end

  describe 'shimmer_mode: :spectral (reverb-shimmer-1)' do
    let(:room) { { mod: false, seed: 3, dry: 0, wet: 1, extra_time: 0 } }

    def band_db(x, lo, hi)
      n = x.length
      p = Numo::Pocketfft.rfft(x * (0.5 - 0.5 * Numo::NMath.cos(Numo::DFloat.new(n).seq * 2 * Math::PI / n))).abs**2
      10 * Math.log10(p[(lo * n / 48000.0).ceil..(hi * n / 48000.0).floor].sum / n / n + 1e-20)
    end

    def rendered(node, seconds, block = 800)
      Numo::DFloat.cast(SpecBuffers.join(Array.new((seconds * 48000 / block).to_i) { node.sample(block).dup }))
    end

    it 'plays the octaves in tune, where the grains play the notes beside them' do
      level = ->(hz, **o) {
        x = rendered(337.hz.at(0.1).reverb(:shimmer, **room, **o), 4)[96_000..]
        [band_db(x, hz * 2 - 3, hz * 2 + 3), band_db(x, hz * 2 - 25, hz * 2 - 10)]
      }
      note, beside = level.(337, shimmer_mode: :spectral, shimmer: 0.7)
      expect(note).to be > beside + 25
      note, beside = level.(337, shimmer_mode: :grains)
      expect(note).to be < beside - 10
    end

    it 'is silent about octaves at 0 and takes a node for the amount, the same samples as its number at any buffer size' do
      rev = ->(**o) { 220.hz.saw.at(0.1).reverb(:shimmer, **room, **o) }
      expect(rendered(rev.(shimmer: 0, shimmer_mode: :spectral), 0.5)).to eq(rendered(rev.(shimmer: 0), 0.5))
      ref = rendered(rev.(shimmer: 0.5, shimmer_mode: :spectral), 1.5)
      moved = rev.(shimmer: 0.5.constant, shimmer_mode: :spectral)
      expect(moved.sources.keys).to include(:shimmer)
      expect((rendered(moved, 1.5) - ref).abs.max).to be < 1e-5
      expect((rendered(rev.(shimmer: 0.5, shimmer_mode: :spectral), 1.5, 125) - ref).abs.max).to be < 1e-5
      expect((ref - rendered(rev.(shimmer: 0), 1.5)).abs.max).to be > 1e-3
    end

    it 'is the :shimmer preset (octaves at 0.7) unless the grains\' window is given, and documents saved before keep the grains' do
      rev = ->(**o) { rendered(220.hz.saw.at(0.1).reverb(:shimmer, **room, **o), 1) }
      expect(rev.()).to eq(rev.(shimmer: 0.7, shimmer_mode: :spectral))
      old = described_class::OLD_SHIMMER
      expect(rev.(shimmer_window: 0.05)).to eq(rev.(shimmer: 0.7, shimmer_mode: :grains))
      io = MB::Sound::GraphIO
      first = io::FORMATS.key(:spectral_shimmer)
      load = ->(version, call) { io.load("graph #{version}, name: \"s\"\ninputs :input\ninput.#{call}\n", inputs: { input: 220.hz.saw.at(0.1) }) }
      play = ->(node) { rendered(node, 1) }
      before = load.(first - 1, 'reverb(:shimmer, mix: 0.4)')
      expect(play.(before)).to eq(play.(220.hz.saw.at(0.1).reverb(:shimmer, mix: 0.4, makeup: described_class::OldLevels::OWN, **old)))
      expect(io.dump(before)).to include('reverb(:shimmer, mix: 0.4, shimmer: 0.5, shimmer_mode: :grains)').and match(/reverbs: 49$/)
      expect(io.dump(load.(first - 1, 'reverb(:shimmer, shimmer: 0.2)'))).to include('reverb(:shimmer, shimmer: 0.2, shimmer_mode: :grains)').and match(/reverbs: 49$/)
      expect(io.dump(load.(first, 'reverb(:shimmer, mix: 0.4)'))).to include('reverb(:shimmer, mix: 0.4')
      up = MB::Sound::Library::FileLoader.upgrade("library 7\neffect(:x) { |s| s.reverb(:shimmer, mix: 0.2) }\n", 7)
      expect(up).to include('s.reverb(:shimmer, mix: 0.2, shimmer: 0.5, shimmer_mode: :grains, level: ').and start_with("library #{MB::Sound::Library::FORMAT}")
      # (an entry has no place for settings: the load says how to have the old)
      set = ->(version) {
        text = "graph #{version}, name: \"s\", kind: :set\n\ntrack :a, seq(A3).n1.loop, fx: L.fx.shimmer do |c|\n  c.hz.sine\nend\n"
        MB::Sound::Session.with_context(session: MB::Sound::Session.new) { io.load(text) }
      }
      expect { set.(first - 1) }.to output(/L\.fx\.shimmer makes its octaves once now.*reverb\(:shimmer, shimmer: 0\.5, shimmer_mode: :grains\)/).to_stdout
      expect { set.(first) }.not_to output(/octaves/).to_stdout
    end

    it 'ends on the sample where the reverb without a shimmer ends, mono and stereo' do
      [->(s) { s }, ->(s) { s.stereo }].each do |form|
        lengths = [{ shimmer: 0 }, { shimmer: 0.5, shimmer_mode: :spectral }].map { |o|
          out = form.(220.hz.at(0.1).until(0.31)).reverb(:shimmer, **room, extra_time: 0.123, **o)
          total = 0
          while (b = out.outputs.map { |c| c.sample(800) }[0]) && !b.empty?
            total += b.length
          end
          total
        }
        expect(lengths[1]).to eq(lengths[0])
      end
    end

    it 'keeps its sound across a rebuild, and prints and loads as written' do
      rev = -> { stereo = 220.hz.at(0.1).stereo; stereo.reverb(:hall, shimmer: 0.5, shimmer_mode: :spectral) }
      owner = ->(r) { r.outputs[0].sources[:reverb] }
      play = ->(r) { r.outputs.map { |c| c.sample(800).dup } }
      a = rev.()
      steady = rev.()
      60.times { play.(a); play.(steady) }
      b = rev.()
      # (the oscillator goes on too, as Session::Carry's snapshot does)
      play_silent = ->(r) { 60.times { r.outputs.each { |c| c.sample(800) } } }
      expect(owner.(b).shimmer_nodes.length).to eq(8) # (two inputs, two shifts, a shifter and a delay each)
      expect(owner.(b).carry_fits?(owner.(a))).to be(true)
      # (a shimmer added keeps the tail; one taken away starts over)
      plain = -> { 220.hz.at(0.1).stereo.reverb(:hall) }
      expect(owner.(plain.()).carry_fits?(owner.(a))).to be(false)
      ringing = plain.()
      60.times { play.(ringing) }
      added = rev.()
      expect(owner.(added).carry_fits?(owner.(ringing))).to be(true)
      owner.(added).carry_adopt(owner.(ringing))
      expect(owner.(added).network.position).to eq(48_000)
      play_silent.(b) # (its input at the old one's place)
      owner.(b).carry_adopt(owner.(a))
      play.(b).zip(play.(steady)).each { |x, y| expect((x - y).abs.max).to be < 1e-5 }
      code = '220.hz.saw.reverb(:shimmer, shimmer: 0.7, shimmer_mode: :spectral)'
      expect(MB::Sound.instance_eval(code).to_ruby.strip).to end_with(code)
      expect { 0.constant.reverb(:shimmer, shimmer_mode: :spectral, shimmer_pitch: 30) }.to raise_error(ArgumentError, /24 semitones/)
      expect(0.constant.reverb(:shimmer, shimmer_mode: :spectral, shimmer_pitch: 19).shimmer_nodes.length).to eq(2) # (38 is past the shifter: one copy)
      expect { 0.constant.reverb(:shimmer, shimmer_mode: :tape) }.to raise_error(ArgumentError, /shimmer mode/)
    end
  end

  describe 'ducking and gate' do
    # A 50 ms noise burst at 0.5, then silence; wet output RMS per 10 ms.
    def burst_rms(**params)
      Numo::NArray.srand(4)
      data = Numo::SFloat.new(48000).rand(-0.5, 0.5)
      data[2400..] = 0
      rev = MB::Sound::ArrayInput.new(data: [data]).reverb(room_size: 0.6, decay: 2, mod: false, dry: 0, extra_time: 0, **params)
      Array.new(100) { b = rev.sample(480); Math.sqrt((b**2).mean) }
    end

    it 'cuts the tail off after the gate time' do
      open = burst_rms
      gated = burst_rms(gate: 0.2)
      # Still open 100 ms after the burst; the follower falls below -30 dB
      # about 140 ms after it (50 ms release), then 200 ms of hold and a
      # 20 ms close
      expect(gated[15]).to be_within(open[15] * 0.01).of(open[15])
      expect(gated[55]).to be < open[55] * 2e-3
      expect(gated[55]).to be >= 0
    end

    it 'ducks the tail while the input is loud' do
      open = burst_rms
      ducked = burst_rms(duck: -12.db)
      expect(ducked[3] / open[3]).to be_within(0.05).of(-12.db)
      expect(burst_rms(duck: 12.db)).to eq(ducked) # the same: ducking never boosts
      # Mostly recovered a second later (300 ms rise)
      expect(ducked[99] / open[99]).to be > 0.9
    end
  end

  describe 'room-size layout (friendly factory)' do
    it 'builds one from room_size, decay, or damping without a preset' do
      rev = 1.constant.reverb(room_size: 0.8, decay: 3.seconds, damping: 0.4)
      expect(rev.parameters[:decay]).to eq(3)
      expect(rev.parameters[:modulation]).to include(shape: :smooth)
      expect(rev.layout.taps.minmax).to all(be_between(0.015 * 0.86, 0.12 * 0.86))
      expect(rev.layout.damping).to be_a(Array)
      expect((0...8).map { |i| rev.line_decay(i) }).to all(be_within(1e-9).of(3))
      expect(1.constant.reverb(decay: 1).layout.loop_extra).to eq(0)
      expect(1.constant.reverb.parameters[:loop_extra]).to eq(MB::Sound::GraphNode::Reverb::CLASSIC_LOOP_EXTRA.to_f)
    end

    it 'keeps a classic preset decay with shorter loops (loop_extra: 0)' do
      [:room, :hall].each do |preset|
        classic = 1.constant.reverb(preset, loop_extra: MB::Sound::GraphNode::Reverb::CLASSIC_LOOP_EXTRA)
        compact = 1.constant.reverb(preset, loop_extra: 0)
        8.times do |i|
          expect(compact.line_decay(i)).to be_within(1e-9).of(classic.line_decay(i))
        end
        expect(compact.gains.min).to be > classic.gains.max
      end
    end

    it 'gives exactly (1 - damping) times the reverb time at Nyquist with damping_design: :exact' do
      [0.3, 0.5, 0.85, 0.95].each do |damping|
        rev = 1.constant.reverb(room_size: 0.6, decay: 3, damping: damping, damping_design: :exact)
        rev.layout.damping.each_with_index do |c, i|
          p = 1 - c
          nyquist = rev.gains[i] * c / (1 + p)
          expect(Math.log(rev.gains[i]) / Math.log(nyquist)).to be_within(1e-9).of(1 - damping)
        end
      end
    end

    # The room-size presets' damping was retuned for the exact design on
    # 2026-10-10 so each sounds as it did with Jot's: the network's reverb
    # time (mean per-line decay rate) at 1 kHz, 8 kHz, and Nyquist
    {
      nil => [0.5, {}], plate: [0.3, {}], shimmer: [0.5, {}], grit: [0.2, {}], gated: [0.3, {}], drone: [0.6, {}],
    }.each do |preset, (jot_damping, opts)|
      it "keeps #{preset.inspect}'s reverb time at every frequency with the exact design (Jot #{jot_damping} before)" do
        rt = ->(rev, f) {
          w = 2 * Math::PI * f / 48000
          rates = rev.gains.each_with_index.map { |g, i|
            c = rev.layout.damping[i]
            p = 1 - c
            20 * Math.log10(g * c / Math.sqrt(1 - 2 * p * Math.cos(w) + p * p)) / (rev.feedback_delays[i] / 48000.0)
          }
          -60 * rates.length / rates.sum
        }
        args = preset ? [preset] : [nil]
        extra = preset ? {} : { room_size: 0.5 }
        new = 1.constant.reverb(*args, **extra, **opts)
        old = 1.constant.reverb(*args, **extra, **opts, damping: jot_damping, damping_design: :jot)
        [1000, 8000, 24000].each do |f|
          expect(rt.(new, f)).to be_within(0.02 * rt.(old, f)).of(rt.(old, f)), "#{f} Hz"
        end
      end
    end

    it 'plays :room wet at -10 dB of its network and :hall with compact loops (user picks, 2026-10-10/11)' do
      expect(described_class.old_levels(:room, {})[:wet]).to eq(-10.db)
      expect(described_class.preset_settings(:hall)[:loop_extra]).to eq(0)
      [:space, :stadium, :default, :room].each do |preset|
        expect(described_class.preset_settings(preset)[:loop_extra]).to eq(described_class::CLASSIC_LOOP_EXTRA)
      end
    end

    it 'uses the exact damping design by default, keeping Jot as an option (its longer lines collapse at high damping)' do
      exact = 1.constant.reverb(room_size: 0.6, decay: 3, damping: 0.5)
      expect(exact.layout.damping).to eq(1.constant.reverb(room_size: 0.6, decay: 3, damping: 0.5, damping_design: :exact).layout.damping)
      expect(exact.layout.damping).not_to eq(1.constant.reverb(room_size: 0.6, decay: 3, damping: 0.5, damping_design: :jot).layout.damping)
      expect(1.constant.reverb(room_size: 0.6, decay: 3, damping: 0.85, damping_design: :jot).layout.damping.min).to be_within(1e-12).of(0.001)
      expect(1.constant.reverb(room_size: 0.6, decay: 3, damping: 0.85).layout.damping.min).to be > 0.1
      expect { 1.constant.reverb(room_size: 0.6, damping: 0.5, damping_design: :foo) }.to raise_error(ArgumentError, /damping design/)
    end

    it 'uses a preset decay with a classic layout' do
      rev = 1.constant.reverb(:hall, decay: 2)
      expect((0...8).map { |i| rev.line_decay(i) }).to all(be_within(1e-9).of(2))
    end

    it 'draws log-spaced delays without near-integer ratios' do
      delays = described_class.log_random_delays(4, 0.015..0.12, 1, Random.new(3))
      expect(delays).to eq(delays.sort)
      expect(described_class.delays_non_harmonic?(delays, 0.08)).to be true
      expect(described_class.delays_non_harmonic?([0.01, 0.02], 0.05)).to be false
      expect(described_class.delays_non_harmonic?([0.01, 0.0298], 0.05)).to be false
      expect(described_class.delays_non_harmonic?([0.01, 0.017, 0.026], 0.05)).to be true
    end

    it 'has room-size presets' do
      [:plate, :shimmer, :grit, :lofi, :gated, :drone, :spin, :rise, :fall].each do |preset|
        out = impulse(preset, total: 4800, outputs: 2)
        expect(out.map { |c| c.abs.max }.max).to be > 1e-4
        expect(out.all? { |c| c.isfinite.all? }).to be true
      end
    end
  end

  describe 'input reads' do
    # A source that counts its reads, to check that every reverb path
    # reads its inputs once per buffer (2026-10-10: a listening render
    # sampled the old FdnReverb's first output twice per buffer, playing
    # the input at double speed).
    let(:counter_class) {
      Class.new do
        include MB::Sound::GraphNode
        include MB::Sound::GraphNode::SampleRateHelper
        attr_reader :reads, :samples
        def initialize
          @reads = 0
          @samples = 0
          @sample_rate = 48000.0
        end

        def sample(count)
          @reads += 1
          @samples += count
          Numo::SFloat.new(count).rand(-1, 1)
        end

        def sources = {}
      end
    }

    {
      'a mono preset' => ->(l, _r) { l.reverb(:hall) },
      'a mono preset with two outputs' => ->(l, _r) { l.reverb(:hall, output_channels: 2) },
      'a stereo bundle with predelay' => ->(l, r) { MB::Sound::GraphNode::Channels.new([l, r]).reverb(:hall, predelay: 0.02) },
      'an Array input' => ->(l, r) { [l, r].reverb(:room) },
      'the room-size form' => ->(l, r) { MB::Sound::GraphNode::Channels.new([l, r]).reverb(room_size: 0.2, decay: 0.8, damping: 0.5) },
      'the room-size form with 4 outputs and nodes' => ->(l, r) {
        MB::Sound::GraphNode::Channels.new([l, r]).reverb(room_size: 0.8, mod: :lush, freeze: 0.constant, stretch: 0.2.hz.lfo.at(0.9..1.1), output_channels: 4)
      },
      'the gated preset' => ->(l, r) { MB::Sound::GraphNode::Channels.new([l, r]).reverb(:gated) },
      'a dry path mixed with the reverb' => ->(l, r) { b = MB::Sound::GraphNode::Channels.new([l, r]); b + b.reverb(room_size: 0.4, dry: 0) },
      'a mono input shared with the dry path' => ->(l, _r) { l + l.reverb(room_size: 0.4, dry: 0) },
    }.each do |name, build|
      it "reads each input once per buffer with #{name}" do
        l = counter_class.new
        r = counter_class.new
        node = build.call(l, r)
        outs = node.respond_to?(:to_a) ? node.to_a : [node]
        10.times { outs.each { |o| expect(o.sample(800)).to be_a(Numo::NArray) } }
        [l, r].reject { |c| c.reads == 0 }.each do |c|
          expect(c.reads).to eq(10)
          expect(c.samples).to eq(8000)
        end
        expect(l.reads).to eq(10)
      end
    end

    it 'warns when an output is sampled again before the others' do
      out = 1.constant.reverb(:room, output_channels: 2)
      out[0].sample(100)
      again = -> { out[0].sample(100) }
      expect { again.() }.to output(/the reverb.* with 2 outputs had output 0 read again before the others: something reads its outputs one at a time/).to_stderr
      expect { 3.times { again.() } }.not_to output.to_stderr # (once per call site)
    end
  end

  describe 'Ruby mirror' do
    it 'sounds the same as the C kernel' do
      params = { room_size: 0.1, decay: 0.2, channels: 4, stages: 2, mod: :lush, diffusion_mod: :subtle, shimmer: 0.3, drive: 2, highpass: 50 }
      c = impulse(total: 1200, outputs: 2, **params)
      r = MB::Sound::Kernels.with(reverb_network: :ruby) { impulse(total: 1200, outputs: 2, **params) }
      expect(r).to eq(c)
    end
  end

  it 'rings out for extra_time after a single input node ends, like a multichannel input' do
    blocks = ->(rev) {
      outs = rev.respond_to?(:to_a) ? rev.to_a : [rev]
      n = 0
      tail = 0.0
      loop do
        b = outs.map { |o| o.sample(4800) }
        break if b.any?(&:nil?) || n > 100
        tail = b.map { |x| x.abs.max }.max if n == 5
        n += 1
      end
      [n, tail]
    }
    hit = -> { imp = Numo::SFloat.zeros(4800); imp[0] = 1; MB::Sound::ArrayInput.new(data: [imp]) }
    mono_n, mono_tail = blocks.(hit.().reverb(:room, extra_time: 1))
    expect(mono_n).to be_between(10, 12) # 0.1 s of input + 1 s of extra time
    expect(mono_tail).to be > 0
    stereo_n, = blocks.(MB::Sound::GraphNode::Channels.new([hit.(), hit.()]).reverb(:room, extra_time: 1))
    expect(mono_n).to eq(stereo_n)
  end

  describe 'inputs ending at different times' do
    # 2026-10-12: stereo(saw * one_shot_env, saw).reverb raised a ShapeError
    # (320 != 800) once the enveloped input ended: the network's block was
    # cut short against the full dry buffers.  An ended input now plays
    # silence while the others play (as in Dynamics), and the reverb ends
    # when they all have (plus extra_time).
    let(:noise) { ->(n, seed) { Numo::NArray.srand(seed); MB::Sound::ArrayInput.new(data: [Numo::SFloat.new(n).rand(-1, 1)]) } }

    def render(rev, block)
      outs = rev.respond_to?(:to_a) ? rev.to_a : [rev]
      chunks = []
      200.times do
        b = outs.map { |o| o.sample(block) }
        break if b.any?(&:nil?)
        expect(b.map(&:length).uniq.length).to eq(1)
        chunks << b.map(&:dup)
      end
      chunks.transpose.map { |c| c[0].concatenate(*c[1..]) }
    end

    [:c, :ruby].each do |kernel|
      context "with the #{kernel} kernel" do
        around do |ex|
          MB::Sound::Kernels.with(reverb_network: kernel) { ex.run }
        end

        it 'plays on after one input ends, ending with the last plus extra_time' do
          rev = MB::Sound::GraphNode::Channels.new([noise.(5000, 1), noise.(20000, 2)]).reverb(:plate, extra_time: 0.1)
          out = render(rev, 800)
          expect(out.length).to eq(2)
          expect(out.map(&:length)).to eq([24800, 24800])
          expect(out[0][6000...20000].abs.max).to be > 0.01
        end

        it 'ends on the exact sample when the inputs end in the same block' do
          rev = MB::Sound::GraphNode::Channels.new([noise.(5300, 1), noise.(5000, 2)]).reverb(:hall, extra_time: 0)
          out = render(rev, 800)
          expect(out.map(&:length)).to eq([5300, 5300])
        end

        it 'gives the same output at other buffer sizes', slow: kernel == 'ruby' do # (the C kernel's case stays in the everyday run)
          build = -> { MB::Sound::GraphNode::Channels.new([noise.(5000, 1), noise.(9000, 2)]).reverb(:room, extra_time: 0.05) }
          a = render(build.(), 800)
          b = render(build.(), 333)
          expect(b.map(&:length)).to eq(a.map(&:length))
          a.zip(b).each { |x, y| expect((x - y).abs.max).to be < 1e-6 }
        end
      end
    end
  end

  it 'returns nil when its input ends' do
    rev = MB::Sound.silence(0.05).and_then(MB::Sound.silence(0)).reverb(:hall, extra_time: 0)
    expect(Array.new(10) { rev.sample(800) }.last).to be_nil
  end

  # (`reverb(:plate, shimmer: 0.2)` was 300 times full scale after 2 s: below
  # about 20 Hz the shimmer's grains add to the loop's own sound in step)
  describe 'a shimmer added to a preset' do
    # The peak of each of +seconds+ seconds of a struck chord into +options+.
    peaks = lambda { |seconds, *preset, **options|
      MB::Sound.seed(5)
      x = [110.0, 164.8, 220.0].sum { |f| f.hz.saw.at(0.15) } * MB::Sound.adsr(0.005, 0.3, 0.3, 0.2, hold: 0.8)
      r = x.reverb(*preset, mix: 0.6, **options)
      Array.new(seconds) { (r.sample(48000) || [0.0]).then { |b| Numo::SFloat.cast(b).abs.max } }
    }

    # (the ones that ran away soonest every day, every preset in the slow tier)
    MB::Sound::GraphNode::Reverb.presets.each_key do |name|
      it "never grows without end: #{name}", slow: !%i[plate hall].include?(name) do
        still = peaks.(2, name).max
        [0.05, 0.2, 0.5, 1.0].each do |shimmer|
          p = peaks.(8, name, shimmer: shimmer)
          expect(p.max).to be < 3 * [still, 0.1].max, "shimmer #{shimmer}: #{p.map { |x| x.round(3) }}"
          expect(p.last).to be <= p.first, "shimmer #{shimmer} still grows: #{p.map { |x| x.round(3) }}"
        end
      end
    end
  end
end
