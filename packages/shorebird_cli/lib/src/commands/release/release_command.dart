import 'dart:async';
import 'dart:io';

import 'package:mason_logger/mason_logger.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_builder/build_trace_session.dart';
import 'package:shorebird_cli/src/build_history.dart';
import 'package:shorebird_cli/src/cache.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/release/release.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/extensions/string.dart';
import 'package:shorebird_cli/src/flutter_build_options.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/patch_verification.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_bundle.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_cli/src/version.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// A function that resolves a [Releaser] for a given [ReleaseType].
typedef ResolveReleaser = Releaser Function(ReleaseType releaseType);

/// {@template release_command}
/// Creates a new app release for the specified platform(s).
/// {@endtemplate}
class ReleaseCommand extends ShorebirdCommand {
  /// {@macro release_command}
  ReleaseCommand({ResolveReleaser? resolveReleaser}) {
    _resolveReleaser = resolveReleaser ?? getReleaser;
    argParser
      ..addMultiOption(
        CommonArguments.dartDefineArg.name,
        abbr: 'D',
        splitCommas: false,
        help: CommonArguments.dartDefineArg.description,
      )
      ..addMultiOption(
        CommonArguments.dartDefineFromFileArg.name,
        help: CommonArguments.dartDefineFromFileArg.description,
      )
      ..addOption(
        'target',
        abbr: 't',
        help: 'The main entrypoint file of the application.',
      )
      ..addOption(
        'flavor',
        help: 'The product flavor to use when building the app.',
      )
      ..addOption(
        CommonArguments.buildNameArg.name,
        help: CommonArguments.buildNameArg.description,
        defaultsTo: CommonArguments.buildNameArg.defaultValue,
      )
      ..addOption(
        CommonArguments.buildNumberArg.name,
        help: CommonArguments.buildNumberArg.description,
        defaultsTo: CommonArguments.buildNumberArg.defaultValue,
      )
      ..addFlag(
        'codesign',
        help: 'Codesign the app bundle or XCFrameworks (iOS only).',
        defaultsTo: true,
      )
      ..addFlag(
        'dry-run',
        abbr: 'n',
        negatable: false,
        help: 'Validate but do not upload the release.',
      )
      ..addFlag(
        'upload',
        defaultsTo: true,
        help:
            'Upload the release to Shorebird once it is built. With '
            '--no-upload, the release is built and checked, then saved as a '
            'bundle under build/shorebird/ for `shorebird upload` to publish '
            'later (e.g. after QA or signing, or from another machine).',
      )
      ..addOption(
        CommonArguments.exportOptionsPlistArg.name,
        help: CommonArguments.exportOptionsPlistArg.description,
      )
      ..addOption(
        CommonArguments.exportMethodArg.name,
        allowed: ExportMethod.values.map((e) => e.argName),
        help: CommonArguments.exportMethodArg.description,
        allowedHelp: {
          for (final method in ExportMethod.values)
            method.argName: method.description,
        },
      )
      ..addOption(
        'flutter-version',
        defaultsTo: 'latest',
        help: '''
The Flutter version to use when building the app (e.g: 3.16.3).
This option also accepts Flutter commit hashes (e.g. 611a4066f1).
Also accepts the following special values:
  * "latest" builds using the latest stable Flutter version.
  * "system" uses the version reported by the `flutter` on your PATH.
  * "fvm" uses the version fvm resolves for this project.''',
      )
      ..addOption(
        'artifact',
        help:
            '''The type of artifact to generate. Only relevant for Android releases.''',
        allowed: ['aab', 'apk'],
        defaultsTo: 'aab',
        allowedHelp: {
          'aab': 'Android App Bundle',
          'apk': 'Android Package Kit',
        },
      )
      ..addMultiOption(
        'platforms',
        abbr: 'p',
        help: 'The platform(s) to build this release for.',
        allowed: ReleaseType.values.map((e) => e.cliName).toList(),
      )
      ..addFlag(
        'split-per-abi',
        help:
            'Whether to split the APKs per ABIs (Android only). '
            'To learn more, see: https://developer.android.com/studio/build/configure-apk-splits#configure-abi-split',
        hide: true,
        negatable: false,
      )
      ..addFlag(
        CommonArguments.noConfirmArg.name,
        help: CommonArguments.noConfirmArg.description,
        negatable: false,
        hide: true,
      )
      ..addOption(
        'release-version',
        help:
            '''
The version of this module build (e.g. "$releaseVersionExample"), a new one
for each build you release. Required for aar and ios-framework only.
Flutter $minimumModuleReleaseVersionFlutterVersion and later build it into the module, so its patches
reach every app that embeds it, whatever that app's version. With an earlier
Flutter, it must equal the version of the app that embeds the module.''',
      )
      ..addMultiOption(
        'target-platform',
        help: 'The target platform(s) for which the app is compiled.',
        defaultsTo: Arch.values.map((arch) => arch.targetPlatformCliArg),
        allowed: Arch.values.map((arch) => arch.targetPlatformCliArg),
      )
      ..addOption(
        CommonArguments.publicKeyArg.name,
        help: CommonArguments.publicKeyArg.description,
      )
      ..addOption(
        CommonArguments.publicKeyCmd.name,
        help: CommonArguments.publicKeyCmd.description,
      )
      ..addFlag(
        CommonArguments.patchSigningArg.name,
        defaultsTo: true,
        help: CommonArguments.patchSigningArg.description,
      )
      ..addOption(
        CommonArguments.splitDebugInfoArg.name,
        help: CommonArguments.splitDebugInfoArg.description,
      )
      ..addFlag(
        CommonArguments.obfuscateArg.name,
        help: CommonArguments.obfuscateArg.description,
        negatable: false,
      )
      ..addOption(
        CommonArguments.ddMaxBytesArg.name,
        hide: true,
        help: CommonArguments.ddMaxBytesArg.description,
      )
      ..addFlutterBuildOptions();
  }

  late final ResolveReleaser _resolveReleaser;

  // Installs the Flutter it builds with (see ShorebirdFlutter.installRevision).
  @override
  bool get usesPinnedFlutter => false;

  @override
  String get description =>
      'Creates a shorebird release for the provided target platforms.';

  @override
  String get name => 'release';

  @override
  String get usageFooter => flutterBuildOptionsUsage('release');

  @override
  Future<int> run() async {
    final releaseTypes = releaseTypesOrUsageError(
      siblingCommand: 'releases',
      versionHint: _versionHint,
    );

    // One Release can carry several platforms, so releases are collected by
    // id: each platform's pass re-fetches the release, and the last fetch is
    // the one whose platform statuses are complete.
    final releases = <int, Release>{};
    for (final releaseType in releaseTypes) {
      final release = await _recordReleaseRun(_resolveReleaser(releaseType));
      if (release != null) releases[release.id] = release;
    }

    if (!upload) {
      if (isJsonMode) {
        emitJsonSuccess({
          'app_id': appId,
          'platforms': [
            for (final type in results.releaseTypes) type.releasePlatform.name,
          ],
          'bundles': [
            for (final bundle in _savedBundles)
              {
                'platform': bundle.platform.name,
                'release_type': bundle.releaseType.cliName,
                'release_version': bundle.version,
                'path': bundle.file.path,
                'replaced_existing_bundle': bundle.replacedBundle,
              },
          ],
        });
      }
      return ExitCode.success.code;
    }

    if (isJsonMode) {
      emitJsonSuccess({
        'app_id': appId,
        'platforms': [
          for (final type in releaseTypes) type.releasePlatform.name,
        ],
        'releases': [for (final release in releases.values) release.toJson()],
      });
    }

    return ExitCode.success.code;
  }

  /// The build history record of the platform being released, if [run] is
  /// releasing.
  BuildRun? _buildRun;

  /// [shorebirdEnv] with the Flutter the release is built with, once it is
  /// known.
  ShorebirdEnv? _releaseShorebirdEnv;

  /// Creates the release for [releaser] with [createRelease], recording the
  /// run in the app's build history.
  Future<Release?> _recordReleaseRun(Releaser releaser) {
    _releaseShorebirdEnv = null;
    final run = _buildRun = buildHistory.start(
      command: BuildRunCommand.release,
      platform: releaser.releaseType.releasePlatform,
      dryRun: results['dry-run'] == true,
    );
    return buildHistory.record(
      run,
      () => createRelease(releaser),
      // Described with the release's Flutter, as the published release is.
      metadata: () => runScoped(
        () async => (await _releaseMetadata(releaser)).toJson(),
        values: {
          if (_releaseShorebirdEnv case final env?)
            shorebirdEnvRef.overrideWith(() => env),
        },
      ),
    );
  }

  /// Returns a [Releaser] for the given [ReleaseType].
  @visibleForTesting
  Releaser getReleaser(ReleaseType releaseType) {
    switch (releaseType) {
      case ReleaseType.aar:
        return AarReleaser(argResults: results, flavor: flavor, target: target);
      case ReleaseType.android:
        return AndroidReleaser(
          argResults: results,
          flavor: flavor,
          target: target,
        );
      case ReleaseType.ios:
        return IosReleaser(argResults: results, flavor: flavor, target: target);
      case ReleaseType.iosFramework:
        return IosFrameworkReleaser(
          argResults: results,
          flavor: flavor,
          target: target,
        );
      case ReleaseType.linux:
        return LinuxReleaser(
          argResults: results,
          flavor: flavor,
          target: target,
        );
      case ReleaseType.macos:
        return MacosReleaser(
          argResults: results,
          flavor: flavor,
          target: target,
        );
      case ReleaseType.windows:
        return WindowsReleaser(
          argResults: results,
          flavor: flavor,
          target: target,
        );
    }
  }

  /// The shorebird app ID for the current project.
  String get appId => shorebirdEnv.getShorebirdYaml()!.getAppId(flavor: flavor);

  /// The build flavor, if provided.
  String? get flavor => results.findOption('flavor', argParser: argParser);

  /// `--release-version` is only valid for aar and ios-framework releases;
  /// other platforms take their version from `--build-name` and
  /// `--build-number` (or the pubspec).
  String? _versionHint(String version) {
    final platform = results.rest.first;
    if (platform == ReleaseType.aar.cliName ||
        platform == ReleaseType.iosFramework.cliName) {
      return null;
    }
    final plus = version.indexOf('+');
    if (plus == -1) return 'Did you mean --build-name=$version?';
    return 'Did you mean --build-name=${version.substring(0, plus)} '
        '--build-number=${version.substring(plus + 1)}?';
  }

  /// The target script, if provided.
  late final String? target = resolveTarget();

  /// The flutter version specified.
  String get flutterVersionArg => results['flutter-version'] as String;

  String? _resolvedFlutterVersionArg;

  /// [flutterVersionArg] with the "system" and "fvm" aliases resolved to a
  /// concrete Flutter version (e.g. `3.32.4`) by asking that Flutter which
  /// version it is. Any other value is returned unchanged.
  ///
  /// The resolved version is then looked up like any other, so we build with
  /// Shorebird's fork at the matching version, and a version Shorebird doesn't
  /// support fails the same way an explicitly requested one does.
  ///
  /// The lookup is only performed once per command.
  Future<String> resolveFlutterVersionArg() async {
    if (_resolvedFlutterVersionArg case final resolved?) return resolved;

    final String command;
    final Future<String?> Function() getVersion;
    switch (flutterVersionArg) {
      case 'system':
        command = 'flutter --version';
        getVersion = shorebirdFlutter.getSystemVersion;
      case 'fvm':
        // `getFvmVersion` may ask fvm more than one thing, so name the tool
        // rather than a single command line.
        command = 'fvm';
        getVersion = shorebirdFlutter.getFvmVersion;
      default:
        return _resolvedFlutterVersionArg = flutterVersionArg;
    }

    final String? version;
    try {
      version = await getVersion();
    } on Exception catch (error) {
      throw CommandError(
        message:
            'Unable to determine the Flutter version from `$command`: '
            '$error',
        hint: _passFlutterVersionHint,
        exitCode: ExitCode.software,
      );
    }

    if (version == null) {
      throw CommandError(
        message:
            'Unable to parse a Flutter version from the output of `$command`.',
        hint: _passFlutterVersionHint,
        exitCode: ExitCode.software,
      );
    }

    logger.info('Using Flutter $version, as reported by `$command`.');
    return _resolvedFlutterVersionArg = version;
  }

  /// The hint for a `--flutter-version` (`system`, `fvm`) whose version
  /// could not be read.
  static const _passFlutterVersionHint =
      'Pass a version with --flutter-version=<version> instead. '
      'Run: shorebird flutter versions list';

  /// Whether to upload the release once it is built (false with
  /// `--no-upload`).
  bool get upload => results['upload'] != false;

  /// The bundles saved by this run, when [upload] is false.
  final _savedBundles =
      <
        ({
          ReleaseType releaseType,
          ReleasePlatform platform,
          String version,
          File file,
          bool replacedBundle,
        })
      >[];

  /// The build name specified via `--build-name`.
  String? get buildName =>
      results[CommonArguments.buildNameArg.name] as String?;

  /// The build number specified via `--build-number.
  String? get buildNumber =>
      results[CommonArguments.buildNumberArg.name] as String?;

  /// The workflow to create a new release for a Shorebird app.
  ///
  /// Returns the published [Release], or null when [upload] is false and the
  /// release was saved as a bundle instead. A dry run does not return: it
  /// exits the process with success once the build has been checked.
  ///
  /// Expectations for methods invoked by this command:
  ///  - They clean up their own [Progress]es when they fail.
  ///  - They report a failure by throwing a [CommandError] (or a
  ///    [ProcessExit] when a callee already reported it), never another
  ///    exception.
  @visibleForTesting
  Future<Release?> createRelease(Releaser releaser) async {
    await releaser.assertPreconditions();
    await assertArgsAreValid(releaser);
    await _validateFlavors(releaser);

    // Artifacts are updated once the target Flutter is in scope
    // (_buildAndPublishRelease): they are per engine revision, and the
    // pinned one's would go unused by a --flutter-version build.

    // This command handles logging, we don't need to provide our own
    // progress, error logs, etc.
    final app = await codePushClientWrapper.getApp(appId: appId);
    releaser.crashReportingEnabled = app.crashReportingEnabled;
    _buildRun
      ?..appId = appId
      ..buildFlags = buildHistory.buildFlags(results, target: target);
    _assertSigningAllowedByPolicy(app);
    final targetFlutterRevision = await _installTargetFlutter();
    await _ensureRequestedVersionIsReleasable(
      releaser: releaser,
      flutterRevision: targetFlutterRevision,
    );

    final releaseFlutterShorebirdEnv = _releaseShorebirdEnv = shorebirdEnv
        .copyWith(flutterRevisionOverride: targetFlutterRevision);
    return await runScoped(
      () => _buildAndPublishRelease(
        releaser: releaser,
        app: app,
        flutterRevision: targetFlutterRevision,
      ),
      values: {shorebirdEnvRef.overrideWith(() => releaseFlutterShorebirdEnv)},
    );
  }

  /// Exits before building if [app]'s enterprise requires patch signing and
  /// the release would be built without it (`--no-patch-signing`): the
  /// server refuses such a release, so building it would only waste the
  /// build.
  void _assertSigningAllowedByPolicy(AppMetadata app) {
    if (app.patchSigningRequired != true || results.patchSigningEnabled) {
      return;
    }
    throw CommandError(
      message:
          '${app.enterpriseName ?? 'Your enterprise'} requires patch '
          "signing, so a release can't be built without it.",
      hint:
          'Release again without '
          '--no-${CommonArguments.patchSigningArg.name}.',
      exitCode: ExitCode.noPerm,
    );
  }

  /// Exits with [ExitCode.config] if [flavor] doesn't match the project's
  /// flavors for [releaser]'s platform.
  Future<void> _validateFlavors(Releaser releaser) async {
    try {
      await shorebirdValidator.validateFlavors(
        flavorArg: flavor,
        releasePlatform: releaser.releaseType.releasePlatform,
      );
    } on ValidationFailedException catch (e) {
      throw PreconditionFailedExit(e);
    }
  }

  /// Resolves the Flutter revision to release with, installs it, and returns
  /// it.
  Future<String> _installTargetFlutter() async {
    final targetFlutterRevision = await resolveTargetFlutterRevision();
    try {
      await shorebirdFlutter.installRevision(revision: targetFlutterRevision);
    } on Exception {
      throw ProcessExit(ExitCode.software.code);
    }
    return targetFlutterRevision;
  }

  /// If a user explicitly specified --build-name (and optionally
  /// --build-number), we ensure that the version is releasable to avoid
  /// unnecessarily waiting for a build.
  Future<void> _ensureRequestedVersionIsReleasable({
    required Releaser releaser,
    required String flutterRevision,
  }) async {
    final version = buildName;
    if (version == null) return;
    await ensureVersionIsReleasable(
      version: buildNumber != null ? '$version+$buildNumber' : version,
      flutterRevision: flutterRevision,
      releaser: releaser,
    );
  }

  /// Builds the release with [flutterRevision] and publishes it, or saves it
  /// as a bundle when [upload] is false. Runs with [shorebirdEnv] scoped to
  /// [flutterRevision].
  Future<Release?> _buildAndPublishRelease({
    required Releaser releaser,
    required AppMetadata app,
    required String flutterRevision,
  }) async {
    await cache.updateAll();
    await _assertPatchVerificationChecksSignatures();

    // Set up build tracing for this platform before any flutter build /
    // aot_tools / gen_snapshot call runs. Version-gated inside
    // prepareBuildTrace — a no-op on older Flutter pins. Finalized at
    // the end of finalizeRelease, after upload, so uploaded metadata
    // reflects the whole command.
    await artifactBuilder.prepareBuildTrace(
      platform: releaser.releaseType.releasePlatform.name,
    );

    final releaseArtifact = await _buildReleaseArtifacts(releaser);
    final releaseVersion = await releaser.getReleaseVersion(
      releaseArtifactRoot: releaseArtifact,
    );
    _warnIfVersionNameIsEmpty(releaseVersion);

    // Ensure we can create a release from what we've built.
    await ensureVersionIsReleasable(
      version: releaseVersion,
      flutterRevision: flutterRevision,
      releaser: releaser,
    );

    if (results['dry-run'] == true) {
      _exitDryRun(
        releaser: releaser,
        releaseVersion: releaseVersion,
        flutterRevision: flutterRevision,
      );
    }

    if (!upload) {
      await _saveReleaseBundle(
        releaser: releaser,
        releaseVersion: releaseVersion,
        flutterRevision: flutterRevision,
      );
      return null;
    }

    await printReleaseSummary(
      app: app,
      releaseVersion: releaseVersion,
      flutterVersion: flutterRevision,
      releasePlatform: releaser.releaseType.releasePlatform,
      signing: releaser.signing,
    );

    final release = await _publishRelease(
      releaser: releaser,
      app: app,
      releaseVersion: releaseVersion,
    );
    return _refreshReleaseForJson(release);
  }

  /// Exits with [ExitCode.config] if shorebird.yaml asks for
  /// `patch_verification: install_only` on a Flutter build whose updater
  /// never checks patch signatures in that mode (since updater#352).
  /// Runs with [shorebirdEnv] scoped to the release's Flutter revision.
  Future<void> _assertPatchVerificationChecksSignatures() async {
    final patchVerification = shorebirdEnv
        .getShorebirdYaml()
        ?.patchVerification;
    if (patchVerification != PatchVerification.installOnly) return;
    if (!installOnlySkipsSignatureCheck(shorebirdEnv.shorebirdEngineRevision)) {
      return;
    }
    final flutterVersion = await shorebirdFlutter.getVersionAndRevision();
    final failure = ValidationFailedException(
      message:
          '`patch_verification: install_only` in shorebird.yaml does not '
          'check patch signatures with Flutter $flutterVersion.',
      hint:
          'Remove `patch_verification` from shorebird.yaml (or set it to '
          '`strict`), so patches are verified each time the app launches, or '
          'release with a Flutter '
          'version that checks signatures in install_only mode, such as '
          '--flutter-version=3.41.8.',
    );
    logger
      ..err(failure.message)
      ..info(failure.hint);
    throw PreconditionFailedExit(failure);
  }

  /// Warns when [releaseVersion] has a build number but no version name
  /// (e.g. `+4280`), which happens when the app is built with an empty
  /// versionName or CFBundleShortVersionString. Such a release works and can
  /// be patched, but it has no readable version and won't line up with the
  /// same build on other platforms.
  void _warnIfVersionNameIsEmpty(String releaseVersion) {
    if (!releaseVersion.trim().startsWith('+')) return;
    logger.warn(
      'The release version "$releaseVersion" has a build number but no '
      "version name, so it has no readable version and won't match the same "
      'build on other platforms. It still works and can be patched.\n'
      'Check that --build-name, if passed, is not empty (e.g. an unset CI '
      'variable), and that versionName in android/app/build.gradle (or '
      'build.gradle.kts) or CFBundleShortVersionString in Info.plist is not '
      'set from something empty.',
    );
  }

  /// Builds the release artifacts, exiting with [ExitCode.software] if the
  /// build fails.
  Future<FileSystemEntity> _buildReleaseArtifacts(Releaser releaser) async {
    final flutterVersionString = await shorebirdFlutter.getVersionAndRevision();
    logger.info(
      '''Building ${releaser.artifactDisplayName} with Flutter $flutterVersionString''',
    );
    try {
      return await releaser.buildReleaseArtifacts();
    } on ArtifactBuildException catch (e) {
      _buildRun?.failWith(BuildRunFailureReason.buildFailed);
      throw CommandError(
        message: e.message,
        hint: e.fixRecommendation.isNullOrEmpty ? null : e.fixRecommendation,
        exitCode: ExitCode.software,
      );
    } on ProcessExit {
      // A step before the build (such as fetching the patch signing key)
      // already reported why it stopped, and an ApiErrorExit carries the
      // server's error for --json.
      rethrow;
    } on Exception catch (e) {
      _buildRun?.failWith(BuildRunFailureReason.buildFailed);
      throw CommandError(
        message: 'Failed to build release artifacts: $e',
        exitCode: ExitCode.software,
      );
    }
  }

  /// Reports that a dry run found no issues and exits with success.
  Never _exitDryRun({
    required Releaser releaser,
    required String releaseVersion,
    required String flutterRevision,
  }) {
    if (isJsonMode) {
      emitJsonSuccess({
        'dry_run': true,
        'app_id': appId,
        'platform': releaser.releaseType.releasePlatform.name,
        'release_version': releaseVersion,
        'flutter_revision': flutterRevision,
      });
    } else {
      logger
        ..info('No issues detected.')
        ..info('The server may enforce additional checks.');
    }
    throw ProcessExit(ExitCode.success.code);
  }

  /// Saves the release that was built as a [ReleaseBundle] under
  /// `build/shorebird/`, and tells the user how to publish it.
  Future<void> _saveReleaseBundle({
    required Releaser releaser,
    required String releaseVersion,
    required String flutterRevision,
  }) async {
    final platform = releaser.releaseType.releasePlatform;
    final bundleFile = File(
      p.join(
        releaser.projectRoot.path,
        'build',
        'shorebird',
        [
          'release',
          releaseVersion,
          releaser.releaseType.cliName,
          ?releaser.bundleNameSuffix,
          ?flavor,
        ].join('-').replaceAll(RegExp('[^A-Za-z0-9.+_-]'), '_'),
      ),
    ).absolute;
    final bundlePath = '${bundleFile.path}.zip';
    final replacedBundle = File(bundlePath).existsSync();
    final stagingDirectory = Directory.systemTemp.createTempSync();
    try {
      final artifacts = await releaser.prepareReleaseArtifacts(
        stagingDirectory: stagingDirectory,
      );
      final supplement = await releaser.prepareSupplementArtifact(
        stagingDirectory: stagingDirectory,
      );
      final bundle = ReleaseBundle(
        appId: appId,
        flavor: flavor,
        target: target,
        releaseType: releaser.releaseType,
        releaseVersion: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: await shorebirdFlutter.getVersionForRevision(
          flutterRevision: flutterRevision,
        ),
        shorebirdVersion: packageVersion,
        metadata: await releaseMetadata(releaser),
        artifacts: artifacts,
        supplement: supplement,
        signing: releaser.signing,
        // Extracted by prepareSupplementArtifact, only when the app has crash
        // reporting on, as `shorebird release` would have uploaded them.
        symbols: [
          for (final MapEntry(key: arch, value: file)
              in releaser.symbolIndexes.entries)
            (arch: arch.arch, file: file),
        ],
      );
      final progress = logger.progress('Saving release bundle');
      try {
        await bundle.writeTo(File(bundlePath));
      } on Exception catch (error) {
        progress.fail('Failed to save the release bundle: $error');
        throw ProcessExit(ExitCode.software.code);
      }
      progress.complete();
    } finally {
      stagingDirectory.deleteTemporarySync();
      releaser.deleteTempSplitDebugInfoDirectory();
    }

    _savedBundles.add((
      releaseType: releaser.releaseType,
      platform: platform,
      version: releaseVersion,
      file: File(bundlePath),
      replacedBundle: replacedBundle,
    ));
    logger
      ..success('''

✅ Built release $releaseVersion (${platform.displayName}). It is not on Shorebird yet.''')
      ..info(releaser.postReleaseInstructions)
      ..info(
        'To publish it to Shorebird, run '
        '${lightCyan.wrap('shorebird upload ${_shellQuote(bundlePath)}')}\n'
        'Patches can be made once it is published.',
      );
    if (platform == ReleasePlatform.android ||
        platform == ReleasePlatform.ios) {
      final storeBinary = platform == ReleasePlatform.android
          ? 'the .aab or .apk from this build'
          : 'the .ipa from this build (or one exported from its .xcarchive)';
      logger.info(
        'Ship $storeBinary to the store. Add '
        '${lightCyan.wrap('--verify <path>')} to `shorebird upload` to check '
        'that it matches before publishing.',
      );
    }
    if (replacedBundle) {
      // A store build from the bundle this replaced won't match the release
      // published from this one, and would reject every patch.
      logger.warn(
        'This replaced an earlier bundle for release $releaseVersion '
        '(${platform.displayName}). If a build from that bundle has gone to '
        'a store, it does not match this one: patches for $releaseVersion '
        'would not install on it. Ship this build instead, or give this '
        'build a new version.',
      );
    }
  }

  /// [path], quoted for the user's shell if it needs to be: in double quotes
  /// on Windows (where paths can't contain them), in single quotes elsewhere.
  static String _shellQuote(String path) {
    final safe = platform.isWindows
        ? RegExp(r'^[A-Za-z0-9_./\\:~+=@%-]+$')
        : RegExp(r'^[A-Za-z0-9_./:~+=@%-]+$');
    if (safe.hasMatch(path)) return path;
    if (platform.isWindows) return '"$path"';
    return "'${path.replaceAll("'", r"'\''")}'";
  }

  /// Creates or reuses the release for [releaseVersion], uploads its
  /// artifacts, marks it active, and tells the user how to patch it.
  Future<Release> _publishRelease({
    required Releaser releaser,
    required AppMetadata app,
    required String releaseVersion,
  }) async {
    final release = await getOrCreateRelease(
      version: releaseVersion,
      releasePlatform: releaser.releaseType.releasePlatform,
    );
    _buildRun?.releaseId = release.id;
    await prepareRelease(release: release, releaser: releaser);
    await blameFailureOn(
      _buildRun,
      BuildRunFailureReason.uploadFailed,
      () async {
        await releaser.uploadReleaseArtifacts(release: release, appId: appId);
        await releaser.uploadSupplementArtifact(
          appId: appId,
          releaseId: release.id,
        );
        if (app.crashReportingEnabled) {
          await releaser.uploadSymbolArtifacts(
            appId: appId,
            releaseId: release.id,
          );
        }
      },
    );
    await finalizeRelease(release: release, releaser: releaser);

    logger
      ..success('''

✅ Published Release ${release.version}!''')
      ..info(releaser.postReleaseInstructions);

    printPatchInstructions(
      releaser: releaser,
      releaseVersion: releaseVersion,
      releaseType: releaser.releaseType,
      flavor: flavor,
      target: target,
    );
    return release;
  }

  /// Returns [release] as it is now, for the JSON envelope.
  ///
  /// The Release in hand predates finalizeRelease, so its status for this
  /// platform still reads draft. A caller reading the envelope should see the
  /// release as it is now, which costs one fetch and is only paid when there
  /// is an envelope to fill.
  ///
  /// Best-effort, because by this point the release is published: a refresh
  /// that fails must not turn a run that succeeded into a failed one.
  /// getRelease would do exactly that -- it exits the process, and does it
  /// with a message about publishing patches, which is not what the user just
  /// ran. Falling back to the release in hand costs the envelope a stale
  /// status, no more.
  Future<Release> _refreshReleaseForJson(Release release) async {
    if (!isJsonMode) return release;
    try {
      final refreshed = await codePushClientWrapper.maybeGetRelease(
        appId: appId,
        releaseVersion: release.version,
      );
      return refreshed ?? release;
    } on Exception {
      return release;
    }
  }

  /// Validates arguments that are common to all release types.
  Future<void> assertArgsAreValid(Releaser releaser) async {
    if (results['dry-run'] == true && !upload) {
      logger.err(
        '--dry-run and --no-upload cannot be used together: --no-upload '
        'already checks the build without uploading it, and saves it.',
      );
      throw ProcessExit(ExitCode.usage.code);
    }

    assertPublicKeyArgsValid();

    // Checked here, as `shorebird patch` does, so a typo fails the release
    // rather than silently building with the default.
    final ddMaxBytes = results[CommonArguments.ddMaxBytesArg.name] as String?;
    if (ddMaxBytes != null && (int.tryParse(ddMaxBytes) ?? -1) < 0) {
      usageException(
        '--${CommonArguments.ddMaxBytesArg.name} must be a non-negative '
        'integer (got $ddMaxBytes).',
      );
    }

    final shorebirdYaml = shorebirdEnv.getShorebirdYaml();
    final hasPublicKey =
        results.wasParsed(CommonArguments.publicKeyArg.name) ||
        results.wasParsed(CommonArguments.publicKeyCmd.name);
    if (hasPublicKey && !results.patchSigningEnabled) {
      usageException(
        '--no-${CommonArguments.patchSigningArg.name} builds a release whose '
        'patches are unsigned, so it cannot be combined with '
        '--${CommonArguments.publicKeyArg.name} or '
        '--${CommonArguments.publicKeyCmd.name}.',
      );
    }
    if (shorebirdYaml?.patchVerification != null &&
        !results.patchSigningEnabled) {
      logger.warn(
        'patch_verification is set in shorebird.yaml but '
        '--no-${CommonArguments.patchSigningArg.name} builds a release whose '
        'patches are unsigned.\n'
        'patch_verification configuration will have no effect.',
      );
    }

    // The Flutter version this release will be built with: the CLI's pinned
    // revision unless --flutter-version says otherwise.
    final version = await shorebirdFlutter.resolveFlutterVersion(
      flutterVersionArg == 'latest'
          ? shorebirdEnv.flutterRevision
          : await resolveFlutterVersionArg(),
    );
    final minimumFlutterVersion = releaser.minimumFlutterVersion;
    if (version != null && !version.satisfiesFloor(minimumFlutterVersion)) {
      final cliName = releaser.releaseType.cliName;
      throw CommandError(
        message:
            'At least Flutter $minimumFlutterVersion is required to release '
            'with `$cliName` (see $supportedFlutterVersionsUrl).',
        hint: flutterVersionArg == 'latest'
            ? null
            : 'Drop --flutter-version to release with the latest supported '
                  'Flutter. Run: ${releaser.releaseType.releaseCommand()}',
      );
    }

    if (releaser.useObfuscation &&
        patchesLinkAgainstRelease(releaser.releaseType.releasePlatform) &&
        version != null &&
        !version.satisfiesFloor(minimumObfuscationFlutterVersion)) {
      throw CommandError(
        message:
            'Obfuscation on '
            '${releaser.releaseType.releasePlatform.displayName} '
            'requires Flutter $minimumObfuscationFlutterVersion or later '
            '(current: $version).',
        hint:
            'Run: ${releaser.releaseType.releaseCommand()} --obfuscate '
            '--flutter-version=$minimumObfuscationFlutterVersion',
        exitCode: ExitCode.unavailable,
      );
    }

    // Ask the releaser to assert its own args are valid.
    await releaser.assertArgsAreValid();
  }

  /// Determines which Flutter version to use for the release. This will be
  /// either the version specified by the user or the version provided by
  /// [shorebirdEnv]. Will exit with [ExitCode.software] if the version
  /// specified by the user is not found/supported.
  Future<String> resolveTargetFlutterRevision() async {
    if (flutterVersionArg == 'latest') return shorebirdEnv.flutterRevision;

    final versionOrHash = await resolveFlutterVersionArg();

    // Fetch the latest remote refs so that release branch pointers
    // (e.g. flutter_release/3.38.5) are up to date.
    await shorebirdFlutter.fetchRemoteRefs();

    final String? revision;
    try {
      revision = await shorebirdFlutter.resolveFlutterRevision(versionOrHash);
    } on Exception catch (error) {
      throw CommandError(
        message:
            'Unable to determine the revision for Flutter $versionOrHash: '
            '$error',
        hint: 'Run: shorebird flutter versions list',
        exitCode: ExitCode.software,
      );
    }

    if (revision == null) {
      throw CommandError(
        message:
            'Flutter $versionOrHash is not available to Shorebird. To request '
            'it, open an issue at '
            'https://github.com/shorebirdtech/shorebird/issues/new.',
        hint: 'Run: shorebird flutter versions list',
        exitCode: ExitCode.software,
      );
    }

    return revision;
  }

  /// Asserts that a release with version [version] can be released using
  /// flutter revision [flutterRevision]. If a release has already been
  /// published with the given [version] for [releaser]'s platform (unless
  /// [Releaser.addsToActiveRelease] allows adding to it), or if a release
  /// already exists with [version] but was compiled with a different Flutter
  /// revision, an error will be thrown.
  Future<void> ensureVersionIsReleasable({
    required String version,
    required String flutterRevision,
    required Releaser releaser,
  }) async {
    final releasePlatform = releaser.releaseType.releasePlatform;
    final existingRelease = await codePushClientWrapper.maybeGetRelease(
      appId: appId,
      releaseVersion: version,
    );

    if (existingRelease != null) {
      if (!existingRelease.isActiveOn(releasePlatform) ||
          !await releaser.addsToActiveRelease(existingRelease)) {
        codePushClientWrapper.ensureReleaseIsNotActive(
          release: existingRelease,
          platform: releasePlatform,
        );
      }

      // All artifacts associated with a given release must be built
      // with the same Flutter revision.
      if (existingRelease.flutterRevision != flutterRevision) {
        final flutterVersion = await shorebirdFlutter.getVersionForRevision(
          flutterRevision: flutterRevision,
        );

        final formattedCurrentReleaseVersion = shorebirdFlutter.formatVersion(
          revision: flutterRevision,
          version: flutterVersion,
        );

        final formattedExistingReleaseVersion = shorebirdFlutter.formatVersion(
          revision: existingRelease.flutterRevision,
          version: existingRelease.flutterVersion,
        );

        _buildRun?.failWith(BuildRunFailureReason.releaseIncompatible);
        throw CommandError(
          message:
              'Release $version was built with Flutter '
              '$formattedExistingReleaseVersion, not '
              '$formattedCurrentReleaseVersion. All platforms of a release '
              'must use the same Flutter.',
          hint:
              'Re-run with '
              '--flutter-version=${existingRelease.flutterRevision}, or bump '
              'the release version to use another Flutter.',
          exitCode: ExitCode.software,
        );
      }
    }
  }

  /// Prints a summary of the release to be created.
  Future<void> printReleaseSummary({
    required AppMetadata app,
    required String releaseVersion,
    required String flutterVersion,
    required ReleasePlatform releasePlatform,
    ArtifactSigningRequest? signing,
  }) async {
    final flutterVersionString = await shorebirdFlutter.getVersionAndRevision();
    // TODO(bryanoltman): include archs in the summary for android
    // (and other platforms?)
    final summary = [
      '''📱 App: ${lightCyan.wrap(app.displayName)} ${lightCyan.wrap('(${app.appId})')}''',
      if (flavor != null) '🍧 Flavor: ${lightCyan.wrap(flavor)}',
      '📦 Release Version: ${lightCyan.wrap(releaseVersion)}',
      '🕹️  Platform: ${lightCyan.wrap(releasePlatform.name)}',
      '🐦 Flutter Version: ${lightCyan.wrap(flutterVersionString)}',
      if (signing?.mode == ReleaseSigningMode.managed)
        '🔏 Patch Signing: ${lightCyan.wrap('Shorebird-managed key')}'
      else if (signing?.mode == ReleaseSigningMode.customer)
        '🔏 Patch Signing: ${lightCyan.wrap('your key')}'
      else if (signing?.mode == ReleaseSigningMode.unsigned)
        '🔏 Patch Signing: ${yellow.wrap('off')}',
    ];

    logger.info('''

${styleBold.wrap(lightGreen.wrap('🚀 Ready to create a new release!'))}

${summary.join('\n')}
''');
  }

  /// Fetches the release with version [version] from the server or creates a
  /// new release if none exists.
  Future<Release> getOrCreateRelease({
    required String version,
    required ReleasePlatform releasePlatform,
  }) async {
    return await codePushClientWrapper.maybeGetRelease(
          appId: appId,
          releaseVersion: version,
        ) ??
        await codePushClientWrapper.createRelease(
          appId: appId,
          version: version,
          flutterRevision: shorebirdEnv.flutterRevision,
          platform: releasePlatform,
        );
  }

  /// Prepares the release by updating the release status to draft.
  ///
  /// A release already active on this platform (one this run adds another
  /// architecture to, see [Releaser.addsToActiveRelease]) stays active, so
  /// its devices keep getting patches while this run uploads.
  Future<void> prepareRelease({
    required Release release,
    required Releaser releaser,
  }) async {
    if (release.isActiveOn(releaser.releaseType.releasePlatform)) return;
    await codePushClientWrapper.updateReleaseStatus(
      appId: appId,
      releaseId: release.id,
      platform: releaser.releaseType.releasePlatform,
      status: ReleaseStatus.draft,
    );
  }

  /// Finalizes the release by updating the status to active.
  Future<void> finalizeRelease({
    required Release release,
    required Releaser releaser,
  }) async {
    await codePushClientWrapper.updateReleaseStatus(
      appId: appId,
      releaseId: release.id,
      platform: releaser.releaseType.releasePlatform,
      status: ReleaseStatus.active,
      metadata: await releaseMetadata(releaser),
    );
  }

  /// The metadata recorded on the release when it is marked active.
  ///
  /// Writes the build-trace summary first, so its aggregate timings reflect
  /// the command up to this point (the upload, or saving the bundle).
  Future<Json> releaseMetadata(Releaser releaser) async {
    // No-op when tracing wasn't set up (older Flutter pin).
    artifactBuilder.writeBuildTraceSummary();

    final metadata = (await _releaseMetadata(releaser)).toJson();
    _buildRun?.metadata = metadata;
    return metadata;
  }

  /// The metadata sent with the release, describing how [releaser] built
  /// it. Must run with [shorebirdEnv] scoped to the release's Flutter.
  Future<UpdateReleaseMetadata> _releaseMetadata(Releaser releaser) {
    final hasPublicKey =
        results.wasParsed(CommonArguments.publicKeyArg.name) ||
        results.wasParsed(CommonArguments.publicKeyCmd.name);
    final baseMetadata = UpdateReleaseMetadata(
      releasePlatform: releaser.releaseType.releasePlatform,
      flutterVersionOverride: flutterVersionArg,
      includesPublicKey: hasPublicKey,
      environment: BuildEnvironmentMetadata(
        flutterRevision: shorebirdEnv.flutterRevision,
        operatingSystem: platform.operatingSystem,
        operatingSystemVersion: platform.operatingSystemVersion,
        shorebirdVersion: packageVersion,
        shorebirdYaml: shorebirdEnv.getShorebirdYaml()!,
        usesShorebirdCodePushPackage: shorebirdEnv.usesShorebirdCodePushPackage,
      ),
      // Attach the build-trace summary if the build produced one.
      // Null for older Flutter pins without the --shorebird-trace flag
      // or when trace parsing failed; uploader sends null-as-omitted.
      buildTraceSummary: buildTraceSession.summary?.toJson(),
    );
    return releaser.updatedReleaseMetadata(baseMetadata);
  }

  /// Instructions explaining how to patch the release that was just created.
  void printPatchInstructions({
    required Releaser releaser,
    required String releaseVersion,
    required ReleaseType releaseType,
    String? flavor,
    String? target,
  }) {
    final baseCommand = [
      'shorebird patch',
      '--platforms=${releaseType.cliName}',
      if (flavor != null) '--flavor=$flavor',
      if (target != null) '--target=$target',
    ].join(' ');
    logger.info(
      '''To create a patch for this release, run ${lightCyan.wrap('$baseCommand --release-version=$releaseVersion')}''',
    );
  }
}
