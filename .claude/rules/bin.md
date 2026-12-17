---
paths:
  - "bin/**"
  - "lib/mb/sound/script_runner*"
  - "lib/mb/sound/script_runner/**"
  - "lib/mb/sound/scripting_methods.rb"
---
# Scripts

Design: scripts.md.

- Every bin/ script but `bin/sound.rb` uses a `ScriptingMethods` helper (parameters as options only, graph code inside the block) and the shebang `#!/usr/bin/env -S RUBY_THREAD_TIMESLICE=10 MB_SOUND_YJIT=1 ruby` (`spec/bin/shebang_spec.rb`); never `RUBY_YJIT_ENABLE=1` or `--yjit`.
- A program given a file instead of a live device exits at the file's end, unless an interactive part stays relevant.
- New scripts join the smoke tables (`spec/bin/script_smoke_spec.rb`); changes to bin/, the script runner, or nodes that touch input buffers run `bundle exec rspec --tag smoke`.
- Demo scripts keep good try-it snippets in their header comments.  Demo voices live in bin/ until a library project takes them in.
- Running the console or a script that saves notes, fits, takes, or Bench sets from a worktree: put `MB_SOUND_CHECKOUT_TMP=<your scratch>` in the same command (shell variables don't carry between tool calls), or the files land in the main checkout's `tmp/`.
