import 'dart:convert';
import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:shorebird_ci/src/affected_packages.dart';
import 'package:shorebird_ci/src/commands/repo_root_option.dart';
import 'package:shorebird_ci/src/git.dart';

/// Lists packages affected by changes between two git refs.
///
/// Outputs a JSON array of objects designed to be consumed by GitHub
/// Actions `fromJSON()` in a `matrix.include` strategy. Each entry
/// has this shape:
///
/// ```json
/// {
///   "name": "foo",
///   "path": "packages/foo",
///   "sdk": "dart",
///   "flutter_version": "",
///   "has_bloc_lint": false,
///   "has_integration_tests": false,
///   "subpackages": "example example/nested"
/// }
/// ```
class AffectedPackagesCommand extends Command<int> with RepoRootOption {
  /// Creates an [AffectedPackagesCommand]. [workingDirectory] is where
  /// `--repo-root` is discovered from when not passed; null means the
  /// process's working directory.
  AffectedPackagesCommand({String? workingDirectory}) {
    this.workingDirectory = workingDirectory;
    addRepoRootOption();
    argParser
      ..addOption(
        'base',
        help: 'Base git ref to compare against.',
        defaultsTo: 'origin/main',
      )
      ..addOption(
        'head',
        help: 'Head git ref to compare.',
        defaultsTo: 'HEAD',
      )
      ..addOption(
        'sdk',
        help: 'Filter by SDK type.',
        allowed: ['dart', 'flutter'],
      )
      ..addFlag(
        'all',
        help: 'List all packages, not just affected ones.',
      );
  }

  @override
  String get name => 'affected_packages';

  @override
  String get description => 'List packages affected by changes';

  @override
  Future<int> run() async {
    final baseRef = argResults!['base'] as String;
    final headRef = argResults!['head'] as String;
    final all = argResults!.flag('all');
    final List<Map<String, Object?>> result;
    try {
      result = affectedPackagesMetadata(
        repoRoot: Directory(repoRoot),
        baseRef: baseRef,
        headRef: headRef,
        sdkFilter: argResults!['sdk'] as String?,
        all: all,
      );
    } on ProcessException catch (e) {
      stderr.writeln(_friendlyGitError(e));
      return 1;
    }
    if (!all) _warnIfSameCommit(baseRef: baseRef, headRef: headRef);

    if (result.isEmpty) {
      // Distinguish "no packages in repo" from "no affected packages".
      // We can't tell from here without re-analyzing, so just output [].
      stdout.writeln('[]');
      return 0;
    }

    stdout.writeln(jsonEncode(result));
    return 0;
  }

  /// An empty diff because base and head are one commit is almost never
  /// what the caller meant: on a push to main, origin/main is already
  /// HEAD, so nothing would be tested. Say so on stderr, where a CI log
  /// shows it and the JSON on stdout stays clean.
  void _warnIfSameCommit({required String baseRef, required String headRef}) {
    const git = Git();
    final base = git.resolveCommit(ref: baseRef, workingDirectory: repoRoot);
    final head = git.resolveCommit(ref: headRef, workingDirectory: repoRoot);
    if (base == null || base != head) return;
    stderr.writeln(
      'warning: --base $baseRef and --head $headRef are the same commit '
      '($base), so no package is affected. On a push, pass --base with '
      'the commit before the push (github.event.before), or --all.',
    );
  }

  String _friendlyGitError(ProcessException e) {
    final message = e.message.toLowerCase();
    if (message.contains('not a git repository')) {
      return 'Not in a git repository. Run from inside a git checkout, or '
          'pass --repo-root <path> to a git repo.';
    }
    if (message.contains('could not access') ||
        message.contains('bad revision') ||
        message.contains('unknown revision')) {
      final base = argResults!['base'] as String;
      return 'Base ref "$base" not found. Pass --base <ref> with a ref '
          'that exists locally, or fetch the missing ref '
          '(e.g. `git fetch origin main`).';
    }
    return 'git failed: ${e.message.trim()}'; // coverage:ignore-line
  }
}
