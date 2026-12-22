// cspell:words gradlew Phost
// ignore_for_file: avoid_print

// End-to-end test of an add-to-app module on Android, released once and
// patched once in two host apps: the real CLI against a real server, a real
// Flutter build, and both hosts run on an emulator.
//
// It makes a Flutter module and releases it as an AAR, then builds one native
// host project as two apps with different application IDs and versions, both
// embedding that AAR, and installs both. It patches the module once, then
// checks each host downloads and boots the patch, that host A updated to a new
// version keeps it, and what each host's updater sends.
//
// Usage: dart scripts/module_e2e.dart [--host-versions] [--flavor]
//            [--require-never-run-check] [<flutter-version>]
//
//   <flutter-version>  Flutter version or commit to release and patch with.
//                      Default: the Flutter the CLI pins. The module and its
//                      hosts are created with the pinned one either way.
//   --host-versions    The Flutter keys a module's releases on each host's
//                      version, as every Flutter before module versions did:
//                      it doesn't bake --release-version into the module.
//                      Without it the Flutter is expected to bake it.
//   --flavor           Release and patch with `--flavor internal`, whose app
//                      ID in shorebird.yaml differs from the top-level
//                      app_id (shorebird#3746). The Flutter must bake it into
//                      the module (3.50.0 or newer); the AAR's shorebird.yaml
//                      is checked to carry it, and the hosts get the patch
//                      only if they check under it.
//   --require-never-run-check
//                      Fail if an engine that is built and never run doesn't
//                      check for updates ("Built, never run" below). e2e.yaml
//                      passes it unless its never_run_check input is false,
//                      as the Flutter release gate sets it for a respin of a
//                      line from before shorebirdtech/flutter#469. Without it
//                      a Flutter that doesn't check is reported and let
//                      through.
//
// Module versions (the default): the module is released as 1.0.0+1. Both
// hosts boot the patch, A keeps it once updated to a new version, and each
// host's patch check names the module's release_version, its own
// host_bundle_id, and its own version as host_version. Events carry the same
// three fields, read from the same config (updater events.rs); the updater's
// fixtures cover their encoding.
//
// Built, never run: an add-to-app host may build a FlutterEngine to keep it
// warm and never run it, so a whole session passes with no Dart. Such a
// session must still update the app. With the engine built and never run, then
// the process killed:
//   - a newly published patch is downloaded, and the next launch boots it;
//   - a patch that launch loaded stays good. Loading it armed the updater's
//     boot breadcrumb, and building the Shell must clear it, or the next
//     launch marks the patch bad. The log must show the breadcrumb armed
//     (launch start) and cleared (launch paused), and no launch success, which
//     would clear it too and hide a missing pause;
//   - a patch rolled back on the server is gone on the next launch.
// Each launch's patch check must name the patch it loaded. Engines from
// 3.50.1 until shorebirdtech/flutter#469 check only once an engine runs.
// The host versions leg skips this: its older Flutter reports success when
// the engine is built, so it has no pause to check.
//
// Run late, and a second engine: host B, on its release with patch 1 just
// published, launches two more shapes, each checked to finish an update check
// and to have the next launch boot the patch:
//   - an engine built and run only once its update check has finished (or,
//     on a Flutter from before shorebirdtech/flutter#469, which checks only
//     once an engine runs, after 20 s). It must run the release it was built
//     with, not the patch downloaded meanwhile, and report launch success;
//   - an engine run at once, then a second engine built and run once the
//     update check has finished. The second must run the same code as the
//     first: one patch per process (shorebirdtech/flutter#470).
//   - an engine group: an engine made by a FlutterEngineGroup and run, then,
//     once the update check has finished, a second spawned from the group.
//     Both must run the release;
//   - an engine destroyed and recreated: an engine run, destroyed as soon as
//     it prints its label (most likely while its update check is still
//     going), and a new one built and run. Both must run the release, and the
//     update check must still finish;
//   - started in the background with no screen: a BroadcastReceiver builds
//     and runs an engine, with no activity. It must run the release, finish
//     its update check and report launch success;
//   - an entrypoint that fails to run: an engine told to run a Dart
//     entrypoint the app doesn't have. It must run nothing, keep the process
//     alive and finish its update check.
// All are required on every Flutter the leg runs, apart from the failed
// entrypoint's update check, which is required as the never-run one is: an
// engine from before shorebirdtech/flutter#469 checks only once Dart runs.
// On a Flutter from before #469 the late run's engine starts no check before
// it runs, so the run shows only that a late run checks, boots what it was
// built with and reports success; and an Android engine already picks its
// patch once per process, so the second engine's, the group's and the
// recreated engine's rows guard against that changing.
//
// auto_update: false: host C embeds a copy of the release's AAR whose bundled
// shorebird.yaml says `auto_update: false`, as a customer who checks for
// updates from their own code ships. With patch 1 published, a launch must
// send no patch check, and the next must still boot the release.
//
// Host versions (--host-versions): the module is released as host A's
// version. A boots the patch; B, a version with no release, keeps running
// what it shipped, as does A once updated to a version with no release.
//
// Prerequisites: those of boot_recovery_e2e.dart's android mode (the CLI's
// `shorebird` on PATH and signed in, a booted emulator adb sees, Java), and
// the Android SDK at ANDROID_HOME.

import 'dart:convert';
import 'dart:io';

import 'e2e_helpers.dart';

/// The module's own version, its release version when the Flutter bakes it.
const moduleVersion = '1.0.0+1';

/// The class every host launches: it lives in the host project's Java
/// package, whatever application ID the host is built with.
const hostActivity = 'com.example.host.MainActivity';

/// One build of the host project.
class Host {
  const Host(this.name, this.id, this.versionName, this.versionCode);
  final String name;
  final String id;
  final String versionName;
  final int versionCode;

  /// Its version as Android's updater reads it from the package.
  String get version => '$versionName+$versionCode';
}

const hostA = Host('A', 'com.example.host_a', '3.1.0', 31);
const hostB = Host('B', 'com.example.host_b', '5.2.0', 52);

/// Embeds the release's AAR with `auto_update: false` in its shorebird.yaml.
const hostC = Host('C', 'com.example.host_c', '6.0.0', 60);

/// The host activity that builds a FlutterEngine and never runs it.
const neverRunActivity = 'com.example.host.NeverRunActivity';

/// What [neverRunActivity] prints once its FlutterEngine is built.
const neverRunBuilt = 'e2e-never-run: engine built';

/// The host activity that builds a FlutterEngine and runs it only when it is
/// started again.
const lateRunActivity = 'com.example.host.LateRunActivity';

/// The host activity that builds and runs a FlutterEngine, and builds and
/// runs a second when it is started again.
const secondEngineActivity = 'com.example.host.SecondEngineActivity';

/// The host activity that runs an engine made by a FlutterEngineGroup, and
/// spawns and runs a second from the group when it is started again.
const engineGroupActivity = 'com.example.host.EngineGroupActivity';

/// The host activity that builds and runs a FlutterEngine, and destroys it
/// and builds and runs a new one when it is started again.
const recreateActivity = 'com.example.host.RecreateActivity';

/// What each two-part activity prints just before its second part runs Dart.
const lateRunRunning = 'e2e-late-run: running';
const secondEngineRunning = 'e2e-second-engine: running engine 2';
const engineGroupRunning = 'e2e-engine-group: running engine 2';
const recreateRunning = 'e2e-recreate: running engine 2';

/// The host's receiver that builds and runs a FlutterEngine with no activity.
const backgroundReceiver = 'com.example.host.BackgroundReceiver';

/// The host activity that builds a FlutterEngine and tells it to run a Dart
/// entrypoint the app doesn't have.
const badEntrypointActivity = 'com.example.host.BadEntrypointActivity';

/// What [badEntrypointActivity] prints just before it asks for the entrypoint.
const badEntrypointRunning = 'e2e-bad-entrypoint: running';

/// How long to look for a never-run launch's patch check when the Flutter may
/// not make one, so a Flutter that doesn't costs little. One that must gets
/// [updateTimeout], as does finishing a check that was sent.
const optionalCheckTimeout = Duration(seconds: 20);

/// Host A updated: a new versionName and versionCode, the same app.
const hostA2 = Host('A updated', 'com.example.host_a', '3.2.0', 32);

/// The flavor `--flavor` releases and patches with.
const flavor = 'internal';

late Directory work;

Future<void> main(List<String> args) async {
  const flags = {'--host-versions', '--flavor', '--require-never-run-check'};
  final hostVersions = args.contains('--host-versions');
  final flavored = args.contains('--flavor');
  final requireNeverRunCheck = args.contains('--require-never-run-check');
  final positional = args.where((a) => !a.startsWith('-')).toList();
  if (positional.length > 1 ||
      args.any((a) => a.startsWith('-') && !flags.contains(a)) ||
      // A Flutter from before module versions can't bake a flavor's app ID.
      (hostVersions && flavored) ||
      // The host versions leg never builds an engine without running it.
      (hostVersions && requireNeverRunCheck)) {
    print(
      'Usage: dart scripts/module_e2e.dart [--host-versions] [--flavor] '
      '[--require-never-run-check] [<flutter-version>]',
    );
    exit(64);
  }
  final flutterVersion = positional.firstOrNull;
  work = Directory.systemTemp.createTempSync('module_e2e_');
  await runE2e(
    title:
        'Add-to-app module on Android '
        '(${flutterVersion ?? 'pinned Flutter'}, '
        '${hostVersions ? 'host versions' : 'module versions'}'
        '${flavored ? ', flavor $flavor' : ''})',
    columns: const ['Check', 'Expected', 'Actual', 'Result'],
    body: () => run(
      flutterVersion,
      hostVersions: hostVersions,
      flavored: flavored,
      requireNeverRunCheck: requireNeverRunCheck,
    ),
    tearDown: () async {
      for (final host in [hostA, hostB, hostC]) {
        await Process.run('adb', ['uninstall', host.id]);
      }
      // On a cancel, Gradle and the CLI may still be writing under it.
      try {
        work.deleteSync(recursive: true);
      } on FileSystemException catch (e) {
        print('⚠️  Failed to delete ${work.path}: $e');
      }
    },
  );
}

Future<void> run(
  String? flutterVersion, {
  required bool hostVersions,
  required bool flavored,
  required bool requireNeverRunCheck,
}) async {
  final module = await createModule(work, version: moduleVersion);
  final flavorAppId = flavored ? await addFlavor(module, flavor) : null;
  final releaseVersion = hostVersions ? hostA.version : moduleVersion;
  final flutterArgs = [
    if (flutterVersion != null) '--flutter-version=$flutterVersion',
  ];
  final flavorArgs = [if (flavored) '--flavor=$flavor'];

  await timed(
    'release',
    () => sh(module, 'shorebird', [
      'release',
      'aar',
      '--release-version=$releaseVersion',
      ...flutterArgs,
      ...flavorArgs,
      '-v',
    ]),
  );
  final bundled = await bundledShorebirdYaml(module);
  String? baked(String key) => RegExp(
    '^$key: *(\\S+)',
    multiLine: true,
  ).firstMatch(bundled)?.group(1);
  check(
    'release_version in the AAR',
    hostVersions ? '(none)' : moduleVersion,
    baked('release_version') ?? '(none)',
  );
  if (flavorAppId != null) {
    check('app_id in the AAR', flavorAppId, baked('app_id') ?? '(none)');
  }

  final project = writeHostProject(module);
  final apks = <Host, File>{};
  for (final host in [hostA, hostB, hostA2]) {
    await timed(
      'build host ${host.name}',
      () async => apks[host] = await buildHost(project, host),
    );
  }
  if (!hostVersions) {
    // Last: it edits the AAR the other hosts embed. `patch` rebuilds it.
    await turnOffAutoUpdate(module);
    await timed(
      'build host ${hostC.name}',
      () async => apks[hostC] = await buildHost(project, hostC),
    );
    await Process.run('adb', ['uninstall', hostC.id]);
    await sh(work, 'adb', ['install', apks[hostC]!.path]);
  }

  for (final host in [hostA, hostB]) {
    await Process.run('adb', ['uninstall', host.id]);
    await sh(work, 'adb', ['install', apks[host]!.path]);
    final (:updateLog, :bootLog, :label) = await updateAndBoot(
      'host ${host.name}',
      launcher(host),
    );
    check('host ${host.name} before the patch', 'release', label);
    checkPatchCheck(host, updateLog, releaseVersion, hostVersions);
  }

  setLabel(module, 'patch');
  await timed(
    'patch',
    () => sh(module, 'shorebird', [
      'patch',
      'aar',
      // A patch builds with its release's Flutter; `patch` takes no
      // --flutter-version.
      '--release-version=$releaseVersion',
      ...flavorArgs,
      '-v',
    ]),
  );

  if (!hostVersions) {
    await checkNeverRunGetsPatch(hostA, mustCheck: requireNeverRunCheck);
    await checkLateRun(hostB);
    // Each starts B back on the release, with patch 1 not yet downloaded.
    await reinstall(apks[hostB]!);
    await checkTwoEngines(
      hostB,
      'second engine',
      secondEngineActivity,
      secondEngineRunning,
    );
    await reinstall(apks[hostB]!);
    await checkTwoEngines(
      hostB,
      'engine group',
      engineGroupActivity,
      engineGroupRunning,
    );
    await reinstall(apks[hostB]!);
    await checkTwoEngines(
      hostB,
      'engine destroyed and recreated',
      recreateActivity,
      recreateRunning,
      // Destroyed as soon as it runs, so most likely mid-check.
      checkFirst: false,
    );
    await reinstall(apks[hostB]!);
    await checkBackground(hostB);
    await reinstall(apks[hostB]!);
    await checkBadEntrypoint(hostB, mustCheck: requireNeverRunCheck);
    await reinstall(apks[hostB]!);
    await checkNoAutoUpdate(hostC);
  }
  for (final host in [hostA, hostB]) {
    // updateAndBoot throws on a failed update, so with host versions B's
    // patch check finding no release is the server's answer.
    final (updateLog: _, bootLog: _, :label) = await updateAndBoot(
      'host ${host.name}',
      launcher(host),
      // With the patch downloaded: this launch loads it and never runs it,
      // and the next must still boot it.
      beforeBoot: host == hostA && !hostVersions
          ? () => launchNeverRun(
              host,
              'patch 1 loaded',
              loaded: 1,
              mustCheck: requireNeverRunCheck,
            )
          : null,
    );
    // With host versions only A's version has the release.
    final gets = !hostVersions || host == hostA;
    check(
      'host ${host.name} after the patch',
      gets ? 'patch' : 'release',
      label,
    );
  }

  // `install -r` updates the app in place, keeping its data, as a store
  // update does.
  await sh(work, 'adb', ['install', '-r', apks[hostA2]!.path]);
  // The first launch after the update boots what the updater kept. Its
  // update check runs alongside and may finish before or after the label, so
  // it's read from the second launch.
  final (booted, firstLog) = await launcher(hostA2)(
    until: RegExp('e2e-label: '),
    timeout: bootTimeout,
  );
  check(
    'host A updated to ${hostA2.version}, first launch',
    hostVersions ? 'release' : 'patch',
    booted ? labelIn(firstLog)! : '(no label: exited or ran past $bootTimeout)',
  );
  final (checked, updateLog) = await launcher(hostA2)(
    until: RegExp('Update thread finished|Update failed'),
    timeout: updateTimeout,
  );
  checkUpdated(
    'host A updated',
    checked
        ? updateLog
        : 'Update failed: no update check within $updateTimeout\n$updateLog',
  );
  checkPatchCheck(hostA2, updateLog, releaseVersion, hostVersions);

  if (!hostVersions) {
    await sh(module, 'shorebird', [
      'patches',
      'rollback',
      '--release-version=$releaseVersion',
      '--patch-number=1',
      '--require-change',
      if (flavorAppId != null) '--app-id=$flavorAppId',
    ]);
    await checkNeverRunDropsPatch(hostA2, mustCheck: requireNeverRunCheck);
  }
}

/// With patch 1 just published and [host] on its release: a launch that
/// builds an engine and never runs it must download the patch, so the next
/// launch boots it. Nothing else checks for updates in between: the next
/// launch prints the label of what was installed before it started.
Future<void> checkNeverRunGetsPatch(
  Host host, {
  required bool mustCheck,
}) async {
  final checked = await launchNeverRun(
    host,
    'patch 1 published',
    loaded: null,
    mustCheck: mustCheck,
  );
  await checkNextLaunch(
    host,
    'patch 1 published',
    'patch',
    ran: checked || mustCheck,
  );
}

/// With patch 1, which [host] runs, just rolled back: a launch that builds an
/// engine and never runs it must drop the patch, so the next launch boots the
/// release.
Future<void> checkNeverRunDropsPatch(
  Host host, {
  required bool mustCheck,
}) async {
  final checked = await launchNeverRun(
    host,
    'patch 1 rolled back',
    loaded: 1,
    mustCheck: mustCheck,
  );
  await checkNextLaunch(
    host,
    'patch 1 rolled back',
    'release',
    ran: checked || mustCheck,
  );
}

/// Records that [host]'s launch after the never-run one of [when] prints
/// [want]. When that launch made no check and didn't have to ([ran] is
/// false), there is nothing to see, and the row says so.
Future<void> checkNextLaunch(
  Host host,
  String when,
  String want, {
  required bool ran,
}) => checkLaunch(
  host,
  '${neverRunName(host, when)}: next launch',
  want,
  ran: ran,
);

/// Records, as row [name], that a launch of [host]'s main activity prints
/// [want]. When [ran] is false there is nothing to see, and the row says so.
Future<void> checkLaunch(
  Host host,
  String name,
  String want, {
  bool ran = true,
}) async {
  if (!ran) {
    results.add('| $name | $want | (not required on this Flutter) | - |');
    return;
  }
  final (booted, log) = await launcher(host)(
    until: RegExp('e2e-label: '),
    timeout: bootTimeout,
  );
  final actual = booted
      ? labelIn(log)!
      : '(no label: exited or ran past $bootTimeout)';
  check(name, want, actual);
  if (actual != want) print('$name: its output:\n$log');
}

String neverRunName(Host host, String when) =>
    'host ${host.name} engine built, never run, $when';

/// Launches [host]'s [neverRunActivity], which builds a FlutterEngine and
/// never runs it, and kills the process once its update check finishes, or
/// none has in the time [mustCheck] gives it. Records, from the launch's log,
/// that the engine was built and that its patch check named [loaded], the
/// patch the launch loaded (null for the release), and finished. No patch
/// check fails the run only if [mustCheck]. With a patch loaded, also records
/// that the updater armed and then cleared the boot breadcrumb (updater.rs
/// `report_launch_start`, `report_launch_paused`) and reported no launch
/// success; whether the patch survived shows in the next launch's label.
/// Returns whether it sent a patch check.
Future<bool> launchNeverRun(
  Host host,
  String when, {
  required int? loaded,
  required bool mustCheck,
}) async {
  final pid = await startAndroidApp(host.id, activity: neverRunActivity);
  var log = 'host ${host.name} exited at launch';
  if (pid != null) {
    try {
      final stopwatch = Stopwatch()..start();
      var done = false;
      while (!done) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        log = await dumpLog(pid);
        final limit = mustCheck || log.contains(patchCheckLine)
            ? updateTimeout
            : optionalCheckTimeout;
        // The check may finish before the host logs that the engine is built.
        done =
            stopwatch.elapsed > limit ||
            log.contains('Update thread finished') &&
                log.contains(neverRunBuilt);
      }
    } finally {
      await stopAndroidApp(host.id);
    }
  }
  final name = neverRunName(host, when);
  String seen(String line) => log.contains(line) ? 'logged' : 'not logged';
  check(name, 'built', log.contains(neverRunBuilt) ? 'built' : 'not built');
  if (loaded != null) {
    check('$name: launch start', 'logged', seen('Reporting launch start'));
    check('$name: launch paused', 'logged', seen('Reporting launch paused.'));
    check(
      '$name: launch success',
      'not logged',
      seen('Reporting successful launch'),
    );
  }
  final patchCheck = RegExp(
    '$patchCheckLine: (.*)',
  ).firstMatch(log)?.group(1);
  if (patchCheck == null && !mustCheck) {
    results.add(
      '| $name: patch check | (not required on this Flutter) | none | - |',
    );
  } else {
    check(
      '$name: patch check current_patch_number',
      loaded == null ? 'None' : 'Some($loaded)',
      patchCheck == null
          ? '(no patch check in ${updateTimeout.inSeconds} s)'
          : RegExp(
                  r'current_patch_number: (None|Some\(\d+\))',
                ).firstMatch(patchCheck)?.group(1) ??
                '(not in the request)',
    );
  }
  if (patchCheck != null) {
    check(
      '$name: update check',
      'finished',
      log.contains('Update failed')
          ? 'failed'
          : log.contains('Update thread finished')
          ? 'finished'
          : 'not finished',
    );
  }
  if (failed) print('$name: its output:\n$log');
  return patchCheck != null;
}

/// Installs host B's [apk] afresh, with no updater state.
Future<void> reinstall(File apk) async {
  await Process.run('adb', ['uninstall', hostB.id]);
  await sh(work, 'adb', ['install', apk.path]);
}

/// With patch 1 just published and [host] on its release: [lateRunActivity]
/// builds an engine, and runs it once the update check has finished (or after
/// [optionalCheckTimeout] if no check started). It must run the release it was
/// built with, finish its update check and report launch success, and the
/// next launch must boot the patch.
Future<void> checkLateRun(Host host) async {
  final name = 'host ${host.name} engine run late';
  final log = await launchTwoPart(
    host,
    lateRunActivity,
    ready: (log) => updateEnded(log)
        ? true
        : log.contains(patchCheckLine)
        ? null
        : false,
    marker: lateRunRunning,
    done: (log, after) =>
        labelIn(after) != null &&
        updateEnded(log) &&
        log.contains('Reporting successful launch'),
  );
  final after = log.split(lateRunRunning).skip(1).join(lateRunRunning);
  check('$name: runs', 'release', labelIn(after) ?? '(no label after the run)');
  check('$name: update check', 'finished', updateResult(log));
  check(
    '$name: launch success',
    'logged',
    log.contains('Reporting successful launch') ? 'logged' : 'not logged',
  );
  printIfFailed(name, log);
  await checkLaunch(host, '$name: next launch', 'patch');
}

/// With patch 1 just published and [host] on its release: [activity] builds
/// and runs an engine, then, when started again, prints [marker] and runs a
/// second engine. With [checkFirst] it is started again once the update check
/// has ended, which must be before engine 2; without it, once engine 1 prints
/// its label, and the check must end by the time engine 2 has run. Both
/// engines must run the release, and the next launch must boot the patch.
/// [shape] names the rows.
Future<void> checkTwoEngines(
  Host host,
  String shape,
  String activity,
  String marker, {
  bool checkFirst = true,
}) async {
  final name = 'host ${host.name} $shape';
  final log = await launchTwoPart(
    host,
    activity,
    ready: (log) =>
        labelIn(log) != null && (!checkFirst || updateEnded(log)) ? true : null,
    marker: marker,
    done: (log, after) =>
        labelIn(after) != null && (checkFirst || updateEnded(log)),
  );
  final parts = log.split(marker);
  check(
    '$name: engine 1 runs',
    'release',
    labelIn(parts.first) ?? '(no label)',
  );
  check(
    checkFirst ? '$name: update check before engine 2' : '$name: update check',
    'finished',
    // With checkFirst, only before engine 2: a check that ends after it
    // proves nothing.
    updateResult(checkFirst ? parts.first : log),
  );
  check(
    '$name: engine 2 runs',
    'release',
    parts.length < 2
        ? '(engine 2 never ran)'
        : labelIn(parts.skip(1).join(marker)) ?? '(no label)',
  );
  printIfFailed(name, log);
  await checkLaunch(host, '$name: next launch', 'patch');
}

/// With patch 1 just published and [host] on its release: [backgroundReceiver]
/// builds and runs an engine with no activity. It must run the release,
/// finish its update check and report launch success, and the next launch
/// must boot the patch.
Future<void> checkBackground(Host host) async {
  final name = 'host ${host.name} started in the background';
  // -f 32 (FLAG_INCLUDE_STOPPED_PACKAGES): the host was force-stopped, and a
  // stopped app gets no broadcast without it.
  await sh(work, 'adb', [
    'shell',
    'am',
    'broadcast',
    '-f',
    '32',
    '-n',
    '${host.id}/$backgroundReceiver',
  ]);
  final log = await followStarted(
    host,
    until: (log) =>
        labelIn(log) != null &&
        updateEnded(log) &&
        log.contains('Reporting successful launch'),
    timeout: updateTimeout,
  );
  check('$name: runs', 'release', labelIn(log) ?? '(no label)');
  check('$name: update check', 'finished', updateResult(log));
  check(
    '$name: launch success',
    'logged',
    log.contains('Reporting successful launch') ? 'logged' : 'not logged',
  );
  printIfFailed(name, log);
  await checkLaunch(host, '$name: next launch', 'patch');
}

/// With patch 1 just published and [host] on its release:
/// [badEntrypointActivity] builds an engine and asks it to run a Dart
/// entrypoint the app doesn't have. It must run nothing, the process must
/// live on, and its update check must finish, so the next launch boots the
/// patch. No patch check fails the run only if [mustCheck], as for a
/// never-run engine.
Future<void> checkBadEntrypoint(Host host, {required bool mustCheck}) async {
  final name = 'host ${host.name} entrypoint fails to run';
  final pid = await startAndroidApp(host.id, activity: badEntrypointActivity);
  var log = 'host ${host.name} exited at launch';
  var alive = false;
  if (pid != null) {
    try {
      final stopwatch = Stopwatch()..start();
      while (true) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        log = await dumpLog(pid);
        if (updateEnded(log) && log.contains(badEntrypointRunning)) break;
        final limit = mustCheck || log.contains(patchCheckLine)
            ? updateTimeout
            : optionalCheckTimeout;
        if (stopwatch.elapsed > limit) break;
      }
      alive =
          await waitForAndroidApp(
            host.id,
            running: true,
            timeout: Duration.zero,
          ) ==
          pid;
    } finally {
      await stopAndroidApp(host.id);
    }
  }
  check(
    '$name: asked to run',
    'logged',
    log.contains(badEntrypointRunning) ? 'logged' : 'not logged',
  );
  check('$name: runs', 'nothing', labelIn(log) ?? 'nothing');
  check('$name: process', 'alive', alive ? 'alive' : 'gone');
  final checked = log.contains(patchCheckLine);
  if (!checked && !mustCheck) {
    results.add(
      '| $name: update check | (not required on this Flutter) | none | - |',
    );
  } else {
    check('$name: update check', 'finished', updateResult(log));
  }
  printIfFailed(name, log);
  await checkLaunch(
    host,
    '$name: next launch',
    'patch',
    ran: checked || mustCheck,
  );
}

/// With patch 1 just published: [host], built with `auto_update: false`, must
/// send no patch check in [optionalCheckTimeout], and so its next launch
/// still boots the release.
Future<void> checkNoAutoUpdate(Host host) async {
  final name = 'host ${host.name} auto_update: false';
  final pid = await startAndroidApp(host.id, activity: hostActivity);
  var log = 'host ${host.name} exited at launch';
  if (pid != null) {
    try {
      // The updater sends its check within a second or two of starting when
      // it checks at all.
      await Future<void>.delayed(optionalCheckTimeout);
      log = await dumpLog(pid);
    } finally {
      await stopAndroidApp(host.id);
    }
  }
  check('$name: runs', 'release', labelIn(log) ?? '(no label)');
  check(
    '$name: patch check',
    'none',
    log.contains(patchCheckLine) ? 'sent' : 'none',
  );
  printIfFailed(name, log);
  await checkLaunch(host, '$name: next launch', 'release');
}

/// Waits for [host], started by something other than [startAndroidApp], to
/// have a process, then polls its log until [until] holds of it or [timeout]
/// passes. Stops the app and returns its log.
Future<String> followStarted(
  Host host, {
  required bool Function(String log) until,
  required Duration timeout,
}) async {
  final pid = await waitForAndroidApp(
    host.id,
    running: true,
    timeout: const Duration(seconds: 10),
  );
  if (pid == null) return 'host ${host.name} never started';
  try {
    var log = '';
    final stopwatch = Stopwatch()..start();
    while (stopwatch.elapsed < timeout) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      log = await dumpLog(pid);
      if (until(log)) break;
    }
    return log;
  } finally {
    await stopAndroidApp(host.id);
  }
}

/// Prints [log] when a row named [name] failed, since a row alone doesn't
/// say why.
void printIfFailed(String name, String log) {
  if (results.any((r) => r.contains(name) && r.endsWith('❌ |'))) {
    print('$name: its output:\n$log');
  }
}

/// Sets `auto_update: false` in the shorebird.yaml bundled in [module]'s
/// release AAR, in place, as a customer who checks from their own code ships
/// it. Gradle reads a local Maven repo's files directly, so the next host
/// built embeds it.
Future<void> turnOffAutoUpdate(Directory module) async {
  final yaml = await bundledShorebirdYaml(module);
  final edited = RegExp('^auto_update:', multiLine: true).hasMatch(yaml)
      ? yaml.replaceFirst(
          RegExp(r'^auto_update:.*$', multiLine: true),
          'auto_update: false',
        )
      : '${yaml.endsWith('\n') ? yaml : '$yaml\n'}auto_update: false\n';
  final staging = Directory('${work.path}/aar_edit');
  File('${staging.path}/assets/flutter_assets/shorebird.yaml')
    ..parent.createSync(recursive: true)
    ..writeAsStringSync(edited);
  await sh(staging, 'jar', [
    'uf',
    releaseAar(module).path,
    'assets/flutter_assets/shorebird.yaml',
  ]);
  check(
    "auto_update in host ${hostC.name}'s AAR",
    'false',
    RegExp(
          r'^auto_update: *(\S+)',
          multiLine: true,
        ).firstMatch(await bundledShorebirdYaml(module))?.group(1) ??
        '(none)',
  );
}

/// Whether [log] shows an update check that ended, finished or failed.
bool updateEnded(String log) =>
    log.contains('Update thread finished') || log.contains('Update failed');

/// How the update check in [log] ended, for a row.
String updateResult(String log) => log.contains('Update failed')
    ? 'failed'
    : log.contains('Update thread finished')
    ? 'finished'
    : 'not finished';

/// Starts [host]'s [activity], polls its log until [ready] says it is (true),
/// then starts the activity again, which runs its second part, and polls until
/// [done] holds of the whole log and of the part after [marker]. [ready]
/// returning null means "not yet, but keep waiting up to [updateTimeout]";
/// false means "not yet", up to [optionalCheckTimeout]. Each wait ends at
/// its limit anyway, so a host that never gets there shows in the rows. Stops
/// the app and returns its log.
Future<String> launchTwoPart(
  Host host,
  String activity, {
  required bool? Function(String log) ready,
  required String marker,
  required bool Function(String log, String after) done,
}) async {
  final pid = await startAndroidApp(host.id, activity: activity);
  if (pid == null) return 'host ${host.name} exited at launch';
  try {
    var log = '';
    final stopwatch = Stopwatch()..start();
    while (true) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      log = await dumpLog(pid);
      final state = ready(log);
      if (state ?? false) break;
      final limit = state == null ? updateTimeout : optionalCheckTimeout;
      if (stopwatch.elapsed > limit) break;
    }
    // The activity is singleTop: this reaches its onNewIntent.
    await sh(work, 'adb', [
      'shell',
      'am',
      'start',
      '-n',
      '${host.id}/$activity',
    ]);
    stopwatch.reset();
    while (stopwatch.elapsed < updateTimeout) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
      log = await dumpLog(pid);
      final after = log.split(marker).skip(1).join(marker);
      if (log.contains(marker) && done(log, after)) break;
    }
    return log;
  } finally {
    await stopAndroidApp(host.id);
  }
}

/// The start of the line the updater logs with each patch check it sends.
const patchCheckLine = 'Sending patch check request';

/// Everything process [pid] has logged so far. A dump, not a followed logcat:
/// logd files lines by timestamp, and a follower skips one filed behind what
/// it already read.
Future<String> dumpLog(String pid) async {
  final dump = await Process.run(
    'adb',
    ['logcat', '-d', '--pid=$pid'],
    stdoutEncoding: const Utf8Codec(allowMalformed: true),
  );
  if (dump.exitCode != 0) throw Exception('adb logcat -d: ${dump.stderr}');
  return dump.stdout as String;
}

/// Records whether the update check in [log] finished, rather than failing
/// (a network error or a server error), so that "no patch" is the server's
/// answer. Prints [log] when it failed, since the row alone doesn't say why.
void checkUpdated(String name, String log) {
  final updateFailed = log.contains('Update failed');
  check(
    '$name: update check',
    'finished',
    updateFailed ? 'failed' : 'finished',
  );
  if (updateFailed) print('--- $name: update launch log\n$log');
}

/// Records a row of the report, failing the run if [actual] isn't [want].
void check(String name, String want, String actual) {
  final ok = want == actual;
  if (!ok) failed = true;
  results.add('| $name | $want | $actual | ${ok ? '✅' : '❌'} |');
}

/// Checks the fields [host]'s updater sent in its patch check, from the line
/// it logs (updater network.rs `log_line`). With module versions that's the
/// module's release version and the host's bundle ID and version. With host
/// versions each host sends its own version as the release version, so only
/// that is checked.
void checkPatchCheck(
  Host host,
  String log,
  String releaseVersion,
  bool hostVersions,
) {
  final line = RegExp(
    'Sending patch check request: (.*)',
  ).firstMatch(log)?.group(1);
  // Updaters before network.rs `log_line` printed the request with Debug,
  // which quotes each string.
  String field(String name) => line == null
      ? '(no patch check logged)'
      : RegExp('$name: "?([^,"]+)').firstMatch(line)?.group(1) ?? '(none)';
  final prefix = 'host ${host.name} patch check';
  check(
    '$prefix release_version',
    hostVersions ? host.version : releaseVersion,
    field('release_version'),
  );
  if (hostVersions) return;
  check('$prefix host_bundle_id', host.id, field('host_bundle_id'));
  check('$prefix host_version', host.version, field('host_version'));
}

/// The generated (bundled) shorebird.yaml in the AAR the release built.
Future<String> bundledShorebirdYaml(Directory module) async {
  final result = await Process.run('unzip', [
    '-p',
    releaseAar(module).path,
    'assets/flutter_assets/shorebird.yaml',
  ]);
  if (result.exitCode != 0) throw Exception('unzip: ${result.stderr}');
  return result.stdout as String;
}

/// The AAR `shorebird release aar` (or `patch aar`, which rebuilds it) left
/// in [module]'s local Maven repo.
File releaseAar(Directory module) => File(
  '${module.path}/build/host/outputs/repo/com/example/e2e_module/'
  'flutter_release/1.0/flutter_release-1.0.aar',
);

/// Writes a native Android app that embeds the module's release AAR from its
/// local Maven repo, as `shorebird release aar` tells customers to, and opens
/// a FlutterActivity. Its application ID and version are Gradle properties,
/// so one project builds every [Host]. It borrows the module template's
/// Gradle wrapper and Android Gradle Plugin version, which the pinned Flutter
/// keeps working together.
Directory writeHostProject(Directory module) {
  final project = Directory('${work.path}/host')..createSync();
  final template = Directory('${module.path}/.android');
  final agp = RegExp(
    r'''id ["']com\.android\.library["'] version ["']([^"']+)["']''',
  ).firstMatch(File('${template.path}/settings.gradle').readAsStringSync());
  if (agp == null) {
    throw Exception(
      "Can't find the Android Gradle Plugin version in the module template's "
      'settings.gradle.',
    );
  }
  for (final name in [
    'gradlew',
    'gradle/wrapper/gradle-wrapper.jar',
    'gradle/wrapper/gradle-wrapper.properties',
  ]) {
    final to = File('${project.path}/$name')
      ..parent.createSync(recursive: true);
    File('${template.path}/$name').copySync(to.path);
  }
  final sdk =
      Platform.environment['ANDROID_HOME'] ??
      Platform.environment['ANDROID_SDK_ROOT'] ??
      '${Platform.environment['HOME']}/Library/Android/sdk';
  final downloadUrl =
      (Platform.environment['SHOREBIRD_DOWNLOAD_URL'] ??
              'https://download.shorebird.dev')
          .replaceFirst(RegExp(r'/$'), '');
  final files = {
    'local.properties': 'sdk.dir=$sdk\n',
    'gradle.properties': 'android.useAndroidX=true\n',
    'settings.gradle':
        '''
pluginManagement {
    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}
plugins {
    id "com.android.application" version "${agp.group(1)}" apply false
}
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
        maven { url = uri("${module.path}/build/host/outputs/repo") }
        maven { url = uri("$downloadUrl/download.flutter.io") }
    }
}
include ":app"
''',
    'app/build.gradle': '''
plugins {
    id "com.android.application"
}
android {
    namespace = "com.example.host"
    compileSdk = 36
    defaultConfig {
        applicationId = providers.gradleProperty("hostId").get()
        minSdk = 24
        targetSdk = 36
        versionCode = providers.gradleProperty("hostCode").get().toInteger()
        versionName = providers.gradleProperty("hostName").get()
    }
    buildTypes {
        release {
            signingConfig = signingConfigs.debug
        }
    }
}
dependencies {
    releaseImplementation "com.example.e2e_module:flutter_release:1.0"
}
''',
    'app/src/main/AndroidManifest.xml':
        '''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application android:label="host">
        <activity
            android:name="$hostActivity"
            android:exported="true"
            android:theme="@android:style/Theme.Black.NoTitleBar">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
        <activity
            android:name="$neverRunActivity"
            android:exported="true" />
        <activity
            android:name="$lateRunActivity"
            android:exported="true"
            android:launchMode="singleTop" />
        <activity
            android:name="$secondEngineActivity"
            android:exported="true"
            android:launchMode="singleTop" />
        <activity
            android:name="$engineGroupActivity"
            android:exported="true"
            android:launchMode="singleTop" />
        <activity
            android:name="$recreateActivity"
            android:exported="true"
            android:launchMode="singleTop" />
        <activity
            android:name="$badEntrypointActivity"
            android:exported="true" />
        <receiver
            android:name="$backgroundReceiver"
            android:exported="true" />
    </application>
</manifest>
''',
    'app/src/main/java/com/example/host/MainActivity.java': '''
package com.example.host;

import io.flutter.embedding.android.FlutterActivity;

public class MainActivity extends FlutterActivity {}
''',
    'app/src/main/java/com/example/host/NeverRunActivity.java':
        '''
package com.example.host;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import io.flutter.embedding.engine.FlutterEngine;

// Builds a FlutterEngine, and with it the Shell, and never runs it: no Dart
// entrypoint.
public class NeverRunActivity extends Activity {
    private FlutterEngine engine;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        engine = new FlutterEngine(this);
        Log.i("e2e", "$neverRunBuilt");
    }
}
''',
    'app/src/main/java/com/example/host/LateRunActivity.java':
        '''
package com.example.host;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint;

// Builds a FlutterEngine, and runs its Dart entrypoint only when started
// again.
public class LateRunActivity extends Activity {
    private FlutterEngine engine;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        engine = new FlutterEngine(this);
        Log.i("e2e", "e2e-late-run: engine built");
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (engine.getDartExecutor().isExecutingDart()) return;
        Log.i("e2e", "$lateRunRunning");
        engine.getDartExecutor().executeDartEntrypoint(
            DartEntrypoint.createDefault());
    }
}
''',
    'app/src/main/java/com/example/host/SecondEngineActivity.java':
        '''
package com.example.host;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint;

// Builds and runs a FlutterEngine, and builds and runs a second, in the same
// process, when started again.
public class SecondEngineActivity extends Activity {
    private FlutterEngine first;
    private FlutterEngine second;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        first = new FlutterEngine(this);
        first.getDartExecutor().executeDartEntrypoint(
            DartEntrypoint.createDefault());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (second != null) return;
        second = new FlutterEngine(this);
        Log.i("e2e", "$secondEngineRunning");
        second.getDartExecutor().executeDartEntrypoint(
            DartEntrypoint.createDefault());
    }
}
''',
    'app/src/main/java/com/example/host/EngineGroupActivity.java':
        '''
package com.example.host;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineGroup;

// Runs an engine made by a FlutterEngineGroup, and spawns and runs a second
// from the group, in the same process, when started again.
public class EngineGroupActivity extends Activity {
    private FlutterEngineGroup group;
    private FlutterEngine first;
    private FlutterEngine second;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        group = new FlutterEngineGroup(this);
        first = group.createAndRunDefaultEngine(this);
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (second != null) return;
        Log.i("e2e", "$engineGroupRunning");
        second = group.createAndRunDefaultEngine(this);
    }
}
''',
    'app/src/main/java/com/example/host/RecreateActivity.java':
        '''
package com.example.host;

import android.app.Activity;
import android.content.Intent;
import android.os.Bundle;
import android.util.Log;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint;

// Builds and runs a FlutterEngine, and when started again destroys it and
// builds and runs a new one, in the same process.
public class RecreateActivity extends Activity {
    private FlutterEngine engine;
    private boolean recreated;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        engine = new FlutterEngine(this);
        engine.getDartExecutor().executeDartEntrypoint(
            DartEntrypoint.createDefault());
    }

    @Override
    protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        if (recreated) return;
        recreated = true;
        engine.destroy();
        engine = new FlutterEngine(this);
        Log.i("e2e", "$recreateRunning");
        engine.getDartExecutor().executeDartEntrypoint(
            DartEntrypoint.createDefault());
    }
}
''',
    'app/src/main/java/com/example/host/BackgroundReceiver.java': '''
package com.example.host;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.Handler;
import android.os.Looper;
import android.util.Log;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint;

// Builds and runs a FlutterEngine from a broadcast, with no activity and so
// no screen. It holds the broadcast open (goAsync) so the process isn't
// treated as idle while the update check runs; 50 s is under the 60 s a
// background broadcast may take.
public class BackgroundReceiver extends BroadcastReceiver {
    private static FlutterEngine engine;

    @Override
    public void onReceive(Context context, Intent intent) {
        if (engine != null) return;
        final PendingResult pending = goAsync();
        engine = new FlutterEngine(context.getApplicationContext());
        Log.i("e2e", "e2e-background: running");
        engine.getDartExecutor().executeDartEntrypoint(
            DartEntrypoint.createDefault());
        new Handler(Looper.getMainLooper()).postDelayed(new Runnable() {
            @Override
            public void run() {
                pending.finish();
            }
        }, 50000);
    }
}
''',
    'app/src/main/java/com/example/host/BadEntrypointActivity.java':
        '''
package com.example.host;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint;

// Builds a FlutterEngine and asks it to run a Dart entrypoint the app doesn't
// have, so no Dart runs.
public class BadEntrypointActivity extends Activity {
    private FlutterEngine engine;

    @Override
    protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        engine = new FlutterEngine(this);
        Log.i("e2e", "$badEntrypointRunning");
        engine.getDartExecutor().executeDartEntrypoint(new DartEntrypoint(
            FlutterInjector.instance().flutterLoader().findAppBundlePath(),
            "e2eNoSuchEntrypoint"));
    }
}
''',
  };
  for (final MapEntry(key: path, value: contents) in files.entries) {
    File('${project.path}/$path')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(contents);
  }
  return project;
}

/// Builds [host] from [project] and returns its APK, copied out of the
/// build directory the next build overwrites.
Future<File> buildHost(Directory project, Host host) async {
  await sh(project, '${project.path}/gradlew', [
    ':app:assembleRelease',
    '-PhostId=${host.id}',
    '-PhostName=${host.versionName}',
    '-PhostCode=${host.versionCode}',
  ]);
  return File(
    '${project.path}/app/build/outputs/apk/release/app-release.apk',
  ).copySync('${work.path}/host-${host.id}-${host.version}.apk');
}

/// Launches [host] (installed) and reads its log until a line matches
/// `until`. See [Launch].
Launch launcher(Host host) =>
    ({required RegExp until, required Duration timeout}) async {
      final pid = await startAndroidApp(host.id, activity: hostActivity);
      if (pid == null) return (false, 'host ${host.name} exited at launch');
      try {
        // Polls dumps rather than following logcat, which misses lines
        // (see [dumpLog]): a followed logcat missed the label in about one
        // launch in 40.
        final stopwatch = Stopwatch()..start();
        var log = '';
        while (stopwatch.elapsed < timeout) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          log = await dumpLog(pid);
          if (until.hasMatch(log)) return (true, log);
        }
        return (false, log);
      } finally {
        await stopAndroidApp(host.id);
      }
    };
