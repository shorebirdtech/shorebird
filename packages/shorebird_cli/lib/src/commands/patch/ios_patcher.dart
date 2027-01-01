import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:shorebird_cli/src/archive/archive.dart';
import 'package:shorebird_cli/src/archive_analysis/apple_archive_differ.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/apple_build_helpers.dart';
import 'package:shorebird_cli/src/commands/patch/apple_patcher_mixin.dart';
import 'package:shorebird_cli/src/commands/patch/patcher.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_cli/src/validators/validators.dart';

/// {@template ios_patcher}
/// Functions to create an iOS patch.
/// {@endtemplate}
class IosPatcher extends Patcher
    with
        ApplePatcherMixin,
        AppleLockFilesPatcherMixin,
        AppleLinkerPatcherMixin {
  /// {@macro ios_patcher}
  IosPatcher({
    required super.argResults,
    required super.argParser,
    required super.flavor,
    required super.target,
  });

  @override
  ReleaseType get releaseType => ReleaseType.ios;

  @override
  Version? get minimumFlutterVersion => minimumPatchableIosFlutterVersion;

  @override
  String get primaryReleaseArtifactArch => 'xcarchive';

  @override
  String? get supplementaryReleaseArtifactArch => 'ios_supplement';

  @override
  List<Validator> get applePlatformValidators => doctor.iosCommandValidators;

  @override
  String? get localPodfileLockHash => shorebirdEnv.iosPodfileLockHash;

  @override
  String get podfileLockRelativePath => 'ios/Podfile.lock';

  @override
  String get localPackageResolvedHash => shorebirdEnv.iosPackageResolvedHash;

  @override
  String get packageResolvedRelativePath =>
      ShorebirdEnv.packageResolvedRelativePath('ios');

  @override
  String get localNativePluginsHash => shorebirdEnv.iosNativePluginsHash;

  @override
  Future<void> assertArgsAreValid() async =>
      argResults.assertValidExportOptionsPlistArg();

  /// The `--build-number` of the release, if a patch must be built with it.
  ///
  /// Xcode compiles Flutter's build number into the Runner executable
  /// (`VERSIONING_SYSTEM = "apple-generic"` in the app template), so a patch
  /// built with another number, such as after a version bump in pubspec.yaml,
  /// reads as a native change.
  ///
  /// [releaseVersion] is read from the built Info.plist, which an app or its
  /// build scripts can set to a number Flutter was never given. So this returns
  /// it only if the Xcode project takes the number from Flutter and the
  /// release's executable was compiled with the same one.
  ///
  /// The build name isn't compiled in. Info.plist holds a cleaned-up form of
  /// it (`1.0.0-beta.2` becomes `1.0.0.2`), and passing that would change the
  /// `FLUTTER_BUILD_NAME` that Dart code sees, so it is left alone.
  List<String> _releaseBuildNumberArgs(String? releaseVersion) {
    final archive = releaseArchive;
    if (releaseVersion == null || archive == null) return [];
    if (argResults.optionPresent(CommonArguments.buildNumberArg.name)) {
      return [];
    }
    final [buildName, ...rest] = releaseVersion.split('+');
    // Without a build number in pubspec.yaml, Flutter uses the build name as
    // one in Info.plist, but Dart code sees none.
    if (rest.length != 1 || rest.single == buildName) return [];
    final buildNumber = rest.single;
    if (!_xcodeProjectUsesFlutterBuildNumber ||
        !_isCompiledWithBuildNumber(archive, buildNumber)) {
      return [];
    }
    return ['--build-number=$buildNumber'];
  }

  /// Whether the Xcode project's build number is Flutter's, as in the app
  /// template. Editing the build in Xcode replaces it with a fixed number.
  bool get _xcodeProjectUsesFlutterBuildNumber {
    final project = File(
      p.join(
        projectRoot.path,
        'ios',
        'Runner.xcodeproj',
        'project.pbxproj',
      ),
    );
    return project.existsSync() &&
        project.readAsStringSync().contains(
          RegExp(
            r'CURRENT_PROJECT_VERSION = "\$[({]FLUTTER_BUILD_NUMBER[)}]"',
          ),
        );
  }

  /// Whether the app executable in the zipped .xcarchive [archive] has
  /// [buildNumber] in the version string Xcode compiles in,
  /// `@(#)PROGRAM:Runner  PROJECT:Runner-<build number>\n`.
  bool _isCompiledWithBuildNumber(File archive, String buildNumber) {
    final input = InputFileStream(archive.path);
    try {
      return ZipDecoder()
          .decodeStream(input)
          .files
          .where(
            (file) =>
                file.isFile &&
                AppleArchiveDiffer.xcFrameworkAppRegex.hasMatch(file.name),
          )
          .any(
            (file) => latin1
                .decode(file.content)
                .contains('PROJECT:Runner-$buildNumber\n'),
          );
    } on ArchiveException {
      // createPatchArtifacts reports a damaged release.
      return false;
    } finally {
      input.closeSync();
    }
  }

  @override
  Future<File> buildPatchArtifact({String? releaseVersion}) async {
    final buildArgs = [
      ...argResults.forwardedArgs,
      ...extraBuildArgs,
      ..._releaseBuildNumberArgs(releaseVersion),
    ];

    // If buildIpa is called with a different codesign value than the
    // release was, we will erroneously report native diffs.
    final ipaBuildResult = await artifactBuilder.buildIpa(
      codesign: argResults.appleCodesign,
      flavor: flavor,
      target: target,
      args: buildArgs,
      base64PublicKey: await getEncodedPublicKey(),
      releaseSupplementDir: stageReleaseTfaFacts(platformSubdir: 'ios'),
    );

    await buildAppleElfAotSnapshot(
      appDillPath: ipaBuildResult.kernelFile.path,
      outFilePath: aotOutputPath,
      genSnapshotArtifact: ShorebirdArtifact.genSnapshotIos,
    );

    // Copy the kernel file to the build directory so that it can be used
    // to generate a patch.
    ipaBuildResult.kernelFile.copySync(appDillCopyPath);

    return artifactManager.getXcarchiveDirectory()!.zipToTempFile();
  }

  @override
  Future<Map<Arch, PatchArtifactBundle>> createPatchArtifacts({
    required String appId,
    required int releaseId,
    required File releaseArtifact,
    Directory? supplementDirectory,
  }) async {
    // Verify that we have built a patch .xcarchive
    if (artifactManager.getXcarchiveDirectory()?.path == null) {
      _noXcarchiveFound();
    }

    final unzipProgress = logger.progress('Extracting release artifact');

    final releaseXcarchiveDirectory = Directory.systemTemp.createTempSync();
    // Only a supplement directory created here is ours to delete; one passed
    // in belongs to the caller.
    final fallbackSupplementDirectory = supplementDirectory == null
        ? Directory.systemTemp.createTempSync()
        : null;
    try {
      await extractReleaseArtifact(
        zipFile: releaseArtifact,
        outputDirectory: releaseXcarchiveDirectory,
        releaseType: releaseType,
        progress: unzipProgress,
      );

      unzipProgress.complete();
      final appDirectory = artifactManager.getIosAppDirectory(
        xcarchiveDirectory: releaseXcarchiveDirectory,
      );
      if (appDirectory == null) {
        throw CommandError(
          message:
              'The release .xcarchive downloaded from Shorebird has no '
              'Products/Applications/*.app directory.',
          hint: damagedReleaseArtifactHint(releaseType),
          exitCode: ExitCode.software,
        );
      }
      final releaseArtifactFile = File(
        p.join(appDirectory.path, 'Frameworks', 'App.framework', 'App'),
      );

      // The returned bundles point at the diff or the patch build output,
      // never into the extracted release, so it can go once this returns.
      return await linkAndBundlePatch(
        releaseArtifactFile: releaseArtifactFile,
        releaseSupplementDir:
            supplementDirectory ?? fallbackSupplementDirectory!,
        podfileLockHash: shorebirdEnv.iosPodfileLockHash,
        packageResolvedHash: shorebirdEnv.iosPackageResolvedHash,
        nativePluginsHash: shorebirdEnv.iosNativePluginsHash,
      );
    } finally {
      releaseXcarchiveDirectory.deleteTemporarySync();
      if (fallbackSupplementDirectory != null) {
        fallbackSupplementDirectory.deleteTemporarySync();
      }
    }
  }

  @override
  Future<String> extractReleaseVersionFromArtifact(File artifact) async {
    final archivePath = artifactManager.getXcarchiveDirectory()?.path;
    if (archivePath == null) _noXcarchiveFound();

    return readReleaseVersionFromInfoPlist(
      File(p.join(archivePath, 'Info.plist')),
      hint: passReleaseVersionHint,
    );
  }

  /// Logs that `flutter build ipa` left no .xcarchive where Shorebird looks
  /// for it and throws [ProcessExit].
  Never _noXcarchiveFound() {
    final archiveDirectory = p.join(
      shorebirdEnv.getShorebirdProjectRoot()!.path,
      'build',
      'ios',
      'archive',
    );
    throw CommandError(
      message:
          'No .xcarchive found in $archiveDirectory, where `flutter build '
          'ipa` writes it.',
      hint: 'Re-run with --verbose to see the build output.',
      exitCode: ExitCode.software,
    );
  }
}
