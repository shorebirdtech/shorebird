// Runs the checks CI runs on each workspace package, through
// packages/verify_cache, so a package whose inputs already passed, in any
// worktree, is not checked again. See tool/agent-verify.sh, which runs this.
//
// It imports only dart: libraries, so it starts without the workspace
// resolved, and resolves it itself.
import 'dart:convert';
import 'dart:io';

/// This script, relative to the root. It names the inner command, and is an
/// input of every package's key, so a change to how a package is checked
/// checks it again.
const _self = 'tool/agent_verify.dart';

/// Packages whose tests need a service a laptop does not run. CI starts it
/// (`needs_redis` in .github/workflows/shorebird_ci.yaml); here they get
/// format and analyze only.
const _testsNeedServices = {'packages/redis_client': 'a Redis server'};

const _usage = 'usage: tool/agent-verify.sh [--plan] [--force]';

Future<void> main(List<String> arguments) async {
  if (arguments case ['--package', final package]) {
    exitCode = await _checkPackage(package);
    return;
  }
  final rest = [...arguments];
  final force = rest.remove('--force');
  final plan = rest.remove('--plan');
  if (rest.isNotEmpty) {
    stderr
      ..writeln('error: agent-verify takes no paths, got ${rest.first}')
      ..writeln(_usage);
    exitCode = 2;
    return;
  }

  final packages = _workspacePackages();
  if (plan) {
    stdout.writeln('ci: shorebird_ci verify');
    for (final package in packages) {
      stdout.writeln('dart: $package');
    }
    return;
  }

  // `dart run verify_cache` needs the workspace resolved, and a fresh
  // worktree has not been.
  stdout.writeln('agent-verify: dart pub get');
  final resolve = await Process.start('dart', [
    'pub',
    'get',
  ], mode: ProcessStartMode.inheritStdio);
  if (await resolve.exitCode != 0) {
    stderr.writeln('error: dart pub get failed, so nothing was verified');
    exitCode = 3;
    return;
  }

  final failures = <String>[];
  // First, since it takes a second and its failure is otherwise buried
  // under the packages' output.
  final coverage = await _verifyCiCoverage();
  if (coverage == null) {
    exitCode = 3;
    return;
  }
  if (!coverage) failures.add('CI coverage (shorebird_ci verify)');

  final passed = force ? const <String>{} : await _passed(packages);
  for (final package in packages) {
    if (passed.contains(package)) {
      stdout.writeln('$package: already verified');
      continue;
    }
    stdout.writeln('$package: checking');
    final process = await Process.start('dart', [
      'run',
      'verify_cache',
      '--dart-package',
      package,
      ..._keyOptions,
      if (force) '--force',
      '--',
      ..._check(package),
    ], mode: ProcessStartMode.inheritStdio);
    if (await process.exitCode != 0) failures.add(package);
  }

  if (failures.isEmpty) {
    stdout.writeln(
      'agent-verify: CI coverage and all ${packages.length} packages passed',
    );
    return;
  }
  stdout.writeln('agent-verify: failed: ${failures.join(', ')}');
  exitCode = 1;
}

/// The workflow whose `changes` job runs `shorebird_ci verify`, and which
/// pins the shorebird_ci it runs.
const _ciWorkflow = '.github/workflows/shorebird_ci.yaml';

/// Runs `shorebird_ci verify`, the "Verify CI coverage" step of
/// [_ciWorkflow]: that every package's path filter, in every workflow, holds
/// the files its tests read. True when it passed, false when it failed, null
/// when it could not run.
///
/// It runs the shorebird_ci release the workflow pins, not
/// packages/shorebird_ci, which may be ahead of it and judge differently. That
/// release is activated into its own pub cache, once per version for every
/// worktree, so the caller's global packages are left alone. Not cached
/// through verify_cache: it reads every pubspec and workflow, and takes a
/// second.
Future<bool?> _verifyCiCoverage() async {
  final pin = RegExp(
    r'dart pub global activate shorebird_ci ([\w.+-]+)',
  ).firstMatch(File(_ciWorkflow).readAsStringSync())?.group(1);
  if (pin == null) {
    stderr.writeln(
      'error: $_ciWorkflow no longer runs '
      '`dart pub global activate shorebird_ci <version>`, so agent-verify '
      'cannot tell which shorebird_ci CI verifies with; update '
      '_verifyCiCoverage in $_self',
    );
    return null;
  }
  // As tool/find_dart.sh: an empty variable counts as unset.
  String? env(String name) => switch (Platform.environment[name]) {
    final value? when value.isNotEmpty => value,
    _ => null,
  };
  final home = env('HOME');
  final cacheHome =
      env('XDG_CACHE_HOME') ?? (home == null ? null : '$home/.cache');
  if (cacheHome == null) {
    stderr.writeln(
      'error: neither XDG_CACHE_HOME nor HOME is set, so there is nowhere '
      'to activate shorebird_ci $pin',
    );
    return null;
  }
  final pubCache = '$cacheHome/shorebird-ci/$pin';
  final environment = {'PUB_CACHE': pubCache};
  Directory(pubCache).createSync(recursive: true);
  // Held while it runs too: `pub global run` builds the snapshot again when
  // the Dart changed, and two worktrees must not write it at once.
  final lock = File('$pubCache.lock').openSync(mode: FileMode.write);
  try {
    try {
      lock.lockSync(FileLock.exclusive);
    } on FileSystemException {
      stdout.writeln(
        'agent-verify: waiting for another worktree using $pubCache',
      );
      lock.lockSync(FileLock.blockingExclusive);
    }
    // The marker is written only once activation finished; the package
    // directory is checked too, in case it was deleted since.
    final activated = File('$pubCache/.activated');
    if (!activated.existsSync() ||
        !Directory('$pubCache/global_packages/shorebird_ci').existsSync()) {
      stdout.writeln('agent-verify: activating shorebird_ci $pin');
      final activate = await Process.run('dart', [
        'pub',
        'global',
        'activate',
        'shorebird_ci',
        pin,
      ], environment: environment);
      if (activate.exitCode != 0) {
        stdout.write(activate.stdout);
        stderr
          ..write(activate.stderr)
          ..writeln(
            'error: could not activate shorebird_ci $pin into $pubCache, '
            'so nothing was verified',
          );
        return null;
      }
      activated.writeAsStringSync('$pin\n');
    }
    stdout.writeln('agent-verify: shorebird_ci $pin verify');
    final verify = await Process.start(
      'dart',
      ['pub', 'global', 'run', 'shorebird_ci', 'verify'],
      environment: environment,
      mode: ProcessStartMode.inheritStdio,
    );
    // shorebird_ci verify exits 1 when coverage is wrong. Anything else
    // nonzero is pub or shorebird_ci failing to run (65 no active package,
    // 69 a package it could not fetch, 64 usage), which is not a verdict.
    switch (await verify.exitCode) {
      case 0:
        return true;
      case 1:
        return false;
      case final code:
        stderr.writeln(
          'error: shorebird_ci $pin verify could not run (exit $code); '
          'deleting $pubCache makes the next run activate it again',
        );
        return null;
    }
  } finally {
    lock.closeSync();
  }
}

const _keyOptions = ['--input', _self, '--tool', 'dart'];

List<String> _check(String package) => ['dart', _self, '--package', package];

/// Which of [packages] already passed, asked of verify_cache in one process
/// rather than a `dart run` per package. Empty when the lookup fails, so each
/// package's own run finds its pass.
Future<Set<String>> _passed(List<String> packages) async {
  final result = await Process.run('dart', [
    'run',
    'verify_cache',
    '--lookup',
    for (final package in packages) ...['--dart-package', package],
    ..._keyOptions,
    '--',
    ..._check('{}'),
  ]);
  if (result.exitCode != 0) return const {};
  // The list is the last line; `dart run` may say it built the tool first.
  final last = (result.stdout as String).trim().split('\n').last;
  try {
    final decoded = jsonDecode(last);
    if (decoded is List) return {...decoded.whereType<String>()};
  } on FormatException {
    // Not the list, so nothing is taken as passed.
  }
  return const {};
}

/// Format, analyze and test of [package], as
/// .github/workflows/_shorebird_ci_dart.yaml runs them, less coverage.
Future<int> _checkPackage(String package) async {
  final failed = <String>[];
  Future<void> check(String what, List<String> arguments) async {
    stdout.writeln('$package: $what');
    final process = await Process.start(
      'dart',
      arguments,
      workingDirectory: package,
      mode: ProcessStartMode.inheritStdio,
    );
    if (await process.exitCode != 0) failed.add(what);
  }

  // `-o none` because dart format otherwise writes in place, and the tree it
  // reformatted would then pass. Its output is read for the files it would
  // change, so a failure can say the command that fixes them.
  stdout.writeln('$package: format');
  final format = await Process.run('dart', [
    'format',
    '-o',
    'none',
    '--set-exit-if-changed',
    '.',
  ], workingDirectory: package);
  stdout.write(format.stdout);
  stderr.write(format.stderr);
  String? formatFix;
  if (format.exitCode != 0) {
    failed.add('format');
    // 1 is only "would change files"; 65 is a file that does not parse, and
    // formatting the others would not make the step pass.
    if (format.exitCode == 1) {
      formatFix = _formatFix(package, format.stdout as String);
    }
  }
  await check('analyze', ['analyze', '--fatal-infos', '.']);
  final service = _testsNeedServices[package];
  if (service != null) {
    stdout.writeln('$package: tests need $service, which CI starts; skipped');
  } else if (Directory('$package/test').existsSync()) {
    await check('test', ['test', '-j', '4']);
  }
  if (failed.isEmpty) return 0;
  stdout.writeln('$package: failed ${failed.join(', ')}');
  // Here rather than after the format step, beside the line saying it failed
  // and past the test output.
  if (formatFix != null) {
    stdout.writeln('$package: to fix format, run $formatFix');
  }
  return 1;
}

/// The command, runnable from any directory, that formats the files
/// [output] of `dart format` in [package] says it would change, with the
/// Dart running this script: a Dart of another version formats differently,
/// and `dart` on the caller's PATH may be that one. Null when [output] names
/// no file, as when format failed for another reason.
String? _formatFix(String package, String output) {
  final files = [
    for (final line in const LineSplitter().convert(output))
      if (line.startsWith('Changed '))
        File('$package/${line.substring(8)}').absolute.path,
  ];
  if (files.isEmpty) return null;
  return [
    Platform.resolvedExecutable,
    'format',
    ...files,
  ].map(_quote).join(' ');
}

/// [word] as one shell word.
String _quote(String word) => RegExp(r'^[\w@%+=:,./-]+$').hasMatch(word)
    ? word
    : "'${word.replaceAll("'", r"'\''")}'";

/// The workspace list in the root pubspec, which is the set CI checks. Read
/// by hand, because package:yaml is not resolved before `dart pub get`. The
/// list runs to the next top-level key; blank and comment lines in it are
/// skipped.
List<String> _workspacePackages() {
  final lines = File('pubspec.yaml').readAsLinesSync();
  final start = lines.indexOf('workspace:');
  if (start < 0) return const [];
  final list = lines
      .skip(start + 1)
      .takeWhile((line) => line.isEmpty || line.startsWith(RegExp('[ #]')));
  return [
    for (final line in list)
      if (line.trim() case final item when item.startsWith('- '))
        item.substring(2).split('#').first.trim(),
  ];
}
