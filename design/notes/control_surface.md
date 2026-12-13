# Control surfaces (`MB::Sound::Surface`, `BControl::Profile`, `surface`)

<!-- summary -->
A control surface is four layers: a device profile at the edge (`Surface::Profile`; `BControl::Profile` for the BCF2000: controls, its generated base preset, decoding, feedback, quirks), the device-independent surface model (`Surface::Model`: values, gestures, quiet periods, motor guard, LEDs), the mapping (`Surface::Mapper`: focuses and pages as Ruby data, DESIGN first), and the session side through `Surface::SessionSide` (knob turns, the library).
`Surface::Link` connects a profile to a device by port name (the MIDI bridge too); `MIDI::Feedback` sends NRPNs, pairs, CCs, and LED note-ons coalesced and rate-limited.
Console: `surface 'BCF2000'`, `ui.show :surface`.
<!-- /summary -->

## Quick reference

- `surface 'BCF2000'` (`api: :bridge` for a unit bridged in) connects and sets the unit up: global setup read (dead time, interval; never written), base preset uploaded into the working preset (never a slot), values read; `surface` status, `surface.reload`, `surface.off`, `surface.model` (`set`, `led`, `on_event`, `snapshot`).
- `BControl::Profile.new.base_preset` (`.to_bcl`), `#differences(preset)`, `#upload(link)`, `#read_global`, `#read_preset`; `BControl::Preset.blank`, `#learn_output=`, NOTE buttons (`#note=`).
- `Surface::Link.new(profile, 'name', api:)`; `Surface::Model` (`HOLD_TIMES`, quiet, guard, motors, `expect_snapshot`, `resync`); `Surface::RingStyle.kind(param)`.
- Mapping: `surface.focus :design, track:`, `surface.mapping` (Ruby; `Surface::Mappings.parse/load/build`, `DESIGN`), `Surface::Mapper` (`ACTIONS`, GAP, FOLLOW, HANDS), `Surface::SessionSide` (sections, preview, commit, TrackSound).
- `MIDI::Feedback.new(output, rates:)` (`nrpn`, `cc14`, `cc`, `note`, `flush`, `start`); `midi_out(...).feedback`.
- Specs: `spec/support/fake_surface.rb` (a pretend unit on the JACK dummy: answers BCL lines, global setup, snapshots; keeps NRPN values, LEDs, the uploaded preset; sends its hello); never a real unit.

## Layers (the maintainer, 2026-12-12: "Architecturally the code should have good layering so a different control surface could be adapted later")

1. Device profile (`Surface::Profile`, subclassed in the device's own code, where its format names stay: `lib/mb/sound/b_control/profile.rb`).  A new device provides: `#name`, `#ports` (a Regexp of its port names; `SurfaceMethods.profiles` picks a profile by it), `#controls` (`Surface::Control`s: id `:fader1`, `:encoder3`, `:push2`, `:upper5`, `:lower8`, `:user4`, `:page1`; role, index, kind, and capabilities: motor, ring, LED, bits, relative), `#shift` (the SHIFT key's id), `#decode(event)` (a `MIDI::Event`, decoded NRPNs and pairs included, to `[id, :value | :step | :press | :release | :hello, value, raw]`, nil for messages not its own), `#drop?(event)` (messages it ignores on purpose), `#transmit(feedback, control, :value | :led, value)`, timing (`#rates`, `#quiet`, `#guard(count)`), and setup (`#setup(link)`, `#sync(link)`, `#status`).  Nothing in the model, the mapping, or the session side changes for a new device; a device with fewer controls may need a mapping variant (slice 2).
2. Surface model (`Surface::Model`, device-independent): values 0..1 per fader and encoder; pressed buttons; LED states (:off, :on, :slow 1.5 Hz, :fast 5 Hz) with blinks timed on the host; gestures (`:press`, `:release`, `:hold` at 0.5 and 1 s, `:step`, every event marked `shift:` while SHIFT is held); jump, never pickup (his rule: "Jump the value to the fader when I move it"); a quiet period per control after it moves (host values wait and the latest goes out when it ends: the unit ignores host values for its dead time after a touch); a motor guard after a host move of a motor fader (input from it is ignored that long: the fader reports nothing while its motor runs); motors on or off (off: values stay on the host until `set(..., jump: true)`: page and focus changes jump once); a momentary button's light sent again on its release (the unit lights it while held and clears it on release); requested snapshots taken without `:move` events; `resync` after the device's hello.
3. Mapping (slice 2): focuses (DESIGN, PERFORM, MIX/CUE), the column rule, pages, wide, free pages, the frame; saved and printed as Ruby (RubyValue); a focus pairs a mapping with a UI layout.  The decided layout: `workbench/briefs/2026-12-12-control-surface-layouts/layout-decided.md` (private to the workbench).
4. Session: knobs, levels, mutes, cue, scenes, transport, undo, library actions through the existing commands and `Session#change`.

`Surface::Link` joins a profile, a device's MIDI ports (found by name like any port; `api: :bridge` for the MIDI bridge), a model, and a `MIDI::Feedback`: one thread reads every 2 ms (stamps with the input's own spacing, `MIDI::Bridge::Stamper`), decodes NRPNs with `MIDI::ParamDecoder` (expiring a half whose other half never came), drops what the profile drops, feeds the model, runs its timers, and flushes the feedback.  SysEx from the device goes to taps (`#sysex_input` for a send's replies, `#request_lines` for a request's answer), never to the model except the profile's hello.  Feedback and SysEx writes share one lock, so an NRPN's four messages never have a SysEx line between them.

## The B-Control profile and its base preset (surface-1, 2026-12-13)

Facts from the reverse-engineered MIDI implementation (Mark van den Berg, 1.2.9; private copy in the workbench data) and from measurements on the maintainer's unit (2026-12-12, `ideas-midi` in the private memory): faders read about 10 bits (steps of 16-18 in 0..16383) about every 18 ms; encoders 2-3 ms at interval 2; a fader sends nothing while its motor moves it; full motor travel ~150 ms (one fader), longer with all eight; a snapshot returns stored values (103 messages in ~36 ms); an open pedal socket sends noise while the motors run; buttons light by note-on velocity above half their own velocity (note-off ignored); dead time 450 ms and interval 2 ms are his settings.

The base preset (`BControl::Profile#base_preset`, 235 lines; checked: it parses back to the same preset, `#differences` empty):

- `$preset`: `.request on` with a LEARN output `.tx $F0 $7D $6D $62 $01 $F7` (sent when the preset is selected again: the hello, so mb-sound resyncs), `.egroups 1` (the four group keys become buttons 57-60: the host's page keys), `.fkeys on`, `.lock off` (STORE LEARN EDIT EXIT and PRESET stay the unit's), `.init` (clears whatever elements were there), `.snapshot off`.
- Channel 16 for everything: away from channel 1, where keyboards and synths default, so surface notes never play an instrument by accident; EDIT + EXIT's panic messages (every channel) are dropped by the profile.
- Numbering, role and index readable: faders NRPN MSB 1 / LSB n (129-136), encoders MSB 2 / LSB n (257-264); buttons are NOTE buttons whose note is the unit's button number (pushes 1-8, strip rows 33-40 and 41-48, user keys 49-52, page keys 57-60).
- Faders 1-8: 14-bit NRPN 0..16383, `.motor on`, `.override move`, `.keyoverride 52` (holding the fourth user key, SHIFT, switches the motors off inside the unit; MIDI Implementation 18.4: "the number of the button that you can keep pressed to temporarily switch the motor off").
- Encoders 1-8: 14-bit NRPN 0..16383 absolute (a host value sets the encoder and its ring), `.resolution 2048 4096 8192 16384` (8 slow turns end to end, 1 fast; the unit's own default for this range is 96 192 768 2304, 170 slow turns), ring styles 12dot on E1-7 and bar on E8.
- Buttons: `.easypar NOTE 16 n 127 toggleoff` (momentary: note-on 127 at press, note-on 0 at release); the host sends 127 and 0 only.
- `.showvalue off` everywhere (the 4-digit display cannot show 14-bit values).
- Fader 9 (the foot controller socket) and the foot switches have no section: no output.
- No `$global` section and no `$store`: the unit's global settings are his, and the preset lives in the working memory only.  An upload sets every element's Default, so its Value: the faders move to 0 on every upload (8 motor moves).

## The mapping and the DESIGN focus (surface-2, 2026-12-13)

The decided layout (`layout-decided.md`, the persona's first picks where he has not answered) as data and a runtime:

- `Surface::Focus` (name, `ui:` the screen it pairs with, pages, keys, SHIFT keys, holds) and `Surface::Page` (a section page generated from the inspected track's params, or a free page written control by control; `eight: true` gives it column 8, whose keys 40 and 48 stay the master's).  `Surface::Mappings` is the DSL (`focus`, `section`, `page`, `fader`, `encoder`, `push`, `key`, `hold`); `#to_ruby` prints it, and `Mappings.parse`/`.load` read it back as data (`MB::Term::DataFile`: no eval).  `Mappings::DESIGN` is the default focus.
- `Surface::Mapper` runs a focus on a model: the frame (page keys choose pages; the lit one again: wide, faders params 1-7 and encoders 8-14, then columns again; more than 14 params: the next 14; SHIFT + page 4 the fifth section; column 8 the master: fader the listening level, `Session.monitor_gain`, 0 = silence, else -48..0 dB; encoder the `:phones` knob; lower key 48 DIM, -20 dB), the column rule (fader coarse and encoder fine on one param, both absolute positions of the knob's own range and curve), and the focus keys (ACTIONS: revert, prev, next, compare held, audition, revert_all, ab latched, save and save_over on a 1 s hold).
- Moves are live (`Session#preview_turn`) and become one console line, one undo step, GAP (0.6 s, the screen's) after the control stops (`Session#gesture_line` run as the screen runs a pane's line).  Values changed elsewhere (console turns, ramps) come back on the controls (10 polls a second), except a param whose control moved in the last SETTLE (1.5 s: a live move lands on the next buffer).  Upper keys light while their param differs from the saved preset (`TrackSound.diff`, twice a second).  Slow actions (save, next preset, audition, gathering a page) run on a worker thread; what they say (a refusal's reason too) is `Mapper#message`, on the pane and the console.
- In columns view the ring follows its fader at once, and a fader follows its encoder once the encoder has been still FOLLOW (0.3 s), never within HANDS (2 s) of the fader's own last move.  Replaying his hand logs (below) made that rule: following every encoder step sent 147 and 419 motor targets in 20 and 49 s and dropped 264 of his own fader moves inside motor guards; with it, 9 and 24 targets and none dropped.
- `Model#set` sends nothing for a value the control already shows (re-gathering a page never moves a motor that is already there), and LEDs are sent only when their state changes.
- Saving: `TrackSound.save(track, bump: true)`; the first save of a shipped preset's name goes on the user shelf under that name (shadowing the shipped one), later ones bump (`_v2`).

### His hand logs, replayed (2026-12-13; private logs, translated in a scratch script, never in specs)

Two of his saved logs (his old test preset: 14-bit pairs, 14- and 7-bit NRPNs, 7-bit CCs, an inc/dec encoder, toggle buttons) were rewritten to the base preset's numbering and replayed through the profile, the model, and the DESIGN mapper on a virtual clock stepping 2 ms like the link's thread: five faders and an encoder together (5184 messages in 20 s) and every control kind including button mashing (4111 in 49 s).  Every move became a live preview (4920 and 4028); the gestures became 13 and 15 journal lines; the feedback wrote 7189 and 4435 messages with 690 and 851 coalesced.  What it changed: the fader-follow rule above, and unchanged values not sent (the mashed preset keys re-gathered the page 28 times, each moving every fader before).

### Cost beside a live console (2026-12-13, the fake surface on the JACK dummy, load 4-5)

- Idle: 1 object per pass of the link's thread (the C input's empty read Array; RtMidi's and JACK's `read` allocate one), about 500 a second; the Ruby side allocates nothing per idle pass (fast paths in `Model#tick`, `Mapper#tick`, `Feedback#flush`); a pass takes 7 µs median, 16 µs p99.
- Busy (16 controls at 50 updates a second each, far more than hands: 3200 MIDI messages a second): ~77 000 objects a second, ~24 per message (events, decoding); a pass 11 µs median, 0.75 ms p99, 3.3 ms at most for a burst, so the thread lets the render thread have the GVL every 16 messages.

## The first upload (defensive)

`BControl::Profile#upload` stops at the first line the unit refuses or does not answer and says, in the status: the message and line number, the line's text, the unit's error code and its meaning (`BControl::ERRORS`, the document's table), what the unit's working preset holds now (the lines it accepted: a mix of the base preset and what was there, naming the last accepted line), and how to get back (the unit's PRESET keys select a stored preset again; `surface.reload` tries again).  No answer at all says the working preset is as it was and what to check (a menu on the unit's display; the route; `api: :alsa` behind PipeWire's JACK).

## Ring styles

A ring style (`.mode`: 1dot, 12dot, bar, spread, pan, qual, cut, damp, and /off variants) is part of an encoder's definition in the preset.  With host pages one encoder shows different params, so a style matching the param would mean sending encoder sections again when a page changes ("dynamic preset modification"): not built; the maintainer wants to discuss it.  What exists:

- `Surface::RingStyle.kind(param)`: steps (choices, stepped ranges, switches), pan (a range around zero, or a pan/balance name), width (width, spread, stereo, detune), level (decibels, or level/gain/volume/mix/send names), cutoff (a frequency, or cutoff/freq/tone), resonance (resonance, reso, Q, quality), damping (damping, damp), generic (anything else).
- `BControl::Profile::RING_STYLES`: steps 1dot, pan pan, width spread, level bar, cutoff cut, resonance qual, damping damp, generic 12dot.
- The base preset's one static choice: 12dot on E1-7 (the finest steps, and honest for any param: no fill that reads as "more"), bar on E8 (the master column's phones level).

## Not tested on the unit, and open (2026-12-13)

The night's bring-up through the bridge got no message back from the unit (none of the read-only requests, BCL lines, or snapshot answered); sends left the container with the host's "ok".  Diagnosis plan and the measurements still owed (partial upload timing, ring styles side by side, LED velocity rule, motors) are in the maintainer's morning report.
