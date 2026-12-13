# Control surfaces (`MB::Sound::Surface`, `BControl::Profile`, `surface`)

<!-- summary -->
A control surface is four layers: a device profile at the edge (`Surface::Profile`; `BControl::Profile` for the BCF2000: controls, its generated base preset, decoding, feedback, quirks), the device-independent surface model (`Surface::Model`: values, gestures, quiet periods, motor guard, LEDs), the mapping (focuses and pages; slice 2), and the session side as it is.
`Surface::Link` connects a profile to a device by port name (the MIDI bridge too); `MIDI::Feedback` sends NRPNs, pairs, CCs, and LED note-ons coalesced and rate-limited.
Console: `surface 'BCF2000'`, `ui.show :surface`.
<!-- /summary -->

## Quick reference

- `surface 'BCF2000'` (`api: :bridge` for a unit bridged in) connects and sets the unit up: global setup read (dead time, interval; never written), base preset uploaded into the working preset (never a slot), values read; `surface` status, `surface.reload`, `surface.off`, `surface.model` (`set`, `led`, `on_event`, `snapshot`).
- `BControl::Profile.new.base_preset` (`.to_bcl`), `#differences(preset)`, `#upload(link)`, `#read_global`, `#read_preset`; `BControl::Preset.blank`, `#learn_output=`, NOTE buttons (`#note=`).
- `Surface::Link.new(profile, 'name', api:)`; `Surface::Model` (`HOLD_TIMES`, quiet, guard, motors, `expect_snapshot`, `resync`); `Surface::RingStyle.kind(param)`.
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

## Ring styles

A ring style (`.mode`: 1dot, 12dot, bar, spread, pan, qual, cut, damp, and /off variants) is part of an encoder's definition in the preset.  With host pages one encoder shows different params, so a style matching the param would mean sending encoder sections again when a page changes ("dynamic preset modification"): not built; the maintainer wants to discuss it.  What exists:

- `Surface::RingStyle.kind(param)`: steps (choices, stepped ranges, switches), pan (a range around zero, or a pan/balance name), width (width, spread, stereo, detune), level (decibels, or level/gain/volume/mix/send names), cutoff (a frequency, or cutoff/freq/tone), resonance (resonance, reso, Q, quality), damping (damping, damp), generic (anything else).
- `BControl::Profile::RING_STYLES`: steps 1dot, pan pan, width spread, level bar, cutoff cut, resonance qual, damping damp, generic 12dot.
- The base preset's one static choice: 12dot on E1-7 (the finest steps, and honest for any param: no fill that reads as "more"), bar on E8 (the master column's phones level).

## Not tested on the unit, and open (2026-12-13)

The night's bring-up through the bridge got no message back from the unit (none of the read-only requests, BCL lines, or snapshot answered); sends left the container with the host's "ok".  Diagnosis plan and the measurements still owed (partial upload timing, ring styles side by side, LED velocity rule, motors) are in the maintainer's morning report.
