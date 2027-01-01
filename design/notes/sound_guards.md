# Sound guards: the golden set and perceptual fingerprints

<!-- summary -->
"Ears win": sound is the test, exactness only where it is heard or a workflow needs it.  The golden set (`golden/set.rb`: song scripts and presets across the maintainer's genres) is re-rendered by `rake golden:check` and compared by perceptual fingerprints (`MB::Sound::SoundGuard`, `lib/mb/sound/sound_guard/`) against calibrated thresholds.  Changes to DSP, presets, or the plan layer run it; a failure goes to the maintainer as a Bench set and only his verdict re-approves (`rake golden:approve[name] RUN=dir`), never an agent.
<!-- /summary -->

## Quick reference

- `rake golden:check` (or `golden:check[techno]`), `rake golden:list`; the set is `golden/set.rb`, fingerprints from `MB::Sound::SoundGuard`.
- Run it for changes to DSP, presets, or the plan layer; a moved piece goes to the maintainer as a Bench set, and only his verdict re-approves (`rake golden:approve[name] RUN=dir`), never an agent.
- Spec `spec/lib/mb/sound/sound_guard_spec.rb`.

The summary block above feeds the generated index (`design/notes/README.md`, `rake docs:index`).  Update it when behavior changes.

## Intent

"Sound decides.  Exactness only where it can be heard or a workflow needs it (takes, stems).  Sound is guarded with reference renders he has approved."  The sound guards compare what a listener gets across changes, the way specs compare samples, so a deliberate sound change and an accident can be told apart when they happen, not by archaeology afterwards.  A guard failure is a prompt to listen, never a verdict, and never something an agent clears by re-approving.

## Current design

### "Ears win"

The guard rule is "Ears win" (workbench `research/zoom-out/decisions.md`): sound decides, and exactness is kept where it can be heard or a workflow depends on it.  Why: sample-exact checks flag inaudible changes (buffer sizes, rounding) and miss audible ones nobody wrote a spec for, while what the maintainer cares about is the sound.  The exactness policy that goes with it (`.claude/collaboration.md` "Ears win"):
- Reproduce what was heard: seeds, takes, and variants render identically on the same settings (same code, same buffer size).
- Buffer sizes: "within -80db if possible. Just not obsessed over and never part of persona concerns."
- New C kernels may compare with a Ruby reference within a stated tolerance instead of a bit-exact mirror.
- Integer frame counters on hot paths, Rationals for musical positions.

The trigger was the SQ-80 regression question ("Did the code change or did I?"): nothing compared sound across merges, so a deliberate default change (lp4 `tuning: :musical`) and patch edits from Bench notes could only be told apart afterwards by archaeology (workbench `research/sq80-regression/README.md`).  So the guard uses a golden set of approved renders across his genres, perceptual measures (loudness, spectral, and envelope distances instead of md5), fingerprints committed in the repo with the approved renders outside git, and failures that go to the Bench automatically, with re-approval updating the fingerprint.

### Only his verdict re-approves

A failing piece is not an error to fix by re-approving.  An intended sound change goes to the maintainer as the run's Bench set, and `golden:approve[...] RUN=dir` follows his verdict; an unintended one is a bug.  Why: the approved renders are what he heard and approved, the guard is finer than his ears (Thresholds), and an agent re-approving would erase the very comparison that tells a code change from his own edits.  A change meant to alter sound names the pieces it moves in its report.

### When it runs

Changes that touch DSP (nodes, kernels, filters, oscillators, envelopes, effects, mastering), presets, or the plan layer run `rake golden:check` before merging (collaboration.md, the agent-brief skill).  On the Mac container wrap it in `flock /claude/heavy-run.lock` like other heavy runs.  The suite never renders the set itself.

### Pieces

`golden/set.rb` lists the pieces in plain Ruby (`MB::Sound::SoundGuard.golden_set do piece ... end`): a song script with its options (rendered as `ruby -Ilib SCRIPT -q -f -o OUT OPTIONS`, so the script runner, its options, and the script's own master chain are in the test), or a block returning a graph with `bars:` and `bpm:` (a preset on a phrase; rendered by `golden/render_piece.rb NAME OUT` in a process of its own, seed 1).  Each names the genre it stands for and what it covers.  Every piece renders in a process of its own (no state carried between pieces), `PARALLEL` (default 2) at a time.  Pieces must be deterministic (same command, same samples): a piece that stops being so fails `rerender` in the calibration and gets fixed (a seed), not wider thresholds.

| piece | genre | render | covers |
|---|---|---|---|
| ambient | ambient | `genre_demo.rb -G ambient -s 20` | bowls on clocks, rain and wind through a `:weather` bus, `sounding`, reverb |
| generative | generative | `generative_blur.rb -b 8` | seeded generators, blurred harmony, a granular cloud |
| chimes | ambient | `wind_chimes.rb -b 4` | dust, drift, modal resonators |
| swarm | cinematic | `swarm_song.rb -b 6` | the Deep-Note-like swarm of gliding saws |
| press_chop | lo-fi | `press_and_chop.rb -b 8` | sampler presses, chops with pitch marks, SP-1200 edits |
| grit | industrial | `node_graph_grit.rb` | a bass under rising distortion (ADAA shapers) |
| supersaw | EDM | `unison_song.rb -b 8` | unison supersaw pad in stereo, detuned bass |
| techno | dark techno | `genre_demo.rb -G techno -s 30` | tr909, rumble and echo buses, ducking, master chain |
| wavetables | electronica | `wavetable_song.rb -b 8` | wavetable scan pad, sampled piano, arp |
| feedback | electronica | `feedback_song.rb -b 8` | Karplus-Strong, tape echo, flanger, 808 |
| house | house | `genre_demo.rb -G house -s 30` | house template: kit, bass, buses, pump |
| vocal_club | house | `vocal_lead_song.rb -b 8 --master club` | formant + lp4 + key-tracked crusher lead; the `:club` mastering preset |
| drums909 | house | `drums_909.rb -b 8` | TR-909 machine, shuffle, flams |
| tunnel_vision | DnB | `tunnel_vision.rb -b 16` | neuro roller: reese, buses, sends, drum bus, master |
| acid | electronica | `acid_song.rb -b 8` | diode-ladder 303 voice, accents, slides |
| reese | DnB | `preset :dnb_reese` on a bass line, 4 bars at 174 | a graph document, unison, lp4 |
| cables | electronica | a 4-voice saw through lp4 on an arpeggio, 4 bars at 120 | map nodes written in code: an LFO by its ends (`at(400.hz..1600.hz)`), key tracking and velocity `around` a cutoff |
| tine_keys | lo-fi | `preset :tine_piano` on soft chords, 4 bars at 96 | FM tine with pickup drive |

No SQ-80 patch is in the set while the demo ban stands (a guard spec checks it).

### Fingerprints (`MB::Sound::SoundGuard::Fingerprint`, FORMAT 1)

The guard code is `lib/mb/sound/sound_guard.rb` plus `lib/mb/sound/sound_guard/` (`fingerprint.rb`, `comparison.rb`, `golden_set.rb`, `runner.rb`).

Measured on the render as a listener gets it (the mix after the master), with the library's own analysis: BS.1770 loudness (`MB::Sound.loudness`) and `Structure::Frames` (2048-point Hann STFT every 512 samples, 64 mel bands 30 Hz-16 kHz, onset envelope).

- `loudness`: integrated LUFS, true peak (dBTP), LRA, sample peak.
- `momentary`: momentary loudness every 100 ms.
- `mel_mean` and `mel`: a 32-band mel spectrum (pairs of the 64) of mean power, over the whole render and per 0.5 s segment, with `segment_db` (each segment's total).
- `envelope`: frame energy in dB every 1024 samples (21 ms).
- `onsets`: peaks of the onset envelope (local maxima over ±3 frames, at least 1 deviation), `[seconds, strength]`.
- `centroid`: of the mean spectrum, Hz.
- `stereo`: side/mid energy overall, per band (<150 Hz, 150 Hz-2 kHz, above), and per segment; L/R correlation (nil for mono).
- `source`: the command, commit, render time.

Written one segment per line so diffs stay readable.  `golden/fingerprints/<name>.json` is committed; changing what the extractor measures bumps `FORMAT`, and `rake golden:refingerprint` re-extracts every committed fingerprint from the approved renders (no re-render, no re-approval).

### Comparison (`MB::Sound::SoundGuard::Comparison`)

Ten distances, each against its own threshold; a piece passes when all are within.  Level and timbre are kept apart: the spectral and envelope distances remove the mean (level) difference, so a gain change shows on the loudness distances only and a filter move on the spectral ones.

| distance | measures | threshold |
|---|---|---|
| `loudness` | integrated LUFS difference | 0.25 LU |
| `true_peak` | true peak difference | 0.5 dB |
| `loudness_curve` | 95th percentile momentary-loudness difference where either is within 40 LU of the loudest | 0.4 LU |
| `spectrum` | RMS of the whole render's mel-spectrum difference, level removed, bands within 60 dB of the top | 0.1 dB |
| `spectral` | the same per 0.5 s segment (bands within 50 dB), averaged over segments within 40 dB of the loudest | 0.25 dB |
| `centroid` | spectral centroid difference | 8 cents |
| `envelope` | 95th percentile frame-energy difference, median (level) removed, where either is within 50 dB of the loudest frame | 0.5 dB |
| `onsets` | the larger share of strong onsets (strength >= 2) in either render with no onset in the other within 30 ms | 0.15 |
| `width` | largest side/mid difference, overall and per band, floored at -40 dB | 0.3 dB |
| `duration` | length difference | 0.05 s |

The thresholds sit above every change known to be inaudible and below the audible ones where those moved the sound (Measurements).  So the guard catches a 1 dB level change anywhere and a filter retune or 10% cutoff move wherever it changes a piece's spectrum by about a tenth of a dB (RMS over bands) or its centroid by 8 cents, which is finer than the maintainer's own verdict on the SQ-80 tuning A/B ("same", on a solo patch whose 64-band mel shape moved 1.7 dB RMS in the regression study): failures are prompts to listen, not verdicts.  If intended changes trip it too often, widen `spectrum`/`spectral`/`centroid` first (each 2x keeps every inaudible change passing with margin).  The thresholds hold for this set as calibrated; when pieces change a lot, recalibrate (`calibrate.rb`).

### Files and tasks

- Approved renders: `<golden dir>/approved/<name>.flac` plus `<name>.json` (command, commit), never in git.  The golden dir is `MB_SOUND_GOLDEN_DIR`, else `tmp/golden` in the main checkout (renders in `tmp/golden/approved/`; found through `git rev-parse --git-common-dir`, so every worktree shares it) (`SoundGuard.golden_dir`).  The maintainer's approvals live in `/mb-sound/workbench/data/sound-design/sound-guards`, so golden tasks set `MB_SOUND_GOLDEN_DIR` to it (CLAUDE.md).
- Runs: `<golden dir>/runs/<UTC stamp>-<check|approve>-<commit>/`: each render and its log, `report.txt`, `results.json` (distances per piece), and for failures `bench/` (320 kbps MP3s, levels as rendered: a level change is what is being judged) plus `bench_set.py` (a Listening Bench set, approved vs new, each variant's `code` the git checkout and render command) for the main session to publish.
- `bundle exec rake golden:check` (all) or `golden:check[techno,dnb]` (or `PIECES=`), exit status nonzero unless everything passes; `RUN=dir` re-fingerprints a run's renders instead of rendering.
- `rake golden:approve[name]` (with a run: `rake golden:approve[name] RUN=dir`) renders and approves (fingerprint into `golden/fingerprints/`, render into `approved/`); `RUN=dir` approves a check run's renders (after the maintainer's Bench verdict) without rendering again.  Commit the fingerprints.
- `rake golden:list`, `rake golden:refingerprint`.
- `golden/calibration/calibrate.rb` re-runs the calibration (perturbations through `golden/calibration/perturb.rb`, loaded with RUBYOPT into the render processes) and writes `golden/calibration/results.json`.
- Specs: `spec/lib/mb/sound/sound_guard_spec.rb` (synthetic signals for the extractor and each distance; a two-piece runner round trip with `spec/test_data/golden_tone.rb`; a guard that every piece in the set has a committed fingerprint in the current format and no SQ-80).

## Measurements

Set size and render cost (one render pass of the 17 pieces at PARALLEL=2 on the Mac's i9 under load, without YJIT, since renders run as `ruby -Ilib`): about 6.3 minutes of audio, about 2 minutes a pass; fingerprints about 1 KB per second of audio (348 KB for the 17 pieces).

| piece | audio | render time |
|---|---|---|
| ambient | 35 s | 82 s (the slowest; the ambient template renders at 0.4x realtime) |
| generative | 24 s | 10 s |
| chimes | 16 s | 5 s |
| swarm | 25 s | 7 s |
| press_chop | 13 s | 4 s |
| grit | 23 s | 4 s |
| supersaw | 26 s | 6 s |
| techno | 47 s | 31 s |
| wavetables | 21 s | 13 s |
| feedback | 21 s | 9 s |
| house | 40 s | 31 s |
| vocal_club | 16 s | 11 s |
| drums909 | 17 s | 4 s |
| tunnel_vision | 32 s | 25 s |
| acid | 16 s | 3 s |
| reese | 6 s | 2 s |
| tine_keys | 10 s | 3 s |
| cables | 8 s | 1.4 s (added later; on the Linux 7950X, not the Mac) |

Calibration (`golden/calibration/calibrate.rb` over all 17 pieces, ambient then at `-s 30`, at 757f233e plus the guard code; every distance per piece and change in `golden/calibration/results.json`):
- Changes known to be inaudible: a second render (all 17 bit-identical: the pieces are deterministic), 128-sample render buffers instead of 800 (14 of 17 renders differ in samples), Gaussian noise 80 dB under each render's RMS, +0.1 dB.  Changes known to be audible: +1 dB; lp4/diode `tuning: :hardware` (the SQ-80 suspect); every lp4/diode cutoff x1.1 (+1.65 semitones).  The tuning and cutoff changes alter only the 9 pieces that use lp4 or the diode.
- Largest distance over the inaudible changes: loudness 0.10 (the +0.1 dB), true peak 0.10, loudness curve 0.10 and envelope 0.10 (the fingerprint's 0.1 dB rounding), spectrum 0.024, spectral 0.056, centroid 0, onsets 0, width 0.01, duration 0.015 s (renders end on whole buffers).  Thresholds sit 2.5x (loudness) to 4x (spectrum, spectral) or more above those.
- +1 dB fails all 17 pieces (loudness, true peak, loudness curve 1.0 each), and nothing else: level and timbre stay apart.
- `tuning: :hardware` fails 7 of the 9 pieces it changes (generative, chimes, press_chop, techno, vocal_club, tunnel_vision, reese); it passes acid (spectrum 0.055, centroid 4.4 cents) and house (0.056, 0 cents), where the filters run at resonances whose tuning scale is near 1 or sit low in the mix.
- cutoff x1.1 fails 7 of 9 (generative, press_chop, techno, vocal_club, tunnel_vision, acid, reese); it passes house (centroid 3.4 cents) and chimes (width 0.10).
- All inaudible changes pass on every piece.

## Open and deferred

- The selection of pieces is a proposal he may adjust.  Not yet represented: guitar/live input, the cinematic "trailer" wavetable bass beyond `wavetables`, jungle breaks (`genre_demo -G jungle`), funk; come in when those parts of the library change or he asks.
- The factory bank (a piece per patch family): joins when the patch library has one; SQ-80 pieces return when the demo ban lifts.
- Not picked when the guard was designed, and what would bring each back: selective per-change runs (if a full check gets too slow to run per DSP branch), declared-change bookkeeping (if intended changes get hard to tell from failures), a listening budget and a verdict archive (if Bench verdicts on guard failures pile up).
- Recalibration: the thresholds come from this set's renders on one machine; rerun `calibrate.rb` when pieces change a lot.
