---
paths:
  - "lib/mb/sound/ui.rb"
  - "lib/mb/sound/ui/**"
  - "lib/mb/sound/help.rb"
  - "lib/mb/sound/help/**"
  - "lib/mb/sound/*_methods.rb"
  - "gems/mb-term/**"
  - "bin/sound.rb"
---
# Console, help, and terminal UI

Design: method_modules.md, help.md, terminal_ui.md, sound_design_ui.md.  New or renamed commands, DSL words, and options: the `taste` skill first.

- A new console command needs a help topic entry (`help/content/topics.rb`) or a `Help::Coverage` exemption with a reason; plumbing that isn't a command goes in `MB::Sound::Internal`.  Check new names against `MB::Sound` methods and Pry commands (`reset` and `watch` are taken).
- Help pages are built with `Help::Doc` and shown through `Help.show`; errors print through `ErrorFormat`, per-call-site warnings through `Internal.warn_once_per_site`.
- His failed guesses at the API are data: support the few obvious ones, give the rest a did-you-mean naming the working form.  Printed and saved Ruby keeps one canonical form.
- The UI painter never polls `Session#players`/`#clock`/`#strip_info` (the render lock); panes draw into grids and never write their own bytes.
- Never take keys a user's readline setup binds: vim-style window keys (Ctrl-W), PageUp/PageDown history search, emacs line editing (Ctrl-K, Ctrl-W).
- A user-facing change fits a guide chapter or help topic, with an example that runs as written (`docs/guide/`; examples run as specs).
