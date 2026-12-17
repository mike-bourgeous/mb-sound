# Importers: finding foreign files (`MB::Sound::MediaIndex`)

<!-- summary -->
`MB::Sound::MediaIndex.for(root)` (`lib/mb/sound/media_index.rb`) is the one way importers find the local copy of a file a foreign project names by another machine's path (Windows `D:\...` or POSIX): it walks a media root once, indexes files by name (lower case, NFC), and `#resolve(path)` returns a `Match` (path, `:found`/`:ambiguous`/`:missing`, matching trailing folders, candidates best first, ties), choosing among same-named files by the most matching trailing folders.
`.for` caches an index per root and options while its folders' mtimes hold.  SFZ samples named in another letter case are found through it (every folder must match), and the .acd converter (research branches) runs both its media lookups on it.
<!-- /summary -->

## Quick reference

- `idx = MB::Sound::MediaIndex.for(root, hidden: false, extensions: nil)`; `idx.resolve('D:\\Loops\\Drums\\Kick.wav', warn: true)` (a `Match`: `path`, `status`, `folders`, `candidates`, `tied`, `message`), `idx[path]`/`idx.find(path)`, `idx.files(name)`, `idx.ambiguous`, `idx.fresh?`, `MediaIndex.clear_cache`.
- SFZ: `Sampler::SFZ.local_sample(base, file)` (`CASE_FOLDERS_UP`), used by `MB::Sound.sfz` for a sample path that doesn't exist.
- Specs: `spec/lib/mb/sound/media_index_spec.rb`, the SFZ letter-case example in `spec/lib/mb/sound/sampler_spec.rb`.

## Intent

Importers (trackers, MIDI files, SoundFonts, SFZ, ACID .acd projects) translate foreign data into mb-sound objects (tracks, clips, scenes, regions, Samples, instruments, patches) and render through the library; a missing piece becomes a library change, and a hand-rolled engine beside the library is at most a test oracle, named as one.  Format names stay at the edges, in his words: "I'd like "ACID" as a concept to stay at the edges of the app, and more generalized concepts to propagate into the library."  Finding the local copy of a file a foreign project names is one library mechanism, `MediaIndex`, never a lookup of each importer's own.

## Current design

### Format names at the edges

Readers, importers, interpreters, exporters, fact keys, and provenance values speak a format's names (ACID, `strc`, `smpl`, .acd); the library's API, DSL, options, help, and vocabulary speak in general concepts (loop, one-shot, beats, root, stretch markers, slice points), so a feature imported from one format composes with everything else and the library doesn't become a mirror of one product.  The guard and the full word lists are in metadata.md (`format_words_spec.rb`).

### Why one index

Before `MediaIndex`, nothing in the library resolved foreign paths, and the .acd converter (research branch `research-acd-model`, `research/acd-format/acd/map/media.rb`) had its own lookup: name-only lookup picked the wrong one of two same-named files (a pack loop and a processed copy of it in one project), which is why resolution goes on to the most matching trailing folders and reports ties.  Neighbors with other jobs stay separate:
- `GraphIO::FileGuard` confines a graph document's file names to its directory (it never searches); `Playable#string` suggests names in a missing file's folder (`GraphIO.suggest`); `Library` walks its shelves for documents; `LoopInfo` globs a loop folder.
- Tracker modules (MOD, 669, S3M, XM, IT) and SoundFonts embed their samples, and MIDI files are read from the path given, so none of them meets another machine's paths.
- Consumers: SFZ files (they name samples relative to themselves, and those made on case-insensitive disks often differ from the disk's letter case) and `Sampler::FontPath` (a SoundFont search path, each folder indexed; sampler.md).

### Resolution rules

- Names compare in `MediaIndex.key` form: Unicode NFC (macOS may hand out NFD names), lower case, invalid bytes scrubbed.  A saved path splits on both separators; empty and `.` parts are dropped, so `C:`, `\\?\` prefixes, and relative paths need no special cases.
- One file of the name: `:found`.  Several: `:ambiguous`, the best by trailing parts matching from the name up over the full local path (so the media root's own folder names count, as in the converter); ties go to the first in full-path string order (the converter's `index` order).  `folders` is the matched count minus the name; `tied` counts candidates at the best score.  `warn: true` prints `Match#message` once per saved path and choice per index.
- Dot files and folders are left out unless `hidden: true` (the converter's audio lookup left them out, its .mid lookup kept them).  `extensions:` limits file types.  Links to files are listed; linked folders are not followed (like `Dir.glob`'s `**`; no loops).
- Cache: `.for` keys on the expanded root, `hidden`, and `extensions`; an index records every folder's mtime and is reused while all are unchanged (`#fresh?`: adding, removing, or renaming a file changes its folder's mtime; contents don't matter to a name index), at most `CACHE_SIZE` (8) roots, least recently used out.

### SFZ letter case

`SFZ.local_sample` runs only when a sample path doesn't exist: it indexes the folder holding both the SFZ file and the sample (climbing at most `CASE_FOLDERS_UP` = 2 folders above the SFZ's for `../` paths) and takes the match only when every folder below that root matched, so a same-named file in another folder is never substituted (the read then fails as it would have).  In a graph document the found name is registered as a document name, so FileGuard checks it like any other.

### The .acd converter

The converter (research branches, `research/acd-format/acd/map/media.rb`) runs its two media lookups on the library's index: audio takes and sfz files with `MediaIndex.for(media)` (dot paths out), external .mid takes with `MediaIndex.for(media, hidden: true)`, feeding `Match#message` to its warnings when a match is ambiguous.  Its golden specs cover the output.

## Measurements

Linux runner, warm disk cache, /usr (37,655 files in 5,089 folders): walk 0.28 s (a `Dir.glob` + `File.file?` pass, the converter's, 0.20 s; the walk also stats folders for the cache), `#fresh?` 14 ms, 1000 resolves 12 ms.  Cold disk cache: 1.1 s.  Reproduce with `MB::Sound::MediaIndex.for('/usr')` under `Benchmark.realtime` after `MediaIndex.clear_cache`.

## Open and deferred

- Nothing open in the index itself.  A new importer that meets another machine's paths uses `MediaIndex.for(root)#resolve`; a rule it needs (another tie order, content matching) becomes an option here, not a lookup of its own.
