# mb-sound

[![Tests](https://github.com/mike-bourgeous/mb-sound/actions/workflows/test.yml/badge.svg)](https://github.com/mike-bourgeous/mb-sound/actions/workflows/test.yml)

A library of simple Ruby tools for processing sound, and a DSL (Domain-Specific
Language) for building signal processing chains.  This is a companion library
to an [educational video series I'm making about sound][0].

You'll find functions for loading and saving audio files, playing and recording
sound in realtime (on Linux, and only for really simple algorithms), generating
sounds with subtractive, FM, and AM synthesis, and plotting sounds.

https://user-images.githubusercontent.com/5015814/115160392-c485e500-a04c-11eb-8b5f-675f3c3eef8c.mp4

This is written in Ruby for speed of prototyping, convenience of the Ruby
command line, and for the sake of novelty.  Another reason is that, if we can
write sound algorithms that work fast enough in Ruby, then they'll definitely
be fast enough when ported to e.g. C, Rust, GLSL, etc.

More information may be added here as the video series progresses.  For now,
the most interesting things you'll want to know about using this library are
installing the dependencies, and launching the interactive command line.

You might also be interested in [mb-math][4], [mb-geometry][5], and
[mb-util][6].

## Make music with it

mb-sound is also an instrument for musicians who write a little code:
synths, drum machines, samplers, effects, and a live set of tracks,
scenes, and song forms, all played from a Ruby console or a song file,
and rendered to files you can share.

- **The guide**: [docs/guide](docs/guide/README.md), from a first sound
  to a live set, a finished render, and sounds of your own.  In the
  console, `guide` lists its chapters and `guide :drums` shows one.
- **Help in the console**: `help` (a one-screen sheet of commands),
  `help :knobs` (a topic with examples to try), `help /reverb/` (search).
- **Lessons**: `lesson` lists guided lessons that check each step.

## Quick start

Clone the repo, follow the [installation instructions
below](#installation-and-usage) (or use Docker: [DOCKER.md](DOCKER.md)), then
run `bin/sound.rb`.

### The first five minutes

```ruby
help              # the one-screen sheet of commands; help :knobs etc. for topics
guide             # the guide's chapters; guide :first_sounds to start reading
lesson :set       # a guided lesson: tracks, scenes, and a song form, step by step
demo              # a small set (the Night Bus), paused at bar 1; `play_form demo.form`
play C4.saw.lp4(800).at(-20.db)   # Ctrl-C stops it
render 'first.flac', C4.saw.lp4(800).at(-20.db), seconds: 4       # no sound card needed
```

Without a sound card (in a container, over SSH), `OUTPUT_TYPE=null
bin/sound.rb` plays silently and `render` writes files to listen to elsewhere;
`bin/audio_check.rb --list` shows the devices mb-sound can see.

### A script

A Ruby file that starts with `require 'mb/sound/dsl'` gets every console
command and note name at its top level (chapter 3 of the guide has more,
including song files that render with `-o`):

```ruby
require 'mb/sound/dsl'

render 'arp.flac', seq(C4, E4, G4, C5).n8.loop.synth(voices: 4) { |v| v.hz.saw.lp4(1200) * v.amp_env }, bars: 2
```

Run it with `ruby arp.rb` (or `bundle exec ruby arp.rb` inside the
mb-sound folder).

The scripts in `bin/` (`bin/effects/`, `bin/synths/`, `bin/songs/`) use the
script helpers (`effect_script`, `synth_script`, `song_script`); run any of them
with `--help`.

### Some sounds

Try these first, then look at the examples section below:

```ruby
# Mixing different sounds together
play file_input('sounds/synth0.flac') * 120.hz.fm(360.hz.at(1000))

# Badly tuned radio/robot effect
play (input * 400.hz * 10).softclip.filter(150.hz.highpass(quality: 4))

# Old telephone
play (input * 400.hz.at(0.5..1.0) * 10).softclip(0, 1).filter(250.hz.highpass(quality: 4)).filter(3500.hz.lowpass(quality: 2)).softclip

# Simple musical rhythm
play (
  (
    (
      D4.triangle *
      4.hz.saw.at(1..0).filter(100.hz.lowpass) *
      0.125.hz.triangle
    ) + (
      (D2.triangle + noise.at(-46.db)) *
      2.hz.saw.at(1..0).filter(100.hz.lowpass)
    ) + (
      D1.square.filter(1000.hz.lowpass(quality: 4)) *
      0.5.hz.saw.at(1..0).filter(100.hz.lowpass) *
      (1/32.0).hz.triangle
    )
  ) * 4
).softclip(0, 0.8)

# Simulating a PWM oscillator with a clipped triangle wave
square_lfo = 0.6.hz.square.at(0.5..6.5).smooth(0.15)
play 0.5 * (400.hz.triangle.at(10) + square_lfo).clip(-0.2, 0.2).filter(50.hz.highpass)

# Saving a tone to an audio file
write('/tmp/ramp.flac', D3.saw * adsr(0.2, 0.2, 0.1, 0.4), overwrite: true)
play '/tmp/ramp.flac'

# Some hi-hat rhythms
# (ramps in dB, converted to gains with 10 ** (dB / 20))
play 1000.hz.sine.noise.at(-30.db).filter(7000.hz.highpass(quality: 10)).filter(12345.hz.lowpass(quality: 4)) * (10 ** (1.25.hz.saw.with_phase(0.5).at(0..-60) / 20) + 10 ** (2.5.hz.saw.at(-10..-70) / 20))
play 1000.hz.sine.noise.at(-30.db).filter(7000.hz.highpass(quality: 10)).filter(12345.hz.lowpass(quality: 4)) * (10 ** (5.hz.saw.with_phase(0.5).at(0..-60) / 20) + 10 ** (5.hz.saw.at(-10..-70) / 20))

# Heavily distorted synth kick
play (2.5.hz.saw.at(1.85) ** 13).filter(10.hz.highpass).softclip(0.1, 0.6).filter(cutoff: 2.5.hz.saw.at(1..0) ** 10 * 0.2.hz.sine.at(120..300) + 40, quality: 14).filter(40.hz.highpass).softclip

# Thick bass
play (((42.5.hz.sine + 85.hz.triangle + 42.5.hz.saw) * amp_env(0.01, 0.1, 0.15, 0.1, curve: :dx)).filter(:lowpass, cutoff: 85.constant * filter_env(0.01, 0.1, 0.5, 0.1, depth: 4.5), quality: 3) * 8.db).softclip(0.1, 1)

# MIDI control
play (((midi.hz.sine + midi.hz.transpose(1.oct).triangle + midi.hz.saw) * midi.amp_env(0.01, 0.1, 0.15, 0.1, curve: :dx)).filter(:lowpass, cutoff: midi.cutoff(85, env: midi.filt_env(0.01, 0.1, 0.5, 0.1, depth: 4.5)), quality: 3) * 8.db).softclip(0.1, 1)

# A polyphonic MIDI synth (one graph per voice; `v` is the voice's notes)
play synth(voices: 6) { |v| v.hz.saw.filter(:lowpass, cutoff: v.cutoff(800), quality: v.quality(4)) * v.amp_env }

# Oversampling (this tells all graph nodes before .oversample to run at 4x
# their previous sample rate)
play 123.hz.saw.at(1)
  .pm(61.5.hz.triangle.at(0.32).adsr(0.05, 1.5, 0.7, 1, curve: 10)) # PM depth in cycles
  .adsr(0.2, 0.5, 0.75, 1, curve: 20)
  .filter(:lowpass, cutoff: 100 + 3200 * adsr(0.2, 1.95, 0.05, 1, curve: 40), quality: 9)
  .softclip
  .oversample(4)

# Quantization/decimation
play 123.hz.saw.at(1)
  .pm(61.5.hz.triangle.at(0.32).adsr(0.05, 1.5, 0.7, 1, curve: 10)) # PM depth in cycles
  .adsr(0.2, 0.5, 0.75, 1, curve: 20)
  .filter(:lowpass, cutoff: 100 + 1600 * adsr(0.2, 1.95, 0.05, 1, curve: 40), quality: 0.7)
  .softclip
  .quantize(6.bits).oversample(0.125, mode: :libsamplerate_zoh)
```

## Examples

These examples can be run in the `bin/sound.rb` interactive environment.  There
are other examples in the scripts under the `bin/` directory, such as an FM
synthesizer in `bin/synths/fm_synth.rb` and a flanger effect in
`bin/effects/flanger.rb`.

### Generating tones

```ruby
# Oscillators play until stopped (Ctrl-C); an envelope without a gate
# releases after hold: seconds and ends the note
def note(tone, seconds) = tone.adsr(0.005, 0.05, 0.8, 0.05, hold: seconds)

5.times do
  play note(100.hz.triangle.at(-6.db), 0.25)
  play note(133.hz.triangle.at(-6.db), 0.25)
  play note(150.hz.triangle.at(-6.db), 0.25)
  play note(100.hz.triangle.at(-6.db), 0.25)
  play note(200.hz.saw.at(-9.db), 1.6)
end
```

You can play different tones in each channel:

```ruby
# Stereo octave
play [200.hz, 100.hz]

# Binaural beat
play [100.hz, 103.hz]

# Surround sound chord
play [100.hz, 200.hz, 300.hz, 400.hz, 500.hz, 600.hz, 250.hz, 333.hz].map(&:triangle)
```

#### Noise

```ruby
# Mono
play noise

# Stereo
play [noise, noise]

# Brown(ish)
play noise.at(2).filter(30.hz.lowpass1p).softclip
```

#### Simple AM tones

```ruby
play 123.hz * 369.hz
```

#### Simple FM tones

Frequency modulation is also possible:

```ruby
play 123.hz.fm(369.hz.at(1000))
```

#### MIDI input

The graph DSL makes it very easy to incorporate MIDI into sound generation:

```ruby
play (midi.hz.saw.at(-6.db) * midi.amp_env).filter(:lowpass, cutoff: (midi.frequency * midi.cc(1, range: 1.3..16)), quality: 4).oversample(16).softclip.oversample(2)

# Polyphonic, with a voice per note
play synth(voices: 6) { |v| v.hz.saw.at(-6.db).filter(:lowpass, cutoff: v.cutoff(400), quality: v.quality(4)) * v.amp_env }

# The same from a MIDI file
play midi_file('spec/test_data/c_major.mid').synth(voices: 6) { |v| v.hz.saw.at(-6.db) * v.amp_env }
```

`midi` and `midi_file(name)` are `MB::Sound::Notes` (`lib/mb/sound/notes.rb`):
notes and controllers as signals.  See `MB::Sound::Synth` (`lib/mb/sound/synth.rb`) for
polyphonic synths, and the scripts in `bin/synths/` for more.

### Calculating wavelength and frequency

There are DSL methods for working with distances and wavelengths:

```ruby
1.hz.wavelength
# => 343 meters

343.meters.hz
# => #<MB::Sound::Pitch 1.0 Hz>
```

You can convert between feet and meters:

```ruby
1000.hz.wavelength.feet
# => 1.1253280839895015 feet

1.foot.meters
# => 0.30479999999999996 meters
```

### Filtering sounds

Filters delay and/or change the volume of different frequencies.

```ruby
tone = 432.hz.saw
filtered = 432.hz.saw.filter(1500.hz.lowpass(quality: 0.25))

# Compare the unfiltered and filtered tones
plot [tone, filtered], samples: 48000*3/432.0

play filtered
```

```
      +---------------------------------------------------------------------------------+
 0.08 |-+      ***+*         +           +****       +           +  ****    +         +-|
 0.06 |-+    ***   *                   ***   *                   ***   *      0 *******-|
 0.04 |-+  ***     *                 ***     *                 ***     *              +-|
 0.02 |-***        *              ****       *               ***       *              +-|
    0 |**          *            ***          *            ***          *              +-|
      |            *          ***            *          ***            *          ***   |
-0.02 |-+          *       ***               *       ****              *        ***   +-|
-0.04 |-+          *     ***                 *     ***                 *     ***      +-|
-0.06 |-+          *   ***                   *   ***                   *   ***        +-|
-0.08 |-+         +****      +           +   ****    +           +     * ***+         +-|
      +---------------------------------------------------------------------------------+
      0           50        100         150         200         250        300         350

      +---------------------------------------------------------------------------------+
 0.08 |-+         +          +           +           +           +          +         +-|
 0.06 |-+         **                        **                        **      1 *******-|
      |         *** *                     *** *                     *** *               |
 0.04 |-+    ***    **                  ***   **                  ***   **            +-|
 0.02 |-+ ****       *               ****      *                ***      *            +-|
    0 |****          **            ***         **            ***         **           +-|
-0.02 |-+             ***       ****            ***       ****            ***         +-|
-0.04 |-+               *********                 *********                 ********* +-|
      |                                                                                 |
-0.06 |-+                                                                             +-|
-0.08 |-+         +          +           +           +           +          +         +-|
      +---------------------------------------------------------------------------------+
      0           50        100         150         200         250        300         350
```

### Playing a sound file

```ruby
play 'sounds/sine/sine_100_1s_mono.flac', gain: -6.db
```

You can also plot the spectrum of a playing sound instead of its waveform:

```ruby
play 'sounds/sine/log_sweep_20_20k.flac', spectrum: true
```

You can filter the sound as well:

```ruby
play file_input('sounds/synth0.flac').filter(1500.hz.lowpass(quality: 8))
```

### Loading a sound file into memory

```ruby
data = read 'sounds/sine/sine_100_1s_mono.flac'
# => [Numo::DFloat#shape=[48000]
# [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1.19209e-07, ...]]
play data, sample_rate: 48000
```

### Plotting sounds

Plots are drawn in the terminal by `MB::Sound::Plot` (pure Ruby, no gnuplot):
Braille lines by default, with other looks (`PLOT_LOOK=blocks`, `mosaic`,
`quad`, `spark`, `ascii`), true color where the terminal has it, and inline
images in iTerm2, kitty, and Konsole (`plot ..., graphical: true`).

```ruby
plot 100.hz.saw
```

```
0
    │       ⠨      ⠨⣀⠴⢺    ⠅      ⠨       ⠅      ⠅     ⢀⡨⢾      ⠅      ⠅
    │       ⠨    ⢀⡤⠾⠁ ⢸    ⠅      ⠨       ⠅      ⠅   ⣠⠞⠉⠨⠈⡆     ⠅      ⠅
    │       ⠨  ⣠⠞⠉ ⠨  ⢸    ⠅      ⠨       ⠅      ⠅⣠⠔⠋⠁  ⠨ ⡇     ⠅      ⠅
 0.5┤⠂⠂⠂⠂⠂⠂⠂⣪⠖⠋⠂⠂⠂⠂⠪⠂⠂⢺⠂⠂⠂⠂⠇⠂⠂⠂⠂⠂⠂⠪⠂⠂⠂⠂⠂⠂⠂⠇⠂⠂⠂⠂⣂⡶⠟⠂⠂⠂⠂⠂⠂⠪⠂⡇⠂⠂⠂⠂⠂⠇⠂⠂⠂⠂⠂⠂⠇⠂⠂⠂⠂
    │    ⣀⠴⠚⠩      ⠨  ⢸    ⠅      ⠨       ⠅ ⢀⡠⠞⠁ ⠅      ⠨ ⡇     ⠅      ⠅
    │ ⢀⡤⠞⠁  ⠨      ⠨  ⠘⡄   ⠅      ⠨       ⡥⠞⠉    ⠅      ⠨ ⡇     ⠅      ⠅
 0.0┤⠞⠍⠄⠄⠄⠄⠄⠬⠄⠄⠄⠄⠄⠄⠬⠄⠄⠄⡇⠄⠄⠄⠅⠄⠄⠄⠄⠄⠄⠬⠄⠄⠄⠄⣤⠴⠏⠅⠄⠄⠄⠄⠄⠄⠅⠄⠄⠄⠄⠄⠄⠬⠄⡇⠄⠄⠄⠄⠄⠅⠄⠄⠄⠄⠄⠄⠅⠄⠄⢄⡤
    │       ⠨      ⠨   ⡇   ⠅      ⠨ ⣀⡴⠚   ⠅      ⠅      ⠨ ⡇     ⠅      ⢅⡴⠚⠁
    │       ⠨      ⠨   ⡇   ⠅     ⢀⡸⠚⠁     ⠅      ⠅      ⠨ ⡇     ⠅   ⢀⡠⠖⠏
-0.5┤⠄⠄⠄⠄⠄⠄⠄⠬⠄⠄⠄⠄⠄⠄⠬⠄⠄⠄⡇⠄⠄⠄⠅⠄⠄⠄⡤⠞⠍⠬⠄⠄⠄⠄⠄⠄⠄⠅⠄⠄⠄⠄⠄⠄⠅⠄⠄⠄⠄⠄⠄⠬⠄⡇⠄⠄⠄⠄⠄⠅⠄⣤⠴⠏⠄⠄⠅⠄⠄⠄⠄
    │       ⠨      ⠨   ⡇   ⠅⣠⠴⠋⠁  ⠨       ⠅      ⠅      ⠨ ⡇    ⢀⡵⠋⠁    ⠅
    │       ⠨      ⠨   ⡇ ⣀⡴⠏      ⠨       ⠅      ⠅      ⠨ ⡇ ⢀⡴⠚⠁⠅      ⠅
    │       ⠨      ⠨   ⡷⠚⠁ ⠅      ⠨       ⠅      ⠅      ⠨ ⡧⠖⠋   ⠅      ⠅
    └┬──────┬──────┬───────┬──────┬───────┬──────┬──────┬───────┬──────┬────
     0     100    200     300    400     500    600    700     800    900
```

```ruby
spectrum 100.hz.saw
# or
plot 100.hz.saw, spectrum: true
```

```
0
   │       ⢠⢇         ⠨       ⠨       ⠨          ⠨       ⠨       ⠨
   │       ⡎⢽       ⡇ ⠨ ⢀⡄    ⠨       ⠨          ⠨       ⠨       ⠨
-20┤⡀⡀⡀⡀⡀⡀⣰⡁⡅⡇⡀⡀⡀⡀⡀⣰⣹⡀⡨⡀⣸⡇⡀⡀⡇⡀⣸⡀⡀⡄⣀⡀⡀⡀⡨⡀⡀⡀⡀⡀⡀⡀⡀⡀⡀⡨⡀⡀⡀⡀⡀⡀⡀⡨⡀⡀⡀⡀⡀⡀⡀⡨⡀⡀⡀⡀⡀⡀⡀⡀⡀⡀
   │     ⢀⠇ ⠅⢣     ⢸⢸ ⠨ ⢸⡇  ⣧ ⢸⡆⢸⡇⢸ ⡇⢰⢸ ⡄⣄⢀      ⠨       ⠨       ⠨
   │     ⡜  ⠅⠸⡀    ⡇⠈⡆⠨ ⡎⢇ ⢠⢻ ⢸⡇⢸⡇⢸ ⡇⢸⢸⣦⣇⣿⣾⢸⡇⣶⣶⢠⣤⣨⣀      ⠨       ⠨
   │    ⢰⠁  ⠅ ⡇   ⢀⠇ ⡇⠨ ⡇⢸ ⢸⢸ ⢸⡇⢸⡇⢸⡆⣿⢸⢸⣿⣿⣿⣿⢸⡇⣿⣿⣾⣿⣿⣿⣿⣿⣶⣶⣤⣤⣨⡀      ⠨
-40┤⠁⠁⠁⠁⡇⠁⠁⠁⠅⠁⢱⠁⠁⠁⢹⠁⠁⢣⠩⠁⡇⢹⠁⢹⢹⠁⡯⡇⢹⡇⡝⡇⣿⣹⢹⣿⣿⣿⣿⢹⣧⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣷⣷⣥⣥⣁⡩⠁⠁⠁⠁⠁⠁⠁⠁⠁⠁
   │   ⡸    ⠅ ⠘⡄  ⡜  ⢸⠨⢸ ⢸ ⢸⠘⡄⡯⡇⢸⢇⡇⣇⢿⡟⣼⣿⣿⣿⣿⣾⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣶⣤⣄⡀
   │  ⢠⠃    ⠅  ⢇  ⡇  ⠸⡨⢸  ⡇⡇ ⡇⡯⢸⡇⢸⡇⣿⢸⡇⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣷⣄
-60┤⠄⠄⡎⠄⠄⠄⠄⠄⠅⠄⠄⢼⠄⢴⠅⠄⠄⠄⡯⡜⠄⠄⡇⡇⠄⡇⡯⢼⡇⢼⡇⣿⢼⡇⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣷⡄⠄
   │ ⢸      ⠅  ⠈⡆⢸    ⡯⡇  ⡇⡇ ⣷⠩⢸⡇⢸⡇⣿⢸⡇⡿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡀
   │⢀⠇      ⠅   ⢣⡇    ⢸⡇  ⢸⠃ ⢹⠨⢸⡇⢸⡇⢻⢸⡇⡯⣿⢿⣿⡏⣿⣿⡇⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⡇
-80┤⡜       ⠅   ⢸⠇    ⢸⠁  ⢸  ⢸⠨⠸⡇⢸⠁⢸ ⡇⡯⢿⢸⢹⡇⡟⣿⡇⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣿⣷
   └┬───────┬───┴───┴─┬──┴┴─┴┴┬───────┬────┴──┴──┬─┴─┴┴─┴┬───────┬────┴──┴──
    1       2         5      10      20         50      100     200
```

Spectrograms use a log frequency axis with note names, and a colorbar (shaded
blocks without color):

```ruby
spectrogram 'sounds/synth0.flac'
```

```
synth0.flac  frequency (Hz)
20k┤░░░░░░░    ░                 ░░░░░░░ ░ ░    ░                    ██
   │  ░░     ░░░░                          ░░░                       ██ -20
10k┤        ░░░░░░░                 ░░  ░░░░░░░                      ▓▓
 5k│░░░░░░░░░▒▒▒▒░░              ░░░░░░░▒▒▒░░▒░                      ▓▓
   │░ ░ ░ ░▒▒▒▒▒▒▒░              ░░  ░░▒▒▒▒▒▒▒░                      ▓▓ -40
 2k┤▒░░░░░░▒▒▓▓▓▓▒▒░░            ░  ░░░▒▒▒▒▓▒▓░░░  ░░                ▓▓
   │▒▒░▒▒▒▒▓▓▓▓▓▓▓▓░             ▒▒░░░▒▒▓▒▓▒▓▓▓░░░░░░                ▒▒
 1k┤▒▒▒▒▒▒▒▓▓▓▓▓▓▓▓▒░           ░▒▒▒▒░▒▒▓▒▓▓▓▓▓▒░░░░░                ▒▒ -60
500│▓▓▒▓▓▓▓▓▓▓▓▓▓▓▓▒▒           ░▓▓▓▒▓▓▓▓▓▒▓▓▓▓▓▒▒▒▒▒                ▒▒
   │▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▒▒           ░▓▓▓▓▓▓▓▓▓▓▓▓▓▓▒▒▒▒░▒                ░░
200┤█▓█▓▓██▓▓▓▓█▓▓▓▓▓           ░▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓                ░░
   │█▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓           ▒▓████▓▓▓██████▓▓▓▓▓▓                ░░ -80
100┤█▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓           ▒█▓▓▓▓██▓███▓▓▓▓▓▓▓▒▓                ░░
 50│███████████████▓▒           ▒▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▒▒▒▒▒
   │▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▒           ▒▓▓▓▓▓▓▓▓▓▓▓▓▓▓▒▒▒▒▒▒                   -100
   └┬─────────┬─────────┬─────────┬────────┬─────────┬─────────┬────
   0.0       0.5       1.0       1.5      2.0       2.5       3.0   time (s)
```

Build your own charts with a block (the console shows a chart when it's
returned), and save them as SVG, PNG, or text:

```ruby
c = chart(title: 'Saw and square') {
  x :time, sample_rate: 48000
  line 110.hz.saw.sample(4800), label: 'saw'
  line 110.hz.square.sample(4800), label: 'square'
}
c.save('waveforms.svg', theme: :studio)
c.show(look: :blocks)
```

`bin/plot_gallery.rb` renders every look and theme side by side.

### Visualizing realtime sound

```ruby
loopback(plot: { spectrum: true })
```

### Working with MIDI

Look under the `lib/mb/sound/midi/` directory, or refer to the example scripts
below.

#### `bin/midi/midi_info.rb`

This script displays information about a MIDI file, including the song title,
track names, and number of events on each track.  Uses the midilib gem for
parsing MIDI files.

```bash
bin/midi/midi_info.rb spec/test_data/midi.mid
```

```
midi.mid: Unnamed
-----------------

 # |  Name   | Inst. | Ch. mask | Event ch. | Events | Notes
---+---------+-------+----------+-----------+--------+-------
 0 | Unnamed |       | []       | []        | 3      | 0
 1 | Unnamed |       | [0]      | [0]       | 32     | 26
```

#### `bin/midi/sysex.rb`

This captures, shows, compares, and sends System Exclusive dumps (synth
patches, banks, control surface presets): `capture` saves each dump a device
sends to a `.syx` file, `show --hex` prints every byte, `show --text` prints
what a reader decodes (e.g. a Behringer BCF2000 preset's text), `diff`
compares two files, and `send` sends paced, waiting for the device's replies
where it gives them.  In the console, `help :sysex` (`sysex.dump`,
`sysex.device('BCF')`).

```bash
bin/midi/sysex.rb ports
bin/midi/sysex.rb capture --from BCF --count 1
bin/midi/sysex.rb show --hex spec/test_data/bcf_preset.syx
bin/midi/sysex.rb send --to BCF preset.syx
```

#### `bin/midi/midi_roll.rb`

This draws a MIDI piano roll to the terminal, with each channel getting its own
color.

```bash
bin/midi/midi_roll.rb --help

bin/midi/midi_roll.rb -r 15 -c 80 spec/test_data/midi.mid
```

```
spec/test_data/midi.mid -- 0.0..6.857136/6.86s
 82 A♯5  ┊
 81 A5   ┊
 80 G♯5  ┗━━━━━━━━━━━━━━━━┛                 ┗━━━━━━━━━━━━━━━━┗━━━━━━━━━━━━━━━━━┛
 79 G5   ┊                ┗━━━━━━━━━━━━━━━━━┛
 78 F♯5  ┊
 77 F5   ┊                                  ┗━━━━━━━━━━━━━━━━┛
 76 E5   ┊
 75 D♯5  ┗━━━━━━━━━━━━━━━━┗━━━━━━━━━━━━━━━━━┛                ┗━━━━━━━━━━━━━━━━━┛
 74 D5   ┊
 73 C♯5  ┊                                  ┗━━━━━━━━━━━━━━━━┛
 72 C5   ┗━━━━━━━━━━━━━━━━┗━━━━━━━━━━━━━━━━━┛                ┗━━━━━━━━━━━━━━━━━┛
 71 B4   ┊
 70 A♯4  ┊
 69 A4   ┊
 68 G♯4  ┊                                                   ┗━━━━━━━━━━━━━━━━━┛
```

#### `bin/midi/midi_cc_chart.rb`

This displays the last value of each MIDI Control Change (CC), ten to a row,
either from a MIDI input or a MIDI file, in real time, on a terminal screen,
with the events coming in listed below the chart.  Controllers that just moved
are highlighted.  `--channel 2` shows one channel, `--no-ui` prints a line per
event, and the chart is printed when the file ends or `q` quits.  The console
shows the same chart with `ui.show :midi_ccs`.

```bash
bin/midi/midi_cc_chart.rb spec/test_data/midi.mid
```

```
MIDI CCS                                                                      1
cc       0     1     2     3     4     5     6     7     8     9
  0     16     ·     ·     ·     ·     ·    12     ·     ·     ·
 10      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 20      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 30      ·     ·     0     ·     ·     ·     ·     ·     ·     ·
 40      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 50      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 60      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 70      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 80      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 90      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
100      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
110      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
120      ·     ·     ·     ·     ·     ·     ·     ·
last cc 32 = 0 ch1
─ MIDI IN ────────────────────────────────────────────────────────────────── 2 ─
2.31   cc 6 = 12 ch1 file
2.31   cc 0 = 16 ch1 file
2.31   cc 32 = 0 ch1 file
2.31   C5 72 v114 ch1 file
2.31   G5 79 v31 ch1 file
2.31   D#5 75 v31 ch1 file
 PLAY  midi_ccs  midi.mid · all channels                                  ■ 1:1
```

#### `bin/midi/midi_note_chart.rb`

This displays the attack and release velocities of MIDI Note On and Note Off
events in a grid, an octave to a row, either from a MIDI input or a MIDI file,
in real time, on a terminal screen, with the events coming in listed below.
Held notes show their attack velocity; released notes show their release
velocity, dimmed and negative.  The console shows the same chart with
`ui.show :midi_notes`.

```bash
bin/midi/midi_note_chart.rb spec/test_data/poly_chord.mid
```

```
MIDI NOTES                                                                    1
        C    C#     D    D#     E     F    F#     G    G#     A    A#     B
-1      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 0      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 1      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 2      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 3      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 4     90     ·     ·     ·    90     ·     ·    90     ·     ·     ·     ·
 5      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 6      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 7      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 8      ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·     ·
 9      ·     ·     ·     ·     ·     ·     ·     ·
last G4 67 v90 ch1  3 held
─ MIDI IN ────────────────────────────────────────────────────────────────── 2 ─
3.04   E4 64 pressure 64 ch1 file
3.04   G4 67 pressure 42 ch1 file
3.10   C4 60 pressure 127 ch1 file
3.10   E4 64 pressure 71 ch1 file
3.10   G4 67 pressure 37 ch1 file
3.16   C4 60 pressure 127 ch1 file
3.16   E4 64 pressure 78 ch1 file
3.16   G4 67 pressure 30 ch1 file
 PLAY  midi_notes  poly_chord.mid · all channels                          ■ 1:1
```

#### `bin/midi/midi_events.rb`

A MIDI monitor: this prints every MIDI event as it arrives, one line each,
from a MIDI input or a MIDI file played in real time, into the terminal's own
scrolling output.  Each line has the time to the millisecond, the time since
the line before (`+0.000` for events that came together), the channel, the
kind, the number (a controller's, a note's, a program's) in a column of its
own, the value, the name (the controller's standard name, the note's), and
the bytes in hex.  Clock and active sensing messages are summarized as a note
when they start or stop instead of flooding the lines (`--realtime` prints
them all).  `--forward-to NAME` sends every event on to a MIDI destination.
Piped, every line has every column and no colors.  The console shows the
same rows with `ui.show :midi_events`.

```bash
bin/midi/midi_events.rb spec/test_data/midi.mid
```

```
Reading MIDI from spec/test_data/midi.mid
     time    since ch   kind       number value name                bytes
    0.000          ch1  cc              6    12 Data Entry          B0 06 0C
    0.000   +0.000 ch1  cc              0    16 Bank Select         B0 00 10
    0.000   +0.000 ch1  cc             32     0 Bank Select LSB     B0 20 00
    0.000   +0.000 ch1  note on        80  v101 G#5 ↓               90 50 65
    0.000   +0.000 ch1  note on        75   v31 D#5 ↓               90 4B 1F
    0.000   +0.000 ch1  note on        72   v31 C5 ↓                90 48 1F
    1.714   +1.714 ch1  note off       80    v0 G#5 ↑               80 50 00
```

#### `bin/synths/ep2_syn.rb`

This is the synthesizer I wrote for [episode 2][7] of my [Code, Sound &
Surround video series][0].

```bash
bin/synths/ep2_syn.rb
```

## Installation and usage

You can either tinker within this project, or use it as a Git-sourced Gem in
your own projects.

There are some base packages you'll need first:

```bash
# Debian-/Ubuntu-based Linux (macOS/Arch/CentOS will differ)
sudo apt-get install ffmpeg libsamplerate0-dev libasound2-dev libjack-jackd2-dev jackd2

# macOS (with Homebrew)
brew install ffmpeg libsamplerate
```

Sound card input and output (CoreAudio on macOS; PipeWire/PulseAudio or ALSA
on Linux) go through the bundled miniaudio, and live MIDI through the bundled
RtMidi, so no audio daemon is needed.  When a JACK server is running (jackd,
or PipeWire's JACK), a script's audio outputs, inputs, and MIDI ports all go
on one JACK client (one node in qpwgraph or qjackctl), with libjack loaded at
run time.  Run `bin/audio_check.rb --list` to see devices, and
`bin/midi_check.rb` for MIDI.  Set `OUTPUT_TYPE=ffmpeg` to play through an
ffmpeg output instead (e.g. `audiotoolbox` on macOS, `pulse` on Linux).

(`libasound2-dev` builds RtMidi's ALSA MIDI backend and `libjack-jackd2-dev`
its JACK one; `jackd2` runs the dummy JACK server some tests use.)

Then you'll want to install Ruby 4.0 or newer.

If you don't already have a recent version of Ruby installed, and a Ruby version
manager of your choosing, I highly recommend using [RVM](https://rvm.io).  You
can find installation instructions for RVM at https://rvm.io.

### Using the project by itself

After getting RVM installed, you'll want to clone this repository, install
Ruby, and install the Gems needed by this code.

I also recommend making a separate projects directory just for this video
series.

This assumes basic familiarity with the Linux/macOS/WSL command line, or enough
independent knowledge to make this work on your operating system of choice.
I'll provide an overly detailed Linux example here:

```bash
# Make a project directory (substitute your own preferred paths)
cd ~/projects
mkdir sound_code_series
cd sound_code_series

# Install Ruby
rvm install 4.0

# Install OS dependencies (Ubuntu/Debian; see above for macOS)
sudo apt install ffmpeg libsamplerate0-dev libasound2-dev libjack-jackd2-dev jackd2

# Clone the repo
git clone git@github.com:mike-bourgeous/mb-sound.git
cd mb-sound

# Install Gem dependencies
gem install bundler
bundle install

# Compile the mb-sound C extensions
bundle exec rake compile
```

Now that everything's installed, you are ready to start playing with sound:

```bash
# Launch the interactive command line
bin/sound.rb
```

See the Examples section for some things to try.

### Installing as a gem (no checkout)

mb-sound isn't on rubygems.org yet, but a directory of `.gem` files (mb-sound
and the gems it needs; a checkout makes one with `bundle exec rake
release:build DIR=some/dir`) installs without Bundler or a checkout.  With the
OS packages and Ruby 4.0 from above:

```bash
cd some/dir/gems
gem install --local mb-sound-*.gem     # compiles the C extensions (a few minutes)

cd ~/music
sound.rb                               # the interactive command line
```

Song files start with `require 'mb/sound/dsl'` and run with `ruby song.rb`.
The examples' `sounds/...` files come with the gem.  Your presets, takes, and
settings go in `~/.local/share/mb-sound` (`~/Library/Application
Support/mb-sound` on macOS).  The other scripts are in the gem's `bin/`
folder (`gem contents mb-sound | grep bin/`): run them with `ruby`.


### Using the project as a dependency

If you're already familiar with Ruby and Gems, then you can add this repo as a
dependency to a new project's Gemfile.

```ruby
# your-project/Gemfile
gem 'mb-sound', git: 'https://github.com/mike-bourgeous/mb-sound.git'

# Also specify Git location for other mb-* dependencies
gem 'mb-util', git: 'https://github.com/mike-bourgeous/mb-util.git'
gem 'mb-math', git: 'https://github.com/mike-bourgeous/mb-math.git'
```

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md): what contributions fit, running the
tests, and where the design notes for each part of the library live.

## License

This project is released under a 2-clause BSD license.  See the LICENSE file.

Note that any included sounds or MIDI sequences, and the music generated by the
demo song programs under `bin/songs`, are not covered by the software license.
They may only be used in connection with this specific software project,
mb-sound, for testing of and experimentation with the mb-sound project itself.

## See also

### Dependencies

This code uses some really cool other projects either directly or indirectly:

- FFMPEG
- [miniaudio](https://miniaud.io) by David Reid (public domain or MIT-0), included in `ext/mb/sound/fast_audio/` for sound card I/O
- [RtMidi](https://github.com/thestk/rtmidi) by Gary P. Scavone (MIT-style license), included in `ext/mb/sound/fast_midi/` for live MIDI input
- Numo::NArray
- Numo::Pocketfft
- Pry interactive console for Ruby
- DejaVu Sans Mono (Bitstream Vera license), as the bitmap font of PNG and inline-image plots

Earlier versions of mb-sound parsed MIDI with Ari Russo's
[midi-message](https://github.com/arirusso/midi-message) and
[Nibbler](https://github.com/arirusso/nibbler) (`midi-nibbler`) gems, from
his UniMIDI family of Ruby MIDI libraries.  Thank you, Ari, for making MIDI
in Ruby such a pleasure for so many years!

### References

There are lots of excellent resources out there for learning sound and signal
processing:

- I've created a [playlist with some cool videos by others][1]
- [Circles, sines, and signals][2] is a great interactive demonstration of
  waves and Fourier transforms
- Online [books by Julius O. Smith][3] (I recommend buying the print versions)


[0]: https://www.youtube.com/playlist?list=PLpRqC8LaADXnwve3e8gI239eDNRO3Nhya
[1]: https://www.youtube.com/playlist?list=PLpRqC8LaADXlYhKRTwSpdW3ineaQnM9zK
[2]: https://jackschaedler.github.io/circles-sines-signals/
[3]: https://ccrma.stanford.edu/~jos/#books
[4]: https://github.com/mike-bourgeous/mb-math
[5]: https://github.com/mike-bourgeous/mb-geometry
[6]: https://github.com/mike-bourgeous/mb-util
[7]: https://www.youtube.com/watch?v=aS43s6TWnIY
