---
paths:
  - "bin/midi/**"
  - "lib/mb/sound/midi.rb"
  - "lib/mb/sound/midi/**"
  - "lib/mb/sound/surface.rb"
  - "lib/mb/sound/surface/**"
  - "lib/mb/sound/b_control.rb"
  - "lib/mb/sound/b_control/**"
  - "lib/mb/sound/*midi*_methods.rb"
  - "lib/mb/sound/sysex_methods.rb"
  - "lib/mb/sound/surface_methods.rb"
  - "ext/mb/sound/fast_midi/**"
---
# Hardware and MIDI

Design: midi.md, control_surface.md.  Physical devices can be damaged or lose his settings, so these hold in every brief that may reach them.

- Hardware reaches a container only through `bin/midi/midi_bridge.rb`, which he alone starts and stops.  Never the firmware interface; never around a refusal (SysEx is denied by default on his side of the bridge).
- No storing, recalling, selecting, or global changes on a device without his word.  Say so before a test that moves motors.
- Name surface controls by position and role (upper or lower row 1-8, page keys, user keys), never by device button numbers: in chat, prompts, panes, and docs.
- Specs and demos use synthetic MIDI and SysEx; no hardware banks or anything derived from them in commits.
