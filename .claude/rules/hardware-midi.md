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

Design: midi.md, control_surface.md.  Physical devices can be damaged or lose a player's settings, so code and agents that may reach one treat it as someone else's instrument.

- Never a device's firmware interface, under any flag or request.  SysEx is default-deny: only messages explicitly allowed are sent, and a refusal is reported, never worked around.
- No storing, recalling, selecting, or global changes on a device without the player's word for that action.  Say so before anything that moves motors.
- Name surface controls by position and role (upper or lower row 1-8, page keys, user keys), never by device button numbers: in chat, prompts, panes, and docs.
- Specs and demos use synthetic MIDI and SysEx; no hardware banks or anything derived from them in commits.
