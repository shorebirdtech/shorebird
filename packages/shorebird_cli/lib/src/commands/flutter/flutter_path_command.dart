import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:pub_semver/pub_semver.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/cache_pruning.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/flutter_pin.dart';
import 'package:shorebird_cli/src/flutter_pin_cache.dart';
import 'package:shorebird_cli/src/flutter_version_constraints.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';

/// {@template flutter_path_command}
/// `shorebird flutter path`
/// Print the directory of an installed Shorebird Flutter.
///
/// Scripts, IDE configs and CI actions (setup-shorebird) read the path from
/// here rather than building it from the cache layout, which is Shorebird's
/// to change. Only the path goes to stdout, so `$(shorebird flutter path)`
/// captures nothing else.
///
/// The Flutter is `--flutter-version`, else the project's pin
/// (`flutter_version` in the nearest checked-in shorebird.yaml, as
/// `shorebird release` reads it), else the CLI's own.
///
/// It installs nothing unless asked: a Flutter that is not installed is an
/// error naming the `shorebird flutter precache` command that installs it, so
/// a script never waits on a download it didn't ask for. The hidden
/// `--install` flag, which the `flutter` and `dart` shims in `bin/` pass,
/// resolves and installs it first, as `shorebird release` does.
/// It does record the install as used, as a build would: the caller is about
/// to build with it, and an install that goes unused for long enough is
/// pruned after the next command, this one included unless it ran with
/// `--install`, which skips pruning and the update check to stay fast.
///
/// With `--install`, it also records the revision the pin resolved to in the
/// pin cache ([writeFlutterPinCacheEntry]), from which the shims run that
/// Flutter directly, without this command, until the entry expires.
///
/// The hidden `--upgrade-check` flag, which the `flutter` shim passes for
/// `flutter upgrade` in a pinned project, prints two lines in place of a
/// directory: the version the pin resolves to after fetching Flutter's refs,
/// and the newest version Shorebird serves.
/// {@endtemplate}
class FlutterPathCommand extends ShorebirdCommand {
  /// {@macro flutter_path_command}
  FlutterPathCommand() {
    argParser
      ..addOption(
        'flutter-version',
        help: '''
The Flutter version (e.g: 3.16.3), major.minor prefix (e.g. 3.38) or commit
hash whose directory to print. Defaults to flutter_version in the nearest
shorebird.yaml, then the version this Shorebird uses when building with
--flutter-version=latest.''',
      )
      // For the flutter and dart shims in bin/, which run whatever Flutter
      // this prints.
      ..addFlag(
        'install',
        hide: true,
        negatable: false,
        help: 'Resolve and install the Flutter before printing its directory.',
      )
      ..addFlag(
        'download-token',
        hide: true,
        negatable: false,
        help:
            'With --install, print the token a gated Flutter downloads with '
            'on a second line, if there is one.',
      )
      // For `flutter upgrade` through the flutter shim in a pinned project.
      ..addFlag(
        'upgrade-check',
        hide: true,
        negatable: false,
        help:
            'Print the version the pin resolves to and the newest version '
            'Shorebird serves, one per line, instead of a directory.',
      );
  }

  @override
  String get description =>
      'Print the directory of an installed Shorebird Flutter.\n\n'
      '${ShorebirdCommand.jsonHint('shorebird flutter path --json')}';

  @override
  String get name => 'path';

  @override
  bool get reservesStdout => true;

  // It reports a missing Flutter instead of installing it, or with
  // --install installs the one it prints.
  @override
  bool get usesPinnedFlutter => false;

  // The shims pass --install before every flutter and dart call, which
  // can't wait on the update check's git fetch nor print its notice.
  // Pruning waits for the next other command. `flutter upgrade` passes
  // --upgrade-check, for which the same holds.
  @override
  bool get runsUpkeep =>
      results['install'] != true && results['upgrade-check'] != true;

  @override
  Future<int> run() {
    final output = isJsonMode
        ? read(jsonSinkRef, orElse: () => stdout)
        : stdout;
    return runWithStdoutOnStderr(
      () => runScoped(
        () => _run(output),
        values: {jsonSinkRef.overrideWith(() => output)},
      ),
    );
  }

  Future<int> _run(IOSink output) async {
    // `shorebird flutter path 3.38.5` would otherwise print the pinned
    // Flutter's directory, and a script would build with the wrong Flutter.
    if (results.rest.isNotEmpty) {
      return reportError(
        message: 'shorebird flutter path takes no arguments.',
        hint:
            'Pass a version with --flutter-version, e.g. '
            '--flutter-version=${results.rest.first}',
      );
    }

    final flag = results['flutter-version'] as String?;
    // These ask a project's Flutter for its version, and the system or fvm
    // Flutter is not Shorebird's to report.
    if (flag == 'system' || flag == 'fvm') {
      return reportError(
        message:
            '--flutter-version=$flag is not supported by '
            'shorebird flutter path.',
        hint: 'Pass the Flutter version itself, e.g. --flutter-version=3.38.5',
      );
    }

    final FlutterPin? pin;
    try {
      // From the working directory, as the shims look for it.
      pin = findFlutterPin(cwd: Directory.current, flag: flag);
    } on FlutterPinFormatException catch (error) {
      return reportError(
        message: error.message,
        code: JsonErrorCode.preconditionFailed,
        exitCode: ExitCode.config.code,
      );
    } on FileSystemException catch (error) {
      // The shims run this for every flutter and dart call in the project,
      // so name the file rather than throw.
      final reason = error.osError?.message ?? error.message;
      return reportError(
        message: "Couldn't read ${error.path ?? 'shorebird.yaml'}: $reason",
        hint: 'Make it readable, as UTF-8 text.',
        code: JsonErrorCode.preconditionFailed,
        exitCode: ExitCode.config.code,
      );
    }
    if (pin != null && pin.source != FlutterPinSource.flag) {
      if (pin.formatError case final error?) {
        return reportError(
          message: '$error (${pin.sourceDescription})',
          hint: 'Run: shorebird flutter versions list',
          code: JsonErrorCode.preconditionFailed,
          exitCode: ExitCode.config.code,
        );
      }
    }
    if (results['upgrade-check'] == true) {
      return _upgradeCheck(pin, output);
    }
    final install = results['install'] as bool;

    final fromYaml = pin != null && pin.source != FlutterPinSource.flag
        ? ' (${pin.sourceDescription})'
        : '';

    final String revision;
    // What `shorebird flutter precache --flutter-version` takes, or null for
    // the CLI's own Flutter.
    String? version;
    var label = "Shorebird's Flutter";
    if (pin == null || pin.value == 'latest') {
      revision = shorebirdEnv.flutterRevision;
    } else {
      label = 'Flutter ${pin.value}$fromYaml';
      ({String version, String revision})? resolved;
      try {
        resolved = await _resolve(pin, install: install);
      } on Exception catch (error) {
        logger.detail('Unable to resolve Flutter ${pin.value}: $error');
      }
      if (resolved == null) {
        if (install) {
          return reportError(
            message: '$label is not available to Shorebird.',
            hint: 'Run: shorebird flutter versions list',
            code: JsonErrorCode.preconditionFailed,
            exitCode: ExitCode.software.code,
          );
        }
        return reportError(
          message: '$label is not installed.',
          // precache takes a full version, not a prefix.
          hint: pin.isPrefix
              ? 'Run: shorebird flutter versions list'
              : 'Run: ${_precacheCommand(pin.value)}\n'
                    'shorebird flutter versions list shows the versions '
                    'Shorebird has.',
          code: JsonErrorCode.preconditionFailed,
          exitCode: ExitCode.unavailable.code,
        );
      }
      version = resolved.version;
      revision = resolved.revision;
    }

    if (install) {
      try {
        await shorebirdFlutter.installRevision(revision: revision);
        // The shim's `flutter build apk` of an app with a plugin that
        // references flutter.jar needs it. No pub get: the shim runs before
        // whatever command the user asked for.
        await shorebirdFlutter.ensureLegacyFlutterJarArtifacts(
          revision: revision,
          runPubGet: false,
        );
      } on CommandError catch (error) {
        // Reported here, not by the runner: only the path may go to stdout.
        return reportError(
          message: error.message,
          hint: error.hint,
          code: error.code,
          exitCode: error.exitCode,
        );
      } on Exception {
        // installRevision has already said what failed.
        return ExitCode.software.code;
      }
      // So the shims run this Flutter for the pin without starting the CLI.
      // Not a gated one: each run needs a token, which the CLI gets.
      if (pin != null && !flutterDownloadAccess.isGated(revision)) {
        writeFlutterPinCacheEntry(pin: pin, revision: revision);
      }
    } else if (!shorebirdFlutter.isInstalled(revision: revision)) {
      return reportError(
        message: '$label is not installed.',
        hint: 'Run: ${_precacheCommand(version)}',
        code: JsonErrorCode.preconditionFailed,
        exitCode: ExitCode.unavailable.code,
      );
    }

    final directory = shorebirdFlutter.installDirectory(revision: revision);
    markUsed(directory);
    final path = directory.path;
    if (isJsonMode) {
      emitJsonSuccess({'path': path, 'revision': revision});
    } else {
      output.writeln(path);
      if (install && results['download-token'] == true) {
        // Read outside the override: inside it, shorebirdEnv is the override.
        final targetEnv = shorebirdEnv.copyWith(
          flutterRevisionOverride: revision,
        );
        final token = runScoped(
          () => flutterDownloadAccess.token,
          values: {shorebirdEnvRef.overrideWith(() => targetEnv)},
        );
        // Straight to stdout: LoggingStdout copies what it writes to the
        // CLI's log file.
        if (token != null) {
          (output is LoggingStdout ? output.baseStdOut : output).writeln(token);
        }
      }
    }
    return ExitCode.success.code;
  }

  /// Prints the version [pin] resolves to and the newest version Shorebird
  /// serves, one per line, after fetching Flutter's refs.
  Future<int> _upgradeCheck(FlutterPin? pin, IOSink output) async {
    if (pin == null || pin.value == 'latest') {
      return reportError(
        message: 'No Flutter pin to check.',
        hint: 'Set flutter_version in shorebird.yaml.',
      );
    }
    final ({String version, String revision})? resolved;
    final List<String> versions;
    try {
      // Offline, the refs on disk can't say whether a newer Flutter exists.
      await shorebirdFlutter.fetchRemoteRefs(allowStale: false);
      resolved = await _resolveWith(pin, fetched: true);
      versions = await shorebirdFlutter.getVersions();
    } on Exception catch (error) {
      return reportError(
        message: 'Failed to fetch Flutter versions: $error',
        code: JsonErrorCode.fetchFailed,
        exitCode: ExitCode.software.code,
      );
    }
    // The newest stock version: an LTS build isn't an upgrade from one.
    // getVersions lists oldest first.
    final newest = versions
        .where((version) => Version.parse(version).ltsLine == null)
        .lastOrNull;
    if (resolved == null || newest == null) {
      final fromYaml = pin.source == FlutterPinSource.flag
          ? ''
          : ' (${pin.sourceDescription})';
      return reportError(
        message: 'Flutter ${pin.value}$fromYaml is not available to Shorebird.',
        hint: 'Run: shorebird flutter versions list',
        code: JsonErrorCode.preconditionFailed,
        exitCode: ExitCode.software.code,
      );
    }
    if (isJsonMode) {
      emitJsonSuccess({'version': resolved.version, 'newest_version': newest});
    } else {
      output
        ..writeln(resolved.version)
        ..writeln(newest);
    }
    return ExitCode.success.code;
  }

  static String _precacheCommand(String? version) => version == null
      ? 'shorebird flutter precache'
      : 'shorebird flutter precache --flutter-version $version';

  /// [pin]'s version (the newest one a `major.minor` prefix covers) and
  /// revision, from the Flutter refs already on disk. With [install], the
  /// refs are fetched when those don't have it.
  ///
  /// A prefix resolves to the newest version on disk, without fetching on
  /// every run: `shorebird release` fetches, so the next run after it
  /// follows the version it built with.
  Future<({String version, String revision})?> _resolve(
    FlutterPin pin, {
    required bool install,
  }) async {
    final onDisk = await _resolveWith(pin, fetched: false);
    if (onDisk != null || !install) return onDisk;
    await shorebirdFlutter.fetchRemoteRefs();
    return _resolveWith(pin, fetched: true);
  }

  Future<({String version, String revision})?> _resolveWith(
    FlutterPin pin, {
    required bool fetched,
  }) async {
    var version = pin.value;
    if (pin.isPrefix) {
      final versions = fetched
          ? await shorebirdFlutter.getVersions()
          : await shorebirdFlutter.getInstalledVersions();
      final newest = pin.newestIn(versions ?? const []);
      if (newest == null) return null;
      version = newest;
    }
    final revision = fetched
        ? await shorebirdFlutter.resolveFlutterRevision(version)
        : await shorebirdFlutter.resolveInstalledFlutterRevision(version);
    if (revision == null) return null;
    return (version: version, revision: revision);
  }
}
