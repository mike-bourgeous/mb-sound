#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby
# A 60 second demo song arranged in time (`at: bar(5)` on a line,
# at_bar and every blocks, resume, outro): a two-voice fifth pad, a bass line, and synth
# drums, at 120 BPM (30 bars).  Master effects glue the mix with a soft
# clipper and wash the breakdown in a stereo reverb, whose tail spills
# over into the drop.
#
# Usage:
#     bin/songs/scheduled_song.rb             # plays live in the background session
#     bin/songs/scheduled_song.rb song.flac   # renders to a file instead (-f to overwrite)
#     bin/songs/scheduled_song.rb --graph     # prints a drawing of the graph at the start of the song
#     bin/songs/scheduled_song.rb --help      # all options
#
# Or in bin/sound.rb:
#     load 'bin/songs/scheduled_song.rb'
#     scheduled_song                          # live
#     render('song.flac', bars: 30) { scheduled_song }

require 'bundler/setup'
require 'mb-sound'
require_relative '../synths/fifth_pad'

module MB::Sound
  # The song's length in bars.
  SCHEDULED_SONG_BARS = 30

  # Starts the song on the current session (live, or inside a render block).
  def self.scheduled_song
    bpm 120

    # A four-bar progression; the bass follows the chord roots
    chords = seq(A2, F2, C3, G2).n1.legato(0.95).loop
    bass = [A1, F1, C2, G1].map { |r|
      n = r.number
      seq(n, n, nil, n + 12, n, nil, n + 7, n + 10).n8.legato(0.8)
    }.reduce(:|).loop

    beat = grid(16,
      kick:  'x...x...x...x..x',
      snare: '....x.......x...',
      hat:   'x.x.x.x.x.x.x.xX'
    ).loop

    # Levels are set so the mix stays below full scale without a limiter
    pad = fifth_pad(chords, cutoff: 1100).map { |c| c * 0.5 }
    bass_synth = bass.tone.ramp.at(1)
      .filter(:lowpass, cutoff: 200 + 1800 * bass.env(0.001, 0.12, 0.1, 0.05), quality: 4) *
      bass.env(0.003, 0.15, 0.6, 0.05) * 0.15
    kick = (40.constant + 90 * beat[:kick].env(0, 0.04, 0, 0.01)).tone.sine.at(1) * beat[:kick].env(0, 0.3, 0, 0.05) * 0.55
    # Linear decays for the snare and hats: about the length of the old
    # smoothstep envelopes (the default :analog curves sound too tight here)
    snare = noise.at(1).filter(:bandpass, cutoff: 1900, quality: 1.5) * beat[:snare].env(0, 0.12, 0, 0.05, curve: :linear) * 0.6
    hats = noise.at(1).filter(:highpass, cutoff: 7500) * beat[:hat].env(0, 0.025, 0, 0.02, sensitivity: 0.1..1, curve: :linear) * 0.16

    # A 32nd-note hat roll on the last beat of a bar, built fresh each time
    fill = -> {
      roll = seq(nil).n2.d | seq(42).n4.roll(32, velocity: 0.2..1.0)
      noise.at(1).filter(:highpass, cutoff: 6000) * roll.env(0, 0.02, 0, 0.01, sensitivity: 0.1..0.8, curve: :linear) * 0.2
    }

    # Master effects: a soft clipper keeps peaks under full scale
    glue = ->(c) { c.softclip(0.6, 0.98) }
    master { |mix| glue.call(mix) }

    # Intro: the pad swells in
    bg :pad, pad, fade: 2

    bg :bass, bass_synth, fade: 1, at: bar(5)

    bg :fill, fill.call, fade: 0, at: bar(8, beat: 4)
    at_bar(9) do
      bg :kick, kick, fade: 0
      bg :hats, hats, fade: 0
    end
    bg :snare, snare, fade: 0, at: bar(13)

    # A fill leading into every fourth bar from bar 16
    every(4, offset: 3) do
      bg :fill, fill.call, fade: 0 if (13..24).cover?(MB::Sound.transport.bar + 1)
    end

    # Breakdown: drums drop out, the bass fades, the pad carries on in a
    # big stereo reverb
    at_bar(17) do
      stop :kick, :snare, :hats, fade: 0
      stop :bass, fade: 2
      master { |l, r| [l, r].reverb(:hall, wet: -4.6.db).map(&glue) }
    end

    # Everything comes back dry, while the reverb's tail rings out
    at_bar(21) do
      master { |mix| glue.call(mix) }
      resume :kick, fade: 0
      resume :snare, fade: 0
      resume :hats, fade: 0
      resume :bass, fade: 0
    end

    # Fade out over the last five bars, silent right at 60 seconds
    outro fade: 5, at: bar(26)
  end

  song_script(bars: SCHEDULED_SONG_BARS) { scheduled_song } if main_script?(__FILE__)
end
