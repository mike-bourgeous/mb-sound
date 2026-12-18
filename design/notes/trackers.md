# Tracker modules

<!-- summary -->
`mod_import(path)` (`TrackerMethods`, `lib/mb/sound/tracker/`) turns MOD, 669, S3M, XM, and IT modules into a `Tracker::Set`: pure-Ruby readers make a format-neutral `Tracker::Song`, `Tracker::Player` steps it tick by tick like the format's replay routine (effects, envelopes, IT background voices), and `Tracker::Import` maps the recording onto a track per channel (one `Sampler::Instrument` whose keys pick samples, played with `clip.sampler(inst, lanes: ...)`), a looping clip per pattern visit per channel (notes with pitch marks plus bend, CC 7 volume, CC 10 pan, CC 20 start lanes at tick resolution), a scene per visit, and a flow.  A tick is 1/96 of a whole note, so BPM is the module's tempo.  `play`/`render`/`save` take the set; `:musical`/`:hardware` modes, `limits: :none`.  Pitch effects are per-tick units (`Tracker::Effects`) checked by a pitch-tracking guard.  Help `help :trackers`.
<!-- /summary -->

## Quick reference

- `song = mod_import('tune.mod', mode: :musical | :hardware, separation:, limits: :format | :none, interpolation: :cubic | :band_limited | :linear | :none | :sinc, mix_rate: nil | Hz, bass_mono: nil | Hz)`; `play song` (or `play 'tune.mod'`, `bin/play.rb tune.mod`), `render 'x.flac', song` (or the path), `save :tune, song` (a set bundle, samples as assets); `song.setup` then `go :p03`, `fx :ch2, ...`, `swap :ch1, song[:p03][:ch1].transpose(12)`, `tempo 150`; `song.play(loop: true)`; `mod_samples(path)` (named from the file, `Tracker::Names`).
- Code `lib/mb/sound/tracker.rb` + `tracker/` (readers `*_reader.rb`, `player.rb` + `player/`, `effects.rb`, `import.rb`, `set.rb`), `lib/mb/sound/tracker_methods.rb`; the sampler-voice lanes in `lib/mb/sound/sampler/instrument.rb` (`Instrument#play` `lanes:`).
- Specs `spec/lib/mb/sound/tracker/*_spec.rb` (one per format, plus `set_spec.rb`, `effects_spec.rb`, and `pitch_guard_spec.rb`: every pitch effect per format rendered and pitch-tracked against the format's periods, `spec/support/pitch_track.rb`), `spec/lib/mb/sound/sampler_lanes_spec.rb`; synthetic modules from `spec/support/module_writer.rb` (MOD, 669, S3M, XM, IT with an IT 2.14/2.15 compressor).

## Intent

In his words: "The module support is because the mechanics are already there and for nostalgia's sake rather than being actually practical, so imperfection is OK, but fun is mandatory."  A module becomes ordinary mb-sound pieces (tracks, clips, scenes, a song form, a sampler instrument) that play, render, save, and remix like anything else; the importer translates and the library plays.  Never a tracker mixer or replay engine beside the set: the importer only records what the original replay would do, tick by tick.

## Current design

### Private modules

His modules (MODs, a 669, an S3M, XMs, an IT, and a reference mp3) and everything derived from them (renders, Bench sets, measurement copies, their names) stay private: never committed, quoted, or published, since they are his files and others' works, not ours to share.  Specs build their own with `ModuleWriter`, so the suite runs anywhere; measurements below name modules by format only.

### Readers

`ModReader`, `SixSixNineReader`, `S3MReader`, `XMReader`, `ITReader`; `Tracker.read` picks one by signature.  They read through `Tracker::Binary` (every read bounds-checked, raising `FormatError` with what was read; truncated samples and patterns become `Song#problems`, warned by `mod_import`).  Paths go through `GraphIO::FileGuard`.  The format-neutral `Song` holds `SampleData` (rate at note 60, loops, sustain loops, volumes, finetune, relative note, pan), XM/IT `Instrument`s (keymap, `Envelope`s, fadeout, NNA/DCT/DCA), `Pattern`s of `Cell`s (neutral note numbers: 60 plays a sample at its base rate; MOD period 428, S3M C-4, XM C-4, IT C-5), orders (S3M/IT 254 markers kept and skipped), speed, tempo, flags.  XM's delta decoding wraps with a bit mask, since Numo's `%` keeps the dividend's sign (C-style).

### Player

The Player steps rows and ticks (row effects on tick 0, the rest on later ticks), follows breaks, jumps, pattern loops and delays, and stops where the song returns to a row it played (`Result#restart`; a restart mid-pattern splits that visit so the loop target starts a section).  Per channel it records the samples started (with offsets) and every tick's playback rate in Hz, volume (0..1, all volume levels and envelopes included), and pan.  Format subclasses: `MOD` (ProTracker), `SixSixNine`, `S3M`, `XM` (with `Envelopes`), `IT` (on S3M).  Effects a player skips are counted (`Result#unsupported`) and warned once by `mod_import`.

### Pitch effects

Pitch effects are per-tick units in `lib/mb/sound/tracker/effects.rb`, measured against openmpt123 rather than guessed: `Effects::Waveform` (tables per kind: :protracker, :st3), `Effects::Oscillator` (position and waveform, retrigger, `#tick(t, speed)` under a timing: :protracker, :fasttracker, :impulse), `Effects::Arpeggio.semitones(param, t, speed:, order:)`, `Effects::Slide.toward`/`.by` (tone portamento, limits), `Effects.it_linear_units`.  Each format's player keeps one Oscillator per channel (`Player#vibrato_style`) and turns the values into its own period units.  What each format does:

- MOD finetune follows ProTracker's finetune rows (`ModReader::FINETUNE_PERIODS`, measured), halved per octave, fractional as openmpt123 plays them; B-3 stays at 113 in 4-channel MODs.  Arpeggios play the table's notes in both modes.
- Vibrato on a row's first tick: FT2 and ST3 read the waveform without moving on (`Oscillator` timing :fasttracker); ProTracker MODs reset (:protracker).
- XM arpeggios go 0, y, x (FT2's tick counter counts down; `Arpeggio` :fasttracker).  XM linear finetune is FT2's 1/16 semitone steps, (ft >> 3) × 4.
- IT vibrato uses IT's tables (upward first, square up/0), every tick moving on first, (value × depth) >> 4 through IT's linear slide steps (1/64 semitone below 16, 1/16 above); fine vibrato is >> 6; arpeggios and linear slides are 64 linear periods a semitone.
- IT tone portamento onto another sample starts the new sample at the channel's pitch and slides to the note at its own rate, as openmpt123 does.
- A sampler voice ringing across a scene change keeps the number of its latest note-on (`Notes#freq(chase: false)`; sampler.md), since tracker keys are sample numbers, not pitches.

`pitch_guard_spec.rb` renders every pitch effect per format and pitch-tracks it against the format's periods.

### Limits

A MOD note stepping down past the period table bottoms out because of the reader's period-to-note mapping (a stored period past the five-octave table maps to its lowest note, 1712), not a slide clamp.  Most players bottom out; a few keep descending (his words: "I've heard one or two players that keep the pitch descending toward zero").  `limits: :none` (`mod_import`, `Import`, `Player`; default `:format`) plays stored periods past the table as their own notes (`ModReader.note_of(period, extended: true)`) and lifts every format's slide limits, keeping the period at or above `Player::PERIOD_FLOOR` (1), so a slide falls toward 0 Hz; the bend lane's range (96 semitones) stops it eight octaves below the note.  `:hardware` plays stored periods (as Paula would); `:musical` bottoms out unless `limits: :none`.  669's slides stop at 1 Hz.

### Sample names

`Tracker::Names.of(song, file:)` names every slot from the file (XM/IT: the first instrument whose keymap plays the sample, then the sample's own name; MOD/669/S3M: the sample's), unless the name is message text, else `<file> <slot>` (`tune 09`); duplicates get their slot (`snare 17`).  His ask: "The samples need names other than s3m and a number.  Use the instrument name from the file if it's not actually just message text."  Message text, since the older formats had no message field and composers wrote credits a line per slot: per name, empty, decoration, placeholders, credit and greeting words (`by`, `thanks`, `greets`, ...), three or more words with a function word, URLs and addresses, years and versions, phone numbers, IRC channels, comma lists, `handle/GROUP`, lines ending like a sentence or a label, smileys, indented text; per list, a header line (`Greetings:`) takes the names after it up to an empty slot, half or more message text drops the rest unless a name names an instrument (`bass`, `string`, `303`, ...), and a name between two message lines goes too.  Specs use made-up names (`tracker/names_spec.rb`).  `Import#samples` (the set's instrument, bundle asset file names: `assets/saw.flac`) and `mod_samples` use them.

### Import

Every sample becomes a `Sample` at its own rate (loops `:forward`/`:ping_pong`), all in one `Sampler::Instrument` whose keys pick samples (key = sample number, keytrack 0, like a slice keymap), so one track plays any sample as a tracker channel does; the note rides on each note event as a pitch mark (semitones from note 60), so `clip.transpose(12)` moves a channel's notes.  The tick-by-tick playback rate becomes a bend lane (range 96 semitones, relative to the note's mark), volume a CC 7 lane (linear, absolute), pan CC 10, sample offsets CC 20 (song-wide when any note uses one).  A lane point only where the value changes.  Channels that never play get no track; IT background voices get tracks `:bg1`, `:bg2`, ....

Sampler-voice lanes are a general sampler feature, not a tracker one: `Instrument#play(v, lanes: true | length | { bend:, volume:, pan:, start:, smooth:, law: })` makes the voice follow its channel's bend (semitones at the stream's bend range), CC 7, CC 10, and CC 20 (read at each note-on as the start fraction), stepping on the exact event samples or smoothed over a length; `law:` is the pan law.  A lane's sole channel-wide Notes node (`v.cc(7)` read by one lane, no Tee) is one of the lane's own boundary nodes (`Synth#setup_idle_skipping`), so its stream reader keeps up while the lane sleeps.

### Time

A tick is 1/96 whole note (`Tracker::TICKS_PER_WHOLE`): a tick lasts 2.5 / tempo seconds and a whole note 240 / BPM, so the session BPM equals the module's tempo, rows at speed 6 are sixteenths, and speed changes only change row lengths (exact Rationals throughout).  Tempo changes are scene `tempo:` values (and, inside a pattern, `tempo` calls in the scene's block).

### Set

Clips loop from their launch (`align: :launch`), a scene per distinct visit (`:p05`, then `:p05_b`, `:p05_c` for visits that play the pattern differently because of carried state), the flow a section per visit with the visit's length, then a one-tick `:fin` scene that cuts every track (looping samples would ring out forever); `loop: true` adds `label :loop` where the song loops back and a `goto :loop` before the end.  `Set#to_arrangement` sets it up on a private Session for saving (`GraphIO.dump` takes anything with `#to_arrangement`).

### Modes (musical vs hardware)

| | `:musical` (default) | `:hardware` |
|---|---|---|
| sample reads (`interpolation:`) | `:cubic` on the raw sample (`:band_limited` reads the sampler's levels) | drop-sample (`:none`) for MOD, 669, S3M; `:linear` for XM and IT |
| lanes | stepped over 1.5 ms (a declick) | steps on the tick; ramped over 1.5 ms for XM and IT |
| note pitches | the format's tables (what the composer heard; ProTracker's finetune rows halved per octave, fractional as openmpt123 plays them), slides and vibrato unrounded | integer periods and the replay's rounding |
| pans | Amiga hard pans (MOD, 669) narrowed to 0.6 | as written |

The cubic read is the musical default because the band-limited read rings at each sample's top on every transient (his Bench note: "The band-limited reads on musical have a harsh resonance that isn't present in the openmpt reference"), while a 4-point cubic on the raw sample follows openmpt123's passband with no ringing ("Some players offered linear or cubic interpolation as a compromise on aliasing vs high end presence").  Without levels a sample played above 48 kHz (a high XM/IT note) aliases.  `:hardware` ramps XM and IT lanes, since Impulse Tracker would not click on the bass.  The sampler's own band-limited read is unchanged elsewhere.

Pan laws follow the formats (linear, FastTracker 2's equal power for XM), since a module's balance between hard-panned and centered channels was set under its tracker's law.  `Import::GAINS` matches openmpt123's loudness per format, and `Import.gain_db` lowers MODs by 20 log10(channels / 4) up to 8, since openmpt123 plays a MOD's note quieter with more channels (other formats don't depend on the count).

Track post-processing (his notes: "the players I grew up with might have been rendering at 16kHz or 22.05 or 32", "I might like the Amiga pan a little wider than openmpt, maybe with mono bass for the subs"): `mix_rate:` decimates each track (linear joins) to an old mixer's rate, folding content above half of it and rolling off the top; `bass_mono:` centers each track below a frequency (`mono_below`), for wider pans (`separation:`); `rolloff:` is a two-pole Butterworth lowpass per track (the cubic's images sit above openmpt123's from 10 kHz).  All go on the tracks' patch (`Set#post`).

### Formats and effects

- **MOD** (31 samples; M.K. and multichannel signatures): ProTracker's set; 4-channel songs clamp periods to 113..856.  Skipped: E0x filter, E3x glissando, EFx invert loop.
- **669** (Composer and UNIS): per-order speeds and break rows, 78 BPM; Hz-based effects carried from row to row, constants measured from openmpt123 on synthetic one-note files (a/b slides 80 Hz a tick per unit, c tone portamento 40, d detune 80, e a square vibrato alternating +668 per unit on odd ticks).  Skipped: UNIS g (balance), h (retrigger).
- **S3M**: ST3 periods by C2Spd (14317056 Hz / period), shared effect memory, fast slides by flag or ST3.00.  Skipped: S1x, S2x, SAx, SFx, Y, Z; AdLib channels.
- **XM**: linear or Amiga periods, FT2 memories, the volume column, instruments with keymaps, volume/pan envelopes, fadeout, auto-vibrato.  Skipped: E0x, E3x, EFx.
- **IT**: S3M's letters with IT's memories and extras (M/N, P, T slides, V/W, X, SAx, S7x), the volume column, instruments with note remapping, volume/pan/pitch envelopes, fadeout, NNA background voices with duplicate checks, IT 2.14/2.15 compressed samples (pure Ruby; checked against openmpt123 renders of files made by the spec writer's compressor).  Skipped: filter envelopes, S6x, S9x, S77-S7C, Y, Z.  Approximations: a Sample has one loop, so an IT sample's regular loop wins and a sustain loop alone plays as a plain loop (its release is the volume envelope's); a background voice restarts its sample at its current position on its own track.

## Measurements

References: openmpt123 0.7.13 (libopenmpt), apt package, run only as an outside program (`--batch --samplerate 48000`); xmp 4.2.0 for per-channel solos (`-S`).  No reference source was read.  Bench set (private): a private, local-only folder (`render.rb` regenerates it).

**Whole songs** (his modules, first 45 s, `:musical`, per stereo side: correlation of 100 ms loudness curves in dB, loudness difference after `Import::GAINS`, onsets (band-energy flux) matched within 25 ms):

| module | length vs openmpt | curve correlation | loudness | onsets recall / precision |
|---|---|---|---|---|
| MOD, 4 ch | 182.400 s = 3:02.400 | 0.989 (hardware 0.776: hard pans vs openmpt's) | -0.2 LU | 74% / 66% |
| 669, 8 ch | 221.538 vs 221.471 s | 0.993 | -0.1 | 80% / 87% |
| S3M, 8 ch | 371.308 vs 371.276 s | 0.998 | +0.2 | 98% / 87% |
| XM, 32 ch | 274.286 vs 274.176 s | 0.969 (0.962 against his mp3, where openmpt itself gets 0.969) | 0.0 | 88% / 90% |
| XM, 22 ch | 166.667 vs 166.599 s | 0.992 | -0.4 | 91% / 79% |
| IT, 24 ch (20 used + 6 background) | 360.750 vs 360.689 s | 0.997 | +0.1 | 64% / 52% |

Lengths differ only because openmpt rounds each tick to whole frames.  Per-channel levels against xmp solos agreed within ~0.7 dB once the pan laws matched.  Renders: 45 s of the 32-channel XM in 19 s, the IT in 17 s, the MOD in 4 s (i9-9880H container, 800-frame buffers).

**Pitch method**: each module (and synthetic calibration modules) is rewritten with every sample a looped sine of 16 (or 8) frames, one channel at a time kept (flow effects B, D, F, E6, EE kept on the others), rendered by openmpt123 and by mb-sound in both modes, and pitch-tracked per tick (the analytic signal's instantaneous frequency, the median or mean over the tick's middle 70%; under a cent on steady ticks).  The scripts lived in a job scratch folder, not the repo; `spec/support/pitch_track.rb` is the tracker the guard uses.

**Pitch errors fixed** (error before the per-tick units):

| what | error before |
|---|---|
| a note ringing across a scene change (any sampler voice) | the voice's key chased the new clip's last note: retuned by the key difference, 100-1100+ cents (2% of a 4-channel MOD's ticks) |
| MOD finetune | a 2 ** (-finetune / 96) shortcut: up to 2 periods (6 cents) off in the lowest octave, growing through slides (tone portamento 4-9 cents) |
| MOD arpeggio (:musical) | exact ratios: 3-4 cents off the table's notes |
| vibrato on a row's first tick (S3M, XM, multichannel MOD) | reset to the note: 20-90 cents for one tick each row |
| ramp waveform | half a cycle off (MOD, XM) or mirrored (S3M): up to 120 cents |
| XM arpeggio | 0, x, y: 300 cents off on two ticks of three |
| IT vibrato | S3M's: twice as deep, downward first, idle on the first tick, bipolar square (50-150 cents) |
| IT arpeggio, linear slides | the period multiplied by a ratio: +12.4 and +20 semitones for 4 and 7 |
| IT fine vibrato | 4 times too deep |
| IT tone portamento onto another sample | kept the old sample's rate: an octave off for good with 22050/44100 Hz samples |
| XM linear finetune | ft / 2 periods: 1.5-5.5 cents sharp on finetuned samples |

Agreeing within a cent or two as built: MOD slides, tone portamento, fine slides, and ProTracker's limits (113..856, notes all in range); 8-channel MODs slide past both limits in openmpt123 too; 669 slides.

**Per module** (his eight; each channel's sine-sample copy, the first 60 s, `:musical` against openmpt123, ticks both voiced and steady; cents):

| module | before: within 5 / 20 cents, p95 | after | render off its own log (> 20 cents), before / after |
|---|---|---|---|
| MOD A, 4 ch | 88.2% / 94.2%, 95 | 99.9% / 100%, 1.3 | 5.55% / 0 |
| MOD B, 4 ch | 99.3% / 99.7%, 4.5 | 100% / 100%, 0.8 | 0.30% / 0 |
| MOD C, 8 ch | 81.6% / 83.0% | 81.8% / 83.0% (the rest: bottomed-out notes an octave off openmpt123's 3424; `:hardware` 100% within 20) | 0.04% / 0.01% |
| S3M | 99.7% / 99.8%, 3.2 | 99.9% / 100%, 3.2 | 0.21% / 0 |
| 669 | 95.9% / 96.1%, 2.4 | the same (the 4% are note-change ticks a tick apart) | 0 / 0 |
| XM A | 100% / 100%, 0.2 | 100% / 100%, 0.2 | 0.15% / 0.02% |
| XM B | 90.9% / 99.2%, 5.5 | 99.2% / 99.3%, 1.7 | 0.38% / 0.70% (background voices) |
| IT | 84.9% / 87.0%, 1200 | 97.9% / 100%, 1.9 | 2.08% / 1.93% (background voices) |

The copies loop every sample, so notes ring longer than in the songs (the IT's 1200-cent stretch was a G onto another sample on a note that had ended in the original).  `:hardware` renders measure worse than their own logs (drop-sample images fold into the tracker's band); their logs agree with openmpt123 as `:musical`'s do.

**Limits**: openmpt123 plays the 8-channel MOD's stored periods down to 3424 and holds there (four times C-1), between bottoming out and `limits: :none`.  A 23 s slide to 44 Hz renders without NaNs or slowdown.

**Reads** (a synthetic white-noise sample at C-2, an 8287 Hz rate, and a click sample): the band-limited read (the sampler's half-octave levels built at 4x with a long sinc, `:optimal` interpolation) is flat to the sample's Nyquist frequency and then a brick wall (-8.5 dB in the 4-5 kHz band, -109 dB above), and its impulse response rings for milliseconds on both sides (-23 dB 0.5 ms before a click, -28.5 dB 1 ms before, -40 dB 4 ms after).  openmpt123 rolls off gently (-3.3 dB in 3-4 kHz, -9.5 in 4-5, -22 in 5-6.3, -85 above 8 kHz) and its click is over within 0.5 ms.  The 4-point cubic: -3.6, -8.0, -16 dB in those bands (within about a dB of openmpt123), no ringing, images 40-60 dB down instead of 85.  `:linear`: -5.2 dB in 3-4 kHz, images -28 to -46 dB.  With the cubic the excerpts sit 2-7 dB above openmpt123 from 10 kHz (hence `rolloff:`).

**Levels**: openmpt123 plays a MOD's note 3.7 dB lower at 6 channels and 6.0 dB lower at 8 and more than at 4; the 8-channel MOD was 5 LU louder than openmpt123 before `Import.gain_db`.

## Open and deferred

- Not matched against openmpt123, for a later pitch round: ST3/FT2 Amiga-mode arpeggios use table notes (2-5 cents from exact ratios), XM Amiga notes off the C table by up to 4 cents, IT's K after a U/S3x mix, random waveforms (counted as unsupported), openmpt123's quarter period on a finetune-0 B-3 (113.25), and slides past a format's top pitch (openmpt123 cuts the note).
- Tremolo and XM auto-vibrato waveforms were not re-measured; back if a module's tremolo sounds off.
- `Tracker::Effects` is meant for a general per-tick effect framework to wrap later; not built until a second user wants it.
- Mid-pattern tempo changes save as scene blocks reading locals, which set documents refuse (none of his modules has one); back when one does.
- A shared instrument variable in saved sets (each track's patch prints the instrument again).
- Not read: 15-sample SoundTracker MODs, MED/OKT/other formats.  Not played: XM/IT "carry" envelopes, IT filters, DCT note checks against remapped notes, MOD sample swaps on loop ends, IT sustain loops beside a regular loop (a Sample has one loop).  Each waits for a module that needs it.
