import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:platform/platform.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/build_preconditions.dart';
import 'package:shorebird_cli/src/commands/release/releaser.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// {@template linux_releaser}
/// Functions to create a linux release.
/// {@endtemplate}
class LinuxReleaser extends Releaser {
  /// {@macro linux_releaser}
  LinuxReleaser({
    required super.argResults,
    required super.flavor,
    required super.target,
  });

  @override
  ReleaseType get releaseType => ReleaseType.linux;

  @override
  String get supplementPlatformSubdir => 'linux';

  @override
  String get supplementArtifactArch => 'linux_supplement';

  @override
  String get artifactDisplayName => 'Linux app';

  @override
  Future<void> assertArgsAreValid() async =>
      assertReleaseVersionFlagNotProvided();

  @override
  Future<void> assertPreconditions() => assertBuildPreconditions(
    validators: doctor.linuxCommandValidators,
    supportedOperatingSystems: {NativePlatform.linux},
  );

  @override
  Future<FileSystemEntity> buildReleaseArtifacts() async {
    await runReleaseBuild(
      (buildArgs, base64PublicKey) => artifactBuilder.buildLinuxApp(
        target: target,
        args: buildArgs,
        base64PublicKey: base64PublicKey,
      ),
    );

    return artifactManager.linuxBundleDirectory;
  }

  @override
  Future<String> getReleaseVersion({
    required FileSystemEntity releaseArtifactRoot,
  }) async {
    final String releaseVersion;
    try {
      releaseVersion = linux.versionFromLinuxBundle(
        bundleRoot: releaseArtifactRoot as Directory,
      );
    } on Exception catch (error) {
      throw CommandError(
        message:
            'Unable to read the release version from the Linux bundle: $error',
        hint: 'Re-run with --verbose to see the build output.',
        exitCode: ExitCode.software,
      );
    }

    // Shorebird's Linux engine reads the build number without checking that
    // there is one, and crashes the app at launch when there isn't.
    if (!releaseVersion.contains('+')) {
      throw CommandError(
        message:
            'The app version $releaseVersion has no build number. A Linux '
            'app released with Shorebird crashes at launch without one.',
        hint:
            'Add one to the version in your pubspec.yaml, such as '
            '"version: $releaseVersion+1", or pass --build-number=1.',
        exitCode: ExitCode.software,
      );
    }
    return releaseVersion;
  }

  @override
  String get postReleaseInstructions =>
      '''

Linux release created at ${artifactManager.linuxBundleDirectory.path}.
''';

  @override
  Future<List<ReleaseArtifactSource>> releaseArtifactSources() async => [
    ReleaseArtifactSource(
      path: artifactManager.linuxBundleDirectory.absolute.path,
      packaging: ReleaseArtifactPackaging.zip,
      name: 'bundle',
      arch: primaryLinuxReleaseArtifactArch,
      platform: ReleasePlatform.linux,
      canSideload: true,
    ),
  ];
}
