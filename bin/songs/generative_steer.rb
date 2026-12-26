#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# Knob-steered generators over a form (the generative layer's phase G3;
# design/notes/generative.md, "Steering"): a dark D phrygian groove at 124
# BPM where every part is a generator and three knobs steer them:
#   :energy  the drums (beats: rows thin below 0.5 and fill above it; a
#            raised energy only adds hits) and the acid bass (rhythm: one
#            melodic row walking the chord tones)
#   :density how many notes the pluck lead's motifs play (motifs density:
#            thinned or filled around 0.5; the same density brings the same
#            notes back)
#   :wander  how far the motifs have mutated from their first form
#            (motifs mutate:)
# The drums and bass (beats, rhythm) read :energy for the start of every
# beat, so a turn lands on the next beat; the lead reads its knobs once a
# bar, a beat before it starts, for the bar's start; a take replays
# exactly what was decided (generative.md, "When steered values are
# read").  `turn :energy, 2.bars.lfo.square.at(0.2..0.9)` alternates busy
# and sparse bars from bar 1.  The intro opens with a recorded
# gesture, `turn :density, 0 => 0.2, 8.bars => 0.9`: the lead fills in
# bar by bar.  The sections turn the rest (build: energy up over 8 bars,
# the motifs wandering; breakdown: energy down; drop: everything up;
# outro: down over 4 bars).  The lead plays in one register (A3..A5
# around E4) throughout.
#
# Usage:
#     bin/songs/generative_steer.rb                       # plays live in the background session
#     bin/songs/generative_steer.rb steer.flac            # renders 32 bars to a file (-f to overwrite)
#     bin/songs/generative_steer.rb --fixed steer.flac    # the same generators with the knobs held at 0.5 (no steering)
#     bin/songs/generative_steer.rb -s 3 steer.flac       # other lines and beats, the same form
#     bin/songs/generative_steer.rb --stems stems/ steer.flac   # each track too
#     bin/songs/generative_steer.rb --help                # all options
#
# Or in bin/sound.rb, steering by hand:
#     load 'bin/songs/generative_steer.rb'
#     generative_steer(form: false)       # tracks, knobs, and the groove scene; no form
#     turn :energy, 0.9, over: 4          # a build, a beat at a time
#     turn :density, 0.15                 # the lead thins out from the next phrase
#     turn :wander, 0.8, over: 8          # the motifs drift from home...
#     turn :wander, 0                     # ...and come straight back
#     ruby track(:drums)                  # the beats(...) call as Ruby
#
# Snippets:
#     knob :energy, 0.4
#     bg :d, tr909(beats(16, hold: 2, energy: knob(:energy)) { kick [1, 0, 0, 0] * 4, keep: [0, 4, 8, 12]; hat euclid(10, 16), mutate: 0.5 })
#     turn :energy, 0 => 0.1, 4.bars => 0.95     # a gesture: the beat grows from nothing
#     bg :d, tr909(L.gen.beat.techno(energy: knob(:energy)))    # the song's beat from the library (L.gen.generative_steer lists its parts)
#     knob :busy, 0.3
#     bg :h, tr909(generate(1.bar, busy: knob(:busy), values: [F2s]) { |cycle, dice, busy:|
#       16.times.filter_map { |i| [i * 1/16r, 1/32r, F2s, 0.6] if dice.rand(:hat, i) < busy }
#     })

require 'bundler/setup'
require 'mb-sound'
require_relative '../synths/acid'
require_relative '../synths/pluck'
require_relative '../synths/fifth_pad'

module MB::Sound
  # The piece's length in bars (the form's).
  GENERATIVE_STEER_BARS = 32

  # The generators are library entries (lib-gen-1; defined in
  # lib/mb/sound/library/generators/generative_steer.rb): the drums
  # L.gen.beat.techno (an evolving techno beat, thinned and filled by
  # energy), the bass L.gen.acid_rhythm (one melodic row walking the
  # chord tones low, D2..D3), the lead L.gen.phrygian_motif (one-bar
  # phrases of sixteenths with phrase memory, density and mutate
  # steered), all on the D phrygian harmony
  # (Library::Generators::GenerativeSteer.harmony).

  # Sets up knobs, tracks, scenes, and (with +form+) the form on the
  # current session; without a form, the build scene plays.  +steer+ false
  # holds every knob at 0.5 (the generators as unsteered, for A/B
  # listening).  Returns the clips (a Hash: drums, bass, lead, pad).
  def self.generative_steer(seed: 5, steer: true, form: true)
    bpm 124
    start = steer ? { energy: 0.3, density: 0.2, wander: 0.05 } : Hash.new(0.5)
    knob :energy, start[:energy], range: 0.0..1.0
    knob :density, start[:density], range: 0.0..1.0
    knob :wander, start[:wander], range: 0.0..1.0

    track(:drums) { |clip| tr909(clip, shuffle: 0) * 0.8 }
    track(:bass) { |clip| acid_voice(clip, cutoff: 260, reso: 0.55, env_mod: 2.5) * 0.55 }
    track(:lead) { |clip| clip.synth(voices: 3) { |v| pluck_voice(v, sustain: 1.2, brightness: 9) }.delay(3.n16, feedback: 0.3, dry: 0, wet: 0.25) * 3.2 }
    track(:pad) { |clip| stereo(*fifth_pad(clip, voices: 2, cutoff: 700, release: 2)) * 0.4 }

    drums = L.gen.beat.techno(seed: seed, energy: knob(:energy))
    bass = L.gen.acid_rhythm(seed: seed + 1, energy: knob(:energy))
    lead = L.gen.phrygian_motif(seed: seed + 2, density: knob(:density), mutate: knob(:wander))
    pad = seq(*Library::Generators::GenerativeSteer.chords).len(2.bars).loop

    scene :intro, drums: drums, lead: lead, pad: pad
    scene :build, drums: drums, bass: bass, lead: lead, pad: pad
    scene :breakdown, lead: lead, pad: pad
    scene :drop, drums: drums, bass: bass, lead: lead
    scene :outro, drums: drums, lead: lead, pad: pad

    # (the parts are full scale; 4 dB into the limiter)
    master { |mix| (mix * 4.db).limit }
    clips = { drums: drums, bass: bass, lead: lead, pad: pad }
    unless form
      go :build, at: :now
      return clips
    end

    if steer
      # The recorded gesture: the lead fills in over the intro
      turn :density, 0 => 0.2, 8.bars => 0.9
      flow do
        intro 8, energy: [0.55, over: 8]
        build 8, energy: [0.85, over: 8], wander: [0.45, over: 8]
        breakdown 4, energy: 0.1, density: [0.35, over: 2]
        drop 8, energy: 0.95, density: 0.75, wander: 0.65
        outro 4, energy: [0.2, over: 4], density: [0.2, over: 4]
      end
    else
      flow do
        intro 8
        build 8
        breakdown 4
        drop 8
        outro 4
      end
    end
    clips
  end

  if main_script?(__FILE__)
    song_script(
      bars: GENERATIVE_STEER_BARS,
      seed: [5, Integer, '-s', 'The seed of every generator (the form stays)', 0..1_000_000],
      fixed: [false, 'Hold every knob at 0.5 (no steering), for A/B listening'],
    ) { |p| generative_steer(seed: p.seed, steer: !p.fixed) }
  end
end
