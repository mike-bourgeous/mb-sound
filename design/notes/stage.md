# Stage: pictures in the terminal

<!-- summary -->
`big :title, 'Hello'` and `big_scope :wave` put large letters and a thick scope on a Session's stage (`MB::Sound::Stage`; `ui :stage`, `ui.show :typed`, `ui.show :big_scope`).  A picture is light on square dots, 2x4 a cell; only the last step, the `light_cells` kernel, knows about characters.  An element's place and how much of each effect it has are Session knobs under its name (`title/x`, `title/fuzz`), read once a picture with their cables, so turn, wire, undo, and saved sets work as for sound.  Effects (`fx :title, ->(pic) { pic.fuzz(0.1).tear }`) draw from a seed and the song's time.  With no render thread the painter moves the knobs (`Session#run_silent`).  `slides :talk` shows slides of console lines on the whole terminal (`Stage::Show`).
<!-- /summary -->

## Quick reference

- Commands: `big name, text, color:, x:, y:, size:, light:, chase:` (`:typed` for the console line run last), `big_scope name, ...`, `:off` for either, `fx name, ->(pic) { ... }`.  Set documents hold them from format 47.
- `Stage::Board.of(session)`: `#elements` (a frozen Hash the painter reads without a lock), `#tick` (the knobs' time while nothing plays; returns a `Moment`), `#value(element, word)`.
- `Stage::Painter#paint(columns, rows, moment, channels)` returns the `Picture`; `Picture#draw(grid, x:, y:)` puts it in a rectangle, as `Plot::Graph#draw` does.  Scopes read `UI::Snapshot#long_scope` (4096 samples while a pane needs `:long_scope`).
- Kernels (`ext/mb/sound/fast_ui/light.c`, mirrors in `stage/light.rb`): `light_cells`, `light_stamp` (a letter at a fractional place), `light_trace` (a thick line), `light_fuzz`, `light_crumble`, `light_over` (the brighter of two).
- `slides name do slide(:a, keep: false) { ... } end` (`Stage::Deck`), `slides name, from:` (`Stage::Show`; its KEYS); in a slide `type { ... }` shows and then runs its lines, `ui :tiles` ends the show there.  `slides :sample` is `stage/sample_deck.rb`.
- A new effect: a method on `Effects::Chain` that adds a `Step`, a function of the same name in `Effects`, its name in `NAMES`.

## Intent

The maintainer, 2026-12-23: "using mb-sound to render the "slides" ... using the TUI, animating things from nodes"; 2026-12-24: "random braille fuzz swell and glow around a title in time with a beat, or other glitch artifacts controlled by knobs or audio".  What must stay true: it reads from the back row; it moves by the same words as sound; it is the same at any terminal size; and drawing never makes the music wait.  The words (`big`, `scope`) are proposals until he picks them (ST1-ST5).

## Current design

**Elements are not containers.**  An element is a frozen record (`Stage::Element`: name, kind, text, color, effects) in the Session's side data, and its knobs are ordinary Session knobs whose names start with its own.  That is all it takes for `turn`, `wire`, `undo`, `learn`, and saving to work, and it can move into a container later without a change to what is typed.  Its name is claimed as a `:picture`, so no track can share it.

**Places are percents of the picture** (x of the width, y of the height, up is more), sizes a factor of what fits: a slide made at home is the same on any screen.

**Every effect has one amount from 0 to 1**, 0 leaving the picture untouched, named after the effect.  What is typed in the block is where the knob starts; the other options are fixed.  Tear moves at most five times a second and bands are a few rows tall (at most three flashes a second).

**Time.**  A `Moment` has the Session's seconds (they never go back: chases and echoes look back along them) and the beat (the song's place while it plays: seeds draw from it).  While a render thread runs it moves the knobs; without one, `Session#run_silent` does what a span does for changes and knobs, on the painter's thread, by the painter's clock, opening no output.  It does nothing with players waiting for a lost output, whose graphs would fall out of step, so a title stands still there.

**A deck is not a panel of the tiles.**  A show takes the terminal by itself: one loop reads keys and paints, each slide's lines run on a thread of their own, so forward and back work while a slide builds, after it raised, or when it never ends.  A line that comes too late (its slide was left) changes no picture, and what it starts is stopped.  A slide says all it shows, as a scene does: the pictures of the one before go, and what that one played stops at the next bar unless this one plays it or says `keep: true`.  What lines print goes to a log that prints after the show.  Slides leave no undo steps, and the pictures that were on the stage come back.

**Cost** at 200x56 cells (Mac container, load 10): cells 0.5 ms for a title and 1.4 ms with fuzz, fuzz 5 ms, a whole frame with fuzz 8.4 ms, others 3 to 7 ms, against 33 ms at 30 a second.  Pictures of 8000 dots or more are worked on without Ruby's lock: a thread sleeping 2 ms at a time woke 0.23 ms late (median) while the painter drew flat out and 0.22 ms without it.  Fuzz and echo send 50 to 67 KB a frame in truecolor.

**Letters** are the plotter's 8x16 font (DejaVu Sans Mono, Bitstream Vera license) drawn at any size, each kept once made.  It has ASCII and three more characters; others show as a question mark.

## Open and deferred

- A scope of one track or bus (now: the master mix).
- Cables that listen to a track or bus (`bus(:bass)...`): they give silence outside a player's render.
- Knob values reach the picture when rendered, a queue ahead of the speakers (about 20 to 40 ms); scopes are held back to what is heard.
- Letters beyond ASCII.
- For decks: notes in a second window, a check that plays every slide, a plain copy, a take that replays a show (a `slides` line in a take shows nothing), and going back to a `keep: true` slide with the sound it had.
