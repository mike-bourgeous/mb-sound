# Structure analysis (music information retrieval)

<!-- summary -->
`analyze_form(source)` (alias `analyze_structure`; `StructureMethods`, `lib/mb/sound/structure.rb` + `structure/`, pure Ruby + Numo) finds tempo, beats, bars, and meters in a file, audio data, or a graph and returns a `Structure::Result`: our renders use the render's exact grid, imported audio is tracked (comb-autocorrelation tempo, a constant-tempo grid, a downbeat Viterbi allowing 2- and 3-beat bars; compound meter checked: a dotted-eighth grid regridded as 6/8, other 6/8 readings named in `Result#compound`).  Sections: `sections` with letter labels (bar-feature SSM, Foote novelty, DP over bar lines), `form`/`flow_ruby`, `markers!` (`:analysis` markers), `compare(take.form)`.  Shares `MB::Sound::Analysis` (STFT, chroma, keys, spectra) with the other listening tools.
<!-- /summary -->

## Quick reference

- `analyze_form(source)` (alias `analyze_structure`) returns a `Structure::Result` (tempo, beats, bars, meters, `sections`, `form`, `flow_ruby`); `markers!`, `compare(take.form)`.
- Code `lib/mb/sound/structure.rb` + `structure/`, shared analysis in `lib/mb/sound/analysis.rb`; spec `spec/lib/mb/sound/structure_spec.rb`; help `help :analysis`.

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

Audio in, song structure out: "The music information retrieval idea for identifying structures is a great idea; let's build that at some point, maybe as a later arrangement phase."  Structure analysis reads tempo, bars, meters, and sections from audio and hands them back as mb-sound objects (a Transport, a `Form`, Session markers, flow Ruby), so an analyzed song can be played against, compared with a take, or rebuilt.  It stays a reader built on the shared analysis layer, never a second arrangement model.

## Current design

The method comes from the research spike on branch `research-structure-analysis` (45df0158): `research/structure-analysis/README.md` has the method, results, the phase plan (S1 grid and meter, S2 sections, S3 phrases and cues, S4 other music), the prototype `structure_analysis.rb`, and the ground truth and scoring in `ground_truth.rb`/`evaluate.rb`.  S1 and S2 are built.

### Choices that shape the results

- Section labels are letters (`a`, `b`, `a2`): they say what repeats without guessing what a section is; guessed names stay an option (Open).
- Our own renders use the Session's exact grid by default, and only imported audio is beat-tracked: the render knows its tempo and meter map, so tracking it would only add error.
- Analysis markers go in the Session's marker table with an `:analysis` kind and prefixed names, so they can't clash with a playing form's markers.
- A phrase level goes under sections (S3, Open).

### The shared analysis layer (`lib/mb/sound/analysis.rb` + `analysis/`)

The listening tools share one pure-Ruby layer ("one analysis layer feeds four wishes"): `Analysis::STFT.each_chunk` (Hann frames centered on multiples of the hop, a chunk of 256 at a time so no spectrogram is kept), `Analysis::Chroma` (`.map`, the fold of STFT bins onto pitch classes; a chromagram with a tuning estimate for keys), `Analysis::Key` (Krumhansl-Schmuckler; loops.md), and `Analysis::Spectrum` (long-term spectra and their tilt; master_effects.md, `master :match`).  `Structure::Frames` reads its 2048-point frames through `STFT.each_chunk` and folds chroma with `Chroma.map` (bit-identical features to the loop it replaced).  The sound-matching readers (`Analysis::Signal`, `ModulationSpectrum`, `Comparison`, ...; `analysis.md`) live in the same module but frame their STFTs from sample 0, which their measured agreement with the maintainer's picks depends on.

### Entry point and sources

Pure Ruby + Numo (Pocketfft), no new gems, no C: features are 85% of the time and still about 120x realtime.

- `MB::Sound.analyze_form(source, **options)` (console `analyze_form(source)`) (alias `analyze_structure`; `StructureMethods`; names checked against MB::Sound methods and Pry commands) returns a `Structure::Result`.  Sources: a filename (read at 48 kHz), audio data (Array of channels or a Numo array, `sample_rate:`), or a graph or a block rendered in memory (`Structure::Capture`, a NullOutput that keeps the buffers) for `bars:`/`seconds:` at `bpm:`; the block works like `render`'s (`bg`, `at_bar`, `meter`, ...).
- Our renders use the render's grid: the transport the render ended with (its tempo and meter map, including meter changes made while rendering), so beats and bars are exact (`tracker: :transport`).  `grid: false` tracks instead (specs use it to test the tracker on known audio).  Files and data are tracked unless `grid:` is a Transport or a Session (its transport) whose timeline position 0 is at `start:` seconds in the audio.  On a known grid, a beat on the audio's last instant doesn't count, so audio exactly N bars long has N bars (`Structure.transport_grid`).
- `Structure.analyze(data, ...)` options: `bpm:` hint (replaces the estimate; the grid still refines within `refine:` ±0.5 %, `refine: false` uses it exactly), `beats: :grid | :dp`, `beats_per_bar:` (4), `short_bars:` ([2, 3]), `downbeat_penalty:` (15), `phase_weights:` ([4, 1, 1]), `offset:` (`ONSET_LATENCY`), `min_bpm:`/`max_bpm:`/`center_bpm:` (50/220/120), `compound:`.
- Result: `tempo` (alias `bpm`), `tempo_estimate` (the autocorrelation's pick, nil with a hint or grid), `beats` (`Structure::Beat(seconds, bar, beat)`, printed `bar:beat` like Stamps; a pickup before the first downbeat is bar 0), `bars` (`Structure::Bar(number, seconds, beats, end_seconds)`, `#length` in whole notes, `#meter` like "2/4"; numbered through irregular bars like `Transport#bar_at`), `meters` (`Transport::Meter(pos, bar_length, bar)` entries, pos 0 at bar 1's downbeat), `irregular_bars` (the last bar is never irregular: it runs off the end at the usual length), `downbeats`, `transport` (a new Transport with the tempo and meter map), `bar_at(seconds)`/`seconds_at(bar)`, `meters_ruby` (`meter 2, 4, at: bar(33)` lines), `compound`, `tracker`, `timings`, `frames`.  Beats and bars cover the music from the first beat with sound to the last (silent ends trimmed, on the transport grid too).

### Tempo, beats, bars, meter (`structure.rb`, `structure/`)

1. `Frames`: mono mix, 2048-point Hann STFT, hop 512 (93.75 fps at 48 kHz), reduced chunk by chunk (256 frames) so the magnitude spectrogram is never kept (a 3-minute song is about 15 MB of features); 64 log-mel bands (30 Hz to 16 kHz, 80 dB floor), MFCC 0..19, chroma (55 Hz to 5 kHz), bass chroma (55 to 300 Hz), energy, three-band log-mel flux (<150 Hz, 150 Hz to 2 kHz, >2 kHz).  Onset envelopes per band: minus the 1 s moving average, rectified, unit deviation; the tempo envelope averages them, the phase envelope weights them 4:1:1.
2. `Tempo.estimate`: autocorrelation of the onset envelope, a comb over four multiples of each lag (quarter-frame steps, parabolic peak), log-normal prior around 120 BPM one octave wide.  A comb of two (TPS2, lag + 2 lag) picked 84 BPM for the 126 BPM night bus.
3. `Beats.grid` (default): the period within ±1 % (0.02 % steps) whose onset fold (100-bin phase histogram, a Numo `bincount`) has the sharpest peak, the phase from the 4:1:1 fold, silent ends trimmed; then `straighten`: a line through the onset peaks near each beat (Theil-Sen start, least squares within one frame).  The fold alone was 0.06 % off on an 8-bar groove (9 ms of drift); with the line, generated grooves come out at the exact tempo with beats within 0.3 ms, and a stray first-frame peak can't pull it.  `Beats.dp` (`beats: :dp`): Ellis 2007 (tightness 100), period from a least-squares fit; it drifts to offbeat hats on the night bus (Measurements).
4. `Meter.observations` + `Meter.downbeats`: per beat, z-scored timbre change (MFCC 1..13 from the previous beat), harmony change, bass change, energy rise, and half the low onset; a Viterbi over the position in the bar where a bar may end after 2 or 3 beats at a cost of 15.  The harmony change compares the 2 beats before with the 2 from the beat (half a bar), not beat to beat, so drum noise averages out and a kick on 3 doesn't look like a chord change.  The bass chroma change has weight 1: 0 missed the 2/4 bar in generated grooves, 2 added false 2-beat bars in the night bus and drums_808.  The first beat and the windows' edges get neutral values rather than "no change", which pushed bar 1 a beat or two late.  The cost of 15 comes from a sweep (Measurements).
5. `ONSET_LATENCY` = 5 ms added to tracked beats: the flux peaks while the window's leading half takes in a transient (Measurements).

### Compound meter (`Structure::Compound`)

A tempo prior near 120 picks a beat of a dotted eighth (1.5 eighths) in 6/8 songs at 90-103 BPM, so every other beat falls between eighths, and the 4-beat bars are the 6/8 bars (90 read as 120, 103 as 137.3).  `Structure::Compound.check` (after the downbeats, tracked audio only; `compound: false` skips it) reads the onset envelope's peaks around the grid (within 1/24 of a beat, as multiples of the envelope's mean) for three patterns, each needing the expected places at least twice the places that must stay quiet:
- `:dotted_eighth`: the beats of one parity on nothing while the others' 1/3 and 2/3 points of the two-beat span (the eighths) sound.  The grid fits no meter, so `analyze` regrids: tempo x 3/4, bars kept (a downbeat on an off-parity beat moves to the neighbor with the stronger downbeat observation), 3 quarter-note beats a bar 4/3 of a grid beat apart, `Bar#compound` (meter "6/8"), `meters_ruby` "meter 6, 8".
- `:ternary`: the beat divides in three (1/3 and 2/3 vs 1/2 of it): 12/8 (a 4/4 shuffle) at this tempo or 6/8 at 3/2 of it.  Only the bar level could tell them apart (bars of 2 beats vs 4), so it is named, not regridded.
- `:threes`: every third beat accented: 3/4 here or 6/8 at half.  Named only.

Plain and 16th-hat 4/4 grooves and a 3/4 groove with claps on 2 and 3 read as simple (nil).

### Sections, labels, forms, markers (`structure/sections.rb`, `structure/comparison.rb`)

The spike's method (its README, steps 6-9), with three changes: scale floors, a regularized SSM, and a free last section.

- `Result#sections(**options)`: `Structure::Section(label, name, first_bar, bars, seconds, end_seconds, beats)` from the first bar to the last (`label` "A", "A'"; `name` :a, :a2; `#letter`, `#bar_range`); without options the default segmentation, computed once on first use (`section_details`: features, SSM, novelty per bar line, boundaries); options `cost:` (0.1 per boundary), `prior:`/`other:` (the length prior: 8 and 16 bars free, 4 and 32 -0.05, 12 and 24 -0.1, 2 -0.15, 1 -0.2, others -0.25), `meter_bonus:` (0.1 at an irregular bar's edges), `max_length:` (32), `scales:` ([2, 4, 8]), `same:`/`variant:` (0.8/0.5 label cosines).  `labels`, and `to_s` lists them once computed.
- Method (`Structure::Sections`): per bar, timbre (mean MFCC 1..13 and energy), harmony (mean chroma over its peak), rhythm (16 steps x 3 onset bands, log of the flux peak near each step); each column centered and divided by its spread over the song, at least `SCALE_FLOORS` (1.0 MFCC units, 0.1 of the chroma peak, 0.3 log flux), each group weighted 1/sqrt(width); a cosine SSM with each row's norm regularized by `SSM_EPSILON` (1.0); Foote novelty with a Gaussian taper at half widths 2, 4, 8 bars, each only where its kernel fits; DP over bar lines with the prior; labels in order by the cosine of each section's mean features to each earlier label's first section.
- The floors and the regularization keep noise from becoming boundaries: z-scoring alone blows bar-to-bar noise up to unit variance.  They lower every novelty value (real changes about 30%, noise 75%), so 4-bar sections pay the prior's 4-bar penalty, and the spec song uses 8-bar sections.
- **The last section's length is free** (and may pass `max_length`): songs end in tails and ring-outs of any length (judged by the prior, the 4-bar test song's outro came out 1 + 3 bars with its one-bar tail).
- `Result#form` is a linear `Form` (one section per name, its bars; runs as `times:`, a section back at another length with its own length), `flow_ruby` prints `bpm`, `meters_ruby`, and the flow with `# A    bar 9, 0:15.24` comments (built back by `Form.build` in the spec).
- `Result#markers!(session: Session.current, at: 1, prefix: :analysis)` puts each section in the Session's marker table as kind `:analysis` (in `Session::Markers::KINDS`) named `:"analysis/a_1"`, `:"analysis/b_1"`, `:"analysis/a_2"` (`marker_names`).  Positions: on the render grid the bar's exact position, on tracked audio its time at the analyzed tempo (1/3840 whole note), counted from session bar `at:`; a session tempo more than 0.5% off the analysis' warns (the markers then don't line up).  Earlier markers with the prefix are replaced.  `seek`, `at_marker`, and `render(from:)` take them.
- `Result#compare(form_or_list, from: 1, tolerance: 1)` is a `Structure::Comparison` (the spike's scoring as a value): boundaries (section starts after the first, inside the analyzed bars) matched one to one within `tolerance` bars (`matched`, `missed`, `extra`, `precision`, `recall`, `f`, `exact?`), and pairwise labels (same section name vs the same letter, primes ignored: `label_precision`/`label_recall`/`label_f`); `to_s` prints the two lists side by side.  It takes `take.form`, any Form (`plays`, repeats unrolled), or `[[name, bars], ...]`.

### Known limits

- drums_808 (kick `X.....x...X..x..`, accented offbeat hats): the grid sits half a beat late; more onset energy in every band is off the beat.  Spec'd as a known limit (the median beat phase is 0.5); a backbeat model is the fix (Open).
- Half time (kick on 1 and the and of 3, clap on 3, at 140 BPM): tempo and beats exact, downbeats a beat early.  The kick's long tail makes beat 4's timbre like beat 1's, and the drums outweigh the bass in chroma.  Spec'd for tempo and beats only.
- One constant tempo; 4/4 with occasional 2- and 3-beat bars unless `beats_per_bar:` says otherwise; downbeats need a harmonic or bass change at bar lines (drum-only loops with kicks on 1 and 3 are ambiguous).
- A 2/4 bar after only 2 or 3 bars of half-note kicks is missed: the short-bar cost needs evidence on both sides.
- `at_bar(n)` blocks are scheduled at the timeline position bar n had when scheduled, so in a render whose earlier `at_bar` block changes the meter, a later `at_bar` lands elsewhere; the specs set meters up front with `meter 2, 4, at: bar(5)` (a scheduling gotcha, not a structure issue).

## Measurements

Grid and meter, on the spike's five renders with its scoring (beats and downbeats ±70 ms): the spike's `evaluate.rb` cut down to tempo, beats, downbeats, and irregular bars and pointed at `Structure.analyze`; inputs as in the spike's README (`/tmp/structure-analysis/*.flac` or a private Bench set).  One core, `nice`, on the Linux desktop with other agents running (measured with commit 45df0158's inputs when S1 landed).

| song | BPM | found | error | beat F | beat offset | downbeat F | irregular bars | time | x realtime |
|---|---|---|---|---|---|---|---|---|---|
| night_bus | 126 | 126.005 | 0.004 % | 0.999 | -5.9 ms | 0.994 | 33 (2 beats) | 1.41 s | 123 |
| night_bus_seed12 | 126 | 126.003 | 0.002 % | 0.999 | -4.9 ms | 0.995 | 33 (2 beats) | 1.55 s | 130 |
| tween_song | 96 | 95.98 | -0.021 % | 1.0 | 1.5 ms | 1.0 | | 0.37 s | 126 |
| drums_808 | 112 | 112.002 | 0.002 % | 0.0 | (half a beat) | 0.0 | | 0.27 s | 130 |
| unison_song | 100 | 99.961 | -0.039 % | 0.968 | 2.4 ms | 1.0 | | 0.21 s | 124 |

- Night bus timings: read 0.17 s (ffmpeg), features 1.25 s (the per-frame FFT loop), beats 0.05 s, downbeats 0.01 s, tempo 0.001 s.
- `beats: :dp`: night bus beat F 0.63, downbeat F 0.02 (false 3-beat bars at 7 and 30), tempo -0.25 % on seed 12; the pad songs within 0.1 %.
- Downbeat penalty sweep on the same songs: 8 and 10 add false 2- and 3-beat bars in the night bus (bars 7, 49), 12 and 15 are clean.
- Onset latency: tracked beats measured early by 4.9 ms on generated 808 grooves, 10-11 ms on the night bus, 1.5-3.7 ms on the pad songs; with the 5 ms `ONSET_LATENCY`, the songs measure -5.9 to +2.4 ms.
- Generated grooves (`spec/lib/mb/sound/structure_spec.rb`; an 808 kit with kick on 1 and 3, claps on 2 and 4, eighth hats, and a saw bass changing notes every bar): tempo exact to 0.01 BPM, beats within 0.3 ms after the latency, the 2/4 bar found at 100, 112, 120, 128, 140 BPM with kicks on 1 and 3, 1 and 3.5, or every beat, given 4 or more bars before it.  A render-and-analyze of 8 bars takes about 0.4 s.

Compound meter (`structure_spec.rb`'s synthetic grooves, and the two 6/8 songs of the ACID form comparison, research-acd-format-2, 17893d01):
- Without a check, the songs came out as 4/4 at 4/3 of their tempo (90 -> 120, 103 -> 137.3).  A synthetic 6/8 groove (kick on 1, clap on 4, eighth hats, bass every bar) comes out at 60 (dotted quarters) without a hint, 140 (eighths) at 70, and at 120 (the songs' case) with that hint.
- `:dotted_eighth`: 8.0x vs 0.5x (90 as 120) and 5.7x vs 0.5x (103 as 137.33); regridded, 90.02 and 103.0 BPM found, downbeats within 2 ms of the 2 s bars.
- `:ternary`: the 6/8 groove at 90 (60 found, 8.0x vs 0.6x) and the 4/4 shuffle groove (3.5x vs 0.6x).
- `:threes`: the 70 groove at 140: 42x vs 10x.

Sections (Mac container, one process, when sections landed; the spec rows rerun with `structure_spec.rb`):

| input | boundaries P / R / F (+-1 bar) | labels F | missed / extra |
|---|---|---|---|
| synthetic Numo sections a8 b8 a8 c4 b8 at 240 BPM (spec) | 1 / 1 / 1 | 1.0 | |
| rendered flow intro 8, verse 8, chorus 8, verse, outro 8 at 240 BPM (spec, `take.form`) | 1 / 1 / 1 | label recall 1.0 | (chorus labeled B', a variant of the verse it adds to) |
| night bus (`bin/songs/night_bus_flow.rb`, 173 s), exact grid | 1.00 / 0.80 / 0.89 | 0.79 | pickup (42), lift (58) |
| the same, tracked | 1.00 / 0.80 / 0.89 | 0.79 | pickup, lift (the tracker put the 2/4 bar at 48 instead of 33 on this render; bars 34-47 half a bar off) |

- With the spike's z-scores and plain cosine (no floors, no regularization): an 8-bar loop of random noise hats got 3 boundaries (novelty up to 0.32 against the 0.1 cost; with the floors 0.08, one section), a 16-bar kick + chord loop 4-6; the night bus grid run F 0.82 with extras at 29 (the build's riser half), 86 and 88 (the outro's crossfade and fade).
- A novelty gain of 1.5-1.7 brought the 4-bar test song's verse/chorus split back but the night bus's extras too (F 0.76-0.82), so there is none.
- Speed: night bus analysis 3.6-3.8 s (features 2.5 s; 45x realtime on the Mac container, 120x in the Linux grid measurement above), sections 0.02-0.05 s.

## Open and deferred

- `meters!` (apply the analyzed meter map to a Session): not built; `meters_ruby` prints the lines to paste.  Comes back when someone plays along with an analyzed irregular song.
- Phrases under sections and energy cues (fades, risers, drops) (S3): waits for a use that needs them; the data path (`section_details`) is there.
- A backbeat model (S3): would fix drums_808's half-beat grid and the half-time downbeats; waits for S3.
- Guessed section names (intro, verse, chorus): letters say only what repeats; names come back as an option with S3.
- A plot of the SSM and novelty: the data is in `section_details`; comes back when tuning sections again.
- Other music (S4): tempo drift, 3/4 and 6/8 beyond the compound check, repetition-based boundaries, an annotated corpus; waits for analysis of music beyond our renders and the ACID songs.
- Telling 6/8 from 12/8 on a `:ternary` grid (re-running the downbeats with 2-beat bars): not built; named only until a song needs it.
- 3/4 detection of its own: today it reads as 4/4 with the Viterbi's 3-beat bars at a cost.
- The real 6/8 songs (the two private pairs): `form_compare.rb` should find 90 and 103 if their grids are the 4/3 case; not rerun since the compound check.
