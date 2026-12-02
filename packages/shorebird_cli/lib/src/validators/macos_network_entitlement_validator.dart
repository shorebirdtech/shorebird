import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/flutter_version_constraints.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/apple/plist.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/validators/validators.dart';

/// Checks that the macOS app has the entitlements Shorebird needs.
///
/// Without the network client entitlement, the app can't make network
/// requests, so Shorebird can't check for patches. Without the allow unsigned
/// executable memory entitlement, an engine that loads a patch's machine code
/// can't run it: every x86_64 engine, and the arm64 engine before
/// [macosArm64InterpreterConstraint]. An Apple Silicon-only build (Flutter's
/// `enable-macos-arm64-only` setting) on a Flutter that meets that constraint
/// runs patches through the interpreter, so it may leave that entitlement out.
///
/// The Flutter checked is the one in scope. A release checks before its
/// `--flutter-version` is installed, so it passes
/// `checkExecutableMemory: false` there and checks that entitlement once the
/// Flutter it builds with is (see `MacosReleaser`).
class MacosEntitlementsValidator extends Validator {
  /// Creates a validator; [checkExecutableMemory] false checks only the
  /// network client entitlement.
  MacosEntitlementsValidator({this.checkExecutableMemory = true});

  /// Whether to check the allow unsigned executable memory entitlement.
  final bool checkExecutableMemory;

  /// The entitlements plist key for the Outgoing Connections (Client)
  /// entitlement, which allows macOS apps to make network requests.
  static const networkClientEntitlementKey =
      'com.apple.security.network.client';

  /// The entitlements plist key for the Allow Unsigned Executable Memory
  /// entitlement, which allows the app to run code not included in the original
  /// binary (e.g. patches).
  static const allowUnsignedExecutableMemoryKey =
      'com.apple.security.cs.allow-unsigned-executable-memory';

  Directory? get _macosDirectory {
    final projectRoot = shorebirdEnv.getFlutterProjectRoot();
    if (projectRoot == null) {
      return null;
    }

    return Directory(p.join(projectRoot.path, 'macos'));
  }

  /// The entitlements plist file for the release build. This lives in
  /// project_root/macos/Runner/Release.entitlements, where "Runner" may have
  /// been renamed.
  File? get _releaseEntitlementsPlist {
    final entitlementParentCandidateDirectories = _macosDirectory!
        .listSync()
        .whereType<Directory>();

    for (final appDir in entitlementParentCandidateDirectories) {
      final entitlementsPlist = File(
        p.join(appDir.path, 'Release.entitlements'),
      );

      if (entitlementsPlist.existsSync()) {
        return entitlementsPlist;
      }
    }

    return null;
  }

  @override
  String get description => 'macOS app has correct entitlements';

  @override
  bool canRunInCurrentContext() => _macosDirectory?.existsSync() ?? false;

  @override
  String? get incorrectContextMessage =>
      '''
The ${_macosDirectory?.path ?? 'macos'} directory does not exist.

The command you are running must be run within a Flutter app project that supports the macOS platform.''';

  @override
  Future<List<ValidationIssue>> validate() async {
    if (_releaseEntitlementsPlist == null) {
      return [
        const ValidationIssue(
          severity: ValidationIssueSeverity.error,
          message: 'Unable to find a Release.entitlements file',
        ),
      ];
    }

    final plistFile = _releaseEntitlementsPlist!;
    final required = {
      networkClientEntitlementKey: 'Outgoing Connections',
      if (checkExecutableMemory && await requiresExecutableMemory())
        allowUnsignedExecutableMemoryKey: 'Allow Unsigned Executable Memory',
    };
    return [
      for (final MapEntry(key: key, value: name) in required.entries)
        if (!hasEntitlement(plistFile: plistFile, key: key))
          ValidationIssue(
            severity: ValidationIssueSeverity.error,
            message:
                '${plistFile.path} is missing the $name ($key) entitlement.',
            fix: () => addEntitlementToPlist(plistFile, key: key),
          ),
    ];
  }

  /// Flutter's setting that builds macOS release and profile apps for arm64
  /// only, rather than universal (arm64 and x86_64).
  static const macosArm64OnlyConfigKey = 'enable-macos-arm64-only';

  /// The environment variable that sets [macosArm64OnlyConfigKey] when
  /// neither the project nor `flutter config` sets it.
  static const macosArm64OnlyEnvironmentVariable = 'FLUTTER_MACOS_ARM64_ONLY';

  /// Whether the app needs the allow unsigned executable memory entitlement:
  /// unless its build is Apple Silicon only and the Flutter in scope runs
  /// arm64 patches through the interpreter.
  @visibleForTesting
  Future<bool> requiresExecutableMemory() async {
    final version = await shorebirdFlutter.getVersion();
    if (version == null ||
        !macosArm64InterpreterConstraint.isSatisfiedBy(
          version: version,
          revision: shorebirdEnv.flutterRevision,
        )) {
      return true;
    }
    return !_isMacosArm64Only();
  }

  /// Whether Flutter builds this project's macOS release for arm64 only,
  /// resolved as Flutter resolves the setting: the project's pubspec.yaml
  /// (`flutter: config:`), then `flutter config`, then the environment
  /// variable.
  bool _isMacosArm64Only() {
    final projectConfig = shorebirdEnv.getPubspecYaml()?.flutter?['config'];
    if (projectConfig is Map &&
        projectConfig[macosArm64OnlyConfigKey] is bool) {
      return projectConfig[macosArm64OnlyConfigKey] as bool;
    }
    final globalValue = shorebirdFlutter.getConfig()[macosArm64OnlyConfigKey];
    if (globalValue == 'true') return true;
    if (globalValue == 'false') return false;
    return platform.environment[macosArm64OnlyEnvironmentVariable]
            ?.toLowerCase() ==
        'true';
  }

  /// Whether the given entitlements plist file has the entitlement [key].
  @visibleForTesting
  static bool hasEntitlement({required File plistFile, required String key}) =>
      Plist(file: plistFile).properties[key] == true;

  /// Adds the entitlement [key] to the given entitlements plist file.
  @visibleForTesting
  static void addEntitlementToPlist(
    File entitlementsPlist, {
    required String key,
  }) {
    final plist = Plist(file: entitlementsPlist);
    plist.properties[key] = true;
    entitlementsPlist.writeAsStringSync(plist.toString());
  }
}
