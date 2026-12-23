import 'dart:io';

import 'package:archive/archive.dart' show ArchiveException;
import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/asset_patching/asset_patch_planner.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/code_signer.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/common_arguments.dart';
import 'package:shorebird_cli/src/config/config.dart';
import 'package:shorebird_cli/src/deployment_track.dart';
import 'package:shorebird_cli/src/executables/executables.dart';
import 'package:shorebird_cli/src/extensions/arg_results.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/extensions/iterable.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/release_type.dart';
import 'package:shorebird_cli/src/rollout_schedule.dart';
import 'package:shorebird_cli/src/shorebird_documentation.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/split_debug_info.dart';
import 'package:shorebird_cli/src/symbols/sbsymbols.dart';
import 'package:shorebird_cli/src/symbols/symbol_extractor.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// The hint for a [releaseType] release artifact downloaded from Shorebird
/// that can't be read: download it again, and if that keeps failing, replace
/// the release.
String damagedReleaseArtifactHint(ReleaseType releaseType) =>
    'Re-run to download it again. If this persists, the release artifact '
    'is damaged: create a new release and patch that one. '
    'Run: ${releaseType.releaseCommand(releaseVersion: '<new version>')}';

/// Extracts [zipFile], a [releaseType] release artifact downloaded from
/// Shorebird, to [outputDirectory].
///
/// If [zipFile] is not a readable zip (cut short, or damaged in storage),
/// fails [progress] and throws a [CommandError] with
/// [damagedReleaseArtifactHint], exiting with [ExitCode.software].
///
/// [useDitto] extracts a macOS app, which was archived with `ditto`. `ditto`
/// fails the same way for a damaged zip as for a full disk, so any failure of
/// it is reported, with its own words for why and a hint covering both.
Future<void> extractReleaseArtifact({
  required File zipFile,
  required Directory outputDirectory,
  required ReleaseType releaseType,
  Progress? progress,
  bool useDitto = false,
}) async {
  Never fail(String message, {required String hint}) {
    progress?.fail();
    throw CommandError(
      message: message,
      hint: hint,
      exitCode: ExitCode.software,
    );
  }

  if (useDitto) {
    try {
      await ditto.extract(
        source: zipFile.path,
        destination: outputDirectory.path,
      );
    } on Exception catch (error) {
      fail(
        'Could not extract the release artifact downloaded from Shorebird: '
        '${'$error'.trimRight()}',
        hint:
            'If your disk is full, free up space and re-run. Otherwise: '
            '${damagedReleaseArtifactHint(releaseType)}',
      );
    }
    return;
  }

  try {
    await artifactManager.extractZip(
      zipFile: zipFile,
      outputDirectory: outputDirectory,
    );
  } on ArchiveException catch (error) {
    fail(
      'The release artifact downloaded from Shorebird is damaged: '
      '${error.message}',
      hint: damagedReleaseArtifactHint(releaseType),
    );
  }
}

/// {@template patcher}
/// Platform-specific functionality to create a patch.
/// {@endtemplate}
abstract class Patcher {
  /// {@macro patcher}
  Patcher({
    required this.argParser,
    required this.argResults,
    required this.flavor,
    required this.target,
  });

  /// Link percentage below which a warning is issued.
  static const double linkPercentageWarningThreshold = 90;

  /// Formats [linkPercentage] to one decimal place for display.
  ///
  /// Truncates rather than rounds, so a value just under an integer threshold
  /// (19.97) never reads as the threshold itself (20.0).
  static String formatLinkPercentage(double linkPercentage) =>
      ((linkPercentage * 10).floorToDouble() / 10).toStringAsFixed(1);

  /// The standard link percentage warning.
  static String lowLinkPercentageWarning(double linkPercentage) {
    return '''
${lightCyan.wrap('shorebird patch')} was only able to share ${formatLinkPercentage(linkPercentage)}% of Dart code with the released app.
This is unexpected, and means the application may execute slower than expected after patching.
Please reach out to us over Discord or Email for help.
More info: ${linkPercentageUrl.toLink()}.
''';
  }

  /// The parser for the arguments passed to the command.
  final ArgParser argParser;

  /// The arguments passed to the command.
  final ArgResults argResults;

  /// The flavor of the release, if any.
  final String? flavor;

  /// The app ID an add-to-app module (aar, ios-framework) patched with
  /// `--flavor` is built with, as its release was (see
  /// `Releaser.moduleAppId`). Null without `--flavor`.
  String? get moduleAppId => flavor == null
      ? null
      : shorebirdEnv.getShorebirdYaml()!.getAppId(
          flavor: flavor,
        );

  /// The target script to run, if any.
  final String? target;

  /// Whether the release was built with obfuscation, so the patch must be
  /// too. Set by the patch command.
  bool obfuscate = false;

  /// The path to the release's obfuscation map, if the patch should reuse
  /// the release's obfuscated names. Set by the patch command. Only set when
  /// [obfuscate] is true and the release's Flutter supports loading the map.
  String? obfuscationMapPath;

  List<String> _extraBuildArgs = const [];

  /// Extra build arguments injected by the patch command. These are included
  /// in the Flutter build command args by patchers. Currently used to inject
  /// obfuscation flags when the release was built with obfuscation, and a
  /// temporary `--split-debug-info` directory when [crashReportingEnabled] is
  /// true on a build that did not pass one.
  List<String> get extraBuildArgs {
    final tempDir = _ensureTempSplitDebugInfoDirectory();
    if (tempDir == null) return _extraBuildArgs;
    return [..._extraBuildArgs, '--split-debug-info=${tempDir.path}'];
  }

  set extraBuildArgs(List<String> value) {
    _extraBuildArgs = value;
    if (splitDebugInfoDirectory(value) != null) {
      _deleteTempSplitDebugInfoDirectory();
    }
  }

  /// The release's extracted supplement, if it has one. Set by the patch
  /// command before building; Android patch builds read the release's object
  /// order (`<abi>/App.ref.link`) from it.
  Directory? releaseSupplementDirectory;

  /// Additional gen_snapshot arguments needed to match the release's
  /// obfuscation flags. Used by Apple patchers for
  /// `ArtifactBuilder.buildElfAotSnapshot`
  /// and linker calls.
  List<String> get obfuscationGenSnapshotArgs => [
    if (obfuscate) ...[
      '--obfuscate',
      if (obfuscationMapPath != null)
        '--load-obfuscation-map=$obfuscationMapPath',
      // --dwarf-stack-traces must match the release build so the patch
      // produces the same stack trace format for correct symbolication.
      // --split-debug-info already implies --dwarf-stack-traces, so we only
      // need to pass it as a standalone flag when split debug info isn't used.
      if (splitDebugInfoPath == null) '--dwarf-stack-traces',
    ],
  ];

  /// The minimum Flutter version a release must have been built with to be
  /// patched with this patcher.
  Version? get minimumFlutterVersion => null;

  /// The type of artifact we are creating a release for.
  ReleaseType get releaseType;

  /// The identifier used for the "primary" release artifact, usually a bundle.
  /// For example, 'aab' for Android, 'xcarchive' for iOS.
  String get primaryReleaseArtifactArch;

  /// The architecture of the patch this machine builds, for a platform that
  /// builds one architecture per machine (desktop); null where one build
  /// covers every architecture the release has.
  Arch? get patchArch => null;

  /// The identifier used for any supplementary release artifacts.
  String? get supplementaryReleaseArtifactArch => null;

  /// The root directory of the current project.
  Directory get projectRoot => shorebirdEnv.getShorebirdProjectRoot()!;

  /// Asserts that the command can be run.
  Future<void> assertPreconditions();

  /// Asserts that the combination arguments passed to the command are valid.
  Future<void> assertArgsAreValid() async {}

  /// Whether `--release-version` must be passed when the version can't be
  /// prompted for.
  ///
  /// True for release types whose version can't be read back out of a built
  /// artifact ([extractReleaseVersionFromArtifact] is unimplemented). When
  /// running interactively the user picks the release instead; otherwise the
  /// patch command rejects a missing `--release-version` before building.
  bool get requiresReleaseVersionArg => false;

  /// Compares the release and patch artifacts to determine if the patch can be
  /// cleanly applied to the release.
  Future<DiffStatus> assertUnpatchableDiffs({
    required ReleaseArtifact releaseArtifact,
    required File releaseArchive,
    required File patchArchive,
  });

  /// Called by the patch command once it knows which [release] it is
  /// patching, before it builds the patch for that release. (When the
  /// release version must be read from a build, that first build runs before
  /// this.)
  Future<void> prepareForRelease({
    required String appId,
    required Release release,
  }) async {}

  /// Builds the patch artifacts for the given platform. Returns the "primary"
  /// artifact for the platform (e.g. the AAB for Android, the IPA for iOS).
  Future<File> buildPatchArtifact({String? releaseVersion});

  /// Determines the release version from the provided app artifact.
  Future<String> extractReleaseVersionFromArtifact(File artifact);

  /// Creates the patch artifacts required to apply a patch to a release.
  Future<Map<Arch, PatchArtifactBundle>> createPatchArtifacts({
    required String appId,
    required int releaseId,
    required File releaseArtifact,
    Directory? supplementDirectory,
  });

  /// Updates the provided metadata to include patcher-specific fields.
  Future<CreatePatchMetadata> updatedCreatePatchMetadata(
    CreatePatchMetadata metadata,
  ) async {
    return metadata;
  }

  /// Uploads the patch artifacts to the CodePush server and publishes the
  /// patch to [track], at [rolloutPercentage] of its devices or on the timed
  /// schedule [rolloutSchedule] when given.
  ///
  /// [linkKey] links the patch to patches for other platforms created with
  /// the same key; [gitSha] and [gitDirty] record the commit it was built
  /// from.
  Future<CreatePatchResponse> uploadPatchArtifacts({
    required String appId,
    required int releaseId,
    required Map<String, dynamic> metadata,
    required Map<Arch, PatchArtifactBundle> artifacts,
    required DeploymentTrack track,
    AssetPatchPlan? assetPlan,
    double? rolloutPercentage,
    RolloutSchedule? rolloutSchedule,
    String? linkKey,
    String? gitSha,
    bool? gitDirty,
  }) {
    return codePushClientWrapper.publishPatch(
      appId: appId,
      releaseId: releaseId,
      metadata: metadata,
      platform: releaseType.releasePlatform,
      track: track,
      patchArtifactBundles: artifacts,
      assetPlan: assetPlan,
      signAssetManifestHash: assetPlan == null ? null : signHash,
      rolloutPercentage: rolloutPercentage,
      rolloutSchedule: rolloutSchedule,
      linkKey: linkKey,
      gitSha: gitSha,
      gitDirty: gitDirty,
    );
  }

  /// Whether changed `flutter_assets` are bundled into this patch. Set by
  /// `shorebird patch` once the release's capabilities are known.
  bool bundleAssets = false;

  /// Whether [assertUnpatchableDiffs] should warn, prompt, or block on
  /// unpatchable asset changes. Set to false by `shorebird patch` when
  /// `--add-to-patch` targets an asset-capable release so it can fail
  /// immediately with its own error without prompting first.
  bool confirmAssetChanges = true;

  /// Whether to allow changes in unpatchable assets (--allow-asset-diffs).
  bool get allowAssetDiffs => argResults['allow-asset-diffs'] == true;

  /// Whether to allow changes in native code (--allow-native-diffs).
  bool get allowNativeDiffs => argResults['allow-native-diffs'] == true;

  /// Whether to print every differing instruction (--show-dex-diff).
  bool get showDexDiff => argResults['show-dex-diff'] == true;

  /// Returns a function that signs data, or null if no signing is configured.
  Future<String> Function(String)? _resolveSigner() {
    final privateKeyFile = argResults.file(CommonArguments.privateKeyArg.name);
    if (privateKeyFile != null) {
      return (hash) async =>
          codeSigner.sign(message: hash, privateKeyPemFile: privateKeyFile);
    }

    final signCmd = argResults[CommonArguments.signCmd.name] as String?;
    if (signCmd != null) {
      return (hash) async {
        try {
          return await codeSigner.signWithCmd(data: hash, command: signCmd);
        } on ProcessException catch (e) {
          throw CommandError(
            message:
                'Failed to run --${CommonArguments.signCmd.name}: '
                '${e.message}',
            exitCode: ExitCode.software,
          );
        } on FormatException catch (e) {
          throw CommandError(
            message:
                '--${CommonArguments.signCmd.name} produced invalid output: '
                '${e.message}',
            hint:
                '--${CommonArguments.signCmd.name} must print a base64 '
                'signature to stdout.',
            exitCode: ExitCode.software,
          );
        }
      };
    }

    return null;
  }

  /// The managed public key (PEM) the release being patched embeds, which
  /// the patch builds against. Null unless the release is managed-signed.
  String? releaseManagedPublicKeyPem;

  /// Gets the base64-encoded public key the patch build embeds.
  ///
  /// A patch builds against the key its release embeds, so its build matches
  /// the release's. For a managed release that is the release's managed key;
  /// otherwise the key from --public-key-path or --public-key-cmd, the same
  /// way releases do.
  ///
  /// Returns null if no public key is configured.
  Future<String?> getEncodedPublicKey() async {
    if (releaseManagedPublicKeyPem case final pem?) {
      return codeSigner.base64PublicKeyFromPem(pem);
    }
    return argResults.getEncodedPublicKey();
  }

  /// Returns the public key PEM from the configured source, or null.
  Future<String?> _resolvePublicKeyPem() async {
    try {
      return await argResults.resolvePublicKeyPem();
    } on ProcessException catch (e) {
      throw CommandError(
        message:
            'Failed to run '
            '--${CommonArguments.publicKeyCmd.name}: ${e.message}',
        exitCode: ExitCode.software,
      );
    } on FormatException catch (e) {
      final source = argResults.wasParsed(CommonArguments.publicKeyArg.name)
          ? '--${CommonArguments.publicKeyArg.name} file'
          : '--${CommonArguments.publicKeyCmd.name} output';
      throw CommandError(
        message: 'The $source ${e.message}',
        exitCode: ExitCode.software,
      );
    }
  }

  /// Signs a hash using the configured signing method.
  ///
  /// Returns null if no signing is configured.
  Future<String?> signHash(String hash) async {
    final signer = _resolveSigner();
    if (signer == null) return null;

    final signature = await signer(hash);
    final publicKeyPem = await _resolvePublicKeyPem();

    if (publicKeyPem == null) {
      throw CommandError(
        message: 'A public key is required for code signing.',
        hint:
            'Pass --${CommonArguments.publicKeyArg.name} or '
            '--${CommonArguments.publicKeyCmd.name}.',
      );
    }

    if (!codeSigner.verify(
      message: hash,
      signature: signature,
      publicKeyPem: publicKeyPem,
    )) {
      throw CommandError(
        message:
            'Signature verification failed: the signature does not match '
            'the provided public key.',
        hint: 'Pass the public key of the key pair that signs the patch.',
        exitCode: ExitCode.software,
      );
    }

    return signature;
  }

  /// Diffs [patchArtifactPath] against [releaseArtifactPath] and describes
  /// the result as the [PatchArtifactBundle] for [arch].
  ///
  /// The hash (and its signature) is of the full patch artifact, not of the
  /// diff, since that is what the device has after applying the patch.
  ///
  /// If creating the diff fails, [progress] is failed and a [CommandError]
  /// saying why is thrown, exiting with [ExitCode.software].
  Future<PatchArtifactBundle> createDiffBundle({
    required Arch arch,
    required String releaseArtifactPath,
    required String patchArtifactPath,
    required Progress progress,
    String? podfileLockHash,
  }) async {
    final hash = sha256
        .convert(await File(patchArtifactPath).readAsBytes())
        .toString();
    final hashSignature = await signHash(hash);

    final String diffPath;
    try {
      diffPath = await artifactManager.createDiff(
        releaseArtifactPath: releaseArtifactPath,
        patchArtifactPath: patchArtifactPath,
      );
    } on Exception catch (error) {
      progress.fail();
      throw CommandError(
        message: 'Failed to create the patch diff: $error',
        exitCode: ExitCode.software,
      );
    }

    return PatchArtifactBundle(
      arch: arch.arch,
      path: diffPath,
      hash: hash,
      size: await File(diffPath).length(),
      hashSignature: hashSignature,
      podfileLockHash: podfileLockHash,
    );
  }

  /// The link percentage for the generated patch artifact if applicable.
  /// Returns `null` if the platform does not use a linker or if the linking
  /// step has not yet been run.
  double? get linkPercentage => null;

  /// The Dynamic Dispatch table cascade byte threshold to pass to the linker,
  /// from `--dd-max-bytes`.
  ///
  /// Unlike `Releaser.ddMaxBytes`, `0` is passed through rather than mapped
  /// to null: the linker reads `0` as "disable DD", while null leaves the
  /// linker on its own default.
  int? get ddMaxBytes {
    final value = argResults[CommonArguments.ddMaxBytesArg.name] as String?;
    return value == null ? null : int.tryParse(value);
  }

  /// Whether the app has opted in to Crash Reporting, set by `shorebird patch`
  /// from `getApp` before building. Symbol index extraction and upload both
  /// sit behind this gate.
  bool crashReportingEnabled = false;

  /// Temporary `--split-debug-info` directory created when
  /// [crashReportingEnabled] is true on a build that did not pass one.
  /// Deleted once [uploadSymbolArtifacts] finishes.
  Directory? _tempSplitDebugInfoDirectory;

  String? get _configuredSplitDebugInfoPath =>
      argResults.findOption(
        CommonArguments.splitDebugInfoArg.name,
        argParser: argParser,
      ) ??
      splitDebugInfoDirectory(_extraBuildArgs);

  Directory? _ensureTempSplitDebugInfoDirectory() {
    if (!crashReportingEnabled || debugInfoFileNames.isEmpty) return null;
    if (_configuredSplitDebugInfoPath != null) return null;
    return _tempSplitDebugInfoDirectory ??= Directory.systemTemp.createTempSync(
      'shorebird_symbols_',
    );
  }

  void _deleteTempSplitDebugInfoDirectory() {
    final directory = _tempSplitDebugInfoDirectory;
    if (directory == null) return;
    _tempSplitDebugInfoDirectory = null;
    directory.deleteTemporarySync();
  }

  /// Where the patch's Dart symbols go: the `--split-debug-info` directory the
  /// user passed, the default added to [extraBuildArgs] for an obfuscated
  /// patch, or the temporary directory created for crash reporting symbol
  /// extraction.
  String? get splitDebugInfoPath =>
      _configuredSplitDebugInfoPath ??
      _ensureTempSplitDebugInfoDirectory()?.path;

  /// The name gen_snapshot or Flutter gives each architecture's debug info in
  /// [splitDebugInfoPath]. Empty for a patcher that does not upload symbol
  /// indexes.
  Map<Arch, String> get debugInfoFileNames => const {};

  /// The debug info this patch's build left behind for [architectures].
  ///
  /// Only the files in [architectures] that exist: an architecture the build
  /// skipped, and a build that was given no `--split-debug-info`, leave
  /// nothing here even when an earlier build wrote to the shared directory.
  Map<Arch, File> debugInfoFiles({required Iterable<Arch> architectures}) {
    final directory =
        _configuredSplitDebugInfoPath ?? _tempSplitDebugInfoDirectory?.path;
    if (directory == null) return const {};
    final files = <Arch, File>{};
    for (final arch in architectures) {
      final name = debugInfoFileNames[arch];
      if (name == null) continue;
      final file = File(p.join(projectRoot.path, directory, name));
      if (file.existsSync()) files[arch] = file;
    }
    return files;
  }

  /// Extracts each built architecture's SBSY v1 index and uploads it for
  /// [patchId] when [crashReportingEnabled] is true.
  ///
  /// `shorebird patch` calls this once the patch is published, passing the
  /// [architectures] whose patch bundles this build produced. When
  /// [debugInfoFiles] is provided (for example, staged copies from a
  /// multi-release patch group build), those files are used instead of reading
  /// from the shared `--split-debug-info` directory. A patch runs code the
  /// release's own index does not cover, so a crash in it is named from the
  /// index built here. The linker's own output rides along in the patch
  /// metadata rather than here.
  Future<void> uploadSymbolArtifacts({
    required String appId,
    required int patchId,
    required Iterable<Arch> architectures,
    Map<Arch, File>? debugInfoFiles,
  }) async {
    try {
      if (!crashReportingEnabled) return;
      final files =
          debugInfoFiles ?? this.debugInfoFiles(architectures: architectures);
      for (final MapEntry(key: arch, value: debugInfo) in files.entries) {
        final index = symbolExtractor.writeIndex(
          debugInfo: debugInfo,
          output: File(p.setExtension(debugInfo.path, '.sbsymbols')),
          image: SymbolImage.vmcode,
        );
        if (index != null) {
          await codePushClientWrapper.createPatchSymbols(
            appId: appId,
            patchId: patchId,
            platform: releaseType.releasePlatform,
            arch: arch.arch,
            format: SymbolsFormat.sbsymbols,
            symbols: index,
          );
        } else {
          logger.detail('No symbol index extracted from ${debugInfo.path}');
        }
      }
    } finally {
      _deleteTempSplitDebugInfoDirectory();
    }
  }

  /// The path to the output file for the debug info.
  static File get debugInfoFile {
    return File(p.join(shorebirdEnv.buildDirectory.path, 'patch-debug.zip'));
  }

  /// Extracts the --build-name and --build-number from the --release-version
  /// argument if it's provided. Given `--release-version=1.2.3+4`, this will
  /// return `['--build-name=1.2.3', '--build-number=4']`, with the intent that
  /// these values will be forwarded to the `flutter build` command.
  ///
  /// Because not all platform types support both --build-name and
  /// --build-number, this needs to be handled in the platform-specific
  /// patchers instead of at the patch command level.
  ///
  /// We do this because some platforms encode the build version in their
  /// binaries (Android does this with .dex files). If a release and a patch
  /// have different version numbers, our [PatchDiffChecker] to warn the user of
  /// native changes, even though the user may not have actually changed any
  /// code or dependencies.
  ///
  /// Context: https://github.com/shorebirdtech/shorebird/issues/2270
  List<String> buildNameAndNumberArgsFromReleaseVersion(
    String? releaseVersion,
  ) {
    if (releaseVersion == null || !releaseVersion.contains('+')) {
      return [];
    }

    // If the user provided --build-name or --build-number before the --, we
    // don't want to override them.
    if (argResults.options.containsAnyOf([
      CommonArguments.buildNameArg.name,
      CommonArguments.buildNumberArg.name,
    ])) {
      return [];
    }

    // If the user provided --build-name or --build-number after the --, we
    // don't want to override them.
    if (argResults.rest.any(
      (a) =>
          a.startsWith('--${CommonArguments.buildNameArg.name}') ||
          a.startsWith('--${CommonArguments.buildNumberArg.name}'),
    )) {
      return [];
    }

    final parts = releaseVersion.split('+');
    return ['--build-name=${parts[0]}', '--build-number=${parts[1]}'];
  }
}
