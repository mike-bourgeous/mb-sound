# CUE and MAIN: auditioning before launch

<!-- summary -->
`cue :acid, sound` (console `CueMethods`, `Session::Cue`, `Arrangement::Cue`) plays a part on CUE (headphones) only, as player `:"acid/cue"`, in time with the set; `launch :acid` renames that same Player to `:acid` on its exact landing frame, ramping MAIN in and CUE out over `fade:`; `cue :drums` pre-listens a playing part (PFL), `cue :drop` cues a scene's changed tracks; `uncue`, `cues`.
CUE is dry (pre-bus, pre-master) and never reaches renders, stems, or taps; phones blend with knobs `:phones`/`:cue_mix`, and `cue_output` puts CUE on channels 3-4, split left/right, or off.
A track's cue copy follows its patch and `fx` at once (`Arrangement::BuildCopies`, the check armed monitors use), so `launch` brings the current sound.
<!-- /summary -->

## Quick reference

- `cue :acid, sound` (CUE only), `cue :drums` (pre-listen), `cue :drop` (a scene's changed tracks), `launch :acid` (to MAIN at the launch point), `uncue`, `cues`.
- Phones: knobs `:phones` and `:cue_mix` (`cue_mix 0.3, save: true`); `cue_output :split` and the other outputs below.
- A track's copy `:"x/cue"` is rebuilt (carrying its notes) when `fx`, `track`, `bind`, a build knob, or undo changes its build: `BuildCopies#sync_copies`, `#copy_problems`.
- CUE never reaches renders, stems, or taps.  Spec `spec/lib/mb/sound/session/cue_spec.rb`; help `help :cue`.

## Intent

A DJ-style cue: a part is heard in the headphones, in time with the set, before the audience hears it, and then goes live as the very same running sound, without a restart.  Cueing is for listening, never part of the mix: what is cued never reaches a recording, a render, or another part, and it never becomes a second mixer with effects of its own.

## Current design

CUE comes from the terminal UI study's "Staging: CUE and MAIN" (`research-terminal-ui`): `launch` takes the same running graph from CUE to MAIN, and CUE never reaches renders, stems, taps, or buses.

### Commands

```ruby
cue :acid, acid_line.tone.saw.lp4(800) * 0.4   # plays on CUE (player :"acid/cue"), MAIN untouched
cue :bass, bass_b                               # a track: its patch on the clip, on CUE (cue :bass, clip)
cue :lead                                       # a track not playing: its patch on its clip, on CUE
cue :drums                                      # a player already on MAIN: pre-listen (PFL), MAIN untouched
launch :acid                                    # to MAIN at the launch point: same graph, no restart
launch :bass, fade: 1.beat, on: :bar            # crossfades CUE out, MAIN in (and the old :bass out)
uncue :acid                                     # stops the cue player / ends the PFL (no names: all)
cues                                            # what plays on CUE
turn :phones, -6.db                             # phones level (a Session knob, MIDI-learnable)
turn :cue_mix, 0.5, over: 2                     # phones blend: 0 = CUE only, 1 = MAIN only
cue_mix 0.3, save: true                         # set it and keep it as your starting blend
cue :drop                                       # a scene: cues every track whose clip it changes
launch :drop                                    # the scene, with those cued graphs taking over
cue_output :split                               # where CUE goes (below)
```

- `launch :name, ref` (`launch :x, ref`: a clip matrix slot, `ArrangementMethods#launch`) launches a slot; `launch :name` without a ref launches a cue.
- `cue` starts right away unless given a launch point (`on:`/`in:`/`at:`): clips follow the timeline, so the part is in time anyway, and a `bg`-style next-bar default would leave a `cue` then `launch` in the same bar never heard (found by `cue_spec`).
- `bg :x`/`go` starting a new `:x` also stop `:"x/cue"` at the same time (declick; a journaled `:stop`, undone with the command).  That stop ends only the cue playing or due by that start: a cue queued for a later bar survives a start landing now (a flow's relaunch at a seek back once cancelled it; arrangement.md, Seeks).
- A queued `:launch` counts as a start (`Changes::START_KINDS`), so `stop :x` cancels it and `go` leaves a track alone whose cued clip is about to launch.  A `:launch` landing after a later `bg`/`go`/`tweak` restarted the track (which stops its cue) lands as nothing instead of raising on the render thread (shrunk session fuzz songs in `session_fuzz_spec.rb`).
- Launching what was pre-listened: `cue :pad` of a playing part is a PFL, so `launch :pad` (`Session#pfl_after_queue?`: also one still queued in a scheduled block) ends the pre-listen with one line saying it already plays on MAIN.  `launch` alone launches the one part on CUE (`Session#cued_names`: cue players playing or queued, and pre-listens; an error naming them when there are several, or saying none is).  A name nothing answers to suggests cued, track, and scene names (`launch :pd`: did you mean :pad?), since the first take that used it typed exactly that.
- `bg :pad` with only a track's name plays its clip again (a note when it already plays).

### Routing

- A player's strip (contract K7) is fade, level (arrangement.md "Track levels"; a cue player plays at its track's level), mute/solo, then the **route**: two gains, MAIN and CUE (`Session::Cue::Levels`, exact `Fades::Ramp`s counted in session frames).  Players with neither (every player unless cued) take the plain path (`Player#cue` nil), so CUE costs nothing when unused.
- Cue players are named `:"name/cue"` (a second copy of the track, the only one): MAIN 0, CUE 1.  So a cued replacement for a playing `:bass` runs next to it, and listings show both.  `mute :bass` mutes `:"bass/cue"` too (`mute :x` mutes the cue player of `:x`); solos don't silence cue players (a solo is about MAIN).
- MAIN 0 also zeroes everything the player sends: buses, `to:`, readers.  So renders, stems, `rec_audio`, taps, and the UI's mix ignore CUE (cue players add exactly nothing to MAIN).
- CUE is **dry**: the cue mix is the cue players' (and PFL players') post-strip sound, before buses and the master chain, so the master chain isn't paid for twice.
- **Phones mix** per span: `phones = (cue * (1 - cue_mix) + main * cue_mix) * phones`, where `main` is the post-master MAIN mix (with a post-chain master gain).  `cue_mix` starts at `Session.cue_mix_default`: 0 (CUE only) unless the user saved another with `cue_mix 0.3, save: true` (his words: "Default cue only, saveable as a user preference similar to monitor level"; `Cue::Prefs`, `cue.json` in `Internal.help_data_dir` next to the listening level, applied by bin/sound.rb at startup like `Help::Level.apply`, so scripts and specs start from 0).  `phones` starts at 1 (0 dB, range 0..2).  Both are Session knobs created on the first cue command (`Cue#cue_knobs`), so `turn`, `over:`, `learn`, takes, undo, and the knob panes work on them; a user knob of that name is used as it is.
- **The phones have their own safety limiter** (`SafetyLimiter#phones_limited`, -1 dBFS), last on the phones mix, after `:cue_mix` and `:phones` and before `:split` mixes it to one ear: a loud cue never turns the room down, nor a loud room the phones.  It stays on under a master chain (they are on someone's ears), which takes only MAIN's off.  MAIN is limited first, in stereo, over the whole buffer, and `Cue#end_cue_span` only keeps what the phones need (`Cue::Span`), so the first cue doesn't change MAIN's level and `:cue_mix` blends in what the room hears.  (Until 2026-12-25 the split was composed before the limiter: from the first cue nothing was limited.)
- The monitor trim (`MonitorTrim`) applies to the phones channels too, after both limiters.
- The keys stay on MAIN: a cued copy hears none until it is launched (`Hands#build` with `cue: true`).

A foreground `play x` goes to the phones the same way while CUE is heard (`#cue_heard?`), but never engages the split, and isn't in `cues`: audio_io.md, "`play` beside the mix".

### Launch

`launch :x` is one change (`:launch`, subject `:x`) at the launch point: the track's `q:` (else the set's `quant`) for tracks, `:bar` while playing otherwise, or `on:`/`in:`/`at:`.  On its exact landing frame:
1. the players named `:x` on MAIN stop there, crossfading out over `fade:` (default the 5 ms declick);
2. `:"x/cue"` is renamed `:x` (the same Player and graph: envelopes, delays, clips carry on);
3. its MAIN gain ramps 0 -> 1 and its CUE gain 1 -> 0 over the same `fade:` (CUE stays at 1 if `:x` is pre-listened).

The rename takes effect from the first frame of the span the launch lands in; what depends on the frame reads the MAIN ramp instead: a muted `:x` with a pre-mute send wakes on the ramp's start (`Cue#cue_main_from`), not the span's start, so 367- and 800-frame renders agree (SessionFuzz seed 781023).

For tracks the Arrangement adopts the cued clip as the track's clip (`Arrangement::Cue#adopt_cue`), so scenes and listings know what the track plays.  `launch` with nothing cued raises (live: `live_error`).

Scenes (`Arrangement::Cue#cue_scene`, `#launch_cued_scene`): `cue :drop` cues each patch track the scene gives a new clip; `launch :drop` launches those cues at each track's launch point (`tr.q`, else the scene's `q:`, else `quant`), adopting their clips, then runs `go :drop`, which leaves them alone (already playing that clip) and changes the rest.

PFL: `cue :x` on a playing player ramps its CUE gain to 1 (declick), MAIN unchanged; `uncue :x` back to 0.  A graph replacing `:x` keeps the PFL (it belongs to the name, like mutes).

### A cued track's copy follows its build

`fx`, a redefinition, `bind`, a build knob's turn, and undo or redo of any of them rebuild `:"x/cue"` at once, carrying its running state so its notes play on, and a launch then takes the rebuilt copy to MAIN, so what launches is what the track is now.  The check is the one armed monitors use, `Arrangement::BuildCopies#sync_copies` (arrangement.md, "Copies follow the track's build"): the copy's graph remembers the track's build revision (`Cue#start_cue_copy`), and a copy with an older one is rebuilt by `Cue#refresh_cue`; a cue given a graph (`cue :acid, sound`) has no revision and is left alone.  Undo brings the old copy back as undo brings back any graph: its held note sounds again from the next note-on.  Specs: cue_spec ("rebuilds a cued track's copy ..."); arm_state_spec's walk cues, launches, and uncues.

### Undo, takes, exactness

- `cue :x, sound` is a `:bg` of `:"x/cue"` and `uncue` a `:stop` of it (the usual player undo).  PFL and launch are `:cue`/`:uncue`/`:launch` changes with subject `Cue::CueSubject`; their snapshot (`Cue::CueState`) holds the PFL set, the cue player's serial, and the `:x` PlayerState, and undoing a launch renames the player back to `:"x/cue"` (CUE again) and restores the old `:x` the usual way.
- Every gain change is a frame-counted ramp from the change's landing frame, so CUE and MAIN are the same at any buffer size (`cue_spec` renders at 800, 128, and 7 frames); takes replay the console lines and land them on the recorded frames.

### Outputs

`Session#cue_output` (console `cue_output`):
- `:auto` (default): `:ports` when the output has twice the Session's channels (MAIN 1-2, CUE 3-4); on a stereo Session with a 2-channel output, `:split` from the exact frame CUE is first used (a cue player starting or a PFL landing; MAIN stays stereo until then), else `:off`.  His reason for `:split`: "clubs are usually mono anyway"; the first `cue` in the console on a 2-channel output warns once per user (saved in `cue.json`) and names `cue_output :phones` and `:off`.  `cue_output :auto` is `:off` in a Session rendering into a file (non-realtime, an output that `#writes_file?`: FFMPEGOutput, through RenderPeak/RenderWindow wrappers), so a render with a `cue`, or a take replayed to a file, keeps a stereo MAIN.
- `:ports`: CUE on channels 3-4.  Open such an output with `CUE_OUTPUT=ports bin/sound.rb` (the Session then opens `MB::Sound.output(channels: 4, cue: 2)`) or, while idle, `use_output output(channels: 4, cue: 2)`.  On JACK the ports are `out_1`, `out_2`, `cue_1`, `cue_2` (`out_1 out_2 cue_1 cue_2`) on the one shared client, connected to physical playback 1-4 when they exist (else the cue ports stay unconnected for qjackctl/qpwgraph); miniaudio opens a 4-channel device (an interface with 4 outs; a stereo device would downmix).  One device or client keeps both sample-locked (two devices would drift).
- `:split` (2-channel; the `:auto` default there once CUE is used): left = MAIN in mono, right = the phones mix in mono (the DJ "split cue" for a laptop and a Y-cable; the left/right split he expected).
- `:phones` (opt-in, 2-channel): both channels carry the phones mix (practicing on headphones alone; turn `:cue_mix` up to hear MAIN).
- `:off`: CUE isn't heard, MAIN stays stereo (in the console the first `cue` on an output that can't carry CUE warns and names the options).

Renders never write CUE.

## Measurements

- CUE and MAIN identical at 800, 128, and 7 frames per buffer: `bundle exec rspec spec/lib/mb/sound/session/cue_spec.rb`.
- Launch landing at any buffer size, pre-mute send wake: `FUZZ_SEED=781023` in `spec/lib/mb/sound/session_fuzz_spec.rb`; cue/launch fuzz seeds 6, 20, and 427306 are kept there as shrunk songs.

## Open and deferred

- A copy of the master chain on CUE (a wet cue): not now, since it doubles the master cost; returns if cueing through the master's sound turns out to matter in a set.
- CUE as a stem in renders (`render(..., cue: 'phones.flac')`): not built; returns when a take of a cueing set needs the phones side kept.
- Cueing an armed track (its monitor on CUE while playing in): not built; returns with live input rehearsal work.
- CUE on a second device: two devices drift, and ASRC is a later audio I/O project (audio_io.md).
- Terminal UI: a CUE badge from `Session#cue_info`, CUE meters from the phones channels, Tab for the CUE/MAIN prompt target, `^L` launching the last cue: waits for terminal UI work.
