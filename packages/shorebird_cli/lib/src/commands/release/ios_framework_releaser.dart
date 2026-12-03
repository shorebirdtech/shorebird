import 'dart:io';

import 'package:io/io.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/commands/release/apple_releaser_mixin.dart';
import 'package:shorebird_cli/src/commands/release/releaser.dart';
import 'package:shorebird_cli/src/doctor.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';

/// {@template ios_framework_releaser}
/// Functions to create an iOS framework release.
/// {@endtemplate}
class IosFrameworkReleaser extends Releaser with AppleReleaserMixin {
  /// {@macro ios_framework_releaser}
  IosFrameworkReleaser({
    required super.argResults,
    required super.flavor,
    required super.target,
  });

  /// The directory where the release artifacts are stored.
  Directory get releaseDirectory => Directory(
    p.join(shorebirdEnv.getShorebirdProjectRoot()!.path, 'release'),
  );

  @override
  String get artifactDisplayName => 'iOS framework';

  @override
  ReleaseType get releaseType => ReleaseType.iosFramework;

  @override
  String get supplementPlatformSubdir => 'ios';

  @override
  String get supplementArtifactArch => 'ios_framework_supplement';

  @override
  List<Validator> get applePlatformValidators => doctor.iosCommandValidators;

  @override
  Future<void> assertArgsAreValid() async {
    assertReleaseVersionProvided();
  }

  @override
  Future<FileSystemEntity> buildReleaseArtifacts() async {
    await assertReleaseVersionCanBeBuiltIn();
    await runReleaseBuild(
      (buildArgs, base64PublicKey) => artifactBuilder.buildIosFramework(
        releaseVersion: _releaseVersion,
        appId: moduleAppId,
        target: target,
        // `release` parses `--no-codesign` itself (for ipa builds), so it
        // isn't forwarded with the rest.
        args: [...buildArgs, if (!argResults.appleCodesign) '--no-codesign'],
        base64PublicKey: base64PublicKey,
        ddMaxBytes: ddMaxBytes,
        applyLegacyDdDefault: true,
      ),
    );
    await assertModuleCarriesAppId(
      () async => artifactManager.readAppXcframeworkShorebirdYaml(),
    );

    // Copy release xcframework to a new directory to avoid overwriting with
    // subsequent patch builds.
    final sourceLibraryDirectory = artifactManager.getAppXcframeworkDirectory();
    final targetLibraryDirectory = Directory(
      p.join(shorebirdEnv.getShorebirdProjectRoot()!.path, 'release'),
    );
    // Remove only each .xcframework from a previous release: `release aar`
    // writes its maven repo to this same directory, and deleting the whole
    // directory would lose it (shorebird#2061).
    if (targetLibraryDirectory.existsSync()) {
      for (final entity in targetLibraryDirectory.listSync()) {
        if (p.extension(entity.path) == '.xcframework') {
          entity.deleteSync(recursive: true);
        }
      }
    }
    await copyPath(sourceLibraryDirectory.path, targetLibraryDirectory.path);

    // Rename Flutter.xcframework to ShorebirdFlutter.xcframework to avoid
    // Xcode warning users about the .xcframework signature changing.
    Directory(
      p.join(targetLibraryDirectory.path, 'Flutter.xcframework'),
    ).renameSync(
      p.join(targetLibraryDirectory.path, 'ShorebirdFlutter.xcframework'),
    );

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
  }) async => [
    ReleaseArtifactSource(
      path: p.join(releaseDirectory.absolute.path, 'App.xcframework'),
      packaging: ReleaseArtifactPackaging.zip,
      name: 'xcframework',
      arch: 'xcframework',
      platform: ReleasePlatform.ios,
      canSideload: false,
    ),
  ];

  @override
  String get postReleaseInstructions {
    final relativeFrameworkDirectoryPath = p.relative(releaseDirectory.path);
    return '''

Your next step is to add the .xcframework files found in the ${lightCyan.wrap(relativeFrameworkDirectoryPath)} directory to your iOS app.

To do this:
    1. Add the relative path to the ${lightCyan.wrap(relativeFrameworkDirectoryPath)} directory to your app's Framework Search Paths in your Xcode build settings.
    2. Embed the App.xcframework and ShorebirdFlutter.xcframework in your Xcode project.

Instructions for these steps can be found at https://docs.shorebird.dev/code-push/guides/add-to-app/ios/#embed-the-flutter-module-in-your-ios-app.
''';
  }
}
