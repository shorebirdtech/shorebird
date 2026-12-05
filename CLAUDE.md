<!-- cspell:words sandboxed ADRALN -->

# CLAUDE.md

When you work around something (a silent command, a surprising default, an unhelpful error, an unrelated failing test, a toolchain mismatch with CI, a command or flag you guessed that didn't exist), fix the tool: open a small PR unprompted and link it in your report; for a bigger fix, describe it and ask first.

## Commands

```bash
scripts/bootstrap.sh      # once, resolves the workspace
tool/agent-verify.sh      # format, analyze, test every package as CI does; --force skips the cache
npx cspell <changed files>
```

`agent-verify.sh` caches passes per package. A test reading a file outside its package must list it under `verify_cache: inputs:` in its pubspec. It also runs `shorebird_ci verify` at the version `shorebird_ci.yaml` pins, which fails when a workflow's path filter misses such a file. It skips coverage, the version check and `redis_client`'s tests.

It runs a Dart of the version CI runs (current stable, which `setup-dart` installs): what `dart format` does depends on the Dart version, the package's language version and `analysis_options.yaml`, not on where Dart is installed, so a Flutter checkout's Dart of that version counts. With no Dart of that version on PATH, that SDK is fetched from the Dart archive into `~/.cache/shorebird-dart-sdks`, once per version for every worktree. `agent-verify.sh` exits `3` and `bootstrap.sh` exits `1` when neither a Dart on PATH nor the fetch gives that version, listing what they found; `agent-verify.sh` also exits `3` when the workspace can't be resolved or the pinned `shorebird_ci` can't be activated or run. Run the scripts rather than a bare `dart`. `DART_BIN` names one explicitly and skips the check.

## Conventions

- Two files are named `shorebird.yaml`: the checked-in one, and the one generated into `flutter_assets` with extra keys such as `patch_public_key`. In code touching the bundled one, and in comments, PRs and issues, say "checked-in shorebird.yaml" or "generated (bundled) shorebird.yaml". Customer messages say `shorebird.yaml`.
- Name anything customers read (env vars, flags, errors, doc headings) after what they see, such as the host: `SHOREBIRD_DOWNLOAD_URL` for `download.shorebird.dev`.
- CSpell: inline `// cspell:words` for 1-2 files, else the global config. Invalid-input fixtures use a real word wrong in context, such as `web` for an unsupported platform.
- Keep PRs reviewable. A small PR can carry a little cleanup next to its change; once a PR gets large, split it along its seams: a refactor with no behavior change, general improvements (fixes, cleanups, tests of existing code, simplifications), and each separate behavior change. Improvements land first: we always want them, and may not want the feature. A change keeps its own tests and fixture updates in its PR; a feature that needs an improvement builds on that PR's branch.
- Prefer new commits over amending.
- Dart style: `style_guides/dart.md`.
- This repo is public: issues, PRs and comments describe internal docs and private-repo changes in words instead of linking them.
- CI has no PR-title checks, on purpose; don't add one.
- Before documenting a CLI change, check that a release tag carries it, not just that it merged before the release date: `git merge-base --is-ancestor <merge sha> v<version>`.

## Testing

- A command that runs under `runWithStdoutOnStderr` (`reservesStdout`, such as `auth token` or `flutter path`) gets a fresh, real `ShorebirdLogger`, so `verify(() => logger.err(...))` on the mock never matches. Assert the error through the `--json` envelope (`captureJson`), and stub `logger.level` and `shorebirdEnv.logsDirectory` (`logger.detail` writes the run log).
- `ArgResults.name` is the name as typed, an alias if one was used. The runner prints the alias notice for every command; commands don't print their own.
- Test the `bin/` bootstrap (prebuilt CLI install and its fallbacks in `shared.sh` and `shorebird.ps1`) at the script level (`tool/prebuilt_cli_test.sh`, `tool/prebuilt_cli.Tests.ps1`), not with an e2e leg.

## E2E scripts (`scripts/`, `.github/workflows/e2e.yaml`)

- Write e2e tests as Dart scripts, not shell. A script that listens to `ProcessSignal` must cancel its subscriptions or the process never exits. On Windows, Dart can't watch SIGTERM, and `Process.start` needs `runInShell` to find `shorebird.bat` or `flutter.bat`.
- Add an Android or iOS leg only for code that behaves differently on that platform. Shared updater logic (a patch over a patch, rollback, the patch size check) runs on Linux only.
- To run one `e2e.yaml` job from a branch, push a throwaway branch with `e2e.yaml` trimmed to `check_cli_ref` plus that job, then dispatch it with `cli_ref` set to that branch.
- `main.yaml`'s Android Build E2E job signs in to the dev API through a trust rule for `.github/workflows/main.yaml` on `refs/pull/*`. Renaming `main.yaml` needs a new rule.
- macOS updater logs go only to `os_log`; `OS_ACTIVITY_DT_MODE=1` mirrors them to stderr. A sandboxed macOS app keeps its updater state under `~/Library/Containers/<bundle id>`.
- Don't use the API 29 x86_64 `default` Android emulator image: it corrupts the jemalloc heap of any Flutter release app (stock Flutter included) in 3-6% of launches. API 30 `default` and API 34 `google_apis` don't.

Known flakes; rerun the job:

- `dart test --coverage` fails with `getSourceReport: (112) Service has disappeared` (about 1 in 200 runs): DDS lost its connection to the VM.
- An e2e `shorebird release ios` on a macOS arm64 runner crashes in `flutter precache` with `BUS_ADRALN` (the fork's host Dart).

## Landing a PR

All must hold at the head commit:

- A separate agent reviewed the full diff adversarially and posted findings as a PR comment; blockers fixed or answered before asking for an LGTM.
- A maintainer LGTM'd: a `lgtm` comment, an approving review, or opening it themselves. A PR an agent opened, even under a maintainer's account, needs an explicit LGTM. Agents never post `lgtm` or approve. Small fixes, rebases and merges from `main` keep it; a new scope or approach needs a new one.
- `gh pr checks <N> --required` all pass, nothing pending; threads resolved. Recheck right before merging.

```sh
gh pr merge <N> --admin --squash --match-head-commit <full sha>
```
