// cspell:words Xvfb logd
// ignore_for_file: avoid_print

// What the end-to-end scripts in this directory share: making a fresh app on
// the server under test, running commands, launching the built app and
// reading what it prints, and the report at the end. Not a test itself.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// How long one launch may take to finish its update check, and to print its
/// label.
const updateTimeout = Duration(minutes: 3);
const bootTimeout = Duration(minutes: 1);

/// The server under test. Every command runs with SHOREBIRD_HOSTED_URL set to
/// it, and [_init] points the app's updater at it with `base_url`.
final _hostedUrl =
    Platform.environment['SHOREBIRD_HOSTED_URL'] ??
    'https://api-dev.shorebird.dev';

/// The environment every command runs with.
final shorebirdEnvironment = {'SHOREBIRD_HOSTED_URL': _hostedUrl};

/// The rows of the report's table, one per check.
final results = <String>[];

/// The wall time of each step, for the report.
final timings = <String>[];

/// Whether a check failed. The run exits 1 at the end if so.
bool failed = false;

/// Why the run stopped before it finished, if it did.
String? stoppedEarly;

/// The apps [createApp], [createModule] and [addFlavor] made, to delete at
/// the end.
final _appIds = <String>[];

/// Runs [body]. Then, also when the job is cancelled or times out, prints the
/// report (a table titled [title] with [columns] and the rows in [results]),
/// deletes the apps the run made, and runs [tearDown]. Exits 1 if [body]
/// threw or a check failed.
Future<void> runE2e({
  required String title,
  required List<String> columns,
  required Future<void> Function() body,
  Future<void> Function()? tearDown,
}) async {
  Future<void> cleanUp() async {
    report(title, columns);
    final appIds = [..._appIds];
    _appIds.clear();
    for (final appId in appIds) {
      // Each run mints its apps; delete them so the e2e account's app list
      // stays flat (see patch_e2e.dart).
      print('Deleting e2e app $appId');
      final result = await Process.run(
        'shorebird',
        [
          'api',
          '-X',
          'DELETE',
          'apps/$appId',
        ],
        environment: shorebirdEnvironment,
        runInShell: Platform.isWindows,
      );
      if (result.exitCode != 0) {
        print('⚠️  Failed to delete e2e app $appId: ${result.stderr}');
      }
    }
    await tearDown?.call();
  }

  // A cancelled or timed-out job is signaled, which skips `finally`. Dart
  // can't watch SIGTERM on Windows.
  final signals = [
    for (final signal in [
      ProcessSignal.sigint,
      if (!Platform.isWindows) ProcessSignal.sigterm,
    ])
      signal.watch().listen((_) async {
        stoppedEarly = 'got $signal';
        await cleanUp();
        exit(1);
      }),
  ];
  try {
    await body();
  } catch (error) {
    stoppedEarly = '$error';
    rethrow;
  } finally {
    await cleanUp();
    // Watching a signal keeps the process alive.
    for (final subscription in signals) {
      await subscription.cancel();
    }
  }
  if (failed) {
    print('❌ Results differ from what is expected.');
    exit(1);
  }
  print('✅ All results are as expected.');
}

/// Prints the results and the wall time of each step, also to the job
/// summary.
void report(String title, List<String> columns) {
  final text = [
    '### $title',
    '',
    '| ${columns.join(' | ')} |',
    '|${' --- |' * columns.length}',
    ...results,
    if (stoppedEarly != null) ...['', '❌ Stopped early: $stoppedEarly'],
    '',
    'Wall time by step: ${timings.join(', ')}',
  ].join('\n');
  print(text);
  final summary = Platform.environment['GITHUB_STEP_SUMMARY'];
  if (summary != null && summary.isNotEmpty) {
    File(summary).writeAsStringSync('$text\n', mode: FileMode.append);
  }
}

/// Makes a fresh app, `e2e_test` in [work], for [platform] at
/// [version], printing the label `release`, with Shorebird initialized
/// against the server under test (SHOREBIRD_HOSTED_URL, dev by default). It
/// is deleted when the run ends.
///
/// Set SHOREBIRD_ORG_ID to choose the organization for the app when the
/// account can create apps in more than one.
Future<Directory> createApp(
  Directory work,
  String platform, {
  required String version,
}) async {
  await timed(
    'create',
    () => sh(work, pinnedFlutter(), [
      'create',
      'e2e_test',
      '--org',
      'com.example.e2e_test',
      '--empty',
      '--platforms',
      platform,
    ]),
  );
  final app = Directory('${work.path}/e2e_test');
  // `flutter create` writes the pinned Flutter's SDK constraint and lints,
  // which older Flutter versions can't resolve.
  File('${app.path}/pubspec.yaml').writeAsStringSync('''
name: e2e_test
version: $version
environment:
  sdk: ">=3.0.0 <4.0.0"
dependencies:
  flutter:
    sdk: flutter
''');
  File('${app.path}/analysis_options.yaml').deleteSync();
  setLabel(app, 'release');
  await _init(app);
  return app;
}

/// Makes a fresh Flutter module (add-to-app), `e2e_module` in [work], at
/// pubspec [version], printing the label `release`, with Shorebird
/// initialized against the server under test as in [createApp]. Its Android
/// package is `com.example.e2e_module`. It is deleted when the run ends.
Future<Directory> createModule(
  Directory work, {
  required String version,
}) async {
  await timed(
    'create',
    () => sh(work, pinnedFlutter(), [
      'create',
      '--template',
      'module',
      '--org',
      'com.example',
      'e2e_module',
    ]),
  );
  final module = Directory('${work.path}/e2e_module');
  // A module's pubspec carries its `flutter: module:` section, so it is
  // edited rather than replaced as [createApp] replaces an app's. The pinned
  // Flutter's SDK constraint and lints are ones older Flutter versions can't
  // resolve.
  final pubspec = File('${module.path}/pubspec.yaml');
  pubspec.writeAsStringSync(
    pubspec
        .readAsStringSync()
        .replaceFirst(
          RegExp('^  sdk: .*', multiLine: true),
          "  sdk: '>=3.0.0 <4.0.0'",
        )
        .replaceFirst(RegExp('^  flutter_lints: .*\n', multiLine: true), ''),
  );
  File('${module.path}/analysis_options.yaml').deleteSync();
  setVersion(module, version);
  setLabel(module, 'release');
  await _init(module);
  return module;
}

/// Makes a second app and adds it to [project]'s checked-in shorebird.yaml as
/// [flavor]'s app ID, keeping the top-level `app_id`. Returns its app ID.
/// A module has no product flavors for `shorebird init` to find, so the app is
/// made by running `init --force` again.
Future<String> addFlavor(Directory project, String flavor) async {
  final shorebirdYaml = File('${project.path}/shorebird.yaml');
  final topLevel = shorebirdYaml.readAsStringSync();
  final flavorAppId = await _init(project, displayName: 'e2e $flavor');
  shorebirdYaml.writeAsStringSync(
    topLevel.replaceFirstMapped(
      RegExp(r'^app_id: \S+\n', multiLine: true),
      (m) => '${m[0]}flavors:\n  $flavor: $flavorAppId\n',
    ),
  );
  return flavorAppId;
}

/// Runs `shorebird init` in [project] against the server under test, and
/// remembers the app it made to delete at the end. Returns its app ID.
Future<String> _init(Directory project, {String? displayName}) async {
  final orgId = Platform.environment['SHOREBIRD_ORG_ID'];
  await timed(
    'init',
    () => sh(project, 'shorebird', [
      'init',
      '--force',
      if (orgId != null) '--org-id=$orgId',
      if (displayName != null) '--display-name=$displayName',
      '-v',
    ]),
  );
  final shorebirdYaml = File('${project.path}/shorebird.yaml')
    ..writeAsStringSync('base_url: $_hostedUrl\n', mode: FileMode.append);
  final appId = RegExp(
    r'app_id: (\S+)',
  ).firstMatch(shorebirdYaml.readAsStringSync())!.group(1)!;
  _appIds.add(appId);
  return appId;
}

/// Makes the app print `e2e-label: <label>` when it starts.
void setLabel(Directory app, String label) {
  File(
    '${app.path}/lib/main.dart',
  ).writeAsStringSync("void main() { print('e2e-label: $label'); }\n");
}

/// The label the app printed in [log], if it printed one.
String? labelIn(String log) =>
    RegExp(r'e2e-label: (\S+)').firstMatch(log)?.group(1);

void setVersion(Directory app, String version) {
  final pubspec = File('${app.path}/pubspec.yaml');
  pubspec.writeAsStringSync(
    pubspec.readAsStringSync().replaceFirst(
      RegExp('^version: .*', multiLine: true),
      'version: $version',
    ),
  );
}

/// Launches an installed app and returns once a line of its output matches
/// [until] (true), or it exits or [timeout] passes (false), with its output.
/// The app is stopped before this returns.
typedef Launch =
    Future<(bool, String)> Function({
      required RegExp until,
      required Duration timeout,
    });

/// Launches the app twice with [launch]: once to check for an update and
/// install what the server serves, then once to boot. Throws, naming [name],
/// if either launch doesn't get that far, or if the update failed (a network
/// or server error, or a patch the updater refused), printing that launch's
/// output: a failed update otherwise shows up only as the wrong label. Pass
/// [updateMayFail] when a failed update is an outcome the caller checks, such
/// as a refused signature. Pass [beforeBoot] to run something between the
/// two launches (after the update launch, whether or not its update
/// succeeded when [updateMayFail]). Returns both launches' output
/// and the label the app printed when it booted.
Future<({String updateLog, String bootLog, String label})> updateAndBoot(
  String name,
  Launch launch, {
  bool updateMayFail = false,
  Future<void> Function()? beforeBoot,
}) async {
  final (updated, updateLog) = await launch(
    until: RegExp('Update thread finished|Update failed'),
    timeout: updateTimeout,
  );
  if (!updated) {
    throw Exception(
      "$name: the update check didn't finish (exited, or ran past "
      '$updateTimeout). Its output:\n$updateLog',
    );
  }
  // The wait above stops at a failed update too.
  if (!updateMayFail && updateLog.contains('Update failed')) {
    final reason = RegExp('Update failed.*').firstMatch(updateLog)!.group(0);
    throw Exception('$name: $reason. Its output:\n$updateLog');
  }
  await beforeBoot?.call();
  final (booted, bootLog) = await launch(
    until: RegExp('e2e-label: '),
    timeout: bootTimeout,
  );
  if (!booted) {
    throw Exception(
      '$name: the app printed no label (exited, or ran past $bootTimeout). '
      'Its output:\n$bootLog',
    );
  }
  return (updateLog: updateLog, bootLog: bootLog, label: labelIn(bootLog)!);
}

/// The X display the Linux app is run on, headless.
const _display = ':99';

/// Starts the headless X server Linux apps are launched on. Kill it at the
/// end.
Future<Process> startXvfb() => Process.start('Xvfb', [
  _display,
  '-screen',
  '0',
  '1024x768x24',
], mode: ProcessStartMode.inheritStdio);

/// Starts the Linux app in [bundle] on the [startXvfb] display, with [home]
/// as its HOME, where the updater keeps its state.
Future<Process> startLinux(Directory bundle, Directory home) => Process.start(
  '${bundle.path}/e2e_test',
  [],
  environment: {'HOME': home.path, 'DISPLAY': _display},
);

/// Launches the Linux app in [bundle] with [startLinux]. See [Launch].
Future<(bool, String)> launchLinux(
  Directory bundle,
  Directory home, {
  required RegExp until,
  required Duration timeout,
}) async =>
    watch(await startLinux(bundle, home), until: until, timeout: timeout);

/// Starts [package]'s main activity on the device adb sees and returns the
/// app's pid once it has one, or null if none shows within 10 s (the app died
/// first). Not `am start -W`: that waits for the activity's first
/// frame, which the e2e apps never draw (they only print), so every launch
/// waited out its 10 s timeout.
///
/// [activity] is the activity's class, relative to [package] when it starts
/// with a dot: an add-to-app host's class lives in its own Java package,
/// whatever application ID it is built with.
Future<String?> startAndroidApp(
  String package, {
  String activity = '.MainActivity',
}) async {
  await sh(Directory.current, 'adb', [
    'shell',
    'am',
    'start',
    '-n',
    '$package/$activity',
  ]);
  return waitForAndroidApp(
    package,
    running: true,
    timeout: const Duration(seconds: 10),
  );
}

/// Stops [package] and waits until its process is gone: `am force-stop`
/// returns before it is, and the next [startAndroidApp] would find it.
Future<void> stopAndroidApp(String package) async {
  await sh(Directory.current, 'adb', ['shell', 'am', 'force-stop', package]);
  await waitForAndroidApp(package, running: false, timeout: bootTimeout);
}

/// Polls until [package] is running, or isn't, as [running] says, or
/// [timeout] passes. Returns its pid, null when it isn't running.
Future<String?> waitForAndroidApp(
  String package, {
  required bool running,
  required Duration timeout,
}) async {
  final stopwatch = Stopwatch()..start();
  String? pid;
  do {
    // pidof prints nothing, and exits 1, when it isn't running.
    final out = (await Process.run('adb', [
      'shell',
      'pidof',
      package,
    ])).stdout.toString().trim();
    pid = out.isEmpty ? null : out;
    if ((pid != null) == running) break;
    await Future<void>.delayed(const Duration(milliseconds: 100));
  } while (stopwatch.elapsed < timeout);
  return pid;
}

/// Polls process [pid]'s Android log until it matches [until] or [timeout]
/// passes. Returns whether it matched, and the log. [args] go to each
/// `adb logcat`, such as a format (`-v epoch`).
Future<(bool, String)> watchAndroidLog(
  String pid, {
  required RegExp until,
  required Duration timeout,
  List<String> args = const [],
}) async {
  final log = await followAndroidLog(
    pid,
    until: until.hasMatch,
    limit: (_) => timeout,
    args: args,
  );
  return (until.hasMatch(log), log);
}

/// Polls process [pid]'s Android log until [until] holds of it, or the time
/// since it started passes [limit] of the log so far (so a wait may lengthen
/// once a line shows that more is coming). Returns the log. [args] go to each
/// `adb logcat`.
///
/// Polls dumps (`adb logcat -d`) rather than following the log: logd files
/// lines by timestamp, and a follower skips a line filed behind what it already
/// read. A followed logcat missed a line in 1 of 40 launches in e2e run
/// 50162101990, and dumps in none.
Future<String> followAndroidLog(
  String pid, {
  required bool Function(String log) until,
  required Duration Function(String log) limit,
  List<String> args = const [],
}) async {
  final stopwatch = Stopwatch()..start();
  var log = '';
  do {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    log = await dumpAndroidLog(pid, args: args);
    if (until(log)) break;
  } while (stopwatch.elapsed < limit(log));
  return log;
}

/// Splits `adb shell pidof` output into validated decimal PIDs.
///
/// Android's `pidof` prints all matching PIDs separated by spaces when a
/// crashing process and its replacement overlap. Passing that raw string to
/// `adb logcat --pid=` fails with `pid X Y out of range`.
List<String> parseAndroidPids(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    throw FormatException('Expected at least one Android PID, got "$raw".');
  }
  final pids = trimmed.split(RegExp(r'\s+'));
  final numeric = RegExp(r'^\d+$');
  for (final pid in pids) {
    if (!numeric.hasMatch(pid)) {
      throw FormatException('Invalid Android PID "$pid" in "$raw".');
    }
  }
  return pids;
}

/// Everything process [pid] has logged so far. [args] go to `adb logcat`.
///
/// When [pid] holds multiple space-separated PIDs from `pidof`, dumps each
/// process and concatenates the output so neither a crashing process's
/// `Fatal signal` nor a restarted process's boot line is dropped.
Future<String> dumpAndroidLog(
  String pid, {
  List<String> args = const [],
}) async {
  final pids = parseAndroidPids(pid);
  final outputs = <String>[];
  for (final singlePid in pids) {
    final dump = await Process.run(
      'adb',
      ['logcat', '-d', ...args, '--pid=$singlePid'],
      // adb logcat sometimes lets through bytes that aren't UTF-8.
      stdoutEncoding: const Utf8Codec(allowMalformed: true),
    );
    if (dump.exitCode != 0) {
      throw Exception('adb logcat -d (--pid=$singlePid): ${dump.stderr}');
    }
    outputs.add(dump.stdout as String);
  }
  return outputs.length == 1 ? outputs.single : outputs.join('\n');
}

/// Reads [process]'s output until it matches [until], it exits, or
/// [timeout] passes, then kills it. [until] is matched against all the output
/// so far, so it may need lines in any order (see boot_recovery_e2e.dart's
/// `labelAndUpdatePattern`). Returns whether it matched, and the output.
Future<(bool, String)> watch(
  Process process, {
  required RegExp until,
  required Duration timeout,
}) async {
  final output = StringBuffer();
  final matched = Completer<bool>();
  void onLine(String line) {
    output.writeln(line);
    if (!matched.isCompleted && until.hasMatch(output.toString())) {
      matched.complete(true);
    }
  }

  // adb logcat sometimes lets through bytes that aren't UTF-8.
  const decoder = Utf8Decoder(allowMalformed: true);
  final streams = [
    for (final stream in [process.stdout, process.stderr])
      stream.transform(decoder).transform(const LineSplitter()).listen(onLine),
  ];
  unawaited(
    process.exitCode.then(
      (_) => matched.isCompleted ? null : matched.complete(false),
    ),
  );
  final found = await matched.future.timeout(timeout, onTimeout: () => false);
  process.kill();
  await process.exitCode;
  for (final s in streams) {
    await s.cancel();
  }
  return (found, output.toString());
}

/// Runs [executable] in [dir], showing its output; throws if it fails.
Future<void> sh(Directory dir, String executable, List<String> args) async {
  final process = await Process.start(
    executable,
    args,
    workingDirectory: dir.path,
    environment: shorebirdEnvironment,
    mode: ProcessStartMode.inheritStdio,
    // Finds shorebird.bat and flutter.bat.
    runInShell: Platform.isWindows,
  );
  final code = await process.exitCode;
  if (code != 0) {
    throw Exception('$executable ${args.join(' ')} exited with $code.');
  }
}

/// Prints [message], as an annotation on the run's page on GitHub Actions.
void notice(String message) {
  final onGitHub = Platform.environment['GITHUB_ACTIONS'] == 'true';
  print('${onGitHub ? '::notice::' : ''}$message');
}

/// Whether the `shorebird` under test is release 1.6.[patch] or newer: a test
/// of a feature an older CLI predates (e2e.yaml's cli_version, a version's
/// first CLI) checks what that CLI does instead.
Future<bool> cliAtLeast16(int patch) async {
  final result = await Process.run('shorebird', [
    '--version',
  ], runInShell: Platform.isWindows);
  final version = parseCliVersion('${result.stdout}');
  if (result.exitCode != 0 || version == null) {
    throw Exception(
      'No version from `shorebird --version` (exit ${result.exitCode}):\n'
      '${result.stdout}${result.stderr}',
    );
  }
  final (major, minor, cliPatch) = version;
  if (major != 1) return major > 1;
  if (minor != 6) return minor > 6;
  return cliPatch >= patch;
}

/// The version `shorebird --version` prints ("Shorebird 1.6.135 • ..."), or
/// null.
(int, int, int)? parseCliVersion(String output) {
  final match = RegExp(
    r'^Shorebird (\d+)\.(\d+)\.(\d+)',
    multiLine: true,
  ).firstMatch(output);
  if (match == null) return null;
  int part(int i) => int.parse(match.group(i)!);
  return (part(1), part(2), part(3));
}

/// Runs [body], recording its wall time under [name] for the report.
Future<void> timed(String name, Future<void> Function() body) async {
  final stopwatch = Stopwatch()..start();
  await body();
  timings.add('$name ${stopwatch.elapsed.inSeconds}s');
}

/// The Flutter the CLI pins, for `flutter create`; not the version under test.
String pinnedFlutter() {
  final root = File(Platform.script.toFilePath()).parent.parent.path;
  final revision = File(
    '$root/bin/internal/flutter.version',
  ).readAsStringSync().trim();
  final flutter = Platform.isWindows ? 'flutter.bat' : 'flutter';
  return '$root/bin/cache/flutter/$revision/bin/$flutter';
}
