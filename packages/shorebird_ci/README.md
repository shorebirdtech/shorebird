# shorebird_ci

CI tooling for Dart and Flutter monorepos. Discovers packages, builds
the dep graph, and generates a GitHub Actions workflow that runs the
right CI on the right packages. `verify` keeps the workflow honest as
the repo evolves.

## Installation

```sh
dart pub global activate shorebird_ci
```

Generated workflows pin the shorebird_ci version that generated them,
so a new release doesn't change your CI until you rerun `generate`.
`verify` fails if the version you are running is not the one the
workflow pins, so a local pass means a CI pass rather than a different
tool's opinion.

## Quick Start

```sh
shorebird_ci generate --dry-run            # review what it would write
shorebird_ci generate --required           # write + add a single aggregator check
```

Commit the result, push, and in branch protection require the single
check named `required`. That one check passes when every per-package
job either succeeds or was skipped (because nothing in its paths
changed) and fails on any real failure. No need to update branch
protection when packages come or go.

## Commands

You run these locally:

| Command | Purpose |
|---|---|
| `generate` | Write `.github/workflows/shorebird_ci.yaml` (plus reusable workflows in `--style static`) |
| `verify` | Check that every package has CI coverage, that any `required` aggregator stays in sync with the rest of the workflow, and that the running shorebird_ci is the one the workflow pins |
| `update_actions` | Pin `uses:` refs in workflow files to each action's latest release by commit SHA (`owner/repo@<sha> # v1.2.3`). `generate` already calls this after writing; run it standalone to pin hand-maintained workflows |
| `check_coverage` | Fail when line coverage in lcov tracefiles (default `coverage/lcov.info`) is below `--min` (default 100). `--exclude "**/*.g.dart"` leaves out generated sources; several tracefiles, as from test shards, are merged |

CI runs these inside the generated workflow. You don't usually invoke
them by hand:

| Command | Purpose |
|---|---|
| `affected_packages` | Emit a JSON matrix of packages touched by the PR, including transitive dependents via the Dart dep graph |
| `flutter_version` | Resolve an exact Flutter version from a pubspec's `environment.flutter` constraint, which `subosito/flutter-action` requires |

## How the generated workflow works

Two stages. A `setup` job checks out the repo with full history (needed
for the diff; see [What each event tests](#what-each-event-tests)), installs Dart, `pub global
activate`s `shorebird_ci`, runs `verify` as a sanity check, then runs
`affected_packages` to compute which packages the PR touches. A matrix
job fans out over only those packages, running per entry: checkout,
SDK setup, `pub get` (plus any nested subpackages), format, analyze,
bloc lint (if `bloc_lint` is a dependency), tests (with coverage if
Codecov is configured), integration tests (if Flutter with an
`integration_test/` directory; see `integration_tests` under
[Configuration](#configuration)), Codecov upload.

A `cspell` job is added if a cspell config file is present at the repo
root.

A `zizmor` job lints every workflow in `.github/workflows/`, the
generated ones and your own, with [zizmor](https://docs.zizmor.sh/),
which finds GitHub Actions security mistakes such as template
injection and credentials left on disk. It downloads the zizmor
release this version of `shorebird_ci` pins from zizmor's GitHub
releases and checks its SHA-256 before running it, rather than using a
third-party action. It runs offline, with a read-only token that
checkout doesn't keep and no secrets. To accept a finding, ignore it
in `.github/zizmor.yml` or with a `# zizmor: ignore[<audit>]` comment
([zizmor's docs](https://docs.zizmor.sh/usage/#ignoring-results)).
`generate` runs the same zizmor once after writing and prints what it
finds, so the job's first run isn't a surprise.

Auto-detected: Dart vs. Flutter, Dart workspaces, Codecov, cspell,
nested subpackages, `bloc_lint`, integration tests, pinned Flutter
versions. Adding or removing packages requires no workflow changes;
the setup job discovers them at runtime.

Every action is pinned to a commit SHA, with its release tag in a
trailing comment (`actions/checkout@<sha> # v7.0.1`). Whoever controls
an action's repo can move a tag to new code; they can't move a commit.
`generate` also writes `.github/dependabot.yml` (if missing), and
Dependabot updates the SHA and the comment together, so action
versions stay current over time.

### What each event tests

Each event diffs against a different base, so every run tests what that
event changed and nothing more:

| Event | Diffed against | Catches |
|---|---|---|
| `pull_request` | `origin/main` | what the PR breaks on its own |
| `merge_group` | the queue entry's base commit (`merge_group.base_sha`), which includes the entries queued ahead of it | two PRs that each pass but break `main` together, before they land |
| `push` to `main` | the commit `main` was at before the push (`github.event.before`) | the same, after they land, in repositories without a merge queue |
| `workflow_dispatch` | nothing: every package runs | |

A push whose previous commit is all zeros (a new branch), or isn't in
the clone (a force push that dropped the only copy of the old head),
runs every package, with a notice. After any other force push the run
diffs the old tree against the new one, which is still what changed.

Pushes are tested by default. A repository that would rather spend
those CI minutes elsewhere opts out with `test_pushes: false` (under
[Configuration](#configuration)); the workflow then has no `push:`
trigger and a comment saying so, and `verify` reports it.

With a
[merge queue](https://docs.github.com/en/repositories/configuring-branches-and-merges-in-your-repository/configuring-pull-request-merges/managing-a-merge-queue),
the queue lands the exact commit its `merge_group` run tested, so the
push run would test the same packages on the same tree again:

- A `--style static` workflow skips the package jobs on a push whose
  commit passed the workflow in that branch's queue, and tests a push
  that didn't come through it. Make the workflow a required check, so
  the queue waits for its result. "Re-run all jobs" on the push run
  tests it anyway.
- A dynamic workflow tests the push again. Opt out with
  `test_pushes: false` if every change lands through the queue.

Workflows generated before this diffed pushes against `origin/main`,
which a push has already moved to `HEAD`, so a push to `main` tested
nothing. `verify` fails on such a workflow; run `generate` again.

### Manual runs and the empty-diff case

The workflow includes a `workflow_dispatch:` trigger so you can launch
a run from the **Run workflow** button in the Actions tab. Manual runs
bypass the affected-packages diff and execute CI against every
package, which is what you want when:

- You want to force a full re-check after editing CI configuration.
- Something looks off and you want a baseline green run.

When a run's diff touches no package, setup emits a GitHub notice
pointing at the manual button so a green-but-skipped run isn't
confused for a full pass. `affected_packages` itself warns on stderr
when `--base` and `--head` are the same commit, since that diff is
empty by construction.

### Subpackage double-coverage

Subpackages of a Flutter root get CI'd twice: once in their own matrix
job, once inside the root's job. Intentional. The root needs them for
`pub get`, and the standalone job gives focused per-package pass/fail.
Cost is a duplicate analyze/test on affected PRs.

## Options

### `--required`

Adds an aggregator job named `required` that depends on every other
job in the workflow and uses `if: ${{ always() }}` so it runs even
when sub-jobs are skipped. The aggregator fails when any dependency
reports `failure` or `cancelled` and passes when dependencies succeed
or were skipped.

Use it as the single required check in branch protection. Per-package
jobs only run on touched paths, so most PRs leave most jobs skipped.
Treating skipped as pass is what makes a single static check viable
without re-listing every job in branch protection every time the
package set changes.

`verify` enforces consistency: if a workflow file has a top-level
`required` job, every other top-level job in that file must appear in
its `needs:`, and every entry in `needs:` must match a real job. Drift
in either direction silently breaks the gate, so `verify` fails loudly
when it finds it.

In `--style static`, the `required` job key is reserved when this flag
is set: generation fails if any package's slug resolves to `required`
(rename the package). Dynamic mode keys jobs by `setup`, `dart_ci`,
`flutter_ci`, and `cspell`, so the collision can't happen there.

### `--codecov-token-secret <NAME>`

Pass the name of the GitHub Actions secret holding your Codecov upload
token. The codecov-action step gets `token: ${{ secrets.<NAME> }}` in
both `--style static` and `--style dynamic` (the default). In static,
each reusable workflow call is passed that one secret by name, and the
reusable workflow declares it, so the pub and test steps never see the
repository's other secrets as `secrets: inherit` would give them.

```sh
shorebird_ci generate --codecov-token-secret CODECOV_TOKEN
```

When unset, no token plumbing is emitted. Whether you need one is a
Codecov question; refer to their docs for whether your repo requires
it.

### `--no-update-actions`

By default, `generate` queries GitHub for each action's latest release
and pins it by SHA after writing the workflow. `--no-update-actions`
skips the network call and leaves the SHA pins built into this version
of `shorebird_ci` as-is. Use it in offline environments. Once you push, Dependabot picks
up bumps on its weekly schedule.

### `--no-zizmor`

Skips `generate`'s run of zizmor over `.github/workflows/` after
writing. That run uses a `zizmor` on `PATH` if it's the version the
generated job pins, and otherwise downloads that release to a per-user
cache (`~/.cache/shorebird_ci/zizmor`, or `%LOCALAPPDATA%` on
Windows), checking its SHA-256. Its findings never fail `generate`.
The generated `zizmor` job is emitted either way.

### `--style static`

Emits a full main workflow plus one or two reusable workflows (one for
Dart, one for Flutter, depending on what the repo contains). The main
workflow uses `dorny/paths-filter` to pick which packages are affected
on each push or PR, and a thin per-package job calls into the matching
reusable workflow.

The choice between styles is a maintenance-vs-CI-minutes trade-off:

- **Dynamic (default).** Less to maintain, more CI minutes. The dep
  graph is computed at runtime, so adding a package, renaming one, or
  changing a `path:` dependency just works. Pays ~15-30s of setup per
  PR for checkout, Dart SDK, `pub global activate`, and
  `affected_packages`.
- **Static.** More to maintain, fewer CI minutes. The dep graph is
  baked into YAML at generate time, so any change to packages or
  `path:` dependencies needs a re-run of `generate` or a hand-patch
  of the filters. `verify` catches drift the next time it runs in CI.
  In exchange the workflow can skip entirely at the trigger level
  when no paths-filter group matches.

### `verify --ignore`

For packages that intentionally have no CI (for example, `e2e` test
packages):

```sh
shorebird_ci verify --ignore e2e,other_package
```

## Configuration

Anything that changes what `generate` writes and isn't a fact it can
read out of the repository goes in a `shorebird_ci:` block, so
`verify` can rebuild the workflows and tell a hand edit from
generated output. A flag passed on the command line leaves nothing
behind, so the next `generate` run drops it.

Per package, in the package's own `pubspec.yaml`:

```yaml
shorebird_ci:
  min_coverage: 99.7
  runners: [ubuntu-latest, macos-latest]
  needs_redis: true
  integration_tests: false
  report_on: lib,routes
  coverage_excludes: "lib/generated/**"
  total_shards: 4
  inputs: ["openapi.yaml"]
```

`inputs` lists files and directories outside the package that its tests
read. A directory can be written `dir` or `dir/**`; both cover every
file in it.

`integration_tests` turns `flutter test integration_test` on or off
for a Flutter package with files under `integration_test/`. Left out,
it is on when the package also has a `linux/` directory, since the
Linux desktop is the only device a hosted `ubuntu-latest` runner has.
Each leg runs the tests on its runner's desktop (`-d linux`, `-d
macos`, `-d windows`), and skips them with a notice when the package
has no directory for that platform. On Linux the step installs GTK's
dev packages and runs the tests under `xvfb-run`. Pull requests always
run on `ubuntu-latest`, as does every leg in the dynamic style, so
`true` on a package without `linux/` runs them only on the push legs
of a `--style static` workflow's `runners:`, and never in the dynamic
style.

Repository-wide, in the repository root's `pubspec.yaml`:

```yaml
shorebird_ci:
  required: true
  fatal_infos: true
  codecov_token_secret: CODECOV_TOKEN
  test_pushes: false
```

Each repository-wide key mirrors the flag of the same name, and a flag
still wins where both are set. `test_pushes: false` has no flag: it
leaves the `push:` trigger out, and `verify` rebuilds workflows from
this block alone, so a flag typed once would be undone. See [What each
event tests](#what-each-event-tests).

## Customization

`verify` fails when a workflow `generate --style static` wrote is not
what it writes now, naming the line. That holds per file rather than
per repository, so an orchestrator sitting beside a dynamic workflow
is still rebuilt and compared. Change the repository or the
`shorebird_ci:` blocks above and re-run `generate` rather than
patching the file. An action ref is the exception: `generate`'s own
update step moves every pin past the ones built into it, and
Dependabot keeps moving them, so a bumped SHA is not drift.

A `--style dynamic` workflow is a normal YAML file, not a locked
artifact. Edit freely: the tool's ongoing role there is `verify`, not
regeneration. Common edits the tool doesn't make for you:

- **Branch name.** The workflow triggers on `pull_request` and `push`
  against `main` only. Repos using `master`, `trunk`, etc. need to
  swap the branch in both triggers.
- **Runner.** Every job is `ubuntu-latest`. Self-hosted, ARM, or macOS
  runners need a manual change to `runs-on:`.
- **Non-Codecov secrets.** Only the Codecov token has first-class flag
  support. Anything else (private pub registries, integration-test
  credentials) needs to be plumbed through by hand.

## For AI agents

This tool handles the deterministic parts (package discovery, dep
graph, workflow generation). You handle the judgment calls: merging
with existing workflows, naming, resolving conflicts.

If the repo already has `.github/workflows/*.yaml`, read them before
generating. Look for existing Dart CI that would be superseded,
duplicate job names, overlapping path filters. Ask the user whether to
replace existing CI or run alongside.

When `verify` reports missing packages (only possible in repos using
`--style static`), it outputs the exact dorny entry with transitive
deps computed. You decide which workflow file and which filter group
to add it to; read the existing structure and make the call.

When `verify` reports `REGENERATE`, don't patch the line it names. Either
the repository has drifted from the declaration or the declaration is
missing: find which, fix that, and re-run `generate`.
