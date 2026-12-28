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
import 'package:shorebird_cli/src/commands/build_preconditions.dart';
import 'package:shorebird_cli/src/commands/release/release.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/extensions/string.dart';
import 'package:shorebird_cli/src/flutter_build_options.dart';
import 'package:shorebird_cli/src/flutter_pin.dart';
import 'package:shorebird_cli/src/json_output.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/patch_verification.dart';
import 'package:shorebird_cli/src/path_flutter.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_artifact_source.dart';
import 'package:shorebird_cli/src/release_build_check.dart';
import 'package:shorebird_cli/src/release_manifest.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/shorebird_command.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/shorebird_flutter.dart';
import 'package:shorebird_cli/src/shorebird_validator.dart';
import 'package:shorebird_cli/src/split_debug_info.dart';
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
            'Publish the release to Shorebird once it is built (the default). '
            'Advanced: with --no-upload, the release is built and checked, '
            'and its manifest is written under build/shorebird/, but it is '
            'not published; `shorebird release --upload-from <manifest>` '
            'publishes it later. For pipelines that change the build before '
            'publishing it (re-signing it, for one). Most apps should not need '
            'it.',
      )
      ..addOption(
        'upload-from',
        valueHelp: 'manifest or directory',
        help:
            'Advanced: publish the release that `shorebird release '
            '--no-upload` built. Takes the manifest it wrote under '
            'build/shorebird/, or a directory holding one manifest (the '
            'project, or a directory the build was carried to). Paths in '
            'the manifest are relative to it, so the manifest and the files '
            'it lists can be moved together. Re-signing or replacing the '
            'files to sign is expected: publishing checks their compiled '
            'Dart code, not file hashes, so a re-signed build passes and a '
            'different build is refused. It takes no build options: they '
            'are fixed in the manifest.',
      )
      ..addOption(
        'export-dir',
        valueHelp: 'dir',
        help:
            'Advanced: with --no-upload, also copy the build and its '
            'manifest into <dir>, a new or empty directory. Sign the files '
            'to sign in place there, move it to any machine, and publish it '
            'with `shorebird release --upload-from <dir>`: it needs a '
            'Shorebird login, not the project.',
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
        help: '''
The Flutter version to use when building the app (e.g: 3.16.3), or a
major.minor prefix (e.g. 3.38) for the newest one Shorebird serves.
Defaults to flutter_version in the nearest shorebird.yaml, then the
Flutter this Shorebird uses.
This option also accepts Flutter commit hashes (e.g. 611a4066f1).
Also accepts the following special values:
  * "latest" builds using the Flutter this Shorebird uses, ignoring any pin.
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
      ..addMultiOption(
        'patch-group',
        splitCommas: false,
        help:
            'Attach the release to a patch group. '
            'May be repeated up to 10 times.',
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
    final groups = patchGroups;
    if (groups.length > 10) {
      usageException('--patch-group accepts at most 10 groups.');
    }
    if (groups.any((group) => group.trim().isEmpty)) {
      usageException('--patch-group cannot be empty.');
    }
    if (groups.isNotEmpty && !upload && results.option('upload-from') == null) {
      usageException('--patch-group requires publishing the release.');
    }
    if (results.option('upload-from') case final manifestPath?) {
      return _publishFromManifest(manifestPath);
    }

    _assertExportDirIsValid();

    final releaseTypes = releaseTypesOrUsageError(
      siblingCommand: 'releases',
      versionHint: _versionHint,
    );
    if (exportDir != null && releaseTypes.length > 1) {
      usageException(
        '--export-dir exports one platform at a time: build each platform '
        'with its own --export-dir.',
      );
    }

    // Check every platform before building any, so a platform this machine
    // can't release stops the run before another platform is published.
    final releasers = {
      for (final type in releaseTypes) type: _resolveReleaser(type),
    };
    await checkEveryPlatform(
      releaseTypes,
      (type) => _assertCanRelease(releasers[type]!),
    );

    // One Release can carry several platforms, so releases are collected by
    // id: each platform's pass re-fetches the release, and the last fetch is
    // the one whose platform statuses are complete.
    final releases = <int, Release>{};
    final manifests = <ReleaseManifest>[];
    for (final releaser in releasers.values) {
      if (upload) {
        final release = await _recordRelease(releaser);
        releases[release.id] = release;
      } else {
        final manifest = await _recordReleaseBuild(releaser);
        manifests.add(manifest);
        _reportBuiltNotPublished(manifest);
      }
    }

    if (isJsonMode) {
      emitJsonSuccess({
        'app_id': appId,
        'platforms': [
          for (final type in releaseTypes) type.releasePlatform.name,
        ],
        if (upload)
          'releases': [for (final release in releases.values) release.toJson()]
        else
          'manifests': [
            for (final manifest in manifests)
              {
                'platform': manifest.platform.name,
                'release_type': manifest.releaseType.cliName,
                'release_version': manifest.releaseVersion,
                'path': manifest.file.path,
                'files_to_sign': manifest.relativeFilesToSign,
              },
          ],
      });
    }
    return ExitCode.success.code;
  }

  /// The patch groups to attach to the published release.
  List<String> get patchGroups =>
      (results['patch-group'] as List<String>?) ?? const [];

  /// The directory `--export-dir` names, if any.
  String? get exportDir => results.option('export-dir');

  /// Refuses `--export-dir` without `--no-upload`, and a directory that
  /// isn't new or empty: the export would mix with what is there.
  void _assertExportDirIsValid() {
    final dir = exportDir;
    if (dir == null) return;
    if (upload) {
      usageException(
        '--export-dir needs --no-upload: it copies a build that is not '
        'published yet, so it can be published elsewhere.',
      );
    }
    switch (FileSystemEntity.typeSync(dir)) {
      case FileSystemEntityType.notFound:
        return;
      case FileSystemEntityType.directory:
        if (Directory(dir).listSync().isEmpty) return;
        usageException(
          '--export-dir $dir is not empty. Pass a new or empty directory.',
        );
      case FileSystemEntityType.file:
      case FileSystemEntityType.link:
      case FileSystemEntityType.pipe:
      case FileSystemEntityType.unixDomainSock:
        usageException('--export-dir $dir is not a directory.');
    }
  }

  /// `shorebird release --upload-from <manifest>`: publishes the release the
  /// manifest at [manifestPath] describes.
  Future<int> _publishFromManifest(String manifestPath) async {
    // The build is fixed in the manifest, so any option that would change
    // it is refused rather than silently ignored. --no-confirm (a no-op) is
    // allowed: CI scripts pass it to every release.
    const publishOptions = {'upload-from', 'no-confirm', 'patch-group'};
    final buildOptions = [
      for (final option in argParser.options.keys)
        if (!publishOptions.contains(option) && results.wasParsed(option))
          '--$option',
    ];
    if (buildOptions.isNotEmpty) {
      usageException(
        '--upload-from publishes a release as it was built, so it takes no '
        'build options (got ${buildOptions.join(', ')}).',
      );
    }

    final signInError = await requireSignIn();
    if (signInError != null) return signInError;

    final ReleaseManifest manifest;
    try {
      manifest = ReleaseManifest.read(ReleaseManifest.find(manifestPath));
    } on ReleaseManifestException catch (error) {
      return reportError(message: error.message, exitCode: ExitCode.data.code);
    }

    // A platform may be named, as with any release, but only the manifest's.
    final rest = results.rest;
    if (rest.isNotEmpty &&
        !(rest.length == 1 && rest.single == manifest.releaseType.cliName)) {
      usageException(
        '${manifest.file.path} is a release for '
        '${manifest.releaseType.cliName}, and --upload-from takes no other '
        'arguments (got ${rest.join(' ')}).',
      );
    }

    final app = await codePushClientWrapper.getApp(appId: manifest.appId);
    // The server refuses an unsigned release when the app's enterprise
    // requires patch signing, and the policy may have changed since the
    // release was built.
    if ((app.patchSigningRequired ?? false) &&
        manifest.signing.mode == ReleaseSigningMode.unsigned) {
      throw CommandError(
        message:
            '${app.enterpriseName ?? 'Your enterprise'} requires patch '
            'signing, but this release was built without it.',
        hint:
            'Build it again with `${manifest.rebuildCommand}` and the same '
            'options you used, without '
            '--no-${CommonArguments.patchSigningArg.name}.',
        exitCode: ExitCode.noPerm,
      );
    }

    final checkProgress = logger.progress('Checking the build');
    try {
      await releaseBuildCheck.check(manifest);
    } on ReleaseBuildCheckException catch (error) {
      checkProgress.fail();
      throw CommandError(
        message: error.problem,
        hint: error.hint,
        exitCode: ExitCode.data,
      );
    }
    checkProgress.complete();

    final release = await publishRelease(manifest, app: app);
    if (isJsonMode) {
      emitJsonSuccess({
        'app_id': manifest.appId,
        'platforms': [manifest.platform.name],
        'releases': [release.toJson()],
      });
    }
    return ExitCode.success.code;
  }

  /// Tells the user the release [manifest] describes was built but, with
  /// `--no-upload`, not published: which files they may sign, and how to
  /// publish it, here or, exported with `--export-dir`, from anywhere.
  void _reportBuiltNotPublished(ReleaseManifest manifest) {
    final path = p.relative(manifest.file.path);
    final files = manifest.filesToSign.map(p.relative).toList();
    final exported = exportDir != null;
    final what =
        'release ${manifest.releaseVersion} '
        '(${manifest.platform.displayName})';
    final publishFrom = exported
        ? shellQuote(p.relative(manifest.baseDirectory.path))
        : shellQuote(path);
    logger
      ..success(
        exported
            ? '\n✅ Built $what and exported it to '
                  '${p.relative(manifest.baseDirectory.path)}. It has not '
                  'been published to Shorebird yet.'
            : '\n✅ Built $what. It has not been published to Shorebird '
                  'yet.',
      )
      ..info(
        'To sign it first, sign or replace '
        '${files.length == 1 ? 'this file' : 'these files'} and put '
        '${files.length == 1 ? 'it' : 'them'} back at the same path:',
      )
      ..info(files.map((file) => '  ${lightCyan.wrap(file)}').join('\n'));
    if (exported) {
      logger
        ..info(
          'Then publish it with this command, here or on any machine you '
          'move the directory to, giving its path there. It needs a '
          'Shorebird login, not the project:',
        )
        ..info(
          '  ${lightCyan.wrap('shorebird release --upload-from $publishFrom')}',
        );
      return;
    }
    logger
      ..info('Then, in this project directory, publish it with:')
      ..info(
        '  ${lightCyan.wrap('shorebird release --upload-from $publishFrom')}',
      )
      ..info(
        'To publish it on another machine, build with --export-dir <dir> '
        'too: it copies the build and its manifest into <dir>, which can be '
        'moved and published from anywhere.',
      )
      ..info(
        '$path lists every file it publishes. Publish it before building '
        'again: another build replaces the files it lists. Patches can be '
        'made once it is published.',
      );
  }

  /// The build history record of the platform being released, if [run] is
  /// releasing.
  BuildRun? _buildRun;

  /// [shorebirdEnv] with the Flutter the release is built with, once it is
  /// known.
  ShorebirdEnv? _releaseShorebirdEnv;

  /// What [checkBuiltRelease] found for the platform being released, for
  /// its build history record: `{"result": "passed"}`, or `{"result":
  /// "failed", "check": "engine"}` naming the check (see
  /// [ReleaseBuildCheckKind]), or `"warned"` for one that didn't stop the
  /// release. Null until it has run.
  Json? _buildCheck;

  /// [metadata], the release's, with what the build check found, for the
  /// build history record only.
  Json _runMetadata(Json metadata) => {
    ...metadata,
    'build_check': ?_buildCheck,
  };

  /// Builds and publishes the release for [releaser], recording the run in
  /// the app's build history when it ends, with the release it made.
  Future<Release> _recordRelease(Releaser releaser) {
    _releaseShorebirdEnv = null;
    _buildCheck = null;
    final run = _buildRun = buildHistory.start(
      command: BuildRunCommand.release,
      platform: releaser.releaseType.releasePlatform,
      dryRun: results['dry-run'] == true,
    );
    return buildHistory.record(
      run,
      () async {
        try {
          final manifest = await buildRelease(releaser);
          return await runScoped(
            () => publishRelease(
              manifest,
              app: _app,
              releaser: releaser,
            ),
            values: {
              if (_releaseShorebirdEnv case final env?)
                shorebirdEnvRef.overrideWith(() => env),
            },
          );
        } finally {
          releaser.deleteTempSplitDebugInfoDirectory();
        }
      },
      // Described with the release's Flutter, as the published release is.
      metadata: () => runScoped(
        () async => _runMetadata((await _releaseMetadata(releaser)).toJson()),
        values: {
          if (_releaseShorebirdEnv case final env?)
            shorebirdEnvRef.overrideWith(() => env),
        },
      ),
    );
  }

  /// `--no-upload`: builds the release for [releaser], records the build in
  /// the app's build history as it ends (with no release), and writes the
  /// release's manifest with the id the server gave that record.
  Future<ReleaseManifest> _recordReleaseBuild(Releaser releaser) async {
    _releaseShorebirdEnv = null;
    _buildCheck = null;
    final run = _buildRun = buildHistory.start(
      command: BuildRunCommand.release,
      platform: releaser.releaseType.releasePlatform,
      dryRun: results['dry-run'] == true,
    );
    final manifest = await buildHistory.record(
      run,
      () async {
        try {
          return await buildRelease(releaser);
        } finally {
          releaser.deleteTempSplitDebugInfoDirectory();
        }
      },
      // Described with the release's Flutter, as the published release is.
      metadata: () => runScoped(
        () async => _runMetadata((await _releaseMetadata(releaser)).toJson()),
        values: {
          if (_releaseShorebirdEnv case final env?)
            shorebirdEnvRef.overrideWith(() => env),
        },
      ),
    );
    final recorded = manifest.withBuildRunId(run.recordedId);
    _warnAboutReplacedManifests(recorded);
    try {
      recorded.write();
    } on Exception catch (error) {
      throw CommandError(
        message: 'Could not write the release manifest: $error',
        exitCode: ExitCode.software,
      );
    }
    final dir = exportDir;
    if (dir == null) return recorded;
    final progress = logger.progress('Exporting the build to $dir');
    try {
      final exported = recorded.exportTo(Directory(dir));
      progress.complete();
      return exported;
    } on FileSystemException catch (error) {
      progress.fail();
      // It was new or empty: leave it so, so the export can be retried.
      final directory = Directory(dir);
      if (directory.existsSync()) {
        for (final entity in directory.listSync(followLinks: false)) {
          entity.deleteSync(recursive: true);
        }
      }
      throw CommandError(
        message: 'Could not export the build to $dir: $error',
        exitCode: ExitCode.ioError,
      );
    }
  }

  /// Warns when the build [manifest] describes replaced files that another
  /// manifest under `build/shorebird/` lists (an earlier `--no-upload` of
  /// another flavor or architecture, which shares the supplement, the symbol
  /// indexes and often the build's own output): that manifest can no longer
  /// be published.
  void _warnAboutReplacedManifests(ReleaseManifest manifest) {
    final directory = manifest.file.parent;
    if (!directory.existsSync()) return;
    final shared = {
      for (final artifact in manifest.artifacts) artifact.path,
      ?manifest.supplement?.path,
      for (final symbols in manifest.symbols) symbols.path,
    };
    final replaced = <String>[];
    for (final other in directory.listSync().whereType<File>().where(
      (file) => p.extension(file.path) == '.json',
    )) {
      if (p.equals(other.path, manifest.file.path)) continue;
      final ReleaseManifest earlier;
      try {
        earlier = ReleaseManifest.read(other);
      } on ReleaseManifestException {
        continue;
      }
      final listed = {
        for (final artifact in earlier.artifacts) artifact.path,
        ?earlier.supplement?.path,
        for (final symbols in earlier.symbols) symbols.path,
      };
      if (listed.any(shared.contains)) replaced.add(p.relative(other.path));
    }
    if (replaced.isEmpty) return;
    final one = replaced.length == 1;
    logger.warn(
      'This build replaced files that '
      '${one ? 'an earlier build lists' : 'earlier builds list'}, so '
      '${one ? 'it' : 'they'} can no longer be published:\n'
      '${replaced.map((path) => '  $path').join('\n')}\n'
      'Build and publish one release at a time.',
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

  /// The Flutter pin this release builds with: `--flutter-version`, else
  /// the nearest shorebird.yaml's `flutter_version`. Null when nothing pins
  /// it and the CLI's own Flutter is used.
  late final FlutterPin? flutterPin = _findFlutterPin();

  FlutterPin? _findFlutterPin() {
    final FlutterPin? pin;
    try {
      pin = findFlutterPin(
        cwd: _flutterPinCwd,
        flag: results['flutter-version'] as String?,
      );
    } on FlutterPinFormatException catch (error) {
      throw CommandError(message: error.message, exitCode: ExitCode.config);
    }
    // The flag keeps its own special values (latest, system, fvm) and the
    // suffixed branch names it has always taken.
    if (pin != null && pin.source != FlutterPinSource.flag) {
      if (pin.formatError case final error?) {
        throw CommandError(
          message: '$error (${pin.sourceDescription})',
          hint: 'Run: shorebird flutter versions list',
          exitCode: ExitCode.config,
        );
      }
    }
    return pin;
  }

  Directory get _flutterPinCwd =>
      shorebirdEnv.getFlutterProjectRoot() ?? Directory.current;

  /// The shorebird.yaml pin that applies without `--flutter-version`, for
  /// hints. Null when there is none or it can't be read.
  FlutterPin? _shorebirdYamlPin() {
    try {
      return findFlutterPin(cwd: _flutterPinCwd);
    } on FlutterPinFormatException {
      return null;
    }
  }

  /// The Flutter version asked for: [flutterPin]'s value, or `latest` (the
  /// CLI's own Flutter) when nothing pins one.
  String get flutterVersionArg => flutterPin?.value ?? 'latest';

  /// How to choose another Flutter, for hints: where the pin came from.
  String get _changeFlutterVersionHint => switch (flutterPin) {
    FlutterPin(source: FlutterPinSource.shorebirdYaml, :final origin) =>
      'Change $flutterVersionKey in $origin',
    _ => 'Change --flutter-version',
  };

  bool _fetchedRemoteRefs = false;

  /// Fetches the Flutter refs at most once per command, so a version pinned
  /// since the last fetch is found.
  Future<void> _fetchRemoteRefsOnce() async {
    if (_fetchedRemoteRefs) return;
    _fetchedRemoteRefs = true;
    await shorebirdFlutter.fetchRemoteRefs();
  }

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
        if (flutterPin case final pin? when pin.isPrefix) {
          return _resolvedFlutterVersionArg = await _resolvePrefix(pin);
        }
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

  /// The newest Flutter Shorebird serves on the line [pin] names (see
  /// [FlutterPin.isPrefix]).
  Future<String> _resolvePrefix(FlutterPin pin) async {
    await _fetchRemoteRefsOnce();
    final List<String> versions;
    try {
      versions = await shorebirdFlutter.getVersions();
    } on Exception catch (error) {
      throw CommandError(
        message: 'Unable to list Flutter versions to resolve $pin: $error',
        hint: 'Run: shorebird flutter versions list',
        exitCode: ExitCode.software,
      );
    }
    final newest = pin.newestIn(versions);
    if (newest == null) {
      throw CommandError(
        message:
            'Shorebird serves no Flutter ${pin.lineDescription} '
            '(${pin.sourceDescription}).',
        hint:
            '$_changeFlutterVersionHint. '
            'Run: shorebird flutter versions list',
        exitCode: ExitCode.software,
      );
    }
    return newest;
  }

  /// The hint for a `--flutter-version` (`system`, `fvm`) whose version
  /// could not be read.
  static const _passFlutterVersionHint =
      'Pass a version with --flutter-version=<version> instead. '
      'Run: shorebird flutter versions list';

  /// Whether to publish the release once it is built (false with
  /// `--no-upload`).
  bool get upload => results['upload'] != false;

  /// The build name specified via `--build-name`.
  String? get buildName =>
      results[CommonArguments.buildNameArg.name] as String?;

  /// The build number specified via `--build-number.
  String? get buildNumber =>
      results[CommonArguments.buildNumberArg.name] as String?;

  /// The app being released, set by [buildRelease].
  late AppMetadata _app;

  /// Builds the release for [releaser] and returns its manifest, not yet
  /// written: the build half of `shorebird release`. [publishRelease] is the
  /// other half.
  ///
  /// [run] has already checked, with [_assertCanRelease], that [releaser] can
  /// build here.
  ///
  /// A dry run does not return: it exits the process with success once the
  /// build has been checked.
  ///
  /// Expectations for methods invoked by this command:
  ///  - They clean up their own [Progress]es when they fail.
  ///  - They report a failure by throwing a [CommandError] (or a
  ///    [ProcessExit] when a callee already reported it), never another
  ///    exception.
  @visibleForTesting
  Future<ReleaseManifest> buildRelease(Releaser releaser) async {
    // Artifacts are updated once the target Flutter is in scope
    // (_buildRelease): they are per engine revision, and the pinned one's
    // would go unused by a --flutter-version build.

    // This command handles logging, we don't need to provide our own
    // progress, error logs, etc.
    final app = _app = await codePushClientWrapper.getApp(appId: appId);
    releaser
      ..crashReportingEnabled = app.crashReportingEnabled
      // A release published later needs its symbol indexes then.
      ..keepsSymbolIndexes = !upload;
    _buildRun
      ?..appId = appId
      ..buildFlags = buildHistory.buildFlags(results, target: target);
    _assertSigningAllowedByPolicy(app);
    final targetFlutterRevision = await _installTargetFlutter(releaser);
    await _ensureRequestedVersionIsReleasable(
      releaser: releaser,
      flutterRevision: targetFlutterRevision,
    );

    final releaseFlutterShorebirdEnv = _releaseShorebirdEnv = shorebirdEnv
        .copyWith(flutterRevisionOverride: targetFlutterRevision);
    return await runScoped(
      () => _buildRelease(
        releaser: releaser,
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

  /// Checks that [releaser] can build a release on this machine with the given
  /// arguments and flavors, exiting otherwise.
  Future<void> _assertCanRelease(Releaser releaser) async {
    await releaser.assertPreconditions();
    await assertArgsAreValid(releaser);
    await assertFlavorIsValid(
      flavor: flavor,
      releaseType: releaser.releaseType,
    );
  }

  /// Resolves the Flutter revision to release with, installs it with what
  /// [releaser]'s build needs, and returns it.
  Future<String> _installTargetFlutter(Releaser releaser) async {
    final targetFlutterRevision = await resolveTargetFlutterRevision();
    try {
      await shorebirdFlutter.installRevisionForBuild(
        revision: targetFlutterRevision,
        releaseType: releaser.releaseType,
      );
    } on CommandError {
      rethrow;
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

  /// Builds the release with [flutterRevision] and returns its manifest.
  /// Runs with [shorebirdEnv] scoped to [flutterRevision].
  Future<ReleaseManifest> _buildRelease({
    required Releaser releaser,
    required String flutterRevision,
  }) async {
    await cache.updateAll();
    await _assertPatchVerificationChecksSignatures();

    // Set up build tracing for this platform before any flutter build /
    // aot_tools / gen_snapshot call runs. On older Flutter pins only
    // shorebird_cli's own spans are traced. Finalized when the
    // release is activated, so it covers the upload, or, with --no-upload,
    // when the manifest's metadata is written, so it covers the build.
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

    final artifacts = await releaser.releaseArtifactSources();
    await checkBuiltRelease(releaser, artifacts);

    if (results['dry-run'] == true) {
      _exitDryRun(
        releaser: releaser,
        releaseVersion: releaseVersion,
        flutterRevision: flutterRevision,
      );
    }

    return _describeRelease(
      releaser: releaser,
      artifacts: artifacts,
      releaseVersion: releaseVersion,
      flutterRevision: flutterRevision,
    );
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

  /// Returns the manifest of the release [releaser] built, not yet written:
  /// where the build left each artifact, and everything known now that
  /// publishing needs. Nothing is copied out of the build.
  ///
  /// Published right away, the manifest stays in memory: it holds no hashes
  /// and no metadata (made when the release is activated). With
  /// `--no-upload` it is written, so it also holds what publishing it later
  /// checks: the hashes of the build's compiled Dart code and of the files
  /// Shorebird wrote (the supplement, symbol indexes), and the metadata.
  Future<ReleaseManifest> _describeRelease({
    required Releaser releaser,
    required List<ReleaseArtifactSource> artifacts,
    required String releaseVersion,
    required String flutterRevision,
  }) async {
    // Assembling the supplement extracts the symbol indexes, if the app has
    // crash reporting on.
    final supplement = releaser.supplementArtifactSource();
    final symbols = [
      for (final MapEntry(key: arch, value: index)
          in releaser.symbolIndexes.entries)
        if (upload)
          (arch: arch.arch, path: index.absolute.path, sha256: null)
        else
          await _keepSymbolIndex(
            arch,
            index,
            projectRoot: releaser.projectRoot,
          ),
    ];
    final file = ReleaseManifest.fileFor(
      projectRoot: releaser.projectRoot,
      releaseType: releaser.releaseType,
      suffix: releaser.manifestNameSuffix,
      flavor: flavor,
    );
    final flutterVersion = await shorebirdFlutter.getVersionForRevision(
      flutterRevision: flutterRevision,
    );
    // Set by resolvePatchSigningKey, which every release build runs.
    final signing = releaser.signing!;
    if (upload) {
      return ReleaseManifest(
        file: file,
        appId: appId,
        flavor: flavor,
        target: target,
        releaseType: releaser.releaseType,
        releaseVersion: releaseVersion,
        flutterRevision: flutterRevision,
        flutterVersion: flutterVersion,
        shorebirdVersion: packageVersion,
        artifacts: artifacts,
        supplement: supplement,
        symbols: symbols,
        signing: signing,
        dartCode: const {},
        postReleaseInstructions: releaser.postReleaseInstructions,
      );
    }

    final ReleaseBuildProbe probe;
    try {
      probe = await releaseBuildCheck.probe(
        releaseType: releaser.releaseType,
        path: ReleaseBuildCheck.mainArtifact(artifacts).path,
        // Read from this same build, so it can't differ.
        version: false,
      );
    } on ReleaseBuildCheckException catch (error) {
      throw CommandError(
        message: error.problem,
        hint:
            "The release manifest records the build's compiled Dart code, "
            "so it can't be written without reading the build.",
        exitCode: ExitCode.software,
      );
    }
    return ReleaseManifest(
      file: file,
      appId: appId,
      flavor: flavor,
      target: target,
      releaseType: releaser.releaseType,
      releaseVersion: releaseVersion,
      flutterRevision: flutterRevision,
      flutterVersion: flutterVersion,
      shorebirdVersion: packageVersion,
      metadata: await releaseMetadata(releaser),
      artifacts: artifacts,
      supplement: supplement,
      supplementSha256: supplement == null
          ? null
          : await ReleaseManifest.sha256OfDirectory(Directory(supplement.path)),
      symbols: symbols,
      signing: signing,
      dartCode: probe.dartCode,
      postReleaseInstructions: releaser.postReleaseInstructions,
    );
  }

  /// The symbol index [index] of [arch], for a release manifest: where the
  /// build left it, if that is inside the project at [projectRoot] (a
  /// manifest lists only paths inside its project), otherwise copied into
  /// `build/shorebird/symbols/` (a `--split-debug-info` outside the project,
  /// such as `../symbols` or a CI temp directory). An index is small.
  Future<ReleaseManifestSymbols> _keepSymbolIndex(
    Arch arch,
    File index, {
    required Directory projectRoot,
  }) async {
    var kept = index.absolute;
    if (!p.isWithin(projectRoot.absolute.path, kept.path)) {
      final copy = File(
        p.join(
          projectRoot.absolute.path,
          defaultSplitDebugInfoPath,
          p.basename(kept.path),
        ),
      )..parent.createSync(recursive: true);
      kept = kept.copySync(copy.path);
    }
    return (
      arch: arch.arch,
      path: kept.path,
      sha256: await ReleaseManifest.sha256OfFile(kept),
    );
  }

  /// Checks the build [releaser] just made, whose artifacts are [artifacts],
  /// as [ReleaseBuildCheck.checkBuilt] does, and records what it found for
  /// the build history record.
  ///
  /// Throws a [CommandError] if the build has no Shorebird engine or is for
  /// another Shorebird app: it could never take a patch of this release. Only
  /// warns if the build could not be read, which says nothing about whether
  /// it is good.
  @visibleForTesting
  Future<void> checkBuiltRelease(
    Releaser releaser,
    List<ReleaseArtifactSource> artifacts,
  ) async {
    try {
      await releaseBuildCheck.checkBuilt(
        releaseType: releaser.releaseType,
        path: ReleaseBuildCheck.mainArtifact(artifacts).path,
        appId: appId,
      );
      _buildCheck = {'result': 'passed'};
    } on ReleaseBuildCheckException catch (error) {
      final hint = switch (error.kind) {
        ReleaseBuildCheckKind.engine =>
          'Another Flutter built it. Run `flutter clean`, make sure nothing '
              'else (such as an IDE) builds this project meanwhile, and '
              'release again.',
        ReleaseBuildCheckKind.appId => _otherAppHint(
          error.builtAppId,
          releaser.releaseType,
        ),
        _ => null,
      };
      if (hint == null) return _warnUnreadableBuild(error.problem);
      _buildCheck = {'result': 'failed', 'check': error.kind.jsonName};
      throw CommandError(
        message: error.problem,
        hint: hint,
        exitCode: ExitCode.data,
      );
    } on Object catch (error) {
      // A reader that fails some other way must not stop the release either.
      _warnUnreadableBuild('Could not read the build ($error).');
    }
  }

  /// What to do about a build of [releaseType] that is for the app
  /// [builtAppId], not the one being released.
  String _otherAppHint(String? builtAppId, ReleaseType releaseType) {
    final flavors = shorebirdEnv.getShorebirdYaml()?.flavors ?? const {};
    final builtFlavor = flavors.entries
        .where((entry) => entry.value == builtAppId)
        .firstOrNull
        ?.key;
    if (builtFlavor == null) {
      return 'Check the app_id in shorebird.yaml, run `flutter clean`, and '
          'release again.';
    }
    // What Flutter takes a flavor from when it isn't given --flavor.
    final sources = [
      '`default-flavor` in pubspec.yaml',
      if (const {ReleaseType.ios, ReleaseType.macos}.contains(releaseType))
        'a FLAVOR build setting in Xcode',
      if (const {
        ReleaseType.ios,
        ReleaseType.macos,
        ReleaseType.linux,
        ReleaseType.windows,
      }.contains(releaseType))
        'a FLAVOR environment variable',
    ].join(', or ');
    final flavorHint = releaseType.releasePlatform.supportsFlavors
        ? 'To release that flavor, add `--flavor $builtFlavor`. Otherwise, '
              'remove what sets the flavor'
        : 'Remove what sets the flavor';
    return 'shorebird.yaml has that app ID for the flavor $builtFlavor. '
        '$flavorHint: $sources.';
  }

  void _warnUnreadableBuild(String problem) {
    _buildCheck = {
      'result': 'warned',
      'check': ReleaseBuildCheckKind.unreadable.jsonName,
    };
    logger.warn(
      'Shorebird could not check this build: $problem\n'
      "This is only a warning: it doesn't stop the release.",
    );
  }

  /// [path], quoted for the user's shell if it needs to be: in double quotes
  /// on Windows (where paths can't contain them), in single quotes elsewhere.
  @visibleForTesting
  static String shellQuote(String path) {
    final safe = platform.isWindows
        ? RegExp(r'^[A-Za-z0-9_./\\:~+=@%-]+$')
        : RegExp(r'^[A-Za-z0-9_./:~+=@%-]+$');
    if (safe.hasMatch(path)) return path;
    if (platform.isWindows) return '"$path"';
    return "'${path.replaceAll("'", r"'\''")}'";
  }

  /// Publishes the release [manifest] describes, of [app]: the publish half
  /// of `shorebird release`, for a release it just built with [releaser]
  /// and for one `--no-upload` built (`--upload-from`, with no [releaser]).
  ///
  /// Creates or reuses the release, uploads its artifacts and symbols, and
  /// marks it active. Just built, the release's metadata is made as it is
  /// activated, and the build's record in the app's build history is sent
  /// when the command ends; from a manifest, the metadata is the manifest's,
  /// and the record sent when it was built is linked to the release. Shows
  /// the manifest's post-release instructions once it is published.
  @visibleForTesting
  Future<Release> publishRelease(
    ReleaseManifest manifest, {
    required AppMetadata app,
    Releaser? releaser,
  }) async {
    final appId = manifest.appId;
    final platform = manifest.platform;

    final existingRelease = await codePushClientWrapper.maybeGetRelease(
      appId: appId,
      releaseVersion: manifest.releaseVersion,
    );
    final isActive = existingRelease?.isActiveOn(platform) ?? false;
    // A release just built was checked against the server's right after its
    // build (ensureVersionIsReleasable); one from a manifest is checked now.
    if (releaser == null && existingRelease != null) {
      if (isActive && !await _addsToActiveRelease(existingRelease, manifest)) {
        throw CommandError(
          message:
              'Release ${manifest.releaseVersion} is already published for '
              '${platform.displayName}.',
          hint:
              'Bump the version, then build again with '
              '`${manifest.rebuildCommand}` and the same options you used.',
          exitCode: ExitCode.software,
        );
      }
      // All artifacts of a release must be built with the same Flutter.
      if (existingRelease.flutterRevision != manifest.flutterRevision) {
        final existingFlutter = _formatFlutter(
          existingRelease.flutterVersion,
          existingRelease.flutterRevision,
        );
        final manifestFlutter = _formatFlutter(
          manifest.flutterVersion,
          manifest.flutterRevision,
        );
        throw CommandError(
          message:
              'Release ${manifest.releaseVersion} was built with Flutter '
              '$existingFlutter, not $manifestFlutter. All platforms of a '
              'release must use the same Flutter.',
          hint:
              'Build it again with `${manifest.rebuildCommand} '
              '--flutter-version=${existingRelease.flutterRevision}` and the '
              'same options you used, or bump the version and build again to '
              'use another Flutter.',
          exitCode: ExitCode.software,
        );
      }
    }

    printReleaseSummary(
      app: app,
      manifest: manifest,
    );

    final release =
        existingRelease ??
        await codePushClientWrapper.createRelease(
          appId: appId,
          version: manifest.releaseVersion,
          flutterRevision: manifest.flutterRevision,
          flutterVersion: manifest.flutterVersion,
          platform: platform,
        );
    _buildRun?.releaseId = release.id;
    // A release already active on this platform (one this build adds an
    // architecture to) stays active, so its devices keep getting patches
    // while this uploads.
    if (!isActive) {
      await codePushClientWrapper.updateReleaseStatus(
        appId: appId,
        releaseId: release.id,
        platform: platform,
        status: ReleaseStatus.draft,
      );
    }

    await blameFailureOn(
      _buildRun,
      BuildRunFailureReason.uploadFailed,
      () async {
        await codePushClientWrapper.uploadReleaseArtifacts(
          appId: appId,
          releaseId: release.id,
          sources: manifest.artifacts,
          signing: manifest.signing,
        );
        // Both uploads run while the release is a draft on this platform,
        // and `shorebird patch` refuses a release that is not active on its
        // platform. A run stopped between them leaves a release nothing can
        // patch until it is released again.
        if (manifest.supplement case final supplement?) {
          await codePushClientWrapper.uploadReleaseArtifacts(
            appId: appId,
            releaseId: release.id,
            sources: [supplement],
            signing: manifest.signing,
            message: 'Uploading supplement artifacts',
          );
        }
        // The manifest holds symbols only if crash reporting was on when the
        // release was built; they are uploaded only while it is still on.
        if (app.crashReportingEnabled) {
          for (final symbols in manifest.symbols) {
            await codePushClientWrapper.createReleaseSymbols(
              appId: appId,
              releaseId: release.id,
              platform: platform,
              arch: symbols.arch,
              format: SymbolsFormat.sbsymbols,
              symbols: File(symbols.path),
            );
          }
        }
      },
    );

    final Json metadata;
    if (releaser != null) {
      // Written now, after the upload, so its aggregate timings cover the
      // whole command. No-op when tracing wasn't set up (older Flutter pin).
      artifactBuilder.writeBuildTraceSummary();
      metadata = (await _releaseMetadata(releaser)).toJson();
      _buildRun?.metadata = _runMetadata(metadata);
    } else {
      metadata = manifest.metadata ?? const {};
    }
    await codePushClientWrapper.updateReleaseStatus(
      appId: appId,
      releaseId: release.id,
      platform: platform,
      status: ReleaseStatus.active,
      metadata: metadata,
      patchGroups: patchGroups.isEmpty ? null : patchGroups,
    );
    if (manifest.buildRunId case final runId?) {
      await buildHistory.link(
        appId: appId,
        runId: runId,
        releaseId: release.id,
      );
    }

    logger.success('''

✅ Published Release ${release.version}!''');
    if (manifest.root != ReleaseManifest.defaultRoot) {
      // Published from an export: the platform's instructions name paths
      // in the project it was built in, not the files signed here.
      final files = manifest.filesToSign.map(p.relative).toList();
      logger
        ..info(
          'Ship the build you published, as you signed it here:',
        )
        ..info(files.map((file) => '  ${lightCyan.wrap(file)}').join('\n'));
    } else if (manifest.postReleaseInstructions case final instructions?) {
      logger.info(instructions);
    }
    printPatchInstructions(manifest);
    return _refreshReleaseForJson(release);
  }

  /// [version] and [revision] as `shorebird flutter versions` shows them.
  String _formatFlutter(String? version, String revision) =>
      shorebirdFlutter.formatVersion(revision: revision, version: version);

  /// Whether [manifest]'s build may add its artifacts to [release], which is
  /// already active on its platform: the rule [Releaser.addsToActiveRelease]
  /// applies before building. Windows builds one architecture per machine,
  /// so a build may add an architecture the release doesn't have yet; any
  /// other platform's release is complete once active.
  Future<bool> _addsToActiveRelease(
    Release release,
    ReleaseManifest manifest,
  ) async {
    if (manifest.platform != ReleasePlatform.windows) return false;
    for (final artifact in manifest.artifacts) {
      final existing = await codePushClientWrapper.maybeGetReleaseArtifact(
        appId: release.appId,
        releaseId: release.id,
        arch: artifact.arch,
        platform: manifest.platform,
      );
      if (existing != null) return false;
    }
    return true;
  }

  /// Returns [release] as it is now, for the JSON envelope.
  ///
  /// The Release in hand predates its activation, so its status for this
  /// platform still reads draft. A caller reading the envelope should see the
  /// release as it is now, which costs one fetch and is only paid when there
  /// is an envelope to fill.
  ///
  /// Best-effort, because by this point the release is published: a refresh
  /// that fails must not turn a run that succeeded into a failed one.
  Future<Release> _refreshReleaseForJson(Release release) async {
    if (!isJsonMode) return release;
    try {
      final refreshed = await codePushClientWrapper.maybeGetRelease(
        appId: release.appId,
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
        'already checks the build without publishing it.',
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

    final version = await _targetFlutterVersion();
    final minimumFlutterVersion = releaser.minimumFlutterVersion;
    if (version != null && !version.satisfiesFloor(minimumFlutterVersion)) {
      final cliName = releaser.releaseType.cliName;
      throw CommandError(
        message:
            'At least Flutter $minimumFlutterVersion is required to release '
            'with `$cliName` (see $supportedFlutterVersionsUrl).',
        hint: switch (flutterPin?.source) {
          _ when flutterVersionArg == 'latest' => null,
          FlutterPinSource.flag => switch (_shorebirdYamlPin()) {
            final yamlPin? =>
              'Use --flutter-version=$minimumFlutterVersion or later, or drop '
                  'it to release with Flutter ${yamlPin.value} '
                  '(${yamlPin.sourceDescription}).',
            null =>
              'Drop --flutter-version to release with the latest supported '
                  'Flutter. Run: ${releaser.releaseType.releaseCommand()}',
          },
          _ => '$_changeFlutterVersionHint to $minimumFlutterVersion or later.',
        },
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

  /// The Flutter version this release will be built with: the CLI's pinned
  /// revision unless `--flutter-version` or shorebird.yaml says otherwise.
  /// Null when it is a revision no Flutter release contains.
  Future<Version?> _targetFlutterVersion() async {
    if (flutterVersionArg == 'latest') {
      return shorebirdFlutter.resolveFlutterVersion(
        shorebirdEnv.flutterRevision,
      );
    }
    final versionOrHash = await resolveFlutterVersionArg();
    // A commit hash is looked up in the local refs, which may predate it.
    await _fetchRemoteRefsOnce();
    return shorebirdFlutter.resolveFlutterVersion(versionOrHash);
  }

  /// Determines which Flutter version to use for the release. This will be
  /// either the version specified by the user or the version provided by
  /// [shorebirdEnv]. Will exit with [ExitCode.software] if the version
  /// specified by the user is not found/supported.
  Future<String> resolveTargetFlutterRevision() async {
    final revision = await _resolveTargetFlutterRevision();
    await _reportFlutterSource(revision);
    return revision;
  }

  Future<String> _resolveTargetFlutterRevision() async {
    if (flutterVersionArg == 'latest') return shorebirdEnv.flutterRevision;

    final versionOrHash = await resolveFlutterVersionArg();

    // Fetch the latest remote refs so that release branch pointers
    // (e.g. flutter_release/3.38.5) are up to date.
    await _fetchRemoteRefsOnce();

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
            'Flutter $versionOrHash${_pinSuffix()} is not available to '
            'Shorebird. To request it, open an issue at '
            'https://github.com/shorebirdtech/shorebird/issues/new.',
        hint: 'Run: shorebird flutter versions list',
        exitCode: ExitCode.software,
      );
    }

    return revision;
  }

  /// Where a pin that didn't come from the flag came from, for messages
  /// about the version it names: ` (from shorebird.yaml)`.
  String _pinSuffix() => switch (flutterPin) {
    final pin? when pin.source != FlutterPinSource.flag =>
      ' (${pin.sourceDescription})',
    _ => '',
  };

  /// Says which Flutter this release builds with and where that came from.
  Future<void> _reportFlutterSource(String revision) async {
    // These already said where their version came from.
    if (flutterVersionArg == 'system' || flutterVersionArg == 'fvm') return;
    String? version;
    try {
      version = await shorebirdFlutter.getVersionForRevision(
        flutterRevision: revision,
      );
    } on Exception catch (error) {
      logger.detail('Unable to name the version of Flutter $revision: $error');
    }
    final label = version ?? shorebirdFlutter.shortRevisionString(revision);
    final pin = flutterPin;
    final source = switch (pin) {
      null => 'default, no project pin',
      FlutterPin(value: 'latest') => 'default, from --flutter-version=latest',
      _ => pin.sourceDescription,
    };
    logger.info('Using Flutter $label ($source)');
    if (pin == null && version != null) _warnAboutPathFlutter(version);
  }

  /// Warns when the `flutter` on PATH, which the project's own `flutter`
  /// commands run, is a different version than [version], the one this
  /// unpinned release builds with. Silent when that version can't be read.
  void _warnAboutPathFlutter(String version) {
    // The search follows the POSIX shims; Windows has none yet.
    if (platform.isWindows) return;
    final shorebirdBin = p.join(shorebirdEnv.shorebirdRoot.path, 'bin');
    final pathFlutter = findPathFlutter(
      path: platform.environment['PATH'] ?? '',
      shorebirdBin: shorebirdBin,
      cwd: Directory.current.path,
    );
    if (pathFlutter == null || pathFlutter.version == version) return;
    final majorMinor = pathFlutter.majorMinor;
    final pin = majorMinor == null
        ? flutterVersionKey
        : '$flutterVersionKey: $majorMinor';
    // Only Shorebird's own `flutter` follows the pin, so it has to come
    // first on PATH.
    final order = pathFlutter.afterShorebirdBin
        ? ''
        : ' and put $shorebirdBin ahead of '
              '${p.dirname(pathFlutter.executable)} on your PATH';
    logger.warn(
      'flutter on your PATH is ${pathFlutter.version} '
      '(${pathFlutter.executable}); this release builds with $version '
      '(default, no project pin). Pin with $pin in shorebird.yaml$order '
      'to use one Flutter for both.',
    );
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

  /// Prints a summary of the release [manifest] describes, about to be
  /// published.
  void printReleaseSummary({
    required AppMetadata app,
    required ReleaseManifest manifest,
  }) {
    final flutter = _formatFlutter(
      manifest.flutterVersion,
      manifest.flutterRevision,
    );
    // TODO(bryanoltman): include archs in the summary for android
    // (and other platforms?)
    final summary = [
      '''📱 App: ${lightCyan.wrap(app.displayName)} ${lightCyan.wrap('(${app.appId})')}''',
      if (manifest.flavor case final flavor?)
        '🍧 Flavor: ${lightCyan.wrap(flavor)}',
      '📦 Release Version: ${lightCyan.wrap(manifest.releaseVersion)}',
      '🕹️  Platform: ${lightCyan.wrap(manifest.platform.name)}',
      '🐦 Flutter Version: ${lightCyan.wrap(flutter)}',
      switch (manifest.signing.mode) {
        ReleaseSigningMode.managed =>
          '🔏 Patch Signing: ${lightCyan.wrap('Shorebird-managed key')}',
        ReleaseSigningMode.customer =>
          '🔏 Patch Signing: ${lightCyan.wrap('your key')}',
        ReleaseSigningMode.unsigned =>
          '🔏 Patch Signing: ${yellow.wrap('off')}',
      },
    ];

    logger.info('''

${styleBold.wrap(lightGreen.wrap('🚀 Ready to create a new release!'))}

${summary.join('\n')}
''');
  }

  /// The metadata recorded on the release when it is marked active, written
  /// into its manifest once it is built.
  ///
  /// Writes the build-trace summary first, so its aggregate timings reflect
  /// the build.
  Future<Json> releaseMetadata(Releaser releaser) async {
    // No-op when tracing wasn't set up (older Flutter pin).
    artifactBuilder.writeBuildTraceSummary();

    final metadata = (await _releaseMetadata(releaser)).toJson();
    _buildRun?.metadata = _runMetadata(metadata);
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

  /// Instructions explaining how to patch the release [manifest] describes,
  /// once it is published.
  void printPatchInstructions(ReleaseManifest manifest) {
    final baseCommand = [
      'shorebird patch',
      '--platforms=${manifest.releaseType.cliName}',
      if (manifest.flavor case final flavor?) '--flavor=$flavor',
      if (manifest.target case final target?) '--target=$target',
    ].join(' ');
    logger.info(
      '''To create a patch for this release, run ${lightCyan.wrap('$baseCommand --release-version=${manifest.releaseVersion}')}''',
    );
  }
}
