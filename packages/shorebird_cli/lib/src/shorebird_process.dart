// cspell:words FFFD
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:meta/meta.dart';
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/auth/auth.dart';
import 'package:shorebird_cli/src/engine_config.dart';
import 'package:shorebird_cli/src/flutter_download_access.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';

/// A reference to a [ShorebirdProcess] instance.
final processRef = create(ShorebirdProcess.new);

/// The [ShorebirdProcess] instance available in the current zone.
ShorebirdProcess get process => read(processRef);

/// A wrapper around [Process] that replaces executables to Shorebird-vended
/// versions.
// This may need a better name, since it returns "Process" it's more a
// "ProcessFactory" than a "Process".
class ShorebirdProcess {
  /// Creates a ShorebirdProcess.
  ShorebirdProcess({
    ProcessWrapper? processWrapper, // For mocking ShorebirdProcess.
  }) : processWrapper = processWrapper ?? ProcessWrapper();

  /// The underlying process wrapper.
  final ProcessWrapper processWrapper;

  /// Starts a process, streams the output in real-time, and returns the exit
  /// code.
  ///
  /// Uses `ProcessStartMode.inheritStdio` so the child (flutter, gradlew,
  /// gen_snapshot) shares our terminal fds and can render its spinner + ANSI
  /// output the way users expect. The cost: the child's bytes never pass
  /// through the `LoggingStdout` `IOOverrides` installed in
  /// `bin/shorebird.dart`, so `flutter build` stderr is absent from the
  /// shorebird log file — on a build failure users see the real error on
  /// screen but the log only has `Failed to build AAB. Exited with code 1`
  /// (https://github.com/shorebirdtech/shorebird/issues/3703). Piping
  /// through Dart would capture stderr but turns `stdout.hasTerminal` false
  /// on the child side, regressing the interactive UX; a pty or per-fd
  /// shell tee would fix both but costs a dependency / POSIX-only path.
  /// Accepting the logging gap for now.
  ///
  /// `--json` mode is the exception. `inheritStdio` hands the child our real
  /// fd 1, which is exactly where `IOOverrides` cannot follow it, so gradle
  /// and `flutter build` would write their output into the stream the caller
  /// is parsing as JSON. There is no interactive terminal UX to protect for
  /// a caller reading stdout, so pipe there instead and forward both of the
  /// child's streams to stderr alongside our own human output.
  Future<int> stream(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    bool? runInShell,
    String? workingDirectory,
    void Function(Process process)? onStart,
  }) async {
    final process = await start(
      executable,
      arguments,
      environment: environment,
      runInShell: runInShell,
      workingDirectory: workingDirectory,
      mode: isJsonMode
          ? ProcessStartMode.normal
          : ProcessStartMode.inheritStdio,
    );
    onStart?.call(process);
    if (!isJsonMode) return process.exitCode;

    // Bytes rather than lines: the child's output is already formatted for a
    // terminal, and decoding it would only risk throwing on a partial or
    // invalid UTF-8 sequence. `add` rather than `addStream`, because two
    // concurrent `addStream` calls on one sink is a StateError.
    await Future.wait([
      process.stdout.forEach(stderr.add),
      process.stderr.forEach(stderr.add),
    ]);
    await stderr.flush();
    return process.exitCode;
  }

  /// Runs the process and returns the result.
  Future<ShorebirdProcessResult> run(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    bool? runInShell,
    String? workingDirectory,
    bool useVendedFlutter = true,
  }) async {
    final resolvedEnvironment = _resolveEnvironment(
      environment,
      executable: executable,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedExecutable = _resolveExecutable(
      executable,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedArguments = _resolveArguments(
      executable,
      arguments,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedRunInShell = _resolveRunInShell(
      resolvedExecutable,
      runInShell: runInShell,
    );
    logger.detail(
      '''[Process.run] $resolvedExecutable ${resolvedArguments.join(' ')}${workingDirectory == null ? '' : ' (in $workingDirectory)'}''',
    );

    final result = await processWrapper.run(
      resolvedExecutable,
      resolvedArguments,
      workingDirectory: workingDirectory,
      environment: resolvedEnvironment,
      runInShell: resolvedRunInShell,
    );

    _logResult(result);

    return result;
  }

  /// Runs the process synchronously and returns the result.
  ShorebirdProcessResult runSync(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    bool? runInShell,
    String? workingDirectory,
    bool useVendedFlutter = true,
  }) {
    final resolvedEnvironment = _resolveEnvironment(
      environment,
      executable: executable,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedExecutable = _resolveExecutable(
      executable,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedArguments = _resolveArguments(
      executable,
      arguments,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedRunInShell = _resolveRunInShell(
      resolvedExecutable,
      runInShell: runInShell,
    );
    logger.detail(
      '''[Process.runSync] $resolvedExecutable ${resolvedArguments.join(' ')}${workingDirectory == null ? '' : ' (in $workingDirectory)'}''',
    );

    final result = processWrapper.runSync(
      resolvedExecutable,
      resolvedArguments,
      workingDirectory: workingDirectory,
      environment: resolvedEnvironment,
      runInShell: resolvedRunInShell,
    );

    _logResult(result);

    return result;
  }

  /// Starts a new process running the executable with the specified arguments.
  Future<Process> start(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    bool useVendedFlutter = true,
    bool? runInShell,
    String? workingDirectory,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) {
    final resolvedEnvironment = _resolveEnvironment(
      environment,
      executable: executable,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedExecutable = _resolveExecutable(
      executable,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedArguments = _resolveArguments(
      executable,
      arguments,
      useVendedFlutter: useVendedFlutter,
    );
    final resolvedRunInShell = _resolveRunInShell(
      resolvedExecutable,
      runInShell: runInShell,
    );
    logger.detail(
      '''[Process.start] $resolvedExecutable ${resolvedArguments.join(' ')}${workingDirectory == null ? '' : ' (in $workingDirectory)'}''',
    );

    return processWrapper.start(
      resolvedExecutable,
      resolvedArguments,
      environment: resolvedEnvironment,
      runInShell: resolvedRunInShell,
      workingDirectory: workingDirectory,
      mode: mode,
    );
  }

  Map<String, String> _resolveEnvironment(
    Map<String, String>? baseEnvironment, {
    required String executable,
    required bool useVendedFlutter,
  }) {
    final resolvedEnvironment = baseEnvironment ?? {};
    if (useVendedFlutter) {
      // Note: this will overwrite existing environment values.
      resolvedEnvironment.addAll(_environmentOverrides(executable: executable));
    }

    return resolvedEnvironment;
  }

  String _resolveExecutable(
    String executable, {
    required bool useVendedFlutter,
  }) {
    if (useVendedFlutter && executable == 'flutter') {
      return shorebirdEnv.flutterBinaryFile.path;
    }
    return executable;
  }

  bool _resolveRunInShell(
    String resolvedExecutable, {
    required bool? runInShell,
  }) {
    if (runInShell != null) return runInShell;
    if (!platform.isWindows) return false;
    // A path with a directory component (such as the vended flutter.bat or
    // dart.bat, gradlew.bat, java.exe, adb.exe, or patch.exe) already names
    // the file and its extension, so CreateProcessW can launch it directly
    // (and dart:io quotes paths with spaces when runInShell is false; see
    // https://github.com/dart-lang/sdk/issues/37751). Running a resolved
    // path through `cmd.exe /c` (runInShell: true) fails whenever both the
    // executable path and any argument contain spaces, because `cmd /c`
    // strips the first and last quote on lines with more than two quotes.
    // Bare command names (such as `fvm`, `start`, or system `flutter`) have no
    // directory component and still need the shell on Windows for file
    // extension and built-in resolution. (`git` is a bare name too, but `Git`
    // passes runInShell: false: git.exe is on PATH, and cmd strips `^`.)
    return !resolvedExecutable.contains('/') &&
        !resolvedExecutable.contains(r'\');
  }

  List<String> _resolveArguments(
    String executable,
    List<String> arguments, {
    required bool useVendedFlutter,
  }) {
    var resolvedArguments = arguments;
    if (executable == 'flutter') {
      if (logger.level == Level.verbose) {
        /// We explicitly add the `--verbose` flag to flutter commands when the
        /// shorebird command was run with `--verbose`
        /// (e.g. `shorebird release ios --verbose`).
        resolvedArguments = [...resolvedArguments, '--verbose'];
      }
      if (useVendedFlutter && engineConfig.localEngine != null) {
        resolvedArguments = [
          '--local-engine-src-path=${engineConfig.localEngineSrcPath}',
          '--local-engine=${engineConfig.localEngine}',
          '--local-engine-host=${engineConfig.localEngineHost}',
          ...resolvedArguments,
        ];
      }
    }

    return resolvedArguments;
  }

  void _logResult(ShorebirdProcessResult result) {
    logger.detail('Exited with code ${result.exitCode}');

    final stdout = result.stdout as String?;
    if (stdout != null && stdout.isNotEmpty) {
      logger.detail('''

stdout:
$stdout''');
    }

    final stderr = result.stderr as String?;
    if (stderr != null && stderr.isNotEmpty) {
      logger.detail('''

stderr:
$stderr''');
    }
  }

  Map<String, String> _environmentOverrides({required String executable}) {
    if (executable == 'flutter') {
      return {
        // If this ever changes we also need to update shared.sh and
        // shorebird.ps1, which run Flutter to fetch artifacts the first time.
        'FLUTTER_STORAGE_BASE_URL': shorebirdEnv.downloadUrl,
        // Empty, which is unset to Flutter, in place of a token inherited
        // from an outer run: that one may be stale, or this run's storage
        // host one that must not get it.
        downloadTokenEnvVar:
            ?flutterDownloadAccess.token ??
            (platform.environment.containsKey(downloadTokenEnvVar) ? '' : null),
        // Empty, which is unset to the CLI: Flutter has no use for the key, and
        // would hand it on to Xcode, Gradle and the app's build scripts. A
        // Flutter that needs a download token keeps it: a script that runs
        // bin/flutter signs in again for a token of its own.
        if (flutterDownloadAccess.token == null &&
            platform.environment.containsKey(shorebirdTokenEnvVar))
          shorebirdTokenEnvVar: '',
      };
    }

    return {};
  }
}

/// Result from running a process.
class ShorebirdProcessResult {
  /// Creates a new [ShorebirdProcessResult].
  const ShorebirdProcessResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });

  /// The exit code of the process.
  final int exitCode;

  /// The standard output of the process.
  final dynamic stdout;

  /// The standard error of the process.
  final dynamic stderr;
}

/// How [ProcessWrapper.run] and [ProcessWrapper.runSync] decode output.
///
/// This is [systemEncoding], their default, except that a byte that isn't
/// valid UTF-8 becomes U+FFFD. [systemEncoding] is strict UTF-8 everywhere but
/// Windows, so one such byte throws a [FormatException] in place of the result
/// and hides the exit code.
final Encoding _outputEncoding = Platform.isWindows
    ? systemEncoding
    : const Utf8Codec(allowMalformed: true);

/// A wrapper around [Process] that can be mocked for testing.
// coverage:ignore-start
@visibleForTesting
class ProcessWrapper {
  /// Runs the process and returns the result.
  Future<ShorebirdProcessResult> run(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    String? workingDirectory,
    bool runInShell = false,
  }) async {
    final result = await Process.run(
      executable,
      arguments,
      environment: environment,
      runInShell: runInShell,
      workingDirectory: workingDirectory,
      stdoutEncoding: _outputEncoding,
      stderrEncoding: _outputEncoding,
    );
    return ShorebirdProcessResult(
      exitCode: result.exitCode,
      stdout: result.stdout,
      stderr: result.stderr,
    );
  }

  /// Runs the process synchronously and returns the result.
  ShorebirdProcessResult runSync(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    String? workingDirectory,
    bool runInShell = false,
  }) {
    final result = Process.runSync(
      executable,
      arguments,
      environment: environment,
      runInShell: runInShell,
      workingDirectory: workingDirectory,
      stdoutEncoding: _outputEncoding,
      stderrEncoding: _outputEncoding,
    );
    return ShorebirdProcessResult(
      exitCode: result.exitCode,
      stdout: result.stdout,
      stderr: result.stderr,
    );
  }

  /// Starts a new process running the executable with the specified arguments.
  Future<Process> start(
    String executable,
    List<String> arguments, {
    Map<String, String>? environment,
    bool runInShell = false,
    String? workingDirectory,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) {
    return Process.start(
      executable,
      arguments,
      runInShell: runInShell,
      environment: environment,
      workingDirectory: workingDirectory,
      mode: mode,
    );
  }
}

// coverage:ignore-end
