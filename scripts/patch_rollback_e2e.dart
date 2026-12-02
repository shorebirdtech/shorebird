// cspell:words Xvfb
// ignore_for_file: avoid_print

// End-to-end test of rollback: the real CLI against a real server, a real
// Flutter build, and the built app launched, checking which code it runs after
// each patch is published, rolled back or rolled forward. Linux only; the app
// is run headless under Xvfb.
//
// One release, 1.0.0+1, and two patches. Each step changes what the server
// serves, then the app is launched twice (download and apply, then boot) and
// the label it prints says which code it runs:
//
//   patch 1 published          -> patch_1
//   patch 2 published          -> patch_2
//   patch 2 rolled back        -> patch_1  (back to the prior patch)
//   patch 2 rolled forward     -> patch_2
//   patch 2 truncated on disk  -> release or patch_1, refused by the updater
//   and the next launch        -> release or patch_1
//   patches 2 and 1 rolled back -> release (back to the release)
//
// Every launch also loads a JSON asset from the bundle and prints what it
// read, so each check also says the asset loads with and without a patch
// installed. The patches don't change it: nothing builds an asset-carrying
// patch yet.
//
// The truncated patch checks the updater's boot validation: an installed patch
// whose file is shorter than the one downloaded must not be booted. The check
// requires the updater's own refusal in the log, since the engine falls back
// to the release on its own when a patch fails to load.
//
// All of this is the updater's shared Rust and the engine's shared code, with
// no Android or iOS code of its own (where patches are stored is passed in,
// and assets load as without Shorebird), so it runs on Linux, the cheapest
// platform. patch_e2e.dart and boot_recovery_e2e.dart cover Android's own
// paths.
//
// Booting patch 2 deletes patch 1 from disk, so rolling back 2 downloads 1
// afresh: that step passes on the server's response alone. An updater that
// ignores the rollback signal keeps patch 2 installed, so it fails the roll
// forward (2 isn't downloaded again) and the roll back to the release.
//
// Prerequisites: Linux with the Flutter Linux build dependencies and Xvfb;
// Shorebird on PATH and signed in (CI signs in with OIDC). Set
// SHOREBIRD_ORG_ID to choose the organization for the app when the account
// can create apps in more than one.
//
// Usage: dart scripts/patch_rollback_e2e.dart [<flutter-version>]
// Without a version it uses the Flutter the CLI pins.

import 'dart:io';

import 'e2e_helpers.dart';

const releaseVersion = '1.0.0+1';

Future<void> main(List<String> args) async {
  final flutter = args.isEmpty ? null : args.single;
  final work = Directory.systemTemp.createTempSync('shorebird_rollback_');
  final xvfb = await startXvfb();
  await runE2e(
    title: 'Rollback on Linux, Flutter ${flutter ?? 'pinned by the CLI'}',
    columns: ['Step', 'Expected', 'Runs', 'Asset', 'Result', 'Time'],
    body: () => run(work, flutter),
    tearDown: () async => xvfb.kill(),
  );
}

/// Makes the app, its release and patches, and checks the install after each
/// step.
Future<void> run(Directory work, String? flutter) async {
  final app = await createApp(work, 'linux', version: releaseVersion);
  addAsset(app);
  setMain(app, 'release');
  await timed(
    'release',
    () => sh(app, 'shorebird', [
      'release',
      'linux',
      if (flutter != null) '--flutter-version=$flutter',
      '-v',
    ]),
  );
  // A copy, so later builds don't overwrite it, with its updater state in its
  // own HOME, as on a device.
  final install = Directory('${work.path}/install');
  final copy = Process.runSync('cp', [
    '-r',
    '${app.path}/build/linux/x64/release/bundle',
    install.path,
  ]);
  if (copy.exitCode != 0) throw Exception('cp failed: ${copy.stderr}');
  final home = Directory('${work.path}/install_home')..createSync();

  for (final patch in ['patch_1', 'patch_2']) {
    setMain(app, patch);
    await timed(
      patch,
      () => sh(app, 'shorebird', [
        'patch',
        'linux',
        '--release-version=$releaseVersion',
        '--allow-asset-diffs',
        '--allow-native-diffs',
        '-v',
      ]),
    );
    await check('$patch published', install, home, expected: patch);
  }

  await setRolledBack(app, 2, rolledBack: true);
  await check('patch 2 rolled back', install, home, expected: 'patch_1');

  await setRolledBack(app, 2, rolledBack: false);
  await check('patch 2 rolled forward', install, home, expected: 'patch_2');

  await checkTruncated(install, home);

  await setRolledBack(app, 2, rolledBack: true);
  await setRolledBack(app, 1, rolledBack: true);
  await check(
    'patches 2 and 1 rolled back',
    install,
    home,
    expected: 'release',
  );
}

/// The value the bundled asset holds, which every launch must read.
const assetValue = 'from-the-bundle';

/// Bundles assets/e2e.json with the app. Run after `shorebird init`.
void addAsset(Directory app) {
  File('${app.path}/assets/e2e.json')
    ..createSync(recursive: true)
    ..writeAsStringSync('{"value": "$assetValue"}\n');
  // `shorebird init` has already listed shorebird.yaml there; a second
  // `flutter:` section would replace that one.
  final pubspec = File('${app.path}/pubspec.yaml');
  final text = pubspec.readAsStringSync();
  const assets = 'flutter:\n  assets:\n';
  if (!text.contains(assets)) throw Exception('No assets list in $text');
  pubspec.writeAsStringSync(
    text.replaceFirst(assets, '$assets    - assets/e2e.json\n'),
  );
}

/// Makes the app load assets/e2e.json and print
/// `e2e-label: <label> e2e-asset: <its value>`, or `missing` when it can't.
void setMain(Directory app, String label) {
  File('${app.path}/lib/main.dart').writeAsStringSync('''
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  var asset = 'missing';
  try {
    final json = await rootBundle.loadString('assets/e2e.json');
    asset = (jsonDecode(json) as Map<String, dynamic>)['value'] as String;
  } catch (_) {}
  print('e2e-label: $label e2e-asset: \$asset');
}
''');
}

/// The asset value the app printed in [log], if it printed one.
String? assetIn(String log) =>
    RegExp(r'e2e-asset: (\S+)').firstMatch(log)?.group(1);

/// Cuts installed patch 2 to half its size, then launches the install twice
/// and checks each boots the release or patch 1 rather than crashing. The
/// first must be the updater's size check refusing patch 2, not the engine's
/// own fallback when a patch fails to load, which would also boot the release.
/// The second checks patch 2 stays refused.
Future<void> checkTruncated(Directory install, Directory home) async {
  final patches = home
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('/patches/2/dlc.vmcode'))
      .toList();
  if (patches.length != 1) {
    throw Exception('Expected one installed patch 2 under $home: $patches');
  }
  final patch = patches.single;
  final size = patch.lengthSync();
  patch.openSync(mode: FileMode.append)
    ..truncateSync(size ~/ 2)
    ..closeSync();
  print('Truncated ${patch.path} from $size to ${size ~/ 2} bytes.');

  for (final (step, refusal) in [
    ('patch 2 truncated on disk', true),
    ('next launch', false),
  ]) {
    final stopwatch = Stopwatch()..start();
    final process = await startLinux(install, home);
    final (booted, log) = await watch(
      process,
      until: RegExp('e2e-label: '),
      timeout: bootTimeout,
    );
    final exitCode = await process.exitCode;
    var running = booted ? labelIn(log)! : 'nothing (exit code $exitCode)';
    var pass = running == 'release' || running == 'patch_1';
    // The updater's line (lifecycle.rs) when a patch fails its boot check,
    // and the engine's (shorebird.cc) when a patch it was given won't load.
    if (refusal && !log.contains('Patch 2 failed validation')) {
      pass = false;
      running += ', updater logged no refusal';
    }
    if (log.contains('Shorebird: patch load failed')) {
      pass = false;
      running += ', engine fell back on a failed load';
    }
    record(
      step,
      expected: 'release or patch_1',
      pass: pass,
      running: running,
      asset: assetIn(log),
      elapsed: stopwatch.elapsed,
      logs: {'launch': log},
    );
  }
}

/// Adds [step]'s row to the report: what it [expected], what was [running],
/// and the [asset] value it read, which must be [assetValue].
void record(
  String step, {
  required String expected,
  required bool pass,
  required String running,
  required String? asset,
  required Duration elapsed,
  required Map<String, String> logs,
}) {
  final verdict = pass && asset == assetValue ? 'PASS' : 'FAIL';
  if (verdict == 'FAIL') failed = true;
  results.add(
    '| $step | $expected | $running | ${asset ?? 'none'} | $verdict '
    '| ${elapsed.inSeconds}s |',
  );
  print('$step: expected $expected, runs $running, asset $asset: $verdict');
  if (verdict == 'FAIL') {
    for (final MapEntry(:key, :value) in logs.entries) {
      print('--- $key log\n$value');
    }
  }
}

/// Rolls patch [number] back, or forward, with the CLI.
Future<void> setRolledBack(
  Directory app,
  int number, {
  required bool rolledBack,
}) => timed(
  '${rolledBack ? 'rollback' : 'rollforward'}_$number',
  () => sh(app, 'shorebird', [
    'patches',
    if (rolledBack) 'rollback' else 'rollforward',
    '--release-version=$releaseVersion',
    '--patch-number=$number',
    '--require-change',
  ]),
);

/// Launches the install twice after [step] (once to check for an update and
/// apply what the server says, once to boot) and records whether it runs
/// [expected].
Future<void> check(
  String step,
  Directory install,
  Directory home, {
  required String expected,
}) async {
  final stopwatch = Stopwatch()..start();
  final (:updateLog, :bootLog, label: running) = await updateAndBoot(
    step,
    ({required until, required timeout}) =>
        launchLinux(install, home, until: until, timeout: timeout),
  );
  record(
    step,
    expected: expected,
    pass: running == expected,
    running: running,
    asset: assetIn(bootLog),
    elapsed: stopwatch.elapsed,
    logs: {'update launch': updateLog, 'boot launch': bootLog},
  );
}
