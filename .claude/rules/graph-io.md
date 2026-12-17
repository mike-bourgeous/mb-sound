---
paths:
  - "lib/mb/sound/graph_io.rb"
  - "lib/mb/sound/graph_io/**"
  - "lib/mb/sound/graph_node/recipe*"
  - "lib/mb/sound/graph_node/recipe/**"
  - "lib/mb/sound/ruby_value.rb"
  - "lib/mb/sound/take.rb"
  - "lib/mb/sound/take/**"
---
# Graph I/O, recipes, saved text

Design: graph_io.md.  Intent: saved files are readable Ruby that loads without eval; graphs describe themselves.

- Loaders never `eval`, `instance_eval`, `Marshal`, or `YAML`.  A DSL method that reads files or allocates by an argument goes in `Registry::FILE_METHODS` or `Loader#check_limits`; a new low-level file reader needs a `GraphIO::FileGuard` hook.
- Recipes read block locals through `FastRecipe.frame_binding`, never a TracePoint (YJIT would discard compiled code).
- New public DSL methods are recorded automatically; one taking a build block goes in `BUILD_BLOCKS`, unrecordable ones in `Surface::EXEMPT` or `Recipe::EXEMPT` with a reason.
- Values printed as Ruby (documents, takes, forms, help, UI code) go through `MB::Sound::RubyValue`.  A change to saved text bumps `GraphIO::FORMATS`, and waits for the maintainer (saved formats are his call).
- Saved files print the official method name, not the alias typed (`.for(2)` saves as `.until(2)`), unless the alias means something drastically different.
- Format names (ACID, `.acd`, tracker formats) stay at the edges: readers, importers, provenance; never in library concepts.
