// cspell:words xcuserdata
import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;
import 'package:scoped_deps/scoped_deps.dart';
import 'package:shorebird_cli/src/archive/directory_archive.dart';
import 'package:shorebird_cli/src/commands/patch/patcher.dart';
import 'package:shorebird_cli/src/executables/aot_tools.dart';
import 'package:shorebird_cli/src/logging/shorebird_logger.dart';
import 'package:shorebird_cli/src/platform.dart';
import 'package:shorebird_cli/src/platform/apple/apple_platform.dart';
import 'package:shorebird_cli/src/platform/apple/link_result.dart';
import 'package:shorebird_cli/src/platform/apple/missing_xcode_project_exception.dart';
import 'package:shorebird_cli/src/shorebird_artifacts.dart';
import 'package:shorebird_cli/src/shorebird_env.dart';
import 'package:xml/xml.dart';

export 'app_extension_versions.dart';
export 'apple_platform.dart';
export 'export_method.dart';
export 'invalid_export_options_plist_exception.dart';
export 'link_result.dart';
export 'macho.dart';
export 'missing_xcode_project_exception.dart';
export 'plist.dart';

/// A short reason `aot_tools link_metadata` failed, for the patch metadata
/// and the warning: the exception line aot_tools printed, or what it printed
/// instead of JSON. The text from the first path on becomes `<path>`, since
/// patch metadata holds no paths.
@visibleForTesting
String linkMetadataFailureReason(Exception error) {
  String firstLine(String text) => LineSplitter.split(text)
      .map((l) => l.trim())
      .firstWhere(
        (l) => l.isNotEmpty,
        orElse: () => '',
      );
  // Everything from the first path on is dropped, since a path can hold
  // spaces and so has no reliable end.
  String clean(String text, {int maxLength = 200}) {
    final path = RegExp(r'(?:[A-Za-z]:)?[\\/]').firstMatch(text);
    final kept = path == null ? text : text.substring(0, path.start);
    final truncated = kept.length > maxLength
        ? kept.substring(0, maxLength)
        : kept;
    return path == null ? truncated : '$truncated<path>';
  }

  switch (error) {
    case FormatException(:final String source):
      return 'invalid JSON: "${clean(firstLine(source), maxLength: 60)}"';
    case FormatException():
      return 'invalid JSON';
    case AotToolsExecutionFailure(:final stderr, :final exitCode):
      // An uncaught exception prints "Unhandled exception:", then the
      // exception's own line, then the stack.
      final lines = LineSplitter.split(
        stderr,
      ).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
      final unhandled = lines.indexOf('Unhandled exception:');
      final line = unhandled != -1 && unhandled + 1 < lines.length
          ? lines[unhandled + 1]
          : lines.firstOrNull;
      return line == null ? 'exit code $exitCode' : clean(line);
    default:
      return clean(firstLine('$error'));
  }
}

/// A reference to a [Apple] instance.
final appleRef = create(Apple.new);

/// The [Apple] instance available in the current zone.
Apple get apple => read(appleRef);

/// A class that provides information about the iOS platform.
class Apple {
  /// Copies the supplement files into the build directory.
  /// Currently we run gen_snapshot from `flutter`, both for the release and
  /// patch builds. Both times it produces supplement files in a directory.
  /// In the release case, these files are zipped up and stored as an artifact
  /// on our servers for later use. In the patch case, they were created on
  /// disk just before this call by XCode calling flutter calling gen_snapshot.
  /// In both cases we need to copy the supplement files from these directories
  /// to right next to where the snapshot files are before calling into
  /// `aot_tools` to link the two snapshots together.
  // TODO(eseidel): We should pass the entire supplement directories to
  // `aot_tools` rather than having to know the contents within `shorebird`.
  ///
  /// The patch's files are renamed for [patchSnapshotBaseName], the patch
  /// snapshot's file name without its extension, which is where `aot_tools`
  /// looks for them.
  void copySupplementFilesToSnapshotDirs({
    required Directory releaseSupplementDir,
    required Directory releaseSnapshotDir,
    required Directory patchSupplementDir,
    required Directory patchSnapshotDir,
    String patchSnapshotBaseName = 'out',
  }) {
    // All known supplement files names seen across all Flutter versions.
    final supplementFileNames = <String>[
      'App.ct.link',
      'App.class_table.json',
      'App.ft.link',
      'App.field_table.json',
      'App.dt.link',
      'App.dispatch_table.json',
      // Stack map order: the release's is passed to the patch's final
      // gen_snapshot pass so the patch keeps the release's stack map layout.
      'App.sm.link',
      // Snapshot object order: likewise, so the patch's objects keep the
      // release's ref ids and its snapshot the release's layout.
      'App.ref.link',
      // Object pool keys: the patch's gen_snapshot places each pool entry in
      // the slot the release gave the same entry.
      'App.pool.link',
      // DD table files for cascade limiter (produced by 2-pass release build).
      'App.dd.link',
      'App.dd_callers.link',
      // Per-slot DD resolution outcome diagnostic (TSV).
      'App.dd_resolution.tsv',
    ];

    // This uses maybeCopy because not all versions of gen_snapshot/aot_tools
    // use the same supplement files. At the `shorebird` level we don't know
    // which files should be present, so we just try to copy all.
    void maybeCopy(File file, Directory destDir, {String? newBaseName}) {
      logger.detail('Copying supplement file ${file.path} to ${destDir.path}');
      if (!file.existsSync()) {
        logger.detail('Unable to find supplement file at ${file.path}');
        return;
      }
      final baseName = p.basename(file.path);
      final destName = newBaseName != null
          ? baseName.replaceFirst('App', newBaseName)
          : baseName;
      file.copySync(p.join(destDir.path, destName));
    }

    // Clear stale supplements from prior builds (for example when switching
    // from a newer Flutter that emits extra .link files to an older one that
    // does not, where maybeCopy would otherwise leave them behind).
    void deleteStale(Directory destDir, String name, {String? newBaseName}) {
      final destName = newBaseName != null
          ? name.replaceFirst('App', newBaseName)
          : name;
      final destFile = File(p.join(destDir.path, destName));
      if (destFile.existsSync()) {
        destFile.deleteSync();
      }
    }

    for (final name in supplementFileNames) {
      deleteStale(releaseSnapshotDir, name);
    }
    final releaseSupplementFiles = supplementFileNames.map(
      (name) => File(p.join(releaseSupplementDir.path, name)),
    );
    for (final file in releaseSupplementFiles) {
      maybeCopy(file, releaseSnapshotDir);
    }

    for (final name in supplementFileNames) {
      deleteStale(
        patchSnapshotDir,
        name,
        newBaseName: patchSnapshotBaseName,
      );
    }
    final patchSupplementFiles = supplementFileNames.map(
      (name) => File(p.join(patchSupplementDir.path, name)),
    );
    for (final file in patchSupplementFiles) {
      maybeCopy(file, patchSnapshotDir, newBaseName: patchSnapshotBaseName);
    }
  }

  /// Returns the set of flavors for the Xcode project associated with
  /// [platform], if this project has that platform configured.
  ///
  /// With [includeUserSchemes], schemes a developer hasn't shared (under
  /// `xcuserdata`) count too, as they do for `flutter build`.
  Set<String>? flavors({
    required ApplePlatform platform,
    bool includeUserSchemes = false,
  }) {
    final projectRoot = shorebirdEnv.getFlutterProjectRoot()!;
    // Ideally, we would use `xcodebuild -list` to detect schemes/flavors.
    // Unfortunately, many projects contain schemes that are not flavors, and we
    // don't want to create flavors for these schemes. See
    // https://github.com/shorebirdtech/shorebird/issues/1703 for an example.
    // Instead, we look in `[platform]/Runner.xcodeproj/xcshareddata/xcschemes`
    // for xcscheme files (which seem to be 1-to-1 with schemes in Xcode) and
    // filter out schemes that are marked as "wasCreatedForAppExtension".
    final platformDirName = switch (platform) {
      ApplePlatform.ios => 'ios',
      ApplePlatform.macos => 'macos',
    };
    final platformDir = Directory(p.join(projectRoot.path, platformDirName));
    if (!platformDir.existsSync()) {
      return null;
    }

    final xcodeProjDirectory = platformDir
        .listSync()
        .whereType<Directory>()
        .firstWhereOrNull((d) => p.extension(d.path) == '.xcodeproj');
    if (xcodeProjDirectory == null) {
      throw MissingXcodeProjectException(
        platformFolderPath: platformDir.path,
        platform: platform,
      );
    }

    final xcschemesDir = Directory(
      p.join(xcodeProjDirectory.path, 'xcshareddata', 'xcschemes'),
    );
    if (!xcschemesDir.existsSync()) {
      throw Exception('Unable to detect schemes in $xcschemesDir');
    }

    final userSchemeFiles = <FileSystemEntity>[
      if (includeUserSchemes)
        for (final userDir in _subdirectories(
          p.join(xcodeProjDirectory.path, 'xcuserdata'),
        ))
          ..._listIfExists(p.join(userDir.path, 'xcschemes')),
    ];

    return [...xcschemesDir.listSync(), ...userSchemeFiles]
        .whereType<File>()
        .where((e) => p.extension(e.path) == '.xcscheme')
        .where((e) => p.basenameWithoutExtension(e.path) != 'Runner')
        .whereNot((e) => _isExtensionScheme(schemeFile: e))
        .map((file) => p.basenameWithoutExtension(file.path).toLowerCase())
        .toSet();
  }

  // TODO(eseidel): Move this into a "linker" class rather than Apple.
  /// Runs the linking step to minimize differences between patch and release
  /// and maximize code that can be executed on the CPU.
  ///
  /// [analyzeSnapshotArtifact] and [genSnapshotArtifact] are the tools for
  /// the snapshots' target: iOS by default, or macOS arm64.
  Future<LinkResult> runLinker({
    required File kernelFile,
    required File releaseArtifact,
    required List<String> splitDebugInfoArgs,
    required File aotOutputFile,
    required File vmCodeFile,
    int? ddMaxBytes,
    String? obfuscationMapPath,
    ShorebirdArtifact analyzeSnapshotArtifact =
        ShorebirdArtifact.analyzeSnapshotIos,
    ShorebirdArtifact genSnapshotArtifact = ShorebirdArtifact.genSnapshotIos,
  }) async {
    final patch = aotOutputFile;
    final buildDirectory = shorebirdEnv.buildDirectory;

    if (!patch.existsSync()) {
      logger.err('Unable to find patch AOT file at ${patch.path}');
      return const LinkResult.failure();
    }

    final analyzeSnapshot = File(
      shorebirdArtifacts.getArtifactPath(artifact: analyzeSnapshotArtifact),
    );

    if (!analyzeSnapshot.existsSync()) {
      logger.err('Unable to find analyze_snapshot at ${analyzeSnapshot.path}');
      return const LinkResult.failure();
    }

    final genSnapshot = shorebirdArtifacts.getArtifactPath(
      artifact: genSnapshotArtifact,
    );

    final linkProgress = logger.progress('Linking AOT files');
    double? linkPercentage;
    final dumpDebugInfoDir = await aotTools.isLinkDebugInfoSupported()
        ? Directory.systemTemp.createTempSync()
        : null;

    Future<void> dumpDebugInfo() async {
      if (dumpDebugInfoDir == null) return;

      // Copy snapshots into the debug dump for offline diagnosis.
      // 1 release snapshot + up to 5 patch compilation stages:
      //   - out.aot:                 initial patch gen_snapshot output
      //   - out.ct.aot:              CT-sorted intermediate
      //   - out.preDdOptimized.aot:  CT + OP sort, no DD activation (voted on)
      //   - out.ddOnly.aot:          CT + DD activation, no OP sort
      //                              (source of the patch op.link consumed
      //                               by the final pass's VM linker)
      //   - out.optimized.aot:       final CT + OP sort + DD activation
      final snapshotsDir = Directory(p.join(dumpDebugInfoDir.path, 'snapshots'))
        ..createSync(recursive: true);
      void maybeCopySnapshot(File file, {String? destName}) {
        if (file.existsSync()) {
          file.copySync(
            p.join(snapshotsDir.path, destName ?? p.basename(file.path)),
          );
        }
      }

      maybeCopySnapshot(releaseArtifact, destName: 'App');
      maybeCopySnapshot(aotOutputFile);
      // Intermediate snapshots created by aot_tools during linking.
      final patchDir = aotOutputFile.parent.path;
      final patchBaseName = p.basenameWithoutExtension(aotOutputFile.path);
      maybeCopySnapshot(
        File(p.join(patchDir, '$patchBaseName.ct.aot')),
      );
      maybeCopySnapshot(
        File(p.join(patchDir, '$patchBaseName.preDdOptimized.aot')),
      );
      maybeCopySnapshot(
        File(p.join(patchDir, '$patchBaseName.ddOnly.aot')),
      );
      maybeCopySnapshot(
        File(p.join(patchDir, '$patchBaseName.optimized.aot')),
      );

      final debugInfoZip = await dumpDebugInfoDir.zipToTempFile();
      try {
        debugInfoZip.copySync(p.join('build', Patcher.debugInfoFile.path));
        logger.detail(
          'Link debug info saved to ${Patcher.debugInfoFile.path}',
        );

        // If we're running on codemagic, export the patch-debug.zip artifact.
        // https://docs.codemagic.io/knowledge-others/upload-custom-artifacts
        final codemagicExportDir = platform.environment['CM_EXPORT_DIR'];
        if (codemagicExportDir != null) {
          logger.detail(
            '''Codemagic environment detected. Exporting ${Patcher.debugInfoFile.path} to $codemagicExportDir''',
          );
          try {
            debugInfoZip.copySync(
              p.join(
                codemagicExportDir,
                p.basename(Patcher.debugInfoFile.path),
              ),
            );
          } on Exception catch (error) {
            logger.detail('''
Failed to export ${Patcher.debugInfoFile.path} to $codemagicExportDir.
$error''');
          }
        }
      } finally {
        // The zip has been copied to its destinations above.
        debugInfoZip.parent.deleteSync(recursive: true);
      }
    }

    // The debug info is read back below for link metadata and copied out as
    // patch-debug.zip, after which the directory itself is no longer needed.
    try {
      try {
        linkPercentage = await aotTools.link(
          base: releaseArtifact.path,
          patch: patch.path,
          analyzeSnapshot: analyzeSnapshot.path,
          genSnapshot: genSnapshot,
          outputPath: vmCodeFile.path,
          workingDirectory: buildDirectory.path,
          kernel: kernelFile.path,
          dumpDebugInfoPath: dumpDebugInfoDir?.path,
          ddMaxBytes: ddMaxBytes,
          additionalArgs: splitDebugInfoArgs,
        );
      } on Exception catch (error) {
        linkProgress.fail('Failed to link AOT files: $error');
        return const LinkResult.failure();
      } finally {
        await dumpDebugInfo();
      }
      Map<String, dynamic>? linkMetadata;
      try {
        // Flutter versions before 3.29.3 have no link_metadata command, so
        // their patches have no link details to record or warn about.
        if (dumpDebugInfoDir != null &&
            await aotTools.isLinkMetadataSupported()) {
          linkMetadata = await aotTools.getLinkMetadata(
            debugDir: dumpDebugInfoDir.path,
            workingDirectory: buildDirectory.path,
            obfuscationMapPath: obfuscationMapPath,
          );
        }
      } on Exception catch (error) {
        logger.detail('[aot_tools] Failed to get link metadata: $error');
        // Recorded in the patch metadata in place of the link details, so the
        // failure is visible to Shorebird rather than a bare null.
        linkMetadata = {'error': linkMetadataFailureReason(error)};
      }

      linkProgress.complete();
      if (linkMetadata?['error'] case final String reason) {
        logger.warn(
          'Could not read link details for this patch ($reason). The patch '
          'is not affected; the reason is sent to Shorebird with the patch so '
          'it can be fixed.',
        );
      }
      return LinkResult.success(
        linkPercentage: linkPercentage,
        linkMetadata: linkMetadata,
      );
    } finally {
      if (dumpDebugInfoDir != null && dumpDebugInfoDir.existsSync()) {
        dumpDebugInfoDir.deleteSync(recursive: true);
      }
    }
  }

  Iterable<Directory> _subdirectories(String path) =>
      _listIfExists(path).whereType<Directory>();

  List<FileSystemEntity> _listIfExists(String path) {
    final directory = Directory(path);
    return directory.existsSync() ? directory.listSync() : const [];
  }

  /// Parses the .xcscheme file to determine if it was created for an app
  /// extension. We don't want to include these schemes as app flavors.
  ///
  /// xcschemes are XML files that contain metadata about the scheme, including
  /// whether it was created for an app extension. The top-level Scheme element
  /// has an optional attribute named `wasCreatedForAppExtension`.
  bool _isExtensionScheme({required File schemeFile}) {
    final xmlDocument = XmlDocument.parse(schemeFile.readAsStringSync());
    return xmlDocument.childElements
        .firstWhere((element) => element.name.local == 'Scheme')
        .attributes
        .any(
          (e) => e.localName == 'wasCreatedForAppExtension' && e.value == 'YES',
        );
  }
}
