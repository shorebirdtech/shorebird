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
//            [<flutter-version>]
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
//
// Module versions (the default): the module is released as 1.0.0+1. Both
// hosts boot the patch, A keeps it once updated to a new version, and each
// host's patch check names the module's release_version, its own
// host_bundle_id, and its own version as host_version. Events carry the same
// three fields, read from the same config (updater events.rs); the updater's
// fixtures cover their encoding.
//
// Built, never run: between host A downloading the patch and booting it, a
// launch of A builds a FlutterEngine and never runs it (add-to-app hosts may
// keep one warm), then the process is killed. That launch loaded the patch,
// so the updater armed its boot breadcrumb, and building the Shell must clear
// it: the next launch boots the patch rather than marking it bad. The
// never-run launch's log must show the updater armed the breadcrumb (launch
// start) and cleared it (launch paused), and reported no launch success, which
// would clear it too and hide a missing pause. Engines with
// shorebirdtech/flutter#469 also check for updates once the engine is built,
// and that check must name the patch the launch loaded; older ones don't check
// until an engine runs. TODO(eseidel): require the check once the Flutter the
// CLI pins has #469.
// The host versions leg skips this: its older Flutter reports success when
// the engine is built, so it has no pause to check.
//
// Host versions (--host-versions): the module is released as host A's
// version. A boots the patch; B, a version with no release, keeps running
// what it shipped, as does A once updated to a version with no release.
//
// Prerequisites: those of boot_recovery_e2e.dart's android mode (the CLI's
// `shorebird` on PATH and signed in, a booted emulator adb sees, Java), and
// the Android SDK at ANDROID_HOME.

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

/// The host activity that builds a FlutterEngine and never runs it.
const neverRunActivity = 'com.example.host.NeverRunActivity';

/// What [neverRunActivity] prints once its FlutterEngine is built.
const neverRunBuilt = 'e2e-never-run: engine built';

/// Host A updated: a new versionName and versionCode, the same app.
const hostA2 = Host('A updated', 'com.example.host_a', '3.2.0', 32);

/// The flavor `--flavor` releases and patches with.
const flavor = 'internal';

late Directory work;

Future<void> main(List<String> args) async {
  const flags = {'--host-versions', '--flavor'};
  final hostVersions = args.contains('--host-versions');
  final flavored = args.contains('--flavor');
  final positional = args.where((a) => !a.startsWith('-')).toList();
  if (positional.length > 1 ||
      args.any((a) => a.startsWith('-') && !flags.contains(a)) ||
      // A Flutter from before module versions can't bake a flavor's app ID.
      (hostVersions && flavored)) {
    print(
      'Usage: dart scripts/module_e2e.dart [--host-versions] [--flavor] '
      '[<flutter-version>]',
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
    body: () =>
        run(flutterVersion, hostVersions: hostVersions, flavored: flavored),
    tearDown: () async {
      for (final host in [hostA, hostB]) {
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

  for (final host in [hostA, hostB]) {
    // updateAndBoot throws on a failed update, so with host versions B's
    // patch check finding no release is the server's answer.
    final (:updateLog, bootLog: _, :label) = await updateAndBoot(
      'host ${host.name}',
      launcher(host),
      // Between downloading the patch and booting it.
      beforeBoot: host == hostA && !hostVersions
          ? () => checkBuiltNeverRun(host)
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
}

/// Launches [host]'s [neverRunActivity], which builds a FlutterEngine and
/// never runs it, and kills the process once the engine is built and a few
/// seconds have passed. Records, from the launch's log, that the engine was
/// built, that the updater armed and then cleared the boot breadcrumb
/// (updater.rs `report_launch_start`, `report_launch_paused`), and that it
/// reported no launch success. If it sent a patch check, that must name the
/// loaded patch. Whether the patch survived shows in the next launch's label.
Future<void> checkBuiltNeverRun(Host host) async {
  final pid = await startAndroidApp(host.id, activity: neverRunActivity);
  var log = 'host ${host.name} exited at launch';
  var built = false;
  if (pid != null) {
    try {
      final logcat = await Process.start('adb', ['logcat', '--pid=$pid']);
      (built, log) = await watch(
        logcat,
        until: RegExp(neverRunBuilt),
        timeout: bootTimeout,
      );
      if (built) {
        // Give anything the built engine starts on its own (an update check),
        // and a launch success that must not appear, time to log.
        await Future<void>.delayed(const Duration(seconds: 5));
        final dump = await Process.run('adb', ['logcat', '-d', '--pid=$pid']);
        if (dump.exitCode != 0) {
          throw Exception('adb logcat -d: ${dump.stderr}');
        }
        log = dump.stdout as String;
      }
    } finally {
      await stopAndroidApp(host.id);
    }
  }
  final name = 'host ${host.name} engine built, never run';
  String seen(String line) => log.contains(line) ? 'logged' : 'not logged';
  check(name, 'built', built ? 'built' : 'not built');
  check('$name: launch start', 'logged', seen('Reporting launch start'));
  check('$name: launch paused', 'logged', seen('Reporting launch paused.'));
  check(
    '$name: launch success',
    'not logged',
    seen('Reporting successful launch'),
  );
  final patchCheck = RegExp(
    'Sending patch check request: (.*)',
  ).firstMatch(log)?.group(1);
  if (patchCheck == null) {
    results.add('| $name: patch check | (not required yet) | none | - |');
  } else {
    check(
      '$name: patch check current_patch_number',
      '1',
      RegExp(
            r'current_patch_number: Some\((\d+)\)',
          ).firstMatch(patchCheck)?.group(1) ??
          '(none)',
    );
  }
  if (failed) print('$name: its output:\n$log');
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
  final aar = File(
    '${module.path}/build/host/outputs/repo/com/example/e2e_module/'
    'flutter_release/1.0/flutter_release-1.0.aar',
  );
  final result = await Process.run('unzip', [
    '-p',
    aar.path,
    'assets/flutter_assets/shorebird.yaml',
  ]);
  if (result.exitCode != 0) throw Exception('unzip: ${result.stderr}');
  return result.stdout as String;
}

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
        final logcat = await Process.start('adb', ['logcat', '--pid=$pid']);
        return await watch(logcat, until: until, timeout: timeout);
      } finally {
        await stopAndroidApp(host.id);
      }
    };
