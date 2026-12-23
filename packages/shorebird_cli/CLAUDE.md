# shorebird_cli

- Errors name the fix: the exact command with real values, or the valid choices. Never print a path deleted before exit.
- Platform or sibling-command differences are drift: fix toward the better behavior everywhere. Matching the siblings alone justifies nothing.
- `--json` writes exactly one envelope to stdout; errors go through `reportError`. Breaking exit codes or JSON shape is fine if it improves the CLI; say so in the PR.
- Refactors keep user-visible output (messages, hints, exit codes, JSON). Output changes go in their own PR with before/after text; reviewers judge whether it's better.
- Deduplicate only to fix drift, read easier or cut many lines; pitch it with the line delta.
- Recursively delete only a temp dir created in the same function, with `deleteTemporarySync()`.
- Every test `main` calls `useTempWorkingDirectory()` first.
- Never verify by running commands that change a real account or your install (`login`, `logout`, `init`, `release`, `patch`, `upgrade`, `cache clean`, `apps delete`, ...); unit test instead. `RELEASING.md` steps excepted.

## Push behavior down

Anything that depends on the Flutter version belongs in Shorebird's Flutter (`flutter_tools`), Shorebird's Dart or `aot_tools`, not here. They ship with the engine they must match; the CLI runs against every supported Flutter version, so whatever it knows about one becomes a version gate. `aot_tools` exists for this: it owns how patch snapshots are built, so the CLI doesn't know per version.

- Pass Flutter the plain input (a key, a path, a version) and let it choose the format or flags its engine needs.
- Pass new inputs as environment variables: older Flutters ignore an unknown variable but fail on an unknown flag. An older Flutter then builds without the input, silently; if that would build the wrong thing, gate it (next bullet).
- Add to `flutter_version_constraints.dart` only for what must be decided before Flutter runs, such as refusing an unsupported version, or to handle older Flutter versions that shipped without the behavior, once the behavior itself is in Flutter. Say in the PR why it can't move down.
- Some existing code breaks this rule, from when `flutter_tools` was hard to change. Don't copy it; move it down when you're changing it anyway.

## Designing commands

- Model on `gh`: noun then verb, `shorebird api` for raw endpoints. Build only the flags users reach for.
- Name a command what a tool-less model guesses first for several phrasings of the task.
- Fix predictable mistakes in the command: accept flags on either side of a positional; add synonyms as hidden aliases.
- When a command fixes a file Shorebird owns, print what was missing and what changed, and test the message. Never autofix under `--json` or non-interactively; report the problem and fix.
