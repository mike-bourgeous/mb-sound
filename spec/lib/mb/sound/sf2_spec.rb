require_relative '../../../support/sf2_writer'

RSpec.describe(MB::Sound::Sampler::SF2, :aggregate_failures) do
  let(:sf2) { described_class }
  let(:m) { MB::Sound }

  # Plays +clip+ (at 120 BPM: a whole note is 2 s) on +inst+ for +n+
  # samples in buffers of +size+; returns one SFloat per channel.
  def play(inst, clip, n, size: 800, voices: 4)
    syn = m.synth(clip.stream(transport: m::Sequence::Transport.new(bpm: 120)), voices: voices) { |v| inst.play(v) }
    outs = syn.respond_to?(:outputs) ? syn.outputs.to_a : [syn]
    bufs = outs.map { [] }
    got = 0
    while got < n
      c = [size, n - got].min
      outs.each_with_index { |o, i| bufs[i] << o.sample(c).dup }
      got += c
    end
    bufs.map { |b| Numo::SFloat.hstack(b) }
  end

  # The frequency of a sine-like +x+ from rising zero crossings (between
  # the first and last, so it's exact to a fraction of a Hz over a second).
  def freq(x, rate = 48000)
    z = ((x[0...-1] < 0) & (x[1..] >= 0)).where
    (z.length - 1) * rate.to_f / (z[-1] - z[0])
  end

  # Every output of +graph+ for 1 s.
  def play_graph(graph)
    outs = graph.respond_to?(:outputs) ? graph.outputs.to_a : [graph]
    bufs = outs.map { [] }
    60.times { outs.each_with_index { |o, i| bufs[i] << o.sample(800).dup } }
    bufs.map { |b| Numo::SFloat.hstack(b) }
  end

  def font(**options)
    path = tmp_path(options.delete(:file) || 'spec.sf2')
    SF2Writer.write(path, **options)
  end

  # A font of one preset playing one sine sample over every key.
  def sine_font(gens = {}, sample: {}, preset: {}, global: nil, **options)
    font(
      samples: [{ name: 'sine', data: SF2Writer.sine(441, 4410), rate: 44100, pitch: 69, loop: [0, 4400] }.merge(sample)],
      instruments: [{ name: 'Sine', global: global, zones: [{ sample_id: 0 }.merge(gens)] }],
      presets: [{ name: 'Sine', program: 0, zones: [{ instrument: 0 }.merge(preset)] }],
      **options
    )
  end

  describe 'presets' do
    let(:path) {
      inst = [{ name: 'I', zones: [{ sample_id: 0 }] }]
      font(
        samples: [{ name: 's', data: SF2Writer.sine(441, 100) }], instruments: inst,
        presets: [
          { name: 'Warm Pad', program: 89, zones: [{ instrument: 0 }] },
          { name: 'Grand Piano', program: 0, zones: [{ instrument: 0 }] },
          { name: 'Standard', bank: 128, program: 0, zones: [{ instrument: 0 }] },
          { name: 'Metal Pad', program: 93, zones: [{ instrument: 0 }] },
        ]
      )
    }

    it 'lists presets by bank and program and chooses them by program, [bank, program], or name' do
      f = m.sf2(path)
      expect(f).to be_a(sf2::Font)
      expect(m.sf2(path)).to equal(f) # cached while in use
      expect(f.name).to eq('Spec Font')
      expect(f.presets.map { |p| [p.bank, p.program, p.name] }).to eq([[0, 0, 'Grand Piano'], [0, 89, 'Warm Pad'], [0, 93, 'Metal Pad'], [128, 0, 'Standard']])
      expect(f.presets.to_s).to eq("spec.sf2: 4 presets\n000:000 Grand Piano\n000:089 Warm Pad\n000:093 Metal Pad\n128:000 Standard")
      expect(f.preset.name).to eq('Grand Piano')
      expect(f.preset(89).name).to eq('Warm Pad')
      expect(f.preset([128, 0]).name).to eq('Standard')
      expect(f.preset('warm pad').name).to eq('Warm Pad')
      expect { expect(f.preset(:metal).name).to eq('Metal Pad') }.to output(/"metal" chose 000:093 Metal Pad/).to_stderr
      expect(f[128, 0].name).to eq('Standard')
      expect(m.sf2(path, 89).name).to eq('Warm Pad')
      expect { expect(m.sf2(path, preset: 'Grand').name).to eq('Grand Piano') }.to output(/"Grand" chose 000:000 Grand Piano/).to_stderr
      expect { f.preset('Pad') }.to raise_error(ArgumentError, /matches 2 presets: 000:089 Warm Pad, 000:093 Metal Pad/)
      expect { f.preset('Grand Pino') }.to raise_error(ArgumentError, /did you mean "Grand Piano"/)
      expect { f.preset(5) }.to raise_error(ArgumentError, /no preset 5.*counted from 0 as SoundFont editors show them/)
      expect(f.play(m.seq(m::C4.n4).notes).sample(800).abs.max).to be > 0.01 # the first preset
    end

    # desktop-notes-5: his `gm = sf2(font)`, then `track :clicks,
    # gm.preset('Gun Shot')` ("Can't play MB::Sound::Sampler::SF2::Preset"),
    # and "What does it mean to load a soundfont without a preset: then?"
    it 'plays font.preset(name) as sf2(font, preset: name) does, says what a font is for, and names the preset a whole font plays on a track' do
      f = m.sf2(path)
      inst = f.preset('Warm Pad')
      expect(inst).to be_a(MB::Sound::Sampler::Instrument)
      expect(inst.lineage).to eq(m.sf2(path, preset: 'Warm Pad').lineage)
      expect(inst.lineage.last).to eq(preset: 'Warm Pad') # (printed and saved as sf2("...", preset: "Warm Pad"))
      expect(f.preset_header('Warm Pad')).to have_attributes(bank: 0, program: 89)
      expect(f.inspect).to match(/\A#<SoundFont Spec Font \(spec\.sf2: 4 presets, \d+ samples\): \.presets lists them, \.presets\('pad'\) finds some, \.preset\('name'\) plays one>\z/)
      expect(MB::Sound::Playable.unplayable_message(f.presets.first)).to eq(
        "Can't play #<SF2 preset 000:000 Grand Piano>: it names a preset of a font (from font.presets); " \
        'font.preset("Grand Piano") or sf2("font", preset: "Grand Piano") plays it'
      )

      s = MB::Sound::Session.new(realtime: false)
      MB::Sound.live = true
      out = StringIO.new
      old = $stdout
      $stdout = out
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:keys, f)
        MB::Sound.track(:pad, f.preset('Warm Pad'))
      }
      $stdout = old
      expect(out.string).to include("track :keys plays spec's first preset, 000:000 Grand Piano (one of 4: font.preset('name') or sf2(\"spec\", preset: ...) plays another; font.presets lists them)")
      expect(out.string).not_to include('track :pad plays')
    ensure
      $stdout = old if old
      MB::Sound.live = false
      s&.close
    end

    # desktop-notes-5: "There is still a harpsichord somewhere but I cannot
    # find which track"; tracks listed clips and states, not instruments
    it 'lists the instrument each track plays, and finds tracks by it: tracks("warm pad")' do
      s = MB::Sound::Session.new(realtime: false)
      MB::Sound::Session.with_context(session: s) {
        MB::Sound.track(:rain, m.sf2(path, preset: 'Warm Pad'))
        MB::Sound.track(:keys, m.sf2(path))
        MB::Sound.track(:lead) { |c| c.synth { |v| v.hz.saw } }
        expect(MB::Sound.tracks).to eq(rain: 'q:1 no clip (stopped) sf2 Warm Pad', keys: 'q:1 no clip (stopped) sf2 Grand Piano',
                                       lead: 'q:1 no clip (stopped)')
        expect(MB::Sound.tracks('warm pad').keys).to eq([:rain])
        expect(MB::Sound.tracks(/piano|pad/i).keys).to eq(%i[rain keys])
        expect(MB::Sound.tracks(:lead).keys).to eq([:lead])
        expect { MB::Sound.tracks(3) }.to raise_error(ArgumentError, /words or a Regexp/)
      }
    ensure
      s&.close
    end

    # sf2-friction-1: the maintainer's take of 2026-12-06 ("Might be nice
    # to have a search function by name here", after "Pad" matched five).
    it 'searches preset names by words: font.presets("pad"), and names the close ones when none match' do
      f = m.sf2(path)
      found = f.presets('pad')
      expect(found.map(&:name)).to eq(['Warm Pad', 'Metal Pad'])
      expect(found.query).to eq('pad')
      expect(found.to_s).to eq("spec.sf2: 2 presets matching \"pad\"\n000:089 Warm Pad\n000:093 Metal Pad")
      expect(f.presets(:metal, 'PAD').map(&:name)).to eq(['Metal Pad'])
      expect(f.presets('pad warm').map(&:name)).to eq(['Warm Pad'])
      expect(f.presets('padd').to_a).to eq([])
      expect(f.presets('padd').to_s).to eq("spec.sf2: no preset matches \"padd\"; close by word:\n000:089 Warm Pad\n000:093 Metal Pad")
      expect(f.presets('zzz').to_s).to eq('spec.sf2: no preset matches "zzz"')
      expect { f.presets('  ') }.to raise_error(ArgumentError, /presets takes words/)
      expect(f.presets.to_s).to start_with('spec.sf2: 4 presets') # unchanged without words
    end

    # (ux-friction-10: the maintainer paged a 189-line list three times)
    it 'says how to search, first and last, in a list longer than a page' do
      presets = Array.new(30) { |i| MB::Sound::Sampler::SF2::Preset.new(bank: 0, program: i, name: "P#{i}", index: i) }
      text = MB::Sound::Sampler::SF2::PresetList.new(presets, 'big.sf2').to_s.lines.map(&:chomp)
      expect(text.first).to eq("big.sf2: 30 presets (.presets('pad') lists the presets named with a word)")
      expect(text.last).to eq("(30 presets; .presets('pad') lists the presets named with a word)")
      expect(text.length).to eq(32)
      short = MB::Sound::Sampler::SF2::PresetList.new(presets.first(24), 'big.sf2').to_s
      expect(short.lines.length).to eq(25)
      expect(short).not_to include('.presets(')
    end

    it 'says close names by word, the drum a name is, and the bank a number is when a preset is missing' do
      f = m.sf2(path)
      expect { f.preset('Grand Pianos') }.to raise_error(ArgumentError, /no preset "Grand Pianos" \(did you mean "Grand Piano"\?\)/)
      expect { f.preset('Metallophone') }.to raise_error(ArgumentError, /no preset "Metallophone" \(close by word: 000:093 Metal Pad\)/)
      expect { f.preset('Strings') }.to raise_error(ArgumentError, /no preset "Strings" \(spec presets: sf2\(".*spec.sf2"\).presets\("Strings"\) searches by word\)/)
      # a drum's name: a key of the kit, not a preset
      expect { f.preset('Ride') }.to raise_error(ArgumentError,
                                                 /no preset "Ride" \("Ride" is a drum, not a preset: sf2\(".*", preset: \[128, 0\]\) \(Standard\) plays :ride on key 51\)/)
      # a number that is a bank: the drum kits
      expect { f.preset(128) }.to raise_error(ArgumentError, /no preset 128 \(bank 128 is the drum kits: sf2\(".*", preset: \[128, 0\]\) is Standard; its presets: 0 Standard; kit\(:gm\)/)
      expect { f.preset([0, 5]) }.to raise_error(ArgumentError, /counted from 0/)
      expect { f.preset('Pad') }.to raise_error(ArgumentError, /matches 2 presets: .*; name one\z/)
    end

    # desktop-notes-5: his guesses after sf2-friction-1, on a general MIDI
    # font: "Ah" matched two pianos by containing it; "Ooh", "Oohs", and
    # "Ah Voices" found nothing close
    it 'ranks whole words and word starts over inner letters when a name is guessed' do
      inst = [{ name: 'I', zones: [{ sample_id: 0 }] }]
      names = ['Yamaha Grand Piano', 'Bright Yamaha Grand', 'Ahh Choir', 'Ohh Voices', 'Space Voice']
      gm = font(file: 'voices.sf2', samples: [{ name: 's', data: SF2Writer.sine(441, 100) }], instruments: inst,
                presets: names.each_with_index.map { |n, i| { name: n, program: [0, 1, 52, 53, 91][i], zones: [{ instrument: 0 }] } })
      f = m.sf2(gm)
      # (console-answers-1, the maintainer's 2026-12-06 "print chosen
      # preset": a guess says which preset it chose, once)
      expect { expect(f.preset_header('Ah').name).to eq('Ahh Choir') }.to output("SF2 voices.sf2: \"Ah\" chose 000:052 Ahh Choir\n").to_stderr
      expect { f.preset_header(:ah) }.not_to output.to_stderr
      expect { f.preset_header('ahh choir') }.not_to output.to_stderr
      expect { expect(f.preset_header('Space').name).to eq('Space Voice') }.to output(/"Space" chose 000:091 Space Voice\n\z/).to_stderr
      expect { f.preset_header('Yamaha') }.to raise_error(ArgumentError, /matches 2 presets: 000:000 Yamaha Grand Piano, 000:001 Bright Yamaha Grand; name one/)
      expect { f.preset_header('Ooh') }.to raise_error(ArgumentError, /close by word: 000:053 Ohh Voices/)
      expect { f.preset_header('Oohs') }.to raise_error(ArgumentError, /close by word: 000:053 Ohh Voices/)
      expect { f.preset_header('Ah Voices') }.to raise_error(ArgumentError, /close by word: 000:053 Ohh Voices, 000:091 Space Voice, 000:052 Ahh Choir\)/)
      expect(f.presets('ah voices').to_s).to include("close by word:\n000:053 Ohh Voices\n000:091 Space Voice\n000:052 Ahh Choir")
    end

    it 'warns once when a name chose a preset by containing a drum\'s name ("Cymbal" chose "Reverse Cymbal")' do
      inst = [{ name: 'I', zones: [{ sample_id: 0 }] }]
      p2 = font(file: 'cymbal.sf2', samples: [{ name: 's', data: SF2Writer.sine(441, 100) }], instruments: inst,
                presets: [{ name: 'Reverse Cymbal', program: 119, zones: [{ instrument: 0 }] }, { name: 'Standard', bank: 128, program: 0, zones: [{ instrument: 0 }] }])
      f = m.sf2(p2)
      expect { expect(f.preset('Cymbal').name).to eq('Reverse Cymbal') }.to output(/"Cymbal" chose 000:119 Reverse Cymbal; "Cymbal" is a drum.*key 49/).to_stderr
      expect { f.preset('Cymbal') }.not_to output.to_stderr
      expect { f.preset('Reverse Cymbal') }.not_to output.to_stderr
    end

    it 'refuses files that are not SoundFonts' do
      bad = tmp_path('x.sf2')
      File.binwrite(bad, 'RIFF....WAVEfmt ')
      expect { m.sf2(bad) }.to raise_error(ArgumentError, /isn't a SoundFont 2 file/)
    end
  end

  describe 'zones' do
    it 'puts instrument global zones under local zones and adds preset generators' do
      path = font(
        samples: [{ name: 'a', data: SF2Writer.sine(441, 1000), pitch: 69, correction: -7 }, { name: 'b', data: SF2Writer.sine(441, 1000), pitch: 255 }],
        instruments: [{
          name: 'I', global: { initial_attenuation: 60, coarse_tune: 1, key_range: [10, 100] },
          zones: [
            { key_range: [0, 59], sample_id: 0 },
            { key_range: [60, 127], vel_range: [0, 63], coarse_tune: -2, fine_tune: 30, scale_tuning: 50, overriding_root_key: 72, sample_id: 1 },
            { initial_attenuation: 10 }, # not global (not first) and no sample: ignored
          ],
        }],
        presets: [{
          name: 'P', global: { initial_attenuation: 20, key_range: [20, 90] },
          zones: [{ coarse_tune: 12, fine_tune: -10, sample_modes: 1, overriding_root_key: 30, instrument: 0 }],
        }]
      )
      f = m.sf2(path)
      zones = f.zones
      expect(zones.length).to eq(2)
      a, b = zones
      expect(a.keys).to eq([20, 59]) # instrument local zone range intersected with the preset's
      expect(b.keys).to eq([60, 90])
      expect(b.vel).to eq([0, 63])
      expect(a.generators[:initial_attenuation]).to eq(80) # global 60 + preset 20
      expect(a.generators[:coarse_tune]).to eq(13)
      expect(b.generators[:coarse_tune]).to eq(10)
      expect(b.generators[:fine_tune]).to eq(20)
      expect(a.generators[:sample_modes]).to eq(0) # instrument-only generators are ignored in presets
      expect(b.generators[:overriding_root_key]).to eq(72)

      inst = f.instrument(attenuation: 1.0)
      ra, rb = inst.regions
      expect(ra.root).to eq(69)
      expect(ra.tune).to be_within(1e-12).of(13 + (-10 - 7) / 100.0)
      expect(ra.gain).to be_within(1e-12).of(10**(-80 / 200.0))
      expect(ra.veltrack).to eq(1)
      expect(ra.keytrack).to eq(1)
      expect(rb.root).to eq(72)
      expect(rb.keytrack).to eq(0.5)
      expect(rb.tune).to be_within(1e-12).of(10.2)
      expect(rb.sample.loop_mode).to eq(:no_loop)
      expect(rb.sample.sample_rate).to eq(44100)
      expect(f.instrument.regions[0].gain).to be_within(1e-12).of(10**(-32 / 200.0)) # EMU's 0.4 by default
      expect(m.sf2(path, preset: 0, name: 'x').name).to eq('x')

      # an original pitch of 255 (unpitched) plays at C4 unless overridden
      path2 = font(
        file: 'b.sf2', samples: [{ name: 'b', data: SF2Writer.sine(441, 1000), pitch: 255 }],
        instruments: [{ name: 'I', zones: [{ sample_id: 0 }] }], presets: [{ name: 'P', zones: [{ instrument: 0 }] }]
      )
      expect(m.sf2(path2, 0).regions[0].root).to eq(60)
    end

    it 'reads sample offsets, loop points, and loop modes' do
      path = sine_font(
        { start_addrs_offset: 10, end_addrs_offset: -100, startloop_addrs_offset: 5, endloop_addrs_offset: -5, sample_modes: 3 },
        sample: { loop: [1000, 3000] }
      )
      s = m.sf2(path, 0).regions[0].sample
      expect([s.start, s.stop]).to eq([10, 4310])
      expect(s.loop_points).to eq([1005.0, 2995.0])
      expect(s.loop_mode).to eq(:release)
      expect(m.sf2(sine_font({ sample_modes: 1 }, file: 'b.sf2'), 0).regions[0].sample.loop_mode).to eq(:forward)
      expect(m.sf2(sine_font({ sample_modes: 0 }, file: 'c.sf2'), 0).regions[0].sample.loop_mode).to eq(:no_loop)
      expect(m.sf2(sine_font({ sample_modes: 1, start_addrs_coarse_offset: 1 }, sample: { data: SF2Writer.sine(441, 40000), loop: [33000, 34000] }, file: 'd.sf2'), 0).regions[0].sample.start).to eq(32768)
    end

    it 'reads 16- and 24-bit samples' do
      data = Array.new(500) { |i| Math.sin(i * 0.1) * 0.9 }
      [false, true].each do |deep|
        f = m.sf2(font(file: "s#{deep}.sf2", samples: [{ name: 's', data: data }], instruments: [{ name: 'I', zones: [{ sample_id: 0 }] }],
                       presets: [{ name: 'P', zones: [{ instrument: 0 }] }], sm24: deep))
        got = f.sample_data(0)
        expect(got.length).to eq(500)
        err = (Numo::DFloat.cast(got) - Numo::DFloat.cast(data)).abs.max
        expect(err).to be < (deep ? 2.0 / 8388608 : 1.0 / 32768 + 1e-7)
        expect(err).to be > 1e-6 unless deep # (16 bits really are 16 bits)
      end
    end

    it 'joins linked stereo pairs and pans mono zones' do
      path = font(
        samples: [
          { name: 'L', data: SF2Writer.sine(441, 2000), type: 4, link: 1 },
          { name: 'R', data: SF2Writer.sine(882, 2000), type: 2, link: 0 },
          { name: 'M', data: SF2Writer.sine(441, 2000) },
        ],
        instruments: [{ name: 'I', zones: [
          { key_range: [0, 59], pan: 500, sample_id: 1 },
          { key_range: [0, 59], pan: -500, sample_id: 0 },
          { key_range: [60, 127], pan: -250, sample_id: 2 },
        ] }],
        presets: [{ name: 'P', zones: [{ instrument: 0 }] }]
      )
      inst = m.sf2(path, 0)
      expect(inst.layers).to be_nil
      expect(inst.regions.length).to eq(2)
      st, mono = inst.regions
      expect(st.sample.channel_count).to eq(2)
      expect(st.sample.name).to eq('L + R')
      expect(st.pan).to eq(0)
      expect(mono.pan).to eq(-0.5)
      expect(inst.channel_count).to eq(2)

      l, r = play(inst, m.seq(m::A3.n4, m::C4.n4), 48000)
      expect(freq(l[2000...20000], 48000)).to be_within(1).of(441 * 2**((57 - 60) / 12.0) * 44100 / 44100.0)
      expect(freq(r[2000...20000], 48000)).to be_within(1).of(882 * 2**((57 - 60) / 12.0))
      # C4 plays the mono sample panned left of center (equal power, 0 dB in the middle)
      ratio = r[26000...47000].abs.max / l[26000...47000].abs.max
      angle = (-0.5 + 1) * Math::PI / 4
      expect(ratio).to be_within(0.01).of(Math.tan(angle))
    end

    describe 'left and right zones whose stereo link the file lost' do
      # (FluidR3_GM's grand piano names partner 0 for all of them, so they
      # played as two mono layers panned hard: four sampler voices a note;
      # piano-cost-1)
      let(:clip) {
        st = m::Sequence::Seq::Step
        notes = [[30, 0.2], [50, 0.5], [64, 0.9], [66, 0.4], [71, 1.0], [90, 0.7], [64, 0.3], [100, 0.95]]
        m::Sequence::Seq.new(notes.map { |k, v| st.new(value: k, velocity: v) }).n8
      }

      def two_builds(**options)
        joined = SF2Writer.layered_piano(tmp_path('joined.sf2'), **options)
        apart = SF2Writer.layered_piano(tmp_path('apart.sf2'), **options)
        [m.sf2(joined, 0), m.sf2(apart, 0, pairs: :linked)]
      end

      it 'play as one stereo sample at the hard pan level, with the same samples as the two mono layers' do
        joined, apart = two_builds
        expect(apart.layers.length).to eq(2)
        expect(joined.layers).to be_nil
        expect(joined.regions.map { |r| r.sample.channel_count }.uniq).to eq([2])
        expect(joined.regions.map(&:pan).uniq).to eq([0])
        expect(joined.regions.map(&:gain).uniq).to eq([Math.sqrt(2)])
        [800, 367].each do |size|
          expect(play(joined, clip, 96000, size: size)).to eq(play(apart, clip, 96000, size: size))
        end
      end

      it 'stay apart where anything else differs, with the same samples' do
        joined, apart = two_builds(odd: 2)
        expect(joined.layers.map { |l| l.regions.length }).to eq([12, 3])
        expect(play(joined, clip, 96000, size: 512)).to eq(play(apart, clip, 96000, size: 512))
      end

      it 'print pairs: :linked, which keeps them apart, and refuse other values' do
        joined, apart = two_builds
        notes = m.seq(m::A4.n8).notes
        expect(m.synth(notes, voices: 1) { |v| apart.play(v) }.to_ruby).to match(/sf2\(".*apart.sf2", preset: 0, pairs: :linked\)\.play\(v\)/)
        expect(m.synth(notes, voices: 1) { |v| joined.play(v) }.to_ruby).not_to include('pairs:')
        expect { m.sf2(apart.lineage[2][0], 0, pairs: :some) }.to raise_error(ArgumentError, /pairs: is :all or :linked/)
      end

      it 'leave linked pairs as they were (0 dB, the pan ignored)' do
        inst = m.sf2(SF2Writer.layered_piano(tmp_path('linked.sf2'), linked: true), 0)
        expect(inst.layers).to be_nil
        expect(inst.regions.map(&:gain).uniq).to eq([1.0])
      end
    end

    it 'skips ROM and compressed samples and tolerates missing terminal records, listing what it leaves out' do
      path = font(
        samples: [{ name: 'ok', data: SF2Writer.sine(441, 1000) }, { name: 'rom', data: [0.0] * 10, type: 0x8001 }],
        instruments: [{ name: 'I', zones: [
          { key_range: [0, 59], sample_id: 0, exclusive_class: 1, vib_lfo_to_pitch: 50, freq_vib_lfo: 100, mods: 2 },
          { key_range: [60, 127], sample_id: 1 },
        ] }],
        presets: [{ name: 'P', zones: [{ instrument: 0, chorus_effects_send: 200 }] }],
        terminals: false
      )
      f = m.sf2(path)
      inst = nil
      expect { inst = f.instrument }.to output(/SF2 spec.sf2 000:000 P: not mapped: modulators.*ROM samples/).to_stderr
      expect(inst.regions.length).to eq(1)
      expect(inst.regions[0].group).to eq(1) # exclusive classes are choke groups
      expect(f.skipped).to eq(
        'modulators (only the default velocity-to-attenuation one is mapped)' => 1,
        'zones playing ROM samples (not in the file)' => 1
      )
      expect { f.instrument(name: 'again') }.not_to output.to_stderr # once per preset
      # once per font file too: a font opened again (a new Font, as after
      # the cache's WeakRef lets go) doesn't repeat it (sf2-cost-1)
      expect { described_class::Font.new(path).instrument }.not_to output.to_stderr

      # a file cut short keeps what it has
      bytes = File.binread(sine_font)
      cut = tmp_path('cut.sf2')
      File.binwrite(cut, bytes[0...(bytes.bytesize - 30)])
      expect { m.sf2(cut).presets }.not_to raise_error
    end
  end

  describe 'playing' do
    it 'plays notes at their pitch, loops held notes, and picks velocity layers' do
      path = font(
        samples: [
          { name: 'soft', data: SF2Writer.sine(441, 4410), pitch: 69, loop: [0, 4400] },
          { name: 'loud', data: SF2Writer.sine(441 * 1.5, 4410), pitch: 69, loop: [0, 4400] },
        ],
        instruments: [{ name: 'I', global: { sample_modes: 1, release_vol_env: -6000 }, zones: [
          { vel_range: [0, 99], sample_id: 0 }, { vel_range: [100, 127], sample_id: 1, coarse_tune: 1, fine_tune: -50 },
        ] }],
        presets: [{ name: 'P', zones: [{ instrument: 0 }] }]
      )
      inst = m.sf2(path, 0)
      out = play(inst, m.seq(m::A4.n1.vel(0.5), m::C5.n1.vel(1)), 4 * 48000)[0]
      # the 0.1 s sample loops for the whole 2 s note
      expect(out[90000...95000].abs.max).to be > 0.1
      expect(freq(out[1000...95000])).to be_within(0.1).of(441)
      expect(freq(out[97000...190000])).to be_within(0.1).of(441 * 1.5 * 2**(3 / 12.0) * 2**(0.5 / 12.0))
      # velocity: (velocity)² (the default modulator), at 0.4 × 0 cB
      expect(out[20000...40000].abs.max).to be_within(0.01).of(0.5 * (64 / 127.0)**2)
    end

    it 'shapes notes with the volume envelope and filter of each zone, at any buffer size' do
      path = font(
        samples: [{ name: 'a', data: SF2Writer.sine(441, 4410), pitch: 69, loop: [0, 4400] }],
        instruments: [{ name: 'I', global: { sample_modes: 1, attack_vol_env: -1200, decay_vol_env: 0, sustain_vol_env: 200, release_vol_env: -1200 }, zones: [
          { key_range: [0, 63], sample_id: 0, hold_vol_env: -2400 },
          { key_range: [64, 127], sample_id: 0, attack_vol_env: -12000, initial_filter_fc: 6900, initial_filter_q: 100 },
        ] }],
        presets: [{ name: 'P', zones: [{ instrument: 0 }] }]
      )
      inst = m.sf2(path, 0)
      env = inst.envelope
      expect(env[:release_at]).to eq(3)
      attack = env[:segments][0][1]
      expect(attack).to be_a(m::Sampler::ZoneMap)
      expect(attack[60, 100]).to eq(0.5)
      expect(attack[70, 100]).to eq(0.000977)
      expect(env[:segments][1][1][60, 100]).to eq(0.25)  # hold
      expect(env[:segments][1][1][70, 100]).to eq(0.0)
      expect(env[:segments][2]).to eq([0.1, 0.2, 20.0]) # sustain 20 dB down after 20% of a 1 s 100 dB decay
      expect(env[:segments][3]).to eq([0, 0.5, 100])
      expect(env[:sensitivity]).to be_nil
      expect(inst.filter[:cutoff][70, 100]).to be_within(0.01).of(440 * 2**((6900 - 6900) / 1200.0))
      expect(inst.filter[:cutoff][60, 100]).to eq(described_class::OPEN_CUTOFF)
      expect(inst.filter[:quality][70, 1]).to be_within(1e-6).of(10**((10 - 3.01) / 20))

      clip = m.seq(m::A3.n2, m::A4.n2)
      a = play(inst, clip, 2 * 48000, size: 800)[0]
      b = play(inst, clip, 2 * 48000, size: 129)[0]
      expect((a - b).abs.max).to eq(0)
      # A3: a 0.5 s linear attack, then 0.25 s hold
      expect(a[12000...12500].abs.max / a[30000...30500].abs.max).to be_within(0.03).of(0.5)
      # A4 starts at once, through a resonant lowpass at 440 Hz (a 4 dB peak), sustaining 20 dB down
      expect(a[48000 + 400...48000 + 1400].abs.max).to be > 0.1
      sus = a[48000 + 30000...48000 + 40000].abs.max
      expect(20 * Math.log10(sus / (0.5 * (95 / 127.0)**2))).to be_within(0.3).of(-20 + (10 - 3.01)) # an SVF at its cutoff: Q
    end

    it 'maps the modulation envelope and LFOs to pitch, cutoff, and volume, and the mod wheel to vibrato' do
      cents = ->(hz) { (1200 * Math.log2(hz / 8.175798915643707)).round }
      path = font(
        samples: [{ name: 'a', data: SF2Writer.sine(441, 4410), pitch: 69, loop: [0, 4400] }],
        instruments: [{ name: 'I', global: { sample_modes: 1 }, zones: [
          # an octave up while the modulation envelope holds at 1 (no decay: sustain 100%)
          { key_range: [0, 59], sample_id: 0, mod_env_to_pitch: 1200, attack_mod_env: -12000, mod_env_to_filter_fc: -2400, initial_filter_fc: 13500 },
          # 0.5 Hz vibrato of ±100 cents, and 4 Hz tremolo of ±6 dB, from the start
          { key_range: [60, 127], sample_id: 0, vib_lfo_to_pitch: 100, freq_vib_lfo: cents.(0.5), mod_lfo_to_volume: 60, freq_mod_lfo: cents.(4) },
        ] }],
        presets: [{ name: 'P', zones: [{ instrument: 0 }] }]
      )
      inst = m.sf2(path, 0)
      mod = inst.modulation
      expect(mod[:sources].keys).to contain_exactly(:mod_env, :mod_lfo, :vib_lfo)
      expect(mod[:sources][:vib_lfo][:wheel]).to eq(50)
      expect(mod[:pitch].map(&:first)).to eq([:mod_env, :vib_lfo])
      expect(mod[:cutoff][0][1][50, 100]).to eq(-2400)
      expect(mod[:volume][0][1][70, 100]).to eq(60)
      expect(inst.filter[:cutoff]).to eq(described_class::OPEN_CUTOFF) # filtered only by the envelope's -2400 cents

      out = play(inst, m.seq(m::A3.n2, m::A4.n1), 3 * 48000)[0]
      expect(freq(out[2000...40000])).to be_within(0.5).of(441 * 2**(-1 + 1)) # A3, an octave up: 441 Hz
      expect(m.sf2(path, 0, wheel: false).modulation[:sources][:vib_lfo][:wheel]).to be_nil
      # the triangle vibrato swings ±1 semitone at 0.5 Hz, peaking 0.5 s after the note-on
      expect(freq(out[(72000 - 1200)...(72000 + 1200)])).to be_within(1).of(441 * 2**(1 / 12.0))
      expect(freq(out[(120000 - 1200)...(120000 + 1200)])).to be_within(1).of(441 * 2**(-1 / 12.0))
      # the tremolo swings ±6 dB (4 Hz)
      peaks = (0...16).map { |i| out[(48000 + i * 2900)...(48600 + i * 2900)].abs.max }
      expect(20 * Math.log10(peaks.max / peaks.min)).to be_within(1.5).of(12)
    end

    it 'plays overlapping zones as layers' do
      path = font(
        samples: [{ name: 'a', data: SF2Writer.sine(441, 4410), loop: [0, 4400] }, { name: 'b', data: SF2Writer.sine(882, 4410), loop: [0, 4400] }],
        instruments: [
          { name: 'A', zones: [{ sample_modes: 1, sample_id: 0 }] },
          { name: 'B', zones: [{ sample_modes: 1, key_range: [60, 72], release_vol_env: 0, sample_id: 1 }] },
        ],
        presets: [{ name: 'P', zones: [{ instrument: 0 }, { instrument: 1, initial_attenuation: 60 }] }]
      )
      inst = m.sf2(path, 0)
      expect(inst.layers.length).to eq(2)
      expect(inst.to_s).to eq('P (2 regions, 2 layers)')
      expect(inst.layers[1].envelope[:segments].last).to eq([0, 1.0, 100])
      out = play(inst, m.seq(m::C4.n4), 24000)[0]
      one = play(inst.layers[0], m.seq(m::C4.n4), 24000)[0]
      two = play(inst.layers[1], m.seq(m::C4.n4), 24000)[0]
      expect((out - one - two).abs.max).to be < 1e-6
      expect(two.abs.max).to be_within(0.01).of(10**(-24 / 200.0) * one.abs.max)

      # a note layer B doesn't cover (A3) leaves B's envelope idle; a covered
      # note after it (C4) plays B again from the exact note-on
      notes = m.seq(m::A3.n4, m::C4.n4).notes
      voice = inst.play(notes, seed: 1)
      envs = notes.instance_variable_get(:@envelopes)
      expect(envs.length).to eq(2)
      voice.sample(800)
      expect(envs.map(&:idle?)).to eq([false, true]) # (A's envelope, B's)
      ref = play(inst.layers[0], m.seq(m::A3.n4, m::C4.n4), 48000)[0] + play(inst.layers[1], m.seq(m::R.n4, m::C4.n4), 48000)[0]
      got = play(inst, m.seq(m::A3.n4, m::C4.n4), 48000)[0]
      expect((got - ref).abs.max).to be < 1e-6
    end

    describe 'exclusive classes' do
      # A kit: an open hat (A#2, a looped sine ringing 2.5 s after its
      # note-off) in class 1 with silent closed (F#2) and pedal (G#2) hats, a
      # silent crash (C#3) in class 2, and a silent kick (C2) in no class.
      let(:kit) {
        path = font(
          samples: [{ name: 'tone', data: SF2Writer.sine(441, 4410), pitch: 69, loop: [0, 4400] }, { name: 'zero', data: [0.0] * 1000, loop: [0, 990] }],
          instruments: [{ name: 'Kit', global: { sample_modes: 1, release_vol_env: 1600 }, zones: [
            { key_range: [46, 46], sample_id: 0, exclusive_class: 1 },
            { key_range: [42, 42], sample_id: 1, exclusive_class: 1 },
            { key_range: [44, 44], sample_id: 1, exclusive_class: 1 },
            { key_range: [49, 49], sample_id: 1, exclusive_class: 2 },
            { key_range: [36, 36], sample_id: 1 },
          ] }],
          presets: [{ name: 'Standard', bank: 128, zones: [{ instrument: 0 }] }]
        )
        # (the font's own keys: a drum kit's role map adds key copies,
        # which keep their exclusive classes; drum_kits_spec)
        m.sf2(path, [128, 0], roles: false)
      }

      # A clip of sixteenth-note hits: [start (whole notes), note] pairs.
      def hits(*rows)
        m.events(*rows.map { |t, note| [t, 1/16r, note, 1.0] }, length: 1)
      end

      it 'are choke groups: a closed or pedal hat cuts the open hat over 3 ms from its exact note-on sample' do
        expect(kit.regions.map(&:group)).to eq([1, 1, 1, 2, nil])
        expect(kit.regions.map(&:off_by)).to eq([1, 1, 1, 2, nil])
        expect(kit.choke_map.groups(46, 1.0)).to eq([1])
        expect(kit.choke_map.choked_by(m::As2, 0.5)).to eq([1])
        roles = m.sf2(kit.lineage[2][0], [128, 0])
        expect(roles.choke_map.choked_by(MB::Sound::Drums::Roles.note(:half_open_hat), 0.5)).to eq([1]) # (a half-open hat plays the open hat, choked as it)
        expect(m.sf2(kit.lineage[2][0]).skipped([128, 0])).to eq({})

        alone = play(kit, hits([0, m::As2]), 24000)[0]
        expect(alone[6000...6144].abs.min).to be > 0 # (no zero crossing lands on a sample here)
        [m::Fs2, m::Gs2].each do |hat|
          cut = play(kit, hits([0, m::As2], [1/16r, hat]), 24000)[0] # the hat at 6000 samples
          expect(cut[0...6000]).to eq(alone[0...6000])
          expect(cut[6000...6144].abs.min).to be > 0
          expect((cut[6000...6144].abs - alone[6000...6144].abs).max).to be <= 0
          expect(cut[6144..].abs.max).to eq(0)
        end

        # the open hat struck again cuts itself; the new note plays from its note-on
        two = play(kit, hits([0, m::As2], [1/16r, m::As2]), 24000)[0]
        expect(two[6144...24000]).to eq(alone[144...18000])
      end

      it 'leave notes of other classes and of class 0 ringing' do
        alone = play(kit, hits([0, m::As2]), 24000)[0]
        expect(play(kit, hits([0, m::As2], [1/16r, m::Cs3], [1/8r, m::C2]), 24000)[0]).to eq(alone)
      end

      it 'give the same samples at any buffer size' do
        clip = hits([0, m::As2], [1/16r, m::Fs2], [3/32r, m::As2], [5/32r, m::Gs2], [6/32r, m::As2])
        ref = play(kit, clip, 24000)[0]
        expect(ref[18144..].abs.max).to be > 0
        [77, 128, 333].each { |size| expect(play(kit, clip, 24000, size: size)[0]).to eq(ref), "buffer size #{size}" }
        expect(play(kit, clip, 9000, size: 7)[0]).to eq(ref[0...9000])
      end
    end
  end

  # sf2-friction-1: the maintainer's four guesses at an octave down,
  # `.tune(-12)`, `.transpose(-12)`, `transpose: -12`, `tune: -12`, all
  # errors; then `mips: 200`, accepted without a word.
  describe 'transposing' do
    let(:io) { MB::Sound::GraphIO }

    it 'pitches every note by transpose: or #transpose (tune: and #tune are other names), printing transpose: on the sf2 call' do
      path = sine_font({ sample_modes: 1 })
      clip = m.seq(m::A4.n1)
      ref = freq(play(m.sf2(path, 0), clip, 48000)[0][2000..])
      expect(ref).to be_within(0.5).of(441)
      [
        m.sf2(path, 0, transpose: -12), m.sf2(path, 0).transpose(-12), m.sf2(path, 0, tune: -12.st), m.sf2(path, 0).tune(-5).transpose(-7.st),
      ].each do |inst|
        expect(inst.lineage).to eq([:sf2, :sf2, [path], { preset: 0, transpose: -12 }])
        expect(freq(play(inst, clip, 48000)[0][2000..])).to be_within(0.5).of(441 / 2.0)
      end
      expect(m.sf2(path, 0, transpose: 7).transpose(-7).lineage).to eq([:sf2, :sf2, [path], { preset: 0 }])
      expect(m.sf2(path, 0, transpose: 0.5).lineage[3]).to eq({ preset: 0, transpose: 0.5 })
      expect(m.sf2(path, transpose: 2).lineage[3]).to eq({ preset: [0, 0], transpose: 2 }) # the first preset
      expect { m.sf2(path, 0, transpose: 1, tune: 2) }.to raise_error(ArgumentError, /transpose: or tune: .*not both/)
      graph = m.synth(m.seq(m::A4.n8).notes, voices: 1) { |v| m.sf2(path, 0, transpose: -12).play(v) }
      expect(graph.to_ruby).to include(%{sf2(#{path.inspect}, preset: 0, transpose: -12).play(v)})
    end

    it 'saves and loads a transposed instrument, and prints other instruments as .transpose(n)' do
      dir = File.dirname(tmp_path('x'))
      FileUtils.cp(sine_font({ sample_modes: 1 }), File.join(dir, 'sine.sf2'))
      doc = <<~DOC
        graph 20, name: "s"
        inputs :midi
        synth(midi, voices: 1) { |v| sf2("sine.sf2", preset: 0, transpose: -12).play(v) }
      DOC
      File.write(File.join(dir, 't.mbg.rb'), doc)
      g = io.load(File.join(dir, 't.mbg.rb'), inputs: { midi: m.seq(m::A4.n1).notes })
      out = Numo::SFloat.hstack(Array.new(60) { g.sample(800).dup })
      expect(freq(out[2000..])).to be_within(0.5).of(441 / 2.0)
      text = io.dump(g, inputs: { midi: m.seq(m::A4.n1).notes })
      # (a format 20 document's SoundFont instrument keeps its DC: format
      # :sf2_dc, sampler_dc_spec.rb)
      expect(text).to include('sf2("sine.sf2", preset: 0, dc: :keep, transpose: -12)')
      # (format 20 names the keyword, so an older mb-sound says the document is newer)
      expect(io::FORMATS.key(:sf2_transpose)).to eq(20)
      expect(text).to match(/^graph #{io::FORMAT},/)
      expect(io::FORMAT).to be >= 20
      File.write(File.join(dir, 'back.mbg.rb'), text)
      back = io.load(File.join(dir, 'back.mbg.rb'), inputs: { midi: m.seq(m::A4.n1).notes })
      expect(io.dump(back, inputs: { midi: m.seq(m::A4.n1).notes })).to include('sf2("sine.sf2", preset: 0, dc: :keep, transpose: -12)')
      # a document of format 19 without it loads as before
      File.write(File.join(dir, 'old.mbg.rb'), doc.sub('graph 20,', 'graph 19,').sub(', transpose: -12', ''))
      old = io.load(File.join(dir, 'old.mbg.rb'), inputs: { midi: m.seq(m::A4.n1).notes })
      out = Numo::SFloat.hstack(Array.new(60) { old.sample(800).dup })
      expect(freq(out[2000..])).to be_within(0.5).of(441)

      # an instrument of a sample: <lineage>.transpose(n)
      s = m::Sample.new(Numo::SFloat.new(4800).rand(-0.5, 0.5), name: 'x')
      inst = m::Sampler::Instrument.new { |i| i.region(s) }
      t = inst.transpose(-3)
      expect(t.regions[0].tune).to eq(-3.0)
      expect(t.lineage).to be_nil # (prints region by region, the tune in each)
      expect(inst.transpose(0)).to equal(inst)
    end

    it 'keeps a track\'s transposed SoundFont instrument through a set document, and swaps it on a playing track' do
      dir = File.dirname(tmp_path('fonts/x'))
      FileUtils.mkdir_p(dir)
      FileUtils.cp(sine_font({ sample_modes: 1 }), File.join(dir, 'Spec_Sine.sf2'))
      MB::Sound::Sampler::FontPath.only = [dir]
      sessions = Array.new(2) { MB::Sound::Session.new(realtime: false, channels: 2, master_gain: 1) }
      a, b = sessions
      MB::Sound::Session.with_context(session: a) do
        MB::Sound.track(:lead, MB::Sound.sf2('Spec_Sine', 0))
        MB::Sound.bg(:lead, MB::Sound.seq(MB::Sound::A4.n1).loop)
        4.times { a.process_buffer(800) }
        MB::Sound.track(:lead, MB::Sound.sf2('Spec_Sine', 0, transpose: -12)) # (a playing track: rebuilds at its launch point)
        a.process_buffer(800)
        out = SpecBuffers.join(Array.new(150) { a.process_buffer(800)[0].dup })
        expect(freq(out[-24000..])).to be_within(0.5).of(441 / 2.0)
      end
      text = io.dump(a.arrangement, name: 'tr')
      expect(text).to include('track :lead, lead, sf2("Spec_Sine", preset: 0, transpose: -12)')
      io.load(text, session: b, base_dir: dir)
      expect(io.dump(b.arrangement, name: 'tr')).to include('track :lead, lead, sf2("Spec_Sine", preset: 0, transpose: -12)')
    ensure
      sessions&.each(&:close)
      MB::Sound.rewind
    end

    it 'refuses a number past a level spacing for mips:, naming transpose: for pitch' do
      path = sine_font
      expect { m.sf2(path, 0, mips: 200) }.to raise_error(ArgumentError, /sf2: mips: 200 isn't a level spacing.*up to 4\); pitch is transpose:/)
      expect { m.sf2(path, 0, mips: :octav) }.to raise_error(ArgumentError, /mips: :octav isn't a level spacing/)
      expect(m.sf2(path, 0, mips: 2).lineage[3]).to eq({ preset: 0, mips: 2 })
      expect(m.sf2(path, 0, mips: :raw).mips).to eq(:raw)
    end
  end

  describe 'graph documents' do
    let(:io) { MB::Sound::GraphIO }

    it 'reads fonts inside the document directory, prints sf2() calls, and copies fonts into bundles' do
      dir = File.dirname(tmp_path('x'))
      FileUtils.mkdir_p(File.join(dir, 'fonts'))
      FileUtils.cp(sine_font({ sample_modes: 1 }), File.join(dir, 'fonts', 'sine.sf2'))
      doc = <<~DOC
        graph 2, name: "s"
        inputs :midi
        synth(midi, voices: 1) { |v| sf2("fonts/sine.sf2", preset: 0).play(v) }
      DOC
      File.write(File.join(dir, 'ok.mbg.rb'), doc)
      notes = m.seq(m::A4.n8).notes
      g = io.load(File.join(dir, 'ok.mbg.rb'), inputs: { midi: notes })
      expect(g.sample(800).abs.max).to be > 0.05

      File.write(File.join(dir, 'abs.mbg.rb'), doc.sub('fonts/sine.sf2', File.join(dir, 'fonts/sine.sf2')))
      expect { io.load(File.join(dir, 'abs.mbg.rb'), inputs: { midi: m.seq(m::A4.n8).notes }) }.to raise_error(io::LoadError, /relative to the document/)
      File.write(File.join(dir, 'up.mbg.rb'), doc.sub('fonts/sine.sf2', '../sine.sf2'))
      expect { io.load(File.join(dir, 'up.mbg.rb'), inputs: { midi: m.seq(m::A4.n8).notes }) }.to raise_error(io::LoadError)

      font_path = File.join(dir, 'fonts', 'sine.sf2')
      notes = m.seq(m::A4.n8).notes
      graph = m.synth(notes, voices: 1) { |v| m.sf2(font_path, 0).play(v) }
      expect(graph.to_ruby).to include(%{sf2(#{font_path.inspect}, preset: 0).play(v)})
      saved = io.save(File.join(dir, 'out'), graph, name: 'out', bundle: true, inputs: { midi: notes })
      text = File.read(saved)
      expect(text).to match(%r{^asset "assets/sine.sf2", sha256: "\h{64}"$})
      expect(text).to include('sf2("assets/sine.sf2", preset: 0).play(v)')
      back = io.load(saved, inputs: { midi: m.seq(m::A4.n8).notes })
      expect(back.sample(800).abs.max).to be > 0.05
    end

    it 'prints instruments with per-zone values, pans, modulation, and layers region by region (bundles save the samples)' do
      dir = File.dirname(tmp_path('x'))
      path = font(
        samples: [{ name: 'a', data: SF2Writer.sine(441, 4410), loop: [0, 4400] }, { name: 'b', data: SF2Writer.sine(882, 4410), loop: [0, 4400] }],
        instruments: [
          { name: 'A', global: { sample_modes: 1 }, zones: [
            { key_range: [0, 59], pan: -300, release_vol_env: -1200, initial_filter_fc: 9000, sample_id: 0 },
            { key_range: [60, 127], vib_lfo_to_pitch: 30, mod_env_to_filter_fc: 1200, initial_filter_fc: 8000, sample_id: 0 },
          ] },
          { name: 'B', zones: [{ sample_modes: 1, key_range: [60, 72], sample_id: 1 }] },
        ],
        presets: [{ name: 'P', zones: [{ instrument: 0 }, { instrument: 1 }] }]
      )
      inst = m.sf2(path, 0).with_lineage(nil)
      notes = m.seq(m::C3.n8, m::E4.n8).notes
      graph = m.synth(notes, voices: 2) { |v| inst.play(v, seed: 1) }
      code = graph.to_ruby(inputs: { midi: notes })
      expect(code).to include('Sampler::Instrument.layered(Sampler::Instrument.new(')
      expect(code).to include('Sampler::ZoneMap.new([[0..59, 0..127, ')
      expect(code).to include('pan: -0.6')
      expect(code).to include('modulation: { sources: { mod_env: { env: { segments: ')

      saved = io.save(File.join(dir, 'zones'), graph, name: 'zones', bundle: true, inputs: { midi: notes })
      expect(Dir[File.join(dir, 'zones.mbg', 'assets', '*.flac')].length).to eq(2)
      ref = play_graph(m.synth(m.seq(m::C3.n8, m::E4.n8).notes, voices: 2) { |v| inst.play(v, seed: 1) })
      back = play_graph(io.load(saved, inputs: { midi: m.seq(m::C3.n8, m::E4.n8).notes }))
      expect(ref.zip(back).map { |a, b| (a - b).abs.max }.max).to be < 1e-4 # (FLAC assets at 24 bits)
      expect(ref[0].abs.max).to be > 0.05
    end
  end
end
