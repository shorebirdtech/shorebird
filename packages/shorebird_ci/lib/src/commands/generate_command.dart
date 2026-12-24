// cspell:words ltrimstr

import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_ci/src/action_versions.dart';
import 'package:shorebird_ci/src/commands/repo_root_option.dart';
import 'package:shorebird_ci/src/dependency_resolver.dart';
import 'package:shorebird_ci/src/dorny_filter.dart';
import 'package:shorebird_ci/src/flutter_version_resolver.dart';
import 'package:shorebird_ci/src/package_description.dart';
import 'package:shorebird_ci/src/package_slug.dart';
import 'package:shorebird_ci/src/repository_analyzer.dart';
import 'package:shorebird_ci/src/repository_description.dart';
import 'package:shorebird_ci/src/version.dart';
import 'package:shorebird_ci/src/zizmor.dart';

/// Generates a GitHub Actions CI workflow for a Dart/Flutter repository.
class GenerateCommand extends Command<int> with RepoRootOption {
  /// Creates a [GenerateCommand]. The optional [resolveLatestRelease] is
  /// exposed for tests so they don't have to hit the live GitHub API
  /// when verifying the `--update-actions` path.
  /// [zizmor] runs zizmor over the written workflows; tests pass a fake.
  GenerateCommand({LatestReleaseResolver? resolveLatestRelease, Zizmor? zizmor})
    : _resolveLatestRelease = resolveLatestRelease,
      _zizmor = zizmor {
    addRepoRootOption();
    argParser
      ..addOption(
        'output',
        abbr: 'o',
        help: 'Output file path.',
        defaultsTo: '.github/workflows/shorebird_ci.yaml',
      )
      ..addOption(
        'style',
        help: 'Workflow style to generate.',
        allowed: ['dynamic', 'static'],
        defaultsTo: 'dynamic',
      )
      ..addFlag(
        'dry-run',
        help:
            'Print the generated workflow to stdout '
            'instead of writing to a file.',
      )
      ..addFlag(
        'no-update-actions',
        help: '''
Skip the post-generate step that queries GitHub for each action's
latest release and pins it in place. Without it, generate writes the
commit pins built into this version of shorebird_ci. Either way every
action is pinned to a commit SHA. Pass this flag in offline
environments.''',
        negatable: false,
      )
      ..addOption(
        'codecov-token-secret',
        help: r'''
Name of the GitHub Actions secret holding the Codecov upload token.
When set, the codecov-action step receives
`token: ${{ secrets.<NAME> }}` in both --style dynamic (default) and
--style static output. In --style static, the generated orchestrator
also passes that one secret to each reusable workflow call, which
declares it. When unset
(the default), no token plumbing is emitted. Refer to Codecov's docs
for whether your repo requires a token to upload. Also readable as
`codecov_token_secret` in the repository root's `shorebird_ci:` block,
which is where `verify` looks.''',
      )
      ..addFlag(
        'required',
        help: '''
Emit a `required` aggregator job at the end of the workflow that
depends on every other job. Use it as the single required check in
branch protection: the aggregator fails when any dependency reports
`failure` or `cancelled`, and passes when dependencies succeed or
were skipped. Skipped sub-jobs are the common case since per-package
jobs only run on touched paths. The `required` job key is reserved
when this flag is set, so generation fails if any package slug
resolves to `required`. Skip the flag and any package slug is fine.
Also readable as `required` in the repository root's `shorebird_ci:`
block, which is where `verify` looks.''',
        negatable: false,
      )
      ..addFlag(
        'filters-only',
        help: '''
Update `dorny/paths-filter` `filters: |` blocks in place inside the
target workflow file without overwriting surrounding jobs, services,
or matrix strategies.''',
        negatable: false,
      )
      ..addFlag(
        'no-zizmor',
        help: '''
Skip running zizmor over .github/workflows (and .github/actions when
present) once the workflows are written. That run prints what the
generated `zizmor` job would fail on, so its first run isn't a surprise.
It uses a `zizmor` on PATH at the version the job pins, or downloads that
release.''',
        negatable: false,
      )
      ..addFlag(
        'fatal-infos',
        help: '''
Pass --fatal-infos to `dart analyze` and `flutter analyze` in the
generated workflows. Also readable as `fatal_infos` in the repository
root's `shorebird_ci:` block, which is where `verify` looks.''',
        negatable: false,
      );
  }

  final LatestReleaseResolver? _resolveLatestRelease;
  final Zizmor? _zizmor;

  @override
  String get name => 'generate';

  @override
  String get description => 'Generate a GitHub Actions CI workflow';

  @override
  Future<int> run() async {
    final outputPath = argResults!['output'] as String;
    final dryRun = argResults!.flag('dry-run');
    final style = argResults!['style'] as String;
    final filtersOnly = argResults!.flag('filters-only');

    final analyzer = RepositoryAnalyzer();
    final repoDir = Directory(repoRoot);
    final repository = analyzer.analyze(
      repositoryRoot: repoDir,
    );

    // A flag only ever adds to what the repository declares, so the
    // generated workflows stay reproducible from the tree: `verify`
    // rebuilds them from the declaration alone and has no way to learn
    // a flag somebody typed once.
    final repoConfig = repository.ciConfig;
    final codecovTokenSecret =
        argResults!['codecov-token-secret'] as String? ??
        repoConfig.codecovTokenSecret;
    final emitRequiredJob =
        argResults!.flag('required') || repoConfig.emitRequiredJob;
    final fatalInfos = argResults!.flag('fatal-infos') || repoConfig.fatalInfos;
    // Config only, with no flag: a flag that took the trigger out would
    // leave nothing behind for `verify`, which rebuilds the workflow from
    // the declaration and would put `push:` back.
    final testPushes = repoConfig.testPushes;

    if (repository.packages.isEmpty) {
      stderr.writeln('No Dart packages found in $repoRoot');
      return 1;
    }

    final sortedPackages = repository.packages.toList()
      ..sort(
        (PackageDescription a, PackageDescription b) =>
            a.name.compareTo(b.name),
      );

    if (filtersOnly) {
      return _runFiltersOnly(
        repository: repository,
        packages: sortedPackages,
        outputPath: outputPath,
        dryRun: dryRun,
      );
    }

    // Slugs only matter for static-mode workflow generation: in dynamic
    // mode jobs are keyed `setup` / `dart_ci` / `flutter_ci` / `cspell`,
    // never by per-package slug, so a package named `required` cannot
    // collide w/ the aggregator there. Compute (and collision-check)
    // only when static.
    Map<PackageDescription, String>? slugs;
    if (style == 'static') {
      slugs = computePackageSlugs(
        packages: sortedPackages,
        repoRoot: repoRoot,
      );
      if (emitRequiredJob) {
        // `required` is the reserved job key for the --required
        // aggregator. A package slug that resolves to `required` would
        // emit a duplicate YAML key and silently overwrite the
        // aggregator. Fail loudly so the user renames the package
        // before generation.
        final colliding = slugs.entries
            .where((e) => e.value == 'required')
            .map((e) => e.key.name)
            .toList();
        if (colliding.isNotEmpty) {
          stderr.writeln(
            'Package slug `required` collides with the --required '
            'aggregator job. Rename the colliding package(s): '
            '${colliding.join(', ')}',
          );
          return 1;
        }
      }
    }

    // Each builder returns a map of repo-relative path → file content.
    // Dynamic returns a single entry; static returns a main workflow
    // plus one or two reusable workflows.
    //
    // Actions are emitted at the commit pins in action_versions.dart;
    // the update step below moves them to each action's latest release.
    final files = style == 'static'
        ? _buildStaticFiles(
            repository,
            outputPath: outputPath,
            codecovTokenSecret: codecovTokenSecret,
            emitRequiredJob: emitRequiredJob,
            fatalInfos: fatalInfos,
            testPushes: testPushes,
            packages: sortedPackages,
            slugs: slugs!,
          )
        : {
            outputPath: _buildDynamicYaml(
              repository,
              codecovTokenSecret: codecovTokenSecret,
              emitRequiredJob: emitRequiredJob,
              fatalInfos: fatalInfos,
              testPushes: testPushes,
            ),
          };

    if (dryRun) {
      final sortedKeys = files.keys.toList()..sort();
      for (final key in sortedKeys) {
        stdout
          ..writeln('# ──── $key ────')
          ..write(files[key])
          ..writeln();
      }
      return 0;
    }

    for (final entry in files.entries) {
      final outputFile = File(p.join(repoRoot, entry.key));
      outputFile.parent.createSync(recursive: true);
      outputFile.writeAsStringSync(entry.value);
      stderr.writeln('Wrote ${outputFile.path}');
    }

    _ensureDependabotConfig(repoRoot);

    if (!argResults!.flag('no-update-actions')) {
      await _bumpActionVersions(
        files: files.keys.map((rel) => File(p.join(repoRoot, rel))),
      );
    }

    if (!argResults!.flag('no-zizmor')) await _runZizmor();

    return 0;
  }

  /// Runs zizmor over the repository's workflows (and `.github/actions`
  /// when present) as the generated `zizmor` job will, and prints what it
  /// finds. Informational: a finding or a failed download never fails
  /// `generate`.
  Future<void> _runZizmor() async {
    final targets = zizmorArgsFor(repoRoot).skip(1).join(' and ');
    stderr.writeln('Running zizmor $zizmorVersion on $targets...');
    final ZizmorResult result;
    try {
      result = await (_zizmor ?? Zizmor()).run(repoRoot);
      // A full or read-only cache, a missing `tar`, a broken cached binary:
      // whatever goes wrong here, the workflows are already written.
    } on Exception catch (e) {
      stderr.writeln(
        'Could not run zizmor ($e). The generated zizmor job runs it in CI.',
      );
      return;
    }
    // zizmor logs progress to stderr; its findings go to stdout.
    stdout.write(result.stdout);
    // zizmor exits 10 and up when it reports findings, by their severity.
    if (result.exitCode == 0) {
      stderr.writeln('zizmor: no findings.');
    } else if (result.exitCode >= 10) {
      stderr.writeln(
        'The generated zizmor job fails until these are fixed or ignored '
        '(https://docs.zizmor.sh/usage/#ignoring-results).',
      );
    } else {
      stderr
        ..write(result.stderr)
        ..writeln('zizmor exited with code ${result.exitCode}.');
    }
  }

  /// Rewrites each file in place w/ latest-release action pins. Best-effort:
  /// network failures leave the file untouched (handled by
  /// [updateActionVersions], which returns null per-action on lookup
  /// failure).
  Future<void> _bumpActionVersions({required Iterable<File> files}) async {
    stderr.writeln('Updating action versions...');
    for (final file in files) {
      final before = file.readAsStringSync();
      final after = await updateActionVersions(
        before,
        resolveLatestRelease: _resolveLatestRelease,
      );
      if (before != after) file.writeAsStringSync(after);
    }
  }

  /// Creates `.github/dependabot.yml` with a `github-actions` ecosystem
  /// entry if the file doesn't already exist.
  void _ensureDependabotConfig(String repoRoot) {
    final file = File(p.join(repoRoot, '.github', 'dependabot.yml'));
    if (file.existsSync()) {
      final content = file.readAsStringSync();
      if (!content.contains('github-actions')) {
        stderr.writeln(
          'Note: .github/dependabot.yml exists but has no '
          'github-actions entry. Consider adding one so action '
          'versions in your workflow stay up to date.',
        );
      }
      return;
    }

    file.parent.createSync(recursive: true);
    file.writeAsStringSync('''
# Dependabot auto-updates action versions in your workflows.
# https://docs.github.com/en/code-security/dependabot
version: 2
updates:
  - package-ecosystem: "github-actions"
    directory: "/"
    schedule:
      interval: "weekly"
    groups:
      gha-deps:
        patterns:
          - "*"
''');
    stderr.writeln('Wrote ${file.path}');
  }

  int _runFiltersOnly({
    required RepositoryDescription repository,
    required List<PackageDescription> packages,
    required String outputPath,
    required bool dryRun,
  }) {
    final outputFile = File(p.join(repoRoot, outputPath));
    if (!outputFile.existsSync()) {
      stderr.writeln(
        'Workflow file not found: ${outputFile.path}. '
        'Run `shorebird_ci generate` without --filters-only first.',
      );
      return 1;
    }

    final existing = outputFile.readAsStringSync();
    final usesReusable =
        existing.contains('_shorebird_ci_dart.yaml') ||
        existing.contains('_shorebird_ci_flutter.yaml');
    final slugs = computePackageSlugs(packages: packages, repoRoot: repoRoot);
    final resolver = DependencyResolver(repoRoot);
    final packageFilters = <String, List<String>>{};

    for (final package in packages) {
      final packageDir = posixRelative(package.rootPath, from: repoRoot);
      final isFlutter = RepositoryAnalyzer.dependsOnFlutter(root: package.root);
      final workflowFile = usesReusable
          ? (isFlutter
                ? '.github/workflows/_shorebird_ci_flutter.yaml'
                : '.github/workflows/_shorebird_ci_dart.yaml')
          : null;
      packageFilters[slugs[package]!] = <String>{
        outputPath,
        ...resolver.filterPaths(packageDir, workflowFile: workflowFile),
      }.toList()..sort();
    }

    final updated = updateDornyFilters(existing, packageFilters);
    if (updated == null) {
      stderr.writeln(
        'No dorny/paths-filter `filters: |` block found in ${outputFile.path}.',
      );
      return 1;
    }

    if (dryRun) {
      stdout
        ..writeln('# ──── $outputPath ────')
        ..write(updated)
        ..writeln();
      return 0;
    }

    outputFile.writeAsStringSync(updated);
    stderr.writeln('Updated filters in ${outputFile.path}');
    return 0;
  }

  // ── Static (dorny/paths-filter + reusable workflows) ─────────────
  //
  // Produces a full drop-in workflow setup: a main workflow that uses
  // dorny/paths-filter to pick which packages are affected and a thin
  // per-package job that calls a reusable workflow. The reusable
  // workflow(s) hold the actual CI steps so we don't duplicate them
  // across N named jobs.

  static Map<String, String> _buildStaticFiles(
    RepositoryDescription repository, {
    required String outputPath,
    required String? codecovTokenSecret,
    required bool emitRequiredJob,
    required bool fatalInfos,
    required bool testPushes,
    required List<PackageDescription> packages,
    required Map<PackageDescription, String> slugs,
  }) {
    final hasDart = packages.any(
      (pkg) => !RepositoryAnalyzer.dependsOnFlutter(root: pkg.root),
    );
    final hasFlutter = packages.any(
      (pkg) => RepositoryAnalyzer.dependsOnFlutter(root: pkg.root),
    );

    final files = <String, String>{
      outputPath: _buildStaticMainYaml(
        repository: repository,
        packages: packages,
        codecovTokenSecret: codecovTokenSecret,
        emitRequiredJob: emitRequiredJob,
        testPushes: testPushes,
        outputPath: outputPath,
        slugs: slugs,
      ),
    };
    if (hasDart) {
      files['.github/workflows/_shorebird_ci_dart.yaml'] =
          _buildDartReusableWorkflow(
            hasBlocLint: _anyDependsOnBlocLint(packages, isFlutter: false),
            hasCodecov: repository.hasCodecov,
            hasRedis: _anyNeedsRedis(packages),
            hasSubmodules: repository.hasSubmodules,
            fatalInfos: fatalInfos,
            codecovTokenSecret: codecovTokenSecret,
          );
    }
    if (hasFlutter) {
      files['.github/workflows/_shorebird_ci_flutter.yaml'] =
          _buildFlutterReusableWorkflow(
            hasBlocLint: _anyDependsOnBlocLint(packages, isFlutter: true),
            hasCodecov: repository.hasCodecov,
            hasSubmodules: repository.hasSubmodules,
            fatalInfos: fatalInfos,
            codecovTokenSecret: codecovTokenSecret,
          );
    }
    return files;
  }

  static String _buildStaticMainYaml({
    required RepositoryDescription repository,
    required List<PackageDescription> packages,
    required String? codecovTokenSecret,
    required bool emitRequiredJob,
    required bool testPushes,
    required String outputPath,
    required Map<PackageDescription, String> slugs,
  }) {
    final passCodecovSecret =
        codecovTokenSecret != null &&
        codecovTokenSecret.isNotEmpty &&
        repository.hasCodecov;
    final resolver = DependencyResolver(repository.root.path);

    final buffer = StringBuffer()
      ..write('''
$staticWorkflowMarker Hand edits are reverted.
$_cspellDisable# Run `shorebird_ci verify` to check this file against the repository.
name: Shorebird CI

$_concurrencyBlock
on:
  pull_request:
    branches:
      - main
  # Checks run on the queue's own temp branch, not the PR. Without this
  # trigger the required contexts never report there and the queue
  # ejects every PR at the timeout.
  merge_group:
    types: [checks_requested]
${_pushTrigger(testPushes: testPushes, explain: false)}
$_readOnlyPermissionsBlock
jobs:
  changes:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      # dorny/paths-filter lists a pull request's changed files through the API.
      pull-requests: read
${testPushes ? _queuePassPermission : ''}    outputs:
''');

    for (final package in packages) {
      final slug = slugs[package]!;
      buffer.writeln('      $slug: \${{ steps.filter.outputs.$slug }}');
    }

    // Verify first so we fail fast if the dorny filters below have
    // drifted from the Dart dep graph. Without this, a new package or
    // a changed `path:` dependency would silently go uncovered.
    buffer.write('''
    steps:
      - uses: $checkoutAction
        with:
${repository.hasSubmodules ? '          submodules: recursive\n' : ''}          # Full history so dorny/paths-filter can diff on push events.
          fetch-depth: 0
          persist-credentials: false
      - uses: $setupDartAction
      - run: dart pub global activate shorebird_ci $packageVersion
      - name: Verify CI coverage
        run: shorebird_ci verify
${testPushes ? _queuePassStep(p.posix.basename(outputPath)) : ''}      - uses: $pathsFilterAction
        id: filter
${testPushes ? "        if: steps.queue.outputs.passed != 'true'\n" : ''}        with:
          base: \${{ github.event.merge_group.base_ref || '' }}
          filters: |
''');

    for (final package in packages) {
      final packageDir = posixRelative(
        package.rootPath,
        from: repository.root.path,
      );
      final isFlutter = RepositoryAnalyzer.dependsOnFlutter(
        root: package.root,
      );
      final reusable = isFlutter
          ? '.github/workflows/_shorebird_ci_flutter.yaml'
          : '.github/workflows/_shorebird_ci_dart.yaml';
      // Every package's job is declared in this file, so a commit that
      // touches only this file still has to match each filter or every
      // job it just rewrote is skipped.
      final filterEntries = <String>{
        outputPath,
        ...resolver.filterPaths(packageDir, workflowFile: reusable),
      }.toList()..sort();
      final slug = slugs[package]!;

      buffer.writeln('            $slug:');
      for (final entry in filterEntries) {
        buffer.writeln('              - $entry');
      }
    }
    buffer.writeln();

    for (final package in packages) {
      final packageDir = posixRelative(
        package.rootPath,
        from: repository.root.path,
      );
      final isFlutter = RepositoryAnalyzer.dependsOnFlutter(
        root: package.root,
      );
      final subpackages =
          RepositoryAnalyzer.subpackages(package: package)
              .map((sub) => posixRelative(sub.rootPath, from: package.rootPath))
              .toList()
            ..sort();
      final reusable = isFlutter
          ? '_shorebird_ci_flutter.yaml'
          : '_shorebird_ci_dart.yaml';
      final slug = slugs[package]!;
      final ciConfig = RepositoryAnalyzer.ciConfig(root: package.root);

      // `$/`, GitHub's self-repository syntax, rather than `./`: zizmor's
      // self-repository audit fails the zizmor job on `./`, and GitHub can
      // enforce a "fully pinned" policy only on the `$/` form.
      buffer.write('''
  $slug:
    needs: changes
    if: needs.changes.outputs.$slug == 'true'
    uses: \$/.github/workflows/$reusable
    with:
      package_name: ${package.name}
      package_path: $packageDir
      has_unit_tests: ${RepositoryAnalyzer.hasUnitTests(root: package.root)}
      subpackages: "${subpackages.join(' ')}"
''');

      // The reusable workflow declares `has_bloc_lint` only when some
      // package of its SDK uses bloc_lint, and it defaults to false, so
      // pass it only where it's true.
      if (RepositoryAnalyzer.dependsOnBlocLint(root: package.root)) {
        buffer.writeln('      has_bloc_lint: true');
      }
      if (ciConfig.needsRedis) {
        buffer.writeln('      needs_redis: true');
      }
      if (ciConfig.runners != null && ciConfig.runners!.isNotEmpty) {
        final runnersJson = ciConfig.runners!.map((r) => '"$r"').join(', ');
        buffer.writeln("      runners: '[$runnersJson]'");
      }
      if (ciConfig.minCoverage != null && ciConfig.minCoverage!.isNotEmpty) {
        buffer.writeln('      min_coverage: "${ciConfig.minCoverage}"');
      }
      if (ciConfig.coverageExcludes != null &&
          ciConfig.coverageExcludes!.isNotEmpty) {
        buffer.writeln(
          '      coverage_excludes: "${ciConfig.coverageExcludes}"',
        );
      }
      if (ciConfig.reportOn != null && ciConfig.reportOn!.isNotEmpty) {
        buffer.writeln('      report_on: "${ciConfig.reportOn}"');
      }
      if (ciConfig.totalShards != null && ciConfig.totalShards! > 1) {
        buffer.writeln('      total_shards: ${ciConfig.totalShards}');
      }

      if (isFlutter) {
        final version = resolveFlutterVersion(
          packagePath: package.rootPath,
        );
        buffer
          ..writeln('      flutter_version: "${version ?? ''}"')
          ..writeln(
            '      has_integration_tests: '
            '${RepositoryAnalyzer.hasIntegrationTests(root: package.root)}',
          );
      }

      // Only the named secret, not `secrets: inherit`, which would hand
      // every repository secret to the pub and test steps.
      if (passCodecovSecret) {
        buffer
          ..writeln('    secrets:')
          ..writeln(
            '      $codecovTokenSecret: \${{ secrets.$codecovTokenSecret }}',
          );
      }

      buffer.writeln();
    }

    if (repository.cspellConfig != null) {
      _writeCspellJob(buffer, repository);
    }
    _writeZizmorJob(buffer);

    if (emitRequiredJob) {
      final needs = <String>[
        'changes',
        for (final package in packages) slugs[package]!,
        if (repository.cspellConfig != null) 'cspell',
        'zizmor',
      ];
      _writeRequiredJob(buffer, needs);
    }

    return buffer.toString();
  }

  static String _buildDartReusableWorkflow({
    required bool hasBlocLint,
    required bool hasCodecov,
    required bool hasRedis,
    required bool hasSubmodules,
    required bool fatalInfos,
    required String? codecovTokenSecret,
  }) {
    final analyzeFlag = fatalInfos ? '--fatal-infos' : '--fatal-warnings';
    final collectCondition = hasCodecov
        ? 'true'
        : r'[ -n "$MIN_COVERAGE" ] && [ "$MIN_COVERAGE" != "0" ] && '
              r'[ "$RUNNER_OS_NAME" = "ubuntu-latest" ]';
    final codecovStep = hasCodecov
        ? '''
      - if: inputs.has_unit_tests
        uses: $codecovAction
        with:
          flags: \${{ inputs.package_name }}
          working-directory: \${{ inputs.package_path }}
${_codecovTokenLine(codecovTokenSecret)}'''
        : '';

    return '''
$staticWorkflowMarker Hand edits are reverted.
$_cspellDisable# Reusable workflow: CI steps for a single Dart package.
on:
  workflow_call:
    inputs:
      package_name:
        required: true
        type: string
      package_path:
        required: true
        type: string
${hasBlocLint ? _staticBlocLintInput : ''}      has_unit_tests:
        required: false
        default: true
        type: boolean
      subpackages:
        required: false
        default: ""
        type: string
${hasRedis ? _staticRedisInput : ''}      runners:
        required: false
        default: '["ubuntu-latest"]'
        type: string
      min_coverage:
        required: false
        default: ""
        type: string
      coverage_excludes:
        required: false
        default: ""
        type: string
      report_on:
        required: false
        default: ""
        type: string
      total_shards:
        required: false
        default: 1
        type: number
      shard_index:
        required: false
        default: 0
        type: number
${hasCodecov ? _codecovSecretDeclaration(codecovTokenSecret) : ''}
$_readOnlyPermissionsBlock
jobs:
  ci:
    strategy:
      fail-fast: false
      matrix:
        os: \${{ fromJSON(github.event_name == 'pull_request' && '["ubuntu-latest"]' || inputs.runners) }}
    runs-on: \${{ matrix.os }}
    defaults:
      run:
        shell: bash
    steps:
${_checkoutStep(hasSubmodules: hasSubmodules)}${hasRedis ? _staticRedisStep : ''}      - uses: $setupDartAction
${hasBlocLint ? _staticBlocToolsSetupStep : ''}      - name: Install Dependencies
        working-directory: \${{ inputs.package_path }}
        env:
          SUBPACKAGES: \${{ inputs.subpackages }}
        run: |
          dart pub get --no-example
          for sub in \$SUBPACKAGES; do
            dart pub get --no-example -C "\$sub"
          done
      - working-directory: \${{ inputs.package_path }}
        run: |
          dart format --set-exit-if-changed .
          if [ -d routes/.well-known ]; then
            dart format --set-exit-if-changed routes/.well-known
          fi
      - working-directory: \${{ inputs.package_path }}
        run: |
          dart analyze $analyzeFlag .
          if [ -d routes/.well-known ]; then
            dart analyze $analyzeFlag routes/.well-known
          fi
${hasBlocLint ? _staticBlocLintStep : ''}      - name: Run Tests
        if: inputs.has_unit_tests
        working-directory: \${{ inputs.package_path }}
        env:
          MIN_COVERAGE: \${{ inputs.min_coverage }}
          PACKAGE_NAME: \${{ inputs.package_name }}
          REPORT_ON: \${{ inputs.report_on }}
          RUNNER_OS_NAME: \${{ matrix.os }}
          SHARD_INDEX: \${{ inputs.shard_index }}
          TOTAL_SHARDS: \${{ inputs.total_shards }}
          WORKSPACE_ROOT: \${{ github.workspace }}
        run: |
          set -f
          files=\$(find test -name '*_test.dart' | sort | awk -v n="\${TOTAL_SHARDS:-1}" -v i="\${SHARD_INDEX:-0}" 'NR % n == i')
          if [ -z "\$files" ]; then
            exit 0
          fi
          if $collectCondition; then
            # Pinned until https://github.com/dart-lang/tools/issues/2667 is fixed.
            dart pub global activate coverage 1.15.1
            COVERAGE_DIR="\$(pwd -W 2>/dev/null || pwd)/coverage"
            printf '%s\\n' "\$files" | xargs -n 50 dart test --coverage="\$COVERAGE_DIR"
            if [ -z "\$(find coverage -name '*.json' -print -quit)" ]; then
              echo "::error::dart test wrote no coverage files to coverage/"
              exit 1
            fi
            if [ -z "\$REPORT_ON" ]; then
              if [ -d routes ]; then
                REPORT_ON="lib,routes"
              else
                REPORT_ON="lib"
              fi
            fi
            if [ -f .dart_tool/package_config.json ]; then
              PACKAGE_CONFIG=".dart_tool/package_config.json"
            else
              PACKAGE_CONFIG="\$WORKSPACE_ROOT/.dart_tool/package_config.json"
            fi
            SCOPED_CONFIG="\$(dirname "\$PACKAGE_CONFIG")/package_config_scoped.json"
            jq --arg name "\$PACKAGE_NAME" '.packages |= map(select(.name == \$name))' "\$PACKAGE_CONFIG" > "\$SCOPED_CONFIG"
            dart pub global run coverage:format_coverage --lcov --in=coverage --out=coverage/lcov.info --packages="\$SCOPED_CONFIG" --report-on="\$REPORT_ON" --check-ignore
          else
            printf '%s\\n' "\$files" | xargs -n 50 dart test
          fi
      - name: Check Coverage
        if: inputs.has_unit_tests && inputs.min_coverage != '' && inputs.min_coverage != '0' && matrix.os == 'ubuntu-latest'
        working-directory: \${{ inputs.package_path }}
        env:
          EXCLUDES: \${{ inputs.coverage_excludes }}
          MIN_COVERAGE: \${{ inputs.min_coverage }}
        run: |
          dart pub global activate shorebird_ci $packageVersion
          shorebird_ci check_coverage coverage/lcov.info --min "\$MIN_COVERAGE" --exclude "\$EXCLUDES"
$codecovStep''';
  }

  static String _buildFlutterReusableWorkflow({
    required bool hasBlocLint,
    required bool hasCodecov,
    required bool hasSubmodules,
    required bool fatalInfos,
    required String? codecovTokenSecret,
  }) {
    final analyzeCmd = fatalInfos
        ? 'flutter analyze --fatal-infos'
        : 'flutter analyze';
    final collectCondition = hasCodecov
        ? 'true'
        : r'[ -n "$MIN_COVERAGE" ] && [ "$MIN_COVERAGE" != "0" ] && '
              r'[ "$RUNNER_OS_NAME" = "ubuntu-latest" ]';
    final codecovStep = hasCodecov
        ? '''
      - if: inputs.has_unit_tests
        uses: $codecovAction
        with:
          flags: \${{ inputs.package_name }}
          working-directory: \${{ inputs.package_path }}
${_codecovTokenLine(codecovTokenSecret)}'''
        : '';

    return '''
$staticWorkflowMarker Hand edits are reverted.
$_cspellDisable# Reusable workflow: CI steps for a single Flutter package.
on:
  workflow_call:
    inputs:
      package_name:
        required: true
        type: string
      package_path:
        required: true
        type: string
      flutter_version:
        required: false
        default: ""
        type: string
${hasBlocLint ? _staticBlocLintInput : ''}      has_integration_tests:
        required: false
        default: false
        type: boolean
      has_unit_tests:
        required: false
        default: true
        type: boolean
      subpackages:
        required: false
        default: ""
        type: string
      runners:
        required: false
        default: '["ubuntu-latest"]'
        type: string
      min_coverage:
        required: false
        default: ""
        type: string
      coverage_excludes:
        required: false
        default: ""
        type: string
      total_shards:
        required: false
        default: 1
        type: number
      shard_index:
        required: false
        default: 0
        type: number
${hasCodecov ? _codecovSecretDeclaration(codecovTokenSecret) : ''}
$_readOnlyPermissionsBlock
jobs:
  ci:
    strategy:
      fail-fast: false
      matrix:
        os: \${{ fromJSON(github.event_name == 'pull_request' && '["ubuntu-latest"]' || inputs.runners) }}
    runs-on: \${{ matrix.os }}
    defaults:
      run:
        shell: bash
    steps:
${_checkoutStep(hasSubmodules: hasSubmodules)}${_flutterSetupStep(source: 'inputs')}${hasBlocLint ? _staticBlocToolsSetupStep : ''}      - name: Install Dependencies
        working-directory: \${{ inputs.package_path }}
        env:
          SUBPACKAGES: \${{ inputs.subpackages }}
        run: |
          flutter pub get --no-example
          for sub in \$SUBPACKAGES; do
            flutter pub get --no-example -C "\$sub"
          done
      - working-directory: \${{ inputs.package_path }}
        run: |
          dart format --set-exit-if-changed .
          if [ -d routes/.well-known ]; then
            dart format --set-exit-if-changed routes/.well-known
          fi
      - working-directory: \${{ inputs.package_path }}
        run: |
          $analyzeCmd .
          if [ -d routes/.well-known ]; then
            $analyzeCmd routes/.well-known
          fi
${hasBlocLint ? _staticBlocLintStep : ''}      - name: Run Tests
        if: inputs.has_unit_tests
        working-directory: \${{ inputs.package_path }}
        env:
          MIN_COVERAGE: \${{ inputs.min_coverage }}
          RUNNER_OS_NAME: \${{ matrix.os }}
          SHARD_INDEX: \${{ inputs.shard_index }}
          TOTAL_SHARDS: \${{ inputs.total_shards }}
        run: |
          set -f
          files=\$(find test -name '*_test.dart' | sort | awk -v n="\${TOTAL_SHARDS:-1}" -v i="\${SHARD_INDEX:-0}" 'NR % n == i')
          if [ -z "\$files" ]; then
            exit 0
          fi
          if $collectCondition; then
            COVERAGE_DIR="\$(pwd -W 2>/dev/null || pwd)/coverage"
            printf '%s\\n' "\$files" | xargs -n 50 flutter test --coverage --merge-coverage --coverage-path="\$COVERAGE_DIR/lcov.info"
          else
            printf '%s\\n' "\$files" | xargs -n 50 flutter test
          fi
      - name: Check Coverage
        if: inputs.has_unit_tests && inputs.min_coverage != '' && inputs.min_coverage != '0' && matrix.os == 'ubuntu-latest'
        working-directory: \${{ inputs.package_path }}
        env:
          EXCLUDES: \${{ inputs.coverage_excludes }}
          MIN_COVERAGE: \${{ inputs.min_coverage }}
        run: |
          dart pub global activate shorebird_ci $packageVersion
          shorebird_ci check_coverage coverage/lcov.info --min "\$MIN_COVERAGE" --exclude "\$EXCLUDES"
$codecovStep      - name: Integration Tests
        if: inputs.has_integration_tests
        working-directory: \${{ inputs.package_path }}
$_integrationTestsRun''';
  }

  /// Nothing after checkout pushes or fetches, so it doesn't leave the
  /// token in `.git/config` for pub and test steps to read.
  static String _checkoutStep({required bool hasSubmodules}) =>
      '''
      - uses: $checkoutAction
        with:
${hasSubmodules ? '          submodules: recursive\n' : ''}          persist-credentials: false
''';

  /// Whether any of the [packages] built with Flutter (or, when
  /// [isFlutter] is false, with plain Dart) has a bloc_lint dev
  /// dependency. Repos with none get no bloc input or steps, so their
  /// workflows don't install bloc_tools at all.
  static bool _anyDependsOnBlocLint(
    Iterable<PackageDescription> packages, {
    required bool isFlutter,
  }) => packages.any(
    (pkg) =>
        RepositoryAnalyzer.dependsOnFlutter(root: pkg.root) == isFlutter &&
        RepositoryAnalyzer.dependsOnBlocLint(root: pkg.root),
  );

  static bool _anyNeedsRedis(Iterable<PackageDescription> packages) => packages
      .any((pkg) => RepositoryAnalyzer.ciConfig(root: pkg.root).needsRedis);

  static const _staticBlocLintInput = '''
      has_bloc_lint:
        required: false
        default: false
        type: boolean
''';

  static const _staticRedisInput = '''
      needs_redis:
        required: false
        default: false
        type: boolean
''';

  /// Pulled through mirror.gcr.io, Google's Docker Hub cache, because
  /// anonymous Docker Hub pulls from shared runner IPs hit its rate limit
  /// (429). Pinned by digest (7.4.0-v8); a new digest must resolve on
  /// mirror.gcr.io too, which caches only images people pull.
  static const _redisImage =
      'mirror.gcr.io/redis/redis-stack-server@sha256:798ab84d9f266936b034ab11c4d04a2b8e4b441884c5aa7d17ac951eefdf742a';

  static const _staticRedisStep =
      '''
      - name: 🐳 Run Redis
        if: inputs.needs_redis
        run: |
          docker run --name test_redis -d -p 6379:6379 --rm -e REDIS_ARGS="--requirepass password" $_redisImage # 7.4.0-v8
''';

  static const _staticBlocToolsSetupStep =
      '''
      - name: Setup Bloc Tools
        if: inputs.has_bloc_lint
        run: dart pub global activate bloc_tools $_blocToolsVersion
''';

  static const _staticBlocLintStep = r'''
      - name: Bloc Lint
        if: inputs.has_bloc_lint
        working-directory: ${{ inputs.package_path }}
        run: bloc lint .
''';

  // ── Dynamic (affected_packages + matrix) ─────────────────────────

  String _buildDynamicYaml(
    RepositoryDescription repository, {
    required String? codecovTokenSecret,
    required bool emitRequiredJob,
    required bool fatalInfos,
    required bool testPushes,
  }) {
    final hasDart = repository.packages.any(
      (pkg) => !RepositoryAnalyzer.dependsOnFlutter(root: pkg.root),
    );
    final hasFlutter = repository.packages.any(
      (pkg) => RepositoryAnalyzer.dependsOnFlutter(root: pkg.root),
    );

    final buffer = StringBuffer()
      ..write('''
# Generated by shorebird_ci. Safe to edit.
$_cspellDisable# Run `shorebird_ci verify` to check for dep graph drift.
# shorebird_ci-managed: dynamic
name: Shorebird CI

$_concurrencyBlock
on:
  pull_request:
    branches:
      - main
  # Checks run on the queue's own temp branch, not the PR. Without this
  # trigger the required contexts never report there and the queue
  # ejects every PR at the timeout. The run tests the packages the PR
  # changed against the main it would land on, earlier queued PRs
  # included, so two PRs that pass alone but break main together fail
  # here instead of after they land.
  merge_group:
    types: [checks_requested]
${_pushTrigger(testPushes: testPushes, explain: true)}  # Manual dispatch runs CI against all packages, bypassing the
  # affected-packages diff. Useful when you want to force a full re-check.
  workflow_dispatch:

$_readOnlyPermissionsBlock
jobs:
''');

    _writeSetupJob(
      buffer,
      hasDart: hasDart,
      hasFlutter: hasFlutter,
      hasSubmodules: repository.hasSubmodules,
    );

    if (hasDart) {
      _writeCiJob(
        buffer,
        jobId: 'dart_ci',
        hasBlocLint: _anyDependsOnBlocLint(
          repository.packages,
          isFlutter: false,
        ),
        hasSubmodules: repository.hasSubmodules,
        fatalInfos: fatalInfos,
        outputKey: 'dart_packages',
        sdk: 'dart',
        hasCodecov: repository.hasCodecov,
        codecovTokenSecret: codecovTokenSecret,
      );
    }

    if (hasFlutter) {
      _writeCiJob(
        buffer,
        jobId: 'flutter_ci',
        hasBlocLint: _anyDependsOnBlocLint(
          repository.packages,
          isFlutter: true,
        ),
        hasSubmodules: repository.hasSubmodules,
        fatalInfos: fatalInfos,
        outputKey: 'flutter_packages',
        sdk: 'flutter',
        hasCodecov: repository.hasCodecov,
        codecovTokenSecret: codecovTokenSecret,
      );
    }

    if (repository.cspellConfig != null) {
      _writeCspellJob(buffer, repository);
    }
    _writeZizmorJob(buffer);

    if (emitRequiredJob) {
      final needs = <String>[
        'setup',
        if (hasDart) 'dart_ci',
        if (hasFlutter) 'flutter_ci',
        if (repository.cspellConfig != null) 'cspell',
        'zizmor',
      ];
      _writeRequiredJob(buffer, needs);
    }

    return buffer.toString();
  }

  void _writeSetupJob(
    StringBuffer buffer, {
    required bool hasDart,
    required bool hasFlutter,
    required bool hasSubmodules,
  }) {
    buffer.write('''
  setup:
    runs-on: ubuntu-latest
    outputs:
''');
    if (hasDart) {
      buffer.writeln(
        r'      dart_packages: ${{ steps.affected.outputs.dart_packages }}',
      );
    }
    if (hasFlutter) {
      buffer.writeln(
        '      flutter_packages: '
        r'${{ steps.affected.outputs.flutter_packages }}',
      );
    }

    buffer
      ..write('''
    steps:
      - uses: $checkoutAction
        with:
${hasSubmodules ? '          submodules: recursive\n' : ''}          # affected_packages diffs against origin/main (or, on a push,
          # the commit before it), which isn't in the default shallow
          # checkout. Full history is needed for the diff to resolve.
          fetch-depth: 0
          persist-credentials: false
      - uses: $setupDartAction
''')
      ..writeln(
        '      - run: dart pub global activate shorebird_ci $packageVersion',
      )
      ..write(r'''
      # Verify first so we fail fast if CI coverage is broken and
      # don't waste time computing affected packages.
      - name: Verify CI coverage
        run: shorebird_ci verify
      - id: affected
        env:
          # The commit main was at before this push. A push has already
          # moved origin/main to HEAD, so diffing against origin/main (the
          # default --base) finds nothing and tests nothing.
          BEFORE: ${{ github.event.before }}
          # The main a merge-queue entry is built on, earlier entries
          # included. origin/main can trail it, and diffing against
          # that would also test the packages earlier entries changed.
          MERGE_BASE: ${{ github.event.merge_group.base_sha }}
        run: |
          case "${{ github.event_name }}" in
            workflow_dispatch)
              echo "::notice::Manual dispatch: running CI against all packages."
              EXTRA_ARGS=--all
              ;;
            push)
              # All zeros on a new branch; not in the clone after a force push.
              if [[ "$BEFORE" =~ ^0+$ ]] || ! git cat-file -e "$BEFORE^{commit}" 2>/dev/null; then
                echo "::notice::No previous commit to diff this push against: running CI against all packages."
                EXTRA_ARGS=--all
              else
                EXTRA_ARGS="--base $BEFORE"
              fi
              ;;
            merge_group)
              EXTRA_ARGS="--base $MERGE_BASE"
              ;;
            *)
              EXTRA_ARGS=
              ;;
          esac
''');
    if (hasDart) {
      buffer.write(r'''
          DART=$(shorebird_ci affected_packages --sdk dart $EXTRA_ARGS)
          echo "dart_packages=$DART" >> $GITHUB_OUTPUT
''');
    }
    if (hasFlutter) {
      buffer.write(r'''
          FLUTTER=$(shorebird_ci affected_packages --sdk flutter $EXTRA_ARGS)
          echo "flutter_packages=$FLUTTER" >> $GITHUB_OUTPUT
''');
    }
    // Friendly notice when the diff path yields nothing, e.g. a change
    // that touches no package. Points users at the manual-dispatch button
    // so the green check has context.
    final emptyChecks = <String>[
      if (hasDart) r'"$DART" == "[]"',
      if (hasFlutter) r'"$FLUTTER" == "[]"',
    ].join(' && ');
    buffer
      ..write('''
          if [[ "\${{ github.event_name }}" != "workflow_dispatch" ]] && [[ $emptyChecks ]]; then
            echo "::notice::No affected packages in this change. Click 'Run workflow' in the Actions tab to run CI against all packages."
          fi
''')
      ..writeln();
  }

  void _writeCiJob(
    StringBuffer buffer, {
    required String jobId,
    required bool hasBlocLint,
    required bool hasSubmodules,
    required bool fatalInfos,
    required String outputKey,
    required String sdk,
    required bool hasCodecov,
    required String? codecovTokenSecret,
  }) {
    final isFlutter = sdk == 'flutter';
    final executable = isFlutter ? 'flutter' : 'dart';

    buffer
      ..write(
        _ciJobHeader(
          jobId: jobId,
          outputKey: outputKey,
          hasSubmodules: hasSubmodules,
        ),
      )
      ..write(_sdkSetupStep(isFlutter: isFlutter))
      ..write(hasBlocLint ? _blocToolsSetupStep : '')
      ..write(_installDependenciesStep(executable: executable))
      ..write(
        _formatAndAnalyzeSteps(executable: executable, fatalInfos: fatalInfos),
      )
      ..write(hasBlocLint ? _blocLintStep : '')
      ..write(
        _testStep(
          isFlutter: isFlutter,
          hasCodecov: hasCodecov,
          executable: executable,
        ),
      );

    if (isFlutter) buffer.write(_integrationTestsStep);
    if (hasCodecov) {
      buffer.write(_codecovUploadStep(codecovTokenSecret: codecovTokenSecret));
    }

    buffer.writeln();
  }

  // The job header up through the shared `actions/checkout` step.
  String _ciJobHeader({
    required String jobId,
    required String outputKey,
    required bool hasSubmodules,
  }) {
    return '''
  $jobId:
    needs: setup
    if: needs.setup.outputs.$outputKey != '[]'
    runs-on: ubuntu-latest
    strategy:
      fail-fast: false
      matrix:
        include: \${{ fromJSON(needs.setup.outputs.$outputKey) }}
    name: \${{ matrix.name }}
    defaults:
      run:
        working-directory: \${{ matrix.path }}
    steps:
${_checkoutStep(hasSubmodules: hasSubmodules)}''';
  }

  String _sdkSetupStep({required bool isFlutter}) {
    if (!isFlutter) return '      - uses: $setupDartAction\n';
    return _flutterSetupStep(source: 'matrix');
  }

  /// Installs Shorebird's Flutter at `<source>.flutter_version` (the
  /// Flutter the Shorebird CLI builds with when it's empty) with
  /// shorebirdtech/setup-shorebird, which puts `flutter`, `dart` and the
  /// pub cache's `bin` on PATH.
  ///
  /// setup-shorebird pins every action it calls by commit SHA, so a repo
  /// that requires SHA-pinned actions (nested ones included) can run it,
  /// which `subosito/flutter-action` (`actions/cache` by tag) couldn't.
  static String _flutterSetupStep({required String source}) =>
      '''
      - name: Setup Flutter
        uses: $setupShorebirdAction
        with:
          flutter-version: \${{ $source.flutter_version || 'latest' }}
''';

  static const _blocToolsSetupStep =
      '''
      - name: Setup Bloc Tools
        if: matrix.has_bloc_lint == true
        run: dart pub global activate bloc_tools $_blocToolsVersion
''';

  String _installDependenciesStep({required String executable}) {
    return '''
      - name: Install Dependencies
        env:
          SUBPACKAGES: \${{ matrix.subpackages }}
        run: |
          $executable pub get --no-example
          for sub in \$SUBPACKAGES; do
            $executable pub get --no-example -C "\$sub"
          done
''';
  }

  String _formatAndAnalyzeSteps({
    required String executable,
    required bool fatalInfos,
  }) {
    // `dart analyze` defaults `--fatal-warnings` to on, so passing it is a
    // no-op today. Emitting it explicitly documents intent and keeps the
    // generated workflow correct if the SDK default ever flips.
    // `flutter analyze` already defaults `--fatal-warnings` to on with no
    // CLI flag, so it doesn't need the same treatment unless `--fatal-infos`
    // is requested.
    final analyzeCmd = executable == 'dart'
        ? 'dart analyze ${fatalInfos ? '--fatal-infos' : '--fatal-warnings'} .'
        : '$executable analyze ${fatalInfos ? '--fatal-infos ' : ''}.';
    return '''
      - run: dart format --set-exit-if-changed .
      - run: $analyzeCmd
''';
  }

  static const _blocLintStep = '''
      - name: Bloc Lint
        if: matrix.has_bloc_lint == true
        run: bloc lint .
''';

  String _testStep({
    required bool isFlutter,
    required bool hasCodecov,
    required String executable,
  }) {
    if (!hasCodecov) return '      - run: $executable test\n';
    if (isFlutter) return '      - run: flutter test --coverage\n';
    return r'''
      - name: Run Tests
        # Pinned until https://github.com/dart-lang/tools/issues/2667 is fixed.
        run: |
          dart pub global activate coverage 1.15.1 && \
          dart test --coverage=coverage && \
          dart pub global run coverage:format_coverage --lcov --in=coverage --out=coverage/lcov.info --report-on=lib --check-ignore
''';
  }

  static const _integrationTestsStep = '''
      - name: Integration Tests
        if: matrix.has_integration_tests == true
$_integrationTestsRun''';

  // The `run:` of the Integration Tests step, shared by both styles.
  // `flutter test integration_test` needs a device, and on a hosted
  // runner the only one is the desktop of the runner's OS, which the
  // package can build only if it has that platform's directory, so a
  // leg whose OS has none skips the step with a notice. The Linux
  // desktop also needs GTK's dev packages, which `ubuntu-latest`
  // lacks, and a display, which `xvfb-run` provides.
  static const _integrationTestsRun = r'''
        run: |
          case "$RUNNER_OS" in
            Linux) platform=linux ;;
            macOS) platform=macos ;;
            Windows) platform=windows ;;
            *) platform= ;;
          esac
          if [ -z "$platform" ]; then
            echo "::notice::Skipping integration tests: Flutter has no desktop device on a $RUNNER_OS runner."
            exit 0
          fi
          if [ ! -d "$platform" ]; then
            echo "::notice::Skipping integration tests: the package has no $platform/ directory to build on this $RUNNER_OS runner."
            exit 0
          fi
          if [ "$platform" = linux ]; then
            sudo apt-get update
            sudo apt-get install -y clang cmake ninja-build pkg-config libgtk-3-dev xvfb
            xvfb-run -a flutter test integration_test -d linux
          else
            flutter test integration_test -d "$platform"
          fi
''';

  String _codecovUploadStep({required String? codecovTokenSecret}) {
    return '''
      - uses: $codecovAction
        with:
          flags: \${{ matrix.name }}
${_codecovTokenLine(codecovTokenSecret)}''';
  }

  /// Declares the Codecov token secret a reusable workflow is passed, or
  /// the empty string when no token secret is configured.
  static String _codecovSecretDeclaration(String? secret) {
    if (secret == null || secret.isEmpty) return '';
    return '''
    secrets:
      $secret:
        required: false
''';
  }

  /// Emits the `token:` line for a codecov-action `with:` block, or the
  /// empty string when no token secret is configured. Indented 10 spaces
  /// to match `flags:` peers in both static and dynamic templates.
  static String _codecovTokenLine(String? secret) {
    if (secret == null || secret.isEmpty) return '';
    return '          token: \${{ secrets.$secret }}\n';
  }

  static void _writeCspellJob(
    StringBuffer buffer,
    RepositoryDescription repository,
  ) {
    final configPath = posixRelative(
      repository.cspellConfig!.path,
      from: repository.root.path,
    );
    buffer
      ..write('''
  cspell:
    name: CSpell
    runs-on: ubuntu-latest
    # npx installs cspell's dependencies unpinned, so the job gets a
    # read-only token and checkout doesn't leave it in .git/config.
    permissions:
      contents: read
    steps:
      - uses: $checkoutAction
        with:
${repository.hasSubmodules ? '          submodules: recursive\n' : ''}          persist-credentials: false
      # .git/ is kept out of --dot because its hooks and object text are
      # machine-written, and no word list closes them.
      - run: npx --yes cspell@$_cspellVersion --config $configPath --no-progress --dot --exclude ".git/**" "**"
''')
      ..writeln();
  }

  /// Emits the `zizmor` job, which lints every workflow in
  /// `.github/workflows/` (and composite actions in `.github/actions/` when
  /// present) for GitHub Actions security mistakes.
  ///
  /// zizmor is installed from its GitHub release at [zizmorVersion],
  /// checked against [zizmorSha256], rather than through a third-party
  /// action. It runs `--offline` with a read-only token that checkout
  /// doesn't keep and no secrets, since zizmor's online audits would
  /// need a token.
  static void _writeZizmorJob(StringBuffer buffer) {
    String sha(String asset) => zizmorSha256[asset]!;
    const x64 = 'zizmor-x86_64-unknown-linux-gnu.tar.gz';
    const arm64 = 'zizmor-aarch64-unknown-linux-gnu.tar.gz';
    buffer
      ..write('''
  zizmor:
    name: zizmor
    runs-on: ubuntu-latest
    # Lints .github/workflows (and .github/actions when present) for
    # GitHub Actions security mistakes: https://docs.zizmor.sh/audits/
    permissions:
      contents: read
    steps:
      - uses: $checkoutAction
        with:
          persist-credentials: false
      - name: Install zizmor
        run: |
          set -euo pipefail
          case "\$RUNNER_ARCH" in
            X64) asset=$x64 sha=${sha(x64)} ;;
            ARM64) asset=$arm64 sha=${sha(arm64)} ;;
            *) echo "::error::No zizmor release for Linux \$RUNNER_ARCH"; exit 1 ;;
          esac
          curl -fsSL --retry 5 -o "\$RUNNER_TEMP/\$asset" "${zizmorAssetUrl(r'$asset')}"
          echo "\$sha  \$RUNNER_TEMP/\$asset" | sha256sum -c -
          mkdir -p "\$RUNNER_TEMP/zizmor"
          tar -xzf "\$RUNNER_TEMP/\$asset" -C "\$RUNNER_TEMP/zizmor"
          echo "\$RUNNER_TEMP/zizmor" >> "\$GITHUB_PATH"
      - name: Lint workflows
        run: |
          args=(${zizmorArgs.join(' ')})
          if [ -d .github/actions ]; then
            args+=(.github/actions)
          fi
          zizmor "\${args[@]}"
''')
      ..writeln();
  }

  /// Emits an aggregator job that depends on every other job in the
  /// workflow. Designed as the single check to require in branch
  /// protection: per-package jobs only run on touched paths, so we
  /// need a job that succeeds when its dependencies are either
  /// `success` or `skipped`, and fails on `failure` or `cancelled`.
  ///
  /// `!cancelled()`, not `always()`: a superseded PR run is cancelled by
  /// the workflow's `concurrency` block, and `always()` would keep this job
  /// alive through that and report `required` red on the stale commit. A
  /// skipped required check reports success, the right answer for a run
  /// nothing is waiting on.
  static void _writeRequiredJob(StringBuffer buffer, List<String> needs) {
    buffer
      ..writeln('  required:')
      ..writeln('    name: required')
      ..writeln(r'    if: ${{ !cancelled() }}')
      ..writeln('    needs:');
    for (final need in needs) {
      buffer.writeln('      - $need');
    }
    buffer
      ..write(r'''
    runs-on: ubuntu-latest
    steps:
      - name: Check required jobs
        run: |
          if [[ "${{ contains(needs.*.result, 'failure') || contains(needs.*.result, 'cancelled') }}" == "true" ]]; then
            echo "One or more required jobs failed or were cancelled."
            exit 1
          fi
          echo "All required jobs passed (or were skipped because nothing changed)."
''')
      ..writeln();
  }
}

/// The files `generate --style static` writes for [repository], keyed by
/// repo-relative path: the orchestrator at [outputPath] plus a reusable
/// workflow per SDK the repository uses.
///
/// `verify` calls this to rebuild them and compare, which is the only
/// check that a regeneration would leave the checked-in copies alone.
Map<String, String> buildStaticWorkflowFiles(
  RepositoryDescription repository, {
  required String outputPath,
  required String? codecovTokenSecret,
  required bool emitRequiredJob,
  required bool fatalInfos,
  required bool testPushes,
  required List<PackageDescription> packages,
  required Map<PackageDescription, String> slugs,
}) => GenerateCommand._buildStaticFiles(
  repository,
  outputPath: outputPath,
  codecovTokenSecret: codecovTokenSecret,
  emitRequiredJob: emitRequiredJob,
  fatalInfos: fatalInfos,
  testPushes: testPushes,
  packages: packages,
  slugs: slugs,
);

/// First line of every file `generate --style static` writes.
///
/// `verify` finds the generated workflows by it and rebuilds them, so a
/// hand edit to one of them fails the build rather than surviving until
/// the next regeneration silently drops it.
const staticWorkflowMarker = '# Generated by shorebird_ci --style static.';

/// Second and third lines of every workflow `generate` writes.
///
/// The generated `cspell` job checks `.github/` (it runs with `--dot`), and
/// these files hold words shorebird_ci wrote, not the repository: shell
/// (`esac`, `mktemp`, `pipefail`) and tool names (`zizmor`). Without it
/// every repository with a cspell config adds shorebird_ci's words to its
/// own word list. The directive comes first so cspell skips the reason too.
const _cspellDisable = '''
# cspell:disable
# shorebird_ci writes this file's words, so the cspell job skips it.
''';

/// The bloc_tools release `bloc lint` runs from. Only the package itself
/// is pinned: pub resolves its dependencies (bloc_lint among them) fresh
/// on each activate. Neither `generate` nor Dependabot bumps it; edit it
/// here.
const _blocToolsVersion = '0.1.0-dev.25';

/// The cspell release the `cspell` job runs with `ubuntu-latest`'s own
/// Node.js. As with [_blocToolsVersion], npx resolves its dependencies
/// (the dictionaries among them) fresh on each run, and it's bumped by
/// editing it here.
const _cspellVersion = '10.4.0';

/// The line a workflow generated with `test_pushes: false` carries in
/// place of its `push:` trigger, so the opt-out is written where the
/// trigger would be. `verify` reports it.
const pushTestsOffMarker =
    '# shorebird_ci: test_pushes: false. Pushes to main are not tested.';

/// The main workflow's `push:` trigger, or the comment that says the
/// repository opted out of it. [explain] adds a comment on what a push
/// run tests; the static orchestrator leaves it out, so a static
/// workflow generated before `test_pushes` existed doesn't drift.
String _pushTrigger({required bool testPushes, required bool explain}) {
  if (!testPushes) {
    return '''
  $pushTestsOffMarker
  # Each change is tested only on its pull request (and in the merge
  # queue, if the repository uses one), to save CI minutes.
''';
  }
  return '''
${explain ? '''
  # Tests what each push to main changed, against the commit main was at
  # before it: a merge's result, which its PR's own run never saw. With a
  # merge queue, that tree was already tested in the queue; set
  # `test_pushes: false` to skip testing it again.
''' : ''}  push:
    branches:
      - main
''';
}

/// Lets the static `changes` job look up the merge queue's run.
const _queuePassPermission = '''
      # The merge queue's run of this commit is looked up through the API.
      actions: read
''';

/// Sets `passed` on a push whose commit [workflowFile] already passed in
/// the merge queue. The filter step is skipped on it, which leaves every
/// package's output empty and so skips its job. The queue lands the commit
/// it tested, on every runner a push uses. A pull request's pass can't
/// stand in: it ran on Linux alone. Re-running the push run, or a failed
/// lookup, tests everything the push changed.
String _queuePassStep(String workflowFile) =>
    '''
      # The queue lands the exact commit it tested, so its pass counts for
      # the push. Only this branch's queue counts: another's tested a
      # different diff. Re-run all jobs to test the push anyway.
      - name: Look for a merge queue pass of this commit
        id: queue
        if: github.event_name == 'push' && github.run_attempt == 1
        env:
          GH_TOKEN: \${{ github.token }}
        run: |
          export GH_HOST="\${GITHUB_SERVER_URL#https://}"
          runs=\$(gh api "repos/\$GITHUB_REPOSITORY/actions/workflows/$workflowFile/runs?event=merge_group&head_sha=\$GITHUB_SHA&status=success" --jq '[.workflow_runs[] | select(.head_branch | startswith("gh-readonly-queue/" + env.GITHUB_REF_NAME + "/"))] | length') || runs=0
          if [ "\$runs" -gt 0 ]; then
            echo "::notice::The merge queue passed this commit, so its package tests are not run again."
            echo "passed=true" >> "\$GITHUB_OUTPUT"
          fi
''';

/// Emitted ahead of `on:` in the main workflow.
const _concurrencyBlock = r'''
# A new push to a PR cancels that PR's run still going on the older head.
# Other events (push to main, merge_group) group by run id, so they never
# cancel or queue behind each other.
concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: true
''';

/// Sets the workflow's `GITHUB_TOKEN` to read-only, whatever the repo's
/// default is: pub and test steps run third-party code. Reusable workflows
/// carry this too, so they stay read-only when a hand-written caller grants
/// more. A job that needs more declares its own `permissions:`, and a job in
/// a reusable workflow can't exceed what the calling job grants.
const _readOnlyPermissionsBlock = '''
permissions:
  contents: read
''';
