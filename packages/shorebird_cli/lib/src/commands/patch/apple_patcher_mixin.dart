import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mason_logger/mason_logger.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:platform/platform.dart';
import 'package:shorebird_cli/src/archive_analysis/apple_archive_differ.dart';
import 'package:shorebird_cli/src/artifact_builder/artifact_builder.dart';
import 'package:shorebird_cli/src/artifact_manager.dart';
import 'package:shorebird_cli/src/code_push_client_wrapper.dart';
import 'package:shorebird_cli/src/command_error.dart';
import 'package:shorebird_cli/src/commands/build_preconditions.dart';
import 'package:shorebird_cli/src/commands/patch/patch.dart';
import 'package:shorebird_cli/src/executables/aot_tools.dart';
import 'package:shorebird_cli/src/executables/xcodebuild.dart';
import 'package:shorebird_cli/src/extensions/directory.dart';
import 'package:shorebird_cli/src/logging/logging.dart';
import 'package:shorebird_cli/src/metadata/metadata.dart';
import 'package:shorebird_cli/src/patch_diff_checker.dart';
import 'package:shorebird_cli/src/platform/platform.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:shorebird_cli/src/third_party/flutter_tools/lib/flutter_tools.dart';
import 'package:shorebird_cli/src/validators/validators.dart';
import 'package:shorebird_code_push_client/shorebird_code_push_client.dart';
import 'package:shorebird_code_push_protocol/shorebird_code_push_protocol.dart';

/// Shared logic for Apple-platform patchers (iOS, macOS, iOS framework).
///
/// Concrete patchers supply the platform-specific validators and (for iOS and
/// macOS) the local Podfile.lock state used to detect native diffs that
/// `package:archive` can't reliably catch in a nondeterministic Xcode build.
mixin ApplePatcherMixin on Patcher {
  /// The name of the file that gen_snapshot writes an iOS patch's split debug
  /// info to: the name `flutter build ipa` gives the release's.
  static const splitDebugInfoFileName = 'app.ios-arm64.symbols';

  /// Resolves the absolute path inside [directory] where gen_snapshot should
  /// write the split debug info file named [fileName].
  static String saveDebuggingInfoPath(
    String directory, {
    String fileName = splitDebugInfoFileName,
  }) => p.join(p.absolute(directory), fileName);

  /// The additional gen_snapshot arguments to pass when building the patch
  /// with `--split-debug-info`, writing the debug info to [fileName] in
  /// [splitDebugInfoPath].
  static List<String> splitDebugInfoArgs(
    String? splitDebugInfoPath, {
    String fileName = splitDebugInfoFileName,
  }) => splitDebugInfoPath != null
      ? [
          '--dwarf-stack-traces',
          '--resolve-dwarf-paths',
          '--save-debugging-info=${saveDebuggingInfoPath(
            splitDebugInfoPath,
            fileName: fileName,
          )}',
        ]
      : <String>[];

  /// The name of the file holding the facts TFA inferred for a release, in
  /// its supplement. Flutter writes it on iOS and macOS release builds.
  static const tfaFactsFileName = 'App.tfa_facts.json';

  /// Copies the release's TFA facts from [releaseSupplementDirectory] to
  /// `build/<platformSubdir>/shorebird_release/` and returns that directory
  /// for the patch build, or null when the release has none (no supplement,
  /// or a Flutter that didn't write them).
  ///
  /// Flutter's kernel compile reads them so that TFA widens back what the
  /// patch narrowed: drop the last `foo(null)` and `foo` would otherwise take
  /// an unboxed int, changing every unchanged caller so it no longer links.
  ///
  /// The path Flutter gets is part of its build cache key, so it must be the
  /// same on every patch build: the supplement itself is extracted to a new
  /// temp directory each run, which would start a new cache each time.
  String? stageReleaseTfaFacts({required String platformSubdir}) {
    final staged = Directory(
      p.join(projectRoot.path, 'build', platformSubdir, 'shorebird_release'),
    );
    if (staged.existsSync()) staged.deleteSync(recursive: true);
    final supplement = releaseSupplementDirectory;
    if (supplement == null) return null;
    final facts = File(p.join(supplement.path, tfaFactsFileName));
    if (!facts.existsSync()) return null;
    staged.createSync(recursive: true);
    facts.copySync(p.join(staged.path, tfaFactsFileName));
    return staged.path;
  }

  /// Where the patch build's kernel file is copied so that it can be used to
  /// link the patch.
  String get appDillCopyPath =>
      p.join(shorebirdEnv.buildDirectory.path, 'app.dill');

  /// The gen_snapshot arguments for `--split-debug-info`, obfuscation and
  /// stripping, shared by the ELF snapshot build and the linker.
  List<String> get appleGenSnapshotArgs => appleGenSnapshotArgsFor();

  /// [appleGenSnapshotArgs] for a build that writes its split debug info to
  /// [splitDebugInfoFileName] (macOS names one file per architecture).
  List<String> appleGenSnapshotArgsFor({
    String splitDebugInfoFileName = splitDebugInfoFileName,
  }) => [
    ...splitDebugInfoArgs(splitDebugInfoPath, fileName: splitDebugInfoFileName),
    ...obfuscationGenSnapshotArgs,
    // Strip the ELF symbol table and DWARF from the patch snapshot, as
    // Flutter's own builds do. Nothing on the device reads them (the engine
    // loads the snapshot through .dynsym), the release's diff base has none,
    // so without this every patch carries them: about 12% of the app's Dart
    // binary (3.7 MB for Flutter Gallery) even for a one-line change.
    // Symbols for --split-debug-info are saved by --save-debugging-info
    // above, and obfuscated patches don't leak the names they hide.
    '--strip',
  ];

  /// Builds an ELF AOT snapshot of [appDillPath] at [outFilePath] with
  /// [genSnapshotArtifact], creating the split debug info directory first if
  /// one was requested. A build that runs gen_snapshot once per architecture
  /// (macOS) gives each run its own [splitDebugInfoFileName], so one run
  /// doesn't overwrite another's symbols.
  Future<void> buildAppleElfAotSnapshot({
    required String appDillPath,
    required String outFilePath,
    required ShorebirdArtifact genSnapshotArtifact,
    String splitDebugInfoFileName = ApplePatcherMixin.splitDebugInfoFileName,
  }) async {
    if (splitDebugInfoPath != null) {
      Directory(splitDebugInfoPath!).createSync(recursive: true);
    }
    await artifactBuilder.buildElfAotSnapshot(
      appDillPath: appDillPath,
      outFilePath: outFilePath,
      genSnapshotArtifact: genSnapshotArtifact,
      additionalArgs: appleGenSnapshotArgsFor(
        splitDebugInfoFileName: splitDebugInfoFileName,
      ),
    );
  }

  /// The doctor validators that should run before this Apple patch.
  List<Validator> get applePlatformValidators;

  @override
  Future<void> assertPreconditions() => assertBuildPreconditions(
    validators: applePlatformValidators,
    supportedOperatingSystems: {NativePlatform.macOS},
  );

  @override
  Map<Arch, String> get debugInfoFileNames => const {
    Arch.arm64: splitDebugInfoFileName,
  };

  @override
  Future<CreatePatchMetadata> updatedCreatePatchMetadata(
    CreatePatchMetadata metadata,
  ) async => metadata.copyWith(
    linkPercentage: linkPercentage,
    linkMetadata: linkMetadata,
    environment: metadata.environment.copyWith(
      xcodeVersion: await xcodeBuild.version(),
    ),
  );

  /// Linker output (link map / version info) attached to patch metadata.
  /// Returns `null` if the platform does not use a linker or if the linking
  /// step has not yet been run.
  Json? get linkMetadata => null;
}

/// Links a patch against its release: an iOS patch (shared by the iOS and iOS
/// framework patchers, which also package it here), or a macOS arm64 one.
mixin AppleLinkerPatcherMixin on Patcher, ApplePatcherMixin {
  /// Where the patch's ELF AOT snapshot is written.
  String get aotOutputPath =>
      p.join(shorebirdEnv.buildDirectory.path, 'out.aot');

  /// Where the linker writes the patch's vmcode.
  String get vmcodeOutputPath =>
      p.join(shorebirdEnv.buildDirectory.path, 'out.vmcode');

  /// The last build's link percentage.
  @visibleForTesting
  double? lastBuildLinkPercentage;

  /// The last build's link metadata.
  @visibleForTesting
  Json? lastBuildLinkMetadata;

  @override
  double? get linkPercentage => lastBuildLinkPercentage;

  @override
  Json? get linkMetadata => lastBuildLinkMetadata;

  /// Links the patch snapshot [aotFile] against [releaseArtifactFile] (the
  /// release's `App.framework/App`) into [vmcodeFile], and records the link
  /// percentage and metadata for the patch.
  ///
  /// The link supplement files from [releaseSupplementDir] (the release's)
  /// and [patchSupplementDir] (this build's) are copied next to the
  /// snapshots first, where `aot_tools` reads them. [analyzeSnapshotArtifact]
  /// and [genSnapshotArtifact] are the tools for the snapshots' target.
  Future<void> linkPatch({
    required File releaseArtifactFile,
    required Directory releaseSupplementDir,
    required Directory patchSupplementDir,
    required File aotFile,
    required File vmcodeFile,
    required List<String> genSnapshotArgs,
    ShorebirdArtifact analyzeSnapshotArtifact =
        ShorebirdArtifact.analyzeSnapshotIos,
    ShorebirdArtifact genSnapshotArtifact = ShorebirdArtifact.genSnapshotIos,
  }) async {
    apple.copySupplementFilesToSnapshotDirs(
      releaseSupplementDir: releaseSupplementDir,
      releaseSnapshotDir: releaseArtifactFile.parent,
      patchSupplementDir: patchSupplementDir,
      patchSnapshotDir: aotFile.parent,
      patchSnapshotBaseName: p.basenameWithoutExtension(aotFile.path),
    );

    final result = await apple.runLinker(
      kernelFile: File(appDillCopyPath),
      releaseArtifact: releaseArtifactFile,
      splitDebugInfoArgs: genSnapshotArgs,
      aotOutputFile: aotFile,
      vmCodeFile: vmcodeFile,
      ddMaxBytes: ddMaxBytes,
      obfuscationMapPath: obfuscationMapPath,
      analyzeSnapshotArtifact: analyzeSnapshotArtifact,
      genSnapshotArtifact: genSnapshotArtifact,
    );
    final linkPercentage = result.linkPercentage;
    final exitCode = result.exitCode;
    if (exitCode != ExitCode.success.code) throw ProcessExit(exitCode);
    if (linkPercentage != null &&
        linkPercentage < Patcher.linkPercentageWarningThreshold) {
      logger.warn(Patcher.lowLinkPercentageWarning(linkPercentage));
    }
    lastBuildLinkPercentage = linkPercentage;
    lastBuildLinkMetadata = result.linkMetadata;
  }

  /// Links the patch against [releaseArtifactFile] (the release's
  /// `App.framework/App`), diffs it against the release when supported, and
  /// returns the signed arm64 patch bundle.
  Future<Map<Arch, PatchArtifactBundle>> linkAndBundlePatch({
    required File releaseArtifactFile,
    required Directory releaseSupplementDir,
    String? podfileLockHash,
    String? packageResolvedHash,
    String? nativePluginsHash,
  }) async {
    final useLinker = AotTools.usesLinker(shorebirdEnv.flutterRevision);
    if (useLinker) {
      await linkPatch(
        releaseArtifactFile: releaseArtifactFile,
        releaseSupplementDir: releaseSupplementDir,
        patchSupplementDir: shorebirdEnv.iosSupplementDirectory,
        aotFile: File(aotOutputPath),
        vmcodeFile: File(vmcodeOutputPath),
        genSnapshotArgs: appleGenSnapshotArgs,
      );
    }

    final patchBuildFile = File(useLinker ? vmcodeOutputPath : aotOutputPath);

    final File patchFile;
    if (useLinker && await aotTools.isGeneratePatchDiffBaseSupported()) {
      final patchBaseProgress = logger.progress('Generating patch diff base');
      final analyzeSnapshotPath = shorebirdArtifacts.getArtifactPath(
        artifact: ShorebirdArtifact.analyzeSnapshotIos,
      );

      final patchBaseDirectory = Directory.systemTemp.createTempSync();
      try {
        final File patchBaseFile;
        try {
          // If the aot_tools executable supports the dump_blobs command, we
          // can generate a stable diff base and use that to create a patch.
          patchBaseFile = await aotTools.generatePatchDiffBase(
            analyzeSnapshotPath: analyzeSnapshotPath,
            releaseSnapshot: releaseArtifactFile,
            outputDirectory: patchBaseDirectory,
          );
          patchBaseProgress.complete();
        } on Exception catch (error) {
          patchBaseProgress.fail();
          throw CommandError(
            message: 'Failed to generate the patch diff base: $error',
            exitCode: ExitCode.software,
          );
        }

        patchFile = File(
          await artifactManager.createDiff(
            releaseArtifactPath: patchBaseFile.path,
            patchArtifactPath: patchBuildFile.path,
          ),
        );
      } finally {
        patchBaseDirectory.deleteTemporarySync();
      }
    } else {
      patchFile = patchBuildFile;
    }

    final patchFileSize = patchFile.statSync().size;
    final hash = sha256.convert(patchBuildFile.readAsBytesSync()).toString();
    final hashSignature = await signHash(hash);

    return {
      Arch.arm64: PatchArtifactBundle(
        arch: 'aarch64',
        path: patchFile.path,
        hash: hash,
        size: patchFileSize,
        hashSignature: hashSignature,
        podfileLockHash: podfileLockHash,
        packageResolvedHash: packageResolvedHash,
        nativePluginsHash: nativePluginsHash,
      ),
    };
  }
}

/// Adds native-dependency checks to [ApplePatcherMixin], based on the native
/// lock files (CocoaPods' Podfile.lock and Swift Package Manager's
/// Package.resolved) and the app's Flutter plugins with native code.
/// Implemented by iOS and macOS patchers; the iOS framework patcher doesn't
/// emit a lock file.
mixin AppleLockFilesPatcherMixin on Patcher, ApplePatcherMixin {
  /// SHA-256 of the local Podfile.lock for this Apple platform, or null if
  /// no Podfile.lock exists.
  String? get localPodfileLockHash;

  /// Project-relative path of the Podfile.lock surfaced in the warning.
  String get podfileLockRelativePath;

  /// The hash of the pins in the local Swift Package Manager Package.resolved
  /// for this Apple platform, or [ShorebirdEnv.noFileHash] if
  /// there is none. See [ShorebirdEnv.packageResolvedHash].
  String get localPackageResolvedHash;

  /// Project-relative path of the Package.resolved surfaced in the warning.
  String get packageResolvedRelativePath;

  /// The hash of this project's Flutter plugins with native code for this
  /// Apple platform, or [ShorebirdEnv.noFileHash] if it has none. See
  /// [ShorebirdEnv.nativePluginsHash].
  String get localNativePluginsHash;

  @override
  Future<DiffStatus> assertUnpatchableDiffs({
    required ReleaseArtifact releaseArtifact,
    required File releaseArchive,
    required File patchArchive,
  }) async {
    // A CLI that records packageResolvedHash and nativePluginsHash records
    // them for every iOS and macOS release, as noFileHash if the app had no
    // such file or plugins. So for such a release, a null podfileLockHash
    // means it had no Podfile.lock. Older releases have neither, and only
    // their Podfile.lock is checked, as it was.
    final recordsAll = releaseArtifact.packageResolvedHash != null;
    final differences = [
      ?_difference(
        recorded: recordsAll || releaseArtifact.podfileLockHash != null,
        releaseHash: releaseArtifact.podfileLockHash,
        localHash: localPodfileLockHash,
        name: podfileLockRelativePath,
        gone:
            'This project has no $podfileLockRelativePath, but the release '
            'was built with one.',
        added:
            'This project has a $podfileLockRelativePath, but the release was '
            'built without one.',
        changed:
            'Your $podfileLockRelativePath is different from the one used to '
            'build the release.',
      ),
      ?_difference(
        recorded: recordsAll,
        releaseHash: releaseArtifact.packageResolvedHash,
        localHash: localPackageResolvedHash,
        name: packageResolvedRelativePath,
        gone:
            'This project has no $packageResolvedRelativePath, but the '
            'release was built with one.',
        added:
            'This project has a $packageResolvedRelativePath, but the release '
            'was built without one.',
        changed:
            'Your $packageResolvedRelativePath is different from the one used '
            'to build the release.',
      ),
      ?_difference(
        recorded: releaseArtifact.nativePluginsHash != null,
        releaseHash: releaseArtifact.nativePluginsHash,
        localHash: localNativePluginsHash,
        name: 'Flutter plugins with native code',
        gone:
            'This project has no Flutter plugins with native code, but the '
            'release was built with some.',
        added:
            'This project has Flutter plugins with native code, but the '
            'release was built without any.',
        changed:
            'The Flutter plugins with native code in this project, or their '
            'versions, are different from the ones used to build the release.',
      ),
    ];

    final diffStatus = await patchDiffChecker
        .confirmUnpatchableDiffsIfNecessary(
          localArchive: patchArchive,
          releaseArchive: releaseArchive,
          archiveDiffer: const AppleArchiveDiffer(),
          allowAssetChanges: allowAssetDiffs,
          allowNativeChanges: allowNativeDiffs,
          bundleAssets: bundleAssets,
          confirmAssetChanges: confirmAssetChanges,
          warnOnlyOnNativeDiffsInCi: differences.isEmpty,
          nativeChangeWarning: differences.isNotEmpty
              ? '''
${differences.map((d) => d.message).join('\n')}
This may indicate that the patch contains native changes, which cannot be applied with a patch. Proceeding may result in unexpected behavior or crashes.'''
              : null,
        );

    if (!diffStatus.hasNativeChanges && differences.isNotEmpty) {
      logger.info(
        'Your ${differences.map((d) => d.name).join(' and ')} changed from the '
        'release, but all compiled native binaries are identical.',
      );
    }

    return diffStatus;
  }

  /// Returns [name] with [gone], [added] or [changed] for how [localHash]
  /// differs from [releaseHash], or null if it doesn't or the release didn't
  /// record it ([recorded] is false). A null or [ShorebirdEnv.noFileHash] hash
  /// means there is no such file.
  static ({String name, String message})? _difference({
    required bool recorded,
    required String? releaseHash,
    required String? localHash,
    required String name,
    required String gone,
    required String added,
    required String changed,
  }) {
    String? orNull(String? hash) =>
        hash == ShorebirdEnv.noFileHash ? null : hash;
    final release = orNull(releaseHash);
    final local = orNull(localHash);
    if (!recorded || local == release) return null;
    final message = local == null
        ? gone
        : release == null
        ? added
        : changed;
    return (name: name, message: message);
  }
}
