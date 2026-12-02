module MB
  module Sound
    # The key walk (G4, generative-g4, 2026-10-29; the written form too
    # since gen-midi-2, maintainer 2026-10-30: "Follow the walk"): the
    # yo scale on D, G, A, and E (a Markov chain, a key every 16 bars,
    # blending over the last 4: a 384-bar loop, 25.6 minutes at 60 BPM,
    # on the timeline, so the written arch and the endless form walk the
    # same keys), which all hold D, E, and A, so the bowls, rin, gong,
    # and rain stick ring true in every key while the drone (the root, one
    # 8-bar note per 8 bars), the koto (quarter notes, about four per 8
    # bars, as the maintainer's "slow the koto" and "maybe half as many
    # notes" had the written line), and the harp follow it.  Until
    # gen-midi-2 the written form played a fixed D drone and hand-written
    # D lines, and the generator swapped these in with use:.
    module Genre
      # The ambient template's key walk (see the comment above), shared by
      # its generators.
      module Ambient
        extend Library::Generators::NoteNames # (D2, G1)

        module_function

        # The keys, one every 16 bars (a Markov chain on the yo scale's
        # roots D, G, A, E; seed 61).
        def keys
          MB::Sound.markov(d: { g: 2, a: 2, e: 0.5 }, g: { d: 2, a: 0.5 }, a: { d: 2, e: 1 }, e: { a: 2, d: 1 }, seed: 61).take(24)
        end

        # The drone's root of each key.
        def roots = { d: D2, g: G1, a: A1, e: E2 }

        # The walk: the yo scale on each key with its root weighted, held 12
        # bars and blended over 4 into the next, looping every 384 bars.
        def walk
          r = roots
          MB::Sound.harmony(keys.each_with_index.flat_map { |k, i|
            w = MB::Sound.scale(:yo, k).weights + MB::Sound.tones(r[k]) * 0.5
            [[(16 * i).bars, w], [(16 * i + 12).bars, w]]
          }.to_h, loop: 384.bars)
        end

        # The roots, stepping with the walk's keys (the drone's harmony).
        def bass
          r = roots
          MB::Sound.harmony(keys.each_with_index.to_h { |k, i| [(16 * i).bars, [r[k]]] }, curve: :step, loop: 384.bars)
        end
      end
    end

    Library::Generators.generator :ambient_roots, instrument: :ambient_drone, tags: %i[ambient drone bass],
      about: "The ambient walk's root, one 8-bar note per 8 bars (G1..F#2): D2, G1, A1, E2 as the keys walk",
      params: -> { { seed: 1, harmony: Genre::Ambient.bass } } do |seed:, harmony:|
      strikes(harmony.over(G1..Fs2), every: 8.bars, length: 8.bars, chance: 1.0, gap: 1, sharpen: 4, velocity: 0.7, note: 8.bars, seed: seed)
    end

    Library::Generators.generator :ambient_motif, instrument: :ambient_koto, tags: %i[ambient lead motif],
      about: 'A sparse koto motif on the key walk: quarter notes, about four per 8 bars, a b a c (G4..G5 around D5)',
      params: -> { { seed: 2, harmony: Genre::Ambient.walk, density: (0.0..1.0).at(0.1), mutate: (0.0..1.0).at(0.2) } } do |seed:, harmony:, density:, mutate:|
      motifs(harmony, 32, step: 1.n4, form: %i[a b a c], answer: { b: :a }, density: density, vary: 0.3, mutate: mutate, evolve: 2,
                          range: G4..G5, around: D5, velocity: 0.45..0.8, legato: 1.0, seed: seed)
    end

    Library::Generators.generator :ambient_figure, instrument: :ambient_harp, tags: %i[ambient arp harp motif],
      about: 'A swung harp figure on the key walk: sixteenths, a a b a (G4..E5 around B4), swing 0.6',
      params: -> { { seed: 3, harmony: Genre::Ambient.walk, density: (0.0..1.0).at(0.45), mutate: (0.0..1.0).at(0.15) } } do |seed:, harmony:, density:, mutate:|
      motifs(harmony, 16, step: 1.n16, form: %i[a a b a], answer: { b: :a }, density: density, vary: 0.2, mutate: mutate,
                          range: G4..E5, around: B4, velocity: 0.5..0.8, seed: seed).swing(0.6)
    end

    # The endless form (G4): moods by a Markov chain, each for 4 to 16
    # bars (16 to 64 s), the arch's dissolve leading into a new emerge:
    # `genre(:ambient).endless.play` plays forever, the key walking under
    # it as under the written arch (bin/songs/endless.rb); `.generative`
    # plays 12 moods.
    Library::Generators.flow :ambient_chain, genre: :ambient, sections: 12, tags: %i[ambient markov moods],
      about: 'Moods with no end: emerge, drift, bloom, hush, tide, dissolve (into a new emerge), 4 to 16 bars each',
      bars: { emerge: 8, drift: [8, 16], bloom: [8, 16], hush: [4, 8], tide: [8, 16], dissolve: 8 },
      params: -> { { seed: 60 } } do |seed:|
      markov(emerge: { drift: 1 },
             drift: { bloom: 3, hush: 1, tide: 1, drift: 0.5 },
             bloom: { tide: 2, hush: 1.5, drift: 1 },
             hush: { drift: 2, tide: 1, emerge: 0.5 },
             tide: { hush: 2, drift: 1.5, dissolve: 0.5 },
             dissolve: { emerge: 1 }, seed: seed)
    end

    # Zen ambient soundscapes, from the persona panel (2026-10-13): Kaede
    # Rowntree's research (research-persona-zen,
    # research/persona-panel/zen/research.md: Eno's tape loops, kankyō
    # ongaku, Hainbach, Four Tet) and "Tin Roof, Slow River"
    # (bin/songs/tin_roof.rb, instruments in bin/synths/ambient.rb and
    # presets/ambient_*.mbg.rb; the rain and river live in the song).
    Genre.define :ambient, 'Ambient (zen soundscape)' do
      about 'An arch with no drums: a drone, singing bowls on loops that never line up, ' \
            'a sparse pentatonic motif with chance notes, gong strokes, a rain stick, a still point of near silence.'
      tempo 60, range: 50..80
      meter 4, 4
      phrases 4, 8, 16
      key :yo, :d

      flow do
        emerge   8
        drift    16
        bloom    16
        hush     8
        tide     16
        dissolve 8
      end

      # Loops in seconds (Eno's incommensurable tape loops), on clocks of
      # their own (genre-fixes, 2026-10-18, on time-automation's clocks):
      # each clip spans one period of its clock, which counts from the
      # session's start, so a bowl dropped by a scene and brought back
      # comes in where it would have been, and tempo changes don't move it.
      # (Until then: whole notes at 60 BPM, 197/40 for 19.7 s.)
      clip :bowl_a, events([0, 1/8r, D4, 0.8], length: 197/40r, loop: true).clocked(19.7.seconds)
      clip :bowl_b, events([0, 1/8r, A3, 0.7], length: 233/40r, loop: true).clocked(23.3.seconds)
      clip :rin, events([0, 1/16r, E5, 0.6], length: 311/40r, loop: true).clocked(31.1.seconds)
      clip :gong, seq(D2).n1
      clip :stick, seq(D5, T, T).n1
      clip :weather, seq(R).n1.loop # (rain and wind ignore their notes)

      # The key walk and what follows it (the drone, the koto motif, the
      # harp figure): L.gen.ambient_roots, L.gen.ambient_motif, and
      # L.gen.ambient_figure, defined above the template (Genre::Ambient).
      clip :drone, L.gen.ambient_roots.()
      clip :motif, L.gen.ambient_motif.()
      clip :harp, L.gen.ambient_figure.()

      knob :space, 0.5, range: 0.0..1.0   # the rooms' level (bowls, rin, gong, koto, harp)
      knob :wear, 0.6, range: 0.0..1.0    # how old the tape is (koto, harp; 0.6 like the presets, textures-5)
      knob :shimmer, -7.0, range: -12.0..7.0 # the gong's shimmer tuning in semitones (turn it while a stroke rings)
      knob :spread, 0.7, range: 0.0..1.0   # the gong's shimmer width (0 mono, 1 wide)
      knob :drizzle, 0.4, range: 0.0..1.0  # how hard it rains (level and density feel)
      knob :gust, 0.5, range: 0.0..1.0     # how hard the wind blows

      role :drone, :ambient_drone, level: -7.2.db, about: 'two sine generators drifting against each other on the root and fifth'
      role :bowls, :ambient_bowl, level: 7.9.db, params: { space: :space }, about: 'singing bowl strikes, every partial a beating doublet'
      role :bowls2, :ambient_bowl, level: 7.9.db, params: { space: :space }, about: 'a second bowl on its own loop length'
      role :rin, :ambient_rin, level: 2.2.db, params: { space: :space }, about: 'a small rin, the still point'
      role :gong, :ambient_gong, params: { space: :space, tune: :shimmer, spread: :spread }, level: 4.2.db, about: 'a tam-tam stroke whose shimmer blooms over seconds'
      role :motif, :ambient_koto, level: -3.4.db, params: { space: :space, wear: :wear }, about: 'a sparse FM koto motif, humanized, some notes by chance'
      role :harp, :ambient_harp, params: { space: :space, wear: :wear }, level: -14.2.db, about: 'a swung Karplus-Strong figure'
      role :stick, :ambient_rainstick, level: -9.7.db, about: 'a rain stick tipping across'
      # The weather (genre-fixes, 2026-10-18; Kaede: the rain and river
      # lived in the song, not the template): dust drops and drifting noise
      # into a :weather bus that adds tape hiss gated by the weather
      # sounding (Genre::Patches.hiss), so the hiss stops with the sound
      role :rain, :rain, level: -13.4.db, params: { level: :drizzle }, to: :weather, about: 'rain: dust drops pinging, a pink-noise bed that wanders, slow gusts'
      role :wind, :wind, level: -15.1.db, params: { level: :gust }, to: :weather, about: 'wind: brown noise through a drifting bandpass, in gusts'
      bus :weather, [:hiss]

      scene :emerge, drone: :drone, rain: :weather, space: 0.5, wear: 0.6, drizzle: [0.4, { from: 0, over: 4 }]
      scene :drift, drone: :drone, bowls: :bowl_a, bowls2: :bowl_b, rain: :weather
      scene :bloom, drone: :drone, bowls: :bowl_a, bowls2: :bowl_b, gong: :gong, motif: :motif, harp: :harp, rain: :weather, drizzle: [0.2, { over: 8 }]
      # (the hush drops the second bowl; the tide brings it back in phase)
      scene :hush, bowls: :bowl_a, rin: :rin, wind: :weather, gust: [0.5, { from: 0, over: 4 }]
      scene :tide, drone: :drone, bowls: :bowl_a, bowls2: :bowl_b, rin: :rin, stick: :stick, gong: :gong, motif: :motif, harp: :harp,
                   rain: :weather, wind: :weather, drizzle: [0.7, { over: 8 }], gust: [0.3, { over: 8 }]
      scene :dissolve, bowls: :bowl_a, bowls2: :bowl_b, rin: :rin, motif: :motif, harp: :harp, rain: :weather,
                       wear: [0.7, { over: 4 }], space: [0.8, { over: 4 }], drizzle: [0.1, { over: 8 }]

      # The endless form (G4): L.flow.ambient_chain, defined above the
      # template.
      generator L.flow.ambient_chain

      loudness(-19..-16)
      true_peak(-1.db)
      master :quiet # (mastering-2, 2026-10-17: the maintainer's Bench pick)
      master_gain 0.db

      tip 'No verse and chorus: an arch or a tide (emerge, bloom, a still point, return, dissolve).  Most pieces run 6-60 minutes.'
      tip 'Hold a scene for minutes: `go :drift` and let it run (or `loop!` inside the flow); the loops in seconds and the weather keep moving, so nothing repeats, and `turn :drizzle, 0.8, over: 16` is a whole section.'
      tip 'Loops of incommensurable lengths in seconds (19.7, 23.3, 31.1 s) never line up the same way twice: the phase drift is the composition.  Put each on its own clock (clip.clocked(19.7.seconds)): it counts from the session start, so a loop dropped by a scene comes back where it would have been.'
      tip 'Silence is an instrument: few notes, wide gaps, a pentatonic or modal set (here the yo scale: D E G A B), drones on the root and fifth.'
      tip 'Protect tails: long rooms with pre-delay and damping, and let the form ring everything out at the end.'
      tip 'Master quiet (-16 to -18 LUFS, -1 dBTP; a limiter as a safety, not a sound); a loudness range of 8-15 LU is normal.  Rain and wind are filtered noise and pinged drops (roles :rain and :wind into the :weather bus, its tape hiss gated by `sounding` so it stops with the weather).'
    end
  end
end
