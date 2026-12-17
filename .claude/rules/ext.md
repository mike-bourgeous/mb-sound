---
paths:
  - "ext/**"
  - "gems/*/ext/**"
  - "spec/valgrind/**"
  - "lib/mb/sound/kernels*"
  - "lib/mb/sound/kernels/**"
---
# C extensions and kernels

Design: c_extensions.md, kernels.md.  Memcheck procedure: `design/notes/testing.md`.

- New code goes in purpose-specific extensions, not `fast_sound`.  Shared helpers are `static inline` in `ext/mb/sound/include/mb_ext_helpers.h`, shared kernels in `ext/mb/sound/include/mb_*.h`.  When changing a helper there, search the other active branches for callers.
- Every kernel has a Ruby reference registered beside it in `MB::Sound::Kernels`; lib/ calls C only from `*_c` methods or through `Kernels`.  Existing exact mirrors stay exact; a new kernel may compare within a stated tolerance.
- Kernel runs (stretches computed without per-sample parameter reads) apply while a parameter holds its value, whether a number in the patch or a held knob (envelopes.md).
- `depend` files list each extension's headers (`rake depend:check`); after changing one, remove `tmp/<platform>/<extension>` (`rm -rf tmp/<platform>/<extension>` in your worktree), never `rake clobber`.
- The maintainer's native builds use clang with `-Werror`, which containers can't reproduce: check every `static` function in a `.c` file is still called, prefer macOS-safe POSIX APIs, and keep Linux-only code under `#ifndef __APPLE__`.  A merge that touches ext/ tells him a native compile is needed.
- A branch touching ext/ or code calling extensions runs `rake -f Rakefile memcheck:changed` (`MEMCHECK_DRY=1` first).  Adding a source, header, extension, module, or include, or changing a `depend` file, also runs `rake -f Rakefile memcheck:map` and commits the map.
- After merging or rebasing onto ext/ changes, `clean compile` before trusting specs: a stale `.so` hides a C build break.
- Never `jack_port_unregister` on an active JACK client.  `Numo::Pocketfft` reads a view from its parent's start: `.dup` views before calling it directly.
