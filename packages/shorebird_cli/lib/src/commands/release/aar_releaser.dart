import 'dart:io';

import 'package:io/io.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/commands/build_preconditions.dart';
import 'package:shorebird_cli/src/commands/release/releaser.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_android_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';

/// {@template aar_releaser}
/// Functions to create an aar release.
/// {@endtemplate}
class AarReleaser extends Releaser {
  /// {@macro aar_releaser}
  AarReleaser({
    required super.argResults,
    required super.flavor,
    required super.target,
  });

  /// The build number of the aar (1.0). Forwarded to the --build-number
  /// argument of the flutter build aar command.
  String get buildNumber => argResults['build-number'] as String;

  /// The architectures to build the aar for.
  Set<Arch> get architectures => AndroidArch.fromTargetPlatformArgs(
    argResults['target-platform'] as List<String>,
  );

  /// The architectures the built archive actually produced, once
  /// [releaseArtifactSources] has inspected it.
  Set<Arch>? _preparedArchitectures;

  @override
  ReleaseType get releaseType => ReleaseType.aar;

  @override
  Map<Arch, String> get debugInfoFileNames => {
    for (final arch in AndroidArch.availableAndroidArchs)
      arch: 'app.${arch.targetPlatformCliArg}.symbols',
  };

  @override
  Set<Arch> get builtArchitectures => _preparedArchitectures ?? architectures;

  @override
  String get supplementPlatformSubdir => 'android';

  @override
  String get supplementArtifactArch => 'aar_supplement';

  @override
  String get artifactDisplayName => 'Android archive';

  @override
  Future<void> assertPreconditions() async {
    await assertBuildPreconditions();
    assertAndroidPackageNameConfigured();
  }

  @override
  Future<void> assertArgsAreValid() async {
    assertReleaseVersionProvided();
  }

  @override
  Future<FileSystemEntity> buildReleaseArtifacts() async {
    _preparedArchitectures = null;
    await assertReleaseVersionCanBeBuiltIn();
    await runReleaseBuild(
      (buildArgs, base64PublicKey) => artifactBuilder.buildAar(
        buildNumber: buildNumber,
        releaseVersion: _releaseVersion,
        appId: moduleAppId,
        targetPlatforms: architectures,
        args: buildArgs,
        base64PublicKey: base64PublicKey,
      ),
    );
    await assertModuleCarriesAppId(
      () => shorebirdAndroidArtifacts.readAarShorebirdYaml(
        packageName: shorebirdEnv.androidPackageName!,
        buildNumber: buildNumber,
      ),
    );

    // Copy release AAR to a new directory to avoid overwriting with
    // subsequent patch builds.
    final sourceLibraryDirectory = Directory(
      ShorebirdAndroidArtifacts.aarLibraryPath,
    );
    final targetLibraryDirectory = Directory(
      p.join(shorebirdEnv.getShorebirdProjectRoot()!.path, 'release'),
    );
    await copyPath(sourceLibraryDirectory.path, targetLibraryDirectory.path);

    return targetLibraryDirectory;
  }

  @override
  Future<String> getReleaseVersion({
    required FileSystemEntity releaseArtifactRoot,
  }) async => _releaseVersion;

  String get _releaseVersion =>
      (argResults['release-version'] as String).trim();

  @override
  Future<List<ReleaseArtifactSource>> releaseArtifactSources({
    required Directory extrasDirectory,
  }) async {
    final extractAarProgress = logger.progress('Creating artifacts');
    final extractedAarDir = await shorebirdAndroidArtifacts.extractAar(
      packageName: shorebirdEnv.androidPackageName!,
      buildNumber: buildNumber,
      unzipFn: extractVerifiedZip,
    );
    extractAarProgress.complete();

    final artifacts = await codePushClientWrapper
        .androidArchiveReleaseArtifactSources(
          platform: releaseType.releasePlatform,
          aarPath: ShorebirdAndroidArtifacts.aarArtifactPath(
            packageName: shorebirdEnv.androidPackageName!,
            buildNumber: buildNumber,
          ),
          extractedAarDir: extractedAarDir.path,
          architectures: architectures,
          extrasDirectory: extrasDirectory,
        );
    _preparedArchitectures = {
      for (final arch in architectures)
        if (artifacts.any((artifact) => artifact.arch == arch.arch)) arch,
    };
    return artifacts;
  }

  @override
  String get postReleaseInstructions {
    final targetLibraryDirectory = Directory(
      p.join(shorebirdEnv.getShorebirdProjectRoot()!.path, 'release'),
    );

    return '''

Your next steps:

1. Add the aar repo and Shorebird's maven url to your app's settings.gradle:

Note: The maven url needs to be a relative path from your settings.gradle file to the aar library. The code below assumes your Flutter module is in a sibling directory of your Android app.

${lightCyan.wrap('''
dependencyResolutionManagement {
    repositoriesMode.set(RepositoriesMode.FAIL_ON_PROJECT_REPOS)
    repositories {
        google()
        mavenCentral()
+       maven {
+           url '../${p.basename(shorebirdEnv.getShorebirdProjectRoot()!.path)}/${p.relative(targetLibraryDirectory.path)}'
+       }
+       maven {
-           url 'https://storage.googleapis.com/download.flutter.io'
+           url '${shorebirdEnv.downloadUrl}/download.flutter.io'
+       }
    }
}
''')}

2. Add this module as a dependency in your app's build.gradle:
${lightCyan.wrap('''
dependencies {
  // ...
  releaseImplementation '${shorebirdEnv.androidPackageName}:flutter_release:$buildNumber'
  // ...
}''')}
''';
  }
}
