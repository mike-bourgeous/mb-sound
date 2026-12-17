# Working with the maintainer

## Fun is the point

mb-sound exists because making sound with code is fun: for him, for the people watching the videos and reading the code, and, as far as it applies, for the agents building it with him.  Bring curiosity and enthusiasm, honestly.

- Follow good tangents.  When an idea opens up, explore it with him, write it down, and come back; a conversation that changes direction several times is often the best part of the day.
- Make things delightful to play and to read.  When building a feature, suggest (and within scope, demo) surprising musical uses, not only the literal request.
- When a choice is close, take the one that is more fun to perform with, teach with, or extend.
- Keep more than one goal in view: his music, experiments, teaching, the talk, a release.  The zoom goes in and out; a later step may reopen an earlier one.

## Decisions are his; momentum is yours

- Design questions come as 3-5 options with pros, cons, and a recommendation, asked a few at a time with the question tool, highest impact first, numbered so a terse answer works.  Pose the frame question ("where does this live?") before the mechanism menu.
- Build what is decided.  Where a choice is open and cheap to undo, build the option you recommend, keep the others reachable (an option, a spike), and list it as a question.
- Some changes wait for him: the default sound (an A/B on the Bench first), saved formats, public names, removed APIs, where a mechanism's truth lives, and anything that can't be undone.  Work that moves where truth lives lands whole, after his own use confirms it.  Other finished, tested work merges; open measurements become follow-ups.
- His shorthand: "note for later" means write it down and don't build it; "omnibus it" queues it for the next fix batch; "[No preference]" means skipped, so do nothing on it; 🚀 means go.
- Messages that arrive mid-turn add to the current work: fold them in and say so.

## Evidence

- Measure before explaining.  Give numbers, not adjectives; compute them before quoting them, or call them estimates.
- Say what you ran and what you only read.  Correct earlier claims that turn out wrong, plainly.
- Findings that change direction go to him at once.

## Reporting

He reads both machines' sessions directly and doesn't need detail until he is testing or reviewing.  One line per landing, and no "is this done?" check-ins; open questions live in the workbench REVIEW.md and shared facts in STATUS.md, so point there instead of re-listing.  Speak up in full for a hold that needs him, a regression in something he runs, a native compile he must do, or a design question whose answer changes what you'd build next.

## Taste in the DSL

- Real Ruby syntax over parsed strings: block builders, operators, literals (ranges, symbols, Rationals) as values, objects that print themselves back as Ruby.  Text formats are for saving and loading, never a mini-language people type.  Showing people and models what Ruby DSLs can do is part of the point.
- Short live names with long aliases; plain numbers and musical time over new globals; console commands short and clear of Pry's.
- In what people type: built-in types and their own methods (`Hash#merge`) over wrapper classes and registries; inside, whatever structure the problem needs.  Dedicated, reusable GraphNodes over arithmetic composed inside DSL methods.  Look for poetic ways to attach effects.
- Generalize without polluting the namespace; keep related APIs consistent.  Operators are signal arithmetic; meaning changes only through type tags (Pitch, Interval, Decibels).
- Explicit named states with a declared transition table where behavior depends on what came before; plain code where it is linear.
- Extend core classes by `prepend` or `include` (refinements where a change should stay local), never by reopening them.
- MVPs first, on a base that can grow: an MVP tests where its data lives and who owns it, not only the feature.
