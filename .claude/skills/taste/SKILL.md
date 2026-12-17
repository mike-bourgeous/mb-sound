---
name: taste
description: The maintainer's conventions for public API and the DSL - naming, syntax, value types, where a feature attaches, how core classes are extended. Use when adding or renaming a public method, DSL word, console command, option, preset, or anything saved or printed as Ruby, and when reviewing such a change.
---

# Shaping public API

He types this DSL by hand and wants to know all of it, so every public word is a cost he pays.  These conventions are his defaults, each with its reason.  A builder follows them; a design or research round may argue against one, with the case where it fails and the alternative.

## Syntax

- **Real Ruby over parsed strings:** block builders, operators, and literals (Ranges, Symbols, Rationals) as values; objects print themselves back as runnable Ruby.  Text formats are for saving and loading, never a mini-language people type.  Why: showing what Ruby DSLs can do is part of the project's point, and a string language hides errors until run time.
- **Operators are signal arithmetic;** meaning changes only through type tags (Pitch, Interval, Decibels).  Why: `a * b` must mean one thing everywhere, or chains stop being readable.
- **Look for poetic ways to attach things** (an effect hung on a sound reads like a sentence), then check that the result still composes.

## Names

- **Short live names with long aliases.**  Saved and printed Ruby uses the official name, not the alias typed (`.for(2)` saves as `.until(2)`), unless the alias means something drastically different.  Why: live typing wants short words, saved files want one canonical form.
- **Plain numbers and musical time** over new globals or units.  Console commands stay short and clear of Pry's commands and existing `MB::Sound` methods.
- **Generalize without polluting the namespace;** keep related APIs consistent (same option name for the same idea on every node).  Coherence over count: an option on an existing word when the idea really is the same; a new concept when it makes the whole simpler than another option would.  These conventions describe today's style; a proposal may argue for a different one.
- **Format names stay at the edges** (readers, importers, provenance).  Library concepts get general names, because the library outlives any one format.
- **His failed guesses are data:** support the few obvious ones; give the rest a did-you-mean that names the working form.

## Types and structure

- **In what people type: built-in types and their own methods** (`Hash#merge`, Array, Range) over wrapper classes and registries.  Why: he already knows them, and they print as Ruby.  Inside the library, use whatever structure the problem needs.
- **Shared value types over new ones:** Lengths and Decibels for values, `Curve` for shapes, `MB::Sound.seed` for randomness, `Numo::NArray` for sound data, readable Ruby for anything saved.  When one doesn't fit, say so rather than adding a near-copy.
- **Dedicated, reusable GraphNodes over arithmetic composed inside DSL methods.**  Why: a node can describe itself, be planned, be swept by the graph sweep, and be reused; a formula buried in a method can't.
- **Explicit named states with a declared transition table** where behavior depends on what came before; plain code where it is linear.  Why: named states can be printed, tested, and reviewed.
- **Extend core classes by `prepend` or `include`** (refinements where a change should stay local), never by reopening them.  Why: reopened classes collide silently and can't be found.

## Growing it

- **MVPs first, on a base that can grow:** an MVP tests where its data lives and who owns it, not only the feature.
- **Replace, don't keep both:** a superseded command or API is removed and its callers migrated in the same branch; saved documents keep loading.
- **Names, saved formats, and removed APIs wait for him.**  Propose them as numbered questions with options; prototype behind an option if it helps him choose.
